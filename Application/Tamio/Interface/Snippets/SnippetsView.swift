//
//  SnippetsView.swift
//  Tamio (macOS)
//
//  Pure AppKit Snippets page:
//  - Header with page title, native `NSSearchField`, New Snippet button, and group tabs
//  - Responsive AppKit card grid (`RXNativeCardView`) with SF Symbol, group badge,
//    comment, terminal-styled command preview, Run / Edit buttons, and `NSMenu`
//  Only a thin `NSViewControllerRepresentable` bridge remains for `MainView.swift`.
//

import AppKit
import Combine
import MachineStatusView
import SwiftUI
import TamioDesign
import TamioModule

struct SnippetsView: View {
    var body: some View {
        SnippetsViewBridge()
            .ignoresSafeArea(edges: [.bottom, .horizontal])
    }
}

private struct SnippetsViewBridge: NSViewControllerRepresentable {
    func makeNSViewController(context _: Context) -> SnippetsViewController {
        SnippetsViewController()
    }

    func updateNSViewController(_: SnippetsViewController, context _: Context) {}
}

enum SnippetActions {
    @MainActor
    static func run(_ id: RDSnippet.ID) {
        let snippet = TamioStore.shared.snippetGroup[id]
        guard !snippet.code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            Dialogs.presentError(with: String(localized: "This snippet has no command to run."))
            return
        }
        ServerPickerPanel.present(
            title: "Run \(snippet.name)",
            lead: "Servers need an identity set.",
            confirmTitle: "Run",
            allowsMany: true
        ) { machines in
            onMainThread(delay: 0.3) {
                SheetPresenter.present { dismiss in
                    BatchRunSheet(snippet: snippet, machines: machines, close: dismiss)
                }
            }
        }
    }

    static func duplicate(_ id: RDSnippet.ID) {
        var copy = TamioStore.shared.snippetGroup[id]
        copy.id = UUID()
        copy.name += " copy"
        TamioStore.shared.snippetGroup.insert(copy)
    }

    static func delete(_ id: RDSnippet.ID) {
        let snippet = TamioStore.shared.snippetGroup[id]
        Dialogs.requiresConfirmation(
            message: snippet.name.isEmpty ? String(localized: "Delete this snippet?") : String(localized: "Delete \(snippet.name)?"),
            confirmTitle: String(localized: "Delete"),
            destructive: true
        ) { confirmed in
            if confirmed { TamioStore.shared.snippetGroup.delete(id) }
        }
    }
}

// MARK: - Pure AppKit View Controller

@MainActor
final class SnippetsViewController: NSViewController, NSSearchFieldDelegate, NSMenuDelegate {
    private let store = TamioStore.shared
    private var cancellables = Set<AnyCancellable>()

    private var groupFilter: String?
    private var searchText = ""
    private var filteredSnippets: [RDSnippet] = []
    private var groupNames: [String] = []
    private var lastColumns = 0
    private var lastRenderedIDs: [RDSnippet.ID] = []
    private var cardCache: [RDSnippet.ID: SnippetCardNSView] = [:]

    private let titleLabel = NSTextField(labelWithString: String(localized: "Snippets"))
    private let searchField = NSSearchField()
    private let newButton = RXNativeButton(title: String(localized: "New Snippet"), style: .primary, systemImage: "plus")
    private let groupPicker = RXMailCategoryPickerView(compact: true, scrollEnabled: true)
    private var groupPickerWidth: NSLayoutConstraint?

    private let scrollView = NSScrollView()
    private let gridContainer = NSView()
    private let emptyCard = RXNativeCardView()
    private let emptyTitle = NSTextField(labelWithString: "")
    private let emptyAction = RXNativeButton(title: String(localized: "New Snippet"), style: .primary, systemImage: "plus")
    private let cardContextMenu = NSMenu()
    private var contextSnippetID: RDSnippet.ID?

    override func loadView() {
        let root = NSView()
        root.wantsLayer = true
        view = root
        setupUI()
        bindData()
        reloadData()
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        updateColors()
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        let cols = columnCount(for: scrollView.bounds.width)
        if cols != lastColumns {
            rebuildGrid()
        }
    }

    private func setupUI() {
        titleLabel.font = RXNativeFont.pageTitle
        titleLabel.textColor = RXNativeColor.ink

        searchField.placeholderString = String(localized: "Search snippets")
        searchField.delegate = self
        searchField.translatesAutoresizingMaskIntoConstraints = false
        searchField.widthAnchor.constraint(equalToConstant: 210).isActive = true

        newButton.keyEquivalent = "n"
        newButton.keyEquivalentModifierMask = [.command]
        newButton.target = self
        newButton.action = #selector(onNewSnippet)

        groupPicker.onSelect = { [weak self] id in
            guard let self else { return }
            self.groupFilter = id == "__all__" ? nil : id
            self.reloadData(animatedPicker: true)
        }
        groupPicker.isHidden = true
        groupPicker.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        groupPicker.translatesAutoresizingMaskIntoConstraints = false
        let gw = groupPicker.widthAnchor.constraint(equalToConstant: 0)
        gw.priority = .defaultHigh
        gw.isActive = true
        groupPickerWidth = gw

        titleLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        searchField.setContentCompressionResistancePriority(.required, for: .horizontal)
        newButton.setContentCompressionResistancePriority(.required, for: .horizontal)

        let header = NSStackView(views: [titleLabel, groupPicker, NSView(), searchField, newButton])
        header.orientation = .horizontal
        header.alignment = .centerY
        header.spacing = 12
        header.translatesAutoresizingMaskIntoConstraints = false

        gridContainer.translatesAutoresizingMaskIntoConstraints = false
        let flippedDoc = FlippedDocumentView()
        flippedDoc.translatesAutoresizingMaskIntoConstraints = false
        flippedDoc.addSubview(gridContainer)

        scrollView.documentView = flippedDoc
        scrollView.hasVerticalScroller = true
        scrollView.drawsBackground = false
        scrollView.translatesAutoresizingMaskIntoConstraints = false

        emptyCard.translatesAutoresizingMaskIntoConstraints = false
        setupEmptyState()

        cardContextMenu.delegate = self

        view.addSubview(header)
        view.addSubview(scrollView)
        view.addSubview(emptyCard)

        NSLayoutConstraint.activate([
            header.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 20),
            header.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -20),
            header.topAnchor.constraint(equalTo: view.topAnchor, constant: 20),

            scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 20),
            scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -20),
            scrollView.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 14),
            scrollView.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -20),

            flippedDoc.leadingAnchor.constraint(equalTo: scrollView.contentView.leadingAnchor),
            flippedDoc.trailingAnchor.constraint(equalTo: scrollView.contentView.trailingAnchor),
            flippedDoc.topAnchor.constraint(equalTo: scrollView.contentView.topAnchor),

            gridContainer.leadingAnchor.constraint(equalTo: flippedDoc.leadingAnchor),
            gridContainer.trailingAnchor.constraint(equalTo: flippedDoc.trailingAnchor),
            gridContainer.topAnchor.constraint(equalTo: flippedDoc.topAnchor),
            gridContainer.bottomAnchor.constraint(equalTo: flippedDoc.bottomAnchor, constant: -16),

            emptyCard.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 20),
            emptyCard.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -20),
            emptyCard.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 14),
            emptyCard.heightAnchor.constraint(equalToConstant: 200),
        ])
    }

    private func setupEmptyState() {
        emptyTitle.font = RXNativeFont.bodyStrong
        emptyTitle.textColor = RXNativeColor.inkSecondary
        emptyAction.target = self
        emptyAction.action = #selector(onNewSnippet)

        let stack = NSStackView(views: [emptyTitle, emptyAction])
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        emptyCard.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: emptyCard.centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: emptyCard.centerYAnchor),
        ])
    }

    private func updateColors() {
        view.layer?.backgroundColor = NSColor.clear.cgColor
        emptyCard.updateColors()
    }

    private func bindData() {
        store.$snippetGroup
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.reloadData() }
            .store(in: &cancellables)
    }

    private func reloadData(animatedPicker: Bool = false) {
        let all = store.snippetGroup.snippets
        let names = Set(all.map(\.group)).filter { !$0.isEmpty }.sorted()
        if names != groupNames {
            groupNames = names
            if let groupFilter, !names.contains(groupFilter) {
                self.groupFilter = nil
            }
        }
        groupPicker.isHidden = names.isEmpty
        if !names.isEmpty {
            let counts = Dictionary(grouping: all, by: \.group).mapValues(\.count)
            var items: [RXMailPickerItem] = [
                RXMailPickerItem(
                    id: "__all__",
                    title: String(localized: "All"),
                    systemImage: "tray.full.fill",
                    tint: .systemBlue,
                    badge: "\(all.count)",
                    showsTitleWhenUnselected: true
                ),
            ]
            for name in names {
                items.append(RXMailPickerItem(
                    id: name,
                    title: name,
                    systemImage: "folder.fill",
                    tint: .systemIndigo,
                    badge: "\(counts[name] ?? 0)",
                    showsTitleWhenUnselected: true
                ))
            }
            groupPicker.configure(items: items, selectedID: groupFilter ?? "__all__", animated: animatedPicker)
            groupPickerWidth?.constant = groupPicker.preferredSize.width
        } else {
            groupPickerWidth?.constant = 0
        }

        var result = all
        if let groupFilter {
            result = result.filter { $0.group == groupFilter }
        }
        if !searchText.isEmpty {
            result = result.filter { $0.isQualifiedForSearch(text: searchText) }
        }
        filteredSnippets = result.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }

        let empty = filteredSnippets.isEmpty
        scrollView.isHidden = empty
        emptyCard.isHidden = !empty
        if all.isEmpty {
            emptyTitle.stringValue = String(localized: "No snippets yet")
            emptyAction.isHidden = false
        } else if empty {
            emptyTitle.stringValue = String(localized: "No matches")
            emptyAction.isHidden = true
        }

        rebuildGrid()
    }

    private func columnCount(for width: CGFloat) -> Int {
        max(1, Int((max(width, 280) + 12) / 292))
    }

    private func rebuildGrid() {
        guard !filteredSnippets.isEmpty else {
            gridContainer.subviews.forEach { $0.removeFromSuperview() }
            lastRenderedIDs = []
            lastColumns = 0
            return
        }

        let liveIDs = Set(store.snippetGroup.snippets.map(\.id))
        for id in cardCache.keys where !liveIDs.contains(id) {
            cardCache.removeValue(forKey: id)
        }

        let cols = columnCount(for: scrollView.bounds.width)
        let ids = filteredSnippets.map(\.id)
        if cols == lastColumns && ids == lastRenderedIDs {
            for snippet in filteredSnippets {
                cardCache[snippet.id]?.configure(snippet: snippet)
            }
            return
        }

        lastColumns = cols
        lastRenderedIDs = ids

        for card in cardCache.values { card.removeFromSuperview() }
        gridContainer.subviews.forEach { $0.removeFromSuperview() }

        let rowsStack = NSStackView()
        rowsStack.orientation = .vertical
        rowsStack.alignment = .leading
        rowsStack.spacing = 12
        rowsStack.translatesAutoresizingMaskIntoConstraints = false
        gridContainer.addSubview(rowsStack)

        NSLayoutConstraint.activate([
            rowsStack.leadingAnchor.constraint(equalTo: gridContainer.leadingAnchor),
            rowsStack.trailingAnchor.constraint(equalTo: gridContainer.trailingAnchor),
            rowsStack.topAnchor.constraint(equalTo: gridContainer.topAnchor),
            rowsStack.bottomAnchor.constraint(equalTo: gridContainer.bottomAnchor),
        ])

        var index = 0
        while index < filteredSnippets.count {
            let row = NSStackView()
            row.orientation = .horizontal
            row.alignment = .top
            row.distribution = .fillEqually
            row.spacing = 12
            row.translatesAutoresizingMaskIntoConstraints = false

            for col in 0 ..< cols {
                if index + col < filteredSnippets.count {
                    let snippet = filteredSnippets[index + col]
                    let tile: SnippetCardNSView
                    if let cached = cardCache[snippet.id] {
                        tile = cached
                        tile.configure(snippet: snippet)
                    } else {
                        tile = SnippetCardNSView(snippet: snippet)
                        tile.onRun = { id in SnippetActions.run(id) }
                        tile.onEdit = { [weak self] id in self?.presentEditor(for: id) }
                        tile.onContext = { [weak self] id, event, target in
                            guard let self else { return }
                            self.contextSnippetID = id
                            NSMenu.popUpContextMenu(self.cardContextMenu, with: event, for: target)
                        }
                        cardCache[snippet.id] = tile
                    }
                    row.addArrangedSubview(tile)
                } else {
                    row.addArrangedSubview(NSView())
                }
            }

            rowsStack.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: rowsStack.widthAnchor).isActive = true
            index += cols
        }
    }

    func controlTextDidChange(_ obj: Notification) {
        guard let field = obj.object as? NSSearchField, field === searchField else { return }
        searchText = field.stringValue
        reloadData()
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        guard let id = contextSnippetID else { return }
        let items: [(String, Selector)] = [
            (String(localized: "Run…"), #selector(onContextRun)),
            (String(localized: "Edit…"), #selector(onContextEdit)),
            (String(localized: "Duplicate"), #selector(onContextDuplicate)),
            (String(localized: "Copy Command"), #selector(onContextCopy)),
        ]
        for (title, sel) in items {
            let item = NSMenuItem(title: title, action: sel, keyEquivalent: "")
            item.target = self
            item.representedObject = id
            menu.addItem(item)
        }
        menu.addItem(.separator())
        let del = NSMenuItem(title: String(localized: "Delete…"), action: #selector(onContextDelete), keyEquivalent: "")
        del.target = self
        del.representedObject = id
        menu.addItem(del)
    }

    @objc private func onNewSnippet() { presentEditor(for: nil) }

    @objc private func onContextRun(_ sender: NSMenuItem) {
        if let id = sender.representedObject as? RDSnippet.ID { SnippetActions.run(id) }
    }

    @objc private func onContextEdit(_ sender: NSMenuItem) {
        if let id = sender.representedObject as? RDSnippet.ID { presentEditor(for: id) }
    }

    @objc private func onContextDuplicate(_ sender: NSMenuItem) {
        if let id = sender.representedObject as? RDSnippet.ID { SnippetActions.duplicate(id) }
    }

    @objc private func onContextCopy(_ sender: NSMenuItem) {
        if let id = sender.representedObject as? RDSnippet.ID {
            Dialogs.sendPasteboard(str: store.snippetGroup[id].code)
        }
    }

    @objc private func onContextDelete(_ sender: NSMenuItem) {
        if let id = sender.representedObject as? RDSnippet.ID { SnippetActions.delete(id) }
    }

    private func presentEditor(for snippetID: RDSnippet.ID?) {
        presentAsSheet(SnippetEditorViewController(snippetID: snippetID))
    }
}

private final class FlippedDocumentView: NSView {
    override var isFlipped: Bool { true }
}

// MARK: - AppKit Snippet Card

@MainActor
private final class SnippetCardNSView: RXNativeCardView {
    let snippetID: RDSnippet.ID
    var onRun: ((RDSnippet.ID) -> Void)?
    var onEdit: ((RDSnippet.ID) -> Void)?
    var onContext: ((RDSnippet.ID, NSEvent, NSView) -> Void)?

    private let icon = NSImageView()
    private let nameLabel = NSTextField(labelWithString: "")
    private let groupLbl = NSTextField(labelWithString: "")
    private let codeLabel = NSTextField(wrappingLabelWithString: "")
    private let commentLabel = NSTextField(wrappingLabelWithString: "")

    init(snippet: RDSnippet) {
        snippetID = snippet.id
        super.init(frame: .zero)
        cornerRadius = 14

        icon.contentTintColor = RXNativeColor.accent
        icon.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            icon.widthAnchor.constraint(equalToConstant: 20),
            icon.heightAnchor.constraint(equalToConstant: 20),
        ])

        nameLabel.font = RXNativeFont.bodyStrong
        nameLabel.textColor = RXNativeColor.ink
        nameLabel.lineBreakMode = .byTruncatingTail

        groupLbl.font = RXNativeFont.caption
        groupLbl.textColor = RXNativeColor.inkTertiary

        let header = NSStackView(views: [icon, nameLabel, NSView(), groupLbl])
        header.orientation = .horizontal
        header.alignment = .centerY
        header.spacing = 8

        let codeBox = NSView()
        codeBox.wantsLayer = true
        codeBox.layer?.cornerRadius = 8
        codeBox.layer?.backgroundColor = NSColor(srgbRed: 0.086, green: 0.090, blue: 0.102, alpha: 1).cgColor
        codeBox.translatesAutoresizingMaskIntoConstraints = false

        codeLabel.font = RXNativeFont.mono
        codeLabel.textColor = NSColor(srgbRed: 0.902, green: 0.906, blue: 0.918, alpha: 1)
        codeLabel.maximumNumberOfLines = 3
        codeLabel.translatesAutoresizingMaskIntoConstraints = false
        codeBox.addSubview(codeLabel)

        NSLayoutConstraint.activate([
            codeLabel.leadingAnchor.constraint(equalTo: codeBox.leadingAnchor, constant: 10),
            codeLabel.trailingAnchor.constraint(equalTo: codeBox.trailingAnchor, constant: -10),
            codeLabel.topAnchor.constraint(equalTo: codeBox.topAnchor, constant: 8),
            codeLabel.bottomAnchor.constraint(equalTo: codeBox.bottomAnchor, constant: -8),
        ])

        commentLabel.font = RXNativeFont.help
        commentLabel.textColor = RXNativeColor.inkSecondary
        commentLabel.maximumNumberOfLines = 2

        let editBtn = RXNativeButton(title: String(localized: "Edit"), style: .secondary, size: .small, target: self, action: #selector(onEditTapped))

        let runBtn = RXNativeButton(title: String(localized: "Run…"), style: .primary, size: .small, systemImage: "play.fill", target: self, action: #selector(onRunTapped))

        let footer = NSStackView(views: [NSView(), editBtn, runBtn])
        footer.orientation = .horizontal
        footer.spacing = 6

        let stack = NSStackView(views: [header, codeBox, commentLabel, footer])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)

        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 12),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -12),
            header.widthAnchor.constraint(equalTo: stack.widthAnchor),
            codeBox.widthAnchor.constraint(equalTo: stack.widthAnchor),
            footer.widthAnchor.constraint(equalTo: stack.widthAnchor),
        ])

        configure(snippet: snippet)
    }

    func configure(snippet: RDSnippet) {
        icon.image = NSImage(systemSymbolName: snippet.getSFAvatar(), accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 14, weight: .semibold))
        nameLabel.stringValue = snippet.name
        groupLbl.stringValue = snippet.group
        groupLbl.isHidden = snippet.group.isEmpty
        codeLabel.stringValue = snippet.code
            .split(separator: "\n", omittingEmptySubsequences: false)
            .prefix(3)
            .joined(separator: "\n")
        commentLabel.stringValue = snippet.comment
        commentLabel.isHidden = snippet.comment.isEmpty
    }

    override func rightMouseDown(with event: NSEvent) {
        onContext?(snippetID, event, self)
    }

    @objc private func onRunTapped() { onRun?(snippetID) }
    @objc private func onEditTapped() { onEdit?(snippetID) }
}
