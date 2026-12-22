import Foundation

@MainActor
final class ReadingSession {
    let engine: TTSEngine
    let library: LibraryStore

    var onSessionChanged: (() -> Void)?
    var onPlaybackStateChanged: ((PlaybackState) -> Void)?
    var onError: ((String) -> Void)?

    private(set) var loaded: LoadedDocument?
    private(set) var currentChapterIndex: Int = 0
    private(set) var currentDocument: SegmentedDocument?
    private(set) var activeLibraryItemID: UUID?

    private var chapterCache: [Int: SegmentedDocument] = [:]
    private var preParseTask: Task<Void, Never>?
    private var progressSaveTask: Task<Void, Never>?
    private var isAdvancingChapter = false
    /// Session-scoped detached temp file created when un-bookmarking an active file-backed document,
    /// allowing seamless continued reading & instant re-bookmarking until switching documents or quitting.
    private var detachedFileURL: URL?

    init(engine: TTSEngine, library: LibraryStore) {
        self.engine = engine
        self.library = library
        self.engine.onStateChange = { [weak self] state in
            self?.handleEngineStateChange(state)
        }
    }

    // MARK: - Computed Properties

    /// Unique identity for the currently loaded book/document so the UI knows when a completely
    /// new book was opened vs. moving between chapters of the same book.
    private(set) var documentGeneration: UInt64 = 0

    var hasActiveDocument: Bool {
        loaded != nil && currentDocument != nil
    }

    var isBookmarked: Bool {
        guard let id = activeLibraryItemID else { return false }
        return library.item(withID: id) != nil
    }

    var documentTitle: String {
        loaded?.title ?? "ReadPop"
    }

    var chaptersCount: Int {
        guard let loaded else { return 0 }
        switch loaded {
        case .epub(let book, _, _): return book.spine.count
        case .pagedText(let book, _, _): return book.slices.count
        case .single: return 1
        }
    }

    var toc: [TOCEntry] {
        guard let loaded else { return [] }
        switch loaded {
        case .epub(let book, _, _): return book.toc
        case .pagedText(let book, _, _): return book.toc
        case .single(_, _, _, _, _, _, let toc): return toc
        }
    }

    var hasNavigationBar: Bool {
        chaptersCount > 1 || toc.count > 1
    }

    var currentChapterTitle: String {
        guard let loaded else { return "" }
        switch loaded {
        case .epub(let book, _, _):
            if currentChapterIndex >= 0, currentChapterIndex < book.spine.count {
                if let t = book.spine[currentChapterIndex].title, !t.isEmpty {
                    return t
                }
            }
            if let doc = currentDocument,
               let heading = doc.blocks.first(where: {
                   if case .heading = $0.kind { return true }
                   return false
               }) {
                let text = (doc.displayText as NSString).substring(with: heading.displayRange)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if !text.isEmpty && text.count <= 48 {
                    return text
                }
            }
            return L10n(language: engine.config.resolvedLanguage).chapterNumber(currentChapterIndex + 1)

        case .pagedText(let book, _, _):
            if currentChapterIndex >= 0, currentChapterIndex < book.slices.count,
               let t = book.slices[currentChapterIndex].title, !t.isEmpty {
                return t
            }
            return L10n(language: engine.config.resolvedLanguage).chapterNumber(currentChapterIndex + 1)

        case .single(_, let title, _, _, _, _, let toc):
            if let activeSeg = engine.state.activeIndex,
               let doc = currentDocument,
               !toc.isEmpty {
                var matchedTitle: String?
                for entry in toc {
                    if let anchor = entry.anchor,
                       let segIdx = doc.anchorToSegment[anchor],
                       segIdx <= activeSeg {
                        matchedTitle = entry.title
                    }
                }
                if let matchedTitle { return matchedTitle }
            }
            return toc.first?.title ?? title
        }
    }

    var canGoPreviousChapter: Bool {
        chaptersCount > 1 && currentChapterIndex > 0
    }

    var canGoNextChapter: Bool {
        chaptersCount > 1 && currentChapterIndex + 1 < chaptersCount
    }

    // MARK: - Opening Documents

    /// Opens a loaded document strictly into the Reader view.
    /// Does NOT auto-add to Library; if already saved in Library, resumes its saved position.
    func open(
        _ newLoaded: LoadedDocument,
        startChapter: Int? = nil,
        startSegment: Int? = nil,
        autoPlay: Bool = true
    ) {
        flushProgressNow()
        preParseTask?.cancel()
        preParseTask = nil
        chapterCache.removeAll()
        documentGeneration &+= 1
        cleanupDetachedFile(preserving: newLoaded.fileURL)

        let existing = library.findItem(fileURL: newLoaded.fileURL, contentHash: newLoaded.contentHash)
        // If this exact content is already saved in the Library with a managed copy, bind immediately
        // to ReadPop's internal copy so it is completely decoupled from external files.
        var effectiveLoaded = newLoaded
        if let existing,
           existing.contentHash == newLoaded.contentHash,
           existing.kind != .snippet,
           let managedURL = library.managedFileURL(for: existing),
           FileManager.default.fileExists(atPath: managedURL.path) {
            effectiveLoaded = newLoaded.rebound(toFileURL: managedURL)
        }
        loaded = effectiveLoaded
        activeLibraryItemID = existing?.id

        let targetSegment = startSegment ?? existing?.segmentIndex ?? 0
        let fallbackSnippet = (startSegment == nil) ? existing?.segmentSnippet : nil

        switch effectiveLoaded {
        case .single(_, _, _, _, _, let doc, _):
            currentChapterIndex = 0
            currentDocument = doc
            let resolvedSeg = resolveStartSegment(
                in: doc,
                requestedIndex: targetSegment,
                fallbackSnippet: fallbackSnippet
            )
            engine.load(document: doc, startIndex: resolvedSeg, autoPlay: autoPlay)
            onSessionChanged?()

        case .epub(let book, _, _):
            let defaultChapter = book.startChapterIndex ?? 0
            let resolvedChapter = startChapter ?? existing?.chapterIndex ?? defaultChapter
            let clampedChapter = max(0, min(book.spine.count - 1, resolvedChapter))
            if !loadMultiChapter(
                loaded: effectiveLoaded,
                startingAt: clampedChapter,
                direction: 1,
                requestedSegment: targetSegment,
                fallbackSnippet: fallbackSnippet,
                autoPlay: autoPlay
            ) {
                if clampedChapter > 0 {
                    _ = loadMultiChapter(
                        loaded: effectiveLoaded,
                        startingAt: 0,
                        direction: 1,
                        requestedSegment: 0,
                        fallbackSnippet: nil,
                        autoPlay: autoPlay
                    )
                }
            }

        case .pagedText(let book, _, _):
            let resolvedChapter = startChapter ?? existing?.chapterIndex ?? 0
            let clampedChapter = max(0, min(book.slices.count - 1, resolvedChapter))
            if !loadMultiChapter(
                loaded: effectiveLoaded,
                startingAt: clampedChapter,
                direction: 1,
                requestedSegment: targetSegment,
                fallbackSnippet: fallbackSnippet,
                autoPlay: autoPlay
            ) {
                if clampedChapter > 0 {
                    _ = loadMultiChapter(
                        loaded: effectiveLoaded,
                        startingAt: 0,
                        direction: 1,
                        requestedSegment: 0,
                        fallbackSnippet: nil,
                        autoPlay: autoPlay
                    )
                }
            }
        }
    }

    /// Opens a saved item from the Library.
    @discardableResult
    func openLibraryItem(_ item: LibraryItem, autoPlay: Bool = true) -> Result<Void, Error> {
        do {
            if item.kind == .snippet {
                guard let text = library.loadSnippetText(for: item), !text.isEmpty else {
                    return .failure(DocumentLoadError.fileNotFound(item.title))
                }
                let loadedSnippet = try DocumentLoader.loadSnippet(text, title: item.title)
                open(loadedSnippet, startChapter: 0, startSegment: item.segmentIndex, autoPlay: autoPlay)
                activeLibraryItemID = item.id
                onSessionChanged?()
                return .success(())
            }

            guard let url = library.resolveReadableFileURL(for: item) else {
                return .failure(DocumentLoadError.fileNotFound(item.title))
            }
            let loadedFile = try DocumentLoader.loadFile(at: url)
            open(loadedFile, startChapter: item.chapterIndex, startSegment: item.segmentIndex, autoPlay: autoPlay)
            activeLibraryItemID = item.id
            onSessionChanged?()
            return .success(())
        } catch {
            return .failure(error)
        }
    }

    // MARK: - Chapter & TOC Navigation

    // MARK: - Seamless Cross-Chapter Navigation

    enum ChapterLandingPosition {
        case index(Int)
        case lastSegment
        case lastParagraphStart
    }

    func nextSentence(autoPlay: Bool = true) {
        guard let doc = currentDocument, !doc.segments.isEmpty else { return }
        let idx = engine.currentSegmentIndex
        if idx + 1 < doc.segments.count {
            engine.nextSentence()
            return
        }
        if canGoNextChapter {
            nextChapter(autoPlay: autoPlay)
        }
    }

    func previousSentence(autoPlay: Bool = true) {
        guard let doc = currentDocument, !doc.segments.isEmpty else { return }
        if engine.shouldRestartCurrentSentenceOnPrevious {
            engine.previousSentence()
            return
        }
        let idx = engine.currentSegmentIndex
        if idx > 0 {
            engine.previousSentence()
            return
        }
        if let loaded, chaptersCount > 1, currentChapterIndex > 0 {
            flushProgressNow()
            _ = loadMultiChapter(
                loaded: loaded,
                startingAt: currentChapterIndex - 1,
                direction: -1,
                requestedSegment: 0,
                fallbackSnippet: nil,
                landing: .lastSegment,
                autoPlay: autoPlay
            )
        }
    }

    func nextParagraph(autoPlay: Bool = true) {
        guard let doc = currentDocument, !doc.segments.isEmpty else { return }
        let idx = max(0, min(doc.segments.count - 1, engine.currentSegmentIndex))
        let curPara = doc.segments[idx].paragraphIndex
        if doc.segments.contains(where: { $0.paragraphIndex > curPara }) {
            engine.nextParagraph()
            return
        }
        if canGoNextChapter {
            nextChapter(autoPlay: autoPlay)
        }
    }

    func previousParagraph(autoPlay: Bool = true) {
        guard let doc = currentDocument, !doc.segments.isEmpty else { return }
        let idx = max(0, min(doc.segments.count - 1, engine.currentSegmentIndex))
        let curPara = doc.segments[idx].paragraphIndex
        let firstOfCur = doc.segments.firstIndex(where: { $0.paragraphIndex == curPara }) ?? 0
        if firstOfCur < idx || curPara > 0 {
            engine.previousParagraph()
            return
        }
        if let loaded, chaptersCount > 1, currentChapterIndex > 0 {
            flushProgressNow()
            _ = loadMultiChapter(
                loaded: loaded,
                startingAt: currentChapterIndex - 1,
                direction: -1,
                requestedSegment: 0,
                fallbackSnippet: nil,
                landing: .lastParagraphStart,
                autoPlay: autoPlay
            )
        }
    }

    func nextChapter(autoPlay: Bool = true) {
        guard let loaded, currentChapterIndex + 1 < chaptersCount else { return }
        flushProgressNow()
        _ = loadMultiChapter(
            loaded: loaded,
            startingAt: currentChapterIndex + 1,
            direction: 1,
            requestedSegment: 0,
            fallbackSnippet: nil,
            autoPlay: autoPlay
        )
    }

    func previousChapter(autoPlay: Bool = true) {
        guard let loaded, chaptersCount > 1, currentChapterIndex > 0 else { return }
        flushProgressNow()
        _ = loadMultiChapter(
            loaded: loaded,
            startingAt: currentChapterIndex - 1,
            direction: -1,
            requestedSegment: 0,
            fallbackSnippet: nil,
            autoPlay: autoPlay
        )
    }

    func jumpToTOCEntry(_ entry: TOCEntry, autoPlay: Bool = true) {
        guard let loaded else { return }
        flushProgressNow()

        switch loaded {
        case .single(_, _, _, _, _, let doc, _):
            let segIdx = entry.anchor.flatMap { doc.anchorToSegment[$0] } ?? 0
            engine.jumpTo(index: segIdx, autoPlay: autoPlay)
            onSessionChanged?()

        case .epub, .pagedText:
            if entry.chapterIndex == currentChapterIndex, let doc = currentDocument {
                let segIdx = entry.anchor.flatMap { doc.anchorToSegment[$0] } ?? 0
                engine.jumpTo(index: segIdx, autoPlay: autoPlay)
                onSessionChanged?()
                return
            }
            _ = loadMultiChapter(
                loaded: loaded,
                startingAt: entry.chapterIndex,
                direction: 1,
                requestedSegment: 0,
                fallbackSnippet: nil,
                targetAnchor: entry.anchor,
                autoPlay: autoPlay
            )
        }
    }

    /// Synchronously resolves and caches the nearest non-empty readable chapter starting from
    /// `startIdx` in `direction` (+1 forward, -1 backward), without changing playback state.
    /// Used by the continuous-scroll canvas to preload neighboring chapters seamlessly.
    func adjacentReadableChapter(
        from index: Int,
        direction: Int
    ) -> (chapterIndex: Int, title: String, document: SegmentedDocument)? {
        guard let loaded, chaptersCount > 1 else { return nil }
        let total = chaptersCount
        let step = direction >= 0 ? 1 : -1
        var idx = index + step
        while idx >= 0 && idx < total {
            if let doc = loadCachedOrParseChapter(loaded: loaded, at: idx), !doc.segments.isEmpty {
                return (idx, chapterTitle(for: idx, loaded: loaded, document: doc), doc)
            }
            idx += step
        }
        return nil
    }

    /// Jumps playback directly to a specific `(chapterIndex, segmentIndex)` inside the currently
    /// loaded multi-chapter book (e.g. when user clicks a sentence in an adjacent scrolled chapter).
    func jumpToChapter(_ chapterIndex: Int, segmentIndex: Int, autoPlay: Bool = true) {
        guard let loaded else { return }
        if chapterIndex == currentChapterIndex {
            engine.jumpTo(index: segmentIndex, autoPlay: autoPlay)
            return
        }
        guard chaptersCount > 1, chapterIndex >= 0, chapterIndex < chaptersCount else { return }
        flushProgressNow()
        _ = loadMultiChapter(
            loaded: loaded,
            startingAt: chapterIndex,
            direction: chapterIndex >= currentChapterIndex ? 1 : -1,
            requestedSegment: segmentIndex,
            fallbackSnippet: nil,
            landing: .index(segmentIndex),
            autoPlay: autoPlay
        )
    }

    private func loadCachedOrParseChapter(loaded: LoadedDocument, at index: Int) -> SegmentedDocument? {
        if let cached = chapterCache[index] {
            return cached
        }
        guard let parsed = try? Self.parseMultiChapter(loaded: loaded, at: index) else {
            return nil
        }
        chapterCache[index] = parsed
        return parsed
    }

    private func chapterTitle(for index: Int, loaded: LoadedDocument, document: SegmentedDocument) -> String {
        switch loaded {
        case .epub(let book, _, _):
            if index >= 0, index < book.spine.count, let t = book.spine[index].title, !t.isEmpty {
                return t
            }
            if let heading = document.blocks.first(where: {
                if case .heading = $0.kind { return true }
                return false
            }) {
                let text = (document.displayText as NSString).substring(with: heading.displayRange)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if !text.isEmpty && text.count <= 48 {
                    return text
                }
            }
            return L10n(language: engine.config.resolvedLanguage).chapterNumber(index + 1)
        case .pagedText(let book, _, _):
            if index >= 0, index < book.slices.count, let t = book.slices[index].title, !t.isEmpty {
                return t
            }
            return L10n(language: engine.config.resolvedLanguage).chapterNumber(index + 1)
        case .single(_, let title, _, _, _, _, _):
            return title
        }
    }

    // MARK: - Bookmarking (Explicit Only)

    func toggleBookmark() {
        if let existingID = activeLibraryItemID, let existingItem = library.item(withID: existingID) {
            progressSaveTask?.cancel()
            progressSaveTask = nil
            // Detach the managed copy to a session-scoped temp file before removing from Library,
            // so the active Reader window keeps working seamlessly and accidental un-bookmarks
            // can be re-saved immediately without ever depending on external original files.
            if let currentLoaded = loaded,
               existingItem.kind != .snippet,
               let detached = library.detachManagedFileToTemp(for: existingItem) {
                cleanupDetachedFile(preserving: detached)
                detachedFileURL = detached
                self.loaded = currentLoaded.rebound(toFileURL: detached)
            }
            library.removeItem(id: existingID)
            activeLibraryItemID = nil
            onSessionChanged?()
            return
        }

        guard let loaded, let doc = currentDocument else { return }
        let segIdx = currentSegmentIndex(in: doc)
        let progress = computeOverallProgress(segmentIndex: segIdx, totalSegments: doc.segments.count)
        let snippetPreview = segmentPreview(in: doc, at: segIdx)

        let saved = library.addItem(
            kind: loaded.kind,
            title: loaded.title,
            author: loaded.author,
            fileURL: loaded.fileURL,
            snippetText: loaded.kind == .snippet ? doc.displayText : nil,
            contentHash: loaded.contentHash,
            chapterIndex: currentChapterIndex,
            totalChapters: max(1, chaptersCount),
            chapterTitle: hasNavigationBar ? currentChapterTitle : nil,
            segmentIndex: segIdx,
            totalSegments: max(1, doc.segments.count),
            segmentSnippet: snippetPreview,
            progress: progress
        )

        // Never leave a file-backed Library entry silently un-managed if copying failed.
        if loaded.kind != .snippet, loaded.fileURL != nil {
            guard let managedURL = library.managedFileURL(for: saved),
                  FileManager.default.fileExists(atPath: managedURL.path) else {
                library.removeItem(id: saved.id)
                onError?(L10n(language: engine.config.resolvedLanguage).errorManagedCopyFailed)
                return
            }
            // Immediately switch the active session to ReadPop's internal managed copy and drop any detached temp file.
            self.loaded = loaded.rebound(toFileURL: managedURL)
            cleanupDetachedFile()
        }

        activeLibraryItemID = saved.id
        onSessionChanged?()
    }

    func flushProgressNow() {
        progressSaveTask?.cancel()
        progressSaveTask = nil
        persistProgressIfBookmarked()
    }

    func shutdown() {
        flushProgressNow()
        preParseTask?.cancel()
        preParseTask = nil
        cleanupDetachedFile()
    }

    private func cleanupDetachedFile(preserving keepURL: URL? = nil) {
        guard let url = detachedFileURL else { return }
        if let keepURL, keepURL.standardizedFileURL.path == url.standardizedFileURL.path {
            return
        }
        try? FileManager.default.removeItem(at: url)
        detachedFileURL = nil
    }

    // MARK: - Internal Chapter Loading & Engine State

    private nonisolated static func parseMultiChapter(loaded: LoadedDocument, at index: Int) throws -> SegmentedDocument {
        switch loaded {
        case .epub(let book, _, _):
            return try EPUBParser.parseChapter(book: book, at: index)
        case .pagedText(let book, _, _):
            return try PagedTextBook.parseChapter(book: book, at: index)
        case .single(_, _, _, _, _, let doc, _):
            return doc
        }
    }

    private static func totalChapters(in loaded: LoadedDocument) -> Int {
        switch loaded {
        case .epub(let book, _, _): return book.spine.count
        case .pagedText(let book, _, _): return book.slices.count
        case .single: return 1
        }
    }

    @discardableResult
    private func loadMultiChapter(
        loaded targetLoaded: LoadedDocument,
        startingAt startIdx: Int,
        direction: Int,
        requestedSegment: Int,
        fallbackSnippet: String?,
        targetAnchor: String? = nil,
        landing: ChapterLandingPosition? = nil,
        autoPlay: Bool
    ) -> Bool {
        let total = Self.totalChapters(in: targetLoaded)
        guard total > 0 else { return false }
        var idx = max(0, min(total - 1, startIdx))
        let step = direction >= 0 ? 1 : -1

        while idx >= 0 && idx < total {
            let doc: SegmentedDocument
            if let cached = chapterCache[idx] {
                doc = cached
            } else {
                do {
                    doc = try Self.parseMultiChapter(loaded: targetLoaded, at: idx)
                    chapterCache[idx] = doc
                } catch {
                    idx += step
                    continue
                }
            }

            if !doc.segments.isEmpty {
                currentChapterIndex = idx
                currentDocument = doc
                evictDistantChapters(around: idx)

                let resolvedSeg: Int
                if let anchor = targetAnchor, let anchorSeg = doc.anchorToSegment[anchor] {
                    resolvedSeg = anchorSeg
                } else if let landing {
                    switch landing {
                    case .index(let i):
                        resolvedSeg = max(0, min(doc.segments.count - 1, i))
                    case .lastSegment:
                        resolvedSeg = doc.segments.count - 1
                    case .lastParagraphStart:
                        let lastPara = doc.segments.last?.paragraphIndex ?? 0
                        resolvedSeg = doc.segments.firstIndex(where: { $0.paragraphIndex == lastPara }) ?? 0
                    }
                } else if idx == startIdx {
                    resolvedSeg = resolveStartSegment(
                        in: doc,
                        requestedIndex: requestedSegment,
                        fallbackSnippet: fallbackSnippet
                    )
                } else {
                    resolvedSeg = 0
                }

                engine.load(document: doc, startIndex: resolvedSeg, autoPlay: autoPlay)
                preParseNextChapter(loaded: targetLoaded, after: idx)
                persistProgressIfBookmarked()
                onSessionChanged?()
                return true
            }
            idx += step
        }

        return false
    }

    private func preParseNextChapter(loaded targetLoaded: LoadedDocument, after index: Int) {
        preParseTask?.cancel()
        let nextIdx = index + 1
        let total = Self.totalChapters(in: targetLoaded)
        guard nextIdx < total, chapterCache[nextIdx] == nil else { return }
        let expectedHash = targetLoaded.contentHash
        preParseTask = Task.detached(priority: .utility) { [weak self] in
            guard let parsed = try? Self.parseMultiChapter(loaded: targetLoaded, at: nextIdx) else { return }
            await MainActor.run { [weak self] in
                guard let self, !Task.isCancelled else { return }
                if self.loaded?.contentHash == expectedHash {
                    self.chapterCache[nextIdx] = parsed
                }
            }
        }
    }

    private func evictDistantChapters(around center: Int) {
        for key in chapterCache.keys where abs(key - center) > 4 {
            chapterCache.removeValue(forKey: key)
        }
    }

    private func handleEngineStateChange(_ state: PlaybackState) {
        if state == .finished, !isAdvancingChapter, let loaded, chaptersCount > 1 {
            if currentChapterIndex + 1 < chaptersCount {
                isAdvancingChapter = true
                let advanced = loadMultiChapter(
                    loaded: loaded,
                    startingAt: currentChapterIndex + 1,
                    direction: 1,
                    requestedSegment: 0,
                    fallbackSnippet: nil,
                    autoPlay: true
                )
                isAdvancingChapter = false
                if advanced {
                    return
                }
            }
        }

        if activeLibraryItemID != nil {
            switch state {
            case .playing, .paused, .finished:
                scheduleDebouncedProgressSave()
            default:
                break
            }
        }

        onPlaybackStateChanged?(state)
    }

    private func scheduleDebouncedProgressSave() {
        guard activeLibraryItemID != nil else { return }
        progressSaveTask?.cancel()
        progressSaveTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            guard let self, !Task.isCancelled else { return }
            self.persistProgressIfBookmarked()
        }
    }

    private func persistProgressIfBookmarked() {
        guard let id = activeLibraryItemID,
              library.item(withID: id) != nil,
              let doc = currentDocument else {
            return
        }
        let segIdx = currentSegmentIndex(in: doc)
        let progress = computeOverallProgress(segmentIndex: segIdx, totalSegments: doc.segments.count)
        let snippetPreview = segmentPreview(in: doc, at: segIdx)

        library.updateProgress(
            id: id,
            chapterIndex: currentChapterIndex,
            totalChapters: max(1, chaptersCount),
            chapterTitle: hasNavigationBar ? currentChapterTitle : nil,
            segmentIndex: segIdx,
            totalSegments: max(1, doc.segments.count),
            segmentSnippet: snippetPreview,
            progress: progress
        )
    }

    private func currentSegmentIndex(in doc: SegmentedDocument) -> Int {
        guard !doc.segments.isEmpty else { return 0 }
        if engine.state == .finished {
            return doc.segments.count - 1
        }
        if let active = engine.state.activeIndex {
            return max(0, min(doc.segments.count - 1, active))
        }
        return 0
    }

    private func computeOverallProgress(segmentIndex: Int, totalSegments: Int) -> Double {
        let segRatio = totalSegments > 0
            ? Double(min(segmentIndex + 1, totalSegments)) / Double(totalSegments)
            : 0
        let totalCh = max(1, chaptersCount)
        if totalCh <= 1 {
            return segRatio
        }
        return (Double(currentChapterIndex) + segRatio) / Double(totalCh)
    }

    private func segmentPreview(in doc: SegmentedDocument, at index: Int) -> String? {
        guard index >= 0, index < doc.segments.count else { return nil }
        let trimmed = doc.segments[index].text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return String(trimmed.prefix(80))
    }

    private func resolveStartSegment(
        in doc: SegmentedDocument,
        requestedIndex: Int,
        fallbackSnippet: String?
    ) -> Int {
        guard !doc.segments.isEmpty else { return 0 }
        let clamped = max(0, min(doc.segments.count - 1, requestedIndex))
        if let snippet = fallbackSnippet, !snippet.isEmpty {
            let currentAtIdx = doc.segments[clamped].text.trimmingCharacters(in: .whitespacesAndNewlines)
            if currentAtIdx.hasPrefix(snippet) || snippet.hasPrefix(currentAtIdx) {
                return clamped
            }
            // If file was edited externally, locate the sentence matching the saved snippet prefix.
            let probe = String(snippet.prefix(32))
            if probe.count >= 6,
               let matched = doc.segments.first(where: { $0.text.contains(probe) }) {
                return matched.index
            }
        }
        return clamped
    }
}
