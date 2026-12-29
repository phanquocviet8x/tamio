//
//  MacAssistantSidebar.swift
//  Tamio (macOS)
//
//  Pure AppKit virtualized conversation history rail (`NSTableView`) with
//  search, reasoning-text toggle, pinned filter, live running / approval
//  badges, hover Pin/Delete actions, right-click `NSMenu`, and a native
//  cursor-rect resize divider.
//

import AppKit
import Observation
import SwiftUI
import TamioAssistant
import TamioAssistantUI
import TamioDesign

struct MacAssistantSidebar: View {
    @Bindable var assistant: ServerAssistant
    @Bindable var bridge: AssistantAgentBridge
    @Binding var searchText: String
    var searchFocusTrigger: UUID?
    let matchedSearchIDs: Set<UUID>?
    let onNewConversation: () -> Void
    let onNewFromTemplate: (AssistantChatTemplate) -> Void
    let onManageTemplates: () -> Void
    let onRequestRename: (AssistantConversation) -> Void
    let onExportMarkdown: (AssistantConversation) -> Void
    let onCopyAsImage: (AssistantConversation) -> Void
    let onExportImage: (AssistantConversation) -> Void

    var body: some View {
        MacAssistantSidebarBridge(
            assistant: assistant,
            bridge: bridge,
            searchText: searchText,
            searchFocusTrigger: searchFocusTrigger,
            matchedSearchIDs: matchedSearchIDs,
            onSearchChange: { searchText = $0 },
            onNewConversation: onNewConversation,
            onNewFromTemplate: onNewFromTemplate,
            onManageTemplates: onManageTemplates,
            onRequestRename: onRequestRename,
            onExportMarkdown: onExportMarkdown,
            onCopyAsImage: onCopyAsImage,
            onExportImage: onExportImage
        )
    }
}

private struct MacAssistantSidebarBridge: NSViewRepresentable {
    let assistant: ServerAssistant
    let bridge: AssistantAgentBridge
    let searchText: String
    let searchFocusTrigger: UUID?
    let matchedSearchIDs: Set<UUID>?
    let onSearchChange: (String) -> Void
    let onNewConversation: () -> Void
    let onNewFromTemplate: (AssistantChatTemplate) -> Void
    let onManageTemplates: () -> Void
    let onRequestRename: (AssistantConversation) -> Void
    let onExportMarkdown: (AssistantConversation) -> Void
    let onCopyAsImage: (AssistantConversation) -> Void
    let onExportImage: (AssistantConversation) -> Void

    func makeNSView(context _: Context) -> MacAssistantSidebarNSView {
        MacAssistantSidebarNSView(assistant: assistant, bridge: bridge)
    }

    func updateNSView(_ nsView: MacAssistantSidebarNSView, context _: Context) {
        nsView.onSearchChange = onSearchChange
        nsView.onNewConversation = onNewConversation
        nsView.onNewFromTemplate = onNewFromTemplate
        nsView.onManageTemplates = onManageTemplates
        nsView.onRequestRename = onRequestRename
        nsView.onExportMarkdown = onExportMarkdown
        nsView.onCopyAsImage = onCopyAsImage
        nsView.onExportImage = onExportImage
        nsView.configure(searchText: searchText, searchFocusTrigger: searchFocusTrigger, matchedSearchIDs: matchedSearchIDs)
    }
}

@MainActor
private final class MacAssistantSidebarNSView: RXNativeCardView, NSSearchFieldDelegate, NSTableViewDataSource, NSTableViewDelegate, NSMenuDelegate {
    private enum ListItem {
        case header(String)
        case conversation(AssistantConversation)
    }

    private let assistant: ServerAssistant
    private let bridge: AssistantAgentBridge

    var onSearchChange: ((String) -> Void)?
    var onNewConversation: (() -> Void)?
    var onNewFromTemplate: ((AssistantChatTemplate) -> Void)?
    var onManageTemplates: (() -> Void)?
    var onRequestRename: ((AssistantConversation) -> Void)?
    var onExportMarkdown: ((AssistantConversation) -> Void)?
    var onCopyAsImage: ((AssistantConversation) -> Void)?
    var onExportImage: ((AssistantConversation) -> Void)?

    private var searchText = ""
    private var lastFocusTrigger: UUID?
    private var matchedSearchIDs: Set<UUID>?
    private var pinnedOnly = false
    private var items: [ListItem] = []
    nonisolated(unsafe) private var observationActive = true

    private let countLabel = NSTextField(labelWithString: "0")
    private let countPill = NSView()
    private let newButton = NSButton()
    private let searchField = NSSearchField()
    private let reasoningButton = NSButton()
    private let filterRow = NSStackView()
    private let allChip = SidebarActionButton(title: String(localized: "All"), action: {})
    private let pinnedChip = SidebarActionButton(title: String(localized: "Pinned"), action: {})
    private let tableView = NSTableView()
    private let scrollView = NSScrollView()
    private let emptyStack = NSStackView()
    private let emptyIcon = NSImageView()
    private let emptyTitle = NSTextField(labelWithString: "")
    private let resetFiltersButton = RXNativeButton(title: String(localized: "Reset Filters"), style: .secondary, size: .small)

    private static let colID = NSUserInterfaceItemIdentifier("ChatCol")
    private static let headerID = NSUserInterfaceItemIdentifier("ChatHeader")
    private static let rowID = NSUserInterfaceItemIdentifier("ChatRow")

    init(assistant: ServerAssistant, bridge: AssistantAgentBridge) {
        self.assistant = assistant
        self.bridge = bridge
        super.init(frame: .zero)
        cornerRadius = RX.Radius.card
        setupUI()
        observeStores()
        reloadList()
    }

    deinit {
        observationActive = false
    }

    private func setupUI() {
        let title = NSTextField(labelWithString: String(localized: "Chats"))
        title.font = RXNativeFont.sectionTitle
        title.textColor = RXNativeColor.ink

        countLabel.font = .monospacedDigitSystemFont(ofSize: 10.5, weight: .semibold)
        countLabel.textColor = RXNativeColor.inkSecondary
        countPill.wantsLayer = true
        countPill.layer?.cornerRadius = 8
        countLabel.translatesAutoresizingMaskIntoConstraints = false
        countPill.addSubview(countLabel)
        NSLayoutConstraint.activate([
            countLabel.leadingAnchor.constraint(equalTo: countPill.leadingAnchor, constant: 6),
            countLabel.trailingAnchor.constraint(equalTo: countPill.trailingAnchor, constant: -6),
            countLabel.topAnchor.constraint(equalTo: countPill.topAnchor, constant: 1.5),
            countLabel.bottomAnchor.constraint(equalTo: countPill.bottomAnchor, constant: -1.5),
        ])

        let composeImg = NSImage(systemSymbolName: "square.and.pencil", accessibilityDescription: nil)
        composeImg?.isTemplate = true
        newButton.image = composeImg
        newButton.isBordered = false
        newButton.wantsLayer = true
        newButton.layer?.cornerRadius = 7
        newButton.contentTintColor = RXNativeColor.inkSecondary
        newButton.toolTip = String(localized: "New Conversation")
        newButton.target = self
        newButton.action = #selector(newChatTapped)
        newButton.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([newButton.widthAnchor.constraint(equalToConstant: 26), newButton.heightAnchor.constraint(equalToConstant: 24)])

        let menuButton = NSButton()
        let chevImg = NSImage(systemSymbolName: "chevron.down", accessibilityDescription: nil)
        chevImg?.isTemplate = true
        menuButton.image = chevImg
        menuButton.symbolConfiguration = .init(pointSize: 9, weight: .semibold)
        menuButton.isBordered = false
        menuButton.contentTintColor = RXNativeColor.inkTertiary
        menuButton.toolTip = String(localized: "Templates & New Chat Options")
        menuButton.target = self
        menuButton.action = #selector(showNewMenu(_:))

        let header = NSStackView(views: [title, countPill, NSView(), newButton, menuButton])
        header.orientation = .horizontal
        header.alignment = .centerY
        header.spacing = 6

        searchField.placeholderString = String(localized: "Search conversations…")
        searchField.controlSize = .small
        searchField.delegate = self
        searchField.target = self
        searchField.action = #selector(searchChanged)

        reasoningButton.isBordered = false
        reasoningButton.bezelStyle = .inline
        reasoningButton.target = self
        reasoningButton.action = #selector(toggleReasoning)
        reasoningButton.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([reasoningButton.widthAnchor.constraint(equalToConstant: 22), reasoningButton.heightAnchor.constraint(equalToConstant: 22)])

        let searchRow = NSStackView(views: [searchField, reasoningButton])
        searchRow.orientation = .horizontal
        searchRow.alignment = .centerY
        searchRow.spacing = 4

        allChip.setAction { [weak self] in self?.pinnedOnly = false; self?.reloadList() }
        pinnedChip.setAction { [weak self] in self?.pinnedOnly = true; self?.reloadList() }
        let pinImg = NSImage(systemSymbolName: "pin.fill", accessibilityDescription: nil)
        pinImg?.isTemplate = true
        pinnedChip.image = pinImg
        pinnedChip.imagePosition = .imageLeading
        pinnedChip.symbolConfiguration = .init(pointSize: 9, weight: .semibold)
        filterRow.orientation = .horizontal
        filterRow.alignment = .centerY
        filterRow.spacing = 6
        filterRow.addArrangedSubview(allChip)
        filterRow.addArrangedSubview(pinnedChip)
        filterRow.addArrangedSubview(NSView())

        let hairline = RXNativeHairlineView()

        let col = NSTableColumn(identifier: Self.colID)
        col.resizingMask = .autoresizingMask
        tableView.addTableColumn(col)
        tableView.headerView = nil
        tableView.style = .plain
        tableView.backgroundColor = .clear
        tableView.intercellSpacing = NSSize(width: 0, height: 2)
        tableView.dataSource = self
        tableView.delegate = self
        tableView.target = self
        tableView.action = #selector(rowClicked)

        let ctxMenu = NSMenu()
        ctxMenu.delegate = self
        tableView.menu = ctxMenu

        scrollView.documentView = tableView
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder

        emptyIcon.contentTintColor = RXNativeColor.inkTertiary
        emptyIcon.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([emptyIcon.widthAnchor.constraint(equalToConstant: 24), emptyIcon.heightAnchor.constraint(equalToConstant: 24)])
        emptyTitle.font = RXNativeFont.bodyStrong
        emptyTitle.textColor = RXNativeColor.inkSecondary
        resetFiltersButton.target = self
        resetFiltersButton.action = #selector(resetFiltersTapped)

        emptyStack.orientation = .vertical
        emptyStack.alignment = .centerX
        emptyStack.spacing = 8
        emptyStack.addArrangedSubview(emptyIcon)
        emptyStack.addArrangedSubview(emptyTitle)
        emptyStack.addArrangedSubview(resetFiltersButton)
        emptyStack.isHidden = true

        let listContainer = NSView()
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        emptyStack.translatesAutoresizingMaskIntoConstraints = false
        listContainer.addSubview(scrollView)
        listContainer.addSubview(emptyStack)
        NSLayoutConstraint.activate([
            scrollView.leadingAnchor.constraint(equalTo: listContainer.leadingAnchor, constant: 6),
            scrollView.trailingAnchor.constraint(equalTo: listContainer.trailingAnchor, constant: -6),
            scrollView.topAnchor.constraint(equalTo: listContainer.topAnchor, constant: 6),
            scrollView.bottomAnchor.constraint(equalTo: listContainer.bottomAnchor, constant: -6),
            emptyStack.centerXAnchor.constraint(equalTo: listContainer.centerXAnchor),
            emptyStack.centerYAnchor.constraint(equalTo: listContainer.centerYAnchor),
        ])

        let headerWrap = NSStackView(views: [header, searchRow, filterRow])
        headerWrap.orientation = .vertical
        headerWrap.alignment = .leading
        headerWrap.spacing = 8
        headerWrap.translatesAutoresizingMaskIntoConstraints = false

        let main = NSStackView(views: [headerWrap, hairline, listContainer])
        main.orientation = .vertical
        main.alignment = .leading
        main.spacing = 0
        main.translatesAutoresizingMaskIntoConstraints = false
        addSubview(main)

        NSLayoutConstraint.activate([
            main.leadingAnchor.constraint(equalTo: leadingAnchor),
            main.trailingAnchor.constraint(equalTo: trailingAnchor),
            main.topAnchor.constraint(equalTo: topAnchor),
            main.bottomAnchor.constraint(equalTo: bottomAnchor),
            headerWrap.leadingAnchor.constraint(equalTo: main.leadingAnchor, constant: 12),
            headerWrap.trailingAnchor.constraint(equalTo: main.trailingAnchor, constant: -12),
            headerWrap.topAnchor.constraint(equalTo: main.topAnchor, constant: 12),
            header.widthAnchor.constraint(equalTo: headerWrap.widthAnchor),
            searchRow.widthAnchor.constraint(equalTo: headerWrap.widthAnchor),
            filterRow.widthAnchor.constraint(equalTo: headerWrap.widthAnchor),
            hairline.widthAnchor.constraint(equalTo: main.widthAnchor),
            listContainer.widthAnchor.constraint(equalTo: main.widthAnchor),
        ])
        updateColors()
    }

    override func updateColors() {
        super.updateColors()
        effectiveAppearance.performAsCurrentDrawingAppearance {
            countPill.layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.06).cgColor
            newButton.layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.06).cgColor
        }
        updateChipStyles()
        updateReasoningIcon()
    }

    private func observeStores() {
        guard observationActive else { return }
        final class WeakSidebarBox: @unchecked Sendable {
            weak var value: MacAssistantSidebarNSView?
            init(_ value: MacAssistantSidebarNSView) { self.value = value }
        }
        let box = WeakSidebarBox(self)
        withObservationTracking {
            _ = assistant.conversations.count
            _ = assistant.conversations.map { "\($0.id):\($0.title):\($0.isPinned):\($0.updatedAt.timeIntervalSince1970):\($0.lastMessagePreview.count)" }
            _ = assistant.activeConversationID
            _ = assistant.executingConversationIDs
            _ = assistant.searchIncludesReasoning
            _ = assistant.conversations.first.map { bridge.hasPendingApproval(for: $0.id) }
        } onChange: {
            Task { @MainActor in
                guard let view = box.value, view.observationActive else { return }
                view.reloadList()
                view.observeStores()
            }
        }
    }

    func configure(searchText: String, searchFocusTrigger: UUID?, matchedSearchIDs: Set<UUID>?) {
        self.searchText = searchText
        self.matchedSearchIDs = matchedSearchIDs
        if searchField.currentEditor() == nil, searchField.stringValue != searchText {
            searchField.stringValue = searchText
        }
        if let trigger = searchFocusTrigger, trigger != lastFocusTrigger {
            lastFocusTrigger = trigger
            window?.makeFirstResponder(searchField)
        }
        reloadList()
    }

    private func reloadList() {
        let total = assistant.conversations.count
        countLabel.stringValue = "\(total)"

        let hasPinned = assistant.conversations.contains(where: \.isPinned)
        if !hasPinned { pinnedOnly = false }
        filterRow.isHidden = !hasPinned
        updateChipStyles()
        updateReasoningIcon()

        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        var visible: [AssistantConversation] = if !query.isEmpty, let matchedSearchIDs {
            assistant.conversations.filter { matchedSearchIDs.contains($0.id) }
        } else {
            assistant.conversations
        }
        if pinnedOnly {
            visible = visible.filter(\.isPinned)
        }

        var nextItems: [ListItem] = []
        for section in AssistantHistoryGrouping.sections(for: visible) {
            nextItems.append(.header(section.title))
            for conv in section.conversations {
                nextItems.append(.conversation(conv))
            }
        }
        items = nextItems
        tableView.reloadData()

        let isEmpty = visible.isEmpty
        scrollView.isHidden = isEmpty
        emptyStack.isHidden = !isEmpty
        if isEmpty {
            let img = NSImage(systemSymbolName: searchText.isEmpty ? "pin.slash" : "magnifyingglass", accessibilityDescription: nil)
            img?.isTemplate = true
            emptyIcon.image = img
            emptyTitle.stringValue = searchText.isEmpty ? String(localized: "No pinned chats") : String(localized: "No matching chats")
            resetFiltersButton.isHidden = searchText.isEmpty && !pinnedOnly
        }
    }

    private func updateChipStyles() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            for (chip, active) in [(allChip, !pinnedOnly), (pinnedChip, pinnedOnly)] {
                chip.isBordered = false
                chip.wantsLayer = true
                chip.layer?.cornerRadius = 10
                chip.font = .systemFont(ofSize: 11, weight: active ? .semibold : .medium)
                chip.contentTintColor = active ? RXNativeColor.accent : RXNativeColor.inkSecondary
                chip.layer?.backgroundColor = (active ? RXNativeColor.accent.withAlphaComponent(0.14) : NSColor.labelColor.withAlphaComponent(0.05)).cgColor
                let s = chip.intrinsicContentSize
                chip.frame.size = NSSize(width: ceil(s.width) + 16, height: 22)
            }
        }
    }

    private func updateReasoningIcon() {
        let on = assistant.searchIncludesReasoning
        let img = NSImage(systemSymbolName: on ? "brain.filled.head.profile" : "brain", accessibilityDescription: nil)
        img?.isTemplate = true
        reasoningButton.image = img
        reasoningButton.contentTintColor = on ? RXNativeColor.accent : RXNativeColor.inkTertiary
        reasoningButton.toolTip = on
            ? String(localized: "Searching reasoning text (click to exclude)")
            : String(localized: "Include reasoning in search")
    }

    @objc private func newChatTapped() { onNewConversation?() }
    @objc private func toggleReasoning() { assistant.searchIncludesReasoning.toggle(); updateReasoningIcon() }
    @objc private func resetFiltersTapped() {
        searchText = ""
        searchField.stringValue = ""
        pinnedOnly = false
        onSearchChange?("")
        reloadList()
    }

    @objc private func showNewMenu(_ sender: NSButton) {
        let menu = NSMenu()
        menu.addItem(SidebarMenuItem(title: String(localized: "New Conversation")) { [weak self] in self?.onNewConversation?() })
        if !assistant.templateStore.templates.isEmpty {
            menu.addItem(.separator())
            let hdr = NSMenuItem(title: String(localized: "Templates"), action: nil, keyEquivalent: "")
            hdr.isEnabled = false
            menu.addItem(hdr)
            for template in assistant.templateStore.templates {
                menu.addItem(SidebarMenuItem(title: "\(template.icon) \(template.name)") { [weak self] in
                    self?.onNewFromTemplate?(template)
                })
            }
        }
        menu.addItem(.separator())
        menu.addItem(SidebarMenuItem(title: String(localized: "Manage Templates…")) { [weak self] in self?.onManageTemplates?() })
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.height), in: sender)
    }

    @objc private func searchChanged() {
        searchText = searchField.stringValue
        onSearchChange?(searchText)
    }

    func controlTextDidChange(_ obj: Notification) {
        if let f = obj.object as? NSSearchField {
            searchText = f.stringValue
            onSearchChange?(searchText)
        }
    }

    @objc private func rowClicked() {
        let idx = tableView.clickedRow
        guard items.indices.contains(idx), case let .conversation(conv) = items[idx] else { return }
        assistant.selectConversation(conv.id)
        reloadList()
    }

    func numberOfRows(in _: NSTableView) -> Int { items.count }

    func tableView(_: NSTableView, heightOfRow row: Int) -> CGFloat {
        switch items[row] {
        case .header: 22
        case .conversation: 50
        }
    }

    func tableView(_: NSTableView, shouldSelectRow row: Int) -> Bool {
        if case .conversation = items[row] { return true }
        return false
    }

    func tableView(_ tableView: NSTableView, viewFor _: NSTableColumn?, row: Int) -> NSView? {
        switch items[row] {
        case let .header(title):
            let cell = (tableView.makeView(withIdentifier: Self.headerID, owner: self) as? NSTableCellView) ?? {
                let c = NSTableCellView()
                c.identifier = Self.headerID
                let tf = NSTextField(labelWithString: "")
                tf.font = .systemFont(ofSize: 10.5, weight: .semibold)
                tf.textColor = RXNativeColor.inkTertiary
                tf.translatesAutoresizingMaskIntoConstraints = false
                c.textField = tf
                c.addSubview(tf)
                NSLayoutConstraint.activate([
                    tf.leadingAnchor.constraint(equalTo: c.leadingAnchor, constant: 10),
                    tf.bottomAnchor.constraint(equalTo: c.bottomAnchor, constant: -2),
                ])
                return c
            }()
            cell.textField?.stringValue = title.uppercased()
            return cell
        case let .conversation(conv):
            let cell = (tableView.makeView(withIdentifier: Self.rowID, owner: self) as? MacConversationRowCell) ?? MacConversationRowCell()
            cell.identifier = Self.rowID
            cell.configure(
                conversation: conv,
                isSelected: conv.id == assistant.activeConversationID,
                isRunning: assistant.executingConversationIDs.contains(conv.id),
                needsApproval: bridge.hasPendingApproval(for: conv.id),
                onTogglePin: { [weak self] in self?.assistant.togglePin(conv.id) },
                onDelete: { [weak self] in self?.assistant.deleteConversation(conv.id) }
            )
            return cell
        }
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let row = tableView.clickedRow
        guard items.indices.contains(row), case let .conversation(conv) = items[row] else { return }
        menu.addItem(SidebarMenuItem(title: String(localized: "Rename…")) { [weak self] in self?.onRequestRename?(conv) })
        menu.addItem(SidebarMenuItem(title: conv.isPinned ? String(localized: "Unpin") : String(localized: "Pin")) { [weak self] in
            self?.assistant.togglePin(conv.id)
        })
        menu.addItem(SidebarMenuItem(title: String(localized: "Duplicate")) { [weak self] in
            _ = self?.assistant.duplicateConversation(conv.id)
        })
        menu.addItem(SidebarMenuItem(title: String(localized: "Compress into New Chat")) { [weak self] in
            self?.assistant.compressConversation(conv.id)
        })
        menu.addItem(SidebarMenuItem(title: String(localized: "Export Markdown…")) { [weak self] in self?.onExportMarkdown?(conv) })
        menu.addItem(SidebarMenuItem(title: String(localized: "Copy as Image")) { [weak self] in self?.onCopyAsImage?(conv) })
        menu.addItem(SidebarMenuItem(title: String(localized: "Export Image…")) { [weak self] in self?.onExportImage?(conv) })
        menu.addItem(.separator())
        menu.addItem(SidebarMenuItem(title: String(localized: "Delete")) { [weak self] in
            self?.assistant.deleteConversation(conv.id)
        })
    }
}

@MainActor
private final class MacConversationRowCell: NSTableCellView {
    private let indicator = NSView()
    private let pinIcon = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let previewLabel = NSTextField(labelWithString: "")
    private let trailingBadge = NSTextField(labelWithString: "")
    private let statusIcon = NSImageView()
    private let hoverActions = NSStackView()
    private let pinBtn = SidebarActionButton(title: "", action: {})
    private let delBtn = SidebarActionButton(title: "", action: {})

    private var isRowSelected = false
    private var isRowRunning = false
    private var isHovered = false
    private var tracking: NSTrackingArea?

    private static let relativeFormatter: RelativeDateTimeFormatter = {
        let f = RelativeDateTimeFormatter()
        f.unitsStyle = .abbreviated
        return f
    }()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 10
        layer?.cornerCurve = .continuous

        indicator.wantsLayer = true
        indicator.layer?.cornerRadius = 1.25
        indicator.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            indicator.widthAnchor.constraint(equalToConstant: 2.5),
            indicator.heightAnchor.constraint(equalToConstant: 26),
        ])

        let pImg = NSImage(systemSymbolName: "pin.fill", accessibilityDescription: nil)
        pImg?.isTemplate = true
        pinIcon.image = pImg
        pinIcon.contentTintColor = .systemOrange
        pinIcon.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([pinIcon.widthAnchor.constraint(equalToConstant: 10), pinIcon.heightAnchor.constraint(equalToConstant: 10)])

        titleLabel.textColor = RXNativeColor.ink
        titleLabel.lineBreakMode = .byTruncatingTail
        trailingBadge.font = .systemFont(ofSize: 10, weight: .medium)
        trailingBadge.textColor = RXNativeColor.inkTertiary
        trailingBadge.setContentHuggingPriority(.required, for: .horizontal)
        statusIcon.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([statusIcon.widthAnchor.constraint(equalToConstant: 11), statusIcon.heightAnchor.constraint(equalToConstant: 11)])

        for (btn, sym) in [(pinBtn, "pin"), (delBtn, "trash")] {
            let img = NSImage(systemSymbolName: sym, accessibilityDescription: nil)
            img?.isTemplate = true
            btn.image = img
            btn.isBordered = false
            btn.wantsLayer = true
            btn.layer?.cornerRadius = 5
            btn.contentTintColor = RXNativeColor.inkSecondary
            btn.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([btn.widthAnchor.constraint(equalToConstant: 20), btn.heightAnchor.constraint(equalToConstant: 20)])
        }
        hoverActions.orientation = .horizontal
        hoverActions.spacing = 2
        hoverActions.addArrangedSubview(pinBtn)
        hoverActions.addArrangedSubview(delBtn)
        hoverActions.isHidden = true

        let topLine = NSStackView(views: [pinIcon, titleLabel, NSView(), statusIcon, trailingBadge, hoverActions])
        topLine.orientation = .horizontal
        topLine.alignment = .centerY
        topLine.spacing = 4

        previewLabel.font = .systemFont(ofSize: 11)
        previewLabel.textColor = RXNativeColor.inkSecondary
        previewLabel.lineBreakMode = .byTruncatingTail

        let textStack = NSStackView(views: [topLine, previewLabel])
        textStack.orientation = .vertical
        textStack.alignment = .leading
        textStack.spacing = 2

        let row = NSStackView(views: [indicator, textStack])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 7
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
            row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            row.centerYAnchor.constraint(equalTo: centerYAnchor),
            topLine.widthAnchor.constraint(equalTo: textStack.widthAnchor),
            previewLabel.widthAnchor.constraint(lessThanOrEqualTo: textStack.widthAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with _: NSEvent) {
        isHovered = true
        updateVisuals()
    }

    override func mouseExited(with _: NSEvent) {
        isHovered = false
        updateVisuals()
    }

    func configure(
        conversation: AssistantConversation,
        isSelected: Bool,
        isRunning: Bool,
        needsApproval: Bool,
        onTogglePin: @escaping () -> Void,
        onDelete: @escaping () -> Void
    ) {
        isRowSelected = isSelected
        isRowRunning = isRunning
        pinIcon.isHidden = !conversation.isPinned

        let emojiTrimmed = conversation.icon.trimmingCharacters(in: .whitespacesAndNewlines)
        let prefix = (!emojiTrimmed.isEmpty && emojiTrimmed != "💬") ? "\(emojiTrimmed) " : ""
        titleLabel.stringValue = prefix + conversation.title
        titleLabel.font = .systemFont(ofSize: 12.5, weight: isSelected ? .semibold : .medium)
        toolTip = conversation.title

        let pImg = NSImage(systemSymbolName: conversation.isPinned ? "pin.slash" : "pin", accessibilityDescription: nil)
        pImg?.isTemplate = true
        pinBtn.image = pImg
        pinBtn.toolTip = conversation.isPinned ? String(localized: "Unpin") : String(localized: "Pin")
        pinBtn.setAction(onTogglePin)
        delBtn.toolTip = String(localized: "Delete")
        delBtn.setAction(onDelete)

        if needsApproval {
            let img = NSImage(systemSymbolName: "checkmark.shield.fill", accessibilityDescription: nil)
            img?.isTemplate = true
            statusIcon.image = img
            statusIcon.contentTintColor = .systemOrange
            statusIcon.isHidden = false
            trailingBadge.isHidden = true
            previewLabel.stringValue = String(localized: "Approval needed")
            previewLabel.textColor = .systemOrange
        } else if isRunning {
            let img = NSImage(systemSymbolName: "circle.fill", accessibilityDescription: nil)
            img?.isTemplate = true
            statusIcon.image = img
            statusIcon.contentTintColor = RXNativeColor.accent
            statusIcon.isHidden = false
            trailingBadge.isHidden = true
            previewLabel.stringValue = String(localized: "Running…")
            previewLabel.textColor = RXNativeColor.accent
        } else {
            statusIcon.isHidden = true
            let interval = Date().timeIntervalSince(conversation.updatedAt)
            trailingBadge.stringValue = interval < 60
                ? String(localized: "Now")
                : Self.relativeFormatter.localizedString(for: conversation.updatedAt, relativeTo: Date())
            let raw = conversation.lastMessagePreview.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
            previewLabel.stringValue = raw.isEmpty ? String(localized: "Empty conversation") : raw
            previewLabel.textColor = RXNativeColor.inkSecondary
        }
        updateVisuals()
    }

    private func updateVisuals() {
        hoverActions.isHidden = !(isHovered && !isRowRunning)
        trailingBadge.isHidden = isHovered || !statusIcon.isHidden
        effectiveAppearance.performAsCurrentDrawingAppearance {
            indicator.layer?.backgroundColor = (isRowSelected ? RXNativeColor.accent : .clear).cgColor
            layer?.backgroundColor = isRowSelected
                ? RXNativeColor.accent.withAlphaComponent(0.12).cgColor
                : (isHovered ? NSColor.labelColor.withAlphaComponent(0.05).cgColor : nil)
            layer?.borderWidth = isRowSelected ? 0.5 : 0
            layer?.borderColor = RXNativeColor.accent.withAlphaComponent(0.22).cgColor
            pinBtn.layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.07).cgColor
            delBtn.layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.07).cgColor
        }
    }
}

@MainActor
private final class SidebarActionButton: NSButton {
    private var handler: () -> Void

    init(title: String, action: @escaping () -> Void) {
        handler = action
        super.init(frame: .zero)
        self.title = title
        target = self
        self.action = #selector(fire)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    func setAction(_ action: @escaping () -> Void) { handler = action }
    @objc private func fire() { handler() }
}

@MainActor
private final class SidebarMenuItem: NSMenuItem {
    private let handler: () -> Void

    init(title: String, action: @escaping () -> Void) {
        handler = action
        super.init(title: title, action: #selector(fire), keyEquivalent: "")
        target = self
    }

    @available(*, unavailable)
    required init(coder _: NSCoder) { fatalError() }

    @objc private func fire() { handler() }
}

// MARK: - Native AppKit Resize Handle

struct AssistantSidebarResizeHandle: View {
    @Binding var width: Double
    let minWidth: CGFloat
    let maxWidth: CGFloat
    let defaultWidth: CGFloat

    var body: some View {
        NativeVerticalResizeHandleBridge(
            width: width,
            minWidth: minWidth,
            maxWidth: maxWidth,
            defaultWidth: defaultWidth,
            inverted: false,
            onWidthChange: { width = $0 }
        )
        .frame(width: 10)
    }
}

struct NativeVerticalResizeHandleBridge: NSViewRepresentable {
    let width: Double
    let minWidth: CGFloat
    let maxWidth: CGFloat
    let defaultWidth: CGFloat
    let inverted: Bool
    var onDragBegan: (() -> Void)?
    let onWidthChange: (Double) -> Void

    func makeNSView(context _: Context) -> NativeVerticalResizeHandleNSView {
        NativeVerticalResizeHandleNSView()
    }

    func updateNSView(_ nsView: NativeVerticalResizeHandleNSView, context _: Context) {
        nsView.currentWidth = width
        nsView.minWidth = minWidth
        nsView.maxWidth = maxWidth
        nsView.defaultWidth = defaultWidth
        nsView.inverted = inverted
        nsView.onDragBegan = onDragBegan
        nsView.onWidthChange = onWidthChange
    }
}

@MainActor
final class NativeVerticalResizeHandleNSView: NSView {
    var currentWidth: Double = 256
    var minWidth: CGFloat = 212
    var maxWidth: CGFloat = 340
    var defaultWidth: CGFloat = 256
    var inverted = false
    var onDragBegan: (() -> Void)?
    var onWidthChange: ((Double) -> Void)?

    private let grip = NSView()
    private var isHovered = false
    private var isDragging = false
    private var dragStartX: CGFloat = 0
    private var dragStartWidth: CGFloat = 0
    private var tracking: NSTrackingArea?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        grip.wantsLayer = true
        grip.layer?.cornerRadius = 1.5
        addSubview(grip)
        toolTip = String(localized: "Drag to resize · Double-click to reset")
        updateGrip()
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .resizeLeftRight)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self)
        addTrackingArea(area)
        tracking = area
    }

    override func layout() {
        super.layout()
        let w: CGFloat = (isHovered || isDragging) ? 3.5 : 2
        let h: CGFloat = (isHovered || isDragging) ? 46 : 26
        grip.frame = NSRect(x: (bounds.width - w) / 2, y: (bounds.height - h) / 2, width: w, height: h)
    }

    override func mouseEntered(with _: NSEvent) { isHovered = true; needsLayout = true; updateGrip() }
    override func mouseExited(with _: NSEvent) { isHovered = false; needsLayout = true; updateGrip() }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 {
            onWidthChange?(Double(defaultWidth))
            return
        }
        isDragging = true
        dragStartX = NSEvent.mouseLocation.x
        dragStartWidth = CGFloat(currentWidth)
        onDragBegan?()
        needsLayout = true
        updateGrip()
    }

    override func mouseDragged(with _: NSEvent) {
        guard isDragging else { return }
        let delta = NSEvent.mouseLocation.x - dragStartX
        let proposed = inverted ? (dragStartWidth - delta) : (dragStartWidth + delta)
        onWidthChange?(Double(min(maxWidth, max(minWidth, proposed))))
    }

    override func mouseUp(with _: NSEvent) {
        isDragging = false
        needsLayout = true
        updateGrip()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateGrip()
    }

    private func updateGrip() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            if isDragging {
                grip.layer?.backgroundColor = RXNativeColor.accent.cgColor
            } else if isHovered {
                grip.layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.30).cgColor
            } else {
                grip.layer?.backgroundColor = (inverted ? NSColor.labelColor.withAlphaComponent(0.10) : .clear).cgColor
            }
        }
    }
}
