import AppKit
import Foundation

@MainActor
final class LibraryView: NSView, NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate, NSMenuDelegate {
    var onSelectItem: ((LibraryItem) -> Void)?
    var onRemoveItem: ((LibraryItem) -> Void)?

    private let library: LibraryStore
    private var l10n: L10n
    private var activeItemID: UUID?
    private var visibleItems: [LibraryItem] = []

    private let toolbar = NSView()
    private let searchField = NSSearchField()
    private let toolbarDivider = NSView()

    private let scrollView = NSScrollView()
    private let tableView = LibraryHoverTableView()
    private let contextMenu = NSMenu()

    private let emptyContainer = NSStackView()
    private let emptyIcon = NSImageView()
    private let emptyTitleLabel = NSTextField(labelWithString: "")
    private let emptySubtitleLabel = NSTextField(wrappingLabelWithString: "")

    init(library: LibraryStore, l10n: L10n) {
        self.library = library
        self.l10n = l10n
        super.init(frame: .zero)
        buildLayout()
        applyLocalization(l10n)
        reloadData()
    }

    required init?(coder: NSCoder) { fatalError() }

    // MARK: - Public API

    func applyLocalization(_ newL10n: L10n) {
        self.l10n = newL10n
        searchField.placeholderString = newL10n.librarySearchPlaceholder
        emptyTitleLabel.stringValue = newL10n.libraryEmptyTitle
        emptySubtitleLabel.stringValue = newL10n.libraryEmptySubtitle
        tableView.reloadData()
    }

    func setActiveItemID(_ id: UUID?) {
        activeItemID = id
        tableView.reloadData()
    }

    func reloadData() {
        visibleItems = library.filteredItems(query: searchField.stringValue)
        tableView.clearHover()
        tableView.reloadData()
        let showEmpty = library.items.isEmpty
        emptyContainer.isHidden = !showEmpty
        scrollView.isHidden = showEmpty
        toolbar.isHidden = showEmpty
        toolbarDivider.isHidden = showEmpty
    }

    func refreshAppearance(isDark: Bool) {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            toolbarDivider.layer?.backgroundColor = isDark
                ? NSColor.white.withAlphaComponent(0.08).cgColor
                : NSColor.black.withAlphaComponent(0.07).cgColor
        }
        tableView.reloadData()
    }

    var isSearchActiveAndNonEmpty: Bool {
        !searchField.stringValue.isEmpty
    }

    func clearSearchAndDefocus() {
        searchField.stringValue = ""
        window?.makeFirstResponder(nil)
        reloadData()
    }

    // MARK: - Layout

    private func buildLayout() {
        wantsLayer = true

        toolbar.translatesAutoresizingMaskIntoConstraints = false

        searchField.translatesAutoresizingMaskIntoConstraints = false
        searchField.controlSize = .regular
        searchField.font = NSFont.systemFont(ofSize: 12.5)
        searchField.focusRingType = .none
        searchField.delegate = self

        toolbar.addSubview(searchField)

        toolbarDivider.translatesAutoresizingMaskIntoConstraints = false
        toolbarDivider.wantsLayer = true

        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.scrollerStyle = .overlay
        scrollView.borderType = .noBorder

        let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("libraryItem"))
        col.resizingMask = .autoresizingMask
        tableView.addTableColumn(col)
        tableView.headerView = nil
        tableView.style = .plain
        tableView.backgroundColor = .clear
        tableView.selectionHighlightStyle = .none
        tableView.rowHeight = 58
        tableView.intercellSpacing = NSSize(width: 0, height: 2)
        tableView.dataSource = self
        tableView.delegate = self
        tableView.target = self
        tableView.action = #selector(onTableRowClicked)
        tableView.onHoveredRowChanged = { [weak self] oldRow, newRow in
            self?.updateHoverState(oldRow: oldRow, newRow: newRow)
        }

        contextMenu.delegate = self
        tableView.menu = contextMenu

        scrollView.documentView = tableView
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(onScrollBoundsChanged),
            name: NSView.boundsDidChangeNotification,
            object: scrollView.contentView
        )
        scrollView.contentView.postsBoundsChangedNotifications = true

        // Empty state
        emptyContainer.translatesAutoresizingMaskIntoConstraints = false
        emptyContainer.orientation = .vertical
        emptyContainer.alignment = .centerX
        emptyContainer.spacing = 8

        let iconCfg = NSImage.SymbolConfiguration(pointSize: 28, weight: .light)
        emptyIcon.image = NSImage(systemSymbolName: "books.vertical", accessibilityDescription: nil)?
            .withSymbolConfiguration(iconCfg)
        emptyIcon.contentTintColor = .tertiaryLabelColor

        emptyTitleLabel.font = NSFont.systemFont(ofSize: 14, weight: .semibold)
        emptyTitleLabel.textColor = .secondaryLabelColor
        emptyTitleLabel.alignment = .center

        emptySubtitleLabel.font = NSFont.systemFont(ofSize: 12, weight: .regular)
        emptySubtitleLabel.textColor = .tertiaryLabelColor
        emptySubtitleLabel.alignment = .center
        emptySubtitleLabel.maximumNumberOfLines = 3
        emptySubtitleLabel.preferredMaxLayoutWidth = 280

        emptyContainer.addArrangedSubview(emptyIcon)
        emptyContainer.addArrangedSubview(emptyTitleLabel)
        emptyContainer.addArrangedSubview(emptySubtitleLabel)

        addSubview(toolbar)
        addSubview(toolbarDivider)
        addSubview(scrollView)
        addSubview(emptyContainer)

        NSLayoutConstraint.activate([
            toolbar.topAnchor.constraint(equalTo: topAnchor),
            toolbar.leadingAnchor.constraint(equalTo: leadingAnchor),
            toolbar.trailingAnchor.constraint(equalTo: trailingAnchor),
            toolbar.heightAnchor.constraint(equalToConstant: 42),

            searchField.leadingAnchor.constraint(equalTo: toolbar.leadingAnchor, constant: 14),
            searchField.trailingAnchor.constraint(equalTo: toolbar.trailingAnchor, constant: -14),
            searchField.centerYAnchor.constraint(equalTo: toolbar.centerYAnchor),

            toolbarDivider.topAnchor.constraint(equalTo: toolbar.bottomAnchor),
            toolbarDivider.leadingAnchor.constraint(equalTo: leadingAnchor),
            toolbarDivider.trailingAnchor.constraint(equalTo: trailingAnchor),
            toolbarDivider.heightAnchor.constraint(equalToConstant: 1),

            scrollView.topAnchor.constraint(equalTo: toolbarDivider.bottomAnchor, constant: 4),
            scrollView.leadingAnchor.constraint(equalTo: leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: bottomAnchor),

            emptyContainer.centerXAnchor.constraint(equalTo: centerXAnchor),
            emptyContainer.centerYAnchor.constraint(equalTo: centerYAnchor),
            emptyContainer.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 28),
            emptyContainer.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -28),
        ])
    }

    // MARK: - NSTableViewDataSource / Delegate

    func numberOfRows(in tableView: NSTableView) -> Int {
        visibleItems.count
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard row >= 0, row < visibleItems.count else { return nil }
        let item = visibleItems[row]
        let isActive = item.id == activeItemID

        let id = NSUserInterfaceItemIdentifier("LibraryRowCell")
        let cell = (tableView.makeView(withIdentifier: id, owner: self) as? LibraryRowCellView)
            ?? LibraryRowCellView(identifier: id)

        let percentText = L10n.formatProgressPercent(item.progress)
        let timeText = l10n.relativeTime(from: item.lastReadAt)
        let chapterTitle = item.chapterTitle?.trimmingCharacters(in: .whitespacesAndNewlines)

        cell.configure(
            item: item,
            chapterTitle: (chapterTitle?.isEmpty == false) ? chapterTitle : nil,
            metaSuffix: "\(percentText) · \(timeText)",
            isActive: isActive,
            isHovered: self.tableView.hoveredRow == row,
            removeTooltip: l10n.menuRemoveFromLibrary
        ) { [weak self] in
            self?.onRemoveItem?(item)
        }
        return cell
    }

    @objc private func onScrollBoundsChanged() {
        tableView.clearHover()
    }

    private func updateHoverState(oldRow: Int?, newRow: Int?) {
        if let oldRow, oldRow >= 0, oldRow < tableView.numberOfRows,
           let cell = tableView.view(atColumn: 0, row: oldRow, makeIfNecessary: false) as? LibraryRowCellView {
            cell.setHovered(false)
        }
        if let newRow, newRow >= 0, newRow < tableView.numberOfRows,
           let cell = tableView.view(atColumn: 0, row: newRow, makeIfNecessary: false) as? LibraryRowCellView {
            cell.setHovered(true)
        }
    }

    // MARK: - Search & Actions

    func controlTextDidChange(_ obj: Notification) {
        reloadData()
    }

    @objc private func onTableRowClicked() {
        let row = tableView.clickedRow
        guard row >= 0, row < visibleItems.count else { return }
        onSelectItem?(visibleItems[row])
    }

    // MARK: - Context Menu

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let row = tableView.clickedRow
        guard row >= 0, row < visibleItems.count else { return }
        let item = visibleItems[row]

        let openItem = NSMenuItem(title: l10n.menuContinueReading, action: #selector(onContextContinue(_:)), keyEquivalent: "")
        openItem.target = self
        openItem.representedObject = item.id
        menu.addItem(openItem)

        menu.addItem(.separator())

        let removeItem = NSMenuItem(title: l10n.menuRemoveFromLibrary, action: #selector(onContextRemove(_:)), keyEquivalent: "")
        removeItem.target = self
        removeItem.representedObject = item.id
        menu.addItem(removeItem)
    }

    @objc private func onContextContinue(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? UUID, let item = library.item(withID: id) else { return }
        onSelectItem?(item)
    }

    @objc private func onContextRemove(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? UUID, let item = library.item(withID: id) else { return }
        onRemoveItem?(item)
    }
}

// MARK: - Single-Row Hover-Tracking TableView

@MainActor
private final class LibraryHoverTableView: NSTableView {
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
        setHoveredRow(r >= 0 ? r : nil)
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

// MARK: - Library Row Cell

@MainActor
private final class LibraryRowCellView: NSTableCellView {
    private let cardView = NSView()
    private let iconView = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let subtitleStack = NSStackView()
    private let chapterLabel = NSTextField(labelWithString: "")
    private let progressTimeLabel = NSTextField(labelWithString: "")
    private let removeButton = HoverIconButton(symbolName: "xmark", pointSize: 10.5, weight: .semibold, tooltip: "")

    private var onRemove: (() -> Void)?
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
        removeButton.isHidden = true
        updateHighlight()
    }

    private func buildUI() {
        cardView.translatesAutoresizingMaskIntoConstraints = false
        cardView.wantsLayer = true
        cardView.layer?.cornerRadius = 8

        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconView.imageScaling = .scaleProportionallyDown

        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.font = NSFont.systemFont(ofSize: 13, weight: .medium)
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.maximumNumberOfLines = 1

        subtitleStack.translatesAutoresizingMaskIntoConstraints = false
        subtitleStack.orientation = .horizontal
        subtitleStack.alignment = .firstBaseline
        subtitleStack.spacing = 0
        subtitleStack.detachesHiddenViews = true

        chapterLabel.translatesAutoresizingMaskIntoConstraints = false
        chapterLabel.font = NSFont.systemFont(ofSize: 11.5, weight: .regular)
        chapterLabel.lineBreakMode = .byTruncatingTail
        chapterLabel.maximumNumberOfLines = 1
        chapterLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        chapterLabel.setContentHuggingPriority(.required, for: .horizontal)

        progressTimeLabel.translatesAutoresizingMaskIntoConstraints = false
        progressTimeLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .regular)
        progressTimeLabel.lineBreakMode = .byTruncatingTail
        progressTimeLabel.maximumNumberOfLines = 1
        progressTimeLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        progressTimeLabel.setContentHuggingPriority(.required, for: .horizontal)

        subtitleStack.addArrangedSubview(chapterLabel)
        subtitleStack.addArrangedSubview(progressTimeLabel)

        removeButton.translatesAutoresizingMaskIntoConstraints = false
        removeButton.isHidden = true
        removeButton.target = self
        removeButton.action = #selector(onRemoveClicked)

        cardView.addSubview(iconView)
        cardView.addSubview(titleLabel)
        cardView.addSubview(subtitleStack)
        cardView.addSubview(removeButton)
        addSubview(cardView)

        NSLayoutConstraint.activate([
            cardView.topAnchor.constraint(equalTo: topAnchor, constant: 2),
            cardView.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -2),
            cardView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            cardView.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),

            iconView.leadingAnchor.constraint(equalTo: cardView.leadingAnchor, constant: 10),
            iconView.centerYAnchor.constraint(equalTo: cardView.centerYAnchor),
            iconView.widthAnchor.constraint(equalToConstant: 20),
            iconView.heightAnchor.constraint(equalToConstant: 20),

            titleLabel.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 10),
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: removeButton.leadingAnchor, constant: -6),
            titleLabel.topAnchor.constraint(equalTo: cardView.topAnchor, constant: 9),

            subtitleStack.leadingAnchor.constraint(equalTo: titleLabel.leadingAnchor),
            subtitleStack.trailingAnchor.constraint(lessThanOrEqualTo: removeButton.leadingAnchor, constant: -6),
            subtitleStack.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 3),

            removeButton.trailingAnchor.constraint(equalTo: cardView.trailingAnchor, constant: -8),
            removeButton.centerYAnchor.constraint(equalTo: cardView.centerYAnchor),
            removeButton.widthAnchor.constraint(equalToConstant: 22),
            removeButton.heightAnchor.constraint(equalToConstant: 22),
        ])
    }

    func configure(
        item: LibraryItem,
        chapterTitle: String?,
        metaSuffix: String,
        isActive: Bool,
        isHovered: Bool,
        removeTooltip: String,
        onRemove: @escaping () -> Void
    ) {
        self.isActiveRow = isActive
        self.isHovered = isHovered
        self.onRemove = onRemove
        self.removeButton.toolTip = removeTooltip
        self.removeButton.isHidden = !isHovered

        let symbolName: String
        switch item.kind {
        case .epub: symbolName = "book.closed.fill"
        case .markdown: symbolName = "doc.richtext"
        case .plainText: symbolName = "doc.text"
        case .snippet: symbolName = "text.quote"
        }
        let cfg = NSImage.SymbolConfiguration(pointSize: 14, weight: .medium)
        iconView.image = NSImage(systemSymbolName: symbolName, accessibilityDescription: nil)?
            .withSymbolConfiguration(cfg)
        iconView.contentTintColor = isActive ? .controlAccentColor : .secondaryLabelColor

        titleLabel.stringValue = item.title
        titleLabel.font = NSFont.systemFont(ofSize: 13, weight: isActive ? .semibold : .medium)
        titleLabel.textColor = .labelColor

        if let chapterTitle {
            chapterLabel.isHidden = false
            chapterLabel.stringValue = chapterTitle
            chapterLabel.textColor = .secondaryLabelColor
            progressTimeLabel.stringValue = " · \(metaSuffix)"
        } else {
            chapterLabel.isHidden = true
            chapterLabel.stringValue = ""
            progressTimeLabel.stringValue = metaSuffix
        }
        progressTimeLabel.textColor = .secondaryLabelColor

        updateHighlight()
    }

    func setHovered(_ hovered: Bool) {
        guard isHovered != hovered else { return }
        isHovered = hovered
        removeButton.isHidden = !hovered
        updateHighlight()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateHighlight()
    }

    private func updateHighlight() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            if isHovered {
                cardView.layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.075).cgColor
            } else if isActiveRow {
                cardView.layer?.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.10).cgColor
            } else {
                cardView.layer?.backgroundColor = NSColor.clear.cgColor
            }
        }
    }

    @objc private func onRemoveClicked() {
        onRemove?()
    }
}
