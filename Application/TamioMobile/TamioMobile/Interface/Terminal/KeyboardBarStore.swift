//
//  KeyboardBarStore.swift
//  TamioMobile
//
//  Customizable iOS software keyboard accessory bar for Ghostty terminals,
//  persisted in UserDefaults and applied live to every open terminal.
//

import Combine
import GhosttyTerminal
import SwiftUI
import TamioDesign
import UIKit

@MainActor
final class KeyboardBarStore: ObservableObject {
    static let shared = KeyboardBarStore()
    static let didChange = Notification.Name("sb.moe.tamio.keyboardBarDidChange")

    private static let storageKey = "sb.moe.tamio.keyboardBar.codes"

    enum Preset: String, CaseIterable, Identifiable {
        case standard = "Standard"
        case developer = "Developer"
        case vim = "Vim / Tmux"
        case compact = "Compact"

        var id: String { rawValue }

        var localizedTitle: String {
            switch self {
            case .standard: String(localized: "Standard")
            case .developer: String(localized: "Developer")
            case .vim: String(localized: "Vim / Tmux")
            case .compact: String(localized: "Compact")
            }
        }

        var codes: [String] {
            switch self {
            case .standard:
                ["esc", "tab", "ctrl", "alt", "command", "divider", "left", "up", "down", "right", "divider", "|", "/", "~", "-", "_", "`", "'", "\"", "paste"]
            case .developer:
                ["esc", "tab", "ctrl", "alt", "divider", "left", "up", "down", "right", "divider", "|", "/", "~", "-", "_", "$", "{", "}", "[", "]", ":", ";", "paste"]
            case .vim:
                ["esc", "ctrl", "tab", "divider", ":", "/", "?", "$", "^", "%", "|", "~", "-", "divider", "left", "down", "up", "right", "paste"]
            case .compact:
                ["esc", "tab", "ctrl", "alt", "left", "up", "down", "right", "|", "/", "-", "paste"]
            }
        }
    }

    @Published private(set) var codes: [String] {
        didSet {
            UserDefaults.standard.set(codes, forKey: Self.storageKey)
            NotificationCenter.default.post(name: Self.didChange, object: nil)
        }
    }

    private init() {
        if let saved = UserDefaults.standard.stringArray(forKey: Self.storageKey), !saved.isEmpty {
            codes = saved
        } else {
            codes = Preset.standard.codes
        }
    }

    var items: [TerminalInputAccessoryItem] {
        codes.compactMap(Self.item(for:))
    }

    func applyPreset(_ preset: Preset) {
        codes = preset.codes
    }

    func addSymbol(_ symbol: String) {
        let trimmed = symbol.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !codes.contains(trimmed) else { return }
        codes.append(trimmed)
    }

    func move(from source: IndexSet, to destination: Int) {
        codes.move(fromOffsets: source, toOffset: destination)
    }

    func remove(at offsets: IndexSet) {
        codes.remove(atOffsets: offsets)
        if codes.isEmpty { codes = Preset.compact.codes }
    }

    static func item(for code: String) -> TerminalInputAccessoryItem? {
        switch code {
        case "esc": .esc
        case "tab": .tab
        case "ctrl": .ctrl
        case "alt": .alt
        case "command": .command
        case "left": .arrowLeft
        case "up": .arrowUp
        case "down": .arrowDown
        case "right": .arrowRight
        case "paste": .paste
        case "divider": .divider
        default: code.isEmpty ? nil : .symbol(code)
        }
    }

    static func label(for code: String) -> String {
        switch code {
        case "esc": String(localized: "Esc")
        case "tab": String(localized: "Tab")
        case "ctrl": String(localized: "Ctrl")
        case "alt": String(localized: "Option")
        case "command": String(localized: "Cmd")
        case "left": String(localized: "Left Arrow")
        case "up": String(localized: "Up Arrow")
        case "down": String(localized: "Down Arrow")
        case "right": String(localized: "Right Arrow")
        case "paste": String(localized: "Paste")
        case "divider": String(localized: "Divider")
        default: code
        }
    }
}

struct KeyboardBarEditorSheet: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        KeyboardBarEditorBridge()
            .ignoresSafeArea()
            .navigationTitle("Keyboard Bar")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                        .bold()
                }
            }
    }
}

private struct KeyboardBarEditorBridge: UIViewControllerRepresentable {
    func makeUIViewController(context _: Context) -> KeyboardBarEditorTableController {
        KeyboardBarEditorTableController()
    }

    func updateUIViewController(_: KeyboardBarEditorTableController, context _: Context) {}
}

@MainActor
final class KeyboardBarEditorTableController: UITableViewController, UITextFieldDelegate {
    private let store = KeyboardBarStore.shared
    private let presets = KeyboardBarStore.Preset.allCases
    private let symbolField = UITextField()
    private let addButton = UIButton(type: .system)
    private var cancellable: AnyCancellable?

    init() {
        super.init(style: .insetGrouped)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = String(localized: "Keyboard Bar")
        tableView.applySoftTopEdgeEffect()
        tableView.isEditing = true
        tableView.allowsSelectionDuringEditing = true
        tableView.keyboardDismissMode = .onDrag

        symbolField.placeholder = String(localized: "Symbol (e.g. $, &, ->)")
        symbolField.font = .monospacedSystemFont(ofSize: 15, weight: .regular)
        symbolField.autocapitalizationType = .none
        symbolField.autocorrectionType = .no
        symbolField.returnKeyType = .done
        symbolField.delegate = self
        symbolField.addTarget(self, action: #selector(symbolChanged), for: .editingChanged)

        var cfg = UIButton.Configuration.rxProminentGlass()
        cfg.title = String(localized: "Add")
        cfg.buttonSize = .small
        cfg.cornerStyle = .capsule
        addButton.configuration = cfg
        addButton.isEnabled = false
        addButton.setContentHuggingPriority(.required, for: .horizontal)
        addButton.addAction(UIAction { [weak self] _ in self?.addSymbolTapped() }, for: .touchUpInside)

        cancellable = store.objectWillChange
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                DispatchQueue.main.async {
                    self?.tableView.reloadSections(IndexSet([0, 2]), with: .none)
                }
            }
    }

    @objc private func symbolChanged() {
        let trimmed = (symbolField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        addButton.isEnabled = !trimmed.isEmpty
    }

    @objc private func addSymbolTapped() {
        let text = symbolField.text ?? ""
        store.addSymbol(text)
        symbolField.text = ""
        addButton.isEnabled = false
    }

    func textFieldShouldReturn(_: UITextField) -> Bool {
        if addButton.isEnabled { addSymbolTapped() }
        return true
    }

    override func numberOfSections(in _: UITableView) -> Int { 3 }

    override func tableView(_: UITableView, titleForHeaderInSection section: Int) -> String? {
        switch section {
        case 0: String(localized: "Presets")
        case 1: String(localized: "Add Symbol Key")
        default: String(localized: "Active Keys (Drag to Reorder)")
        }
    }

    override func tableView(_: UITableView, numberOfRowsInSection section: Int) -> Int {
        switch section {
        case 0: presets.count
        case 1: 1
        default: store.codes.count
        }
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        if indexPath.section == 0 {
            let cell = tableView.dequeueReusableCell(withIdentifier: "preset") ?? UITableViewCell(style: .default, reuseIdentifier: "preset")
            let preset = presets[indexPath.row]
            var content = cell.defaultContentConfiguration()
            content.text = preset.localizedTitle
            cell.contentConfiguration = content
            let matches = (store.codes == preset.codes)
            cell.accessoryType = matches ? .checkmark : .none
            cell.editingAccessoryType = matches ? .checkmark : .none
            return cell
        }
        if indexPath.section == 1 {
            let cell = tableView.dequeueReusableCell(withIdentifier: "add") ?? {
                let c = UITableViewCell(style: .default, reuseIdentifier: "add")
                c.selectionStyle = .none
                let row = UIStackView(arrangedSubviews: [symbolField, addButton])
                row.axis = .horizontal
                row.alignment = .center
                row.spacing = 10
                row.translatesAutoresizingMaskIntoConstraints = false
                c.contentView.addSubview(row)
                NSLayoutConstraint.activate([
                    row.leadingAnchor.constraint(equalTo: c.contentView.layoutMarginsGuide.leadingAnchor),
                    row.trailingAnchor.constraint(equalTo: c.contentView.layoutMarginsGuide.trailingAnchor),
                    row.topAnchor.constraint(equalTo: c.contentView.topAnchor, constant: 8),
                    row.bottomAnchor.constraint(equalTo: c.contentView.bottomAnchor, constant: -8),
                ])
                return c
            }()
            return cell
        }
        let cell = tableView.dequeueReusableCell(withIdentifier: "key") ?? UITableViewCell(style: .default, reuseIdentifier: "key")
        let code = store.codes[indexPath.row]
        var content = cell.defaultContentConfiguration()
        content.text = KeyboardBarStore.label(for: code)
        content.textProperties.font = code.count <= 2 ? .monospacedSystemFont(ofSize: 16, weight: .regular) : .preferredFont(forTextStyle: .body)
        cell.contentConfiguration = content
        cell.selectionStyle = .none
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        guard indexPath.section == 0 else { return }
        store.applyPreset(presets[indexPath.row])
    }

    override func tableView(_: UITableView, canEditRowAt indexPath: IndexPath) -> Bool {
        indexPath.section == 2
    }

    override func tableView(_: UITableView, canMoveRowAt indexPath: IndexPath) -> Bool {
        indexPath.section == 2
    }

    override func tableView(_: UITableView, targetIndexPathForMoveFromRowAt sourceIndexPath: IndexPath, toProposedIndexPath proposedDestinationIndexPath: IndexPath) -> IndexPath {
        proposedDestinationIndexPath.section == 2 ? proposedDestinationIndexPath : sourceIndexPath
    }

    override func tableView(_: UITableView, moveRowAt sourceIndexPath: IndexPath, to destinationIndexPath: IndexPath) {
        store.move(from: IndexSet(integer: sourceIndexPath.row), to: destinationIndexPath.row > sourceIndexPath.row ? destinationIndexPath.row + 1 : destinationIndexPath.row)
    }

    override func tableView(_: UITableView, commit editingStyle: UITableViewCell.EditingStyle, forRowAt indexPath: IndexPath) {
        guard indexPath.section == 2, editingStyle == .delete else { return }
        store.remove(at: IndexSet(integer: indexPath.row))
    }
}
