import AVFoundation
import Darwin
import Foundation

// MARK: - Minimal Test Harness (Swift 6 Strict Concurrency Clean)

struct TestFailure: Error, CustomStringConvertible {
    let message: String
    let file: StaticString
    let line: UInt

    var description: String {
        "\(file):\(line): \(message)"
    }
}

func expect(
    _ condition: @autoclosure () -> Bool,
    _ message: @autoclosure () -> String = "Condition failed",
    file: StaticString = #filePath,
    line: UInt = #line
) throws {
    if !condition() {
        throw TestFailure(message: message(), file: file, line: line)
    }
}

func expectEqual<T: Equatable>(
    _ actual: T,
    _ expected: T,
    _ message: @autoclosure () -> String = "",
    file: StaticString = #filePath,
    line: UInt = #line
) throws {
    if actual != expected {
        let extra = message()
        let prefix = extra.isEmpty ? "" : "\(extra): "
        throw TestFailure(
            message: "\(prefix)expected \(expected), got \(actual)",
            file: file,
            line: line
        )
    }
}

func expectApproxEqual(
    _ actual: Double,
    _ expected: Double,
    accuracy: Double = 1e-9,
    _ message: @autoclosure () -> String = "",
    file: StaticString = #filePath,
    line: UInt = #line
) throws {
    if abs(actual - expected) > accuracy {
        let extra = message()
        let prefix = extra.isEmpty ? "" : "\(extra): "
        throw TestFailure(
            message: "\(prefix)expected \(expected) (±\(accuracy)), got \(actual)",
            file: file,
            line: line
        )
    }
}

func expectNil<T>(
    _ value: T?,
    _ message: @autoclosure () -> String = "Expected nil",
    file: StaticString = #filePath,
    line: UInt = #line
) throws {
    if let value {
        throw TestFailure(message: "\(message()), got \(value)", file: file, line: line)
    }
}

func expectNotNil<T>(
    _ value: T?,
    _ message: @autoclosure () -> String = "Expected non-nil value",
    file: StaticString = #filePath,
    line: UInt = #line
) throws -> T {
    guard let value else {
        throw TestFailure(message: message(), file: file, line: line)
    }
    return value
}

@MainActor
final class TestRunner {
    private(set) var passed = 0
    private(set) var failed = 0

    func run(_ name: String, _ body: @escaping @Sendable () async throws -> Void) async {
        let start = Date()
        do {
            try await Task.detached(priority: .userInitiated) {
                try await body()
            }.value
            let ms = Int(Date().timeIntervalSince(start) * 1000)
            passed += 1
            print("  ✓ \(name) (\(ms)ms)")
        } catch {
            failed += 1
            print("  ✗ \(name)")
            print("      \(error)")
        }
    }

    func runOnMain(_ name: String, _ body: @MainActor () async throws -> Void) async {
        let start = Date()
        do {
            try await body()
            let ms = Int(Date().timeIntervalSince(start) * 1000)
            passed += 1
            print("  ✓ \(name) (\(ms)ms)")
        } catch {
            failed += 1
            print("  ✗ \(name)")
            print("      \(error)")
        }
    }
}

// MARK: - Helpers

func withTempDir<T>(
    _ prefix: String = "readpop_test",
    isolation: isolated (any Actor)? = #isolation,
    _ body: (URL) async throws -> T
) async throws -> T {
    let dir = FileManager.default.temporaryDirectory
        .appendingPathComponent("\(prefix)_\(UUID().uuidString.prefix(8))", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer {
        try? FileManager.default.removeItem(at: dir)
    }
    return try await body(dir)
}

/// Build a valid 16-bit mono PCM WAV in memory so AVAudioPlayer can decode it offline.
func makeSilentWAV(durationSeconds: Double = 0.3, sampleRate: UInt32 = 16_000) -> Data {
    let numChannels: UInt16 = 1
    let bitsPerSample: UInt16 = 16
    let numSamples = UInt32(max(1, Int(Double(sampleRate) * durationSeconds)))
    let blockAlign = numChannels * (bitsPerSample / 8)
    let byteRate = sampleRate * UInt32(blockAlign)
    let dataSize = numSamples * UInt32(blockAlign)
    let riffSize = 36 + dataSize

    var data = Data()
    data.reserveCapacity(Int(44 + dataSize))

    func appendASCII(_ str: String) {
        data.append(contentsOf: str.utf8)
    }
    func appendLE(_ value: UInt16) {
        var v = value.littleEndian
        withUnsafeBytes(of: &v) { data.append(contentsOf: $0) }
    }
    func appendLE(_ value: UInt32) {
        var v = value.littleEndian
        withUnsafeBytes(of: &v) { data.append(contentsOf: $0) }
    }

    appendASCII("RIFF")
    appendLE(riffSize)
    appendASCII("WAVE")
    appendASCII("fmt ")
    appendLE(UInt32(16))
    appendLE(UInt16(1))
    appendLE(numChannels)
    appendLE(sampleRate)
    appendLE(byteRate)
    appendLE(blockAlign)
    appendLE(bitsPerSample)
    appendASCII("data")
    appendLE(dataSize)
    data.append(Data(count: Int(dataSize)))
    return data
}

struct MockRequestRecord {
    let path: String
    let authorization: String?
    let contentType: String?
    let body: [String: Any]
}

func fetchLastMockRequest(baseURL: String, session: URLSession) async throws -> MockRequestRecord {
    let url = try expectNotNil(URL(string: "\(baseURL)/_last_request"), "Invalid mock URL")
    let (data, response) = try await session.data(from: url)
    let http = try expectNotNil(response as? HTTPURLResponse, "Expected HTTPURLResponse")
    try expectEqual(http.statusCode, 200, "/_last_request status")
    let obj = try expectNotNil(
        try JSONSerialization.jsonObject(with: data) as? [String: Any],
        "Expected JSON object from /_last_request"
    )
    let path = obj["path"] as? String ?? ""
    let auth = obj["authorization"] as? String
    let contentType = obj["content_type"] as? String
    let body = obj["body"] as? [String: Any] ?? [:]
    return MockRequestRecord(path: path, authorization: auth, contentType: contentType, body: body)
}

@MainActor
func waitUntil(
    timeout: TimeInterval = 3.0,
    pollIntervalNanoseconds: UInt64 = 15_000_000,
    condition: @MainActor () -> Bool
) async -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        if condition() {
            return true
        }
        try? await Task.sleep(nanoseconds: pollIntervalNanoseconds)
    }
    return condition()
}

// MARK: - Controllable Mock TTSProvider for TTSEngine Tests

private final class SignalCancelHandle: CancellableHandle, @unchecked Sendable {
    private let lock = NSLock()
    private var _wasCancelled = false
    private let semaphore = DispatchSemaphore(value: 0)

    var wasCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return _wasCancelled
    }

    func cancel() {
        lock.lock()
        let already = _wasCancelled
        _wasCancelled = true
        lock.unlock()
        if !already {
            semaphore.signal()
        }
    }

    /// Wait up to `seconds` or until cancelled. Returns `true` if cancelled.
    func waitOrCancel(seconds: TimeInterval) -> Bool {
        if wasCancelled { return true }
        _ = semaphore.wait(timeout: .now() + seconds)
        return wasCancelled
    }
}

private enum MockOutcome: Sendable {
    case succeedWAV(delaySeconds: TimeInterval)
    case fail(TTSError, delaySeconds: TimeInterval)
}

private final class MockTTSProvider: TTSProvider, @unchecked Sendable {
    let audioFileExtension = "wav"
    let maxSynthesisSpeed: Double

    private let lock = NSLock()
    private var outcomes: [MockOutcome]
    private let defaultOutcome: MockOutcome
    private let wavData: Data

    private var _attemptCount = 0
    private var _cancelledCount = 0
    private var _activeCount = 0
    private var _synthesizedTexts: [String] = []
    private var _synthesizedRates: [String] = []

    init(
        outcomes: [MockOutcome] = [],
        defaultOutcome: MockOutcome = .succeedWAV(delaySeconds: 0.0),
        wavDuration: Double = 0.35,
        maxSynthesisSpeed: Double = 4.0
    ) {
        self.outcomes = outcomes
        self.defaultOutcome = defaultOutcome
        self.wavData = makeSilentWAV(durationSeconds: wavDuration)
        self.maxSynthesisSpeed = maxSynthesisSpeed
    }

    var attemptCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return _attemptCount
    }

    var cancelledCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return _cancelledCount
    }

    var activeCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return _activeCount
    }

    var synthesizedTexts: [String] {
        lock.lock()
        defer { lock.unlock() }
        return _synthesizedTexts
    }

    var synthesizedRates: [String] {
        lock.lock()
        defer { lock.unlock() }
        return _synthesizedRates
    }

    func synthesize(request: TTSRequest, registry: CancellationRegistry, language: AppLanguage) throws {
        let outcome: MockOutcome
        lock.lock()
        _attemptCount += 1
        _activeCount += 1
        _synthesizedTexts.append(request.text)
        _synthesizedRates.append(request.rateString)
        if !outcomes.isEmpty {
            outcome = outcomes.removeFirst()
        } else {
            outcome = defaultOutcome
        }
        lock.unlock()

        defer {
            lock.lock()
            _activeCount -= 1
            lock.unlock()
        }

        let token = UUID()
        let handle = SignalCancelHandle()
        registry.register(token, handle: handle)
        defer { registry.unregister(token) }

        switch outcome {
        case .succeedWAV(let delay):
            if delay > 0, handle.waitOrCancel(seconds: delay) {
                lock.lock()
                _cancelledCount += 1
                lock.unlock()
                throw TTSError.cancelled
            }
            if handle.wasCancelled {
                lock.lock()
                _cancelledCount += 1
                lock.unlock()
                throw TTSError.cancelled
            }
            try wavData.write(to: request.outputURL, options: .atomic)

        case .fail(let error, let delay):
            if delay > 0, handle.waitOrCancel(seconds: delay) {
                lock.lock()
                _cancelledCount += 1
                lock.unlock()
                throw TTSError.cancelled
            }
            throw error
        }
    }
}

// MARK: - Main Entry Point

@main
@MainActor
enum ReadPopUnitTests {
    static func main() async {
        let runner = TestRunner()
        let overallStart = Date()

        print("== ReadPop v\(readPopVersion) Unit & Integration Tests ==")

        print("\n[1/9] Localization (L10n)")
        await runLocalizationTests(runner)

        print("\n[2/9] Config (AppConfig)")
        await runConfigTests(runner)

        print("\n[3/9] TextSegmenter")
        await runTextSegmenterTests(runner)

        print("\n[4/9] OpenAICompatibleTTSProvider (Local Loopback HTTP)")
        await runOpenAIProviderTests(runner)

        print("\n[5/9] CommandTTSProvider")
        await runCommandProviderTests(runner)

        print("\n[6/9] TTSEngine State Machine, Retry & Zero-Leak Audit")
        await runTTSEngineTests(runner)

        print("\n[7/9] CLIDispatcher")
        await runCLIDispatcherTests(runner)

        print("\n[8/9] Document Engine (ZIP, EPUB, Markdown, DocumentLoader)")
        await runDocumentEngineTests(runner)

        print("\n[9/9] LibraryStore, ReadingSession & Cache Eviction")
        await runLibraryAndSessionTests(runner)

        let totalMs = Int(Date().timeIntervalSince(overallStart) * 1000)
        print("\nSummary: \(runner.passed) passed, \(runner.failed) failed (\(totalMs)ms)")
        if runner.failed > 0 {
            exit(1)
        }
    }

    // MARK: - 1. Localization

    static func runLocalizationTests(_ runner: TestRunner) async {
        await runner.run("L10n auto resolution and explicit overrides across all 8 languages") {
            try expectEqual(L10n.resolve(preference: "auto", preferredLanguages: ["zh-Hans-CN"]), .zhHans)
            try expectEqual(L10n.resolve(preference: "auto", preferredLanguages: ["zh-Hant-TW"]), .zhHant)
            try expectEqual(L10n.resolve(preference: "auto", preferredLanguages: ["zh-HK"]), .zhHant)
            try expectEqual(L10n.resolve(preference: "auto", preferredLanguages: ["en-US"]), .en)
            try expectEqual(L10n.resolve(preference: "auto", preferredLanguages: ["ja-JP"]), .ja)
            try expectEqual(L10n.resolve(preference: "auto", preferredLanguages: ["ko-KR"]), .ko)
            try expectEqual(L10n.resolve(preference: "auto", preferredLanguages: ["es-ES"]), .es)
            try expectEqual(L10n.resolve(preference: "auto", preferredLanguages: ["fr-FR"]), .fr)
            try expectEqual(L10n.resolve(preference: "auto", preferredLanguages: ["de-DE"]), .de)
            try expectEqual(L10n.resolve(preference: "auto", preferredLanguages: ["pt-BR"]), .en)
            try expectEqual(L10n.resolve(preference: "", preferredLanguages: ["zh-Hant-TW"]), .zhHant)
            try expectEqual(L10n.resolve(preference: "en", preferredLanguages: ["zh-Hans-CN"]), .en)
            try expectEqual(L10n.resolve(preference: "zh-Hans", preferredLanguages: ["en-US"]), .zhHans)
            try expectEqual(L10n.resolve(preference: "  ZH-CN ", preferredLanguages: ["en-US"]), .zhHans)
            try expectEqual(L10n.resolve(preference: "ja", preferredLanguages: ["en-US"]), .ja)
            try expectEqual(L10n(preference: "en", preferredLanguages: ["zh-Hans-CN"]).language, .en)
            try expectEqual(L10n(preference: "zh-Hans", preferredLanguages: ["en-US"]).language, .zhHans)
        }

        await runner.run("L10n non-empty strings & unified voices across all 8 languages") {
            let en = L10n(language: .en)
            let zh = L10n(language: .zhHans)

            for lang in AppLanguage.allCases {
                let loc = L10n(language: lang)
                let strings: [String] = [
                    lang.nativeName,
                    loc.buffering,
                    loc.paused,
                    loc.finished(count: 1),
                    loc.finished(count: 5),
                    loc.wordCount(1),
                    loc.wordCount(1280),
                    loc.selectedWordCount(selected: 12, total: 1280),
                    loc.documentStatsTooltip(words: 1280, characters: 1450, sentences: 18),
                    loc.retry,
                    loc.pinTooltip,
                    loc.pinnedTooltip,
                    loc.unpinnedTooltip,
                    loc.moreOptionsTooltip,
                    loc.menuFontSize,
                    loc.menuFontLarger,
                    loc.menuFontSmaller,
                    loc.menuLanguage,
                    loc.menuLanguageAuto,
                    loc.menuOpenConfig,
                    loc.menuFontSizeLabel(12),
                    loc.menuFontSizeLabel(14),
                    loc.menuFontSizeLabel(16),
                    loc.menuFontSizeLabel(18),
                    loc.menuFontSizeLabel(20),
                    loc.menuFontSizeLabel(28),
                    loc.closeTooltip,
                    loc.prevSentenceTooltip,
                    loc.nextSentenceTooltip,
                    loc.playPauseTooltip,
                    loc.playAccessibility,
                    loc.pauseAccessibility,
                    loc.speedTooltip,
                    loc.voiceTooltip,
                    loc.errorBinaryNotFound("/missing/bin"),
                    loc.errorUnauthorized(statusCode: 401, detail: "bad key"),
                    loc.errorUnauthorized(statusCode: 401, detail: ""),
                    loc.errorRateLimited(detail: "slow down"),
                    loc.errorRateLimited(detail: ""),
                    loc.errorHTTP(statusCode: 500, detail: "boom"),
                    loc.errorHTTP(statusCode: 500, detail: ""),
                    loc.errorNetwork("offline"),
                    loc.errorInvalidURL("bad://url"),
                    loc.errorInvalidConfig("missing argv"),
                    loc.errorCommandFailed(code: 2, detail: "err"),
                    loc.errorCommandFailed(code: 2, detail: ""),
                    loc.errorTimeout(12.0),
                    loc.errorEmptyAudio,
                    loc.errorCancelled,
                    loc.errorPlaybackFailed("decode error"),
                ]
                for s in strings {
                    try expect(!s.isEmpty, "Localized string must not be empty for \(loc.language)")
                }
                try expectEqual(loc.edgeVoiceOptions, curatedEdgeVoices)
                let defaultVoice = AppConfig.defaultVoice(for: lang)
                try expect(
                    curatedEdgeVoices.contains(where: { $0.id == defaultVoice }),
                    "Default voice \(defaultVoice) for \(lang) must be in curatedEdgeVoices"
                )
            }

            try expect(en.buffering != zh.buffering, "en and zh-Hans buffering strings should differ")
            try expect(en.finished(count: 1).contains("1 sentence"), "Singular English phrasing")
            try expect(en.finished(count: 3).contains("3 sentences"), "Plural English phrasing")
            try expect(zh.finished(count: 3).contains("3 句"), "Chinese count phrasing")
        }
    }

    // MARK: - 2. Config

    static func runConfigTests(_ runner: TestRunner) async {
        await runner.run("AppConfig locale-aware defaults for en vs zh-Hans") {
            let enCfg = AppConfig.defaults(language: .en)
            let zhCfg = AppConfig.defaults(language: .zhHans)

            try expectEqual(enCfg.provider, "edge-tts")
            try expectEqual(enCfg.voice, "en-US-EmmaMultilingualNeural")
            try expectEqual(zhCfg.voice, "zh-CN-YunxiNeural")
            try expectEqual(enCfg.speed, 1.0)
            try expectEqual(enCfg.rate, "+0%")
            try expectEqual(enCfg.fontSize, 16.0)
            try expectEqual(enCfg.alwaysOnTop, true)
            try expectEqual(enCfg.language, "auto")
        }

        await runner.run("AppConfig rateString and speedFromRate roundtrips") {
            let expectedRates = ["-50%", "-25%", "+0%", "+25%", "+50%", "+75%", "+100%", "+125%", "+150%", "+175%", "+200%"]
            try expectEqual(availableSpeeds, [0.5, 0.75, 1.0, 1.25, 1.5, 1.75, 2.0, 2.25, 2.5, 2.75, 3.0])

            for (speed, expectedRate) in zip(availableSpeeds, expectedRates) {
                let rate = AppConfig.rateString(forSpeed: speed)
                try expectEqual(rate, expectedRate, "rateString for \(speed)")
                let parsed = try expectNotNil(AppConfig.speedFromRate(rate), "speedFromRate(\(rate))")
                try expectApproxEqual(parsed, speed, "roundtrip speed \(speed)")
            }

            try expectEqual(AppConfig.speedFromRate("-95%"), 0.5, "Clamp lower bound")
            try expectEqual(AppConfig.speedFromRate("+450%"), 4.0, "Clamp upper bound")
            try expectEqual(EdgeTTSProvider(binaryPath: "/usr/bin/true").maxSynthesisSpeed, 2.0, "EdgeTTS caps synthesis rate at 2.0x")
            try expectEqual(OpenAICompatibleTTSProvider(config: .defaults).maxSynthesisSpeed, 4.0, "OpenAI supports up to 4.0x")
            try expectNil(AppConfig.speedFromRate("100"), "Missing % suffix")
            try expectNil(AppConfig.speedFromRate("fast%"), "Non-numeric rate")
        }

        await runner.run("OpenAICompatibleConfig.resolveSecret") {
            let env = ["MY_KEY": "sk-secret-value", "SPACED_KEY": "  sk-trimmed  "]
            try expectEqual(
                OpenAICompatibleConfig.resolveSecret("env:MY_KEY", environment: env),
                "sk-secret-value"
            )
            try expectEqual(
                OpenAICompatibleConfig.resolveSecret("  env: SPACED_KEY ", environment: env),
                "sk-trimmed"
            )
            try expectEqual(
                OpenAICompatibleConfig.resolveSecret("env:MISSING_KEY", environment: env),
                ""
            )
            try expectEqual(
                OpenAICompatibleConfig.resolveSecret("env:", environment: env),
                ""
            )
            try expectEqual(
                OpenAICompatibleConfig.resolveSecret("sk-literal-123", environment: env),
                "sk-literal-123"
            )
        }

        await runner.run("AppConfig save/load roundtrip across providers & legacy rate JSON") {
            try await withTempDir("readpop_cfg") { dir in
                // 1. edge-tts roundtrip
                let edgeURL = dir.appendingPathComponent("edge.json")
                var edgeCfg = AppConfig.defaults(language: .zhHans)
                edgeCfg.voice = "zh-CN-XiaoxiaoNeural"
                edgeCfg.speed = 1.75
                edgeCfg.fontSize = 22.0
                edgeCfg.alwaysOnTop = false
                edgeCfg.language = "zh-Hans"
                edgeCfg.edgeTtsBin = "/opt/custom/bin/edge-tts"
                edgeCfg.save(to: edgeURL)
                let savedEdgeJSON = try String(contentsOf: edgeURL, encoding: .utf8)
                try expect(!savedEdgeJSON.contains("\"rate\""), "Saved config.json should not write redundant 'rate' key")

                let loadedEdge = AppConfig.load(from: edgeURL)
                try expectEqual(loadedEdge.provider, "edge-tts")
                try expectEqual(loadedEdge.voice, "zh-CN-XiaoxiaoNeural")
                try expectEqual(loadedEdge.speed, 1.75)
                try expectEqual(loadedEdge.rate, "+75%")
                try expectEqual(loadedEdge.fontSize, 22.0)
                try expectEqual(loadedEdge.alwaysOnTop, false)
                try expectEqual(loadedEdge.language, "zh-Hans")
                try expectEqual(loadedEdge.edgeTtsBin, "/opt/custom/bin/edge-tts")

                try Data(#"{"speed":1,"rate":"+100%"}"#.utf8).write(to: edgeURL)
                try expectEqual(AppConfig.load(from: edgeURL).speed, 1.0)
                try Data(#"{"speed":true,"rate":"+100%"}"#.utf8).write(to: edgeURL)
                try expectEqual(AppConfig.load(from: edgeURL).speed, 2.0)

                // 2. openai-compatible roundtrip
                let oaiURL = dir.appendingPathComponent("openai.json")
                var oaiCfg = AppConfig.defaults(language: .en)
                oaiCfg.provider = "openai-compatible"
                oaiCfg.voice = "nova"
                oaiCfg.speed = 1.25
                oaiCfg.language = "en"
                oaiCfg.openaiCompatible = OpenAICompatibleConfig(
                    baseURL: "http://127.0.0.1:8880/v1",
                    apiKey: "env:LOCAL_TTS_KEY",
                    model: "kokoro",
                    responseFormat: "wav",
                    timeoutSeconds: 18.0,
                    voices: ["af_bella", "nova"]
                )
                oaiCfg.save(to: oaiURL)

                let loadedOAI = AppConfig.load(from: oaiURL)
                try expectEqual(loadedOAI.provider, "openai-compatible")
                try expectEqual(loadedOAI.voice, "nova")
                try expectEqual(loadedOAI.speed, 1.25)
                try expectEqual(loadedOAI.openaiCompatible, oaiCfg.openaiCompatible)

                // 3. command provider roundtrip
                let cmdURL = dir.appendingPathComponent("command.json")
                var cmdCfg = AppConfig.defaults(language: .en)
                cmdCfg.provider = "command"
                cmdCfg.voice = "piper-en"
                cmdCfg.speed = 1.5
                cmdCfg.command = CommandProviderConfig(
                    argv: ["/usr/local/bin/piper", "--model", "{voice}", "--output_file", "{out_file}"],
                    shellCommand: nil,
                    outputExtension: ".wav",
                    timeoutSeconds: 15.0,
                    voices: ["piper-en", "piper-zh"]
                )
                cmdCfg.save(to: cmdURL)

                let loadedCmd = AppConfig.load(from: cmdURL)
                try expectEqual(loadedCmd.provider, "command")
                try expectEqual(loadedCmd.voice, "piper-en")
                try expectEqual(loadedCmd.command?.outputExtension, "wav")
                try expectEqual(loadedCmd.command?.argv, cmdCfg.command?.argv)
                try expectEqual(loadedCmd.command?.voices, ["piper-en", "piper-zh"])

                // 4. Legacy rate-only JSON backward compatibility (no "speed" field)
                let legacyURL = dir.appendingPathComponent("legacy.json")
                let legacyJSON = """
                {
                    "voice": "zh-CN-YunjianNeural",
                    "rate": "+75%",
                    "font_size": 18,
                    "always_on_top": false
                }
                """
                try legacyJSON.write(to: legacyURL, atomically: true, encoding: .utf8)

                let loadedLegacy = AppConfig.load(from: legacyURL)
                try expectEqual(loadedLegacy.provider, "edge-tts")
                try expectEqual(loadedLegacy.voice, "zh-CN-YunjianNeural")
                try expectApproxEqual(loadedLegacy.speed, 1.75)
                try expectEqual(loadedLegacy.rate, "+75%")
                try expectEqual(loadedLegacy.fontSize, 18.0)
                try expectEqual(loadedLegacy.alwaysOnTop, false)

                // 5. ensureConfigFileExists creates file when missing
                let freshURL = dir.appendingPathComponent("nested/config.json")
                let createdURL = AppConfig.ensureConfigFileExists(at: freshURL)
                try expectEqual(createdURL, freshURL)
                try expect(FileManager.default.fileExists(atPath: freshURL.path))
            }
        }

        await runner.run("AppConfig.voiceOptions across providers and custom active voices") {
            // edge-tts curated options are unified across UI languages + custom active voice preserved
            var edgeCfg = AppConfig.defaults(language: .en)
            let enVoices = edgeCfg.voiceOptions(language: .en)
            let zhVoices = edgeCfg.voiceOptions(language: .zhHans)
            try expectEqual(enVoices, curatedEdgeVoices)
            try expectEqual(zhVoices, curatedEdgeVoices)

            edgeCfg.voice = "it-IT-ElsaNeural"
            let edgeWithCustom = edgeCfg.voiceOptions(language: .en)
            try expectEqual(edgeWithCustom.last, VoiceOption(id: "it-IT-ElsaNeural", displayTitle: "it-IT-ElsaNeural"))

            // openai-compatible defaults + custom list + custom active voice
            var oaiCfg = AppConfig.defaults(language: .en)
            oaiCfg.provider = "openai-compatible"
            oaiCfg.voice = "alloy"
            oaiCfg.openaiCompatible = OpenAICompatibleConfig(voices: nil)
            try expectEqual(
                oaiCfg.voiceOptions(language: .en).map(\.id),
                OpenAICompatibleConfig.defaultVoices
            )

            oaiCfg.openaiCompatible = OpenAICompatibleConfig(voices: ["v1", "v2"])
            oaiCfg.voice = "v-custom"
            try expectEqual(
                oaiCfg.voiceOptions(language: .en).map(\.id),
                ["v1", "v2", "v-custom"]
            )

            // command provider fallback to "default" when voices and voice are empty
            var cmdCfg = AppConfig.defaults(language: .en)
            cmdCfg.provider = "command"
            cmdCfg.voice = ""
            cmdCfg.command = CommandProviderConfig(voices: [])
            try expectEqual(cmdCfg.voiceOptions(language: .en).map(\.id), ["default"])
        }
    }

    // MARK: - 3. TextSegmenter

    static func runTextSegmenterTests(_ runner: TestRunner) async {
        await runner.run("YAML frontmatter stripping (multi-newline, single-newline, EOF)") {
            let multi = "---\ntitle: Hello\ntags: [a, b]\n---\n\nFirst paragraph."
            try expectEqual(TextSegmenter.cleanMarkdown(multi), "First paragraph.")

            let single = "---\ntitle: Hello\n---\nImmediate body."
            try expectEqual(TextSegmenter.cleanMarkdown(single), "Immediate body.")

            let eofOnly = "---\ntitle: Only Frontmatter\n---"
            try expectEqual(TextSegmenter.cleanMarkdown(eofOnly), "")
            try expect(TextSegmenter.segment(eofOnly).segments.isEmpty)
        }

        await runner.run("Markdown links, Obsidian wikilinks, images, formatting, fences, tables") {
            let md = """
            # Chapter Heading
            > Quoted **bold** and *italic* and `inline` and ~~strike~~.
            - See [[Internal Note|Custom Label]] and [[Bare Target]]
            * Visit [ReadPop](https://example.com) and ![Diagram Alt](https://example.com/a.png)
            ```swift
            let x = 1
            ```
            ~~~python
            print(2)
            ~~~
            | Name | Score |
            | :--- | :---: |
            | Alice | 98 |
            | Bob | 95 |
            ---
            ===
            """
            let cleaned = TextSegmenter.cleanMarkdown(md)
            try expect(cleaned.contains("Chapter Heading"), "Heading text kept")
            try expect(!cleaned.contains("# "), "Heading marker stripped")
            try expect(!cleaned.contains("> "), "Blockquote marker stripped")
            try expect(cleaned.contains("Quoted bold and italic and inline and strike."), "Inline markers stripped")
            try expect(cleaned.contains("See Custom Label and Bare Target"), "Obsidian wikilinks cleaned")
            try expect(cleaned.contains("Visit ReadPop and Diagram Alt"), "Links and images cleaned")
            try expect(!cleaned.contains("```"), "Backtick fence stripped")
            try expect(!cleaned.contains("~~~"), "Tilde fence stripped")
            try expect(!cleaned.contains(":---"), "Table separator row stripped")
            try expect(cleaned.contains("Name, Score"), "Table header converted")
            try expect(cleaned.contains("Alice, 98"), "Table row converted")
            try expect(!cleaned.contains("---"), "Horizontal rule --- stripped")
            try expect(!cleaned.contains("==="), "Horizontal rule === stripped")
        }

        await runner.run("Mixed CJK + English punctuation, closing quotes, decimals & versions") {
            let input = "Release v0.2.0 ships with pi=3.14 support! “Are you ready?” 「准备好了！」Wait... Next sentence here."
            let doc = TextSegmenter.segment(input)
            try expect(doc.segments.count >= 2, "Should split into multiple sentences")
            try expect(
                doc.segments.contains { $0.text.contains("v0.2.0") && $0.text.contains("3.14") },
                "v0.2.0 and 3.14 must not be split mid-token"
            )
            // Verify closing quotes remain attached to their sentence rather than starting a new segment
            for seg in doc.segments {
                let firstChar = seg.text.first
                try expect(firstChar != "”" && firstChar != "」" && firstChar != ")", "Closing quote detached: \(seg.text)")
            }
            try expectEqual(doc.displayText, input)
        }

        await runner.run("Long run soft-splitting (>95 chars) and short fragment merging (<22 chars)") {
            let longSentence =
                "第一部分内容非常丰富，包含很多细节描述和背景说明，第二部分继续补充更多上下文信息与边界条件，第三部分阐述整体架构设计的权衡与取舍方案，第四部分进一步展开并发取消机制的实现细节，第五部分全面总结自动化测试策略与可靠性保障。"
            try expect(longSentence.count > 95, "Test fixture must exceed 95 chars, got \(longSentence.count)")
            let longDoc = TextSegmenter.segment(longSentence)
            try expect(longDoc.segments.count >= 2, "Long sentence > 95 chars should soft-split")
            for seg in longDoc.segments {
                try expect(seg.text.count <= 95, "Soft-split segment exceeded 95 chars: \(seg.text.count)")
            }
            try expectEqual(longDoc.segments.map(\.text).joined(), longSentence)

            // Short fragments in same paragraph merge (< 22 chars)
            let shortSamePara = "Hi! Ok. Fine."
            let mergedDoc = TextSegmenter.segment(shortSamePara)
            try expectEqual(mergedDoc.segments.count, 1, "Short fragments within same paragraph should merge")
            try expectEqual(mergedDoc.segments[0].text, shortSamePara)

            // Short fragments across different paragraphs do NOT merge
            let shortTwoParas = "Hi!\nBye!"
            let twoParaDoc = TextSegmenter.segment(shortTwoParas)
            try expectEqual(twoParaDoc.segments.count, 2, "Paragraph boundary must prevent merging")
            try expectEqual(twoParaDoc.segments[0].paragraphIndex, 0)
            try expectEqual(twoParaDoc.segments[1].paragraphIndex, 1)
        }

        await runner.run("UTF-16 NSRange accuracy with CJK + Emoji surrogate pairs") {
            let samples = [
                "你好🎉世界。Next sentence 🚀 done.",
                "第一段👨‍👩‍👧‍👦包含复杂表情符号和中文标点！Here is a longer English sentence with 🇯🇵 flag emoji.\n\n第二段🔥继续测试 UTF-16 偏移量准确性。Another sentence ✨ ends here.",
            ]
            for sample in samples {
                let doc = TextSegmenter.segment(sample)
                try expect(!doc.segments.isEmpty)
                let nsDisplay = doc.displayText as NSString
                for (idx, seg) in doc.segments.enumerated() {
                    try expectEqual(seg.index, idx, "Segment index sequential")
                    let endUTF16 = seg.displayRange.location + seg.displayRange.length
                    try expect(endUTF16 <= nsDisplay.length, "NSRange out of bounds")
                    let extracted = nsDisplay.substring(with: seg.displayRange)
                    try expectEqual(extracted, seg.text, "UTF-16 slice mismatch at segment \(idx)")
                }
            }
        }

        await runner.run("Empty, whitespace-only, and pure-punctuation inputs") {
            try expect(TextSegmenter.segment("").segments.isEmpty)
            try expect(TextSegmenter.segment("   \n\t\r\n  ").segments.isEmpty)
            try expect(TextSegmenter.segment("---\n===").segments.isEmpty)

            let punctDoc = TextSegmenter.segment("。。。！？")
            let nsDisplay = punctDoc.displayText as NSString
            for seg in punctDoc.segments {
                try expectEqual(nsDisplay.substring(with: seg.displayRange), seg.text)
            }
            try expectEqual(punctDoc.wordCount, 0, "Pure punctuation should have 0 words")
        }

        await runner.run("CJK + Latin wordCount & SegmentedDocument counts") {
            try expectEqual(TextSegmenter.wordCount("雨停的时候，书店刚好开门。"), 11)
            try expectEqual(TextSegmenter.wordCount("ReadPop is a lightweight native macOS reader."), 7)
            try expectEqual(TextSegmenter.wordCount("Don't stop reading in 2026!"), 5)
            try expectEqual(TextSegmenter.wordCount("用 ReadPop 读 Obsidian 笔记很顺手。"), 9)
            try expectEqual(TextSegmenter.wordCount("こんにちは世界"), 7)
            try expectEqual(TextSegmenter.wordCount("안녕하세요 ReadPop"), 6)
            try expectEqual(TextSegmenter.wordCount(""), 0)
            try expectEqual(TextSegmenter.wordCount("   — … ！ "), 0)

            let mdDoc = TextSegmenter.segment("## 标题\n\n整理 [[Obsidian]] 笔记，按 **Control + S** 朗读。")
            // Cleaned: "标题" (2) + "整理" (2) + "Obsidian" (1) + "笔记" (2) + "按" (1) + "Control" (1) + "S" (1) + "朗读" (2) = 12
            try expectEqual(mdDoc.wordCount, 12, "Word count should reflect cleaned prose without Markdown syntax")
            try expect(mdDoc.characterCount >= mdDoc.wordCount)
        }
    }

    // MARK: - 4. OpenAICompatibleTTSProvider

    static func runOpenAIProviderTests(_ runner: TestRunner) async {
        let mockBase = ProcessInfo.processInfo.environment["READPOP_MOCK_URL"] ?? ""
        let session = URLSession(configuration: .ephemeral)

        await runner.run("OpenAICompatibleTTSProvider.endpointURL normalization") {
            try expectEqual(
                OpenAICompatibleTTSProvider.endpointURL(from: "https://api.openai.com/v1")?.absoluteString,
                "https://api.openai.com/v1/audio/speech"
            )
            try expectEqual(
                OpenAICompatibleTTSProvider.endpointURL(from: "https://api.openai.com/v1///")?.absoluteString,
                "https://api.openai.com/v1/audio/speech"
            )
            try expectEqual(
                OpenAICompatibleTTSProvider.endpointURL(from: "http://127.0.0.1:8880/v1/audio/speech")?.absoluteString,
                "http://127.0.0.1:8880/v1/audio/speech"
            )
            try expectEqual(
                OpenAICompatibleTTSProvider.endpointURL(from: "http://127.0.0.1:8880/v1/audio/speech/")?.absoluteString,
                "http://127.0.0.1:8880/v1/audio/speech"
            )
            try expectNil(OpenAICompatibleTTSProvider.endpointURL(from: ""))
            try expectNil(OpenAICompatibleTTSProvider.endpointURL(from: "ftp://example.com/v1"))
            try expectNil(OpenAICompatibleTTSProvider.endpointURL(from: "not a valid url"))
        }

        await runner.run("OpenAI happy path: Bearer env secret, JSON body, valid WAV output") {
            try expect(!mockBase.isEmpty, "READPOP_MOCK_URL must be set by run_tests.sh")
            try await withTempDir("readpop_oai_ok") { dir in
                let cfg = OpenAICompatibleConfig(
                    baseURL: "\(mockBase)/v1",
                    apiKey: "env:READPOP_TEST_KEY",
                    model: "tts-1-hd",
                    responseFormat: "wav",
                    timeoutSeconds: 10.0
                )
                let provider = OpenAICompatibleTTSProvider(
                    config: cfg,
                    session: session,
                    environment: ["READPOP_TEST_KEY": "test-secret-123"]
                )
                let outURL = dir.appendingPathComponent("speech.wav")
                let req = TTSRequest(
                    text: "Hello mock server",
                    voice: "nova",
                    speed: 1.25,
                    rateString: "+25%",
                    outputURL: outURL
                )
                try provider.synthesize(request: req, registry: CancellationRegistry(), language: .en)

                let bytes = try Data(contentsOf: outURL)
                try expect(bytes.count > 44, "Output WAV should be non-empty")
                let player = try AVAudioPlayer(contentsOf: outURL)
                try expect(player.duration > 0, "AVAudioPlayer should decode returned WAV")

                let recorded = try await fetchLastMockRequest(baseURL: mockBase, session: session)
                try expectEqual(recorded.path, "/v1/audio/speech")
                try expectEqual(recorded.authorization, "Bearer test-secret-123")
                try expectEqual(recorded.body["model"] as? String, "tts-1-hd")
                try expectEqual(recorded.body["voice"] as? String, "nova")
                try expectEqual(recorded.body["input"] as? String, "Hello mock server")
                try expectEqual(recorded.body["response_format"] as? String, "wav")
                let speedVal = try expectNotNil(recorded.body["speed"] as? Double, "speed in JSON body")
                try expectApproxEqual(speedVal, 1.25)
            }
        }

        await runner.run("OpenAI empty api_key omits Authorization header cleanly") {
            try expect(!mockBase.isEmpty, "READPOP_MOCK_URL must be set")
            try await withTempDir("readpop_oai_noauth") { dir in
                let cfg = OpenAICompatibleConfig(
                    baseURL: "\(mockBase)/v1",
                    apiKey: "",
                    model: "kokoro",
                    responseFormat: "wav",
                    timeoutSeconds: 10.0
                )
                let provider = OpenAICompatibleTTSProvider(config: cfg, session: session, environment: [:])
                let outURL = dir.appendingPathComponent("local.wav")
                let req = TTSRequest(
                    text: "Local Kokoro test",
                    voice: "af_bella",
                    speed: 1.0,
                    rateString: "+0%",
                    outputURL: outURL
                )
                try provider.synthesize(request: req, registry: CancellationRegistry(), language: .en)
                try expect(FileManager.default.fileExists(atPath: outURL.path))

                let recorded = try await fetchLastMockRequest(baseURL: mockBase, session: session)
                try expectNil(recorded.authorization, "Authorization header must be omitted when api_key is empty")
            }
        }

        await runner.run("OpenAI HTTP 401 -> .unauthorized (non-retryable, includes JSON message)") {
            try expect(!mockBase.isEmpty, "READPOP_MOCK_URL must be set")
            try await withTempDir("readpop_oai_401") { dir in
                let cfg = OpenAICompatibleConfig(baseURL: "\(mockBase)/auth", apiKey: "bad-key")
                let provider = OpenAICompatibleTTSProvider(config: cfg, session: session, environment: [:])
                let req = TTSRequest(
                    text: "Auth test",
                    voice: "alloy",
                    speed: 1.0,
                    rateString: "+0%",
                    outputURL: dir.appendingPathComponent("401.mp3")
                )
                do {
                    try provider.synthesize(request: req, registry: CancellationRegistry(), language: .en)
                    throw TestFailure(message: "Expected .unauthorized error", file: #filePath, line: #line)
                } catch let err as TTSError {
                    guard case .unauthorized(let code, let detail) = err else {
                        throw TestFailure(message: "Expected .unauthorized, got \(err)", file: #filePath, line: #line)
                    }
                    try expectEqual(code, 401)
                    try expectEqual(err.isRetryable, false)
                    try expect(detail.contains("Invalid API key provided"), "Unexpected detail: \(detail)")
                }
            }
        }

        await runner.run("OpenAI HTTP 429 -> .rateLimited (retryable)") {
            try expect(!mockBase.isEmpty, "READPOP_MOCK_URL must be set")
            try await withTempDir("readpop_oai_429") { dir in
                let cfg = OpenAICompatibleConfig(baseURL: "\(mockBase)/ratelimit", apiKey: "k")
                let provider = OpenAICompatibleTTSProvider(config: cfg, session: session, environment: [:])
                let req = TTSRequest(
                    text: "Rate limit test",
                    voice: "alloy",
                    speed: 1.0,
                    rateString: "+0%",
                    outputURL: dir.appendingPathComponent("429.mp3")
                )
                do {
                    try provider.synthesize(request: req, registry: CancellationRegistry(), language: .en)
                    throw TestFailure(message: "Expected .rateLimited error", file: #filePath, line: #line)
                } catch let err as TTSError {
                    guard case .rateLimited(let detail) = err else {
                        throw TestFailure(message: "Expected .rateLimited, got \(err)", file: #filePath, line: #line)
                    }
                    try expectEqual(err.isRetryable, true)
                    try expect(detail.contains("Rate limit exceeded"), "Unexpected detail: \(detail)")
                }
            }
        }

        await runner.run("OpenAI HTTP 500 -> .httpError(500) (retryable)") {
            try expect(!mockBase.isEmpty, "READPOP_MOCK_URL must be set")
            try await withTempDir("readpop_oai_500") { dir in
                let cfg = OpenAICompatibleConfig(baseURL: "\(mockBase)/error500", apiKey: "k")
                let provider = OpenAICompatibleTTSProvider(config: cfg, session: session, environment: [:])
                let req = TTSRequest(
                    text: "Server error test",
                    voice: "alloy",
                    speed: 1.0,
                    rateString: "+0%",
                    outputURL: dir.appendingPathComponent("500.mp3")
                )
                do {
                    try provider.synthesize(request: req, registry: CancellationRegistry(), language: .en)
                    throw TestFailure(message: "Expected .httpError(500)", file: #filePath, line: #line)
                } catch let err as TTSError {
                    guard case .httpError(let code, let detail) = err else {
                        throw TestFailure(message: "Expected .httpError, got \(err)", file: #filePath, line: #line)
                    }
                    try expectEqual(code, 500)
                    try expectEqual(err.isRetryable, true)
                    try expect(detail.contains("Upstream synthesizer failed"), "Unexpected detail: \(detail)")
                }
            }
        }

        await runner.run("OpenAI mid-flight cancellation returns quickly with .cancelled") {
            try expect(!mockBase.isEmpty, "READPOP_MOCK_URL must be set")
            try await withTempDir("readpop_oai_cancel") { dir in
                let cfg = OpenAICompatibleConfig(
                    baseURL: "\(mockBase)/slow",
                    apiKey: "k",
                    timeoutSeconds: 10.0
                )
                let provider = OpenAICompatibleTTSProvider(config: cfg, session: session, environment: [:])
                let registry = CancellationRegistry()
                let req = TTSRequest(
                    text: "Slow request",
                    voice: "alloy",
                    speed: 1.0,
                    rateString: "+0%",
                    outputURL: dir.appendingPathComponent("slow.wav")
                )

                DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + 0.15) {
                    registry.cancelAll()
                }

                let start = Date()
                do {
                    try provider.synthesize(request: req, registry: registry, language: .en)
                    throw TestFailure(message: "Expected TTSError.cancelled", file: #filePath, line: #line)
                } catch let err as TTSError {
                    let elapsed = Date().timeIntervalSince(start)
                    try expectEqual(err, .cancelled, "Expected .cancelled")
                    try expect(elapsed < 1.5, "Cancellation took too long: \(elapsed)s")
                }
            }
        }
    }

    // MARK: - 5. CommandTTSProvider

    static func runCommandProviderTests(_ runner: TestRunner) async {
        await runner.run("CommandTTSProvider argv placeholder substitution & temp .txt cleanup") {
            try await withTempDir("readpop_cmd_argv") { dir in
                let scriptURL = dir.appendingPathComponent("fake_tts.sh")
                let script = """
                #!/bin/sh
                set -eu
                TEXT_FILE="$1"
                OUT_FILE="$2"
                VOICE="$3"
                SPEED="$4"
                RATE="$5"
                {
                    printf 'voice=%s\\n' "$VOICE"
                    printf 'speed=%s\\n' "$SPEED"
                    printf 'rate=%s\\n' "$RATE"
                    printf 'text='
                    cat "$TEXT_FILE"
                } > "$OUT_FILE"
                """
                try script.write(to: scriptURL, atomically: true, encoding: .utf8)
                try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: scriptURL.path)

                let cfg = CommandProviderConfig(
                    argv: [scriptURL.path, "{text_file}", "{out_file}", "{voice}", "{speed}", "{rate}"],
                    outputExtension: "wav",
                    timeoutSeconds: 5.0
                )
                let provider = CommandTTSProvider(config: cfg)
                let outURL = dir.appendingPathComponent("out.wav")
                let txtURL = dir.appendingPathComponent("out.txt")
                let req = TTSRequest(
                    text: "Hello from argv",
                    voice: "custom-voice",
                    speed: 1.5,
                    rateString: "+50%",
                    outputURL: outURL
                )
                try provider.synthesize(request: req, registry: CancellationRegistry(), language: .en)

                let content = try String(contentsOf: outURL, encoding: .utf8)
                try expectEqual(content, "voice=custom-voice\nspeed=1.5\nrate=+50%\ntext=Hello from argv")
                try expect(
                    !FileManager.default.fileExists(atPath: txtURL.path),
                    "Temporary .txt input file must be cleaned up"
                )
            }
        }

        await runner.run("CommandTTSProvider shell_command shell-injection safety") {
            try await withTempDir("readpop_cmd_inject") { dir in
                let pwnURL = dir.appendingPathComponent("pwned")
                let adversarial =
                    "`touch \(pwnURL.path)` $(touch \(pwnURL.path)) \"quotes\" 'single' $HOME ; touch \(pwnURL.path)"
                let cfg = CommandProviderConfig(
                    shellCommand: #"cat "$READPOP_TEXT_FILE" > "$READPOP_OUT_FILE""#,
                    outputExtension: "wav",
                    timeoutSeconds: 5.0
                )
                let provider = CommandTTSProvider(config: cfg)
                let outURL = dir.appendingPathComponent("safe.wav")
                let req = TTSRequest(
                    text: adversarial,
                    voice: "v1",
                    speed: 1.0,
                    rateString: "+0%",
                    outputURL: outURL
                )
                try provider.synthesize(request: req, registry: CancellationRegistry(), language: .en)

                try expect(
                    !FileManager.default.fileExists(atPath: pwnURL.path),
                    "Shell injection occurred: sentinel file was created!"
                )
                let written = try String(contentsOf: outURL, encoding: .utf8)
                try expectEqual(written, adversarial, "Adversarial text should pass through verbatim")
            }
        }

        await runner.run("CommandTTSProvider non-zero exit, missing binary, and timeout termination") {
            try await withTempDir("readpop_cmd_err") { dir in
                // Non-zero exit code -> .commandFailed
                let failCfg = CommandProviderConfig(
                    shellCommand: "echo 'synth exploded' >&2; exit 42",
                    timeoutSeconds: 5.0
                )
                let failProvider = CommandTTSProvider(config: failCfg)
                let req1 = TTSRequest(
                    text: "fail",
                    voice: "v",
                    speed: 1.0,
                    rateString: "+0%",
                    outputURL: dir.appendingPathComponent("fail.mp3")
                )
                do {
                    try failProvider.synthesize(request: req1, registry: CancellationRegistry(), language: .en)
                    throw TestFailure(message: "Expected .commandFailed", file: #filePath, line: #line)
                } catch let err as TTSError {
                    guard case .commandFailed(let code, let detail) = err else {
                        throw TestFailure(message: "Expected .commandFailed, got \(err)", file: #filePath, line: #line)
                    }
                    try expectEqual(code, 42)
                    try expect(detail.contains("synth exploded"), "Expected stderr captured, got: \(detail)")
                }

                // Non-existent binary -> .binaryNotFound
                let missingPath = dir.appendingPathComponent("does_not_exist_tts_bin").path
                let missingCfg = CommandProviderConfig(argv: [missingPath, "{out_file}"])
                let missingProvider = CommandTTSProvider(config: missingCfg)
                let req2 = TTSRequest(
                    text: "missing",
                    voice: "v",
                    speed: 1.0,
                    rateString: "+0%",
                    outputURL: dir.appendingPathComponent("missing.mp3")
                )
                do {
                    try missingProvider.synthesize(request: req2, registry: CancellationRegistry(), language: .en)
                    throw TestFailure(message: "Expected .binaryNotFound", file: #filePath, line: #line)
                } catch let err as TTSError {
                    try expectEqual(err, .binaryNotFound(missingPath))
                    try expectEqual(err.isRetryable, false)
                }

                // Hung process (sleep 10 with timeoutSeconds: 0.4) -> .timeout & cleanly terminated
                let timeoutCfg = CommandProviderConfig(
                    argv: ["/bin/sleep", "10"],
                    timeoutSeconds: 0.4
                )
                let timeoutProvider = CommandTTSProvider(config: timeoutCfg)
                let req3 = TTSRequest(
                    text: "hang",
                    voice: "v",
                    speed: 1.0,
                    rateString: "+0%",
                    outputURL: dir.appendingPathComponent("hang.mp3")
                )
                let start = Date()
                do {
                    try timeoutProvider.synthesize(request: req3, registry: CancellationRegistry(), language: .en)
                    throw TestFailure(message: "Expected .timeout", file: #filePath, line: #line)
                } catch let err as TTSError {
                    let elapsed = Date().timeIntervalSince(start)
                    try expectEqual(err, .timeout(0.4))
                    try expect(elapsed < 1.5, "Timeout watchdog took too long: \(elapsed)s")
                }
            }
        }
    }

    // MARK: - 6. TTSEngine

    @MainActor
    static func runTTSEngineTests(_ runner: TestRunner) async {
        await runner.runOnMain("TTSEngine retries retryable error once and succeeds on 2nd attempt") {
            let tempRoot = FileManager.default.temporaryDirectory
                .appendingPathComponent("readpop_engine_retry_\(UUID().uuidString.prefix(8))", isDirectory: true)
            let provider = MockTTSProvider(outcomes: [
                .fail(.rateLimited("busy"), delaySeconds: 0.0),
                .succeedWAV(delaySeconds: 0.0),
            ])
            let cfg = AppConfig.defaults(language: .en)
            let engine = TTSEngine(config: cfg, provider: provider, tempRoot: tempRoot, persistConfig: false)
            defer { engine.shutdown() }

            var observed: [PlaybackState] = []
            engine.onStateChange = { observed.append($0) }

            let doc = TextSegmenter.segment("Single sentence for retry test.")
            try expectEqual(doc.segments.count, 1)
            engine.load(document: doc)

            let reachedPlaying = await waitUntil(timeout: 3.0) {
                observed.contains(.playing(0))
            }
            try expect(reachedPlaying, "Engine should reach .playing(0) on 2nd attempt; states=\(observed)")
            try expectEqual(provider.attemptCount, 2, "Retryable error must trigger exactly 2 attempts")

            engine.shutdown()
            try expect(!FileManager.default.fileExists(atPath: tempRoot.path), "shutdown() must remove tempRoot")
        }

        await runner.runOnMain("TTSEngine fails immediately on non-retryable error (.unauthorized)") {
            let tempRoot = FileManager.default.temporaryDirectory
                .appendingPathComponent("readpop_engine_noretry_\(UUID().uuidString.prefix(8))", isDirectory: true)
            let provider = MockTTSProvider(outcomes: [
                .fail(.unauthorized(401, "invalid token"), delaySeconds: 0.0),
                .succeedWAV(delaySeconds: 0.0),
            ])
            var cfg = AppConfig.defaults(language: .en)
            cfg.language = "en"
            let engine = TTSEngine(config: cfg, provider: provider, tempRoot: tempRoot, persistConfig: false)
            defer { engine.shutdown() }

            let doc = TextSegmenter.segment("Unauthorized test sentence.")
            engine.load(document: doc)

            let reachedError = await waitUntil(timeout: 2.0) {
                if case .error(0, _) = engine.state { return true }
                return false
            }
            try expect(reachedError, "Engine should enter .error(0, ...); state=\(engine.state)")
            try expectEqual(provider.attemptCount, 1, "Non-retryable .unauthorized must NOT retry")
            if case .error(_, let msg) = engine.state {
                try expect(msg.contains("401"), "Error message should mention 401: \(msg)")
            }

            engine.shutdown()
            try expect(!FileManager.default.fileExists(atPath: tempRoot.path), "shutdown() must remove tempRoot")
        }

        await runner.runOnMain("TTSEngine rapid load/jumpTo/setVoice/shutdown cancels work & leaves zero leaks") {
            let tempRoot = FileManager.default.temporaryDirectory
                .appendingPathComponent("readpop_engine_cycle_\(UUID().uuidString.prefix(8))", isDirectory: true)
            let provider = MockTTSProvider(defaultOutcome: .succeedWAV(delaySeconds: 0.5))
            let cfg = AppConfig.defaults(language: .en)
            let engine = TTSEngine(config: cfg, provider: provider, tempRoot: tempRoot, persistConfig: false)

            let doc1 = TextSegmenter.segment("First paragraph here.\nSecond paragraph here.\nThird paragraph here.")
            let doc2 = TextSegmenter.segment("Replacement first paragraph.\nReplacement second paragraph.\nReplacement third paragraph.")

            engine.load(document: doc1)
            let startedFirst = await waitUntil(timeout: 1.5) { provider.attemptCount >= 1 }
            try expect(startedFirst, "First synthesis should start")

            // Rapidly reload, jump, switch voice, and shut down
            engine.load(document: doc2)
            let startedSecond = await waitUntil(timeout: 1.5) { provider.attemptCount >= 2 }
            try expect(startedSecond, "Second document synthesis should start")

            engine.jumpTo(index: 1, autoPlay: true)
            engine.setVoice("zh-CN-XiaoxiaoNeural")
            engine.shutdown()

            try expect(provider.cancelledCount >= 1, "CancellationRegistry must cancel in-flight synthesis")

            // Give any unwinding background blocks a moment to finish, then audit tempRoot
            _ = await waitUntil(timeout: 2.0) { provider.activeCount == 0 }
            try expect(
                !FileManager.default.fileExists(atPath: tempRoot.path),
                "tempRoot directory and all temp files must be completely deleted after shutdown()"
            )
        }

        await runner.runOnMain("TTSEngine skips pure-punctuation segments cleanly") {
            let tempRoot = FileManager.default.temporaryDirectory
                .appendingPathComponent("readpop_engine_punct_\(UUID().uuidString.prefix(8))", isDirectory: true)
            let provider = MockTTSProvider()
            let engine = TTSEngine(
                config: AppConfig.defaults(language: .en),
                provider: provider,
                tempRoot: tempRoot,
                persistConfig: false
            )
            defer { engine.shutdown() }

            let doc = TextSegmenter.segment("。。。！？")
            engine.load(document: doc)
            try expectEqual(engine.state, .finished)
            try expectEqual(provider.attemptCount, 0, "Pure-punctuation segment should not invoke provider")
        }

        await runner.runOnMain("TTSEngine reuses nearby-speed cached audio with zero stall on speed change") {
            let tempRoot = FileManager.default.temporaryDirectory
                .appendingPathComponent("readpop_engine_speed_\(UUID().uuidString.prefix(8))", isDirectory: true)
            let provider = MockTTSProvider(defaultOutcome: .succeedWAV(delaySeconds: 0.01))
            var cfg = AppConfig.defaults(language: .en)
            cfg.speed = 2.0
            let engine = TTSEngine(config: cfg, provider: provider, tempRoot: tempRoot, persistConfig: false)
            defer { engine.shutdown() }

            let doc = TextSegmenter.segment("First sentence cached at 2x.\nSecond sentence prefetched at 2x.")
            engine.load(document: doc)

            // Wait for both sentence 0 and prefetched sentence 1 to finish caching at 2.0x
            let cachedBoth = await waitUntil(timeout: 2.0) {
                provider.attemptCount >= 2 && provider.activeCount == 0 && engine.state == .playing(0)
            }
            try expect(cachedBoth, "Both sentences should synthesize and cache at 2.0x")
            try await Task.sleep(nanoseconds: 50_000_000)
            let countBeforeSpeedChange = provider.attemptCount

            // Switch speed from 2.0x to 1.5x (ratio 0.75) and jump to sentence 1:
            // must enter .playing(1) immediately without re-synthesizing or buffering!
            engine.setSpeed(1.5)
            engine.jumpTo(index: 1, autoPlay: true)
            try expectEqual(engine.state, .playing(1), "Jumping after speed change should reuse cached audio immediately")
            try expectEqual(provider.attemptCount, countBeforeSpeedChange, "Should not trigger redundant re-synthesis for nearby speed")
        }

        await runner.runOnMain("TTSEngine relays speeds above 2.0x via AVAudioPlayer.rate for capped providers") {
            let tempRoot = FileManager.default.temporaryDirectory
                .appendingPathComponent("readpop_engine_highspeed_\(UUID().uuidString.prefix(8))", isDirectory: true)
            let provider = MockTTSProvider(defaultOutcome: .succeedWAV(delaySeconds: 0.01), maxSynthesisSpeed: 2.0)
            var cfg = AppConfig.defaults(language: .en)
            cfg.speed = 3.0
            let engine = TTSEngine(config: cfg, provider: provider, tempRoot: tempRoot, persistConfig: false)
            defer { engine.shutdown() }

            let doc = TextSegmenter.segment("High speed first sentence.\nHigh speed second sentence.")
            engine.load(document: doc)

            let started = await waitUntil(timeout: 2.0) {
                provider.attemptCount >= 2 && provider.activeCount == 0 && engine.state == .playing(0)
            }
            try expect(started, "Both sentences should synthesize and start playing at 3.0x")
            try await Task.sleep(nanoseconds: 50_000_000)
            try expect(
                provider.synthesizedRates.allSatisfy { $0 == "+100%" },
                "Capped provider should synthesize at +100% (2.0x), got \(provider.synthesizedRates)"
            )
            let rateAt3x = try expectNotNil(engine.activePlaybackRate, "Active player should have a playback rate")
            try expectApproxEqual(Double(rateAt3x), 1.5, "3.0x over 2.0x audio must play at 1.5x AVAudioPlayer.rate")

            let countBeforeAdjust = provider.attemptCount
            engine.setSpeed(2.5)
            let rateAt25x = try expectNotNil(engine.activePlaybackRate)
            try expectApproxEqual(Double(rateAt25x), 1.25, "2.5x over 2.0x audio must play at 1.25x AVAudioPlayer.rate")

            engine.jumpTo(index: 1, autoPlay: true)
            try expectEqual(engine.state, .playing(1))
            try expectEqual(provider.attemptCount, countBeforeAdjust, "Switching between 2.0x and 3.0x must reuse +100% cache with zero refetch")
        }

        await runner.runOnMain("TTSEngine playback watchdog recovers if AVAudioPlayer stalls without delegate callback") {
            let tempRoot = FileManager.default.temporaryDirectory
                .appendingPathComponent("readpop_engine_watchdog_\(UUID().uuidString.prefix(8))", isDirectory: true)
            let provider = MockTTSProvider(defaultOutcome: .succeedWAV(delaySeconds: 0.01), wavDuration: 0.60)
            var cfg = AppConfig.defaults(language: .en)
            cfg.speed = 2.0
            let engine = TTSEngine(config: cfg, provider: provider, tempRoot: tempRoot, persistConfig: false)
            defer { engine.shutdown() }

            let doc = TextSegmenter.segment("First sentence that stalls silently.\nSecond sentence must auto-advance.")
            engine.load(document: doc)

            let playing0 = await waitUntil(timeout: 2.0) { engine.state == .playing(0) }
            try expect(playing0, "Sentence 0 should start playing")

            // Simulate macOS AVAudioPlayer silently stopping without firing audioPlayerDidFinishPlaying
            engine.simulatePlaybackStallForTesting()

            let advancedTo1 = await waitUntil(timeout: 1.5) {
                engine.state == .playing(1) || engine.state == .finished
            }
            try expect(advancedTo1, "Playback watchdog must recover and advance to sentence 1 automatically")
        }

        await runner.runOnMain("TTSEngine debounces rapid keyboard stepping without flooding provider") {
            let tempRoot = FileManager.default.temporaryDirectory
                .appendingPathComponent("readpop_engine_debounce_\(UUID().uuidString.prefix(8))", isDirectory: true)
            let provider = MockTTSProvider(defaultOutcome: .succeedWAV(delaySeconds: 0.02))
            var cfg = AppConfig.defaults(language: .en)
            cfg.speed = 1.0
            let engine = TTSEngine(config: cfg, provider: provider, tempRoot: tempRoot, persistConfig: false)
            defer { engine.shutdown() }

            // 20 distinct paragraphs so segments 14..17 are beyond the 10-sentence prefetch window
            let doc = TextSegmenter.segment((1...20).map { "Paragraph number \($0) for debounce test." }.joined(separator: "\n"))
            engine.load(document: doc)
            let started = await waitUntil(timeout: 2.0) { engine.state == .playing(0) }
            try expect(started, "Sentence 0 should start playing")
            _ = await waitUntil(timeout: 3.0) { provider.activeCount == 0 }
            let baselineAttempts = provider.attemptCount

            // Rapidly step past the prefetch window (sentences 14 -> 15 -> 16 -> 17) within < 10ms
            engine.jumpTo(index: 14, autoPlay: true, debounce: true)
            engine.jumpTo(index: 15, autoPlay: true, debounce: true)
            engine.jumpTo(index: 16, autoPlay: true, debounce: true)
            engine.jumpTo(index: 17, autoPlay: true, debounce: true)

            // Visual state snaps immediately to 17 while debouncing
            try expectEqual(engine.state, .buffering(17))
            try expectEqual(provider.attemptCount, baselineAttempts, "Debounced jumps must not fire intermediate requests before settling")

            // After 120ms debounce window settles, sentence 17 synthesizes and plays
            let played17 = await waitUntil(timeout: 2.0) { engine.state == .playing(17) }
            try expect(played17, "Sentence 17 should play after debounce settles")
        }

        await runner.runOnMain("TTSEngine prioritizes active sentence without prefetch contention, joins in-flight prefetch & cancels on voice switch") {
            let tempRoot = FileManager.default.temporaryDirectory
                .appendingPathComponent("readpop_engine_waiter_\(UUID().uuidString.prefix(8))", isDirectory: true)
            let provider = MockTTSProvider(
                outcomes: [.succeedWAV(delaySeconds: 0.12)],
                defaultOutcome: .succeedWAV(delaySeconds: 0.25)
            )
            var cfg = AppConfig.defaults(language: .en)
            cfg.speed = 1.0
            let engine = TTSEngine(config: cfg, provider: provider, tempRoot: tempRoot, persistConfig: false)
            defer { engine.shutdown() }

            let doc = TextSegmenter.segment("First line.\nSecond line.\nThird line.\nFourth line.")
            engine.load(document: doc)

            // While sentence 0 is buffering, background prefetch must NOT compete with it
            try await Task.sleep(nanoseconds: 50_000_000)
            try expectEqual(engine.state, .buffering(0))
            try expectEqual(provider.attemptCount, 1, "Background prefetch must wait until active sentence starts playing")

            // Once sentence 0 starts playing, prefetch (1..3) launches immediately in background
            let playing0AndPrefetching = await waitUntil(timeout: 1.5) {
                engine.state == .playing(0) && provider.attemptCount >= 2
            }
            try expect(playing0AndPrefetching, "Prefetch should start once sentence 0 begins playing")

            // Jump to sentence 1 while it's already being prefetched -> joins existing in-flight work (no duplicate)
            let countBeforeJoin = provider.attemptCount
            engine.jumpTo(index: 1, autoPlay: true)
            let played1 = await waitUntil(timeout: 2.0) { engine.state == .playing(1) }
            try expect(played1, "Sentence 1 should play via event-driven waiter")
            try expect(provider.attemptCount <= countBeforeJoin + 2, "Joining in-flight prefetch should avoid duplicate synthesis")

            // Switch voice while prefetching -> cancels stale prefetch cleanly
            let slowProvider = MockTTSProvider(
                outcomes: [.succeedWAV(delaySeconds: 0.01)],
                defaultOutcome: .succeedWAV(delaySeconds: 0.5)
            )
            let engine2 = TTSEngine(config: cfg, provider: slowProvider, tempRoot: tempRoot, persistConfig: false)
            defer { engine2.shutdown() }
            engine2.load(document: doc)
            let prefetchRunning = await waitUntil(timeout: 1.5) {
                engine2.state == .playing(0) && slowProvider.attemptCount >= 2
            }
            try expect(prefetchRunning, "Slow background prefetch should be active after sentence 0 starts")
            engine2.setVoice("zh-CN-YunxiNeural")
            try expect(slowProvider.cancelledCount >= 1, "setVoice must cancel stale background prefetch")
        }

        await runner.run("SubprocessErrorParser extracts root cause from tracebacks, strips URL tokens & classifies edge-tts errors") {
            let pyTraceback = """
            Traceback (most recent call last):
              File "/Users/example/.local/bin/edge-tts", line 10, in <module>
                sys.exit(main())
                ~~~~~~~~^^^^^^
            aiohttp.client_exceptions.ConnectionTimeoutError: Connection timeout to host wss://speech.platform.bing.com/consumer/speech/v1?TrustedClientToken=SECRET&Sec-MS-GEC=XYZ
            """
            let summary = SubprocessErrorParser.summarizeStderr(pyTraceback)
            try expect(summary.contains("ConnectionTimeoutError"), "Expected last meaningful line, got: \(summary)")
            try expect(!summary.contains("Traceback"), "Must not include Python traceback header")
            try expect(!summary.contains("TrustedClientToken"), "Must strip noisy query tokens")
            try expect(summary.contains("wss://speech.platform.bing.com/consumer/speech/v1"))

            let netErr = SubprocessErrorParser.classifyEdgeTTSError(status: 1, stderr: pyTraceback)
            if case .networkError(let msg) = netErr {
                try expect(msg.contains("ConnectionTimeoutError"))
            } else {
                try expect(false, "Expected .networkError, got \(netErr)")
            }

            let rateErr = SubprocessErrorParser.classifyEdgeTTSError(status: 1, stderr: "HTTP 429 Too Many Requests")
            if case .rateLimited = rateErr {} else {
                try expect(false, "Expected .rateLimited, got \(rateErr)")
            }

            let emptyErr = SubprocessErrorParser.classifyEdgeTTSError(status: 1, stderr: "edge_tts.exceptions.NoAudioReceived: No audio was received.")
            try expectEqual(emptyErr, .emptyAudio)
        }

        await runner.runOnMain("TTSEngine bounded prefetch avoids head-of-line blocking on jumps & retries transient prefetch failures") {
            let tempRoot = FileManager.default.temporaryDirectory
                .appendingPathComponent("readpop_engine_bounded_\(UUID().uuidString.prefix(8))", isDirectory: true)
            defer { try? FileManager.default.removeItem(at: tempRoot) }

            // Outcomes:
            // Attempt 0 (seg 0): fast success (0.01s)
            // Attempts 1, 2 (background prefetch seg 1, seg 2): slow (0.45s) -> only 2 slots run concurrently!
            // Attempt 3 (user clicks seg 4 while seg 1 & 2 are slow): fast high-priority success (0.01s)!
            let provider = MockTTSProvider(
                outcomes: [
                    .succeedWAV(delaySeconds: 0.01),
                    .succeedWAV(delaySeconds: 0.45),
                    .succeedWAV(delaySeconds: 0.45),
                    .succeedWAV(delaySeconds: 0.01),
                ],
                defaultOutcome: .succeedWAV(delaySeconds: 0.01),
                wavDuration: 0.40
            )
            var cfg = AppConfig.defaults(language: .en)
            cfg.speed = 1.0
            let engine = TTSEngine(config: cfg, provider: provider, tempRoot: tempRoot, persistConfig: false)
            defer { engine.shutdown() }

            let doc = TextSegmenter.segment("Line one.\nLine two.\nLine three.\nLine four.\nLine five.\nLine six.")
            engine.load(document: doc)

            let prefetchStarted = await waitUntil(timeout: 1.5) {
                engine.state == .playing(0) && provider.attemptCount >= 3
            }
            try expect(prefetchStarted, "Expected seg 0 playing and 2 bounded prefetch tasks started")
            // Bounded concurrency = 2: seg 0 (1) + seg 1 & seg 2 (2) = 3 total, NOT all 6 at once
            try expectEqual(provider.attemptCount, 3, "Bounded prefetch must run at most 2 concurrent tasks")

            // Jumping ahead to seg 4 (not yet prefetched) must fire immediately on priorityQueue, not wait 0.45s!
            let t0 = Date()
            engine.jumpTo(index: 4, autoPlay: true)
            let played4 = await waitUntil(timeout: 0.25) { engine.state == .playing(4) }
            let elapsed = Date().timeIntervalSince(t0)
            try expect(played4, "Jump to seg 4 should play immediately without head-of-line blocking (elapsed=\(elapsed)s)")

            // Verify background prefetch retries once on transient error instead of leaving cache empty
            let retryProvider = MockTTSProvider(
                outcomes: [
                    .succeedWAV(delaySeconds: 0.01),                // seg 0 active
                    .fail(.networkError("transient timeout"), delaySeconds: 0.01), // seg 1 prefetch attempt 1 fails
                    .succeedWAV(delaySeconds: 0.01),                // seg 1 prefetch retry succeeds!
                ],
                defaultOutcome: .succeedWAV(delaySeconds: 0.01),
                wavDuration: 0.50
            )
            let engine2 = TTSEngine(config: cfg, provider: retryProvider, tempRoot: tempRoot, persistConfig: false)
            defer { engine2.shutdown() }
            let shortDoc = TextSegmenter.segment("Alpha sentence.\nBeta sentence.")
            engine2.load(document: shortDoc)
            let recoveredCache = await waitUntil(timeout: 2.0) { engine2.cachedAudioCount >= 2 }
            try expect(recoveredCache, "Background prefetch should recover seg 1 on transient failure via 1 retry")
        }

        await runner.runOnMain("TTSEngine rapid togglePlayPause stays stable & resuming after pause near EOF advances to next sentence") {
            let tempRoot = FileManager.default.temporaryDirectory
                .appendingPathComponent("readpop_engine_toggle_\(UUID().uuidString.prefix(8))", isDirectory: true)
            defer { try? FileManager.default.removeItem(at: tempRoot) }

            let provider = MockTTSProvider(
                defaultOutcome: .succeedWAV(delaySeconds: 0.01),
                wavDuration: 0.45,
                maxSynthesisSpeed: 2.0
            )
            var cfg = AppConfig.defaults(language: .en)
            cfg.speed = 3.0 // 1.5x local AVAudioPlayer.rate
            let engine = TTSEngine(config: cfg, provider: provider, tempRoot: tempRoot, persistConfig: false)
            defer { engine.shutdown() }

            let doc = TextSegmenter.segment("First long sentence.\nSecond sentence follows.")
            engine.load(document: doc)
            let started = await waitUntil(timeout: 1.5) { engine.state == .playing(0) }
            try expect(started, "Sentence 0 should start playing")

            // Rapidly toggle pause/resume 6 times without resetting rate or erroring
            for _ in 0..<3 {
                engine.togglePlayPause()
                try expectEqual(engine.state, .paused(0))
                engine.togglePlayPause()
                try expectEqual(engine.state, .playing(0))
            }
            if let rate = engine.activePlaybackRate {
                try expectApproxEqual(Double(rate), 1.5)
            }

            // Pausing right near EOF and resuming must advance to sentence 1 instead of replaying sentence 0
            engine.simulatePauseNearEOFForTesting()
            try expectEqual(engine.state, .paused(0))
            engine.togglePlayPause()
            let advanced = await waitUntil(timeout: 1.5) { engine.state == .playing(1) }
            try expect(advanced, "Resuming from pause near EOF should advance to sentence 1")
        }
    }

    // MARK: - 7. CLIDispatcher

    static func runCLIDispatcherTests(_ runner: TestRunner) async {
        await runner.run("CLIDispatcher.writePayloadAtomic writes valid JSON with 0600 permissions") {
            try await withTempDir("readpop_cli_payload") { dir in
                let payloadURL = dir.appendingPathComponent("payload.json")
                let sampleText = "你好 ReadPop 🚀 \"quoted\" & 100%"
                try CLIDispatcher.writePayloadAtomic(text: sampleText, to: payloadURL)

                let data = try Data(contentsOf: payloadURL)
                let decoded = try JSONDecoder().decode(DispatchPayload.self, from: data)
                try expectEqual(decoded.text, sampleText)
                let ts = try expectNotNil(decoded.ts, "Payload timestamp should be present")
                try expect(ts > 0, "Payload timestamp should be positive")

                let attrs = try FileManager.default.attributesOfItem(atPath: payloadURL.path)
                let perms = try expectNotNil(attrs[.posixPermissions] as? NSNumber, "POSIX permissions")
                try expectEqual(perms.intValue & 0o777, 0o600, "Payload file must have 0600 permissions")

                // Overwriting atomically leaves no stray temporary files
                try CLIDispatcher.writePayloadAtomic(text: "Second payload", to: payloadURL)
                let files = try FileManager.default.contentsOfDirectory(atPath: dir.path)
                try expectEqual(files, ["payload.json"], "Atomic rename must not leave temp files behind")
            }
        }

        await runner.run("CLIDispatcher.readLivePID detects live PID and cleans up stale PID files") {
            try await withTempDir("readpop_cli_pid") { dir in
                let pidURL = dir.appendingPathComponent("app.pid")

                // Missing file -> nil
                try expectNil(CLIDispatcher.readLivePID(from: pidURL))

                // Spawn a short-lived process to get a guaranteed-dead PID
                let proc = Process()
                proc.executableURL = URL(fileURLWithPath: "/usr/bin/true")
                try proc.run()
                let deadPID = proc.processIdentifier
                proc.waitUntilExit()

                try "\(deadPID)\n".write(to: pidURL, atomically: true, encoding: .utf8)
                try expectNil(CLIDispatcher.readLivePID(from: pidURL), "Stale PID should return nil")
                try expect(
                    !FileManager.default.fileExists(atPath: pidURL.path),
                    "Stale PID file must be removed automatically"
                )

                // Malformed PID file -> nil and cleaned up
                try "not-a-number".write(to: pidURL, atomically: true, encoding: .utf8)
                try expectNil(CLIDispatcher.readLivePID(from: pidURL))
                try expect(!FileManager.default.fileExists(atPath: pidURL.path), "Invalid PID file must be removed")

                // Live PID (self) -> returns current PID and keeps file
                let selfPID = getpid()
                try "\(selfPID)".write(to: pidURL, atomically: true, encoding: .utf8)
                try expectEqual(CLIDispatcher.readLivePID(from: pidURL), selfPID)
                try expect(FileManager.default.fileExists(atPath: pidURL.path))
            }
        }

        await runner.run("CLIDispatcher.runIfCLI standalone flags and error codes") {
            try await withTempDir("readpop_cli_flags") { dir in
                let paths = CLIDispatchPaths(
                    pidFile: dir.appendingPathComponent("app.pid"),
                    payloadFile: dir.appendingPathComponent("payload.json")
                )
                try expectNil(CLIDispatcher.runIfCLI(arguments: ["ReadPop", "--gui"], paths: paths))
                try expectNil(CLIDispatcher.runIfCLI(arguments: ["ReadPop"], paths: paths))
                try expectEqual(CLIDispatcher.runIfCLI(arguments: ["readpop", "--stop"], paths: paths), 0)
                try expectEqual(CLIDispatcher.runIfCLI(arguments: ["readpop", "--text"], paths: paths), 2)
                try expectEqual(CLIDispatcher.runIfCLI(arguments: ["readpop", "--no-such-flag"], paths: paths), 2)
            }
        }

        await runner.run("CLIDispatcher shortcut normalization, validation, and display formatting") {
            try expectEqual(CLIDispatcher.normalizeShortcut("^s"), .valid("^s"))
            try expectEqual(CLIDispatcher.normalizeShortcut("control+s"), .valid("^s"))
            try expectEqual(CLIDispatcher.normalizeShortcut("control+shift+s"), .valid("^$s"))
            try expectEqual(CLIDispatcher.normalizeShortcut("Ctrl+Option+S"), .valid("^~s"))
            try expectEqual(CLIDispatcher.normalizeShortcut("cmd+shift+r"), .valid("$@r"))
            try expectEqual(CLIDispatcher.formatShortcutDisplay("^s"), "Control + S (⌃S)")
            try expectEqual(CLIDispatcher.formatShortcutDisplay("^$s"), "Control + Shift + S (⌃⇧S)")
            try expectEqual(CLIDispatcher.formatShortcutDisplay("^S"), "Control + Shift + S (⌃⇧S)")
            try expectEqual(CLIDispatcher.formatShortcutDisplay("^~s"), "Control + Option + S (⌃⌥S)")

            if case .valid = CLIDispatcher.normalizeShortcut("~s") {
                try expect(false, "Bare Option+S must be rejected")
            }
            if case .valid = CLIDispatcher.normalizeShortcut("opt+a") {
                try expect(false, "Bare opt+a must be rejected")
            }
            if case .valid = CLIDispatcher.normalizeShortcut("s") {
                try expect(false, "Unmodified key must be rejected")
            }
        }

        await runner.run("CLIDispatcher pbs shortcut bind, conflict guard, and unbind (isolated suite)") {
            try await withTempDir("readpop_pbs_test") { dir in
                let suite = "io.readpop.test.pbs.\(UUID().uuidString)"
                defer { UserDefaults.standard.removePersistentDomain(forName: suite) }

                // Create a fake installed workflow to test conflict protection
                let existingWF = dir.appendingPathComponent("ExistingReader.workflow/Contents")
                try FileManager.default.createDirectory(at: existingWF, withIntermediateDirectories: true)

                let code1 = CLIDispatcher.bindServiceShortcut(
                    serviceName: "ExistingReader",
                    rawShortcut: "control+s",
                    servicesDir: dir,
                    pbsSuite: suite,
                    refreshPBS: false
                )
                try expectEqual(code1, 0)

                // Binding another service to the same shortcut should not overwrite without --force
                let code2 = CLIDispatcher.bindServiceShortcut(
                    serviceName: "ReadPop",
                    rawShortcut: "^s",
                    force: false,
                    servicesDir: dir,
                    pbsSuite: suite,
                    refreshPBS: false
                )
                try expectEqual(code2, 0)

                let statusBefore = UserDefaults(suiteName: suite)?.dictionary(forKey: "NSServicesStatus") ?? [:]
                try expectNil(statusBefore[CLIDispatcher.pbsServiceKey(for: "ReadPop")])

                // With --force it binds cleanly
                let code3 = CLIDispatcher.bindServiceShortcut(
                    serviceName: "ReadPop",
                    rawShortcut: "^s",
                    force: true,
                    servicesDir: dir,
                    pbsSuite: suite,
                    refreshPBS: false
                )
                try expectEqual(code3, 0)

                let statusAfter = UserDefaults(suiteName: suite)?.dictionary(forKey: "NSServicesStatus") ?? [:]
                let entry = try expectNotNil(statusAfter[CLIDispatcher.pbsServiceKey(for: "ReadPop")] as? [String: Any])
                try expectEqual(entry["key_equivalent"] as? String, "^s")

                // Unbind removes entry cleanly
                _ = CLIDispatcher.unbindServiceShortcut(serviceName: "ReadPop", pbsSuite: suite, refreshPBS: false)
                let statusFinal = UserDefaults(suiteName: suite)?.dictionary(forKey: "NSServicesStatus") ?? [:]
                try expectNil(statusFinal[CLIDispatcher.pbsServiceKey(for: "ReadPop")])
            }
        }

        await runner.run("CLIDispatcher.collectDoctorReport inspects backend, service, and shortcut") {
            try await withTempDir("readpop_doctor_test") { dir in
                let suite = "io.readpop.test.doctor.\(UUID().uuidString)"
                defer { UserDefaults.standard.removePersistentDomain(forName: suite) }

                let cfgURL = dir.appendingPathComponent("config.json")
                var cfg = AppConfig.defaults(language: .en)
                cfg.provider = "command"
                cfg.command = CommandProviderConfig(argv: ["/bin/echo", "{text_file}"])
                cfg.save(to: cfgURL)

                let wfContents = dir.appendingPathComponent("ReadPop.workflow/Contents")
                try FileManager.default.createDirectory(at: wfContents, withIntermediateDirectories: true)
                try "<string>readpop --bg</string>".write(
                    to: wfContents.appendingPathComponent("document.wflow"),
                    atomically: true,
                    encoding: .utf8
                )
                _ = CLIDispatcher.bindServiceShortcut(
                    serviceName: "ReadPop",
                    rawShortcut: "^s",
                    servicesDir: dir,
                    pbsSuite: suite,
                    refreshPBS: false
                )

                let report = CLIDispatcher.collectDoctorReport(
                    argv0: "/bin/echo",
                    configURL: cfgURL,
                    servicesDir: dir,
                    appBundleURL: dir.appendingPathComponent("Missing.app"),
                    pbsSuite: suite
                )
                try expect(report.ready, "Doctor should report ready for valid command config")
                try expect(report.backendOK)
                try expectEqual(report.services.count, 1)
                try expectEqual(report.services.first?.name, "ReadPop")
                try expectEqual(report.services.first?.shortcutRaw, "^s")
                try expectEqual(report.services.first?.shortcutDisplay, "Control + S (⌃S)")
                try expect(report.hints.isEmpty, "Ready install with bound shortcut should have zero hints")
            }
        }

        await runner.run("CLIDispatcher native NSServices doctor and legacy pbs key migration") {
            try await withTempDir("readpop_native_svc_test") { dir in
                let suite = "io.readpop.test.nativepbs.\(UUID().uuidString)"
                defer { UserDefaults.standard.removePersistentDomain(forName: suite) }

                // Seed a legacy Automator shortcut entry in pbs.plist
                let defaults = try expectNotNil(UserDefaults(suiteName: suite))
                defaults.set([
                    CLIDispatcher.legacyWorkflowPBSKey(for: "ReadPop"): ["key_equivalent": "^s"]
                ], forKey: "NSServicesStatus")
                defaults.synchronize()

                // Binding ReadPop should migrate to native key and remove legacy key
                let code = CLIDispatcher.bindServiceShortcut(
                    serviceName: "ReadPop",
                    rawShortcut: "control+s",
                    servicesDir: dir,
                    pbsSuite: suite,
                    refreshPBS: false
                )
                try expectEqual(code, 0)
                let status = defaults.dictionary(forKey: "NSServicesStatus") ?? [:]
                try expectNil(status[CLIDispatcher.legacyWorkflowPBSKey(for: "ReadPop")])
                _ = try expectNotNil(status[CLIDispatcher.pbsServiceKey(for: "ReadPop")])

                // Build a minimal mock ReadPop.app with native NSServices in Info.plist
                let appContents = dir.appendingPathComponent("ReadPop.app/Contents")
                try FileManager.default.createDirectory(at: appContents, withIntermediateDirectories: true)
                let plist = """
                <?xml version="1.0" encoding="UTF-8"?>
                <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
                <plist version="1.0"><dict>
                    <key>CFBundleIdentifier</key><string>io.readpop.macos</string>
                    <key>NSServices</key><array>
                        <dict>
                            <key>NSMenuItem</key><dict><key>default</key><string>ReadPop</string></dict>
                            <key>NSMessage</key><string>handleReadSelection</string>
                        </dict>
                    </array>
                </dict></plist>
                """
                try plist.write(to: appContents.appendingPathComponent("Info.plist"), atomically: true, encoding: .utf8)

                let cfgURL = dir.appendingPathComponent("config.json")
                var cfg = AppConfig.defaults(language: .en)
                cfg.provider = "command"
                cfg.command = CommandProviderConfig(argv: ["/bin/echo", "{text_file}"])
                cfg.save(to: cfgURL)

                let report = CLIDispatcher.collectDoctorReport(
                    argv0: "/bin/echo",
                    configURL: cfgURL,
                    servicesDir: dir,
                    appBundleURL: dir.appendingPathComponent("ReadPop.app"),
                    pbsSuite: suite
                )
                try expectEqual(report.services.count, 1)
                try expectEqual(report.services.first?.name, "ReadPop")
                try expectEqual(report.services.first?.shortcutRaw, "^s")
                try expect(report.hints.isEmpty)
            }
        }
    }

    // MARK: - 8. Document Engine (ZIP, EPUB, Markdown, DocumentLoader)

    nonisolated private static func buildTestEPUBFixtures(in dir: URL) throws -> (zipEPUB: URL, unpackedEPUB: URL, epub2NCX: URL) {
        let zipEPUB = dir.appendingPathComponent("sample_epub3.epub")
        let unpackedEPUB = dir.appendingPathComponent("apple_books_unpacked.epub")
        let epub2NCX = dir.appendingPathComponent("sample_epub2_ncx.epub")

        let script = """
        import os, sys, zipfile
        zip_epub, unpacked_dir, epub2_path = sys.argv[1], sys.argv[2], sys.argv[3]

        files3 = {
            "mimetype": b"application/epub+zip",
            "META-INF/container.xml": b'''<?xml version="1.0" encoding="UTF-8"?>
        <container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
          <rootfiles>
            <rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/>
          </rootfiles>
        </container>''',
            "OEBPS/content.opf": '''<?xml version="1.0" encoding="UTF-8"?>
        <package xmlns="http://www.idpf.org/2007/opf" version="3.0">
          <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
            <dc:title>山海测试书</dc:title>
            <dc:creator>测试作者</dc:creator>
          </metadata>
          <manifest>
            <item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>
            <item id="cover" href="cover.xhtml" media-type="application/xhtml+xml"/>
            <item id="ch1" href="ch1.xhtml" media-type="application/xhtml+xml"/>
            <item id="ch2" href="ch2.xhtml" media-type="application/xhtml+xml"/>
          </manifest>
          <spine>
            <itemref idref="cover"/>
            <itemref idref="ch1"/>
            <itemref idref="ch2"/>
          </spine>
        </package>'''.encode("utf-8"),
            "OEBPS/nav.xhtml": '''<html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops">
        <body><nav epub:type="toc"><ol>
          <li><a href="ch1.xhtml#sec1">第一章 初入山海</a></li>
          <li><a href="ch1.xhtml#sec2">第一章 迷雾</a></li>
          <li><a href="ch2.xhtml">第二章 归途</a></li>
        </ol></nav></body></html>'''.encode("utf-8"),
            "OEBPS/cover.xhtml": b"<html><body><img src='cover.jpg'/></body></html>",
            "OEBPS/ch1.xhtml": '''<html><head><title>SHOULD_NOT_APPEAR</title></head><body>
              <div class="chapter-head"><p class="chapter-head">小<br/> 丑</p></div>
              <h1 id="sec1">第一章<br/>绯 红</h1>
              <p>清晨薄雾，&nbsp;林间有<ruby>漢字<rt>かんじ</rt></ruby>注音，含<em>斜体</em>和<strong>粗体</strong>。</p>
              <span role="doc-pageheader">RUNNING_HEADER_SKIP</span>
              <span style="display: none">INLINE_HIDDEN_SKIP</span>
              <aside epub:type="footnote"><p>POPUP_FOOTNOTE_SKIP</p></aside>
              <p>第一段。<br/>换行后的第二段。</p>
              <h2 id="sec2">第一章 迷雾</h2>
              <blockquote>凡事预则立。</blockquote>
            </body></html>'''.encode("utf-8"),
            "OEBPS/ch2.xhtml": '''<html><head><meta charset="gb18030"></head><body>
              <h1>第二章 归途</h1>
              <p>这里测试非 UTF-8 的 GB18030 中文编码章节。</p>
            </body></html>'''.encode("gb18030"),
        }

        with zipfile.ZipFile(zip_epub, "w") as zf:
            zi = zipfile.ZipInfo("mimetype")
            zi.compress_type = zipfile.ZIP_STORED
            zf.writestr(zi, files3["mimetype"])
            for name, data in files3.items():
                if name == "mimetype": continue
                zi = zipfile.ZipInfo(name)
                zi.compress_type = zipfile.ZIP_DEFLATED
                zi.extra = b"\\x55\\x54\\x05\\x00\\x01\\x00\\x00\\x00\\x00"
                zf.writestr(zi, data)

        for name, data in files3.items():
            full = os.path.join(unpacked_dir, name)
            os.makedirs(os.path.dirname(full), exist_ok=True)
            with open(full, "wb") as f:
                f.write(data)

        # EPUB 2 NCX fixture
        files2 = {
            "mimetype": b"application/epub+zip",
            "META-INF/container.xml": files3["META-INF/container.xml"],
            "OEBPS/content.opf": '''<?xml version="1.0" encoding="UTF-8"?>
        <package xmlns="http://www.idpf.org/2007/opf" version="2.0">
          <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
            <dc:title>EPUB2 Classic</dc:title>
          </metadata>
          <manifest>
            <item id="ncx" href="toc.ncx" media-type="application/x-dtbncx+xml"/>
            <item id="p1" href="p1.xhtml" media-type="application/xhtml+xml"/>
          </manifest>
          <spine toc="ncx"><itemref idref="p1"/></spine>
          <guide><reference type="text" title="Start" href="p1.xhtml"/></guide>
        </package>'''.encode("utf-8"),
            "OEBPS/toc.ncx": '''<?xml version="1.0" encoding="UTF-8"?>
        <ncx xmlns="http://www.daisy.org/z3986/2005/ncx/" version="2005-1">
          <navMap>
            <navPoint id="n1" playOrder="1">
              <navLabel><text>Part One</text></navLabel>
              <content src="p1.xhtml#part1"/>
              <navPoint id="n2" playOrder="2">
                <navLabel><text>Section 1.1</text></navLabel>
                <content src="p1.xhtml#sub1"/>
              </navPoint>
            </navPoint>
          </navMap>
        </ncx>'''.encode("utf-8"),
            "OEBPS/p1.xhtml": '''<html><body>
              <h1 id="part1">Part One</h1>
              <p>Opening prose with *stars* and _underscores_ intact.</p>
              <h2 id="sub1">Section 1.1</h2>
              <p>Second section content.</p>
            </body></html>'''.encode("utf-8"),
        }
        with zipfile.ZipFile(epub2_path, "w") as zf:
            for name, data in files2.items():
                zi = zipfile.ZipInfo(name)
                zi.compress_type = zipfile.ZIP_STORED if name == "mimetype" else zipfile.ZIP_DEFLATED
                zf.writestr(zi, data)
        """

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        proc.arguments = ["-c", script, zipEPUB.path, unpackedEPUB.path, epub2NCX.path]
        try proc.run()
        proc.waitUntilExit()
        try expectEqual(proc.terminationStatus, 0, "Python EPUB fixture generator must exit 0")
        return (zipEPUB, unpackedEPUB, epub2NCX)
    }

    static func runDocumentEngineTests(_ runner: TestRunner) async {
        await runner.run("ZipArchive reads Stored/Deflated entries with extra fields & enforces Zip-Bomb cap") {
            try await withTempDir("readpop_zip_test") { dir in
                let fixtures = try buildTestEPUBFixtures(in: dir)
                let archive = try ZipArchive(fileURL: fixtures.zipEPUB)
                try expect(archive.containsEntry(at: "mimetype"))
                try expect(archive.containsEntry(at: "OEBPS/ch1.xhtml"))

                let mime = try archive.readEntry(at: "mimetype")
                try expectEqual(String(data: mime, encoding: .utf8), "application/epub+zip")

                // Anti-Zip-Bomb cap must reject entry exceeding maxBytes
                var rejectedTooLarge = false
                do {
                    _ = try archive.readEntry(at: "OEBPS/ch1.xhtml", maxBytes: 16)
                } catch ZipError.entryTooLarge {
                    rejectedTooLarge = true
                }
                try expect(rejectedTooLarge, "ZipArchive must reject entries exceeding maxBytes")
            }
        }

        await runner.run("EPUBParser parses ZIP EPUB3, unpacked Apple Books dir, EPUB2 NCX, GB18030 & ruby") {
            try await withTempDir("readpop_epub_test") { dir in
                let fixtures = try buildTestEPUBFixtures(in: dir)

                for epubURL in [fixtures.zipEPUB, fixtures.unpackedEPUB] {
                    let book = try EPUBParser.open(url: epubURL)
                    try expectEqual(book.title, "山海测试书")
                    try expectEqual(book.author, "测试作者")
                    try expectEqual(book.spine.count, 3)
                    try expectEqual(book.toc.count, 3)
                    try expectEqual(book.toc[1].chapterIndex, 1)
                    try expectEqual(book.toc[1].anchor, "sec2")

                    // Cover is image-only -> empty segments
                    let coverDoc = try EPUBParser.parseChapter(book: book, at: 0)
                    try expect(coverDoc.segments.isEmpty, "Image-only cover should produce 0 segments")

                    // Chapter 1: <head><title> stripped, <rt> stripped, &nbsp; decoded, <br> smart-joined in heading/tiny labels & split in prose
                    let ch1 = try EPUBParser.parseChapter(book: book, at: 1)
                    try expect(!ch1.displayText.contains("SHOULD_NOT_APPEAR"), "<head><title> must not leak into text")
                    try expect(!ch1.displayText.contains("RUNNING_HEADER_SKIP"), "W3C doc-pageheader must be skipped")
                    try expect(!ch1.displayText.contains("INLINE_HIDDEN_SKIP"), "Inline display:none must be skipped")
                    try expect(!ch1.displayText.contains("POPUP_FOOTNOTE_SKIP"), "EPUB3 popup footnote aside must be skipped")
                    try expect(!ch1.displayText.contains("かんじ"), "<rt> furigana must be stripped")
                    try expect(ch1.displayText.contains("漢字"), "Base ruby text must be preserved")
                    try expect(ch1.displayText.contains("小丑"), "Short decorative <br/> label should stay on one line")
                    try expect(ch1.displayText.contains("第一章 绯红"), "Heading <br/> and decorative en-space should collapse cleanly")
                    try expect(ch1.displayText.contains("第一段。\n换行后的第二段。"), "Prose <br/> should still split paragraphs")
                    let sec1 = try expectNotNil(ch1.anchorToSegment["sec1"])
                    let sec2 = try expectNotNil(ch1.anchorToSegment["sec2"])
                    try expect(sec2 > sec1)

                    // Chapter 2: GB18030 auto-decoded cleanly
                    let ch2 = try EPUBParser.parseChapter(book: book, at: 2)
                    try expect(ch2.displayText.contains("第二章 归途"))
                    try expect(ch2.displayText.contains("GB18030 中文编码章节"))
                }

                // EPUB 2 NCX nested TOC + <guide type="text"> startChapterIndex + literal symbols preserved
                let book2 = try EPUBParser.open(url: fixtures.epub2NCX)
                try expectEqual(book2.title, "EPUB2 Classic")
                try expectEqual(book2.startChapterIndex, 0)
                try expectEqual(book2.toc.count, 2)
                try expectEqual(book2.toc[0].level, 0)
                try expectEqual(book2.toc[1].level, 1)
                let p1 = try EPUBParser.parseChapter(book: book2, at: 0)
                try expect(p1.displayText.contains("*stars*") && p1.displayText.contains("_underscores_"))
            }
        }

        await runner.run("MarkdownParser, segmentPlainText & DocumentLoader safety checks") {
            try await withTempDir("readpop_loader_test") { dir in
                let md = """
                ---
                title: Ignored Frontmatter
                ---
                <!-- HTML comment should be skipped -->
                <div align="center">
                # Guide Title
                </div>

                Intro with **bold**, *italic*, and `<div>` code().

                <details>
                <summary><strong>FAQ Title</strong></summary>
                </details>

                ## Deep Dive

                > Wise quote here.

                - First bullet
                - Second bullet
                """
                let mdURL = dir.appendingPathComponent("guide.md")
                try md.write(to: mdURL, atomically: true, encoding: .utf8)
                let loadedMD = try DocumentLoader.loadFile(at: mdURL)
                try expectEqual(loadedMD.kind, .markdown)
                try expectEqual(loadedMD.title, "Guide Title")
                if case .single(_, _, _, _, _, let doc, let toc) = loadedMD {
                    try expectEqual(toc.count, 2)
                    try expect(!doc.displayText.contains("HTML comment"), "HTML comments must be stripped")
                    try expect(!doc.displayText.contains("align="), "Raw HTML wrapper tags must be stripped")
                    try expect(doc.displayText.contains("FAQ Title"), "Visible text inside HTML tags must be preserved")
                    try expect(doc.displayText.contains("<div>"), "HTML inside inline backtick code must be preserved")
                    try expect(doc.displayText.contains("• First bullet"))
                    try expect(doc.segments.contains(where: { $0.text == "First bullet" }), "Bullet prefix must not be spoken")
                    try expect(doc.blocks.contains(where: { $0.kind == .heading(level: 1) }))
                    try expect(doc.blocks.contains(where: { $0.kind == .blockquote }))
                } else {
                    try expect(false, "Expected .single for Markdown")
                }

                // Plain text preserves literal Markdown characters (*, _, `, ~)
                let txtURL = dir.appendingPathComponent("notes.txt")
                try "Keep *stars* and _under_ and `ticks` intact.".write(to: txtURL, atomically: true, encoding: .utf8)
                let loadedTxt = try DocumentLoader.loadFile(at: txtURL)
                if case .single(let kind, _, _, _, _, let doc, _) = loadedTxt {
                    try expectEqual(kind, .plainText)
                    try expect(doc.displayText.contains("*stars*"))
                    try expect(doc.displayText.contains("_under_"))
                    try expect(doc.displayText.contains("`ticks`"))
                } else {
                    try expect(false, "Expected .single for plain text")
                }

                // Other plain-text code files (e.g. .json) are supported uniformly
                let jsonURL = dir.appendingPathComponent("data.json")
                try "{\"greeting\": \"hello\"}".write(to: jsonURL, atomically: true, encoding: .utf8)
                try expect(DocumentLoader.isSupportedFileURL(jsonURL))

                // Binary files (PNG signature + NUL bytes) are rejected cleanly
                let pngURL = dir.appendingPathComponent("fake.png")
                try Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00]).write(to: pngURL)
                try expect(!DocumentLoader.isSupportedFileURL(pngURL))

                let binaryTxtURL = dir.appendingPathComponent("corrupt.txt")
                try Data([0x00, 0x01, 0x02, 0x03, 0x00, 0xFF]).write(to: binaryTxtURL)
                var rejectedBinary = false
                do {
                    _ = try DocumentLoader.loadFile(at: binaryTxtURL)
                } catch DocumentLoadError.binaryFileNotSupported {
                    rejectedBinary = true
                }
                try expect(rejectedBinary, "Binary file masquerading as .txt must be rejected")
            }
        }

        await runner.run("PagedTextBook indexes multi-chapter TXT novels & auto-chunks chapterless huge TXT") {
            try await withTempDir("readpop_paged_txt_test") { dir in
                // 1. Multi-chapter Chinese TXT novel
                let novel = """
                序章 起源

                这是序章内容。

                第1章 初入江湖

                第一句正文。第二句正文。

                第2章 风云突变

                第二章第一段。
                """
                let novelURL = dir.appendingPathComponent("novel.txt")
                try novel.write(to: novelURL, atomically: true, encoding: .utf8)

                let loaded = try DocumentLoader.loadFile(at: novelURL)
                if case .pagedText(let book, _, _) = loaded {
                    try expectEqual(book.slices.count, 3)
                    try expectEqual(book.slices[0].title, "序章 起源")
                    try expectEqual(book.slices[1].title, "第1章 初入江湖")
                    try expectEqual(book.slices[2].title, "第2章 风云突变")

                    let ch1 = try PagedTextBook.parseChapter(book: book, at: 1)
                    try expect(ch1.blocks.first?.kind == .heading(level: 2), "Chapter title line should render as heading")
                    try expect(ch1.displayText.contains("第一句正文。"))
                } else {
                    try expect(false, "Multi-chapter TXT must load as .pagedText")
                }

                // 2. Large chapterless TXT (> 128 KB) must auto-slice into bounded pages
                let line = "这是一段没有任何章节标题的长篇纯文本内容，用于验证自动分页不会卡顿。\n"
                let bigText = String(repeating: line, count: 2000) // ~190 KB
                let bigURL = dir.appendingPathComponent("big_plain.txt")
                try bigText.write(to: bigURL, atomically: true, encoding: .utf8)

                let loadedBig = try DocumentLoader.loadFile(at: bigURL)
                if case .pagedText(let bigBook, _, _) = loadedBig {
                    try expect(bigBook.slices.count >= 2, "Large chapterless TXT must auto-chunk into multiple pages")
                    for s in bigBook.slices {
                        try expect(s.byteLength <= PagedTextBook.maxSliceBytes + 8192)
                    }
                    let page0 = try PagedTextBook.parseChapter(book: bigBook, at: 0)
                    try expect(!page0.segments.isEmpty)
                } else {
                    try expect(false, "Large chapterless TXT must load as .pagedText")
                }
            }
        }
    }

    // MARK: - 9. LibraryStore, ReadingSession & Cache Eviction

    static func runLibraryAndSessionTests(_ runner: TestRunner) async {
        await runner.runOnMain("LibraryStore managed copies survive original file deletion, .bak recovery & 0600 perms") {
            try await withTempDir("readpop_library_test") { dir in
                let storeDir = dir.appendingPathComponent("store", isDirectory: true)
                let originalFile = dir.appendingPathComponent("chapter.txt")
                try "First sentence. Second sentence.".write(to: originalFile, atomically: true, encoding: .utf8)

                let store = LibraryStore(baseDirectory: storeDir)
                let savedFile = store.addItem(
                    kind: .plainText,
                    title: "chapter",
                    author: nil,
                    fileURL: originalFile,
                    snippetText: nil,
                    contentHash: TextSegmenter.sha256Hex("First sentence. Second sentence."),
                    chapterIndex: 0,
                    totalChapters: 1,
                    chapterTitle: nil,
                    segmentIndex: 1,
                    totalSegments: 2,
                    segmentSnippet: "Second sentence.",
                    progress: 0.5
                )

                let savedSnippet = store.addItem(
                    kind: .snippet,
                    title: "Quick Note",
                    author: nil,
                    fileURL: nil,
                    snippetText: "Saved excerpt body.",
                    contentHash: TextSegmenter.sha256Hex("Saved excerpt body."),
                    chapterIndex: 0,
                    totalChapters: 1,
                    chapterTitle: nil,
                    segmentIndex: 0,
                    totalSegments: 1,
                    segmentSnippet: "Saved excerpt body.",
                    progress: 1.0
                )

                // Check 0600 permissions on library.json
                let libAttrs = try FileManager.default.attributesOfItem(atPath: storeDir.appendingPathComponent("library.json").path)
                let posixPerms = (libAttrs[.posixPermissions] as? NSNumber)?.intValue ?? 0
                try expectEqual(posixPerms & 0o777, 0o600, "library.json must have 0600 permissions")

                // Delete original file on disk -> Library's managed copy must remain readable!
                try FileManager.default.removeItem(at: originalFile)
                let resolved = try expectNotNil(store.resolveReadableFileURL(for: savedFile))
                try expect(FileManager.default.fileExists(atPath: resolved.path), "Managed copy must survive original file deletion")
                let readBack = try String(contentsOf: resolved, encoding: .utf8)
                try expectEqual(readBack, "First sentence. Second sentence.")

                // Corrupt primary library.json -> reload must recover from library.json.bak
                try "{broken json".write(to: storeDir.appendingPathComponent("library.json"), atomically: true, encoding: .utf8)
                let recoveredStore = LibraryStore(baseDirectory: storeDir)
                try expect(!recoveredStore.items.isEmpty, "Store must recover from library.json.bak")

                // Removing file item cleans up its internal managed copy cleanly
                store.removeItem(id: savedFile.id)
                try expect(!FileManager.default.fileExists(atPath: resolved.path), "Removing from Library cleans up internal managed copy")

                // Removing snippet item cleans up its internal snippet file
                let snippetPath = try expectNotNil(store.managedFileURL(for: savedSnippet)).path
                try expect(FileManager.default.fileExists(atPath: snippetPath))
                store.removeItem(id: savedSnippet.id)
                try expect(!FileManager.default.fileExists(atPath: snippetPath))
            }
        }

        await runner.runOnMain("ReadingSession explicit-only save, EPUB cover skip, auto-advance & snippet fuzzy resume") {
            try await withTempDir("readpop_session_test") { dir in
                let fixtures = try buildTestEPUBFixtures(in: dir)
                let store = LibraryStore(baseDirectory: dir.appendingPathComponent("lib", isDirectory: true))
                let mockProvider = MockTTSProvider(defaultOutcome: .succeedWAV(delaySeconds: 0.0), wavDuration: 0.06)
                let engine = TTSEngine(
                    config: AppConfig.defaults(language: .en),
                    provider: mockProvider,
                    tempRoot: dir.appendingPathComponent("tts_tmp", isDirectory: true),
                    persistConfig: false
                )
                defer { engine.shutdown() }

                let session = ReadingSession(engine: engine, library: store)
                let loadedEPUB = try DocumentLoader.loadFile(at: fixtures.zipEPUB)

                // 1. Opening never auto-adds to Library
                session.open(loadedEPUB, autoPlay: false)
                try expect(!session.isBookmarked, "Opening a file must NOT auto-add it to Library")
                try expect(store.items.isEmpty)
                // Cover (spine 0) is image-only -> automatically lands on spine 1 (Chapter 1)
                try expectEqual(session.currentChapterIndex, 1)

                // 2. Explicit toggleBookmark saves to Library
                session.toggleBookmark()
                try expect(session.isBookmarked)
                try expectEqual(store.items.count, 1)

                // 3. Jump to TOC #sec2 anchor within Chapter 1
                let sec2Entry = try expectNotNil(loadedEPUB.kind == .epub ? session.toc.first(where: { $0.anchor == "sec2" }) : nil)
                session.jumpToTOCEntry(sec2Entry, autoPlay: false)
                let sec2Index = engine.state.activeIndex ?? 0
                try expect(sec2Index > 0, "TOC #fragment jump must advance to sec2 segment")
                session.flushProgressNow()

                // 4. Re-opening the same EPUB resumes at saved chapter & segment
                session.open(loadedEPUB, autoPlay: false)
                try expect(session.isBookmarked)
                try expectEqual(session.currentChapterIndex, 1)
                try expectEqual(engine.state.activeIndex, sec2Index)

                // 5. Seamless cross-chapter sentence & paragraph navigation (next/prev across spine boundary)
                let lastSegOfCh1 = (session.currentDocument?.segments.count ?? 1) - 1
                engine.jumpTo(index: lastSegOfCh1, autoPlay: false)
                session.nextSentence(autoPlay: false)
                try expectEqual(session.currentChapterIndex, 2, "nextSentence at chapter end must cross into next chapter")
                try expectEqual(engine.currentSegmentIndex, 0, "nextSentence crossing chapter must start at segment 0")

                session.previousSentence(autoPlay: false)
                try expectEqual(session.currentChapterIndex, 1, "previousSentence at chapter start must cross back to previous chapter")
                try expectEqual(engine.currentSegmentIndex, lastSegOfCh1, "previousSentence crossing back must land on last segment")

                engine.jumpTo(index: lastSegOfCh1, autoPlay: false)
                session.nextParagraph(autoPlay: false)
                try expectEqual(session.currentChapterIndex, 2, "nextParagraph at last paragraph must cross into next chapter")

                session.previousParagraph(autoPlay: false)
                try expectEqual(session.currentChapterIndex, 1, "previousParagraph at first paragraph must cross back to previous chapter")
                let lastParaOfCh1 = session.currentDocument?.segments.last?.paragraphIndex ?? 0
                let firstSegOfLastPara = session.currentDocument?.segments.firstIndex(where: { $0.paragraphIndex == lastParaOfCh1 }) ?? 0
                try expectEqual(engine.currentSegmentIndex, firstSegOfLastPara, "previousParagraph crossing back must land on last paragraph start")

                // 6. Auto-advance across EPUB Spine chapters when chapter playback finishes
                engine.jumpTo(index: lastSegOfCh1, autoPlay: true)
                let deadline = Date().addingTimeInterval(3.0)
                while session.currentChapterIndex < 2 && Date() < deadline {
                    try await Task.sleep(nanoseconds: 30_000_000)
                }
                try expectEqual(session.currentChapterIndex, 2, "Finishing Chapter 1 must auto-advance to Chapter 2")
            }
        }

        await runner.runOnMain("TTSEngine sliding-window cache eviction keeps long-book cache bounded") {
            try await withTempDir("readpop_evict_test") { dir in
                let mockProvider = MockTTSProvider(defaultOutcome: .succeedWAV(delaySeconds: 0.0), wavDuration: 0.05)
                let engine = TTSEngine(
                    config: AppConfig.defaults(language: .en),
                    provider: mockProvider,
                    tempRoot: dir.appendingPathComponent("tts_evict", isDirectory: true),
                    persistConfig: false
                )
                defer { engine.shutdown() }

                let longText = (1...35).map { "Sentence number \($0) for long-book cache window testing." }.joined(separator: "\n")
                let doc = TextSegmenter.segmentPlainText(longText)
                engine.load(document: doc, startIndex: 0, autoPlay: false)

                // Wait briefly for initial lookahead prefetch around index 0
                try await Task.sleep(nanoseconds: 250_000_000)
                try expect(engine.cachedAudioCount > 0, "Prefetch should populate initial cache")

                // Jump far ahead to index 30 -> old segments [0...10] must be evicted
                engine.jumpTo(index: 30, autoPlay: false)
                engine.evictCacheOutsideWindow(around: 30)
                try expectEqual(engine.cachedAudioCount, 0, "Stale cache entries outside [cur-5 ... cur+15] must be evicted")
            }
        }

        await runner.run("ChapterWindowModel sliding window append, prepend, trim & O(log N) hit-testing") {
            let d1 = TextSegmenter.segmentPlainText("第一章第一句。\n第一章第二句。")
            let d2 = TextSegmenter.segmentPlainText("第二章第一句。\n第二章第二句。")
            let d3 = TextSegmenter.segmentPlainText("第三章第一句。")
            let d4 = TextSegmenter.segmentPlainText("第四章第一句。")
            let d5 = TextSegmenter.segmentPlainText("第五章第一句。")
            let d6 = TextSegmenter.segmentPlainText("第六章第一句。")

            var model = ChapterWindowModel()
            model.reset(with: [(2, "Ch2", d2), (3, "Ch3", d3)])
            try expectEqual(model.chapters.count, 2)
            try expectEqual(model.chapters[0].baseUTF16Offset, 0)
            let expectedCh3Offset = (d2.displayText as NSString).length + ChapterWindowModel.separatorUTF16Length
            try expectEqual(model.chapters[1].baseUTF16Offset, expectedCh3Offset)

            // Prepend Ch1 -> shifts Ch2 and Ch3 offsets cleanly
            let prep = try expectNotNil(model.prepend(chapterIndex: 1, title: "Ch1", document: d1))
            let expectedShift = (d1.displayText as NSString).length + ChapterWindowModel.separatorUTF16Length
            try expectEqual(prep.insertedUTF16Length, expectedShift)
            try expectEqual(model.chapters[0].chapterIndex, 1)
            try expectEqual(model.chapters[1].baseUTF16Offset, expectedShift)

            // Hit-testing finds exact chapterIndex + segmentIndex across combined UTF-16 space
            let ch2Seg1Range = try expectNotNil(model.combinedRange(chapterIndex: 2, segmentIndex: 1))
            let hit = try expectNotNil(model.segment(containing: ch2Seg1Range.location + 1))
            try expectEqual(hit.chapterIndex, 2)
            try expectEqual(hit.segmentIndex, 1)

            // Append past maxWindowChapters (5) and verify trimFirst protects active chapter
            _ = model.append(chapterIndex: 4, title: "Ch4", document: d4)
            _ = model.append(chapterIndex: 5, title: "Ch5", document: d5)
            _ = model.append(chapterIndex: 6, title: "Ch6", document: d6)
            try expectEqual(model.chapters.count, 6)

            // If Ch1 is protected, trimFirst must refuse to evict it
            try expectNil(model.trimFirst(protectedChapterIndex: 1))

            // If Ch4 is active, trimFirst evicts Ch1 and re-zeroes Ch2 at offset 0
            let removed = try expectNotNil(model.trimFirst(protectedChapterIndex: 4))
            try expectEqual(removed.location, 0)
            try expectEqual(removed.length, expectedShift)
            try expectEqual(model.chapters.count, 5)
            try expectEqual(model.chapters[0].chapterIndex, 2)
            try expectEqual(model.chapters[0].baseUTF16Offset, 0)
        }

        await runner.runOnMain("ReadingSession rebinds live session to managed copy & supports seamless un-bookmark / re-bookmark after original deletion") {
            try await withTempDir("readpop-rebind") { dir in
                let fixtures = try buildTestEPUBFixtures(in: dir)
                let store = LibraryStore(baseDirectory: dir.appendingPathComponent("lib", isDirectory: true))
                let mockProvider = MockTTSProvider(defaultOutcome: .succeedWAV(delaySeconds: 0.0), wavDuration: 0.06)
                let engine = TTSEngine(
                    config: AppConfig.defaults(language: .en),
                    provider: mockProvider,
                    tempRoot: dir.appendingPathComponent("tts_tmp", isDirectory: true),
                    persistConfig: false
                )
                let session = ReadingSession(engine: engine, library: store)
                defer {
                    session.shutdown()
                    engine.shutdown()
                }

                let loaded = try DocumentLoader.loadFile(at: fixtures.zipEPUB)
                let originalPath = fixtures.zipEPUB
                session.open(loaded, autoPlay: false)
                try expectEqual(session.currentChapterIndex, 1)

                // 1. Bookmark while open, then immediately delete original EPUB file
                session.toggleBookmark()
                try expect(session.isBookmarked)
                try FileManager.default.removeItem(at: originalPath)
                try expect(!FileManager.default.fileExists(atPath: originalPath.path))

                // 2. Advancing to Chapter 2 inside the SAME live session succeeds via the managed copy
                session.nextChapter(autoPlay: false)
                try expectEqual(session.currentChapterIndex, 2)
                try expect(session.currentDocument?.segments.isEmpty == false)

                // 3. Un-bookmarking while open detaches cleanly: can still navigate chapters AND re-bookmark back!
                session.toggleBookmark()
                try expect(!session.isBookmarked)
                try expect(store.items.isEmpty)
                session.previousChapter(autoPlay: false)
                try expectEqual(session.currentChapterIndex, 1)

                // Re-bookmark immediately after accidental un-bookmark restores full managed copy
                session.toggleBookmark()
                try expect(session.isBookmarked)
                try expectEqual(store.items.count, 1)
                let savedItem = try expectNotNil(store.items.first)
                let resolvedManaged = try expectNotNil(store.resolveReadableFileURL(for: savedItem))
                try expect(FileManager.default.fileExists(atPath: resolvedManaged.path))

                // 4. Replacing a different file at the same original path must NOT match old Library item by path
                try Data("Brand new unrelated plain text at same path.".utf8).write(to: originalPath)
                let differentHash = TextSegmenter.sha256Hex("Brand new unrelated plain text at same path.")
                try expectNil(store.findItem(fileURL: originalPath, contentHash: differentHash))
            }
        }

        await runner.run("DocumentLoader detects Trash paths & unreadable files with localized messages") {
            try await withTempDir("readpop-trash") { dir in
                let fakeTrash = dir.appendingPathComponent(".Trash", isDirectory: true)
                try FileManager.default.createDirectory(at: fakeTrash, withIntermediateDirectories: true)
                let trashedFile = fakeTrash.appendingPathComponent("deleted.epub")
                try Data("placeholder".utf8).write(to: trashedFile)

                try expect(DocumentLoader.isInTrash(trashedFile))
                var caughtTrash = false
                do {
                    _ = try DocumentLoader.loadFile(at: trashedFile)
                } catch DocumentLoadError.fileInTrash(let name) {
                    caughtTrash = (name == "deleted.epub")
                }
                try expect(caughtTrash, "Expected DocumentLoadError.fileInTrash")

                // Unreadable file (chmod 000) maps to permissionDenied
                let lockedFile = dir.appendingPathComponent("locked.txt")
                try Data("secret".utf8).write(to: lockedFile)
                try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: lockedFile.path)
                defer { try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: lockedFile.path) }
                if !FileManager.default.isReadableFile(atPath: lockedFile.path) {
                    var caughtPerm = false
                    do {
                        _ = try DocumentLoader.loadFile(at: lockedFile)
                    } catch DocumentLoadError.permissionDenied(let name) {
                        caughtPerm = (name == "locked.txt")
                    }
                    try expect(caughtPerm, "Expected DocumentLoadError.permissionDenied")
                }
            }
        }

        await runner.run("L10n Library & Chapter strings are non-empty across all 8 languages") {
            let sampleErrors: [DocumentLoadError] = [
                .fileInTrash("book.epub"),
                .permissionDenied("book.epub"),
                .fileNotFound("book.epub"),
                .fileTooLarge("huge.txt", 100),
                .binaryFileNotSupported("bin.dat"),
                .emptyDocument("empty.txt"),
                .unsupportedFileType("photo.png"),
            ]
            for lang in AppLanguage.allCases {
                let s = L10n(language: lang)
                let values = [
                    s.libraryTitle, s.libraryTooltip, s.backToReaderTooltip,
                    s.saveToLibraryTooltip, s.savedInLibraryTooltip, s.librarySearchPlaceholder,
                    s.libraryEmptyTitle, s.libraryEmptySubtitle,
                    s.menuContinueReading, s.menuRemoveFromLibrary,
                    s.tocTooltip, s.tocSearchPlaceholder, s.chapterNumber(3), s.prevChapterTooltip, s.nextChapterTooltip,
                    s.libraryItemCount(1), s.libraryItemCount(3),
                    s.confirmRemoveLibraryTitle("Sample Book"),
                    s.confirmRemoveLibraryMessage,
                    s.confirmRemoveButton,
                    s.cancelButton,
                    s.errorManagedCopyFailed,
                    s.justNow,
                    s.relativeTime(from: Date().addingTimeInterval(-300)),
                    s.relativeTime(from: Date().addingTimeInterval(-7200)),
                    s.relativeTime(from: Date().addingTimeInterval(-172800)),
                ] + sampleErrors.map { s.localizedLoadError($0) }
                for v in values {
                    try expect(!v.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, "Empty Library L10n string for \(lang.rawValue)")
                }
            }
            try expectEqual(L10n.formatProgressPercent(0), "0%")
            try expectEqual(L10n.formatProgressPercent(0.0002), "0.1%")
            try expectEqual(L10n.formatProgressPercent(0.0023), "0.2%")
            try expectEqual(L10n.formatProgressPercent(0.014), "1%")
            try expectEqual(L10n.formatProgressPercent(0.456), "46%")
            try expectEqual(L10n.formatProgressPercent(1.0), "100%")
        }
    }
}
