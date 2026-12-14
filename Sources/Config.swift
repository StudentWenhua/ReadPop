import Foundation

struct VoiceOption: Equatable, Sendable {
    let id: String
    let displayTitle: String
}

let availableSpeeds: [Double] = [0.5, 0.75, 1.0, 1.25, 1.5, 1.75, 2.0, 2.25, 2.5, 2.75, 3.0]
let availableFontSizes: [Double] = [12, 14, 16, 18, 20, 22, 24, 28]

struct OpenAICompatibleConfig: Codable, Equatable, Sendable {
    static let defaultVoices: [String] = [
        "alloy", "echo", "fable", "onyx", "nova", "shimmer"
    ]

    var baseURL: String
    var apiKey: String
    var model: String
    var responseFormat: String
    var timeoutSeconds: Double
    var voices: [String]?

    enum CodingKeys: String, CodingKey {
        case baseURL = "base_url"
        case apiKey = "api_key"
        case model
        case responseFormat = "response_format"
        case timeoutSeconds = "timeout_seconds"
        case voices
    }

    static var defaults: OpenAICompatibleConfig {
        OpenAICompatibleConfig(
            baseURL: "https://api.openai.com/v1",
            apiKey: "env:OPENAI_API_KEY",
            model: "tts-1",
            responseFormat: "mp3",
            timeoutSeconds: 30.0,
            voices: nil
        )
    }

    init(
        baseURL: String = "https://api.openai.com/v1",
        apiKey: String = "env:OPENAI_API_KEY",
        model: String = "tts-1",
        responseFormat: String = "mp3",
        timeoutSeconds: Double = 30.0,
        voices: [String]? = nil
    ) {
        self.baseURL = baseURL
        self.apiKey = apiKey
        self.model = model
        self.responseFormat = responseFormat
        self.timeoutSeconds = timeoutSeconds > 0 ? timeoutSeconds : 30.0
        self.voices = voices
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let d = Self.defaults
        self.baseURL = try container.decodeIfPresent(String.self, forKey: .baseURL) ?? d.baseURL
        self.apiKey = try container.decodeIfPresent(String.self, forKey: .apiKey) ?? d.apiKey
        self.model = try container.decodeIfPresent(String.self, forKey: .model) ?? d.model
        let fmt = try container.decodeIfPresent(String.self, forKey: .responseFormat) ?? d.responseFormat
        self.responseFormat = fmt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? d.responseFormat : fmt
        let timeout = try container.decodeIfPresent(Double.self, forKey: .timeoutSeconds) ?? d.timeoutSeconds
        self.timeoutSeconds = timeout > 0 ? timeout : d.timeoutSeconds
        self.voices = try container.decodeIfPresent([String].self, forKey: .voices)
    }

    var effectiveVoices: [String] {
        let cleaned = (voices ?? [])
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        return cleaned.isEmpty ? Self.defaultVoices : cleaned
    }

    static func resolveSecret(
        _ raw: String,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("env:") else {
            return trimmed
        }
        let varName = String(trimmed.dropFirst(4)).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !varName.isEmpty else { return "" }
        return environment[varName]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }
}

struct CommandProviderConfig: Codable, Equatable, Sendable {
    var argv: [String]?
    var shellCommand: String?
    var outputExtension: String
    var timeoutSeconds: Double
    var voices: [String]?

    enum CodingKeys: String, CodingKey {
        case argv
        case shellCommand = "shell_command"
        case outputExtension = "output_extension"
        case timeoutSeconds = "timeout_seconds"
        case voices
    }

    init(
        argv: [String]? = nil,
        shellCommand: String? = nil,
        outputExtension: String = "mp3",
        timeoutSeconds: Double = 30.0,
        voices: [String]? = nil
    ) {
        self.argv = argv
        self.shellCommand = shellCommand
        let ext = outputExtension
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "."))
        self.outputExtension = ext.isEmpty ? "mp3" : ext
        self.timeoutSeconds = timeoutSeconds > 0 ? timeoutSeconds : 30.0
        self.voices = voices
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let argv = try container.decodeIfPresent([String].self, forKey: .argv)
        let shellCommand = try container.decodeIfPresent(String.self, forKey: .shellCommand)
        let rawExt = try container.decodeIfPresent(String.self, forKey: .outputExtension) ?? "mp3"
        let timeout = try container.decodeIfPresent(Double.self, forKey: .timeoutSeconds) ?? 30.0
        let voices = try container.decodeIfPresent([String].self, forKey: .voices)
        self.init(
            argv: argv,
            shellCommand: shellCommand,
            outputExtension: rawExt,
            timeoutSeconds: timeout,
            voices: voices
        )
    }
}

struct AppConfig: Codable, Equatable, Sendable {
    var provider: String
    var voice: String
    var speed: Double
    var rate: String?
    var fontSize: Double
    var alwaysOnTop: Bool
    var language: String
    var edgeTtsBin: String
    var openaiCompatible: OpenAICompatibleConfig?
    var command: CommandProviderConfig?

    enum CodingKeys: String, CodingKey {
        case provider
        case voice
        case speed
        case rate
        case fontSize = "font_size"
        case alwaysOnTop = "always_on_top"
        case language
        case edgeTtsBin = "edge_tts_bin"
        case openaiCompatible = "openai_compatible"
        case command
    }

    static var configURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".config/readpop/config.json")
    }

    static func resolveDefaultEdgeBin(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        var candidates = [
            "\(home)/.local/bin/edge-tts",
            "/opt/homebrew/bin/edge-tts",
            "/usr/local/bin/edge-tts",
        ]
        if let pathEnv = environment["PATH"] {
            for dir in pathEnv.split(separator: ":") {
                let candidate = "\(dir)/edge-tts"
                if !candidates.contains(candidate) {
                    candidates.append(candidate)
                }
            }
        }
        for path in candidates where FileManager.default.isExecutableFile(atPath: path) {
            return path
        }
        return "\(home)/.local/bin/edge-tts"
    }

    static func defaultVoice(for language: AppLanguage) -> String {
        switch language {
        case .en: return "en-US-EmmaMultilingualNeural"
        case .zhHans: return "zh-CN-YunxiNeural"
        case .zhHant: return "zh-TW-HsiaoChenNeural"
        case .ja: return "ja-JP-NanamiNeural"
        case .ko: return "ko-KR-SunHiNeural"
        case .es: return "es-ES-ElviraNeural"
        case .fr: return "fr-FR-YvetteNeural"
        case .de: return "de-DE-TanjaNeural"
        }
    }

    static func defaults(language: AppLanguage) -> AppConfig {
        AppConfig(
            provider: "edge-tts",
            voice: defaultVoice(for: language),
            speed: 1.0,
            rate: rateString(forSpeed: 1.0),
            fontSize: 16.0,
            alwaysOnTop: true,
            language: "auto",
            edgeTtsBin: resolveDefaultEdgeBin(),
            openaiCompatible: nil,
            command: nil
        )
    }

    static var defaults: AppConfig {
        defaults(language: L10n.resolve(preference: "auto"))
    }

    var resolvedLanguage: AppLanguage {
        L10n.resolve(preference: language)
    }

    /// Convert speed multiplier (e.g. 0.5 -> "-50%", 2.0 -> "+100%") to edge-tts rate string.
    static func rateString(forSpeed speed: Double) -> String {
        let pct = Int(round((speed - 1.0) * 100.0))
        return pct >= 0 ? "+\(pct)%" : "\(pct)%"
    }

    /// Parse legacy edge-tts rate string (e.g. "+100%", "-50%") to speed multiplier.
    static func speedFromRate(_ rate: String) -> Double? {
        let trimmed = rate.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasSuffix("%") else { return nil }
        guard let pct = Double(trimmed.dropLast()) else { return nil }
        return clampSpeed(1.0 + pct / 100.0)
    }

    static func clampSpeed(_ speed: Double) -> Double {
        max(0.5, min(4.0, speed))
    }

    static func clampFontSize(_ size: Double) -> Double {
        max(12.0, min(28.0, size))
    }

    static func load(from url: URL? = nil) -> AppConfig {
        var cfg = AppConfig.defaults
        let sourceURL = url ?? configURL

        guard let data = try? Data(contentsOf: sourceURL),
              let raw = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return cfg
        }

        if let lang = raw["language"] as? String,
           !lang.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            cfg.language = lang.trimmingCharacters(in: .whitespacesAndNewlines)
            cfg.voice = defaultVoice(for: cfg.resolvedLanguage)
        }

        if let p = raw["provider"] as? String,
           !p.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            cfg.provider = p.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        if let oaiDict = raw["openai_compatible"] as? [String: Any],
           let oaiData = try? JSONSerialization.data(withJSONObject: oaiDict),
           let decoded = try? JSONDecoder().decode(OpenAICompatibleConfig.self, from: oaiData) {
            cfg.openaiCompatible = decoded
        }

        if let cmdDict = raw["command"] as? [String: Any],
           let cmdData = try? JSONSerialization.data(withJSONObject: cmdDict),
           let decoded = try? JSONDecoder().decode(CommandProviderConfig.self, from: cmdData) {
            cfg.command = decoded
        }

        if let v = raw["voice"] as? String,
           !v.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            cfg.voice = v.trimmingCharacters(in: .whitespacesAndNewlines)
        } else if cfg.provider.lowercased() == "openai-compatible" {
            cfg.voice = (cfg.openaiCompatible ?? .defaults).effectiveVoices.first ?? "alloy"
        } else if cfg.provider.lowercased() == "command",
                  let firstVoice = cfg.command?.voices?.first(where: { !$0.isEmpty }) {
            cfg.voice = firstVoice
        }

        if let num = numericValue(raw["speed"]) {
            cfg.speed = clampSpeed(num)
        } else if let r = raw["rate"] as? String, let parsed = speedFromRate(r) {
            cfg.speed = parsed
        }
        cfg.rate = rateString(forSpeed: cfg.speed)

        if let fs = numericValue(raw["font_size"]) {
            cfg.fontSize = clampFontSize(fs)
        }
        if let pin = raw["always_on_top"] as? Bool {
            cfg.alwaysOnTop = pin
        }
        if let bin = raw["edge_tts_bin"] as? String,
           !bin.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            cfg.edgeTtsBin = bin.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        return cfg
    }

    func save(to url: URL? = nil) {
        let targetURL = url ?? Self.configURL
        var copy = self
        copy.speed = Self.clampSpeed(speed)
        copy.rate = nil
        let dir = targetURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        if let data = try? encoder.encode(copy) {
            try? data.write(to: targetURL, options: .atomic)
        }
    }

    @discardableResult
    static func ensureConfigFileExists(at url: URL? = nil) -> URL {
        let targetURL = url ?? Self.configURL
        if !FileManager.default.fileExists(atPath: targetURL.path) {
            let cfg = url == nil ? load() : defaults
            cfg.save(to: targetURL)
        }
        return targetURL
    }

    func voiceOptions(language: AppLanguage? = nil) -> [VoiceOption] {
        let lang = language ?? resolvedLanguage
        var options: [VoiceOption]

        switch provider.lowercased() {
        case "openai-compatible", "openai":
            let ids = (openaiCompatible ?? .defaults).effectiveVoices
            options = ids.map { VoiceOption(id: $0, displayTitle: $0) }
        case "command", "custom":
            let ids = (command?.voices ?? [])
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            options = ids.map { VoiceOption(id: $0, displayTitle: $0) }
        default:
            options = L10n(language: lang).edgeVoiceOptions
        }

        if !voice.isEmpty && !options.contains(where: { $0.id == voice }) {
            options.append(VoiceOption(id: voice, displayTitle: voice))
        }
        if options.isEmpty {
            options.append(VoiceOption(id: "default", displayTitle: "default"))
        }
        return options
    }

    private static func numericValue(_ value: Any?) -> Double? {
        guard let number = value as? NSNumber,
              CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        return number.doubleValue
    }
}
