//
//  BackupTransferView.swift
//  TamioMobile
//
//  Pure UIKit Export & Import hub (`UITableViewController` .insetGrouped):
//  - Hero icon header & 2×2 device inventory grid
//  - Selective backup toggles & AES-256-GCM passphrase field
//  - Export & Share / Save to Files CTAs, plus native document picker import
//  - Pure UIKit `BackupImportModalView` (unlock -> preview -> Merge/Replace)
//

import Combine
import SPIndicator
import TamioAssistant
import TamioDesign
import TamioModule
import UIKit
import UniformTypeIdentifiers

@MainActor
final class BackupTransferTableController: UITableViewController, UIDocumentPickerDelegate, UITextFieldDelegate {
    private let store = TamioStore.shared
    private let providerStore = AIProviderStore.shared
    private let skillStore = ServerOpsSkillStore.shared
    private var cancellables = Set<AnyCancellable>()

    private var options = TamioBackupOptions()
    private var encryptBackup = true
    private var exportPassphrase = ""
    private var activeExportMode: ExportMode?
    private weak var passphraseField: UITextField?
    private weak var passphraseCheck: UIImageView?
    private weak var shareButton: UIButton?
    private weak var filesButton: UIButton?

    private enum ExportMode { case share, files }

    private var customSkillCount: Int {
        skillStore.skills.filter { !$0.isBuiltIn }.count
    }

    private var snippetsAndForwardsCount: Int {
        store.snippetGroup.snippets.count + store.portForwardGroup.forwards.count
    }

    private var canExport: Bool {
        guard options.hasAnySelection else { return false }
        if encryptBackup {
            return exportPassphrase.trimmingCharacters(in: .whitespacesAndNewlines).count >= 4
        }
        return true
    }

    init() {
        super.init(style: .insetGrouped)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        tableView.applySoftTopEdgeEffect()
        tableView.backgroundColor = RXNativeColor.window
        tableView.keyboardDismissMode = .onDrag
        tableView.rowHeight = UITableView.automaticDimension
        tableView.estimatedRowHeight = 52
        store.objectWillChange
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                DispatchQueue.main.async { self?.tableView.reloadSections(IndexSet(integer: 1), with: .none) }
            }
            .store(in: &cancellables)
    }

    private func syncExportButtons() {
        let enabled = canExport
        shareButton?.isEnabled = enabled
        filesButton?.isEnabled = enabled
        let ok = exportPassphrase.trimmingCharacters(in: .whitespacesAndNewlines).count >= 4
        passphraseCheck?.isHidden = !ok
    }

    // MARK: Sections

    override func numberOfSections(in _: UITableView) -> Int { 6 }

    override func tableView(_: UITableView, titleForHeaderInSection section: Int) -> String? {
        switch section {
        case 1: String(localized: "Current Device")
        case 2: String(localized: "Export Configuration")
        case 5: String(localized: "Import Configuration")
        default: nil
        }
    }

    override func tableView(_: UITableView, titleForFooterInSection section: Int) -> String? {
        switch section {
        case 3:
            encryptBackup
                ? String(localized: "Exports an AES-256-GCM encrypted backup file you can AirDrop or save to Files for importing on another device.")
                : String(localized: "Unencrypted JSON contains plaintext SSH passwords, private keys, and AI API keys. Keep the file private and delete it after transfer.")
        case 5:
            String(localized: "Choose a .tamiobackup.json file exported from another device. You can preview all items and choose Merge or Replace before applying.")
        default:
            nil
        }
    }

    override func tableView(_: UITableView, numberOfRowsInSection section: Int) -> Int {
        switch section {
        case 0: 1 // Hero
        case 1: 1 // 2x2 Grid
        case 2: 4 // Selective toggles
        case 3: encryptBackup ? 2 : 1 // Encrypt toggle + passphrase
        case 4: 1 // Buttons
        case 5: 1 // Import row
        default: 0
        }
    }

    override func tableView(_: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        switch indexPath.section {
        case 0:
            return makeHeroCell()
        case 1:
            return makeInventoryGridCell()
        case 2:
            let specs: [(String, String, UIColor, Bool, Int)] = [
                (String(localized: "Servers & SSH Credentials"), "server.rack", .systemBlue, options.includeServersAndCredentials, 0),
                (String(localized: "Snippets & Port Forwards"), "arrow.left.arrow.right", .systemIndigo, options.includeSnippetsAndForwards, 1),
                (String(localized: "AI Providers & API Keys"), "sparkles", .systemPurple, options.includeAIProvidersAndKeys, 2),
                (String(localized: "Ops Skills & AI Preferences"), "wand.and.stars", .systemTeal, options.includeSkillsAndPreferences, 3),
            ]
            let s = specs[indexPath.row]
            return makeToggleCell(title: s.0, symbol: s.1, tint: s.2, isOn: s.3, tag: s.4, action: #selector(optionToggled(_:)))
        case 3:
            if indexPath.row == 0 {
                return makeToggleCell(
                    title: String(localized: "Encrypt with Passphrase"),
                    symbol: "lock.shield.fill",
                    tint: .systemGreen,
                    isOn: encryptBackup,
                    tag: 99,
                    action: #selector(encryptToggled(_:))
                )
            }
            return makePassphraseCell()
        case 4:
            return makeExportButtonsCell()
        default:
            return makeImportCell()
        }
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        if indexPath.section == 5 {
            presentImportPicker()
        }
    }

    // MARK: Cell Builders

    private func makeHeroCell() -> UITableViewCell {
        let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
        cell.backgroundColor = .clear
        cell.selectionStyle = .none

        let badge = makeBadge(symbol: "arrow.up.arrow.down.circle.fill", tint: .systemBlue, size: 58)
        let title = UILabel()
        title.text = String(localized: "Export & Import")
        title.font = UIFont.preferredFont(forTextStyle: .title2).withWeight(.bold)
        title.textColor = RXNativeColor.ink
        title.textAlignment = .center

        let sub = UILabel()
        sub.text = String(localized: "Transfer all servers, SSH credentials, AI providers, and custom skills across devices.")
        sub.font = UIFont.preferredFont(forTextStyle: .subheadline)
        sub.textColor = RXNativeColor.inkSecondary
        sub.textAlignment = .center
        sub.numberOfLines = 0

        let stack = UIStackView(arrangedSubviews: [badge, title, sub])
        stack.axis = .vertical
        stack.alignment = .center
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        cell.contentView.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: cell.contentView.topAnchor, constant: 6),
            stack.bottomAnchor.constraint(equalTo: cell.contentView.bottomAnchor, constant: -4),
            stack.leadingAnchor.constraint(equalTo: cell.contentView.leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: cell.contentView.trailingAnchor, constant: -16),
        ])
        return cell
    }

    private func makeInventoryGridCell() -> UITableViewCell {
        let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
        cell.backgroundColor = .clear
        cell.selectionStyle = .none

        let row1 = UIStackView(arrangedSubviews: [
            makeInventoryTile(title: String(localized: "Servers"), count: store.machineGroup.machines.count, icon: "server.rack", tint: .systemBlue),
            makeInventoryTile(title: String(localized: "SSH Keys"), count: store.identityGroup.identities.count, icon: "key.fill", tint: .systemOrange),
        ])
        row1.axis = .horizontal
        row1.distribution = .fillEqually
        row1.spacing = 10

        let row2 = UIStackView(arrangedSubviews: [
            makeInventoryTile(title: String(localized: "AI Providers"), count: providerStore.providers.count, icon: "sparkles", tint: .systemPurple),
            makeInventoryTile(title: String(localized: "Snippets & Skills"), count: snippetsAndForwardsCount + customSkillCount, icon: "wand.and.stars", tint: .systemTeal),
        ])
        row2.axis = .horizontal
        row2.distribution = .fillEqually
        row2.spacing = 10

        let grid = UIStackView(arrangedSubviews: [row1, row2])
        grid.axis = .vertical
        grid.spacing = 10
        grid.translatesAutoresizingMaskIntoConstraints = false
        cell.contentView.addSubview(grid)
        NSLayoutConstraint.activate([
            grid.topAnchor.constraint(equalTo: cell.contentView.topAnchor, constant: 4),
            grid.bottomAnchor.constraint(equalTo: cell.contentView.bottomAnchor, constant: -4),
            grid.leadingAnchor.constraint(equalTo: cell.contentView.leadingAnchor),
            grid.trailingAnchor.constraint(equalTo: cell.contentView.trailingAnchor),
        ])
        return cell
    }

    private func makeInventoryTile(title: String, count: Int, icon: String, tint: UIColor) -> UIView {
        let card = UIView()
        card.backgroundColor = RXNativeColor.surface
        card.layer.cornerRadius = 14
        card.layer.cornerCurve = .continuous

        let badge = makeBadge(symbol: icon, tint: tint, size: 32)
        let countLbl = UILabel()
        countLbl.text = "\(count)"
        countLbl.font = UIFont.monospacedDigitSystemFont(ofSize: 17, weight: .bold)
        countLbl.textColor = RXNativeColor.ink

        let titleLbl = UILabel()
        titleLbl.text = title
        titleLbl.font = RXNativeFont.caption
        titleLbl.textColor = RXNativeColor.inkSecondary
        titleLbl.numberOfLines = 0

        let texts = UIStackView(arrangedSubviews: [countLbl, titleLbl])
        texts.axis = .vertical
        texts.spacing = 1

        let row = UIStackView(arrangedSubviews: [badge, texts])
        row.axis = .horizontal
        row.alignment = .center
        row.spacing = 10
        row.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(row)
        NSLayoutConstraint.activate([
            row.topAnchor.constraint(equalTo: card.topAnchor, constant: 12),
            row.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -12),
            row.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 12),
            row.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -12),
        ])
        return card
    }

    private func makeToggleCell(title: String, symbol: String, tint: UIColor, isOn: Bool, tag: Int, action: Selector) -> UITableViewCell {
        let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
        cell.backgroundColor = RXNativeColor.surface
        cell.selectionStyle = .none

        let badge = makeBadge(symbol: symbol, tint: tint, size: 28)
        let label = UILabel()
        label.text = title
        label.font = RXNativeFont.body
        label.textColor = RXNativeColor.ink
        label.numberOfLines = 0

        let row = UIStackView(arrangedSubviews: [badge, label])
        row.axis = .horizontal
        row.alignment = .center
        row.spacing = 12
        row.translatesAutoresizingMaskIntoConstraints = false
        cell.contentView.addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: cell.contentView.leadingAnchor, constant: 16),
            row.trailingAnchor.constraint(equalTo: cell.contentView.trailingAnchor, constant: -8),
            row.topAnchor.constraint(equalTo: cell.contentView.topAnchor, constant: 10),
            row.bottomAnchor.constraint(equalTo: cell.contentView.bottomAnchor, constant: -10),
        ])

        let toggle = UISwitch()
        toggle.isOn = isOn
        toggle.tag = tag
        toggle.addTarget(self, action: action, for: .valueChanged)
        cell.accessoryView = toggle
        return cell
    }

    private func makePassphraseCell() -> UITableViewCell {
        let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
        cell.backgroundColor = RXNativeColor.surface
        cell.selectionStyle = .none

        let tf = UITextField()
        tf.placeholder = String(localized: "Passphrase (min 4 characters)")
        tf.text = exportPassphrase
        tf.isSecureTextEntry = true
        tf.autocapitalizationType = .none
        tf.autocorrectionType = .no
        tf.font = RXNativeFont.body
        tf.textColor = RXNativeColor.ink
        tf.delegate = self
        tf.addTarget(self, action: #selector(passphraseChanged(_:)), for: .editingChanged)
        passphraseField = tf

        let check = UIImageView(image: UIImage(systemName: "checkmark.circle.fill"))
        check.tintColor = .systemGreen
        check.contentMode = .scaleAspectFit
        check.setContentHuggingPriority(.required, for: .horizontal)
        check.setContentCompressionResistancePriority(.required, for: .horizontal)
        check.isHidden = exportPassphrase.trimmingCharacters(in: .whitespacesAndNewlines).count < 4
        passphraseCheck = check

        let row = UIStackView(arrangedSubviews: [tf, check])
        row.axis = .horizontal
        row.alignment = .center
        row.spacing = 10
        row.translatesAutoresizingMaskIntoConstraints = false
        cell.contentView.addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: cell.contentView.leadingAnchor, constant: 16),
            row.trailingAnchor.constraint(equalTo: cell.contentView.trailingAnchor, constant: -16),
            row.topAnchor.constraint(equalTo: cell.contentView.topAnchor, constant: 12),
            row.bottomAnchor.constraint(equalTo: cell.contentView.bottomAnchor, constant: -12),
        ])
        return cell
    }

    private func makeExportButtonsCell() -> UITableViewCell {
        let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
        cell.backgroundColor = .clear
        cell.selectionStyle = .none

        var primaryCfg = UIButton.Configuration.rxProminentGlass()
        primaryCfg.title = String(localized: "Export & Share Backup")
        primaryCfg.image = UIImage(systemName: "square.and.arrow.up")
        primaryCfg.imagePadding = 8
        primaryCfg.baseBackgroundColor = RXNativeColor.accentSolid
        primaryCfg.baseForegroundColor = RXNativeColor.onAccent
        primaryCfg.cornerStyle = .capsule
        primaryCfg.buttonSize = .large
        let shareBtn = UIButton(configuration: primaryCfg)
        shareBtn.isEnabled = canExport
        shareBtn.addTarget(self, action: #selector(exportShareTapped), for: .touchUpInside)
        shareButton = shareBtn

        var secondaryCfg = UIButton.Configuration.rxGlass()
        secondaryCfg.title = String(localized: "Save Backup to Files…")
        secondaryCfg.image = UIImage(systemName: "folder.badge.plus")
        secondaryCfg.imagePadding = 8
        secondaryCfg.cornerStyle = .capsule
        secondaryCfg.buttonSize = .large
        let filesBtn = UIButton(configuration: secondaryCfg)
        filesBtn.isEnabled = canExport
        filesBtn.addTarget(self, action: #selector(exportFilesTapped), for: .touchUpInside)
        filesButton = filesBtn

        let stack = UIStackView(arrangedSubviews: [shareBtn, filesBtn])
        stack.axis = .vertical
        stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false
        cell.contentView.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: cell.contentView.topAnchor, constant: 2),
            stack.bottomAnchor.constraint(equalTo: cell.contentView.bottomAnchor, constant: -4),
            stack.leadingAnchor.constraint(equalTo: cell.contentView.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: cell.contentView.trailingAnchor),
        ])
        return cell
    }

    private func makeImportCell() -> UITableViewCell {
        let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
        cell.backgroundColor = RXNativeColor.surface
        cell.accessoryType = .disclosureIndicator

        let badge = makeBadge(symbol: "square.and.arrow.down.fill", tint: .systemCyan, size: 32)
        let title = UILabel()
        title.text = String(localized: "Import Backup File…")
        title.font = RXNativeFont.bodyStrong
        title.textColor = RXNativeColor.ink
        let sub = UILabel()
        sub.text = String(localized: "Restore from AirDrop or Files")
        sub.font = RXNativeFont.caption
        sub.textColor = RXNativeColor.inkSecondary

        let texts = UIStackView(arrangedSubviews: [title, sub])
        texts.axis = .vertical
        texts.spacing = 2
        let row = UIStackView(arrangedSubviews: [badge, texts])
        row.axis = .horizontal
        row.alignment = .center
        row.spacing = 12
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

    private func makeBadge(symbol: String, tint: UIColor, size: CGFloat) -> UIView {
        let box = UIView()
        box.backgroundColor = tint.withAlphaComponent(0.15)
        box.layer.cornerRadius = size * 0.28
        box.layer.cornerCurve = .continuous
        box.translatesAutoresizingMaskIntoConstraints = false
        let iv = UIImageView(image: UIImage(systemName: symbol))
        iv.tintColor = tint
        iv.contentMode = .scaleAspectFit
        iv.preferredSymbolConfiguration = .init(pointSize: size * 0.50, weight: .semibold)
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

    // MARK: Actions

    @objc private func optionToggled(_ sender: UISwitch) {
        switch sender.tag {
        case 0: options.includeServersAndCredentials = sender.isOn
        case 1: options.includeSnippetsAndForwards = sender.isOn
        case 2: options.includeAIProvidersAndKeys = sender.isOn
        case 3: options.includeSkillsAndPreferences = sender.isOn
        default: break
        }
        syncExportButtons()
    }

    @objc private func encryptToggled(_ sender: UISwitch) {
        encryptBackup = sender.isOn
        tableView.reloadSections(IndexSet(integer: 3), with: .automatic)
        syncExportButtons()
    }

    @objc private func passphraseChanged(_ sender: UITextField) {
        exportPassphrase = sender.text ?? ""
        syncExportButtons()
    }

    @objc private func exportShareTapped() { triggerExport(mode: .share) }
    @objc private func exportFilesTapped() { triggerExport(mode: .files) }

    private func triggerExport(mode: ExportMode) {
        let perform = { [weak self] in
            guard let self else { return }
            do {
                let data = try TamioBackupManager.makeExportData(
                    options: self.options,
                    passphrase: self.encryptBackup ? self.exportPassphrase : nil
                )
                let filename = TamioBackupManager.suggestedFilename()
                let tempURL = FileManager.default.temporaryDirectory.appendingPathComponent(filename)
                try data.write(to: tempURL, options: .atomic)
                if mode == .files {
                    self.activeExportMode = .files
                    let exporter = UIDocumentPickerViewController(forExporting: [tempURL], asCopy: true)
                    exporter.delegate = self
                    self.present(exporter, animated: true)
                } else {
                    self.activeExportMode = .share
                    let activity = UIActivityViewController(activityItems: [tempURL], applicationActivities: nil)
                    activity.popoverPresentationController?.sourceView = self.view
                    activity.popoverPresentationController?.sourceRect = CGRect(x: self.view.bounds.midX, y: self.view.bounds.midY, width: 1, height: 1)
                    self.present(activity, animated: true)
                }
            } catch {
                self.presentError(error.localizedDescription)
            }
        }
        if options.includesSecrets {
            TamioUtil.deviceOwnershipAuthenticate { ok in
                if ok { perform() }
            }
        } else {
            perform()
        }
    }

    private func presentImportPicker() {
        activeExportMode = nil
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.json, .plainText, .data, .item], asCopy: true)
        picker.allowsMultipleSelection = false
        picker.delegate = self
        present(picker, animated: true)
    }

    func documentPicker(_: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        if activeExportMode == .files {
            activeExportMode = nil
            presentToast(String(localized: "Backup Exported"))
            return
        }
        guard let url = urls.first else { return }
        do {
            let data = try TamioBackupManager.readBackupData(from: url)
            let inspected = try TamioBackupManager.inspect(data: data)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
                let modal = BackupImportTableController(initialResult: inspected) { [weak self] in
                    self?.presentToast(String(localized: "Configuration Imported"))
                }
                self?.present(UINavigationController(rootViewController: modal), animated: true)
            }
        } catch {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
                self?.presentError(error.localizedDescription)
            }
        }
    }

    func documentPickerWasCancelled(_: UIDocumentPickerViewController) {
        activeExportMode = nil
    }

    private func presentToast(_ title: String) {
        let indicator = SPIndicatorView(title: title, preset: .done)
        indicator.presentWindow = UIWindow.shutUpKeyWindow
        indicator.present(haptic: .success, completion: nil)
    }

    private func presentError(_ message: String) {
        let alert = UIAlertController(title: String(localized: "Error"), message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: String(localized: "OK"), style: .cancel))
        present(alert, animated: true)
    }
}

// MARK: - Shared Single-Sheet Import Flow (Pure UIKit)

struct PendingBackupImport: Identifiable {
    let id = UUID()
    let result: TamioBackupInspectResult
}

@MainActor
final class BackupImportTableController: UITableViewController {
    private enum Stage {
        case unlock(TamioBackupEnvelope)
        case preview(TamioBackupPreview)
    }

    private var stage: Stage
    private var decryptPassphrase = ""
    private var decryptError: String?
    private var importMode: TamioBackupImportMode = .merge
    private let onImported: () -> Void
    private let onClose: (() -> Void)?

    init(initialResult: TamioBackupInspectResult, onImported: @escaping () -> Void = {}, onClose: (() -> Void)? = nil) {
        switch initialResult {
        case let .needsPassphrase(envelope): stage = .unlock(envelope)
        case let .ready(preview): stage = .preview(preview)
        }
        self.onImported = onImported
        self.onClose = onClose
        super.init(style: .insetGrouped)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        tableView.applySoftTopEdgeEffect()
        tableView.backgroundColor = RXNativeColor.window
        tableView.rowHeight = UITableView.automaticDimension
        tableView.estimatedRowHeight = 48
        navigationItem.leftBarButtonItem = UIBarButtonItem(title: String(localized: "Cancel"), style: .plain, target: self, action: #selector(handleCancel))
        configureNav()
    }

    private func configureNav() {
        switch stage {
        case .unlock:
            title = String(localized: "Unlock Backup")
            let btn = UIBarButtonItem(title: String(localized: "Unlock"), style: .done, target: self, action: #selector(handleUnlock))
            btn.isEnabled = !decryptPassphrase.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            navigationItem.rightBarButtonItem = btn
        case .preview:
            title = String(localized: "Confirm Import")
            navigationItem.rightBarButtonItem = UIBarButtonItem(title: String(localized: "Import"), style: .done, target: self, action: #selector(handleImport))
        }
    }

    @objc private func handleCancel() {
        if let onClose { onClose() } else { dismiss(animated: true) }
    }

    @objc private func handleUnlock() {
        guard case let .unlock(envelope) = stage else { return }
        do {
            let preview = try TamioBackupManager.decrypt(envelope: envelope, passphrase: decryptPassphrase)
            decryptError = nil
            stage = .preview(preview)
            configureNav()
            tableView.reloadData()
        } catch {
            decryptError = error.localizedDescription
            tableView.reloadSections(IndexSet(integer: 1), with: .none)
        }
    }

    @objc private func handleImport() {
        guard case let .preview(preview) = stage else { return }
        TamioBackupManager.applyImport(preview.payload, mode: importMode)
        if let onClose { onClose() } else { dismiss(animated: true) }
        onImported()
    }

    @objc private func decryptTextChanged(_ sender: UITextField) {
        decryptPassphrase = sender.text ?? ""
        navigationItem.rightBarButtonItem?.isEnabled = !decryptPassphrase.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    override func numberOfSections(in _: UITableView) -> Int {
        switch stage {
        case .unlock: 2
        case .preview: 3
        }
    }

    override func tableView(_: UITableView, titleForHeaderInSection section: Int) -> String? {
        if case .preview = stage, section == 2 { return String(localized: "Import Mode") }
        return nil
    }

    override func tableView(_: UITableView, titleForFooterInSection section: Int) -> String? {
        switch stage {
        case .unlock:
            return section == 1 ? decryptError : nil
        case .preview:
            guard section == 2 else { return nil }
            return importMode == .merge
                ? String(localized: "Adds new items and updates matching IDs without deleting existing servers or AI providers on this device.")
                : String(localized: "Replaces all existing servers, SSH keys, snippets, port forwards, and AI providers with the contents of this backup.")
        }
    }

    override func tableView(_: UITableView, numberOfRowsInSection section: Int) -> Int {
        switch stage {
        case .unlock: return 1
        case .preview:
            switch section {
            case 0: return 1
            case 1: return 7
            default: return 2
            }
        }
    }

    override func tableView(_: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        switch stage {
        case .unlock:
            if indexPath.section == 0 {
                return makeInfoCell(title: String(localized: "Encrypted Backup"), subtitle: String(localized: "Enter the passphrase used when exporting this backup."), symbol: "lock.fill", tint: .systemGreen)
            }
            let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
            cell.backgroundColor = RXNativeColor.surface
            cell.selectionStyle = .none
            let tf = UITextField()
            tf.placeholder = String(localized: "Backup Passphrase")
            tf.text = decryptPassphrase
            tf.isSecureTextEntry = true
            tf.autocapitalizationType = .none
            tf.autocorrectionType = .no
            tf.addTarget(self, action: #selector(decryptTextChanged(_:)), for: .editingChanged)
            tf.translatesAutoresizingMaskIntoConstraints = false
            cell.contentView.addSubview(tf)
            NSLayoutConstraint.activate([
                tf.leadingAnchor.constraint(equalTo: cell.contentView.leadingAnchor, constant: 16),
                tf.trailingAnchor.constraint(equalTo: cell.contentView.trailingAnchor, constant: -16),
                tf.topAnchor.constraint(equalTo: cell.contentView.topAnchor, constant: 12),
                tf.bottomAnchor.constraint(equalTo: cell.contentView.bottomAnchor, constant: -12),
            ])
            return cell
        case let .preview(preview):
            if indexPath.section == 0 {
                return makeInfoCell(
                    title: String(localized: "Backup Contents"),
                    subtitle: preview.exportedAt.formatted(date: .abbreviated, time: .shortened),
                    symbol: preview.wasEncrypted ? "lock.shield.fill" : "doc.text.fill",
                    tint: preview.wasEncrypted ? .systemGreen : .systemBlue
                )
            }
            if indexPath.section == 1 {
                let rows: [(String, Int)] = [
                    (String(localized: "Servers"), preview.serverCount),
                    (String(localized: "SSH Keys"), preview.sharedIdentityCount),
                    (String(localized: "Snippets"), preview.snippetCount),
                    (String(localized: "Port Forwards"), preview.portForwardCount),
                    (String(localized: "AI Providers"), preview.aiProviderCount),
                    (String(localized: "AI API Keys"), preview.aiKeyCount),
                    (String(localized: "Custom Ops Skills"), preview.customSkillCount),
                ]
                let cell = UITableViewCell(style: .value1, reuseIdentifier: nil)
                cell.backgroundColor = RXNativeColor.surface
                cell.selectionStyle = .none
                cell.textLabel?.text = rows[indexPath.row].0
                cell.detailTextLabel?.text = "\(rows[indexPath.row].1)"
                cell.detailTextLabel?.font = UIFont.monospacedDigitSystemFont(ofSize: 15, weight: .regular)
                return cell
            }
            let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
            cell.backgroundColor = RXNativeColor.surface
            let mode: TamioBackupImportMode = indexPath.row == 0 ? .merge : .replace
            cell.textLabel?.text = mode == .merge ? String(localized: "Merge (Keep Existing)") : String(localized: "Replace All")
            cell.accessoryType = importMode == mode ? .checkmark : .none
            return cell
        }
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        guard case .preview = stage, indexPath.section == 2 else { return }
        importMode = indexPath.row == 0 ? .merge : .replace
        tableView.reloadSections(IndexSet(integer: 2), with: .none)
    }

    private func makeInfoCell(title: String, subtitle: String, symbol: String, tint: UIColor) -> UITableViewCell {
        let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
        cell.backgroundColor = .clear
        cell.selectionStyle = .none

        let box = UIView()
        box.backgroundColor = tint.withAlphaComponent(0.15)
        box.layer.cornerRadius = 13.5
        box.layer.cornerCurve = .continuous
        box.translatesAutoresizingMaskIntoConstraints = false
        let iv = UIImageView(image: UIImage(systemName: symbol))
        iv.tintColor = tint
        iv.preferredSymbolConfiguration = .init(pointSize: 22, weight: .semibold)
        iv.translatesAutoresizingMaskIntoConstraints = false
        box.addSubview(iv)
        NSLayoutConstraint.activate([
            box.widthAnchor.constraint(equalToConstant: 48),
            box.heightAnchor.constraint(equalToConstant: 48),
            iv.centerXAnchor.constraint(equalTo: box.centerXAnchor),
            iv.centerYAnchor.constraint(equalTo: box.centerYAnchor),
        ])

        let t = UILabel()
        t.text = title
        t.font = RXNativeFont.sectionTitle
        t.textColor = RXNativeColor.ink
        t.textAlignment = .center

        let s = UILabel()
        s.text = subtitle
        s.font = RXNativeFont.caption
        s.textColor = RXNativeColor.inkSecondary
        s.textAlignment = .center
        s.numberOfLines = 0

        let stack = UIStackView(arrangedSubviews: [box, t, s])
        stack.axis = .vertical
        stack.alignment = .center
        stack.spacing = 6
        stack.translatesAutoresizingMaskIntoConstraints = false
        cell.contentView.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: cell.contentView.topAnchor, constant: 6),
            stack.bottomAnchor.constraint(equalTo: cell.contentView.bottomAnchor, constant: -6),
            stack.leadingAnchor.constraint(equalTo: cell.contentView.leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: cell.contentView.trailingAnchor, constant: -16),
        ])
        return cell
    }
}

private extension UIFont {
    func withWeight(_ weight: UIFont.Weight) -> UIFont {
        let descriptor = fontDescriptor.addingAttributes([
            .traits: [UIFontDescriptor.TraitKey.weight: weight],
        ])
        return UIFont(descriptor: descriptor, size: pointSize)
    }
}
