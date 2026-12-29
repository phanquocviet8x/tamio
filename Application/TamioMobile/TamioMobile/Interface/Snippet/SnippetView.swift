//
//  SnippetView.swift
//  TamioMobile
//
//  Pure UIKit snippets list with group filter segmented bar, `UISearchController`,
//  monospaced command preview, one-tap Run button, swipe-to-delete, and context menu.
//

import Combine
import SwiftUI
import TamioDesign
import TamioModule
import UIKit

struct SnippetView: View {
    var body: some View {
        SnippetUIKitBridge()
            .navigationTitle("Snippets")
            .navigationBarTitleDisplayMode(.large)
            .ignoresSafeArea()
            .appleGroupedBackground()
    }
}

private struct SnippetUIKitBridge: UIViewControllerRepresentable {
    func makeUIViewController(context _: Context) -> SnippetListViewController {
        SnippetListViewController(style: .insetGrouped)
    }

    func updateUIViewController(_: SnippetListViewController, context _: Context) {}
}

@MainActor
final class SnippetListViewController: UITableViewController, UISearchResultsUpdating {
    private let store = TamioStore.shared
    private var cancellables = Set<AnyCancellable>()

    private var groupNames: [String] = []
    private var groupFilter: String?
    private var searchText = ""
    private var filtered: [RDSnippet] = []

    private let searchController = UISearchController(searchResultsController: nil)
    private let groupPicker = RXMailCategoryPickerView(compact: true, scrollEnabled: true, horizontalPadding: 16)
    private let emptyLabel = UILabel()
    private var lastGroupItems: [RXMailPickerItem] = []

    override func viewDidLoad() {
        super.viewDidLoad()
        tableView.applySoftTopEdgeEffect()
        tableView.register(SnippetCell.self, forCellReuseIdentifier: "snippetCell")
        tableView.rowHeight = UITableView.automaticDimension
        tableView.estimatedRowHeight = 96

        searchController.obscuresBackgroundDuringPresentation = false
        searchController.searchResultsUpdater = self
        searchController.searchBar.placeholder = String(localized: "Search snippets")

        groupPicker.onSelect = { [weak self] id in
            guard let self else { return }
            self.groupFilter = id == "__all__" ? nil : id
            self.reloadData(animatedPicker: true)
        }

        emptyLabel.textAlignment = .center
        emptyLabel.numberOfLines = 0
        emptyLabel.font = .preferredFont(forTextStyle: .subheadline)
        emptyLabel.textColor = .secondaryLabel
        tableView.backgroundView = emptyLabel

        store.$snippetGroup
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.reloadData() }
            .store(in: &cancellables)
        reloadData(animatedPicker: false)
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

    private func reloadData(animatedPicker: Bool = false) {
        let all = store.snippetGroup.snippets
        let names = Set(all.map(\.group))
            .filter { !$0.isEmpty }
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        if names != groupNames {
            groupNames = names
            if let groupFilter, !names.contains(groupFilter) {
                self.groupFilter = nil
            }
        }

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
            if tableView.tableHeaderView == nil {
                let header = UIView(frame: CGRect(x: 0, y: 0, width: tableView.bounds.width, height: 52))
                groupPicker.translatesAutoresizingMaskIntoConstraints = false
                header.addSubview(groupPicker)
                NSLayoutConstraint.activate([
                    groupPicker.leadingAnchor.constraint(equalTo: header.leadingAnchor),
                    groupPicker.trailingAnchor.constraint(equalTo: header.trailingAnchor),
                    groupPicker.centerYAnchor.constraint(equalTo: header.centerYAnchor),
                    groupPicker.heightAnchor.constraint(equalToConstant: 40),
                ])
                tableView.tableHeaderView = header
            }
            lastGroupItems = items
            groupPicker.configure(items: items, selectedID: groupFilter ?? "__all__", animated: animatedPicker)
        } else if tableView.tableHeaderView != nil {
            lastGroupItems = []
            tableView.tableHeaderView = nil
        }

        var result = all
        if let groupFilter {
            result = result.filter { $0.group == groupFilter }
        }
        if !searchText.isEmpty {
            result = result.filter { $0.isQualifiedForSearch(text: searchText) }
        }
        filtered = result.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }

        if all.isEmpty {
            emptyLabel.text = String(localized: "No Snippets Yet\nSave reusable shell commands and run them across one or many servers in a single tap.")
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
        filtered.isEmpty ? 0 : 1
    }

    override func tableView(_: UITableView, numberOfRowsInSection _: Int) -> Int {
        filtered.count
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "snippetCell", for: indexPath) as! SnippetCell
        let snippet = filtered[indexPath.row]
        cell.configure(snippet: snippet) {
            SnippetActions.run(snippet.id)
        }
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        presentEditor(filtered[indexPath.row].id)
    }

    override func tableView(_: UITableView, trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath) -> UISwipeActionsConfiguration? {
        let snippet = filtered[indexPath.row]
        let delete = UIContextualAction(style: .normal, title: String(localized: "Delete")) { _, _, done in
            SnippetActions.delete(snippet.id)
            done(true)
        }
        delete.backgroundColor = .systemRed
        delete.image = UIImage(systemName: "trash")

        let run = UIContextualAction(style: .normal, title: String(localized: "Run")) { _, _, done in
            SnippetActions.run(snippet.id)
            done(true)
        }
        run.backgroundColor = .systemBlue
        run.image = UIImage(systemName: "play.fill")

        return UISwipeActionsConfiguration(actions: [delete, run])
    }

    override func tableView(_: UITableView, contextMenuConfigurationForRowAt indexPath: IndexPath, point _: CGPoint) -> UIContextMenuConfiguration? {
        let snippet = filtered[indexPath.row]
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
            let run = UIAction(title: String(localized: "Run…"), image: UIImage(systemName: "play.fill")) { _ in
                SnippetActions.run(snippet.id)
            }
            let edit = UIAction(title: String(localized: "Edit…"), image: UIImage(systemName: "pencil")) { _ in
                self?.presentEditor(snippet.id)
            }
            let dup = UIAction(title: String(localized: "Duplicate"), image: UIImage(systemName: "plus.square.on.square")) { _ in
                SnippetActions.duplicate(snippet.id)
            }
            let copy = UIAction(title: String(localized: "Copy Command"), image: UIImage(systemName: "doc.on.doc")) { _ in
                UIBridge.sendPasteboard(str: snippet.code)
            }
            let del = UIAction(title: String(localized: "Delete…"), image: UIImage(systemName: "trash"), attributes: [.destructive]) { _ in
                SnippetActions.delete(snippet.id)
            }
            return UIMenu(children: [run, edit, dup, copy, del])
        }
    }

    @objc private func onAdd() { presentEditor(nil) }

    private func presentEditor(_ id: RDSnippet.ID?) {
        let nav = UINavigationController()
        let vc = EditSnippetTableController(editID: id) { [weak nav] in
            nav?.dismissModalSheet(animated: true)
        }
        nav.viewControllers = [vc]
        if let id {
            nav.applyZoomTransition { [weak self] in
                guard let self,
                      let row = self.filtered.firstIndex(where: { $0.id == id }),
                      let cell = self.tableView.cellForRow(at: IndexPath(row: row, section: 0))
                else { return nil }
                return cell.contentView
            }
        }
        present(nav, animated: true)
    }
}

private final class SnippetCell: UITableViewCell {
    private let iconView = UIImageView()
    private let nameLabel = UILabel()
    private let commentLabel = UILabel()
    private let runButton = UIButton(type: .system)
    private let codeBox = UIView()
    private let codeLabel = UILabel()
    private var onRun: (() -> Void)?

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)

        iconView.tintColor = .secondaryLabel
        iconView.contentMode = .scaleAspectFit
        iconView.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            iconView.widthAnchor.constraint(equalToConstant: 22),
            iconView.heightAnchor.constraint(equalToConstant: 22),
        ])

        nameLabel.font = .preferredFont(forTextStyle: .body).withWeight(.semibold)
        nameLabel.numberOfLines = 0
        commentLabel.font = .preferredFont(forTextStyle: .caption1)
        commentLabel.textColor = .secondaryLabel
        commentLabel.numberOfLines = 0

        let titleStack = UIStackView(arrangedSubviews: [nameLabel, commentLabel])
        titleStack.axis = .vertical
        titleStack.spacing = 2

        runButton.setImage(UIImage(systemName: "play.fill"), for: .normal)
        runButton.addTarget(self, action: #selector(onRunTapped), for: .touchUpInside)
        runButton.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            runButton.widthAnchor.constraint(equalToConstant: 36),
            runButton.heightAnchor.constraint(equalToConstant: 32),
        ])

        let topRow = UIStackView(arrangedSubviews: [iconView, titleStack, runButton])
        topRow.alignment = .center
        topRow.spacing = 10

        codeBox.backgroundColor = .tertiarySystemGroupedBackground
        codeBox.layer.cornerRadius = 10
        codeBox.layer.cornerCurve = .continuous
        codeLabel.font = .monospacedSystemFont(ofSize: 11.5, weight: .regular)
        codeLabel.textColor = .secondaryLabel
        codeLabel.numberOfLines = 3
        codeLabel.translatesAutoresizingMaskIntoConstraints = false
        codeBox.addSubview(codeLabel)
        NSLayoutConstraint.activate([
            codeLabel.leadingAnchor.constraint(equalTo: codeBox.leadingAnchor, constant: 10),
            codeLabel.trailingAnchor.constraint(equalTo: codeBox.trailingAnchor, constant: -10),
            codeLabel.topAnchor.constraint(equalTo: codeBox.topAnchor, constant: 8),
            codeLabel.bottomAnchor.constraint(equalTo: codeBox.bottomAnchor, constant: -8),
        ])

        let root = UIStackView(arrangedSubviews: [topRow, codeBox])
        root.axis = .vertical
        root.spacing = 8
        root.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(root)
        NSLayoutConstraint.activate([
            root.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 14),
            root.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -14),
            root.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 10),
            root.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -10),
        ])
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    func configure(snippet: RDSnippet, onRun: @escaping () -> Void) {
        self.onRun = onRun
        iconView.image = UIImage(systemName: snippet.getSFAvatar()) ?? UIImage(systemName: "terminal")
        nameLabel.text = snippet.name
        commentLabel.text = snippet.comment
        commentLabel.isHidden = snippet.comment.isEmpty
        codeLabel.text = snippet.code.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    @objc private func onRunTapped() { onRun?() }
}

private extension UIFont {
    func withWeight(_ weight: UIFont.Weight) -> UIFont {
        let desc = fontDescriptor.addingAttributes([.traits: [UIFontDescriptor.TraitKey.weight: weight]])
        return UIFont(descriptor: desc, size: pointSize)
    }
}

@MainActor
enum SnippetActions {
    static func run(_ id: RDSnippet.ID) {
        let snippet = TamioStore.shared.snippetGroup[id]
        guard !snippet.code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            UIBridge.presentError(with: String(localized: "This snippet has no command to run."))
            return
        }
        TamioUtil.createExecuteFor(snippet: snippet)
    }

    static func duplicate(_ id: RDSnippet.ID) {
        var copy = TamioStore.shared.snippetGroup[id]
        copy.id = UUID()
        copy.name += " " + String(localized: "copy")
        TamioStore.shared.snippetGroup.insert(copy)
    }

    static func delete(_ id: RDSnippet.ID) {
        let snippet = TamioStore.shared.snippetGroup[id]
        UIBridge.requiresConfirmation(
            message: snippet.name.isEmpty ? String(localized: "Delete this snippet?") : String(localized: "Delete \(snippet.name)?"),
            confirmTitle: String(localized: "Delete"),
            destructive: true
        ) { confirmed in
            if confirmed { TamioStore.shared.snippetGroup.delete(id) }
        }
    }
}
