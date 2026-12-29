//
//  GhostRemoteView.swift
//  TamioMobile
//
//  Pure UIKit Ghost Remote view for discovering nearby iGhostVT hosts on LAN
//  (`_ighostvt._tcp`), pairing with a 6-digit code, importing `.vtrpsc` Relay
//  configurations via `UIDocumentPickerViewController`, and opening remote
//  Ghostty terminals with the pure UIKit `TerminalFindBarUIView`.
//

import Combine
import SwiftUI
import TamioDesign
import TamioModule
import TamioTerminal
import UIKit
import UniformTypeIdentifiers

struct GhostRemoteView: View {
    var body: some View {
        GhostRemoteUIKitBridge()
            .ignoresSafeArea()
            .appleGroupedBackground()
            .navigationTitle("Ghost Remote")
            .navigationBarTitleDisplayMode(.large)
    }
}

private struct GhostRemoteUIKitBridge: UIViewControllerRepresentable {
    func makeUIViewController(context _: Context) -> GhostRemoteViewController {
        GhostRemoteViewController(style: .insetGrouped)
    }

    func updateUIViewController(_: GhostRemoteViewController, context _: Context) {}
}

@MainActor
final class GhostRemoteViewController: UITableViewController, UIDocumentPickerDelegate {
    private let browser = GhostRemoteBrowser.shared
    private let remoteStore = GhostRemoteStore.shared
    private let sessionManager = GhostRemoteSessionManager.shared
    private var cancellables = Set<AnyCancellable>()

    override func viewDidLoad() {
        super.viewDidLoad()
        tableView.applySoftTopEdgeEffect()
        tableView.rowHeight = UITableView.automaticDimension
        tableView.estimatedRowHeight = 60

        let addBtn = UIBarButtonItem(
            image: UIImage(systemName: "plus"),
            style: .plain,
            target: self,
            action: #selector(onManualPair)
        )
        addBtn.accessibilityLabel = String(localized: "Pair Manually")
        navigationItem.rightBarButtonItem = addBtn

        browser.$hosts.receive(on: RunLoop.main).sink { [weak self] _ in self?.tableView.reloadSections(IndexSet(integer: 1), with: .none) }.store(in: &cancellables)
        browser.$isScanning.receive(on: RunLoop.main).sink { [weak self] _ in self?.tableView.reloadSections(IndexSet(integer: 1), with: .none) }.store(in: &cancellables)
        browser.$lastError.receive(on: RunLoop.main).sink { [weak self] _ in self?.tableView.reloadSections(IndexSet(integer: 1), with: .none) }.store(in: &cancellables)
        remoteStore.$pairedHosts.receive(on: RunLoop.main).sink { [weak self] _ in self?.tableView.reloadSections(IndexSet(integer: 0), with: .automatic) }.store(in: &cancellables)
        remoteStore.$relay.receive(on: RunLoop.main).sink { [weak self] _ in self?.tableView.reloadSections(IndexSet(integer: 2), with: .automatic) }.store(in: &cancellables)
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        navigationItem.rightBarButtonItem = UIBarButtonItem(
            image: UIImage(systemName: "plus"),
            style: .plain,
            target: self,
            action: #selector(onManualPair)
        )
        browser.start()
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        browser.stop()
    }

    override func numberOfSections(in _: UITableView) -> Int { 3 }

    override func tableView(_: UITableView, titleForHeaderInSection section: Int) -> String? {
        switch section {
        case 0: String(localized: "Paired Devices")
        case 1: String(localized: "Nearby on Local Network")
        default: String(localized: "Relay Server")
        }
    }

    override func tableView(_: UITableView, numberOfRowsInSection section: Int) -> Int {
        switch section {
        case 0: max(1, remoteStore.pairedHosts.count)
        case 1: max(1, browser.hosts.count)
        default: remoteStore.relay == nil ? 2 : 3
        }
    }

    override func tableView(_: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        switch indexPath.section {
        case 0:
            if remoteStore.pairedHosts.isEmpty {
                return makeNoteCell(String(localized: "No paired devices yet. Enable Remote Access on your Mac or iGhostVT device and pair with its 6-digit code."))
            }
            let host = remoteStore.pairedHosts[indexPath.row]
            let sub = "\(host.address):\(host.port)" + (host.usesRelay ? " · " + String(localized: "Relay") : "")
            return makeHostCell(icon: "laptopcomputer", iconTint: .secondaryLabel, title: host.name, subtitle: sub, trailingIcon: "terminal")
        case 1:
            if browser.hosts.isEmpty {
                return makeScanningCell()
            }
            let discovered = browser.hosts[indexPath.row]
            let sub = "\(discovered.address):\(discovered.port)" + (discovered.appVersion.isEmpty ? "" : " · v\(discovered.appVersion)")
            let cell = makeHostCell(icon: "wifi", iconTint: .systemGreen, title: discovered.name, subtitle: sub, trailingIcon: nil)
            let pairBtn = UIButton(type: .system)
            var cfg = UIButton.Configuration.rxGlass()
            cfg.title = String(localized: "Pair")
            cfg.buttonSize = .small
            cfg.cornerStyle = .capsule
            pairBtn.configuration = cfg
            pairBtn.sizeToFit()
            pairBtn.addAction(UIAction { [weak self] _ in
                self?.presentPair(for: discovered)
            }, for: .touchUpInside)
            cell.accessoryView = pairBtn
            cell.selectionStyle = .none
            return cell
        default:
            if let relay = remoteStore.relay {
                if indexPath.row == 0 {
                    return makeRelayInfoCell(relay)
                }
                if indexPath.row == 1 {
                    return makeActionCell(title: String(localized: "Remove Relay Configuration"), symbol: "trash", tint: .systemRed)
                }
                return makeActionCell(title: String(localized: "Import .vtrpsc Relay File…"), symbol: "square.and.arrow.down", tint: .tintColor)
            } else {
                if indexPath.row == 0 {
                    return makeNoteCell(String(localized: "Import a .vtrpsc file from your self-hosted iGhostVT Relay server to reach paired devices outside your local network."))
                }
                return makeActionCell(title: String(localized: "Import .vtrpsc Relay File…"), symbol: "square.and.arrow.down", tint: .tintColor)
            }
        }
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        switch indexPath.section {
        case 0:
            guard !remoteStore.pairedHosts.isEmpty else { return }
            let host = remoteStore.pairedHosts[indexPath.row]
            let hostID = host.id
            let session = sessionManager.openSession(for: host)
            let termVC = GhostRemoteTerminalViewController(session: session)
            let nav = UINavigationController(rootViewController: termVC)
            nav.modalPresentationStyle = .fullScreen
            nav.applyZoomTransition { [weak self] in
                guard let self,
                      let row = self.remoteStore.pairedHosts.firstIndex(where: { $0.id == hostID }),
                      let cell = self.tableView.cellForRow(at: IndexPath(row: row, section: 0))
                else { return nil }
                return cell.contentView
            }
            present(nav, animated: true)
        case 2:
            if remoteStore.relay != nil {
                if indexPath.row == 1 { remoteStore.removeRelay() }
                else if indexPath.row == 2 { presentRelayPicker() }
            } else if indexPath.row == 1 {
                presentRelayPicker()
            }
        default:
            break
        }
    }

    override func tableView(_: UITableView, trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath) -> UISwipeActionsConfiguration? {
        guard indexPath.section == 0, !remoteStore.pairedHosts.isEmpty else { return nil }
        let host = remoteStore.pairedHosts[indexPath.row]
        let unpair = UIContextualAction(style: .destructive, title: String(localized: "Unpair")) { [weak self] _, _, done in
            self?.remoteStore.removePairedHost(host.id)
            done(true)
        }
        return UISwipeActionsConfiguration(actions: [unpair])
    }

    override func tableView(_: UITableView, contextMenuConfigurationForRowAt indexPath: IndexPath, point _: CGPoint) -> UIContextMenuConfiguration? {
        guard indexPath.section == 1, !browser.hosts.isEmpty else { return nil }
        let discovered = browser.hosts[indexPath.row]
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
            UIMenu(children: [
                UIAction(title: String(localized: "Pair with 6-Digit Code"), image: UIImage(systemName: "key")) { _ in
                    self?.presentPair(for: discovered)
                },
                UIAction(title: String(localized: "Add as SSH Server"), image: UIImage(systemName: "server.rack")) { _ in
                    self?.addAsSSHServer(discovered)
                },
            ])
        }
    }

    private func makeNoteCell(_ text: String) -> UITableViewCell {
        let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
        cell.selectionStyle = .none
        var cfg = cell.defaultContentConfiguration()
        cfg.text = text
        cfg.textProperties.font = .preferredFont(forTextStyle: .subheadline)
        cfg.textProperties.color = .secondaryLabel
        cfg.textProperties.numberOfLines = 0
        cell.contentConfiguration = cfg
        return cell
    }

    private func makeScanningCell() -> UITableViewCell {
        let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
        cell.selectionStyle = .none
        let spin = UIActivityIndicatorView(style: .medium)
        if browser.isScanning { spin.startAnimating() }
        spin.isHidden = !browser.isScanning
        let lbl = UILabel()
        lbl.text = browser.lastError ?? String(localized: "Scanning local network for _ighostvt._tcp hosts…")
        lbl.font = .preferredFont(forTextStyle: .subheadline)
        lbl.textColor = .secondaryLabel
        lbl.numberOfLines = 0
        let stack = UIStackView(arrangedSubviews: [spin, lbl])
        stack.axis = .horizontal
        stack.alignment = .center
        stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false
        cell.contentView.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: cell.contentView.leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: cell.contentView.trailingAnchor, constant: -16),
            stack.topAnchor.constraint(equalTo: cell.contentView.topAnchor, constant: 12),
            stack.bottomAnchor.constraint(equalTo: cell.contentView.bottomAnchor, constant: -12),
        ])
        return cell
    }

    private func makeHostCell(icon: String, iconTint: UIColor, title: String, subtitle: String, trailingIcon: String?) -> UITableViewCell {
        let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
        let img = UIImageView(image: UIImage(systemName: icon))
        img.tintColor = iconTint
        img.contentMode = .scaleAspectFit
        img.translatesAutoresizingMaskIntoConstraints = false
        img.widthAnchor.constraint(equalToConstant: 24).isActive = true

        let titleLbl = UILabel()
        titleLbl.text = title
        titleLbl.font = .preferredFont(forTextStyle: .body)
        titleLbl.textColor = .label
        titleLbl.numberOfLines = 0

        let subLbl = UILabel()
        subLbl.text = subtitle
        subLbl.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        subLbl.textColor = .secondaryLabel
        subLbl.numberOfLines = 0

        let textStack = UIStackView(arrangedSubviews: [titleLbl, subLbl])
        textStack.axis = .vertical
        textStack.spacing = 2

        let row = UIStackView(arrangedSubviews: [img, textStack])
        row.axis = .horizontal
        row.alignment = .center
        row.spacing = 12
        row.translatesAutoresizingMaskIntoConstraints = false
        cell.contentView.addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: cell.contentView.leadingAnchor, constant: 16),
            row.trailingAnchor.constraint(equalTo: cell.contentView.trailingAnchor, constant: -16),
            row.topAnchor.constraint(equalTo: cell.contentView.topAnchor, constant: 10),
            row.bottomAnchor.constraint(equalTo: cell.contentView.bottomAnchor, constant: -10),
        ])
        if let trailingIcon {
            let trail = UIImageView(image: UIImage(systemName: trailingIcon))
            trail.tintColor = .tintColor
            trail.sizeToFit()
            cell.accessoryView = trail
        }
        return cell
    }

    private func makeRelayInfoCell(_ relay: GhostRelayConfiguration) -> UITableViewCell {
        let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
        cell.selectionStyle = .none

        let icon = UIImageView(image: UIImage(systemName: "network"))
        icon.tintColor = .secondaryLabel
        icon.contentMode = .scaleAspectFit
        icon.setContentHuggingPriority(.required, for: .horizontal)
        icon.setContentCompressionResistancePriority(.required, for: .horizontal)

        let title = UILabel()
        title.text = relay.name
        title.font = .preferredFont(forTextStyle: .body)
        let endpoint = UILabel()
        endpoint.text = relay.endpointDescription
        endpoint.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        endpoint.textColor = .secondaryLabel
        endpoint.numberOfLines = 0
        let leftStack = UIStackView(arrangedSubviews: [title, endpoint])
        leftStack.axis = .vertical
        leftStack.spacing = 2

        let active = UILabel()
        active.text = String(localized: "Active")
        active.font = .preferredFont(forTextStyle: .caption1)
        active.textColor = .systemGreen
        active.setContentHuggingPriority(.required, for: .horizontal)

        let top = UIStackView(arrangedSubviews: [icon, leftStack, active])
        top.axis = .horizontal
        top.alignment = .center
        top.spacing = 10

        let fp = UILabel()
        fp.text = relay.fingerprint
        fp.font = .monospacedSystemFont(ofSize: 10.5, weight: .regular)
        fp.textColor = .tertiaryLabel
        fp.numberOfLines = 0

        let stack = UIStackView(arrangedSubviews: [top, fp])
        stack.axis = .vertical
        stack.spacing = 6
        stack.translatesAutoresizingMaskIntoConstraints = false
        cell.contentView.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: cell.contentView.leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: cell.contentView.trailingAnchor, constant: -16),
            stack.topAnchor.constraint(equalTo: cell.contentView.topAnchor, constant: 10),
            stack.bottomAnchor.constraint(equalTo: cell.contentView.bottomAnchor, constant: -10),
        ])
        return cell
    }

    private func makeActionCell(title: String, symbol: String, tint: UIColor) -> UITableViewCell {
        let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
        var cfg = cell.defaultContentConfiguration()
        cfg.text = title
        cfg.image = UIImage(systemName: symbol)
        cfg.imageProperties.tintColor = tint
        cfg.textProperties.color = tint
        cell.contentConfiguration = cfg
        return cell
    }

    @objc private func onManualPair() {
        let vc = GhostRemotePairViewController()
        let nav = UINavigationController(rootViewController: vc)
        present(nav, animated: true)
    }

    private func presentPair(for host: GhostDiscoveredHost) {
        let hostID = host.id
        let vc = GhostRemotePairViewController(
            initialName: host.name,
            initialAddress: host.address,
            initialPort: host.port,
            hostID: host.id,
            appVersion: host.appVersion
        )
        let nav = UINavigationController(rootViewController: vc)
        nav.applyZoomTransition { [weak self] in
            guard let self,
                  let row = self.browser.hosts.firstIndex(where: { $0.id == hostID }),
                  let cell = self.tableView.cellForRow(at: IndexPath(row: row, section: 1))
            else { return nil }
            return cell.contentView
        }
        present(nav, animated: true)
    }

    private func presentRelayPicker() {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.item])
        picker.allowsMultipleSelection = false
        picker.delegate = self
        present(picker, animated: true)
    }

    func documentPicker(_: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        guard let url = urls.first else { return }
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        do {
            let data = try Data(contentsOf: url)
            _ = try remoteStore.importRelay(data: data)
        } catch {
            UIBridge.presentError(with: error.localizedDescription)
        }
    }

    private func addAsSSHServer(_ discovered: GhostDiscoveredHost) {
        var machine = RDMachine(
            remoteAddress: discovered.address,
            remotePort: "22",
            name: discovered.name
        )
        machine.group = String(localized: "Local Network")
        TamioStore.shared.machineGroup.insert(machine)
    }
}

@MainActor
private final class GhostRemotePairViewController: UITableViewController {
    private let remoteStore = GhostRemoteStore.shared
    private var name: String
    private var address: String
    private var port: String
    private var code = ""
    private var usesRelay: Bool
    private let hostID: String
    private let appVersion: String
    private weak var pairItem: UIBarButtonItem?

    init(
        initialName: String = "",
        initialAddress: String = "",
        initialPort: UInt16 = GhostRemoteConstants.defaultPort,
        hostID: String = UUID().uuidString.lowercased(),
        appVersion: String = ""
    ) {
        name = initialName
        address = initialAddress
        port = "\(initialPort)"
        usesRelay = GhostRemoteStore.shared.relay != nil && initialAddress.isEmpty
        self.hostID = hostID
        self.appVersion = appVersion
        super.init(style: .insetGrouped)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    private var cleanCode: String { code.filter(\.isNumber) }
    private var canPair: Bool {
        !address.trimmingCharacters(in: .whitespaces).isEmpty && UInt16(port) != nil && cleanCode.count == 6
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = String(localized: "Pair Ghost Remote")
        tableView.applySoftTopEdgeEffect()
        tableView.keyboardDismissMode = .onDrag
        navigationItem.leftBarButtonItem = UIBarButtonItem(title: String(localized: "Cancel"), style: .plain, target: self, action: #selector(onCancel))
        let pair = UIBarButtonItem(title: String(localized: "Pair"), style: .done, target: self, action: #selector(onPair))
        pair.isEnabled = canPair
        pairItem = pair
        navigationItem.rightBarButtonItem = pair
    }

    override func numberOfSections(in _: UITableView) -> Int { 2 }

    override func tableView(_: UITableView, titleForHeaderInSection section: Int) -> String? {
        section == 0 ? String(localized: "Remote Device") : String(localized: "Pairing Code")
    }

    override func tableView(_: UITableView, titleForFooterInSection section: Int) -> String? {
        section == 1 ? String(localized: "Enter the 6-digit code shown under Remote Access on the other device.") : nil
    }

    override func tableView(_: UITableView, numberOfRowsInSection section: Int) -> Int {
        section == 0 ? (remoteStore.relay != nil ? 4 : 3) : 1
    }

    override func tableView(_: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
        cell.selectionStyle = .none
        if indexPath.section == 0 {
            if indexPath.row == 3 {
                let lbl = UILabel()
                lbl.text = String(localized: "Connect through Relay")
                let sw = UISwitch()
                sw.isOn = usesRelay
                sw.addTarget(self, action: #selector(onRelayToggle(_:)), for: .valueChanged)
                let row = UIStackView(arrangedSubviews: [lbl, sw])
                row.axis = .horizontal
                row.alignment = .center
                row.translatesAutoresizingMaskIntoConstraints = false
                cell.contentView.addSubview(row)
                NSLayoutConstraint.activate([
                    row.leadingAnchor.constraint(equalTo: cell.contentView.leadingAnchor, constant: 16),
                    row.trailingAnchor.constraint(equalTo: cell.contentView.trailingAnchor, constant: -16),
                    row.topAnchor.constraint(equalTo: cell.contentView.topAnchor, constant: 8),
                    row.bottomAnchor.constraint(equalTo: cell.contentView.bottomAnchor, constant: -8),
                ])
                return cell
            }
            let tf = UITextField()
            tf.tag = indexPath.row
            tf.addTarget(self, action: #selector(onFieldChanged(_:)), for: .editingChanged)
            switch indexPath.row {
            case 0:
                tf.placeholder = String(localized: "Device name")
                tf.text = name
            case 1:
                tf.placeholder = String(localized: "Address (IP or hostname)")
                tf.text = address
                tf.font = .monospacedSystemFont(ofSize: 15, weight: .regular)
                tf.autocapitalizationType = .none
                tf.autocorrectionType = .no
            default:
                tf.placeholder = String(localized: "Port")
                tf.text = port
                tf.font = .monospacedSystemFont(ofSize: 15, weight: .regular)
                tf.keyboardType = .numberPad
            }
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

        let tf = UITextField()
        tf.tag = 10
        tf.placeholder = "000000"
        tf.text = code
        tf.font = .monospacedSystemFont(ofSize: 22, weight: .semibold)
        tf.keyboardType = .numberPad
        tf.textAlignment = .center
        tf.addTarget(self, action: #selector(onFieldChanged(_:)), for: .editingChanged)
        tf.translatesAutoresizingMaskIntoConstraints = false
        cell.contentView.addSubview(tf)
        NSLayoutConstraint.activate([
            tf.leadingAnchor.constraint(equalTo: cell.contentView.leadingAnchor, constant: 16),
            tf.trailingAnchor.constraint(equalTo: cell.contentView.trailingAnchor, constant: -16),
            tf.topAnchor.constraint(equalTo: cell.contentView.topAnchor, constant: 12),
            tf.bottomAnchor.constraint(equalTo: cell.contentView.bottomAnchor, constant: -12),
        ])
        return cell
    }

    @objc private func onFieldChanged(_ sender: UITextField) {
        switch sender.tag {
        case 0: name = sender.text ?? ""
        case 1: address = sender.text ?? ""
        case 2: port = sender.text ?? ""
        case 10:
            let digits = String((sender.text ?? "").filter(\.isNumber).prefix(6))
            code = digits
            if sender.text != digits { sender.text = digits }
        default: break
        }
        pairItem?.isEnabled = canPair
    }

    @objc private func onRelayToggle(_ sender: UISwitch) {
        usesRelay = sender.isOn
    }

    @objc private func onCancel() { dismiss(animated: true) }

    @objc private func onPair() {
        let trimmedAddress = address.trimmingCharacters(in: .whitespaces)
        let trimmedName = name.trimmingCharacters(in: .whitespaces)
        let parsedPort = UInt16(port) ?? GhostRemoteConstants.defaultPort
        let psk = GhostRemoteTLS.derivePairingKey(from: cleanCode, hostID: hostID, deviceID: remoteStore.deviceID)
        let host = GhostPairedHost(
            id: hostID,
            name: trimmedName.isEmpty ? trimmedAddress : trimmedName,
            address: trimmedAddress,
            port: parsedPort,
            pairedAt: Date(),
            usesRelay: usesRelay,
            lastVersion: appVersion
        )
        remoteStore.savePairedHost(host, preSharedKey: psk)
        dismiss(animated: true)
    }
}

struct GhostRemoteTerminalView: View {
    let session: GhostRemoteSession
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        GhostRemoteTerminalBridge(session: session, onClose: { dismiss() })
            .ignoresSafeArea(edges: .bottom)
            .navigationTitle(session.hostName)
            .navigationBarTitleDisplayMode(.inline)
    }
}

private struct GhostRemoteTerminalBridge: UIViewControllerRepresentable {
    let session: GhostRemoteSession
    let onClose: () -> Void

    func makeUIViewController(context _: Context) -> GhostRemoteTerminalViewController {
        GhostRemoteTerminalViewController(session: session, onClose: onClose)
    }

    func updateUIViewController(_: GhostRemoteTerminalViewController, context _: Context) {}
}

@MainActor
final class GhostRemoteTerminalViewController: UIViewController {
    private let session: GhostRemoteSession
    private let onClose: (() -> Void)?
    private let findState = TerminalFindState()
    private var findBarView: TerminalFindBarUIView?
    private let errorBanner = UIVisualEffectView(effect: UIBlurEffect(style: .systemChromeMaterial))
    private let errorLabel = UILabel()
    private var cancellables = Set<AnyCancellable>()
    private var isLocked = false

    init(session: GhostRemoteSession, onClose: (() -> Void)? = nil) {
        self.session = session
        self.onClose = onClose
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        title = session.hostName

        let termView = session.termInterface.makePlatformView()
        termView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(termView)

        setupErrorBanner()

        let findBar = TerminalFindBarUIView(state: findState, terminal: session.termInterface)
        findBar.isHidden = true
        findBar.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(findBar)
        findBarView = findBar

        NSLayoutConstraint.activate([
            errorBanner.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            errorBanner.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            errorBanner.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),

            termView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            termView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            termView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            termView.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            findBar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            findBar.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            findBar.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),
        ])

        refreshToolbar()
        session.$state
            .receive(on: RunLoop.main)
            .sink { [weak self] state in
                if case let .failed(reason) = state {
                    self?.errorLabel.text = reason
                    self?.errorBanner.isHidden = false
                } else {
                    self?.errorBanner.isHidden = true
                }
            }
            .store(in: &cancellables)
        findState.$isPresented
            .receive(on: RunLoop.main)
            .sink { [weak self] shown in
                self?.findBarView?.isHidden = !shown
                if shown { self?.findBarView?.focusField() }
            }
            .store(in: &cancellables)
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        refreshToolbar()
        KeepAwakeController.setTerminalVisible(true)
        session.termInterface.setActive(true)
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        KeepAwakeController.setTerminalVisible(false)
        session.termInterface.setActive(false)
    }

    private func setupErrorBanner() {
        errorBanner.isHidden = true
        errorBanner.translatesAutoresizingMaskIntoConstraints = false
        let icon = UIImageView(image: UIImage(systemName: "exclamationmark.triangle.fill"))
        icon.tintColor = .systemRed
        icon.contentMode = .scaleAspectFit
        icon.setContentHuggingPriority(.required, for: .horizontal)
        icon.setContentCompressionResistancePriority(.required, for: .horizontal)
        errorLabel.font = .preferredFont(forTextStyle: .subheadline)
        errorLabel.textColor = .label
        errorLabel.numberOfLines = 0
        let retry = UIButton(type: .system)
        var cfg: UIButton.Configuration = {
            if #available(iOS 26.0, *) { return .prominentGlass() }
            return .filled()
        }()
        cfg.title = String(localized: "Reconnect")
        cfg.buttonSize = .small
        retry.configuration = cfg
        retry.setContentHuggingPriority(.required, for: .horizontal)
        retry.addAction(UIAction { [weak self] _ in self?.session.connect() }, for: .touchUpInside)

        let row = UIStackView(arrangedSubviews: [icon, errorLabel, retry])
        row.axis = .horizontal
        row.alignment = .center
        row.spacing = 12
        row.translatesAutoresizingMaskIntoConstraints = false
        errorBanner.contentView.addSubview(row)
        view.addSubview(errorBanner)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: errorBanner.contentView.leadingAnchor, constant: 16),
            row.trailingAnchor.constraint(equalTo: errorBanner.contentView.trailingAnchor, constant: -16),
            row.topAnchor.constraint(equalTo: errorBanner.contentView.topAnchor, constant: 10),
            row.bottomAnchor.constraint(equalTo: errorBanner.contentView.bottomAnchor, constant: -10),
        ])
    }

    private func refreshToolbar() {
        let findItem = UIBarButtonItem(image: UIImage(systemName: "magnifyingglass"), style: .plain, target: self, action: #selector(onToggleFind))
        findItem.accessibilityLabel = String(localized: "Find")
        let lockItem = UIBarButtonItem(
            image: UIImage(systemName: isLocked ? "lock.fill" : "lock.open"),
            style: .plain,
            target: self,
            action: #selector(onToggleLock)
        )
        lockItem.accessibilityLabel = isLocked ? String(localized: "Unlock") : String(localized: "Lock")
        let closeItem = UIBarButtonItem(image: UIImage(systemName: "xmark.circle"), style: .plain, target: self, action: #selector(onCloseTapped))
        closeItem.tintColor = .systemRed
        closeItem.accessibilityLabel = String(localized: "Close")
        let items = [closeItem, lockItem, findItem]
        navigationItem.rightBarButtonItems = items
        parent?.navigationItem.rightBarButtonItems = items
    }

    @objc private func onToggleFind() {
        findState.toggle(on: session.termInterface)
    }

    @objc private func onToggleLock() {
        isLocked.toggle()
        session.termInterface.setInteractionLocked(isLocked)
        refreshToolbar()
    }

    @objc private func onCloseTapped() {
        GhostRemoteSessionManager.shared.closeSession(session.id)
        if let onClose { onClose() }
        else { dismiss(animated: true) }
    }
}
