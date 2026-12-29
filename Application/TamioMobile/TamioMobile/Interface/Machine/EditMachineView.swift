//
//  EditMachineView.swift
//  TamioMobile
//
//  Pure UIKit `UITableViewController` (.insetGrouped) New / Edit Server editor
//  aligned with macOS `ServerEditorVC`: live endpoint preview card, SSH fields,
//  Credentials (private Password with biometric reveal, shared SSH Key with
//  inline New Key…, or None), General (with live IP region lookup), Notes &
//  VPS Renewal, collapsible Advanced, and Save & Connect (`NSRemoteShell`).
//

import NSRemoteShell
import TamioDesign
import TamioModule
import UIKit

struct MobileServerDraft: Equatable {
    enum Credential: Hashable {
        case password
        case key
        case none
    }

    var address = ""
    var label = ""
    var group = ""
    var tags = ""
    var regionCode: String?
    var port = "22"
    var username = ""
    var credential: Credential = .password
    var password = ""
    var key: RDIdentity.ID?
    var startFolder = ""
    var startupSnippet: RDSnippet.ID?
    var comment = ""
    var proxyCommand = ""
    var jumpHostID: RDMachine.ID?
    var shellIntegration = false
    var agentAccess: RDMachine.AgentAccess = .full
    var renewalEnabled = false
    var renewalDate = Calendar.current.date(byAdding: .month, value: 1, to: Date()) ?? Date()
    var renewalCycle: RDMachine.RenewalCycle = .monthly
    var renewalCurrency: RDMachine.RenewalCurrency = .usd
    var renewalPrice = ""
    var renewalRemindDays = 7
}

@MainActor
final class EditMachineTableController: UITableViewController, UIAdaptivePresentationControllerDelegate {
    private let store = TamioStore.shared
    private let editID: UUID?
    private let onClose: () -> Void

    private var draft = MobileServerDraft()
    private var loaded = MobileServerDraft()
    private var existingGroups: [String] = []
    private var keyOptions: [(id: RDIdentity.ID, title: String, usesAgent: Bool, publicKey: String)] = []
    private var snippetOptions: [(id: RDSnippet.ID, name: String)] = []
    private var banner = ""
    private var showsPassword = false
    private var showsAdvanced = false
    private var connecting = false
    private var isSaving = false
    private var detectingRegion = false
    private var addressError: String?
    private var credentialsError: String?

    private weak var saveButton: UIBarButtonItem?
    private weak var cancelButton: UIBarButtonItem?
    private let credPicker = RXMailCategoryPickerView(compact: true, scrollEnabled: true, horizontalPadding: 14)
    private lazy var credPickerCell: UITableViewCell = makeCredSegmentCell()
    private weak var connectButton: UIButton?
    private weak var previewNameLabel: UILabel?
    private weak var previewEndpointLabel: UILabel?
    private weak var previewCredLabel: UILabel?

    private let remindOptions = [3, 7, 14, 30]

    private var isNew: Bool { editID == nil }
    private var trimmedAddress: String { draft.address.trimmingCharacters(in: .whitespaces) }
    private var trimmedUsername: String {
        let typed = draft.username.trimmingCharacters(in: .whitespaces)
        return typed.isEmpty ? RDMachine.defaultUsername : typed
    }
    private var portIsValid: Bool { UInt16(draft.port).map { $0 > 0 } ?? false }
    private var canSave: Bool { !trimmedAddress.isEmpty && portIsValid }
    private var isDirty: Bool { draft != loaded }

    private var liveEndpointPreview: String {
        let host = trimmedAddress.isEmpty ? "host" : trimmedAddress
        let p = draft.port.trimmingCharacters(in: .whitespaces)
        let suffix = (p.isEmpty || p == "22") ? "" : ":\(p)"
        return "\(trimmedUsername)@\(host)\(suffix)"
    }

    private var credentialBadgeLabel: String {
        switch draft.credential {
        case .password: String(localized: "Password")
        case .key: String(localized: "SSH Key")
        case .none: String(localized: "None")
        }
    }

    init(editID: UUID?, onClose: @escaping () -> Void) {
        self.editID = editID
        self.onClose = onClose
        super.init(style: .insetGrouped)
        reloadSnapshots()
        loadDraft()
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    private func reloadSnapshots() {
        existingGroups = Set(store.machineGroup.machines.map(\.group)).filter { !$0.isEmpty }.sorted()
        keyOptions = store.identityGroup.shared
            .filter { !$0.privateKey.isEmpty || $0.usesAgent }
            .map { identity in
                let agent = identity.agentName.flatMap { identity.displayName.contains($0) ? nil : $0 }
                let title = [identity.displayName, agent, identity.keyAlgorithm?.uppercased()].compactMap(\.self).joined(separator: " · ")
                return (identity.id, title, identity.usesAgent, identity.publicKey)
            }
        snippetOptions = store.snippetGroup.snippets.map { ($0.id, $0.name) }
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        tableView.applySoftTopEdgeEffect()
        title = isNew ? String(localized: "New Server") : String(localized: "Edit Server")
        tableView.backgroundColor = RXNativeColor.window
        tableView.keyboardDismissMode = .onDrag
        tableView.rowHeight = UITableView.automaticDimension
        tableView.estimatedRowHeight = 48

        let cancel = UIBarButtonItem(title: String(localized: "Cancel"), style: .plain, target: self, action: #selector(requestClose))
        let save = UIBarButtonItem(title: String(localized: "Save"), style: .done, target: self, action: #selector(saveAndClose))
        cancelButton = cancel
        saveButton = save
        navigationItem.leftBarButtonItem = cancel
        navigationItem.rightBarButtonItem = save
        navigationController?.presentationController?.delegate = self
        syncControls()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        navigationController?.presentationController?.delegate = self
        navigationController?.isModalInPresentation = isDirty
    }

    func presentationControllerDidAttemptToDismiss(_: UIPresentationController) {
        requestClose()
    }

    private func syncControls() {
        saveButton?.isEnabled = canSave && !connecting && !isSaving
        cancelButton?.isEnabled = !connecting && !isSaving
        connectButton?.isEnabled = canSave && !connecting
        navigationController?.isModalInPresentation = isDirty || connecting || isSaving
        if var cfg = connectButton?.configuration {
            cfg.showsActivityIndicator = connecting
            cfg.title = connecting ? String(localized: "Connecting…") : String(localized: "Save & Connect")
            cfg.image = connecting ? nil : UIImage(systemName: "terminal")
            connectButton?.configuration = cfg
        }
        let displayLabel = draft.label.trimmingCharacters(in: .whitespaces)
        previewNameLabel?.text = displayLabel.isEmpty ? (trimmedAddress.isEmpty ? String(localized: "New Server") : trimmedAddress) : displayLabel
        previewEndpointLabel?.text = liveEndpointPreview
        previewCredLabel?.text = "  \(credentialBadgeLabel)  "
    }

    // MARK: Sections

    private var sectionCount: Int { editID == nil ? 7 : 8 }
    override func numberOfSections(in _: UITableView) -> Int { sectionCount }

    override func tableView(_: UITableView, titleForHeaderInSection section: Int) -> String? {
        switch section {
        case 1: return "SSH"
        case 2: return String(localized: "Credentials")
        case 3: return String(localized: "General")
        case 4: return String(localized: "Notes & VPS Renewal")
        default: return nil
        }
    }

    override func tableView(_: UITableView, titleForFooterInSection section: Int) -> String? {
        if section == 1 {
            if let addressError { return addressError }
            if !portIsValid { return String(localized: "Port must be between 1 and 65535.") }
        }
        if section == 2 {
            if let credentialsError { return credentialsError }
            if draft.credential == .none {
                return String(localized: "Signs in as \(trimmedUsername) with no password or key, for a server that trusts the connection itself, such as Tailscale SSH.")
            }
            if draft.credential == .password { return String(localized: "Kept privately with this server only.") }
            if let keyID = draft.key, keyOptions.first(where: { $0.id == keyID })?.usesAgent == true {
                return String(localized: "This key is held by a macOS SSH agent and cannot be used directly on iOS. Choose a stored key to connect from this device.")
            }
        }
        return nil
    }

    override func tableView(_: UITableView, numberOfRowsInSection section: Int) -> Int {
        switch section {
        case 0: return 1 // Preview
        case 1: return 3 // Host, Port, Username
        case 2:
            switch draft.credential {
            case .none: return 1
            case .password: return 2
            case .key:
                let hasPub = draft.key.flatMap { id in keyOptions.first { $0.id == id } }.map { !$0.usesAgent && !$0.publicKey.isEmpty } ?? false
                return hasPub ? 4 : 3
            }
        case 3: return 5 // Label, Group, Tags, Region, Detect
        case 4: return draft.renewalEnabled ? 7 : 2 // Notes, Toggle, Date, Cycle, Currency, Price, Remind
        case 5:
            guard showsAdvanced else { return 1 }
            var c = 6 // Header, SFTP, Snippet, ShellInt, Jump, AgentAccess
            if !draft.proxyCommand.isEmpty { c += 1 }
            if !isNew, !banner.isEmpty { c += 1 }
            return c
        default: return 1 // Connect CTA / Delete
        }
    }

    override func tableView(_: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        switch indexPath.section {
        case 0: return makePreviewCell()
        case 1:
            switch indexPath.row {
            case 0: return makeLabeledFieldCell(String(localized: "Host"), icon: "network", tint: .systemBlue, placeholder: String(localized: "IP or hostname"), value: draft.address, mono: true, keyboard: .URL, tag: 0)
            case 1: return makeLabeledFieldCell(String(localized: "Port"), icon: "number", tint: .systemIndigo, placeholder: "22", value: draft.port, mono: true, keyboard: .numberPad, tag: 1)
            default: return makeLabeledFieldCell(String(localized: "Username"), icon: "person.fill", tint: .systemTeal, placeholder: RDMachine.defaultUsername, value: draft.username, mono: true, keyboard: .asciiCapable, tag: 2)
            }
        case 2:
            if indexPath.row == 0 {
                updateCredPicker(animated: false)
                return credPickerCell
            }
            if draft.credential == .password { return makePasswordCell() }
            if indexPath.row == 1 {
                let title = draft.key.flatMap { id in keyOptions.first { $0.id == id }?.title }
                    ?? (keyOptions.isEmpty ? String(localized: "No keys yet") : String(localized: "Choose a key"))
                return makePickerRow(String(localized: "SSH Key"), icon: "key.horizontal.fill", tint: .systemOrange, value: title)
            }
            if indexPath.row == 2 { return makeActionRow(String(localized: "New Key…"), icon: "plus", tint: RXNativeColor.accent) }
            return makeActionRow(String(localized: "Copy Public Key"), icon: "doc.on.clipboard", tint: .systemIndigo)
        case 3:
            switch indexPath.row {
            case 0: return makeLabeledFieldCell(String(localized: "Label"), icon: "tag.fill", tint: .systemPurple, placeholder: trimmedAddress.isEmpty ? "e.g. prod-web-01" : trimmedAddress, value: draft.label, mono: false, keyboard: .default, tag: 3)
            case 1: return makeGroupCell()
            case 2: return makeLabeledFieldCell(String(localized: "Tags"), icon: "number.circle.fill", tint: .systemPink, placeholder: "prod, tokyo", value: draft.tags, mono: false, keyboard: .asciiCapable, tag: 5)
            case 3:
                let title = draft.regionCode.map { regionOptionTitle(for: $0) } ?? autoRegionLabel()
                return makePickerRow(String(localized: "Region"), icon: "flag.fill", tint: .systemOrange, value: title)
            default:
                let cell = makeActionRow(String(localized: "Detect from IP"), icon: "location.magnifyingglass", tint: trimmedAddress.isEmpty ? RXNativeColor.inkTertiary : RXNativeColor.accent)
                if detectingRegion {
                    let spin = UIActivityIndicatorView(style: .medium)
                    spin.startAnimating()
                    cell.accessoryView = spin
                }
                return cell
            }
        case 4:
            switch indexPath.row {
            case 0: return makeNotesCell()
            case 1: return makeSwitchRow(String(localized: "VPS Renewal Reminder"), icon: "calendar.badge.clock", tint: .systemOrange, isOn: draft.renewalEnabled, tag: 0)
            case 2: return makeDatePickerRow()
            case 3: return makeValueRow(String(localized: "Billing Cycle"), value: draft.renewalCycle.localizedTitle)
            case 4: return makeValueRow(String(localized: "Currency"), value: draft.renewalCurrency.pickerLabel)
            case 5: return makePriceCell()
            default: return makeValueRow(String(localized: "Remind Before"), value: String(localized: "\(draft.renewalRemindDays) days"))
            }
        case 5:
            return makeAdvancedCell(row: indexPath.row)
        case 6:
            return makeConnectButtonCell()
        default:
            return makeActionRow(String(localized: "Delete Server"), icon: "trash.fill", tint: RXNativeColor.danger)
        }
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        switch indexPath.section {
        case 2:
            if draft.credential == .key {
                if indexPath.row == 1 { presentKeyPicker() }
                else if indexPath.row == 2 {
                    let nav = UINavigationController()
                    let vc = EditIdentityTableController(editID: nil, embedded: false, onSaved: { [weak self] created in
                        self?.reloadSnapshots()
                        self?.draft.key = created
                        self?.draft.credential = .key
                        self?.credentialsError = nil
                        self?.tableView.reloadData()
                    }) { [weak nav] in
                        nav?.dismissModalSheet(animated: true)
                    }
                    nav.viewControllers = [vc]
                    present(nav, animated: true)
                } else if indexPath.row == 3, let keyID = draft.key, let pub = keyOptions.first(where: { $0.id == keyID })?.publicKey {
                    UIBridge.sendPasteboard(str: pub)
                }
            }
        case 3:
            if indexPath.row == 3 { presentRegionPicker() }
            else if indexPath.row == 4 { detectRegionFromIP() }
        case 4:
            if indexPath.row == 3 { presentCyclePicker() }
            else if indexPath.row == 4 { presentCurrencyPicker() }
            else if indexPath.row == 6 { presentRemindPicker() }
        case 5:
            if indexPath.row == 0 {
                showsAdvanced.toggle()
                tableView.reloadSections(IndexSet(integer: 5), with: .automatic)
            } else {
                let adj = indexPath.row
                if adj == 2 { presentSnippetPicker() }
                else {
                    let proxyOffset = draft.proxyCommand.isEmpty ? 0 : 1
                    if adj == 4 + proxyOffset { presentJumpPicker() }
                    else if adj == 5 + proxyOffset { presentAgentAccessPicker() }
                }
            }
        case 7:
            if let editID {
                ServerActions.delete([editID]) { [weak self] in
                    self?.onClose()
                }
            }
        default: break
        }
    }

    // MARK: Cell Builders

    private func makeBadge(_ icon: String, tint: UIColor, size: CGFloat = 28) -> UIView {
        let box = UIView()
        box.backgroundColor = tint.withAlphaComponent(0.15)
        box.layer.cornerRadius = size * 0.28
        box.layer.cornerCurve = .continuous
        box.translatesAutoresizingMaskIntoConstraints = false
        let iv = UIImageView(image: UIImage(systemName: icon))
        iv.tintColor = tint
        iv.preferredSymbolConfiguration = .init(pointSize: size * 0.48, weight: .semibold)
        iv.translatesAutoresizingMaskIntoConstraints = false
        box.addSubview(iv)
        NSLayoutConstraint.activate([
            box.widthAnchor.constraint(equalToConstant: size),
            box.heightAnchor.constraint(equalToConstant: size),
            iv.centerXAnchor.constraint(equalTo: box.centerXAnchor),
            iv.centerYAnchor.constraint(equalTo: box.centerYAnchor),
        ])
        return box
    }

    private func makePreviewCell() -> UITableViewCell {
        let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
        cell.backgroundColor = RXNativeColor.surface
        cell.selectionStyle = .none
        let badge = makeBadge("server.rack", tint: .systemBlue, size: 42)
        let name = UILabel(); name.font = UIFont.systemFont(ofSize: 16, weight: .semibold); name.textColor = RXNativeColor.ink; previewNameLabel = name
        let ep = UILabel(); ep.font = UIFont.monospacedSystemFont(ofSize: 12, weight: .regular); ep.textColor = RXNativeColor.inkSecondary; previewEndpointLabel = ep
        let texts = UIStackView(arrangedSubviews: [name, ep]); texts.axis = .vertical; texts.spacing = 3
        let pill = UILabel(); pill.font = UIFont.systemFont(ofSize: 11, weight: .semibold); pill.textColor = RXNativeColor.accent; pill.backgroundColor = RXNativeColor.accent.withAlphaComponent(0.12); pill.layer.cornerRadius = 10; pill.clipsToBounds = true; pill.setContentHuggingPriority(.required, for: .horizontal); pill.heightAnchor.constraint(equalToConstant: 22).isActive = true; previewCredLabel = pill
        let row = UIStackView(arrangedSubviews: [badge, texts, pill]); row.axis = .horizontal; row.alignment = .center; row.spacing = 12; row.translatesAutoresizingMaskIntoConstraints = false
        cell.contentView.addSubview(row)
        NSLayoutConstraint.activate([
            row.topAnchor.constraint(equalTo: cell.contentView.topAnchor, constant: 10),
            row.bottomAnchor.constraint(equalTo: cell.contentView.bottomAnchor, constant: -10),
            row.leadingAnchor.constraint(equalTo: cell.contentView.leadingAnchor, constant: 16),
            row.trailingAnchor.constraint(equalTo: cell.contentView.trailingAnchor, constant: -16),
        ])
        syncControls()
        return cell
    }

    private func makeLabeledFieldCell(_ title: String, icon: String, tint: UIColor, placeholder: String, value: String, mono: Bool, keyboard: UIKeyboardType, tag: Int) -> UITableViewCell {
        let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
        cell.backgroundColor = RXNativeColor.surface
        cell.selectionStyle = .none
        let badge = makeBadge(icon, tint: tint)
        let lbl = UILabel(); lbl.text = title; lbl.font = RXNativeFont.body; lbl.textColor = RXNativeColor.ink; lbl.setContentHuggingPriority(.required, for: .horizontal)
        let tf = UITextField()
        tf.placeholder = placeholder; tf.text = value; tf.tag = tag; tf.textAlignment = .right
        tf.font = mono ? UIFont.monospacedSystemFont(ofSize: 14, weight: .regular) : RXNativeFont.body
        tf.textColor = RXNativeColor.ink; tf.autocapitalizationType = .none; tf.autocorrectionType = .no; tf.keyboardType = keyboard
        tf.addTarget(self, action: #selector(fieldChanged(_:)), for: .editingChanged)
        let row = UIStackView(arrangedSubviews: [badge, lbl, tf]); row.axis = .horizontal; row.alignment = .center; row.spacing = 10; row.translatesAutoresizingMaskIntoConstraints = false
        cell.contentView.addSubview(row)
        NSLayoutConstraint.activate([
            row.topAnchor.constraint(equalTo: cell.contentView.topAnchor, constant: 9),
            row.bottomAnchor.constraint(equalTo: cell.contentView.bottomAnchor, constant: -9),
            row.leadingAnchor.constraint(equalTo: cell.contentView.leadingAnchor, constant: 16),
            row.trailingAnchor.constraint(equalTo: cell.contentView.trailingAnchor, constant: -16),
        ])
        return cell
    }

    private func makeGroupCell() -> UITableViewCell {
        let cell = makeLabeledFieldCell(String(localized: "Group"), icon: "folder.fill", tint: .systemCyan, placeholder: String(localized: "Optional"), value: draft.group, mono: false, keyboard: .default, tag: 4)
        if !existingGroups.isEmpty {
            let btn = UIButton(type: .system)
            btn.setImage(UIImage(systemName: "chevron.up.chevron.down", withConfiguration: UIImage.SymbolConfiguration(pointSize: 12, weight: .semibold)), for: .normal)
            btn.tintColor = RXNativeColor.inkSecondary
            btn.showsMenuAsPrimaryAction = true
            btn.menu = UIMenu(children: existingGroups.map { g in
                UIAction(title: g) { [weak self] _ in
                    self?.draft.group = g
                    self?.tableView.reloadRows(at: [IndexPath(row: 1, section: 3)], with: .none)
                }
            })
            btn.frame = CGRect(x: 0, y: 0, width: 28, height: 28)
            cell.accessoryView = btn
        }
        return cell
    }

    private func makeCredSegmentCell() -> UITableViewCell {
        let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
        cell.backgroundColor = RXNativeColor.surface
        cell.selectionStyle = .none
        credPicker.onSelect = { [weak self] id in
            self?.credSelected(id)
        }
        credPicker.translatesAutoresizingMaskIntoConstraints = false
        cell.contentView.addSubview(credPicker)
        NSLayoutConstraint.activate([
            credPicker.leadingAnchor.constraint(equalTo: cell.contentView.leadingAnchor),
            credPicker.trailingAnchor.constraint(equalTo: cell.contentView.trailingAnchor),
            credPicker.topAnchor.constraint(equalTo: cell.contentView.topAnchor, constant: 8),
            credPicker.bottomAnchor.constraint(equalTo: cell.contentView.bottomAnchor, constant: -8),
            credPicker.heightAnchor.constraint(equalToConstant: 40),
        ])
        updateCredPicker(animated: false)
        return cell
    }

    private func updateCredPicker(animated: Bool) {
        let items: [RXMailPickerItem] = [
            RXMailPickerItem(
                id: "password",
                title: String(localized: "Password"),
                systemImage: "key.fill",
                tint: .systemOrange,
                showsTitleWhenUnselected: true
            ),
            RXMailPickerItem(
                id: "key",
                title: String(localized: "SSH key"),
                systemImage: "key.horizontal.fill",
                tint: .systemBlue,
                showsTitleWhenUnselected: true
            ),
            RXMailPickerItem(
                id: "none",
                title: String(localized: "None"),
                systemImage: "lock.open.fill",
                tint: .systemGray,
                showsTitleWhenUnselected: true
            ),
        ]
        let selected: String = switch draft.credential {
        case .password: "password"
        case .key: "key"
        case .none: "none"
        }
        credPicker.configure(items: items, selectedID: selected, animated: animated)
    }

    private func makePasswordCell() -> UITableViewCell {
        let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
        cell.backgroundColor = RXNativeColor.surface
        cell.selectionStyle = .none
        let badge = makeBadge("key.fill", tint: .systemOrange)
        let tf = UITextField()
        tf.placeholder = String(localized: "Password"); tf.text = draft.password; tf.tag = 6
        tf.isSecureTextEntry = !showsPassword; tf.font = UIFont.monospacedSystemFont(ofSize: 14, weight: .regular)
        tf.autocapitalizationType = .none; tf.autocorrectionType = .no
        tf.addTarget(self, action: #selector(fieldChanged(_:)), for: .editingChanged)
        let eye = UIButton(type: .system)
        eye.setImage(UIImage(systemName: showsPassword ? "eye.slash" : "eye"), for: .normal)
        eye.tintColor = RXNativeColor.inkSecondary
        eye.addTarget(self, action: #selector(togglePasswordVisibility), for: .touchUpInside)
        let row = UIStackView(arrangedSubviews: [badge, tf, eye]); row.axis = .horizontal; row.alignment = .center; row.spacing = 10; row.translatesAutoresizingMaskIntoConstraints = false
        cell.contentView.addSubview(row)
        NSLayoutConstraint.activate([
            row.topAnchor.constraint(equalTo: cell.contentView.topAnchor, constant: 9),
            row.bottomAnchor.constraint(equalTo: cell.contentView.bottomAnchor, constant: -9),
            row.leadingAnchor.constraint(equalTo: cell.contentView.leadingAnchor, constant: 16),
            row.trailingAnchor.constraint(equalTo: cell.contentView.trailingAnchor, constant: -12),
        ])
        return cell
    }

    private func makePickerRow(_ title: String, icon: String, tint: UIColor, value: String) -> UITableViewCell {
        let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
        cell.backgroundColor = RXNativeColor.surface
        cell.accessoryType = .disclosureIndicator
        let badge = makeBadge(icon, tint: tint)
        let lbl = UILabel(); lbl.text = title; lbl.font = RXNativeFont.body; lbl.textColor = RXNativeColor.ink
        let val = UILabel(); val.text = value; val.font = RXNativeFont.body; val.textColor = RXNativeColor.inkSecondary; val.textAlignment = .right; val.numberOfLines = 0
        let row = UIStackView(arrangedSubviews: [badge, lbl, val]); row.axis = .horizontal; row.alignment = .center; row.spacing = 10; row.translatesAutoresizingMaskIntoConstraints = false
        cell.contentView.addSubview(row)
        NSLayoutConstraint.activate([
            row.topAnchor.constraint(equalTo: cell.contentView.topAnchor, constant: 9),
            row.bottomAnchor.constraint(equalTo: cell.contentView.bottomAnchor, constant: -9),
            row.leadingAnchor.constraint(equalTo: cell.contentView.leadingAnchor, constant: 16),
            row.trailingAnchor.constraint(equalTo: cell.contentView.trailingAnchor, constant: -8),
        ])
        return cell
    }

    private func makeValueRow(_ title: String, value: String) -> UITableViewCell {
        let cell = UITableViewCell(style: .value1, reuseIdentifier: nil)
        cell.backgroundColor = RXNativeColor.surface
        cell.textLabel?.text = title
        cell.detailTextLabel?.text = value
        cell.accessoryType = .disclosureIndicator
        return cell
    }

    private func makeActionRow(_ title: String, icon: String, tint: UIColor) -> UITableViewCell {
        let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
        cell.backgroundColor = RXNativeColor.surface
        let badge = makeBadge(icon, tint: tint)
        let lbl = UILabel(); lbl.text = title; lbl.font = RXNativeFont.body; lbl.textColor = tint
        let row = UIStackView(arrangedSubviews: [badge, lbl]); row.axis = .horizontal; row.alignment = .center; row.spacing = 12; row.translatesAutoresizingMaskIntoConstraints = false
        cell.contentView.addSubview(row)
        NSLayoutConstraint.activate([
            row.topAnchor.constraint(equalTo: cell.contentView.topAnchor, constant: 9),
            row.bottomAnchor.constraint(equalTo: cell.contentView.bottomAnchor, constant: -9),
            row.leadingAnchor.constraint(equalTo: cell.contentView.leadingAnchor, constant: 16),
            row.trailingAnchor.constraint(equalTo: cell.contentView.trailingAnchor, constant: -16),
        ])
        return cell
    }

    private func makeSwitchRow(_ title: String, icon: String?, tint: UIColor, isOn: Bool, tag: Int) -> UITableViewCell {
        let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
        cell.backgroundColor = RXNativeColor.surface
        cell.selectionStyle = .none
        let row = UIStackView(); row.axis = .horizontal; row.alignment = .center; row.spacing = 10; row.translatesAutoresizingMaskIntoConstraints = false
        if let icon { row.addArrangedSubview(makeBadge(icon, tint: tint)) }
        let lbl = UILabel(); lbl.text = title; lbl.font = RXNativeFont.body; lbl.textColor = RXNativeColor.ink; lbl.numberOfLines = 0
        row.addArrangedSubview(lbl)
        cell.contentView.addSubview(row)
        NSLayoutConstraint.activate([
            row.topAnchor.constraint(equalTo: cell.contentView.topAnchor, constant: 9),
            row.bottomAnchor.constraint(equalTo: cell.contentView.bottomAnchor, constant: -9),
            row.leadingAnchor.constraint(equalTo: cell.contentView.leadingAnchor, constant: 16),
            row.trailingAnchor.constraint(equalTo: cell.contentView.trailingAnchor, constant: -12),
        ])
        let toggle = UISwitch(); toggle.isOn = isOn; toggle.tag = tag
        toggle.addTarget(self, action: #selector(switchChanged(_:)), for: .valueChanged)
        cell.accessoryView = toggle
        return cell
    }

    private func makeNotesCell() -> UITableViewCell {
        let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
        cell.backgroundColor = RXNativeColor.surface
        cell.selectionStyle = .none
        let tf = UITextField()
        tf.placeholder = String(localized: "Notes / Comment (shown on card & detail)")
        tf.text = draft.comment; tf.tag = 7; tf.font = RXNativeFont.body
        tf.addTarget(self, action: #selector(fieldChanged(_:)), for: .editingChanged)
        tf.translatesAutoresizingMaskIntoConstraints = false
        cell.contentView.addSubview(tf)
        NSLayoutConstraint.activate([
            tf.leadingAnchor.constraint(equalTo: cell.contentView.leadingAnchor, constant: 16),
            tf.trailingAnchor.constraint(equalTo: cell.contentView.trailingAnchor, constant: -16),
            tf.topAnchor.constraint(equalTo: cell.contentView.topAnchor, constant: 11),
            tf.bottomAnchor.constraint(equalTo: cell.contentView.bottomAnchor, constant: -11),
        ])
        return cell
    }

    private func makeDatePickerRow() -> UITableViewCell {
        let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
        cell.backgroundColor = RXNativeColor.surface
        cell.selectionStyle = .none
        cell.textLabel?.text = String(localized: "Renewal Date")
        let picker = UIDatePicker()
        picker.datePickerMode = .date
        picker.preferredDatePickerStyle = .compact
        picker.date = draft.renewalDate
        picker.addTarget(self, action: #selector(dateChanged(_:)), for: .valueChanged)
        cell.accessoryView = picker
        return cell
    }

    private func makePriceCell() -> UITableViewCell {
        let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
        cell.backgroundColor = RXNativeColor.surface
        cell.selectionStyle = .none
        let lbl = UILabel(); lbl.text = String(localized: "Price"); lbl.textColor = RXNativeColor.inkSecondary
        let tf = UITextField()
        tf.placeholder = draft.renewalCurrency == .custom ? "$5/mo" : "9.99"
        tf.text = draft.renewalPrice; tf.tag = 8; tf.textAlignment = .right
        tf.keyboardType = draft.renewalCurrency == .custom ? .default : .decimalPad
        tf.addTarget(self, action: #selector(fieldChanged(_:)), for: .editingChanged)
        let row = UIStackView(arrangedSubviews: [lbl, tf]); row.axis = .horizontal; row.spacing = 10; row.translatesAutoresizingMaskIntoConstraints = false
        cell.contentView.addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: cell.contentView.leadingAnchor, constant: 16),
            row.trailingAnchor.constraint(equalTo: cell.contentView.trailingAnchor, constant: -16),
            row.topAnchor.constraint(equalTo: cell.contentView.topAnchor, constant: 11),
            row.bottomAnchor.constraint(equalTo: cell.contentView.bottomAnchor, constant: -11),
        ])
        return cell
    }

    private func makeAdvancedCell(row: Int) -> UITableViewCell {
        if row == 0 {
            let cell = makeActionRow(String(localized: "Advanced"), icon: "slider.horizontal.3", tint: RXNativeColor.inkSecondary)
            cell.accessoryView = UIImageView(image: UIImage(systemName: showsAdvanced ? "chevron.down" : "chevron.right"))
            return cell
        }
        if row == 1 {
            return makeLabeledFieldCell(String(localized: "SFTP Folder"), icon: "folder", tint: .systemBlue, placeholder: String(localized: "Default: home"), value: draft.startFolder, mono: true, keyboard: .URL, tag: 9)
        }
        if row == 2 {
            let name = draft.startupSnippet.flatMap { id in snippetOptions.first { $0.id == id }?.name } ?? String(localized: "None")
            return makeValueRow(String(localized: "Startup snippet"), value: name)
        }
        if row == 3 {
            return makeSwitchRow(String(localized: "Shell integration"), icon: nil, tint: .systemBlue, isOn: draft.shellIntegration, tag: 1)
        }
        let proxyOffset = draft.proxyCommand.isEmpty ? 0 : 1
        if !draft.proxyCommand.isEmpty, row == 4 {
            let cell = UITableViewCell(style: .subtitle, reuseIdentifier: nil)
            cell.backgroundColor = RXNativeColor.surface
            cell.selectionStyle = .none
            cell.textLabel?.text = String(localized: "Proxy Command (macOS only)")
            cell.textLabel?.font = RXNativeFont.caption
            cell.detailTextLabel?.text = draft.proxyCommand
            cell.detailTextLabel?.font = UIFont.monospacedSystemFont(ofSize: 11, weight: .regular)
            cell.detailTextLabel?.numberOfLines = 0
            return cell
        }
        if row == 4 + proxyOffset {
            let hostName = draft.jumpHostID.map { store.machineGroup[$0].name } ?? String(localized: "None (Direct)")
            return makePickerRow(String(localized: "Jump Host"), icon: "point.topleft.down.to.point.bottomright.curvepath", tint: .systemOrange, value: hostName)
        }
        if row == 5 + proxyOffset {
            return makePickerRow(String(localized: "AI & MCP Access"), icon: "sparkles", tint: .systemPurple, value: draft.agentAccess.localizedTitle)
        }
        let cell = UITableViewCell(style: .subtitle, reuseIdentifier: nil)
        cell.backgroundColor = RXNativeColor.surface
        cell.selectionStyle = .none
        cell.textLabel?.text = String(localized: "Last Banner")
        cell.textLabel?.font = RXNativeFont.caption
        cell.detailTextLabel?.text = banner
        cell.detailTextLabel?.font = UIFont.monospacedSystemFont(ofSize: 11, weight: .regular)
        cell.detailTextLabel?.numberOfLines = 0
        return cell
    }

    private func makeConnectButtonCell() -> UITableViewCell {
        let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
        cell.backgroundColor = .clear
        cell.selectionStyle = .none
        var cfg = UIButton.Configuration.rxProminentGlass()
        cfg.title = connecting ? String(localized: "Connecting…") : String(localized: "Save & Connect")
        cfg.image = connecting ? nil : UIImage(systemName: "terminal")
        cfg.imagePadding = 8
        cfg.baseBackgroundColor = RXNativeColor.accentSolid
        cfg.baseForegroundColor = RXNativeColor.onAccent
        cfg.cornerStyle = .capsule
        cfg.buttonSize = .large
        let btn = UIButton(configuration: cfg)
        btn.isEnabled = canSave && !connecting
        btn.addTarget(self, action: #selector(connectTapped), for: .touchUpInside)
        btn.translatesAutoresizingMaskIntoConstraints = false
        connectButton = btn
        cell.contentView.addSubview(btn)
        NSLayoutConstraint.activate([
            btn.topAnchor.constraint(equalTo: cell.contentView.topAnchor, constant: 2),
            btn.bottomAnchor.constraint(equalTo: cell.contentView.bottomAnchor, constant: -4),
            btn.leadingAnchor.constraint(equalTo: cell.contentView.leadingAnchor),
            btn.trailingAnchor.constraint(equalTo: cell.contentView.trailingAnchor),
        ])
        return cell
    }

    // MARK: Actions & Pickers

    private func autoRegionLabel() -> String {
        var preview = RDMachine(
            remoteAddress: trimmedAddress,
            name: draft.label.trimmingCharacters(in: .whitespaces).isEmpty ? trimmedAddress : draft.label,
            group: draft.group.trimmingCharacters(in: .whitespaces)
        )
        preview.tags = draft.tags.split(separator: ",").map(String.init)
        if let code = preview.detectedRegionCode {
            return "\(String(localized: "Auto")) · \(regionOptionTitle(for: code))"
        }
        return String(localized: "Auto")
    }

    private func regionOptionTitle(for code: String) -> String {
        let flag = RDMachine.flag(for: code) ?? ""
        let name = Locale.current.localizedString(forRegionCode: code) ?? code
        return flag.isEmpty ? name : "\(flag) \(name)"
    }

    private func presentSheetPicker(title: String, options: [(String, () -> Void)]) {
        let sheet = UIAlertController(title: title, message: nil, preferredStyle: .actionSheet)
        for (label, action) in options {
            sheet.addAction(UIAlertAction(title: label, style: .default) { _ in action() })
        }
        sheet.addAction(UIAlertAction(title: String(localized: "Cancel"), style: .cancel))
        if let pop = sheet.popoverPresentationController {
            pop.sourceView = view
            pop.sourceRect = CGRect(x: view.bounds.midX, y: view.bounds.midY, width: 1, height: 1)
        }
        present(sheet, animated: true)
    }

    private func presentKeyPicker() {
        var opts: [(String, () -> Void)] = [(keyOptions.isEmpty ? String(localized: "No keys yet") : String(localized: "None"), { [weak self] in
            self?.draft.key = nil; self?.tableView.reloadSections(IndexSet(integer: 2), with: .none)
        })]
        for k in keyOptions {
            opts.append((k.title, { [weak self] in
                self?.draft.key = k.id; self?.tableView.reloadSections(IndexSet(integer: 2), with: .none)
            }))
        }
        presentSheetPicker(title: String(localized: "SSH Key"), options: opts)
    }

    private func presentRegionPicker() {
        var opts: [(String, () -> Void)] = [(autoRegionLabel(), { [weak self] in
            self?.draft.regionCode = nil; self?.tableView.reloadSections(IndexSet(integer: 3), with: .none)
        })]
        for code in RDMachine.commonRegionCodes {
            opts.append((regionOptionTitle(for: code), { [weak self] in
                self?.draft.regionCode = code; self?.tableView.reloadSections(IndexSet(integer: 3), with: .none)
            }))
        }
        presentSheetPicker(title: String(localized: "Region"), options: opts)
    }

    private func presentCyclePicker() {
        presentSheetPicker(title: String(localized: "Billing Cycle"), options: RDMachine.RenewalCycle.allCases.map { cycle in
            (cycle.localizedTitle, { [weak self] in
                self?.draft.renewalCycle = cycle; self?.tableView.reloadSections(IndexSet(integer: 4), with: .none)
            })
        })
    }

    private func presentCurrencyPicker() {
        presentSheetPicker(title: String(localized: "Currency"), options: RDMachine.RenewalCurrency.allCases.map { cur in
            (cur.pickerLabel, { [weak self] in
                self?.draft.renewalCurrency = cur; self?.tableView.reloadSections(IndexSet(integer: 4), with: .none)
            })
        })
    }

    private func presentRemindPicker() {
        presentSheetPicker(title: String(localized: "Remind Before"), options: remindOptions.map { days in
            (String(localized: "\(days) days"), { [weak self] in
                self?.draft.renewalRemindDays = days; self?.tableView.reloadSections(IndexSet(integer: 4), with: .none)
            })
        })
    }

    private func presentSnippetPicker() {
        var opts: [(String, () -> Void)] = [(String(localized: "None"), { [weak self] in
            self?.draft.startupSnippet = nil; self?.tableView.reloadSections(IndexSet(integer: 5), with: .none)
        })]
        for s in snippetOptions {
            opts.append((s.name, { [weak self] in
                self?.draft.startupSnippet = s.id; self?.tableView.reloadSections(IndexSet(integer: 5), with: .none)
            }))
        }
        presentSheetPicker(title: String(localized: "Startup snippet"), options: opts)
    }

    private func presentJumpPicker() {
        var opts: [(String, () -> Void)] = [(String(localized: "None (Direct)"), { [weak self] in
            self?.draft.jumpHostID = nil; self?.tableView.reloadSections(IndexSet(integer: 5), with: .none)
        })]
        let candidates = store.machineGroup.machines.filter { $0.id != editID }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        for host in candidates {
            opts.append((host.name, { [weak self] in
                self?.draft.jumpHostID = host.id; self?.tableView.reloadSections(IndexSet(integer: 5), with: .none)
            }))
        }
        presentSheetPicker(title: String(localized: "Jump Host"), options: opts)
    }

    private func presentAgentAccessPicker() {
        presentSheetPicker(title: String(localized: "AI & MCP Access"), options: RDMachine.AgentAccess.allCases.map { access in
            (access.localizedTitle, { [weak self] in
                self?.draft.agentAccess = access; self?.tableView.reloadSections(IndexSet(integer: 5), with: .none)
            })
        })
    }

    @objc private func fieldChanged(_ sender: UITextField) {
        let val = sender.text ?? ""
        switch sender.tag {
        case 0:
            let norm = val.replacingOccurrences(of: "。", with: ".")
            if norm != val { sender.text = norm }
            draft.address = norm
            addressError = nil
        case 1: draft.port = val
        case 2: draft.username = val
        case 3: draft.label = val
        case 4: draft.group = val
        case 5: draft.tags = val
        case 6: draft.password = val
        case 7: draft.comment = val
        case 8: draft.renewalPrice = val
        case 9: draft.startFolder = val
        default: break
        }
        syncControls()
    }

    private func credSelected(_ id: String) {
        let next: MobileServerDraft.Credential = switch id {
        case "key": .key
        case "none": .none
        default: .password
        }
        guard next != draft.credential else { return }
        let oldCount = tableView.numberOfRows(inSection: 2)
        let oldFooter = tableView(tableView, titleForFooterInSection: 2)
        draft.credential = next
        credentialsError = nil
        let newCount = tableView(tableView, numberOfRowsInSection: 2)
        let newFooter = tableView(tableView, titleForFooterInSection: 2)
        updateCredPicker(animated: true)
        if (oldFooter == nil) == (newFooter == nil) {
            tableView.performBatchUpdates {
                if oldCount > 1 {
                    tableView.deleteRows(at: (1 ..< oldCount).map { IndexPath(row: $0, section: 2) }, with: .fade)
                }
                if newCount > 1 {
                    tableView.insertRows(at: (1 ..< newCount).map { IndexPath(row: $0, section: 2) }, with: .fade)
                }
            }
            if let footer = tableView.footerView(forSection: 2) {
                footer.textLabel?.text = newFooter
            }
        } else {
            tableView.reloadSections(IndexSet(integer: 2), with: .automatic)
        }
        syncControls()
    }

    @objc private func togglePasswordVisibility() {
        if showsPassword {
            showsPassword = false
            tableView.reloadRows(at: [IndexPath(row: 1, section: 2)], with: .none)
        } else if !isNew, !draft.password.isEmpty {
            TamioUtil.deviceOwnershipAuthenticate { [weak self] ok in
                if ok {
                    self?.showsPassword = true
                    self?.tableView.reloadRows(at: [IndexPath(row: 1, section: 2)], with: .none)
                }
            }
        } else {
            showsPassword = true
            tableView.reloadRows(at: [IndexPath(row: 1, section: 2)], with: .none)
        }
    }

    @objc private func switchChanged(_ sender: UISwitch) {
        if sender.tag == 0 {
            draft.renewalEnabled = sender.isOn
            tableView.reloadSections(IndexSet(integer: 4), with: .automatic)
        } else {
            draft.shellIntegration = sender.isOn
        }
    }

    @objc private func dateChanged(_ sender: UIDatePicker) {
        draft.renewalDate = sender.date
    }

    private func detectRegionFromIP() {
        let host = trimmedAddress
        guard !host.isEmpty, !detectingRegion else { return }
        detectingRegion = true
        HapticsPreference.impact()
        tableView.reloadRows(at: [IndexPath(row: 4, section: 3)], with: .none)
        Task { [weak self] in
            let detected = await MachineGeoLocator.shared.lookupRegionCode(for: host)
            guard let self else { return }
            self.detectingRegion = false
            if let detected {
                self.draft.regionCode = detected
                HapticsPreference.impact()
            }
            self.tableView.reloadSections(IndexSet(integer: 3), with: .none)
        }
    }

    // MARK: Load / Save / Connect

    private func loadDraft() {
        defer { loaded = draft }
        guard let machine = editID else {
            if let first = keyOptions.first(where: { !$0.usesAgent }) {
                draft.credential = .key
                draft.key = first.id
            }
            return
        }
        let read = store.machineGroup[machine]
        draft.address = read.remoteAddress
        draft.label = read.name == read.remoteAddress ? "" : read.name
        draft.port = read.remotePort.isEmpty ? "22" : read.remotePort
        draft.group = read.group
        draft.tags = read.tags.joined(separator: ", ")
        draft.regionCode = read.regionCode
        draft.comment = read.comment
        draft.startFolder = read.startsInHomeFolder ? "" : read.fileTransferLoginPath
        draft.startupSnippet = read.startupSnippet
        draft.proxyCommand = read.proxyCommand
        draft.jumpHostID = read.jumpHostIDs.first
        draft.shellIntegration = read.shellIntegration
        draft.agentAccess = read.agentAccess
        draft.renewalEnabled = read.renewalEnabled
        if let date = read.renewalDate { draft.renewalDate = date }
        draft.renewalCycle = read.renewalCycle
        draft.renewalCurrency = read.renewalCurrency
        draft.renewalPrice = read.renewalPrice
        draft.renewalRemindDays = read.renewalRemindDays
        banner = read.lastBanner
        showsAdvanced = read.startupSnippet != nil
            || !read.startsInHomeFolder
            || !read.proxyCommand.isEmpty
            || !read.jumpHostIDs.isEmpty
            || read.shellIntegration
            || read.agentAccess != .full

        let identity = read.associatedIdentity.flatMap(UUID.init(uuidString:)).map { store.identityGroup[$0] }
        let user = read.loginUsername(with: identity)
        draft.username = user == RDMachine.defaultUsername && read.username.isEmpty ? "" : user
        if read.signsInWithoutCredentials {
            draft.credential = .none
            return
        }
        guard let identity, identity.hasCredentials else { return }
        if identity.privateKey.isEmpty, !identity.usesAgent {
            draft.password = identity.password
            draft.credential = .password
        } else {
            draft.key = identity.id
            draft.credential = .key
        }
    }

    private var existingPrivateIdentity: RDIdentity? {
        guard let editID,
              let raw = store.machineGroup[editID].associatedIdentity,
              let id = UUID(uuidString: raw)
        else { return nil }
        let identity = store.identityGroup[id]
        return identity.isPrivate ? identity : nil
    }

    private func credentialsToUse() -> RDIdentity? {
        switch draft.credential {
        case .none: return nil
        case .key: return draft.key.map { store.identityGroup[$0] }
        case .password:
            guard !draft.password.isEmpty else { return nil }
            var identity = existingPrivateIdentity ?? RDIdentity(authenticAutomatically: false)
            identity.username = ""
            identity.password = draft.password
            identity.privateKey = ""
            identity.publicKey = ""
            identity.authenticAutomatically = false
            identity.isPrivate = true
            return identity
        }
    }

    private func credentialsProblem() -> String? {
        switch draft.credential {
        case .password where draft.password.isEmpty:
            return String(localized: "Type the password.")
        case .key where draft.key == nil:
            return keyOptions.isEmpty ? String(localized: "Add a key with New Key…") : String(localized: "Choose a key, or add one with New Key…")
        case .key:
            if let keyID = draft.key, store.identityGroup[keyID].usesAgent {
                return String(localized: "SSH agent keys are only available on macOS.")
            }
            return nil
        default:
            return nil
        }
    }

    private struct SavePayload {
        let machine: RDMachine
        let upsertPrivateIdentity: RDIdentity?
        let deletePrivateIdentityID: RDIdentity.ID?
    }

    private func buildSavePayload(banner capturedBanner: String? = nil) -> SavePayload {
        var target = editID.map { store.machineGroup[$0] } ?? RDMachine(lastConnection: Date(timeIntervalSince1970: 0))
        if target.remoteAddress != trimmedAddress { target.clearGeoLocation() }
        target.remoteAddress = trimmedAddress
        target.remotePort = draft.port
        target.username = trimmedUsername
        target.name = draft.label.trimmingCharacters(in: .whitespaces).isEmpty ? trimmedAddress : draft.label.trimmingCharacters(in: .whitespaces)
        target.group = draft.group.trimmingCharacters(in: .whitespaces)
        target.tags = draft.tags.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        target.regionCode = draft.regionCode
        target.comment = draft.comment
        target.fileTransferLoginPath = draft.startFolder.trimmingCharacters(in: .whitespaces)
        target.startupSnippet = draft.startupSnippet
        target.proxyCommand = draft.proxyCommand
        target.jumpHostIDs = draft.jumpHostID.map { [$0] } ?? []
        target.shellIntegration = draft.shellIntegration
        target.agentAccess = draft.agentAccess
        target.renewalEnabled = draft.renewalEnabled
        target.renewalDate = draft.renewalEnabled ? draft.renewalDate : nil
        target.renewalCycle = draft.renewalCycle
        target.renewalCurrency = draft.renewalCurrency
        target.renewalPrice = draft.renewalPrice
        target.renewalRemindDays = draft.renewalRemindDays

        let previousPrivate = existingPrivateIdentity
        let identity = credentialsToUse()
        target.associatedIdentity = identity?.id.uuidString
        target.signsInWithoutCredentials = draft.credential == .none
        if let capturedBanner {
            target.lastBanner = capturedBanner
            target.lastConnection = Date()
        }
        return SavePayload(
            machine: target,
            upsertPrivateIdentity: (identity?.isPrivate == true) ? identity : nil,
            deletePrivateIdentityID: (previousPrivate != nil && previousPrivate?.id != identity?.id) ? previousPrivate?.id : nil
        )
    }

    private static func commit(_ payload: SavePayload) {
        let store = TamioStore.shared
        if payload.upsertPrivateIdentity != nil || payload.deletePrivateIdentityID != nil {
            var identities = store.identityGroup
            if let identity = payload.upsertPrivateIdentity { identities.insert(identity) }
            if let removed = payload.deletePrivateIdentityID { identities.delete(removed) }
            store.identityGroup = identities
        }
        store.machineGroup.insert(payload.machine)
        if !payload.machine.isLocalOrPrivateAddress, payload.machine.detectedRegionCode == nil || payload.machine.geoLocation == nil {
            let savedID = payload.machine.id
            Task { await MachineGeoLocator.shared.resolveAndPersistIfNeeded(machineID: savedID, in: store) }
        }
    }

    @objc private func requestClose() {
        guard isDirty else { onClose(); return }
        UIBridge.requiresConfirmation(
            message: isNew ? String(localized: "Discard this new server?") : String(localized: "Discard your changes?"),
            confirmTitle: String(localized: "Discard"),
            destructive: true
        ) { [weak self] confirmed in
            if confirmed { self?.onClose() }
        }
    }

    @objc private func saveAndClose() {
        guard canSave, !isSaving else { return }
        isSaving = true
        let payload = buildSavePayload()
        loaded = draft
        onClose()
        DispatchQueue.main.async { Self.commit(payload) }
    }

    @objc private func connectTapped() {
        guard canSave, !connecting else { return }
        view.endEditing(true)
        addressError = nil
        credentialsError = credentialsProblem()
        tableView.reloadSections(IndexSet([1, 2]), with: .none)
        guard credentialsError == nil else { return }
        if !draft.proxyCommand.isEmpty {
            addressError = String(localized: "Proxy commands are only supported on macOS.")
            tableView.reloadSections(IndexSet(integer: 1), with: .none)
            return
        }
        connecting = true
        syncControls()
        let host = trimmedAddress
        let port = draft.port
        let username = trimmedUsername
        let chosen = credentialsToUse()
        let timeout = store.timeoutNumber

        DispatchQueue.global().async { [weak self] in
            let shell = NSRemoteShell.configured(host: host, port: port, timeout: timeout)
            shell.requestConnectAndWait()
            guard shell.isConnected else {
                let refusal = shell.hostKeyRefusal
                let failure = shell.getLastError()
                shell.destroyPermanently()
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    self.connecting = false
                    self.addressError = refusal ?? failure ?? String(localized: "Could not reach \(host) on port \(port).")
                    self.tableView.reloadSections(IndexSet(integer: 1), with: .none)
                    self.syncControls()
                }
                return
            }
            if let chosen { chosen.callAuthenticationWith(remote: shell, username: username) }
            else { shell.authenticateWithoutCredentials(username) }
            let authenticated = shell.isAuthenticated
            let wanted = authenticated ? nil : shell.getLastError()
            let remoteBanner = shell.remoteBanner ?? ""
            shell.destroyPermanently()

            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.connecting = false
                if authenticated {
                    let payload = self.buildSavePayload(banner: remoteBanner)
                    self.loaded = self.draft
                    self.onClose()
                    DispatchQueue.main.async {
                        Self.commit(payload)
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                            TerminalManager.shared.begin(for: payload.machine.id)
                        }
                    }
                } else if let chosen {
                    let refused = String(localized: "\(host) did not accept this key for \(username). Add its public key to ~/.ssh/authorized_keys there.")
                    let base = chosen.privateKey.isEmpty ? String(localized: "\(username) could not sign in to \(host) with this password.") : refused
                    self.credentialsError = [base, wanted].compactMap { m in
                        guard let m, !m.isEmpty else { return nil }
                        return m
                    }.joined(separator: " ")
                    self.tableView.reloadSections(IndexSet(integer: 2), with: .none)
                } else {
                    self.credentialsError = [String(localized: "\(host) did not let \(username) in without a password or key."), wanted].compactMap(\.self).joined(separator: " ")
                    self.tableView.reloadSections(IndexSet(integer: 2), with: .none)
                }
                self.syncControls()
            }
        }
    }
}
