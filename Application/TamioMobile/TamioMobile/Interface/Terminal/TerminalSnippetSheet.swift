//
//  TerminalSnippetSheet.swift
//  TamioMobile
//
//  Pure UIKit snippet drawer for mobile terminals: `UISearchController`,
//  auto-return toggle, and virtualized `UITableView` of monospaced snippet
//  cards. Keeps a thin SwiftUI wrapper for existing modal presenters.
//

import Combine
import SwiftUI
import TamioDesign
import TamioModule
import UIKit

struct TerminalSnippetSheet: View {
    let onSend: (String) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        TerminalSnippetSheetBridge(onSend: onSend, onClose: { dismiss() })
            .ignoresSafeArea()
            .presentationDetents([.medium, .large])
    }
}

private struct TerminalSnippetSheetBridge: UIViewControllerRepresentable {
    let onSend: (String) -> Void
    let onClose: () -> Void

    func makeUIViewController(context _: Context) -> UINavigationController {
        let vc = TerminalSnippetTableController(onSend: onSend, onClose: onClose)
        return UINavigationController(rootViewController: vc)
    }

    func updateUIViewController(_: UINavigationController, context _: Context) {}
}

@MainActor
private final class TerminalSnippetTableController: UITableViewController, UISearchResultsUpdating {
    private static let cellID = "SnippetSheetCell"
    private let onSend: (String) -> Void
    private let onClose: () -> Void
    private let store = TamioStore.shared
    private let searchController = UISearchController(searchResultsController: nil)
    private var cancellable: AnyCancellable?

    private var runImmediately = true
    private var filtered: [RDSnippet] = []

    init(onSend: @escaping (String) -> Void, onClose: @escaping () -> Void) {
        self.onSend = onSend
        self.onClose = onClose
        super.init(style: .insetGrouped)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        tableView.applySoftTopEdgeEffect()
        title = String(localized: "Run Snippet")
        navigationItem.leftBarButtonItem = UIBarButtonItem(
            title: String(localized: "Close"),
            style: .plain,
            target: self,
            action: #selector(handleClose)
        )
        searchController.searchResultsUpdater = self
        searchController.obscuresBackgroundDuringPresentation = false
        searchController.searchBar.placeholder = String(localized: "Search snippets")
        navigationItem.searchController = searchController

        tableView.backgroundColor = RXNativeColor.window
        tableView.rowHeight = UITableView.automaticDimension
        tableView.estimatedRowHeight = 84
        tableView.register(TerminalSnippetCell.self, forCellReuseIdentifier: Self.cellID)

        cancellable = store.objectWillChange
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                DispatchQueue.main.async { self?.reloadSnippets() }
            }
        reloadSnippets()
    }

    private func reloadSnippets() {
        let all = store.snippetGroup.snippets
        let q = searchController.searchBar.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let matched = q.isEmpty ? all : all.filter { $0.isQualifiedForSearch(text: q) }
        filtered = matched.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }

        if all.isEmpty {
            var cfg = UIContentUnavailableConfiguration.empty()
            cfg.image = UIImage(systemName: "chevron.left.forwardslash.chevron.right")
            cfg.text = String(localized: "No Snippets Yet")
            cfg.secondaryText = String(localized: "Create snippets in the Snippets tab to run them in one tap from any terminal.")
            contentUnavailableConfiguration = cfg
        } else {
            contentUnavailableConfiguration = nil
        }
        tableView.reloadData()
    }

    func updateSearchResults(for _: UISearchController) {
        reloadSnippets()
    }

    @objc private func handleClose() {
        onClose()
    }

    @objc private func toggleRunImmediately(_ sender: UISwitch) {
        runImmediately = sender.isOn
    }

    override func numberOfSections(in _: UITableView) -> Int {
        store.snippetGroup.snippets.isEmpty ? 0 : 2
    }

    override func tableView(_: UITableView, titleForHeaderInSection section: Int) -> String? {
        section == 1 ? String(localized: "Snippets") : nil
    }

    override func tableView(_: UITableView, numberOfRowsInSection section: Int) -> Int {
        section == 0 ? 1 : filtered.count
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        if indexPath.section == 0 {
            let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
            cell.backgroundColor = RXNativeColor.surface
            cell.selectionStyle = .none
            cell.textLabel?.text = String(localized: "Press Return automatically")
            cell.textLabel?.font = RXNativeFont.body
            cell.textLabel?.textColor = RXNativeColor.ink
            let toggle = UISwitch()
            toggle.isOn = runImmediately
            toggle.addTarget(self, action: #selector(toggleRunImmediately(_:)), for: .valueChanged)
            cell.accessoryView = toggle
            return cell
        }

        let cell = tableView.dequeueReusableCell(withIdentifier: Self.cellID, for: indexPath) as! TerminalSnippetCell
        cell.configure(filtered[indexPath.row])
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        guard indexPath.section == 1, indexPath.row < filtered.count else { return }
        let snippet = filtered[indexPath.row]
        onSend(runImmediately ? snippet.code + "\n" : snippet.code)
        onClose()
    }
}

private final class TerminalSnippetCell: UITableViewCell {
    private let iconView = UIImageView()
    private let nameLabel = UILabel()
    private let groupLabel = UILabel()
    private let codeContainer = UIView()
    private let codeLabel = UILabel()

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        backgroundColor = RXNativeColor.surface

        iconView.tintColor = RXNativeColor.accent
        iconView.contentMode = .scaleAspectFit
        iconView.setContentHuggingPriority(.required, for: .horizontal)

        nameLabel.font = RXNativeFont.bodyStrong
        nameLabel.textColor = RXNativeColor.ink
        nameLabel.numberOfLines = 0

        groupLabel.font = RXNativeFont.caption
        groupLabel.textColor = RXNativeColor.inkSecondary
        groupLabel.setContentHuggingPriority(.required, for: .horizontal)

        let head = UIStackView(arrangedSubviews: [iconView, nameLabel, groupLabel])
        head.axis = .horizontal
        head.alignment = .center
        head.spacing = 8

        codeContainer.backgroundColor = UIColor(red: 0.08, green: 0.09, blue: 0.11, alpha: 1.0)
        codeContainer.layer.cornerRadius = 10
        codeContainer.layer.cornerCurve = .continuous

        codeLabel.font = UIFont.monospacedSystemFont(ofSize: 12, weight: .regular)
        codeLabel.textColor = UIColor(white: 0.92, alpha: 1.0)
        codeLabel.numberOfLines = 0
        codeLabel.translatesAutoresizingMaskIntoConstraints = false
        codeContainer.addSubview(codeLabel)

        let stack = UIStackView(arrangedSubviews: [head, codeContainer])
        stack.axis = .vertical
        stack.spacing = 6
        stack.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(stack)

        NSLayoutConstraint.activate([
            iconView.widthAnchor.constraint(equalToConstant: 18),
            iconView.heightAnchor.constraint(equalToConstant: 18),

            codeLabel.topAnchor.constraint(equalTo: codeContainer.topAnchor, constant: 10),
            codeLabel.bottomAnchor.constraint(equalTo: codeContainer.bottomAnchor, constant: -10),
            codeLabel.leadingAnchor.constraint(equalTo: codeContainer.leadingAnchor, constant: 10),
            codeLabel.trailingAnchor.constraint(equalTo: codeContainer.trailingAnchor, constant: -10),

            stack.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 10),
            stack.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -10),
            stack.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -16),
        ])
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    func configure(_ snippet: RDSnippet) {
        iconView.image = UIImage(systemName: snippet.getSFAvatar())
        nameLabel.text = snippet.name
        groupLabel.text = snippet.group
        groupLabel.isHidden = snippet.group.isEmpty
        codeLabel.text = snippet.code
    }
}
