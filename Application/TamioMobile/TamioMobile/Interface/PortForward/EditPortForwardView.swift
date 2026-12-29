//
//  EditPortForwardView.swift
//  TamioMobile
//
//  Pure UIKit `UITableViewController` (.insetGrouped) for creating and editing
//  SSH port forwards. Keeps a thin SwiftUI wrapper for existing presenters.
//

import TamioDesign
import TamioModule
import UIKit

@MainActor
final class EditPortForwardTableController: UITableViewController {
    private let store = TamioStore.shared
    private let editID: UUID?
    private let onClose: () -> Void

    private var orientation: RDPortForward.ForwardOrientation = .listenLocal
    private var bindPort = "3000"
    private var targetHost = "127.0.0.1"
    private var targetPort = "3000"
    private var usingMachine: RDMachine.ID?

    private weak var saveButton: UIBarButtonItem?
    private let orientationPicker = RXMailCategoryPickerView(compact: true, scrollEnabled: true, horizontalPadding: 12)
    private lazy var orientationPickerCell: UITableViewCell = makeOrientationPickerCell()

    private var parsedBindPort: Int? {
        guard let v = Int(bindPort), (1 ... 65535).contains(v) else { return nil }
        return v
    }

    private var parsedTargetPort: Int? {
        guard let v = Int(targetPort), (1 ... 65535).contains(v) else { return nil }
        return v
    }

    private var portsValid: Bool {
        guard parsedBindPort != nil else { return false }
        if orientation == .dynamicSocks5 { return true }
        return parsedTargetPort != nil && !targetHost.trimmingCharacters(in: .whitespaces).isEmpty
    }

    private var previewObject: RDPortForward {
        RDPortForward(
            forwardOrientation: orientation,
            bindPort: parsedBindPort ?? 0,
            targetHost: orientation == .dynamicSocks5 ? "" : targetHost.trimmingCharacters(in: .whitespaces),
            targetPort: orientation == .dynamicSocks5 ? 0 : (parsedTargetPort ?? 0),
            usingMachine: usingMachine
        )
    }

    init(editID: UUID?, onClose: @escaping () -> Void) {
        self.editID = editID
        self.onClose = onClose
        super.init(style: .insetGrouped)
        if let editID {
            let read = store.portForwardGroup[editID]
            orientation = read.forwardOrientation
            bindPort = String(read.bindPort)
            targetHost = read.targetHost
            targetPort = String(read.targetPort)
            usingMachine = read.usingMachine
        }
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        tableView.applySoftTopEdgeEffect()
        title = editID == nil ? String(localized: "New Port Forward") : String(localized: "Edit Port Forward")
        tableView.backgroundColor = RXNativeColor.window
        tableView.keyboardDismissMode = .onDrag
        navigationItem.leftBarButtonItem = UIBarButtonItem(title: String(localized: "Cancel"), style: .plain, target: self, action: #selector(handleCancel))
        let save = UIBarButtonItem(title: String(localized: "Save"), style: .done, target: self, action: #selector(handleSave))
        save.isEnabled = portsValid
        saveButton = save
        navigationItem.rightBarButtonItem = save
    }

    private func syncFooterAndSave() {
        saveButton?.isEnabled = portsValid
        if let footer = tableView.footerView(forSection: numberOfSections(in: tableView) - 1) {
            footer.textLabel?.text = portsValid
                ? previewObject.shortDescription()
                : String(localized: "Ports must be numbers between 1 and 65535.")
            footer.textLabel?.textColor = portsValid ? RXNativeColor.inkSecondary : RXNativeColor.danger
        }
    }

    override func numberOfSections(in _: UITableView) -> Int {
        orientation == .dynamicSocks5 ? 3 : 4
    }

    override func tableView(_: UITableView, titleForHeaderInSection section: Int) -> String? {
        if orientation == .dynamicSocks5 {
            switch section {
            case 0: return String(localized: "Direction")
            case 1: return String(localized: "Bind Port")
            default: return String(localized: "Through Server")
            }
        }
        switch section {
        case 0: return String(localized: "Direction")
        case 1: return String(localized: "Bind Port")
        case 2: return String(localized: "Destination")
        default: return String(localized: "Through Server")
        }
    }

    override func tableView(_: UITableView, titleForFooterInSection section: Int) -> String? {
        guard section == numberOfSections(in: tableView) - 1 else { return nil }
        return portsValid ? previewObject.shortDescription() : String(localized: "Ports must be numbers between 1 and 65535.")
    }

    override func tableView(_: UITableView, numberOfRowsInSection section: Int) -> Int {
        if orientation != .dynamicSocks5, section == 2 { return 2 }
        return 1
    }

    override func tableView(_: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        if indexPath.section == 0 {
            updateOrientationPicker(animated: false)
            return orientationPickerCell
        }

        if indexPath.section == 1 {
            return makeFieldCell(label: String(localized: "Port"), placeholder: orientation == .dynamicSocks5 ? "1080" : "3000", value: bindPort, numeric: true, tag: 0)
        }

        if orientation != .dynamicSocks5, indexPath.section == 2 {
            if indexPath.row == 0 {
                return makeFieldCell(label: String(localized: "Host"), placeholder: "127.0.0.1", value: targetHost, numeric: false, tag: 1)
            }
            return makeFieldCell(label: String(localized: "Port"), placeholder: "3000", value: targetPort, numeric: true, tag: 2)
        }

        let cell = UITableViewCell(style: .value1, reuseIdentifier: nil)
        cell.backgroundColor = RXNativeColor.surface
        cell.textLabel?.text = String(localized: "Server")
        let machineName = usingMachine.map { store.machineGroup[$0].name } ?? String(localized: "None")
        cell.detailTextLabel?.text = machineName
        cell.accessoryType = .disclosureIndicator
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        guard indexPath.section == numberOfSections(in: tableView) - 1 else { return }
        let sheet = UIAlertController(title: String(localized: "Through Server"), message: nil, preferredStyle: .actionSheet)
        sheet.addAction(UIAlertAction(title: String(localized: "None"), style: .default) { [weak self] _ in
            self?.usingMachine = nil
            self?.tableView.reloadRows(at: [indexPath], with: .none)
        })
        for machine in store.machineGroup.machines {
            sheet.addAction(UIAlertAction(title: machine.name, style: .default) { [weak self] _ in
                self?.usingMachine = machine.id
                self?.tableView.reloadRows(at: [indexPath], with: .none)
            })
        }
        sheet.addAction(UIAlertAction(title: String(localized: "Cancel"), style: .cancel))
        if let pop = sheet.popoverPresentationController, let cell = tableView.cellForRow(at: indexPath) {
            pop.sourceView = cell
            pop.sourceRect = cell.bounds
        }
        present(sheet, animated: true)
    }

    private func makeFieldCell(label: String, placeholder: String, value: String, numeric: Bool, tag: Int) -> UITableViewCell {
        let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
        cell.backgroundColor = RXNativeColor.surface
        cell.selectionStyle = .none

        let lbl = UILabel()
        lbl.text = label
        lbl.font = RXNativeFont.body
        lbl.textColor = RXNativeColor.ink
        lbl.setContentHuggingPriority(.required, for: .horizontal)

        let tf = UITextField()
        tf.placeholder = placeholder
        tf.text = value
        tf.tag = tag
        tf.textAlignment = .right
        tf.font = UIFont.monospacedSystemFont(ofSize: 15, weight: .regular)
        tf.textColor = RXNativeColor.ink
        tf.autocapitalizationType = .none
        tf.autocorrectionType = .no
        tf.keyboardType = numeric ? .numberPad : .URL
        tf.addTarget(self, action: #selector(fieldChanged(_:)), for: .editingChanged)

        let row = UIStackView(arrangedSubviews: [lbl, tf])
        row.axis = .horizontal
        row.spacing = 12
        row.translatesAutoresizingMaskIntoConstraints = false
        cell.contentView.addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: cell.contentView.leadingAnchor, constant: 16),
            row.trailingAnchor.constraint(equalTo: cell.contentView.trailingAnchor, constant: -16),
            row.topAnchor.constraint(equalTo: cell.contentView.topAnchor, constant: 11),
            row.bottomAnchor.constraint(equalTo: cell.contentView.bottomAnchor, constant: -11),
        ])
        return cell
    }

    private func makeOrientationPickerCell() -> UITableViewCell {
        let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
        cell.backgroundColor = RXNativeColor.surface
        cell.selectionStyle = .none
        orientationPicker.onSelect = { [weak self] id in
            self?.orientationSelected(id)
        }
        orientationPicker.translatesAutoresizingMaskIntoConstraints = false
        cell.contentView.addSubview(orientationPicker)
        NSLayoutConstraint.activate([
            orientationPicker.leadingAnchor.constraint(equalTo: cell.contentView.leadingAnchor),
            orientationPicker.trailingAnchor.constraint(equalTo: cell.contentView.trailingAnchor),
            orientationPicker.topAnchor.constraint(equalTo: cell.contentView.topAnchor, constant: 8),
            orientationPicker.bottomAnchor.constraint(equalTo: cell.contentView.bottomAnchor, constant: -8),
            orientationPicker.heightAnchor.constraint(equalToConstant: 40),
        ])
        updateOrientationPicker(animated: false)
        return cell
    }

    private func updateOrientationPicker(animated: Bool) {
        let items: [RXMailPickerItem] = [
            RXMailPickerItem(
                id: "local",
                title: String(localized: "Local (-L)"),
                systemImage: "arrow.down.circle.fill",
                tint: .systemBlue,
                showsTitleWhenUnselected: true
            ),
            RXMailPickerItem(
                id: "remote",
                title: String(localized: "Remote (-R)"),
                systemImage: "arrow.up.circle.fill",
                tint: .systemPurple,
                showsTitleWhenUnselected: true
            ),
            RXMailPickerItem(
                id: "socks5",
                title: String(localized: "SOCKS5 (-D)"),
                systemImage: "network",
                tint: .systemTeal,
                showsTitleWhenUnselected: true
            ),
        ]
        let selected: String = switch orientation {
        case .listenLocal: "local"
        case .listenRemote: "remote"
        case .dynamicSocks5: "socks5"
        }
        orientationPicker.configure(items: items, selectedID: selected, animated: animated)
    }

    private func orientationSelected(_ id: String) {
        let next: RDPortForward.ForwardOrientation = switch id {
        case "remote": .listenRemote
        case "socks5": .dynamicSocks5
        default: .listenLocal
        }
        guard next != orientation else { return }
        let wasSocks = orientation == .dynamicSocks5
        orientation = next
        let isSocks = orientation == .dynamicSocks5
        updateOrientationPicker(animated: true)
        if wasSocks != isSocks {
            tableView.performBatchUpdates {
                if isSocks {
                    tableView.deleteSections(IndexSet(integer: 2), with: .fade)
                } else {
                    tableView.insertSections(IndexSet(integer: 2), with: .fade)
                }
                tableView.reloadRows(at: [IndexPath(row: 0, section: 1)], with: .none)
            }
        }
        syncFooterAndSave()
    }

    @objc private func fieldChanged(_ sender: UITextField) {
        switch sender.tag {
        case 0: bindPort = sender.text ?? ""
        case 1: targetHost = sender.text ?? ""
        case 2: targetPort = sender.text ?? ""
        default: break
        }
        syncFooterAndSave()
    }

    @objc private func handleCancel() { onClose() }

    @objc private func handleSave() {
        guard portsValid else {
            UIBridge.presentError(with: String(localized: "Invalid port or destination address."))
            return
        }
        var object = previewObject
        if let editID { object.id = editID }
        store.portForwardGroup.insert(object)
        onClose()
    }
}
