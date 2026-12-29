//
//  PickerSheets.swift
//  Tamio (macOS)
//
//  Pure AppKit server picker (Open Terminals, Run snippet, Port Forward) and
//  identity picker sheets. Thin SwiftUI wrappers remain for existing callers.
//

import AppKit
import Combine
import SwiftUI
import TamioDesign
import TamioModule

struct ServerPickerSheet: View {
    let title: LocalizedStringKey
    let lead: LocalizedStringKey?
    let confirmTitle: LocalizedStringKey
    let allowsMany: Bool
    let initialSelection: Set<RDMachine.ID>
    let onComplete: ([RDMachine.ID]?) -> Void

    init(
        title: LocalizedStringKey,
        lead: LocalizedStringKey?,
        confirmTitle: LocalizedStringKey,
        allowsMany: Bool,
        initialSelection: Set<RDMachine.ID> = [],
        onComplete: @escaping ([RDMachine.ID]?) -> Void
    ) {
        self.title = title
        self.lead = lead
        self.confirmTitle = confirmTitle
        self.allowsMany = allowsMany
        self.initialSelection = initialSelection
        self.onComplete = onComplete
    }

    var body: some View {
        ServerPickerBridge(
            title: title,
            lead: lead,
            confirmTitle: confirmTitle,
            allowsMany: allowsMany,
            initialSelection: initialSelection,
            onComplete: onComplete
        )
        .frame(width: 520, height: 430)
    }
}

private struct ServerPickerBridge: NSViewControllerRepresentable {
    let title: LocalizedStringKey
    let lead: LocalizedStringKey?
    let confirmTitle: LocalizedStringKey
    let allowsMany: Bool
    let initialSelection: Set<RDMachine.ID>
    let onComplete: ([RDMachine.ID]?) -> Void

    func makeNSViewController(context _: Context) -> ServerPickerViewController {
        ServerPickerViewController(
            title: Self.localizedString(title),
            lead: lead.map(Self.localizedString),
            confirmTitle: Self.localizedString(confirmTitle),
            allowsMany: allowsMany,
            initialSelection: initialSelection,
            onComplete: onComplete
        )
    }

    private static func localizedString(_ key: LocalizedStringKey) -> String {
        let mirror = Mirror(reflecting: key)
        guard let rawKey = mirror.children.first(where: { $0.label == "key" })?.value as? String else {
            return String(describing: key)
        }
        return NSLocalizedString(rawKey, comment: "")
    }

    func updateNSViewController(_: ServerPickerViewController, context _: Context) {}
}

struct IdentityPickerSheet: View {
    let onComplete: (RDIdentity.ID?) -> Void

    var body: some View {
        IdentityPickerBridge(onComplete: onComplete)
            .frame(width: 460, height: 370)
    }
}

private struct IdentityPickerBridge: NSViewControllerRepresentable {
    let onComplete: (RDIdentity.ID?) -> Void

    func makeNSViewController(context _: Context) -> IdentityPickerViewController {
        IdentityPickerViewController(onComplete: onComplete)
    }

    func updateNSViewController(_: IdentityPickerViewController, context _: Context) {}
}

// MARK: - Pure AppKit Server Picker

@MainActor
final class ServerPickerViewController: NSViewController, NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate {
    private let store = TamioStore.shared
    private var cancellables = Set<AnyCancellable>()

    private let titleText: String
    private let leadText: String?
    private let confirmTitleText: String
    private let allowsMany: Bool
    private let onComplete: ([RDMachine.ID]?) -> Void

    private var selection: Set<RDMachine.ID>
    private var searchText = ""
    private var filteredMachines: [RDMachine] = []

    private let searchField = NSSearchField()
    private let selectAllBtn = RXNativeButton(title: "", style: .secondary, size: .small)
    private let tableView = NSTableView()
    private let countLabel = NSTextField(labelWithString: "")
    private let confirmBtn = RXNativeButton(title: "", style: .primary)
    private let emptyLabel = NSTextField(labelWithString: "")

    init(
        title: String,
        lead: String?,
        confirmTitle: String,
        allowsMany: Bool,
        initialSelection: Set<RDMachine.ID> = [],
        onComplete: @escaping ([RDMachine.ID]?) -> Void
    ) {
        titleText = title
        leadText = lead
        confirmTitleText = confirmTitle
        self.allowsMany = allowsMany
        selection = initialSelection
        self.onComplete = onComplete
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func loadView() {
        view = NSView(frame: NSRect(x: 0, y: 0, width: 520, height: 430))
        setupUI()
        store.$machineGroup
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.reloadData() }
            .store(in: &cancellables)
        reloadData()
    }

    private func setupUI() {
        let titleLbl = NSTextField(labelWithString: titleText)
        titleLbl.font = RXNativeFont.sheetTitle
        titleLbl.textColor = RXNativeColor.ink

        let headerStack = NSStackView(views: [titleLbl])
        headerStack.orientation = .vertical
        headerStack.alignment = .leading
        headerStack.spacing = 4

        if let leadText, !leadText.isEmpty {
            let leadLbl = NSTextField(wrappingLabelWithString: leadText)
            leadLbl.font = RXNativeFont.body
            leadLbl.textColor = RXNativeColor.inkSecondary
            headerStack.addArrangedSubview(leadLbl)
        }

        searchField.placeholderString = String(localized: "Search servers")
        searchField.delegate = self
        selectAllBtn.target = self
        selectAllBtn.action = #selector(onToggleSelectAll)
        selectAllBtn.isHidden = !allowsMany

        let searchRow = NSStackView(views: [searchField, selectAllBtn])
        searchRow.orientation = .horizontal
        searchRow.spacing = 8

        let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("machine"))
        col.resizingMask = .autoresizingMask
        tableView.addTableColumn(col)
        tableView.headerView = nil
        tableView.rowHeight = 44
        tableView.dataSource = self
        tableView.delegate = self
        tableView.target = self
        tableView.action = #selector(onRowClicked)

        let card = RXNativeCardView()
        card.cornerRadius = 10
        let scroll = NSScrollView()
        scroll.documentView = tableView
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(scroll)

        emptyLabel.font = RXNativeFont.body
        emptyLabel.textColor = RXNativeColor.inkSecondary
        emptyLabel.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(emptyLabel)

        NSLayoutConstraint.activate([
            scroll.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 6),
            scroll.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -6),
            scroll.topAnchor.constraint(equalTo: card.topAnchor, constant: 6),
            scroll.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -6),
            emptyLabel.centerXAnchor.constraint(equalTo: card.centerXAnchor),
            emptyLabel.centerYAnchor.constraint(equalTo: card.centerYAnchor),
            card.heightAnchor.constraint(equalToConstant: 290),
        ])

        countLabel.font = RXNativeFont.body
        countLabel.textColor = RXNativeColor.inkSecondary
        countLabel.isHidden = !allowsMany

        let cancelBtn = RXNativeButton(title: String(localized: "Cancel"), style: .secondary, target: self, action: #selector(onCancel))
        cancelBtn.keyEquivalent = "\u{1b}"
        confirmBtn.title = confirmTitleText
        confirmBtn.target = self
        confirmBtn.action = #selector(onConfirm)
        confirmBtn.keyEquivalent = "\r"

        let footer = NSStackView(views: [countLabel, NSView(), cancelBtn, confirmBtn])
        footer.orientation = .horizontal
        footer.spacing = 8

        let rootStack = NSStackView(views: [headerStack, searchRow, card, footer])
        rootStack.orientation = .vertical
        rootStack.alignment = .leading
        rootStack.spacing = 12
        rootStack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(rootStack)

        NSLayoutConstraint.activate([
            rootStack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 20),
            rootStack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -20),
            rootStack.topAnchor.constraint(equalTo: view.topAnchor, constant: 18),
            rootStack.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -16),
            headerStack.widthAnchor.constraint(equalTo: rootStack.widthAnchor),
            searchRow.widthAnchor.constraint(equalTo: rootStack.widthAnchor),
            card.widthAnchor.constraint(equalTo: rootStack.widthAnchor),
            footer.widthAnchor.constraint(equalTo: rootStack.widthAnchor),
        ])
    }

    private func reloadData() {
        let all = store.machineGroup.machines.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        let key = searchText.trimmingCharacters(in: .whitespaces)
        filteredMachines = key.isEmpty ? all : all.filter { $0.isQualifiedForSearch(text: key) }

        emptyLabel.isHidden = !filteredMachines.isEmpty
        emptyLabel.stringValue = all.isEmpty ? String(localized: "No servers yet") : String(localized: "No matches")
        tableView.reloadData()
        updateFooterState()
    }

    private var allFilteredSelected: Bool {
        !filteredMachines.isEmpty && filteredMachines.allSatisfy { selection.contains($0.id) }
    }

    private func updateFooterState() {
        selectAllBtn.isEnabled = !filteredMachines.isEmpty
        selectAllBtn.title = allFilteredSelected ? String(localized: "Deselect All") : String(localized: "Select All")
        countLabel.stringValue = selection.count == 1
            ? String(localized: "1 selected")
            : String(localized: "\(selection.count) selected")
        confirmBtn.isEnabled = !selection.isEmpty
    }

    func numberOfRows(in _: NSTableView) -> Int { filteredMachines.count }

    func tableView(_: NSTableView, viewFor _: NSTableColumn?, row: Int) -> NSView? {
        guard row >= 0, row < filteredMachines.count else { return nil }
        let machine = filteredMachines[row]
        let isSelected = selection.contains(machine.id)

        let cell = NSView()
        let symbol = allowsMany
            ? (isSelected ? "checkmark.square.fill" : "square")
            : (isSelected ? "largecircle.fill.circle" : "circle")
        let icon = NSImageView(image: NSImage(systemSymbolName: symbol, accessibilityDescription: nil) ?? NSImage())
        icon.contentTintColor = isSelected ? RXNativeColor.accent : RXNativeColor.controlBorder
        icon.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            icon.widthAnchor.constraint(equalToConstant: 16),
            icon.heightAnchor.constraint(equalToConstant: 16),
        ])

        let name = NSTextField(labelWithString: store.machineRedacted == .all ? "••••" : machine.name)
        name.font = RXNativeFont.body
        name.textColor = RXNativeColor.ink

        let addr = NSTextField(labelWithString: store.machineRedacted != .none ? "••••:••" : "\(machine.remoteAddress):\(machine.remotePort)")
        addr.font = RXNativeFont.mono
        addr.textColor = RXNativeColor.inkSecondary

        let textStack = NSStackView(views: [name, addr])
        textStack.orientation = .vertical
        textStack.alignment = .leading
        textStack.spacing = 1

        let tag = NSTextField(labelWithString: machine.group)
        tag.font = RXNativeFont.caption
        tag.textColor = RXNativeColor.inkTertiary
        tag.isHidden = machine.group.isEmpty

        let rowStack = NSStackView(views: [icon, textStack, NSView(), tag])
        rowStack.orientation = .horizontal
        rowStack.alignment = .centerY
        rowStack.spacing = 10
        rowStack.translatesAutoresizingMaskIntoConstraints = false
        cell.addSubview(rowStack)

        NSLayoutConstraint.activate([
            rowStack.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 8),
            rowStack.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -8),
            rowStack.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
        ])
        return cell
    }

    func controlTextDidChange(_ obj: Notification) {
        guard let field = obj.object as? NSSearchField, field === searchField else { return }
        searchText = field.stringValue
        reloadData()
    }

    @objc private func onRowClicked() {
        let row = tableView.clickedRow
        guard row >= 0, row < filteredMachines.count else { return }
        let id = filteredMachines[row].id
        if allowsMany {
            if selection.contains(id) { selection.remove(id) } else { selection.insert(id) }
        } else {
            selection = [id]
        }
        tableView.reloadData()
        updateFooterState()
    }

    @objc private func onToggleSelectAll() {
        if allFilteredSelected {
            selection.subtract(filteredMachines.map(\.id))
        } else {
            selection.formUnion(filteredMachines.map(\.id))
        }
        tableView.reloadData()
        updateFooterState()
    }

    @objc private func onCancel() { onComplete(nil) }

    @objc private func onConfirm() {
        onComplete(store.machineGroup.machines.map(\.id).filter { selection.contains($0) })
    }
}

// MARK: - Pure AppKit Identity Picker

@MainActor
final class IdentityPickerViewController: NSViewController, NSTableViewDataSource, NSTableViewDelegate {
    private let store = TamioStore.shared
    private var cancellables = Set<AnyCancellable>()
    private let onComplete: (RDIdentity.ID?) -> Void

    private var identities: [RDIdentity] = []
    private var selection: RDIdentity.ID?

    private let tableView = NSTableView()
    private let emptyLabel = NSTextField(labelWithString: String(localized: "No identities yet"))
    private let chooseBtn = RXNativeButton(title: String(localized: "Choose"), style: .primary)

    init(onComplete: @escaping (RDIdentity.ID?) -> Void) {
        self.onComplete = onComplete
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func loadView() {
        view = NSView(frame: NSRect(x: 0, y: 0, width: 460, height: 370))
        setupUI()
        store.$identityGroup
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.reloadData() }
            .store(in: &cancellables)
        reloadData()
    }

    private func setupUI() {
        let titleLbl = NSTextField(labelWithString: String(localized: "Choose Identity"))
        titleLbl.font = RXNativeFont.sheetTitle
        titleLbl.textColor = RXNativeColor.ink

        let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("identity"))
        col.resizingMask = .autoresizingMask
        tableView.addTableColumn(col)
        tableView.headerView = nil
        tableView.rowHeight = 44
        tableView.dataSource = self
        tableView.delegate = self
        tableView.target = self
        tableView.action = #selector(onRowClicked)

        let card = RXNativeCardView()
        card.cornerRadius = 10
        let scroll = NSScrollView()
        scroll.documentView = tableView
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(scroll)

        emptyLabel.font = RXNativeFont.body
        emptyLabel.textColor = RXNativeColor.inkSecondary
        emptyLabel.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(emptyLabel)

        NSLayoutConstraint.activate([
            scroll.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 6),
            scroll.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -6),
            scroll.topAnchor.constraint(equalTo: card.topAnchor, constant: 6),
            scroll.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -6),
            emptyLabel.centerXAnchor.constraint(equalTo: card.centerXAnchor),
            emptyLabel.centerYAnchor.constraint(equalTo: card.centerYAnchor),
            card.heightAnchor.constraint(equalToConstant: 260),
        ])

        let newBtn = RXNativeButton(title: String(localized: "New Identity"), style: .tonal, systemImage: "plus", target: self, action: #selector(onNewIdentity))
        let cancelBtn = RXNativeButton(title: String(localized: "Cancel"), style: .secondary, target: self, action: #selector(onCancel))
        cancelBtn.keyEquivalent = "\u{1b}"
        chooseBtn.target = self
        chooseBtn.action = #selector(onConfirm)
        chooseBtn.keyEquivalent = "\r"

        let footer = NSStackView(views: [newBtn, NSView(), cancelBtn, chooseBtn])
        footer.orientation = .horizontal
        footer.spacing = 8

        let stack = NSStackView(views: [titleLbl, card, footer])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)

        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -20),
            stack.topAnchor.constraint(equalTo: view.topAnchor, constant: 18),
            stack.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -16),
            card.widthAnchor.constraint(equalTo: stack.widthAnchor),
            footer.widthAnchor.constraint(equalTo: stack.widthAnchor),
        ])
    }

    private func reloadData() {
        identities = store.identityGroup.shared
        emptyLabel.isHidden = !identities.isEmpty
        chooseBtn.isEnabled = (selection != nil)
        tableView.reloadData()
    }

    func numberOfRows(in _: NSTableView) -> Int { identities.count }

    func tableView(_: NSTableView, viewFor _: NSTableColumn?, row: Int) -> NSView? {
        guard row >= 0, row < identities.count else { return nil }
        let identity = identities[row]
        let isSelected = (selection == identity.id)

        let cell = NSView()
        let icon = NSImageView(image: NSImage(systemSymbolName: isSelected ? "largecircle.fill.circle" : "circle", accessibilityDescription: nil) ?? NSImage())
        icon.contentTintColor = isSelected ? RXNativeColor.accent : RXNativeColor.controlBorder
        icon.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            icon.widthAnchor.constraint(equalToConstant: 16),
            icon.heightAnchor.constraint(equalToConstant: 16),
        ])

        let name = NSTextField(labelWithString: identity.displayName)
        name.font = RXNativeFont.body
        name.textColor = RXNativeColor.ink
        let desc = NSTextField(labelWithString: identity.authDescription)
        desc.font = RXNativeFont.help
        desc.textColor = RXNativeColor.inkSecondary

        let textStack = NSStackView(views: [name, desc])
        textStack.orientation = .vertical
        textStack.alignment = .leading
        textStack.spacing = 1

        let tag = NSTextField(labelWithString: identity.group)
        tag.font = RXNativeFont.caption
        tag.textColor = RXNativeColor.inkTertiary
        tag.isHidden = identity.group.isEmpty

        let rowStack = NSStackView(views: [icon, textStack, NSView(), tag])
        rowStack.orientation = .horizontal
        rowStack.alignment = .centerY
        rowStack.spacing = 10
        rowStack.translatesAutoresizingMaskIntoConstraints = false
        cell.addSubview(rowStack)

        NSLayoutConstraint.activate([
            rowStack.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 8),
            rowStack.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -8),
            rowStack.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
        ])
        return cell
    }

    @objc private func onRowClicked() {
        let row = tableView.clickedRow
        guard row >= 0, row < identities.count else { return }
        selection = identities[row].id
        chooseBtn.isEnabled = true
        tableView.reloadData()
    }

    @objc private func onNewIdentity() {
        weak var vc: IdentityEditorSheetVC?
        let sheet = IdentityEditorSheetVC { [weak self] created in
            guard let self else { return }
            if let vc { self.dismiss(vc) }
            if let created {
                self.selection = created
                self.reloadData()
            }
        }
        vc = sheet
        presentAsSheet(sheet)
    }

    @objc private func onCancel() { onComplete(nil) }
    @objc private func onConfirm() { onComplete(selection) }
}
