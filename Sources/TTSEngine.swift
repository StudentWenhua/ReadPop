import AppKit
import AVFoundation
import Foundation

enum PlaybackState: Equatable {
    case idle
    case buffering(Int)
    case playing(Int)
    case paused(Int)
    case finished
    case error(Int, String)

    var activeIndex: Int? {
        switch self {
        case .buffering(let i), .playing(let i), .paused(let i), .error(let i, _):
            return i
        case .idle, .finished:
            return nil
        }
    }

    var isPlayingOrBuffering: Bool {
        switch self {
        case .playing, .buffering:
            return true
        default:
            return false
        }
    }
}

private struct CacheKey: Hashable, Sendable {
    let documentID: UUID
    let segmentIndex: Int
    let provider: String
    let voice: String
    let rateString: String
}

private final class EngineLifecycleGuard: @unchecked Sendable {
    private let lock = NSLock()
    private var shutDown = false
    private var activeDocumentID = UUID()
    private var prefetchEpoch: UInt64 = 0

    func beginDocument(_ id: UUID) -> UInt64 {
        lock.lock()
        activeDocumentID = id
        prefetchEpoch &+= 1
        let epoch = prefetchEpoch
        lock.unlock()
        return epoch
    }

    @discardableResult
    func bumpPrefetchEpoch() -> UInt64 {
        lock.lock()
        prefetchEpoch &+= 1
        let epoch = prefetchEpoch
        lock.unlock()
        return epoch
    }

    var currentPrefetchEpoch: UInt64 {
        lock.lock()
        let epoch = prefetchEpoch
        lock.unlock()
        return epoch
    }

    func markShutDown() {
        lock.lock()
        shutDown = true
        prefetchEpoch &+= 1
        lock.unlock()
    }

    func isValid(documentID: UUID, requiredPrefetchEpoch: UInt64? = nil) -> Bool {
        lock.lock()
        let docOK = !shutDown && activeDocumentID == documentID
        let epochOK = requiredPrefetchEpoch.map { $0 == prefetchEpoch } ?? true
        lock.unlock()
        return docOK && epochOK
    }
}

@MainActor
final class TTSEngine: NSObject, AVAudioPlayerDelegate {
    var onStateChange: ((PlaybackState) -> Void)?

    private(set) var config: AppConfig
    private(set) var document: SegmentedDocument?
    private(set) var state: PlaybackState = .idle {
        didSet {
            if oldValue != state {
                updateIdleSleepAssertion(for: state)
                onStateChange?(state)
            }
        }
    }

    private var documentID = UUID()
    private var playbackGeneration = 0
    private var currentIndex = 0
    private var currentPlayer: AVAudioPlayer?
    private var currentPlayerURL: URL?
    private var currentPlayerSynthesizedSpeed: Double = 1.0
    private var pausedAtTime: TimeInterval?
    private var playbackWatchdog: Timer?
    private var watchdogLastTime: TimeInterval = 0
    private var watchdogLastProgressAt: Date = .distantPast
    private var pendingJumpTask: Task<Void, Never>?
    private var idleSleepActivity: NSObjectProtocol?
    private var sleepObserver: NSObjectProtocol?

    private let tempRoot: URL
    private let injectedProvider: TTSProvider?
    private let persistConfig: Bool
    private var provider: TTSProvider
    private let priorityRegistry = CancellationRegistry()
    private let prefetchRegistry = CancellationRegistry()
    private let lifecycle = EngineLifecycleGuard()

    private var audioCache: [CacheKey: URL] = [:]
    private var inFlightKeys: Set<CacheKey> = []
    private var prefetchInFlightKeys: Set<CacheKey> = []
    private var prefetchFailedKeys: Set<CacheKey> = []
    private var prefetchAnchorIndex: Int?
    private var inFlightWaiters: [CacheKey: [@MainActor (Result<URL, Error>) -> Void]] = [:]

    private let priorityQueue = DispatchQueue(label: "io.readpop.tts.priority", qos: .userInitiated)
    private let prefetchQueue = DispatchQueue(label: "io.readpop.tts.prefetch", qos: .utility, attributes: .concurrent)

    init(
        config: AppConfig,
        provider: TTSProvider? = nil,
        tempRoot: URL? = nil,
        persistConfig: Bool = true
    ) {
        self.config = config
        self.injectedProvider = provider
        self.persistConfig = persistConfig
        self.provider = provider ?? TTSProviderFactory.makeProvider(for: config)
        self.tempRoot = tempRoot ?? FileManager.default.temporaryDirectory
            .appendingPathComponent(
                "readpop_ui_\(ProcessInfo.processInfo.processIdentifier)_\(UUID().uuidString.prefix(6))",
                isDirectory: true
            )
        super.init()
        try? FileManager.default.createDirectory(at: self.tempRoot, withIntermediateDirectories: true)
        self.sleepObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.willSleepNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.pauseForSystemSleep()
            }
        }
    }

    // MARK: - Public Controls

    @discardableResult
    func reloadConfig(_ newConfig: AppConfig? = nil) -> Bool {
        let updated = newConfig ?? AppConfig.load()
        guard updated != config else { return false }

        let providerChanged =
            updated.provider != config.provider ||
            updated.edgeTtsBin != config.edgeTtsBin ||
            updated.openaiCompatible != config.openaiCompatible ||
            updated.command != config.command

        config = updated
        if providerChanged && injectedProvider == nil {
            provider = TTSProviderFactory.makeProvider(for: updated)
            clearTempCache()
        }
        return true
    }

    func load(document: SegmentedDocument, startIndex: Int = 0, autoPlay: Bool = true) {
        stopPlaybackInternal(terminateSynthesis: true)
        clearTempCache()

        self.document = document
        let newDocID = UUID()
        self.documentID = newDocID
        _ = self.lifecycle.beginDocument(newDocID)

        guard !document.segments.isEmpty else {
            self.currentIndex = 0
            state = .idle
            return
        }
        let clampedStart = max(0, min(document.segments.count - 1, startIndex))
        self.currentIndex = clampedStart

        if autoPlay {
            playSegment(at: clampedStart)
        } else {
            state = .paused(clampedStart)
            schedulePrefetch(after: clampedStart - 1)
        }
    }

    var cachedAudioCount: Int {
        audioCache.count
    }

    var currentSegmentIndex: Int {
        state.activeIndex ?? currentIndex
    }

    var shouldRestartCurrentSentenceOnPrevious: Bool {
        guard let player = currentPlayer else { return false }
        return player.currentTime > 1.8 && currentIndex > 0
    }

    func togglePlayPause() {
        guard let doc = document, !doc.segments.isEmpty else { return }
        pendingJumpTask?.cancel()
        pendingJumpTask = nil

        switch state {
        case .playing(let idx):
            stopPlaybackWatchdog()
            if let player = currentPlayer {
                let captured = player.currentTime
                player.pause()
                pausedAtTime = captured
            } else {
                pausedAtTime = nil
            }
            state = .paused(idx)

        case .buffering(let idx):
            playbackGeneration += 1
            pausedAtTime = nil
            state = .paused(idx)

        case .paused(let idx):
            if let player = currentPlayer {
                let nearEndNow = player.duration > 0 && (player.duration - player.currentTime) <= 0.08
                // If paused right at the end of a sentence, CoreAudio may finish draining its tail buffer
                // and silently reset currentTime to 0 without firing audioPlayerDidFinishPlaying.
                let drainedAfterEOF: Bool = {
                    guard let captured = pausedAtTime, player.duration > 0 else { return false }
                    return (player.duration - captured) <= 0.25 && player.currentTime < 0.05
                }()
                pausedAtTime = nil

                if nearEndNow || drainedAfterEOF {
                    if idx + 1 < doc.segments.count {
                        playSegment(at: idx + 1)
                    } else {
                        stopPlaybackInternal(terminateSynthesis: false)
                        state = .finished
                    }
                    return
                }

                applyLiveSpeedToCurrentPlayer(resumePlayback: true)
                if let activePlayer = currentPlayer {
                    if !activePlayer.isPlaying && !activePlayer.play() {
                        playSegment(at: idx)
                        return
                    }
                    state = .playing(idx)
                    startPlaybackWatchdog(for: activePlayer)
                    schedulePrefetch(after: idx)
                } else {
                    playSegment(at: idx)
                }
            } else {
                pausedAtTime = nil
                playSegment(at: idx)
            }

        case .finished:
            playSegment(at: 0)

        case .error(let idx, _):
            playSegment(at: idx)

        case .idle:
            playSegment(at: 0)
        }
    }

    func jumpTo(index: Int, autoPlay: Bool = true, debounce: Bool = false) {
        guard let doc = document, !doc.segments.isEmpty else { return }
        let clamped = max(0, min(doc.segments.count - 1, index))
        let previousIndex = currentIndex
        currentIndex = clamped

        pendingJumpTask?.cancel()
        pendingJumpTask = nil

        // Cancel stale background prefetch only when jumping outside the current prefetch window
        // so clicking ahead within already-warming sentences reuses in-flight work.
        if clamped < previousIndex || clamped > previousIndex + Self.prefetchLookaheadCount {
            cancelStalePrefetch()
        }

        guard autoPlay else {
            stopPlaybackInternal(terminateSynthesis: false)
            state = .paused(clamped)
            schedulePrefetch(after: clamped - 1)
            return
        }

        // If target is already playable from cache/preparedNext, start with 0ms latency even during stepping
        if debounce && !hasPlayableCache(at: clamped) {
            stopPlaybackInternal(terminateSynthesis: false)
            playbackGeneration += 1
            let gen = playbackGeneration
            state = .buffering(clamped)
            pendingJumpTask = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 120_000_000)
                guard let self, !Task.isCancelled, self.playbackGeneration == gen else { return }
                self.pendingJumpTask = nil
                self.playSegment(at: clamped)
            }
            return
        }

        playSegment(at: clamped)
    }

    func previousSentence() {
        guard let doc = document, !doc.segments.isEmpty else { return }
        if let player = currentPlayer, player.currentTime > 1.8, currentIndex > 0 {
            player.currentTime = 0
            if case .paused(let idx) = state {
                if player.play() {
                    state = .playing(idx)
                    startPlaybackWatchdog(for: player)
                } else {
                    playSegment(at: idx)
                }
            } else if case .playing = state {
                startPlaybackWatchdog(for: player)
            }
            return
        }
        let target = max(0, currentIndex - 1)
        jumpTo(index: target, autoPlay: true, debounce: true)
    }

    func nextSentence() {
        guard let doc = document, !doc.segments.isEmpty else { return }
        let target = min(doc.segments.count - 1, currentIndex + 1)
        jumpTo(index: target, autoPlay: true, debounce: true)
    }

    func previousParagraph() {
        guard let doc = document, !doc.segments.isEmpty else { return }
        let curPara = doc.segments[currentIndex].paragraphIndex
        if let firstOfCur = doc.segments.firstIndex(where: { $0.paragraphIndex == curPara }),
           firstOfCur < currentIndex {
            jumpTo(index: firstOfCur, autoPlay: true, debounce: true)
        } else if curPara > 0,
                  let firstOfPrev = doc.segments.firstIndex(where: { $0.paragraphIndex == curPara - 1 }) {
            jumpTo(index: firstOfPrev, autoPlay: true, debounce: true)
        } else {
            jumpTo(index: 0, autoPlay: true, debounce: true)
        }
    }

    func nextParagraph() {
        guard let doc = document, !doc.segments.isEmpty else { return }
        let curPara = doc.segments[currentIndex].paragraphIndex
        if let firstOfNext = doc.segments.firstIndex(where: { $0.paragraphIndex > curPara }) {
            jumpTo(index: firstOfNext, autoPlay: true, debounce: true)
        }
    }

    func setSpeed(_ speed: Double) {
        let clamped = AppConfig.clampSpeed(speed)
        guard abs(clamped - config.speed) > 0.001 else { return }
        config.speed = clamped
        if persistConfig {
            config.save()
        }

        if currentPlayer != nil {
            let isPlaying: Bool
            if case .playing = state { isPlaying = true } else { isPlaying = false }
            applyLiveSpeedToCurrentPlayer(resumePlayback: isPlaying)
            if isPlaying, let activePlayer = currentPlayer {
                startPlaybackWatchdog(for: activePlayer)
            }
        }
        if let active = state.activeIndex {
            schedulePrefetch(after: active)
        }
    }

    func setVoice(_ voiceID: String) {
        guard voiceID != config.voice else { return }
        config.voice = voiceID
        if persistConfig {
            config.save()
        }

        // Immediately cancel obsolete prefetch for the previous voice so concurrency slots serve the new voice
        cancelStalePrefetch()

        guard let active = state.activeIndex else { return }
        if state.isPlayingOrBuffering {
            playSegment(at: active)
        } else {
            stopPlaybackWatchdog()
            currentPlayer?.delegate = nil
            currentPlayer?.stop()
            currentPlayer = nil
            currentPlayerURL = nil
            schedulePrefetch(after: active - 1)
        }
    }

    func updateFontSize(_ size: Double) {
        config.fontSize = AppConfig.clampFontSize(size)
        if persistConfig {
            config.save()
        }
    }

    func updateAlwaysOnTop(_ pinned: Bool) {
        config.alwaysOnTop = pinned
        if persistConfig {
            config.save()
        }
    }

    func updateLanguage(_ preference: String) {
        let normalized = preference.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty, normalized != config.language else { return }
        config.language = normalized
        if persistConfig {
            config.save()
        }
    }

    func retryCurrent() {
        guard let doc = document, !doc.segments.isEmpty else { return }
        prefetchFailedKeys.removeAll()
        let idx = state.activeIndex ?? currentIndex
        playSegment(at: max(0, min(doc.segments.count - 1, idx)))
    }

    func shutdown() {
        if let observer = sleepObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
            sleepObserver = nil
        }
        releaseIdleSleepAssertion()
        lifecycle.markShutDown()
        stopPlaybackInternal(terminateSynthesis: true)
        clearTempCache()
        try? FileManager.default.removeItem(at: tempRoot)
    }

    private func pauseForSystemSleep() {
        switch state {
        case .playing(let idx):
            stopPlaybackWatchdog()
            currentPlayer?.pause()
            state = .paused(idx)
        case .buffering(let idx):
            playbackGeneration += 1
            state = .paused(idx)
        default:
            break
        }
    }

    private func updateIdleSleepAssertion(for newState: PlaybackState) {
        if newState.isPlayingOrBuffering {
            if idleSleepActivity == nil {
                idleSleepActivity = ProcessInfo.processInfo.beginActivity(
                    options: .idleSystemSleepDisabled,
                    reason: "ReadPop audio playback"
                )
            }
        } else {
            releaseIdleSleepAssertion()
        }
    }

    private func releaseIdleSleepAssertion() {
        if let activity = idleSleepActivity {
            ProcessInfo.processInfo.endActivity(activity)
            idleSleepActivity = nil
        }
    }

    // MARK: - Internal Playback

    var activePlaybackRate: Float? {
        currentPlayer?.rate
    }

    /// Test hook: simulates AVAudioPlayer silently stalling without firing `audioPlayerDidFinishPlaying`.
    func simulatePlaybackStallForTesting() {
        currentPlayer?.delegate = nil
        currentPlayer?.stop()
    }

    /// Test hook: pauses current player right near EOF so tests can verify Space resume advances cleanly.
    func simulatePauseNearEOFForTesting() {
        guard case .playing(let idx) = state, let player = currentPlayer, player.duration > 0.05 else { return }
        stopPlaybackWatchdog()
        player.currentTime = max(0, player.duration - 0.03)
        pausedAtTime = player.currentTime
        player.pause()
        state = .paused(idx)
    }

    private func synthesisSpeed(for targetSpeed: Double) -> Double {
        max(0.5, min(targetSpeed, provider.maxSynthesisSpeed))
    }

    private func playSegment(at index: Int) {
        guard let doc = document, index >= 0, index < doc.segments.count else {
            state = .finished
            return
        }

        let seg = doc.segments[index]
        if seg.text.rangeOfCharacter(from: .alphanumerics) == nil {
            if index + 1 < doc.segments.count {
                playSegment(at: index + 1)
            } else {
                state = .finished
            }
            return
        }

        stopPlaybackInternal(terminateSynthesis: false)
        currentIndex = index
        evictCacheOutsideWindow(around: index)
        playbackGeneration += 1
        let gen = playbackGeneration

        let voice = config.voice
        let targetSpeed = config.speed
        let synthSpeed = synthesisSpeed(for: targetSpeed)
        let rateStr = AppConfig.rateString(forSpeed: synthSpeed)
        let key = CacheKey(
            documentID: documentID,
            segmentIndex: index,
            provider: config.provider,
            voice: voice,
            rateString: rateStr
        )

        if let cachedURL = audioCache[key], FileManager.default.fileExists(atPath: cachedURL.path) {
            startAudioPlayer(url: cachedURL, index: index, synthesizedSpeed: synthSpeed)
            schedulePrefetch(after: index)
            return
        }

        // Reuse already-synthesized audio for this sentence at a nearby speed via AVAudioPlayer.rate
        // so switching speed mid-read transitions with zero buffering stall.
        if let reusable = findReusableCachedAudio(
            segmentIndex: index,
            provider: config.provider,
            voice: voice,
            targetSpeed: targetSpeed,
            ratioBounds: 0.5...2.0
        ) {
            startAudioPlayer(url: reusable.url, index: index, synthesizedSpeed: reusable.synthesizedSpeed)
            schedulePrefetch(after: index)
            return
        }

        // Dispatch active sentence synthesis before updating UI state and without competing
        // prefetch tasks; background prefetch starts once playback begins.
        synthesizeSegment(
            key: key,
            text: seg.text,
            speed: synthSpeed,
            highPriority: true,
            retryOnce: true
        ) { [weak self] result in
            guard let self else { return }
            guard self.playbackGeneration == gen, self.documentID == key.documentID else { return }

            switch result {
            case .success(let url):
                self.startAudioPlayer(url: url, index: index, synthesizedSpeed: synthSpeed)
                self.schedulePrefetch(after: index)
            case .failure(let err):
                if case TTSError.cancelled = err { return }
                let lang = self.config.resolvedLanguage
                let message: String
                if let ttsErr = err as? TTSError {
                    message = ttsErr.localizedDescription(for: lang)
                } else {
                    message = err.localizedDescription
                }
                self.state = .error(index, message)
            }
        }

        state = .buffering(index)
    }

    private func makeConfiguredPlayer(
        url: URL,
        synthesizedSpeed: Double,
        resumeAt time: TimeInterval = 0
    ) throws -> AVAudioPlayer {
        let player = try AVAudioPlayer(contentsOf: url)
        player.delegate = self
        let ratio = Float(max(0.5, min(2.0, config.speed / max(0.5, synthesizedSpeed))))
        // Only enable CoreAudio's Resampler2 rate unit when local rate scaling is actually needed.
        // At 1.0x ratio, direct passthrough avoids macOS AVAudioPlayer EOF stalls completely.
        if abs(ratio - 1.0) > 0.005 {
            player.enableRate = true
            player.rate = ratio
        }
        if time > 0, player.duration > 0 {
            player.currentTime = min(time, max(0, player.duration - 0.05))
        }
        player.prepareToPlay()
        return player
    }

    private func startAudioPlayer(url: URL, index: Int, synthesizedSpeed: Double) {
        stopPlaybackWatchdog()
        currentPlayer?.delegate = nil
        currentPlayer?.stop()
        currentPlayer = nil
        currentPlayerURL = nil
        pausedAtTime = nil

        do {
            var player = try makeConfiguredPlayer(url: url, synthesizedSpeed: synthesizedSpeed)
            if !player.play() {
                // Retry once with a fresh AudioQueue instance if CoreAudio rejected the first start.
                player.delegate = nil
                player.stop()
                player = try makeConfiguredPlayer(url: url, synthesizedSpeed: synthesizedSpeed)
                guard player.play() else {
                    throw TTSError.playbackFailed("AVAudioPlayer failed to start playback")
                }
            }
            self.currentPlayer = player
            self.currentPlayerURL = url
            self.currentPlayerSynthesizedSpeed = synthesizedSpeed
            self.pausedAtTime = nil
            self.state = .playing(index)
            self.startPlaybackWatchdog(for: player)
        } catch {
            let msg: String
            if let ttsErr = error as? TTSError {
                msg = ttsErr.localizedDescription(for: config.resolvedLanguage)
            } else {
                msg = TTSError.playbackFailed(error.localizedDescription)
                    .localizedDescription(for: config.resolvedLanguage)
            }
            self.state = .error(index, msg)
        }
    }

    private func hasPlayableCache(at index: Int) -> Bool {
        let voice = config.voice
        let targetSpeed = config.speed
        let synthSpeed = synthesisSpeed(for: targetSpeed)
        let key = CacheKey(
            documentID: documentID,
            segmentIndex: index,
            provider: config.provider,
            voice: voice,
            rateString: AppConfig.rateString(forSpeed: synthSpeed)
        )
        if let url = audioCache[key], FileManager.default.fileExists(atPath: url.path) {
            return true
        }
        return findReusableCachedAudio(
            segmentIndex: index,
            provider: config.provider,
            voice: voice,
            targetSpeed: targetSpeed,
            ratioBounds: 0.5...2.0
        ) != nil
    }

    private static let prefetchLookaheadCount = 10
    private static let maxPrefetchConcurrency = 2
    private static let cacheKeepBehindCount = 5
    private static let cacheKeepAheadCount = 15

    /// Evicts cached audio files outside `[center - 5 ... center + 15]` so long books
    /// maintain bounded temp disk and memory usage.
    func evictCacheOutsideWindow(around center: Int) {
        let minKeep = center - Self.cacheKeepBehindCount
        let maxKeep = center + Self.cacheKeepAheadCount
        let activeURL = currentPlayerURL
        var keysToRemove: [CacheKey] = []
        for (key, url) in audioCache {
            if key.documentID != documentID || key.segmentIndex < minKeep || key.segmentIndex > maxKeep {
                if url != activeURL {
                    keysToRemove.append(key)
                }
            }
        }
        for key in keysToRemove {
            if let url = audioCache.removeValue(forKey: key) {
                try? FileManager.default.removeItem(at: url)
            }
        }
    }

    private func applyLiveSpeedToCurrentPlayer(resumePlayback: Bool) {
        guard let player = currentPlayer else { return }
        let ratio = Float(max(0.5, min(2.0, config.speed / max(0.5, currentPlayerSynthesizedSpeed))))
        if player.enableRate {
            // Avoid redundant rate writes on resume — writing player.rate forces CoreAudio's
            // AQ Time-stretcher and Bluetooth SpatializationManager to re-initialize mid-sentence.
            if abs(player.rate - ratio) > 0.005 {
                player.rate = ratio
            }
            return
        }
        guard abs(ratio - 1.0) > 0.005, let url = currentPlayerURL else { return }
        let resumeTime = player.currentTime
        player.delegate = nil
        player.stop()
        if let rebuilt = try? makeConfiguredPlayer(
            url: url,
            synthesizedSpeed: currentPlayerSynthesizedSpeed,
            resumeAt: resumeTime
        ) {
            currentPlayer = rebuilt
            if resumePlayback {
                _ = rebuilt.play()
            }
        }
    }

    private func startPlaybackWatchdog(for player: AVAudioPlayer) {
        stopPlaybackWatchdog()
        let expectedPlayerID = ObjectIdentifier(player)
        let startWall = Date()
        let effectiveRate = Double(max(0.5, player.enableRate ? player.rate : 1.0))
        let remainingAudio = max(0.15, player.duration - player.currentTime)
        let maxWallAllowance = (remainingAudio / effectiveRate) + 1.5
        watchdogLastTime = player.currentTime
        watchdogLastProgressAt = startWall

        playbackWatchdog = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                guard case .playing = self.state,
                      let current = self.currentPlayer,
                      ObjectIdentifier(current) == expectedPlayerID else {
                    self.stopPlaybackWatchdog()
                    return
                }

                let now = Date()
                if !current.isPlaying {
                    self.advanceAfterFinished(playerID: expectedPlayerID)
                    return
                }

                let nowTime = current.currentTime
                if abs(nowTime - self.watchdogLastTime) >= 0.005 {
                    self.watchdogLastTime = nowTime
                    self.watchdogLastProgressAt = now
                    return
                }

                let stalledFor = now.timeIntervalSince(self.watchdogLastProgressAt)
                let elapsedWall = now.timeIntervalSince(startWall)
                if stalledFor >= 0.9 || (current.duration > 0 && elapsedWall >= maxWallAllowance) {
                    self.advanceAfterFinished(playerID: expectedPlayerID)
                }
            }
        }
    }

    private func stopPlaybackWatchdog() {
        playbackWatchdog?.invalidate()
        playbackWatchdog = nil
    }

    private func findReusableCachedAudio(
        segmentIndex: Int,
        provider: String,
        voice: String,
        targetSpeed: Double,
        ratioBounds: ClosedRange<Double>
    ) -> (url: URL, synthesizedSpeed: Double)? {
        var best: (url: URL, synthesizedSpeed: Double, diff: Double)?
        for (k, url) in audioCache {
            guard k.documentID == documentID,
                  k.segmentIndex == segmentIndex,
                  k.provider == provider,
                  k.voice == voice,
                  let cachedSpeed = AppConfig.speedFromRate(k.rateString),
                  cachedSpeed > 0,
                  FileManager.default.fileExists(atPath: url.path) else {
                continue
            }
            let ratio = targetSpeed / cachedSpeed
            guard ratioBounds.contains(ratio) else { continue }
            let diff = abs(cachedSpeed - targetSpeed)
            if best == nil || diff < best!.diff {
                best = (url, cachedSpeed, diff)
            }
        }
        return best.map { ($0.url, $0.synthesizedSpeed) }
    }

    private func schedulePrefetch(after index: Int) {
        prefetchAnchorIndex = index
        pumpPrefetchQueue()
    }

    /// Maintains strictly ordered, bounded background prefetch on `@MainActor` (no blocking semaphore threads).
    /// Only actually running tasks are in `inFlightKeys`, so clicking ahead to an unstarted sentence
    /// immediately dispatches on `priorityQueue` without head-of-line blocking.
    private func pumpPrefetchQueue() {
        guard let doc = document, let anchor = prefetchAnchorIndex else { return }
        switch state {
        case .playing, .paused:
            break
        default:
            return
        }

        let voice = config.voice
        let targetSpeed = config.speed
        let synthSpeed = synthesisSpeed(for: targetSpeed)
        let rateStr = AppConfig.rateString(forSpeed: synthSpeed)

        let lower = anchor + 1
        let upper = min(doc.segments.count - 1, anchor + Self.prefetchLookaheadCount)
        guard lower <= upper else { return }

        while prefetchInFlightKeys.count < Self.maxPrefetchConcurrency {
            var nextCandidate: (key: CacheKey, text: String)?
            for nextIdx in lower...upper {
                let seg = doc.segments[nextIdx]
                if seg.text.rangeOfCharacter(from: .alphanumerics) == nil { continue }
                let key = CacheKey(
                    documentID: documentID,
                    segmentIndex: nextIdx,
                    provider: config.provider,
                    voice: voice,
                    rateString: rateStr
                )
                if audioCache[key] != nil || inFlightKeys.contains(key) || prefetchFailedKeys.contains(key) {
                    continue
                }
                if findReusableCachedAudio(
                    segmentIndex: nextIdx,
                    provider: config.provider,
                    voice: voice,
                    targetSpeed: targetSpeed,
                    ratioBounds: 0.65...1.5
                ) != nil {
                    continue
                }
                nextCandidate = (key, seg.text)
                break
            }

            guard let candidate = nextCandidate else { break }
            synthesizeSegment(
                key: candidate.key,
                text: candidate.text,
                speed: synthSpeed,
                highPriority: false,
                retryOnce: true,
                completion: nil
            )
        }
    }

    private func synthesizeSegment(
        key: CacheKey,
        text: String,
        speed: Double,
        highPriority: Bool,
        retryOnce: Bool,
        completion: (@MainActor (Result<URL, Error>) -> Void)?
    ) {
        if let cached = audioCache[key], FileManager.default.fileExists(atPath: cached.path) {
            completion?(.success(cached))
            return
        }

        if inFlightKeys.contains(key) {
            if let completion {
                inFlightWaiters[key, default: []].append(completion)
            }
            return
        }

        inFlightKeys.insert(key)
        if !highPriority {
            prefetchInFlightKeys.insert(key)
        }
        if let completion {
            inFlightWaiters[key, default: []].append(completion)
        }

        let ext = provider.audioFileExtension.isEmpty ? "mp3" : provider.audioFileExtension
        let fileName = "\(key.documentID.uuidString.prefix(8))_\(key.segmentIndex)_\(abs(key.provider.hashValue))_\(abs(key.voice.hashValue))_\(abs(key.rateString.hashValue)).\(ext)"
        let outURL = tempRoot.appendingPathComponent(fileName)
        let provider = self.provider
        let registry = highPriority ? self.priorityRegistry : self.prefetchRegistry
        let lifecycle = self.lifecycle
        let requiredPrefetchEpoch: UInt64? = highPriority ? nil : lifecycle.currentPrefetchEpoch
        let language = config.resolvedLanguage

        let request = TTSRequest(
            text: text,
            voice: key.voice,
            speed: speed,
            rateString: key.rateString,
            outputURL: outURL
        )

        let work: @Sendable () -> Void = {
            guard lifecycle.isValid(documentID: key.documentID, requiredPrefetchEpoch: requiredPrefetchEpoch) else {
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.inFlightKeys.remove(key)
                    self.prefetchInFlightKeys.remove(key)
                    let waiters = self.inFlightWaiters.removeValue(forKey: key) ?? []
                    for waiter in waiters {
                        waiter(.failure(TTSError.cancelled))
                    }
                    if !highPriority {
                        self.pumpPrefetchQueue()
                    }
                }
                return
            }

            var lastError: Error?
            let attempts = retryOnce ? 2 : 1
            let backoffSeconds: TimeInterval = highPriority ? 0.35 : 0.55
            for attempt in 0..<attempts {
                guard lifecycle.isValid(documentID: key.documentID, requiredPrefetchEpoch: requiredPrefetchEpoch) else {
                    lastError = TTSError.cancelled
                    break
                }
                do {
                    try provider.synthesize(
                        request: request,
                        registry: registry,
                        language: language
                    )
                    lastError = nil
                    break
                } catch TTSError.cancelled {
                    lastError = TTSError.cancelled
                    break
                } catch {
                    lastError = error
                    let isRetryable = (error as? TTSError)?.isRetryable ?? true
                    if isRetryable && attempt + 1 < attempts {
                        // Interruptible backoff in 50ms slices so jumps/voice switches/shutdown cancel immediately.
                        let deadline = Date().addingTimeInterval(backoffSeconds)
                        while Date() < deadline {
                            if !lifecycle.isValid(documentID: key.documentID, requiredPrefetchEpoch: requiredPrefetchEpoch) {
                                lastError = TTSError.cancelled
                                break
                            }
                            Thread.sleep(forTimeInterval: 0.05)
                        }
                        if case TTSError.cancelled? = lastError {
                            break
                        }
                    } else {
                        break
                    }
                }
            }

            let finalError = lastError
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.inFlightKeys.remove(key)
                self.prefetchInFlightKeys.remove(key)
                let waiters = self.inFlightWaiters.removeValue(forKey: key) ?? []

                if let finalError {
                    try? FileManager.default.removeItem(at: outURL)
                    let isCancelled: Bool
                    if case TTSError.cancelled = finalError { isCancelled = true } else { isCancelled = false }
                    if !highPriority && !isCancelled && self.documentID == key.documentID {
                        self.prefetchFailedKeys.insert(key)
                    }
                    // If a playback waiter joined a background prefetch that failed retryably,
                    // immediately give it a single high-priority retry instead of failing silently.
                    let isRetryable = (finalError as? TTSError)?.isRetryable ?? true
                    if !highPriority && !waiters.isEmpty && isRetryable
                        && self.documentID == key.documentID && lifecycle.isValid(documentID: key.documentID) {
                        self.synthesizeSegment(
                            key: key,
                            text: text,
                            speed: speed,
                            highPriority: true,
                            retryOnce: false
                        ) { retryResult in
                            for waiter in waiters {
                                waiter(retryResult)
                            }
                        }
                        return
                    }
                    for waiter in waiters {
                        waiter(.failure(finalError))
                    }
                    if !highPriority {
                        self.pumpPrefetchQueue()
                    }
                } else {
                    if self.documentID == key.documentID && lifecycle.isValid(documentID: key.documentID) {
                        self.audioCache[key] = outURL
                        // Any successful synthesis confirms backend health; clear transient prefetch failures.
                        self.prefetchFailedKeys.removeAll()
                    } else {
                        try? FileManager.default.removeItem(at: outURL)
                    }
                    for waiter in waiters {
                        waiter(.success(outURL))
                    }
                    if !highPriority {
                        self.pumpPrefetchQueue()
                    }
                }
            }
        }

        if highPriority {
            priorityQueue.async(execute: work)
        } else {
            prefetchQueue.async(execute: work)
        }
    }

    private func cancelStalePrefetch() {
        lifecycle.bumpPrefetchEpoch()
        prefetchRegistry.cancelAll()
        inFlightKeys.subtract(prefetchInFlightKeys)
        prefetchInFlightKeys.removeAll()
        prefetchFailedKeys.removeAll()
    }

    private func stopPlaybackInternal(terminateSynthesis: Bool) {
        stopPlaybackWatchdog()
        pendingJumpTask?.cancel()
        pendingJumpTask = nil
        currentPlayer?.delegate = nil
        currentPlayer?.stop()
        currentPlayer = nil
        currentPlayerURL = nil
        pausedAtTime = nil
        if terminateSynthesis {
            playbackGeneration += 1
            lifecycle.bumpPrefetchEpoch()
            priorityRegistry.cancelAll()
            prefetchRegistry.cancelAll()
            inFlightKeys.removeAll()
            prefetchInFlightKeys.removeAll()
            prefetchFailedKeys.removeAll()
            prefetchAnchorIndex = nil
            let waiters = inFlightWaiters.values.flatMap { $0 }
            inFlightWaiters.removeAll()
            for waiter in waiters {
                waiter(.failure(TTSError.cancelled))
            }
        }
    }

    private func clearTempCache() {
        for url in audioCache.values {
            try? FileManager.default.removeItem(at: url)
        }
        audioCache.removeAll()
    }

    private func advanceAfterFinished(playerID: ObjectIdentifier) {
        guard let current = self.currentPlayer, ObjectIdentifier(current) == playerID else { return }
        stopPlaybackWatchdog()
        current.delegate = nil
        current.stop()
        self.currentPlayer = nil
        self.currentPlayerURL = nil

        guard let doc = self.document else {
            self.state = .idle
            return
        }
        if self.currentIndex + 1 < doc.segments.count {
            self.playSegment(at: self.currentIndex + 1)
        } else {
            self.state = .finished
        }
    }

    // MARK: - AVAudioPlayerDelegate

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        let finishedPlayerID = ObjectIdentifier(player)
        Task { @MainActor [weak self] in
            self?.advanceAfterFinished(playerID: finishedPlayerID)
        }
    }

    nonisolated func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: (any Error)?) {
        let failedPlayerID = ObjectIdentifier(player)
        let detail = error?.localizedDescription ?? "Audio decode error"
        Task { @MainActor [weak self] in
            guard let self else { return }
            guard let current = self.currentPlayer, ObjectIdentifier(current) == failedPlayerID else { return }
            self.stopPlaybackWatchdog()
            current.delegate = nil
            current.stop()
            self.currentPlayer = nil
            self.currentPlayerURL = nil
            let msg = TTSError.playbackFailed(detail)
                .localizedDescription(for: self.config.resolvedLanguage)
            self.state = .error(self.currentIndex, msg)
        }
    }
}
