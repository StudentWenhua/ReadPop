import AppKit
import Foundation

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private static let pidFile = CLIDispatchPaths.default.pidFile
    private static let payloadFile = CLIDispatchPaths.default.payloadFile

    private var engine: TTSEngine!
    private var windowController: ReaderWindowController!
    private var signalSourceUSR1: DispatchSourceSignal?
    private var signalSourceTERM: DispatchSourceSignal?
    private var lastRawHash: Int?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)

        setupSignalHandlers()
        writePIDFile()

        let cfg = AppConfig.load()
        engine = TTSEngine(config: cfg)
        windowController = ReaderWindowController(engine: engine)
        windowController.onCloseRequested = { [weak self] in
            self?.gracefulQuit()
        }

        if !loadLatestPayload(toggleIfSame: false) {
            gracefulQuit()
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        cleanupAndShutdown()
    }

    private func setupSignalHandlers() {
        signal(SIGUSR1, SIG_IGN)
        let usr1 = DispatchSource.makeSignalSource(signal: SIGUSR1, queue: .main)
        usr1.setEventHandler { [weak self] in
            self?.loadLatestPayload(toggleIfSame: true)
        }
        usr1.resume()
        signalSourceUSR1 = usr1

        signal(SIGTERM, SIG_IGN)
        let term = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        term.setEventHandler { [weak self] in
            self?.gracefulQuit()
        }
        term.resume()
        signalSourceTERM = term
    }

    @discardableResult
    private func loadLatestPayload(toggleIfSame: Bool) -> Bool {
        var rawText: String?

        // Claim the pending selection atomically so cleanup cannot remove a newer handoff.
        let claimed = Self.payloadFile.deletingLastPathComponent()
            .appendingPathComponent("readpop_selection_" + UUID().uuidString)
        if rename(Self.payloadFile.path, claimed.path) == 0 {
            defer { try? FileManager.default.removeItem(at: claimed) }
            if let data = try? Data(contentsOf: claimed) {
                rawText = (try? JSONDecoder().decode(DispatchPayload.self, from: data))?.text
            }
        } else if let fileArg = CommandLine.arguments.dropFirst().first(where: { !$0.hasPrefix("-") }) {
            rawText = try? String(contentsOfFile: fileArg, encoding: .utf8)
        }

        guard let text = rawText?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else {
            return false
        }

        let configChanged = engine.reloadConfig()
        if configChanged {
            windowController.refreshFromConfig()
        }

        let newHash = text.hashValue
        if toggleIfSame, !configChanged, let prev = lastRawHash, prev == newHash {
            windowController.presentPanel()
            engine.togglePlayPause()
            return true
        }

        let doc = TextSegmenter.segment(text)
        guard !doc.segments.isEmpty else {
            return false
        }

        lastRawHash = newHash
        windowController.showAndPresent(document: doc)
        return true
    }

    private func writePIDFile() {
        let pid = "\(ProcessInfo.processInfo.processIdentifier)"
        try? pid.write(to: Self.pidFile, atomically: true, encoding: .utf8)
    }

    private func cleanupAndShutdown() {
        engine?.shutdown()
        if let content = try? String(contentsOf: Self.pidFile, encoding: .utf8),
           content.trimmingCharacters(in: .whitespacesAndNewlines) == "\(ProcessInfo.processInfo.processIdentifier)" {
            try? FileManager.default.removeItem(at: Self.pidFile)
        }
    }

    private func gracefulQuit() {
        windowController?.closePanel()
        cleanupAndShutdown()
        NSApp.terminate(nil)
    }
}

if let exitCode = CLIDispatcher.runIfCLI(arguments: CommandLine.arguments) {
    exit(exitCode)
}

MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.run()
}
