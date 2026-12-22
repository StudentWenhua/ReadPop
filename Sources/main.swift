import AppKit
import Foundation

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private static let pidFile = CLIDispatchPaths.default.pidFile
    private static let payloadFile = CLIDispatchPaths.default.payloadFile

    private var engine: TTSEngine!
    private var library: LibraryStore!
    private var session: ReadingSession!
    private var windowController: ReaderWindowController!
    private var signalSourceUSR1: DispatchSourceSignal?
    private var signalSourceTERM: DispatchSourceSignal?
    private var lastContentHash: String?

    private var pendingOpenURLs: [URL] = []
    private var handledIncomingContent = false
    private var deferredLibraryTask: Task<Void, Never>?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        NSApp.servicesProvider = self

        setupSignalHandlers()
        writePIDFile()

        let cfg = AppConfig.load()
        engine = TTSEngine(config: cfg)
        library = LibraryStore()
        session = ReadingSession(engine: engine, library: library)
        windowController = ReaderWindowController(session: session)
        windowController.onCloseRequested = { [weak self] in
            self?.gracefulQuit()
        }

        // 1. Files delivered before applicationDidFinishLaunching (cold Finder Open With / `open -a`)
        if !pendingOpenURLs.isEmpty {
            let urls = pendingOpenURLs
            pendingOpenURLs.removeAll()
            if openFirstSupportedURL(urls) {
                handledIncomingContent = true
                return
            }
        }

        // 2. CLI IPC payload (`readpop --text`, `readpop <file>`, `readpop --clipboard`, `readpop --library`)
        if loadLatestPayload(toggleIfSame: false) {
            handledIncomingContent = true
            return
        }

        // 3. Direct App launch (Spotlight / Finder) vs cold macOS NSServices invocation.
        // Wait briefly so an immediate NSServices callback arrives without flashing the Library view.
        deferredLibraryTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 150_000_000)
            guard let self, !Task.isCancelled, !self.handledIncomingContent else { return }
            self.windowController.showLibrary(present: true)
        }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        guard !urls.isEmpty else { return }
        if windowController == nil {
            pendingOpenURLs.append(contentsOf: urls)
            return
        }
        cancelDeferredLibrary()
        handledIncomingContent = true
        _ = openFirstSupportedURL(urls)
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        guard windowController != nil else { return true }
        cancelDeferredLibrary()
        if !session.hasActiveDocument {
            windowController.showLibrary(present: true)
        } else {
            windowController.presentPanel()
        }
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        cleanupAndShutdown()
    }

    // MARK: - Native macOS NSServices

    @objc func handleReadSelection(
        _ pboard: NSPasteboard,
        userData: String?,
        error: AutoreleasingUnsafeMutablePointer<NSString?>
    ) {
        cancelDeferredLibrary()
        handledIncomingContent = true

        // Check file URLs first so Finder file selections read the file rather than its filename string.
        let fileURLs = DocumentLoader.extractFileURLs(from: pboard)
        if !fileURLs.isEmpty {
            if !openFirstSupportedURL(fileURLs) {
                quitIfNoVisibleSession()
            }
            return
        }

        if let text = pboard.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines),
           !text.isEmpty {
            presentText(text, toggleIfSame: true)
            return
        }

        quitIfNoVisibleSession()
    }

    @objc func handleReadClipboard(
        _ pboard: NSPasteboard,
        userData: String?,
        error: AutoreleasingUnsafeMutablePointer<NSString?>
    ) {
        cancelDeferredLibrary()
        handledIncomingContent = true

        let general = NSPasteboard.general
        let fileURLs = DocumentLoader.extractFileURLs(from: general)
        if !fileURLs.isEmpty {
            // If clipboard holds files (e.g. a Finder-copied image), never fall back to reading the filename string.
            if !openFirstSupportedURL(fileURLs) {
                quitIfNoVisibleSession()
            }
            return
        }

        if let text = general.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines),
           !text.isEmpty {
            presentText(text, toggleIfSame: true)
            return
        }

        quitIfNoVisibleSession()
    }

    // MARK: - Signal Handling & IPC Payload

    private func setupSignalHandlers() {
        signal(SIGUSR1, SIG_IGN)
        let usr1 = DispatchSource.makeSignalSource(signal: SIGUSR1, queue: .main)
        usr1.setEventHandler { [weak self] in
            self?.cancelDeferredLibrary()
            self?.handledIncomingContent = true
            _ = self?.loadLatestPayload(toggleIfSame: true)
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
        var payload: DispatchPayload?

        // Claim the pending payload atomically so cleanup cannot remove a newer handoff.
        let claimed = Self.payloadFile.deletingLastPathComponent()
            .appendingPathComponent("readpop_selection_" + UUID().uuidString)
        if rename(Self.payloadFile.path, claimed.path) == 0 {
            defer { try? FileManager.default.removeItem(at: claimed) }
            if let data = try? Data(contentsOf: claimed) {
                payload = try? JSONDecoder().decode(DispatchPayload.self, from: data)
            }
        } else if let fileArg = CommandLine.arguments.dropFirst().first(where: { !$0.hasPrefix("-") }) {
            let url = URL(fileURLWithPath: fileArg).standardizedFileURL
            if FileManager.default.fileExists(atPath: url.path) {
                payload = DispatchPayload(filePath: url.path)
            }
        }

        guard let payload else { return false }

        if payload.openLibrary == true {
            syncConfigIfNeeded()
            windowController.showLibrary(present: true)
            return true
        }

        if let filePath = payload.filePath, !filePath.isEmpty {
            let url = URL(fileURLWithPath: filePath).standardizedFileURL
            return openFirstSupportedURL([url])
        }

        if let rawText = payload.text?.trimmingCharacters(in: .whitespacesAndNewlines), !rawText.isEmpty {
            return presentText(rawText, toggleIfSame: toggleIfSame)
        }

        return false
    }

    @discardableResult
    private func openFirstSupportedURL(_ urls: [URL]) -> Bool {
        let normalized = urls.compactMap { DocumentLoader.normalizeFileURL($0) }
        let target: URL
        if let supported = normalized.first(where: { DocumentLoader.isSupportedFileURL($0) }) {
            target = supported
        } else if let trashed = normalized.first(where: { DocumentLoader.isInTrash($0) }) {
            target = trashed
        } else {
            return false
        }
        let configChanged = syncConfigIfNeeded()
        do {
            let loaded = try DocumentLoader.loadFile(at: target)
            if !configChanged, let prev = lastContentHash, prev == loaded.contentHash,
               session.loaded?.contentHash == loaded.contentHash {
                windowController.presentPanel()
                engine.togglePlayPause()
                return true
            }
            lastContentHash = loaded.contentHash
            windowController.showLoadedDocument(loaded, autoPlay: true)
            return true
        } catch {
            let l10n = L10n(language: engine.config.resolvedLanguage)
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = "ReadPop"
            alert.informativeText = l10n.localizedLoadError(error)
            NSApp.activate(ignoringOtherApps: true)
            alert.runModal()
            return false
        }
    }

    @discardableResult
    private func presentText(_ rawText: String, toggleIfSame: Bool) -> Bool {
        let configChanged = syncConfigIfNeeded()
        let newHash = TextSegmenter.sha256Hex(rawText)
        if toggleIfSame, !configChanged, let prev = lastContentHash, prev == newHash {
            windowController.presentPanel()
            engine.togglePlayPause()
            return true
        }

        guard let loaded = try? DocumentLoader.loadSnippet(rawText) else {
            return false
        }
        lastContentHash = newHash
        windowController.showLoadedDocument(loaded, autoPlay: true)
        return true
    }

    @discardableResult
    private func syncConfigIfNeeded() -> Bool {
        let changed = engine.reloadConfig()
        if changed {
            windowController.refreshFromConfig()
        }
        return changed
    }

    private func cancelDeferredLibrary() {
        deferredLibraryTask?.cancel()
        deferredLibraryTask = nil
    }

    private func quitIfNoVisibleSession() {
        if !session.hasActiveDocument {
            gracefulQuit()
        }
    }

    private func writePIDFile() {
        let pid = "\(ProcessInfo.processInfo.processIdentifier)"
        try? pid.write(to: Self.pidFile, atomically: true, encoding: .utf8)
    }

    private func cleanupAndShutdown() {
        cancelDeferredLibrary()
        session?.flushProgressNow()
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

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.run()
