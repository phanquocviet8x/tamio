//
//  ServerInspector.swift
//  MachineStatusView
//
//  The panel beside the Home cards for the selected server. On macOS it is
//  implemented in pure AppKit (`ServerInspectorNSView`: Overview cards,
//  virtualized `NSTableView` Processes list, Containers cards with menus,
//  and expandable Agent Activity feed) behind a thin SwiftUI bridge.
//

import Combine
import MachineStatus
import SwiftUI
import TamioDesign
import TamioModule

#if canImport(AppKit) && !targetEnvironment(macCatalyst)
    import AppKit
#endif

public struct ServerInspector: View {
    let machine: RDMachine.ID
    let close: () -> Void

    @Environment(\.serverActions) private var actions

    public static var width: CGFloat { 440 }

    public init(machine: RDMachine.ID, close: @escaping () -> Void) {
        self.machine = machine
        self.close = close
    }

    public var body: some View {
        #if canImport(AppKit) && !targetEnvironment(macCatalyst)
            ServerInspectorMacBridge(machine: machine, actions: actions, onClose: close)
        #else
            EmptyView()
        #endif
    }
}

// MARK: - Models

@MainActor
private final class ProcessModel: ObservableObject {
    private static var models: [RDMachine.ID: ProcessModel] = [:]
    static func of(_ machine: RDMachine.ID) -> ProcessModel {
        if let model = models[machine] { return model }
        let model = ProcessModel()
        models[machine] = model
        return model
    }

    struct Row: Identifiable, Equatable {
        let pid: Int
        let cpu: Double
        let rssKB: Double
        let command: String
        var id: Int { pid }
    }

    @Published private(set) var rows: [Row] = []
    @Published private(set) var loaded = false
    private var reading = false

    func refresh(_ session: MonitorSession) async {
        guard !reading else { return }
        reading = true
        defer { reading = false }
        let command = """
        if [ "$(uname -s)" = Darwin ]; then ps -Ao pid=,%cpu=,rss=,command= -r | head -100; \
        else ps -eo pid=,pcpu=,rss=,args= --sort=-pcpu | head -100; fi
        """
        guard let output = await session.run(command) else { return }
        let parsed = output.split(separator: "\n").compactMap { line -> Row? in
            let fields = line.split(separator: " ", maxSplits: 3, omittingEmptySubsequences: true)
            guard fields.count == 4, let pid = Int(fields[0]) else { return nil }
            return Row(pid: pid, cpu: Double(fields[1]) ?? 0, rssKB: Double(fields[2]) ?? 0, command: String(fields[3]))
        }
        if parsed != rows { rows = parsed }
        loaded = true
    }
}

@MainActor
private final class ContainerModel: ObservableObject {
    private static var models: [RDMachine.ID: ContainerModel] = [:]
    static func of(_ machine: RDMachine.ID) -> ContainerModel {
        if let model = models[machine] { return model }
        let model = ContainerModel(machine: machine)
        models[machine] = model
        return model
    }

    struct Container: Identifiable, Equatable {
        let id: String
        let name: String
        let state: String
        let status: String
        var cpu = ""
        var memory = ""
        var blockIO = ""
        var netIO = ""
        var running: Bool { state == "running" }
        var unhealthy: Bool { status.contains("unhealthy") }
    }

    let machine: RDMachine.ID
    @Published private(set) var containers: [Container] = []
    @Published private(set) var problem: String?
    @Published private(set) var loaded = false
    private var reading = false

    init(machine: RDMachine.ID) {
        self.machine = machine
    }

    func refresh(_ session: MonitorSession) async {
        guard !reading else { return }
        reading = true
        defer { reading = false }
        let listing = """
        if ! command -v docker >/dev/null 2>&1; then echo 'TAMIO:NODOCKER'; \
        else docker ps -a --format '{{.ID}}\t{{.Names}}\t{{.State}}\t{{.Status}}' 2>&1; fi
        """
        guard let output = await session.run(listing, timeout: 20) else { return }
        if output.contains("TAMIO:NODOCKER") {
            problem = String(localized: "Docker isn't installed on this server.")
            loaded = true
            return
        }
        if output.contains("permission denied") || output.contains("Got permission denied") {
            let server = TamioStore.shared.machineGroup[machine]
            let user = server.loginUsername(with: TamioStore.shared.associatedIdentity(for: server))
            problem = String(localized: "\(user) can't reach the Docker socket. Add the user to the docker group.")
            loaded = true
            return
        }
        let previous = Dictionary(containers.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var list = output.split(separator: "\n").compactMap { line -> Container? in
            let fields = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            guard fields.count >= 4 else { return nil }
            var container = Container(id: fields[0], name: fields[1], state: fields[2], status: fields[3])
            if let old = previous[container.id], container.running {
                container.cpu = old.cpu
                container.memory = old.memory
                container.blockIO = old.blockIO
                container.netIO = old.netIO
            }
            return container
        }
        publish(list)
        guard list.contains(where: \.running) else { return }

        let stats = "docker stats --no-stream --format '{{.ID}}\t{{.CPUPerc}}\t{{.MemUsage}}\t{{.BlockIO}}\t{{.NetIO}}' 2>/dev/null"
        guard let figures = await session.run(stats, timeout: 30) else { return }
        for line in figures.split(separator: "\n") {
            let fields = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            guard fields.count >= 5, let index = list.firstIndex(where: { fields[0].hasPrefix($0.id) || $0.id.hasPrefix(fields[0]) }) else { continue }
            list[index].cpu = fields[1]
            list[index].memory = fields[2]
            list[index].blockIO = fields[3]
            list[index].netIO = fields[4]
        }
        publish(list)
    }

    private func publish(_ list: [Container]) {
        problem = list.isEmpty ? String(localized: "No containers on this server.") : nil
        let sorted = list.sorted { lhs, rhs in
            if lhs.running != rhs.running { return lhs.running }
            let left = Double(lhs.cpu.dropLast()) ?? 0, right = Double(rhs.cpu.dropLast()) ?? 0
            if left != right { return left > right }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
        if sorted != containers { containers = sorted }
        loaded = true
    }
}

// MARK: - macOS Pure AppKit Inspector

#if canImport(AppKit) && !targetEnvironment(macCatalyst)
    private struct ServerInspectorMacBridge: NSViewRepresentable {
        let machine: RDMachine.ID
        let actions: ServerActionHandlers
        let onClose: () -> Void

        func makeNSView(context _: Context) -> ServerInspectorNSView {
            ServerInspectorNSView(machine: machine, actions: actions, onClose: onClose)
        }

        func updateNSView(_ nsView: ServerInspectorNSView, context _: Context) {
            nsView.update(machine: machine, actions: actions, onClose: onClose)
        }

        static func dismantleNSView(_ nsView: ServerInspectorNSView, coordinator _: ()) {
            nsView.teardown()
        }
    }

    @MainActor
    private final class ServerInspectorNSView: NSView, NSTableViewDataSource, NSTableViewDelegate {
        private enum Tab: String { case overview, processes, containers, activity }
        private enum ProcSort { case cpu, memory, name }

        private var machine: RDMachine.ID
        private var actions: ServerActionHandlers
        private var onClose: () -> Void
        private let store = TamioStore.shared
        private let live = LiveStatusCenter.shared
        private let log = AgentServer.shared.log

        private var tab: Tab = .overview
        private var procSort: ProcSort = .cpu
        private var expandedActivity: Set<AgentActivity.ID> = []
        private var heldSession: MonitorSession?
        private var pollTask: Task<Void, Never>?
        private var cancellables = Set<AnyCancellable>()
        private var sessionCancellables = Set<AnyCancellable>()
        private var showVirtualInterfaces = false

        private let card = NSView()
        private let titleLabel = NSTextField(wrappingLabelWithString: "")
        private let seg = RXMailCategoryPickerView(compact: true, scrollEnabled: true)
        private lazy var tabItems: [RXMailPickerItem] = [
            RXMailPickerItem(
                id: Tab.overview.rawValue,
                title: String(localized: "Overview"),
                systemImage: "gauge.with.dots.needle.67percent",
                tint: RXNativeColor.accent,
                showsTitleWhenUnselected: true
            ),
            RXMailPickerItem(
                id: Tab.processes.rawValue,
                title: String(localized: "Processes"),
                systemImage: "cpu",
                tint: .systemTeal,
                showsTitleWhenUnselected: true
            ),
            RXMailPickerItem(
                id: Tab.containers.rawValue,
                title: String(localized: "Containers"),
                systemImage: "shippingbox",
                tint: .systemPurple,
                showsTitleWhenUnselected: true
            ),
            RXMailPickerItem(
                id: Tab.activity.rawValue,
                title: String(localized: "Activity"),
                systemImage: "sparkles",
                tint: RXNativeColor.warning,
                showsTitleWhenUnselected: true
            ),
        ]
        private let bodyContainer = NSView()
        private let scrollView = NSScrollView()
        private let docView = InspectorFlippedView()
        private let stack = NSStackView()
        private let procScroll = NSScrollView()
        private let procTable = NSTableView()
        private let procHeaderRow = NSStackView()
        private let emptyLabel = NSTextField(wrappingLabelWithString: "")
        private var cachedProcs: [ProcessModel.Row] = []
        private var previousMetricValues: [String: String] = [:]

        private func animateMetric(_ field: NSTextField, key: String, value: String) {
            let scoped = "\(machine.uuidString):\(key)"
            let prev = previousMetricValues[scoped]
            previousMetricValues[scoped] = value
            field.rxAnimateNumericChange(from: prev, to: value)
        }

        init(machine: RDMachine.ID, actions: ServerActionHandlers, onClose: @escaping () -> Void) {
            self.machine = machine
            self.actions = actions
            self.onClose = onClose
            super.init(frame: .zero)
            buildChrome()
            bindGlobal()
            bindSession()
            renderHeader()
            renderTab()
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) { fatalError() }

        func update(machine: RDMachine.ID, actions: ServerActionHandlers, onClose: @escaping () -> Void) {
            self.actions = actions
            self.onClose = onClose
            if self.machine != machine {
                releaseHeldSession()
                pollTask?.cancel(); pollTask = nil
                self.machine = machine
                expandedActivity.removeAll()
                showVirtualInterfaces = false
                bindSession()
                renderHeader()
                renderTab()
            }
        }

        func teardown() {
            pollTask?.cancel(); pollTask = nil
            releaseHeldSession()
            cancellables.removeAll()
            sessionCancellables.removeAll()
        }

        private func releaseHeldSession() {
            heldSession?.releaseDetail()
            heldSession = nil
        }

        override func viewDidChangeEffectiveAppearance() {
            super.viewDidChangeEffectiveAppearance()
            effectiveAppearance.performAsCurrentDrawingAppearance {
                card.layer?.backgroundColor = RXNativeColor.surface.cgColor
                card.layer?.borderColor = RXNativeColor.hairline.cgColor
            }
            renderTab()
        }

        private func buildChrome() {
            card.wantsLayer = true
            card.layer?.cornerRadius = RX.Radius.card
            card.layer?.cornerCurve = .continuous
            card.layer?.borderWidth = 0.75
            effectiveAppearance.performAsCurrentDrawingAppearance {
                card.layer?.backgroundColor = RXNativeColor.surface.cgColor
                card.layer?.borderColor = RXNativeColor.hairline.cgColor
            }
            card.translatesAutoresizingMaskIntoConstraints = false
            addSubview(card)

            titleLabel.font = .systemFont(ofSize: 13, weight: .bold)
            titleLabel.textColor = RXNativeColor.ink

            let closeBtn = NSButton()
            closeBtn.image = NSImage(systemSymbolName: "xmark", accessibilityDescription: String(localized: "Close"))
            closeBtn.isBordered = false
            closeBtn.toolTip = String(localized: "Close (Esc)")
            closeBtn.target = self
            closeBtn.action = #selector(closeTapped)
            closeBtn.setContentHuggingPriority(.required, for: .horizontal)

            let headRow = NSStackView(views: [titleLabel, NSView(), closeBtn])
            headRow.orientation = .horizontal; headRow.alignment = .firstBaseline; headRow.spacing = RX.Space.s2
            headRow.translatesAutoresizingMaskIntoConstraints = false

            seg.configure(items: tabItems, selectedID: tab.rawValue, animated: false)
            seg.onSelect = { [weak self] id in
                self?.selectTab(id)
            }
            seg.translatesAutoresizingMaskIntoConstraints = false

            bodyContainer.translatesAutoresizingMaskIntoConstraints = false

            // Shared scroll stack (Overview / Containers / Activity)
            scrollView.drawsBackground = false; scrollView.hasVerticalScroller = true; scrollView.autohidesScrollers = true; scrollView.borderType = .noBorder
            scrollView.translatesAutoresizingMaskIntoConstraints = false
            docView.translatesAutoresizingMaskIntoConstraints = false
            stack.orientation = .vertical; stack.alignment = .leading; stack.spacing = RX.Space.s3; stack.translatesAutoresizingMaskIntoConstraints = false
            docView.addSubview(stack)
            scrollView.documentView = docView

            // Processes table
            procHeaderRow.orientation = .horizontal; procHeaderRow.alignment = .centerY; procHeaderRow.spacing = 6
            procHeaderRow.translatesAutoresizingMaskIntoConstraints = false
            procHeaderRow.heightAnchor.constraint(equalToConstant: 28).isActive = true
            procHeaderRow.addArrangedSubview(makeSortBtn(String(localized: "Process"), tag: 0))
            procHeaderRow.addArrangedSubview(NSView())
            let cpuBtn = makeSortBtn("CPU%", tag: 1); cpuBtn.widthAnchor.constraint(equalToConstant: 56).isActive = true
            let memBtn = makeSortBtn("Mem", tag: 2); memBtn.widthAnchor.constraint(equalToConstant: 64).isActive = true
            procHeaderRow.addArrangedSubview(cpuBtn)
            procHeaderRow.addArrangedSubview(memBtn)

            let colCmd = NSTableColumn(identifier: .init("cmd")); colCmd.resizingMask = .autoresizingMask
            let colCpu = NSTableColumn(identifier: .init("cpu")); colCpu.width = 56
            let colMem = NSTableColumn(identifier: .init("mem")); colMem.width = 64
            procTable.addTableColumn(colCmd); procTable.addTableColumn(colCpu); procTable.addTableColumn(colMem)
            procTable.headerView = nil
            procTable.backgroundColor = .clear
            procTable.rowHeight = 26
            procTable.dataSource = self
            procTable.delegate = self
            procTable.menu = NSMenu()
            procTable.menu?.delegate = self
            procScroll.documentView = procTable
            procScroll.drawsBackground = false; procScroll.hasVerticalScroller = true; procScroll.autohidesScrollers = true; procScroll.borderType = .noBorder
            procScroll.translatesAutoresizingMaskIntoConstraints = false

            emptyLabel.font = RXNativeFont.body
            emptyLabel.textColor = RXNativeColor.inkSecondary
            emptyLabel.alignment = .center
            emptyLabel.translatesAutoresizingMaskIntoConstraints = false

            bodyContainer.addSubview(scrollView)
            bodyContainer.addSubview(procHeaderRow)
            bodyContainer.addSubview(procScroll)
            bodyContainer.addSubview(emptyLabel)

            card.addSubview(headRow)
            card.addSubview(seg)
            card.addSubview(bodyContainer)

            NSLayoutConstraint.activate([
                card.leadingAnchor.constraint(equalTo: leadingAnchor),
                card.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -RX.Space.s3),
                card.topAnchor.constraint(equalTo: topAnchor, constant: RX.Space.s2),
                card.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -RX.Space.s6),

                headRow.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: RX.Space.s4),
                headRow.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -RX.Space.s4),
                headRow.topAnchor.constraint(equalTo: card.topAnchor, constant: RX.Space.s3),

                seg.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: RX.Space.s4),
                seg.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -RX.Space.s4),
                seg.topAnchor.constraint(equalTo: headRow.bottomAnchor, constant: RX.Space.s2),
                seg.heightAnchor.constraint(equalToConstant: 30),

                bodyContainer.leadingAnchor.constraint(equalTo: card.leadingAnchor),
                bodyContainer.trailingAnchor.constraint(equalTo: card.trailingAnchor),
                bodyContainer.topAnchor.constraint(equalTo: seg.bottomAnchor, constant: RX.Space.s3),
                bodyContainer.bottomAnchor.constraint(equalTo: card.bottomAnchor),

                scrollView.leadingAnchor.constraint(equalTo: bodyContainer.leadingAnchor),
                scrollView.trailingAnchor.constraint(equalTo: bodyContainer.trailingAnchor),
                scrollView.topAnchor.constraint(equalTo: bodyContainer.topAnchor),
                scrollView.bottomAnchor.constraint(equalTo: bodyContainer.bottomAnchor),
                docView.leadingAnchor.constraint(equalTo: scrollView.contentView.leadingAnchor),
                docView.trailingAnchor.constraint(equalTo: scrollView.contentView.trailingAnchor),
                docView.topAnchor.constraint(equalTo: scrollView.contentView.topAnchor),
                docView.widthAnchor.constraint(equalTo: scrollView.contentView.widthAnchor),
                stack.leadingAnchor.constraint(equalTo: docView.leadingAnchor, constant: RX.Space.s4),
                stack.trailingAnchor.constraint(equalTo: docView.trailingAnchor, constant: -RX.Space.s4),
                stack.topAnchor.constraint(equalTo: docView.topAnchor),
                stack.bottomAnchor.constraint(equalTo: docView.bottomAnchor, constant: -RX.Space.s4),

                procHeaderRow.leadingAnchor.constraint(equalTo: bodyContainer.leadingAnchor, constant: RX.Space.s4),
                procHeaderRow.trailingAnchor.constraint(equalTo: bodyContainer.trailingAnchor, constant: -RX.Space.s4),
                procHeaderRow.topAnchor.constraint(equalTo: bodyContainer.topAnchor),

                procScroll.leadingAnchor.constraint(equalTo: bodyContainer.leadingAnchor),
                procScroll.trailingAnchor.constraint(equalTo: bodyContainer.trailingAnchor),
                procScroll.topAnchor.constraint(equalTo: procHeaderRow.bottomAnchor),
                procScroll.bottomAnchor.constraint(equalTo: bodyContainer.bottomAnchor),

                emptyLabel.leadingAnchor.constraint(equalTo: bodyContainer.leadingAnchor, constant: RX.Space.s4),
                emptyLabel.trailingAnchor.constraint(equalTo: bodyContainer.trailingAnchor, constant: -RX.Space.s4),
                emptyLabel.centerYAnchor.constraint(equalTo: bodyContainer.centerYAnchor),
            ])
        }

        private func makeSortBtn(_ title: String, tag: Int) -> NSButton {
            let b = NSButton(title: title, target: self, action: #selector(sortClicked(_:)))
            b.tag = tag; b.isBordered = false; b.font = .systemFont(ofSize: 11, weight: .medium); b.contentTintColor = RXNativeColor.inkSecondary
            b.alignment = tag == 0 ? .left : .right
            return b
        }

        private func bindGlobal() {
            store.objectWillChange.receive(on: RunLoop.main).sink { [weak self] _ in
                DispatchQueue.main.async { self?.renderHeader(); if self?.tab == .overview { self?.renderTab() } }
            }.store(in: &cancellables)
            live.objectWillChange.receive(on: RunLoop.main).sink { [weak self] _ in
                DispatchQueue.main.async { self?.bindSession(); self?.renderTab() }
            }.store(in: &cancellables)
            log.objectWillChange.receive(on: RunLoop.main).sink { [weak self] _ in
                DispatchQueue.main.async { if self?.tab == .activity { self?.renderTab() } }
            }.store(in: &cancellables)
        }

        private func bindSession() {
            sessionCancellables.removeAll()
            let next = live.session(for: machine)
            if heldSession?.id != next?.id {
                releaseHeldSession()
                if let next {
                    next.holdDetail()
                    heldSession = next
                }
            }
            guard let next else { return }
            next.$lastUpdate.combineLatest(next.$phase)
                .receive(on: RunLoop.main)
                .sink { [weak self] _, _ in
                    if self?.tab == .overview { self?.renderTab() }
                }
                .store(in: &sessionCancellables)
            ProcessModel.of(machine).objectWillChange.receive(on: RunLoop.main).sink { [weak self] _ in
                DispatchQueue.main.async { if self?.tab == .processes { self?.renderTab() } }
            }.store(in: &sessionCancellables)
            ContainerModel.of(machine).objectWillChange.receive(on: RunLoop.main).sink { [weak self] _ in
                DispatchQueue.main.async { if self?.tab == .containers { self?.renderTab() } }
            }.store(in: &sessionCancellables)
        }

        private func renderHeader() {
            let read = store.machineGroup[machine]
            let flag = read.countryFlag.map { "\($0) " } ?? ""
            let name = store.machineRedacted == .all ? "••••••" : read.name.uppercased()
            titleLabel.stringValue = flag + name
        }

        private func startPollingIfNeeded() {
            pollTask?.cancel(); pollTask = nil
            guard let session = live.session(for: machine) else { return }
            if tab == .processes {
                let model = ProcessModel.of(machine)
                pollTask = Task { @MainActor in
                    while !Task.isCancelled {
                        await model.refresh(session)
                        try? await Task.sleep(nanoseconds: 3 * NSEC_PER_SEC)
                    }
                }
            } else if tab == .containers {
                let model = ContainerModel.of(machine)
                pollTask = Task { @MainActor in
                    while !Task.isCancelled {
                        await model.refresh(session)
                        try? await Task.sleep(nanoseconds: 5 * NSEC_PER_SEC)
                    }
                }
            }
        }

        private func clearStack() {
            for sub in stack.arrangedSubviews { stack.removeArrangedSubview(sub); sub.removeFromSuperview() }
        }

        private func renderTab() {
            scrollView.isHidden = true
            procHeaderRow.isHidden = true
            procScroll.isHidden = true
            emptyLabel.isHidden = true

            if tab == .activity {
                renderActivity()
                return
            }
            guard let session = live.session(for: machine) else {
                emptyLabel.stringValue = String(localized: "No live status\nAdd a password or key to this server to see it.")
                emptyLabel.isHidden = false
                return
            }

            switch tab {
            case .overview:
                renderOverview(session: session)
            case .processes:
                renderProcesses()
            case .containers:
                renderContainers(session: session)
            case .activity:
                break
            }
        }

        private func renderOverview(session: MonitorSession) {
            scrollView.isHidden = false
            clearStack()
            let status = session.status
            let read = store.machineGroup[machine]

            if !status.system.releaseName.isEmpty {
                let osRow = NSStackView(); osRow.orientation = .horizontal; osRow.alignment = .centerY; osRow.spacing = 8
                if let img = OSLogo.platformImage(for: status.system.releaseName) {
                    let tint = OSLogo.platformTintColor(for: status.system.releaseName)
                    let badge = NSView()
                    badge.wantsLayer = true
                    badge.layer?.cornerRadius = 6
                    badge.layer?.cornerCurve = .continuous
                    badge.layer?.backgroundColor = tint.withAlphaComponent(0.14).cgColor
                    badge.layer?.borderWidth = 0.5
                    badge.layer?.borderColor = tint.withAlphaComponent(0.24).cgColor
                    badge.translatesAutoresizingMaskIntoConstraints = false
                    let iv = NSImageView(image: img)
                    iv.imageScaling = .scaleProportionallyUpOrDown
                    iv.contentTintColor = tint
                    iv.translatesAutoresizingMaskIntoConstraints = false
                    badge.addSubview(iv)
                    badge.toolTip = status.system.releaseName
                    NSLayoutConstraint.activate([
                        badge.widthAnchor.constraint(equalToConstant: 24),
                        badge.heightAnchor.constraint(equalToConstant: 24),
                        iv.widthAnchor.constraint(equalToConstant: 14),
                        iv.heightAnchor.constraint(equalToConstant: 14),
                        iv.centerXAnchor.constraint(equalTo: badge.centerXAnchor),
                        iv.centerYAnchor.constraint(equalTo: badge.centerYAnchor),
                    ])
                    osRow.addArrangedSubview(badge)
                }
                var text = status.system.releaseName
                if status.system.uptimeSec > 0 { text += " · \(String(localized: "up \(RXFormat.duration(status.system.uptimeSec))"))" }
                let lbl = NSTextField(wrappingLabelWithString: text); lbl.font = RXNativeFont.help; lbl.textColor = RXNativeColor.inkSecondary; lbl.isSelectable = true
                osRow.addArrangedSubview(lbl)
                addToStack(osRow)
            }

            if let notesCard = makeNotesAndRenewalCard(read) { addToStack(notesCard) }
            addToStack(makeCPUCard(status, history: session.history.cpu))
            addToStack(makeMemoryCard(status))
            addToStack(makeNetworkCard(status))
            for disk in status.fileSystem.elements {
                let io = (status.diskIO.devices.count == 1 && disk.mountPoint == "/") ? status.diskIO.devices.first : nil
                addToStack(makeDiskCard(disk, io: io))
            }
            if !status.hasData {
                let wait = NSTextField(labelWithString: String(localized: "Connecting…"))
                wait.font = RXNativeFont.body; wait.textColor = RXNativeColor.inkSecondary
                addToStack(wait)
            }
        }

        private func makeBox(_ views: [NSView]) -> NSView {
            let box = NSView()
            box.wantsLayer = true
            box.layer?.cornerRadius = 12
            box.layer?.cornerCurve = .continuous
            box.layer?.backgroundColor = RXNativeColor.surfaceSunken.cgColor
            let inner = NSStackView(views: views)
            inner.orientation = .vertical; inner.alignment = .leading; inner.spacing = RX.Space.s2
            inner.translatesAutoresizingMaskIntoConstraints = false
            box.addSubview(inner)
            for v in views { v.widthAnchor.constraint(equalTo: inner.widthAnchor).isActive = true }
            NSLayoutConstraint.activate([
                inner.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: RX.Space.s3),
                inner.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -RX.Space.s3),
                inner.topAnchor.constraint(equalTo: box.topAnchor, constant: RX.Space.s3),
                inner.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -RX.Space.s3),
            ])
            return box
        }

        private func makeFact(_ label: String, _ value: String, unit: String = "", dot: NSColor? = nil, metricKey: String? = nil) -> NSView {
            let capRow = NSStackView(); capRow.orientation = .horizontal; capRow.alignment = .centerY; capRow.spacing = 4
            if let dot {
                let d = NSView(); d.wantsLayer = true; d.layer?.cornerRadius = 1.5; d.layer?.backgroundColor = dot.cgColor
                d.translatesAutoresizingMaskIntoConstraints = false
                NSLayoutConstraint.activate([d.widthAnchor.constraint(equalToConstant: 3), d.heightAnchor.constraint(equalToConstant: 9)])
                capRow.addArrangedSubview(d)
            }
            let cap = NSTextField(labelWithString: label.uppercased()); cap.font = .systemFont(ofSize: 10, weight: .medium); cap.textColor = RXNativeColor.inkSecondary
            capRow.addArrangedSubview(cap)
            let v = NSTextField(labelWithString: value); v.font = .monospacedDigitSystemFont(ofSize: 13.5, weight: .bold); v.textColor = RXNativeColor.ink
            if let metricKey { animateMetric(v, key: metricKey, value: value) }
            let vRow = NSStackView(views: [v]); vRow.orientation = .horizontal; vRow.alignment = .firstBaseline; vRow.spacing = 2
            if !unit.isEmpty {
                let u = NSTextField(labelWithString: unit); u.font = .systemFont(ofSize: 10, weight: .medium); u.textColor = RXNativeColor.inkSecondary
                vRow.addArrangedSubview(u)
            }
            let s = NSStackView(views: [capRow, vRow]); s.orientation = .vertical; s.alignment = .leading; s.spacing = 2
            return s
        }

        private func makeNotesAndRenewalCard(_ read: RDMachine) -> NSView? {
            let showNotes = store.showServerNotes && !read.trimmedComment.isEmpty
            let showRenewal = store.showRenewalReminder && read.renewalEnabled && read.renewalDate != nil
            guard showNotes || showRenewal else { return nil }
            var views: [NSView] = []
            if showRenewal, let date = read.renewalDate, let badge = read.renewalBadgeText(), let urgency = read.renewalUrgency() {
                let tint: NSColor = switch urgency { case .expired: RXNativeColor.danger; case .urgent: .systemOrange; case .soon: .systemYellow; case .normal: RXNativeColor.inkSecondary }
                let text = NSTextField(labelWithString: badge + (read.formattedRenewalPrice.isEmpty ? "" : " · \(read.formattedRenewalPrice)"))
                text.font = RXNativeFont.bodyStrong; text.textColor = urgency == .soon ? .systemOrange : tint
                let sub = NSTextField(labelWithString: date.formatted(date: .abbreviated, time: .omitted))
                sub.font = RXNativeFont.help; sub.textColor = RXNativeColor.inkSecondary
                let ts = NSStackView(views: [text, sub]); ts.orientation = .vertical; ts.alignment = .leading; ts.spacing = 2
                let row = NSStackView(views: [ts, NSView()]); row.orientation = .horizontal; row.alignment = .centerY
                if read.renewalCycle != .custom {
                    let btn = NSButton(title: String(localized: "Renewed"), target: self, action: #selector(renewedTapped))
                    btn.bezelStyle = .rounded; btn.controlSize = .small
                    row.addArrangedSubview(btn)
                }
                views.append(row)
            }
            if showNotes {
                if !views.isEmpty { views.append(RXNativeHairlineView()) }
                let cap = NSTextField(labelWithString: String(localized: "Notes").uppercased()); cap.font = .systemFont(ofSize: 10, weight: .medium); cap.textColor = RXNativeColor.inkSecondary
                let body = NSTextField(wrappingLabelWithString: read.trimmedComment); body.font = RXNativeFont.body; body.textColor = RXNativeColor.ink; body.isSelectable = true
                views.append(cap); views.append(body)
            }
            return makeBox(views)
        }

        private func makeCPUCard(_ status: ServerStatus, history: [Double]) -> NSView {
            let s = status.processor.summary
            let bigText = RXFormat.percent(Double(s.sumUsed))
            let big = NSTextField(labelWithString: bigText); big.font = .monospacedDigitSystemFont(ofSize: 30, weight: .semibold)
            animateMetric(big, key: "cpu.total", value: bigText)
            let pct = NSTextField(labelWithString: "%"); pct.font = .systemFont(ofSize: 12); pct.textColor = RXNativeColor.inkSecondary
            let bigRow = NSStackView(views: [big, pct]); bigRow.orientation = .horizontal; bigRow.alignment = .firstBaseline; bigRow.spacing = 2
            bigRow.widthAnchor.constraint(equalToConstant: 78).isActive = true
            let top = NSStackView(views: [
                bigRow,
                makeFact("Sys", RXFormat.percent(Double(s.sumSystem)), unit: "%", dot: RXNativeColor.danger, metricKey: "cpu.sys"),
                makeFact("User", RXFormat.percent(Double(s.sumUser)), unit: "%", dot: RXNativeColor.success, metricKey: "cpu.user"),
                makeFact("IO wait", RXFormat.percent(Double(s.sumIOWait)), unit: "%", dot: .systemPurple, metricKey: "cpu.io"),
                makeFact("Nice", RXFormat.percent(Double(s.sumNice)), unit: "%", dot: .systemYellow, metricKey: "cpu.nice"),
            ])
            top.orientation = .horizontal; top.alignment = .top; top.distribution = .fill; top.spacing = 6
            let pills = InspectorHistoryPillsNSView(values: history)
            let bottom = NSStackView(views: [
                makeFact(String(localized: "Cores"), "\(status.cores)", metricKey: "cpu.cores"),
                makeFact(String(localized: "Idle"), RXFormat.percent(max(0, 100 - Double(s.sumUsed))), unit: "%", metricKey: "cpu.idle"),
                makeFact(String(localized: "Uptime"), RXFormat.duration(status.system.uptimeSec)),
                makeFact(String(localized: "Load"), String(format: "%.2f", Double(status.system.load1)), metricKey: "cpu.load"),
            ])
            bottom.orientation = .horizontal; bottom.distribution = .fillEqually
            return makeBox([top, pills, bottom])
        }

        private func makeMemoryCard(_ status: ServerStatus) -> NSView {
            let m = status.memory
            let free = RXFormat.bytes(m.memFree * 1000)
            let used = RXFormat.bytes(status.memoryUsedKB * 1000)
            let cache = RXFormat.bytes(status.memoryCacheKB * 1000)
            let ring = InspectorRingNSView(fraction: status.memoryUsedPercent / 100, cache: m.memTotal > 0 ? status.memoryCacheKB / m.memTotal : 0)
            let row = NSStackView(views: [
                makeFact(String(localized: "Free"), free.value, unit: free.unit, metricKey: "mem.free"),
                makeFact(String(localized: "Used"), used.value, unit: used.unit, dot: RXNativeColor.success, metricKey: "mem.used"),
                makeFact(String(localized: "Cache"), cache.value, unit: cache.unit, dot: RXNativeColor.inkTertiary, metricKey: "mem.cache"),
                ring,
            ])
            row.orientation = .horizontal; row.alignment = .centerY; row.spacing = 8
            var views: [NSView] = [row]
            if m.swapTotal > 0 {
                let swUsed = max(0, m.swapTotal - m.swapFree)
                let sw = RXFormat.bytes(swUsed * 1000)
                let fact = makeFact(String(localized: "Swap"), sw.value, unit: "\(sw.unit) of \(RXFormat.bytesString(m.swapTotal * 1000))", metricKey: "mem.swap")
                let bar = InspectorMiniBarNSView(fraction: swUsed / m.swapTotal)
                bar.widthAnchor.constraint(equalToConstant: 110).isActive = true
                let sr = NSStackView(views: [fact, NSView(), bar]); sr.orientation = .horizontal; sr.alignment = .centerY
                views.append(sr)
            }
            return makeBox(views)
        }

        private func makeNetworkCard(_ status: ServerStatus) -> NSView {
            let physical = status.network.elements.filter { !NetworkFilter.isVirtual($0.device) }
            let virtual = status.network.elements.filter { NetworkFilter.isVirtual($0.device) }
            func trafficLine(_ elems: [ServerStatus.NetworkInfo.NetworkInfoElement], prefix: String) -> NSView {
                let up = Double(elems.map(\.txBytesPerSec).reduce(0, +))
                let dn = Double(elems.map(\.rxBytesPerSec).reduce(0, +))
                let upT = Double(elems.map(\.txBytesTotal).reduce(0, +))
                let dnT = Double(elems.map(\.rxBytesTotal).reduce(0, +))
                let ring = InspectorShareRingNSView(up: upT, down: dnT)
                let r = NSStackView(views: [
                    makeFact("↑/s", RXFormat.rate(up).value, unit: RXFormat.rate(up).unit, metricKey: "net.\(prefix).upRate"),
                    makeFact("↓/s", RXFormat.rate(dn).value, unit: RXFormat.rate(dn).unit, metricKey: "net.\(prefix).dnRate"),
                    makeFact("↑", RXFormat.bytes(upT).value, unit: RXFormat.bytes(upT).unit, dot: .systemOrange, metricKey: "net.\(prefix).upTotal"),
                    makeFact("↓", RXFormat.bytes(dnT).value, unit: RXFormat.bytes(dnT).unit, dot: RXNativeColor.success, metricKey: "net.\(prefix).dnTotal"),
                    ring,
                ])
                r.orientation = .horizontal; r.alignment = .centerY; r.spacing = 6
                return r
            }
            var views: [NSView] = []
            // Skip duplicate aggregate row when only one physical interface exists.
            if physical.count > 1 {
                views.append(trafficLine(physical, prefix: "all"))
            }
            for (index, el) in physical.enumerated() {
                if !views.isEmpty || index > 0 {
                    views.append(RXNativeHairlineView())
                }
                let name = NSTextField(labelWithString: el.device); name.font = RXNativeFont.mono
                let addr = NSTextField(labelWithString: status.addresses[el.device] ?? ""); addr.font = RXNativeFont.mono; addr.textColor = RXNativeColor.inkSecondary; addr.isSelectable = true
                let hr = NSStackView(views: [name, NSView(), addr]); hr.orientation = .horizontal
                views.append(hr)
                views.append(trafficLine([el], prefix: el.device))
            }
            if !virtual.isEmpty {
                let toggle = NSButton(title: "\(showVirtualInterfaces ? "▾" : "▸") Virtual Interfaces (\(virtual.count))", target: self, action: #selector(toggleVirtual))
                toggle.isBordered = false; toggle.font = .systemFont(ofSize: 10.5, weight: .semibold); toggle.contentTintColor = RXNativeColor.inkSecondary
                views.append(toggle)
                if showVirtualInterfaces {
                    for el in virtual {
                        let lbl = NSTextField(labelWithString: "\(el.device)   ↑ \(RXFormat.rateString(Double(el.txBytesPerSec)))  ↓ \(RXFormat.rateString(Double(el.rxBytesPerSec)))")
                        lbl.font = RXNativeFont.mono; lbl.textColor = RXNativeColor.inkSecondary
                        views.append(lbl)
                    }
                }
            }
            return makeBox(views)
        }

        private func makeDiskCard(_ disk: ServerStatus.FileSystemInfo.FileSystemInfoElement, io: ServerStatus.DiskIOInfo.Device?) -> NSView {
            let mount = NSTextField(labelWithString: disk.mountPoint); mount.font = .monospacedSystemFont(ofSize: 13.5, weight: .bold)
            let usageText = "\(disk.used) / \(disk.size)"
            let usage = NSTextField(labelWithString: usageText); usage.font = .monospacedDigitSystemFont(ofSize: 12.5, weight: .bold)
            animateMetric(usage, key: "disk.\(disk.mountPoint).usage", value: usageText)
            let freeText = "\(Int(disk.percent))% used · \(disk.free) free"
            let free = NSTextField(labelWithString: freeText); free.font = .systemFont(ofSize: 10); free.textColor = RXNativeColor.inkSecondary
            animateMetric(free, key: "disk.\(disk.mountPoint).free", value: freeText)
            let right = NSStackView(views: [usage, free]); right.orientation = .vertical; right.alignment = .trailing; right.spacing = 2
            let pill = InspectorFillPillNSView(fraction: Double(disk.percent) / 100)
            let top = NSStackView(views: [mount, NSView(), right, pill]); top.orientation = .horizontal; top.alignment = .centerY; top.spacing = 8
            var views: [NSView] = [top]
            if let io {
                let rText = String(format: "R  %@/s · %@ · %d IOPS · %.1f ms", RXFormat.bytesString(Double(io.readBytesPerSec)), RXFormat.bytesString(Double(io.readBytesTotal)), io.readOpsPerSec, io.readWaitMs)
                let wText = String(format: "W  %@/s · %@ · %d IOPS · %.1f ms", RXFormat.bytesString(Double(io.writeBytesPerSec)), RXFormat.bytesString(Double(io.writeBytesTotal)), io.writeOpsPerSec, io.writeWaitMs)
                let r = NSTextField(labelWithString: rText)
                let w = NSTextField(labelWithString: wText)
                r.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular); r.textColor = RXNativeColor.inkSecondary
                w.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular); w.textColor = RXNativeColor.inkSecondary
                animateMetric(r, key: "disk.\(disk.mountPoint).r", value: rText)
                animateMetric(w, key: "disk.\(disk.mountPoint).w", value: wText)
                views.append(r); views.append(w)
            }
            return makeBox(views)
        }

        private func renderProcesses() {
            let model = ProcessModel.of(machine)
            if !model.loaded {
                emptyLabel.stringValue = String(localized: "Loading processes…")
                emptyLabel.isHidden = false
                return
            }
            procHeaderRow.isHidden = false
            procScroll.isHidden = false
            switch procSort {
            case .cpu: cachedProcs = model.rows.sorted { $0.cpu > $1.cpu }
            case .memory: cachedProcs = model.rows.sorted { $0.rssKB > $1.rssKB }
            case .name: cachedProcs = model.rows.sorted { $0.command.localizedStandardCompare($1.command) == .orderedAscending }
            }
            procTable.reloadData()
        }

        private func renderContainers(session: MonitorSession) {
            let model = ContainerModel.of(machine)
            if !model.loaded {
                emptyLabel.stringValue = String(localized: "Loading containers…")
                emptyLabel.isHidden = false
                return
            }
            if let problem = model.problem {
                emptyLabel.stringValue = problem
                emptyLabel.isHidden = false
                return
            }
            scrollView.isHidden = false
            clearStack()
            for container in model.containers {
                let name = NSTextField(labelWithString: container.name); name.font = RXNativeFont.bodyStrong
                let status = NSTextField(labelWithString: container.status); status.font = .systemFont(ofSize: 11)
                status.textColor = container.running && !container.unhealthy ? RXNativeColor.inkSecondary : RXNativeColor.danger
                let more = NSButton()
                more.image = NSImage(systemSymbolName: "ellipsis", accessibilityDescription: String(localized: "Actions"))
                more.isBordered = false
                more.target = self
                more.action = #selector(containerMenuClicked(_:))
                more.identifier = .init(container.id)
                let head = NSStackView(views: [name, NSView(), status, more]); head.orientation = .horizontal; head.alignment = .centerY
                let metrics = NSTextField(labelWithString: "CPU \(container.cpu.isEmpty ? "—" : container.cpu)  ·  Mem \(container.memory.components(separatedBy: " / ").first ?? "—")  ·  IO \(container.blockIO.isEmpty ? "—" : container.blockIO)")
                metrics.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular); metrics.textColor = RXNativeColor.inkSecondary
                _ = session
                addToStack(makeBox([head, metrics]))
            }
        }

        private func renderActivity() {
            let entries = Array(log.entries(for: machine).reversed())
            if entries.isEmpty {
                emptyLabel.stringValue = String(localized: "No agent activity\nWhat agents run or change here, through Tamio or reported by them, shows here.")
                emptyLabel.isHidden = false
                return
            }
            scrollView.isHidden = false
            clearStack()
            for entry in entries {
                let isExp = expandedActivity.contains(entry.id)
                let title = NSTextField(wrappingLabelWithString: entry.summary); title.font = RXNativeFont.bodyStrong
                let when = NSTextField(labelWithString: RXFormat.relative(entry.date)); when.font = RXNativeFont.help; when.textColor = RXNativeColor.inkSecondary
                when.setContentHuggingPriority(.required, for: .horizontal)
                let head = NSStackView(views: [title, NSView(), when]); head.orientation = .horizontal; head.alignment = .top
                let metaText = [entry.client, entry.device, entry.outcome].filter { !$0.isEmpty }.joined(separator: " · ")
                let meta = NSTextField(wrappingLabelWithString: metaText); meta.font = RXNativeFont.help
                meta.textColor = entry.outcome.hasPrefix("declined") ? RXNativeColor.warning : RXNativeColor.inkSecondary
                var views: [NSView] = [head, meta]
                if !entry.detail.isEmpty {
                    let lines = entry.detail.split(separator: "\n").count
                    if isExp || lines <= 3 {
                        let detail = NSTextField(wrappingLabelWithString: entry.detail); detail.font = RXNativeFont.mono; detail.isSelectable = true
                        views.append(detail)
                    } else {
                        let more = NSTextField(labelWithString: "▸ \(String(localized: "Show \(lines) lines"))")
                        more.font = RXNativeFont.help; more.textColor = RXNativeColor.accent
                        views.append(more)
                    }
                }
                let card = makeBox(views)
                let click = NSClickGestureRecognizer(target: self, action: #selector(activityBoxClicked(_:)))
                card.identifier = .init(entry.id.uuidString)
                card.addGestureRecognizer(click)
                addToStack(card)
            }
        }

        private func addToStack(_ view: NSView) {
            stack.addArrangedSubview(view)
            view.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }

        // MARK: NSTableViewDataSource / Delegate

        func numberOfRows(in _: NSTableView) -> Int { cachedProcs.count }

        func tableView(_: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
            guard cachedProcs.indices.contains(row), let id = tableColumn?.identifier.rawValue else { return nil }
            let item = cachedProcs[row]
            let tf = NSTextField(labelWithString: "")
            tf.lineBreakMode = .byTruncatingTail
            switch id {
            case "cmd": tf.stringValue = item.command; tf.font = RXNativeFont.mono; tf.toolTip = item.command
            case "cpu": tf.stringValue = String(format: "%.1f", item.cpu); tf.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular); tf.alignment = .right
            default: tf.stringValue = RXFormat.bytesString(item.rssKB * 1024); tf.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular); tf.alignment = .right
            }
            return tf
        }

        // MARK: Actions

        @objc private func closeTapped() { onClose() }
        private func selectTab(_ id: String) {
            guard let next = Tab(rawValue: id), next != tab else { return }
            tab = next
            seg.configure(items: tabItems, selectedID: next.rawValue, animated: true)
            startPollingIfNeeded()
            renderTab()
        }

        @objc private func sortClicked(_ sender: NSButton) {
            procSort = sender.tag == 0 ? .name : (sender.tag == 1 ? .cpu : .memory)
            renderProcesses()
        }

        @objc private func toggleVirtual() { showVirtualInterfaces.toggle(); renderTab() }

        @objc private func renewedTapped() {
            var updated = store.machineGroup[machine]
            updated.advanceRenewalCycle()
            store.machineGroup.insert(updated)
        }

        @objc private func activityBoxClicked(_ sender: NSClickGestureRecognizer) {
            guard let raw = sender.view?.identifier?.rawValue, let id = UUID(uuidString: raw) else { return }
            if expandedActivity.contains(id) { expandedActivity.remove(id) } else { expandedActivity.insert(id) }
            renderActivity()
        }

        @objc private func containerMenuClicked(_ sender: NSButton) {
            guard let cid = sender.identifier?.rawValue,
                  let container = ContainerModel.of(machine).containers.first(where: { $0.id == cid }),
                  let session = live.session(for: machine)
            else { return }
            let menu = NSMenu()
            func add(_ title: String, enabled: Bool = true, _ action: @escaping () -> Void) {
                let it = InspectorMenuAction(title: title, handler: action); it.isEnabled = enabled; menu.addItem(it)
            }
            if container.running {
                add(String(localized: "Restart")) { Task { _ = await session.run("docker restart \(container.name) 2>&1", timeout: 60); await ContainerModel.of(self.machine).refresh(session) } }
                add(String(localized: "Stop")) { Task { _ = await session.run("docker stop \(container.name) 2>&1", timeout: 60); await ContainerModel.of(self.machine).refresh(session) } }
            } else {
                add(String(localized: "Start")) { Task { _ = await session.run("docker start \(container.name) 2>&1", timeout: 60); await ContainerModel.of(self.machine).refresh(session) } }
            }
            menu.addItem(.separator())
            add(String(localized: "Logs")) { self.actions.openTerminalRunning(self.machine, "docker logs -f --tail 200 \(container.name)") }
            add(String(localized: "Shell"), enabled: container.running) { self.actions.openTerminalRunning(self.machine, "docker exec -it \(container.name) sh -c 'command -v bash >/dev/null && exec bash || exec sh'") }
            add(String(localized: "Copy ID")) { self.actions.copy(container.id) }
            menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.height), in: sender)
        }
    }

    extension ServerInspectorNSView: NSMenuDelegate {
        func menuNeedsUpdate(_ menu: NSMenu) {
            menu.removeAllItems()
            let row = procTable.clickedRow
            guard cachedProcs.indices.contains(row), let session = live.session(for: machine) else { return }
            let item = cachedProcs[row]
            menu.addItem(InspectorMenuAction(title: String(localized: "Copy PID")) { [weak self] in self?.actions.copy("\(item.pid)") })
            menu.addItem(.separator())
            for sig in ["TERM", "KILL"] {
                let title = sig == "KILL" ? String(localized: "Kill -9…") : String(localized: "Kill…")
                menu.addItem(InspectorMenuAction(title: title) { [weak self] in
                    guard let self else { return }
                    self.actions.confirm(String(localized: "Send SIG\(sig) to \(item.pid)?"), item.command, sig == "KILL" ? String(localized: "Kill -9") : String(localized: "Kill"), true) { ok in
                        guard ok else { return }
                        Task { _ = await session.run("kill -\(sig) \(item.pid) 2>&1"); await ProcessModel.of(self.machine).refresh(session) }
                    }
                })
            }
        }
    }

    private final class InspectorFlippedView: NSView { override var isFlipped: Bool { true } }

    private final class InspectorMenuAction: NSMenuItem {
        private let handler: () -> Void
        init(title: String, handler: @escaping () -> Void) {
            self.handler = handler
            super.init(title: title, action: #selector(fire), keyEquivalent: "")
            target = self
        }
        @available(*, unavailable) required init(coder _: NSCoder) { fatalError() }
        @objc private func fire() { handler() }
    }

    private final class InspectorHistoryPillsNSView: NSView {
        private let values: [Double]
        override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: 22) }
        init(values: [Double]) { self.values = values; super.init(frame: .zero); wantsLayer = true }
        @available(*, unavailable) required init?(coder _: NSCoder) { fatalError() }
        override func draw(_: NSRect) {
            guard let ctx = NSGraphicsContext.current?.cgContext, bounds.width > 8 else { return }
            effectiveAppearance.performAsCurrentDrawingAppearance {
                let count = max(1, Int(bounds.width / 7))
                let shown = Array(values.suffix(count))
                for i in 0 ..< count {
                    let offset = i - (count - shown.count)
                    let val = offset >= 0 ? shown[offset] : 0
                    let h = 6 + CGFloat(min(val, 100)) / 100 * 14
                    let rect = CGRect(x: CGFloat(i) * 7, y: 0, width: 4, height: h)
                    let color = (offset >= 0 && val > 1) ? RXNativeColor.usage(val, base: RXNativeColor.success) : RXNativeColor.hairline
                    ctx.setFillColor(color.cgColor)
                    ctx.addPath(CGPath(roundedRect: rect, cornerWidth: 2, cornerHeight: 2, transform: nil))
                    ctx.fillPath()
                }
            }
        }
    }

    private final class InspectorRingNSView: NSView {
        private let fraction: Double; private let cache: Double
        init(fraction: Double, cache: Double) { self.fraction = fraction; self.cache = cache; super.init(frame: .zero); wantsLayer = true; NSLayoutConstraint.activate([widthAnchor.constraint(equalToConstant: 36), heightAnchor.constraint(equalToConstant: 36)]) }
        @available(*, unavailable) required init?(coder _: NSCoder) { fatalError() }
        override func draw(_: NSRect) {
            guard let ctx = NSGraphicsContext.current?.cgContext else { return }
            effectiveAppearance.performAsCurrentDrawingAppearance {
                let c = CGPoint(x: bounds.midX, y: bounds.midY); let r = min(bounds.width, bounds.height) * 0.5 - 3
                ctx.setLineWidth(4.5); ctx.setStrokeColor(RXNativeColor.hairline.cgColor)
                ctx.addArc(center: c, radius: r, startAngle: 0, endAngle: .pi * 2, clockwise: false); ctx.strokePath()
                if cache > 0.005 {
                    ctx.setStrokeColor(RXNativeColor.inkTertiary.cgColor)
                    ctx.addArc(center: c, radius: r, startAngle: .pi / 2, endAngle: .pi / 2 - .pi * 2 * CGFloat(min(1, fraction + cache)), clockwise: true); ctx.strokePath()
                }
                if fraction > 0.005 {
                    ctx.setStrokeColor(RXNativeColor.usage(fraction * 100, base: RXNativeColor.success).cgColor)
                    ctx.addArc(center: c, radius: r, startAngle: .pi / 2, endAngle: .pi / 2 - .pi * 2 * CGFloat(min(1, fraction)), clockwise: true); ctx.strokePath()
                }
            }
        }
    }

    private final class InspectorShareRingNSView: NSView {
        private let up: Double; private let down: Double
        init(up: Double, down: Double) { self.up = up; self.down = down; super.init(frame: .zero); wantsLayer = true; NSLayoutConstraint.activate([widthAnchor.constraint(equalToConstant: 32), heightAnchor.constraint(equalToConstant: 32)]) }
        @available(*, unavailable) required init?(coder _: NSCoder) { fatalError() }
        override func draw(_: NSRect) {
            guard let ctx = NSGraphicsContext.current?.cgContext else { return }
            effectiveAppearance.performAsCurrentDrawingAppearance {
                let c = CGPoint(x: bounds.midX, y: bounds.midY); let r = min(bounds.width, bounds.height) * 0.5 - 3
                ctx.setLineWidth(4.5); ctx.setStrokeColor(RXNativeColor.hairline.cgColor)
                ctx.addArc(center: c, radius: r, startAngle: 0, endAngle: .pi * 2, clockwise: false); ctx.strokePath()
                let total = up + down
                guard total > 0 else { return }
                let split = .pi / 2 - .pi * 2 * CGFloat(up / total)
                ctx.setStrokeColor(NSColor.systemOrange.cgColor)
                ctx.addArc(center: c, radius: r, startAngle: .pi / 2, endAngle: split, clockwise: true); ctx.strokePath()
                ctx.setStrokeColor(RXNativeColor.success.cgColor)
                ctx.addArc(center: c, radius: r, startAngle: split, endAngle: .pi / 2 - .pi * 2, clockwise: true); ctx.strokePath()
            }
        }
    }

    private final class InspectorFillPillNSView: NSView {
        private let fraction: Double
        init(fraction: Double) { self.fraction = min(max(fraction, 0), 1); super.init(frame: .zero); wantsLayer = true; NSLayoutConstraint.activate([widthAnchor.constraint(equalToConstant: 14), heightAnchor.constraint(equalToConstant: 34)]) }
        @available(*, unavailable) required init?(coder _: NSCoder) { fatalError() }
        override func draw(_: NSRect) {
            guard let ctx = NSGraphicsContext.current?.cgContext else { return }
            effectiveAppearance.performAsCurrentDrawingAppearance {
                ctx.setFillColor(RXNativeColor.hairline.cgColor)
                ctx.addPath(CGPath(roundedRect: bounds, cornerWidth: 4, cornerHeight: 4, transform: nil)); ctx.fillPath()
                let h = max(3, bounds.height * CGFloat(fraction))
                ctx.setFillColor(RXNativeColor.usage(fraction * 100, base: RXNativeColor.success).cgColor)
                ctx.addPath(CGPath(roundedRect: CGRect(x: 0, y: 0, width: bounds.width, height: h), cornerWidth: 4, cornerHeight: 4, transform: nil)); ctx.fillPath()
            }
        }
    }

    private final class InspectorMiniBarNSView: NSView {
        private let fraction: Double
        override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: 6) }
        init(fraction: Double) { self.fraction = min(max(fraction, 0), 1); super.init(frame: .zero); wantsLayer = true }
        @available(*, unavailable) required init?(coder _: NSCoder) { fatalError() }
        override func draw(_: NSRect) {
            guard let ctx = NSGraphicsContext.current?.cgContext else { return }
            effectiveAppearance.performAsCurrentDrawingAppearance {
                ctx.setFillColor(RXNativeColor.hairline.cgColor)
                ctx.addPath(CGPath(roundedRect: bounds, cornerWidth: 3, cornerHeight: 3, transform: nil)); ctx.fillPath()
                if fraction > 0.005 {
                    let w = max(4, bounds.width * CGFloat(fraction))
                    ctx.setFillColor(RXNativeColor.usage(fraction * 100, base: RXNativeColor.success).cgColor)
                    ctx.addPath(CGPath(roundedRect: CGRect(x: 0, y: 0, width: w, height: bounds.height), cornerWidth: 3, cornerHeight: 3, transform: nil)); ctx.fillPath()
                }
            }
        }
    }
#endif
