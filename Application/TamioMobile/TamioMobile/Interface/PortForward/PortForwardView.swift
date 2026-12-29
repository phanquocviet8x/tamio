//
//  PortForwardView.swift
//  TamioMobile
//
//  Pure UIKit `.insetGrouped` port forwards table with inline `UISwitch`,
//  trailing swipe actions, `UIContextMenuConfiguration`, `UISearchController`,
//  and Combine bindings. Thin SwiftUI bridge keeps `ContentView` unchanged.
//

import Combine
import SwiftUI
import TamioDesign
import TamioModule
import UIKit

struct PortForwardView: View {
    var body: some View {
        PortForwardUIKitBridge()
            .navigationTitle("Port Forward")
            .navigationBarTitleDisplayMode(.large)
            .ignoresSafeArea()
            .appleGroupedBackground()
    }
}

private struct PortForwardUIKitBridge: UIViewControllerRepresentable {
    func makeUIViewController(context _: Context) -> PortForwardTableViewController {
        PortForwardTableViewController(style: .insetGrouped)
    }

    func updateUIViewController(_: PortForwardTableViewController, context _: Context) {}
}

// MARK: - Pure UIKit View Controller

@MainActor
final class PortForwardTableViewController: UITableViewController, UISearchResultsUpdating {
    private let store = TamioStore.shared
    private let backend = PortForwardBackend.shared
    private var cancellables = Set<AnyCancellable>()

    private var allForwards: [RDPortForward] = []
    private var filtered: [RDPortForward] = []
    private var searchText = ""

    private let searchController = UISearchController(searchResultsController: nil)
    private let emptyLabel = UILabel()

    override func viewDidLoad() {
        super.viewDidLoad()
        tableView.applySoftTopEdgeEffect()
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "pfCell")

        searchController.obscuresBackgroundDuringPresentation = false
        searchController.searchResultsUpdater = self
        searchController.searchBar.placeholder = String(localized: "Search forwards")

        emptyLabel.textAlignment = .center
        emptyLabel.numberOfLines = 0
        emptyLabel.font = .preferredFont(forTextStyle: .subheadline)
        emptyLabel.textColor = .secondaryLabel
        tableView.backgroundView = emptyLabel

        bindData()
        reloadData()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        navigationItem.searchController = searchController
        updateToolbarButtons()
    }

    private func bindData() {
        store.$portForwardGroup
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.reloadData() }
            .store(in: &cancellables)

        backend.$container
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.updateToolbarButtons()
                self?.tableView.reloadData()
            }
            .store(in: &cancellables)
    }

    private func updateToolbarButtons() {
        var items: [UIBarButtonItem] = [
            UIBarButtonItem(image: UIImage(systemName: "plus"), style: .plain, target: self, action: #selector(onAdd)),
        ]
        if !backend.container.isEmpty {
            items.append(UIBarButtonItem(image: UIImage(systemName: "stop.circle"), style: .plain, target: self, action: #selector(onStopAll)))
        }
        navigationItem.rightBarButtonItems = items
    }

    private func reloadData() {
        allForwards = store.portForwardGroup.forwards
        let key = searchText.trimmingCharacters(in: .whitespaces).lowercased()
        filtered = key.isEmpty ? allForwards : allForwards.filter {
            $0.targetHost.lowercased().contains(key)
                || String($0.targetPort).contains(key)
                || String($0.bindPort).contains(key)
                || ($0.getMachineName() ?? "").lowercased().contains(key)
        }

        if allForwards.isEmpty {
            emptyLabel.text = String(localized: "No Port Forwards\nCreate an SSH tunnel to securely forward local or remote ports through your saved servers.")
            emptyLabel.isHidden = false
        } else if filtered.isEmpty {
            emptyLabel.text = String(localized: "No matches")
            emptyLabel.isHidden = false
        } else {
            emptyLabel.isHidden = true
        }

        updateToolbarButtons()
        tableView.reloadData()
    }

    func updateSearchResults(for searchController: UISearchController) {
        searchText = searchController.searchBar.text ?? ""
        reloadData()
    }

    // MARK: - Table Data Source & Delegate

    override func numberOfSections(in _: UITableView) -> Int {
        filtered.isEmpty ? 0 : 1
    }

    override func tableView(_: UITableView, titleForHeaderInSection _: Int) -> String? {
        String(localized: "Tunnels")
    }

    override func tableView(_: UITableView, numberOfRowsInSection _: Int) -> Int {
        filtered.count
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "pfCell", for: indexPath)
        let forward = filtered[indexPath.row]
        let running = backend.sessionExists(withPortForwardID: forward.id)

        var config = cell.defaultContentConfiguration()
        let endpoint = forward.forwardOrientation == .dynamicSocks5
            ? "localhost:\(forward.bindPort) (SOCKS5)"
            : ":\(forward.bindPort) → \(forward.targetHost):\(forward.targetPort)"
        let dir: String = switch forward.forwardOrientation {
        case .listenLocal: String(localized: "Local")
        case .listenRemote: String(localized: "Remote")
        case .dynamicSocks5: String(localized: "SOCKS5")
        }
        let iconName: String = switch forward.forwardOrientation {
        case .listenLocal: "arrow.right"
        case .listenRemote: "arrow.left"
        case .dynamicSocks5: "network"
        }

        config.image = UIImage(systemName: iconName)
        config.imageProperties.tintColor = running ? .systemGreen : .secondaryLabel
        config.text = endpoint
        config.textProperties.font = .monospacedSystemFont(ofSize: 14, weight: .medium)
        config.secondaryText = "\(dir) · \(forward.getMachineName() ?? String(localized: "No server selected"))"
        config.secondaryTextProperties.color = .secondaryLabel
        cell.contentConfiguration = config
        cell.selectionStyle = .none

        let toggle = UISwitch()
        toggle.isOn = running
        toggle.isEnabled = (forward.usingMachine != nil)
        toggle.tag = indexPath.row
        toggle.addTarget(self, action: #selector(onSwitchChanged(_:)), for: .valueChanged)
        cell.accessoryView = toggle
        return cell
    }

    override func tableView(_: UITableView, trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath) -> UISwipeActionsConfiguration? {
        let forward = filtered[indexPath.row]
        let running = backend.sessionExists(withPortForwardID: forward.id)

        let delete = UIContextualAction(style: .normal, title: String(localized: "Delete")) { _, _, done in
            PortForwardActions.delete(forward.id)
            done(true)
        }
        delete.backgroundColor = .systemRed
        delete.image = UIImage(systemName: "trash")

        let edit = UIContextualAction(style: .normal, title: String(localized: "Edit")) { [weak self] _, _, done in
            if !running { self?.presentEditor(forward.id) }
            done(true)
        }
        edit.backgroundColor = running ? .systemGray : .systemOrange
        edit.image = UIImage(systemName: "pencil")

        return UISwipeActionsConfiguration(actions: [delete, edit])
    }

    override func tableView(_: UITableView, contextMenuConfigurationForRowAt indexPath: IndexPath, point _: CGPoint) -> UIContextMenuConfiguration? {
        let forward = filtered[indexPath.row]
        let running = backend.sessionExists(withPortForwardID: forward.id)
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
            let edit = UIAction(title: String(localized: "Edit…"), image: UIImage(systemName: "pencil"), attributes: running ? [.disabled] : []) { _ in
                self?.presentEditor(forward.id)
            }
            let dup = UIAction(title: String(localized: "Duplicate"), image: UIImage(systemName: "plus.square.on.square")) { _ in
                PortForwardActions.duplicate(forward.id)
            }
            let copyCmd = UIAction(title: String(localized: "Copy SSH Command"), image: UIImage(systemName: "doc.on.doc"), attributes: forward.getCommand() == nil ? [.disabled] : []) { _ in
                UIBridge.sendPasteboard(str: forward.getCommand() ?? "")
            }
            let del = UIAction(title: String(localized: "Delete…"), image: UIImage(systemName: "trash"), attributes: [.destructive]) { _ in
                PortForwardActions.delete(forward.id)
            }
            return UIMenu(children: [edit, dup, copyCmd, del])
        }
    }

    // MARK: - Actions

    @objc private func onAdd() { presentEditor(nil) }

    @objc private func onStopAll() {
        for context in backend.container {
            backend.endSession(withPortForwardID: context.info.id)
        }
    }

    @objc private func onSwitchChanged(_ sender: UISwitch) {
        let row = sender.tag
        guard row >= 0, row < filtered.count else { return }
        let id = filtered[row].id
        if sender.isOn {
            backend.createSession(withPortForwardID: id)
        } else {
            backend.endSession(withPortForwardID: id)
        }
    }

    private func presentEditor(_ id: RDPortForward.ID?) {
        let nav = UINavigationController()
        let vc = EditPortForwardTableController(editID: id) { [weak nav] in
            nav?.dismissModalSheet(animated: true)
        }
        nav.viewControllers = [vc]
        present(nav, animated: true)
    }
}

@MainActor
enum PortForwardActions {
    static func duplicate(_ id: RDPortForward.ID) {
        var copy = TamioStore.shared.portForwardGroup[id]
        copy.id = UUID()
        TamioStore.shared.portForwardGroup.insert(copy)
    }

    static func delete(_ id: RDPortForward.ID) {
        let forward = TamioStore.shared.portForwardGroup[id]
        UIBridge.requiresConfirmation(
            message: String(localized: "Delete the forward on port \(forward.bindPort)?"),
            confirmTitle: String(localized: "Delete"),
            destructive: true
        ) { confirmed in
            guard confirmed else { return }
            PortForwardBackend.shared.endSession(withPortForwardID: id)
            TamioStore.shared.portForwardGroup.delete(id)
        }
    }
}
