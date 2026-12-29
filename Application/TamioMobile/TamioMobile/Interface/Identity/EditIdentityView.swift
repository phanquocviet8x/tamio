//
//  EditIdentityView.swift
//  TamioMobile
//
//  Pure UIKit credential editor aligned with the Mac app: SSH keys (generate
//  Ed25519, import via `UIDocumentPickerViewController`, paste, sealed private
//  key display), legacy password identities, and read-only preservation for
//  macOS SSH agent identities synced via iCloud.
//

import TamioDesign
import TamioModule
import UIKit
import UniformTypeIdentifiers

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
        method = identity.usesAgent ? .agent : (identity.privateKey.isEmpty && !identity.password.isEmpty ? .password : .key)
        agentSocket = identity.agentSocket ?? ""
        password = identity.password
        privateKey = identity.privateKey
        publicKey = identity.publicKey
        comment = identity.comment
        automatic = identity.authenticAutomatically
    }

    var trimmedPrivateKey: String {
        privateKey.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var problem: String? {
        switch method {
        case .password:
            return password.isEmpty ? String(localized: "Type the password.") : nil
        case .agent:
            return nil
        case .key:
            if trimmedPrivateKey.isEmpty {
                return String(localized: "Paste, load, or generate a private key.")
            }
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
        result.group = group.trimmingCharacters(in: .whitespaces)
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

@MainActor
final class EditIdentityTableController: UITableViewController, UITextViewDelegate, UIDocumentPickerDelegate {
    private let store = TamioStore.shared
    private var editID: UUID?
    private let embedded: Bool
    private let onSaved: ((RDIdentity.ID) -> Void)?
    private let onClose: () -> Void

    private var draft = IdentityDraft()
    private var showsSecret = false
    private let methodPicker = RXMailCategoryPickerView(compact: true, scrollEnabled: true, horizontalPadding: 12)
    private lazy var methodPickerCell: UITableViewCell = makeMethodPickerCell()
    private var savedPrivateKey = false
    private var allowsPassword = false
    private var allowsAgent = false
    private var pickingPublicKey = false

    private weak var saveButton: UIBarButtonItem?

    private var isNew: Bool { editID == nil }
    private var original: RDIdentity? { editID.map { store.identityGroup[$0] } }
    private var existingGroups: [String] {
        Set(store.identityGroup.shared.map(\.group)).filter { !$0.isEmpty }.sorted()
    }
    private var usedBy: [String] {
        guard let editID else { return [] }
        return store.machineGroup.machines.filter { $0.associatedIdentity == editID.uuidString }.map(\.name)
    }
    private var algorithm: String? {
        RDIdentity.keyAlgorithm(publicKey: draft.publicKey, privateKey: draft.privateKey)
    }

    init(editID: UUID?, embedded: Bool, onSaved: ((RDIdentity.ID) -> Void)?, onClose: @escaping () -> Void) {
        self.editID = editID
        self.embedded = embedded
        self.onSaved = onSaved
        self.onClose = onClose
        super.init(style: .insetGrouped)
        loadDraft()
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    func updateEditID(_ next: UUID?) {
        guard next != editID else { return }
        editID = next
        loadDraft()
        tableView.reloadData()
        syncNav()
    }

    private func loadDraft() {
        if let original {
            draft = IdentityDraft(original)
            savedPrivateKey = !original.privateKey.isEmpty
            allowsPassword = draft.method == .password
            allowsAgent = draft.method == .agent
        } else {
            draft = IdentityDraft()
            savedPrivateKey = false
            allowsPassword = false
            allowsAgent = false
        }
        showsSecret = false
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        tableView.applySoftTopEdgeEffect()
        tableView.backgroundColor = RXNativeColor.window
        tableView.keyboardDismissMode = .onDrag
        tableView.rowHeight = UITableView.automaticDimension
        tableView.estimatedRowHeight = 48
        syncNav()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        syncNav()
    }

    private func syncNav() {
        title = isNew ? String(localized: "New SSH Key") : (draft.name.isEmpty ? String(localized: "Edit Identity") : draft.name)
        if !embedded {
            navigationItem.leftBarButtonItem = UIBarButtonItem(title: String(localized: "Cancel"), style: .plain, target: self, action: #selector(handleCancel))
        }
        let save = UIBarButtonItem(title: isNew ? String(localized: "Add Key") : String(localized: "Save"), style: .done, target: self, action: #selector(handleSave))
        save.isEnabled = canSave()
        saveButton = save
        navigationItem.rightBarButtonItem = save
    }

    private func canSave() -> Bool {
        draft.isValid && (isNew || original.map { draft.differs(from: $0) } == true)
    }

    private enum SectionKind {
        case usedBy, general, method, agent, password, privateKey, publicKey, passphrase, problem, delete
    }

    private var sections: [SectionKind] {
        var list: [SectionKind] = []
        if !usedBy.isEmpty { list.append(.usedBy) }
        list.append(.general)
        if allowsPassword || allowsAgent { list.append(.method) }
        switch draft.method {
        case .agent: list.append(.agent)
        case .password: list.append(.password)
        case .key: list.append(contentsOf: [.privateKey, .publicKey, .passphrase])
        }
        if draft.problem != nil, !(draft.method == .key && draft.trimmedPrivateKey.isEmpty) {
            list.append(.problem)
        }
        if editID != nil { list.append(.delete) }
        return list
    }

    override func numberOfSections(in _: UITableView) -> Int { sections.count }

    override func tableView(_: UITableView, titleForHeaderInSection section: Int) -> String? {
        switch sections[section] {
        case .general: String(localized: "General")
        case .method: String(localized: "Authentication")
        case .agent: String(localized: "SSH Agent")
        case .password: String(localized: "Password")
        case .privateKey: String(localized: "Private Key")
        case .publicKey: String(localized: "Public Key")
        case .passphrase: String(localized: "Passphrase")
        default: nil
        }
    }

    override func tableView(_: UITableView, titleForFooterInSection section: Int) -> String? {
        switch sections[section] {
        case .privateKey:
            if draft.privateKey.isEmpty { return String(localized: "Ed25519, RSA and ECDSA keys work, in OpenSSH or PEM format.") }
            if savedPrivateKey { return String(localized: "Private keys are sealed once saved and cannot be viewed again.") }
            return nil
        case .publicKey:
            return String(localized: "Goes in the server's ~/.ssh/authorized_keys. Optional for signing in.")
        default:
            return nil
        }
    }

    override func tableView(_: UITableView, numberOfRowsInSection section: Int) -> Int {
        switch sections[section] {
        case .usedBy, .method, .password, .passphrase, .problem, .delete: 1
        case .general: 3
        case .agent: 1 + (draft.agentSocket.isEmpty ? 0 : 1) + (draft.publicKey.isEmpty ? 0 : 2)
        case .privateKey: (!draft.privateKey.isEmpty && savedPrivateKey) ? 1 : (draft.privateKey.isEmpty ? 4 : 5)
        case .publicKey: draft.publicKey.isEmpty ? 3 : 4
        }
    }

    override func tableView(_: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let kind = sections[indexPath.section]
        switch kind {
        case .usedBy:
            let names = usedBy.prefix(4).joined(separator: ", ")
            let more = usedBy.count > 4 ? " " + String(localized: "and \(usedBy.count - 4) more") : ""
            return makeTextCell(String(localized: "Used by \(names)\(more)"), color: RXNativeColor.inkSecondary, font: RXNativeFont.help)
        case .general:
            switch indexPath.row {
            case 0:
                return makeFieldCell(placeholder: draft.method == .password ? String(localized: "Office password") : String(localized: "Deploy key"), text: draft.name, tag: 0)
            case 1:
                return makeGroupCell()
            default:
                return makeFieldCell(placeholder: String(localized: "Comment (optional)"), text: draft.comment, tag: 2)
            }
        case .method:
            updateMethodPicker(animated: false)
            return methodPickerCell
        case .agent:
            if indexPath.row == 0 {
                return makeTextCell(String(localized: "This identity uses an SSH agent on macOS. iOS cannot connect to external SSH agents; its configuration is kept intact so Mac sync continues working."), color: RXNativeColor.inkSecondary, font: RXNativeFont.help)
            }
            if !draft.agentSocket.isEmpty, indexPath.row == 1 {
                return makeTextCell(draft.agentSocket, color: RXNativeColor.inkSecondary, font: UIFont.monospacedSystemFont(ofSize: 12, weight: .regular))
            }
            let pubRow = draft.agentSocket.isEmpty ? 1 : 2
            if indexPath.row == pubRow {
                return makeTextCell(draft.publicKey, color: RXNativeColor.inkSecondary, font: UIFont.monospacedSystemFont(ofSize: 11, weight: .regular))
            }
            return makeActionCell(title: String(localized: "Copy Public Key"), symbol: "doc.on.clipboard", tint: RXNativeColor.accent)
        case .password:
            return makeSecretCell(placeholder: String(localized: "Password"), value: draft.password, protectWithBiometrics: !isNew)
        case .passphrase:
            return makeSecretCell(placeholder: String(localized: "Passphrase (optional)"), value: draft.password, protectWithBiometrics: !isNew && !draft.password.isEmpty)
        case .privateKey:
            if !draft.privateKey.isEmpty, savedPrivateKey {
                return makeSealedKeyCell()
            }
            switch indexPath.row {
            case 0: return makeKeyEditorCell(text: draft.privateKey, tag: 10, minHeight: 110)
            case 1: return makeActionCell(title: String(localized: "Generate Ed25519 Key"), symbol: "key", tint: RXNativeColor.accent)
            case 2: return makeActionCell(title: String(localized: "Import from File…"), symbol: "square.and.arrow.down", tint: RXNativeColor.accent)
            case 3: return makeActionCell(title: String(localized: "Paste from Clipboard"), symbol: "doc.on.clipboard", tint: RXNativeColor.accent)
            default: return makeActionCell(title: String(localized: "Clear Private Key"), symbol: "trash", tint: RXNativeColor.danger)
            }
        case .publicKey:
            let hasPub = !draft.publicKey.isEmpty
            switch indexPath.row {
            case 0: return makeKeyEditorCell(text: draft.publicKey, tag: 11, minHeight: 72)
            case 1 where hasPub: return makeActionCell(title: String(localized: "Copy Public Key"), symbol: "doc.on.clipboard", tint: RXNativeColor.accent)
            case (hasPub ? 2 : 1): return makeActionCell(title: String(localized: "Import from File…"), symbol: "square.and.arrow.down", tint: RXNativeColor.accent)
            default: return makeActionCell(title: String(localized: "Paste from Clipboard"), symbol: "doc.on.clipboard", tint: RXNativeColor.accent)
            }
        case .problem:
            return makeTextCell(draft.problem ?? "", color: RXNativeColor.danger, font: RXNativeFont.help)
        case .delete:
            return makeActionCell(title: String(localized: "Delete Identity"), symbol: "trash", tint: RXNativeColor.danger)
        }
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        let kind = sections[indexPath.section]
        switch kind {
        case .agent:
            let copyRow = (draft.agentSocket.isEmpty ? 1 : 2) + 1
            if indexPath.row == copyRow { UIBridge.sendPasteboard(str: draft.publicKey) }
        case .privateKey:
            if !draft.privateKey.isEmpty, savedPrivateKey { return }
            switch indexPath.row {
            case 1: generateEd25519()
            case 2: pickKeyFile(publicKey: false)
            case 3: loadPrivateKey(str: UIPasteboard.general.string)
            case 4: draft.privateKey = ""; tableView.reloadData(); syncNav()
            default: break
            }
        case .publicKey:
            let hasPub = !draft.publicKey.isEmpty
            if hasPub, indexPath.row == 1 {
                UIBridge.sendPasteboard(str: draft.publicKey)
            } else if indexPath.row == (hasPub ? 2 : 1) {
                pickKeyFile(publicKey: true)
            } else if indexPath.row == (hasPub ? 3 : 2) {
                loadPublicKey(str: UIPasteboard.general.string)
            }
        case .delete:
            if let editID {
                IdentityActions.delete(editID)
                if !embedded { onClose() }
            }
        default: break
        }
    }

    // MARK: Cell Builders

    private func makeTextCell(_ text: String, color: UIColor, font: UIFont) -> UITableViewCell {
        let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
        cell.backgroundColor = RXNativeColor.surface
        cell.selectionStyle = .none
        cell.textLabel?.text = text
        cell.textLabel?.textColor = color
        cell.textLabel?.font = font
        cell.textLabel?.numberOfLines = 0
        return cell
    }

    private func makeActionCell(title: String, symbol: String, tint: UIColor) -> UITableViewCell {
        let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
        cell.backgroundColor = RXNativeColor.surface
        var cfg = cell.defaultContentConfiguration()
        cfg.image = UIImage(systemName: symbol)
        cfg.imageProperties.preferredSymbolConfiguration = .init(pointSize: 16, weight: .medium)
        cfg.imageProperties.maximumSize = CGSize(width: 22, height: 22)
        cfg.imageProperties.tintColor = tint
        cfg.text = title
        cfg.textProperties.color = tint
        cell.contentConfiguration = cfg
        return cell
    }

    private func applyPlaceholder(_ text: String, to tf: UITextField) {
        tf.attributedPlaceholder = NSAttributedString(
            string: text,
            attributes: [.foregroundColor: RXNativeColor.inkTertiary]
        )
    }

    private func makeFieldCell(placeholder: String, text: String, tag: Int) -> UITableViewCell {
        let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
        cell.backgroundColor = RXNativeColor.surface
        cell.selectionStyle = .none
        let tf = UITextField()
        applyPlaceholder(placeholder, to: tf)
        tf.text = text
        tf.tag = tag
        tf.autocorrectionType = .no
        tf.font = RXNativeFont.body
        tf.textColor = RXNativeColor.ink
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

    private func makeGroupCell() -> UITableViewCell {
        let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
        cell.backgroundColor = RXNativeColor.surface
        cell.selectionStyle = .none
        let tf = UITextField()
        applyPlaceholder(String(localized: "Group (optional)"), to: tf)
        tf.text = draft.group
        tf.tag = 1
        tf.autocapitalizationType = .none
        tf.font = RXNativeFont.body
        tf.textColor = RXNativeColor.ink
        tf.addTarget(self, action: #selector(fieldChanged(_:)), for: .editingChanged)
        let row = UIStackView(arrangedSubviews: [tf])
        row.axis = .horizontal
        row.spacing = 8
        row.translatesAutoresizingMaskIntoConstraints = false
        if !existingGroups.isEmpty {
            let btn = UIButton(type: .system)
            btn.setImage(UIImage(systemName: "chevron.down"), for: .normal)
            btn.tintColor = RXNativeColor.inkSecondary
            btn.showsMenuAsPrimaryAction = true
            btn.menu = UIMenu(children: existingGroups.map { g in
                UIAction(title: g) { [weak self, weak tf] _ in
                    self?.draft.group = g
                    tf?.text = g
                    self?.syncNav()
                }
            })
            row.addArrangedSubview(btn)
        }
        cell.contentView.addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: cell.contentView.leadingAnchor, constant: 16),
            row.trailingAnchor.constraint(equalTo: cell.contentView.trailingAnchor, constant: -16),
            row.topAnchor.constraint(equalTo: cell.contentView.topAnchor, constant: 11),
            row.bottomAnchor.constraint(equalTo: cell.contentView.bottomAnchor, constant: -11),
        ])
        return cell
    }

    private func makeSealedKeyCell() -> UITableViewCell {
        let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
        cell.backgroundColor = RXNativeColor.surface
        cell.selectionStyle = .none
        let lock = UIImageView(image: UIImage(systemName: "lock.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .semibold)))
        lock.tintColor = RXNativeColor.inkSecondary
        lock.contentMode = .scaleAspectFit
        lock.setContentHuggingPriority(.required, for: .horizontal)
        lock.setContentCompressionResistancePriority(.required, for: .horizontal)
        let dots = UILabel(); dots.text = "••••••"; dots.font = UIFont.monospacedSystemFont(ofSize: 12, weight: .regular); dots.textColor = RXNativeColor.inkSecondary
        let alg = UILabel(); alg.text = algorithm.map { $0 == "ed25519" ? "Ed25519" : $0.uppercased() } ?? String(localized: "Private key"); alg.font = RXNativeFont.body; alg.textColor = RXNativeColor.ink
        var cfg = UIButton.Configuration.rxGlass(); cfg.title = String(localized: "Replace…"); cfg.buttonSize = .small; cfg.cornerStyle = .capsule
        let btn = UIButton(configuration: cfg)
        btn.addTarget(self, action: #selector(replacePrivateKey), for: .touchUpInside)
        let row = UIStackView(arrangedSubviews: [lock, dots, alg, UIView(), btn])
        row.axis = .horizontal; row.alignment = .center; row.spacing = 8
        row.translatesAutoresizingMaskIntoConstraints = false
        cell.contentView.addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: cell.contentView.leadingAnchor, constant: 16),
            row.trailingAnchor.constraint(equalTo: cell.contentView.trailingAnchor, constant: -16),
            row.topAnchor.constraint(equalTo: cell.contentView.topAnchor, constant: 10),
            row.bottomAnchor.constraint(equalTo: cell.contentView.bottomAnchor, constant: -10),
        ])
        return cell
    }

    private func makeKeyEditorCell(text: String, tag: Int, minHeight: CGFloat) -> UITableViewCell {
        let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
        cell.backgroundColor = RXNativeColor.surface
        cell.selectionStyle = .none
        let tv = UITextView()
        tv.text = text
        tv.tag = tag
        tv.font = UIFont.monospacedSystemFont(ofSize: 11.5, weight: .regular)
        tv.textColor = RXNativeColor.ink
        tv.backgroundColor = .clear
        tv.autocapitalizationType = .none
        tv.autocorrectionType = .no
        tv.delegate = self
        tv.translatesAutoresizingMaskIntoConstraints = false
        cell.contentView.addSubview(tv)
        NSLayoutConstraint.activate([
            tv.leadingAnchor.constraint(equalTo: cell.contentView.leadingAnchor, constant: 12),
            tv.trailingAnchor.constraint(equalTo: cell.contentView.trailingAnchor, constant: -12),
            tv.topAnchor.constraint(equalTo: cell.contentView.topAnchor, constant: 8),
            tv.bottomAnchor.constraint(equalTo: cell.contentView.bottomAnchor, constant: -8),
            tv.heightAnchor.constraint(greaterThanOrEqualToConstant: minHeight),
        ])
        return cell
    }

    private func makeSecretCell(placeholder: String, value: String, protectWithBiometrics: Bool) -> UITableViewCell {
        let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
        cell.backgroundColor = RXNativeColor.surface
        cell.selectionStyle = .none
        let tf = UITextField()
        applyPlaceholder(placeholder, to: tf)
        tf.text = value
        tf.tag = 3
        tf.isSecureTextEntry = !showsSecret
        tf.autocapitalizationType = .none
        tf.autocorrectionType = .no
        tf.font = RXNativeFont.body
        tf.textColor = RXNativeColor.ink
        tf.addTarget(self, action: #selector(fieldChanged(_:)), for: .editingChanged)
        let eye = UIButton(type: .system)
        eye.setImage(UIImage(systemName: showsSecret ? "eye.slash" : "eye"), for: .normal)
        eye.tintColor = RXNativeColor.inkSecondary
        eye.tag = protectWithBiometrics ? 1 : 0
        eye.addTarget(self, action: #selector(toggleSecret(_:)), for: .touchUpInside)
        let row = UIStackView(arrangedSubviews: [tf, eye])
        row.axis = .horizontal; row.spacing = 8
        row.translatesAutoresizingMaskIntoConstraints = false
        cell.contentView.addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: cell.contentView.leadingAnchor, constant: 16),
            row.trailingAnchor.constraint(equalTo: cell.contentView.trailingAnchor, constant: -12),
            row.topAnchor.constraint(equalTo: cell.contentView.topAnchor, constant: 10),
            row.bottomAnchor.constraint(equalTo: cell.contentView.bottomAnchor, constant: -10),
        ])
        return cell
    }

    // MARK: Actions

    func textViewDidChange(_ textView: UITextView) {
        if textView.tag == 10 { draft.privateKey = textView.text ?? "" }
        if textView.tag == 11 { draft.publicKey = textView.text ?? "" }
        syncNav()
    }

    @objc private func fieldChanged(_ sender: UITextField) {
        switch sender.tag {
        case 0: draft.name = sender.text ?? ""
        case 1: draft.group = sender.text ?? ""
        case 2: draft.comment = sender.text ?? ""
        case 3: draft.password = sender.text ?? ""
        default: break
        }
        syncNav()
    }

    private func makeMethodPickerCell() -> UITableViewCell {
        let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
        cell.backgroundColor = RXNativeColor.surface
        cell.selectionStyle = .none
        methodPicker.onSelect = { [weak self] id in
            self?.methodSelected(id)
        }
        methodPicker.translatesAutoresizingMaskIntoConstraints = false
        cell.contentView.addSubview(methodPicker)
        NSLayoutConstraint.activate([
            methodPicker.leadingAnchor.constraint(equalTo: cell.contentView.leadingAnchor),
            methodPicker.trailingAnchor.constraint(equalTo: cell.contentView.trailingAnchor),
            methodPicker.topAnchor.constraint(equalTo: cell.contentView.topAnchor, constant: 8),
            methodPicker.bottomAnchor.constraint(equalTo: cell.contentView.bottomAnchor, constant: -8),
            methodPicker.heightAnchor.constraint(equalToConstant: 40),
        ])
        updateMethodPicker(animated: false)
        return cell
    }

    private func updateMethodPicker(animated: Bool) {
        var items: [RXMailPickerItem] = [
            RXMailPickerItem(
                id: "key",
                title: String(localized: "SSH key"),
                systemImage: "key.horizontal.fill",
                tint: .systemBlue,
                showsTitleWhenUnselected: true
            ),
        ]
        if allowsAgent {
            items.append(RXMailPickerItem(
                id: "agent",
                title: String(localized: "SSH agent"),
                systemImage: "person.badge.key.fill",
                tint: .systemIndigo,
                showsTitleWhenUnselected: true
            ))
        }
        if allowsPassword {
            items.append(RXMailPickerItem(
                id: "password",
                title: String(localized: "Password"),
                systemImage: "key.fill",
                tint: .systemOrange,
                showsTitleWhenUnselected: true
            ))
        }
        let selected: String = switch draft.method {
        case .key: "key"
        case .agent: allowsAgent ? "agent" : "key"
        case .password: allowsPassword ? "password" : "key"
        }
        methodPicker.configure(items: items, selectedID: selected, animated: animated)
    }

    private func methodSelected(_ id: String) {
        let next: IdentityDraft.Method = switch id {
        case "agent" where allowsAgent: .agent
        case "password" where allowsPassword: .password
        default: .key
        }
        guard next != draft.method else { return }
        let oldSections = sections
        let oldMethodIdx = oldSections.firstIndex(of: .method)
        draft.method = next
        let newSections = sections
        updateMethodPicker(animated: true)
        if let methodIdx = oldMethodIdx, newSections.firstIndex(of: .method) == methodIdx {
            tableView.performBatchUpdates {
                if methodIdx + 1 < oldSections.count {
                    tableView.deleteSections(IndexSet((methodIdx + 1) ..< oldSections.count), with: .fade)
                }
                if methodIdx + 1 < newSections.count {
                    tableView.insertSections(IndexSet((methodIdx + 1) ..< newSections.count), with: .fade)
                }
            }
            if let generalIdx = newSections.firstIndex(of: .general),
               let cell = tableView.cellForRow(at: IndexPath(row: 0, section: generalIdx)),
               let tf = cell.contentView.viewWithTag(0) as? UITextField
            {
                applyPlaceholder(draft.method == .password ? String(localized: "Office password") : String(localized: "Deploy key"), to: tf)
            }
        } else {
            tableView.reloadData()
        }
        syncNav()
    }

    @objc private func toggleSecret(_ sender: UIButton) {
        if showsSecret {
            showsSecret = false
            tableView.reloadData()
        } else if sender.tag == 1 {
            TamioUtil.deviceOwnershipAuthenticate { [weak self] ok in
                if ok { self?.showsSecret = true; self?.tableView.reloadData() }
            }
        } else {
            showsSecret = true
            tableView.reloadData()
        }
    }

    private func generateEd25519() {
        let comment = draft.name.isEmpty ? "tamio" : draft.name.replacingOccurrences(of: " ", with: "-")
        let pair = SSHKeyGenerator.ed25519(comment: comment)
        draft.privateKey = pair.privateKey
        draft.publicKey = pair.publicKey
        draft.password = ""
        savedPrivateKey = true
        if draft.name.isEmpty { draft.name = "Ed25519 key" }
        tableView.reloadData()
        syncNav()
    }

    @objc private func replacePrivateKey() {
        UIBridge.requiresConfirmation(
            message: String(localized: "Replace this private key?"),
            informative: String(localized: "The saved key is discarded when you save. Servers that trust it will not accept a new key until its public key is added."),
            confirmTitle: String(localized: "Replace"),
            destructive: true
        ) { [weak self] confirmed in
            guard confirmed, let self else { return }
            self.draft.privateKey = ""
            self.draft.publicKey = ""
            self.draft.password = ""
            self.savedPrivateKey = false
            self.tableView.reloadData()
            self.syncNav()
        }
    }

    private func pickKeyFile(publicKey: Bool) {
        pickingPublicKey = publicKey
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.item], asCopy: true)
        picker.allowsMultipleSelection = false
        picker.delegate = self
        present(picker, animated: true)
    }

    func documentPicker(_: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        guard let url = urls.first, let data = try? Data(contentsOf: url), let string = String(data: data, encoding: .utf8) else {
            UIBridge.presentError(with: String(localized: "The file could not be read as text."))
            return
        }
        if pickingPublicKey { loadPublicKey(str: string) } else { loadPrivateKey(str: string) }
    }

    private func loadPrivateKey(str: String?) {
        guard let raw = str?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            UIBridge.presentError(with: String(localized: "Nothing to paste."))
            return
        }
        if raw.contains("PRIVATE KEY") || PuTTYKeyConverter.isPuTTYKey(raw) {
            draft.privateKey = raw
            savedPrivateKey = false
            tableView.reloadData()
            syncNav()
        } else {
            UIBridge.requiresConfirmation(
                message: String(localized: "This does not look like a private key. Load it anyway?"),
                confirmTitle: String(localized: "Load"),
                destructive: false
            ) { [weak self] confirmed in
                guard confirmed, let self else { return }
                self.draft.privateKey = raw
                self.savedPrivateKey = false
                self.tableView.reloadData()
                self.syncNav()
            }
        }
    }

    private func loadPublicKey(str: String?) {
        guard let raw = str?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            UIBridge.presentError(with: String(localized: "Nothing to paste."))
            return
        }
        draft.publicKey = raw
        tableView.reloadData()
        syncNav()
    }

    @objc private func handleCancel() { onClose() }

    @objc private func handleSave() {
        guard draft.isValid else {
            if let problem = draft.problem { UIBridge.presentError(with: problem) }
            return
        }
        let base = original ?? RDIdentity(lastRecentUsed: .init(timeIntervalSince1970: 0))
        let updated = draft.apply(to: base)
        store.identityGroup.insert(updated)
        savedPrivateKey = !updated.privateKey.isEmpty
        onSaved?(updated.id)
        if !embedded { onClose() }
    }
}
