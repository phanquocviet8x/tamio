//
//  PickIdentityView.swift
//  TamioMobile
//
//  Pure UIKit `.insetGrouped` identity picker sheet with thin SwiftUI bridge.
//

import Combine
import SwiftUI
import TamioDesign
import TamioModule
import UIKit

struct PickIdentityView: View {
    @Binding var selection: RDIdentity.ID?
    private var completion: ((RDIdentity.ID?) -> Void)?

    init(selection: Binding<RDIdentity.ID?>) {
        _selection = selection
        completion = nil
    }

    init(completion: @escaping ((RDIdentity.ID?) -> Void)) {
        self.completion = completion
        _selection = Binding<RDIdentity.ID?> { nil } set: { _ in }
    }

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        PickIdentityBridge(
            initialSelection: selection,
            onChange: { selection = $0 },
            onCancel: {
                dismiss()
                completion?(nil)
            },
            onDone: { chosen in
                dismiss()
                completion?(chosen)
            }
        )
        .ignoresSafeArea()
        .navigationTitle("Choose Identity")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel") {
                    dismiss()
                    completion?(nil)
                }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("Done") {
                    dismiss()
                    completion?(selection)
                }
            }
        }
    }
}

private struct PickIdentityBridge: UIViewControllerRepresentable {
    let initialSelection: RDIdentity.ID?
    let onChange: (RDIdentity.ID?) -> Void
    let onCancel: () -> Void
    let onDone: (RDIdentity.ID?) -> Void

    func makeUIViewController(context _: Context) -> PickIdentityTableController {
        PickIdentityTableController(
            initialSelection: initialSelection,
            onChange: onChange,
            onCancel: onCancel,
            onDone: onDone
        )
    }

    func updateUIViewController(_: PickIdentityTableController, context _: Context) {}
}

@MainActor
final class PickIdentityTableController: UITableViewController, UIAdaptivePresentationControllerDelegate {
    private let store = TamioStore.shared
    private var rawSelection: RDIdentity.ID?
    private let onChange: (RDIdentity.ID?) -> Void
    private let onCancel: () -> Void
    private let onDone: (RDIdentity.ID?) -> Void
    private var cancellables = Set<AnyCancellable>()

    init(
        initialSelection: RDIdentity.ID?,
        onChange: @escaping (RDIdentity.ID?) -> Void,
        onCancel: @escaping () -> Void,
        onDone: @escaping (RDIdentity.ID?) -> Void
    ) {
        rawSelection = initialSelection
        self.onChange = onChange
        self.onCancel = onCancel
        self.onDone = onDone
        super.init(style: .insetGrouped)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        tableView.applySoftTopEdgeEffect()
        title = String(localized: "Choose Identity")
        view.backgroundColor = .systemGroupedBackground
        tableView.backgroundColor = .systemGroupedBackground
        tableView.rowHeight = UITableView.automaticDimension
        tableView.estimatedRowHeight = 52
        navigationItem.leftBarButtonItem = UIBarButtonItem(barButtonSystemItem: .cancel, target: self, action: #selector(cancelTapped))
        let done = UIBarButtonItem(barButtonSystemItem: .done, target: self, action: #selector(doneTapped))
        done.style = .done
        navigationItem.rightBarButtonItem = done

        store.objectWillChange
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.tableView.reloadData() }
            .store(in: &cancellables)
    }

    func presentationControllerDidDismiss(_: UIPresentationController) {
        onCancel()
    }

    override func numberOfSections(in _: UITableView) -> Int {
        rawSelection == nil ? 2 : 3
    }

    override func tableView(_: UITableView, numberOfRowsInSection section: Int) -> Int {
        if section == 0 { return 1 }
        if section == 1 { return max(1, store.identityGroup.shared.count) }
        return 1
    }

    override func tableView(_: UITableView, titleForHeaderInSection section: Int) -> String? {
        section == 1 ? String(localized: "Available Identities") : nil
    }

    override func tableView(_: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        if indexPath.section == 0 {
            let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
            cell.backgroundColor = .secondarySystemGroupedBackground
            var cfg = cell.defaultContentConfiguration()
            cfg.text = String(localized: "New SSH Key…")
            cfg.image = UIImage(systemName: "plus.circle.fill")
            cfg.textProperties.color = RXNativeColor.accent
            cfg.imageProperties.tintColor = RXNativeColor.accent
            cell.contentConfiguration = cfg
            return cell
        }

        if indexPath.section == 2 {
            let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
            cell.backgroundColor = .secondarySystemGroupedBackground
            var cfg = cell.defaultContentConfiguration()
            cfg.text = String(localized: "Clear Selection")
            cfg.image = UIImage(systemName: "xmark.circle")
            cfg.textProperties.color = RXNativeColor.danger
            cfg.imageProperties.tintColor = RXNativeColor.danger
            cell.contentConfiguration = cfg
            return cell
        }

        let identities = store.identityGroup.shared
        if identities.isEmpty {
            let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
            cell.backgroundColor = .secondarySystemGroupedBackground
            cell.selectionStyle = .none
            var cfg = cell.defaultContentConfiguration()
            cfg.text = String(localized: "No saved identities yet.")
            cfg.textProperties.color = .secondaryLabel
            cell.contentConfiguration = cfg
            return cell
        }

        let identity = identities[indexPath.row]
        let isSelected = rawSelection == identity.id
        let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
        cell.backgroundColor = .secondarySystemGroupedBackground

        let icon = UIImageView(image: UIImage(systemName: isSelected ? "checkmark.circle.fill" : "circle"))
        icon.tintColor = isSelected ? RXNativeColor.accent : .secondaryLabel
        icon.preferredSymbolConfiguration = .init(pointSize: 20, weight: .regular)
        icon.contentMode = .scaleAspectFit
        icon.setContentHuggingPriority(.required, for: .horizontal)
        icon.setContentCompressionResistancePriority(.required, for: .horizontal)

        let title = UILabel()
        title.text = identity.displayName
        title.font = .preferredFont(forTextStyle: .body)
        title.textColor = .label
        title.numberOfLines = 0

        let stack = UIStackView(arrangedSubviews: [title])
        stack.axis = .vertical
        stack.spacing = 2
        if !identity.group.isEmpty {
            let group = UILabel()
            group.text = identity.group
            group.font = .preferredFont(forTextStyle: .caption1)
            group.textColor = .secondaryLabel
            group.numberOfLines = 0
            stack.addArrangedSubview(group)
        }

        let row = UIStackView(arrangedSubviews: [icon, stack])
        row.axis = .horizontal
        row.alignment = .center
        row.spacing = 12
        row.translatesAutoresizingMaskIntoConstraints = false
        cell.contentView.addSubview(row)
        NSLayoutConstraint.activate([
            row.topAnchor.constraint(equalTo: cell.contentView.topAnchor, constant: 10),
            row.bottomAnchor.constraint(equalTo: cell.contentView.bottomAnchor, constant: -10),
            row.leadingAnchor.constraint(equalTo: cell.contentView.leadingAnchor, constant: 16),
            row.trailingAnchor.constraint(equalTo: cell.contentView.trailingAnchor, constant: -16),
        ])
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        if indexPath.section == 0 {
            let nav = UINavigationController()
            let vc = EditIdentityTableController(editID: nil, embedded: false, onSaved: { [weak self] created in
                guard let self else { return }
                self.rawSelection = created
                self.onChange(created)
                self.tableView.reloadData()
            }) { [weak nav] in
                nav?.dismissModalSheet(animated: true)
            }
            nav.viewControllers = [vc]
            present(nav, animated: true)
            return
        }
        if indexPath.section == 2 {
            rawSelection = nil
            onChange(nil)
            tableView.reloadData()
            return
        }
        let identities = store.identityGroup.shared
        guard identities.indices.contains(indexPath.row) else { return }
        rawSelection = identities[indexPath.row].id
        onChange(rawSelection)
        tableView.reloadData()
    }

    @objc private func cancelTapped() { onCancel() }
    @objc private func doneTapped() { onDone(rawSelection) }
}
