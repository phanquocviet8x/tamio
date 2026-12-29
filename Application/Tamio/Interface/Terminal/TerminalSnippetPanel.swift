//
//  TerminalSnippetPanel.swift
//  Tamio (macOS)
//
//  Pure AppKit snippet drawer beside a terminal: header, live `NSSearchField`,
//  grouped virtualized `NSTableView` with hover play button and context menu,
//  empty state, and footer with count + "New Snippet…". Keeps a thin SwiftUI
//  bridge solely for `TerminalPage.swift` and presenting `SnippetEditorSheet`.
//

import AppKit
import Combine
import SwiftUI
import TamioDesign
import TamioModule

struct TerminalSnippetPanel: View {
    @ObservedObject var context: TerminalManager.Context
    let close: () -> Void

    @EnvironmentObject var store: TamioStore
    @State private var creating = false
    @State private var editing: RDSnippet.ID?

    static let width: CGFloat = 280
    /// Whether the panel is shown, kept across sessions and launches.
    static let shownKey = "sb.moe.tamio.terminal.snippetsShown"

    var body: some View {
        TerminalSnippetPanelBridge(
            context: context,
            close: close,
            onCreate: { creating = true },
            onEdit: { editing = $0 }
        )
        .sheet(isPresented: $creating) {
            SnippetEditorSheet(snippet: nil) { creating = false }
                .environmentObject(store)
        }
        .sheet(item: Binding(get: { editing.map(EditingID.init) }, set: { editing = $0?.id })) { item in
            SnippetEditorSheet(snippet: item.id) { editing = nil }
                .environmentObject(store)
        }
    }

    private struct EditingID: Identifiable {
        let id: RDSnippet.ID
    }
}

private struct TerminalSnippetPanelBridge: NSViewControllerRepresentable {
    let context: TerminalManager.Context
    let close: () -> Void
    let onCreate: () -> Void
    let onEdit: (RDSnippet.ID) -> Void

    func makeNSViewController(context _: Context) -> TerminalSnippetPanelViewController {
        let vc = TerminalSnippetPanelViewController(termContext: context)
        vc.onClose = close
        vc.onCreate = onCreate
        vc.onEdit = onEdit
        return vc
    }

    func updateNSViewController(_ vc: TerminalSnippetPanelViewController, context _: Context) {
        vc.onClose = close
        vc.onCreate = onCreate
        vc.onEdit = onEdit
        vc.updateContext(context)
    }
}

@MainActor
private final class TerminalSnippetPanelViewController: NSViewController, NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate {
    private enum Item {
        case header(String)
        case snippet(RDSnippet)
    }

    private var termContext: TerminalManager.Context
    private let store = TamioStore.shared
    private var cancellables = Set<AnyCancellable>()
    private var contextCancellable: AnyCancellable?
    private var searchText = ""
    private var items: [Item] = []
    private var menuSnippet: RDSnippet?

    var onClose: (() -> Void)?
    var onCreate: (() -> Void)?
    var onEdit: ((RDSnippet.ID) -> Void)?

    private let card = RXNativeCardView()
    private let searchField = NSSearchField()
    private let scrollView = NSScrollView()
    private let tableView = SnippetPanelTableView()
    private let emptyStack = NSStackView()
    private let emptyTitle = NSTextField(labelWithString: "")
    private let emptyMessage = NSTextField(wrappingLabelWithString: "")
    private let emptyBtn = RXNativeButton(title: String(localized: "New Snippet"), style: .primary, systemImage: "plus")
    private let footerCount = NSTextField(wrappingLabelWithString: "")

    init(termContext: TerminalManager.Context) {
        self.termContext = termContext
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    override func loadView() {
        card.cornerRadius = RX.Radius.card
        card.translatesAutoresizingMaskIntoConstraints = false
        view = card
        setupUI()
        bindStore()
        bindContext()
        reloadData()
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        card.layer?.backgroundColor = RXNativeColor.surface.withAlphaComponent(0.6).cgColor
    }

    func updateContext(_ next: TerminalManager.Context) {
        guard next !== termContext else { return }
        termContext = next
        bindContext()
        reloadData()
    }

    private func setupUI() {
        let title = NSTextField(labelWithString: String(localized: "SNIPPETS"))
        title.font = NSFont.systemFont(ofSize: 13, weight: .bold)
        title.textColor = RXNativeColor.ink

        let closeBtn = NSButton(image: NSImage(systemSymbolName: "xmark", accessibilityDescription: String(localized: "Close")) ?? NSImage(), target: self, action: #selector(handleClose))
        closeBtn.isBordered = false
        closeBtn.contentTintColor = RXNativeColor.inkSecondary
        closeBtn.toolTip = String(localized: "Hide Snippets (⌥⌘S)")

        let headRow = NSStackView(views: [title, NSView(), closeBtn])
        headRow.orientation = .horizontal
        headRow.alignment = .centerY
        headRow.translatesAutoresizingMaskIntoConstraints = false

        searchField.placeholderString = String(localized: "Search snippets")
        searchField.delegate = self
        searchField.translatesAutoresizingMaskIntoConstraints = false

        let headerStack = NSStackView(views: [headRow, searchField])
        headerStack.orientation = .vertical
        headerStack.alignment = .leading
        headerStack.spacing = RX.Space.s2
        headerStack.translatesAutoresizingMaskIntoConstraints = false

        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        scrollView.drawsBackground = false

        tableView.headerView = nil
        tableView.style = .plain
        tableView.backgroundColor = .clear
        tableView.selectionHighlightStyle = .none
        tableView.intercellSpacing = NSSize(width: 0, height: 2)
        tableView.gridStyleMask = []
        tableView.dataSource = self
        tableView.delegate = self
        tableView.target = self
        tableView.action = #selector(handleClick)
        tableView.contextMenuProvider = { [weak self] row in self?.buildMenu(forRow: row) }

        let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("snippet"))
        col.resizingMask = .autoresizingMask
        tableView.addTableColumn(col)
        scrollView.documentView = tableView

        emptyStack.orientation = .vertical
        emptyStack.alignment = .centerX
        emptyStack.spacing = RX.Space.s2
        emptyStack.translatesAutoresizingMaskIntoConstraints = false
        let emptyIcon = NSImageView(image: NSImage(systemSymbolName: "chevron.left.forwardslash.chevron.right", accessibilityDescription: nil) ?? NSImage())
        emptyIcon.symbolConfiguration = .init(pointSize: 24, weight: .regular)
        emptyIcon.contentTintColor = RXNativeColor.inkTertiary
        emptyTitle.font = RXNativeFont.bodyStrong
        emptyTitle.textColor = RXNativeColor.ink
        emptyMessage.font = RXNativeFont.help
        emptyMessage.textColor = RXNativeColor.inkSecondary
        emptyMessage.alignment = .center
        emptyMessage.maximumNumberOfLines = 0
        emptyMessage.preferredMaxLayoutWidth = 220
        emptyBtn.target = self
        emptyBtn.action = #selector(handleNew)
        emptyStack.addArrangedSubview(emptyIcon)
        emptyStack.addArrangedSubview(emptyTitle)
        emptyStack.addArrangedSubview(emptyMessage)
        emptyStack.addArrangedSubview(emptyBtn)

        let hairline = RXNativeHairlineView()
        hairline.translatesAutoresizingMaskIntoConstraints = false

        footerCount.font = RXNativeFont.help
        footerCount.textColor = RXNativeColor.inkSecondary
        footerCount.maximumNumberOfLines = 2
        footerCount.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let newBtn = RXNativeSettingsStack.makeButton(String(localized: "New Snippet…"), small: true, target: self, action: #selector(handleNew))
        newBtn.setContentHuggingPriority(.required, for: .horizontal)
        newBtn.setContentCompressionResistancePriority(.required, for: .horizontal)

        let footerRow = NSStackView(views: [footerCount, NSView(), newBtn])
        footerRow.orientation = .horizontal
        footerRow.alignment = .centerY
        footerRow.spacing = RX.Space.s2
        footerRow.translatesAutoresizingMaskIntoConstraints = false

        card.addSubview(headerStack)
        card.addSubview(scrollView)
        card.addSubview(emptyStack)
        card.addSubview(hairline)
        card.addSubview(footerRow)

        NSLayoutConstraint.activate([
            headRow.widthAnchor.constraint(equalTo: headerStack.widthAnchor),
            searchField.widthAnchor.constraint(equalTo: headerStack.widthAnchor),

            headerStack.topAnchor.constraint(equalTo: card.topAnchor, constant: RX.Space.s3),
            headerStack.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: RX.Space.s4),
            headerStack.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -RX.Space.s4),

            scrollView.topAnchor.constraint(equalTo: headerStack.bottomAnchor, constant: RX.Space.s2),
            scrollView.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: RX.Space.s2),
            scrollView.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -RX.Space.s2),
            scrollView.bottomAnchor.constraint(equalTo: hairline.topAnchor, constant: -RX.Space.s2),

            emptyStack.centerXAnchor.constraint(equalTo: card.centerXAnchor),
            emptyStack.centerYAnchor.constraint(equalTo: scrollView.centerYAnchor),
            emptyStack.leadingAnchor.constraint(greaterThanOrEqualTo: card.leadingAnchor, constant: RX.Space.s4),
            emptyStack.trailingAnchor.constraint(lessThanOrEqualTo: card.trailingAnchor, constant: -RX.Space.s4),

            hairline.leadingAnchor.constraint(equalTo: card.leadingAnchor),
            hairline.trailingAnchor.constraint(equalTo: card.trailingAnchor),
            hairline.bottomAnchor.constraint(equalTo: footerRow.topAnchor, constant: -RX.Space.s2),
            hairline.heightAnchor.constraint(equalToConstant: 1),

            footerRow.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: RX.Space.s4),
            footerRow.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -RX.Space.s4),
            footerRow.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -RX.Space.s2),
        ])
    }

    private func bindStore() {
        store.objectWillChange
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                DispatchQueue.main.async { self?.reloadData() }
            }
            .store(in: &cancellables)
    }

    private func bindContext() {
        contextCancellable = termContext.objectWillChange
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                DispatchQueue.main.async { self?.reloadData() }
            }
    }

    private func reloadData() {
        let all = store.snippetGroup.snippets
        searchField.isHidden = all.isEmpty
        let needle = searchText.trimmingCharacters(in: .whitespaces)
        let filtered = (needle.isEmpty ? all : all.filter { $0.isQualifiedForSearch(text: needle) })
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }

        let grouped = Dictionary(grouping: filtered, by: \.group)
        let names = grouped.keys.sorted { lhs, rhs in
            if lhs.isEmpty != rhs.isEmpty { return lhs.isEmpty }
            return lhs.localizedStandardCompare(rhs) == .orderedAscending
        }

        var next: [Item] = []
        for group in names {
            if !group.isEmpty { next.append(.header(group.uppercased())) }
            for snip in grouped[group] ?? [] { next.append(.snippet(snip)) }
        }
        items = next

        if all.isEmpty {
            emptyTitle.stringValue = String(localized: "No snippets yet")
            emptyMessage.stringValue = String(localized: "Save a command you run often; it runs in this terminal with one click.")
            emptyMessage.isHidden = false
            emptyBtn.isHidden = false
            emptyStack.isHidden = false
            scrollView.isHidden = true
        } else if filtered.isEmpty {
            emptyTitle.stringValue = String(localized: "No matches")
            emptyMessage.isHidden = true
            emptyBtn.isHidden = true
            emptyStack.isHidden = false
            scrollView.isHidden = true
        } else {
            emptyStack.isHidden = true
            scrollView.isHidden = false
            tableView.reloadData()
        }

        footerCount.stringValue = termContext.closed
            ? String(localized: "Reconnect to run snippets.")
            : String(localized: "\(all.count) saved")
    }

    func controlTextDidChange(_: Notification) {
        searchText = searchField.stringValue
        reloadData()
    }

    private func send(_ snippet: RDSnippet, run: Bool) {
        guard !termContext.closed else { return }
        var typed = snippet.code.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\r\n", with: "\r")
            .replacingOccurrences(of: "\n", with: "\r")
        guard !typed.isEmpty else { return }
        if run { typed += "\r" }
        termContext.insertBuffer(typed)
        termContext.termInterface.setActive(true)
    }

    // MARK: NSTableView

    func numberOfRows(in _: NSTableView) -> Int { items.count }

    func tableView(_: NSTableView, heightOfRow row: Int) -> CGFloat {
        switch items[row] {
        case .header: 22
        case .snippet: 40
        }
    }

    func tableView(_ tableView: NSTableView, viewFor _: NSTableColumn?, row: Int) -> NSView? {
        switch items[row] {
        case let .header(title):
            let id = NSUserInterfaceItemIdentifier("snippetHeader")
            let cell = (tableView.makeView(withIdentifier: id, owner: self) as? SnippetHeaderCell) ?? SnippetHeaderCell(identifier: id)
            cell.setTitle(title)
            return cell
        case let .snippet(snippet):
            let id = NSUserInterfaceItemIdentifier("snippetRow")
            let cell = (tableView.makeView(withIdentifier: id, owner: self) as? SnippetRowCell) ?? SnippetRowCell(identifier: id)
            cell.configure(snippet: snippet, enabled: !termContext.closed)
            return cell
        }
    }

    @objc private func handleClick() {
        let row = tableView.clickedRow
        guard row >= 0, row < items.count, case let .snippet(snippet) = items[row] else { return }
        send(snippet, run: true)
    }

    private func buildMenu(forRow row: Int) -> NSMenu? {
        guard row >= 0, row < items.count, case let .snippet(snippet) = items[row] else { return nil }
        menuSnippet = snippet
        let enabled = !termContext.closed
        let menu = NSMenu()
        let runItem = NSMenuItem(title: String(localized: "Run"), action: #selector(menuRun), keyEquivalent: "")
        runItem.target = self
        runItem.isEnabled = enabled
        menu.addItem(runItem)

        let insertItem = NSMenuItem(title: String(localized: "Insert Without Running"), action: #selector(menuInsert), keyEquivalent: "")
        insertItem.target = self
        insertItem.isEnabled = enabled
        menu.addItem(insertItem)

        let copyItem = NSMenuItem(title: String(localized: "Copy Command"), action: #selector(menuCopy), keyEquivalent: "")
        copyItem.target = self
        menu.addItem(copyItem)

        menu.addItem(.separator())
        let editItem = NSMenuItem(title: String(localized: "Edit…"), action: #selector(menuEdit), keyEquivalent: "")
        editItem.target = self
        menu.addItem(editItem)
        return menu
    }

    @objc private func handleClose() { onClose?() }
    @objc private func handleNew() { onCreate?() }
    @objc private func menuRun() { if let s = menuSnippet { send(s, run: true) } }
    @objc private func menuInsert() { if let s = menuSnippet { send(s, run: false) } }
    @objc private func menuCopy() { if let s = menuSnippet { Dialogs.sendPasteboard(str: s.code) } }
    @objc private func menuEdit() { if let s = menuSnippet { onEdit?(s.id) } }
}

private final class SnippetPanelTableView: NSTableView {
    var contextMenuProvider: ((Int) -> NSMenu?)?

    override func menu(for event: NSEvent) -> NSMenu? {
        let row = self.row(at: convert(event.locationInWindow, from: nil))
        guard row >= 0 else { return nil }
        return contextMenuProvider?(row)
    }
}

private final class SnippetHeaderCell: NSTableCellView {
    private let label = NSTextField(labelWithString: "")

    init(identifier: NSUserInterfaceItemIdentifier) {
        super.init(frame: .zero)
        self.identifier = identifier
        label.font = NSFont.systemFont(ofSize: 10, weight: .medium)
        label.textColor = RXNativeColor.inkSecondary
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: RX.Space.s2),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -RX.Space.s2),
            label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -2),
        ])
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    func setTitle(_ title: String) {
        label.stringValue = title
    }
}

private final class SnippetRowCell: NSTableCellView {
    private let iconBox = NSView()
    private let iconView = NSImageView()
    private let nameLabel = NSTextField(labelWithString: "")
    private let cmdLabel = NSTextField(labelWithString: "")
    private let playIcon = NSImageView()
    private var trackingArea: NSTrackingArea?
    private var isHovered = false
    private var isRowEnabled = true

    init(identifier: NSUserInterfaceItemIdentifier) {
        super.init(frame: .zero)
        self.identifier = identifier
        wantsLayer = true
        layer?.cornerRadius = RX.Radius.lg
        layer?.cornerCurve = .continuous

        iconBox.wantsLayer = true
        iconBox.layer?.cornerRadius = 6
        iconBox.layer?.cornerCurve = .continuous
        iconBox.layer?.backgroundColor = RXNativeColor.surfaceSunken.cgColor
        iconBox.translatesAutoresizingMaskIntoConstraints = false

        iconView.imageScaling = .scaleProportionallyDown
        iconView.contentTintColor = RXNativeColor.inkSecondary
        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconBox.addSubview(iconView)

        nameLabel.font = RXNativeFont.body
        nameLabel.textColor = RXNativeColor.ink
        nameLabel.lineBreakMode = .byTruncatingTail

        cmdLabel.font = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
        cmdLabel.textColor = RXNativeColor.inkSecondary
        cmdLabel.lineBreakMode = .byTruncatingTail

        let textStack = NSStackView(views: [nameLabel, cmdLabel])
        textStack.orientation = .vertical
        textStack.alignment = .leading
        textStack.spacing = 1

        playIcon.image = NSImage(systemSymbolName: "play.fill", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 10, weight: .semibold))
        playIcon.contentTintColor = RXNativeColor.accent
        playIcon.alphaValue = 0

        let row = NSStackView(views: [iconBox, textStack, NSView(), playIcon])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = RX.Space.s2
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)

        NSLayoutConstraint.activate([
            iconBox.widthAnchor.constraint(equalToConstant: 24),
            iconBox.heightAnchor.constraint(equalToConstant: 24),
            iconView.widthAnchor.constraint(equalToConstant: 13),
            iconView.heightAnchor.constraint(equalToConstant: 13),
            iconView.centerXAnchor.constraint(equalTo: iconBox.centerXAnchor),
            iconView.centerYAnchor.constraint(equalTo: iconBox.centerYAnchor),

            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: RX.Space.s2),
            row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -RX.Space.s2),
            row.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self)
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with _: NSEvent) {
        isHovered = true
        updateHover()
    }

    override func mouseExited(with _: NSEvent) {
        isHovered = false
        updateHover()
    }

    private func updateHover() {
        let active = isHovered && isRowEnabled
        layer?.backgroundColor = active ? RXNativeColor.rowHover.cgColor : NSColor.clear.cgColor
        playIcon.alphaValue = active ? 1 : 0
    }

    func configure(snippet: RDSnippet, enabled: Bool) {
        isRowEnabled = enabled
        let command = snippet.code.trimmingCharacters(in: .whitespacesAndNewlines)
        let firstLine = command.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        iconView.image = NSImage(systemSymbolName: snippet.getSFAvatar(), accessibilityDescription: nil)
        nameLabel.stringValue = snippet.name.isEmpty ? String(localized: "Untitled") : snippet.name
        cmdLabel.stringValue = firstLine
        alphaValue = enabled ? 1 : 0.6
        toolTip = enabled ? command : String(localized: "Reconnect to run \(snippet.name)")
        updateHover()
    }
}
