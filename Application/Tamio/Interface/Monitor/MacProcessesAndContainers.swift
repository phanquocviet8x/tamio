//
//  MacProcessesAndContainers.swift
//  Tamio (macOS)
//
//  Pure AppKit Processes table (sortable, searchable, SIGTERM / SIGKILL) and
//  Docker Containers table (start / restart / stop) inside MonitorPage.
//  Thin SwiftUI bridges keep MonitorPage.swift unchanged during incremental migration.
//

import AppKit
import MachineStatusView
import SwiftUI
import TamioDesign
import TamioModule

// MARK: - Thin Bridges

struct MacProcessesTab: View {
    let session: MonitorSession

    struct ProcessRow: Identifiable, Hashable {
        let id: Int
        let user: String
        let cpu: Double
        let mem: Double
        let command: String
    }

    enum SortKey: String, CaseIterable {
        case cpu, mem, pid
    }

    var body: some View {
        ProcessesBridge(session: session)
            .frame(minHeight: 420)
    }
}

private struct ProcessesBridge: NSViewControllerRepresentable {
    let session: MonitorSession

    func makeNSViewController(context _: Context) -> MacProcessesViewController {
        MacProcessesViewController(session: session)
    }

    func updateNSViewController(_ vc: MacProcessesViewController, context _: Context) {
        vc.updateSession(session)
    }
}

struct MacContainersTab: View {
    let session: MonitorSession

    struct ContainerRow: Identifiable, Hashable {
        let id: String
        let name: String
        let image: String
        let state: String
        let status: String
    }

    var body: some View {
        ContainersBridge(session: session)
            .frame(minHeight: 360)
    }
}

private struct ContainersBridge: NSViewControllerRepresentable {
    let session: MonitorSession

    func makeNSViewController(context _: Context) -> MacContainersViewController {
        MacContainersViewController(session: session)
    }

    func updateNSViewController(_ vc: MacContainersViewController, context _: Context) {
        vc.updateSession(session)
    }
}

// MARK: - Pure AppKit Processes Tab

@MainActor
final class MacProcessesViewController: NSViewController, NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate, NSMenuDelegate {
    private var session: MonitorSession
    private var rows: [MacProcessesTab.ProcessRow] = []
    private var displayed: [MacProcessesTab.ProcessRow] = []
    private var searchText = ""
    private var sortKey: MacProcessesTab.SortKey = .cpu
    private var loading = false
    private var pollTask: Task<Void, Never>?

    private let searchField = NSSearchField()
    private let sortPicker = RXMailCategoryPickerView(compact: true, scrollEnabled: false)
    private let spinner = NSProgressIndicator()
    private let statusLabel = NSTextField(labelWithString: "")
    private let tableView = NSTableView()
    private let card = RXNativeCardView()
    private let emptyLabel = NSTextField(labelWithString: "")

    init(session: MonitorSession) {
        self.session = session
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    func updateSession(_ next: MonitorSession) {
        guard next.id != session.id else { return }
        session = next
        restartPolling()
    }

    override func loadView() {
        view = NSView()
        setupUI()
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        restartPolling()
    }

    override func viewDidDisappear() {
        super.viewDidDisappear()
        pollTask?.cancel()
        pollTask = nil
    }

    private func setupUI() {
        searchField.placeholderString = String(localized: "Filter processes…")
        searchField.delegate = self
        searchField.translatesAutoresizingMaskIntoConstraints = false
        searchField.widthAnchor.constraint(equalToConstant: 240).isActive = true

        sortPicker.onSelect = { [weak self] id in
            guard let self else { return }
            self.sortKey = switch id {
            case "mem": .mem
            case "pid": .pid
            default: .cpu
            }
            self.updateSortPicker(animated: true)
            self.applyFilterAndSort()
        }
        sortPicker.setContentHuggingPriority(.required, for: .horizontal)
        sortPicker.setContentCompressionResistancePriority(.required, for: .horizontal)
        updateSortPicker(animated: false)

        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false

        statusLabel.font = RXNativeFont.caption
        statusLabel.textColor = RXNativeColor.accent

        let refreshBtn = RXNativeButton(title: String(localized: "Refresh"), style: .secondary, size: .small, systemImage: "arrow.clockwise", target: self, action: #selector(onRefreshTapped))

        let toolbar = NSStackView(views: [searchField, sortPicker, statusLabel, NSView(), spinner, refreshBtn])
        toolbar.orientation = .horizontal
        toolbar.alignment = .centerY
        toolbar.spacing = 10
        toolbar.translatesAutoresizingMaskIntoConstraints = false

        let cols: [(String, String, CGFloat)] = [
            ("pid", "PID", 66),
            ("user", String(localized: "User"), 90),
            ("cpu", "CPU", 68),
            ("mem", "Mem", 68),
            ("cmd", String(localized: "Command"), 340),
        ]
        for (id, title, w) in cols {
            let tc = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(id))
            tc.title = title
            tc.width = w
            tableView.addTableColumn(tc)
        }
        tableView.rowHeight = 32
        tableView.dataSource = self
        tableView.delegate = self
        tableView.style = .plain
        tableView.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle

        let menu = NSMenu()
        menu.delegate = self
        tableView.menu = menu

        let scroll = NSScrollView()
        scroll.documentView = tableView
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.translatesAutoresizingMaskIntoConstraints = false

        emptyLabel.font = RXNativeFont.body
        emptyLabel.textColor = RXNativeColor.inkSecondary
        emptyLabel.translatesAutoresizingMaskIntoConstraints = false

        card.cornerRadius = 14
        card.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(scroll)
        card.addSubview(emptyLabel)

        view.addSubview(toolbar)
        view.addSubview(card)

        NSLayoutConstraint.activate([
            toolbar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            toolbar.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            toolbar.topAnchor.constraint(equalTo: view.topAnchor),

            card.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            card.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            card.topAnchor.constraint(equalTo: toolbar.bottomAnchor, constant: 10),
            card.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            scroll.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 6),
            scroll.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -6),
            scroll.topAnchor.constraint(equalTo: card.topAnchor, constant: 6),
            scroll.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -6),

            emptyLabel.centerXAnchor.constraint(equalTo: card.centerXAnchor),
            emptyLabel.centerYAnchor.constraint(equalTo: card.centerYAnchor),
        ])
        applyFilterAndSort()
    }

    private func restartPolling() {
        pollTask?.cancel()
        pollTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                await self?.refresh()
                try? await Task.sleep(nanoseconds: 5 * NSEC_PER_SEC)
            }
        }
    }

    private func refresh() async {
        guard !loading, session.phase == .connected else { return }
        loading = true
        spinner.startAnimation(nil)
        defer {
            loading = false
            spinner.stopAnimation(nil)
        }
        let cmd = "ps -eo pid,user,%cpu,%mem,comm --no-headers 2>/dev/null || ps -axo pid,user,%cpu,%mem,comm | tail -n +2"
        guard let output = await session.run(cmd, timeout: 10) else { return }
        var parsed: [MacProcessesTab.ProcessRow] = []
        for line in output.split(separator: "\n") {
            let parts = line.split(maxSplits: 4, omittingEmptySubsequences: true, whereSeparator: \.isWhitespace)
            guard parts.count >= 5,
                  let pid = Int(parts[0]),
                  let cpu = Double(parts[2]),
                  let mem = Double(parts[3])
            else { continue }
            parsed.append(.init(id: pid, user: String(parts[1]), cpu: cpu, mem: mem, command: String(parts[4])))
        }
        rows = parsed
        applyFilterAndSort()
    }

    private func applyFilterAndSort() {
        let filtered = searchText.isEmpty ? rows : rows.filter {
            $0.command.localizedCaseInsensitiveContains(searchText)
                || $0.user.localizedCaseInsensitiveContains(searchText)
                || "\($0.id)".contains(searchText)
        }
        switch sortKey {
        case .cpu: displayed = filtered.sorted { $0.cpu > $1.cpu }
        case .mem: displayed = filtered.sorted { $0.mem > $1.mem }
        case .pid: displayed = filtered.sorted { $0.id < $1.id }
        }
        emptyLabel.isHidden = !displayed.isEmpty
        emptyLabel.stringValue = loading ? String(localized: "Loading processes…") : String(localized: "No processes")
        tableView.reloadData()
    }

    func numberOfRows(in _: NSTableView) -> Int { min(displayed.count, 120) }

    func tableView(_: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard row >= 0, row < displayed.count, let col = tableColumn?.identifier.rawValue else { return nil }
        let item = displayed[row]
        let cellID = NSUserInterfaceItemIdentifier("proc.\(col)")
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

        switch col {
        case "pid":
            label.font = .monospacedDigitSystemFont(ofSize: 11.5, weight: .regular)
            label.textColor = RXNativeColor.inkSecondary
            label.stringValue = "\(item.id)"
        case "user":
            label.font = RXNativeFont.caption
            label.textColor = RXNativeColor.inkSecondary
            label.stringValue = item.user
        case "cpu":
            label.font = .monospacedDigitSystemFont(ofSize: 11.5, weight: .medium)
            label.textColor = item.cpu >= 50 ? RXNativeColor.warning : RXNativeColor.ink
            label.stringValue = String(format: "%.1f%%", item.cpu)
        case "mem":
            label.font = .monospacedDigitSystemFont(ofSize: 11.5, weight: .regular)
            label.textColor = RXNativeColor.inkSecondary
            label.stringValue = String(format: "%.1f%%", item.mem)
        case "cmd":
            label.font = RXNativeFont.mono
            label.textColor = RXNativeColor.ink
            label.stringValue = item.command
        default:
            break
        }
        cell.toolTip = label.stringValue
        return cell
    }

    func controlTextDidChange(_ obj: Notification) {
        guard let f = obj.object as? NSSearchField, f === searchField else { return }
        searchText = f.stringValue
        applyFilterAndSort()
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let row = tableView.clickedRow
        guard row >= 0, row < displayed.count else { return }
        let pid = displayed[row].id

        let term = NSMenuItem(title: String(localized: "Send SIGTERM (kill)"), action: #selector(onTerm(_:)), keyEquivalent: "")
        term.target = self
        term.tag = pid
        menu.addItem(term)

        let kill = NSMenuItem(title: String(localized: "Force Kill (kill -9)"), action: #selector(onKill(_:)), keyEquivalent: "")
        kill.target = self
        kill.tag = pid
        menu.addItem(kill)
    }

    private func updateSortPicker(animated: Bool) {
        let items: [RXMailPickerItem] = [
            RXMailPickerItem(id: "cpu", title: String(localized: "CPU"), systemImage: "cpu", tint: .systemOrange, showsTitleWhenUnselected: true),
            RXMailPickerItem(id: "mem", title: String(localized: "Memory"), systemImage: "memorychip", tint: .systemBlue, showsTitleWhenUnselected: true),
            RXMailPickerItem(id: "pid", title: String(localized: "PID"), systemImage: "number", tint: .systemTeal, showsTitleWhenUnselected: true),
        ]
        let selected: String = switch sortKey {
        case .cpu: "cpu"
        case .mem: "mem"
        case .pid: "pid"
        }
        sortPicker.configure(items: items, selectedID: selected, animated: animated)
    }

    @objc private func onRefreshTapped() {
        Task { await refresh() }
    }

    @objc private func onTerm(_ sender: NSMenuItem) { sendSignal(pid: sender.tag, force: false) }
    @objc private func onKill(_ sender: NSMenuItem) { sendSignal(pid: sender.tag, force: true) }

    private func sendSignal(pid: Int, force: Bool) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            let flag = force ? "-9" : "-15"
            _ = await self.session.run("kill \(flag) \(pid)", timeout: 10)
            let msg = force ? String(localized: "Sent SIGKILL to PID \(pid)") : String(localized: "Sent SIGTERM to PID \(pid)")
            self.statusLabel.stringValue = msg
            await self.refresh()
            try? await Task.sleep(for: .seconds(1.8))
            if self.statusLabel.stringValue == msg {
                self.statusLabel.stringValue = ""
            }
        }
    }
}

// MARK: - Pure AppKit Containers Tab

@MainActor
final class MacContainersViewController: NSViewController, NSTableViewDataSource, NSTableViewDelegate {
    private var session: MonitorSession
    private var containers: [MacContainersTab.ContainerRow] = []
    private var loading = false
    private var unavailable = false
    private var busyIDs: Set<String> = []
    private var pollTask: Task<Void, Never>?

    private let countLabel = NSTextField(labelWithString: "")
    private let spinner = NSProgressIndicator()
    private let tableView = NSTableView()
    private let card = RXNativeCardView()
    private let emptyLabel = NSTextField(labelWithString: "")

    init(session: MonitorSession) {
        self.session = session
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    func updateSession(_ next: MonitorSession) {
        guard next.id != session.id else { return }
        session = next
        restartPolling()
    }

    override func loadView() {
        view = NSView()
        setupUI()
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        restartPolling()
    }

    override func viewDidDisappear() {
        super.viewDidDisappear()
        pollTask?.cancel()
        pollTask = nil
    }

    private func setupUI() {
        countLabel.font = RXNativeFont.bodyStrong
        countLabel.textColor = RXNativeColor.inkSecondary

        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false

        let refreshBtn = RXNativeButton(title: String(localized: "Refresh"), style: .secondary, size: .small, systemImage: "arrow.clockwise", target: self, action: #selector(onRefreshTapped))

        let toolbar = NSStackView(views: [countLabel, NSView(), spinner, refreshBtn])
        toolbar.orientation = .horizontal
        toolbar.alignment = .centerY
        toolbar.spacing = 10
        toolbar.translatesAutoresizingMaskIntoConstraints = false

        let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("container"))
        col.resizingMask = .autoresizingMask
        tableView.addTableColumn(col)
        tableView.headerView = nil
        tableView.rowHeight = 56
        tableView.style = .plain
        tableView.dataSource = self
        tableView.delegate = self

        let scroll = NSScrollView()
        scroll.documentView = tableView
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.translatesAutoresizingMaskIntoConstraints = false

        emptyLabel.font = RXNativeFont.bodyStrong
        emptyLabel.textColor = RXNativeColor.inkSecondary
        emptyLabel.translatesAutoresizingMaskIntoConstraints = false

        card.cornerRadius = 14
        card.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(scroll)
        card.addSubview(emptyLabel)

        view.addSubview(toolbar)
        view.addSubview(card)

        NSLayoutConstraint.activate([
            toolbar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            toolbar.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            toolbar.topAnchor.constraint(equalTo: view.topAnchor),

            card.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            card.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            card.topAnchor.constraint(equalTo: toolbar.bottomAnchor, constant: 10),
            card.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            scroll.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 8),
            scroll.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -8),
            scroll.topAnchor.constraint(equalTo: card.topAnchor, constant: 8),
            scroll.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -8),

            emptyLabel.centerXAnchor.constraint(equalTo: card.centerXAnchor),
            emptyLabel.centerYAnchor.constraint(equalTo: card.centerYAnchor),
        ])
        reloadUI()
    }

    private func restartPolling() {
        pollTask?.cancel()
        pollTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                await self?.refresh()
                try? await Task.sleep(nanoseconds: 8 * NSEC_PER_SEC)
            }
        }
    }

    private func refresh() async {
        guard !loading, session.phase == .connected else { return }
        loading = true
        spinner.startAnimation(nil)
        defer {
            loading = false
            spinner.stopAnimation(nil)
        }
        let cmd = "command -v docker >/dev/null 2>&1 || { echo __NO_DOCKER__; exit 0; }; docker ps -a --format '{{.ID}}\\t{{.Names}}\\t{{.Image}}\\t{{.State}}\\t{{.Status}}' 2>/dev/null"
        guard let output = await session.run(cmd, timeout: 10) else { return }
        if output.contains("__NO_DOCKER__") {
            unavailable = true
            containers = []
        } else {
            unavailable = false
            var parsed: [MacContainersTab.ContainerRow] = []
            for line in output.split(separator: "\n") {
                let parts = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
                guard parts.count >= 5 else { continue }
                parsed.append(.init(id: parts[0], name: parts[1], image: parts[2], state: parts[3], status: parts[4]))
            }
            containers = parsed
        }
        reloadUI()
    }

    private func reloadUI() {
        countLabel.stringValue = String(localized: "\(containers.count) containers")
        emptyLabel.isHidden = !containers.isEmpty && !unavailable
        if unavailable {
            emptyLabel.stringValue = String(localized: "Docker is not available on this server")
        } else if containers.isEmpty {
            emptyLabel.stringValue = loading ? String(localized: "Loading containers…") : String(localized: "No containers found")
        }
        tableView.reloadData()
    }

    func numberOfRows(in _: NSTableView) -> Int { containers.count }

    func tableView(_: NSTableView, viewFor _: NSTableColumn?, row: Int) -> NSView? {
        guard row >= 0, row < containers.count else { return nil }
        let item = containers[row]
        let running = item.state.lowercased() == "running"
        let busy = busyIDs.contains(item.id)

        let cell = NSView()
        let dot = NSView()
        dot.wantsLayer = true
        dot.layer?.cornerRadius = 4
        dot.layer?.backgroundColor = (running ? RXNativeColor.success : RXNativeColor.warning).cgColor
        dot.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([dot.widthAnchor.constraint(equalToConstant: 8), dot.heightAnchor.constraint(equalToConstant: 8)])

        let name = NSTextField(labelWithString: item.name)
        name.font = RXNativeFont.bodyStrong
        name.textColor = RXNativeColor.ink

        let sub = NSTextField(labelWithString: "\(item.image) · \(item.status)")
        sub.font = RXNativeFont.caption
        sub.textColor = RXNativeColor.inkSecondary
        sub.lineBreakMode = .byTruncatingMiddle

        let textStack = NSStackView(views: [name, sub])
        textStack.orientation = .vertical
        textStack.alignment = .leading
        textStack.spacing = 2

        let rightStack = NSStackView()
        rightStack.orientation = .horizontal
        rightStack.spacing = 6
        if busy {
            let p = NSProgressIndicator()
            p.style = .spinning
            p.controlSize = .small
            p.startAnimation(nil)
            rightStack.addArrangedSubview(p)
        } else if running {
            let restartBtn = makeActionButton(String(localized: "Restart"), action: "restart", id: item.id, style: .secondary)
            let stopBtn = makeActionButton(String(localized: "Stop"), action: "stop", id: item.id, style: .destructive)
            rightStack.addArrangedSubview(restartBtn)
            rightStack.addArrangedSubview(stopBtn)
        } else {
            let startBtn = makeActionButton(String(localized: "Start"), action: "start", id: item.id, style: .primary)
            rightStack.addArrangedSubview(startBtn)
        }

        let rowStack = NSStackView(views: [dot, textStack, NSView(), rightStack])
        rowStack.orientation = .horizontal
        rowStack.alignment = .centerY
        rowStack.spacing = 12
        rowStack.translatesAutoresizingMaskIntoConstraints = false
        cell.addSubview(rowStack)

        NSLayoutConstraint.activate([
            rowStack.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 10),
            rowStack.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -10),
            rowStack.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
        ])
        return cell
    }

    private func makeActionButton(_ title: String, action: String, id: String, style: RXNativeButtonStyle = .secondary) -> NSButton {
        let btn = RXNativeButton(title: title, style: style, size: .small, target: self, action: #selector(onContainerAction(_:)))
        btn.identifier = NSUserInterfaceItemIdentifier("\(action)|\(id)")
        return btn
    }

    @objc private func onRefreshTapped() {
        Task { await refresh() }
    }

    @objc private func onContainerAction(_ sender: NSButton) {
        guard let raw = sender.identifier?.rawValue else { return }
        let parts = raw.split(separator: "|", maxSplits: 1)
        guard parts.count == 2 else { return }
        let action = String(parts[0])
        let id = String(parts[1])
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.busyIDs.insert(id)
            self.tableView.reloadData()
            _ = await self.session.run("docker \(action) \(id)", timeout: 20)
            self.busyIDs.remove(id)
            await self.refresh()
        }
    }
}
