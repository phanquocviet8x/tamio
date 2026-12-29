//
//  PickMachineView.swift
//  TamioMobile
//
//  Pure UIKit `.insetGrouped` server picker sheet with thin SwiftUI bridge.
//

import Combine
import SwiftUI
import TamioDesign
import TamioModule
import UIKit

struct PickMachineView: View {
    @ObservedObject var store = TamioStore.shared

    let canSelectMany: Bool
    @Binding var selection: [RDMachine.ID]
    private var completion: (([RDMachine.ID]) -> Void)?

    init(selection: Binding<[RDMachine.ID]>, canSelectMany: Bool = true) {
        _selection = selection
        self.canSelectMany = canSelectMany
        completion = nil
    }

    init(completion: @escaping (([RDMachine.ID]) -> Void), canSelectMany: Bool = true) {
        self.completion = completion
        self.canSelectMany = canSelectMany
        _selection = Binding<[RDMachine.ID]> { [] } set: { _ in }
    }

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        PickMachineBridge(
            canSelectMany: canSelectMany,
            initialSelection: selection,
            onChange: { selection = $0 },
            onCancel: {
                dismiss()
                completion?([])
            },
            onDone: { chosen in
                dismiss()
                completion?(chosen)
            }
        )
        .ignoresSafeArea()
        .navigationTitle("Choose Servers")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel") {
                    dismiss()
                    completion?([])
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

private struct PickMachineBridge: UIViewControllerRepresentable {
    let canSelectMany: Bool
    let initialSelection: [RDMachine.ID]
    let onChange: ([RDMachine.ID]) -> Void
    let onCancel: () -> Void
    let onDone: ([RDMachine.ID]) -> Void

    func makeUIViewController(context _: Context) -> PickMachineTableController {
        PickMachineTableController(
            canSelectMany: canSelectMany,
            initialSelection: initialSelection,
            onChange: onChange,
            onCancel: onCancel,
            onDone: onDone
        )
    }

    func updateUIViewController(_: PickMachineTableController, context _: Context) {}
}

@MainActor
final class PickMachineTableController: UITableViewController, UIAdaptivePresentationControllerDelegate {
    private let store = TamioStore.shared
    private let canSelectMany: Bool
    private var rawSelection: [RDMachine.ID]
    private let onChange: ([RDMachine.ID]) -> Void
    private let onCancel: () -> Void
    private let onDone: ([RDMachine.ID]) -> Void
    private var cancellables = Set<AnyCancellable>()

    init(
        canSelectMany: Bool,
        initialSelection: [RDMachine.ID],
        onChange: @escaping ([RDMachine.ID]) -> Void,
        onCancel: @escaping () -> Void,
        onDone: @escaping ([RDMachine.ID]) -> Void
    ) {
        self.canSelectMany = canSelectMany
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
        title = String(localized: "Choose Servers")
        view.backgroundColor = .systemGroupedBackground
        tableView.backgroundColor = .systemGroupedBackground
        tableView.rowHeight = UITableView.automaticDimension
        tableView.estimatedRowHeight = 56
        navigationItem.leftBarButtonItem = UIBarButtonItem(barButtonSystemItem: .cancel, target: self, action: #selector(cancelTapped))
        let done = UIBarButtonItem(barButtonSystemItem: .done, target: self, action: #selector(doneTapped))
        done.style = .done
        navigationItem.rightBarButtonItem = done

        store.objectWillChange
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.updateEmptyState()
                self?.tableView.reloadData()
            }
            .store(in: &cancellables)
        updateEmptyState()
    }

    func presentationControllerDidDismiss(_: UIPresentationController) {
        onCancel()
    }

    private func updateEmptyState() {
        if store.machineGroup.machines.isEmpty {
            var cfg = UIContentUnavailableConfiguration.empty()
            cfg.image = UIImage(systemName: "server.rack")
            cfg.text = String(localized: "No Servers Yet")
            cfg.secondaryText = String(localized: "Add a server first before selecting targets.")
            contentUnavailableConfiguration = cfg
        } else {
            contentUnavailableConfiguration = nil
        }
    }

    override func numberOfSections(in _: UITableView) -> Int {
        guard !store.machineGroup.machines.isEmpty else { return 0 }
        return rawSelection.isEmpty ? 1 : 2
    }

    override func tableView(_: UITableView, numberOfRowsInSection section: Int) -> Int {
        section == 0 ? store.machineGroup.machines.count : 1
    }

    override func tableView(_: UITableView, titleForHeaderInSection section: Int) -> String? {
        section == 0 ? String(localized: "Servers") : nil
    }

    override func tableView(_: UITableView, titleForFooterInSection section: Int) -> String? {
        guard section == 0 else { return nil }
        return rawSelection.isEmpty
            ? String(localized: "Select one or more servers.")
            : String(localized: "\(rawSelection.count) selected")
    }

    override func tableView(_: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        if indexPath.section == 1 {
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

        let machine = store.machineGroup.machines[indexPath.row]
        let isSelected = rawSelection.contains(machine.id)
        let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
        cell.backgroundColor = .secondarySystemGroupedBackground

        let icon = UIImageView(image: UIImage(systemName: isSelected ? "checkmark.circle.fill" : "circle"))
        icon.tintColor = isSelected ? RXNativeColor.accent : .secondaryLabel
        icon.preferredSymbolConfiguration = .init(pointSize: 20, weight: .regular)
        icon.contentMode = .scaleAspectFit
        icon.setContentHuggingPriority(.required, for: .horizontal)
        icon.setContentCompressionResistancePriority(.required, for: .horizontal)

        let title = UILabel()
        title.text = machine.name
        title.font = .preferredFont(forTextStyle: .body).withSize(16)
        title.textColor = .label
        title.numberOfLines = 0

        let subtitle = UILabel()
        subtitle.text = "\(machine.remoteAddress):\(machine.remotePort)"
        subtitle.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        subtitle.textColor = .secondaryLabel
        subtitle.numberOfLines = 0

        let textStack = UIStackView(arrangedSubviews: [title, subtitle])
        textStack.axis = .vertical
        textStack.spacing = 2

        let row = UIStackView(arrangedSubviews: [icon, textStack])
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
        if indexPath.section == 1 {
            rawSelection = []
            onChange(rawSelection)
            tableView.reloadData()
            return
        }
        let id = store.machineGroup.machines[indexPath.row].id
        if canSelectMany {
            if let idx = rawSelection.firstIndex(of: id) {
                rawSelection.remove(at: idx)
            } else {
                rawSelection.append(id)
            }
        } else {
            rawSelection = [id]
        }
        onChange(rawSelection)
        tableView.reloadData()
    }

    @objc private func cancelTapped() { onCancel() }
    @objc private func doneTapped() { onDone(rawSelection) }
}
