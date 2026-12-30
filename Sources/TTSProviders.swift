import Darwin
import Foundation

struct TTSRequest: Sendable {
    let text: String
    let voice: String
    let speed: Double
    let rateString: String
    let outputURL: URL
}

protocol CancellableHandle: Sendable {
    func cancel()
}

final class ProcessCancelHandle: CancellableHandle, @unchecked Sendable {
    private let lock = NSLock()
    private let process: Process
    private var _wasCancelled = false

    init(process: Process) {
        self.process = process
    }

    var wasCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return _wasCancelled
    }

    func cancel() {
        lock.lock()
        _wasCancelled = true
        let running = process.isRunning
        lock.unlock()

        if running {
            process.terminate()
        }
    }
}

final class URLSessionTaskCancelHandle: CancellableHandle, @unchecked Sendable {
    private let lock = NSLock()
    private let task: URLSessionTask
    private var _wasCancelled = false
    private var _started = false

    init(task: URLSessionTask) {
        self.task = task
    }

    var wasCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return _wasCancelled
    }

    /// Starts the task if not already cancelled. Returns `false` if already cancelled before start.
    func startIfNotCancelled() -> Bool {
        lock.lock()
        if _wasCancelled {
            lock.unlock()
            task.cancel()
            return false
        }
        _started = true
        lock.unlock()
        task.resume()
        return true
    }

    func cancel() {
        lock.lock()
        _wasCancelled = true
        let started = _started
        lock.unlock()

        if started {
            task.cancel()
        }
    }
}

final class CancellationRegistry: @unchecked Sendable {
    private let lock = NSLock()
    private var handles: [UUID: CancellableHandle] = [:]

    func register(_ id: UUID, handle: CancellableHandle) {
        lock.lock()
        handles[id] = handle
        lock.unlock()
    }

    @discardableResult
    func register(_ id: UUID, process: Process) -> ProcessCancelHandle {
        let handle = ProcessCancelHandle(process: process)
        register(id, handle: handle)
        return handle
    }

    @discardableResult
    func register(_ id: UUID, task: URLSessionTask) -> URLSessionTaskCancelHandle {
        let handle = URLSessionTaskCancelHandle(task: task)
        register(id, handle: handle)
        return handle
    }

    func unregister(_ id: UUID) {
        lock.lock()
        handles.removeValue(forKey: id)
        lock.unlock()
    }

    func cancelAll() {
        lock.lock()
        let active = Array(handles.values)
        handles.removeAll()
        lock.unlock()

        for handle in active {
            handle.cancel()
        }
    }
}

protocol TTSProvider: Sendable {
    var audioFileExtension: String { get }
    /// Highest speaking-rate multiplier honored faithfully by the synthesis backend itself.
    /// Target speeds above this ceiling are relayed transparently via `AVAudioPlayer.rate`.
    var maxSynthesisSpeed: Double { get }
    func synthesize(request: TTSRequest, registry: CancellationRegistry, language: AppLanguage) throws
}

extension TTSProvider {
    var maxSynthesisSpeed: Double { 4.0 }
}

enum TTSError: LocalizedError, Equatable, Sendable {
    case binaryNotFound(String)
    case unauthorized(Int, String)
    case rateLimited(String)
    case httpError(Int, String)
    case networkError(String)
    case invalidURL(String)
    case invalidConfig(String)
    case commandFailed(Int32, String)
    case timeout(Double)
    case emptyAudio
    case cancelled
    case playbackFailed(String)

    var isRetryable: Bool {
        switch self {
        case .binaryNotFound, .unauthorized, .invalidURL, .invalidConfig, .cancelled, .playbackFailed:
            return false
        case .httpError(let code, _):
            return code >= 500 || code < 400
        case .rateLimited, .networkError, .commandFailed, .timeout, .emptyAudio:
            return true
        }
    }

    func localizedDescription(for language: AppLanguage) -> String {
        let l10n = L10n(language: language)
        switch self {
        case .binaryNotFound(let path):
            return l10n.errorBinaryNotFound(path)
        case .unauthorized(let code, let detail):
            return l10n.errorUnauthorized(statusCode: code, detail: detail)
        case .rateLimited(let detail):
            return l10n.errorRateLimited(detail: detail)
        case .httpError(let code, let detail):
            return l10n.errorHTTP(statusCode: code, detail: detail)
        case .networkError(let detail):
            return l10n.errorNetwork(detail)
        case .invalidURL(let url):
            return l10n.errorInvalidURL(url)
        case .invalidConfig(let detail):
            return l10n.errorInvalidConfig(detail)
        case .commandFailed(let code, let detail):
            return l10n.errorCommandFailed(code: code, detail: detail)
        case .timeout(let seconds):
            return l10n.errorTimeout(seconds)
        case .emptyAudio:
            return l10n.errorEmptyAudio
        case .cancelled:
            return l10n.errorCancelled
        case .playbackFailed(let detail):
            return l10n.errorPlaybackFailed(detail)
        }
    }

    var errorDescription: String? {
        localizedDescription(for: L10n.resolve(preference: "auto"))
    }
}

// MARK: - Internal Concurrency Helpers

private final class LockedBox<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var _value: T

    init(_ value: T) {
        self._value = value
    }

    var value: T {
        get {
            lock.lock()
            defer { lock.unlock() }
            return _value
        }
        set {
            lock.lock()
            _value = newValue
            lock.unlock()
        }
    }
}

private func runSubprocess(
    executableURL: URL,
    arguments: [String],
    environment: [String: String]? = nil,
    timeoutSeconds: Double? = nil,
    registry: CancellationRegistry
) throws -> (status: Int32, terminationReason: Process.TerminationReason, stderr: String, timedOut: Bool, cancelled: Bool) {
    let proc = Process()
    proc.executableURL = executableURL
    proc.arguments = arguments
    if let environment {
        proc.environment = environment
    }

    let errPipe = Pipe()
    proc.standardInput = FileHandle.nullDevice
    proc.standardOutput = FileHandle.nullDevice
    proc.standardError = errPipe

    let stderrBox = LockedBox(Data())
    let stderrGroup = DispatchGroup()
    stderrGroup.enter()
    DispatchQueue.global(qos: .utility).async {
        let data = errPipe.fileHandleForReading.readDataToEndOfFile()
        stderrBox.value = data
        stderrGroup.leave()
    }

    let token = UUID()
    let cancelHandle = registry.register(token, process: proc)
    defer { registry.unregister(token) }

    let timedOutFlag = LockedBox(false)
    var watchdog: DispatchSourceTimer?
    if let timeout = timeoutSeconds, timeout > 0 {
        let timer = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .utility))
        timer.schedule(deadline: .now() + timeout)
        timer.setEventHandler {
            timedOutFlag.value = true
            if proc.isRunning {
                proc.terminate()
                let pid = proc.processIdentifier
                DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 0.3) {
                    if proc.isRunning {
                        _ = kill(pid, SIGKILL)
                    }
                }
            }
        }
        timer.resume()
        watchdog = timer
    }
    defer { watchdog?.cancel() }

    try proc.run()
    proc.waitUntilExit()
    stderrGroup.wait()

    let errText = String(data: stderrBox.value, encoding: .utf8)?
        .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    return (
        status: proc.terminationStatus,
        terminationReason: proc.terminationReason,
        stderr: errText,
        timedOut: timedOutFlag.value,
        cancelled: cancelHandle.wasCancelled
    )
}

private func verifyNonEmptyAudio(at url: URL) throws {
    guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
          let size = attrs[.size] as? Int64,
          size > 0 else {
        throw TTSError.emptyAudio
    }
}

enum SubprocessErrorParser {
    /// Extracts the last meaningful error line from CLI stderr (where Python/Node/Rust tracebacks
    /// print the actual root cause) and strips noisy query parameters from URLs.
    static func summarizeStderr(_ raw: String, maxLength: Int = 140) -> String {
        let decoratorChars = CharacterSet(charactersIn: "^~-= \t")
        let lines = raw
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { line in
                guard !line.isEmpty else { return false }
                return line.unicodeScalars.contains { !decoratorChars.contains($0) }
            }
        guard var summary = lines.last else { return "" }
        // Strip query strings (e.g. ?TrustedClientToken=...) from embedded URLs
        if let regex = try? NSRegularExpression(pattern: #"(https?|wss?)://[^\s?]+\?[^\s"']+"#) {
            let fullRange = NSRange(summary.startIndex..., in: summary)
            let matches = regex.matches(in: summary, range: fullRange).reversed()
            for match in matches {
                guard let range = Range(match.range, in: summary) else { continue }
                let token = String(summary[range])
                if let qIdx = token.firstIndex(of: "?") {
                    summary.replaceSubrange(range, with: String(token[..<qIdx]))
                }
            }
        }
        if summary.count > maxLength {
            return String(summary.prefix(maxLength - 1)) + "…"
        }
        return summary
    }

    static func classifyEdgeTTSError(status: Int32, stderr: String) -> TTSError {
        let summary = summarizeStderr(stderr)
        let lower = summary.lowercased()
        if lower.contains("noaudioreceived") || lower.contains("no audio was received") {
            return .emptyAudio
        }
        if lower.contains("429") || lower.contains("too many requests") || lower.contains("rate limit") {
            return .rateLimited(summary)
        }
        if lower.contains("timeout")
            || lower.contains("timed out")
            || lower.contains("connection")
            || lower.contains("connector")
            || lower.contains("serverdisconnected")
            || lower.contains("reset by peer")
            || lower.contains("nodename nor servname")
            || lower.contains("name or service not known")
            || lower.contains("unreachable")
            || lower.contains("ssl") {
            return .networkError(summary)
        }
        return .commandFailed(status, summary)
    }
}

// MARK: - edge-tts Provider

struct EdgeTTSProvider: TTSProvider {
    let binaryPath: String

    var audioFileExtension: String { "mp3" }
    /// Microsoft Edge TTS silently caps server-side `--rate` at `+100%` (2.0x).
    var maxSynthesisSpeed: Double { 2.0 }

    func synthesize(request: TTSRequest, registry: CancellationRegistry, language: AppLanguage) throws {
        guard FileManager.default.isExecutableFile(atPath: binaryPath) else {
            throw TTSError.binaryNotFound(binaryPath)
        }

        let txtURL = request.outputURL.deletingPathExtension().appendingPathExtension("txt")
        try request.text.write(to: txtURL, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: txtURL) }

        let result = try runSubprocess(
            executableURL: URL(fileURLWithPath: binaryPath),
            arguments: [
                "--no-progress",
                "--voice", request.voice,
                "--rate=\(request.rateString)",
                "--file", txtURL.path,
                "--write-media", request.outputURL.path,
            ],
            timeoutSeconds: 45.0,
            registry: registry
        )

        if result.timedOut {
            throw TTSError.timeout(45.0)
        }
        if result.cancelled || result.terminationReason == .uncaughtSignal {
            throw TTSError.cancelled
        }
        guard result.status == 0 else {
            throw SubprocessErrorParser.classifyEdgeTTSError(status: result.status, stderr: result.stderr)
        }
        try verifyNonEmptyAudio(at: request.outputURL)
    }
}

// MARK: - OpenAI-Compatible Provider

struct OpenAICompatibleTTSProvider: TTSProvider {
    let config: OpenAICompatibleConfig
    let session: URLSession
    let environment: [String: String]

    init(
        config: OpenAICompatibleConfig,
        session: URLSession = .shared,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) {
        self.config = config
        self.session = session
        self.environment = environment
    }

    var audioFileExtension: String {
        let cleaned = config.responseFormat
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "."))
            .lowercased()
        return cleaned.isEmpty ? "mp3" : cleaned
    }

    static func endpointURL(from rawBaseURL: String) -> URL? {
        var trimmed = rawBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        while trimmed.hasSuffix("/") {
            trimmed.removeLast()
        }
        guard !trimmed.isEmpty else { return nil }
        let fullString = trimmed.lowercased().hasSuffix("/audio/speech")
            ? trimmed
            : "\(trimmed)/audio/speech"

        guard let url = URL(string: fullString),
              let scheme = url.scheme?.lowercased(),
              (scheme == "http" || scheme == "https"),
              let host = url.host, !host.isEmpty else {
            return nil
        }
        return url
    }

    private struct SpeechRequestBody: Encodable {
        let model: String
        let input: String
        let voice: String
        let speed: Double
        let response_format: String
    }

    func synthesize(request: TTSRequest, registry: CancellationRegistry, language: AppLanguage) throws {
        guard let url = Self.endpointURL(from: config.baseURL) else {
            throw TTSError.invalidURL(config.baseURL)
        }

        let payload = SpeechRequestBody(
            model: config.model,
            input: request.text,
            voice: request.voice,
            speed: request.speed,
            response_format: audioFileExtension
        )

        var urlRequest = URLRequest(url: url)
        urlRequest.httpMethod = "POST"
        urlRequest.timeoutInterval = config.timeoutSeconds > 0 ? config.timeoutSeconds : 30.0
        urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")

        let secret = OpenAICompatibleConfig.resolveSecret(config.apiKey, environment: environment)
        if !secret.isEmpty {
            urlRequest.setValue("Bearer \(secret)", forHTTPHeaderField: "Authorization")
        }
        urlRequest.httpBody = try JSONEncoder().encode(payload)

        let semaphore = DispatchSemaphore(value: 0)
        let responseBox = LockedBox<(Data?, URLResponse?, Error?)>((nil, nil, nil))

        let task = session.dataTask(with: urlRequest) { data, response, error in
            responseBox.value = (data, response, error)
            semaphore.signal()
        }

        let token = UUID()
        let cancelHandle = registry.register(token, task: task)
        defer { registry.unregister(token) }

        guard cancelHandle.startIfNotCancelled() else {
            throw TTSError.cancelled
        }

        semaphore.wait()

        if cancelHandle.wasCancelled {
            throw TTSError.cancelled
        }

        let (data, response, error) = responseBox.value
        if let error {
            if let urlErr = error as? URLError, urlErr.code == .cancelled {
                throw TTSError.cancelled
            }
            if let urlErr = error as? URLError, urlErr.code == .timedOut {
                throw TTSError.timeout(urlRequest.timeoutInterval)
            }
            throw TTSError.networkError(error.localizedDescription)
        }

        guard let http = response as? HTTPURLResponse else {
            throw TTSError.networkError("Invalid HTTP response")
        }

        switch http.statusCode {
        case 200..<300:
            guard let audioData = data, !audioData.isEmpty else {
                throw TTSError.emptyAudio
            }
            try audioData.write(to: request.outputURL, options: .atomic)
            try verifyNonEmptyAudio(at: request.outputURL)

        case 401, 403:
            throw TTSError.unauthorized(http.statusCode, Self.extractErrorDetail(from: data))

        case 429:
            throw TTSError.rateLimited(Self.extractErrorDetail(from: data))

        default:
            throw TTSError.httpError(http.statusCode, Self.extractErrorDetail(from: data))
        }
    }

    static func extractErrorDetail(from data: Data?) -> String {
        guard let data, !data.isEmpty else { return "" }
        if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let errObj = json["error"] as? [String: Any],
               let msg = errObj["message"] as? String {
                return String(msg.trimmingCharacters(in: .whitespacesAndNewlines).prefix(160))
            }
            if let detail = json["detail"] as? String {
                return String(detail.trimmingCharacters(in: .whitespacesAndNewlines).prefix(160))
            }
            if let msg = json["message"] as? String {
                return String(msg.trimmingCharacters(in: .whitespacesAndNewlines).prefix(160))
            }
        }
        if let text = String(data: data, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
           !text.isEmpty {
            return String(text.prefix(160))
        }
        return ""
    }
}

// MARK: - Custom Command Provider

struct CommandTTSProvider: TTSProvider {
    let config: CommandProviderConfig
    let environment: [String: String]

    init(
        config: CommandProviderConfig,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) {
        self.config = config
        self.environment = environment
    }

    var audioFileExtension: String {
        let ext = config.outputExtension
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "."))
        return ext.isEmpty ? "mp3" : ext
    }

    func synthesize(request: TTSRequest, registry: CancellationRegistry, language: AppLanguage) throws {
        let hasArgv = (config.argv?.isEmpty == false)
        let trimmedShell = config.shellCommand?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let hasShell = !trimmedShell.isEmpty

        guard hasArgv || hasShell else {
            throw TTSError.invalidConfig("Configure either command.argv or command.shell_command")
        }

        let txtURL = request.outputURL.deletingPathExtension().appendingPathExtension("txt")
        try request.text.write(to: txtURL, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: txtURL) }

        let speedString = String(request.speed)
        var procEnv = environment
        procEnv["READPOP_TEXT_FILE"] = txtURL.path
        procEnv["READPOP_OUT_FILE"] = request.outputURL.path
        procEnv["READPOP_VOICE"] = request.voice
        procEnv["READPOP_SPEED"] = speedString
        procEnv["READPOP_RATE"] = request.rateString

        let executableURL: URL
        let arguments: [String]

        if hasArgv, let rawArgv = config.argv {
            let expanded = rawArgv.map { token -> String in
                token
                    .replacingOccurrences(of: "{text_file}", with: txtURL.path)
                    .replacingOccurrences(of: "{out_file}", with: request.outputURL.path)
                    .replacingOccurrences(of: "{voice}", with: request.voice)
                    .replacingOccurrences(of: "{speed}", with: speedString)
                    .replacingOccurrences(of: "{rate}", with: request.rateString)
            }
            guard let exeToken = expanded.first, !exeToken.isEmpty else {
                throw TTSError.invalidConfig("command.argv[0] is empty")
            }
            guard let resolvedExe = Self.resolveExecutable(exeToken, environment: procEnv) else {
                throw TTSError.binaryNotFound(exeToken)
            }
            executableURL = URL(fileURLWithPath: resolvedExe)
            arguments = Array(expanded.dropFirst())
        } else {
            executableURL = URL(fileURLWithPath: "/bin/sh")
            arguments = ["-c", trimmedShell]
        }

        let timeout = config.timeoutSeconds > 0 ? config.timeoutSeconds : 30.0
        let result = try runSubprocess(
            executableURL: executableURL,
            arguments: arguments,
            environment: procEnv,
            timeoutSeconds: timeout,
            registry: registry
        )

        if result.timedOut {
            throw TTSError.timeout(timeout)
        }
        if result.cancelled || result.terminationReason == .uncaughtSignal {
            throw TTSError.cancelled
        }
        guard result.status == 0 else {
            throw TTSError.commandFailed(result.status, SubprocessErrorParser.summarizeStderr(result.stderr))
        }
        try verifyNonEmptyAudio(at: request.outputURL)
    }

    static func resolveExecutable(
        _ nameOrPath: String,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> String? {
        if nameOrPath.contains("/") {
            let expanded = (nameOrPath as NSString).expandingTildeInPath
            return FileManager.default.isExecutableFile(atPath: expanded) ? expanded : nil
        }

        let pathValue = environment["PATH"] ?? "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"
        for dir in pathValue.split(separator: ":") {
            let candidate = "\(dir)/\(nameOrPath)"
            if FileManager.default.isExecutableFile(atPath: candidate) {
                return candidate
            }
        }
        return nil
    }
}

// MARK: - Provider Factory

enum TTSProviderFactory {
    static func makeProvider(for config: AppConfig) -> TTSProvider {
        switch config.provider.lowercased() {
        case "openai-compatible", "openai":
            return OpenAICompatibleTTSProvider(config: config.openaiCompatible ?? .defaults)
        case "command", "custom":
            return CommandTTSProvider(config: config.command ?? CommandProviderConfig())
        default:
            return EdgeTTSProvider(binaryPath: config.edgeTtsBin)
        }
    }
}
