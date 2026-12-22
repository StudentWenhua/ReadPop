import AppKit
import Foundation

@MainActor
final class TOCPopoverController: NSViewController, NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate {
    private let allEntries: [TOCEntry]
    private var filteredEntries: [TOCEntry]
    private let activeChapterIndex: Int
    private let activeAnchor: String?
    private let resolvedActiveEntry: TOCEntry?
    private let hasHierarchy: Bool
    private let searchPlaceholder: String
    private let onSelect: (TOCEntry) -> Void

    private let searchField = NSSearchField()
    private let searchDivider = NSView()
    private let scrollView = NSScrollView()
    private let tableView = TOCHoverTableView()
    private weak var hostPopover: NSPopover?

    private var showsSearchBar: Bool {
        allEntries.count > 15
    }

    init(
        entries: [TOCEntry],
        activeChapterIndex: Int,
        activeAnchor: String? = nil,
        searchPlaceholder: String,
        onSelect: @escaping (TOCEntry) -> Void
    ) {
        self.allEntries = entries
        self.filteredEntries = entries
        self.activeChapterIndex = activeChapterIndex
        self.activeAnchor = activeAnchor
        // Exact match first; if current spine page isn't in TOC (e.g. unindexed front-matter),
        // highlight the nearest preceding TOC entry so the user always knows where they are.
        if let anchor = activeAnchor,
           let exactAnchor = entries.first(where: { $0.chapterIndex == activeChapterIndex && $0.anchor == anchor }) {
            self.resolvedActiveEntry = exactAnchor
        } else if let exactChapter = entries.first(where: { $0.chapterIndex == activeChapterIndex && $0.anchor == nil }) {
            self.resolvedActiveEntry = exactChapter
        } else if let sameChapter = entries.first(where: { $0.chapterIndex == activeChapterIndex }) {
            self.resolvedActiveEntry = sameChapter
        } else {
            self.resolvedActiveEntry = entries.last(where: { $0.chapterIndex <= activeChapterIndex })
        }
        self.hasHierarchy = entries.contains(where: { $0.level > 0 })
        self.searchPlaceholder = searchPlaceholder
        self.onSelect = onSelect
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    static func show(
        entries: [TOCEntry],
        activeChapterIndex: Int,
        activeAnchor: String? = nil,
        searchPlaceholder: String,
        relativeTo positioningView: NSView,
        onSelect: @escaping (TOCEntry) -> Void
    ) -> NSPopover {
        let popover = NSPopover()
        popover.behavior = .transient
        popover.animates = true

        let controller = TOCPopoverController(
            entries: entries,
            activeChapterIndex: activeChapterIndex,
            activeAnchor: activeAnchor,
            searchPlaceholder: searchPlaceholder,
            onSelect: onSelect
        )
        controller.hostPopover = popover
        popover.contentViewController = controller

        let rowHeight: CGFloat = 32
        let searchOverhead: CGFloat = entries.count > 15 ? 42 : 0
        let desiredHeight = min(420, max(108, CGFloat(entries.count) * rowHeight + 16 + searchOverhead))
        popover.contentSize = NSSize(width: 310, height: desiredHeight)
        popover.show(relativeTo: positioningView.bounds, of: positioningView, preferredEdge: .maxY)
        return popover
    }

    override func loadView() {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 310, height: 320))
        root.wantsLayer = true

        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.scrollerStyle = .overlay
        scrollView.borderType = .noBorder

        let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("toc"))
        col.resizingMask = .autoresizingMask
        tableView.addTableColumn(col)
        tableView.headerView = nil
        tableView.style = .plain
        tableView.backgroundColor = .clear
        tableView.intercellSpacing = NSSize(width: 0, height: 0)
        tableView.rowHeight = 32
        tableView.selectionHighlightStyle = .none
        tableView.dataSource = self
        tableView.delegate = self
        tableView.target = self
        tableView.action = #selector(onRowClicked)
        tableView.onHoveredRowChanged = { [weak self] oldRow, newRow in
            self?.updateHoverState(oldRow: oldRow, newRow: newRow)
        }

        scrollView.documentView = tableView
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(onScrollBoundsChanged),
            name: NSView.boundsDidChangeNotification,
            object: scrollView.contentView
        )
        scrollView.contentView.postsBoundsChangedNotifications = true
        root.addSubview(scrollView)

        if showsSearchBar {
            searchField.translatesAutoresizingMaskIntoConstraints = false
            searchField.controlSize = .small
            searchField.font = NSFont.systemFont(ofSize: 12)
            searchField.focusRingType = .none
            searchField.placeholderString = searchPlaceholder
            searchField.delegate = self
            searchField.target = self
            searchField.action = #selector(onSearchSubmitted)

            searchDivider.translatesAutoresizingMaskIntoConstraints = false
            searchDivider.wantsLayer = true
            searchDivider.layer?.backgroundColor = NSColor.separatorColor.withAlphaComponent(0.35).cgColor

            root.addSubview(searchField)
            root.addSubview(searchDivider)

            NSLayoutConstraint.activate([
                searchField.topAnchor.constraint(equalTo: root.topAnchor, constant: 10),
                searchField.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 10),
                searchField.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -10),

                searchDivider.topAnchor.constraint(equalTo: searchField.bottomAnchor, constant: 8),
                searchDivider.leadingAnchor.constraint(equalTo: root.leadingAnchor),
                searchDivider.trailingAnchor.constraint(equalTo: root.trailingAnchor),
                searchDivider.heightAnchor.constraint(equalToConstant: 1),

                scrollView.topAnchor.constraint(equalTo: searchDivider.bottomAnchor, constant: 4),
                scrollView.leadingAnchor.constraint(equalTo: root.leadingAnchor),
                scrollView.trailingAnchor.constraint(equalTo: root.trailingAnchor),
                scrollView.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -6),
            ])
        } else {
            NSLayoutConstraint.activate([
                scrollView.topAnchor.constraint(equalTo: root.topAnchor, constant: 6),
                scrollView.leadingAnchor.constraint(equalTo: root.leadingAnchor),
                scrollView.trailingAnchor.constraint(equalTo: root.trailingAnchor),
                scrollView.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -6),
            ])
        }

        self.view = root
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        scrollToActiveEntryCentered()
    }

    private func scrollToActiveEntryCentered() {
        guard let activeRow = filteredEntries.firstIndex(where: { isEntryActive($0) }) else { return }
        let rowRect = tableView.rect(ofRow: activeRow)
        let clipHeight = scrollView.contentView.bounds.height
        let docHeight = tableView.bounds.height
        let targetY = max(0, min(max(0, docHeight - clipHeight), rowRect.midY - clipHeight * 0.45))
        scrollView.contentView.scroll(to: NSPoint(x: 0, y: targetY))
        scrollView.reflectScrolledClipView(scrollView.contentView)
    }

    private func isEntryActive(_ entry: TOCEntry) -> Bool {
        guard let target = resolvedActiveEntry else { return false }
        return entry == target
    }

    @objc private func onSearchSubmitted() {
        let query = searchField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty, let first = filteredEntries.first else { return }
        hostPopover?.performClose(nil)
        onSelect(first)
    }

    func controlTextDidChange(_ obj: Notification) {
        let query = searchField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if query.isEmpty {
            filteredEntries = allEntries
        } else {
            filteredEntries = allEntries.filter { $0.title.localizedCaseInsensitiveContains(query) }
        }
        tableView.clearHover()
        tableView.reloadData()
    }

    @objc private func onScrollBoundsChanged() {
        tableView.clearHover()
    }

    private func updateHoverState(oldRow: Int?, newRow: Int?) {
        if let oldRow, oldRow >= 0, oldRow < tableView.numberOfRows,
           let cell = tableView.view(atColumn: 0, row: oldRow, makeIfNecessary: false) as? TOCRowCellView {
            cell.setHovered(false)
        }
        if let newRow, newRow >= 0, newRow < tableView.numberOfRows,
           let cell = tableView.view(atColumn: 0, row: newRow, makeIfNecessary: false) as? TOCRowCellView {
            cell.setHovered(true)
        }
    }

    func numberOfRows(in tableView: NSTableView) -> Int {
        filteredEntries.count
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard row >= 0, row < filteredEntries.count else { return nil }
        let entry = filteredEntries[row]
        let isActive = isEntryActive(entry)
        let isGroupHeader = hasHierarchy && entry.level == 0

        let id = NSUserInterfaceItemIdentifier("TOCRowCell")
        let cell = (tableView.makeView(withIdentifier: id, owner: self) as? TOCRowCellView)
            ?? TOCRowCellView(identifier: id)

        cell.configure(
            title: entry.title,
            level: entry.level,
            isActive: isActive,
            isGroupHeader: isGroupHeader,
            isHovered: self.tableView.hoveredRow == row
        )
        return cell
    }

    @objc private func onRowClicked() {
        let row = tableView.clickedRow
        guard row >= 0, row < filteredEntries.count else { return }
        let entry = filteredEntries[row]
        hostPopover?.performClose(nil)
        onSelect(entry)
    }
}

// MARK: - Single-Row Hover-Tracking TableView

@MainActor
private final class TOCHoverTableView: NSTableView {
    private(set) var hoveredRow: Int?
    var onHoveredRowChanged: ((Int?, Int?) -> Void)?
    private var trackingAreaRef: NSTrackingArea?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingAreaRef {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingAreaRef = area
    }

    override func mouseMoved(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        let r = row(at: pt)
        let next: Int? = (r >= 0) ? r : nil
        setHoveredRow(next)
    }

    override func mouseExited(with event: NSEvent) {
        clearHover()
    }

    func clearHover() {
        setHoveredRow(nil)
    }

    private func setHoveredRow(_ next: Int?) {
        guard next != hoveredRow else { return }
        let old = hoveredRow
        hoveredRow = next
        onHoveredRowChanged?(old, next)
    }
}

// MARK: - Dedicated TOC Row Cell (Zero Clipping, Crisp Hover & Active Indicator)

@MainActor
private final class TOCRowCellView: NSTableCellView {
    private let cardView = NSView()
    private let activeDot = NSView()
    private let label = NSTextField(labelWithString: "")
    private var labelLeadingConstraint: NSLayoutConstraint?

    private var isHovered = false
    private var isActiveRow = false

    init(identifier: NSUserInterfaceItemIdentifier) {
        super.init(frame: .zero)
        self.identifier = identifier
        buildUI()
    }

    required init?(coder: NSCoder) { fatalError() }

    override func prepareForReuse() {
        super.prepareForReuse()
        isHovered = false
        isActiveRow = false
        updateHighlight()
    }

    private func buildUI() {
        cardView.translatesAutoresizingMaskIntoConstraints = false
        cardView.wantsLayer = true
        cardView.layer?.cornerRadius = 6

        activeDot.translatesAutoresizingMaskIntoConstraints = false
        activeDot.wantsLayer = true
        activeDot.layer?.cornerRadius = 2.5

        label.translatesAutoresizingMaskIntoConstraints = false
        label.lineBreakMode = .byTruncatingTail
        label.maximumNumberOfLines = 1
        label.usesSingleLineMode = true

        cardView.addSubview(activeDot)
        cardView.addSubview(label)
        addSubview(cardView)

        let leading = label.leadingAnchor.constraint(equalTo: cardView.leadingAnchor, constant: 12)
        labelLeadingConstraint = leading

        NSLayoutConstraint.activate([
            cardView.topAnchor.constraint(equalTo: topAnchor, constant: 1.5),
            cardView.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -1.5),
            cardView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
            cardView.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),

            activeDot.leadingAnchor.constraint(equalTo: cardView.leadingAnchor, constant: 7),
            activeDot.centerYAnchor.constraint(equalTo: cardView.centerYAnchor),
            activeDot.widthAnchor.constraint(equalToConstant: 5),
            activeDot.heightAnchor.constraint(equalToConstant: 5),

            leading,
            label.trailingAnchor.constraint(equalTo: cardView.trailingAnchor, constant: -10),
            label.centerYAnchor.constraint(equalTo: cardView.centerYAnchor),
        ])
    }

    func configure(title: String, level: Int, isActive: Bool, isGroupHeader: Bool, isHovered: Bool) {
        self.isActiveRow = isActive
        self.isHovered = isHovered
        label.stringValue = title

        if isActive {
            label.font = NSFont.systemFont(ofSize: 12.5, weight: .semibold)
            label.textColor = .controlAccentColor
        } else if isGroupHeader {
            label.font = NSFont.systemFont(ofSize: 12.5, weight: .medium)
            label.textColor = .labelColor
        } else {
            label.font = NSFont.systemFont(ofSize: 12.5, weight: .regular)
            label.textColor = .secondaryLabelColor
        }

        let indent: CGFloat = 18 + CGFloat(min(level, 4)) * 12
        labelLeadingConstraint?.constant = indent
        activeDot.isHidden = !isActive
        updateHighlight()
    }

    func setHovered(_ hovered: Bool) {
        guard isHovered != hovered else { return }
        isHovered = hovered
        updateHighlight()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateHighlight()
    }

    private func updateHighlight() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            activeDot.layer?.backgroundColor = NSColor.controlAccentColor.cgColor
            if isHovered {
                cardView.layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.08).cgColor
            } else if isActiveRow {
                cardView.layer?.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.11).cgColor
            } else {
                cardView.layer?.backgroundColor = NSColor.clear.cgColor
            }
        }
    }
}
