import AppKit
import Darwin
import Foundation
import MachO

let readPopVersion = "0.3.0"

struct CLIDispatchPaths: Sendable {
    let pidFile: URL
    let payloadFile: URL

    static let `default` = CLIDispatchPaths(
        pidFile: URL(fileURLWithPath: "/tmp/readpop_app.pid"),
        payloadFile: URL(fileURLWithPath: "/tmp/readpop_payload.json")
    )
}

struct DispatchPayload: Codable, Equatable, Sendable {
    let text: String?
    let filePath: String?
    let openLibrary: Bool?
    let ts: Double?

    init(
        text: String? = nil,
        filePath: String? = nil,
        openLibrary: Bool? = nil,
        ts: Double? = nil
    ) {
        self.text = text
        self.filePath = filePath
        self.openLibrary = openLibrary
        self.ts = ts
    }
}

enum CLIDispatcher {
    static let bundleIdentifier = "io.readpop.macos"
    static let defaultServiceName = "ReadPop"
    static let clipboardServiceName = "ReadPop Clipboard"
    static let selectionServiceMessage = "handleReadSelection"
    static let clipboardServiceMessage = "handleReadClipboard"

    static var defaultAppBundleURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Applications/ReadPop.app")
    }

    private static let usageText = """
    ReadPop \(readPopVersion) — Native macOS floating TTS reader

    Usage:
      readpop [options] [file]
      echo "Hello world" | readpop
      readpop book.epub
      readpop --text "Hello world"
      readpop --clipboard
      readpop --library

    Options:
      --text <string>               Read the provided text directly
      --clipboard                   Read current clipboard text or file directly
      --library                     Open the ReadPop Library view
      --dispatch, --bg              Dispatch stdin or clipboard content to the floating reader
      --stop                        Stop playback and close the running ReadPop panel
      --doctor [--json]             Check binary, TTS backend, macOS Services, and shortcuts
      --bind-shortcut <key>         Bind global macOS Services shortcut (e.g. "control+s" or "control+shift+s")
        [--clipboard]               Target the ReadPop Clipboard Service instead of ReadPop
        [--force]                   Overwrite an existing shortcut conflict
      --unbind-shortcut             Remove ReadPop's macOS Services shortcut entry
        [--clipboard]               Target the ReadPop Clipboard Service instead of ReadPop
      --config                      Open ~/.config/readpop/config.json (creating it if needed)
      --config-path                 Print the config file path
      -v, --version                 Print version information
      -h, --help                    Show this help message
    """

    /// Handles CLI invocations synchronously and returns an exit status code.
    /// Returns `nil` when the binary should continue into GUI mode.
    static func runIfCLI(
        arguments: [String] = CommandLine.arguments,
        paths: CLIDispatchPaths = .default
    ) -> Int32? {
        let argv0 = arguments.first ?? ""
        let invokedName = URL(fileURLWithPath: argv0).lastPathComponent
        let args = Array(arguments.dropFirst())

        if args.contains("--gui") {
            return nil
        }

        // Immediate standalone commands
        if args.contains("--version") || args.contains("-v") {
            print("ReadPop \(readPopVersion)")
            return 0
        }
        if args.contains("--help") || args.contains("-h") {
            print(usageText)
            return 0
        }
        if args.contains("--config-path") {
            print(AppConfig.configURL.path)
            return 0
        }
        if args.contains("--config") {
            let url = AppConfig.ensureConfigFileExists()
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/open")
            proc.arguments = [url.path]
            do {
                try proc.run()
                proc.waitUntilExit()
                return proc.terminationStatus
            } catch {
                writeStderr("Error: failed to open \(url.path): \(error.localizedDescription)\n")
                return 1
            }
        }
        if args.contains("--stop") {
            stopRunning(paths: paths)
            return 0
        }
        if args.contains("--doctor") {
            let asJSON = args.contains("--json")
            return runDoctor(argv0: argv0, asJSON: asJSON)
        }
        if let bindIdx = args.firstIndex(of: "--bind-shortcut") {
            guard bindIdx + 1 < args.count else {
                writeStderr("Error: --bind-shortcut requires a key (e.g. \"control+s\" or \"control+shift+s\")\n")
                return 2
            }
            let rawKey = args[bindIdx + 1]
            let force = args.contains("--force")
            let targetService = args.contains("--clipboard") ? clipboardServiceName : defaultServiceName
            return bindServiceShortcut(serviceName: targetService, rawShortcut: rawKey, force: force)
        }
        if args.contains("--unbind-shortcut") {
            let targetService = args.contains("--clipboard") ? clipboardServiceName : defaultServiceName
            return unbindServiceShortcut(serviceName: targetService)
        }

        var explicitText: String?
        var explicitFilePath: String?
        var openLibrary = false
        var explicitDispatch = false
        var forceClipboard = false
        var unknownFlag: String?

        var i = 0
        while i < args.count {
            let arg = args[i]
            switch arg {
            case "--text":
                guard i + 1 < args.count else {
                    writeStderr("Error: --text requires a value\n")
                    return 2
                }
                explicitText = args[i + 1]
                i += 2
            case "--clipboard":
                forceClipboard = true
                explicitDispatch = true
                i += 1
            case "--library":
                openLibrary = true
                explicitDispatch = true
                i += 1
            case "--dispatch", "--bg":
                explicitDispatch = true
                i += 1
            default:
                if arg.hasPrefix("--text=") {
                    explicitText = String(arg.dropFirst("--text=".count))
                    i += 1
                } else if arg.hasPrefix("-psn_") {
                    // macOS LaunchServices process serial number flag
                    i += 1
                } else if arg.hasPrefix("-") {
                    unknownFlag = arg
                    i += 1
                } else {
                    if explicitFilePath == nil {
                        explicitFilePath = arg
                    }
                    i += 1
                }
            }
        }

        let isCLIBasename = (invokedName == "readpop")
        let shouldDispatch = isCLIBasename || explicitDispatch || explicitText != nil || openLibrary

        if let flag = unknownFlag, shouldDispatch {
            writeStderr("Unknown option: \(flag)\nTry 'readpop --help' for usage.\n")
            return 2
        }

        guard shouldDispatch else {
            return nil
        }

        let payload: DispatchPayload
        if openLibrary {
            payload = DispatchPayload(openLibrary: true, ts: Date().timeIntervalSince1970)
        } else if let explicitText {
            let trimmed = explicitText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return 0 }
            payload = DispatchPayload(text: trimmed, ts: Date().timeIntervalSince1970)
        } else if let explicitFilePath {
            let url = URL(fileURLWithPath: explicitFilePath).standardizedFileURL
            guard FileManager.default.fileExists(atPath: url.path) else {
                writeStderr("Error: file not found: \(explicitFilePath)\n")
                return 1
            }
            guard DocumentLoader.isSupportedFileURL(url) else {
                writeStderr("Error: unsupported file type: \(url.lastPathComponent)\n")
                return 1
            }
            payload = DispatchPayload(filePath: url.path, ts: Date().timeIntervalSince1970)
        } else if forceClipboard {
            let fileURLs = DocumentLoader.extractFileURLs(from: .general)
            if !fileURLs.isEmpty {
                guard let supported = fileURLs.first(where: { DocumentLoader.isSupportedFileURL($0) }) else {
                    return 0
                }
                payload = DispatchPayload(filePath: supported.path, ts: Date().timeIntervalSince1970)
            } else {
                let text = NSPasteboard.general.string(forType: .string)?
                    .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                guard !text.isEmpty else { return 0 }
                payload = DispatchPayload(text: text, ts: Date().timeIntervalSince1970)
            }
        } else {
            var collected = ""
            if isatty(STDIN_FILENO) == 0 {
                let data = FileHandle.standardInput.readDataToEndOfFile()
                collected = (String(data: data, encoding: .utf8) ?? "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
            }
            if !collected.isEmpty {
                payload = DispatchPayload(text: collected, ts: Date().timeIntervalSince1970)
            } else {
                let fileURLs = DocumentLoader.extractFileURLs(from: .general)
                if !fileURLs.isEmpty {
                    guard let supported = fileURLs.first(where: { DocumentLoader.isSupportedFileURL($0) }) else {
                        return 0
                    }
                    payload = DispatchPayload(filePath: supported.path, ts: Date().timeIntervalSince1970)
                } else {
                    let clip = NSPasteboard.general.string(forType: .string)?
                        .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    guard !clip.isEmpty else { return 0 }
                    payload = DispatchPayload(text: clip, ts: Date().timeIntervalSince1970)
                }
            }
        }

        do {
            try writePayloadAtomic(payload, to: paths.payloadFile)
        } catch {
            writeStderr("Error: failed to write payload: \(error.localizedDescription)\n")
            return 1
        }

        if let runningPID = readLivePID(from: paths.pidFile) {
            if kill(runningPID, SIGUSR1) == 0 {
                return 0
            }
            try? FileManager.default.removeItem(at: paths.pidFile)
        }

        let selfPath = resolveSelfExecutablePath(argv0: argv0)
        if spawnDetachedGUI(executablePath: selfPath) {
            return 0
        } else {
            writeStderr("Error: failed to launch ReadPop GUI at \(selfPath)\n")
            return 1
        }
    }

    // MARK: - IPC Helpers

    static func writePayloadAtomic(text: String, to payloadFile: URL) throws {
        try writePayloadAtomic(DispatchPayload(text: text, ts: Date().timeIntervalSince1970), to: payloadFile)
    }

    static func writePayloadAtomic(_ payload: DispatchPayload, to payloadFile: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes]
        let data = try encoder.encode(payload)

        let dir = payloadFile.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        let templatePath = dir.appendingPathComponent(".readpop_payload_XXXXXX").path
        var templateBytes = Array(templatePath.utf8CString)
        let fd = mkstemp(&templateBytes)
        guard fd >= 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }

        let tmpPath = templateBytes.withUnsafeBufferPointer { buf -> String in
            String(cString: buf.baseAddress!)
        }

        do {
            guard fchmod(fd, S_IRUSR | S_IWUSR) == 0 else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EACCES)
            }
            try data.withUnsafeBytes { rawBuf in
                guard let base = rawBuf.baseAddress else { return }
                var written = 0
                while written < rawBuf.count {
                    let n = Darwin.write(fd, base.advanced(by: written), rawBuf.count - written)
                    if n < 0 {
                        if errno == EINTR { continue }
                        throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                    }
                    written += n
                }
            }
            Darwin.close(fd)
            guard Darwin.rename(tmpPath, payloadFile.path) == 0 else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
        } catch {
            Darwin.close(fd)
            Darwin.unlink(tmpPath)
            throw error
        }
    }

    static func readLivePID(from pidFile: URL) -> pid_t? {
        guard FileManager.default.fileExists(atPath: pidFile.path) else {
            return nil
        }
        guard let raw = try? String(contentsOf: pidFile, encoding: .utf8),
              let pid = pid_t(raw.trimmingCharacters(in: .whitespacesAndNewlines)),
              pid > 0 else {
            try? FileManager.default.removeItem(at: pidFile)
            return nil
        }
        if kill(pid, 0) == 0 || errno == EPERM {
            return pid
        }
        try? FileManager.default.removeItem(at: pidFile)
        return nil
    }

    @discardableResult
    static func stopRunning(paths: CLIDispatchPaths = .default) -> Bool {
        guard let pid = readLivePID(from: paths.pidFile) else {
            return false
        }
        _ = kill(pid, SIGTERM)
        for _ in 0..<15 {
            if readLivePID(from: paths.pidFile) == nil {
                break
            }
            Thread.sleep(forTimeInterval: 0.05)
        }
        try? FileManager.default.removeItem(at: paths.pidFile)
        return true
    }

    static func resolveSelfExecutablePath(argv0: String) -> String {
        var size: UInt32 = 0
        _ = _NSGetExecutablePath(nil, &size)
        if size > 0 {
            var buffer = [CChar](repeating: 0, count: Int(size))
            if _NSGetExecutablePath(&buffer, &size) == 0 {
                let rawPath = buffer.withUnsafeBufferPointer { buf -> String in
                    String(cString: buf.baseAddress!)
                }
                return URL(fileURLWithPath: rawPath).resolvingSymlinksInPath().path
            }
        }
        if let bundlePath = Bundle.main.executableURL?.resolvingSymlinksInPath().path {
            return bundlePath
        }
        return URL(fileURLWithPath: argv0).resolvingSymlinksInPath().path
    }

    static func enclosingAppBundleURL(forExecutablePath executablePath: String) -> URL? {
        let url = URL(fileURLWithPath: executablePath).standardizedFileURL
        // Expected layout: .../ReadPop.app/Contents/MacOS/ReadPop
        let macOSDir = url.deletingLastPathComponent()
        let contentsDir = macOSDir.deletingLastPathComponent()
        let appDir = contentsDir.deletingLastPathComponent()
        if macOSDir.lastPathComponent == "MacOS",
           contentsDir.lastPathComponent == "Contents",
           appDir.pathExtension == "app" {
            return appDir
        }
        return nil
    }

    static func spawnDetachedGUI(executablePath: String) -> Bool {
        // Launch `.app` bundles via LaunchServices (`open -g -a`) so CLI launches share the exact
        // same single-instance process as native macOS NSServices and Finder Open With.
        if let appBundle = enclosingAppBundleURL(forExecutablePath: executablePath) {
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/open")
            proc.arguments = ["-g", "-a", appBundle.path, "--args", "--gui"]
            proc.standardInput = FileHandle.nullDevice
            proc.standardOutput = FileHandle.nullDevice
            proc.standardError = FileHandle.nullDevice
            if (try? proc.run()) != nil {
                proc.waitUntilExit()
                if proc.terminationStatus == 0 {
                    return true
                }
            }
        }

        var fileActions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&fileActions)
        defer { posix_spawn_file_actions_destroy(&fileActions) }

        posix_spawn_file_actions_addopen(&fileActions, STDIN_FILENO, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_addopen(&fileActions, STDOUT_FILENO, "/dev/null", O_WRONLY, 0)
        posix_spawn_file_actions_addopen(&fileActions, STDERR_FILENO, "/dev/null", O_WRONLY, 0)

        var attr: posix_spawnattr_t?
        posix_spawnattr_init(&attr)
        defer { posix_spawnattr_destroy(&attr) }

        let flags = Int16(POSIX_SPAWN_SETSID)
        posix_spawnattr_setflags(&attr, flags)

        let argvStrings = [executablePath, "--gui"]
        let envStrings = ProcessInfo.processInfo.environment.map { "\($0.key)=\($0.value)" }

        var cArgv = argvStrings.map { strdup($0) }
        cArgv.append(nil)
        defer {
            for ptr in cArgv { free(ptr) }
        }

        var cEnv = envStrings.map { strdup($0) }
        cEnv.append(nil)
        defer {
            for ptr in cEnv { free(ptr) }
        }

        var pid: pid_t = 0
        let status = posix_spawn(&pid, executablePath, &fileActions, &attr, &cArgv, &cEnv)
        return status == 0
    }

    // MARK: - Shortcut Binding & Doctor

    enum ShortcutNormalizationResult: Equatable, Sendable {
        case valid(String)
        case invalid(String)
    }

    static func normalizeShortcut(_ raw: String) -> ShortcutNormalizationResult {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return .invalid("Shortcut cannot be empty.")
        }

        var hasControl = false
        var hasOption = false
        var hasShift = false
        var hasCommand = false
        var keyChar: Character?

        if trimmed.contains("+") || trimmed.contains("-") {
            let parts = trimmed
                .lowercased()
                .split(whereSeparator: { $0 == "+" || $0 == "-" || $0 == " " })
                .map(String.init)
                .filter { !$0.isEmpty }
            for part in parts {
                switch part {
                case "ctrl", "control", "⌃": hasControl = true
                case "opt", "option", "alt", "⌥": hasOption = true
                case "shift", "⇧": hasShift = true
                case "cmd", "command", "⌘": hasCommand = true
                default:
                    guard part.count == 1, let ch = part.first, ch.isASCII, (ch.isLetter || ch.isNumber) else {
                        return .invalid("Unsupported shortcut token '\(part)'. Use e.g. \"^s\" or \"control+s\".")
                    }
                    keyChar = Character(String(ch).lowercased())
                }
            }
        } else {
            for ch in trimmed {
                switch ch {
                case "^", "⌃": hasControl = true
                case "~", "⌥": hasOption = true
                case "$", "⇧": hasShift = true
                case "@", "⌘": hasCommand = true
                default:
                    guard ch.isASCII, (ch.isLetter || ch.isNumber) else {
                        return .invalid("Unsupported shortcut character '\(ch)'. Use e.g. \"^s\" or \"control+s\".")
                    }
                    keyChar = Character(String(ch).lowercased())
                }
            }
        }

        guard let key = keyChar else {
            return .invalid("Shortcut must end with a letter or digit (e.g. \"^s\" or \"control+s\").")
        }
        guard hasControl || hasOption || hasShift || hasCommand else {
            return .invalid("Shortcut must include at least one modifier key (e.g. Control + S).")
        }
        if hasOption && !hasControl && !hasCommand && key.isLetter {
            return .invalid("Bare Option + Letter shortcuts are intercepted by macOS text inputs; use Control + S (\"^s\") instead.")
        }

        var canonical = ""
        if hasControl { canonical.append("^") }
        if hasOption { canonical.append("~") }
        if hasShift { canonical.append("$") }
        if hasCommand { canonical.append("@") }
        canonical.append(key)
        return .valid(canonical)
    }

    static func formatShortcutDisplay(_ keyEquiv: String) -> String {
        var names: [String] = []
        var symbols = ""
        var keyPart = ""
        for ch in keyEquiv {
            switch ch {
            case "^":
                names.append("Control")
                symbols.append("⌃")
            case "~":
                names.append("Option")
                symbols.append("⌥")
            case "$":
                names.append("Shift")
                symbols.append("⇧")
            case "@":
                names.append("Command")
                symbols.append("⌘")
            default:
                if ch.isASCII && ch.isUppercase && !symbols.contains("⇧") {
                    names.append("Shift")
                    symbols.append("⇧")
                }
                let upper = String(ch).uppercased()
                keyPart.append(upper)
                symbols.append(upper)
            }
        }
        if !keyPart.isEmpty {
            names.append(keyPart)
        }
        return "\(names.joined(separator: " + ")) (\(symbols))"
    }

    static func legacyWorkflowPBSKey(for serviceName: String) -> String {
        "(null) - \(serviceName) - runWorkflowAsService"
    }

    static func pbsServiceKey(for serviceName: String) -> String {
        if serviceName == defaultServiceName {
            return "\(bundleIdentifier) - \(defaultServiceName) - \(selectionServiceMessage)"
        }
        if serviceName == clipboardServiceName {
            return "\(bundleIdentifier) - \(clipboardServiceName) - \(clipboardServiceMessage)"
        }
        return legacyWorkflowPBSKey(for: serviceName)
    }

    @discardableResult
    static func bindServiceShortcut(
        serviceName: String,
        rawShortcut: String,
        force: Bool = false,
        servicesDir: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Services"),
        pbsSuite: String = "pbs",
        refreshPBS: Bool = true
    ) -> Int32 {
        let normalized: String
        switch normalizeShortcut(rawShortcut) {
        case .valid(let s):
            normalized = s
        case .invalid(let msg):
            writeStderr("Error: \(msg)\n")
            return 2
        }

        guard let defaults = UserDefaults(suiteName: pbsSuite) else {
            writeStderr("Error: unable to access macOS Services preferences (\(pbsSuite))\n")
            return 1
        }

        var status = defaults.dictionary(forKey: "NSServicesStatus") ?? [:]
        let targetKey = pbsServiceKey(for: serviceName)
        let legacyKey = legacyWorkflowPBSKey(for: serviceName)

        // Check for conflicts against currently installed workflows only (ignore stale deleted services and our own legacy key)
        let installedNames = installedWorkflowNames(in: servicesDir)
        if !force {
            for (existingKey, rawEntry) in status where existingKey != targetKey && existingKey != legacyKey {
                guard let dict = rawEntry as? [String: Any],
                      let existingShortcut = dict["key_equivalent"] as? String,
                      existingShortcut == normalized else { continue }
                if let otherName = workflowNameFromPBSKey(existingKey), installedNames.contains(otherName) {
                    print("Note: \(formatShortcutDisplay(normalized)) is already bound to installed service '\(otherName)'. Keeping existing binding (pass --force or choose another --shortcut).")
                    return 0
                }
            }
        }

        // Remove superseded legacy Automator workflow key if migrating to native app NSServices
        if legacyKey != targetKey {
            status.removeValue(forKey: legacyKey)
        }

        var entry = (status[targetKey] as? [String: Any]) ?? [:]
        entry["key_equivalent"] = normalized
        entry["enabled_context_menu"] = true
        entry["enabled_services_menu"] = true
        status[targetKey] = entry

        defaults.set(status, forKey: "NSServicesStatus")
        defaults.synchronize()

        if refreshPBS {
            flushAndUpdatePBS()
        }

        print("Bound \(formatShortcutDisplay(normalized)) to service '\(serviceName)'.")
        return 0
    }

    @discardableResult
    static func unbindServiceShortcut(
        serviceName: String,
        pbsSuite: String = "pbs",
        refreshPBS: Bool = true
    ) -> Int32 {
        guard let defaults = UserDefaults(suiteName: pbsSuite) else {
            return 0
        }
        var status = defaults.dictionary(forKey: "NSServicesStatus") ?? [:]
        let targetKey = pbsServiceKey(for: serviceName)
        let legacyKey = legacyWorkflowPBSKey(for: serviceName)
        let removedNative = status.removeValue(forKey: targetKey) != nil
        let removedLegacy = (legacyKey != targetKey) && (status.removeValue(forKey: legacyKey) != nil)
        if removedNative || removedLegacy {
            defaults.set(status, forKey: "NSServicesStatus")
            defaults.synchronize()
            if refreshPBS {
                flushAndUpdatePBS()
            }
        }
        return 0
    }

    struct DoctorServiceInfo: Codable, Equatable, Sendable {
        let name: String
        let path: String
        let shortcutRaw: String?
        let shortcutDisplay: String?
    }

    struct DoctorReport: Codable, Equatable, Sendable {
        let ready: Bool
        let version: String
        let binaryPath: String
        let binaryOK: Bool
        let configPath: String
        let configExists: Bool
        let provider: String
        let voice: String
        let speed: Double
        let language: String
        let backendOK: Bool
        let backendDetail: String
        let services: [DoctorServiceInfo]
        let hints: [String]
    }

    static func collectDoctorReport(
        argv0: String = CommandLine.arguments.first ?? "",
        configURL: URL? = nil,
        servicesDir: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Services"),
        appBundleURL: URL? = nil,
        pbsSuite: String = "pbs"
    ) -> DoctorReport {
        let binaryPath = resolveSelfExecutablePath(argv0: argv0)
        let binaryOK = FileManager.default.isExecutableFile(atPath: binaryPath)

        let resolvedConfigURL = configURL ?? AppConfig.configURL
        let configExists = FileManager.default.fileExists(atPath: resolvedConfigURL.path)
        let cfg = AppConfig.load(from: configURL)

        var backendOK = false
        var backendDetail = ""
        var hints: [String] = []

        switch cfg.provider.lowercased() {
        case "edge-tts", "edge":
            if FileManager.default.isExecutableFile(atPath: cfg.edgeTtsBin) {
                backendOK = true
                backendDetail = "edge-tts (\(cfg.edgeTtsBin))"
            } else {
                backendOK = false
                backendDetail = "edge-tts not found at \(cfg.edgeTtsBin)"
                hints.append("Install edge-tts: uv tool install edge-tts  (or: pipx install edge-tts)")
            }
        case "openai-compatible", "openai":
            let oai = cfg.openaiCompatible ?? .defaults
            let url = OpenAICompatibleTTSProvider.endpointURL(from: oai.baseURL)
            let secret = OpenAICompatibleConfig.resolveSecret(oai.apiKey)
            let isLocal = (url?.host == "127.0.0.1" || url?.host == "localhost")
            if url == nil {
                backendOK = false
                backendDetail = "invalid base_url: \(oai.baseURL)"
                hints.append("Set a valid openai_compatible.base_url in \(resolvedConfigURL.path)")
            } else if secret.isEmpty && !isLocal {
                backendOK = false
                backendDetail = "openai-compatible (\(url!.absoluteString)) missing API key (\(oai.apiKey))"
                hints.append("Export the API key referenced by openai_compatible.api_key (e.g. launchctl setenv OPENAI_API_KEY sk-...)")
            } else {
                backendOK = true
                backendDetail = "openai-compatible (\(url!.absoluteString), model=\(oai.model))"
            }
        case "command", "cmd":
            let cmd = cfg.command ?? CommandProviderConfig()
            if let argv = cmd.argv, let exe = argv.first, !exe.isEmpty {
                let exists = FileManager.default.isExecutableFile(atPath: exe) || !exe.contains("/")
                backendOK = exists
                backendDetail = exists ? "command argv (\(exe))" : "command binary not executable: \(exe)"
                if !exists {
                    hints.append("Ensure \(exe) exists and is executable (chmod +x)")
                }
            } else if let shell = cmd.shellCommand, !shell.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                backendOK = true
                backendDetail = "command shell_command"
            } else {
                backendOK = false
                backendDetail = "command provider has neither argv nor shell_command"
                hints.append("Configure command.argv or command.shell_command in \(resolvedConfigURL.path)")
            }
        default:
            backendOK = false
            backendDetail = "unknown provider '\(cfg.provider)'"
            hints.append("Use provider \"edge-tts\", \"openai-compatible\", or \"command\" in \(resolvedConfigURL.path)")
        }

        let pbsStatus = UserDefaults(suiteName: pbsSuite)?.dictionary(forKey: "NSServicesStatus") ?? [:]
        var foundServices: [DoctorServiceInfo] = []

        // 1. Check native NSServices declared in ReadPop.app/Contents/Info.plist
        let candidateApp = appBundleURL ?? enclosingAppBundleURL(forExecutablePath: binaryPath) ?? defaultAppBundleURL
        let appInfoURL = candidateApp.appendingPathComponent("Contents/Info.plist")
        if let data = try? Data(contentsOf: appInfoURL),
           let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
           let bundleID = plist["CFBundleIdentifier"] as? String,
           let services = plist["NSServices"] as? [[String: Any]] {
            for svc in services {
                guard let menu = svc["NSMenuItem"] as? [String: Any],
                      let title = menu["default"] as? String, !title.isEmpty,
                      let message = svc["NSMessage"] as? String, !message.isEmpty else { continue }
                let pbsKey = "\(bundleID) - \(title) - \(message)"
                let rawKey = (pbsStatus[pbsKey] as? [String: Any])?["key_equivalent"] as? String
                foundServices.append(DoctorServiceInfo(
                    name: title,
                    path: candidateApp.path,
                    shortcutRaw: rawKey,
                    shortcutDisplay: rawKey.map(formatShortcutDisplay)
                ))
            }
        }

        // 2. Fallback to legacy Automator .workflow services if native NSServices weren't found
        if foundServices.isEmpty,
           let items = try? FileManager.default.contentsOfDirectory(at: servicesDir, includingPropertiesForKeys: nil) {
            for item in items.sorted(by: { $0.lastPathComponent < $1.lastPathComponent })
            where item.pathExtension == "workflow" {
                let wflowURL = item.appendingPathComponent("Contents/document.wflow")
                guard let content = try? String(contentsOf: wflowURL, encoding: .utf8),
                      content.contains("readpop") else {
                    continue
                }
                let serviceName = serviceDisplayName(for: item)
                let pbsKey = pbsServiceKey(for: serviceName)
                let legacyKey = legacyWorkflowPBSKey(for: serviceName)
                let rawKey = ((pbsStatus[pbsKey] as? [String: Any])?["key_equivalent"] as? String)
                    ?? ((pbsStatus[legacyKey] as? [String: Any])?["key_equivalent"] as? String)
                foundServices.append(DoctorServiceInfo(
                    name: serviceName,
                    path: item.path,
                    shortcutRaw: rawKey,
                    shortcutDisplay: rawKey.map(formatShortcutDisplay)
                ))
            }
        }

        if foundServices.isEmpty {
            hints.append("Install ReadPop.app and macOS Services: ./scripts/install.sh")
        } else {
            for svc in foundServices where svc.shortcutRaw == nil {
                if svc.name == clipboardServiceName {
                    hints.append("Bind clipboard shortcut: readpop --bind-shortcut \"control+shift+s\" --clipboard")
                } else {
                    hints.append("Bind global shortcut: readpop --bind-shortcut \"control+s\"")
                }
            }
        }

        let ready = binaryOK && backendOK
        return DoctorReport(
            ready: ready,
            version: readPopVersion,
            binaryPath: binaryPath,
            binaryOK: binaryOK,
            configPath: resolvedConfigURL.path,
            configExists: configExists,
            provider: cfg.provider,
            voice: cfg.voice,
            speed: cfg.speed,
            language: cfg.language,
            backendOK: backendOK,
            backendDetail: backendDetail,
            services: foundServices,
            hints: hints
        )
    }

    static func runDoctor(argv0: String, asJSON: Bool) -> Int32 {
        let report = collectDoctorReport(argv0: argv0)
        if asJSON {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            if let data = try? encoder.encode(report), let str = String(data: data, encoding: .utf8) {
                print(str)
            }
            return report.ready ? 0 : 1
        }

        print("ReadPop \(report.version) Doctor")
        print("\(report.binaryOK ? "✓" : "✗") Binary:   \(report.binaryPath)")
        let cfgNote = report.configExists ? "" : " (using defaults)"
        print("✓ Config:   \(report.configPath)\(cfgNote)")
        print("            provider=\(report.provider), voice=\(report.voice), speed=\(report.speed)x, language=\(report.language)")
        print("\(report.backendOK ? "✓" : "✗") Backend:  \(report.backendDetail)")

        if report.services.isEmpty {
            print("! Service:  not registered (run ./scripts/install.sh)")
        } else {
            for svc in report.services {
                let sc = svc.shortcutDisplay ?? "not bound"
                let mark = svc.shortcutRaw != nil ? "✓" : "!"
                print("\(mark) Service:  \(svc.name) (\(sc))")
            }
        }

        if !report.hints.isEmpty {
            print("")
            print("Next steps:")
            for hint in report.hints {
                print("  • \(hint)")
            }
        } else {
            let primaryShortcut = report.services.first(where: { $0.name == defaultServiceName })?.shortcutDisplay
                ?? report.services.first?.shortcutDisplay
                ?? "Control + S (⌃S)"
            let clipShortcut = report.services.first(where: { $0.name == clipboardServiceName })?.shortcutDisplay
            print("")
            if let clipShortcut {
                print("Ready! Select text or a file and press \(primaryShortcut), or copy text/file and press \(clipShortcut).")
            } else {
                print("Ready! Select any text or file and press \(primaryShortcut), or test via:")
                print("  readpop --text \"Hello from ReadPop.\"")
            }
        }
        return report.ready ? 0 : 1
    }

    private static func installedWorkflowNames(in servicesDir: URL) -> Set<String> {
        guard let items = try? FileManager.default.contentsOfDirectory(at: servicesDir, includingPropertiesForKeys: nil) else {
            return []
        }
        var names: Set<String> = []
        for item in items where item.pathExtension == "workflow" {
            names.insert(serviceDisplayName(for: item))
        }
        return names
    }

    private static func serviceDisplayName(for workflowURL: URL) -> String {
        let infoURL = workflowURL.appendingPathComponent("Contents/Info.plist")
        if let data = try? Data(contentsOf: infoURL),
           let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
           let services = plist["NSServices"] as? [[String: Any]],
           let menuItem = services.first?["NSMenuItem"] as? [String: Any],
           let title = menuItem["default"] as? String,
           !title.isEmpty {
            return title
        }
        return workflowURL.deletingPathExtension().lastPathComponent
    }

    private static func workflowNameFromPBSKey(_ key: String) -> String? {
        let prefix = "(null) - "
        let suffix = " - runWorkflowAsService"
        guard key.hasPrefix(prefix), key.hasSuffix(suffix) else { return nil }
        let start = key.index(key.startIndex, offsetBy: prefix.count)
        let end = key.index(key.endIndex, offsetBy: -suffix.count)
        guard start < end else { return nil }
        return String(key[start..<end])
    }

    private static func flushAndUpdatePBS() {
        let pbs = "/System/Library/CoreServices/pbs"
        guard FileManager.default.isExecutableFile(atPath: pbs) else { return }
        for arg in ["-flush", "-update"] {
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: pbs)
            proc.arguments = [arg]
            proc.standardOutput = FileHandle.nullDevice
            proc.standardError = FileHandle.nullDevice
            try? proc.run()
            proc.waitUntilExit()
        }
    }

    private static func writeStderr(_ message: String) {
        if let data = message.data(using: .utf8) {
            try? FileHandle.standardError.write(contentsOf: data)
        }
    }
}
