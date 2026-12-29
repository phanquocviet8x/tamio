//
//  AgentSettings.swift
//  Tamio (macOS)
//
//  Pure AppKit Settings › MCP sections (`AgentServerSettings`,
//  `AgentSetupSettings`, `AgentActivitySettings`) with thin
//  `NSViewControllerRepresentable` bridges for `SettingsView`.
//  `AgentActivityViewController` is also embedded directly in `MCPView`.
//

import AppKit
import Combine
import MachineStatusView
import SwiftUI
import TamioDesign
import TamioModule

// MARK: - SwiftUI Bridges

struct AgentServerSettings: View {
    var body: some View {
        AgentSettingsBridge(make: { AgentServerViewController() })
    }
}

struct AgentSetupSettings: View {
    var body: some View {
        AgentSettingsBridge(make: { AgentSetupViewController() })
    }
}

struct AgentActivitySettings: View {
    var body: some View {
        AgentSettingsBridge(make: { AgentActivityViewController(embeddedInFixedCard: true) })
    }
}

private struct AgentSettingsBridge<VC: NSViewController & SettingsMeasurableController>: NSViewControllerRepresentable {
    let make: () -> VC

    func makeNSViewController(context _: Context) -> VC {
        make()
    }

    func updateNSViewController(_ vc: VC, context _: Context) {
        vc.refreshFromModel()
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsViewController vc: VC, context _: Context) -> CGSize? {
        let raw = proposal.width ?? 620
        guard raw.isFinite, raw > 0 else { return nil }
        let width = max(280, raw)
        return CGSize(width: width, height: vc.measuredHeight(forWidth: width))
    }
}

@MainActor
protocol SettingsMeasurableController: AnyObject {
    func refreshFromModel()
    func measuredHeight(forWidth width: CGFloat) -> CGFloat
}

// MARK: - Shared AppKit Settings Row Primitives

@MainActor
final class RXNativeSettingsStack: NSStackView {
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        orientation = .vertical
        alignment = .leading
        spacing = 0
        translatesAutoresizingMaskIntoConstraints = false
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    func clearRows() {
        for view in arrangedSubviews {
            removeArrangedSubview(view)
            view.removeFromSuperview()
        }
    }

    func appendDividedRow(_ row: NSView) {
        if !arrangedSubviews.isEmpty {
            let line = RXNativeHairlineView()
            line.translatesAutoresizingMaskIntoConstraints = false
            addArrangedSubview(line)
            NSLayoutConstraint.activate([
                line.heightAnchor.constraint(equalToConstant: 1),
                line.widthAnchor.constraint(equalTo: widthAnchor),
            ])
        }
        row.translatesAutoresizingMaskIntoConstraints = false
        addArrangedSubview(row)
        row.widthAnchor.constraint(equalTo: widthAnchor).isActive = true
    }

    static func makeRow(
        title: String,
        description: String? = nil,
        control: NSView? = nil,
        alignTop: Bool = false
    ) -> NSView {
        let row = NSView()
        row.translatesAutoresizingMaskIntoConstraints = false

        let textStack = NSStackView()
        textStack.orientation = .vertical
        textStack.alignment = .leading
        textStack.spacing = 2
        textStack.translatesAutoresizingMaskIntoConstraints = false

        let titleLabel = NSTextField(wrappingLabelWithString: title)
        titleLabel.font = RXNativeFont.body
        titleLabel.textColor = RXNativeColor.ink
        titleLabel.maximumNumberOfLines = 0
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        textStack.addArrangedSubview(titleLabel)

        if let description, !description.isEmpty {
            let descLabel = NSTextField(wrappingLabelWithString: description)
            descLabel.font = RXNativeFont.help
            descLabel.textColor = RXNativeColor.inkSecondary
            descLabel.maximumNumberOfLines = 0
            descLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            textStack.addArrangedSubview(descLabel)
        }

        row.addSubview(textStack)

        var constraints: [NSLayoutConstraint] = [
            row.heightAnchor.constraint(greaterThanOrEqualToConstant: RX.formRowMinHeight),
            textStack.leadingAnchor.constraint(equalTo: row.leadingAnchor),
            textStack.topAnchor.constraint(greaterThanOrEqualTo: row.topAnchor, constant: 10),
            textStack.bottomAnchor.constraint(lessThanOrEqualTo: row.bottomAnchor, constant: -10),
        ]
        if alignTop {
            constraints.append(textStack.topAnchor.constraint(equalTo: row.topAnchor, constant: 10))
        } else {
            constraints.append(textStack.centerYAnchor.constraint(equalTo: row.centerYAnchor))
        }

        if let control {
            control.translatesAutoresizingMaskIntoConstraints = false
            control.setContentHuggingPriority(.required, for: .horizontal)
            control.setContentCompressionResistancePriority(.required, for: .horizontal)
            row.addSubview(control)
            constraints.append(contentsOf: [
                textStack.trailingAnchor.constraint(lessThanOrEqualTo: control.leadingAnchor, constant: -RX.Space.s4),
                control.trailingAnchor.constraint(equalTo: row.trailingAnchor),
                control.topAnchor.constraint(greaterThanOrEqualTo: row.topAnchor, constant: 10),
                control.bottomAnchor.constraint(lessThanOrEqualTo: row.bottomAnchor, constant: -10),
            ])
            if alignTop {
                constraints.append(control.topAnchor.constraint(equalTo: row.topAnchor, constant: 10))
            } else {
                constraints.append(control.centerYAnchor.constraint(equalTo: row.centerYAnchor))
            }
        } else {
            constraints.append(textStack.trailingAnchor.constraint(equalTo: row.trailingAnchor))
        }

        NSLayoutConstraint.activate(constraints)
        return row
    }

    static func makeSwitch(isOn: Bool, target: AnyObject, action: Selector, tag: Int = 0) -> NSSwitch {
        let toggle = NSSwitch()
        toggle.state = isOn ? .on : .off
        toggle.target = target
        toggle.action = action
        toggle.tag = tag
        return toggle
    }

    static func makeButton(
        _ title: String,
        primary: Bool = false,
        destructive: Bool = false,
        small: Bool = false,
        target: AnyObject,
        action: Selector,
        tag: Int = 0
    ) -> NSButton {
        let style: RXNativeButtonStyle = destructive ? .destructive : (primary ? .primary : .secondary)
        let button = RXNativeButton(
            title: title,
            style: style,
            size: small ? .small : .regular,
            target: target,
            action: action
        )
        button.tag = tag
        return button
    }
}

extension NSView {
    func rxMeasureFittingHeight(forWidth width: CGFloat) -> CGFloat {
        let w = width.isFinite && width > 0 ? max(120, width) : 620
        // Never activate/deactivate constraints on an in-window view during
        // NSHostingView.layout(): doing so dirties the window constraint engine
        // and triggers an infinite display-cycle loop.
        let height: CGFloat
        if window != nil || abs(bounds.width - w) < 1.0 {
            height = fittingSize.height
        } else {
            let c = widthAnchor.constraint(equalToConstant: w)
            c.priority = .init(999)
            c.isActive = true
            height = fittingSize.height
            c.isActive = false
        }
        return ceil(max(44, height.isFinite && height > 1 ? height : 44))
    }
}

// MARK: - Agent Server Settings (AppKit)

@MainActor
final class AgentServerViewController: NSViewController, SettingsMeasurableController {
    private let stack = RXNativeSettingsStack()
    private let bridge = AgentBridge.shared
    private let store = TamioStore.shared
    private var cancellables = Set<AnyCancellable>()
    private var sortedMachines: [RDMachine] = []

    override func loadView() {
        let root = NSView()
        root.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: root.topAnchor),
            stack.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: root.bottomAnchor),
        ])
        view = root
        rebuild()
        bind()
    }

    private func bind() {
        bridge.objectWillChange
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                DispatchQueue.main.async { self?.rebuild() }
            }
            .store(in: &cancellables)
        store.objectWillChange
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                DispatchQueue.main.async { self?.rebuild() }
            }
            .store(in: &cancellables)
    }

    func refreshFromModel() {
        rebuild()
    }

    func measuredHeight(forWidth width: CGFloat) -> CGFloat {
        stack.rxMeasureFittingHeight(forWidth: width)
    }

    private func rebuild() {
        stack.clearRows()

        let openBtn = RXNativeSettingsStack.makeButton(
            String(localized: "Open MCP Tab"),
            primary: true,
            target: self,
            action: #selector(openMCPTab)
        )
        stack.appendDividedRow(RXNativeSettingsStack.makeRow(
            title: String(localized: "MCP Tab"),
            description: String(localized: "Install Tamio MCP into Claude Code, Codex, Cursor, Windsurf, VS Code, or Gemini CLI with one click."),
            control: openBtn
        ))

        let mcpSwitch = RXNativeSettingsStack.makeSwitch(isOn: bridge.isEnabled, target: self, action: #selector(toggleMCP(_:)))
        stack.appendDividedRow(RXNativeSettingsStack.makeRow(
            title: String(localized: "MCP server"),
            description: String(localized: "Agents (Claude Code, Codex, any MCP client) can list your servers and their live status, and, when you approve, run commands and manage servers, keys, snippets and port forwards. They never get passwords or private keys."),
            control: mcpSwitch
        ))

        let redactSwitch = RXNativeSettingsStack.makeSwitch(isOn: SecretRedactor.isEnabled, target: self, action: #selector(toggleRedact(_:)))
        stack.appendDividedRow(RXNativeSettingsStack.makeRow(
            title: String(localized: "Redact secrets before AI"),
            description: String(localized: "Scrub private keys, tokens, URL passwords and secret assignments from terminal context and command output before sending text to an AI model."),
            control: redactSwitch
        ))

        let statusStack = NSStackView()
        statusStack.orientation = .horizontal
        statusStack.alignment = .centerY
        statusStack.spacing = 6
        let dot = NSView()
        dot.wantsLayer = true
        dot.layer?.cornerRadius = 3.5
        dot.layer?.backgroundColor = (bridge.isRunning ? RXNativeColor.success : RXNativeColor.inkTertiary).cgColor
        dot.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            dot.widthAnchor.constraint(equalToConstant: 7),
            dot.heightAnchor.constraint(equalToConstant: 7),
        ])
        let statusText = NSTextField(labelWithString: bridge.isRunning ? String(localized: "Running") : String(localized: "Off"))
        statusText.font = RXNativeFont.body
        statusText.textColor = RXNativeColor.inkSecondary
        statusStack.addArrangedSubview(dot)
        statusStack.addArrangedSubview(statusText)
        stack.appendDividedRow(RXNativeSettingsStack.makeRow(title: String(localized: "Status"), control: statusStack))

        stack.appendDividedRow(RXNativeSettingsStack.makeRow(
            title: String(localized: "Approvals"),
            description: String(localized: "Every command and change asks you first. “Allow for 1 Hour” lets that agent go on without asking for non-destructive steps until then (high-risk commands still ask); “Always Allow” lets it work on its own until revoked here.")
        ))

        for (index, client) in bridge.alwaysAllowed.enumerated() {
            let revoke = RXNativeSettingsStack.makeButton(String(localized: "Revoke"), small: true, target: self, action: #selector(revokeClient(_:)), tag: index)
            stack.appendDividedRow(RXNativeSettingsStack.makeRow(
                title: client,
                description: String(localized: "Always allowed: runs commands and makes changes without asking."),
                control: revoke
            ))
        }

        sortedMachines = store.machineGroup.machines.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        if !sortedMachines.isEmpty {
            stack.appendDividedRow(RXNativeSettingsStack.makeRow(
                title: String(localized: "Server access"),
                description: String(localized: "Control which saved servers AI assistants and external MCP clients can see or run commands on.")
            ))
            for (index, machine) in sortedMachines.enumerated() {
                let popup = NSPopUpButton(frame: .zero, pullsDown: false)
                popup.tag = index
                for access in RDMachine.AgentAccess.allCases {
                    popup.addItem(withTitle: access.localizedTitle)
                }
                if let sel = RDMachine.AgentAccess.allCases.firstIndex(of: machine.agentAccess) {
                    popup.selectItem(at: sel)
                }
                popup.target = self
                popup.action = #selector(changeAccess(_:))
                stack.appendDividedRow(RXNativeSettingsStack.makeRow(
                    title: machine.name,
                    description: "\(machine.remoteAddress):\(machine.remotePort)",
                    control: popup
                ))
            }
        }
    }

    @objc private func openMCPTab() {
        AppRouter.shared.route = .mcp
    }

    @objc private func toggleMCP(_ sender: NSSwitch) {
        bridge.isEnabled = sender.state == .on
    }

    @objc private func toggleRedact(_ sender: NSSwitch) {
        SecretRedactor.isEnabled = sender.state == .on
    }

    @objc private func revokeClient(_ sender: NSButton) {
        guard sender.tag >= 0, sender.tag < bridge.alwaysAllowed.count else { return }
        bridge.revokeAlways(bridge.alwaysAllowed[sender.tag])
    }

    @objc private func changeAccess(_ sender: NSPopUpButton) {
        let machineIdx = sender.tag
        let accessIdx = sender.indexOfSelectedItem
        guard machineIdx >= 0, machineIdx < sortedMachines.count,
              accessIdx >= 0, accessIdx < RDMachine.AgentAccess.allCases.count
        else { return }
        var updated = store.machineGroup[sortedMachines[machineIdx].id]
        updated.agentAccess = RDMachine.AgentAccess.allCases[accessIdx]
        store.machineGroup.insert(updated)
    }
}

// MARK: - Agent Setup Settings (AppKit)

@MainActor
final class AgentSetupViewController: NSViewController, SettingsMeasurableController {
    private let stack = RXNativeSettingsStack()
    private let bridge = AgentBridge.shared
    private var installStatus: String?

    override func loadView() {
        let root = NSView()
        root.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: root.topAnchor),
            stack.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: root.bottomAnchor),
        ])
        view = root
        rebuild()
    }

    func refreshFromModel() {
        rebuild()
    }

    func measuredHeight(forWidth width: CGFloat) -> CGFloat {
        stack.rxMeasureFittingHeight(forWidth: width)
    }

    private func rebuild() {
        stack.clearRows()
        stack.appendDividedRow(makeCopyRow(
            title: String(localized: "Claude Code"),
            description: String(localized: "Run once in Terminal."),
            text: bridge.claudeCommand,
            tag: 0
        ))
        stack.appendDividedRow(makeCopyRow(
            title: String(localized: "Codex"),
            description: String(localized: "Add to ~/.codex/config.toml."),
            text: bridge.codexConfig,
            tag: 1
        ))

        let skillButtons = NSStackView()
        skillButtons.orientation = .horizontal
        skillButtons.spacing = RX.Space.s2
        let copyCmd = RXNativeSettingsStack.makeButton(String(localized: "Copy Command"), target: self, action: #selector(copySkillCommand))
        copyCmd.toolTip = bridge.skillInstallCommand
        let installBtn = RXNativeSettingsStack.makeButton(String(localized: "Install Skill"), primary: true, target: self, action: #selector(installSkill))
        skillButtons.addArrangedSubview(copyCmd)
        skillButtons.addArrangedSubview(installBtn)
        stack.appendDividedRow(RXNativeSettingsStack.makeRow(
            title: String(localized: "Tamio skill"),
            description: installStatus ?? String(localized: "Teaches an agent the rules: read a server's activity first, run through Tamio, report what it does by other means."),
            control: skillButtons
        ))

        stack.appendDividedRow(makeCopyRow(
            title: String(localized: "Prompt"),
            description: String(localized: "Paste into any agent: where Tamio's MCP server and skill are, and how to use them."),
            text: bridge.agentPrompt,
            tag: 2
        ))
    }

    private func makeCopyRow(title: String, description: String, text: String, tag: Int) -> NSView {
        let holder = NSStackView()
        holder.orientation = .vertical
        holder.alignment = .trailing
        holder.spacing = RX.Space.s2

        let box = NSView()
        box.wantsLayer = true
        box.layer?.cornerRadius = 8
        box.layer?.cornerCurve = .continuous
        box.layer?.backgroundColor = RXNativeColor.surfaceSunken.cgColor
        box.translatesAutoresizingMaskIntoConstraints = false

        let code = NSTextField(wrappingLabelWithString: text)
        code.font = RXNativeFont.mono
        code.textColor = RXNativeColor.ink
        code.isSelectable = true
        code.maximumNumberOfLines = 0
        code.preferredMaxLayoutWidth = 356
        code.translatesAutoresizingMaskIntoConstraints = false
        box.addSubview(code)
        NSLayoutConstraint.activate([
            code.topAnchor.constraint(equalTo: box.topAnchor, constant: RX.Space.s2),
            code.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: RX.Space.s2),
            code.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -RX.Space.s2),
            code.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -RX.Space.s2),
            box.widthAnchor.constraint(lessThanOrEqualToConstant: 380),
        ])

        let copyBtn = RXNativeSettingsStack.makeButton(String(localized: "Copy"), small: true, target: self, action: #selector(copySnippet(_:)), tag: tag)
        holder.addArrangedSubview(box)
        holder.addArrangedSubview(copyBtn)

        return RXNativeSettingsStack.makeRow(title: title, description: description, control: holder, alignTop: true)
    }

    @objc private func copySnippet(_ sender: NSButton) {
        switch sender.tag {
        case 0: Dialogs.sendPasteboard(str: bridge.claudeCommand)
        case 1: Dialogs.sendPasteboard(str: bridge.codexConfig)
        case 2: Dialogs.sendPasteboard(str: bridge.agentPrompt)
        default: break
        }
    }

    @objc private func copySkillCommand() {
        Dialogs.sendPasteboard(str: bridge.skillInstallCommand)
    }

    @objc private func installSkill() {
        installStatus = bridge.installSkill().map { String(localized: "Not installed: \($0)") } ?? String(localized: "Installed in ~/.claude/skills/tamio.")
        rebuild()
    }
}

// MARK: - Agent Activity Log (Virtualized AppKit NSTableView)

@MainActor
final class AgentActivityViewController: NSViewController, NSTableViewDataSource, NSTableViewDelegate, SettingsMeasurableController {
    private let log = AgentServer.shared.log
    private let embeddedInFixedCard: Bool
    private var cancellables = Set<AnyCancellable>()
    private var selectedServerID: String?
    private var expandedIDs = Set<UUID>()
    private var serverOptions: [(id: String, name: String)] = []
    private var shownEntries: [AgentActivity] = []

    private let headerStack = RXNativeSettingsStack()
    private let filterRow = NSView()
    private let serverPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let emptyRow: NSView
    private let emptyFilteredRow: NSView
    private let scrollView = NSScrollView()
    private let tableView = NSTableView()
    private let footerRow = NSView()
    private let clearButton = RXNativeButton(title: String(localized: "Clear Activity…"), style: .destructive, size: .small)
    private var tableHeightConstraint: NSLayoutConstraint?

    init(embeddedInFixedCard: Bool = false) {
        self.embeddedInFixedCard = embeddedInFixedCard
        emptyRow = RXNativeSettingsStack.makeRow(
            title: String(localized: "No activity yet"),
            description: String(localized: "What agents run and change, and what they report, shows here and on each server.")
        )
        emptyFilteredRow = RXNativeSettingsStack.makeRow(
            title: String(localized: "No activity on this server"),
            description: String(localized: "Agents have not run or changed anything here yet.")
        )
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    override func loadView() {
        let root = NSView()
        root.translatesAutoresizingMaskIntoConstraints = false
        view = root
        setupUI()
        bind()
        reloadData()
    }

    private func setupUI() {
        let rootStack = NSStackView()
        rootStack.orientation = .vertical
        rootStack.alignment = .leading
        rootStack.spacing = RX.Space.s2
        rootStack.translatesAutoresizingMaskIntoConstraints = false

        serverPopup.target = self
        serverPopup.action = #selector(serverChanged(_:))
        let filterContent = RXNativeSettingsStack.makeRow(
            title: String(localized: "Server"),
            description: String(localized: "Show what agents did on one server, or on all of them."),
            control: serverPopup
        )
        filterRow.translatesAutoresizingMaskIntoConstraints = false
        filterRow.addSubview(filterContent)
        filterContent.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            filterContent.topAnchor.constraint(equalTo: filterRow.topAnchor),
            filterContent.leadingAnchor.constraint(equalTo: filterRow.leadingAnchor),
            filterContent.trailingAnchor.constraint(equalTo: filterRow.trailingAnchor),
            filterContent.bottomAnchor.constraint(equalTo: filterRow.bottomAnchor),
        ])

        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.hasVerticalScroller = !embeddedInFixedCard
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        scrollView.drawsBackground = false

        tableView.headerView = nil
        tableView.usesAutomaticRowHeights = true
        tableView.rowSizeStyle = .custom
        tableView.style = .plain
        tableView.backgroundColor = .clear
        tableView.selectionHighlightStyle = .none
        tableView.intercellSpacing = NSSize(width: 0, height: 0)
        tableView.gridStyleMask = []
        tableView.dataSource = self
        tableView.delegate = self
        tableView.target = self
        tableView.action = #selector(rowClicked)

        let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("activity"))
        col.resizingMask = .autoresizingMask
        tableView.addTableColumn(col)
        scrollView.documentView = tableView

        footerRow.translatesAutoresizingMaskIntoConstraints = false
        clearButton.target = self
        clearButton.action = #selector(clearActivity)
        clearButton.translatesAutoresizingMaskIntoConstraints = false
        footerRow.addSubview(clearButton)
        NSLayoutConstraint.activate([
            clearButton.topAnchor.constraint(equalTo: footerRow.topAnchor, constant: RX.Space.s2),
            clearButton.bottomAnchor.constraint(equalTo: footerRow.bottomAnchor, constant: -RX.Space.s2),
            clearButton.trailingAnchor.constraint(equalTo: footerRow.trailingAnchor),
            footerRow.heightAnchor.constraint(greaterThanOrEqualToConstant: 36),
        ])

        rootStack.addArrangedSubview(emptyRow)
        rootStack.addArrangedSubview(filterRow)
        rootStack.addArrangedSubview(emptyFilteredRow)
        rootStack.addArrangedSubview(scrollView)
        rootStack.addArrangedSubview(footerRow)

        view.addSubview(rootStack)
        NSLayoutConstraint.activate([
            rootStack.topAnchor.constraint(equalTo: view.topAnchor),
            rootStack.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            rootStack.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            rootStack.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            emptyRow.widthAnchor.constraint(equalTo: rootStack.widthAnchor),
            filterRow.widthAnchor.constraint(equalTo: rootStack.widthAnchor),
            emptyFilteredRow.widthAnchor.constraint(equalTo: rootStack.widthAnchor),
            scrollView.widthAnchor.constraint(equalTo: rootStack.widthAnchor),
            footerRow.widthAnchor.constraint(equalTo: rootStack.widthAnchor),
        ])

        let minH: CGFloat = embeddedInFixedCard ? 280 : 420
        let h = scrollView.heightAnchor.constraint(equalToConstant: minH)
        h.priority = .defaultHigh
        h.isActive = true
        tableHeightConstraint = h
    }

    private func bind() {
        log.objectWillChange
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                DispatchQueue.main.async { self?.reloadData() }
            }
            .store(in: &cancellables)
    }

    func refreshFromModel() {
        reloadData()
    }

    func measuredHeight(forWidth width: CGFloat) -> CGFloat {
        let _ = width
        if log.entries.isEmpty { return 72 }
        let rows = min(shownEntries.count, 50)
        let bodyH = rows == 0 ? 64 : min(CGFloat(rows) * 66, 460)
        tableHeightConstraint?.constant = bodyH
        return 58 + bodyH + 44
    }

    private func reloadData() {
        let hasAny = !log.entries.isEmpty
        emptyRow.isHidden = hasAny
        filterRow.isHidden = !hasAny
        footerRow.isHidden = !hasAny

        var names: [String: String] = [:]
        for entry in log.entries {
            for (id, name) in zip(entry.hosts, entry.hostNames) { names[id] = name }
        }
        for machine in TamioStore.shared.machineGroup.machines where names[machine.id.uuidString] != nil {
            names[machine.id.uuidString] = machine.name
        }
        serverOptions = names.map { (id: $0.key, name: $0.value) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }

        serverPopup.removeAllItems()
        serverPopup.addItem(withTitle: String(localized: "All Servers"))
        for opt in serverOptions {
            serverPopup.addItem(withTitle: opt.name)
        }
        if let selectedServerID, let idx = serverOptions.firstIndex(where: { $0.id == selectedServerID }) {
            serverPopup.selectItem(at: idx + 1)
        } else {
            self.selectedServerID = nil
            serverPopup.selectItem(at: 0)
        }

        let filtered = selectedServerID.map { id in log.entries.filter { $0.hosts.contains(id) } } ?? log.entries
        shownEntries = Array(filtered.suffix(50).reversed())

        emptyFilteredRow.isHidden = !hasAny || !shownEntries.isEmpty
        scrollView.isHidden = !hasAny || shownEntries.isEmpty
        tableView.reloadData()
        if embeddedInFixedCard {
            tableHeightConstraint?.constant = shownEntries.isEmpty ? 0 : min(CGFloat(shownEntries.count) * 68, 460)
        }
    }

    func numberOfRows(in _: NSTableView) -> Int {
        shownEntries.count
    }

    func tableView(_ tableView: NSTableView, viewFor _: NSTableColumn?, row: Int) -> NSView? {
        guard row >= 0, row < shownEntries.count else { return nil }
        let entry = shownEntries[row]
        let cellID = NSUserInterfaceItemIdentifier("agentActivityCell")
        let cell = (tableView.makeView(withIdentifier: cellID, owner: self) as? AgentActivityCellView)
            ?? AgentActivityCellView(identifier: cellID)
        cell.configure(
            entry: entry,
            showsHosts: selectedServerID == nil,
            expanded: expandedIDs.contains(entry.id),
            showsDivider: row < shownEntries.count - 1
        )
        return cell
    }

    @objc private func rowClicked() {
        let row = tableView.clickedRow
        guard row >= 0, row < shownEntries.count else { return }
        let entry = shownEntries[row]
        if expandedIDs.contains(entry.id) {
            expandedIDs.remove(entry.id)
        } else {
            expandedIDs.insert(entry.id)
        }
        tableView.reloadData(forRowIndexes: IndexSet(integer: row), columnIndexes: IndexSet(integer: 0))
        tableView.noteHeightOfRows(withIndexesChanged: IndexSet(integer: row))
    }

    @objc private func serverChanged(_ sender: NSPopUpButton) {
        let idx = sender.indexOfSelectedItem
        selectedServerID = idx > 0 && idx - 1 < serverOptions.count ? serverOptions[idx - 1].id : nil
        reloadData()
    }

    @objc private func clearActivity() {
        Dialogs.requiresConfirmation(
            message: String(localized: "Clear all agent activity?"),
            informative: String(localized: "It is cleared on this Mac only; with iCloud sync, other Macs keep theirs."),
            confirmTitle: String(localized: "Clear"),
            destructive: true
        ) { [weak self] confirmed in
            if confirmed { self?.log.clear() }
        }
    }
}

private final class AgentActivityCellView: NSTableCellView {
    private let iconView = NSImageView()
    private let summaryLabel = NSTextField(wrappingLabelWithString: "")
    private let timeLabel = NSTextField(labelWithString: "")
    private let metaLabel = NSTextField(wrappingLabelWithString: "")
    private let detailLabel = NSTextField(wrappingLabelWithString: "")
    private let divider = RXNativeHairlineView()

    init(identifier: NSUserInterfaceItemIdentifier) {
        super.init(frame: .zero)
        self.identifier = identifier

        iconView.imageScaling = .scaleProportionallyDown
        iconView.contentTintColor = RXNativeColor.accent
        iconView.translatesAutoresizingMaskIntoConstraints = false

        summaryLabel.font = RXNativeFont.bodyStrong
        summaryLabel.textColor = RXNativeColor.ink
        summaryLabel.maximumNumberOfLines = 0
        summaryLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        timeLabel.font = RXNativeFont.help
        timeLabel.textColor = RXNativeColor.inkSecondary
        timeLabel.setContentHuggingPriority(.required, for: .horizontal)
        timeLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        let topRow = NSStackView(views: [iconView, summaryLabel, NSView(), timeLabel])
        topRow.orientation = .horizontal
        topRow.alignment = .top
        topRow.spacing = RX.Space.s2

        metaLabel.font = RXNativeFont.help
        metaLabel.maximumNumberOfLines = 0
        metaLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        detailLabel.font = RXNativeFont.mono
        detailLabel.textColor = RXNativeColor.ink
        detailLabel.isSelectable = true
        detailLabel.maximumNumberOfLines = 0
        detailLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let stack = NSStackView(views: [topRow, metaLabel, detailLabel])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 4
        stack.translatesAutoresizingMaskIntoConstraints = false

        divider.translatesAutoresizingMaskIntoConstraints = false

        addSubview(stack)
        addSubview(divider)

        NSLayoutConstraint.activate([
            iconView.widthAnchor.constraint(equalToConstant: 14),
            iconView.heightAnchor.constraint(equalToConstant: 14),
            topRow.widthAnchor.constraint(equalTo: stack.widthAnchor),

            stack.topAnchor.constraint(equalTo: topAnchor, constant: RX.Space.s2),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: divider.topAnchor, constant: -RX.Space.s2),

            divider.leadingAnchor.constraint(equalTo: leadingAnchor),
            divider.trailingAnchor.constraint(equalTo: trailingAnchor),
            divider.bottomAnchor.constraint(equalTo: bottomAnchor),
            divider.heightAnchor.constraint(equalToConstant: 1),
        ])
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    func configure(entry: AgentActivity, showsHosts: Bool, expanded: Bool, showsDivider: Bool) {
        let symbol = (entry.steps?.count ?? 0) > 1 ? "list.bullet" : entry.tool == "report" ? "text.bubble" : entry.tool.hasPrefix("run_") ? "terminal" : "pencil"
        iconView.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        summaryLabel.stringValue = entry.summary
        timeLabel.stringValue = RXFormat.relative(entry.date)

        let meta = [entry.client, entry.device, showsHosts ? entry.hostNames.joined(separator: ", ") : nil, entry.outcome]
            .compactMap(\.self).filter { !$0.isEmpty }.joined(separator: " · ")
        metaLabel.stringValue = meta
        metaLabel.textColor = entry.outcome.hasPrefix("declined") ? RXNativeColor.warning : RXNativeColor.inkSecondary

        let lines = entry.detail.split(separator: "\n").count
        if expanded, let steps = entry.steps, steps.count > 1 {
            detailLabel.stringValue = steps.enumerated().map { idx, step in
                "\(idx + 1). \(step.summary) · \(step.outcome)\n\(AgentActivity.line(step))"
            }.joined(separator: "\n\n")
            detailLabel.textColor = RXNativeColor.ink
            detailLabel.isHidden = false
        } else if !entry.detail.isEmpty {
            if expanded || lines <= 3 {
                detailLabel.stringValue = entry.detail
                detailLabel.textColor = RXNativeColor.ink
            } else {
                detailLabel.stringValue = (entry.steps?.count ?? 0) > 1
                    ? String(localized: "Show \(entry.steps?.count ?? 0) steps")
                    : String(localized: "Show \(lines) lines")
                detailLabel.textColor = RXNativeColor.accent
            }
            detailLabel.isHidden = false
        } else {
            detailLabel.isHidden = true
        }
        divider.isHidden = !showsDivider
    }
}
