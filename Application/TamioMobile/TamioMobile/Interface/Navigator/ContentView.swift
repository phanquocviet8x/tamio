//
//  ContentView.swift
//  TamioMobile
//
//  Native Apple iOS 26/27 navigation shell:
//  - iOS 18+/26+: Adaptive TabView (`Tab` + `TabSection` + `.sidebarAdaptable`
//    + `.tabBarMinimizeBehavior(.onScrollDown)`), presenting a Liquid Glass
//    floating tab bar on iPhone and a collapsible sidebar / top bar on iPad.
//  - iOS 17: Clean fallback to TabView (iPhone) and NavigationSplitView (iPad).
//

import Combine
import MachineStatusView
import SwiftUI
import TamioAssistant
import TamioAssistantUI
import TamioDesign
import TamioModule
import UIKit

extension Notification.Name {
    static let tamioOpenAssistant = Notification.Name("sb.moe.tamio.openAssistant")
    static let tamioOpenRoute = Notification.Name("sb.moe.tamio.openRoute")
}

private struct HomeTabActiveKey: EnvironmentKey {
    static let defaultValue = true
}

extension EnvironmentValues {
    /// False while another tab is selected in a persistent `TabView` so Home
    /// pauses globe rendering, dashboard sampling, and live metric re-sorts.
    var isHomeTabActive: Bool {
        get { self[HomeTabActiveKey.self] }
        set { self[HomeTabActiveKey.self] = newValue }
    }
}

enum AppRoute: Hashable {
    case home
    case servers
    case assistant
    case sessions
    case snippets
    case more
    case identities
    case portForward
    case ghostRemote
    case settings
    case terminal(UUID)
    case ghostSession(UUID)
    case monitor(UUID)
    case transfer(UUID)
}

struct ContentView: View {
    @EnvironmentObject var store: TamioStore
    @Environment(\.horizontalSizeClass) private var sizeClass

    @State private var selection: AppRoute = {
        #if DEBUG
            switch ProcessInfo.processInfo.environment["TAMIO_PREVIEW_TAB"]
                ?? ProcessInfo.processInfo.environment["TAMIO_PREVIEW_ROUTE"]
            {
            case "servers": return .servers
            case "assistant": return .assistant
            case "sessions": return .sessions
            case "snippets": return .snippets
            case "more": return .more
            case "identities": return .identities
            case "portforward": return .portForward
            case "ghostremote": return .ghostRemote
            case "settings": return .settings
            default: break
            }
        #endif
        return .home
    }()

    @ObservedObject private var terminals = TerminalManager.shared
    @ObservedObject private var remoteSessions = GhostRemoteSessionManager.shared
    @ObservedObject private var remoteStore = GhostRemoteStore.shared
    @ObservedObject private var monitors = MonitorCenter.shared
    @ObservedObject private var transfers = FileTransferManager.shared
    @ObservedObject private var updateBadge = MobileUpdateBadgeStore.shared

    private var updateBadgeCount: Int {
        updateBadge.available == nil ? 0 : 1
    }

    private var activeSessionCount: Int {
        terminals.terminals.count + remoteSessions.sessions.count + monitors.sessions.count + transfers.transfers.count
    }

    var body: some View {
        Group {
            if #available(iOS 18.0, *) {
                modernTabShell
            } else if sizeClass == .compact {
                legacyPhoneShell
            } else {
                legacyPadShell
            }
        }
        .tint(.rxAccent)
        .onReceive(NotificationCenter.default.publisher(for: .tamioOpenAssistant)) { _ in
            selection = .assistant
        }
        .onReceive(NotificationCenter.default.publisher(for: .tamioOpenRoute)) { note in
            guard let raw = note.object as? String else { return }
            switch raw {
            case "home": selection = .home
            case "servers": selection = .servers
            case "assistant": selection = .assistant
            case "sessions": selection = .sessions
            case "snippets": selection = .snippets
            case "more": selection = .more
            case "settings": selection = .settings
            default: break
            }
        }
    }

    // MARK: - iOS 18 / 26 / 27 Adaptive Native Shell

    /// Places the AI Assistant as a detached standalone Liquid Glass button on
    /// the far right of the floating tab bar on iOS 26+.
    @available(iOS 18.0, *)
    private var assistantTabRole: TabRole? {
        if #available(iOS 26.0, *) {
            return .search
        }
        return nil
    }

    @available(iOS 18.0, *)
    private var modernTabShell: some View {
        TabView(selection: $selection) {
            Tab("Home", systemImage: "square.grid.2x2", value: AppRoute.home) {
                NavigationStack { HomeView() }
                    .environment(\.isHomeTabActive, selection == .home)
            }

            Tab("Servers", systemImage: "server.rack", value: AppRoute.servers) {
                NavigationStack { ServersView() }
            }

            Tab("Sessions", systemImage: "terminal", value: AppRoute.sessions) {
                NavigationStack { SessionsView() }
            }
            .badge(activeSessionCount)

            // On iPhone the main pill holds four tabs; Snippets moves into More.
            if sizeClass != .compact {
                Tab("Snippets", systemImage: "chevron.left.forwardslash.chevron.right", value: AppRoute.snippets) {
                    NavigationStack { SnippetView() }
                }
            }

            if sizeClass == .compact {
                Tab("More", systemImage: "ellipsis.circle", value: AppRoute.more) {
                    NavigationStack { MoreView() }
                }
                .badge(updateBadgeCount)
            } else {
                TabSection("Manage") {
                    Tab("Identities", systemImage: "key", value: AppRoute.identities) {
                        NavigationStack { IdentityView() }
                    }
                    .badge(store.identityGroup.shared.count)

                    Tab("Port Forward", systemImage: "arrow.left.arrow.right", value: AppRoute.portForward) {
                        NavigationStack { PortForwardView() }
                    }
                    .badge(store.portForwardGroup.count)

                    Tab("Ghost Remote", systemImage: "wifi", value: AppRoute.ghostRemote) {
                        NavigationStack { GhostRemoteView() }
                    }
                    .badge(remoteStore.pairedHosts.count)

                    Tab("Settings", systemImage: "gearshape", value: AppRoute.settings) {
                        NavigationStack { SettingView() }
                    }
                    .badge(updateBadgeCount)
                }

                if activeSessionCount > 0 {
                    TabSection("Active Sessions") {
                        ForEach(terminals.terminals) { context in
                            Tab(
                                context.machine.isNotPlaceholder() ? context.machine.name : context.navigationTitle,
                                systemImage: "terminal",
                                value: AppRoute.terminal(context.id)
                            ) {
                                NavigationStack { TerminalView(context: context).id(context.id) }
                            }
                        }
                        ForEach(remoteSessions.sessions) { session in
                            Tab(session.hostName, systemImage: "bolt.horizontal", value: AppRoute.ghostSession(session.id)) {
                                NavigationStack { GhostRemoteTerminalView(session: session).id(session.id) }
                            }
                        }
                        ForEach(monitors.sessions) { session in
                            Tab(session.machine.name, systemImage: "waveform.path.ecg", value: AppRoute.monitor(session.id)) {
                                NavigationStack { MonitorView(session: session).id(session.id) }
                            }
                        }
                        ForEach(transfers.transfers) { context in
                            Tab(context.machine.name, systemImage: "folder", value: AppRoute.transfer(context.id)) {
                                NavigationStack { FileTransferView(context: context).id(context.id) }
                            }
                        }
                    }
                }
            }

            // Detached far-right standalone button for AI Assistant.
            Tab(value: AppRoute.assistant, role: assistantTabRole) {
                NavigationStack { AssistantView() }
            } label: {
                Label("Assistant", systemImage: "sparkles")
            }
        }
        .tabViewStyle(.sidebarAdaptable)
        .appleTabBarMinimize()
        .assistantBottomAccessory(isEnabled: selection == .assistant && sizeClass == .compact)
    }

    // MARK: - iOS 17 Fallbacks

    private var legacyPhoneShell: some View {
        TabView(selection: $selection) {
            NavigationStack { HomeView() }
                .environment(\.isHomeTabActive, selection == .home)
                .tabItem { Label("Home", systemImage: "square.grid.2x2") }
                .tag(AppRoute.home)
            NavigationStack { ServersView() }
                .tabItem { Label("Servers", systemImage: "server.rack") }
                .tag(AppRoute.servers)
            NavigationStack { SessionsView() }
                .tabItem { Label("Sessions", systemImage: "terminal") }
                .badge(activeSessionCount)
                .tag(AppRoute.sessions)
            NavigationStack { MoreView() }
                .tabItem { Label("More", systemImage: "ellipsis.circle") }
                .badge(updateBadgeCount)
                .tag(AppRoute.more)
            NavigationStack { AssistantView() }
                .tabItem { Label("Assistant", systemImage: "sparkles") }
                .tag(AppRoute.assistant)
        }
    }

    private var legacyPadShell: some View {
        NavigationSplitView {
            List(selection: Binding<AppRoute?>(get: { selection }, set: { if let v = $0 { selection = v } })) {
                Label("Home", systemImage: "square.grid.2x2").tag(AppRoute.home)
                Label("Assistant", systemImage: "sparkles").tag(AppRoute.assistant)
                Section("Manage") {
                    Label("Servers", systemImage: "server.rack").badge(store.machineGroup.count).tag(AppRoute.servers)
                    Label("Identities", systemImage: "key").badge(store.identityGroup.shared.count).tag(AppRoute.identities)
                    Label("Snippets", systemImage: "chevron.left.forwardslash.chevron.right").badge(store.snippetGroup.count).tag(AppRoute.snippets)
                    Label("Port Forward", systemImage: "arrow.left.arrow.right").badge(store.portForwardGroup.count).tag(AppRoute.portForward)
                    Label("Ghost Remote", systemImage: "wifi").badge(remoteStore.pairedHosts.count).tag(AppRoute.ghostRemote)
                }
                Section {
                    Label("Settings", systemImage: "gearshape")
                        .badge(updateBadgeCount)
                        .tag(AppRoute.settings)
                }
            }
            .navigationTitle("Tamio")
        } detail: {
            NavigationStack {
                switch selection {
                case .home: HomeView()
                case .servers: ServersView()
                case .assistant: AssistantView()
                case .sessions: SessionsView()
                case .identities: IdentityView()
                case .snippets: SnippetView()
                case .portForward: PortForwardView()
                case .ghostRemote: GhostRemoteView()
                case .settings: SettingView()
                case .more: MoreView()
                case let .terminal(id):
                    if let ctx = terminals.terminals.first(where: { $0.id == id }) {
                        TerminalView(context: ctx).id(id)
                    } else {
                        HomeView()
                    }
                case let .ghostSession(id):
                    if let sess = remoteSessions.sessions.first(where: { $0.id == id }) {
                        GhostRemoteTerminalView(session: sess).id(id)
                    } else {
                        HomeView()
                    }
                case let .monitor(id):
                    if let sess = monitors.session(withID: id) {
                        MonitorView(session: sess).id(id)
                    } else {
                        HomeView()
                    }
                case let .transfer(id):
                    if let ctx = transfers.transfers.first(where: { $0.id == id }) {
                        FileTransferView(context: ctx).id(id)
                    } else {
                        HomeView()
                    }
                }
            }
        }
    }
}

// MARK: - Sessions Hub (Pure UIKit UITableViewController)

struct SessionsView: View {
    private enum Target: Identifiable, Hashable {
        case terminal(UUID)
        case ghost(UUID)
        case monitor(UUID)
        case transfer(UUID)

        var id: String {
            switch self {
            case let .terminal(id): "t:\(id)"
            case let .ghost(id): "g:\(id)"
            case let .monitor(id): "m:\(id)"
            case let .transfer(id): "f:\(id)"
            }
        }
    }

    @State private var pushed: Target?
    @ObservedObject private var terminals = TerminalManager.shared
    @ObservedObject private var remoteSessions = GhostRemoteSessionManager.shared
    @ObservedObject private var monitors = MonitorCenter.shared
    @ObservedObject private var transfers = FileTransferManager.shared

    var body: some View {
        SessionsTableBridge { kind, id in
            switch kind {
            case .terminal: pushed = .terminal(id)
            case .ghost: pushed = .ghost(id)
            case .monitor: pushed = .monitor(id)
            case .transfer: pushed = .transfer(id)
            }
        }
        .ignoresSafeArea()
        .navigationTitle("Sessions")
        .navigationBarTitleDisplayMode(.large)
        .navigationDestination(item: $pushed) { target in
            switch target {
            case let .terminal(id):
                if let ctx = terminals.terminals.first(where: { $0.id == id }) {
                    TerminalView(context: ctx)
                }
            case let .ghost(id):
                if let sess = remoteSessions.sessions.first(where: { $0.id == id }) {
                    GhostRemoteTerminalView(session: sess)
                }
            case let .monitor(id):
                if let sess = monitors.session(withID: id) {
                    MonitorView(session: sess)
                }
            case let .transfer(id):
                if let ctx = transfers.transfers.first(where: { $0.id == id }) {
                    FileTransferView(context: ctx)
                }
            }
        }
    }
}

private enum SessionRowKind {
    case terminal, ghost, monitor, transfer
}

private struct SessionsTableBridge: UIViewControllerRepresentable {
    let onSelect: (SessionRowKind, UUID) -> Void

    func makeUIViewController(context _: Context) -> SessionsTableController {
        SessionsTableController(onSelect: onSelect)
    }

    func updateUIViewController(_ uiViewController: SessionsTableController, context _: Context) {
        uiViewController.onSelect = onSelect
    }
}

@MainActor
private final class SessionsTableController: UITableViewController {
    var onSelect: (SessionRowKind, UUID) -> Void

    private let terminals = TerminalManager.shared
    private let remoteSessions = GhostRemoteSessionManager.shared
    private let monitors = MonitorCenter.shared
    private let transfers = FileTransferManager.shared
    private var cancellables = Set<AnyCancellable>()
    private var reloadScheduled = false

    private enum SectionKind { case terminals, ghost, monitors, transfers }
    private var sections: [SectionKind] = []

    init(onSelect: @escaping (SessionRowKind, UUID) -> Void) {
        self.onSelect = onSelect
        super.init(style: .insetGrouped)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        tableView.applySoftTopEdgeEffect()
        title = String(localized: "Sessions")
        view.backgroundColor = .systemGroupedBackground
        tableView.backgroundColor = .systemGroupedBackground
        tableView.rowHeight = UITableView.automaticDimension
        tableView.estimatedRowHeight = 56
        tableView.register(SessionRowCell.self, forCellReuseIdentifier: SessionRowCell.reuseID)

        let publishers: [AnyPublisher<Void, Never>] = [
            terminals.objectWillChange.map { _ in () }.eraseToAnyPublisher(),
            remoteSessions.objectWillChange.map { _ in () }.eraseToAnyPublisher(),
            monitors.objectWillChange.map { _ in () }.eraseToAnyPublisher(),
            transfers.objectWillChange.map { _ in () }.eraseToAnyPublisher(),
        ]
        Publishers.MergeMany(publishers)
            .receive(on: RunLoop.main)
            .sink { [weak self] in self?.scheduleReload() }
            .store(in: &cancellables)
        rebuild()
    }

    private func scheduleReload() {
        guard !reloadScheduled else { return }
        reloadScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.reloadScheduled = false
            self.rebuild()
        }
    }

    private func rebuild() {
        var next: [SectionKind] = []
        if !terminals.terminals.isEmpty { next.append(.terminals) }
        if !remoteSessions.sessions.isEmpty { next.append(.ghost) }
        if !monitors.sessions.isEmpty { next.append(.monitors) }
        if !transfers.transfers.isEmpty { next.append(.transfers) }
        sections = next

        if sections.isEmpty {
            var cfg = UIContentUnavailableConfiguration.empty()
            cfg.image = UIImage(systemName: "terminal")
            cfg.text = String(localized: "No Active Sessions")
            cfg.secondaryText = String(localized: "Open a server terminal, Ghost Remote session, SFTP transfer, or live monitor to manage it here.")
            contentUnavailableConfiguration = cfg
        } else {
            contentUnavailableConfiguration = nil
        }
        tableView.reloadData()
    }

    override func numberOfSections(in _: UITableView) -> Int { sections.count }

    override func tableView(_: UITableView, numberOfRowsInSection section: Int) -> Int {
        switch sections[section] {
        case .terminals: return terminals.terminals.count
        case .ghost: return remoteSessions.sessions.count
        case .monitors: return monitors.sessions.count
        case .transfers: return transfers.transfers.count
        }
    }

    override func tableView(_: UITableView, titleForHeaderInSection section: Int) -> String? {
        switch sections[section] {
        case .terminals: return String(localized: "Terminals")
        case .ghost: return String(localized: "Ghost Remote")
        case .monitors: return String(localized: "Monitors")
        case .transfers: return String(localized: "File Transfers")
        }
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: SessionRowCell.reuseID, for: indexPath) as! SessionRowCell

        let title: String
        let subtitle: String
        let iconName: String
        let tint: UIColor
        let dotColor: UIColor

        switch sections[indexPath.section] {
        case .terminals:
            let ctx = terminals.terminals[indexPath.row]
            title = ctx.machine.isNotPlaceholder() ? ctx.machine.name : ctx.navigationTitle
            subtitle = ctx.closed ? String(localized: "Disconnected") : String(localized: "Connected")
            iconName = "terminal"
            tint = .systemIndigo
            dotColor = ctx.closed ? RXNativeColor.danger : RXNativeColor.success
        case .ghost:
            let sess = remoteSessions.sessions[indexPath.row]
            title = sess.hostName
            subtitle = sess.state == .connected ? String(localized: "Connected") : String(localized: "Connecting…")
            iconName = "bolt.horizontal"
            tint = .systemTeal
            dotColor = sess.state == .connected ? RXNativeColor.success : .systemOrange
        case .monitors:
            let sess = monitors.sessions[indexPath.row]
            title = sess.machine.name
            subtitle = String(localized: "Live metrics")
            iconName = "waveform.path.ecg"
            tint = .systemGreen
            dotColor = RXNativeColor.success
        case .transfers:
            let ctx = transfers.transfers[indexPath.row]
            title = ctx.machine.name
            subtitle = String(localized: "SFTP Browser")
            iconName = "folder"
            tint = .systemBlue
            dotColor = RXNativeColor.success
        }

        cell.configure(title: title, subtitle: subtitle, iconName: iconName, tint: tint, dotColor: dotColor)
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        switch sections[indexPath.section] {
        case .terminals: onSelect(.terminal, terminals.terminals[indexPath.row].id)
        case .ghost: onSelect(.ghost, remoteSessions.sessions[indexPath.row].id)
        case .monitors: onSelect(.monitor, monitors.sessions[indexPath.row].id)
        case .transfers: onSelect(.transfer, transfers.transfers[indexPath.row].id)
        }
    }

    override func tableView(_: UITableView, trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath) -> UISwipeActionsConfiguration? {
        let close = UIContextualAction(style: .destructive, title: String(localized: "Close")) { [weak self] _, _, done in
            guard let self else { done(false); return }
            switch self.sections[indexPath.section] {
            case .terminals: TerminalManager.shared.end(for: self.terminals.terminals[indexPath.row].id)
            case .ghost: GhostRemoteSessionManager.shared.closeSession(self.remoteSessions.sessions[indexPath.row].id)
            case .monitors: MonitorCenter.shared.end(self.monitors.sessions[indexPath.row].id)
            case .transfers: FileTransferManager.shared.end(for: self.transfers.transfers[indexPath.row].id)
            }
            done(true)
        }
        return UISwipeActionsConfiguration(actions: [close])
    }
}

@MainActor
private final class SessionRowCell: UITableViewCell {
    static let reuseID = "SessionRowCell"

    private let iconView = UIImageView()
    private let titleLabel = UILabel()
    private let subtitleLabel = UILabel()
    private let dotView = UIView()

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        backgroundColor = .secondarySystemGroupedBackground
        accessoryType = .disclosureIndicator

        iconView.contentMode = .scaleAspectFit
        iconView.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            iconView.widthAnchor.constraint(equalToConstant: 24),
            iconView.heightAnchor.constraint(equalToConstant: 24),
        ])

        titleLabel.font = .preferredFont(forTextStyle: .body)
        titleLabel.textColor = .label
        titleLabel.numberOfLines = 0

        subtitleLabel.font = .preferredFont(forTextStyle: .caption1)
        subtitleLabel.textColor = .secondaryLabel
        subtitleLabel.numberOfLines = 0

        let textStack = UIStackView(arrangedSubviews: [titleLabel, subtitleLabel])
        textStack.axis = .vertical
        textStack.spacing = 2

        dotView.layer.cornerRadius = 4
        dotView.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            dotView.widthAnchor.constraint(equalToConstant: 8),
            dotView.heightAnchor.constraint(equalToConstant: 8),
        ])

        let row = UIStackView(arrangedSubviews: [iconView, textStack, dotView])
        row.axis = .horizontal
        row.alignment = .center
        row.spacing = 12
        row.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(row)
        NSLayoutConstraint.activate([
            row.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 10),
            row.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -10),
            row.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 16),
            row.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -10),
        ])
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    func configure(title: String, subtitle: String, iconName: String, tint: UIColor, dotColor: UIColor) {
        iconView.image = UIImage(systemName: iconName)
        iconView.tintColor = tint
        titleLabel.text = title
        subtitleLabel.text = subtitle
        dotView.backgroundColor = dotColor
    }
}

// MARK: - More Hub (Pure UIKit UIScrollView)

struct MoreView: View {
    @State private var pushed: Destination?

    enum Destination: String, Hashable, Identifiable {
        case snippets
        case identities
        case portForward
        case ghostRemote
        case aiProviders
        case opsSkills
        case settings
        case cloudSync
        case about
        case diagnostics

        var id: String { rawValue }
    }

    var body: some View {
        MoreViewBridge { destination in
            pushed = destination
        }
        .ignoresSafeArea()
        .navigationTitle("More")
        .navigationBarTitleDisplayMode(.large)
        .navigationDestination(item: $pushed) { destination in
            destinationView(for: destination)
                .appleGroupedBackground()
        }
        .onAppear {
            #if DEBUG
                switch ProcessInfo.processInfo.environment["TAMIO_PREVIEW_MORE"] {
                case "identities": pushed = .identities
                case "portforward": pushed = .portForward
                case "ghostremote": pushed = .ghostRemote
                case "settings": pushed = .settings
                case "about": pushed = .about
                default: break
                }
            #endif
        }
    }

    @ViewBuilder
    private func destinationView(for destination: Destination) -> some View {
        switch destination {
        case .snippets: SnippetView()
        case .identities: IdentityView()
        case .portForward: PortForwardView()
        case .ghostRemote: GhostRemoteView()
        case .aiProviders: AIProviderSettingsView(store: AIProviderStore.shared)
        case .opsSkills:
            ServerOpsSkillsView(
                store: ServerOpsSkillStore.shared,
                assistant: ServerAssistant.shared,
                showsDoneButton: false
            )
        case .settings: SettingView()
        case .cloudSync: CloudSyncSettingsPage()
        case .about: AboutView()
        case .diagnostics: LogView()
        }
    }
}

private struct MoreViewBridge: UIViewControllerRepresentable {
    let onOpen: (MoreView.Destination) -> Void

    func makeUIViewController(context _: Context) -> MoreViewController {
        MoreViewController(onOpen: onOpen)
    }

    func updateUIViewController(_ uiViewController: MoreViewController, context _: Context) {
        uiViewController.onOpen = onOpen
    }
}

@MainActor
private final class MoreViewController: UIViewController {
    var onOpen: (MoreView.Destination) -> Void

    private let store = TamioStore.shared
    private let live = LiveStatusCenter.shared
    private let sync = CloudSync.shared
    private let remoteStore = GhostRemoteStore.shared
    private let forwardBackend = PortForwardBackend.shared
    private let terminalManager = TerminalManager.shared
    private let updateBadge = MobileUpdateBadgeStore.shared
    private let updateCenter = MobileUpdateCenter.shared
    private let aiStore = AIProviderStore.shared
    private let skillStore = ServerOpsSkillStore.shared

    private let scrollView = UIScrollView()
    private let stack = UIStackView()
    private var cancellables = Set<AnyCancellable>()
    private var rebuildScheduled = false

    init(onOpen: @escaping (MoreView.Destination) -> Void) {
        self.onOpen = onOpen
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        scrollView.applySoftTopEdgeEffect()
        title = String(localized: "More")
        view.backgroundColor = .systemGroupedBackground
        scrollView.backgroundColor = .systemGroupedBackground
        scrollView.alwaysBounceVertical = true
        scrollView.translatesAutoresizingMaskIntoConstraints = false

        stack.axis = .vertical
        stack.spacing = 20
        stack.translatesAutoresizingMaskIntoConstraints = false

        view.addSubview(scrollView)
        scrollView.addSubview(stack)
        NSLayoutConstraint.activate([
            scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scrollView.topAnchor.constraint(equalTo: view.topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            stack.leadingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.trailingAnchor, constant: -16),
            stack.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor, constant: 8),
            stack.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor, constant: -28),
            stack.widthAnchor.constraint(equalTo: scrollView.frameLayoutGuide.widthAnchor, constant: -32),
        ])

        bindObservers()
        rebuild()
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (self: Self, _) in
            self.rebuild()
        }
    }

    private func bindObservers() {
        let publishers: [AnyPublisher<Void, Never>] = [
            store.objectWillChange.map { _ in () }.eraseToAnyPublisher(),
            live.objectWillChange.map { _ in () }.eraseToAnyPublisher(),
            sync.objectWillChange.map { _ in () }.eraseToAnyPublisher(),
            remoteStore.objectWillChange.map { _ in () }.eraseToAnyPublisher(),
            forwardBackend.objectWillChange.map { _ in () }.eraseToAnyPublisher(),
            terminalManager.objectWillChange.map { _ in () }.eraseToAnyPublisher(),
            updateBadge.objectWillChange.map { _ in () }.eraseToAnyPublisher(),
            updateCenter.objectWillChange.map { _ in () }.eraseToAnyPublisher(),
        ]
        Publishers.MergeMany(publishers)
            .receive(on: RunLoop.main)
            .sink { [weak self] in self?.scheduleRebuild() }
            .store(in: &cancellables)
        observeAI()
    }

    private func observeAI() {
        withObservationTracking {
            let appleReady = AppleIntelligenceStatus.current == .available
            _ = aiStore.effectiveSelection(appleIntelligenceAvailable: appleReady)
            _ = aiStore.activeDisplayName(appleIntelligenceAvailable: appleReady)
            _ = skillStore.enabledSkills.count
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.scheduleRebuild()
                self.observeAI()
            }
        }
    }

    private func scheduleRebuild() {
        guard !rebuildScheduled else { return }
        rebuildScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.rebuildScheduled = false
            self.rebuild()
        }
    }

    private func rebuild() {
        for sub in stack.arrangedSubviews {
            stack.removeArrangedSubview(sub)
            sub.removeFromSuperview()
        }

        if let version = updateCenter.available {
            stack.addArrangedSubview(makeUpdateBanner(version: version))
        }
        stack.addArrangedSubview(makeFleetSummaryCard())

        // Workspace 2x2 tiles
        let activeTunnels = forwardBackend.container.count
        let workspaceSection = UIStackView()
        workspaceSection.axis = .vertical
        workspaceSection.spacing = 10
        workspaceSection.addArrangedSubview(makeSectionHeader(String(localized: "Workspace")))

        let row1 = UIStackView(arrangedSubviews: [
            makeTile(
                destination: .snippets,
                title: String(localized: "Snippets"),
                subtitle: String(localized: "Reusable commands"),
                icon: "chevron.left.forwardslash.chevron.right",
                tint: .systemGreen,
                badge: store.snippetGroup.count > 0 ? "\(store.snippetGroup.count)" : nil
            ),
            makeTile(
                destination: .identities,
                title: String(localized: "Identities"),
                subtitle: String(localized: "SSH keys & auth"),
                icon: "key.fill",
                tint: .systemOrange,
                badge: store.identityGroup.shared.count > 0 ? "\(store.identityGroup.shared.count)" : nil
            ),
        ])
        row1.axis = .horizontal; row1.distribution = .fillEqually; row1.spacing = 12

        let row2 = UIStackView(arrangedSubviews: [
            makeTile(
                destination: .portForward,
                title: String(localized: "Port Forward"),
                subtitle: activeTunnels > 0 ? String(localized: "\(activeTunnels) active") : String(localized: "Local & remote tunnels"),
                icon: "arrow.left.arrow.right",
                tint: .systemBlue,
                badge: store.portForwardGroup.count > 0 ? "\(store.portForwardGroup.count)" : nil,
                badgeTint: activeTunnels > 0 ? .systemGreen : nil,
                activeDot: activeTunnels > 0
            ),
            makeTile(
                destination: .ghostRemote,
                title: String(localized: "Ghost Remote"),
                subtitle: remoteStore.pairedHosts.isEmpty ? String(localized: "LAN & relay sessions") : String(localized: "\(remoteStore.pairedHosts.count) paired"),
                icon: "wifi",
                tint: .systemTeal,
                badge: remoteStore.pairedHosts.count > 0 ? "\(remoteStore.pairedHosts.count)" : nil
            ),
        ])
        row2.axis = .horizontal; row2.distribution = .fillEqually; row2.spacing = 12
        workspaceSection.addArrangedSubview(row1)
        workspaceSection.addArrangedSubview(row2)
        stack.addArrangedSubview(workspaceSection)

        // Intelligence
        let intelSection = UIStackView()
        intelSection.axis = .vertical
        intelSection.spacing = 10
        intelSection.addArrangedSubview(makeSectionHeader(String(localized: "Intelligence")))
        let appleReady = AppleIntelligenceStatus.current == .available
        let selection = aiStore.effectiveSelection(appleIntelligenceAvailable: appleReady)
        let aiIconBox = UIView()
        aiIconBox.backgroundColor = UIColor.systemPurple.withAlphaComponent(0.11)
        aiIconBox.layer.cornerRadius = 8
        aiIconBox.layer.cornerCurve = .continuous
        aiIconBox.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([aiIconBox.widthAnchor.constraint(equalToConstant: 30), aiIconBox.heightAnchor.constraint(equalToConstant: 30)])
        let iconView = AIProviderInlineIconUIView(source: AIProviderIconSource.from(selection: selection, store: aiStore), size: 18)
        iconView.translatesAutoresizingMaskIntoConstraints = false
        aiIconBox.addSubview(iconView)
        NSLayoutConstraint.activate([
            iconView.centerXAnchor.constraint(equalTo: aiIconBox.centerXAnchor),
            iconView.centerYAnchor.constraint(equalTo: aiIconBox.centerYAnchor),
        ])
        intelSection.addArrangedSubview(makeGroupedCard(rows: [
            makeCardRow(destination: .aiProviders, iconView: aiIconBox, title: String(localized: "AI Providers"), detail: aiStore.activeDisplayName(appleIntelligenceAvailable: appleReady)),
            makeCardRow(destination: .opsSkills, iconView: makeBadge("wand.and.stars", tint: .systemPurple, size: 30), title: String(localized: "Ops Skills"), detail: String(localized: "\(skillStore.enabledSkills.count) enabled")),
        ]))
        stack.addArrangedSubview(intelSection)

        // System
        let sysSection = UIStackView()
        sysSection.axis = .vertical
        sysSection.spacing = 10
        sysSection.addArrangedSubview(makeSectionHeader(String(localized: "System")))
        let logo = UIImageView(image: UIImage(named: "TamioLogo"))
        logo.contentMode = .scaleAspectFit
        logo.layer.cornerRadius = 7.5
        logo.layer.cornerCurve = .continuous
        logo.layer.masksToBounds = true
        logo.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([logo.widthAnchor.constraint(equalToConstant: 30), logo.heightAnchor.constraint(equalToConstant: 30)])
        let aboutDetail = updateBadge.available.map { "v\($0)" } ?? (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String)
        sysSection.addArrangedSubview(makeGroupedCard(rows: [
            makeCardRow(destination: .settings, iconView: makeBadge("gearshape.fill", tint: .systemGray, size: 30), title: String(localized: "Settings"), detail: nil),
            makeCardRow(destination: .diagnostics, iconView: makeBadge("doc.text.magnifyingglass", tint: .systemIndigo, size: 30), title: String(localized: "Diagnostic Logs"), detail: nil),
            makeCardRow(destination: .about, iconView: logo, title: String(localized: "About Tamio"), detail: aboutDetail, detailTint: updateBadge.available != nil ? RXNativeColor.accent : nil),
        ]))
        stack.addArrangedSubview(sysSection)

        let versionLabel = UILabel()
        versionLabel.text = appVersion
        versionLabel.font = .preferredFont(forTextStyle: .caption1)
        versionLabel.textColor = .tertiaryLabel
        versionLabel.textAlignment = .center
        stack.addArrangedSubview(versionLabel)
    }

    private func makeBadge(_ icon: String, tint: UIColor, size: CGFloat) -> UIView {
        let box = UIView()
        box.backgroundColor = tint.withAlphaComponent(0.14)
        box.layer.cornerRadius = size * 0.28
        box.layer.cornerCurve = .continuous
        box.translatesAutoresizingMaskIntoConstraints = false
        let iv = UIImageView(image: UIImage(systemName: icon))
        iv.tintColor = tint
        iv.preferredSymbolConfiguration = .init(pointSize: size * 0.48, weight: .semibold)
        iv.contentMode = .scaleAspectFit
        iv.translatesAutoresizingMaskIntoConstraints = false
        box.addSubview(iv)
        NSLayoutConstraint.activate([
            box.widthAnchor.constraint(equalToConstant: size),
            box.heightAnchor.constraint(equalToConstant: size),
            iv.centerXAnchor.constraint(equalTo: box.centerXAnchor),
            iv.centerYAnchor.constraint(equalTo: box.centerYAnchor),
        ])
        return box
    }

    private func makeSectionHeader(_ text: String) -> UILabel {
        let lbl = UILabel()
        lbl.text = text.uppercased()
        lbl.font = .preferredFont(forTextStyle: .footnote).boldedFont()
        lbl.textColor = .secondaryLabel
        return lbl
    }

    private func makeUpdateBanner(version: String) -> UIControl {
        let isDark = traitCollection.userInterfaceStyle == .dark
        let (icon, tint, headline, subtitle): (String, UIColor, String, String) = {
            switch updateCenter.state {
            case .downloading(_, let progress, _, _, _):
                return ("arrow.down.circle.fill", RXNativeColor.accent, String(localized: "Downloading IPA…"), "Tamio \(version) · \(Int((progress * 100).rounded()))%")
            case .verifying:
                return ("arrow.down.circle.fill", RXNativeColor.accent, String(localized: "Verifying IPA…"), "Tamio \(version)")
            case .readyToSave:
                return ("checkmark.circle.fill", .systemGreen, String(localized: "IPA Ready to Save"), String(localized: "Tamio \(version) · Tap to save or self-sign"))
            default:
                return ("arrow.down.circle.fill", RXNativeColor.accent, String(localized: "New Version Available"), String(localized: "Tamio \(version) · Tap to view & download IPA"))
            }
        }()

        let control = UIControl()
        control.backgroundColor = tint.withAlphaComponent(isDark ? 0.16 : 0.09)
        control.layer.cornerRadius = 18
        control.layer.cornerCurve = .continuous
        control.layer.borderWidth = 0.5
        control.layer.borderColor = tint.withAlphaComponent(0.28).cgColor
        control.addAction(UIAction { [weak self] _ in
            HapticsPreference.impact()
            self?.updateCenter.checkNow()
        }, for: .touchUpInside)

        let badge = makeBadge(icon, tint: tint, size: 36)
        let hLbl = UILabel(); hLbl.text = headline; hLbl.font = .preferredFont(forTextStyle: .subheadline).boldedFont(); hLbl.textColor = .label
        let sLbl = UILabel(); sLbl.text = subtitle; sLbl.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular); sLbl.textColor = .secondaryLabel; sLbl.numberOfLines = 0
        let ts = UIStackView(arrangedSubviews: [hLbl, sLbl]); ts.axis = .vertical; ts.spacing = 2
        let chev = UIImageView(image: UIImage(systemName: "chevron.right")); chev.tintColor = .tertiaryLabel; chev.preferredSymbolConfiguration = .init(pointSize: 12, weight: .semibold)
        chev.contentMode = .scaleAspectFit
        chev.setContentHuggingPriority(.required, for: .horizontal)
        chev.setContentCompressionResistancePriority(.required, for: .horizontal)
        let row = UIStackView(arrangedSubviews: [badge, ts, chev]); row.axis = .horizontal; row.alignment = .center; row.spacing = 12; row.isUserInteractionEnabled = false
        row.translatesAutoresizingMaskIntoConstraints = false
        control.addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: control.leadingAnchor, constant: 14),
            row.trailingAnchor.constraint(equalTo: control.trailingAnchor, constant: -14),
            row.topAnchor.constraint(equalTo: control.topAnchor, constant: 14),
            row.bottomAnchor.constraint(equalTo: control.bottomAnchor, constant: -14),
        ])
        return control
    }

    private func makeFleetSummaryCard() -> UIView {
        let card = RXGlassSurfaceView(style: .regular, cornerRadius: 22)

        let total = store.machineGroup.machines.count
        let online = store.machineGroup.machines.filter { machine in
            guard let s = live.session(for: machine.id) else { return false }
            return s.phase == .connected && s.status.hasData
        }.count
        let activeTerms = terminalManager.terminals.count
        let activeTunnels = forwardBackend.container.count

        let logo = UIImageView(image: UIImage(named: "TamioLogo"))
        logo.contentMode = .scaleAspectFit
        logo.layer.cornerRadius = 10
        logo.layer.cornerCurve = .continuous
        logo.layer.masksToBounds = true
        logo.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([logo.widthAnchor.constraint(equalToConstant: 40), logo.heightAnchor.constraint(equalToConstant: 40)])

        let tLbl = UILabel()
        tLbl.text = String(localized: "Tamio Workspace")
        tLbl.font = .preferredFont(forTextStyle: .subheadline).boldedFont()
        tLbl.numberOfLines = 0
        tLbl.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let sLbl = UILabel()
        sLbl.text = total == 0 ? String(localized: "No servers configured yet") : String(localized: "\(online) of \(total) servers online")
        sLbl.font = .preferredFont(forTextStyle: .caption1)
        sLbl.textColor = .secondaryLabel
        sLbl.numberOfLines = 0
        sLbl.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let ts = UIStackView(arrangedSubviews: [tLbl, sLbl])
        ts.axis = .vertical
        ts.spacing = 2
        ts.setContentHuggingPriority(.defaultLow, for: .horizontal)
        ts.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let (syncText, syncIcon, syncTint): (String, String, UIColor) = {
            switch sync.status {
            case .synced: return (String(localized: "iCloud Synced"), "checkmark.icloud.fill", .systemGreen)
            case .syncing: return (String(localized: "Syncing…"), "arrow.triangle.2.circlepath.icloud.fill", .systemBlue)
            case .off: return (String(localized: "Sync Off"), "icloud.slash.fill", .secondaryLabel)
            case .locked: return (String(localized: "Sync Locked"), "lock.icloud.fill", .systemOrange)
            case .unavailable, .unreadable, .failed: return (String(localized: "Sync Issue"), "exclamationmark.icloud.fill", .systemRed)
            }
        }()
        let isDark = traitCollection.userInterfaceStyle == .dark
        let pill = UIControl()
        pill.backgroundColor = syncTint.withAlphaComponent(isDark ? 0.18 : 0.11)
        pill.layer.cornerRadius = 12
        pill.layer.cornerCurve = .continuous
        pill.layer.borderWidth = 0.5
        pill.layer.borderColor = syncTint.withAlphaComponent(isDark ? 0.32 : 0.20).cgColor
        pill.accessibilityLabel = syncText
        pill.accessibilityHint = String(localized: "Opens iCloud Sync settings")
        pill.addAction(UIAction { [weak self] _ in
            HapticsPreference.impact()
            self?.onOpen(.cloudSync)
        }, for: .touchUpInside)
        pill.addAction(UIAction { [weak pill] _ in
            UIView.animate(withDuration: 0.12, delay: 0, options: [.allowUserInteraction, .curveEaseOut]) {
                pill?.transform = CGAffineTransform(scaleX: 0.94, y: 0.94)
            }
        }, for: [.touchDown, .touchDragEnter])
        pill.addAction(UIAction { [weak pill] _ in
            UIView.animate(withDuration: 0.28, delay: 0, usingSpringWithDamping: 0.65, initialSpringVelocity: 0.6, options: [.allowUserInteraction]) {
                pill?.transform = .identity
            }
        }, for: [.touchUpInside, .touchUpOutside, .touchCancel, .touchDragExit])

        let pIcon = UIImageView(image: UIImage(systemName: syncIcon))
        pIcon.tintColor = syncTint
        pIcon.preferredSymbolConfiguration = .init(pointSize: 11.5, weight: .semibold)
        pIcon.contentMode = .scaleAspectFit
        pIcon.translatesAutoresizingMaskIntoConstraints = false
        pIcon.setContentHuggingPriority(.required, for: .horizontal)
        pIcon.setContentCompressionResistancePriority(.required, for: .horizontal)
        NSLayoutConstraint.activate([
            pIcon.widthAnchor.constraint(equalToConstant: 14),
            pIcon.heightAnchor.constraint(equalToConstant: 14),
        ])
        if case .syncing = sync.status {
            let pulse = CABasicAnimation(keyPath: "opacity")
            pulse.fromValue = 1.0
            pulse.toValue = 0.4
            pulse.duration = 0.75
            pulse.autoreverses = true
            pulse.repeatCount = .infinity
            pIcon.layer.add(pulse, forKey: "syncPulse")
        }

        let pLbl = UILabel()
        pLbl.text = syncText
        pLbl.font = .systemFont(ofSize: 11.5, weight: .semibold)
        pLbl.textColor = syncTint
        pLbl.numberOfLines = 1
        pLbl.lineBreakMode = .byClipping
        pLbl.setContentHuggingPriority(.required, for: .horizontal)
        pLbl.setContentCompressionResistancePriority(.required, for: .horizontal)

        let pRow = UIStackView(arrangedSubviews: [pIcon, pLbl])
        pRow.axis = .horizontal
        pRow.alignment = .center
        pRow.spacing = 4
        pRow.isUserInteractionEnabled = false
        pRow.translatesAutoresizingMaskIntoConstraints = false
        pill.addSubview(pRow)
        pill.setContentHuggingPriority(.required, for: .horizontal)
        pill.setContentCompressionResistancePriority(.required, for: .horizontal)
        NSLayoutConstraint.activate([
            pRow.leadingAnchor.constraint(equalTo: pill.leadingAnchor, constant: 9),
            pRow.trailingAnchor.constraint(equalTo: pill.trailingAnchor, constant: -9),
            pRow.topAnchor.constraint(equalTo: pill.topAnchor, constant: 5),
            pRow.bottomAnchor.constraint(equalTo: pill.bottomAnchor, constant: -5),
        ])

        let top = UIStackView(arrangedSubviews: [logo, ts, pill])
        top.axis = .horizontal
        top.alignment = .center
        top.spacing = 10

        let div = UIView(); div.backgroundColor = .separator.withAlphaComponent(0.45)
        div.translatesAutoresizingMaskIntoConstraints = false; div.heightAnchor.constraint(equalToConstant: 0.5).isActive = true

        func stat(_ value: String, _ label: String, icon: String, tint: UIColor) -> UIView {
            let b = makeBadge(icon, tint: tint, size: 24)
            let v = UILabel(); v.text = value; v.font = .monospacedDigitSystemFont(ofSize: 15, weight: .semibold)
            let l = UILabel(); l.text = label; l.font = .systemFont(ofSize: 10.5); l.textColor = .secondaryLabel
            let s = UIStackView(arrangedSubviews: [v, l]); s.axis = .vertical; s.spacing = 0
            let h = UIStackView(arrangedSubviews: [b, s]); h.axis = .horizontal; h.alignment = .center; h.spacing = 7
            let wrap = UIView()
            h.translatesAutoresizingMaskIntoConstraints = false
            wrap.addSubview(h)
            NSLayoutConstraint.activate([
                h.centerXAnchor.constraint(equalTo: wrap.centerXAnchor),
                h.topAnchor.constraint(equalTo: wrap.topAnchor),
                h.bottomAnchor.constraint(equalTo: wrap.bottomAnchor),
            ])
            return wrap
        }

        let stats = UIStackView(arrangedSubviews: [
            stat("\(total)", String(localized: "Servers"), icon: "server.rack", tint: .systemBlue),
            stat("\(activeTerms)", String(localized: "Sessions"), icon: "terminal", tint: activeTerms > 0 ? .systemGreen : .secondaryLabel),
            stat("\(activeTunnels)", String(localized: "Tunnels"), icon: "arrow.left.arrow.right", tint: activeTunnels > 0 ? .systemTeal : .secondaryLabel),
        ])
        stats.axis = .horizontal
        stats.distribution = .fillEqually

        let body = UIStackView(arrangedSubviews: [top, div, stats])
        body.axis = .vertical; body.spacing = 14
        body.translatesAutoresizingMaskIntoConstraints = false
        card.contentView.addSubview(body)
        NSLayoutConstraint.activate([
            body.leadingAnchor.constraint(equalTo: card.contentView.leadingAnchor, constant: 14),
            body.trailingAnchor.constraint(equalTo: card.contentView.trailingAnchor, constant: -14),
            body.topAnchor.constraint(equalTo: card.contentView.topAnchor, constant: 14),
            body.bottomAnchor.constraint(equalTo: card.contentView.bottomAnchor, constant: -14),
        ])
        return card
    }

    private func makeTile(
        destination: MoreView.Destination,
        title: String,
        subtitle: String,
        icon: String,
        tint: UIColor,
        badge: String?,
        badgeTint: UIColor? = nil,
        activeDot: Bool = false
    ) -> UIControl {
        let tile = UIControl()
        let glass = RXGlassSurfaceView(style: .regular, cornerRadius: 20, tint: nil, interactive: true)
        glass.isUserInteractionEnabled = false
        glass.translatesAutoresizingMaskIntoConstraints = false
        tile.addSubview(glass)
        NSLayoutConstraint.activate([
            glass.leadingAnchor.constraint(equalTo: tile.leadingAnchor),
            glass.trailingAnchor.constraint(equalTo: tile.trailingAnchor),
            glass.topAnchor.constraint(equalTo: tile.topAnchor),
            glass.bottomAnchor.constraint(equalTo: tile.bottomAnchor),
        ])
        tile.addAction(UIAction { [weak tile, weak glass] _ in
            glass?.playGlintSweep(duration: 0.45)
            UIView.animate(withDuration: 0.10, delay: 0, options: [.allowUserInteraction]) {
                tile?.transform = CGAffineTransform(scaleX: 0.96, y: 0.96)
            }
        }, for: [.touchDown, .touchDragEnter])
        tile.addAction(UIAction { [weak tile] _ in
            UIView.animate(withDuration: 0.30, delay: 0, usingSpringWithDamping: 0.68, initialSpringVelocity: 0.5, options: [.allowUserInteraction]) {
                tile?.transform = .identity
            }
        }, for: [.touchUpInside, .touchUpOutside, .touchCancel, .touchDragExit])
        tile.addAction(UIAction { [weak self] _ in
            HapticsPreference.impact()
            self?.onOpen(destination)
        }, for: .touchUpInside)

        let top = UIStackView(arrangedSubviews: [makeBadge(icon, tint: tint, size: 36), UIView()])
        top.axis = .horizontal; top.alignment = .center; top.isUserInteractionEnabled = false
        if let badge {
            let pill = UILabel()
            pill.text = activeDot ? "  ● \(badge)  " : "  \(badge)  "
            pill.font = .monospacedDigitSystemFont(ofSize: 12, weight: .semibold)
            pill.textColor = badgeTint ?? .secondaryLabel
            pill.backgroundColor = (badgeTint ?? .label).withAlphaComponent(badgeTint == nil ? 0.06 : 0.14)
            pill.layer.cornerRadius = 10
            pill.layer.masksToBounds = true
            top.addArrangedSubview(pill)
        }

        let tLbl = UILabel(); tLbl.text = title; tLbl.font = .preferredFont(forTextStyle: .subheadline).boldedFont(); tLbl.numberOfLines = 0
        let sLbl = UILabel(); sLbl.text = subtitle; sLbl.font = .preferredFont(forTextStyle: .caption1); sLbl.textColor = .secondaryLabel; sLbl.numberOfLines = 0
        let textStack = UIStackView(arrangedSubviews: [tLbl, sLbl]); textStack.axis = .vertical; textStack.spacing = 3; textStack.isUserInteractionEnabled = false

        let body = UIStackView(arrangedSubviews: [top, textStack]); body.axis = .vertical; body.spacing = 14; body.isUserInteractionEnabled = false
        body.translatesAutoresizingMaskIntoConstraints = false
        tile.addSubview(body)
        NSLayoutConstraint.activate([
            body.leadingAnchor.constraint(equalTo: tile.leadingAnchor, constant: 14),
            body.trailingAnchor.constraint(equalTo: tile.trailingAnchor, constant: -14),
            body.topAnchor.constraint(equalTo: tile.topAnchor, constant: 14),
            body.bottomAnchor.constraint(lessThanOrEqualTo: tile.bottomAnchor, constant: -14),
        ])
        return tile
    }

    private func makeGroupedCard(rows: [UIView]) -> UIView {
        let card = RXGlassSurfaceView(style: .regular, cornerRadius: 20)

        let s = UIStackView()
        s.axis = .vertical; s.spacing = 0
        for (i, row) in rows.enumerated() {
            s.addArrangedSubview(row)
            if i < rows.count - 1 {
                let wrap = UIView()
                let div = UIView(); div.backgroundColor = .separator.withAlphaComponent(0.35); div.translatesAutoresizingMaskIntoConstraints = false
                wrap.addSubview(div)
                NSLayoutConstraint.activate([
                    div.leadingAnchor.constraint(equalTo: wrap.leadingAnchor, constant: 56),
                    div.trailingAnchor.constraint(equalTo: wrap.trailingAnchor),
                    div.topAnchor.constraint(equalTo: wrap.topAnchor),
                    div.bottomAnchor.constraint(equalTo: wrap.bottomAnchor),
                    div.heightAnchor.constraint(equalToConstant: 0.5),
                ])
                s.addArrangedSubview(wrap)
            }
        }
        s.translatesAutoresizingMaskIntoConstraints = false
        card.contentView.addSubview(s)
        NSLayoutConstraint.activate([
            s.leadingAnchor.constraint(equalTo: card.contentView.leadingAnchor),
            s.trailingAnchor.constraint(equalTo: card.contentView.trailingAnchor),
            s.topAnchor.constraint(equalTo: card.contentView.topAnchor),
            s.bottomAnchor.constraint(equalTo: card.contentView.bottomAnchor),
        ])
        return card
    }

    private func makeCardRow(
        destination: MoreView.Destination,
        iconView: UIView,
        title: String,
        detail: String?,
        detailTint: UIColor? = nil
    ) -> UIView {
        let control = UIControl()
        control.addAction(UIAction { [weak self] _ in
            HapticsPreference.impact()
            self?.onOpen(destination)
        }, for: .touchUpInside)

        let tLbl = UILabel(); tLbl.text = title; tLbl.font = .preferredFont(forTextStyle: .body)
        var views: [UIView] = [iconView, tLbl]
        if let detail, !detail.isEmpty {
            let dLbl = UILabel()
            dLbl.text = detailTint != nil ? "  \(detail)  " : detail
            dLbl.font = detailTint != nil ? .monospacedDigitSystemFont(ofSize: 12, weight: .semibold) : .preferredFont(forTextStyle: .subheadline)
            dLbl.textColor = detailTint ?? .secondaryLabel
            if let detailTint {
                dLbl.backgroundColor = detailTint.withAlphaComponent(0.14)
                dLbl.layer.cornerRadius = 9
                dLbl.layer.masksToBounds = true
            }
            dLbl.setContentHuggingPriority(.required, for: .horizontal)
            dLbl.setContentCompressionResistancePriority(.required, for: .horizontal)
            views.append(dLbl)
        }
        let chev = UIImageView(image: UIImage(systemName: "chevron.right")); chev.tintColor = .tertiaryLabel
        chev.preferredSymbolConfiguration = .init(pointSize: 12, weight: .semibold)
        chev.contentMode = .scaleAspectFit
        chev.setContentHuggingPriority(.required, for: .horizontal)
        chev.setContentCompressionResistancePriority(.required, for: .horizontal)
        views.append(chev)

        let row = UIStackView(arrangedSubviews: views)
        row.axis = .horizontal; row.alignment = .center; row.spacing = 12; row.isUserInteractionEnabled = false
        row.translatesAutoresizingMaskIntoConstraints = false
        control.addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: control.leadingAnchor, constant: 14),
            row.trailingAnchor.constraint(equalTo: control.trailingAnchor, constant: -14),
            row.topAnchor.constraint(equalTo: control.topAnchor, constant: 12),
            row.bottomAnchor.constraint(equalTo: control.bottomAnchor, constant: -12),
        ])
        return control
    }
}

private extension UIFont {
    func boldedFont() -> UIFont {
        guard let desc = fontDescriptor.withSymbolicTraits(.traitBold) else { return self }
        return UIFont(descriptor: desc, size: pointSize)
    }
}

var appVersion: String {
    let short = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? String(localized: "Unknown")
    let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? String(localized: "Unknown")
    #if DEBUG
        return "Tamio \(short) (\(build)) · Debug"
    #else
        return "Tamio \(short) (\(build))"
    #endif
}
