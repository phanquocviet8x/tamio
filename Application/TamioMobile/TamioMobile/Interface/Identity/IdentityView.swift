//
//  IdentityView.swift
//  TamioMobile
//
//  Pure UIKit `.insetGrouped` identities manager:
//  - Grouped sections, algorithm/type badge, server usage count
//  - Swipe to copy public key or delete, `UIContextMenuConfiguration`, `UISearchController`
//  - Combine-driven updates with zero SwiftUI list diffing overhead
//

import Combine
import SwiftUI
import TamioDesign
import TamioModule
import UIKit

struct IdentityView: View {
    var body: some View {
        IdentityUIKitBridge()
            .navigationTitle("Identities")
            .navigationBarTitleDisplayMode(.large)
            .ignoresSafeArea()
            .appleGroupedBackground()
    }
}

private struct IdentityUIKitBridge: UIViewControllerRepresentable {
    func makeUIViewController(context _: Context) -> IdentityListViewController {
        IdentityListViewController(style: .insetGrouped)
    }

    func updateUIViewController(_: IdentityListViewController, context _: Context) {}
}

@MainActor
final class IdentityListViewController: UITableViewController, UISearchResultsUpdating {
    private let store = TamioStore.shared
    private var cancellables = Set<AnyCancellable>()

    private var searchText = ""
    private var sections: [(name: String, identities: [RDIdentity])] = []

    private let searchController = UISearchController(searchResultsController: nil)
    private let emptyLabel = UILabel()

    override func viewDidLoad() {
        super.viewDidLoad()
        tableView.applySoftTopEdgeEffect()
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "idCell")

        searchController.obscuresBackgroundDuringPresentation = false
        searchController.searchResultsUpdater = self
        searchController.searchBar.placeholder = String(localized: "Search identities")

        emptyLabel.textAlignment = .center
        emptyLabel.numberOfLines = 0
        emptyLabel.font = .preferredFont(forTextStyle: .subheadline)
        emptyLabel.textColor = .secondaryLabel
        tableView.backgroundView = emptyLabel

        store.$identityGroup
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.reloadData() }
            .store(in: &cancellables)
        store.$machineGroup
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.tableView.reloadData() }
            .store(in: &cancellables)
        reloadData()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        navigationItem.searchController = searchController
        navigationItem.rightBarButtonItem = UIBarButtonItem(
            image: UIImage(systemName: "plus"),
            style: .plain,
            target: self,
            action: #selector(onAdd)
        )
    }

    private func reloadData() {
        let all = store.identityGroup.shared
        let key = searchText.trimmingCharacters(in: .whitespaces).lowercased()
        let filtered = key.isEmpty ? all : all.filter {
            $0.name.lowercased().contains(key)
                || $0.group.lowercased().contains(key)
                || $0.comment.lowercased().contains(key)
        }

        let names = Set(filtered.map(\.group)).sorted { lhs, rhs in
            if lhs.isEmpty { return false }
            if rhs.isEmpty { return true }
            return lhs.localizedStandardCompare(rhs) == .orderedAscending
        }
        sections = names.map { name in
            (name, filtered.filter { $0.group == name }.sorted { $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending })
        }

        if all.isEmpty {
            emptyLabel.text = String(localized: "No Identities Yet\nStore reusable SSH keys you can assign to any server with any username.")
            emptyLabel.isHidden = false
        } else if filtered.isEmpty {
            emptyLabel.text = String(localized: "No matches")
            emptyLabel.isHidden = false
        } else {
            emptyLabel.isHidden = true
        }
        tableView.reloadData()
    }

    func updateSearchResults(for searchController: UISearchController) {
        searchText = searchController.searchBar.text ?? ""
        reloadData()
    }

    override func numberOfSections(in _: UITableView) -> Int {
        sections.count
    }

    override func tableView(_: UITableView, titleForHeaderInSection section: Int) -> String? {
        let name = sections[section].name
        return name.isEmpty ? String(localized: "General") : name
    }

    override func tableView(_: UITableView, numberOfRowsInSection section: Int) -> Int {
        sections[section].identities.count
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "idCell", for: indexPath)
        let identity = sections[indexPath.section].identities[indexPath.row]
        let usageCount = store.machineGroup.machines.filter { $0.associatedIdentity == identity.id.uuidString }.count

        var config = cell.defaultContentConfiguration()
        let icon = identity.usesAgent ? "person.badge.key" : (identity.privateKey.isEmpty ? "lock" : "key")
        config.image = UIImage(systemName: icon)
        config.imageProperties.tintColor = .secondaryLabel
        config.text = identity.displayName

        let badge = badgeText(for: identity)
        config.secondaryText = usageCount > 0 ? "\(badge) · \(String(localized: "\(usageCount) server(s)"))" : badge
        config.secondaryTextProperties.color = .secondaryLabel
        cell.contentConfiguration = config
        cell.accessoryType = .disclosureIndicator
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        let id = sections[indexPath.section].identities[indexPath.row].id
        presentEditor(id)
    }

    override func tableView(_: UITableView, leadingSwipeActionsConfigurationForRowAt indexPath: IndexPath) -> UISwipeActionsConfiguration? {
        let identity = sections[indexPath.section].identities[indexPath.row]
        guard !identity.publicKey.isEmpty else { return nil }
        let copy = UIContextualAction(style: .normal, title: String(localized: "Copy Public Key")) { _, _, done in
            UIBridge.sendPasteboard(str: identity.publicKey)
            done(true)
        }
        copy.backgroundColor = .systemBlue
        copy.image = UIImage(systemName: "doc.on.clipboard")
        return UISwipeActionsConfiguration(actions: [copy])
    }

    override func tableView(_: UITableView, trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath) -> UISwipeActionsConfiguration? {
        let identity = sections[indexPath.section].identities[indexPath.row]
        let delete = UIContextualAction(style: .normal, title: String(localized: "Delete")) { _, _, done in
            IdentityActions.delete(identity.id)
            done(true)
        }
        delete.backgroundColor = .systemRed
        delete.image = UIImage(systemName: "trash")
        return UISwipeActionsConfiguration(actions: [delete])
    }

    override func tableView(_: UITableView, contextMenuConfigurationForRowAt indexPath: IndexPath, point _: CGPoint) -> UIContextMenuConfiguration? {
        let identity = sections[indexPath.section].identities[indexPath.row]
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { _ in
            let dup = UIAction(title: String(localized: "Duplicate"), image: UIImage(systemName: "plus.square.on.square")) { _ in
                IdentityActions.duplicate(identity.id)
            }
            let copy = UIAction(title: String(localized: "Copy Public Key"), image: UIImage(systemName: "doc.on.clipboard"), attributes: identity.publicKey.isEmpty ? [.disabled] : []) { _ in
                UIBridge.sendPasteboard(str: identity.publicKey)
            }
            let del = UIAction(title: String(localized: "Delete…"), image: UIImage(systemName: "trash"), attributes: [.destructive]) { _ in
                IdentityActions.delete(identity.id)
            }
            return UIMenu(children: [dup, copy, del])
        }
    }

    private func badgeText(for identity: RDIdentity) -> String {
        if identity.usesAgent {
            return identity.agentName ?? String(localized: "SSH Agent (macOS)")
        }
        if let algo = identity.keyAlgorithm {
            return algo == "ed25519" ? "Ed25519" : algo.uppercased()
        }
        return identity.privateKey.isEmpty ? String(localized: "Password") : String(localized: "SSH Key")
    }

    @objc private func onAdd() { presentEditor(nil) }

    private func presentEditor(_ id: RDIdentity.ID?) {
        let nav = UINavigationController()
        let vc = EditIdentityTableController(editID: id, embedded: false, onSaved: nil) { [weak nav] in
            nav?.dismissModalSheet(animated: true)
        }
        nav.viewControllers = [vc]
        present(nav, animated: true)
    }
}

@MainActor
enum IdentityActions {
    static func duplicate(_ id: RDIdentity.ID) {
        var copy = TamioStore.shared.identityGroup[id]
        guard copy.hasCredentials else { return }
        copy.id = UUID()
        copy.name = copy.displayName + " " + String(localized: "copy")
        TamioStore.shared.identityGroup.insert(copy)
    }

    static func delete(_ id: RDIdentity.ID) {
        let store = TamioStore.shared
        let identity = store.identityGroup[id]
        let users = store.machineGroup.machines.filter { $0.associatedIdentity == id.uuidString }.count
        UIBridge.requiresConfirmation(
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
