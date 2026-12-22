import AppKit
import Foundation

// MARK: - Appearance-Aware Visual Effect View

@MainActor
private final class AppearanceAwareEffectView: NSVisualEffectView {
    var onAppearanceChange: (() -> Void)?

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        onAppearanceChange?()
    }
}

// MARK: - Subtle Hover Icon Button

@MainActor
private final class HoverIconButton: NSButton {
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

    override func mouseEntered(with event: NSEvent) {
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
        effectiveAppearance.performAsCurrentDrawingAppearance {
            contentTintColor = activeTint ?? (isHovered ? .labelColor : defaultTint)
            layer?.backgroundColor = isHovered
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
    var onClickSegment: ((Int) -> Void)?
    var onKeyAction: ((NSEvent) -> Bool)?
    private var segments: [TextSegment] = []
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
                let hoverRange = segments[hoverIdx].displayRange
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
        // Each visual line gets its own optically centered rounded pill bounded to the font's true
        // typographic height (excluding inter-line spacing).
        let typographicHeight = layoutManager.defaultLineHeight(for: activeFont)
        let topPad: CGFloat = 1.5
        let bottomPad: CGFloat = 1.0
        let nsText = textStorage?.string as NSString?

        color.setFill()
        layoutManager.enumerateLineFragments(forGlyphRange: glyphs) { _, usedRect, _, lineGlyphRange, _ in
            var segLineGlyphs = NSIntersectionRange(lineGlyphRange, glyphs)
            guard segLineGlyphs.length > 0 else { return }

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
                segLineGlyphs = layoutManager.glyphRange(forCharacterRange: lineChars, actualCharacterRange: nil)
                guard segLineGlyphs.length > 0 else { return }
            }

            let lineBox = layoutManager.boundingRect(forGlyphRange: segLineGlyphs, in: textContainer)
            guard lineBox.width > 0.5 else { return }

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

    private func exactSegmentIndex(at viewPoint: NSPoint) -> Int? {
        guard !segments.isEmpty, let layoutManager, let textContainer else { return nil }
        let origin = textContainerOrigin
        let containerPoint = NSPoint(x: viewPoint.x - origin.x, y: viewPoint.y - origin.y)
        guard containerPoint.y >= 0 else { return nil }

        let typographicHeight = layoutManager.defaultLineHeight(for: activeFont)
        var fraction: CGFloat = 0
        let glyphIdx = layoutManager.glyphIndex(
            for: containerPoint,
            in: textContainer,
            fractionOfDistanceThroughGlyph: &fraction
        )
        guard glyphIdx < layoutManager.numberOfGlyphs else { return nil }

        let lineRect = layoutManager.lineFragmentUsedRect(forGlyphAt: glyphIdx, effectiveRange: nil)
        let hitBand = NSRect(
            x: lineRect.minX - 6,
            y: lineRect.minY - 3,
            width: lineRect.width + 12,
            height: min(lineRect.height, typographicHeight) + 6
        )
        guard hitBand.contains(containerPoint) else { return nil }

        let charIdx = layoutManager.characterIndexForGlyph(at: glyphIdx)
        return segments.first(where: { NSLocationInRange(charIdx, $0.displayRange) })?.index
    }

    func setSegments(_ segments: [TextSegment]) {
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
        if let seg = segments.first(where: { NSLocationInRange(charIdx, $0.displayRange) }) {
            onClickSegment?(seg.index)
            return
        }
        var bestIdx: Int?
        var bestDist = Int.max
        for seg in segments {
            let dist: Int
            if charIdx < seg.displayRange.location {
                dist = seg.displayRange.location - charIdx
            } else if charIdx >= NSMaxRange(seg.displayRange) {
                dist = charIdx - NSMaxRange(seg.displayRange)
            } else {
                dist = 0
            }
            if dist < bestDist {
                bestDist = dist
                bestIdx = seg.index
            }
        }
        if let idx = bestIdx {
            onClickSegment?(idx)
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
        if event.type == .keyDown, let handler = onKeyAction, handler(event) {
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}

// MARK: - Main Reader Window Controller

@MainActor
final class ReaderWindowController: NSObject, NSWindowDelegate {
    private static let frameDefaultsKey = "ReadPopPanelFrame"

    let engine: TTSEngine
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
    private let statusDot = NSView()
    private let titleLabel = NSTextField(labelWithString: "ReadPop")
    private let metaLabel = NSTextField(labelWithString: "")
    private let retryButton = NSButton(title: "", target: nil, action: nil)
    private let pinButton: HoverIconButton
    private let moreButton: HoverIconButton
    private let closeButton: HoverIconButton

    // Center reading canvas
    private let scrollView = NSScrollView()
    private let textView = ReaderTextView()

    // Bottom dock
    private let dock = NSView()
    private let progressTrack = NSView()
    private let progressFill = NSView()
    private var progressWidthConstraint: NSLayoutConstraint?
    private let speedPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let prevButton: HoverIconButton
    private let playPauseButton = PlayPauseButton(frame: .zero)
    private let nextButton: HoverIconButton
    private let voicePopup = NSPopUpButton(frame: .zero, pullsDown: false)

    // State
    private var currentDoc: SegmentedDocument?
    private var lastHighlightedIndex: Int?
    private var lastManualScrollTime: Date = .distantPast
    private var currentFontSize: CGFloat
    private var isAlwaysOnTop: Bool
    private var pulseTimer: Timer?
    private var pulseDimmed = false

    init(engine: TTSEngine) {
        self.engine = engine
        self.currentFontSize = CGFloat(engine.config.fontSize)
        self.isAlwaysOnTop = engine.config.alwaysOnTop

        let initialL10n = L10n(language: engine.config.resolvedLanguage)

        self.panel = ReaderPanel(
            contentRect: NSRect(x: 0, y: 0, width: 430, height: 520),
            styleMask: [.titled, .closable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        self.effectView = AppearanceAwareEffectView()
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

        super.init()

        configurePanel()
        buildLayout()
        wireActions()
        restoreOrPositionFrame()
        applyLocalization()
        syncControlsFromConfig()
        refreshAppearanceColors()
    }

    // MARK: - Public API

    func showAndPresent(document: SegmentedDocument) {
        currentDoc = document
        lastHighlightedIndex = nil
        lastManualScrollTime = .distantPast
        textView.setSegments(document.segments)

        // Start synthesis before layout and presentation so background synthesis overlaps UI work,
        // avoiding a redundant double full-document render when state transitions to .buffering(0).
        engine.load(document: document)
        if textView.textStorage?.string != document.displayText {
            handleStateChange(engine.state)
        }

        scrollView.contentView.scroll(to: .zero)
        scrollView.reflectScrolledClipView(scrollView.contentView)
        presentPanel()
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

        statusDot.translatesAutoresizingMaskIntoConstraints = false
        statusDot.wantsLayer = true
        statusDot.layer?.cornerRadius = 3.5

        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.font = NSFont.systemFont(ofSize: 13, weight: .semibold)
        titleLabel.textColor = .labelColor

        metaLabel.translatesAutoresizingMaskIntoConstraints = false
        metaLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        metaLabel.textColor = .secondaryLabelColor
        metaLabel.lineBreakMode = .byTruncatingTail
        metaLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        retryButton.translatesAutoresizingMaskIntoConstraints = false
        retryButton.bezelStyle = .inline
        retryButton.font = NSFont.systemFont(ofSize: 11, weight: .medium)
        retryButton.isHidden = true

        for btn in [pinButton, moreButton, closeButton] {
            btn.translatesAutoresizingMaskIntoConstraints = false
        }

        topBar.addSubview(statusDot)
        topBar.addSubview(titleLabel)
        topBar.addSubview(metaLabel)
        topBar.addSubview(retryButton)
        topBar.addSubview(pinButton)
        topBar.addSubview(moreButton)
        topBar.addSubview(closeButton)

        topDivider.translatesAutoresizingMaskIntoConstraints = false
        topDivider.wantsLayer = true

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
        effectView.addSubview(scrollView)
        effectView.addSubview(progressTrack)
        effectView.addSubview(dock)

        let pw = progressFill.widthAnchor.constraint(equalToConstant: 0)
        progressWidthConstraint = pw

        NSLayoutConstraint.activate([
            // Surface overlay
            surfaceOverlay.topAnchor.constraint(equalTo: effectView.topAnchor),
            surfaceOverlay.leadingAnchor.constraint(equalTo: effectView.leadingAnchor),
            surfaceOverlay.trailingAnchor.constraint(equalTo: effectView.trailingAnchor),
            surfaceOverlay.bottomAnchor.constraint(equalTo: effectView.bottomAnchor),

            // Top bar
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

            metaLabel.leadingAnchor.constraint(equalTo: titleLabel.trailingAnchor, constant: 8),
            metaLabel.centerYAnchor.constraint(equalTo: topBar.centerYAnchor),
            metaLabel.trailingAnchor.constraint(lessThanOrEqualTo: retryButton.leadingAnchor, constant: -6),

            retryButton.trailingAnchor.constraint(equalTo: pinButton.leadingAnchor, constant: -6),
            retryButton.centerYAnchor.constraint(equalTo: topBar.centerYAnchor),

            closeButton.trailingAnchor.constraint(equalTo: topBar.trailingAnchor, constant: -12),
            closeButton.centerYAnchor.constraint(equalTo: topBar.centerYAnchor),
            closeButton.widthAnchor.constraint(equalToConstant: 26),
            closeButton.heightAnchor.constraint(equalToConstant: 26),

            moreButton.trailingAnchor.constraint(equalTo: closeButton.leadingAnchor, constant: -4),
            moreButton.centerYAnchor.constraint(equalTo: topBar.centerYAnchor),
            moreButton.widthAnchor.constraint(equalToConstant: 26),
            moreButton.heightAnchor.constraint(equalToConstant: 26),

            pinButton.trailingAnchor.constraint(equalTo: moreButton.leadingAnchor, constant: -4),
            pinButton.centerYAnchor.constraint(equalTo: topBar.centerYAnchor),
            pinButton.widthAnchor.constraint(equalToConstant: 26),
            pinButton.heightAnchor.constraint(equalToConstant: 26),

            // Top divider
            topDivider.topAnchor.constraint(equalTo: topBar.bottomAnchor),
            topDivider.leadingAnchor.constraint(equalTo: effectView.leadingAnchor),
            topDivider.trailingAnchor.constraint(equalTo: effectView.trailingAnchor),
            topDivider.heightAnchor.constraint(equalToConstant: 1),

            // Scroll view
            scrollView.topAnchor.constraint(equalTo: topDivider.bottomAnchor),
            scrollView.leadingAnchor.constraint(equalTo: effectView.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: effectView.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: progressTrack.topAnchor),

            // Progress track
            progressTrack.leadingAnchor.constraint(equalTo: effectView.leadingAnchor),
            progressTrack.trailingAnchor.constraint(equalTo: effectView.trailingAnchor),
            progressTrack.bottomAnchor.constraint(equalTo: dock.topAnchor),
            progressTrack.heightAnchor.constraint(equalToConstant: 2),

            progressFill.leadingAnchor.constraint(equalTo: progressTrack.leadingAnchor),
            progressFill.topAnchor.constraint(equalTo: progressTrack.topAnchor),
            progressFill.bottomAnchor.constraint(equalTo: progressTrack.bottomAnchor),
            pw,

            // Bottom dock
            dock.leadingAnchor.constraint(equalTo: effectView.leadingAnchor),
            dock.trailingAnchor.constraint(equalTo: effectView.trailingAnchor),
            dock.bottomAnchor.constraint(equalTo: effectView.bottomAnchor),
            dock.heightAnchor.constraint(equalToConstant: 58),

            // Left: speed (compact, naturally hugs label + chevron)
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

            // Right: voice (balanced 16pt inset matching left side)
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
        speedPopup.toolTip = strings.speedTooltip
        voicePopup.toolTip = strings.voiceTooltip
        playPauseButton.applyLocalization(strings)
        applyPinState()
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
        engine.onStateChange = { [weak self] state in
            self?.handleStateChange(state)
        }

        textView.onClickSegment = { [weak self] index in
            self?.lastManualScrollTime = .distantPast
            self?.engine.jumpTo(index: index, autoPlay: true)
        }
        textView.onKeyAction = { [weak self] event in
            self?.handleKeyDown(event) ?? false
        }

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleUserScroll),
            name: NSScrollView.willStartLiveScrollNotification,
            object: scrollView
        )

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleSelectionDidChange),
            name: NSTextView.didChangeSelectionNotification,
            object: textView
        )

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
            progressTrack.layer?.backgroundColor = isDark
                ? NSColor.white.withAlphaComponent(0.10).cgColor
                : NSColor.black.withAlphaComponent(0.08).cgColor
            progressFill.layer?.backgroundColor = NSColor.controlAccentColor.cgColor
            statusDot.layer?.backgroundColor = dotColor.cgColor
        }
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

        updateMetaLabel()
    }

    private func updateMetaLabel() {
        let strings = l10n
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
        if lastHighlightedIndex != activeIndex {
            lastHighlightedIndex = activeIndex
            scrollToSegmentIfAppropriate(activeIndex)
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

    private func renderTextAttributes(activeIndex: Int?, finished: Bool) {
        guard let doc = currentDoc else { return }

        let font = NSFont(name: "PingFangSC-Regular", size: currentFontSize)
            ?? NSFont.systemFont(ofSize: currentFontSize, weight: .regular)
        textView.activeFont = font

        let paraStyle = NSMutableParagraphStyle()
        paraStyle.lineSpacing = round(currentFontSize * 0.52)
        paraStyle.paragraphSpacing = round(currentFontSize * 0.72)
        paraStyle.lineBreakMode = .byWordWrapping

        let upcomingColor = Self.dynamicInk(lightAlpha: 0.84, darkAlpha: 0.84)
        let finishedColor = Self.dynamicInk(lightAlpha: 0.72, darkAlpha: 0.74)
        let readColor = Self.dynamicInk(lightAlpha: 0.42, darkAlpha: 0.44)
        let activeColor = Self.dynamicInk(lightAlpha: 0.96, darkAlpha: 1.0)

        let baseColor: NSColor = finished ? finishedColor : upcomingColor
        textView.activeRange = activeIndex.flatMap { index in
            finished ? nil : doc.segments[index].displayRange
        }

        let fullRange = NSRange(location: 0, length: (doc.displayText as NSString).length)
        if let storage = textView.textStorage, storage.string == doc.displayText {
            // Update attributes in-place so active text selection survives sentence transitions.
            storage.beginEditing()
            storage.setAttributes([
                .font: font,
                .paragraphStyle: paraStyle,
                .foregroundColor: baseColor,
            ], range: fullRange)
            if let active = activeIndex, !finished {
                for seg in doc.segments {
                    if seg.index < active {
                        storage.addAttribute(.foregroundColor, value: readColor, range: seg.displayRange)
                    } else if seg.index == active {
                        storage.addAttribute(.foregroundColor, value: activeColor, range: seg.displayRange)
                    }
                }
            }
            storage.endEditing()
            textView.needsDisplay = true
        } else {
            let attributed = NSMutableAttributedString(
                string: doc.displayText,
                attributes: [
                    .font: font,
                    .paragraphStyle: paraStyle,
                    .foregroundColor: baseColor,
                ]
            )

            if let active = activeIndex, !finished {
                for seg in doc.segments {
                    if seg.index < active {
                        attributed.addAttribute(.foregroundColor, value: readColor, range: seg.displayRange)
                    } else if seg.index == active {
                        attributed.addAttribute(.foregroundColor, value: activeColor, range: seg.displayRange)
                    }
                }
            }

            textView.setSelectedRange(NSRange(location: 0, length: 0))
            textView.textStorage?.setAttributedString(attributed)
        }
    }

    private func scrollToSegmentIfAppropriate(_ index: Int) {
        guard let doc = currentDoc, index >= 0, index < doc.segments.count else { return }
        guard textView.selectedRange().length == 0 else { return }
        guard Date().timeIntervalSince(lastManualScrollTime) > 3.0 else { return }
        guard let layoutManager = textView.layoutManager,
              let textContainer = textView.textContainer else { return }

        layoutManager.ensureLayout(for: textContainer)
        let segRange = doc.segments[index].displayRange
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

    @objc private func onPlayPause() {
        engine.togglePlayPause()
    }

    @objc private func onPrevious() {
        lastManualScrollTime = .distantPast
        engine.previousSentence()
    }

    @objc private func onNext() {
        lastManualScrollTime = .distantPast
        engine.nextSentence()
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
            scrollToSegmentIfAppropriate(active)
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
                copySelectionOrCurrentSentence()
                return true
            case "a":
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
            onPlayPause()
            return true
        case 53: // Esc
            onClose()
            return true
        case 123: // Left arrow
            onPrevious()
            return true
        case 124: // Right arrow
            onNext()
            return true
        case 126: // Up arrow
            lastManualScrollTime = .distantPast
            engine.previousParagraph()
            return true
        case 125: // Down arrow
            lastManualScrollTime = .distantPast
            engine.nextParagraph()
            return true
        case 33: // [
            stepSpeed(delta: -1)
            return true
        case 30: // ]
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
