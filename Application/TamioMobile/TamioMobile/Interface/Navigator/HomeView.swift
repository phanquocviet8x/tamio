//
//  HomeView.swift
//  TamioMobile
//
//  Server overview page with a pure UIKit `UICollectionView` card grid & list
//  table (Standard, Telemetry, Compact, List). Each cell owns its own
//  `MonitorSession` Combine subscription so telemetry ticks only repaint the
//  changed card instead of re-evaluating the whole SwiftUI grid.
//

import Combine
import MachineStatus
import MachineStatusView
import SwiftUI
import TamioDesign
import TamioModule
import UIKit

private enum MobileHomeCardStyle: String, CaseIterable, Identifiable {
    case standard
    case telemetry
    case compact
    case list

    static let storageKey = "sb.moe.tamio.homeCardStyle"

    var id: String { rawValue }

    var title: LocalizedStringKey {
        switch self {
        case .standard: "Standard"
        case .telemetry: "Telemetry"
        case .compact: "Compact"
        case .list: "List"
        }
    }

    var systemImage: String {
        switch self {
        case .standard: "rectangle.grid.2x2"
        case .telemetry: "waveform.path.ecg.rectangle"
        case .compact: "square.grid.3x2"
        case .list: "list.bullet.below.rectangle"
        }
    }
}

struct HomeView: View {
    @EnvironmentObject var store: TamioStore
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.isHomeTabActive) private var isHomeTabActive
    @Environment(\.serverActions) private var actions
    @ObservedObject private var live = LiveStatusCenter.shared
    @ObservedObject private var displayStore = HomeDisplayStore.shared
    @StateObject private var orderWatcher = HomeLiveOrderWatcher()

    private var isHomeActive: Bool { isHomeTabActive && scenePhase == .active }

    @AppStorage(MobileHomeCardStyle.storageKey) private var cardStyleRaw = MobileHomeCardStyle.standard.rawValue
    @AppStorage(MobileHomeOverviewDashboard.enabledKey) private var showOverviewDashboard = true

    @State private var search = ""
    @State private var groupFilter: String?
    @State private var selectedMachine: RDMachine.ID?
    @State private var pageWidth: CGFloat = 0
    @State private var showReorderSheet = false
    @Namespace private var stylePickerNamespace

    private var cardStyle: MobileHomeCardStyle {
        MobileHomeCardStyle(rawValue: cardStyleRaw) ?? .standard
    }

    private var sideBySide: Bool { sizeClass == .regular && pageWidth >= 800 }
    private var isWideDashboard: Bool {
        let effectiveWidth = sideBySide && selectedMachine != nil ? max(0, pageWidth - 420) : pageWidth
        return sizeClass == .regular && effectiveWidth >= 760
    }

    private var effectiveCanvasWidth: CGFloat {
        sideBySide && selectedMachine != nil ? max(0, pageWidth - 420) : pageWidth
    }

    private var groups: [String] {
        Set(store.machineGroup.machines.map(\.group))
            .filter { !$0.isEmpty }
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    private var groupFilteredMachines: [RDMachine] {
        store.machineGroup.machines.filter { machine in
            if let groupFilter, machine.group != groupFilter { return false }
            if !search.isEmpty { return machine.isQualifiedForSearch(text: search) }
            return true
        }
    }

    private func arrange(_ machines: [RDMachine]) -> (visible: [RDMachine], hiddenOfflineCount: Int) {
        _ = orderWatcher.revision
        return displayStore.arrange(
            machines,
            sessionLookup: { live.session(for: $0) },
            liveEnabled: live.isEnabled
        )
    }

    private func syncOrderWatcher() {
        let sessions = groupFilteredMachines.compactMap { live.session(for: $0.id) }
        let needsPhase = (displayStore.hideOffline && live.isEnabled) || displayStore.sortOrder.tracksSessionPhase
        let needsMetrics = live.isEnabled && displayStore.sortOrder.tracksLiveMetrics
        orderWatcher.bind(sessions: sessions, needsPhase: needsPhase, needsMetrics: needsMetrics, active: isHomeActive)
    }

    var body: some View {
        let allMachines = store.machineGroup.machines
        let currentGroups = groups
        let groupMachines = groupFilteredMachines
        let arrangedResult = arrange(groupMachines)

        HStack(spacing: 0) {
            cardsCanvas(
                allMachines: allMachines,
                currentGroups: currentGroups,
                groupMachines: groupMachines,
                arranged: arrangedResult
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            if sideBySide, let selectedMachine, store.machineGroup[selectedMachine].isNotPlaceholder() {
                Divider()
                NavigationStack {
                    ServerDetailView(machineID: selectedMachine, embedded: true)
                }
                .id(selectedMachine)
                .frame(width: 420)
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { pageWidth = $0 }
        .appleGroupedBackground()
        .navigationTitle("Home")
        .navigationBarTitleDisplayMode(.large)
        .searchable(text: $search, prompt: Text("Search servers"))
        .navigationDestination(item: Binding(
            get: { sideBySide ? nil : selectedMachine.map(SelectedMachine.init) },
            set: { selectedMachine = $0?.id }
        )) { item in
            ServerDetailView(machineID: item.id)
        }
        .onAppear { syncOrderWatcher() }
        .onChange(of: currentGroups) { _, next in
            if let groupFilter, !next.contains(groupFilter) { self.groupFilter = nil }
        }
        .onChange(of: allMachines.map(\.id)) { _, ids in
            if let selectedMachine, !ids.contains(selectedMachine) {
                self.selectedMachine = nil
            }
            syncOrderWatcher()
        }
        .onChange(of: Set(live.sessions.keys)) { _, _ in syncOrderWatcher() }
        .onChange(of: live.isEnabled) { _, _ in syncOrderWatcher() }
        .onChange(of: displayStore.hideOffline) { _, _ in syncOrderWatcher() }
        .onChange(of: displayStore.sortOrder) { _, _ in syncOrderWatcher() }
        .onChange(of: groupFilter) { _, _ in syncOrderWatcher() }
        .onChange(of: search) { _, _ in syncOrderWatcher() }
        .onChange(of: isHomeActive) { _, _ in syncOrderWatcher() }
        .sheet(isPresented: $showReorderSheet) {
            MobileHomeReorderSheet(
                visibleMachines: arrangedResult.visible,
                allMachines: allMachines,
                redacted: store.machineRedacted
            )
        }
        .task {
            await MachineGeoLocator.shared.backfillMissingRegions(in: store)
        }
        #if DEBUG
        .onAppear {
            if ProcessInfo.processInfo.environment["TAMIO_PREVIEW_OPEN"] == "inspector" {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                    selectedMachine = store.machineGroup.machines.first?.id
                }
            }
        }
        #endif
    }

    @ViewBuilder
    private func cardsCanvas(
        allMachines: [RDMachine],
        currentGroups: [String],
        groupMachines: [RDMachine],
        arranged: (visible: [RDMachine], hiddenOfflineCount: Int)
    ) -> some View {
        if allMachines.isEmpty {
            ContentUnavailableView {
                Label("No Servers Yet", systemImage: "server.rack")
            } description: {
                Text("Add your first SSH server to monitor live metrics, browse SFTP files, and open Ghostty terminals.")
            } actions: {
                Button("New Server") {
                    actions.newServer()
                }
                .appleProminentButton()
            }
        } else if groupMachines.isEmpty {
            ContentUnavailableView.search(text: search)
        } else {
            let machines = arranged.visible
            let hiddenOfflineCount = arranged.hiddenOfflineCount
            let dashboardSessions = groupMachines.compactMap { live.session(for: $0.id) }
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if !currentGroups.isEmpty {
                        HomeSlidingGroupBarHost(
                            groups: currentGroups,
                            selection: groupFilter,
                            active: isHomeActive,
                            reduceMotion: reduceMotion
                        ) { next in
                            HapticsPreference.impact()
                            withAnimation(reduceMotion ? nil : .spring(response: 0.3, dampingFraction: 0.85)) {
                                groupFilter = next
                            }
                        }
                        .frame(height: 40)
                    }

                    if !showOverviewDashboard, live.isEnabled, !groupMachines.isEmpty {
                        HomeKineticFleetStripHost(
                            machines: groupMachines,
                            sessions: dashboardSessions,
                            visibleCount: machines.count,
                            active: isHomeActive,
                            reduceMotion: reduceMotion
                        )
                        .padding(.horizontal, 14)
                        .transition(.opacity.combined(with: .scale(scale: 0.97, anchor: .top)))
                    }

                    if showOverviewDashboard {
                        MobileHomeOverviewDashboard(
                            machines: groupMachines,
                            fleetSize: allMachines.count,
                            sessions: dashboardSessions,
                            isWide: isWideDashboard
                        )
                        .padding(.horizontal, 14)
                        .transition(.opacity.combined(with: .move(edge: .top)))
                    }

                    homeControlsBar(
                        visibleMachines: machines,
                        groupMachines: groupMachines,
                        allMachines: allMachines,
                        sessions: dashboardSessions,
                        hiddenOfflineCount: hiddenOfflineCount
                    )
                    .padding(.horizontal, 16)

                    if machines.isEmpty, hiddenOfflineCount > 0 {
                        ContentUnavailableView {
                            Label(String(localized: "All Servers Offline"), systemImage: "eye.slash")
                        } description: {
                            Text(String(localized: "\(hiddenOfflineCount) offline servers are currently hidden."))
                        } actions: {
                            Button(String(localized: "Show Offline Servers")) {
                                HapticsPreference.impact()
                                withAnimation(reduceMotion ? nil : .spring(response: 0.3, dampingFraction: 0.86)) {
                                    displayStore.hideOffline = false
                                }
                            }
                            .appleProminentButton()
                        }
                        .padding(.vertical, 32)
                    } else {
                        MobileHomeCardsGridHost(
                            machines: machines,
                            allMachines: allMachines,
                            style: cardStyle,
                            liveEnabled: live.isEnabled,
                            sessionVersion: live.sessions.count,
                            redacted: store.machineRedacted,
                            showServerNotes: store.showServerNotes,
                            showRenewalReminder: store.showRenewalReminder,
                            selectedMachine: sideBySide ? selectedMachine : nil,
                            isRegularWidth: sizeClass == .regular,
                            allowsDragReorder: displayStore.sortOrder == .custom && machines.count <= 20 && cardStyle != .list,
                            isHomeActive: isHomeActive,
                            containerWidth: max(0, effectiveCanvasWidth - 28),
                            actions: actions,
                            displayStore: displayStore,
                            onOpenDetail: { id in selectedMachine = id }
                        )
                        .padding(.horizontal, 14)
                    }
                }
                .animation(reduceMotion ? nil : .spring(response: 0.36, dampingFraction: 0.86), value: showOverviewDashboard)
                .padding(.top, 4)
                .padding(.bottom, 28)
            }
            .appleSoftTopEdgeEffect()
        }
    }

    @ViewBuilder
    private func homeControlsBar(
        visibleMachines: [RDMachine],
        groupMachines: [RDMachine],
        allMachines: [RDMachine],
        sessions: [MonitorSession],
        hiddenOfflineCount: Int
    ) -> some View {
        let onlineCount = sessions.filter { $0.phase == .connected && $0.status.hasData }.count

        if sizeClass == .regular {
            HStack(alignment: .center, spacing: 8) {
                overviewTitleCluster(
                    visibleCount: visibleMachines.count,
                    totalCount: groupMachines.count,
                    onlineCount: onlineCount,
                    sessions: sessions,
                    groupMachines: groupMachines
                )

                Spacer(minLength: 8)

                if live.isEnabled {
                    hideOfflineToggleButton(hiddenCount: hiddenOfflineCount, showsLabel: true)
                }
                sortOrderMenu(allMachines: allMachines, showsLabel: true)
                dashboardToggleButton(showsLabel: true)
                cardStyleSwitcher
            }
        } else {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .center, spacing: 8) {
                    overviewTitleCluster(
                        visibleCount: visibleMachines.count,
                        totalCount: groupMachines.count,
                        onlineCount: onlineCount,
                        sessions: sessions,
                        groupMachines: groupMachines
                    )

                    Spacer(minLength: 6)

                    if live.isEnabled {
                        hideOfflineToggleButton(hiddenCount: hiddenOfflineCount, showsLabel: false)
                    }
                    dashboardToggleButton(showsLabel: false)
                }

                HStack(alignment: .center, spacing: 8) {
                    sortOrderMenu(allMachines: allMachines, showsLabel: true)
                    Spacer(minLength: 6)
                    cardStyleSwitcher
                }
            }
            .padding(.top, 2)
        }
    }

    private func overviewTitleCluster(
        visibleCount: Int,
        totalCount: Int,
        onlineCount: Int,
        sessions _: [MonitorSession],
        groupMachines _: [RDMachine]
    ) -> some View {
        MobileHomeTitleClusterHost(
            title: showOverviewDashboard ? String(localized: "Nodes Overview") : String(localized: "Servers"),
            showPulse: showOverviewDashboard && live.isEnabled && totalCount > 0,
            onlineCount: onlineCount,
            visibleCount: visibleCount,
            pulseActive: onlineCount > 0 && isHomeActive && !reduceMotion
        )
        .fixedSize()
    }

    private func hideOfflineToggleButton(hiddenCount: Int, showsLabel: Bool) -> some View {
        MobileHomeHideOfflineHost(
            active: displayStore.hideOffline,
            hiddenCount: hiddenCount,
            showsLabel: showsLabel
        ) {
            HapticsPreference.impact()
            withAnimation(reduceMotion ? nil : .spring(response: 0.3, dampingFraction: 0.86)) {
                displayStore.hideOffline.toggle()
            }
        }
        .fixedSize()
    }

    private func sortOrderMenu(allMachines: [RDMachine], showsLabel: Bool) -> some View {
        MobileHomeSortMenuHost(
            sortOrder: displayStore.sortOrder,
            hasCustomOrder: !displayStore.customOrder.isEmpty,
            showsLabel: showsLabel,
            onSelect: { order in
                HapticsPreference.impact()
                withAnimation(reduceMotion ? nil : .spring(response: 0.3, dampingFraction: 0.86)) {
                    displayStore.sortOrder = order
                }
            },
            onReorder: {
                HapticsPreference.impact()
                showReorderSheet = true
            },
            onReset: {
                HapticsPreference.impact()
                withAnimation(reduceMotion ? nil : .spring(response: 0.3, dampingFraction: 0.86)) {
                    displayStore.resetCustomOrder(allMachines: allMachines)
                    displayStore.sortOrder = .custom
                }
            }
        )
        .fixedSize()
    }

    private func dashboardToggleButton(showsLabel: Bool) -> some View {
        Button {
            HapticsPreference.impact()
            withAnimation(reduceMotion ? nil : .spring(response: 0.34, dampingFraction: 0.86)) {
                showOverviewDashboard.toggle()
            }
        } label: {
            HStack(spacing: 5) {
                HomeOrbitalIconHost(
                    systemName: "globe.asia.australia.fill",
                    tint: showOverviewDashboard ? UIColor.tintColor : .secondaryLabel,
                    orbiting: isHomeActive && !reduceMotion && live.isEnabled && !showOverviewDashboard
                )
                .frame(width: 20, height: 20)
                if showsLabel {
                    Text(String(localized: "Dashboard"))
                        .font(.caption.weight(.medium))
                }
            }
            .foregroundStyle(showOverviewDashboard ? Color.accentColor : Color.secondary)
            .padding(.horizontal, showsLabel ? 10 : 7)
            .padding(.vertical, 5)
            .background(
                showOverviewDashboard
                    ? Color.accentColor.opacity(colorScheme == .dark ? 0.20 : 0.12)
                    : Color(uiColor: .secondarySystemGroupedBackground),
                in: Capsule()
            )
            .overlay(
                Capsule().strokeBorder(
                    showOverviewDashboard ? Color.accentColor.opacity(0.35) : Color.primary.opacity(0.08),
                    lineWidth: 0.6
                )
            )
        }
        .buttonStyle(.plain)
        .accessibilityLabel(showOverviewDashboard
            ? String(localized: "Hide Fleet Overview Dashboard")
            : String(localized: "Show Fleet Overview Dashboard"))
    }

    private var cardStyleSwitcher: some View {
        HomeSlidingStyleSwitcherHost(
            selected: cardStyle,
            showsLabel: sizeClass == .regular,
            reduceMotion: reduceMotion
        ) { next in
            HapticsPreference.impact()
            withAnimation(reduceMotion ? nil : .spring(response: 0.28, dampingFraction: 0.84)) {
                cardStyleRaw = next.rawValue
            }
        }
    }

    private struct SelectedMachine: Identifiable, Hashable { let id: RDMachine.ID }
}

// MARK: - Subtle Fleet Summary Line

private struct FleetStatusLine: View {
    let machines: [RDMachine]
    let sessions: [MonitorSession]
    let isActive: Bool

    @StateObject private var watcher = Watcher()

    private var sessionIDs: [MonitorSession.ID] { sessions.map(\.id) }

    var body: some View {
        let _ = watcher.revision
        let online = sessions.filter { $0.phase == .connected && $0.status.hasData }.count
        let offline = sessions.filter {
            if case .failed = $0.phase { return true }
            return false
        }.count

        HStack(spacing: 8) {
            MobileStatusDot(state: online > 0 ? .online : (offline > 0 ? .offline : .connecting))
            Text("\(online) of \(machines.count) online")
                .font(.caption.weight(.medium).monospacedDigit())
                .foregroundStyle(.secondary)
            if offline > 0 {
                Text("·")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                Text("\(offline) offline")
                    .font(.caption.weight(.medium).monospacedDigit())
                    .foregroundStyle(.red)
            }
        }
        .onAppear { watcher.bind(sessions, active: isActive) }
        .onChange(of: sessionIDs) { _, _ in watcher.bind(sessions, active: isActive) }
        .onChange(of: isActive) { _, active in watcher.bind(sessions, active: active) }
    }

    @MainActor
    private final class Watcher: ObservableObject {
        @Published var revision = 0
        private var boundIDs: [MonitorSession.ID] = []
        private var boundActive = false
        private var cancellables = Set<AnyCancellable>()
        private let trigger = PassthroughSubject<Void, Never>()
        private var triggerCancellable: AnyCancellable?

        func bind(_ sessions: [MonitorSession], active: Bool) {
            let ids = sessions.map(\.id)
            guard ids != boundIDs || active != boundActive else { return }
            let resumed = active && !boundActive && !boundIDs.isEmpty
            boundIDs = ids
            boundActive = active
            cancellables.removeAll()
            triggerCancellable?.cancel()
            triggerCancellable = nil
            guard active, !sessions.isEmpty else { return }
            if resumed { revision &+= 1 }
            triggerCancellable = trigger
                .debounce(for: .milliseconds(250), scheduler: RunLoop.main)
                .sink { [weak self] in self?.revision &+= 1 }
            for session in sessions {
                session.$phase
                    .dropFirst()
                    .combineLatest(session.$lastUpdate.map { $0 != nil }.removeDuplicates())
                    .sink { [weak self] _, _ in self?.trigger.send(()) }
                    .store(in: &cancellables)
            }
        }
    }
}

// MARK: - Thin UIViewRepresentable Bridge for UIKit Card Grid

private struct MobileHomeCardsGridHost: UIViewRepresentable {
    let machines: [RDMachine]
    let allMachines: [RDMachine]
    let style: MobileHomeCardStyle
    let liveEnabled: Bool
    let sessionVersion: Int
    let redacted: RDMachine.RedactedLevel
    let showServerNotes: Bool
    let showRenewalReminder: Bool
    let selectedMachine: RDMachine.ID?
    let isRegularWidth: Bool
    let allowsDragReorder: Bool
    let isHomeActive: Bool
    let containerWidth: CGFloat
    let actions: ServerActionHandlers
    let displayStore: HomeDisplayStore
    let onOpenDetail: (RDMachine.ID) -> Void

    func makeUIView(context _: Context) -> MobileHomeCardsGridUIView {
        let view = MobileHomeCardsGridUIView()
        apply(to: view)
        return view
    }

    func updateUIView(_ uiView: MobileHomeCardsGridUIView, context _: Context) {
        apply(to: uiView)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: MobileHomeCardsGridUIView, context _: Context) -> CGSize? {
        let width = max(1, proposal.width ?? (containerWidth > 0 ? containerWidth : 340))
        let height = uiView.computedContentHeight(for: width)
        return CGSize(width: width, height: height)
    }

    private func apply(to uiView: MobileHomeCardsGridUIView) {
        uiView.actions = actions
        uiView.displayStore = displayStore
        uiView.onOpenDetail = onOpenDetail
        uiView.configure(
            machines: machines,
            allMachines: allMachines,
            style: style,
            liveEnabled: liveEnabled,
            sessionVersion: sessionVersion,
            redacted: redacted,
            showServerNotes: showServerNotes,
            showRenewalReminder: showRenewalReminder,
            selectedMachine: selectedMachine,
            isRegularWidth: isRegularWidth,
            allowsDragReorder: allowsDragReorder,
            isHomeActive: isHomeActive
        )
    }
}

// MARK: - Pure UIKit Card Grid & List Table

private enum HomeCardHelpers {
    enum DotState {
        case online, connecting, offline, idle

        var color: UIColor {
            switch self {
            case .online: return RXNativeColor.success
            case .connecting: return .systemOrange
            case .offline: return RXNativeColor.danger
            case .idle: return .secondaryLabel.withAlphaComponent(0.45)
            }
        }
    }

    static func subtitleText(machine: RDMachine, session: MonitorSession?, redacted: RDMachine.RedactedLevel) -> String {
        if let session, session.phase == .connected, session.status.hasData {
            let release = shortOSRelease(session.status.system.releaseName)
            let uptime = session.status.system.uptimeSec > 0 ? String(localized: "up \(RXFormat.duration(session.status.system.uptimeSec))") : ""
            if !release.isEmpty || !uptime.isEmpty {
                return (!release.isEmpty && !uptime.isEmpty) ? "\(release) · \(uptime)" : (release.isEmpty ? uptime : release)
            }
        }
        return displayAddress(machine, redacted: redacted)
    }

    static func dotState(for session: MonitorSession?) -> DotState {
        guard let session else { return .idle }
        switch session.phase {
        case .connected: return session.status.hasData ? .online : .connecting
        case .connecting: return .connecting
        case .failed, .closed: return .offline
        }
    }

    static func railColor(for session: MonitorSession?) -> UIColor {
        guard let session else { return .secondaryLabel.withAlphaComponent(0.30) }
        switch session.phase {
        case .connected: return session.status.hasData ? RXNativeColor.success : .systemOrange
        case .connecting: return .systemOrange
        case .failed, .closed: return RXNativeColor.danger
        }
    }

    static func metricTint(for fraction: Double, empty: Bool) -> UIColor {
        if empty { return .secondaryLabel }
        if fraction >= 0.85 { return RXNativeColor.danger }
        if fraction >= 0.65 { return .systemOrange }
        return RXNativeColor.accent
    }

    static func shortOSRelease(_ raw: String) -> String {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return "" }
        if let paren = text.range(of: " (") {
            text = String(text[..<paren.lowerBound])
        }
        return text
            .replacingOccurrences(of: " GNU/Linux", with: "")
            .replacingOccurrences(of: " Linux", with: "")
            .replacingOccurrences(of: " LTS", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func networkStats(_ status: ServerStatus) -> (up: Double, down: Double, upTotal: Double, downTotal: Double) {
        var physUp = 0, physDown = 0, physUpTotal = 0, physDownTotal = 0
        var allUp = 0, allDown = 0, allUpTotal = 0, allDownTotal = 0
        var hasPhysical = false
        for el in status.network.elements {
            allUp &+= el.txBytesPerSec
            allDown &+= el.rxBytesPerSec
            allUpTotal &+= el.txBytesTotal
            allDownTotal &+= el.rxBytesTotal
            if !NetworkFilter.isVirtual(el.device) {
                hasPhysical = true
                physUp &+= el.txBytesPerSec
                physDown &+= el.rxBytesPerSec
                physUpTotal &+= el.txBytesTotal
                physDownTotal &+= el.rxBytesTotal
            }
        }
        if hasPhysical {
            return (Double(physUp), Double(physDown), Double(physUpTotal), Double(physDownTotal))
        }
        return (Double(allUp), Double(allDown), Double(allUpTotal), Double(allDownTotal))
    }

    static func displayAddress(_ machine: RDMachine, redacted: RDMachine.RedactedLevel) -> String {
        guard redacted == .none else { return "••••••" }
        let suffix = (machine.remotePort.isEmpty || machine.remotePort == "22") ? "" : ":\(machine.remotePort)"
        return "\(machine.remoteAddress)\(suffix)"
    }

    static func displayName(_ machine: RDMachine, redacted: RDMachine.RedactedLevel) -> String {
        redacted == .all ? "••••••" : machine.name
    }

    static func textHeight(_ text: String, font: UIFont, width: CGFloat) -> CGFloat {
        guard !text.isEmpty, width > 8 else { return 0 }
        let rect = (text as NSString).boundingRect(
            with: CGSize(width: width, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: [.font: font],
            context: nil
        )
        return ceil(rect.height)
    }

    @MainActor
    static func contextMenu(for machineID: RDMachine.ID, actions: ServerActionHandlers?) -> UIMenu {
        let primary = UIMenu(options: .displayInline, children: [
            UIAction(title: String(localized: "Open Terminal"), image: UIImage(systemName: "terminal")) { _ in
                actions?.openTerminal(machineID)
            },
            UIAction(title: String(localized: "Open Files"), image: UIImage(systemName: "folder")) { _ in
                actions?.openFiles(machineID)
            },
            UIAction(title: String(localized: "Open Monitor"), image: UIImage(systemName: "waveform.path.ecg")) { _ in
                actions?.openMonitor(machineID)
            },
            UIAction(title: String(localized: "New Terminal"), image: UIImage(systemName: "plus.rectangle")) { _ in
                TerminalManager.shared.begin(for: machineID, force: true)
            },
        ])
        let secondary = UIMenu(options: .displayInline, children: [
            UIAction(title: String(localized: "Edit…"), image: UIImage(systemName: "pencil")) { _ in
                actions?.edit(machineID)
            },
            UIAction(title: String(localized: "Duplicate"), image: UIImage(systemName: "plus.square.on.square")) { _ in
                ServerActions.duplicate(machineID)
            },
            UIAction(title: String(localized: "Copy Address"), image: UIImage(systemName: "doc.on.doc")) { _ in
                ServerActions.copyAddress(machineID)
            },
            UIAction(title: String(localized: "Copy SSH Command"), image: UIImage(systemName: "chevron.left.forwardslash.chevron.right")) { _ in
                ServerActions.copyCommand(machineID)
            },
            UIAction(title: String(localized: "Forget Host Key…"), image: UIImage(systemName: "key.slash")) { _ in
                ServerActions.forgetHostKey(machineID)
            },
        ])
        let danger = UIMenu(options: .displayInline, children: [
            UIAction(title: String(localized: "Delete…"), image: UIImage(systemName: "trash"), attributes: .destructive) { _ in
                ServerActions.delete([machineID])
            },
        ])
        return UIMenu(children: [primary, secondary, danger])
    }
}

// MARK: - CoreGraphics Micro Views

private final class HomeCapsuleBarUIView: UIView {
    private var primary: Double = 0
    private var secondary: Double = 0
    private var tint: UIColor = RXNativeColor.accent
    private var secondaryOpacity: CGFloat = 0.28

    override var intrinsicContentSize: CGSize { CGSize(width: UIView.noIntrinsicMetric, height: 5) }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = false
        backgroundColor = .clear
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    func update(primary: Double, secondary: Double = 0, tint: UIColor) {
        self.primary = max(0, min(1, primary))
        self.secondary = max(0, min(max(0, 1 - self.primary), secondary))
        self.tint = tint
        secondaryOpacity = traitCollection.userInterfaceStyle == .dark ? 0.34 : 0.26
        setNeedsDisplay()
    }

    override func draw(_: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext(), bounds.width > 1, bounds.height > 1 else { return }
        let radius = bounds.height * 0.5
        let isDark = traitCollection.userInterfaceStyle == .dark
        let trackColor = UIColor.label.withAlphaComponent(isDark ? 0.12 : 0.08).resolvedColor(with: traitCollection)
        ctx.addPath(UIBezierPath(roundedRect: bounds, cornerRadius: radius).cgPath)
        ctx.setFillColor(trackColor.cgColor)
        ctx.fillPath()

        let resolvedTint = tint.resolvedColor(with: traitCollection)
        if secondary > 0.01 {
            let totalW = min(bounds.width, max(4, bounds.width * CGFloat(primary + secondary)))
            ctx.addPath(UIBezierPath(roundedRect: CGRect(x: 0, y: 0, width: totalW, height: bounds.height), cornerRadius: radius).cgPath)
            ctx.setFillColor(resolvedTint.withAlphaComponent(secondaryOpacity).cgColor)
            ctx.fillPath()
        }
        if primary > 0.005 {
            let primW = min(bounds.width, max(4, bounds.width * CGFloat(primary)))
            ctx.addPath(UIBezierPath(roundedRect: CGRect(x: 0, y: 0, width: primW, height: bounds.height), cornerRadius: radius).cgPath)
            ctx.setFillColor(resolvedTint.cgColor)
            ctx.fillPath()
        }
    }
}

private final class HomeRingGaugeUIView: UIView {
    private var fraction: Double = 0
    private var tint: UIColor = RXNativeColor.accent
    private let percentLabel = UILabel()

    override var intrinsicContentSize: CGSize { CGSize(width: 42, height: 42) }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = false
        backgroundColor = .clear
        percentLabel.font = .monospacedDigitSystemFont(ofSize: 10, weight: .semibold)
        percentLabel.textColor = .label
        percentLabel.textAlignment = .center
        percentLabel.translatesAutoresizingMaskIntoConstraints = false
        addSubview(percentLabel)
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: 42),
            heightAnchor.constraint(equalToConstant: 42),
            percentLabel.centerXAnchor.constraint(equalTo: centerXAnchor),
            percentLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    func update(percent: Double, tint: UIColor) {
        fraction = max(0, min(1, percent / 100.0))
        self.tint = tint
        percentLabel.text = "\(Int(percent.rounded()))%"
        setNeedsDisplay()
    }

    override func draw(_: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext() else { return }
        let lineWidth: CGFloat = 4.2
        let center = CGPoint(x: bounds.midX, y: bounds.midY)
        let radius = max(1, min(bounds.width, bounds.height) * 0.5 - lineWidth * 0.5)
        let track = UIColor.label.withAlphaComponent(traitCollection.userInterfaceStyle == .dark ? 0.14 : 0.08)
            .resolvedColor(with: traitCollection)
        ctx.setLineWidth(lineWidth)
        ctx.setStrokeColor(track.cgColor)
        ctx.addArc(center: center, radius: radius, startAngle: 0, endAngle: .pi * 2, clockwise: false)
        ctx.strokePath()

        if fraction > 0.005 {
            let start = -CGFloat.pi / 2
            let end = start + CGFloat.pi * 2 * CGFloat(max(0.02, fraction))
            ctx.setStrokeColor(tint.resolvedColor(with: traitCollection).cgColor)
            ctx.setLineCap(.round)
            ctx.addArc(center: center, radius: radius, startAngle: start, endAngle: end, clockwise: false)
            ctx.strokePath()
        }
    }
}

// MARK: - Pure UIKit Home Header & Filter Pills

private struct MobileHomeTitleClusterHost: UIViewRepresentable {
    let title: String
    let showPulse: Bool
    let onlineCount: Int
    let visibleCount: Int
    let pulseActive: Bool

    func makeUIView(context _: Context) -> MobileHomeTitleClusterUIView {
        MobileHomeTitleClusterUIView()
    }

    func updateUIView(_ uiView: MobileHomeTitleClusterUIView, context _: Context) {
        uiView.configure(title: title, showPulse: showPulse, onlineCount: onlineCount, visibleCount: visibleCount, pulseActive: pulseActive)
    }

    func sizeThatFits(_: ProposedViewSize, uiView: MobileHomeTitleClusterUIView, context _: Context) -> CGSize? {
        let size = uiView.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize)
        return CGSize(width: ceil(size.width), height: ceil(size.height))
    }
}

@MainActor
private final class MobileHomeTitleClusterUIView: UIView {
    private let titleLabel = UILabel()
    private let pill = UIView()
    private let dot = UIView()
    private let countLabel = UILabel()
    private var pulseActive = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        let baseHeadline = UIFont.preferredFont(forTextStyle: .headline)
        let desc = baseHeadline.fontDescriptor.addingAttributes([.traits: [UIFontDescriptor.TraitKey.weight: UIFont.Weight.semibold]])
        titleLabel.font = UIFont(descriptor: desc, size: baseHeadline.pointSize)
        titleLabel.textColor = .label

        pill.backgroundColor = .secondarySystemGroupedBackground
        pill.layer.cornerCurve = .continuous
        pill.layer.borderWidth = 0.5

        dot.layer.cornerRadius = 3.5
        dot.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([dot.widthAnchor.constraint(equalToConstant: 7), dot.heightAnchor.constraint(equalToConstant: 7)])

        countLabel.font = .monospacedDigitSystemFont(ofSize: 12, weight: .semibold)
        countLabel.textColor = .secondaryLabel

        let pillStack = UIStackView(arrangedSubviews: [dot, countLabel])
        pillStack.axis = .horizontal
        pillStack.alignment = .center
        pillStack.spacing = 5
        pillStack.translatesAutoresizingMaskIntoConstraints = false
        pill.addSubview(pillStack)
        NSLayoutConstraint.activate([
            pillStack.leadingAnchor.constraint(equalTo: pill.leadingAnchor, constant: 8),
            pillStack.trailingAnchor.constraint(equalTo: pill.trailingAnchor, constant: -8),
            pillStack.topAnchor.constraint(equalTo: pill.topAnchor, constant: 3),
            pillStack.bottomAnchor.constraint(equalTo: pill.bottomAnchor, constant: -3),
        ])

        let row = UIStackView(arrangedSubviews: [titleLabel, pill])
        row.axis = .horizontal
        row.alignment = .center
        row.spacing = 8
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: leadingAnchor),
            row.trailingAnchor.constraint(equalTo: trailingAnchor),
            row.topAnchor.constraint(equalTo: topAnchor),
            row.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (self: MobileHomeTitleClusterUIView, _) in
            self.updateBorder()
        }
        updateBorder()
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        pill.layer.cornerRadius = pill.bounds.height * 0.5
    }

    private func updateBorder() {
        let dark = traitCollection.userInterfaceStyle == .dark
        pill.layer.borderColor = UIColor.label.withAlphaComponent(dark ? 0.08 : 0.06).cgColor
    }

    func configure(title: String, showPulse: Bool, onlineCount: Int, visibleCount: Int, pulseActive: Bool) {
        titleLabel.text = title
        dot.isHidden = !showPulse
        if showPulse {
            dot.backgroundColor = onlineCount > 0 ? .systemGreen : .secondaryLabel.withAlphaComponent(0.45)
            countLabel.text = "\(onlineCount)/\(visibleCount)"
            if self.pulseActive != pulseActive {
                self.pulseActive = pulseActive
                dot.layer.removeAnimation(forKey: "pulse")
                if pulseActive {
                    let anim = CABasicAnimation(keyPath: "opacity")
                    anim.fromValue = 1.0
                    anim.toValue = 0.45
                    anim.duration = 1.1
                    anim.autoreverses = true
                    anim.repeatCount = .infinity
                    dot.layer.add(anim, forKey: "pulse")
                }
            }
        } else {
            self.pulseActive = false
            dot.layer.removeAnimation(forKey: "pulse")
            countLabel.text = "\(visibleCount)"
        }
        invalidateIntrinsicContentSize()
    }
}

private struct MobileHomeHideOfflineHost: UIViewRepresentable {
    let active: Bool
    let hiddenCount: Int
    let showsLabel: Bool
    let onTap: () -> Void

    func makeUIView(context _: Context) -> MobileHomeHideOfflineUIView {
        MobileHomeHideOfflineUIView()
    }

    func updateUIView(_ uiView: MobileHomeHideOfflineUIView, context _: Context) {
        uiView.onTap = onTap
        uiView.configure(active: active, hiddenCount: hiddenCount, showsLabel: showsLabel)
    }

    func sizeThatFits(_: ProposedViewSize, uiView: MobileHomeHideOfflineUIView, context _: Context) -> CGSize? {
        let size = uiView.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize)
        return CGSize(width: ceil(size.width), height: ceil(size.height))
    }
}

@MainActor
private final class MobileHomeHideOfflineUIView: UIControl {
    var onTap: (() -> Void)?
    private let icon = UIImageView()
    private let label = UILabel()
    private let countLabel = UILabel()
    private var active = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        layer.cornerCurve = .continuous
        layer.borderWidth = 0.6

        icon.contentMode = .scaleAspectFit
        label.font = .systemFont(ofSize: 12, weight: .medium)
        countLabel.font = .monospacedDigitSystemFont(ofSize: 10.5, weight: .bold)

        let row = UIStackView(arrangedSubviews: [icon, label, countLabel])
        row.axis = .horizontal
        row.alignment = .center
        row.spacing = 5
        row.isUserInteractionEnabled = false
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            row.topAnchor.constraint(equalTo: topAnchor, constant: 6.5),
            row.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -6.5),
        ])
        addAction(UIAction { [weak self] _ in self?.onTap?() }, for: .touchUpInside)
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (self: MobileHomeHideOfflineUIView, _) in
            self.applyColors()
        }
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        layer.cornerRadius = bounds.height * 0.5
    }

    func configure(active: Bool, hiddenCount: Int, showsLabel: Bool) {
        self.active = active
        let cfg = UIImage.SymbolConfiguration(pointSize: 11.5, weight: .semibold)
        icon.image = UIImage(systemName: active ? "eye.slash.fill" : "eye.slash", withConfiguration: cfg)
        label.text = String(localized: "Hide Offline")
        label.isHidden = !showsLabel
        countLabel.text = "\(hiddenCount)"
        countLabel.isHidden = !(active && hiddenCount > 0)
        accessibilityLabel = active ? String(localized: "Show offline servers") : String(localized: "Hide offline servers")
        applyColors()
        invalidateIntrinsicContentSize()
    }

    private func applyColors() {
        let dark = traitCollection.userInterfaceStyle == .dark
        let fg: UIColor = active ? .tintColor : .secondaryLabel
        icon.tintColor = fg
        label.textColor = fg
        countLabel.textColor = fg
        backgroundColor = active
            ? UIColor.tintColor.withAlphaComponent(dark ? 0.20 : 0.12)
            : .secondarySystemGroupedBackground
        layer.borderColor = (active ? UIColor.tintColor.withAlphaComponent(0.35) : UIColor.label.withAlphaComponent(0.08)).cgColor
    }
}

private struct MobileHomeSortMenuHost: UIViewRepresentable {
    let sortOrder: HomeSortOrder
    let hasCustomOrder: Bool
    let showsLabel: Bool
    let onSelect: (HomeSortOrder) -> Void
    let onReorder: () -> Void
    let onReset: () -> Void

    func makeUIView(context _: Context) -> MobileHomeSortMenuUIView {
        MobileHomeSortMenuUIView()
    }

    func updateUIView(_ uiView: MobileHomeSortMenuUIView, context _: Context) {
        uiView.onSelect = onSelect
        uiView.onReorder = onReorder
        uiView.onReset = onReset
        uiView.configure(sortOrder: sortOrder, hasCustomOrder: hasCustomOrder, showsLabel: showsLabel)
    }

    func sizeThatFits(_: ProposedViewSize, uiView: MobileHomeSortMenuUIView, context _: Context) -> CGSize? {
        let size = uiView.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize)
        return CGSize(width: ceil(size.width), height: ceil(size.height))
    }
}

@MainActor
private final class MobileHomeSortMenuUIView: UIButton {
    var onSelect: ((HomeSortOrder) -> Void)?
    var onReorder: (() -> Void)?
    var onReset: (() -> Void)?
    private var sortOrder: HomeSortOrder = .custom
    private var hasCustomOrder = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        layer.cornerCurve = .continuous
        layer.borderWidth = 0.6
        showsMenuAsPrimaryAction = true
        accessibilityLabel = String(localized: "Sort Servers")
        menu = UIMenu(children: [
            UIDeferredMenuElement.uncached { [weak self] completion in
                completion(self?.buildMenu() ?? [])
            },
        ])
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (self: MobileHomeSortMenuUIView, _) in
            self.applyStyle(showsLabel: self.currentShowsLabel)
        }
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    private var currentShowsLabel = true

    override func layoutSubviews() {
        super.layoutSubviews()
        layer.cornerRadius = bounds.height * 0.5
    }

    func configure(sortOrder: HomeSortOrder, hasCustomOrder: Bool, showsLabel: Bool) {
        self.sortOrder = sortOrder
        self.hasCustomOrder = hasCustomOrder
        currentShowsLabel = showsLabel
        applyStyle(showsLabel: showsLabel)
        invalidateIntrinsicContentSize()
    }

    private func applyStyle(showsLabel: Bool) {
        let isCustom = sortOrder == .custom
        let dark = traitCollection.userInterfaceStyle == .dark
        let fg: UIColor = isCustom ? .secondaryLabel : .tintColor
        var cfg = UIButton.Configuration.plain()
        cfg.baseForegroundColor = fg
        cfg.contentInsets = NSDirectionalEdgeInsets(top: 6.5, leading: 10, bottom: 6.5, trailing: 10)
        cfg.image = UIImage(systemName: "arrow.up.arrow.down", withConfiguration: UIImage.SymbolConfiguration(pointSize: 11, weight: .semibold))
        cfg.imagePadding = 5
        if showsLabel {
            var attrs = AttributeContainer()
            attrs.font = .systemFont(ofSize: 12, weight: .medium)
            cfg.attributedTitle = AttributedString(sortOrder.shortTitle, attributes: attrs)
        }
        configuration = cfg
        backgroundColor = isCustom
            ? .secondarySystemGroupedBackground
            : UIColor.tintColor.withAlphaComponent(dark ? 0.20 : 0.12)
        layer.borderColor = (isCustom ? UIColor.label.withAlphaComponent(0.08) : UIColor.tintColor.withAlphaComponent(0.35)).cgColor
    }

    private func buildMenu() -> [UIMenuElement] {
        let orderActions: [UIMenuElement] = HomeSortOrder.allCases.map { order in
            UIAction(
                title: order.title,
                image: UIImage(systemName: sortOrder == order ? "checkmark" : order.systemImage)
            ) { [weak self] _ in
                self?.onSelect?(order)
            }
        }
        var extra: [UIMenuElement] = [
            UIAction(title: String(localized: "Reorder Servers…"), image: UIImage(systemName: "line.3.horizontal")) { [weak self] _ in
                self?.onReorder?()
            },
        ]
        if hasCustomOrder {
            extra.append(UIAction(title: String(localized: "Reset Custom Order"), image: UIImage(systemName: "arrow.counterclockwise")) { [weak self] _ in
                self?.onReset?()
            })
        }
        return [
            UIMenu(options: .displayInline, children: orderActions),
            UIMenu(options: .displayInline, children: extra),
        ]
    }
}

private struct HomeLivePulseDotHost: UIViewRepresentable {
    let color: UIColor
    let active: Bool

    func makeUIView(context _: Context) -> HomeLivePulseDotUIView {
        HomeLivePulseDotUIView()
    }

    func updateUIView(_ uiView: HomeLivePulseDotUIView, context _: Context) {
        uiView.configure(color: color, active: active)
    }
}

private final class HomeLivePulseDotUIView: UIView {
    private let dot = UIView()
    private let halo = CAShapeLayer()

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        halo.bounds = CGRect(x: 0, y: 0, width: 10, height: 10)
        halo.path = UIBezierPath(ovalIn: CGRect(x: 1, y: 1, width: 8, height: 8)).cgPath
        halo.fillColor = UIColor.clear.cgColor
        halo.lineWidth = 1.3
        halo.opacity = 0
        layer.addSublayer(halo)

        dot.layer.cornerRadius = 3
        dot.translatesAutoresizingMaskIntoConstraints = false
        addSubview(dot)
        NSLayoutConstraint.activate([
            dot.widthAnchor.constraint(equalToConstant: 6),
            dot.heightAnchor.constraint(equalToConstant: 6),
            dot.centerXAnchor.constraint(equalTo: centerXAnchor),
            dot.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        halo.position = CGPoint(x: bounds.midX, y: bounds.midY)
    }

    func configure(color: UIColor, active: Bool) {
        dot.backgroundColor = color
        halo.strokeColor = color.withAlphaComponent(0.6).resolvedColor(with: traitCollection).cgColor
        halo.removeAllAnimations()
        guard active else {
            halo.opacity = 0
            return
        }
        let scale = CABasicAnimation(keyPath: "transform.scale")
        scale.fromValue = 0.8
        scale.toValue = 2.15
        let opacity = CABasicAnimation(keyPath: "opacity")
        opacity.fromValue = 0.85
        opacity.toValue = 0.0
        let group = CAAnimationGroup()
        group.animations = [scale, opacity]
        group.duration = 1.6
        group.repeatCount = .infinity
        group.timingFunction = CAMediaTimingFunction(name: .easeOut)
        halo.add(group, forKey: "sonar")
    }
}

// MARK: - Kinetic UIKit Home Top Chrome

private struct HomeSlidingGroupBarHost: UIViewRepresentable {
    let groups: [String]
    let selection: String?
    let active: Bool
    let reduceMotion: Bool
    let onSelect: (String?) -> Void

    func makeUIView(context _: Context) -> HomeSlidingGroupBarUIView {
        HomeSlidingGroupBarUIView()
    }

    func updateUIView(_ uiView: HomeSlidingGroupBarUIView, context _: Context) {
        uiView.onSelect = onSelect
        uiView.configure(groups: groups, selection: selection, active: active, reduceMotion: reduceMotion)
    }
}

@MainActor
private final class HomeSlidingGroupBarUIView: UIView {
    var onSelect: ((String?) -> Void)?

    private let picker = RXMailCategoryPickerView(compact: false, scrollEnabled: true, horizontalPadding: 16)
    private var lastGroups: [String] = []
    private var currentSelection: String?

    override init(frame: CGRect) {
        super.init(frame: frame)
        picker.translatesAutoresizingMaskIntoConstraints = false
        picker.onSelect = { [weak self] id in
            self?.onSelect?(id == "__ALL__" ? nil : id)
        }
        addSubview(picker)
        NSLayoutConstraint.activate([
            picker.leadingAnchor.constraint(equalTo: leadingAnchor),
            picker.trailingAnchor.constraint(equalTo: trailingAnchor),
            picker.topAnchor.constraint(equalTo: topAnchor),
            picker.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    func configure(groups: [String], selection: String?, active _: Bool, reduceMotion: Bool) {
        let changed = groups != lastGroups || selection != currentSelection
        guard changed else { return }
        let selectionChanged = selection != currentSelection
        lastGroups = groups
        currentSelection = selection

        let items: [RXMailPickerItem] = [
            RXMailPickerItem(id: "__ALL__", title: String(localized: "All"), systemImage: "tray.full.fill", tint: .systemBlue, showsTitleWhenUnselected: true),
        ] + groups.map { grp in
            RXMailPickerItem(id: grp, title: grp, systemImage: "square.stack.3d.up.fill", tint: RXNativeColor.accent, showsTitleWhenUnselected: true)
        }
        picker.configure(items: items, selectedID: selection ?? "__ALL__", animated: selectionChanged && !reduceMotion)
    }
}

private struct HomeKineticFleetStripHost: UIViewRepresentable {
    let machines: [RDMachine]
    let sessions: [MonitorSession]
    let visibleCount: Int
    let active: Bool
    let reduceMotion: Bool

    func makeUIView(context _: Context) -> HomeKineticFleetStripUIView {
        HomeKineticFleetStripUIView()
    }

    func updateUIView(_ uiView: HomeKineticFleetStripUIView, context _: Context) {
        uiView.configure(machines: machines, sessions: sessions, visibleCount: visibleCount, active: active, reduceMotion: reduceMotion)
    }
}

@MainActor
private final class HomeKineticFleetStripUIView: UIView {
    private let card = RXGlassSurfaceView(style: .regular, cornerRadius: 18)
    private let aurora = CAGradientLayer()
    private let outerHalo = CAShapeLayer()
    private let innerHalo = CAShapeLayer()
    private let dot = UIView()
    private let headline = UILabel()
    private let subBadge = HomeBadgeLabel(insets: UIEdgeInsets(top: 3, left: 8, bottom: 3, right: 8))
    private let healthTrack = UIView()
    private let onlineBar = CALayer()
    private let connectingBar = CALayer()
    private let offlineBar = CALayer()
    private let sheen = CAGradientLayer()

    private var onlineFrac: CGFloat = 0
    private var connFrac: CGFloat = 0
    private var offFrac: CGFloat = 0
    private var statusTint: UIColor = .systemBlue
    private var animActive = false
    private var shouldPulseNow = false
    private var lastCountText = ""
    private var hasPlayedEntrance = false
    private var cancellables = Set<AnyCancellable>()
    private var boundSessionIDs: [MonitorSession.ID] = []
    private var lastMachines: [RDMachine] = []
    private var lastSessions: [MonitorSession] = []
    private var lastVisibleCount = 0

    override init(frame: CGRect) {
        super.init(frame: frame)
        card.translatesAutoresizingMaskIntoConstraints = false
        addSubview(card)

        aurora.type = .radial
        aurora.startPoint = CGPoint(x: 0.0, y: 0.2)
        aurora.endPoint = CGPoint(x: 0.9, y: 1.0)
        card.contentView.layer.insertSublayer(aurora, at: 0)

        let dotHolder = UIView()
        dotHolder.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([dotHolder.widthAnchor.constraint(equalToConstant: 14), dotHolder.heightAnchor.constraint(equalToConstant: 14)])
        for halo in [outerHalo, innerHalo] {
            halo.frame = CGRect(x: 0, y: 0, width: 14, height: 14)
            halo.path = UIBezierPath(ovalIn: CGRect(x: 2, y: 2, width: 10, height: 10)).cgPath
            halo.fillColor = UIColor.clear.cgColor
            halo.lineWidth = 1.3
            halo.opacity = 0
            dotHolder.layer.addSublayer(halo)
        }
        dot.layer.cornerRadius = 4
        dot.translatesAutoresizingMaskIntoConstraints = false
        dotHolder.addSubview(dot)
        NSLayoutConstraint.activate([
            dot.widthAnchor.constraint(equalToConstant: 8),
            dot.heightAnchor.constraint(equalToConstant: 8),
            dot.centerXAnchor.constraint(equalTo: dotHolder.centerXAnchor),
            dot.centerYAnchor.constraint(equalTo: dotHolder.centerYAnchor),
        ])

        headline.font = .monospacedDigitSystemFont(ofSize: 13.5, weight: .semibold)
        headline.textColor = .label

        subBadge.font = .systemFont(ofSize: 11, weight: .semibold)
        subBadge.layer.cornerRadius = 9
        subBadge.layer.masksToBounds = true
        subBadge.setContentHuggingPriority(.required, for: .horizontal)

        let topRow = UIStackView(arrangedSubviews: [dotHolder, headline, UIView(), subBadge])
        topRow.axis = .horizontal
        topRow.alignment = .center
        topRow.spacing = 8

        healthTrack.backgroundColor = .tertiarySystemGroupedBackground
        healthTrack.layer.cornerRadius = 3
        healthTrack.clipsToBounds = true
        healthTrack.translatesAutoresizingMaskIntoConstraints = false
        healthTrack.heightAnchor.constraint(equalToConstant: 6).isActive = true

        onlineBar.backgroundColor = UIColor.systemGreen.cgColor
        connectingBar.backgroundColor = UIColor.systemOrange.cgColor
        offlineBar.backgroundColor = UIColor.systemRed.cgColor
        for seg in [onlineBar, connectingBar, offlineBar] {
            seg.cornerRadius = 3
            healthTrack.layer.addSublayer(seg)
        }
        sheen.colors = [
            UIColor.white.withAlphaComponent(0.0).cgColor,
            UIColor.white.withAlphaComponent(0.38).cgColor,
            UIColor.white.withAlphaComponent(0.0).cgColor,
        ]
        sheen.startPoint = CGPoint(x: 0, y: 0.5)
        sheen.endPoint = CGPoint(x: 1, y: 0.5)
        healthTrack.layer.addSublayer(sheen)

        let stack = UIStackView(arrangedSubviews: [topRow, healthTrack])
        stack.axis = .vertical
        stack.spacing = 9
        stack.translatesAutoresizingMaskIntoConstraints = false
        card.contentView.addSubview(stack)

        NSLayoutConstraint.activate([
            card.leadingAnchor.constraint(equalTo: leadingAnchor),
            card.trailingAnchor.constraint(equalTo: trailingAnchor),
            card.topAnchor.constraint(equalTo: topAnchor),
            card.bottomAnchor.constraint(equalTo: bottomAnchor),

            stack.leadingAnchor.constraint(equalTo: card.contentView.leadingAnchor, constant: 13),
            stack.trailingAnchor.constraint(equalTo: card.contentView.trailingAnchor, constant: -13),
            stack.topAnchor.constraint(equalTo: card.contentView.topAnchor, constant: 11),
            stack.bottomAnchor.constraint(equalTo: card.contentView.bottomAnchor, constant: -11),
        ])
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: Self, _) in
            view.applyColors()
        }
        applyColors()
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    override var intrinsicContentSize: CGSize {
        CGSize(width: UIView.noIntrinsicMetric, height: 60)
    }

    func configure(machines: [RDMachine], sessions: [MonitorSession], visibleCount: Int, active: Bool, reduceMotion: Bool) {
        lastMachines = machines
        lastSessions = sessions
        lastVisibleCount = visibleCount
        animActive = active && !reduceMotion

        let ids = sessions.map(\.id)
        if ids != boundSessionIDs {
            boundSessionIDs = ids
            cancellables.removeAll()
            for session in sessions {
                session.$phase
                    .receive(on: RunLoop.main)
                    .sink { [weak self] _ in self?.refreshMetrics() }
                    .store(in: &cancellables)
                session.$lastUpdate
                    .receive(on: RunLoop.main)
                    .sink { [weak self] _ in self?.refreshMetrics() }
                    .store(in: &cancellables)
            }
        }
        refreshMetrics()
        if animActive, !hasPlayedEntrance {
            hasPlayedEntrance = true
            card.alpha = 1
            card.transform = CGAffineTransform(translationX: 0, y: 10).scaledBy(x: 0.97, y: 0.97)
            UIView.animate(
                withDuration: 0.44,
                delay: 0.04,
                usingSpringWithDamping: 0.78,
                initialSpringVelocity: 0.4,
                options: [.allowUserInteraction]
            ) {
                self.card.transform = .identity
            }
        }
    }

    private func refreshMetrics() {
        let total = max(1, lastMachines.count)
        let online = lastSessions.filter { $0.phase == .connected && $0.status.hasData }.count
        let offline = lastSessions.filter {
            if case .failed = $0.phase { return true }
            return false
        }.count
        let connecting = max(0, lastSessions.count - online - offline)

        onlineFrac = CGFloat(online) / CGFloat(total)
        connFrac = CGFloat(connecting) / CGFloat(total)
        offFrac = CGFloat(offline) / CGFloat(total)

        if online == lastMachines.count && online > 0 {
            statusTint = .systemGreen
        } else if online > 0 {
            statusTint = .systemOrange
        } else if connecting > 0 {
            statusTint = RXNativeColor.accent
        } else if offline > 0 {
            statusTint = .systemRed
        } else {
            statusTint = .secondaryLabel
        }

        let nextText = String(localized: "\(online) / \(lastVisibleCount) online")
        if nextText != lastCountText {
            let hadPrior = !lastCountText.isEmpty
            lastCountText = nextText
            headline.rxSetNumericText(nextText, animated: animActive && hadPrior)
        }

        if offline > 0 {
            subBadge.text = String(localized: "\(offline) offline")
            subBadge.textColor = .systemRed
            subBadge.backgroundColor = UIColor.systemRed.withAlphaComponent(0.13)
            subBadge.isHidden = false
        } else if connecting > 0 {
            subBadge.text = String(localized: "Connecting…")
            subBadge.textColor = RXNativeColor.accent
            subBadge.backgroundColor = RXNativeColor.accent.withAlphaComponent(0.13)
            subBadge.isHidden = false
        } else if online > 0 {
            subBadge.text = String(localized: "Healthy")
            subBadge.textColor = .systemGreen
            subBadge.backgroundColor = UIColor.systemGreen.withAlphaComponent(0.13)
            subBadge.isHidden = false
        } else {
            subBadge.isHidden = true
        }

        shouldPulseNow = animActive && (online > 0 || connecting > 0)
        applyColors()
        layoutSegments(animated: animActive)
        syncAnimations(shouldPulse: shouldPulseNow)
    }

    private func applyColors() {
        let isDark = traitCollection.userInterfaceStyle == .dark
        dot.backgroundColor = statusTint
        outerHalo.strokeColor = statusTint.withAlphaComponent(0.55).resolvedColor(with: traitCollection).cgColor
        innerHalo.strokeColor = statusTint.withAlphaComponent(0.45).resolvedColor(with: traitCollection).cgColor
        // Keep fleet card neutral untinted glass per Apple HIG; status dot & health bar carry semantic color.
        card.setGlassTint(nil)
        aurora.colors = [
            UIColor.white.withAlphaComponent(isDark ? 0.05 : 0.24).resolvedColor(with: traitCollection).cgColor,
            UIColor.clear.cgColor,
        ]
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        aurora.frame = card.contentView.bounds
        CATransaction.commit()
        layoutSegments(animated: false)
        ensureSheenAnimation()
    }

    private func ensureSheenAnimation() {
        guard shouldPulseNow, sheen.animation(forKey: "sheen") == nil else { return }
        let trackW = healthTrack.bounds.width
        guard trackW > 24 else { return }
        sheen.opacity = 1
        let bandW: CGFloat = max(48, trackW * 0.32)
        sheen.frame = CGRect(x: -bandW, y: 0, width: bandW, height: healthTrack.bounds.height)
        let sweep = CABasicAnimation(keyPath: "position.x")
        sweep.fromValue = -bandW * 0.5
        sweep.toValue = trackW + bandW * 0.5
        sweep.duration = 2.6
        sweep.repeatCount = .infinity
        sweep.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        sheen.add(sweep, forKey: "sheen")
    }

    private func layoutSegments(animated: Bool) {
        let w = healthTrack.bounds.width
        let h = healthTrack.bounds.height
        guard w > 2 else { return }
        let ow = onlineFrac > 0 ? max(h, w * onlineFrac) : 0
        let cw = connFrac > 0 ? max(h, w * connFrac) : 0
        let fw = offFrac > 0 ? max(h, w * offFrac) : 0

        let apply = {
            self.onlineBar.frame = CGRect(x: 0, y: 0, width: min(w, ow), height: h)
            let cx = ow > 0 ? ow + 2 : 0
            self.connectingBar.frame = CGRect(x: min(w, cx), y: 0, width: max(0, min(w - cx, cw)), height: h)
            let fx = (ow > 0 ? ow + 2 : 0) + (cw > 0 ? cw + 2 : 0)
            self.offlineBar.frame = CGRect(x: min(w, fx), y: 0, width: max(0, min(w - fx, fw)), height: h)
        }
        CATransaction.begin()
        if animated {
            CATransaction.setAnimationDuration(0.38)
            CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeOut))
        } else {
            CATransaction.setDisableActions(true)
        }
        apply()
        CATransaction.commit()
    }

    private func syncAnimations(shouldPulse: Bool) {
        for layer in [outerHalo, innerHalo, aurora, sheen] {
            layer.removeAllAnimations()
        }
        guard shouldPulse else {
            outerHalo.opacity = 0
            innerHalo.opacity = 0
            sheen.opacity = 0
            return
        }
        for (idx, halo) in [outerHalo, innerHalo].enumerated() {
            let scale = CABasicAnimation(keyPath: "transform.scale")
            scale.fromValue = 0.75
            scale.toValue = 2.15
            let opacity = CABasicAnimation(keyPath: "opacity")
            opacity.fromValue = 0.8
            opacity.toValue = 0.0
            let group = CAAnimationGroup()
            group.animations = [scale, opacity]
            group.duration = 1.9
            group.beginTime = CACurrentMediaTime() + Double(idx) * 0.95
            group.repeatCount = .infinity
            group.timingFunction = CAMediaTimingFunction(name: .easeOut)
            halo.add(group, forKey: "sonar")
        }

        let drift = CABasicAnimation(keyPath: "startPoint")
        drift.fromValue = CGPoint(x: -0.1, y: 0.0)
        drift.toValue = CGPoint(x: 0.65, y: 0.45)
        drift.duration = 4.2
        drift.autoreverses = true
        drift.repeatCount = .infinity
        drift.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        aurora.add(drift, forKey: "drift")

        let trackW = healthTrack.bounds.width
        if trackW > 24 {
            sheen.opacity = 1
            let bandW: CGFloat = max(48, trackW * 0.32)
            sheen.frame = CGRect(x: -bandW, y: 0, width: bandW, height: healthTrack.bounds.height)
            let sweep = CABasicAnimation(keyPath: "position.x")
            sweep.fromValue = -bandW * 0.5
            sweep.toValue = trackW + bandW * 0.5
            sweep.duration = 2.6
            sweep.repeatCount = .infinity
            sweep.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            sheen.add(sweep, forKey: "sheen")
        }
    }
}

private final class HomeBadgeLabel: UILabel {
    private let insets: UIEdgeInsets

    init(insets: UIEdgeInsets) {
        self.insets = insets
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    override func drawText(in rect: CGRect) {
        super.drawText(in: rect.inset(by: insets))
    }

    override var intrinsicContentSize: CGSize {
        let base = super.intrinsicContentSize
        return CGSize(width: base.width + insets.left + insets.right, height: base.height + insets.top + insets.bottom)
    }
}

private struct HomeOrbitalIconHost: UIViewRepresentable {
    let systemName: String
    let tint: UIColor
    let orbiting: Bool

    func makeUIView(context _: Context) -> HomeOrbitalIconUIView {
        HomeOrbitalIconUIView()
    }

    func updateUIView(_ uiView: HomeOrbitalIconUIView, context _: Context) {
        uiView.configure(systemName: systemName, tint: tint, orbiting: orbiting)
    }
}

@MainActor
private final class HomeOrbitalIconUIView: UIView {
    private let icon = UIImageView()
    private let orbitRing = CAShapeLayer()

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        orbitRing.fillColor = UIColor.clear.cgColor
        orbitRing.lineWidth = 1.2
        orbitRing.strokeStart = 0.0
        orbitRing.strokeEnd = 0.32
        orbitRing.lineCap = .round
        orbitRing.opacity = 0
        layer.addSublayer(orbitRing)

        icon.contentMode = .scaleAspectFit
        icon.translatesAutoresizingMaskIntoConstraints = false
        addSubview(icon)
        NSLayoutConstraint.activate([
            icon.centerXAnchor.constraint(equalTo: centerXAnchor),
            icon.centerYAnchor.constraint(equalTo: centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 12),
            icon.heightAnchor.constraint(equalToConstant: 12),
        ])
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        orbitRing.frame = bounds
        orbitRing.path = UIBezierPath(ovalIn: bounds.insetBy(dx: 1, dy: 1)).cgPath
    }

    func configure(systemName: String, tint: UIColor, orbiting: Bool) {
        icon.image = UIImage(systemName: systemName)
        icon.preferredSymbolConfiguration = .init(pointSize: 11.5, weight: .semibold)
        icon.tintColor = tint
        orbitRing.strokeColor = tint.withAlphaComponent(0.7).resolvedColor(with: traitCollection).cgColor
        orbitRing.removeAllAnimations()
        guard orbiting else {
            orbitRing.opacity = 0
            return
        }
        orbitRing.opacity = 1
        let rot = CABasicAnimation(keyPath: "transform.rotation.z")
        rot.fromValue = 0
        rot.toValue = Double.pi * 2
        rot.duration = 2.8
        rot.repeatCount = .infinity
        orbitRing.add(rot, forKey: "orbit")
    }
}

private struct HomeSlidingStyleSwitcherHost: UIViewRepresentable {
    let selected: MobileHomeCardStyle
    let showsLabel: Bool
    let reduceMotion: Bool
    let onSelect: (MobileHomeCardStyle) -> Void

    func makeUIView(context _: Context) -> HomeSlidingStyleSwitcherUIView {
        HomeSlidingStyleSwitcherUIView()
    }

    func updateUIView(_ uiView: HomeSlidingStyleSwitcherUIView, context _: Context) {
        uiView.onSelect = onSelect
        uiView.configure(selected: selected, showsLabel: showsLabel, reduceMotion: reduceMotion)
    }

    func sizeThatFits(_: ProposedViewSize, uiView: HomeSlidingStyleSwitcherUIView, context _: Context) -> CGSize? {
        uiView.preferredSize
    }
}

@MainActor
private final class HomeSlidingStyleSwitcherUIView: UIView {
    var onSelect: ((MobileHomeCardStyle) -> Void)?

    private let picker = RXMailCategoryPickerView(compact: true, scrollEnabled: false)
    private var current: MobileHomeCardStyle = .standard
    private let items: [RXMailPickerItem] = [
        RXMailPickerItem(id: MobileHomeCardStyle.standard.rawValue, title: String(localized: "Standard"), systemImage: "rectangle.grid.2x2.fill", tint: .systemBlue),
        RXMailPickerItem(id: MobileHomeCardStyle.telemetry.rawValue, title: String(localized: "Telemetry"), systemImage: "waveform.path.ecg.rectangle.fill", tint: .systemIndigo),
        RXMailPickerItem(id: MobileHomeCardStyle.compact.rawValue, title: String(localized: "Compact"), systemImage: "square.grid.3x2.fill", tint: .systemTeal),
        RXMailPickerItem(id: MobileHomeCardStyle.list.rawValue, title: String(localized: "List"), systemImage: "list.bullet.below.rectangle", tint: .systemPurple),
    ]

    var preferredSize: CGSize { picker.preferredSize }

    override var intrinsicContentSize: CGSize { picker.preferredSize }

    override init(frame: CGRect) {
        super.init(frame: frame)
        picker.translatesAutoresizingMaskIntoConstraints = false
        picker.onSelect = { [weak self] id in
            guard let style = MobileHomeCardStyle(rawValue: id) else { return }
            self?.onSelect?(style)
        }
        addSubview(picker)
        NSLayoutConstraint.activate([
            picker.leadingAnchor.constraint(equalTo: leadingAnchor),
            picker.trailingAnchor.constraint(equalTo: trailingAnchor),
            picker.topAnchor.constraint(equalTo: topAnchor),
            picker.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        picker.configure(items: items, selectedID: current.rawValue, animated: false)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    func configure(selected: MobileHomeCardStyle, showsLabel _: Bool, reduceMotion: Bool) {
        let changed = current != selected
        current = selected
        picker.configure(items: items, selectedID: selected.rawValue, animated: changed && !reduceMotion)
        if changed {
            invalidateIntrinsicContentSize()
        }
    }
}

private final class HomeCPUSparklineUIView: UIView {
    private var values: [Double] = []
    private var tint: UIColor = RXNativeColor.accent

    override var intrinsicContentSize: CGSize { CGSize(width: UIView.noIntrinsicMetric, height: 32) }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = false
        backgroundColor = .clear
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    func update(values: [Double], tint: UIColor) {
        self.values = values
        self.tint = tint
        setNeedsDisplay()
    }

    override func draw(_: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext(), bounds.width > 4, bounds.height > 4 else { return }
        let w = bounds.width
        let h = bounds.height

        ctx.setStrokeColor(UIColor.separator.withAlphaComponent(0.35).resolvedColor(with: traitCollection).cgColor)
        ctx.setLineWidth(0.5)
        ctx.move(to: CGPoint(x: 0, y: h - 1))
        ctx.addLine(to: CGPoint(x: w, y: h - 1))
        ctx.strokePath()

        guard !values.isEmpty else { return }
        let padTop: CGFloat = 4
        let padBottom: CGFloat = 3
        let usableH = max(1, h - padTop - padBottom)
        let resolved = tint.resolvedColor(with: traitCollection)
        if values.count == 1 {
            let clamped = max(0, min(100, values[0])) / 100.0
            let pt = CGPoint(x: w - 4, y: h - padBottom - CGFloat(clamped) * usableH)
            ctx.setFillColor(resolved.withAlphaComponent(0.22).cgColor)
            ctx.fillEllipse(in: CGRect(x: pt.x - 5, y: pt.y - 5, width: 10, height: 10))
            ctx.setFillColor(resolved.cgColor)
            ctx.fillEllipse(in: CGRect(x: pt.x - 2.5, y: pt.y - 2.5, width: 5, height: 5))
            return
        }
        let stepX = (w - 4) / CGFloat(max(1, values.count - 1))

        let line = CGMutablePath()
        let area = CGMutablePath()
        var lastPoint = CGPoint.zero
        for (i, raw) in values.enumerated() {
            let clamped = max(0, min(100, raw)) / 100.0
            let pt = CGPoint(x: CGFloat(i) * stepX, y: h - padBottom - CGFloat(clamped) * usableH)
            if i == 0 {
                line.move(to: pt)
                area.move(to: CGPoint(x: pt.x, y: h - 1))
                area.addLine(to: pt)
            } else {
                line.addLine(to: pt)
                area.addLine(to: pt)
            }
            lastPoint = pt
        }
        area.addLine(to: CGPoint(x: lastPoint.x, y: h - 1))
        area.closeSubpath()

        ctx.saveGState()
        ctx.addPath(area)
        ctx.clip()
        if let grad = CGGradient(
            colorsSpace: CGColorSpaceCreateDeviceRGB(),
            colors: [resolved.withAlphaComponent(0.24).cgColor, resolved.withAlphaComponent(0.01).cgColor] as CFArray,
            locations: [0, 1]
        ) {
            ctx.drawLinearGradient(grad, start: CGPoint(x: 0, y: padTop), end: CGPoint(x: 0, y: h - 1), options: [])
        }
        ctx.restoreGState()

        ctx.addPath(line)
        ctx.setStrokeColor(resolved.cgColor)
        ctx.setLineWidth(1.5)
        ctx.setLineJoin(.round)
        ctx.setLineCap(.round)
        ctx.strokePath()

        ctx.setFillColor(resolved.cgColor)
        ctx.fillEllipse(in: CGRect(x: lastPoint.x - 2.5, y: lastPoint.y - 2.5, width: 5, height: 5))
    }
}

private final class HomeListHeaderReusableView: UICollectionReusableView {
    static let reuseID = "HomeListHeaderReusableView"

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = UIColor.tertiarySystemGroupedBackground.withAlphaComponent(0.85)
        let row = UIStackView()
        row.axis = .horizontal
        row.alignment = .center
        row.spacing = 12
        row.translatesAutoresizingMaskIntoConstraints = false

        func makeHeader(_ text: String, width: CGFloat? = nil, align: NSTextAlignment = .left) -> UILabel {
            let l = UILabel()
            l.text = text
            l.font = .systemFont(ofSize: 10.5, weight: .semibold)
            l.textColor = .tertiaryLabel
            l.textAlignment = align
            if let width {
                l.translatesAutoresizingMaskIntoConstraints = false
                l.widthAnchor.constraint(equalToConstant: width).isActive = true
            }
            return l
        }

        let server = makeHeader(String(localized: "Server"))
        let metrics = UIStackView(arrangedSubviews: [
            makeHeader(String(localized: "CPU"), width: 78),
            makeHeader(String(localized: "Memory"), width: 78),
            makeHeader(String(localized: "Disk"), width: 78),
            makeHeader(String(localized: "Network"), width: 74, align: .right),
        ])
        metrics.axis = .horizontal
        metrics.spacing = 12
        let spacer = UIView()
        spacer.translatesAutoresizingMaskIntoConstraints = false
        spacer.widthAnchor.constraint(equalToConstant: 30).isActive = true

        row.addArrangedSubview(server)
        row.addArrangedSubview(UIView())
        row.addArrangedSubview(metrics)
        row.addArrangedSubview(spacer)
        addSubview(row)

        let hairline = UIView()
        hairline.backgroundColor = .separator.withAlphaComponent(0.45)
        hairline.translatesAutoresizingMaskIntoConstraints = false
        addSubview(hairline)

        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            row.topAnchor.constraint(equalTo: topAnchor),
            row.bottomAnchor.constraint(equalTo: bottomAnchor),
            hairline.leadingAnchor.constraint(equalTo: leadingAnchor),
            hairline.trailingAnchor.constraint(equalTo: trailingAnchor),
            hairline.bottomAnchor.constraint(equalTo: bottomAnchor),
            hairline.heightAnchor.constraint(equalToConstant: 0.5),
        ])
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }
}

// MARK: - Collection View Host

@MainActor
private final class MobileHomeCardsGridUIView: UIView, UICollectionViewDataSource, UICollectionViewDelegateFlowLayout, UICollectionViewDragDelegate, UICollectionViewDropDelegate {
    private let flowLayout = UICollectionViewFlowLayout()
    private let collectionView: UICollectionView

    var actions: ServerActionHandlers?
    var displayStore: HomeDisplayStore?
    var onOpenDetail: ((RDMachine.ID) -> Void)?

    private var machines: [RDMachine] = []
    private var allMachines: [RDMachine] = []
    private var style: MobileHomeCardStyle = .standard
    private var liveEnabled = true
    private var sessionVersion = 0
    private var redacted: RDMachine.RedactedLevel = .none
    private var showServerNotes = true
    private var showRenewalReminder = true
    private var selectedMachine: RDMachine.ID?
    private var isRegularWidth = false
    private var allowsDragReorder = false
    private var isHomeActive = true
    private var swapPreferences: [RDMachine.ID: Bool] = [:]
    private var netTotalPreferences: [RDMachine.ID: Bool] = [:]
    private var lastSignature = ""
    private var lastLayoutWidth: CGFloat = 0

    override init(frame: CGRect) {
        collectionView = UICollectionView(frame: .zero, collectionViewLayout: flowLayout)
        super.init(frame: frame)
        backgroundColor = .clear

        collectionView.backgroundColor = .clear
        collectionView.isScrollEnabled = false
        collectionView.dataSource = self
        collectionView.delegate = self
        collectionView.dragDelegate = self
        collectionView.dropDelegate = self
        collectionView.translatesAutoresizingMaskIntoConstraints = false
        collectionView.register(HomeStandardCardCell.self, forCellWithReuseIdentifier: HomeStandardCardCell.reuseID)
        collectionView.register(HomeTelemetryCardCell.self, forCellWithReuseIdentifier: HomeTelemetryCardCell.reuseID)
        collectionView.register(HomeCompactCardCell.self, forCellWithReuseIdentifier: HomeCompactCardCell.reuseID)
        collectionView.register(HomeListRowCell.self, forCellWithReuseIdentifier: HomeListRowCell.reuseID)
        collectionView.register(
            HomeListHeaderReusableView.self,
            forSupplementaryViewOfKind: UICollectionView.elementKindSectionHeader,
            withReuseIdentifier: HomeListHeaderReusableView.reuseID
        )

        addSubview(collectionView)
        NSLayoutConstraint.activate([
            collectionView.leadingAnchor.constraint(equalTo: leadingAnchor),
            collectionView.trailingAnchor.constraint(equalTo: trailingAnchor),
            collectionView.topAnchor.constraint(equalTo: topAnchor),
            collectionView.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])

        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (self: Self, _) in
            self.updateListContainerChrome()
            self.collectionView.reloadData()
        }
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        if abs(bounds.width - lastLayoutWidth) > 0.5 {
            lastLayoutWidth = bounds.width
            flowLayout.invalidateLayout()
        }
    }

    func configure(
        machines: [RDMachine],
        allMachines: [RDMachine],
        style: MobileHomeCardStyle,
        liveEnabled: Bool,
        sessionVersion: Int,
        redacted: RDMachine.RedactedLevel,
        showServerNotes: Bool,
        showRenewalReminder: Bool,
        selectedMachine: RDMachine.ID?,
        isRegularWidth: Bool,
        allowsDragReorder: Bool,
        isHomeActive: Bool
    ) {
        let sig = [
            machines.map { m in
                let s = liveEnabled ? LiveStatusCenter.shared.session(for: m.id) : nil
                let stateTag: String = {
                    guard let s else { return "none" }
                    switch s.phase {
                    case .connected: return s.status.hasData ? "on" : "wait"
                    case .connecting: return "conn"
                    case let .failed(reason): return "fail:\(reason.hashValue)"
                    case .closed: return "closed"
                    }
                }()
                let subLen = (s?.status.system.releaseName.count ?? 0) + ((s?.status.system.uptimeSec ?? 0) > 0 ? 10 : 0)
                return "\(m.id.uuidString)|\(m.name)|\(m.remoteAddress)|\(m.remotePort)|\(m.trimmedComment)|\(m.regionCode ?? "")|\(m.renewalDate?.timeIntervalSince1970 ?? 0)|\(m.renewalEnabled)|\(stateTag)|\(subLen)"
            }.joined(separator: ";"),
            style.rawValue,
            "\(liveEnabled)",
            "\(sessionVersion)",
            "\(redacted)",
            "\(showServerNotes)",
            "\(showRenewalReminder)",
            selectedMachine?.uuidString ?? "none",
            "\(isRegularWidth)",
            "\(allowsDragReorder)",
            "\(isHomeActive)",
        ].joined(separator: "#")

        self.machines = machines
        self.allMachines = allMachines
        self.style = style
        self.liveEnabled = liveEnabled
        self.sessionVersion = sessionVersion
        self.redacted = redacted
        self.showServerNotes = showServerNotes
        self.showRenewalReminder = showRenewalReminder
        self.selectedMachine = selectedMachine
        self.isRegularWidth = isRegularWidth
        self.allowsDragReorder = allowsDragReorder
        self.isHomeActive = isHomeActive
        collectionView.dragInteractionEnabled = allowsDragReorder

        updateListContainerChrome()
        guard sig != lastSignature else { return }
        lastSignature = sig
        flowLayout.minimumInteritemSpacing = interitemSpacing()
        flowLayout.minimumLineSpacing = lineSpacing()
        collectionView.reloadData()
        invalidateIntrinsicContentSize()
    }

    private func updateListContainerChrome() {
        let isDark = traitCollection.userInterfaceStyle == .dark
        if style == .list {
            collectionView.backgroundColor = .secondarySystemGroupedBackground
            collectionView.layer.cornerRadius = 16
            collectionView.layer.cornerCurve = .continuous
            collectionView.layer.borderWidth = 0.5
            collectionView.layer.borderColor = UIColor.label.withAlphaComponent(isDark ? 0.08 : 0.07)
                .resolvedColor(with: traitCollection).cgColor
            collectionView.clipsToBounds = true
        } else {
            collectionView.backgroundColor = .clear
            collectionView.layer.cornerRadius = 0
            collectionView.layer.borderWidth = 0
            collectionView.clipsToBounds = false
        }
    }

    private func columnCount(for width: CGFloat) -> Int {
        switch style {
        case .list: return 1
        case .standard, .telemetry:
            if !isRegularWidth { return 1 }
            return max(1, Int((width + 12) / 322))
        case .compact:
            if !isRegularWidth { return 2 }
            return max(2, Int((width + 10) / 215))
        }
    }

    private func interitemSpacing() -> CGFloat {
        switch style {
        case .list: return 0
        case .standard, .telemetry: return isRegularWidth ? 12 : 10
        case .compact: return 10
        }
    }

    private func lineSpacing() -> CGFloat {
        style == .list ? 0 : 10
    }

    private func itemWidth(for containerWidth: CGFloat) -> CGFloat {
        let cols = columnCount(for: containerWidth)
        let spacing = interitemSpacing()
        return max(120, floor((containerWidth - spacing * CGFloat(cols - 1)) / CGFloat(cols)))
    }

    private func estimatedItemHeight(for machine: RDMachine, width: CGFloat) -> CGFloat {
        let name = HomeCardHelpers.displayName(machine, redacted: redacted)
        let session = liveEnabled ? LiveStatusCenter.shared.session(for: machine.id) : nil
        let failedReason: String? = {
            guard let session, case let .failed(reason) = session.phase, !session.status.hasData else { return nil }
            return reason
        }()

        switch style {
        case .standard:
            let nameH = max(18, HomeCardHelpers.textHeight(name, font: .preferredFont(forTextStyle: .subheadline).bolded(), width: width - 58))
            let notesH: CGFloat = (showServerNotes && !machine.trimmedComment.isEmpty)
                ? HomeCardHelpers.textHeight(machine.trimmedComment, font: .preferredFont(forTextStyle: .caption2), width: width - 86) + 4
                : 0
            let bodyExtra: CGFloat = failedReason.map {
                max(0, HomeCardHelpers.textHeight($0, font: .preferredFont(forTextStyle: .caption1), width: width - 72) - 18)
            } ?? 0
            return max(148, 130 + nameH + notesH + bodyExtra)
        case .telemetry:
            let nameH = max(20, HomeCardHelpers.textHeight(name, font: .preferredFont(forTextStyle: .subheadline).bolded(), width: max(80, width - 58)))
            let hasLiveData = session?.phase == .connected && session?.status.hasData == true
            let subText = HomeCardHelpers.subtitleText(machine: machine, session: session, redacted: redacted)
            let hasLogo = hasLiveData && !((session?.status.system.releaseName ?? "").isEmpty)
            let subFont: UIFont = hasLiveData
                ? .preferredFont(forTextStyle: .caption1)
                : .monospacedSystemFont(ofSize: 11.5, weight: .regular)
            let subH = max(30, HomeCardHelpers.textHeight(subText, font: subFont, width: max(80, width - (hasLogo ? 84 : 68))))
            if hasLiveData {
                // top(12) + header(nameH + 5 + subH) + 10 + rings(94) + 10 + spark(68) + 10 + divider(0.5) + 8 + footer(20) + bottom(10)
                return max(298, ceil(238 + nameH + subH))
            }
            let bannerH: CGFloat = failedReason.map {
                max(18, HomeCardHelpers.textHeight($0, font: .preferredFont(forTextStyle: .caption1), width: max(80, width - 72)))
            } ?? 18
            // top(12) + header + 10 + banner(max(44, bannerH + 24)) + 10 + divider(0.5) + 8 + footer(20) + bottom(10)
            return max(176, ceil(106 + nameH + subH + max(44, bannerH + 24)))
        case .compact:
            let nameH = max(16, HomeCardHelpers.textHeight(name, font: .preferredFont(forTextStyle: .caption1).bolded(), width: width - 42))
            let bodyExtra: CGFloat = failedReason.map {
                max(0, HomeCardHelpers.textHeight($0, font: .systemFont(ofSize: 10), width: width - 46) - 14)
            } ?? 0
            return max(108, 92 + nameH + bodyExtra)
        case .list:
            let flagW: CGFloat = machine.countryFlag != nil ? 28 : 0
            let titleWidth = isRegularWidth ? max(120, width - 460) : max(88, width - (20 + 9 + flagW + 8 + 116 + 8 + 28))
            let nameH = max(18, HomeCardHelpers.textHeight(name, font: .preferredFont(forTextStyle: .subheadline).bolded(), width: titleWidth))
            let hasLiveData = session?.phase == .connected && session?.status.hasData == true
            let subText = HomeCardHelpers.subtitleText(machine: machine, session: session, redacted: redacted)
            let hasLogo = hasLiveData && !((session?.status.system.releaseName ?? "").isEmpty)
            let subFont: UIFont = hasLiveData
                ? .preferredFont(forTextStyle: .caption2)
                : .monospacedSystemFont(ofSize: 10.5, weight: .regular)
            let subH = max(14, HomeCardHelpers.textHeight(subText, font: subFont, width: max(68, titleWidth - (hasLogo ? 16 : 0))))
            return max(58, ceil(22 + nameH + 2 + subH))
        }
    }

    private func rowAlignedHeight(at index: Int, containerWidth: CGFloat) -> CGFloat {
        let cols = columnCount(for: containerWidth)
        let w = itemWidth(for: containerWidth)
        if cols <= 1 || machines.isEmpty {
            guard machines.indices.contains(index) else { return 148 }
            return estimatedItemHeight(for: machines[index], width: w)
        }
        let rowStart = (index / cols) * cols
        let rowEnd = min(machines.count, rowStart + cols)
        var maxH: CGFloat = 0
        for i in rowStart ..< rowEnd {
            maxH = max(maxH, estimatedItemHeight(for: machines[i], width: w))
        }
        return maxH
    }

    func computedContentHeight(for width: CGFloat) -> CGFloat {
        guard !machines.isEmpty, width > 10 else { return 0 }
        let cols = columnCount(for: width)
        let rowSpacing = lineSpacing()
        var total: CGFloat = (style == .list && isRegularWidth) ? 31 : 0
        var rowStart = 0
        while rowStart < machines.count {
            total += rowAlignedHeight(at: rowStart, containerWidth: width)
            rowStart += cols
            if rowStart < machines.count { total += rowSpacing }
        }
        return total
    }

    // MARK: UICollectionViewDataSource

    func numberOfSections(in _: UICollectionView) -> Int { 1 }

    func collectionView(_: UICollectionView, numberOfItemsInSection _: Int) -> Int {
        machines.count
    }

    func collectionView(_ collectionView: UICollectionView, viewForSupplementaryElementOfKind kind: String, at indexPath: IndexPath) -> UICollectionReusableView {
        collectionView.dequeueReusableSupplementaryView(ofKind: kind, withReuseIdentifier: HomeListHeaderReusableView.reuseID, for: indexPath)
    }

    func collectionView(_ collectionView: UICollectionView, layout _: UICollectionViewLayout, referenceSizeForHeaderInSection _: Int) -> CGSize {
        if style == .list && isRegularWidth {
            return CGSize(width: collectionView.bounds.width, height: 31)
        }
        return .zero
    }

    func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        let machine = machines[indexPath.item]
        let session = liveEnabled ? LiveStatusCenter.shared.session(for: machine.id) : nil
        let isSelected = selectedMachine == machine.id

        if isHomeActive {
            // Prioritizing refresh happens lazily inside `MachineStatusView`'s internal API when needed.
            _ = session
        }

        switch style {
        case .standard:
            let cell = collectionView.dequeueReusableCell(withReuseIdentifier: HomeStandardCardCell.reuseID, for: indexPath) as! HomeStandardCardCell
            cell.configure(
                machine: machine,
                session: session,
                liveEnabled: liveEnabled,
                redacted: redacted,
                showNotes: showServerNotes,
                showRenewal: showRenewalReminder,
                isSelected: isSelected,
                showsSwap: swapPreferences[machine.id] ?? false,
                showsNetTotals: netTotalPreferences[machine.id] ?? false,
                actions: actions,
                onToggleSwap: { [weak self] next in self?.swapPreferences[machine.id] = next },
                onToggleNetTotals: { [weak self] next in self?.netTotalPreferences[machine.id] = next }
            )
            return cell
        case .telemetry:
            let cell = collectionView.dequeueReusableCell(withReuseIdentifier: HomeTelemetryCardCell.reuseID, for: indexPath) as! HomeTelemetryCardCell
            cell.onLayoutNeedsRefresh = { [weak self] in
                guard let self else { return }
                self.flowLayout.invalidateLayout()
                self.invalidateIntrinsicContentSize()
            }
            cell.configure(
                machine: machine,
                session: session,
                liveEnabled: liveEnabled,
                redacted: redacted,
                isSelected: isSelected,
                actions: actions
            )
            return cell
        case .compact:
            let cell = collectionView.dequeueReusableCell(withReuseIdentifier: HomeCompactCardCell.reuseID, for: indexPath) as! HomeCompactCardCell
            cell.configure(
                machine: machine,
                session: session,
                liveEnabled: liveEnabled,
                redacted: redacted,
                isSelected: isSelected,
                actions: actions
            )
            return cell
        case .list:
            let cell = collectionView.dequeueReusableCell(withReuseIdentifier: HomeListRowCell.reuseID, for: indexPath) as! HomeListRowCell
            cell.onLayoutNeedsRefresh = { [weak self] in
                guard let self else { return }
                self.flowLayout.invalidateLayout()
                self.invalidateIntrinsicContentSize()
            }
            cell.configure(
                machine: machine,
                session: session,
                liveEnabled: liveEnabled,
                redacted: redacted,
                isSelected: isSelected,
                isWide: isRegularWidth,
                showsDivider: indexPath.item < machines.count - 1,
                actions: actions
            )
            return cell
        }
    }

    func collectionView(_ collectionView: UICollectionView, layout _: UICollectionViewLayout, sizeForItemAt indexPath: IndexPath) -> CGSize {
        let width = max(120, collectionView.bounds.width > 10 ? collectionView.bounds.width : bounds.width)
        return CGSize(width: itemWidth(for: width), height: rowAlignedHeight(at: indexPath.item, containerWidth: width))
    }

    func collectionView(_: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        guard machines.indices.contains(indexPath.item) else { return }
        let machineID = machines[indexPath.item].id
        if !isRegularWidth, let nav = enclosingNavigationController() {
            let detailVC = ServerDetailViewController(machineID: machineID, embedded: false, actions: actions ?? .ios)
            detailVC.navigationItem.largeTitleDisplayMode = .never
            detailVC.applyZoomTransition { [weak self] in
                guard let self,
                      let idx = self.machines.firstIndex(where: { $0.id == machineID }),
                      let cell = self.collectionView.cellForItem(at: IndexPath(item: idx, section: 0))
                else { return nil }
                return cell.contentView
            }
            nav.pushViewController(detailVC, animated: true)
            return
        }
        onOpenDetail?(machineID)
    }

    private func enclosingNavigationController() -> UINavigationController? {
        var responder: UIResponder? = self
        while let current = responder {
            if let vc = current as? UIViewController, let nav = vc.navigationController {
                return nav
            }
            responder = current.next
        }
        return nil
    }

    func collectionView(_: UICollectionView, contextMenuConfigurationForItemAt indexPath: IndexPath, point _: CGPoint) -> UIContextMenuConfiguration? {
        guard machines.indices.contains(indexPath.item) else { return nil }
        let id = machines[indexPath.item].id
        let acts = actions
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { _ in
            HomeCardHelpers.contextMenu(for: id, actions: acts)
        }
    }

    // MARK: Drag & Drop Reorder

    func collectionView(_: UICollectionView, itemsForBeginning _: UIDragSession, at indexPath: IndexPath) -> [UIDragItem] {
        guard allowsDragReorder, machines.indices.contains(indexPath.item) else { return [] }
        let machine = machines[indexPath.item]
        let provider = NSItemProvider(object: machine.id.uuidString as NSString)
        let item = UIDragItem(itemProvider: provider)
        item.localObject = machine.id
        return [item]
    }

    func collectionView(_: UICollectionView, canHandle _: UIDropSession) -> Bool {
        allowsDragReorder
    }

    func collectionView(_: UICollectionView, dropSessionDidUpdate _: UIDropSession, withDestinationIndexPath _: IndexPath?) -> UICollectionViewDropProposal {
        allowsDragReorder
            ? UICollectionViewDropProposal(operation: .move, intent: .insertAtDestinationIndexPath)
            : UICollectionViewDropProposal(operation: .forbidden)
    }

    func collectionView(_: UICollectionView, performDropWith coordinator: UICollectionViewDropCoordinator) {
        guard allowsDragReorder,
              let dest = coordinator.destinationIndexPath,
              machines.indices.contains(dest.item),
              let dragItem = coordinator.items.first?.dragItem,
              let sourceID = dragItem.localObject as? RDMachine.ID
        else { return }
        let targetID = machines[dest.item].id
        guard sourceID != targetID else { return }
        HapticsPreference.impact()
        displayStore?.move(sourceID: sourceID, to: targetID, visibleMachines: machines, allMachines: allMachines)
    }
}

private extension UIFont {
    func bolded() -> UIFont {
        guard let desc = fontDescriptor.withSymbolicTraits(.traitBold) else { return self }
        return UIFont(descriptor: desc, size: pointSize)
    }
}

// MARK: - Base Card Cell

private class HomeCardCellBase: UICollectionViewCell {
    var cancellables = Set<AnyCancellable>()
    var currentMachine: RDMachine?
    var currentSession: MonitorSession?
    var currentLiveEnabled = true
    var currentRedacted: RDMachine.RedactedLevel = .none
    var actions: ServerActionHandlers?

    override func prepareForReuse() {
        super.prepareForReuse()
        cancellables.removeAll()
        currentSession = nil
        currentMachine = nil
    }

    func bindSession(_ session: MonitorSession?, onUpdate: @escaping () -> Void) {
        cancellables.removeAll()
        currentSession = session
        guard let session else { return }
        session.$lastUpdate
            .combineLatest(session.$phase)
            .dropFirst()
            .receive(on: RunLoop.main)
            .sink { _ in onUpdate() }
            .store(in: &cancellables)
    }

    func applyCardBorder(cornerRadius: CGFloat, isSelected: Bool) {
        let isDark = traitCollection.userInterfaceStyle == .dark
        contentView.backgroundColor = .secondarySystemGroupedBackground
        contentView.layer.cornerRadius = cornerRadius
        contentView.layer.cornerCurve = .continuous
        contentView.layer.borderWidth = isSelected ? 1.5 : 0.5
        contentView.layer.borderColor = (isSelected
            ? RXNativeColor.accent.withAlphaComponent(0.65)
            : UIColor.label.withAlphaComponent(isDark ? 0.08 : 0.07))
            .resolvedColor(with: traitCollection).cgColor
        contentView.clipsToBounds = true
    }

    func makeTerminalButton(size: CGFloat, cornerRadius: CGFloat, iconSize: CGFloat, target: Any, action: Selector) -> UIButton {
        let btn = UIButton(type: .system)
        func makeConfig(for traits: UITraitCollection) -> UIButton.Configuration {
            let isDark = traits.userInterfaceStyle == .dark
            let accent = RXNativeColor.accent.resolvedColor(with: traits)
            var cfg = UIButton.Configuration.rxProminentGlass()
            cfg.image = UIImage(systemName: "terminal")
            cfg.preferredSymbolConfigurationForImage = .init(pointSize: iconSize, weight: .semibold)
            cfg.contentInsets = .zero
            cfg.cornerStyle = .fixed
            cfg.background.cornerRadius = cornerRadius
            cfg.baseBackgroundColor = accent.withAlphaComponent(isDark ? 0.34 : 0.14)
            cfg.baseForegroundColor = isDark ? .white : accent
            return cfg
        }
        btn.configuration = makeConfig(for: traitCollection)
        btn.registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (button: UIButton, _) in
            button.configuration = makeConfig(for: button.traitCollection)
        }
        btn.accessibilityLabel = String(localized: "Open Terminal")
        btn.addTarget(target, action: action, for: .touchUpInside)
        btn.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            btn.widthAnchor.constraint(equalToConstant: size),
            btn.heightAnchor.constraint(equalToConstant: size),
        ])
        return btn
    }

    func applySubtitle(
        machine: RDMachine,
        session: MonitorSession?,
        redacted: RDMachine.RedactedLevel,
        osLogoView: UIImageView,
        label: UILabel,
        compact: Bool = false
    ) {
        if let session, session.phase == .connected, session.status.hasData {
            let rawRelease = session.status.system.releaseName
            let release = HomeCardHelpers.shortOSRelease(rawRelease)
            let uptime = session.status.system.uptimeSec > 0 ? String(localized: "up \(RXFormat.duration(session.status.system.uptimeSec))") : ""
            if !release.isEmpty || !uptime.isEmpty {
                if let img = OSLogo.platformImage(for: rawRelease) {
                    osLogoView.image = img
                    osLogoView.tintColor = OSLogo.platformTintColor(for: rawRelease)
                    osLogoView.isHidden = false
                } else {
                    osLogoView.isHidden = true
                }
                label.font = .preferredFont(forTextStyle: compact ? .caption2 : .caption1)
                label.text = (!release.isEmpty && !uptime.isEmpty) ? "\(release) · \(uptime)" : (release.isEmpty ? uptime : release)
                return
            }
        }
        osLogoView.isHidden = true
        label.font = .monospacedSystemFont(ofSize: compact ? 10.5 : 11.5, weight: .regular)
        label.text = HomeCardHelpers.displayAddress(machine, redacted: redacted)
    }
}

// MARK: - Standard Card Cell

private final class HomeStandardCardCell: HomeCardCellBase {
    static let reuseID = "HomeStandardCardCell"

    private let dotView = UIView()
    private let flagLabel = UILabel()
    private let nameLabel = UILabel()
    private let osLogoView = UIImageView()
    private let subtitleLabel = UILabel()
    private let renewalPill = UILabel()
    private let noteRow = UIStackView()
    private let noteLabel = UILabel()
    private lazy var terminalButton = makeTerminalButton(size: 30, cornerRadius: 9, iconSize: 13, target: self, action: #selector(openTerminal))

    // Metric columns
    private let metricsRow = UIStackView()
    private let cpuTitle = UILabel(); private let cpuPct = UILabel(); private let cpuBar = HomeCapsuleBarUIView(); private let cpuDetail = UILabel()
    private let memTitle = UILabel(); private let memPct = UILabel(); private let memBar = HomeCapsuleBarUIView(); private let memDetail = UILabel()
    private let diskTitle = UILabel(); private let diskPct = UILabel(); private let diskBar = HomeCapsuleBarUIView(); private let diskDetail = UILabel()

    // Status message box (offline / connecting / unmonitored)
    private let bannerBox = UIView()
    private let bannerIcon = UIImageView()
    private let bannerLabel = UILabel()
    private let bannerSpinner = UIActivityIndicatorView(style: .medium)

    private let divider = UIView()
    private let footerStack = UIStackView()
    private let footerLeftLabel = UILabel()
    private let footerRightLabel = UILabel()
    private let editButton = UIButton(type: .system)

    private var showsSwap = false
    private var showsNetTotals = false
    private var showNotes = true
    private var showRenewal = true
    private var onToggleSwap: ((Bool) -> Void)?
    private var onToggleNetTotals: ((Bool) -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        setup()
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    private func setup() {
        dotView.layer.cornerRadius = 3.5
        dotView.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([dotView.widthAnchor.constraint(equalToConstant: 7), dotView.heightAnchor.constraint(equalToConstant: 7)])

        flagLabel.font = .preferredFont(forTextStyle: .footnote)
        flagLabel.setContentHuggingPriority(.required, for: .horizontal)

        nameLabel.font = .preferredFont(forTextStyle: .subheadline).bolded()
        nameLabel.textColor = .label
        nameLabel.numberOfLines = 0

        let titleRow = UIStackView(arrangedSubviews: [dotView, flagLabel, nameLabel])
        titleRow.axis = .horizontal
        titleRow.alignment = .center
        titleRow.spacing = 6

        osLogoView.tintColor = .secondaryLabel
        osLogoView.contentMode = .scaleAspectFit
        osLogoView.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([osLogoView.widthAnchor.constraint(equalToConstant: 12), osLogoView.heightAnchor.constraint(equalToConstant: 12)])

        subtitleLabel.textColor = .secondaryLabel
        subtitleLabel.numberOfLines = 0

        renewalPill.font = .monospacedDigitSystemFont(ofSize: 10, weight: .semibold)
        renewalPill.layer.cornerRadius = 8
        renewalPill.layer.masksToBounds = true
        renewalPill.setContentHuggingPriority(.required, for: .horizontal)
        renewalPill.setContentCompressionResistancePriority(.required, for: .horizontal)

        let subLine = UIStackView(arrangedSubviews: [osLogoView, subtitleLabel, renewalPill, UIView()])
        subLine.axis = .horizontal
        subLine.alignment = .center
        subLine.spacing = 5

        let noteIcon = UIImageView(image: UIImage(systemName: "note.text"))
        noteIcon.tintColor = .tertiaryLabel
        noteIcon.preferredSymbolConfiguration = .init(pointSize: 10)
        noteIcon.contentMode = .scaleAspectFit
        noteIcon.setContentHuggingPriority(.required, for: .horizontal)
        noteIcon.setContentCompressionResistancePriority(.required, for: .horizontal)
        noteLabel.font = .preferredFont(forTextStyle: .caption2)
        noteLabel.textColor = .secondaryLabel
        noteLabel.numberOfLines = 0
        noteRow.axis = .horizontal
        noteRow.alignment = .firstBaseline
        noteRow.spacing = 4
        noteRow.addArrangedSubview(noteIcon)
        noteRow.addArrangedSubview(noteLabel)

        let metaStack = UIStackView(arrangedSubviews: [subLine, noteRow])
        metaStack.axis = .vertical
        metaStack.spacing = 3

        let subAndBtn = UIStackView(arrangedSubviews: [metaStack, terminalButton])
        subAndBtn.axis = .horizontal
        subAndBtn.alignment = .center
        subAndBtn.spacing = 8

        let header = UIStackView(arrangedSubviews: [titleRow, subAndBtn])
        header.axis = .vertical
        header.spacing = 5

        func buildMetricCol(title: UILabel, pct: UILabel, bar: HomeCapsuleBarUIView, detail: UILabel, tapAction: Selector? = nil) -> UIView {
            title.font = .preferredFont(forTextStyle: .caption2)
            title.textColor = .secondaryLabel
            pct.font = .monospacedDigitSystemFont(ofSize: 12, weight: .semibold)
            pct.textColor = .label
            pct.textAlignment = .right
            detail.font = .monospacedDigitSystemFont(ofSize: 10, weight: .regular)
            detail.textColor = .tertiaryLabel
            detail.adjustsFontSizeToFitWidth = true
            detail.minimumScaleFactor = 0.78

            let head = UIStackView(arrangedSubviews: [title, pct])
            head.axis = .horizontal
            head.spacing = 2
            let col = UIStackView(arrangedSubviews: [head, bar, detail])
            col.axis = .vertical
            col.spacing = 5
            if let tapAction {
                col.isUserInteractionEnabled = true
                col.addGestureRecognizer(UITapGestureRecognizer(target: self, action: tapAction))
            }
            return col
        }

        cpuTitle.text = String(localized: "CPU")
        memTitle.text = String(localized: "Memory")
        diskTitle.text = String(localized: "Disk")
        metricsRow.axis = .horizontal
        metricsRow.distribution = .fillEqually
        metricsRow.spacing = 10
        metricsRow.addArrangedSubview(buildMetricCol(title: cpuTitle, pct: cpuPct, bar: cpuBar, detail: cpuDetail))
        metricsRow.addArrangedSubview(buildMetricCol(title: memTitle, pct: memPct, bar: memBar, detail: memDetail, tapAction: #selector(toggleSwap)))
        metricsRow.addArrangedSubview(buildMetricCol(title: diskTitle, pct: diskPct, bar: diskBar, detail: diskDetail))

        bannerBox.layer.cornerRadius = 10
        bannerBox.layer.cornerCurve = .continuous
        bannerBox.layer.borderWidth = 0.5
        bannerIcon.preferredSymbolConfiguration = .init(pointSize: 12, weight: .semibold)
        bannerIcon.setContentHuggingPriority(.required, for: .horizontal)
        bannerLabel.font = .preferredFont(forTextStyle: .caption1)
        bannerLabel.textColor = .secondaryLabel
        bannerLabel.numberOfLines = 0
        bannerSpinner.transform = CGAffineTransform(scaleX: 0.75, y: 0.75)
        bannerSpinner.setContentHuggingPriority(.required, for: .horizontal)
        let bannerRow = UIStackView(arrangedSubviews: [bannerSpinner, bannerIcon, bannerLabel])
        bannerRow.axis = .horizontal
        bannerRow.alignment = .center
        bannerRow.spacing = 8
        bannerRow.translatesAutoresizingMaskIntoConstraints = false
        bannerBox.addSubview(bannerRow)
        NSLayoutConstraint.activate([
            bannerRow.leadingAnchor.constraint(equalTo: bannerBox.leadingAnchor, constant: 12),
            bannerRow.trailingAnchor.constraint(equalTo: bannerBox.trailingAnchor, constant: -12),
            bannerRow.topAnchor.constraint(equalTo: bannerBox.topAnchor, constant: 10),
            bannerRow.bottomAnchor.constraint(equalTo: bannerBox.bottomAnchor, constant: -10),
        ])

        divider.backgroundColor = .separator.withAlphaComponent(0.45)
        divider.translatesAutoresizingMaskIntoConstraints = false
        divider.heightAnchor.constraint(equalToConstant: 0.5).isActive = true

        footerLeftLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        footerLeftLabel.textColor = .secondaryLabel
        footerLeftLabel.isUserInteractionEnabled = true
        footerLeftLabel.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(toggleNetTotals)))

        footerRightLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        footerRightLabel.textColor = .secondaryLabel
        footerRightLabel.textAlignment = .right
        footerRightLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        editButton.setTitle(String(localized: "Edit Server"), for: .normal)
        editButton.titleLabel?.font = .preferredFont(forTextStyle: .caption2).bolded()
        editButton.setTitleColor(RXNativeColor.accent, for: .normal)
        editButton.addTarget(self, action: #selector(editTapped), for: .touchUpInside)
        editButton.setContentHuggingPriority(.required, for: .horizontal)

        footerStack.axis = .horizontal
        footerStack.alignment = .center
        footerStack.spacing = 6
        footerStack.addArrangedSubview(footerLeftLabel)
        footerStack.addArrangedSubview(UIView())
        footerStack.addArrangedSubview(footerRightLabel)
        footerStack.addArrangedSubview(editButton)

        let bodyStack = UIStackView(arrangedSubviews: [header, metricsRow, bannerBox, UIView(), divider, footerStack])
        bodyStack.axis = .vertical
        bodyStack.spacing = 0
        bodyStack.setCustomSpacing(10, after: header)
        bodyStack.setCustomSpacing(10, after: metricsRow)
        bodyStack.setCustomSpacing(10, after: bannerBox)
        bodyStack.setCustomSpacing(8, after: divider)
        bodyStack.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(bodyStack)
        NSLayoutConstraint.activate([
            bodyStack.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 14),
            bodyStack.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -14),
            bodyStack.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 12),
            bodyStack.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -8),
        ])
    }

    func configure(
        machine: RDMachine,
        session: MonitorSession?,
        liveEnabled: Bool,
        redacted: RDMachine.RedactedLevel,
        showNotes: Bool,
        showRenewal: Bool,
        isSelected: Bool,
        showsSwap: Bool,
        showsNetTotals: Bool,
        actions: ServerActionHandlers?,
        onToggleSwap: @escaping (Bool) -> Void,
        onToggleNetTotals: @escaping (Bool) -> Void
    ) {
        currentMachine = machine
        currentLiveEnabled = liveEnabled
        currentRedacted = redacted
        self.showNotes = showNotes
        self.showRenewal = showRenewal
        self.showsSwap = showsSwap
        self.showsNetTotals = showsNetTotals
        self.actions = actions
        self.onToggleSwap = onToggleSwap
        self.onToggleNetTotals = onToggleNetTotals

        applyCardBorder(cornerRadius: 16, isSelected: isSelected)
        bindSession(session) { [weak self] in self?.render() }
        render()
    }

    private func render() {
        guard let machine = currentMachine else { return }
        let session = currentSession
        dotView.backgroundColor = HomeCardHelpers.dotState(for: session).color
        if let flag = machine.countryFlag {
            flagLabel.text = flag
            flagLabel.isHidden = false
        } else {
            flagLabel.isHidden = true
        }
        nameLabel.text = HomeCardHelpers.displayName(machine, redacted: currentRedacted)
        applySubtitle(machine: machine, session: session, redacted: currentRedacted, osLogoView: osLogoView, label: subtitleLabel)

        if showRenewal, let renewal = machine.renewalBadge() {
            let tint: UIColor = switch renewal.urgency {
            case .expired: RXNativeColor.danger
            case .urgent: .systemOrange
            case .soon: .systemYellow
            case .normal: .secondaryLabel
            }
            renewalPill.text = "  \(renewal.text)  "
            renewalPill.textColor = renewal.urgency == .soon ? .systemOrange : tint
            renewalPill.backgroundColor = tint.withAlphaComponent(0.14)
            renewalPill.isHidden = false
        } else {
            renewalPill.isHidden = true
        }

        if showNotes, !machine.trimmedComment.isEmpty {
            noteLabel.text = machine.trimmedComment
            noteRow.isHidden = false
        } else {
            noteRow.isHidden = true
        }

        if let session, session.phase == .connected, session.status.hasData {
            let status = session.status
            metricsRow.isHidden = false
            bannerBox.isHidden = true
            editButton.isHidden = true
            footerRightLabel.isHidden = false

            let cpu = Double(status.processor.summary.sumUsed)
            cpuPct.text = "\(Int(cpu.rounded()))%"
            cpuBar.update(primary: cpu / 100.0, tint: HomeCardHelpers.metricTint(for: cpu / 100.0, empty: false))
            cpuDetail.text = status.cores == 1 ? String(localized: "1 core") : String(localized: "\(status.cores) cores")

            let hasSwap = showsSwap && status.memory.swapTotal > 0
            memTitle.text = hasSwap ? String(localized: "Swap") : String(localized: "Memory")
            let memFrac = hasSwap ? status.memory.swapUsed : (status.memoryUsedPercent / 100.0)
            let memSec = (!hasSwap && status.memory.memTotal > 0) ? (status.memoryCacheKB / status.memory.memTotal) : 0
            memPct.text = "\(Int((memFrac * 100).rounded()))%"
            memBar.update(primary: memFrac, secondary: memSec, tint: HomeCardHelpers.metricTint(for: memFrac, empty: false))
            if hasSwap {
                let usedBytes = max(0, status.memory.swapTotal - status.memory.swapFree) * 1000
                memDetail.text = "\(ShortBytes.string(usedBytes))/\(ShortBytes.string(status.memory.swapTotal * 1000))"
            } else {
                memDetail.text = status.memory.memTotal > 0
                    ? "\(ShortBytes.string(status.memoryUsedKB * 1000))/\(ShortBytes.string(status.memory.memTotal * 1000))"
                    : "—"
            }

            let rootDisk = status.fileSystem.elements.first { $0.mountPoint == "/" }
                ?? status.fileSystem.elements.max { $0.percent < $1.percent }
            let diskFrac = Double(rootDisk?.percent ?? 0) / 100.0
            diskPct.text = rootDisk.map { "\(Int($0.percent))%" } ?? "—"
            diskPct.textColor = rootDisk == nil ? .tertiaryLabel : .label
            diskBar.update(primary: diskFrac, tint: HomeCardHelpers.metricTint(for: diskFrac, empty: rootDisk == nil))
            diskDetail.text = rootDisk.map { "\($0.used)/\($0.size)" } ?? "—"

            let net = HomeCardHelpers.networkStats(status)
            if showsNetTotals {
                footerLeftLabel.text = "↑\(ShortBytes.string(net.upTotal))  ↓\(ShortBytes.string(net.downTotal))"
            } else {
                footerLeftLabel.text = "↑\(ShortBytes.string(net.up))/s  ↓\(ShortBytes.string(net.down))/s"
            }
            footerLeftLabel.textColor = .secondaryLabel
            let load1 = Double(status.system.load1)
            let ratio = load1 / Double(max(1, status.cores))
            footerRightLabel.textColor = ratio >= 1.0 ? RXNativeColor.danger : (ratio >= 0.75 ? .systemOrange : .secondaryLabel)
            footerRightLabel.text = String(format: "%.2f · %.2f · %.2f", load1, Double(status.system.load5), Double(status.system.load15))
        } else if let session, case let .failed(reason) = session.phase, !session.status.hasData {
            metricsRow.isHidden = true
            bannerBox.isHidden = false
            bannerSpinner.stopAnimating()
            bannerSpinner.isHidden = true
            bannerIcon.isHidden = false
            bannerIcon.image = UIImage(systemName: "exclamationmark.triangle.fill")
            bannerIcon.tintColor = RXNativeColor.danger
            bannerLabel.text = reason
            bannerBox.backgroundColor = RXNativeColor.danger.withAlphaComponent(traitCollection.userInterfaceStyle == .dark ? 0.14 : 0.07)
            bannerBox.layer.borderColor = RXNativeColor.danger.withAlphaComponent(0.18).cgColor
            footerLeftLabel.text = String(localized: "● Offline")
            footerLeftLabel.textColor = RXNativeColor.danger
            footerRightLabel.isHidden = true
            editButton.isHidden = false
        } else if let session {
            _ = session
            metricsRow.isHidden = true
            bannerBox.isHidden = false
            bannerSpinner.isHidden = false
            bannerSpinner.startAnimating()
            bannerIcon.isHidden = true
            bannerLabel.text = String(localized: "Connecting…")
            bannerBox.backgroundColor = UIColor.tertiarySystemGroupedBackground.withAlphaComponent(0.75)
            bannerBox.layer.borderColor = UIColor.clear.cgColor
            footerLeftLabel.text = String(localized: "Waiting for telemetry…")
            footerLeftLabel.textColor = .tertiaryLabel
            footerRightLabel.isHidden = true
            editButton.isHidden = true
        } else {
            metricsRow.isHidden = true
            bannerBox.isHidden = false
            bannerSpinner.stopAnimating()
            bannerSpinner.isHidden = true
            bannerIcon.isHidden = false
            bannerIcon.image = UIImage(systemName: currentLiveEnabled ? "key" : "waveform.path.ecg")
            bannerIcon.tintColor = .secondaryLabel
            bannerLabel.text = currentLiveEnabled
                ? String(localized: "Add credentials to see live metrics")
                : String(localized: "Live status is paused in Settings")
            bannerBox.backgroundColor = UIColor.tertiarySystemGroupedBackground.withAlphaComponent(0.75)
            bannerBox.layer.borderColor = UIColor.clear.cgColor
            footerLeftLabel.text = currentLiveEnabled ? String(localized: "No credentials") : String(localized: "Live status paused")
            footerLeftLabel.textColor = .tertiaryLabel
            footerRightLabel.isHidden = true
            editButton.isHidden = !currentLiveEnabled
        }
    }

    @objc private func openTerminal() {
        guard let id = currentMachine?.id else { return }
        actions?.openTerminal(id)
    }

    @objc private func editTapped() {
        guard let id = currentMachine?.id else { return }
        actions?.edit(id)
    }

    @objc private func toggleSwap() {
        guard let status = currentSession?.status, status.memory.swapTotal > 0 else { return }
        showsSwap.toggle()
        onToggleSwap?(showsSwap)
        render()
    }

    @objc private func toggleNetTotals() {
        guard currentSession?.phase == .connected, currentSession?.status.hasData == true else { return }
        showsNetTotals.toggle()
        onToggleNetTotals?(showsNetTotals)
        render()
    }
}

// MARK: - Telemetry Card Cell

private final class HomeTelemetryCardCell: HomeCardCellBase {
    static let reuseID = "HomeTelemetryCardCell"

    private let dotView = UIView()
    private let flagLabel = UILabel()
    private let nameLabel = UILabel()
    private let osLogoView = UIImageView()
    private let subtitleLabel = UILabel()
    private lazy var terminalButton = makeTerminalButton(size: 30, cornerRadius: 9, iconSize: 13, target: self, action: #selector(openTerminal))

    private let ringsRow = UIStackView()
    private let cpuRing = HomeRingGaugeUIView(); private let cpuDetail = UILabel()
    private let memRing = HomeRingGaugeUIView(); private let memDetail = UILabel()
    private let diskRing = HomeRingGaugeUIView(); private let diskDetail = UILabel()

    private let sparkBox = UIView()
    private let trendDot = UIView()
    private let peakLabel = UILabel()
    private let netLabel = UILabel()
    private let sparkView = HomeCPUSparklineUIView()

    private let bannerBox = UIView()
    private let bannerIcon = UIImageView()
    private let bannerLabel = UILabel()

    private let divider = UIView()
    private let loadBadge = UILabel()
    private let procsLabel = UILabel()
    private let loadValuesLabel = UILabel()
    private let editButton = UIButton(type: .system)
    var onLayoutNeedsRefresh: (() -> Void)?
    private var lastLayoutKey = ""

    override init(frame: CGRect) {
        super.init(frame: frame)
        setup()
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    private func setup() {
        dotView.layer.cornerRadius = 3.5
        dotView.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([dotView.widthAnchor.constraint(equalToConstant: 7), dotView.heightAnchor.constraint(equalToConstant: 7)])
        flagLabel.font = .preferredFont(forTextStyle: .footnote)
        flagLabel.setContentHuggingPriority(.required, for: .horizontal)
        flagLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        nameLabel.font = .preferredFont(forTextStyle: .subheadline).bolded()
        nameLabel.textColor = .label
        nameLabel.numberOfLines = 0
        nameLabel.setContentCompressionResistancePriority(.required, for: .vertical)

        let titleRow = UIStackView(arrangedSubviews: [dotView, flagLabel, nameLabel])
        titleRow.axis = .horizontal; titleRow.alignment = .center; titleRow.spacing = 6
        titleRow.setContentCompressionResistancePriority(.required, for: .vertical)

        osLogoView.tintColor = .secondaryLabel; osLogoView.contentMode = .scaleAspectFit
        osLogoView.setContentHuggingPriority(.required, for: .horizontal)
        osLogoView.setContentCompressionResistancePriority(.required, for: .horizontal)
        osLogoView.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([osLogoView.widthAnchor.constraint(equalToConstant: 12), osLogoView.heightAnchor.constraint(equalToConstant: 12)])
        subtitleLabel.textColor = .secondaryLabel; subtitleLabel.numberOfLines = 0
        subtitleLabel.setContentCompressionResistancePriority(.required, for: .vertical)
        let subLine = UIStackView(arrangedSubviews: [osLogoView, subtitleLabel])
        subLine.axis = .horizontal; subLine.alignment = .center; subLine.spacing = 5
        terminalButton.setContentHuggingPriority(.required, for: .horizontal)
        terminalButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        let subAndBtn = UIStackView(arrangedSubviews: [subLine, terminalButton])
        subAndBtn.axis = .horizontal; subAndBtn.alignment = .center; subAndBtn.spacing = 8
        let header = UIStackView(arrangedSubviews: [titleRow, subAndBtn])
        header.axis = .vertical; header.spacing = 5
        header.setContentCompressionResistancePriority(.required, for: .vertical)

        func makeRingTile(ring: HomeRingGaugeUIView, title: String, detail: UILabel) -> UIView {
            let tile = UIView()
            tile.backgroundColor = .tertiarySystemGroupedBackground
            tile.layer.cornerRadius = 11
            tile.layer.cornerCurve = .continuous
            ring.setContentHuggingPriority(.required, for: .vertical)
            ring.setContentCompressionResistancePriority(.required, for: .vertical)
            let titleLbl = UILabel()
            titleLbl.text = title
            titleLbl.font = .preferredFont(forTextStyle: .caption2).bolded()
            titleLbl.textAlignment = .center
            titleLbl.setContentHuggingPriority(.required, for: .vertical)
            titleLbl.setContentCompressionResistancePriority(.required, for: .vertical)
            detail.font = .monospacedDigitSystemFont(ofSize: 9.5, weight: .regular)
            detail.textColor = .tertiaryLabel
            detail.textAlignment = .center
            detail.adjustsFontSizeToFitWidth = true
            detail.minimumScaleFactor = 0.78
            detail.setContentHuggingPriority(.required, for: .vertical)
            detail.setContentCompressionResistancePriority(.required, for: .vertical)
            let stack = UIStackView(arrangedSubviews: [ring, titleLbl, detail])
            stack.axis = .vertical; stack.alignment = .center; stack.spacing = 4
            stack.translatesAutoresizingMaskIntoConstraints = false
            tile.addSubview(stack)
            NSLayoutConstraint.activate([
                tile.heightAnchor.constraint(greaterThanOrEqualToConstant: 92),
                stack.leadingAnchor.constraint(equalTo: tile.leadingAnchor, constant: 6),
                stack.trailingAnchor.constraint(equalTo: tile.trailingAnchor, constant: -6),
                stack.topAnchor.constraint(equalTo: tile.topAnchor, constant: 7),
                stack.bottomAnchor.constraint(equalTo: tile.bottomAnchor, constant: -7),
            ])
            return tile
        }

        ringsRow.axis = .horizontal; ringsRow.distribution = .fillEqually; ringsRow.spacing = 8
        ringsRow.addArrangedSubview(makeRingTile(ring: cpuRing, title: String(localized: "CPU"), detail: cpuDetail))
        ringsRow.addArrangedSubview(makeRingTile(ring: memRing, title: String(localized: "Memory"), detail: memDetail))
        ringsRow.addArrangedSubview(makeRingTile(ring: diskRing, title: String(localized: "Disk"), detail: diskDetail))
        ringsRow.setContentCompressionResistancePriority(.required, for: .vertical)

        sparkBox.backgroundColor = .tertiarySystemGroupedBackground
        sparkBox.layer.cornerRadius = 11
        sparkBox.layer.cornerCurve = .continuous
        sparkBox.layer.borderWidth = 0.5
        sparkBox.layer.borderColor = UIColor.label.withAlphaComponent(0.06).cgColor

        trendDot.layer.cornerRadius = 2.75
        trendDot.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([trendDot.widthAnchor.constraint(equalToConstant: 5.5), trendDot.heightAnchor.constraint(equalToConstant: 5.5)])
        let trendTitle = UILabel(); trendTitle.text = String(localized: "CPU Trend"); trendTitle.font = .systemFont(ofSize: 10, weight: .semibold); trendTitle.textColor = .secondaryLabel
        trendTitle.setContentCompressionResistancePriority(.required, for: .vertical)
        trendTitle.setContentHuggingPriority(.required, for: .horizontal)
        peakLabel.font = .monospacedDigitSystemFont(ofSize: 9.5, weight: .regular); peakLabel.textColor = .tertiaryLabel
        peakLabel.setContentCompressionResistancePriority(.required, for: .vertical)
        netLabel.font = .monospacedDigitSystemFont(ofSize: 9.5, weight: .medium); netLabel.textColor = .secondaryLabel
        netLabel.setContentHuggingPriority(.required, for: .horizontal)
        netLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        netLabel.setContentCompressionResistancePriority(.required, for: .vertical)
        let sparkHead = UIStackView(arrangedSubviews: [trendDot, trendTitle, peakLabel, UIView(), netLabel])
        sparkHead.axis = .horizontal; sparkHead.alignment = .center; sparkHead.spacing = 4
        sparkHead.heightAnchor.constraint(greaterThanOrEqualToConstant: 15).isActive = true
        sparkHead.setContentCompressionResistancePriority(.required, for: .vertical)
        let sparkStack = UIStackView(arrangedSubviews: [sparkHead, sparkView])
        sparkStack.axis = .vertical; sparkStack.spacing = 5
        sparkStack.translatesAutoresizingMaskIntoConstraints = false
        sparkBox.addSubview(sparkStack)
        NSLayoutConstraint.activate([
            sparkBox.heightAnchor.constraint(greaterThanOrEqualToConstant: 68),
            sparkStack.leadingAnchor.constraint(equalTo: sparkBox.leadingAnchor, constant: 10),
            sparkStack.trailingAnchor.constraint(equalTo: sparkBox.trailingAnchor, constant: -10),
            sparkStack.topAnchor.constraint(equalTo: sparkBox.topAnchor, constant: 8),
            sparkStack.bottomAnchor.constraint(equalTo: sparkBox.bottomAnchor, constant: -8),
            sparkView.heightAnchor.constraint(equalToConstant: 32),
        ])

        bannerBox.layer.cornerRadius = 11
        bannerBox.layer.cornerCurve = .continuous
        bannerBox.layer.borderWidth = 0.5
        bannerIcon.preferredSymbolConfiguration = .init(pointSize: 13, weight: .semibold)
        bannerIcon.setContentHuggingPriority(.required, for: .horizontal)
        bannerLabel.font = .preferredFont(forTextStyle: .caption1)
        bannerLabel.textColor = .secondaryLabel
        bannerLabel.numberOfLines = 0
        let bannerRow = UIStackView(arrangedSubviews: [bannerIcon, bannerLabel])
        bannerRow.axis = .horizontal; bannerRow.alignment = .center; bannerRow.spacing = 8
        bannerRow.translatesAutoresizingMaskIntoConstraints = false
        bannerBox.addSubview(bannerRow)
        NSLayoutConstraint.activate([
            bannerRow.leadingAnchor.constraint(equalTo: bannerBox.leadingAnchor, constant: 12),
            bannerRow.trailingAnchor.constraint(equalTo: bannerBox.trailingAnchor, constant: -12),
            bannerRow.topAnchor.constraint(equalTo: bannerBox.topAnchor, constant: 12),
            bannerRow.bottomAnchor.constraint(equalTo: bannerBox.bottomAnchor, constant: -12),
        ])

        divider.backgroundColor = .separator.withAlphaComponent(0.45)
        divider.translatesAutoresizingMaskIntoConstraints = false
        divider.heightAnchor.constraint(equalToConstant: 0.5).isActive = true

        loadBadge.font = .systemFont(ofSize: 10, weight: .semibold)
        loadBadge.layer.cornerRadius = 9
        loadBadge.layer.masksToBounds = true
        loadBadge.heightAnchor.constraint(greaterThanOrEqualToConstant: 18).isActive = true
        loadBadge.setContentHuggingPriority(.required, for: .horizontal)
        loadBadge.setContentCompressionResistancePriority(.required, for: .vertical)

        procsLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        procsLabel.textColor = .secondaryLabel
        procsLabel.setContentCompressionResistancePriority(.required, for: .vertical)

        loadValuesLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        loadValuesLabel.textColor = .secondaryLabel
        loadValuesLabel.setContentHuggingPriority(.required, for: .horizontal)
        loadValuesLabel.setContentCompressionResistancePriority(.required, for: .vertical)

        editButton.setTitle(String(localized: "Edit Server"), for: .normal)
        editButton.titleLabel?.font = .preferredFont(forTextStyle: .caption2).bolded()
        editButton.setTitleColor(RXNativeColor.accent, for: .normal)
        editButton.addTarget(self, action: #selector(editTapped), for: .touchUpInside)

        let footer = UIStackView(arrangedSubviews: [loadBadge, procsLabel, UIView(), loadValuesLabel, editButton])
        footer.axis = .horizontal; footer.alignment = .center; footer.spacing = 8
        footer.setContentCompressionResistancePriority(.required, for: .vertical)

        let stack = UIStackView(arrangedSubviews: [header, ringsRow, sparkBox, bannerBox, UIView(), divider, footer])
        stack.axis = .vertical; stack.spacing = 0
        stack.setCustomSpacing(10, after: header)
        stack.setCustomSpacing(10, after: ringsRow)
        stack.setCustomSpacing(10, after: sparkBox)
        stack.setCustomSpacing(10, after: bannerBox)
        stack.setCustomSpacing(8, after: divider)
        stack.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 14),
            stack.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -14),
            stack.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 12),
            stack.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -10),
        ])
    }

    func configure(
        machine: RDMachine,
        session: MonitorSession?,
        liveEnabled: Bool,
        redacted: RDMachine.RedactedLevel,
        isSelected: Bool,
        actions: ServerActionHandlers?
    ) {
        currentMachine = machine
        currentLiveEnabled = liveEnabled
        currentRedacted = redacted
        self.actions = actions
        applyCardBorder(cornerRadius: 16, isSelected: isSelected)
        bindSession(session) { [weak self] in self?.render() }
        render()
    }

    private func render() {
        guard let machine = currentMachine else { return }
        let session = currentSession
        dotView.backgroundColor = HomeCardHelpers.dotState(for: session).color
        flagLabel.text = machine.countryFlag
        flagLabel.isHidden = machine.countryFlag == nil
        nameLabel.text = HomeCardHelpers.displayName(machine, redacted: currentRedacted)
        applySubtitle(machine: machine, session: session, redacted: currentRedacted, osLogoView: osLogoView, label: subtitleLabel)

        let hasLiveData = session?.phase == .connected && session?.status.hasData == true
        let layoutKey = "\(machine.id.uuidString)|\(hasLiveData)|\(subtitleLabel.text?.count ?? 0)"
        let shouldNotifyLayout = !lastLayoutKey.isEmpty && lastLayoutKey != layoutKey
        lastLayoutKey = layoutKey

        if let session, session.phase == .connected, session.status.hasData {
            let status = session.status
            ringsRow.isHidden = false
            sparkBox.isHidden = false
            bannerBox.isHidden = true
            editButton.isHidden = true
            loadValuesLabel.isHidden = false

            let cpu = Double(status.processor.summary.sumUsed)
            let mem = status.memoryUsedPercent
            let rootDisk = status.fileSystem.elements.first { $0.mountPoint == "/" }
                ?? status.fileSystem.elements.max { $0.percent < $1.percent }
            let disk = Double(rootDisk?.percent ?? 0)
            let cpuTint = RXNativeColor.usage(cpu, base: RXNativeColor.accent)

            cpuRing.update(percent: cpu, tint: cpuTint)
            cpuDetail.text = status.cores == 1 ? String(localized: "1 core") : String(localized: "\(status.cores) cores")
            memRing.update(percent: mem, tint: RXNativeColor.usage(mem, base: RXNativeColor.series2))
            memDetail.text = status.memory.memTotal > 0
                ? "\(ShortBytes.string(status.memoryUsedKB * 1000))/\(ShortBytes.string(status.memory.memTotal * 1000))"
                : "—"
            diskRing.update(percent: disk, tint: RXNativeColor.usage(disk, base: .systemPurple))
            diskDetail.text = rootDisk.map { "\($0.used)/\($0.size)" } ?? "—"

            let history = session.history.cpu
            trendDot.backgroundColor = cpuTint
            peakLabel.text = "· \(Int((history.max() ?? cpu).rounded()))%"
            let up = Double(status.physicalTransmitPerSecond)
            let down = Double(status.physicalReceivePerSecond)
            netLabel.text = "↑\(ShortBytes.string(up))/s  ↓\(ShortBytes.string(down))/s"
            sparkView.update(values: history, tint: cpuTint)

            let load1 = Double(status.system.load1)
            let ratio = load1 / Double(max(1, status.cores))
            let loadTint: UIColor = ratio >= 1.0 ? RXNativeColor.danger : (ratio >= 0.75 ? .systemOrange : RXNativeColor.success)
            let badgeText = ratio >= 1.0 ? String(localized: "High Load") : (ratio >= 0.75 ? String(localized: "Busy") : String(localized: "Healthy"))
            loadBadge.text = "  ● \(badgeText)  "
            loadBadge.textColor = loadTint
            loadBadge.backgroundColor = loadTint.withAlphaComponent(0.12)
            procsLabel.text = status.system.totalProcs > 0 ? "\(status.system.totalProcs) proc" : ""
            procsLabel.isHidden = status.system.totalProcs <= 0
            loadValuesLabel.text = String(format: "%.2f · %.2f · %.2f", load1, Double(status.system.load5), Double(status.system.load15))
        } else if let session, case let .failed(reason) = session.phase, !session.status.hasData {
            ringsRow.isHidden = true
            sparkBox.isHidden = true
            bannerBox.isHidden = false
            bannerIcon.image = UIImage(systemName: "exclamationmark.triangle.fill")
            bannerIcon.tintColor = RXNativeColor.danger
            bannerLabel.text = reason
            bannerBox.backgroundColor = RXNativeColor.danger.withAlphaComponent(traitCollection.userInterfaceStyle == .dark ? 0.14 : 0.08)
            bannerBox.layer.borderColor = RXNativeColor.danger.withAlphaComponent(0.18).cgColor
            loadBadge.text = "  ● \(String(localized: "Offline"))  "
            loadBadge.textColor = RXNativeColor.danger
            loadBadge.backgroundColor = RXNativeColor.danger.withAlphaComponent(0.12)
            procsLabel.isHidden = true
            loadValuesLabel.isHidden = true
            editButton.isHidden = false
        } else {
            ringsRow.isHidden = true
            sparkBox.isHidden = true
            bannerBox.isHidden = false
            bannerIcon.image = UIImage(systemName: session != nil ? "clock" : (currentLiveEnabled ? "key" : "waveform.path.ecg"))
            bannerIcon.tintColor = .secondaryLabel
            bannerLabel.text = session != nil
                ? String(localized: "Connecting…")
                : (currentLiveEnabled ? String(localized: "Add credentials to see live metrics") : String(localized: "Live status is paused in Settings"))
            bannerBox.backgroundColor = UIColor.tertiarySystemGroupedBackground.withAlphaComponent(0.8)
            bannerBox.layer.borderColor = UIColor.clear.cgColor
            loadBadge.text = session != nil ? "  \(String(localized: "Waiting"))  " : (currentLiveEnabled ? "  \(String(localized: "No credentials"))  " : "  \(String(localized: "Paused"))  ")
            loadBadge.textColor = .secondaryLabel
            loadBadge.backgroundColor = UIColor.tertiarySystemGroupedBackground
            procsLabel.isHidden = true
            loadValuesLabel.isHidden = true
            editButton.isHidden = session != nil || !currentLiveEnabled
        }
        if shouldNotifyLayout {
            onLayoutNeedsRefresh?()
        }
    }

    @objc private func openTerminal() {
        guard let id = currentMachine?.id else { return }
        actions?.openTerminal(id)
    }

    @objc private func editTapped() {
        guard let id = currentMachine?.id else { return }
        actions?.edit(id)
    }
}

// MARK: - Compact Card Cell

private final class HomeCompactCardCell: HomeCardCellBase {
    static let reuseID = "HomeCompactCardCell"

    private let rail = UIView()
    private let flagLabel = UILabel()
    private let nameLabel = UILabel()
    private let addrLabel = UILabel()
    private lazy var terminalButton = makeTerminalButton(size: 22, cornerRadius: 6, iconSize: 10, target: self, action: #selector(openTerminal))

    private let barsRow = UIStackView()
    private let cpuPct = UILabel(); private let cpuBar = HomeCapsuleBarUIView()
    private let memPct = UILabel(); private let memBar = HomeCapsuleBarUIView()
    private let dskPct = UILabel(); private let dskBar = HomeCapsuleBarUIView()
    private let messageLabel = UILabel()

    private let divider = UIView()
    private let footerLeft = UILabel()
    private let footerLoad = UILabel()
    private let editButton = UIButton(type: .system)

    override init(frame: CGRect) {
        super.init(frame: frame)
        setup()
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    private func setup() {
        rail.layer.cornerRadius = 1.5
        rail.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([rail.widthAnchor.constraint(equalToConstant: 3)])

        flagLabel.font = .preferredFont(forTextStyle: .caption1)
        flagLabel.setContentHuggingPriority(.required, for: .horizontal)
        nameLabel.font = .preferredFont(forTextStyle: .caption1).bolded()
        nameLabel.textColor = .label
        nameLabel.numberOfLines = 0
        let titleRow = UIStackView(arrangedSubviews: [flagLabel, nameLabel])
        titleRow.axis = .horizontal; titleRow.alignment = .firstBaseline; titleRow.spacing = 4

        addrLabel.font = .monospacedSystemFont(ofSize: 9.5, weight: .regular)
        addrLabel.textColor = .tertiaryLabel
        addrLabel.adjustsFontSizeToFitWidth = true
        addrLabel.minimumScaleFactor = 0.78
        let addrRow = UIStackView(arrangedSubviews: [addrLabel, UIView(), terminalButton])
        addrRow.axis = .horizontal; addrRow.alignment = .center; addrRow.spacing = 4

        func makeMini(_ label: String, pct: UILabel, bar: HomeCapsuleBarUIView) -> UIView {
            let l = UILabel(); l.text = label; l.font = .systemFont(ofSize: 8.5, weight: .semibold); l.textColor = .tertiaryLabel
            pct.font = .monospacedDigitSystemFont(ofSize: 9.5, weight: .semibold); pct.textColor = .label; pct.textAlignment = .right
            let top = UIStackView(arrangedSubviews: [l, pct]); top.axis = .horizontal; top.spacing = 1
            let s = UIStackView(arrangedSubviews: [top, bar]); s.axis = .vertical; s.spacing = 3
            bar.heightAnchor.constraint(equalToConstant: 4.5).isActive = true
            return s
        }

        barsRow.axis = .horizontal; barsRow.distribution = .fillEqually; barsRow.spacing = 6
        barsRow.addArrangedSubview(makeMini("CPU", pct: cpuPct, bar: cpuBar))
        barsRow.addArrangedSubview(makeMini("MEM", pct: memPct, bar: memBar))
        barsRow.addArrangedSubview(makeMini("DSK", pct: dskPct, bar: dskBar))

        messageLabel.font = .systemFont(ofSize: 10)
        messageLabel.textColor = .secondaryLabel
        messageLabel.numberOfLines = 0

        divider.backgroundColor = .separator.withAlphaComponent(0.4)
        divider.translatesAutoresizingMaskIntoConstraints = false
        divider.heightAnchor.constraint(equalToConstant: 0.5).isActive = true

        footerLeft.font = .monospacedDigitSystemFont(ofSize: 9.5, weight: .medium)
        footerLeft.textColor = .secondaryLabel
        footerLoad.font = .monospacedDigitSystemFont(ofSize: 9.5, weight: .semibold)
        footerLoad.textColor = .secondaryLabel
        footerLoad.backgroundColor = .tertiarySystemGroupedBackground
        footerLoad.layer.cornerRadius = 6
        footerLoad.layer.masksToBounds = true
        footerLoad.setContentHuggingPriority(.required, for: .horizontal)

        editButton.setTitle(String(localized: "Edit"), for: .normal)
        editButton.titleLabel?.font = .systemFont(ofSize: 9.5, weight: .semibold)
        editButton.setTitleColor(RXNativeColor.accent, for: .normal)
        editButton.addTarget(self, action: #selector(editTapped), for: .touchUpInside)

        let footer = UIStackView(arrangedSubviews: [footerLeft, UIView(), footerLoad, editButton])
        footer.axis = .horizontal; footer.alignment = .center; footer.spacing = 4

        let col = UIStackView(arrangedSubviews: [titleRow, addrRow, barsRow, messageLabel, UIView(), divider, footer])
        col.axis = .vertical; col.spacing = 4
        col.setCustomSpacing(6, after: addrRow)
        col.setCustomSpacing(6, after: divider)
        col.translatesAutoresizingMaskIntoConstraints = false

        contentView.addSubview(rail)
        contentView.addSubview(col)
        NSLayoutConstraint.activate([
            rail.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 6),
            rail.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 10),
            rail.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -10),
            col.leadingAnchor.constraint(equalTo: rail.trailingAnchor, constant: 7),
            col.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -9),
            col.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 9),
            col.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -6),
        ])
    }

    func configure(
        machine: RDMachine,
        session: MonitorSession?,
        liveEnabled: Bool,
        redacted: RDMachine.RedactedLevel,
        isSelected: Bool,
        actions: ServerActionHandlers?
    ) {
        currentMachine = machine
        currentLiveEnabled = liveEnabled
        currentRedacted = redacted
        self.actions = actions
        applyCardBorder(cornerRadius: 14, isSelected: isSelected)
        bindSession(session) { [weak self] in self?.render() }
        render()
    }

    private func render() {
        guard let machine = currentMachine else { return }
        let session = currentSession
        rail.backgroundColor = HomeCardHelpers.railColor(for: session).withAlphaComponent(0.85)
        flagLabel.text = machine.countryFlag
        flagLabel.isHidden = machine.countryFlag == nil
        nameLabel.text = HomeCardHelpers.displayName(machine, redacted: currentRedacted)
        addrLabel.text = HomeCardHelpers.displayAddress(machine, redacted: currentRedacted)

        if let session, session.phase == .connected, session.status.hasData {
            let status = session.status
            barsRow.isHidden = false
            messageLabel.isHidden = true
            editButton.isHidden = true
            footerLoad.isHidden = false

            let cpu = Double(status.processor.summary.sumUsed)
            let mem = status.memoryUsedPercent
            let disk = status.primaryDiskUsedPercent
            cpuPct.text = "\(Int(cpu.rounded()))%"; cpuBar.update(primary: cpu / 100.0, tint: RXNativeColor.usage(cpu, base: RXNativeColor.accent))
            memPct.text = "\(Int(mem.rounded()))%"; memBar.update(primary: mem / 100.0, tint: RXNativeColor.usage(mem, base: RXNativeColor.series2))
            dskPct.text = "\(Int(disk.rounded()))%"; dskBar.update(primary: disk / 100.0, tint: RXNativeColor.usage(disk, base: .systemPurple))

            let up = Double(status.physicalTransmitPerSecond)
            let down = Double(status.physicalReceivePerSecond)
            footerLeft.text = "↑\(ShortBytes.string(up)) ↓\(ShortBytes.string(down))"
            footerLeft.textColor = .secondaryLabel
            let load1 = Double(status.system.load1)
            let ratio = load1 / Double(max(1, status.cores))
            footerLoad.text = String(format: " %.2f ", load1)
            footerLoad.textColor = ratio >= 1.0 ? RXNativeColor.danger : (ratio >= 0.75 ? .systemOrange : .secondaryLabel)
        } else if let session, case let .failed(reason) = session.phase {
            barsRow.isHidden = true
            messageLabel.isHidden = false
            messageLabel.text = reason
            messageLabel.textColor = .secondaryLabel
            footerLeft.text = String(localized: "Offline")
            footerLeft.textColor = RXNativeColor.danger
            footerLoad.isHidden = true
            editButton.isHidden = false
        } else {
            barsRow.isHidden = true
            messageLabel.isHidden = false
            messageLabel.text = session != nil
                ? String(localized: "Connecting…")
                : (currentLiveEnabled ? String(localized: "No credentials") : String(localized: "Live status paused"))
            messageLabel.textColor = .tertiaryLabel
            footerLeft.text = session != nil ? String(localized: "Waiting…") : (currentLiveEnabled ? String(localized: "Offline") : String(localized: "Paused"))
            footerLeft.textColor = .tertiaryLabel
            footerLoad.isHidden = true
            editButton.isHidden = session != nil || !currentLiveEnabled
        }
    }

    @objc private func openTerminal() {
        guard let id = currentMachine?.id else { return }
        actions?.openTerminal(id)
    }

    @objc private func editTapped() {
        guard let id = currentMachine?.id else { return }
        actions?.edit(id)
    }
}

// MARK: - List Row Cell

private final class HomeListRowCell: HomeCardCellBase {
    static let reuseID = "HomeListRowCell"

    private let rail = UIView()
    private let flagLabel = UILabel()
    private let nameLabel = UILabel()
    private let osLogoView = UIImageView()
    private let subtitleLabel = UILabel()
    private let divider = UIView()
    private lazy var terminalButton = makeTerminalButton(size: 28, cornerRadius: 8, iconSize: 12, target: self, action: #selector(openTerminal))

    // Wide columns
    private let wideMetrics = UIStackView()
    private let cpuVal = UILabel(); private let cpuSub = UILabel(); private let cpuBar = HomeCapsuleBarUIView()
    private let memVal = UILabel(); private let memSub = UILabel(); private let memBar = HomeCapsuleBarUIView()
    private let dskVal = UILabel(); private let dskBar = HomeCapsuleBarUIView()
    private let netLabel = UILabel()

    // Compact columns
    private let compactMetrics = UIStackView()
    private let cCpuVal = UILabel(); private let cCpuBar = HomeCapsuleBarUIView()
    private let cMemVal = UILabel(); private let cMemBar = HomeCapsuleBarUIView()
    private let cDskVal = UILabel(); private let cDskBar = HomeCapsuleBarUIView()

    private let stateLabel = UILabel()
    private var isWide = false
    var onLayoutNeedsRefresh: (() -> Void)?
    private var lastLayoutKey = ""

    override init(frame: CGRect) {
        super.init(frame: frame)
        setup()
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    private func setup() {
        rail.layer.cornerRadius = 1.5
        rail.setContentHuggingPriority(.required, for: .horizontal)
        rail.setContentCompressionResistancePriority(.required, for: .horizontal)
        rail.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([rail.widthAnchor.constraint(equalToConstant: 3), rail.heightAnchor.constraint(equalToConstant: 28)])

        flagLabel.font = .preferredFont(forTextStyle: .callout)
        flagLabel.setContentHuggingPriority(.required, for: .horizontal)
        flagLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        nameLabel.font = .preferredFont(forTextStyle: .subheadline).bolded()
        nameLabel.textColor = .label
        nameLabel.numberOfLines = 0
        nameLabel.lineBreakMode = .byWordWrapping
        nameLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
        nameLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        nameLabel.setContentCompressionResistancePriority(.required, for: .vertical)

        osLogoView.tintColor = .secondaryLabel; osLogoView.contentMode = .scaleAspectFit
        osLogoView.setContentHuggingPriority(.required, for: .horizontal)
        osLogoView.setContentCompressionResistancePriority(.required, for: .horizontal)
        osLogoView.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([osLogoView.widthAnchor.constraint(equalToConstant: 12), osLogoView.heightAnchor.constraint(equalToConstant: 12)])
        subtitleLabel.textColor = .secondaryLabel
        subtitleLabel.numberOfLines = 0
        subtitleLabel.lineBreakMode = .byWordWrapping
        subtitleLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
        subtitleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        subtitleLabel.setContentCompressionResistancePriority(.required, for: .vertical)
        let subLine = UIStackView(arrangedSubviews: [osLogoView, subtitleLabel])
        subLine.axis = .horizontal; subLine.alignment = .top; subLine.spacing = 4

        let nameStack = UIStackView(arrangedSubviews: [nameLabel, subLine])
        nameStack.axis = .vertical; nameStack.spacing = 2
        nameStack.setContentHuggingPriority(.defaultLow, for: .horizontal)
        nameStack.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let leftStack = UIStackView(arrangedSubviews: [rail, flagLabel, nameStack])
        leftStack.axis = .horizontal; leftStack.alignment = .center; leftStack.spacing = 6
        leftStack.setContentHuggingPriority(.defaultLow, for: .horizontal)
        leftStack.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        func makeWideCol(val: UILabel, sub: UILabel?, bar: HomeCapsuleBarUIView) -> UIView {
            val.font = .monospacedDigitSystemFont(ofSize: 11, weight: .semibold); val.textColor = .label
            let top = UIStackView(arrangedSubviews: [val])
            top.axis = .horizontal; top.spacing = 2
            if let sub {
                sub.font = .monospacedDigitSystemFont(ofSize: 9, weight: .regular); sub.textColor = .tertiaryLabel; sub.textAlignment = .right
                top.addArrangedSubview(UIView()); top.addArrangedSubview(sub)
            }
            bar.heightAnchor.constraint(equalToConstant: 4.5).isActive = true
            let col = UIStackView(arrangedSubviews: [top, bar]); col.axis = .vertical; col.spacing = 3
            col.translatesAutoresizingMaskIntoConstraints = false
            col.widthAnchor.constraint(equalToConstant: 78).isActive = true
            return col
        }

        netLabel.font = .monospacedDigitSystemFont(ofSize: 10, weight: .medium)
        netLabel.textColor = .secondaryLabel
        netLabel.numberOfLines = 2
        netLabel.textAlignment = .right
        netLabel.translatesAutoresizingMaskIntoConstraints = false
        netLabel.widthAnchor.constraint(equalToConstant: 74).isActive = true

        wideMetrics.axis = .horizontal; wideMetrics.alignment = .center; wideMetrics.spacing = 12
        wideMetrics.addArrangedSubview(makeWideCol(val: cpuVal, sub: cpuSub, bar: cpuBar))
        wideMetrics.addArrangedSubview(makeWideCol(val: memVal, sub: memSub, bar: memBar))
        wideMetrics.addArrangedSubview(makeWideCol(val: dskVal, sub: nil, bar: dskBar))
        wideMetrics.addArrangedSubview(netLabel)
        wideMetrics.setContentHuggingPriority(.required, for: .horizontal)
        wideMetrics.setContentCompressionResistancePriority(.required, for: .horizontal)

        func makeCompactCol(_ label: String, val: UILabel, bar: HomeCapsuleBarUIView) -> UIView {
            let l = UILabel(); l.text = label; l.font = .systemFont(ofSize: 8.5, weight: .semibold); l.textColor = .tertiaryLabel; l.textAlignment = .right
            l.setContentCompressionResistancePriority(.required, for: .horizontal)
            val.font = .monospacedDigitSystemFont(ofSize: 11, weight: .semibold); val.textAlignment = .right
            val.setContentCompressionResistancePriority(.required, for: .horizontal)
            val.lineBreakMode = .byClipping
            bar.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                bar.heightAnchor.constraint(equalToConstant: 3),
                bar.widthAnchor.constraint(equalToConstant: 36),
            ])
            let col = UIStackView(arrangedSubviews: [l, val, bar])
            col.axis = .vertical; col.alignment = .trailing; col.spacing = 2
            col.translatesAutoresizingMaskIntoConstraints = false
            col.widthAnchor.constraint(equalToConstant: 36).isActive = true
            col.setContentHuggingPriority(.required, for: .horizontal)
            col.setContentCompressionResistancePriority(.required, for: .horizontal)
            return col
        }

        compactMetrics.axis = .horizontal; compactMetrics.alignment = .center; compactMetrics.distribution = .fillEqually; compactMetrics.spacing = 4
        compactMetrics.addArrangedSubview(makeCompactCol("CPU", val: cCpuVal, bar: cCpuBar))
        compactMetrics.addArrangedSubview(makeCompactCol("MEM", val: cMemVal, bar: cMemBar))
        compactMetrics.addArrangedSubview(makeCompactCol("DSK", val: cDskVal, bar: cDskBar))
        compactMetrics.translatesAutoresizingMaskIntoConstraints = false
        compactMetrics.widthAnchor.constraint(equalToConstant: 116).isActive = true
        compactMetrics.setContentHuggingPriority(.required, for: .horizontal)
        compactMetrics.setContentCompressionResistancePriority(.required, for: .horizontal)

        stateLabel.font = .preferredFont(forTextStyle: .caption2).bolded()
        stateLabel.textColor = .secondaryLabel
        stateLabel.setContentHuggingPriority(.required, for: .horizontal)
        stateLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        terminalButton.setContentHuggingPriority(.required, for: .horizontal)
        terminalButton.setContentCompressionResistancePriority(.required, for: .horizontal)

        let row = UIStackView(arrangedSubviews: [leftStack, wideMetrics, compactMetrics, stateLabel, terminalButton])
        row.axis = .horizontal; row.alignment = .center; row.spacing = 8
        row.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(row)

        divider.backgroundColor = .separator.withAlphaComponent(0.45)
        divider.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(divider)

        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 10),
            row.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -10),
            row.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 10),
            row.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -10),
            divider.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 24),
            divider.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            divider.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
            divider.heightAnchor.constraint(equalToConstant: 0.5),
        ])
    }

    func configure(
        machine: RDMachine,
        session: MonitorSession?,
        liveEnabled: Bool,
        redacted: RDMachine.RedactedLevel,
        isSelected: Bool,
        isWide: Bool,
        showsDivider: Bool,
        actions: ServerActionHandlers?
    ) {
        currentMachine = machine
        currentLiveEnabled = liveEnabled
        currentRedacted = redacted
        self.isWide = isWide
        self.actions = actions
        divider.isHidden = !showsDivider
        let isDark = traitCollection.userInterfaceStyle == .dark
        contentView.backgroundColor = isSelected ? RXNativeColor.accent.withAlphaComponent(isDark ? 0.16 : 0.10) : .clear
        bindSession(session) { [weak self] in self?.render() }
        render()
    }

    private func render() {
        guard let machine = currentMachine else { return }
        let session = currentSession
        rail.backgroundColor = HomeCardHelpers.railColor(for: session).withAlphaComponent(0.85)
        flagLabel.text = machine.countryFlag
        flagLabel.isHidden = machine.countryFlag == nil
        nameLabel.text = HomeCardHelpers.displayName(machine, redacted: currentRedacted)
        applySubtitle(machine: machine, session: session, redacted: currentRedacted, osLogoView: osLogoView, label: subtitleLabel, compact: !isWide)

        let hasLiveData = session?.phase == .connected && session?.status.hasData == true
        let layoutKey = "\(machine.id.uuidString)|\(hasLiveData)|\(subtitleLabel.text ?? "")"
        let shouldNotifyLayout = !lastLayoutKey.isEmpty && lastLayoutKey != layoutKey
        lastLayoutKey = layoutKey

        if let session, session.phase == .connected, session.status.hasData {
            let status = session.status
            stateLabel.isHidden = true
            wideMetrics.isHidden = !isWide
            compactMetrics.isHidden = isWide

            let cpu = Double(status.processor.summary.sumUsed)
            let mem = status.memoryUsedPercent
            let disk = status.primaryDiskUsedPercent
            if isWide {
                cpuVal.text = "\(Int(cpu.rounded()))%"; cpuSub.text = "\(status.cores)c"
                cpuBar.update(primary: cpu / 100.0, tint: RXNativeColor.usage(cpu, base: RXNativeColor.accent))
                memVal.text = "\(Int(mem.rounded()))%"
                memSub.text = status.memory.memTotal > 0 ? ShortBytes.string(status.memoryUsedKB * 1000) : ""
                memBar.update(primary: mem / 100.0, tint: RXNativeColor.usage(mem, base: RXNativeColor.series2))
                dskVal.text = "\(Int(disk.rounded()))%"
                dskBar.update(primary: disk / 100.0, tint: RXNativeColor.usage(disk, base: .systemPurple))
                let up = Double(status.physicalTransmitPerSecond)
                let down = Double(status.physicalReceivePerSecond)
                netLabel.text = "↑\(ShortBytes.string(up))/s\n↓\(ShortBytes.string(down))/s"
            } else {
                cCpuVal.text = "\(Int(cpu.rounded()))%"; cCpuVal.textColor = RXNativeColor.usage(cpu, base: .label); cCpuBar.update(primary: cpu / 100.0, tint: RXNativeColor.usage(cpu, base: RXNativeColor.accent))
                cMemVal.text = "\(Int(mem.rounded()))%"; cMemVal.textColor = RXNativeColor.usage(mem, base: .label); cMemBar.update(primary: mem / 100.0, tint: RXNativeColor.usage(mem, base: RXNativeColor.series2))
                cDskVal.text = "\(Int(disk.rounded()))%"; cDskVal.textColor = RXNativeColor.usage(disk, base: .label); cDskBar.update(primary: disk / 100.0, tint: RXNativeColor.usage(disk, base: .systemPurple))
            }
        } else {
            wideMetrics.isHidden = true
            compactMetrics.isHidden = true
            stateLabel.isHidden = false
            if let session, case .failed = session.phase {
                stateLabel.text = String(localized: "Offline")
                stateLabel.textColor = RXNativeColor.danger
            } else if session != nil {
                stateLabel.text = String(localized: "Connecting…")
                stateLabel.textColor = .secondaryLabel
            } else {
                stateLabel.text = currentLiveEnabled ? String(localized: "No credentials") : String(localized: "Paused")
                stateLabel.textColor = .secondaryLabel
            }
        }
        if shouldNotifyLayout {
            onLayoutNeedsRefresh?()
        }
    }

    @objc private func openTerminal() {
        guard let id = currentMachine?.id else { return }
        actions?.openTerminal(id)
    }
}

// MARK: - Pure UIKit Reorder Sheet (iOS / iPadOS)

private struct MobileHomeReorderSheet: View {
    let visibleMachines: [RDMachine]
    let allMachines: [RDMachine]
    let redacted: RDMachine.RedactedLevel

    @ObservedObject private var displayStore = HomeDisplayStore.shared
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        MobileHomeReorderSheetBridge(
            visibleMachines: visibleMachines,
            allMachines: allMachines,
            redacted: redacted,
            displayStore: displayStore,
            onDone: { dismiss() }
        )
        .ignoresSafeArea()
    }
}

private struct MobileHomeReorderSheetBridge: UIViewControllerRepresentable {
    let visibleMachines: [RDMachine]
    let allMachines: [RDMachine]
    let redacted: RDMachine.RedactedLevel
    let displayStore: HomeDisplayStore
    let onDone: () -> Void

    func makeUIViewController(context _: Context) -> UINavigationController {
        let vc = MobileHomeReorderTableController(
            items: visibleMachines,
            allMachines: allMachines,
            redacted: redacted,
            displayStore: displayStore,
            onDone: onDone
        )
        return UINavigationController(rootViewController: vc)
    }

    func updateUIViewController(_: UINavigationController, context _: Context) {}
}

@MainActor
private final class MobileHomeReorderTableController: UITableViewController {
    private var items: [RDMachine]
    private let allMachines: [RDMachine]
    private let redacted: RDMachine.RedactedLevel
    private let displayStore: HomeDisplayStore
    private let onDone: () -> Void

    init(
        items: [RDMachine],
        allMachines: [RDMachine],
        redacted: RDMachine.RedactedLevel,
        displayStore: HomeDisplayStore,
        onDone: @escaping () -> Void
    ) {
        self.items = items
        self.allMachines = allMachines
        self.redacted = redacted
        self.displayStore = displayStore
        self.onDone = onDone
        super.init(style: .insetGrouped)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        tableView.applySoftTopEdgeEffect()
        title = String(localized: "Reorder Servers")
        navigationItem.rightBarButtonItem = UIBarButtonItem(barButtonSystemItem: .done, target: self, action: #selector(doneTapped))
        tableView.isEditing = true
        tableView.rowHeight = UITableView.automaticDimension
        tableView.estimatedRowHeight = 52
    }

    override func tableView(_: UITableView, numberOfRowsInSection _: Int) -> Int {
        items.count
    }

    override func tableView(_: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let machine = items[indexPath.row]
        let cell = UITableViewCell(style: .subtitle, reuseIdentifier: nil)
        cell.backgroundColor = .secondarySystemGroupedBackground
        let flag = machine.countryFlag.map { "\($0)  " } ?? ""
        cell.textLabel?.text = "\(flag)\(HomeCardHelpers.displayName(machine, redacted: redacted))"
        cell.textLabel?.font = .preferredFont(forTextStyle: .body)
        cell.textLabel?.numberOfLines = 0
        cell.detailTextLabel?.text = machine.group.isEmpty ? nil : machine.group
        cell.detailTextLabel?.textColor = .secondaryLabel
        return cell
    }

    override func tableView(_: UITableView, editingStyleForRowAt _: IndexPath) -> UITableViewCell.EditingStyle { .none }
    override func tableView(_: UITableView, shouldIndentWhileEditingRowAt _: IndexPath) -> Bool { false }
    override func tableView(_: UITableView, canMoveRowAt _: IndexPath) -> Bool { true }

    override func tableView(_: UITableView, moveRowAt sourceIndexPath: IndexPath, to destinationIndexPath: IndexPath) {
        HapticsPreference.impact()
        let currentVisible = items
        let moved = items.remove(at: sourceIndexPath.row)
        items.insert(moved, at: destinationIndexPath.row)
        let destOffset = destinationIndexPath.row > sourceIndexPath.row ? destinationIndexPath.row + 1 : destinationIndexPath.row
        displayStore.moveVisible(
            fromOffsets: IndexSet(integer: sourceIndexPath.row),
            toOffset: destOffset,
            visibleMachines: currentVisible,
            allMachines: allMachines
        )
    }

    @objc private func doneTapped() {
        onDone()
    }
}
