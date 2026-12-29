//
//  IdentitiesView.swift
//  Tamio (macOS)
//
//  Identities grouped by group, with the editor beside the list. An identity
//  is a credential, a password or a key; the user it signs in as belongs to
//  each server.
//

import AppKit
import Combine
import MachineStatusView
import SwiftUI
import TamioDesign
import TamioModule

struct IdentitiesView: View {
    var body: some View {
        IdentitiesViewBridge()
            .ignoresSafeArea(edges: [.bottom, .horizontal])
    }
}

private struct IdentitiesViewBridge: NSViewControllerRepresentable {
    func makeNSViewController(context _: Context) -> IdentitiesViewController {
        IdentitiesViewController()
    }

    func updateNSViewController(_: IdentitiesViewController, context _: Context) {}
}

// MARK: - Pure AppKit Identities Page

@MainActor
final class IdentitiesViewController: NSViewController, NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate, NSMenuDelegate {
    private let store = TamioStore.shared
    private var cancellables = Set<AnyCancellable>()

    private var searchText = ""
    private var selection: RDIdentity.ID?

    private enum RowItem {
        case header(String)
        case identity(RDIdentity)
    }

    private var rows: [RowItem] = []

    private let titleLabel = NSTextField(labelWithString: String(localized: "Identities"))
    private let searchField = NSSearchField()
    private let newButton = RXNativeButton(title: String(localized: "New Key"), style: .primary, systemImage: "plus")

    private let listCard = RXNativeCardView()
    private let tableView = NSTableView()
    private let detailContainer = NSView()
    private let emptyAllCard = RXNativeCardView()
    private let splitStack = NSStackView()
    private var hostedDetailController: IdentityDetailVC?
    private var hostedDetailID: RDIdentity.ID?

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

    private func setupUI() {
        titleLabel.font = RXNativeFont.pageTitle
        titleLabel.textColor = RXNativeColor.ink

        searchField.placeholderString = String(localized: "Search identities")
        searchField.delegate = self
        searchField.translatesAutoresizingMaskIntoConstraints = false
        searchField.widthAnchor.constraint(equalToConstant: 210).isActive = true

        newButton.keyEquivalent = "n"
        newButton.keyEquivalentModifierMask = [.command]
        newButton.target = self
        newButton.action = #selector(onNewKey)

        let header = NSStackView(views: [titleLabel, NSView(), searchField, newButton])
        header.orientation = .horizontal
        header.alignment = .centerY
        header.spacing = 10
        header.translatesAutoresizingMaskIntoConstraints = false

        listCard.cornerRadius = 14
        listCard.translatesAutoresizingMaskIntoConstraints = false
        listCard.widthAnchor.constraint(equalToConstant: 300).isActive = true

        let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("identity"))
        col.resizingMask = .autoresizingMask
        tableView.addTableColumn(col)
        tableView.headerView = nil
        tableView.dataSource = self
        tableView.delegate = self
        tableView.style = .plain
        tableView.target = self
        tableView.action = #selector(onRowClicked)

        let menu = NSMenu()
        menu.delegate = self
        tableView.menu = menu

        let scroll = NSScrollView()
        scroll.documentView = tableView
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.translatesAutoresizingMaskIntoConstraints = false
        listCard.addSubview(scroll)

        NSLayoutConstraint.activate([
            scroll.leadingAnchor.constraint(equalTo: listCard.leadingAnchor, constant: 6),
            scroll.trailingAnchor.constraint(equalTo: listCard.trailingAnchor, constant: -6),
            scroll.topAnchor.constraint(equalTo: listCard.topAnchor, constant: 6),
            scroll.bottomAnchor.constraint(equalTo: listCard.bottomAnchor, constant: -6),
        ])

        detailContainer.translatesAutoresizingMaskIntoConstraints = false

        splitStack.orientation = .horizontal
        splitStack.alignment = .top
        splitStack.spacing = 14
        splitStack.translatesAutoresizingMaskIntoConstraints = false
        splitStack.addArrangedSubview(listCard)
        splitStack.addArrangedSubview(detailContainer)

        setupEmptyAllCard()

        view.addSubview(header)
        view.addSubview(splitStack)
        view.addSubview(emptyAllCard)

        NSLayoutConstraint.activate([
            header.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 20),
            header.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -20),
            header.topAnchor.constraint(equalTo: view.topAnchor, constant: 20),

            splitStack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 20),
            splitStack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -20),
            splitStack.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 14),
            splitStack.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -20),
            listCard.heightAnchor.constraint(equalTo: splitStack.heightAnchor),
            detailContainer.heightAnchor.constraint(equalTo: splitStack.heightAnchor),

            emptyAllCard.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 20),
            emptyAllCard.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -20),
            emptyAllCard.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 14),
            emptyAllCard.heightAnchor.constraint(equalToConstant: 220),
        ])
    }

    private func setupEmptyAllCard() {
        emptyAllCard.translatesAutoresizingMaskIntoConstraints = false
        let title = NSTextField(labelWithString: String(localized: "No identities yet"))
        title.font = RXNativeFont.bodyStrong
        title.textColor = RXNativeColor.inkSecondary
        let msg = NSTextField(labelWithString: String(localized: "SSH keys you can use on any server, as any user."))
        msg.font = RXNativeFont.help
        msg.textColor = RXNativeColor.inkTertiary
        let btn = RXNativeButton(title: String(localized: "New Key"), style: .primary, systemImage: "plus", target: self, action: #selector(onNewKey))
        let stack = NSStackView(views: [title, msg, btn])
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        emptyAllCard.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: emptyAllCard.centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: emptyAllCard.centerYAnchor),
        ])
    }

    private func updateColors() {
        view.layer?.backgroundColor = NSColor.clear.cgColor
        listCard.updateColors()
        emptyAllCard.updateColors()
    }

    private func bindData() {
        store.$identityGroup
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.reloadData() }
            .store(in: &cancellables)
    }

    private func reloadData() {
        let all = store.identityGroup.shared
        let key = searchText.trimmingCharacters(in: .whitespaces).lowercased()
        let filtered = key.isEmpty ? all : all.filter {
            $0.name.lowercased().contains(key)
                || $0.group.lowercased().contains(key)
                || $0.comment.lowercased().contains(key)
        }

        let groupNames = Set(filtered.map(\.group)).sorted { lhs, rhs in
            if lhs.isEmpty { return false }
            if rhs.isEmpty { return true }
            return lhs.localizedStandardCompare(rhs) == .orderedAscending
        }

        var built: [RowItem] = []
        for name in groupNames {
            if groupNames.count > 1 || !name.isEmpty {
                built.append(.header(name.isEmpty ? String(localized: "Ungrouped") : name))
            }
            let members = filtered
                .filter { $0.group == name }
                .sorted { $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending }
            for member in members {
                built.append(.identity(member))
            }
        }
        rows = built

        let emptyAll = all.isEmpty
        emptyAllCard.isHidden = !emptyAll
        splitStack.isHidden = emptyAll

        if let selection, !all.contains(where: { $0.id == selection }) {
            self.selection = nil
        }
        if selection == nil {
            selection = filtered.first?.id
        }

        tableView.reloadData()
        updateDetailHost()
    }

    private func updateDetailHost() {
        guard let selection, store.identityGroup.shared.contains(where: { $0.id == selection }) else {
            hostedDetailController?.view.removeFromSuperview()
            hostedDetailController = nil
            hostedDetailID = nil
            return
        }
        guard hostedDetailID != selection else { return }
        hostedDetailController?.saveIfDirty()
        hostedDetailController?.view.removeFromSuperview()
        hostedDetailController?.removeFromParent()
        let vc = IdentityDetailVC(identityID: selection)
        addChild(vc)
        vc.view.translatesAutoresizingMaskIntoConstraints = false
        detailContainer.addSubview(vc.view)
        NSLayoutConstraint.activate([
            vc.view.leadingAnchor.constraint(equalTo: detailContainer.leadingAnchor),
            vc.view.trailingAnchor.constraint(equalTo: detailContainer.trailingAnchor),
            vc.view.topAnchor.constraint(equalTo: detailContainer.topAnchor),
            vc.view.bottomAnchor.constraint(lessThanOrEqualTo: detailContainer.bottomAnchor),
        ])
        hostedDetailController = vc
        hostedDetailID = selection
    }

    // MARK: - NSTableViewDataSource / Delegate

    func numberOfRows(in _: NSTableView) -> Int { rows.count }

    func tableView(_: NSTableView, heightOfRow row: Int) -> CGFloat {
        guard row >= 0, row < rows.count else { return 24 }
        return switch rows[row] {
        case .header: 24
        case .identity: 46
        }
    }

    func tableView(_: NSTableView, isGroupRow row: Int) -> Bool {
        guard row >= 0, row < rows.count else { return false }
        if case .header = rows[row] { return true }
        return false
    }

    func tableView(_: NSTableView, viewFor _: NSTableColumn?, row: Int) -> NSView? {
        guard row >= 0, row < rows.count else { return nil }
        switch rows[row] {
        case let .header(title):
            let lbl = NSTextField(labelWithString: title.uppercased())
            lbl.font = .systemFont(ofSize: 10.5, weight: .semibold)
            lbl.textColor = RXNativeColor.inkTertiary
            return lbl
        case let .identity(identity):
            let isSelected = (selection == identity.id)
            let cell = NSView()
            cell.wantsLayer = true
            cell.layer?.cornerRadius = 8
            cell.layer?.backgroundColor = isSelected ? RXNativeColor.rowSelected.cgColor : NSColor.clear.cgColor

            let name = NSTextField(labelWithString: identity.displayName)
            name.font = RXNativeFont.bodyStrong
            name.textColor = RXNativeColor.ink
            name.lineBreakMode = .byTruncatingTail

            let desc = NSTextField(labelWithString: identity.authDescription)
            desc.font = RXNativeFont.help
            desc.textColor = RXNativeColor.inkSecondary
            desc.lineBreakMode = .byTruncatingTail

            let stack = NSStackView(views: [name, desc])
            stack.orientation = .vertical
            stack.alignment = .leading
            stack.spacing = 1
            stack.translatesAutoresizingMaskIntoConstraints = false
            cell.addSubview(stack)
            NSLayoutConstraint.activate([
                stack.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 10),
                stack.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -10),
                stack.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            ])
            return cell
        }
    }

    func controlTextDidChange(_ obj: Notification) {
        guard let field = obj.object as? NSSearchField, field === searchField else { return }
        searchText = field.stringValue
        reloadData()
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let row = tableView.clickedRow
        guard row >= 0, row < rows.count, case let .identity(identity) = rows[row] else { return }

        let dup = NSMenuItem(title: String(localized: "Duplicate"), action: #selector(onContextDuplicate(_:)), keyEquivalent: "")
        dup.target = self
        dup.representedObject = identity.id
        menu.addItem(dup)

        let copy = NSMenuItem(title: String(localized: "Copy Public Key"), action: #selector(onContextCopyPublicKey(_:)), keyEquivalent: "")
        copy.target = self
        copy.isEnabled = !identity.publicKey.isEmpty
        copy.representedObject = identity.publicKey
        menu.addItem(copy)

        menu.addItem(.separator())

        let del = NSMenuItem(title: String(localized: "Delete…"), action: #selector(onContextDelete(_:)), keyEquivalent: "")
        del.target = self
        del.representedObject = identity.id
        menu.addItem(del)
    }

    @objc private func onRowClicked() {
        let row = tableView.clickedRow
        guard row >= 0, row < rows.count, case let .identity(identity) = rows[row] else { return }
        selection = identity.id
        tableView.reloadData()
        updateDetailHost()
    }

    @objc private func onNewKey() {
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

    @objc private func onContextDuplicate(_ sender: NSMenuItem) {
        if let id = sender.representedObject as? RDIdentity.ID { IdentityActions.duplicate(id) }
    }

    @objc private func onContextCopyPublicKey(_ sender: NSMenuItem) {
        if let key = sender.representedObject as? String { Dialogs.sendPasteboard(str: key) }
    }

    @objc private func onContextDelete(_ sender: NSMenuItem) {
        if let id = sender.representedObject as? RDIdentity.ID { IdentityActions.delete(id) }
    }
}

enum IdentityActions {
    static func duplicate(_ id: RDIdentity.ID) {
        var copy = TamioStore.shared.identityGroup[id]
        guard copy.hasCredentials else { return }
        copy.id = UUID()
        copy.name = copy.displayName + " copy"
        TamioStore.shared.identityGroup.insert(copy)
    }

    static func delete(_ id: RDIdentity.ID) {
        let store = TamioStore.shared
        let identity = store.identityGroup[id]
        let users = store.machineGroup.machines.filter { $0.associatedIdentity == id.uuidString }.count
        Dialogs.requiresConfirmation(
            message: String(localized: "Delete identity \(identity.displayName)?"),
            informative: users > 0
                ? (users == 1 ? String(localized: "1 server uses it and will try automatic identities instead.") : String(localized: "\(users) servers use it and will try automatic identities instead."))
                : String(localized: "Its password and keys are removed from Tamio."),
            confirmTitle: String(localized: "Delete"),
            destructive: true
        ) { confirmed in
            guard confirmed else { return }
            store.identityGroup.delete(id)
        }
    }
}

/// Pure AppKit editor card beside the identities list.
@MainActor
private final class IdentityDetailVC: NSViewController {
    private let identityID: RDIdentity.ID
    private let store = TamioStore.shared
    private var draft = IdentityDraft()

    private let card = RXNativeCardView()
    private let usageLabel = NSTextField(labelWithString: "")
    private let moreMenu = NSPopUpButton(frame: .zero, pullsDown: true)
    private let formView = IdentityFormView()
    private let revertBtn = RXNativeButton(title: String(localized: "Revert"), style: .secondary)
    private let saveBtn = RXNativeButton(title: String(localized: "Save"), style: .primary)

    private var original: RDIdentity { store.identityGroup[identityID] }

    init(identityID: RDIdentity.ID) {
        self.identityID = identityID
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    override func loadView() {
        card.cornerRadius = RX.Radius.card
        view = card
        draft = IdentityDraft(original)

        usageLabel.font = RXNativeFont.help
        usageLabel.textColor = RXNativeColor.inkSecondary
        usageLabel.lineBreakMode = .byTruncatingTail

        moreMenu.addItem(withTitle: "⋯")
        moreMenu.isBordered = false
        let dupItem = NSMenuItem(title: String(localized: "Duplicate"), action: #selector(duplicateTapped), keyEquivalent: "")
        dupItem.target = self
        moreMenu.menu?.addItem(dupItem)
        moreMenu.menu?.addItem(.separator())
        let delItem = NSMenuItem(title: String(localized: "Delete…"), action: #selector(deleteTapped), keyEquivalent: "")
        delItem.target = self
        moreMenu.menu?.addItem(delItem)

        let head = NSStackView(views: [usageLabel, NSView(), moreMenu])
        head.orientation = .horizontal
        head.alignment = .centerY

        formView.configure(draft: draft, isNew: false) { [weak self] next in
            self?.draft = next
            self?.syncButtons()
        }

        revertBtn.target = self
        revertBtn.action = #selector(revertTapped)

        saveBtn.keyEquivalent = "s"
        saveBtn.keyEquivalentModifierMask = .command
        saveBtn.target = self
        saveBtn.action = #selector(saveTapped)

        let footer = NSStackView(views: [NSView(), revertBtn, saveBtn])
        footer.orientation = .horizontal
        footer.spacing = RX.Space.s2

        let stack = NSStackView(views: [head, formView, footer])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = RX.Space.s4
        stack.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(stack)

        NSLayoutConstraint.activate([
            head.widthAnchor.constraint(equalTo: stack.widthAnchor),
            formView.widthAnchor.constraint(equalTo: stack.widthAnchor),
            footer.widthAnchor.constraint(equalTo: stack.widthAnchor),
            stack.topAnchor.constraint(equalTo: card.topAnchor, constant: RX.Space.s5),
            stack.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: RX.Space.s5),
            stack.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -RX.Space.s5),
            stack.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -RX.Space.s5),
        ])

        updateUsage()
        syncButtons()
    }

    func saveIfDirty() {
        let stillExists = store.identityGroup.identities.contains { $0.id == identityID }
        if stillExists, draft.differs(from: original), draft.isValid {
            store.identityGroup.insert(draft.apply(to: original))
        }
    }

    private func updateUsage() {
        let names = store.machineGroup.machines
            .filter { $0.associatedIdentity == identityID.uuidString }
            .map(\.name)
        if names.isEmpty {
            usageLabel.stringValue = String(localized: "Not used by any server")
        } else {
            let shown = names.prefix(4).joined(separator: ", ")
            let more = names.count > 4 ? " " + String(localized: "and \(names.count - 4) more") : ""
            usageLabel.stringValue = String(localized: "Used by \(shown)\(more)")
        }
    }

    private func syncButtons() {
        let dirty = draft.differs(from: original)
        revertBtn.isEnabled = dirty
        saveBtn.isEnabled = dirty && draft.isValid
    }

    @objc private func duplicateTapped() { IdentityActions.duplicate(identityID) }
    @objc private func deleteTapped() { IdentityActions.delete(identityID) }
    @objc private func revertTapped() {
        draft = IdentityDraft(original)
        formView.configure(draft: draft, isNew: false) { [weak self] next in
            self?.draft = next
            self?.syncButtons()
        }
        syncButtons()
    }

    @objc private func saveTapped() {
        guard draft.isValid else { return }
        store.identityGroup.insert(draft.apply(to: original))
        syncButtons()
    }
}

/// Editable copy of an identity.
struct IdentityDraft: Equatable {
    enum Method: Hashable {
        case key
        case agent
        case password
    }

    var name = ""
    var group = ""
    var method: Method = .key
    var password = ""
    var privateKey = ""
    var publicKey = ""
    var comment = ""
    var automatic = false
    var agentSocket = ""

    init() {}

    init(_ identity: RDIdentity) {
        name = identity.name
        group = identity.group
        method = identity.usesAgent ? .agent : identity.privateKey.isEmpty && !identity.password.isEmpty ? .password : .key
        agentSocket = identity.agentSocket ?? ""
        password = identity.password
        privateKey = identity.privateKey
        publicKey = identity.publicKey
        comment = identity.comment
        automatic = identity.authenticAutomatically
    }

    var trimmedPrivateKey: String { privateKey.trimmingCharacters(in: .whitespacesAndNewlines) }

    var problem: String? {
        switch method {
        case .password:
            return password.isEmpty ? String(localized: "Type the password.") : nil
        case .agent:
            return nil
        case .key:
            if trimmedPrivateKey.isEmpty { return String(localized: "Paste or load the private key.") }
            if PuTTYKeyConverter.isPuTTYKey(trimmedPrivateKey) {
                do {
                    _ = try PuTTYKeyConverter.convert(trimmedPrivateKey, passphrase: password)
                    return nil
                } catch {
                    return error.localizedDescription
                }
            }
            if !trimmedPrivateKey.contains("PRIVATE KEY") {
                return trimmedPrivateKey.hasPrefix("ssh-") || trimmedPrivateKey.hasPrefix("ecdsa-")
                    ? String(localized: "That is a public key. The private key starts with -----BEGIN … PRIVATE KEY-----.")
                    : String(localized: "This does not look like a private key: it starts with -----BEGIN … PRIVATE KEY----- or PuTTY-User-Key-File.")
            }
            return nil
        }
    }

    var isValid: Bool { problem == nil }

    func apply(to identity: RDIdentity) -> RDIdentity {
        var result = identity
        result.name = name.trimmingCharacters(in: .whitespaces)
        result.group = group
        result.agentSocket = method == .agent ? agentSocket.trimmingCharacters(in: .whitespaces) : nil
        switch method {
        case .password:
            result.password = password
            result.privateKey = ""
            result.publicKey = ""
        case .agent:
            result.password = ""
            result.privateKey = ""
            result.publicKey = publicKey.trimmingCharacters(in: .whitespacesAndNewlines)
        case .key:
            if PuTTYKeyConverter.isPuTTYKey(trimmedPrivateKey),
               let converted = try? PuTTYKeyConverter.convert(trimmedPrivateKey, passphrase: password)
            {
                result.password = ""
                result.privateKey = converted.privateKey
                let trimmedPub = publicKey.trimmingCharacters(in: .whitespacesAndNewlines)
                result.publicKey = trimmedPub.isEmpty ? converted.publicKey : trimmedPub
            } else {
                result.password = password
                result.privateKey = trimmedPrivateKey + "\n"
                result.publicKey = publicKey.trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        result.comment = comment
        result.authenticAutomatically = automatic
        return result
    }

    func differs(from identity: RDIdentity) -> Bool {
        let edited = apply(to: identity)
        return edited.name != identity.name
            || edited.group != identity.group
            || edited.password != identity.password
            || edited.privateKey != identity.privateKey
            || edited.publicKey != identity.publicKey
            || edited.agentSocket != identity.agentSocket
            || edited.comment != identity.comment
            || edited.authenticAutomatically != identity.authenticAutomatically
    }
}

/// Thin SwiftUI wrapper kept for any external callers using `IdentityForm(draft:)`.
struct IdentityForm: View {
    @Binding var draft: IdentityDraft

    var body: some View {
        IdentityFormBridge(draft: $draft)
    }
}

private struct IdentityFormBridge: NSViewRepresentable {
    @Binding var draft: IdentityDraft

    func makeNSView(context _: Context) -> IdentityFormView {
        let v = IdentityFormView()
        v.configure(draft: draft, isNew: false) { next in
            if draft != next { draft = next }
        }
        return v
    }

    func updateNSView(_ nsView: IdentityFormView, context _: Context) {
        nsView.updateDraftIfExternal(draft)
    }
}

/// Pure AppKit identity editor form (Name, Group, Auth method, Key/Agent/Password, Comment).
@MainActor
private final class IdentityFormView: NSView, NSTextFieldDelegate, NSTextViewDelegate {
    private let rootStack = NSStackView()
    private let nameField = NSTextField()
    private let groupField = NSTextField()
    private let methodPicker = RXMailCategoryPickerView(compact: true, scrollEnabled: false)
    private let dynamicStack = NSStackView()
    private let commentField = NSTextField()
    private let problemLabel = NSTextField(wrappingLabelWithString: "")

    private var draft = IdentityDraft()
    private var showsSecret = false
    private var allowsPassword = false
    private var savedPrivateKey = false
    private var agentKeys: [SSHAgentKeys.Key] = []
    private var agentProblem: String?
    private var agentLoading = false
    private var onChange: ((IdentityDraft) -> Void)?

    private weak var privateKeyTV: NSTextView?
    private weak var publicKeyTV: NSTextView?
    private weak var secretTF: NSTextField?
    private weak var secretSF: NSSecureTextField?
    private weak var agentSocketTF: NSTextField?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false
        rootStack.orientation = .vertical
        rootStack.alignment = .leading
        rootStack.spacing = 14
        rootStack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(rootStack)
        NSLayoutConstraint.activate([
            rootStack.topAnchor.constraint(equalTo: topAnchor),
            rootStack.leadingAnchor.constraint(equalTo: leadingAnchor),
            rootStack.trailingAnchor.constraint(equalTo: trailingAnchor),
            rootStack.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        setupStaticLayout()
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    private func setupStaticLayout() {
        nameField.delegate = self
        groupField.delegate = self
        groupField.placeholderString = String(localized: "Default")
        commentField.delegate = self
        commentField.placeholderString = String(localized: "Optional")

        let topRow = NSStackView(views: [
            makeFieldBlock(String(localized: "Name"), control: nameField),
            makeFieldBlock(String(localized: "Group"), control: groupField),
        ])
        topRow.orientation = .horizontal
        topRow.distribution = .fillEqually
        topRow.spacing = RX.Space.s4

        methodPicker.onSelect = { [weak self] id in
            self?.methodSelected(id)
        }
        let methodRow = NSStackView(views: [methodPicker, NSView()])
        methodRow.orientation = .horizontal
        methodRow.alignment = .centerY
        let methodBlock = makeFieldBlock(String(localized: "Authentication"), control: methodRow)

        dynamicStack.orientation = .vertical
        dynamicStack.alignment = .leading
        dynamicStack.spacing = 14

        let commentBlock = makeFieldBlock(String(localized: "Comment"), control: commentField)

        problemLabel.font = RXNativeFont.help
        problemLabel.textColor = RXNativeColor.danger
        problemLabel.maximumNumberOfLines = 0
        problemLabel.isHidden = true

        rootStack.addArrangedSubview(topRow)
        rootStack.addArrangedSubview(methodBlock)
        rootStack.addArrangedSubview(dynamicStack)
        rootStack.addArrangedSubview(commentBlock)
        rootStack.addArrangedSubview(problemLabel)

        for v in [topRow, methodBlock, dynamicStack, commentBlock] {
            v.widthAnchor.constraint(equalTo: rootStack.widthAnchor).isActive = true
        }
    }

    func configure(draft: IdentityDraft, isNew: Bool, onChange: @escaping (IdentityDraft) -> Void) {
        self.draft = draft
        self.onChange = onChange
        allowsPassword = draft.method == .password
        savedPrivateKey = !isNew && !draft.privateKey.isEmpty
        showsSecret = false
        rebuildMethodSegments()
        syncStaticFields()
        rebuildDynamic()
        updateProblem()
        if draft.method == .agent { loadAgentKeys() }
    }

    func updateDraftIfExternal(_ next: IdentityDraft) {
        guard next != draft else { return }
        draft = next
        syncStaticFields()
        rebuildDynamic()
        updateProblem()
    }

    private func emitChange() {
        updateProblem()
        onChange?(draft)
    }

    private func rebuildMethodSegments() {
        updateMethodPicker(animated: false)
    }

    private func updateMethodPicker(animated: Bool) {
        var items: [RXMailPickerItem] = [
            RXMailPickerItem(id: "key", title: String(localized: "SSH key"), systemImage: "key.horizontal.fill", tint: .systemBlue, showsTitleWhenUnselected: true),
            RXMailPickerItem(id: "agent", title: String(localized: "SSH agent"), systemImage: "person.badge.key.fill", tint: .systemIndigo, showsTitleWhenUnselected: true),
        ]
        if allowsPassword {
            items.append(RXMailPickerItem(id: "password", title: String(localized: "Password"), systemImage: "key.fill", tint: .systemOrange, showsTitleWhenUnselected: true))
        }
        let selected: String = switch draft.method {
        case .key: "key"
        case .agent: "agent"
        case .password: allowsPassword ? "password" : "key"
        }
        methodPicker.configure(items: items, selectedID: selected, animated: animated)
    }

    private func syncStaticFields() {
        nameField.placeholderString = draft.method == .password ? String(localized: "Office password") : String(localized: "Deploy key")
        if nameField.stringValue != draft.name { nameField.stringValue = draft.name }
        if groupField.stringValue != draft.group { groupField.stringValue = draft.group }
        if commentField.stringValue != draft.comment { commentField.stringValue = draft.comment }
        updateMethodPicker(animated: false)
    }

    private func updateProblem() {
        if let problem = draft.problem, !(draft.method == .key && draft.trimmedPrivateKey.isEmpty) {
            problemLabel.stringValue = problem
            problemLabel.isHidden = false
        } else {
            problemLabel.isHidden = true
        }
    }

    private func rebuildDynamic() {
        for v in dynamicStack.arrangedSubviews {
            dynamicStack.removeArrangedSubview(v)
            v.removeFromSuperview()
        }
        privateKeyTV = nil; publicKeyTV = nil; secretTF = nil; secretSF = nil; agentSocketTF = nil

        switch draft.method {
        case .agent:
            buildAgentFields()
        case .password:
            let block = makeFieldBlock(String(localized: "Password"), control: makeSecretField(placeholder: String(localized: "Required")))
            dynamicStack.addArrangedSubview(block)
            block.widthAnchor.constraint(equalTo: dynamicStack.widthAnchor).isActive = true
        case .key:
            let privControl: NSView
            let privHelp: String?
            if draft.privateKey.isEmpty {
                let extra = RXNativeSettingsStack.makeButton(String(localized: "Generate Ed25519 Key"), small: true, target: self, action: #selector(generateKey))
                extra.toolTip = String(localized: "Make a new key pair; add its public key to the server's ~/.ssh/authorized_keys")
                privControl = makeKeyEditor(text: draft.privateKey, height: 112, isPrivate: true, extra: extra)
                privHelp = String(localized: "Ed25519, RSA and ECDSA keys work, in OpenSSH or PEM format.")
            } else {
                privControl = makeSealedKeyRow()
                privHelp = nil
            }
            let privBlock = makeFieldBlock(String(localized: "Private key"), help: privHelp, control: privControl)
            dynamicStack.addArrangedSubview(privBlock)
            privBlock.widthAnchor.constraint(equalTo: dynamicStack.widthAnchor).isActive = true

            let copyBtn: NSView? = draft.publicKey.isEmpty ? nil : RXNativeSettingsStack.makeButton(String(localized: "Copy"), small: true, target: self, action: #selector(copyPublicKey))
            let pubControl = makeKeyEditor(text: draft.publicKey, height: 54, isPrivate: false, extra: copyBtn)
            let pubBlock = makeFieldBlock(String(localized: "Public key"), help: String(localized: "Goes in the server's ~/.ssh/authorized_keys. Optional for signing in."), control: pubControl)
            dynamicStack.addArrangedSubview(pubBlock)
            pubBlock.widthAnchor.constraint(equalTo: dynamicStack.widthAnchor).isActive = true

            let passBlock = makeFieldBlock(String(localized: "Passphrase"), control: makeSecretField(placeholder: String(localized: "None")))
            dynamicStack.addArrangedSubview(passBlock)
            passBlock.widthAnchor.constraint(equalTo: dynamicStack.widthAnchor).isActive = true
        }
    }

    private func buildAgentFields() {
        let agentPopup = NSPopUpButton(frame: .zero, pullsDown: false)
        agentPopup.addItem(withTitle: String(localized: "System agent (SSH_AUTH_SOCK)"))
        agentPopup.addItem(withTitle: "1Password")
        agentPopup.addItem(withTitle: String(localized: "Other socket"))
        let sel = draft.agentSocket.isEmpty ? 0 : (draft.agentSocket == RDIdentity.onePasswordAgentSocket ? 1 : 2)
        agentPopup.selectItem(at: sel)
        agentPopup.target = self
        agentPopup.action = #selector(agentKindChanged(_:))
        let agentHelp: String = switch sel {
        case 1: String(localized: "Turn on the SSH agent in 1Password › Settings › Developer. It asks you to approve each sign-in.")
        case 2: String(localized: "The socket of another agent, such as Secretive or gpg-agent.")
        default: String(localized: "The agent macOS starts for you, with the keys ssh-add gave it.")
        }
        let agentBlock = makeFieldBlock(String(localized: "Agent"), help: agentHelp, control: agentPopup)
        dynamicStack.addArrangedSubview(agentBlock)
        agentBlock.widthAnchor.constraint(equalTo: dynamicStack.widthAnchor).isActive = true

        if sel == 2 {
            let tf = NSTextField()
            tf.placeholderString = "~/.ssh/agent.sock"
            tf.font = RXNativeFont.mono
            tf.stringValue = draft.agentSocket
            tf.delegate = self
            agentSocketTF = tf
            let sockBlock = makeFieldBlock(String(localized: "Socket"), control: tf)
            dynamicStack.addArrangedSubview(sockBlock)
            sockBlock.widthAnchor.constraint(equalTo: dynamicStack.widthAnchor).isActive = true
        }

        let keyPopup = NSPopUpButton(frame: .zero, pullsDown: false)
        var values: [String] = [""]
        keyPopup.addItem(withTitle: String(localized: "Any key the agent holds"))
        for k in agentKeys {
            keyPopup.addItem(withTitle: k.title)
            values.append(k.line)
        }
        if !draft.publicKey.isEmpty, !agentKeys.contains(where: { $0.line == draft.publicKey }),
           let saved = SSHAgentKeys.Key(line: draft.publicKey)
        {
            keyPopup.addItem(withTitle: "\(saved.title) (\(String(localized: "not in the agent now")))")
            values.append(draft.publicKey)
        }
        if let idx = values.firstIndex(of: draft.publicKey) { keyPopup.selectItem(at: idx) }
        keyPopup.identifier = NSUserInterfaceItemIdentifier(values.joined(separator: "\u{1f}"))
        keyPopup.target = self
        keyPopup.action = #selector(agentKeyPicked(_:))

        let refreshBtn = RXNativeSettingsStack.makeButton(String(localized: "Refresh"), small: true, target: self, action: #selector(refreshAgentKeys))
        refreshBtn.isEnabled = !agentLoading
        let keyRow = NSStackView(views: [keyPopup, refreshBtn])
        keyRow.orientation = .horizontal
        keyRow.spacing = RX.Space.s2
        let keyHelp = draft.publicKey.isEmpty
            ? String(localized: "Each of the agent's keys is tried in turn. Name one if the server refuses after too many.")
            : String(localized: "Only this key is offered.")
        let keyBlock = makeFieldBlock(String(localized: "Key"), help: agentProblem ?? keyHelp, control: keyRow)
        dynamicStack.addArrangedSubview(keyBlock)
        keyBlock.widthAnchor.constraint(equalTo: dynamicStack.widthAnchor).isActive = true
    }

    private func makeFieldBlock(_ title: String, help: String? = nil, control: NSView) -> NSView {
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 4
        let lbl = NSTextField(labelWithString: title)
        lbl.font = RXNativeFont.caption
        lbl.textColor = RXNativeColor.inkSecondary
        stack.addArrangedSubview(lbl)
        control.translatesAutoresizingMaskIntoConstraints = false
        stack.addArrangedSubview(control)
        control.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        if let help, !help.isEmpty {
            let h = NSTextField(wrappingLabelWithString: help)
            h.font = RXNativeFont.help
            h.textColor = RXNativeColor.inkSecondary
            h.maximumNumberOfLines = 0
            stack.addArrangedSubview(h)
        }
        return stack
    }

    private func makeSecretField(placeholder: String) -> NSView {
        let row = NSStackView()
        row.orientation = .horizontal
        row.spacing = RX.Space.s1
        if showsSecret {
            let tf = NSTextField()
            tf.placeholderString = placeholder
            tf.stringValue = draft.password
            tf.delegate = self
            secretTF = tf
            row.addArrangedSubview(tf)
        } else {
            let sf = NSSecureTextField()
            sf.placeholderString = placeholder
            sf.stringValue = draft.password
            sf.delegate = self
            secretSF = sf
            row.addArrangedSubview(sf)
        }
        let eye = NSButton(image: NSImage(systemSymbolName: showsSecret ? "eye.slash" : "eye", accessibilityDescription: nil) ?? NSImage(), target: self, action: #selector(toggleSecret))
        eye.isBordered = false
        eye.contentTintColor = RXNativeColor.inkSecondary
        row.addArrangedSubview(eye)
        return row
    }

    private func makeSealedKeyRow() -> NSView {
        let box = NSView()
        box.wantsLayer = true
        box.layer?.cornerRadius = 8
        box.layer?.backgroundColor = RXNativeColor.surfaceSunken.cgColor
        let lock = NSImageView(image: NSImage(systemSymbolName: "lock.fill", accessibilityDescription: nil) ?? NSImage())
        lock.contentTintColor = RXNativeColor.inkSecondary
        let dots = NSTextField(labelWithString: "••••••")
        dots.font = RXNativeFont.mono
        dots.textColor = RXNativeColor.inkSecondary
        let alg = RDIdentity.keyAlgorithm(publicKey: draft.publicKey, privateKey: draft.privateKey)
        let title = NSTextField(labelWithString: alg.map { $0 == "ed25519" ? "Ed25519" : $0.uppercased() } ?? String(localized: "Private key"))
        title.font = RXNativeFont.body
        title.textColor = RXNativeColor.ink
        let replace = RXNativeSettingsStack.makeButton(String(localized: "Replace…"), small: true, target: self, action: #selector(replacePrivateKey))
        let row = NSStackView(views: [lock, dots, title, NSView(), replace])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = RX.Space.s2
        row.translatesAutoresizingMaskIntoConstraints = false
        box.addSubview(row)
        NSLayoutConstraint.activate([
            box.heightAnchor.constraint(equalToConstant: 40),
            row.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: RX.Space.s3),
            row.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -RX.Space.s3),
            row.centerYAnchor.constraint(equalTo: box.centerYAnchor),
        ])
        return box
    }

    private func makeKeyEditor(text: String, height: CGFloat, isPrivate: Bool, extra: NSView?) -> NSView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.borderType = .noBorder
        scroll.wantsLayer = true
        scroll.layer?.cornerRadius = 8
        scroll.layer?.backgroundColor = RXNativeColor.surfaceSunken.cgColor
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.heightAnchor.constraint(equalToConstant: height).isActive = true

        let tv = NSTextView()
        tv.string = text
        tv.font = RXNativeFont.mono
        tv.textColor = RXNativeColor.ink
        tv.drawsBackground = false
        tv.isAutomaticQuoteSubstitutionEnabled = false
        tv.isAutomaticSpellingCorrectionEnabled = false
        tv.textContainerInset = NSSize(width: 6, height: 6)
        tv.isVerticallyResizable = true
        tv.autoresizingMask = [.width]
        tv.delegate = self
        if isPrivate { privateKeyTV = tv } else { publicKeyTV = tv }
        scroll.documentView = tv

        let btns = NSStackView()
        btns.orientation = .horizontal
        btns.spacing = RX.Space.s2
        let loadBtn = RXNativeSettingsStack.makeButton(String(localized: "Load from File…"), small: true, target: self, action: isPrivate ? #selector(loadPrivateFile) : #selector(loadPublicFile))
        btns.addArrangedSubview(loadBtn)
        if let extra { btns.addArrangedSubview(extra) }
        if !text.isEmpty {
            btns.addArrangedSubview(RXNativeSettingsStack.makeButton(String(localized: "Clear"), small: true, target: self, action: isPrivate ? #selector(clearPrivate) : #selector(clearPublic)))
        }
        btns.addArrangedSubview(NSView())

        let stack = NSStackView(views: [scroll, btns])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = RX.Space.s2
        scroll.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        return stack
    }

    // MARK: Actions

    func controlTextDidChange(_ obj: Notification) {
        guard let tf = obj.object as? NSTextField else { return }
        if tf === nameField { draft.name = tf.stringValue }
        else if tf === groupField { draft.group = tf.stringValue }
        else if tf === commentField { draft.comment = tf.stringValue }
        else if tf === secretTF || tf === secretSF { draft.password = tf.stringValue }
        else if tf === agentSocketTF { draft.agentSocket = tf.stringValue }
        emitChange()
    }

    func textDidChange(_ notification: Notification) {
        guard let tv = notification.object as? NSTextView else { return }
        if tv === privateKeyTV { draft.privateKey = tv.string }
        else if tv === publicKeyTV { draft.publicKey = tv.string }
        emitChange()
    }

    private func methodSelected(_ id: String) {
        draft.method = switch id {
        case "agent": .agent
        case "password" where allowsPassword: .password
        default: .key
        }
        updateMethodPicker(animated: true)
        rebuildDynamic()
        if draft.method == .agent { loadAgentKeys() }
        emitChange()
    }

    @objc private func toggleSecret() {
        showsSecret.toggle()
        rebuildDynamic()
    }

    @objc private func replacePrivateKey() {
        let clear = { [weak self] in
            guard let self else { return }
            self.draft.privateKey = ""
            self.draft.publicKey = ""
            self.draft.password = ""
            self.savedPrivateKey = false
            self.rebuildDynamic()
            self.emitChange()
        }
        guard savedPrivateKey else { clear(); return }
        Dialogs.requiresConfirmation(
            message: String(localized: "Replace this private key?"),
            informative: String(localized: "The saved key is discarded when you save. Servers that trust it will not accept a new key until its public key is added."),
            confirmTitle: String(localized: "Replace"),
            destructive: true
        ) { confirmed in
            if confirmed { clear() }
        }
    }

    @objc private func generateKey() {
        window?.makeFirstResponder(nil)
        let comment = draft.name.isEmpty ? "tamio" : draft.name.replacingOccurrences(of: " ", with: "-")
        let pair = SSHKeyGenerator.ed25519(comment: comment)
        draft.privateKey = pair.privateKey
        draft.publicKey = pair.publicKey
        draft.password = ""
        if draft.name.isEmpty { draft.name = "Ed25519 key"; nameField.stringValue = draft.name }
        rebuildDynamic()
        emitChange()
    }

    @objc private func copyPublicKey() { Dialogs.sendPasteboard(str: draft.publicKey) }
    @objc private func clearPrivate() { draft.privateKey = ""; rebuildDynamic(); emitChange() }
    @objc private func clearPublic() { draft.publicKey = ""; rebuildDynamic(); emitChange() }
    @objc private func loadPrivateFile() { loadKeyFromPanel(isPrivate: true) }
    @objc private func loadPublicFile() { loadKeyFromPanel(isPrivate: false) }

    private func loadKeyFromPanel(isPrivate: Bool) {
        Mac.openPanel(
            message: nil,
            prompt: nil,
            directory: URL(fileURLWithPath: "\(NSHomeDirectory())/.ssh/"),
            canChooseFiles: true,
            canChooseDirectories: false,
            allowsMultipleSelection: false,
            canCreateDirectories: false,
            showsHiddenFiles: true
        ) { [weak self] urls in
            guard let self, let url = urls.first else { return }
            guard let data = try? Data(contentsOf: url), let string = String(data: data, encoding: .utf8) else {
                Dialogs.presentError(with: String(localized: "The file could not be read as text."))
                return
            }
            let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
            if isPrivate { self.draft.privateKey = trimmed } else { self.draft.publicKey = trimmed }
            self.rebuildDynamic()
            self.emitChange()
        }
    }

    @objc private func agentKindChanged(_ sender: NSPopUpButton) {
        switch sender.indexOfSelectedItem {
        case 1: draft.agentSocket = RDIdentity.onePasswordAgentSocket
        case 2:
            if draft.agentSocket.isEmpty || draft.agentSocket == RDIdentity.onePasswordAgentSocket {
                draft.agentSocket = "~/.ssh/agent.sock"
            }
        default: draft.agentSocket = ""
        }
        rebuildDynamic()
        loadAgentKeys()
        emitChange()
    }

    @objc private func agentKeyPicked(_ sender: NSPopUpButton) {
        guard let values = sender.identifier?.rawValue.components(separatedBy: "\u{1f}"),
              sender.indexOfSelectedItem >= 0, sender.indexOfSelectedItem < values.count
        else { return }
        draft.publicKey = values[sender.indexOfSelectedItem]
        emitChange()
    }

    @objc private func refreshAgentKeys() { loadAgentKeys() }

    private func loadAgentKeys() {
        agentLoading = true
        let socket = draft.agentSocket.isEmpty ? nil : draft.agentSocket
        Task { [weak self] in
            defer { self?.agentLoading = false }
            do {
                let loaded = try await SSHAgentKeys.list(socket: socket)
                guard let self else { return }
                self.agentKeys = loaded
                self.agentProblem = loaded.isEmpty ? String(localized: "The agent holds no keys yet.") : nil
            } catch {
                guard let self else { return }
                self.agentKeys = []
                self.agentProblem = error.localizedDescription
            }
            if self?.draft.method == .agent { self?.rebuildDynamic() }
        }
    }
}

/// New Identity as a sheet (from Identities and pickers), pure AppKit inside.
struct IdentityEditorSheet: View {
    let onComplete: (RDIdentity.ID?) -> Void

    var body: some View {
        IdentityEditorSheetBridge(onComplete: onComplete)
            .frame(width: 520, height: 470)
    }
}

private struct IdentityEditorSheetBridge: NSViewControllerRepresentable {
    let onComplete: (RDIdentity.ID?) -> Void

    func makeNSViewController(context _: Context) -> IdentityEditorSheetVC {
        IdentityEditorSheetVC(onComplete: onComplete)
    }

    func updateNSViewController(_ vc: IdentityEditorSheetVC, context _: Context) {
        vc.onComplete = onComplete
    }
}

@MainActor
final class IdentityEditorSheetVC: NSViewController {
    var onComplete: (RDIdentity.ID?) -> Void
    private var draft = IdentityDraft()
    private let formView = IdentityFormView()
    private let addBtn = RXNativeButton(title: String(localized: "Add Key"), style: .primary)

    init(onComplete: @escaping (RDIdentity.ID?) -> Void) {
        self.onComplete = onComplete
        super.init(nibName: nil, bundle: nil)
        preferredContentSize = NSSize(width: 520, height: 470)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    override func loadView() {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 520, height: 470))
        root.wantsLayer = true
        root.layer?.backgroundColor = RXNativeColor.surface.cgColor

        let title = NSTextField(labelWithString: String(localized: "New SSH Key"))
        title.font = RXNativeFont.sheetTitle
        title.textColor = RXNativeColor.ink

        formView.configure(draft: draft, isNew: true) { [weak self] next in
            self?.draft = next
            self?.addBtn.isEnabled = next.isValid
        }

        let cancelBtn = RXNativeSettingsStack.makeButton(String(localized: "Cancel"), target: self, action: #selector(cancelTapped))
        cancelBtn.keyEquivalent = "\u{1b}"
        addBtn.keyEquivalent = "\r"
        addBtn.isEnabled = draft.isValid
        addBtn.target = self
        addBtn.action = #selector(addTapped)

        let footer = NSStackView(views: [NSView(), cancelBtn, addBtn])
        footer.orientation = .horizontal
        footer.spacing = RX.Space.s2

        let stack = NSStackView(views: [title, formView, footer])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = RX.Space.s4
        stack.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(stack)

        NSLayoutConstraint.activate([
            formView.widthAnchor.constraint(equalTo: stack.widthAnchor),
            footer.widthAnchor.constraint(equalTo: stack.widthAnchor),
            stack.topAnchor.constraint(equalTo: root.topAnchor, constant: RX.Space.s5),
            stack.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: RX.Space.s5),
            stack.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -RX.Space.s5),
            stack.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -RX.Space.s5),
        ])
        view = root
    }

    @objc private func cancelTapped() { onComplete(nil) }
    @objc private func addTapped() {
        guard draft.isValid else { return }
        var base = RDIdentity(lastRecentUsed: .init(timeIntervalSince1970: 0))
        base = draft.apply(to: base)
        TamioStore.shared.identityGroup.insert(base)
        onComplete(base.id)
    }
}
