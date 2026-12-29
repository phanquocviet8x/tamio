//
//  PortForwardView.swift
//  Tamio (macOS)
//
//  Pure AppKit implementation of the Port Forward page:
//  - `NSTableView` with orientation, bind port, tunnel server, target, status, and switch
//  - Native `NSSearchField`, `NSMenu` context menu, and `⌘⌫` delete shortcut
//  - Native AppKit sheet editor for New / Edit Port Forward
//  Only a thin `NSViewRepresentable` bridge remains for `MainView.swift`.
//

import AppKit
import Combine
import SwiftUI
import TamioDesign
import TamioModule

struct PortForwardView: View {
    var body: some View {
        PortForwardViewBridge()
            .ignoresSafeArea(edges: [.bottom, .horizontal])
    }
}

private struct PortForwardViewBridge: NSViewControllerRepresentable {
    func makeNSViewController(context _: Context) -> PortForwardViewController {
        PortForwardViewController()
    }

    func updateNSViewController(_: PortForwardViewController, context _: Context) {}
}

enum PortForwardActions {
    static func duplicate(_ id: RDPortForward.ID) {
        var copy = TamioStore.shared.portForwardGroup[id]
        copy.id = UUID()
        TamioStore.shared.portForwardGroup.insert(copy)
    }

    @MainActor
    static func delete(_ id: RDPortForward.ID) {
        let forward = TamioStore.shared.portForwardGroup[id]
        Dialogs.requiresConfirmation(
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

// MARK: - Pure AppKit View Controller

@MainActor
final class PortForwardViewController: NSViewController, NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate, NSMenuDelegate {
    private let store = TamioStore.shared
    private let backend = PortForwardBackend.shared
    private var cancellables = Set<AnyCancellable>()

    private var allForwards: [RDPortForward] = []
    private var filteredForwards: [RDPortForward] = []
    private var searchText = ""

    private let titleLabel = NSTextField(labelWithString: String(localized: "Port Forward"))
    private let searchField = NSSearchField()
    private let stopAllButton = RXNativeButton(title: String(localized: "Stop All"), style: .destructive)
    private let newButton = RXNativeButton(title: String(localized: "New Port Forward"), style: .primary, systemImage: "plus")

    private let cardView = RXNativeCardView()
    private let scrollView = NSScrollView()
    private let tableView = NSTableView()
    private let emptyContainer = NSView()
    private let emptyTitle = NSTextField(labelWithString: "")
    private let emptyAction = RXNativeButton(title: String(localized: "New Port Forward"), style: .primary, systemImage: "plus")

    override func loadView() {
        let root = NSView()
        root.wantsLayer = true
        view = root
        setupUI()
        bindData()
        reloadData()
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        updateColors()
    }

    private func setupUI() {
        titleLabel.font = RXNativeFont.pageTitle
        titleLabel.textColor = RXNativeColor.ink
        titleLabel.translatesAutoresizingMaskIntoConstraints = false

        searchField.placeholderString = String(localized: "Search forwards")
        searchField.delegate = self
        searchField.controlSize = .regular
        searchField.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            searchField.widthAnchor.constraint(equalToConstant: 210),
        ])

        stopAllButton.target = self
        stopAllButton.action = #selector(onStopAll)
        stopAllButton.translatesAutoresizingMaskIntoConstraints = false

        newButton.keyEquivalent = "n"
        newButton.keyEquivalentModifierMask = [.command]
        newButton.target = self
        newButton.action = #selector(onNewForward)
        newButton.translatesAutoresizingMaskIntoConstraints = false

        let header = NSStackView(views: [titleLabel, NSView(), searchField, stopAllButton, newButton])
        header.orientation = .horizontal
        header.alignment = .centerY
        header.spacing = 10
        header.translatesAutoresizingMaskIntoConstraints = false

        cardView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(header)
        view.addSubview(cardView)

        setupTable()
        setupEmptyState()

        NSLayoutConstraint.activate([
            header.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 20),
            header.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -20),
            header.topAnchor.constraint(equalTo: view.topAnchor, constant: 20),

            cardView.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 20),
            cardView.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -20),
            cardView.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 14),
            cardView.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -20),
        ])
    }

    private func setupTable() {
        let columns: [(id: String, title: String, width: CGFloat, min: CGFloat, max: CGFloat?, centerHeader: Bool)] = [
            ("orientation", String(localized: "Direction"), 116, 92, nil, false),
            ("bind", String(localized: "Bind"), 96, 72, nil, false),
            ("server", String(localized: "Through"), 160, 110, nil, false),
            ("target", String(localized: "Target"), 220, 130, nil, false),
            ("status", String(localized: "Status"), 100, 80, nil, false),
            ("active", String(localized: "Active"), 64, 56, 76, true),
        ]
        for col in columns {
            let tc = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(col.id))
            tc.title = col.title
            tc.width = col.width
            tc.minWidth = col.min
            if let maxW = col.max {
                tc.maxWidth = maxW
                tc.resizingMask = []
            }
            if col.centerHeader {
                tc.headerCell.alignment = .center
            }
            tableView.addTableColumn(tc)
        }

        tableView.usesAlternatingRowBackgroundColors = false
        tableView.rowHeight = 42
        tableView.style = .plain
        tableView.gridStyleMask = []
        tableView.dataSource = self
        tableView.delegate = self
        tableView.target = self
        tableView.doubleAction = #selector(onDoubleClickRow)
        tableView.columnAutoresizingStyle = .uniformColumnAutoresizingStyle

        let menu = NSMenu()
        menu.delegate = self
        tableView.menu = menu

        scrollView.documentView = tableView
        scrollView.hasVerticalScroller = true
        scrollView.drawsBackground = false
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        cardView.addSubview(scrollView)

        NSLayoutConstraint.activate([
            scrollView.leadingAnchor.constraint(equalTo: cardView.leadingAnchor, constant: 8),
            scrollView.trailingAnchor.constraint(equalTo: cardView.trailingAnchor, constant: -8),
            scrollView.topAnchor.constraint(equalTo: cardView.topAnchor, constant: 8),
            scrollView.bottomAnchor.constraint(equalTo: cardView.bottomAnchor, constant: -8),
        ])
    }

    private func setupEmptyState() {
        emptyTitle.font = RXNativeFont.bodyStrong
        emptyTitle.textColor = RXNativeColor.inkSecondary
        emptyTitle.alignment = .center

        emptyAction.target = self
        emptyAction.action = #selector(onNewForward)

        let stack = NSStackView(views: [emptyTitle, emptyAction])
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false

        emptyContainer.translatesAutoresizingMaskIntoConstraints = false
        emptyContainer.addSubview(stack)
        cardView.addSubview(emptyContainer)

        NSLayoutConstraint.activate([
            emptyContainer.leadingAnchor.constraint(equalTo: cardView.leadingAnchor),
            emptyContainer.trailingAnchor.constraint(equalTo: cardView.trailingAnchor),
            emptyContainer.topAnchor.constraint(equalTo: cardView.topAnchor),
            emptyContainer.bottomAnchor.constraint(equalTo: cardView.bottomAnchor),

            stack.centerXAnchor.constraint(equalTo: emptyContainer.centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: emptyContainer.centerYAnchor),
        ])
    }

    private func updateColors() {
        view.layer?.backgroundColor = NSColor.clear.cgColor
        cardView.updateColors()
    }

    private func bindData() {
        store.$portForwardGroup
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.reloadData() }
            .store(in: &cancellables)

        backend.$container
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.reloadData() }
            .store(in: &cancellables)
    }

    private func reloadData() {
        allForwards = store.portForwardGroup.forwards
        let key = searchText.trimmingCharacters(in: .whitespaces).lowercased()
        if key.isEmpty {
            filteredForwards = allForwards
        } else {
            filteredForwards = allForwards.filter {
                $0.targetHost.lowercased().contains(key)
                    || String($0.targetPort).contains(key)
                    || String($0.bindPort).contains(key)
                    || ($0.getMachineName() ?? "").lowercased().contains(key)
            }
        }

        stopAllButton.isEnabled = !backend.container.isEmpty

        let isEmptyAll = allForwards.isEmpty
        let isEmptyFiltered = filteredForwards.isEmpty
        scrollView.isHidden = isEmptyFiltered
        emptyContainer.isHidden = !isEmptyFiltered
        if isEmptyAll {
            emptyTitle.stringValue = String(localized: "No port forwards")
            emptyAction.isHidden = false
        } else if isEmptyFiltered {
            emptyTitle.stringValue = String(localized: "No matches")
            emptyAction.isHidden = true
        }

        tableView.reloadData()
    }

    // MARK: - NSTableViewDataSource / Delegate

    func numberOfRows(in _: NSTableView) -> Int {
        filteredForwards.count
    }

    func tableView(_: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        let isLast = row == filteredForwards.count - 1
        let rowView = PortForwardRowView()
        rowView.showsSeparator = !isLast
        return rowView
    }

    func tableView(_: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard row >= 0, row < filteredForwards.count, let colID = tableColumn?.identifier.rawValue else { return nil }
        let forward = filteredForwards[row]
        let running = backend.sessionExists(withPortForwardID: forward.id)

        if colID == "active" {
            let cellID = NSUserInterfaceItemIdentifier("pf.cell.active")
            let cell: NSTableCellView
            let toggle: NSSwitch
            if let reused = tableView.makeView(withIdentifier: cellID, owner: nil) as? NSTableCellView,
               let existingToggle = reused.subviews.first(where: { $0 is NSSwitch }) as? NSSwitch
            {
                cell = reused
                toggle = existingToggle
            } else {
                cell = NSTableCellView()
                cell.identifier = cellID
                toggle = NSSwitch()
                toggle.controlSize = .small
                toggle.target = self
                toggle.action = #selector(onToggleActive(_:))
                toggle.translatesAutoresizingMaskIntoConstraints = false
                cell.addSubview(toggle)
                NSLayoutConstraint.activate([
                    toggle.centerXAnchor.constraint(equalTo: cell.centerXAnchor),
                    toggle.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                ])
            }
            toggle.state = running ? .on : .off
            toggle.identifier = NSUserInterfaceItemIdentifier(forward.id.uuidString)
            return cell
        }

        let cellID = NSUserInterfaceItemIdentifier("pf.cell.\(colID)")
        let cell: NSTableCellView
        let label: NSTextField
        if let reused = tableView.makeView(withIdentifier: cellID, owner: nil) as? NSTableCellView,
           let tf = reused.textField
        {
            cell = reused
            label = tf
        } else {
            cell = NSTableCellView()
            cell.identifier = cellID
            label = NSTextField(labelWithString: "")
            label.lineBreakMode = .byTruncatingMiddle
            label.translatesAutoresizingMaskIntoConstraints = false
            cell.textField = label
            cell.addSubview(label)
            NSLayoutConstraint.activate([
                label.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 4),
                label.trailingAnchor.constraint(lessThanOrEqualTo: cell.trailingAnchor, constant: -4),
                label.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            ])
        }

        switch colID {
        case "orientation":
            label.font = RXNativeFont.body
            label.textColor = RXNativeColor.inkSecondary
            label.stringValue = switch forward.forwardOrientation {
            case .listenLocal: String(localized: "Local (-L)")
            case .listenRemote: String(localized: "Remote (-R)")
            case .dynamicSocks5: String(localized: "SOCKS5 (-D)")
            }
        case "bind":
            label.font = RXNativeFont.mono
            label.textColor = RXNativeColor.ink
            label.stringValue = ":\(forward.bindPort)"
        case "server":
            label.font = RXNativeFont.body
            label.textColor = RXNativeColor.ink
            label.stringValue = forward.getMachineName() ?? String(localized: "—")
        case "target":
            label.font = RXNativeFont.mono
            label.textColor = RXNativeColor.inkSecondary
            label.stringValue = forward.forwardOrientation == .dynamicSocks5
                ? String(localized: "Dynamic proxy")
                : "\(forward.targetHost):\(forward.targetPort)"
        case "status":
            label.font = RXNativeFont.caption
            label.textColor = running ? RXNativeColor.success : RXNativeColor.inkTertiary
            label.stringValue = running ? String(localized: "Running") : String(localized: "Stopped")
        default:
            label.stringValue = ""
        }
        cell.toolTip = label.stringValue
        return cell
    }

    // MARK: - Actions & Context Menu

    func controlTextDidChange(_ obj: Notification) {
        guard let field = obj.object as? NSSearchField, field === searchField else { return }
        searchText = field.stringValue
        reloadData()
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let row = tableView.clickedRow
        guard row >= 0, row < filteredForwards.count else { return }
        let forward = filteredForwards[row]
        let running = backend.sessionExists(withPortForwardID: forward.id)

        let editItem = NSMenuItem(title: String(localized: "Edit…"), action: #selector(onContextEdit(_:)), keyEquivalent: "")
        editItem.representedObject = forward.id
        editItem.isEnabled = !running
        editItem.target = self
        menu.addItem(editItem)

        let dupItem = NSMenuItem(title: String(localized: "Duplicate"), action: #selector(onContextDuplicate(_:)), keyEquivalent: "")
        dupItem.representedObject = forward.id
        dupItem.target = self
        menu.addItem(dupItem)

        let copyItem = NSMenuItem(title: String(localized: "Copy SSH Command"), action: #selector(onContextCopy(_:)), keyEquivalent: "")
        copyItem.representedObject = forward.getCommand()
        copyItem.isEnabled = (forward.getCommand() != nil)
        copyItem.target = self
        menu.addItem(copyItem)

        menu.addItem(.separator())

        let delItem = NSMenuItem(title: String(localized: "Delete…"), action: #selector(onContextDelete(_:)), keyEquivalent: "")
        delItem.representedObject = forward.id
        delItem.target = self
        menu.addItem(delItem)
    }

    @objc private func onNewForward() { presentEditor(for: nil) }

    @objc private func onStopAll() {
        for context in backend.container {
            backend.endSession(withPortForwardID: context.info.id)
        }
    }

    @objc private func onDoubleClickRow() {
        let row = tableView.clickedRow
        guard row >= 0, row < filteredForwards.count else { return }
        let forward = filteredForwards[row]
        guard !backend.sessionExists(withPortForwardID: forward.id) else { return }
        presentEditor(for: forward.id)
    }

    @objc private func onToggleActive(_ sender: NSSwitch) {
        guard let raw = sender.identifier?.rawValue, let id = UUID(uuidString: raw) else { return }
        if sender.state == .on {
            backend.createSession(withPortForwardID: id)
        } else {
            backend.endSession(withPortForwardID: id)
        }
    }

    @objc private func onContextEdit(_ sender: NSMenuItem) {
        if let id = sender.representedObject as? RDPortForward.ID { presentEditor(for: id) }
    }

    @objc private func onContextDuplicate(_ sender: NSMenuItem) {
        if let id = sender.representedObject as? RDPortForward.ID { PortForwardActions.duplicate(id) }
    }

    @objc private func onContextCopy(_ sender: NSMenuItem) {
        if let cmd = sender.representedObject as? String { Dialogs.sendPasteboard(str: cmd) }
    }

    @objc private func onContextDelete(_ sender: NSMenuItem) {
        if let id = sender.representedObject as? RDPortForward.ID { PortForwardActions.delete(id) }
    }

    override func keyDown(with event: NSEvent) {
        if event.modifierFlags.contains(.command), event.keyCode == 51 { // ⌘⌫
            let row = tableView.selectedRow
            if row >= 0, row < filteredForwards.count {
                PortForwardActions.delete(filteredForwards[row].id)
                return
            }
        }
        super.keyDown(with: event)
    }

    private func presentEditor(for forwardID: RDPortForward.ID?) {
        let editor = PortForwardEditorViewController(forwardID: forwardID)
        presentAsSheet(editor)
    }
}

// MARK: - Populated Row Hairline

@MainActor
private final class PortForwardRowView: NSTableRowView {
    var showsSeparator = true {
        didSet { needsDisplay = true }
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard showsSeparator else { return }
        // Draw dividers only under populated rows so NSTableView does not fill empty space with grid lines.
        let lineRect = NSRect(x: 8, y: bounds.height - 0.75, width: max(0, bounds.width - 16), height: 0.75)
        guard lineRect.intersects(dirtyRect) else { return }
        RXNativeColor.hairline.withAlphaComponent(0.6).setFill()
        lineRect.fill()
    }
}

// MARK: - Pure AppKit Editor Sheet

@MainActor
private final class PortForwardEditorViewController: NSViewController, NSTextFieldDelegate {
    private let store = TamioStore.shared
    private let forwardID: RDPortForward.ID?

    private var orientation: RDPortForward.ForwardOrientation = .listenLocal
    private var selectedMachineID: RDMachine.ID?

    private let titleLabel = NSTextField(labelWithString: "")
    private let leadLabel = NSTextField(labelWithString: "")
    private let orientationPicker = RXMailCategoryPickerView(compact: true, scrollEnabled: false)
    private let bindPortField = NSTextField()
    private let serverPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let targetHostField = NSTextField()
    private let targetPortField = NSTextField()
    private let targetRow = NSStackView()
    private let commandLabel = NSTextField(wrappingLabelWithString: "")
    private let saveBtn = RXNativeButton(title: String(localized: "Save"), style: .secondary)
    private let saveStartBtn = RXNativeButton(title: String(localized: "Save and Start"), style: .primary)

    init(forwardID: RDPortForward.ID?) {
        self.forwardID = forwardID
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func loadView() {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 520, height: 320))
        view = root
        setupForm()
        loadInitialValues()
        refreshDraftState()
    }

    private func setupForm() {
        titleLabel.font = RXNativeFont.sheetTitle
        titleLabel.textColor = RXNativeColor.ink
        leadLabel.font = RXNativeFont.body
        leadLabel.textColor = RXNativeColor.inkSecondary

        orientationPicker.onSelect = { [weak self] id in
            self?.onOrientationSelected(id)
        }

        bindPortField.font = RXNativeFont.mono
        bindPortField.placeholderString = "5433"
        bindPortField.delegate = self

        serverPopup.removeAllItems()
        serverPopup.addItem(withTitle: String(localized: "Choose a server"))
        for machine in store.machineGroup.machines {
            serverPopup.addItem(withTitle: machine.name)
            serverPopup.lastItem?.representedObject = machine.id
        }
        serverPopup.target = self
        serverPopup.action = #selector(onServerChanged)

        targetHostField.font = RXNativeFont.mono
        targetHostField.placeholderString = "127.0.0.1"
        targetHostField.delegate = self

        targetPortField.font = RXNativeFont.mono
        targetPortField.placeholderString = "5432"
        targetPortField.delegate = self

        let bindRow = NSStackView(views: [
            makeLabeled(String(localized: "Bind port"), view: bindPortField, width: 130),
            makeLabeled(String(localized: "Forward through"), view: serverPopup, width: nil),
        ])
        bindRow.orientation = .horizontal
        bindRow.spacing = 12
        bindRow.alignment = .top

        targetRow.addArrangedSubview(makeLabeled(String(localized: "Target host"), view: targetHostField, width: nil))
        targetRow.addArrangedSubview(makeLabeled(String(localized: "Target port"), view: targetPortField, width: 130))
        targetRow.orientation = .horizontal
        targetRow.spacing = 12
        targetRow.alignment = .top

        commandLabel.font = RXNativeFont.mono
        commandLabel.textColor = RXNativeColor.inkSecondary
        commandLabel.isSelectable = true

        let cancelBtn = RXNativeButton(title: String(localized: "Cancel"), style: .secondary, target: self, action: #selector(onCancel))
        cancelBtn.keyEquivalent = "\u{1b}"
        saveBtn.target = self
        saveBtn.action = #selector(onSave)
        saveStartBtn.target = self
        saveStartBtn.action = #selector(onSaveAndStart)
        saveStartBtn.keyEquivalent = "\r"

        let footer = NSStackView(views: [NSView(), cancelBtn, saveBtn, saveStartBtn])
        footer.orientation = .horizontal
        footer.spacing = 8

        let orientationRow = NSStackView(views: [orientationPicker, NSView()])
        orientationRow.orientation = .horizontal
        orientationRow.alignment = .centerY

        let stack = NSStackView(views: [
            titleLabel,
            leadLabel,
            makeLabeled(String(localized: "Orientation"), view: orientationRow, width: nil),
            bindRow,
            targetRow,
            commandLabel,
            footer,
        ])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)

        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -20),
            stack.topAnchor.constraint(equalTo: view.topAnchor, constant: 20),
            stack.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -18),
            bindRow.widthAnchor.constraint(equalTo: stack.widthAnchor),
            targetRow.widthAnchor.constraint(equalTo: stack.widthAnchor),
            footer.widthAnchor.constraint(equalTo: stack.widthAnchor),
        ])
    }

    private func makeLabeled(_ title: String, view control: NSView, width: CGFloat?) -> NSView {
        let lbl = NSTextField(labelWithString: title)
        lbl.font = RXNativeFont.caption
        lbl.textColor = RXNativeColor.inkSecondary
        let stack = NSStackView(views: [lbl, control])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 4
        if let width {
            stack.translatesAutoresizingMaskIntoConstraints = false
            stack.widthAnchor.constraint(equalToConstant: width).isActive = true
        }
        control.translatesAutoresizingMaskIntoConstraints = false
        control.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        return stack
    }

    private func loadInitialValues() {
        titleLabel.stringValue = forwardID == nil ? String(localized: "New Port Forward") : String(localized: "Edit Port Forward")
        if let forwardID {
            let read = store.portForwardGroup[forwardID]
            orientation = read.forwardOrientation
            selectedMachineID = read.usingMachine
            bindPortField.stringValue = read.bindPort > 0 ? String(read.bindPort) : ""
            targetHostField.stringValue = read.targetHost
            targetPortField.stringValue = read.targetPort > 0 ? String(read.targetPort) : ""
            if let idx = serverPopup.itemArray.firstIndex(where: { ($0.representedObject as? RDMachine.ID) == read.usingMachine }) {
                serverPopup.selectItem(at: idx)
            }
        } else {
            targetHostField.stringValue = "127.0.0.1"
        }
        updateOrientationPicker(animated: false)
    }

    private func updateOrientationPicker(animated: Bool) {
        let items: [RXMailPickerItem] = [
            RXMailPickerItem(id: "local", title: String(localized: "Local (-L)"), systemImage: "arrow.down.circle.fill", tint: .systemBlue, showsTitleWhenUnselected: true),
            RXMailPickerItem(id: "remote", title: String(localized: "Remote (-R)"), systemImage: "arrow.up.circle.fill", tint: .systemPurple, showsTitleWhenUnselected: true),
            RXMailPickerItem(id: "socks5", title: String(localized: "SOCKS5 (-D)"), systemImage: "network", tint: .systemTeal, showsTitleWhenUnselected: true),
        ]
        let selected: String = switch orientation {
        case .listenLocal: "local"
        case .listenRemote: "remote"
        case .dynamicSocks5: "socks5"
        }
        orientationPicker.configure(items: items, selectedID: selected, animated: animated)
    }

    private var draft: RDPortForward {
        var result = forwardID.map { store.portForwardGroup[$0] } ?? RDPortForward()
        result.forwardOrientation = orientation
        result.bindPort = Int(bindPortField.stringValue) ?? 0
        result.usingMachine = selectedMachineID
        result.targetHost = targetHostField.stringValue.trimmingCharacters(in: .whitespaces)
        result.targetPort = Int(targetPortField.stringValue) ?? 0
        return result
    }

    private func refreshDraftState() {
        leadLabel.stringValue = switch orientation {
        case .listenLocal: String(localized: "This Mac :port → server → target")
        case .listenRemote: String(localized: "Server :port → this Mac → target")
        case .dynamicSocks5: String(localized: "SOCKS5 proxy on localhost :port → server")
        }
        targetRow.isHidden = (orientation == .dynamicSocks5)
        bindPortField.placeholderString = (orientation == .dynamicSocks5) ? "1080" : "5433"

        let current = draft
        let valid = current.isValid()
        saveBtn.isEnabled = valid
        saveStartBtn.isEnabled = valid
        commandLabel.stringValue = (valid ? current.getCommand() : nil) ?? ""
    }

    func controlTextDidChange(_: Notification) { refreshDraftState() }

    private func onOrientationSelected(_ id: String) {
        orientation = switch id {
        case "remote": .listenRemote
        case "socks5": .dynamicSocks5
        default: .listenLocal
        }
        updateOrientationPicker(animated: true)
        refreshDraftState()
    }

    @objc private func onServerChanged() {
        selectedMachineID = serverPopup.selectedItem?.representedObject as? RDMachine.ID
        refreshDraftState()
    }

    @objc private func onCancel() {
        dismiss(nil)
    }

    @objc private func onSave() {
        store.portForwardGroup.insert(draft)
        dismiss(nil)
    }

    @objc private func onSaveAndStart() {
        let saved = draft
        store.portForwardGroup.insert(saved)
        PortForwardBackend.shared.createSession(withPortForwardID: saved.id)
        dismiss(nil)
    }
}
