//
//  EditSnippetView.swift
//  TamioMobile
//
//  Pure UIKit `UITableViewController` (.insetGrouped) for creating and editing
//  shell snippets. Hosts `SymbolPicker` and `TamioEditor`'s `CodeEditor` where
//  needed; keeps a thin SwiftUI wrapper for existing modal presenters.
//

import SwiftUI
import SymbolPicker
import TamioDesign
import TamioEditor
import TamioModule
import UIKit

@MainActor
final class EditSnippetTableController: UITableViewController {
    private let store = TamioStore.shared
    private let editID: UUID?
    private let onClose: () -> Void

    private var name = ""
    private var group = ""
    private var code = "#!/bin/bash\n\n"
    private var comment = ""
    private var avatar = ""
    private weak var saveButton: UIBarButtonItem?
    private var codeHost: UIHostingController<SnippetCodeBridgeView>?

    private var existingGroups: [String] {
        Set(store.snippetGroup.snippets.map(\.group)).filter { !$0.isEmpty }.sorted()
    }

    init(editID: UUID?, onClose: @escaping () -> Void) {
        self.editID = editID
        self.onClose = onClose
        super.init(style: .insetGrouped)
        if let editID {
            let read = store.snippetGroup[editID]
            name = read.name
            group = read.group
            code = read.code.isEmpty ? "#!/bin/bash\n\n" : read.code
            comment = read.comment
            avatar = read.getSFAvatar()
        }
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        tableView.applySoftTopEdgeEffect()
        title = editID == nil ? String(localized: "New Snippet") : String(localized: "Edit Snippet")
        tableView.backgroundColor = RXNativeColor.window
        tableView.keyboardDismissMode = .onDrag
        navigationItem.leftBarButtonItem = UIBarButtonItem(title: String(localized: "Cancel"), style: .plain, target: self, action: #selector(handleCancel))
        let save = UIBarButtonItem(title: String(localized: "Save"), style: .done, target: self, action: #selector(handleSave))
        save.isEnabled = !name.trimmingCharacters(in: .whitespaces).isEmpty
        saveButton = save
        navigationItem.rightBarButtonItem = save
    }

    override func numberOfSections(in _: UITableView) -> Int {
        editID == nil ? 2 : 3
    }

    override func tableView(_: UITableView, titleForHeaderInSection section: Int) -> String? {
        switch section {
        case 0: String(localized: "Details")
        case 1: String(localized: "Shell Command")
        default: nil
        }
    }

    override func tableView(_: UITableView, numberOfRowsInSection section: Int) -> Int {
        section == 0 ? 4 : 1
    }

    override func tableView(_: UITableView, heightForRowAt indexPath: IndexPath) -> CGFloat {
        indexPath.section == 1 ? 248 : UITableView.automaticDimension
    }

    override func tableView(_: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        if indexPath.section == 0 {
            switch indexPath.row {
            case 0:
                return makeFieldCell(placeholder: String(localized: "Name"), text: name, tag: 0)
            case 1:
                let cell = UITableViewCell(style: .value1, reuseIdentifier: nil)
                cell.backgroundColor = RXNativeColor.surface
                cell.textLabel?.text = String(localized: "Icon")
                let sym = avatar.isEmpty ? "chevron.left.forwardslash.chevron.right" : avatar
                let iv = UIImageView(image: UIImage(systemName: sym, withConfiguration: UIImage.SymbolConfiguration(pointSize: 16, weight: .medium)))
                iv.tintColor = RXNativeColor.accent
                iv.contentMode = .scaleAspectFit
                iv.sizeToFit()
                cell.accessoryView = iv
                return cell
            case 2:
                return makeGroupCell()
            default:
                return makeFieldCell(placeholder: String(localized: "Comment (optional)"), text: comment, tag: 2)
            }
        }

        if indexPath.section == 1 {
            let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
            cell.backgroundColor = RXNativeColor.surface
            cell.selectionStyle = .none
            let host = UIHostingController(rootView: SnippetCodeBridgeView(initial: code) { [weak self] next in
                self?.code = next
            })
            codeHost = host
            addChild(host)
            host.view.translatesAutoresizingMaskIntoConstraints = false
            cell.contentView.addSubview(host.view)
            NSLayoutConstraint.activate([
                host.view.topAnchor.constraint(equalTo: cell.contentView.topAnchor),
                host.view.bottomAnchor.constraint(equalTo: cell.contentView.bottomAnchor),
                host.view.leadingAnchor.constraint(equalTo: cell.contentView.leadingAnchor),
                host.view.trailingAnchor.constraint(equalTo: cell.contentView.trailingAnchor),
            ])
            host.didMove(toParent: self)
            return cell
        }

        let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
        cell.backgroundColor = RXNativeColor.surface
        var cfg = cell.defaultContentConfiguration()
        cfg.image = UIImage(systemName: "trash")
        cfg.imageProperties.preferredSymbolConfiguration = .init(pointSize: 16, weight: .medium)
        cfg.imageProperties.maximumSize = CGSize(width: 22, height: 22)
        cfg.imageProperties.tintColor = RXNativeColor.danger
        cfg.text = String(localized: "Delete Snippet")
        cfg.textProperties.color = RXNativeColor.danger
        cell.contentConfiguration = cfg
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        if indexPath.section == 0, indexPath.row == 1 {
            let picker = UIHostingController(rootView: SnippetSymbolPickerSheet(initial: avatar) { [weak self] chosen in
                self?.avatar = chosen
                self?.tableView.reloadRows(at: [indexPath], with: .none)
            })
            present(picker, animated: true)
        } else if indexPath.section == 2, let editID {
            UIBridge.requiresConfirmation(
                message: String(localized: "Delete this snippet?"),
                confirmTitle: String(localized: "Delete"),
                destructive: true
            ) { [weak self] confirmed in
                guard confirmed else { return }
                self?.store.snippetGroup.delete(editID)
                self?.onClose()
            }
        }
    }

    private func makeFieldCell(placeholder: String, text: String, tag: Int) -> UITableViewCell {
        let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
        cell.backgroundColor = RXNativeColor.surface
        cell.selectionStyle = .none
        let tf = UITextField()
        tf.placeholder = placeholder
        tf.text = text
        tf.tag = tag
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
        tf.placeholder = String(localized: "Group (optional)")
        tf.text = group
        tf.tag = 1
        tf.font = RXNativeFont.body
        tf.textColor = RXNativeColor.ink
        tf.addTarget(self, action: #selector(fieldChanged(_:)), for: .editingChanged)
        let row = UIStackView(arrangedSubviews: [tf])
        row.axis = .horizontal
        row.spacing = 8
        row.translatesAutoresizingMaskIntoConstraints = false

        if !existingGroups.isEmpty {
            let btn = UIButton(type: .system)
            btn.setImage(UIImage(systemName: "chevron.down.circle"), for: .normal)
            btn.tintColor = RXNativeColor.inkSecondary
            btn.showsMenuAsPrimaryAction = true
            btn.menu = UIMenu(children: existingGroups.map { g in
                UIAction(title: g) { [weak self, weak tf] _ in
                    self?.group = g
                    tf?.text = g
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

    @objc private func fieldChanged(_ sender: UITextField) {
        switch sender.tag {
        case 0:
            name = sender.text ?? ""
            saveButton?.isEnabled = !name.trimmingCharacters(in: .whitespaces).isEmpty
        case 1:
            group = sender.text ?? ""
        case 2:
            comment = sender.text ?? ""
        default: break
        }
    }

    @objc private func handleCancel() { onClose() }

    @objc private func handleSave() {
        let trimmedName = name.trimmingCharacters(in: .whitespaces)
        guard !trimmedName.isEmpty else {
            UIBridge.presentError(with: String(localized: "Snippet name cannot be empty."))
            return
        }
        var newSnippet = RDSnippet(
            id: editID ?? UUID(),
            name: trimmedName,
            group: group.trimmingCharacters(in: .whitespaces),
            code: code,
            comment: comment,
            attachment: [:]
        )
        if avatar.isEmpty { newSnippet.clearSFAvatar() } else { newSnippet.setSFAvatar(sfSymbol: avatar) }
        store.snippetGroup.insert(newSnippet)
        onClose()
    }
}

private struct SnippetCodeBridgeView: View {
    @State var text: String
    let onChange: (String) -> Void

    init(initial: String, onChange: @escaping (String) -> Void) {
        _text = State(initialValue: initial)
        self.onChange = onChange
    }

    var body: some View {
        CodeEditor(text: $text, language: .bash, wrapsLines: true, fontSize: 13)
            .onChange(of: text) { _, next in onChange(next) }
    }
}

private struct SnippetSymbolPickerSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State var symbol: String
    let onPick: (String) -> Void

    init(initial: String, onPick: @escaping (String) -> Void) {
        _symbol = State(initialValue: initial)
        self.onPick = onPick
    }

    var body: some View {
        SymbolPicker(symbol: $symbol)
            .onChange(of: symbol) { _, next in
                onPick(next)
                dismiss()
            }
    }
}
