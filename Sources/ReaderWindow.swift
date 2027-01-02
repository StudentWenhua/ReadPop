import AppKit
import Foundation

// MARK: - Appearance-Aware Visual Effect View

@MainActor
private final class AppearanceAwareEffectView: NSVisualEffectView {
    var onAppearanceChange: (() -> Void)?
    var onFileDropped: ((URL) -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        registerForDraggedTypes([.fileURL])
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        onAppearanceChange?()
    }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        let urls = DocumentLoader.extractFileURLs(from: sender.draggingPasteboard)
        return urls.contains(where: { DocumentLoader.isSupportedFileURL($0) }) ? .copy : []
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        let urls = DocumentLoader.extractFileURLs(from: sender.draggingPasteboard)
        guard let supported = urls.first(where: { DocumentLoader.isSupportedFileURL($0) }) else {
            return false
        }
        onFileDropped?(supported)
        return true
    }
}

// MARK: - Subtle Hover Icon Button

@MainActor
final class HoverIconButton: NSButton {
    private var trackingAreaRef: NSTrackingArea?
    private var isHovered = false
    var activeTint: NSColor? = nil {
        didSet { updateAppearance() }
    }
    var defaultTint: NSColor = .secondaryLabelColor {
        didSet { updateAppearance() }
    }

    init(symbolName: String, pointSize: CGFloat = 13, weight: NSFont.Weight = .medium, tooltip: String) {
        super.init(frame: .zero)
        isBordered = false
        bezelStyle = .regularSquare
        imagePosition = .imageOnly
        wantsLayer = true
        layer?.cornerRadius = 6
        toolTip = tooltip
        setSymbol(symbolName, pointSize: pointSize, weight: weight)
        updateAppearance()
    }

    required init?(coder: NSCoder) { fatalError() }

    func setSymbol(_ name: String, pointSize: CGFloat = 13, weight: NSFont.Weight = .medium) {
        let cfg = NSImage.SymbolConfiguration(pointSize: pointSize, weight: weight)
        image = NSImage(systemSymbolName: name, accessibilityDescription: toolTip)?
            .withSymbolConfiguration(cfg)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingAreaRef {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingAreaRef = area
    }

    override var isEnabled: Bool {
        didSet {
            if !isEnabled {
                isHovered = false
            }
            updateAppearance()
        }
    }

    override func mouseEntered(with event: NSEvent) {
        guard isEnabled else { return }
        isHovered = true
        updateAppearance()
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        updateAppearance()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateAppearance()
    }

    private func updateAppearance() {
        alphaValue = isEnabled ? 1.0 : 0.35
        effectiveAppearance.performAsCurrentDrawingAppearance {
            contentTintColor = activeTint ?? ((isHovered && isEnabled) ? .labelColor : defaultTint)
            layer?.backgroundColor = (isHovered && isEnabled)
                ? NSColor.labelColor.withAlphaComponent(0.08).cgColor
                : NSColor.clear.cgColor
        }
    }
}

// MARK: - Primary Circular Play/Pause Button

@MainActor
private final class PlayPauseButton: NSButton {
    private var trackingAreaRef: NSTrackingArea?
    private var isHovered = false
    private var isCurrentlyPlaying = false
    private var playAccessibilityLabel = "Play"
    private var pauseAccessibilityLabel = "Pause"

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        isBordered = false
        imagePosition = .imageOnly
        wantsLayer = true
        layer?.cornerRadius = 18
        contentTintColor = .white
        setPlaying(false)
        updateFill()
    }

    required init?(coder: NSCoder) { fatalError() }

    func applyLocalization(_ l10n: L10n) {
        toolTip = l10n.playPauseTooltip
        playAccessibilityLabel = l10n.playAccessibility
        pauseAccessibilityLabel = l10n.pauseAccessibility
        setPlaying(isCurrentlyPlaying)
    }

    func setPlaying(_ playing: Bool) {
        isCurrentlyPlaying = playing
        let name = playing ? "pause.fill" : "play.fill"
        let desc = playing ? pauseAccessibilityLabel : playAccessibilityLabel
        let cfg = NSImage.SymbolConfiguration(pointSize: 14, weight: .semibold)
        image = NSImage(systemSymbolName: name, accessibilityDescription: desc)?
            .withSymbolConfiguration(cfg)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingAreaRef {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingAreaRef = area
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        updateFill()
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        updateFill()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateFill()
    }

    private func updateFill() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let alpha: CGFloat = isHovered ? 0.88 : 1.0
            layer?.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(alpha).cgColor
        }
    }
}

// MARK: - Interactive Reading Canvas (Zero-Reflow Highlight + Hover Preview + Click-to-Jump)

@MainActor
private final class ReaderTextView: NSTextView {
    var onClickSegment: ((Int, Int) -> Void)?
    var onKeyAction: ((NSEvent) -> Bool)?
    private var segments: [WindowSegmentRef] = []
    private var hoverTrackingArea: NSTrackingArea?
    private var hoveredSegmentIndex: Int? {
        didSet {
            if oldValue != hoveredSegmentIndex {
                needsDisplay = true
            }
        }
    }

    var activeFont: NSFont = NSFont.systemFont(ofSize: 16, weight: .regular)
    var activeRange: NSRange? {
        didSet { needsDisplay = true }
    }

    private var isDarkAppearance: Bool {
        effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = hoverTrackingArea {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        hoverTrackingArea = area
    }

    override func mouseMoved(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        hoveredSegmentIndex = exactSegmentIndex(at: point)
    }

    override func mouseExited(with event: NSEvent) {
        hoveredSegmentIndex = nil
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func setSelectedRanges(
        _ ranges: [NSValue],
        affinity: NSSelectionAffinity,
        stillSelecting stillSelectingFlag: Bool
    ) {
        super.setSelectedRanges(ranges, affinity: affinity, stillSelecting: stillSelectingFlag)
        setNeedsDisplay(visibleRect)
    }

    override func drawBackground(in rect: NSRect) {
        if let layoutManager, let textContainer {
            let isDark = isDarkAppearance
            let hasSelection = selectedRange().length > 0

            if !hasSelection,
               let hoverIdx = hoveredSegmentIndex,
               hoverIdx >= 0,
               hoverIdx < segments.count {
                let hoverRange = segments[hoverIdx].combinedRange
                if hoverRange != activeRange {
                    let hoverColor = NSColor.labelColor.withAlphaComponent(isDark ? 0.08 : 0.055)
                    drawPill(
                        for: hoverRange,
                        color: hoverColor,
                        hPad: 3.5,
                        cornerRadius: 5.0,
                        trimTrailingSpaces: true,
                        layoutManager: layoutManager,
                        textContainer: textContainer
                    )
                }
            }

            if let activeRange {
                let activeColor = NSColor.controlAccentColor.withAlphaComponent(isDark ? 0.24 : 0.13)
                drawPill(
                    for: activeRange,
                    color: activeColor,
                    hPad: 3.5,
                    cornerRadius: 5.0,
                    trimTrailingSpaces: true,
                    layoutManager: layoutManager,
                    textContainer: textContainer
                )
            }

            if hasSelection {
                let isKey = window?.isKeyWindow ?? true
                let selectionColor: NSColor
                if isKey {
                    selectionColor = NSColor.controlAccentColor.withAlphaComponent(isDark ? 0.52 : 0.30)
                } else {
                    selectionColor = NSColor.labelColor.withAlphaComponent(isDark ? 0.18 : 0.12)
                }
                for rangeValue in selectedRanges {
                    let r = rangeValue.rangeValue
                    guard r.length > 0 else { continue }
                    drawPill(
                        for: r,
                        color: selectionColor,
                        hPad: 1.5,
                        cornerRadius: 4.0,
                        trimTrailingSpaces: false,
                        layoutManager: layoutManager,
                        textContainer: textContainer
                    )
                }
            }
        }

        // Native selection background is set to .clear so our crisp per-line pills replace the
        // chunky full-lineSpacing block and eliminate 1px subpixel ghost lines on transparent views.
        super.drawBackground(in: rect)
    }

    private func drawPill(
        for charRange: NSRange,
        color: NSColor,
        hPad: CGFloat,
        cornerRadius: CGFloat,
        trimTrailingSpaces: Bool,
        layoutManager: NSLayoutManager,
        textContainer: NSTextContainer
    ) {
        let storageLen = textStorage?.length ?? 0
        guard charRange.location >= 0, NSMaxRange(charRange) <= storageLen else { return }
        let glyphs = layoutManager.glyphRange(forCharacterRange: charRange, actualCharacterRange: nil)
        guard glyphs.length > 0 else { return }

        let origin = textContainerOrigin
        // Use enumerateLineFragments so multi-line ranges never get coalesced into a single tall rect.
        // Each visual line gets its own optically centered rounded pill bounded to that line's actual
        // font height (so headings, code, and body text each get accurate pills).
        let topPad: CGFloat = 1.5
        let bottomPad: CGFloat = 1.0
        let nsText = textStorage?.string as NSString?

        color.setFill()
        layoutManager.enumerateLineFragments(forGlyphRange: glyphs) { _, usedRect, _, lineGlyphRange, _ in
            var segLineGlyphs = NSIntersectionRange(lineGlyphRange, glyphs)
            guard segLineGlyphs.length > 0 else { return }

            var lineFirstChar = 0
            if let nsText {
                var lineChars = layoutManager.characterRange(forGlyphRange: segLineGlyphs, actualGlyphRange: nil)
                while lineChars.length > 0 {
                    let last = nsText.character(at: NSMaxRange(lineChars) - 1)
                    let isNewline = (last == 10 || last == 13)
                    let isSpace = (last == 32 || last == 9)
                    if isNewline || (trimTrailingSpaces && isSpace) {
                        lineChars.length -= 1
                    } else {
                        break
                    }
                }
                guard lineChars.length > 0 else { return }
                let trimmed = nsText.substring(with: lineChars).trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { return }
                lineFirstChar = lineChars.location
                segLineGlyphs = layoutManager.glyphRange(forCharacterRange: lineChars, actualCharacterRange: nil)
                guard segLineGlyphs.length > 0 else { return }
            }

            let lineBox = layoutManager.boundingRect(forGlyphRange: segLineGlyphs, in: textContainer)
            guard lineBox.width > 0.5 else { return }

            let lineFont: NSFont
            if let storage = self.textStorage, lineFirstChar >= 0, lineFirstChar < storage.length,
               let f = storage.attribute(.font, at: lineFirstChar, effectiveRange: nil) as? NSFont {
                lineFont = f
            } else {
                lineFont = self.activeFont
            }
            let typographicHeight = layoutManager.defaultLineHeight(for: lineFont)

            let coreHeight = min(usedRect.height, typographicHeight)
            let pillY = floor((origin.y + usedRect.minY - topPad) * 2.0) / 2.0
            let pillHeight = ceil((coreHeight + topPad + bottomPad) * 2.0) / 2.0

            let rawX = origin.x + lineBox.minX - hPad
            let pillX = floor(max(8.0, rawX) * 2.0) / 2.0
            let extraLeft = (origin.x + lineBox.minX) - pillX
            let pillWidth = ceil((lineBox.width + extraLeft + hPad) * 2.0) / 2.0

            let pill = NSRect(x: pillX, y: pillY, width: pillWidth, height: pillHeight)
            NSBezierPath(roundedRect: pill, xRadius: cornerRadius, yRadius: cornerRadius).fill()
        }
    }

    private func binarySearchSegment(containing charIdx: Int) -> Int? {
        var lo = 0
        var hi = segments.count - 1
        while lo <= hi {
            let mid = (lo + hi) >> 1
            let r = segments[mid].combinedRange
            if charIdx < r.location {
                hi = mid - 1
            } else if charIdx >= NSMaxRange(r) {
                lo = mid + 1
            } else {
                return mid
            }
        }
        return nil
    }

    private func nearestSegment(to charIdx: Int) -> WindowSegmentRef? {
        guard !segments.isEmpty else { return nil }
        if let exact = binarySearchSegment(containing: charIdx) {
            return segments[exact]
        }
        var lo = 0
        var hi = segments.count - 1
        while lo < hi {
            let mid = (lo + hi) >> 1
            if segments[mid].combinedRange.location < charIdx {
                lo = mid + 1
            } else {
                hi = mid
            }
        }
        let candidates = [max(0, lo - 1), lo]
        var best = segments[candidates[0]]
        var bestDist = Int.max
        for idx in candidates {
            let r = segments[idx].combinedRange
            let dist = charIdx < r.location ? (r.location - charIdx) : max(0, charIdx - NSMaxRange(r))
            if dist < bestDist {
                bestDist = dist
                best = segments[idx]
            }
        }
        return best
    }

    private func exactSegmentIndex(at viewPoint: NSPoint) -> Int? {
        guard !segments.isEmpty, let layoutManager, let textContainer else { return nil }
        let origin = textContainerOrigin
        let containerPoint = NSPoint(x: viewPoint.x - origin.x, y: viewPoint.y - origin.y)
        guard containerPoint.y >= 0 else { return nil }

        var fraction: CGFloat = 0
        let glyphIdx = layoutManager.glyphIndex(
            for: containerPoint,
            in: textContainer,
            fractionOfDistanceThroughGlyph: &fraction
        )
        guard glyphIdx < layoutManager.numberOfGlyphs else { return nil }

        let charIdx = layoutManager.characterIndexForGlyph(at: glyphIdx)
        let lineFont: NSFont
        if let storage = textStorage, charIdx >= 0, charIdx < storage.length,
           let f = storage.attribute(.font, at: charIdx, effectiveRange: nil) as? NSFont {
            lineFont = f
        } else {
            lineFont = activeFont
        }
        let typographicHeight = layoutManager.defaultLineHeight(for: lineFont)

        let lineRect = layoutManager.lineFragmentUsedRect(forGlyphAt: glyphIdx, effectiveRange: nil)
        let hitBand = NSRect(
            x: lineRect.minX - 6,
            y: lineRect.minY - 3,
            width: lineRect.width + 12,
            height: min(lineRect.height, typographicHeight) + 6
        )
        guard hitBand.contains(containerPoint) else { return nil }

        return binarySearchSegment(containing: charIdx)
    }

    func setWindowSegments(_ segments: [WindowSegmentRef]) {
        self.segments = segments
        self.hoveredSegmentIndex = nil
    }

    override func keyDown(with event: NSEvent) {
        if let handler = onKeyAction, handler(event) {
            return
        }
        super.keyDown(with: event)
    }

    override func mouseDown(with event: NSEvent) {
        let hadSelectionBefore = selectedRange().length > 0
        let downLocation = event.locationInWindow

        super.mouseDown(with: event)

        // Preserve text selection on drag, double-click, triple-click, or click-to-deselect.
        if selectedRange().length > 0 || event.clickCount > 1 || hadSelectionBefore {
            needsDisplay = true
            return
        }
        if let upLocation = NSApp.currentEvent?.locationInWindow,
           hypot(upLocation.x - downLocation.x, upLocation.y - downLocation.y) > 4.0 {
            return
        }

        guard !segments.isEmpty else { return }
        let point = convert(downLocation, from: nil)
        let charIdx = characterIndexForInsertion(at: point)
        if let seg = nearestSegment(to: charIdx) {
            onClickSegment?(seg.chapterIndex, seg.segmentIndex)
        }
    }
}

// MARK: - Key-Aware Floating Panel

@MainActor
private final class ReaderPanel: NSPanel {
    var onKeyAction: ((NSEvent) -> Bool)?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    override func keyDown(with event: NSEvent) {
        if let handler = onKeyAction, handler(event) {
            return
        }
        super.keyDown(with: event)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if let editor = firstResponder as? NSTextView, editor.isEditable {
            // Allow normal typing, Space, arrows, and ⌘A/⌘C/⌘V inside search/input fields;
            // only let Esc pass to the panel shortcut handler.
            if event.keyCode != 53 {
                return super.performKeyEquivalent(with: event)
            }
        }
        if event.type == .keyDown, let handler = onKeyAction, handler(event) {
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}

// MARK: - Main Reader Window Controller

@MainActor
final class ReaderWindowController: NSObject, NSWindowDelegate {
    enum ViewMode: Equatable {
        case reader
        case library
    }

    private static let frameDefaultsKey = "ReadPopPanelFrame"

    let session: ReadingSession
    var engine: TTSEngine { session.engine }
    var onCloseRequested: (() -> Void)?

    private var l10n: L10n {
        L10n(language: engine.config.resolvedLanguage)
    }

    private let panel: ReaderPanel
    private let effectView: AppearanceAwareEffectView
    private let surfaceOverlay = NSView()

    // Top bar
    private let topBar = NSView()
    private let topDivider = NSView()
    private let libraryToggleButton: HoverIconButton
    private let statusDot = NSView()
    private let titleLabel = NSTextField(labelWithString: "ReadPop")
    private let metaLabel = NSTextField(labelWithString: "")
    private let retryButton = NSButton(title: "", target: nil, action: nil)
    private let bookmarkButton: HoverIconButton
    private let actionDivider = NSView()
    private let pinButton: HoverIconButton
    private let moreButton: HoverIconButton
    private let closeButton: HoverIconButton

    // Conditional chapter navigation bar (28pt when multi-chapter/TOC, 0pt otherwise)
    private let chapterBar = NSView()
    private let chapterDivider = NSView()
    private let prevChapterButton: HoverIconButton
    private let chapterTitleButton = NSButton(title: "", target: nil, action: nil)
    private let chapterCountLabel = NSTextField(labelWithString: "")
    private let nextChapterButton: HoverIconButton
    private var chapterBarHeightConstraint: NSLayoutConstraint?
    private var chapterDividerHeightConstraint: NSLayoutConstraint?
    private var activeTOCPopover: NSPopover?

    // Center views (Reader Canvas <-> Library View)
    private let scrollView = NSScrollView()
    private let textView = ReaderTextView()
    private let libraryView: LibraryView

    // Bottom dock
    private let dock = NSView()
    private var dockHeightConstraint: NSLayoutConstraint?
    private let progressTrack = NSView()
    private var progressTrackHeightConstraint: NSLayoutConstraint?
    private let progressFill = NSView()
    private var progressWidthConstraint: NSLayoutConstraint?
    private let speedPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let prevButton: HoverIconButton
    private let playPauseButton = PlayPauseButton(frame: .zero)
    private let nextButton: HoverIconButton
    private let voicePopup = NSPopUpButton(frame: .zero, pullsDown: false)

    // State
    private var viewMode: ViewMode = .reader
    private var currentDoc: SegmentedDocument?
    private var windowModel = ChapterWindowModel()
    private var renderedDocGeneration: UInt64 = 0
    private var renderedFontSize: CGFloat = 0
    private var renderedDarkAppearance: Bool?
    private var lastRenderedActiveChapter: Int?
    private var lastRenderedActiveIndex: Int?
    private var lastRenderedFinished: Bool = false
    private var lastHighlightedChapter: Int?
    private var lastHighlightedIndex: Int?
    private var lastManualScrollTime: Date = .distantPast
    private var isMutatingScrollWindow = false
    private var currentFontSize: CGFloat
    private var isAlwaysOnTop: Bool
    private var pulseTimer: Timer?
    private var pulseDimmed = false

    init(session: ReadingSession) {
        self.session = session
        self.currentFontSize = CGFloat(session.engine.config.fontSize)
        self.isAlwaysOnTop = session.engine.config.alwaysOnTop

        let initialL10n = L10n(language: session.engine.config.resolvedLanguage)

        self.panel = ReaderPanel(
            contentRect: NSRect(x: 0, y: 0, width: 430, height: 520),
            styleMask: [.titled, .closable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        self.effectView = AppearanceAwareEffectView()
        self.libraryToggleButton = HoverIconButton(
            symbolName: "books.vertical",
            pointSize: 12.5,
            weight: .medium,
            tooltip: initialL10n.libraryTooltip
        )
        self.bookmarkButton = HoverIconButton(
            symbolName: "bookmark",
            pointSize: 12,
            weight: .medium,
            tooltip: initialL10n.saveToLibraryTooltip
        )
        self.pinButton = HoverIconButton(
            symbolName: "pin.fill",
            pointSize: 12,
            weight: .medium,
            tooltip: initialL10n.pinTooltip
        )
        self.moreButton = HoverIconButton(
            symbolName: "ellipsis",
            pointSize: 14,
            weight: .semibold,
            tooltip: initialL10n.moreOptionsTooltip
        )
        self.closeButton = HoverIconButton(
            symbolName: "xmark",
            pointSize: 12,
            weight: .semibold,
            tooltip: initialL10n.closeTooltip
        )
        self.prevChapterButton = HoverIconButton(
            symbolName: "chevron.left",
            pointSize: 11,
            weight: .semibold,
            tooltip: initialL10n.prevChapterTooltip
        )
        self.nextChapterButton = HoverIconButton(
            symbolName: "chevron.right",
            pointSize: 11,
            weight: .semibold,
            tooltip: initialL10n.nextChapterTooltip
        )
        self.prevButton = HoverIconButton(
            symbolName: "backward.fill",
            pointSize: 14,
            weight: .medium,
            tooltip: initialL10n.prevSentenceTooltip
        )
        self.nextButton = HoverIconButton(
            symbolName: "forward.fill",
            pointSize: 14,
            weight: .medium,
            tooltip: initialL10n.nextSentenceTooltip
        )
        self.libraryView = LibraryView(library: session.library, l10n: initialL10n)

        super.init()

        configurePanel()
        buildLayout()
        wireActions()
        restoreOrPositionFrame()
        applyLocalization()
        syncControlsFromConfig()
        updateViewModeUI()
        refreshAppearanceColors()
    }

    // MARK: - Public API

    func showLoadedDocument(_ loaded: LoadedDocument, autoPlay: Bool = true) {
        viewMode = .reader
        session.open(loaded, autoPlay: autoPlay)
        updateViewModeUI()
        presentPanel()
    }

    func showAndPresent(document: SegmentedDocument) {
        let loaded = LoadedDocument.single(
            kind: .snippet,
            title: DocumentLoader.deriveSnippetTitle(from: document.displayText),
            author: nil,
            fileURL: nil,
            contentHash: document.contentHash,
            document: document,
            toc: []
        )
        showLoadedDocument(loaded, autoPlay: true)
    }

    func openFileURL(_ url: URL, autoPlay: Bool = true) {
        do {
            let loaded = try DocumentLoader.loadFile(at: url)
            showLoadedDocument(loaded, autoPlay: autoPlay)
        } catch {
            presentAlert(l10n.localizedLoadError(error))
        }
    }

    func showLibrary(present: Bool = true) {
        session.flushProgressNow()
        viewMode = .library
        libraryView.setActiveItemID(session.activeLibraryItemID)
        libraryView.reloadData()
        updateViewModeUI()
        if present {
            presentPanel()
        }
    }

    func refreshFromConfig() {
        currentFontSize = CGFloat(engine.config.fontSize)
        isAlwaysOnTop = engine.config.alwaysOnTop
        applyLocalization()
        syncControlsFromConfig()
        renderTextAttributes(activeIndex: engine.state.activeIndex, finished: engine.state == .finished)
        handleStateChange(engine.state)
    }

    func presentPanel() {
        applyPinState()
        panel.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func closePanel() {
        session.flushProgressNow()
        activeTOCPopover?.performClose(nil)
        pulseTimer?.invalidate()
        pulseTimer = nil
        saveFrame()
        panel.orderOut(nil)
    }

    // MARK: - Panel Setup

    private func configurePanel() {
        panel.delegate = self
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.isMovableByWindowBackground = true
        panel.hidesOnDeactivate = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.minSize = NSSize(width: 360, height: 300)
        panel.maxSize = NSSize(width: 780, height: 1100)
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        panel.standardWindowButton(.closeButton)?.isHidden = true
        panel.standardWindowButton(.miniaturizeButton)?.isHidden = true
        panel.standardWindowButton(.zoomButton)?.isHidden = true

        effectView.material = .popover
        effectView.blendingMode = .behindWindow
        effectView.state = .active
        effectView.wantsLayer = true
        effectView.onAppearanceChange = { [weak self] in
            self?.refreshAppearanceColors()
        }
        effectView.onFileDropped = { [weak self] url in
            self?.openFileURL(url, autoPlay: true)
        }
        panel.contentView = effectView

        panel.onKeyAction = { [weak self] event in
            self?.handleKeyDown(event) ?? false
        }
    }

    private func buildLayout() {
        // --- Subtle Surface Tint Layer (eliminates muddy gray frosted cast in Light/Dark mode) ---
        surfaceOverlay.translatesAutoresizingMaskIntoConstraints = false
        surfaceOverlay.wantsLayer = true

        // --- Top Bar ---
        topBar.translatesAutoresizingMaskIntoConstraints = false
        topBar.wantsLayer = true

        libraryToggleButton.translatesAutoresizingMaskIntoConstraints = false

        statusDot.translatesAutoresizingMaskIntoConstraints = false
        statusDot.wantsLayer = true
        statusDot.layer?.cornerRadius = 3.5

        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.font = NSFont.systemFont(ofSize: 13, weight: .semibold)
        titleLabel.textColor = .labelColor
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        metaLabel.translatesAutoresizingMaskIntoConstraints = false
        metaLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        metaLabel.textColor = .secondaryLabelColor
        metaLabel.lineBreakMode = .byTruncatingTail
        metaLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        retryButton.translatesAutoresizingMaskIntoConstraints = false
        retryButton.bezelStyle = .inline
        retryButton.font = NSFont.systemFont(ofSize: 11, weight: .medium)
        retryButton.isHidden = true

        for btn in [bookmarkButton, pinButton, moreButton, closeButton] {
            btn.translatesAutoresizingMaskIntoConstraints = false
        }

        actionDivider.translatesAutoresizingMaskIntoConstraints = false
        actionDivider.wantsLayer = true

        topBar.addSubview(libraryToggleButton)
        topBar.addSubview(statusDot)
        topBar.addSubview(titleLabel)
        topBar.addSubview(metaLabel)
        topBar.addSubview(retryButton)
        topBar.addSubview(bookmarkButton)
        topBar.addSubview(actionDivider)
        topBar.addSubview(pinButton)
        topBar.addSubview(moreButton)
        topBar.addSubview(closeButton)

        topDivider.translatesAutoresizingMaskIntoConstraints = false
        topDivider.wantsLayer = true

        // --- Conditional Chapter Navigation Bar ---
        chapterBar.translatesAutoresizingMaskIntoConstraints = false
        chapterBar.wantsLayer = true

        prevChapterButton.translatesAutoresizingMaskIntoConstraints = false
        nextChapterButton.translatesAutoresizingMaskIntoConstraints = false

        chapterTitleButton.translatesAutoresizingMaskIntoConstraints = false
        chapterTitleButton.isBordered = false
        chapterTitleButton.font = NSFont.systemFont(ofSize: 11.5, weight: .medium)
        chapterTitleButton.contentTintColor = .secondaryLabelColor
        chapterTitleButton.lineBreakMode = .byTruncatingTail
        chapterTitleButton.alignment = .center
        chapterTitleButton.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        chapterCountLabel.translatesAutoresizingMaskIntoConstraints = false
        chapterCountLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        chapterCountLabel.textColor = .tertiaryLabelColor
        chapterCountLabel.setContentHuggingPriority(.required, for: .horizontal)

        chapterBar.addSubview(prevChapterButton)
        chapterBar.addSubview(chapterTitleButton)
        chapterBar.addSubview(chapterCountLabel)
        chapterBar.addSubview(nextChapterButton)

        chapterDivider.translatesAutoresizingMaskIntoConstraints = false
        chapterDivider.wantsLayer = true

        // --- Center Reading Canvas ---
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.scrollerStyle = .overlay
        scrollView.borderType = .noBorder

        textView.isEditable = false
        textView.isSelectable = true
        textView.selectedTextAttributes = [.backgroundColor: NSColor.clear]
        textView.drawsBackground = false
        textView.isRichText = true
        textView.textContainerInset = NSSize(width: 24, height: 20)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true
        textView.textContainer?.lineFragmentPadding = 0
        scrollView.documentView = textView

        // --- Library View ---
        libraryView.translatesAutoresizingMaskIntoConstraints = false
        libraryView.isHidden = true

        // --- Bottom Progress Hairline + Control Dock ---
        progressTrack.translatesAutoresizingMaskIntoConstraints = false
        progressTrack.wantsLayer = true

        progressFill.translatesAutoresizingMaskIntoConstraints = false
        progressFill.wantsLayer = true
        progressTrack.addSubview(progressFill)

        dock.translatesAutoresizingMaskIntoConstraints = false
        dock.wantsLayer = true

        configurePillPopup(
            speedPopup,
            font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium),
            tooltip: l10n.speedTooltip
        )
        speedPopup.setContentHuggingPriority(.required, for: .horizontal)
        for s in availableSpeeds {
            speedPopup.addItem(withTitle: formatSpeed(s))
            speedPopup.lastItem?.representedObject = s
        }

        configurePillPopup(
            voicePopup,
            font: NSFont.systemFont(ofSize: 12, weight: .medium),
            tooltip: l10n.voiceTooltip
        )
        voicePopup.setContentHuggingPriority(.required, for: .horizontal)
        rebuildVoiceMenu()

        for v in [speedPopup, prevButton, playPauseButton, nextButton, voicePopup] {
            v.translatesAutoresizingMaskIntoConstraints = false
            dock.addSubview(v)
        }

        effectView.addSubview(surfaceOverlay)
        effectView.addSubview(topBar)
        effectView.addSubview(topDivider)
        effectView.addSubview(chapterBar)
        effectView.addSubview(chapterDivider)
        effectView.addSubview(scrollView)
        effectView.addSubview(libraryView)
        effectView.addSubview(progressTrack)
        effectView.addSubview(dock)

        let pw = progressFill.widthAnchor.constraint(equalToConstant: 0)
        progressWidthConstraint = pw
        let chH = chapterBar.heightAnchor.constraint(equalToConstant: 0)
        chapterBarHeightConstraint = chH
        let chDivH = chapterDivider.heightAnchor.constraint(equalToConstant: 0)
        chapterDividerHeightConstraint = chDivH
        let dockH = dock.heightAnchor.constraint(equalToConstant: 58)
        dockHeightConstraint = dockH
        let trackH = progressTrack.heightAnchor.constraint(equalToConstant: 2)
        progressTrackHeightConstraint = trackH

        NSLayoutConstraint.activate([
            // Surface overlay
            surfaceOverlay.topAnchor.constraint(equalTo: effectView.topAnchor),
            surfaceOverlay.leadingAnchor.constraint(equalTo: effectView.leadingAnchor),
            surfaceOverlay.trailingAnchor.constraint(equalTo: effectView.trailingAnchor),
            surfaceOverlay.bottomAnchor.constraint(equalTo: effectView.bottomAnchor),

        // Top bar: Left = Status & Info, Right = All Actions
            topBar.topAnchor.constraint(equalTo: effectView.topAnchor),
            topBar.leadingAnchor.constraint(equalTo: effectView.leadingAnchor),
            topBar.trailingAnchor.constraint(equalTo: effectView.trailingAnchor),
            topBar.heightAnchor.constraint(equalToConstant: 44),

            statusDot.leadingAnchor.constraint(equalTo: topBar.leadingAnchor, constant: 18),
            statusDot.centerYAnchor.constraint(equalTo: topBar.centerYAnchor),
            statusDot.widthAnchor.constraint(equalToConstant: 7),
            statusDot.heightAnchor.constraint(equalToConstant: 7),

            titleLabel.leadingAnchor.constraint(equalTo: statusDot.trailingAnchor, constant: 8),
            titleLabel.centerYAnchor.constraint(equalTo: topBar.centerYAnchor),
            titleLabel.widthAnchor.constraint(lessThanOrEqualTo: topBar.widthAnchor, multiplier: 0.42),

            metaLabel.leadingAnchor.constraint(equalTo: titleLabel.trailingAnchor, constant: 7),
            metaLabel.centerYAnchor.constraint(equalTo: topBar.centerYAnchor),
            metaLabel.trailingAnchor.constraint(lessThanOrEqualTo: retryButton.leadingAnchor, constant: -6),

            retryButton.trailingAnchor.constraint(equalTo: bookmarkButton.leadingAnchor, constant: -6),
            retryButton.centerYAnchor.constraint(equalTo: topBar.centerYAnchor),

            closeButton.trailingAnchor.constraint(equalTo: topBar.trailingAnchor, constant: -12),
            closeButton.centerYAnchor.constraint(equalTo: topBar.centerYAnchor),
            closeButton.widthAnchor.constraint(equalToConstant: 26),
            closeButton.heightAnchor.constraint(equalToConstant: 26),

            moreButton.trailingAnchor.constraint(equalTo: closeButton.leadingAnchor, constant: -3),
            moreButton.centerYAnchor.constraint(equalTo: topBar.centerYAnchor),
            moreButton.widthAnchor.constraint(equalToConstant: 26),
            moreButton.heightAnchor.constraint(equalToConstant: 26),

            pinButton.trailingAnchor.constraint(equalTo: moreButton.leadingAnchor, constant: -3),
            pinButton.centerYAnchor.constraint(equalTo: topBar.centerYAnchor),
            pinButton.widthAnchor.constraint(equalToConstant: 26),
            pinButton.heightAnchor.constraint(equalToConstant: 26),

            actionDivider.trailingAnchor.constraint(equalTo: pinButton.leadingAnchor, constant: -6),
            actionDivider.centerYAnchor.constraint(equalTo: topBar.centerYAnchor),
            actionDivider.widthAnchor.constraint(equalToConstant: 1),
            actionDivider.heightAnchor.constraint(equalToConstant: 14),

            libraryToggleButton.trailingAnchor.constraint(equalTo: actionDivider.leadingAnchor, constant: -6),
            libraryToggleButton.centerYAnchor.constraint(equalTo: topBar.centerYAnchor),
            libraryToggleButton.widthAnchor.constraint(equalToConstant: 26),
            libraryToggleButton.heightAnchor.constraint(equalToConstant: 26),

            bookmarkButton.trailingAnchor.constraint(equalTo: libraryToggleButton.leadingAnchor, constant: -3),
            bookmarkButton.centerYAnchor.constraint(equalTo: topBar.centerYAnchor),
            bookmarkButton.widthAnchor.constraint(equalToConstant: 26),
            bookmarkButton.heightAnchor.constraint(equalToConstant: 26),

            // Top divider
            topDivider.topAnchor.constraint(equalTo: topBar.bottomAnchor),
            topDivider.leadingAnchor.constraint(equalTo: effectView.leadingAnchor),
            topDivider.trailingAnchor.constraint(equalTo: effectView.trailingAnchor),
            topDivider.heightAnchor.constraint(equalToConstant: 1),

            // Chapter bar (lightweight transparent bar with centered chapter title)
            chapterBar.topAnchor.constraint(equalTo: topDivider.bottomAnchor),
            chapterBar.leadingAnchor.constraint(equalTo: effectView.leadingAnchor),
            chapterBar.trailingAnchor.constraint(equalTo: effectView.trailingAnchor),
            chH,

            prevChapterButton.leadingAnchor.constraint(equalTo: chapterBar.leadingAnchor, constant: 12),
            prevChapterButton.centerYAnchor.constraint(equalTo: chapterBar.centerYAnchor),
            prevChapterButton.widthAnchor.constraint(equalToConstant: 22),
            prevChapterButton.heightAnchor.constraint(equalToConstant: 22),

            nextChapterButton.trailingAnchor.constraint(equalTo: chapterBar.trailingAnchor, constant: -12),
            nextChapterButton.centerYAnchor.constraint(equalTo: chapterBar.centerYAnchor),
            nextChapterButton.widthAnchor.constraint(equalToConstant: 22),
            nextChapterButton.heightAnchor.constraint(equalToConstant: 22),

            chapterCountLabel.trailingAnchor.constraint(equalTo: nextChapterButton.leadingAnchor, constant: -6),
            chapterCountLabel.centerYAnchor.constraint(equalTo: chapterBar.centerYAnchor),

            chapterTitleButton.centerXAnchor.constraint(equalTo: chapterBar.centerXAnchor),
            chapterTitleButton.leadingAnchor.constraint(greaterThanOrEqualTo: prevChapterButton.trailingAnchor, constant: 8),
            chapterTitleButton.trailingAnchor.constraint(lessThanOrEqualTo: chapterCountLabel.leadingAnchor, constant: -8),
            chapterTitleButton.centerYAnchor.constraint(equalTo: chapterBar.centerYAnchor),

            chapterDivider.topAnchor.constraint(equalTo: chapterBar.bottomAnchor),
            chapterDivider.leadingAnchor.constraint(equalTo: effectView.leadingAnchor),
            chapterDivider.trailingAnchor.constraint(equalTo: effectView.trailingAnchor),
            chDivH,

            // Scroll view (Reader)
            scrollView.topAnchor.constraint(equalTo: chapterDivider.bottomAnchor),
            scrollView.leadingAnchor.constraint(equalTo: effectView.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: effectView.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: progressTrack.topAnchor),

            // Library view
            libraryView.topAnchor.constraint(equalTo: topDivider.bottomAnchor),
            libraryView.leadingAnchor.constraint(equalTo: effectView.leadingAnchor),
            libraryView.trailingAnchor.constraint(equalTo: effectView.trailingAnchor),
            libraryView.bottomAnchor.constraint(equalTo: progressTrack.topAnchor),

            // Progress track
            progressTrack.leadingAnchor.constraint(equalTo: effectView.leadingAnchor),
            progressTrack.trailingAnchor.constraint(equalTo: effectView.trailingAnchor),
            progressTrack.bottomAnchor.constraint(equalTo: dock.topAnchor),
            trackH,

            progressFill.leadingAnchor.constraint(equalTo: progressTrack.leadingAnchor),
            progressFill.topAnchor.constraint(equalTo: progressTrack.topAnchor),
            progressFill.bottomAnchor.constraint(equalTo: progressTrack.bottomAnchor),
            pw,

            // Bottom dock
            dock.leadingAnchor.constraint(equalTo: effectView.leadingAnchor),
            dock.trailingAnchor.constraint(equalTo: effectView.trailingAnchor),
            dock.bottomAnchor.constraint(equalTo: effectView.bottomAnchor),
            dockH,

            // Left: speed
            speedPopup.leadingAnchor.constraint(equalTo: dock.leadingAnchor, constant: 16),
            speedPopup.centerYAnchor.constraint(equalTo: dock.centerYAnchor),
            speedPopup.trailingAnchor.constraint(lessThanOrEqualTo: prevButton.leadingAnchor, constant: -8),

            // Center: transport controls
            playPauseButton.centerXAnchor.constraint(equalTo: dock.centerXAnchor),
            playPauseButton.centerYAnchor.constraint(equalTo: dock.centerYAnchor),
            playPauseButton.widthAnchor.constraint(equalToConstant: 36),
            playPauseButton.heightAnchor.constraint(equalToConstant: 36),

            prevButton.trailingAnchor.constraint(equalTo: playPauseButton.leadingAnchor, constant: -12),
            prevButton.centerYAnchor.constraint(equalTo: dock.centerYAnchor),
            prevButton.widthAnchor.constraint(equalToConstant: 28),
            prevButton.heightAnchor.constraint(equalToConstant: 28),

            nextButton.leadingAnchor.constraint(equalTo: playPauseButton.trailingAnchor, constant: 12),
            nextButton.centerYAnchor.constraint(equalTo: dock.centerYAnchor),
            nextButton.widthAnchor.constraint(equalToConstant: 28),
            nextButton.heightAnchor.constraint(equalToConstant: 28),

            // Right: voice
            voicePopup.trailingAnchor.constraint(equalTo: dock.trailingAnchor, constant: -16),
            voicePopup.centerYAnchor.constraint(equalTo: dock.centerYAnchor),
            voicePopup.leadingAnchor.constraint(greaterThanOrEqualTo: nextButton.trailingAnchor, constant: 8),
        ])
    }

    private func configurePillPopup(_ popup: NSPopUpButton, font: NSFont, tooltip: String) {
        popup.isBordered = false
        popup.font = font
        popup.toolTip = tooltip
        popup.controlSize = .small
        popup.contentTintColor = .secondaryLabelColor
    }

    private func applyLocalization() {
        let strings = l10n
        retryButton.title = strings.retry
        moreButton.toolTip = strings.moreOptionsTooltip
        closeButton.toolTip = strings.closeTooltip
        prevButton.toolTip = strings.prevSentenceTooltip
        nextButton.toolTip = strings.nextSentenceTooltip
        prevChapterButton.toolTip = strings.prevChapterTooltip
        nextChapterButton.toolTip = strings.nextChapterTooltip
        chapterTitleButton.toolTip = strings.tocTooltip
        speedPopup.toolTip = strings.speedTooltip
        voicePopup.toolTip = strings.voiceTooltip
        playPauseButton.applyLocalization(strings)
        libraryView.applyLocalization(strings)
        applyPinState()
        updateBookmarkButton()
        updateViewModeUI()
    }

    private func rebuildVoiceMenu() {
        voicePopup.removeAllItems()
        let options = engine.config.voiceOptions(language: engine.config.resolvedLanguage)
        let isEdge = engine.config.provider.lowercased() == "edge-tts" || engine.config.provider.lowercased() == "edge"
        var selectedMenuItem: NSMenuItem?

        for (idx, v) in options.enumerated() {
            if isEdge && (idx == 6 || idx == curatedEdgeVoices.count) {
                voicePopup.menu?.addItem(.separator())
            }
            let item = NSMenuItem(title: v.displayTitle, action: nil, keyEquivalent: "")
            item.representedObject = v.id
            voicePopup.menu?.addItem(item)
            if v.id == engine.config.voice {
                selectedMenuItem = item
            }
        }
        if let selectedMenuItem {
            voicePopup.select(selectedMenuItem)
        } else if let firstSelectable = voicePopup.menu?.items.first(where: { !$0.isSeparatorItem }) {
            voicePopup.select(firstSelectable)
        }
    }

    private func wireActions() {
        session.onSessionChanged = { [weak self] in
            self?.handleSessionChanged()
        }
        session.onPlaybackStateChanged = { [weak self] state in
            self?.handleStateChange(state)
        }
        session.onError = { [weak self] message in
            self?.presentAlert(message)
        }
        session.library.onChange = { [weak self] in
            guard let self else { return }
            self.libraryView.setActiveItemID(self.session.activeLibraryItemID)
            self.libraryView.reloadData()
            self.updateBookmarkButton()
            self.updateMetaLabel()
        }

        textView.onClickSegment = { [weak self] chapterIndex, segmentIndex in
            guard let self else { return }
            self.lastManualScrollTime = .distantPast
            self.session.jumpToChapter(chapterIndex, segmentIndex: segmentIndex, autoPlay: true)
        }
        textView.onKeyAction = { [weak self] event in
            self?.handleKeyDown(event) ?? false
        }

        libraryView.onSelectItem = { [weak self] item in
            guard let self else { return }
            let result = self.session.openLibraryItem(item, autoPlay: true)
            switch result {
            case .success:
                self.viewMode = .reader
                self.updateViewModeUI()
            case .failure(let err):
                self.presentAlert(self.l10n.localizedLoadError(err))
            }
        }
        libraryView.onRemoveItem = { [weak self] item in
            guard let self else { return }
            guard self.confirmLibraryRemoval(for: item) else { return }
            if self.session.activeLibraryItemID == item.id {
                self.session.toggleBookmark()
            } else {
                self.session.library.removeItem(id: item.id)
            }
        }

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleUserScroll),
            name: NSScrollView.willStartLiveScrollNotification,
            object: scrollView
        )

        scrollView.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleScrollBoundsChanged),
            name: NSView.boundsDidChangeNotification,
            object: scrollView.contentView
        )

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleSelectionDidChange),
            name: NSTextView.didChangeSelectionNotification,
            object: textView
        )

        libraryToggleButton.target = self
        libraryToggleButton.action = #selector(onToggleLibraryView)

        bookmarkButton.target = self
        bookmarkButton.action = #selector(onToggleBookmark)

        prevChapterButton.target = self
        prevChapterButton.action = #selector(onPreviousChapter)

        nextChapterButton.target = self
        nextChapterButton.action = #selector(onNextChapter)

        chapterTitleButton.target = self
        chapterTitleButton.action = #selector(onShowTOC)

        playPauseButton.target = self
        playPauseButton.action = #selector(onPlayPause)

        prevButton.target = self
        prevButton.action = #selector(onPrevious)

        nextButton.target = self
        nextButton.action = #selector(onNext)

        pinButton.target = self
        pinButton.action = #selector(onTogglePin)

        moreButton.target = self
        moreButton.action = #selector(onOpenMoreMenu)

        closeButton.target = self
        closeButton.action = #selector(onClose)

        retryButton.target = self
        retryButton.action = #selector(onRetry)

        speedPopup.target = self
        speedPopup.action = #selector(onSpeedChanged)

        voicePopup.target = self
        voicePopup.action = #selector(onVoiceChanged)
    }

    private func handleSessionChanged() {
        let newDoc = session.currentDocument
        let newGen = session.documentGeneration
        let activeChapter = session.currentChapterIndex
        let sameBook = (newGen == renderedDocGeneration)
        let alreadyMounted = sameBook && windowModel.contains(chapterIndex: activeChapter)

        currentDoc = newDoc
        if let doc = newDoc {
            if !alreadyMounted {
                lastHighlightedChapter = nil
                lastHighlightedIndex = nil
                lastManualScrollTime = .distantPast
                rebuildWindowAroundActiveChapter(activeChapter: activeChapter, activeDoc: doc)
            } else {
                // Active chapter is already mounted in the continuous window:
                // ensure immediate neighbors are loaded without flashing or rebuilding the canvas.
                ensureImmediateNeighborsMounted(around: activeChapter)
                renderTextAttributes(activeIndex: engine.state.activeIndex, finished: engine.state == .finished)
            }
        }
        libraryView.setActiveItemID(session.activeLibraryItemID)
        updateBookmarkButton()
        updateChapterBar()
        updateViewModeUI()
        handleStateChange(engine.state)
    }

    private func rebuildWindowAroundActiveChapter(activeChapter: Int, activeDoc: SegmentedDocument) {
        var initial: [(chapterIndex: Int, title: String, document: SegmentedDocument)] = []
        if session.chaptersCount > 1,
           let prev = session.adjacentReadableChapter(from: activeChapter, direction: -1) {
            initial.append(prev)
        }
        initial.append((activeChapter, session.currentChapterTitle, activeDoc))
        if session.chaptersCount > 1,
           let next = session.adjacentReadableChapter(from: activeChapter, direction: 1) {
            initial.append(next)
        }

        windowModel.reset(with: initial)
        textView.setWindowSegments(windowModel.segments)
        renderedDocGeneration = session.documentGeneration
        lastRenderedActiveChapter = nil
        lastRenderedActiveIndex = nil
        lastRenderedFinished = false

        renderFullWindowAttributedString(
            activeChapter: activeChapter,
            activeIndex: engine.state.activeIndex,
            finished: engine.state == .finished
        )

        // Position scroll cleanly at the active segment (or start of active chapter, NOT the prepended previous chapter).
        let targetSeg = engine.state.activeIndex ?? 0
        scrollImmediatelyTo(chapterIndex: activeChapter, segmentIndex: targetSeg)
    }

    private func ensureImmediateNeighborsMounted(around activeChapter: Int) {
        guard session.chaptersCount > 1 else { return }
        if windowModel.lastChapterIndex == activeChapter {
            appendNextChapterIfNeeded()
        }
        if windowModel.firstChapterIndex == activeChapter {
            prependPreviousChapterIfNeeded()
        }
    }

    @objc private func handleScrollBoundsChanged() {
        guard !isMutatingScrollWindow,
              viewMode == .reader,
              session.chaptersCount > 1,
              !windowModel.isEmpty else {
            return
        }
        let visible = scrollView.documentVisibleRect
        let docHeight = textView.bounds.height
        guard docHeight > 0 else { return }

        if visible.maxY >= docHeight - 450 {
            appendNextChapterIfNeeded()
        } else if visible.minY <= 350 {
            prependPreviousChapterIfNeeded()
        }
    }

    private func appendNextChapterIfNeeded() {
        guard !isMutatingScrollWindow,
              let lastCh = windowModel.lastChapterIndex,
              let next = session.adjacentReadableChapter(from: lastCh, direction: 1),
              let storage = textView.textStorage else {
            return
        }

        isMutatingScrollWindow = true
        defer { isMutatingScrollWindow = false }

        guard let insertion = windowModel.append(
            chapterIndex: next.chapterIndex,
            title: next.title,
            document: next.document
        ) else {
            return
        }

        let upcomingColor = Self.dynamicInk(lightAlpha: 0.84, darkAlpha: 0.84)
        let readColor = Self.dynamicInk(lightAlpha: 0.42, darkAlpha: 0.44)
        let baseColor = next.chapterIndex < session.currentChapterIndex ? readColor : upcomingColor
        let chapterAttr = buildBaseAttributedString(for: next.document, baseColor: baseColor, addChapterTopGap: true)

        storage.beginEditing()
        if insertion.needsLeadingSeparator {
            storage.append(makeChapterSeparatorAttributedString())
        }
        storage.append(chapterAttr)
        storage.endEditing()

        textView.setWindowSegments(windowModel.segments)

        // Trim leading chapter if window grew past cap and leading chapter is safely above viewport & not playing.
        if windowModel.chapters.count > ChapterWindowModel.maxWindowChapters,
           let first = windowModel.chapters.first,
           first.chapterIndex != session.currentChapterIndex,
           windowModel.chapters.count >= 2,
           let secondOffset = windowModel.chapters.dropFirst().first?.baseUTF16Offset,
           let layoutManager = textView.layoutManager,
           let textContainer = textView.textContainer {
            let visible = scrollView.documentVisibleRect
            let secondY = characterMinY(at: secondOffset, layoutManager: layoutManager, textContainer: textContainer)
            if secondY < visible.minY - 250 {
                trimLeadingChapterPreservingScroll(protectedChapterIndex: session.currentChapterIndex)
            }
        }
    }

    private func prependPreviousChapterIfNeeded() {
        guard !isMutatingScrollWindow,
              let firstCh = windowModel.firstChapterIndex,
              let prev = session.adjacentReadableChapter(from: firstCh, direction: -1),
              let storage = textView.textStorage,
              let layoutManager = textView.layoutManager,
              let textContainer = textView.textContainer else {
            return
        }

        isMutatingScrollWindow = true
        defer { isMutatingScrollWindow = false }

        let visibleBefore = scrollView.documentVisibleRect
        let anchorChar = topVisibleCharacterIndex(
            in: visibleBefore,
            layoutManager: layoutManager,
            textContainer: textContainer
        )
        let oldAnchorY = characterMinY(at: anchorChar, layoutManager: layoutManager, textContainer: textContainer)
        let offsetFromTop = oldAnchorY - visibleBefore.minY

        guard let prepended = windowModel.prepend(
            chapterIndex: prev.chapterIndex,
            title: prev.title,
            document: prev.document
        ) else {
            return
        }

        let upcomingColor = Self.dynamicInk(lightAlpha: 0.84, darkAlpha: 0.84)
        let readColor = Self.dynamicInk(lightAlpha: 0.42, darkAlpha: 0.44)
        let baseColor = prev.chapterIndex < session.currentChapterIndex ? readColor : upcomingColor
        let chapterAttr = buildBaseAttributedString(for: prev.document, baseColor: baseColor, addChapterTopGap: false)
        if prepended.needsTrailingSeparator {
            chapterAttr.append(makeChapterSeparatorAttributedString())
        }

        // Preserve any active user selection across the prepend shift.
        let shiftedSelection: [NSValue] = textView.selectedRanges.map { val in
            let r = val.rangeValue
            return NSValue(range: NSRange(location: r.location + prepended.insertedUTF16Length, length: r.length))
        }

        storage.beginEditing()
        // Add chapter top breathing space to what used to be the first chapter.
        if windowModel.chapters.count >= 2 {
            let oldFirst = windowModel.chapters[1]
            applyChapterTopGap(to: storage, chapterStartOffset: oldFirst.baseUTF16Offset, doc: oldFirst.document)
        }
        storage.insert(chapterAttr, at: 0)
        storage.endEditing()

        textView.setWindowSegments(windowModel.segments)
        if let active = engine.state.activeIndex, engine.state != .finished {
            textView.activeRange = windowModel.combinedRange(chapterIndex: session.currentChapterIndex, segmentIndex: active)
        }
        if !shiftedSelection.isEmpty {
            textView.selectedRanges = shiftedSelection
        }

        let newAnchorChar = min(max(0, anchorChar + prepended.insertedUTF16Length), max(0, storage.length - 1))
        layoutManager.ensureLayout(forCharacterRange: NSRange(location: 0, length: newAnchorChar + 1))
        let newAnchorY = characterMinY(at: newAnchorChar, layoutManager: layoutManager, textContainer: textContainer)
        let targetY = max(0, newAnchorY - offsetFromTop)
        scrollView.contentView.scroll(to: NSPoint(x: 0, y: targetY))
        scrollView.reflectScrolledClipView(scrollView.contentView)

        // Trim trailing chapter if window grew past cap and trailing chapter is safely below viewport & not playing.
        if windowModel.chapters.count > ChapterWindowModel.maxWindowChapters,
           let last = windowModel.chapters.last,
           last.chapterIndex != session.currentChapterIndex {
            let visibleNow = scrollView.documentVisibleRect
            let lastY = characterMinY(at: last.baseUTF16Offset, layoutManager: layoutManager, textContainer: textContainer)
            if lastY > visibleNow.maxY + 250,
               let removeRange = windowModel.trimLast(protectedChapterIndex: session.currentChapterIndex),
               NSMaxRange(removeRange) <= storage.length {
                storage.beginEditing()
                storage.deleteCharacters(in: removeRange)
                storage.endEditing()
                textView.setWindowSegments(windowModel.segments)
            }
        }
    }

    private func trimLeadingChapterPreservingScroll(protectedChapterIndex: Int) {
        guard let storage = textView.textStorage,
              let layoutManager = textView.layoutManager,
              let textContainer = textView.textContainer else {
            return
        }
        let visibleBefore = scrollView.documentVisibleRect
        let anchorChar = topVisibleCharacterIndex(
            in: visibleBefore,
            layoutManager: layoutManager,
            textContainer: textContainer
        )
        let oldAnchorY = characterMinY(at: anchorChar, layoutManager: layoutManager, textContainer: textContainer)
        let offsetFromTop = oldAnchorY - visibleBefore.minY

        guard let removeRange = windowModel.trimFirst(protectedChapterIndex: protectedChapterIndex),
              NSMaxRange(removeRange) <= storage.length,
              anchorChar >= removeRange.length else {
            return
        }

        let shiftedSelection: [NSValue] = textView.selectedRanges.compactMap { val in
            let r = val.rangeValue
            guard r.location >= removeRange.length else { return nil }
            return NSValue(range: NSRange(location: r.location - removeRange.length, length: r.length))
        }

        storage.beginEditing()
        storage.deleteCharacters(in: removeRange)
        storage.endEditing()

        textView.setWindowSegments(windowModel.segments)
        if let active = engine.state.activeIndex, engine.state != .finished {
            textView.activeRange = windowModel.combinedRange(chapterIndex: session.currentChapterIndex, segmentIndex: active)
        }
        if !shiftedSelection.isEmpty {
            textView.selectedRanges = shiftedSelection
        }

        let newAnchorChar = max(0, min(anchorChar - removeRange.length, max(0, storage.length - 1)))
        layoutManager.ensureLayout(forCharacterRange: NSRange(location: 0, length: newAnchorChar + 1))
        let newAnchorY = characterMinY(at: newAnchorChar, layoutManager: layoutManager, textContainer: textContainer)
        let targetY = max(0, newAnchorY - offsetFromTop)
        scrollView.contentView.scroll(to: NSPoint(x: 0, y: targetY))
        scrollView.reflectScrolledClipView(scrollView.contentView)
    }

    private func topVisibleCharacterIndex(
        in visibleRect: NSRect,
        layoutManager: NSLayoutManager,
        textContainer: NSTextContainer
    ) -> Int {
        let storageLen = textView.textStorage?.length ?? 0
        guard storageLen > 0 else { return 0 }
        let containerY = max(0, visibleRect.minY - textView.textContainerInset.height)
        var frac: CGFloat = 0
        let glyphIdx = layoutManager.glyphIndex(
            for: NSPoint(x: 0, y: containerY),
            in: textContainer,
            fractionOfDistanceThroughGlyph: &frac
        )
        guard glyphIdx < layoutManager.numberOfGlyphs else { return max(0, storageLen - 1) }
        return min(storageLen - 1, layoutManager.characterIndexForGlyph(at: glyphIdx))
    }

    private func characterMinY(
        at charIndex: Int,
        layoutManager: NSLayoutManager,
        textContainer: NSTextContainer
    ) -> CGFloat {
        let storageLen = textView.textStorage?.length ?? 0
        guard storageLen > 0 else { return 0 }
        let clamped = max(0, min(storageLen - 1, charIndex))
        let range = NSRange(location: clamped, length: 1)
        layoutManager.ensureLayout(forCharacterRange: range)
        let glyphRange = layoutManager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
        guard glyphRange.length > 0 else { return 0 }
        let rect = layoutManager.boundingRect(forGlyphRange: glyphRange, in: textContainer)
        return rect.origin.y + textView.textContainerInset.height
    }

    private func makeChapterSeparatorAttributedString() -> NSAttributedString {
        let p = NSMutableParagraphStyle()
        p.lineSpacing = 0
        p.paragraphSpacing = 0
        return NSAttributedString(
            string: ChapterWindowModel.separator,
            attributes: [
                .font: NSFont.systemFont(ofSize: 8),
                .paragraphStyle: p,
            ]
        )
    }

    private func applyChapterTopGap(to storage: NSMutableAttributedString, chapterStartOffset: Int, doc: SegmentedDocument) {
        let firstLen = doc.blocks.first?.displayRange.length ?? min(1, (doc.displayText as NSString).length)
        guard firstLen > 0, chapterStartOffset + firstLen <= storage.length else { return }
        let range = NSRange(location: chapterStartOffset, length: firstLen)
        let existing = (storage.attribute(.paragraphStyle, at: chapterStartOffset, effectiveRange: nil) as? NSParagraphStyle)
        let mutable = (existing?.mutableCopy() as? NSMutableParagraphStyle) ?? NSMutableParagraphStyle()
        mutable.paragraphSpacingBefore = max(mutable.paragraphSpacingBefore, 26)
        storage.addAttribute(.paragraphStyle, value: mutable, range: range)
    }

    private func updateViewModeUI() {
        let isLibrary = (viewMode == .library)
        let hasDoc = session.hasActiveDocument

        scrollView.isHidden = isLibrary
        libraryView.isHidden = !isLibrary

        if isLibrary {
            libraryToggleButton.setSymbol("books.vertical.fill", pointSize: 12, weight: .medium)
            libraryToggleButton.toolTip = hasDoc ? l10n.backToReaderTooltip : l10n.libraryTooltip
            libraryToggleButton.isEnabled = hasDoc
            libraryToggleButton.activeTint = .controlAccentColor
            titleLabel.stringValue = l10n.libraryTitle
            bookmarkButton.isHidden = true
        } else {
            libraryToggleButton.setSymbol("books.vertical", pointSize: 12, weight: .medium)
            libraryToggleButton.toolTip = l10n.libraryTooltip
            libraryToggleButton.isEnabled = true
            libraryToggleButton.activeTint = nil
            titleLabel.stringValue = session.loaded?.kind == .snippet ? "ReadPop" : session.documentTitle
            bookmarkButton.isHidden = !hasDoc
        }

        let showDock = hasDoc
        dock.isHidden = !showDock
        progressTrack.isHidden = !showDock
        dockHeightConstraint?.constant = showDock ? 58 : 0
        progressTrackHeightConstraint?.constant = showDock ? 2 : 0

        updateChapterBar()
        updateMetaLabel()
    }

    private func updateChapterBar() {
        let showBar = (viewMode == .reader) && session.hasNavigationBar
        chapterBar.isHidden = !showBar
        chapterDivider.isHidden = !showBar
        chapterBarHeightConstraint?.constant = showBar ? 30 : 0
        chapterDividerHeightConstraint?.constant = showBar ? 1 : 0
        guard showBar else { return }

        let multiChapter = session.chaptersCount > 1
        prevChapterButton.isHidden = !multiChapter
        nextChapterButton.isHidden = !multiChapter
        chapterCountLabel.isHidden = !multiChapter
        prevChapterButton.isEnabled = session.canGoPreviousChapter
        nextChapterButton.isEnabled = session.canGoNextChapter
        if multiChapter {
            let ratio = Double(session.currentChapterIndex + 1) / Double(session.chaptersCount)
            chapterCountLabel.stringValue = L10n.formatProgressPercent(ratio)
            chapterCountLabel.toolTip = "\(session.currentChapterIndex + 1) / \(session.chaptersCount)"
        }
        let chTitle = session.currentChapterTitle.isEmpty ? l10n.tocTooltip : session.currentChapterTitle
        chapterTitleButton.title = "\(chTitle) ▾"
    }

    private func updateBookmarkButton() {
        let saved = session.isBookmarked
        bookmarkButton.setSymbol(saved ? "bookmark.fill" : "bookmark", pointSize: 12, weight: .medium)
        bookmarkButton.activeTint = saved ? .controlAccentColor : nil
        bookmarkButton.toolTip = saved ? l10n.savedInLibraryTooltip : l10n.saveToLibraryTooltip
    }

    private func confirmLibraryRemoval(for item: LibraryItem) -> Bool {
        let strings = l10n
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = strings.confirmRemoveLibraryTitle(item.title)
        alert.informativeText = strings.confirmRemoveLibraryMessage
        let removeBtn = alert.addButton(withTitle: strings.confirmRemoveButton)
        removeBtn.hasDestructiveAction = true
        let cancelBtn = alert.addButton(withTitle: strings.cancelButton)
        cancelBtn.keyEquivalent = "\u{1b}"
        NSApp.activate(ignoringOtherApps: true)
        return alert.runModal() == .alertFirstButtonReturn
    }

    private func presentAlert(_ message: String) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "ReadPop"
        alert.informativeText = message
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }

    // MARK: - Appearance & State Rendering

    private func statusDotColor(for state: PlaybackState) -> NSColor {
        switch state {
        case .idle, .paused:
            return .tertiaryLabelColor
        case .buffering:
            return .systemOrange
        case .playing:
            return .controlAccentColor
        case .finished:
            return .systemGreen
        case .error:
            return .systemRed
        }
    }

    private var isDarkAppearance: Bool {
        effectView.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    }

    private func refreshAppearanceColors() {
        let isDark = isDarkAppearance
        let dotColor = statusDotColor(for: engine.state)

        let desiredMaterial: NSVisualEffectView.Material = isDark ? .hudWindow : .popover
        if effectView.material != desiredMaterial {
            effectView.material = desiredMaterial
        }

        effectView.effectiveAppearance.performAsCurrentDrawingAppearance {
            surfaceOverlay.layer?.backgroundColor = isDark
                ? NSColor(white: 0.09, alpha: 0.56).cgColor
                : NSColor.white.withAlphaComponent(0.62).cgColor
            topBar.layer?.backgroundColor = isDark
                ? NSColor.white.withAlphaComponent(0.025).cgColor
                : NSColor.white.withAlphaComponent(0.28).cgColor
            dock.layer?.backgroundColor = isDark
                ? NSColor.white.withAlphaComponent(0.025).cgColor
                : NSColor.white.withAlphaComponent(0.28).cgColor
            topDivider.layer?.backgroundColor = isDark
                ? NSColor.white.withAlphaComponent(0.09).cgColor
                : NSColor.black.withAlphaComponent(0.08).cgColor
            actionDivider.layer?.backgroundColor = isDark
                ? NSColor.white.withAlphaComponent(0.14).cgColor
                : NSColor.black.withAlphaComponent(0.11).cgColor
            chapterBar.layer?.backgroundColor = NSColor.clear.cgColor
            chapterDivider.layer?.backgroundColor = isDark
                ? NSColor.white.withAlphaComponent(0.06).cgColor
                : NSColor.black.withAlphaComponent(0.05).cgColor
            progressTrack.layer?.backgroundColor = isDark
                ? NSColor.white.withAlphaComponent(0.10).cgColor
                : NSColor.black.withAlphaComponent(0.08).cgColor
            progressFill.layer?.backgroundColor = NSColor.controlAccentColor.cgColor
            statusDot.layer?.backgroundColor = dotColor.cgColor
        }
        libraryView.refreshAppearance(isDark: isDark)
        renderTextAttributes(activeIndex: engine.state.activeIndex, finished: engine.state == .finished)
        textView.needsDisplay = true
    }

    private func handleStateChange(_ state: PlaybackState) {
        let total = currentDoc?.segments.count ?? 0
        stopBufferingPulse()
        retryButton.isHidden = true

        let dotColor = statusDotColor(for: state)
        effectView.effectiveAppearance.performAsCurrentDrawingAppearance {
            statusDot.layer?.backgroundColor = dotColor.cgColor
        }

        switch state {
        case .idle:
            playPauseButton.setPlaying(false)
            updateProgress(current: 0, total: total)

        case .buffering(let idx):
            startBufferingPulse()
            playPauseButton.setPlaying(true)
            updateHighlightAndScroll(activeIndex: idx, finished: false)
            updateProgress(current: idx + 1, total: total)

        case .playing(let idx):
            playPauseButton.setPlaying(true)
            updateHighlightAndScroll(activeIndex: idx, finished: false)
            updateProgress(current: idx + 1, total: total)

        case .paused(let idx):
            playPauseButton.setPlaying(false)
            updateHighlightAndScroll(activeIndex: idx, finished: false)
            updateProgress(current: idx + 1, total: total)

        case .finished:
            playPauseButton.setPlaying(false)
            renderTextAttributes(activeIndex: nil, finished: true)
            updateProgress(current: total, total: total)

        case .error(let idx, _):
            retryButton.isHidden = false
            playPauseButton.setPlaying(false)
            updateHighlightAndScroll(activeIndex: idx, finished: false)
        }

        updateChapterBar()
        updateMetaLabel()
    }

    private func updateMetaLabel() {
        let strings = l10n
        if viewMode == .library {
            let count = session.library.items.count
            metaLabel.stringValue = count > 0 ? strings.libraryItemCount(count) : ""
            metaLabel.toolTip = nil
            return
        }
        guard let doc = currentDoc else {
            metaLabel.stringValue = ""
            metaLabel.toolTip = nil
            return
        }

        let total = doc.segments.count
        let totalWords = doc.wordCount
        metaLabel.toolTip = strings.documentStatsTooltip(
            words: totalWords,
            characters: doc.characterCount,
            sentences: total
        )

        let selRange = textView.selectedRange()
        if selRange.length > 0,
           let storage = textView.textStorage,
           NSMaxRange(selRange) <= storage.length {
            let selectedText = (storage.string as NSString).substring(with: selRange)
            let selectedWords = TextSegmenter.wordCount(selectedText)
            if selectedWords > 0 {
                metaLabel.stringValue = strings.selectedWordCount(selected: selectedWords, total: totalWords)
                return
            }
        }

        let wordsSuffix = totalWords > 0 ? " · \(strings.wordCount(totalWords))" : ""
        switch engine.state {
        case .idle:
            metaLabel.stringValue = ""
        case .buffering(let idx):
            metaLabel.stringValue = "\(idx + 1) / \(total) · \(strings.buffering)"
        case .playing(let idx):
            metaLabel.stringValue = "\(idx + 1) / \(total)\(wordsSuffix)"
        case .paused(let idx):
            metaLabel.stringValue = "\(idx + 1) / \(total) · \(strings.paused)\(wordsSuffix)"
        case .finished:
            metaLabel.stringValue = "\(strings.finished(count: total))\(wordsSuffix)"
        case .error(_, let msg):
            metaLabel.stringValue = msg
        }
    }

    private func updateHighlightAndScroll(activeIndex: Int, finished: Bool) {
        renderTextAttributes(activeIndex: activeIndex, finished: finished)
        let activeChapter = session.currentChapterIndex
        if lastHighlightedChapter != activeChapter || lastHighlightedIndex != activeIndex {
            lastHighlightedChapter = activeChapter
            lastHighlightedIndex = activeIndex
            scrollToSegmentIfAppropriate(chapterIndex: activeChapter, segmentIndex: activeIndex)
        }
    }

    private static func dynamicInk(lightAlpha: CGFloat, darkAlpha: CGFloat) -> NSColor {
        NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            return isDark
                ? NSColor.white.withAlphaComponent(darkAlpha)
                : NSColor.black.withAlphaComponent(lightAlpha)
        }
    }

    private func makeBodyFont(size: CGFloat, weight: NSFont.Weight = .regular) -> NSFont {
        if weight == .regular, let pingfang = NSFont(name: "PingFangSC-Regular", size: size) {
            return pingfang
        }
        if weight == .semibold || weight == .bold, let pingfangSemi = NSFont(name: "PingFangSC-Semibold", size: size) {
            return pingfangSemi
        }
        return NSFont.systemFont(ofSize: size, weight: weight)
    }

    private func applyInlineStyle(
        _ style: InlineStyleSpan.Style,
        to storage: NSMutableAttributedString,
        range: NSRange,
        baseSize: CGFloat,
        isDark: Bool
    ) {
        let len = storage.length
        guard range.location >= 0, NSMaxRange(range) <= len, range.length > 0 else { return }

        switch style {
        case .bold:
            storage.addAttribute(.font, value: makeBodyFont(size: baseSize, weight: .semibold), range: range)

        case .italic:
            let base = makeBodyFont(size: baseSize, weight: .regular)
            let converted = NSFontManager.shared.convert(base, toHaveTrait: .italicFontMask)
            let hasItalic = NSFontManager.shared.traits(of: converted).contains(.italicFontMask)
            if hasItalic {
                storage.addAttribute(.font, value: converted, range: range)
            } else {
                // PingFangSC has no native italic face; apply subtle typographic obliqueness instead.
                storage.addAttribute(.obliqueness, value: CGFloat(0.16), range: range)
            }

        case .boldItalic:
            let boldFont = makeBodyFont(size: baseSize, weight: .semibold)
            let converted = NSFontManager.shared.convert(boldFont, toHaveTrait: .italicFontMask)
            let hasItalic = NSFontManager.shared.traits(of: converted).contains(.italicFontMask)
            storage.addAttribute(.font, value: hasItalic ? converted : boldFont, range: range)
            if !hasItalic {
                storage.addAttribute(.obliqueness, value: CGFloat(0.16), range: range)
            }

        case .code:
            let mono = NSFont.monospacedSystemFont(ofSize: max(11, baseSize * 0.92), weight: .regular)
            let bg = NSColor.labelColor.withAlphaComponent(isDark ? 0.12 : 0.065)
            storage.addAttributes([.font: mono, .backgroundColor: bg], range: range)
        }
    }

    private func buildBaseAttributedString(
        for doc: SegmentedDocument,
        baseColor: NSColor,
        addChapterTopGap: Bool = false
    ) -> NSMutableAttributedString {
        let isDark = isDarkAppearance
        let bodyFont = makeBodyFont(size: currentFontSize, weight: .regular)
        textView.activeFont = bodyFont

        let bodyPara = NSMutableParagraphStyle()
        bodyPara.lineSpacing = round(currentFontSize * 0.52)
        bodyPara.paragraphSpacing = round(currentFontSize * 0.72)
        bodyPara.lineBreakMode = .byWordWrapping

        let attributed = NSMutableAttributedString(
            string: doc.displayText,
            attributes: [
                .font: bodyFont,
                .paragraphStyle: bodyPara,
                .foregroundColor: baseColor,
            ]
        )

        let totalLen = attributed.length
        for (blockIdx, block) in doc.blocks.enumerated() {
            let range = block.displayRange
            guard range.location >= 0, NSMaxRange(range) <= totalLen, range.length > 0 else { continue }
            let extraTopGap: CGFloat = (addChapterTopGap && blockIdx == 0) ? 26 : 0

            var blockFontSize = currentFontSize
            switch block.kind {
            case .heading(let level):
                let scale: CGFloat
                switch level {
                case 1: scale = 1.38
                case 2: scale = 1.22
                case 3: scale = 1.10
                default: scale = 1.04
                }
                blockFontSize = round(currentFontSize * scale)
                let headingFont = makeBodyFont(size: blockFontSize, weight: .semibold)
                let p = NSMutableParagraphStyle()
                p.lineSpacing = round(blockFontSize * 0.36)
                p.paragraphSpacingBefore = (range.location == 0 ? 0 : round(currentFontSize * (level == 1 ? 1.1 : 0.85))) + extraTopGap
                p.paragraphSpacing = round(currentFontSize * 0.55)
                p.lineBreakMode = .byWordWrapping
                attributed.addAttributes([.font: headingFont, .paragraphStyle: p], range: range)

            case .blockquote:
                let p = NSMutableParagraphStyle()
                p.lineSpacing = round(currentFontSize * 0.50)
                p.paragraphSpacingBefore = extraTopGap
                p.paragraphSpacing = round(currentFontSize * 0.72)
                p.firstLineHeadIndent = 14
                p.headIndent = 14
                p.lineBreakMode = .byWordWrapping
                attributed.addAttribute(.paragraphStyle, value: p, range: range)

            case .listItem:
                let p = NSMutableParagraphStyle()
                p.lineSpacing = round(currentFontSize * 0.48)
                p.paragraphSpacingBefore = extraTopGap
                p.paragraphSpacing = round(currentFontSize * 0.48)
                p.firstLineHeadIndent = 2
                p.headIndent = 18
                p.lineBreakMode = .byWordWrapping
                attributed.addAttribute(.paragraphStyle, value: p, range: range)

            case .codeBlock:
                let monoSize = max(11, round(currentFontSize * 0.88))
                let mono = NSFont.monospacedSystemFont(ofSize: monoSize, weight: .regular)
                let p = NSMutableParagraphStyle()
                p.lineSpacing = round(monoSize * 0.35)
                p.paragraphSpacingBefore = extraTopGap
                p.paragraphSpacing = round(currentFontSize * 0.72)
                p.firstLineHeadIndent = 10
                p.headIndent = 10
                p.lineBreakMode = .byWordWrapping
                let bg = NSColor.labelColor.withAlphaComponent(isDark ? 0.10 : 0.05)
                attributed.addAttributes([.font: mono, .paragraphStyle: p, .backgroundColor: bg], range: range)

            case .paragraph:
                if extraTopGap > 0 {
                    let p = bodyPara.mutableCopy() as! NSMutableParagraphStyle
                    p.paragraphSpacingBefore = extraTopGap
                    attributed.addAttribute(.paragraphStyle, value: p, range: range)
                }
            }

            if case .codeBlock = block.kind {
                continue
            }
            for span in block.inlineSpans {
                applyInlineStyle(span.style, to: attributed, range: span.range, baseSize: blockFontSize, isDark: isDark)
            }
        }

        return attributed
    }

    private func renderFullWindowAttributedString(activeChapter: Int, activeIndex: Int?, finished: Bool) {
        let upcomingColor = Self.dynamicInk(lightAlpha: 0.84, darkAlpha: 0.84)
        let finishedColor = Self.dynamicInk(lightAlpha: 0.72, darkAlpha: 0.74)
        let readColor = Self.dynamicInk(lightAlpha: 0.42, darkAlpha: 0.44)
        let activeColor = Self.dynamicInk(lightAlpha: 0.96, darkAlpha: 1.0)
        let isDark = isDarkAppearance

        let combined = NSMutableAttributedString()
        for (i, ch) in windowModel.chapters.enumerated() {
            if i > 0 {
                combined.append(makeChapterSeparatorAttributedString())
            }
            let baseColor: NSColor
            if finished && ch.chapterIndex == activeChapter {
                baseColor = finishedColor
            } else if ch.chapterIndex < activeChapter {
                baseColor = readColor
            } else {
                baseColor = upcomingColor
            }
            let chAttr = buildBaseAttributedString(
                for: ch.document,
                baseColor: baseColor,
                addChapterTopGap: i > 0
            )
            if ch.chapterIndex == activeChapter, let active = activeIndex, !finished {
                for seg in ch.document.segments {
                    if seg.index < active {
                        chAttr.addAttribute(.foregroundColor, value: readColor, range: seg.displayRange)
                    } else if seg.index == active {
                        chAttr.addAttribute(.foregroundColor, value: activeColor, range: seg.displayRange)
                    } else {
                        break
                    }
                }
            }
            combined.append(chAttr)
        }

        let preserveSelection = (renderedDocGeneration == session.documentGeneration) ? textView.selectedRanges : []
        isMutatingScrollWindow = true
        textView.textStorage?.setAttributedString(combined)
        isMutatingScrollWindow = false

        if !preserveSelection.isEmpty,
           let maxLen = textView.textStorage?.length,
           preserveSelection.allSatisfy({ NSMaxRange($0.rangeValue) <= maxLen }) {
            textView.selectedRanges = preserveSelection
        } else {
            textView.setSelectedRange(NSRange(location: 0, length: 0))
        }

        textView.activeRange = activeIndex.flatMap { idx in
            finished ? nil : windowModel.combinedRange(chapterIndex: activeChapter, segmentIndex: idx)
        }

        renderedDocGeneration = session.documentGeneration
        renderedFontSize = currentFontSize
        renderedDarkAppearance = isDark
        lastRenderedActiveChapter = activeChapter
        lastRenderedActiveIndex = activeIndex
        lastRenderedFinished = finished
        textView.needsDisplay = true
    }

    private func renderTextAttributes(activeIndex: Int?, finished: Bool) {
        guard !windowModel.isEmpty else { return }
        let activeChapter = session.currentChapterIndex
        let isDark = isDarkAppearance
        let storage = textView.textStorage

        let sameRenderedBase = storage != nil
            && renderedDocGeneration == session.documentGeneration
            && abs(renderedFontSize - currentFontSize) < 0.01
            && renderedDarkAppearance == isDark
            && storage?.length == windowModel.totalUTF16Length
            && windowModel.contains(chapterIndex: activeChapter)

        if !sameRenderedBase {
            renderFullWindowAttributedString(activeChapter: activeChapter, activeIndex: activeIndex, finished: finished)
            return
        }

        guard let storage else { return }

        let upcomingColor = Self.dynamicInk(lightAlpha: 0.84, darkAlpha: 0.84)
        let finishedColor = Self.dynamicInk(lightAlpha: 0.72, darkAlpha: 0.74)
        let readColor = Self.dynamicInk(lightAlpha: 0.42, darkAlpha: 0.44)
        let activeColor = Self.dynamicInk(lightAlpha: 0.96, darkAlpha: 1.0)

        textView.activeRange = activeIndex.flatMap { idx in
            finished ? nil : windowModel.combinedRange(chapterIndex: activeChapter, segmentIndex: idx)
        }

        storage.beginEditing()
        if finished {
            if !lastRenderedFinished || lastRenderedActiveChapter != activeChapter {
                for ch in windowModel.chapters {
                    let chRange = NSRange(location: ch.baseUTF16Offset, length: ch.textUTF16Length)
                    let color: NSColor = ch.chapterIndex == activeChapter ? finishedColor : (ch.chapterIndex < activeChapter ? readColor : upcomingColor)
                    storage.addAttribute(.foregroundColor, value: color, range: chRange)
                }
            }
        } else if let active = activeIndex {
            if !lastRenderedFinished,
               let prevCh = lastRenderedActiveChapter,
               prevCh == activeChapter,
               let prevIdx = lastRenderedActiveIndex,
               let ch = windowModel.chapter(for: activeChapter) {
                // Fast O(1) incremental foreground color update within the active chapter.
                if prevIdx != active {
                    if active > prevIdx {
                        for i in prevIdx..<active where i >= 0 && i < ch.document.segments.count {
                            let r = ch.document.segments[i].displayRange
                            storage.addAttribute(.foregroundColor, value: readColor, range: NSRange(location: ch.baseUTF16Offset + r.location, length: r.length))
                        }
                    } else {
                        for i in (active + 1)...prevIdx where i >= 0 && i < ch.document.segments.count {
                            let r = ch.document.segments[i].displayRange
                            storage.addAttribute(.foregroundColor, value: upcomingColor, range: NSRange(location: ch.baseUTF16Offset + r.location, length: r.length))
                        }
                    }
                    if active >= 0 && active < ch.document.segments.count {
                        let r = ch.document.segments[active].displayRange
                        storage.addAttribute(.foregroundColor, value: activeColor, range: NSRange(location: ch.baseUTF16Offset + r.location, length: r.length))
                    }
                }
            } else {
                // Active chapter changed or resumed from finished: color each mounted chapter cleanly.
                for ch in windowModel.chapters {
                    let chRange = NSRange(location: ch.baseUTF16Offset, length: ch.textUTF16Length)
                    if ch.chapterIndex < activeChapter {
                        storage.addAttribute(.foregroundColor, value: readColor, range: chRange)
                    } else if ch.chapterIndex > activeChapter {
                        storage.addAttribute(.foregroundColor, value: upcomingColor, range: chRange)
                    } else {
                        storage.addAttribute(.foregroundColor, value: upcomingColor, range: chRange)
                        for seg in ch.document.segments {
                            let r = NSRange(location: ch.baseUTF16Offset + seg.displayRange.location, length: seg.displayRange.length)
                            if seg.index < active {
                                storage.addAttribute(.foregroundColor, value: readColor, range: r)
                            } else if seg.index == active {
                                storage.addAttribute(.foregroundColor, value: activeColor, range: r)
                            } else {
                                break
                            }
                        }
                    }
                }
            }
        }
        storage.endEditing()

        lastRenderedActiveChapter = activeChapter
        lastRenderedActiveIndex = activeIndex
        lastRenderedFinished = finished
        textView.needsDisplay = true
    }

    private func scrollImmediatelyTo(chapterIndex: Int, segmentIndex: Int) {
        guard let segRange = windowModel.combinedRange(chapterIndex: chapterIndex, segmentIndex: segmentIndex),
              let layoutManager = textView.layoutManager,
              let textContainer = textView.textContainer else {
            return
        }
        isMutatingScrollWindow = true
        defer { isMutatingScrollWindow = false }

        layoutManager.ensureLayout(forCharacterRange: NSRange(location: 0, length: NSMaxRange(segRange)))
        let glyphRange = layoutManager.glyphRange(forCharacterRange: segRange, actualCharacterRange: nil)
        var rect = layoutManager.boundingRect(forGlyphRange: glyphRange, in: textContainer)
        rect.origin.y += textView.textContainerInset.height

        let visibleHeight = scrollView.contentView.bounds.height
        let contentHeight = max(textView.bounds.height, visibleHeight)
        let maxY = max(0, contentHeight - visibleHeight)
        let topPad: CGFloat = segmentIndex == 0 ? 18 : visibleHeight * 0.30
        let targetY = max(0, min(maxY, rect.origin.y - topPad))

        scrollView.contentView.scroll(to: NSPoint(x: 0, y: targetY))
        scrollView.reflectScrolledClipView(scrollView.contentView)
    }

    private func scrollToSegmentIfAppropriate(chapterIndex: Int, segmentIndex: Int) {
        guard let segRange = windowModel.combinedRange(chapterIndex: chapterIndex, segmentIndex: segmentIndex) else { return }
        guard textView.selectedRange().length == 0 else { return }
        guard Date().timeIntervalSince(lastManualScrollTime) > 3.0 else { return }
        guard let layoutManager = textView.layoutManager,
              let textContainer = textView.textContainer else { return }

        layoutManager.ensureLayout(forCharacterRange: segRange)
        let glyphRange = layoutManager.glyphRange(forCharacterRange: segRange, actualCharacterRange: nil)
        var rect = layoutManager.boundingRect(forGlyphRange: glyphRange, in: textContainer)
        rect.origin.y += textView.textContainerInset.height

        let visibleHeight = scrollView.contentView.bounds.height
        let contentHeight = max(textView.bounds.height, visibleHeight)
        let maxY = max(0, contentHeight - visibleHeight)
        let targetY = max(0, min(maxY, rect.origin.y - visibleHeight * 0.32))

        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.28
            ctx.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            scrollView.contentView.animator().setBoundsOrigin(NSPoint(x: 0, y: targetY))
        }
        scrollView.reflectScrolledClipView(scrollView.contentView)
    }

    private func updateProgress(current: Int, total: Int) {
        let ratio: CGFloat = total > 0 ? CGFloat(min(current, total)) / CGFloat(total) : 0
        let width = panel.contentView?.bounds.width ?? 430
        progressWidthConstraint?.constant = width * ratio
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.22
            progressTrack.layoutSubtreeIfNeeded()
        }
    }

    private func startBufferingPulse() {
        pulseTimer?.invalidate()
        pulseDimmed = false
        pulseTimer = Timer.scheduledTimer(withTimeInterval: 0.45, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.pulseDimmed.toggle()
                let alpha: CGFloat = self.pulseDimmed ? 0.35 : 1.0
                NSAnimationContext.runAnimationGroup { ctx in
                    ctx.duration = 0.4
                    self.statusDot.animator().alphaValue = alpha
                }
            }
        }
    }

    private func stopBufferingPulse() {
        pulseTimer?.invalidate()
        pulseTimer = nil
        statusDot.alphaValue = 1.0
    }

    // MARK: - Controls Sync & Actions

    private func syncControlsFromConfig() {
        var matchedSpeedIdx = availableSpeeds.firstIndex(of: 1.0) ?? 0
        var minDiff = Double.greatestFiniteMagnitude
        for (i, s) in availableSpeeds.enumerated() {
            let d = abs(s - engine.config.speed)
            if d < minDiff {
                minDiff = d
                matchedSpeedIdx = i
            }
        }
        speedPopup.selectItem(at: matchedSpeedIdx)

        rebuildVoiceMenu()
        applyPinState()
    }

    private func applyPinState() {
        let strings = l10n
        panel.level = isAlwaysOnTop ? .floating : .normal
        pinButton.toolTip = isAlwaysOnTop ? strings.pinnedTooltip : strings.unpinnedTooltip
        pinButton.setSymbol(isAlwaysOnTop ? "pin.fill" : "pin", pointSize: 12, weight: .medium)
        pinButton.activeTint = isAlwaysOnTop ? .controlAccentColor : nil
    }

    private func formatSpeed(_ s: Double) -> String {
        if abs(s * 10 - round(s * 10)) < 0.001 {
            return String(format: "%.1f×", s)
        }
        return String(format: "%.2f×", s)
    }

    @objc private func handleUserScroll() {
        lastManualScrollTime = Date()
    }

    @objc private func handleSelectionDidChange() {
        updateMetaLabel()
    }

    @objc private func onToggleLibraryView() {
        if viewMode == .library {
            guard session.hasActiveDocument else { return }
            viewMode = .reader
            updateViewModeUI()
        } else {
            showLibrary(present: false)
        }
    }

    @objc private func onToggleBookmark() {
        session.toggleBookmark()
    }

    @objc private func onPreviousChapter() {
        session.previousChapter(autoPlay: true)
    }

    @objc private func onNextChapter() {
        session.nextChapter(autoPlay: true)
    }

    @objc private func onShowTOC() {
        let entries = session.toc
        guard !entries.isEmpty else { return }
        activeTOCPopover?.performClose(nil)
        activeTOCPopover = TOCPopoverController.show(
            entries: entries,
            activeChapterIndex: session.currentChapterIndex,
            searchPlaceholder: l10n.tocSearchPlaceholder,
            relativeTo: chapterTitleButton
        ) { [weak self] entry in
            self?.session.jumpToTOCEntry(entry, autoPlay: true)
        }
    }

    @objc private func onPlayPause() {
        engine.togglePlayPause()
    }

    @objc private func onPrevious() {
        lastManualScrollTime = .distantPast
        session.previousSentence(autoPlay: true)
    }

    @objc private func onNext() {
        lastManualScrollTime = .distantPast
        session.nextSentence(autoPlay: true)
    }

    @objc private func onTogglePin() {
        isAlwaysOnTop.toggle()
        applyPinState()
        engine.updateAlwaysOnTop(isAlwaysOnTop)
    }

    @objc private func onOpenMoreMenu() {
        let strings = l10n
        let menu = NSMenu()

        // Text Size submenu
        let fontItem = NSMenuItem(title: strings.menuFontSize, action: nil, keyEquivalent: "")
        let fontMenu = NSMenu()
        fontMenu.autoenablesItems = false

        let largerItem = NSMenuItem(
            title: strings.menuFontLarger,
            action: #selector(onIncreaseFontSize),
            keyEquivalent: "+"
        )
        largerItem.keyEquivalentModifierMask = .command
        largerItem.target = self
        largerItem.isEnabled = Double(currentFontSize) < (availableFontSizes.last ?? 28) - 0.1
        fontMenu.addItem(largerItem)

        let smallerItem = NSMenuItem(
            title: strings.menuFontSmaller,
            action: #selector(onDecreaseFontSize),
            keyEquivalent: "-"
        )
        smallerItem.keyEquivalentModifierMask = .command
        smallerItem.target = self
        smallerItem.isEnabled = Double(currentFontSize) > (availableFontSizes.first ?? 12) + 0.1
        fontMenu.addItem(smallerItem)

        fontMenu.addItem(.separator())

        var displaySizes = availableFontSizes.map { Int(round($0)) }
        let activePt = Int(round(currentFontSize))
        if !displaySizes.contains(activePt) {
            displaySizes.append(activePt)
            displaySizes.sort()
        }
        for pt in displaySizes {
            let item = NSMenuItem(
                title: strings.menuFontSizeLabel(pt),
                action: #selector(onSelectFontSize(_:)),
                keyEquivalent: pt == 16 ? "0" : ""
            )
            if pt == 16 {
                item.keyEquivalentModifierMask = .command
            }
            item.target = self
            item.representedObject = CGFloat(pt)
            item.state = abs(currentFontSize - CGFloat(pt)) < 0.5 ? .on : .off
            fontMenu.addItem(item)
        }
        fontItem.submenu = fontMenu
        menu.addItem(fontItem)

        // Language submenu (autonyms so users can always recognize their own language)
        let langItem = NSMenuItem(title: strings.menuLanguage, action: nil, keyEquivalent: "")
        let langMenu = NSMenu()
        let currentPref = engine.config.language.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let isAuto = currentPref.isEmpty || currentPref == "auto"

        let autoItem = NSMenuItem(
            title: strings.menuLanguageAuto,
            action: #selector(onSelectLanguage(_:)),
            keyEquivalent: ""
        )
        autoItem.target = self
        autoItem.representedObject = "auto"
        autoItem.state = isAuto ? .on : .off
        langMenu.addItem(autoItem)
        langMenu.addItem(.separator())

        for lang in AppLanguage.allCases {
            let item = NSMenuItem(
                title: lang.nativeName,
                action: #selector(onSelectLanguage(_:)),
                keyEquivalent: ""
            )
            item.target = self
            item.representedObject = lang.rawValue
            item.state = (!isAuto && engine.config.resolvedLanguage == lang) ? .on : .off
            langMenu.addItem(item)
        }
        langItem.submenu = langMenu
        menu.addItem(langItem)

        menu.addItem(.separator())

        // Open Config File
        let configItem = NSMenuItem(
            title: strings.menuOpenConfig,
            action: #selector(onOpenConfigFile),
            keyEquivalent: ","
        )
        configItem.keyEquivalentModifierMask = .command
        configItem.target = self
        menu.addItem(configItem)

        let location = NSPoint(x: 0, y: moreButton.bounds.height + 4)
        menu.popUp(positioning: nil, at: location, in: moreButton)
    }

    @objc private func onSelectFontSize(_ sender: NSMenuItem) {
        guard let size = sender.representedObject as? CGFloat else { return }
        setFontSize(size)
    }

    @objc private func onSelectLanguage(_ sender: NSMenuItem) {
        guard let pref = sender.representedObject as? String else { return }
        engine.updateLanguage(pref)
        refreshFromConfig()
    }

    @objc private func onOpenConfigFile() {
        let url = AppConfig.ensureConfigFileExists()
        NSWorkspace.shared.open(url)
    }

    @objc private func onIncreaseFontSize() {
        stepFontSize(delta: 1)
    }

    @objc private func onDecreaseFontSize() {
        stepFontSize(delta: -1)
    }

    private func stepFontSize(delta: Int) {
        let cur = Double(currentFontSize)
        if delta > 0 {
            if let next = availableFontSizes.first(where: { $0 > cur + 0.1 }) {
                setFontSize(CGFloat(next))
            }
        } else if delta < 0 {
            if let prev = availableFontSizes.last(where: { $0 < cur - 0.1 }) {
                setFontSize(CGFloat(prev))
            }
        }
    }

    private func setFontSize(_ newSize: CGFloat) {
        currentFontSize = CGFloat(AppConfig.clampFontSize(Double(newSize)))
        engine.updateFontSize(Double(currentFontSize))
        renderTextAttributes(activeIndex: engine.state.activeIndex, finished: engine.state == .finished)
        if let active = engine.state.activeIndex {
            scrollToSegmentIfAppropriate(chapterIndex: session.currentChapterIndex, segmentIndex: active)
        }
    }

    @objc private func onRetry() {
        engine.retryCurrent()
    }

    @objc private func onClose() {
        onCloseRequested?()
    }

    @objc private func onSpeedChanged() {
        guard let speed = speedPopup.selectedItem?.representedObject as? Double else { return }
        engine.setSpeed(speed)
    }

    @objc private func onVoiceChanged() {
        guard let voiceID = voicePopup.selectedItem?.representedObject as? String else { return }
        engine.setVoice(voiceID)
    }

    private func stepSpeed(delta: Int) {
        let cur = speedPopup.indexOfSelectedItem
        let next = max(0, min(availableSpeeds.count - 1, cur + delta))
        if next != cur {
            speedPopup.selectItem(at: next)
            onSpeedChanged()
        }
    }

    // MARK: - Keyboard Shortcuts

    private func copySelectionOrCurrentSentence() {
        if textView.selectedRange().length > 0 {
            textView.copy(nil)
            return
        }
        guard let doc = currentDoc else { return }
        let fallbackText: String
        if let active = engine.state.activeIndex, active >= 0, active < doc.segments.count {
            fallbackText = doc.segments[active].text.trimmingCharacters(in: .whitespacesAndNewlines)
        } else {
            fallbackText = doc.displayText.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard !fallbackText.isEmpty else { return }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(fallbackText, forType: .string)
    }

    private func handleKeyDown(_ event: NSEvent) -> Bool {
        let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)

        if mods.contains(.command) {
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "c":
                guard viewMode == .reader else { return false }
                copySelectionOrCurrentSentence()
                return true
            case "a":
                guard viewMode == .reader else { return false }
                textView.selectAll(nil)
                return true
            case "w", "q":
                onClose()
                return true
            case "=", "+":
                stepFontSize(delta: 1)
                return true
            case "-":
                stepFontSize(delta: -1)
                return true
            case "0":
                setFontSize(16)
                return true
            case ",":
                let url = AppConfig.ensureConfigFileExists()
                NSWorkspace.shared.open(url)
                return true
            default:
                return false
            }
        }

        switch event.keyCode {
        case 49: // Space
            guard session.hasActiveDocument else { return false }
            guard !event.isARepeat else { return true }
            onPlayPause()
            return true
        case 53: // Esc
            if viewMode == .library {
                if libraryView.isSearchActiveAndNonEmpty {
                    libraryView.clearSearchAndDefocus()
                    return true
                }
                if session.hasActiveDocument {
                    viewMode = .reader
                    updateViewModeUI()
                    return true
                }
            }
            onClose()
            return true
        case 123: // Left arrow
            guard viewMode == .reader, session.hasActiveDocument else { return false }
            onPrevious()
            return true
        case 124: // Right arrow
            guard viewMode == .reader, session.hasActiveDocument else { return false }
            onNext()
            return true
        case 126: // Up arrow
            guard viewMode == .reader, session.hasActiveDocument else { return false }
            lastManualScrollTime = .distantPast
            session.previousParagraph(autoPlay: true)
            return true
        case 125: // Down arrow
            guard viewMode == .reader, session.hasActiveDocument else { return false }
            lastManualScrollTime = .distantPast
            session.nextParagraph(autoPlay: true)
            return true
        case 33: // [
            guard session.hasActiveDocument else { return false }
            stepSpeed(delta: -1)
            return true
        case 30: // ]
            guard session.hasActiveDocument else { return false }
            stepSpeed(delta: 1)
            return true
        default:
            return false
        }
    }

    // MARK: - Window Frame Persistence & Delegate

    private func restoreOrPositionFrame() {
        if let saved = UserDefaults.standard.string(forKey: Self.frameDefaultsKey) {
            let rect = NSRectFromString(saved)
            if rect.width >= 340, rect.height >= 260,
               NSScreen.screens.contains(where: { $0.visibleFrame.intersects(rect) }) {
                panel.setFrame(rect, display: false)
                return
            }
        }
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) }) ?? NSScreen.main
        if let vf = screen?.visibleFrame {
            let w: CGFloat = 430
            let h: CGFloat = min(560, vf.height - 80)
            let x = vf.maxX - w - 24
            let y = vf.midY - h / 2
            panel.setFrame(NSRect(x: x, y: y, width: w, height: h), display: false)
        }
    }

    private func saveFrame() {
        UserDefaults.standard.set(NSStringFromRect(panel.frame), forKey: Self.frameDefaultsKey)
    }

    func windowDidResize(_ notification: Notification) {
        saveFrame()
        let total = currentDoc?.segments.count ?? 0
        let cur: Int
        switch engine.state {
        case .finished: cur = total
        default: cur = (engine.state.activeIndex ?? -1) + 1
        }
        updateProgress(current: max(0, cur), total: total)
    }

    func windowDidMove(_ notification: Notification) {
        saveFrame()
    }

    func windowDidBecomeKey(_ notification: Notification) {
        textView.needsDisplay = true
    }

    func windowDidResignKey(_ notification: Notification) {
        textView.needsDisplay = true
    }

    func windowWillClose(_ notification: Notification) {
        onCloseRequested?()
    }
}
