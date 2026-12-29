//
//  SettingView.swift
//  TamioMobile
//
//  Pure UIKit `.insetGrouped` Settings screen with tinted SF-symbol badges
//  matching AboutView and BackupTransferView.
//

import Combine
import CoreHaptics
import MachineStatusView
import SwiftUI
import TamioAssistant
import TamioAssistantUI
import TamioDesign
import TamioModule
import TamioTerminal
import UIKit

struct SettingView: View {
    var body: some View {
        SettingViewBridge()
            .ignoresSafeArea()
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.large)
    }
}

private struct SettingViewBridge: UIViewControllerRepresentable {
    func makeUIViewController(context _: Context) -> SettingTableController {
        SettingTableController()
    }

    func updateUIViewController(_: SettingTableController, context _: Context) {}
}

// MARK: - Pure UIKit Settings Table Controller

@MainActor
private final class SettingTableController: UITableViewController {
    private let store = TamioStore.shared
    private let live = LiveStatusCenter.shared
    private let sync = CloudSync.shared
    private let updateCenter = MobileUpdateCenter.shared
    private let aiStore = AIProviderStore.shared
    private let skillStore = ServerOpsSkillStore.shared
    private let assistant = ServerAssistant.shared
    private let defaults = UserDefaults.standard

    private let refreshIntervals = [3, 5, 10, 15, 30, 60]
    private let contextBudgets: [(label: String, tokens: Int)] = [
        ("32K", 32000),
        ("64K", 64000),
        ("128K", 128_000),
        ("200K", 200_000),
        ("400K", 400_000),
        ("1M", 1_000_000),
    ]

    private var hostKeyCount = KnownHosts.shared.count
    private var cancellables = Set<AnyCancellable>()
    private var reloadScheduled = false

    private enum SectionID: Int, CaseIterable {
        case appearance
        case sessions
        case security
        case syncFiles
        case sshMonitor
        case aiAssistant
        case activity
        case softwareUpdate
        case about
    }

    private enum RowID: Equatable {
        // Appearance & Terminal
        case appearance
        case hapticsEnabled
        case hapticsIntensity
        case terminalEngine
        case keyboardBar
        case remoteClipboard
        case showServerNotes
        case showRenewalReminder
        // Sessions
        case openTerminalAuto
        case confirmBeforeClosing
        case keepAwake
        case autoReconnect
        case commandSuggestions
        case autoSessionLog
        case stripANSILogs
        case sessionLogTemplate
        case browseSessionLogs
        // Security
        case appLockEnabled
        case appLockTimeout
        // Sync & Files
        case cloudSync
        case backupTransfer
        case showsHidden
        case terminalFollowsFiles
        case openAppFiles
        // SSH & Monitor
        case timeout
        case liveStatus
        case refreshInterval
        case overviewDashboard
        case sshFlightAnimation
        case forgetHostKeys
        // AI Assistant
        case aiProviders
        case opsSkills
        case contextBudget
        case autoCompact
        case crossSessionMemory
        case inlineActivitySteps
        // Activity & Diagnostics
        case agentActivity
        case diagnosticLogs
        // Software Update
        case softwareUpdateStatus
        case autoCheckUpdates
        case autoDownloadUpdates
        // About
        case aboutTamio
    }

    private var rowsBySection: [[RowID]] = []

    init() {
        super.init(style: .insetGrouped)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        tableView.applySoftTopEdgeEffect()
        title = String(localized: "Settings")
        view.backgroundColor = .systemGroupedBackground
        tableView.backgroundColor = .systemGroupedBackground
        tableView.rowHeight = UITableView.automaticDimension
        tableView.estimatedRowHeight = 52
        tableView.cellLayoutMarginsFollowReadableWidth = false

        rebuildRows()
        bindObservers()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        hostKeyCount = KnownHosts.shared.count
        rebuildRows()
        tableView.reloadData()
    }

    // MARK: Preferences Helpers

    private var appearanceRaw: String {
        get { defaults.string(forKey: AppearancePreference.key) ?? AppearancePreference.system.rawValue }
        set {
            defaults.set(newValue, forKey: AppearancePreference.key)
            (AppearancePreference(rawValue: newValue) ?? .system).apply()
        }
    }

    private var hapticsEnabled: Bool {
        get {
            if let v = defaults.object(forKey: HapticsPreference.enabledKey) as? Bool { return v }
            return true
        }
        set {
            defaults.set(newValue, forKey: HapticsPreference.enabledKey)
            if newValue { HapticsPreference.impact() }
        }
    }

    private var hapticsIntensityRaw: String {
        get { defaults.string(forKey: HapticsPreference.intensityKey) ?? HapticsIntensity.medium.rawValue }
        set {
            defaults.set(newValue, forKey: HapticsPreference.intensityKey)
            HapticsPreference.preview(HapticsIntensity(rawValue: newValue) ?? .medium)
        }
    }

    private var keepAwake: Bool {
        get {
            if let v = defaults.object(forKey: MobileTerminalPreferences.keepScreenAwakeKey) as? Bool { return v }
            return true
        }
        set { defaults.set(newValue, forKey: MobileTerminalPreferences.keepScreenAwakeKey) }
    }

    private var autoReconnect: Bool {
        get {
            if let v = defaults.object(forKey: MobileTerminalPreferences.autoReconnectKey) as? Bool { return v }
            return true
        }
        set { defaults.set(newValue, forKey: MobileTerminalPreferences.autoReconnectKey) }
    }

    private var appLockEnabled: Bool {
        get { defaults.bool(forKey: AppLockManager.enabledKey) }
        set { defaults.set(newValue, forKey: AppLockManager.enabledKey) }
    }

    private var lockTimeout: Int {
        get {
            if let v = defaults.object(forKey: AppLockManager.timeoutKey) as? Int { return v }
            return 60
        }
        set { defaults.set(newValue, forKey: AppLockManager.timeoutKey) }
    }

    private var showsHidden: Bool {
        get { defaults.bool(forKey: FilesPreference.showsHiddenKey) }
        set { defaults.set(newValue, forKey: FilesPreference.showsHiddenKey) }
    }

    private var terminalFollowsFiles: Bool {
        get { defaults.bool(forKey: FilesSyncPreference.terminalFollowsFilesKey) }
        set { defaults.set(newValue, forKey: FilesSyncPreference.terminalFollowsFilesKey) }
    }

    private var allowsRemoteClipboard: Bool {
        get { defaults.bool(forKey: RemoteClipboardPreference.allowsWriteKey) }
        set { defaults.set(newValue, forKey: RemoteClipboardPreference.allowsWriteKey) }
    }

    private var showOverviewDashboard: Bool {
        get {
            if let v = defaults.object(forKey: MobileHomeOverviewDashboard.enabledKey) as? Bool { return v }
            return true
        }
        set { defaults.set(newValue, forKey: MobileHomeOverviewDashboard.enabledKey) }
    }

    private var showSSHFlightAnimation: Bool {
        get {
            if let v = defaults.object(forKey: SSHFlightCoordinator.enabledKey) as? Bool { return v }
            return true
        }
        set { defaults.set(newValue, forKey: SSHFlightCoordinator.enabledKey) }
    }

    // MARK: Reactivity

    private func bindObservers() {
        let publishers: [AnyPublisher<Void, Never>] = [
            store.objectWillChange.map { _ in () }.eraseToAnyPublisher(),
            live.objectWillChange.map { _ in () }.eraseToAnyPublisher(),
            sync.objectWillChange.map { _ in () }.eraseToAnyPublisher(),
            updateCenter.objectWillChange.map { _ in () }.eraseToAnyPublisher(),
        ]
        Publishers.MergeMany(publishers)
            .receive(on: RunLoop.main)
            .sink { [weak self] in self?.scheduleReload() }
            .store(in: &cancellables)
        observeAssistantStores()
    }

    private func observeAssistantStores() {
        withObservationTracking {
            let appleReady = AppleIntelligenceStatus.current == .available
            _ = aiStore.effectiveSelection(appleIntelligenceAvailable: appleReady)
            _ = aiStore.activeDisplayName(appleIntelligenceAvailable: appleReady)
            _ = skillStore.enabledSkills.count
            _ = assistant.contextTokenBudget
            _ = assistant.autoCompactContextEnabled
            _ = assistant.crossSessionMemoryEnabled
            _ = assistant.inlineActivityStepsEnabled
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.scheduleReload()
                self.observeAssistantStores()
            }
        }
    }

    private func scheduleReload() {
        guard !reloadScheduled else { return }
        reloadScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.reloadScheduled = false
            self.rebuildRows()
            self.tableView.reloadData()
        }
    }

    private func rebuildRows() {
        var appearance: [RowID] = [.appearance, .hapticsEnabled]
        if hapticsEnabled { appearance.append(.hapticsIntensity) }
        appearance.append(contentsOf: [.terminalEngine, .keyboardBar, .remoteClipboard, .showServerNotes, .showRenewalReminder])

        let sessions: [RowID] = [
            .openTerminalAuto,
            .confirmBeforeClosing,
            .keepAwake,
            .autoReconnect,
            .commandSuggestions,
            .autoSessionLog,
            .stripANSILogs,
            .sessionLogTemplate,
            .browseSessionLogs,
        ]

        var security: [RowID] = [.appLockEnabled]
        if appLockEnabled { security.append(.appLockTimeout) }

        let syncFiles: [RowID] = [.cloudSync, .backupTransfer, .showsHidden, .terminalFollowsFiles, .openAppFiles]

        var sshMonitor: [RowID] = [.timeout, .liveStatus]
        if live.isEnabled { sshMonitor.append(.refreshInterval) }
        sshMonitor.append(contentsOf: [.overviewDashboard, .sshFlightAnimation, .forgetHostKeys])

        let aiAssistant: [RowID] = [.aiProviders, .opsSkills, .contextBudget, .autoCompact, .crossSessionMemory, .inlineActivitySteps]
        let activity: [RowID] = [.agentActivity, .diagnosticLogs]
        let softwareUpdate: [RowID] = [.softwareUpdateStatus, .autoCheckUpdates, .autoDownloadUpdates]
        let about: [RowID] = [.aboutTamio]

        rowsBySection = [appearance, sessions, security, syncFiles, sshMonitor, aiAssistant, activity, softwareUpdate, about]
    }

    // MARK: DataSource

    override func numberOfSections(in _: UITableView) -> Int {
        SectionID.allCases.count
    }

    override func tableView(_: UITableView, numberOfRowsInSection section: Int) -> Int {
        guard rowsBySection.indices.contains(section) else { return 0 }
        return rowsBySection[section].count
    }

    override func tableView(_: UITableView, titleForHeaderInSection section: Int) -> String? {
        guard let id = SectionID(rawValue: section) else { return nil }
        switch id {
        case .appearance: return String(localized: "Appearance & Terminal")
        case .sessions: return String(localized: "Sessions")
        case .security: return String(localized: "Security")
        case .syncFiles: return String(localized: "Sync & Files")
        case .sshMonitor: return String(localized: "SSH & Monitor")
        case .aiAssistant: return String(localized: "AI Assistant")
        case .activity: return String(localized: "Activity & Diagnostics")
        case .softwareUpdate: return String(localized: "Software Update")
        case .about: return String(localized: "About")
        }
    }

    override func tableView(_: UITableView, titleForFooterInSection section: Int) -> String? {
        guard let id = SectionID(rawValue: section) else { return nil }
        switch id {
        case .sessions:
            return String(localized: "Auto-reconnect checks dropped SSH sessions when returning to Tamio or switching between Wi-Fi and cellular. Session logs are saved in Files › On My iPhone › Tamio › SessionLogs.")
        case .security:
            return String(localized: "Blurs the app switcher preview and locks Tamio after leaving the app.")
        case .aiAssistant:
            return String(localized: "Cross-Session Memory summarizes past ops sessions locally so new chats remember recent findings.")
        case .softwareUpdate:
            return String(localized: "Checks zxfccmm4/tamio GitHub Releases for new unsigned iOS IPA builds so you can save or share them for self-signing.")
        default:
            return nil
        }
    }

    override func tableView(_: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let row = rowsBySection[indexPath.section][indexPath.row]
        switch row {
        // Appearance & Terminal
        case .appearance:
            let current = AppearancePreference(rawValue: appearanceRaw) ?? .system
            let label = switch current {
            case .system: String(localized: "System")
            case .light: String(localized: "Light")
            case .dark: String(localized: "Dark")
            }
            return makeMenuCell(title: String(localized: "Appearance"), icon: "circle.lefthalf.filled", tint: .systemIndigo, value: label, menu: makeAppearanceMenu(current: current))
        case .hapticsEnabled:
            return makeSwitchCell(title: String(localized: "Haptic Feedback"), icon: "iphone.radiowaves.left.and.right", tint: .systemOrange, isOn: hapticsEnabled) { [weak self] on in
                self?.hapticsEnabled = on
                self?.rebuildRows()
                self?.tableView.reloadSections(IndexSet(integer: SectionID.appearance.rawValue), with: .automatic)
            }
        case .hapticsIntensity:
            let current = HapticsIntensity(rawValue: hapticsIntensityRaw) ?? .medium
            return makeMenuCell(title: String(localized: "Haptic Intensity"), icon: "waveform", tint: .systemOrange, value: current.displayString, menu: makeHapticsMenu(current: current))
        case .terminalEngine:
            return makeNavCell(title: String(localized: "Terminal Engine & Themes"), icon: "paintpalette.fill", tint: .systemPink)
        case .keyboardBar:
            return makeNavCell(title: String(localized: "Keyboard Bar"), icon: "keyboard.fill", tint: .systemPurple)
        case .remoteClipboard:
            return makeSwitchCell(title: String(localized: "Allow Programs to Copy (OSC 52)"), icon: "doc.on.clipboard.fill", tint: .systemTeal, isOn: allowsRemoteClipboard) { [weak self] on in
                self?.allowsRemoteClipboard = on
            }
        case .showServerNotes:
            return makeSwitchCell(title: String(localized: "Show Server Notes"), icon: "note.text", tint: .systemBlue, isOn: store.showServerNotes) { [weak self] on in
                self?.store.showServerNotes = on
            }
        case .showRenewalReminder:
            return makeSwitchCell(title: String(localized: "Show VPS Renewal Reminders"), icon: "calendar.badge.clock", tint: .systemOrange, isOn: store.showRenewalReminder) { [weak self] on in
                self?.store.showRenewalReminder = on
            }

        // Sessions
        case .openTerminalAuto:
            return makeSwitchCell(title: String(localized: "Open Terminal Automatically"), icon: "terminal.fill", tint: .systemBlue, isOn: store.openInterfaceAutomatically) { [weak self] on in
                self?.store.openInterfaceAutomatically = on
            }
        case .confirmBeforeClosing:
            return makeSwitchCell(title: String(localized: "Confirm Before Closing"), icon: "exclamationmark.shield.fill", tint: .systemOrange, isOn: !store.disableConformation) { [weak self] on in
                self?.store.disableConformation = !on
            }
        case .keepAwake:
            return makeSwitchCell(title: String(localized: "Keep Screen Awake"), icon: "sun.max.fill", tint: .systemYellow, isOn: keepAwake) { [weak self] on in
                self?.keepAwake = on
            }
        case .autoReconnect:
            return makeSwitchCell(title: String(localized: "Auto-Reconnect on Resume"), icon: "arrow.triangle.2.circlepath", tint: .systemGreen, isOn: autoReconnect) { [weak self] on in
                self?.autoReconnect = on
            }
        case .commandSuggestions:
            return makeSwitchCell(title: String(localized: "Command Suggestions"), icon: "clock.arrow.circlepath", tint: .systemIndigo, isOn: CommandHistoryStore.isEnabled) { on in
                CommandHistoryStore.isEnabled = on
            }
        case .autoSessionLog:
            return makeSwitchCell(title: String(localized: "Auto-Record Session Logs"), icon: "record.circle", tint: .systemRed, isOn: SessionLogSettings.autoStart) { on in
                SessionLogSettings.autoStart = on
            }
        case .stripANSILogs:
            return makeSwitchCell(title: String(localized: "Strip ANSI Codes in Logs"), icon: "doc.plaintext", tint: .systemOrange, isOn: SessionLogSettings.stripANSI) { on in
                SessionLogSettings.stripANSI = on
            }
        case .sessionLogTemplate:
            return makeNavCell(
                title: String(localized: "Log Filename Format"),
                icon: "textformat",
                tint: .systemTeal,
                detail: SessionLogSettings.filenameTemplate,
                monospacedDetail: true
            )
        case .browseSessionLogs:
            let count = SessionLogSettings.savedLogFiles().count
            return makeNavCell(
                title: String(localized: "Saved Session Logs"),
                icon: "folder.fill",
                tint: .systemBlue,
                detail: count > 0 ? "\(count)" : nil,
                monospacedDetail: true
            )

        // Security
        case .appLockEnabled:
            return makeSwitchCell(title: String(localized: "Face ID / Passcode Lock"), icon: "faceid", tint: .systemGreen, isOn: appLockEnabled) { [weak self] on in
                self?.appLockEnabled = on
                self?.rebuildRows()
                self?.tableView.reloadSections(IndexSet(integer: SectionID.security.rawValue), with: .automatic)
            }
        case .appLockTimeout:
            let label = switch lockTimeout {
            case 0: String(localized: "Immediately")
            case 300: String(localized: "5 minutes")
            default: String(localized: "1 minute")
            }
            return makeMenuCell(title: String(localized: "Require After"), icon: "timer", tint: .secondaryLabel, value: label, menu: makeLockTimeoutMenu())

        // Sync & Files
        case .cloudSync:
            return makeNavCell(title: String(localized: "iCloud Sync"), icon: "icloud.fill", tint: .systemBlue, detail: syncStatusLabel)
        case .backupTransfer:
            return makeNavCell(title: String(localized: "Export & Import Backup"), icon: "arrow.up.arrow.down.circle.fill", tint: .systemCyan)
        case .showsHidden:
            return makeSwitchCell(title: String(localized: "Show Hidden Files in SFTP"), icon: "eye.fill", tint: .systemIndigo, isOn: showsHidden) { [weak self] on in
                self?.showsHidden = on
            }
        case .terminalFollowsFiles:
            return makeSwitchCell(title: String(localized: "Terminal Follows Files"), icon: "arrow.triangle.2.circlepath", tint: .systemTeal, isOn: terminalFollowsFiles) { [weak self] on in
                self?.terminalFollowsFiles = on
            }
        case .openAppFiles:
            return makeNavCell(title: String(localized: "Open App Files"), icon: "folder.fill", tint: .systemBlue, trailingSymbol: "arrow.up.right")

        // SSH & Monitor
        case .timeout:
            return makeTimeoutCell()
        case .liveStatus:
            return makeSwitchCell(title: String(localized: "Live Server Status"), icon: "waveform.path.ecg", tint: .systemGreen, isOn: live.isEnabled) { [weak self] on in
                self?.live.isEnabled = on
                self?.rebuildRows()
                self?.tableView.reloadSections(IndexSet(integer: SectionID.sshMonitor.rawValue), with: .automatic)
            }
        case .refreshInterval:
            let current = max(3, store.monitorInterval)
            return makeMenuCell(
                title: String(localized: "Refresh Interval"),
                icon: "gauge.with.dots.needle.67percent",
                tint: .systemTeal,
                value: String(localized: "Every \(current) s"),
                menu: makeRefreshIntervalMenu(current: current)
            )
        case .overviewDashboard:
            return makeSwitchCell(title: String(localized: "Show fleet overview dashboard"), icon: "globe.asia.australia.fill", tint: .systemBlue, isOn: showOverviewDashboard) { [weak self] on in
                self?.showOverviewDashboard = on
            }
        case .sshFlightAnimation:
            return makeSwitchCell(title: String(localized: "SSH flight route animation"), icon: "airplane.departure", tint: .systemCyan, isOn: showSSHFlightAnimation) { [weak self] on in
                self?.showSSHFlightAnimation = on
            }
        case .forgetHostKeys:
            return makeForgetKeysCell()

        // AI Assistant
        case .aiProviders:
            let appleReady = AppleIntelligenceStatus.current == .available
            let selection = aiStore.effectiveSelection(appleIntelligenceAvailable: appleReady)
            let name = aiStore.activeDisplayName(appleIntelligenceAvailable: appleReady)
            let iconSource = AIProviderIconSource.from(selection: selection, store: aiStore)
            return makeAIProvidersCell(iconSource: iconSource, activeName: name)
        case .opsSkills:
            return makeNavCell(
                title: String(localized: "Ops Skills"),
                icon: "wand.and.stars",
                tint: .systemPurple,
                detail: "\(skillStore.enabledSkills.count)",
                monospacedDetail: true
            )
        case .contextBudget:
            let current = assistant.contextTokenBudget
            let label = contextBudgets.first { $0.tokens == current }?.label ?? "\(current / 1000)K"
            return makeMenuCell(title: String(localized: "Context Budget"), icon: "memorychip.fill", tint: .systemIndigo, value: label, menu: makeContextBudgetMenu(current: current))
        case .autoCompact:
            return makeSwitchCell(title: String(localized: "Auto-Compact Context"), icon: "arrow.down.right.and.arrow.up.left", tint: .systemBlue, isOn: assistant.autoCompactContextEnabled) { [weak self] on in
                self?.assistant.autoCompactContextEnabled = on
            }
        case .crossSessionMemory:
            return makeSwitchCell(title: String(localized: "Cross-Session Memory"), icon: "brain.head.profile", tint: .systemPink, isOn: assistant.crossSessionMemoryEnabled) { [weak self] on in
                self?.assistant.crossSessionMemoryEnabled = on
            }
        case .inlineActivitySteps:
            return makeSwitchCell(title: String(localized: "Inline Activity Steps"), icon: "list.bullet.indent", tint: .systemTeal, isOn: assistant.inlineActivityStepsEnabled) { [weak self] on in
                self?.assistant.inlineActivityStepsEnabled = on
            }

        // Activity & Diagnostics
        case .agentActivity:
            return makeNavCell(title: String(localized: "MCP Agent Activity"), icon: "sparkles", tint: .systemPurple)
        case .diagnosticLogs:
            return makeNavCell(title: String(localized: "Diagnostic Logs"), icon: "doc.text.magnifyingglass", tint: .secondaryLabel)

        // Software Update
        case .softwareUpdateStatus:
            return makeUpdateStatusCell()
        case .autoCheckUpdates:
            return makeSwitchCell(title: String(localized: "Check Automatically"), icon: "arrow.triangle.2.circlepath.circle.fill", tint: .systemBlue, isOn: updateCenter.automaticallyChecksForUpdates) { [weak self] on in
                self?.updateCenter.automaticallyChecksForUpdates = on
                self?.tableView.reloadSections(IndexSet(integer: SectionID.softwareUpdate.rawValue), with: .none)
            }
        case .autoDownloadUpdates:
            return makeSwitchCell(
                title: String(localized: "Download IPA Automatically"),
                icon: "icloud.and.arrow.down.fill",
                tint: .systemIndigo,
                isOn: updateCenter.automaticallyDownloadsUpdates,
                enabled: updateCenter.automaticallyChecksForUpdates
            ) { [weak self] on in
                self?.updateCenter.automaticallyDownloadsUpdates = on
            }

        // About
        case .aboutTamio:
            return makeAboutCell()
        }
    }

    // MARK: Selection

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        let row = rowsBySection[indexPath.section][indexPath.row]
        switch row {
        case .terminalEngine:
            let host = UIHostingController(rootView: GhosttySettingsDestination())
            host.title = String(localized: "Terminal Engine & Themes")
            host.navigationItem.largeTitleDisplayMode = .never
            navigationController?.pushViewController(host, animated: true)
        case .keyboardBar:
            let editor = KeyboardBarEditorTableController()
            let nav = UINavigationController(rootViewController: editor)
            editor.navigationItem.rightBarButtonItem = UIBarButtonItem(
                systemItem: .done,
                primaryAction: UIAction { [weak nav] _ in nav?.dismiss(animated: true) }
            )
            present(nav, animated: true)
        case .cloudSync:
            let vc = CloudSyncSettingsViewController()
            navigationController?.pushViewController(vc, animated: true)
        case .backupTransfer:
            let vc = BackupTransferTableController()
            vc.title = String(localized: "Export & Import Backup")
            vc.navigationItem.largeTitleDisplayMode = .never
            navigationController?.pushViewController(vc, animated: true)
        case .sessionLogTemplate:
            SessionLogUIHelper.presentTemplateEditor(from: self) { [weak self] in
                self?.tableView.reloadSections(IndexSet(integer: SectionID.sessions.rawValue), with: .none)
            }
        case .browseSessionLogs:
            let vc = SessionLogsTableController()
            vc.navigationItem.largeTitleDisplayMode = .never
            navigationController?.pushViewController(vc, animated: true)
        case .openAppFiles:
            UIBridge.openFileContainer()
        case .forgetHostKeys:
            guard hostKeyCount > 0 else { return }
            UIBridge.requiresConfirmation(
                message: String(localized: "Forget all saved host keys?"),
                confirmTitle: String(localized: "Forget All"),
                destructive: true
            ) { [weak self] confirmed in
                guard confirmed, let self else { return }
                KnownHosts.shared.forgetAll()
                self.hostKeyCount = KnownHosts.shared.count
                self.tableView.reloadSections(IndexSet(integer: SectionID.sshMonitor.rawValue), with: .none)
            }
        case .aiProviders:
            let host = UIHostingController(rootView: AIProviderSettingsView(store: aiStore))
            host.navigationItem.largeTitleDisplayMode = .never
            navigationController?.pushViewController(host, animated: true)
        case .opsSkills:
            let host = UIHostingController(rootView: ServerOpsSkillsView(store: skillStore, assistant: assistant, showsDoneButton: false))
            host.navigationItem.largeTitleDisplayMode = .never
            navigationController?.pushViewController(host, animated: true)
        case .agentActivity:
            navigationController?.pushViewController(MobileAgentActivityTableController(), animated: true)
        case .diagnosticLogs:
            let vc = DiagnosticLogViewController()
            vc.navigationItem.largeTitleDisplayMode = .never
            navigationController?.pushViewController(vc, animated: true)
        case .softwareUpdateStatus:
            HapticsPreference.impact()
            updateCenter.checkNow()
        case .aboutTamio:
            let vc = AboutTableViewController()
            vc.title = String(localized: "About Tamio")
            vc.navigationItem.largeTitleDisplayMode = .never
            navigationController?.pushViewController(vc, animated: true)
        default:
            break
        }
    }

    // MARK: Menus

    private func makeAppearanceMenu(current: AppearancePreference) -> UIMenu {
        let items: [(AppearancePreference, String)] = [
            (.system, String(localized: "System")),
            (.light, String(localized: "Light")),
            (.dark, String(localized: "Dark")),
        ]
        return UIMenu(children: items.map { item, title in
            UIAction(title: title, state: current == item ? .on : .off) { [weak self] _ in
                self?.appearanceRaw = item.rawValue
                self?.tableView.reloadSections(IndexSet(integer: SectionID.appearance.rawValue), with: .none)
            }
        })
    }

    private func makeHapticsMenu(current: HapticsIntensity) -> UIMenu {
        UIMenu(children: HapticsIntensity.allCases.map { level in
            UIAction(title: level.displayString, state: current == level ? .on : .off) { [weak self] _ in
                self?.hapticsIntensityRaw = level.rawValue
                self?.tableView.reloadSections(IndexSet(integer: SectionID.appearance.rawValue), with: .none)
            }
        })
    }

    private func makeLockTimeoutMenu() -> UIMenu {
        let options: [(Int, String)] = [
            (0, String(localized: "Immediately")),
            (60, String(localized: "1 minute")),
            (300, String(localized: "5 minutes")),
        ]
        return UIMenu(children: options.map { value, title in
            UIAction(title: title, state: lockTimeout == value ? .on : .off) { [weak self] _ in
                self?.lockTimeout = value
                self?.tableView.reloadSections(IndexSet(integer: SectionID.security.rawValue), with: .none)
            }
        })
    }

    private func makeRefreshIntervalMenu(current: Int) -> UIMenu {
        UIMenu(children: refreshIntervals.map { seconds in
            UIAction(title: String(localized: "Every \(seconds) s"), state: current == seconds ? .on : .off) { [weak self] _ in
                self?.store.monitorInterval = seconds
                self?.tableView.reloadSections(IndexSet(integer: SectionID.sshMonitor.rawValue), with: .none)
            }
        })
    }

    private func makeContextBudgetMenu(current: Int) -> UIMenu {
        UIMenu(children: contextBudgets.map { entry in
            UIAction(title: entry.label, state: current == entry.tokens ? .on : .off) { [weak self] _ in
                self?.assistant.contextTokenBudget = entry.tokens
                self?.tableView.reloadSections(IndexSet(integer: SectionID.aiAssistant.rawValue), with: .none)
            }
        })
    }

    // MARK: Cell Builders

    private func makeBadge(systemImage: String, tint: UIColor, size: CGFloat = 28) -> UIView {
        let box = UIView()
        box.backgroundColor = tint.withAlphaComponent(0.14)
        box.layer.cornerRadius = size * 0.28
        box.layer.cornerCurve = .continuous
        box.translatesAutoresizingMaskIntoConstraints = false
        let iv = UIImageView(image: UIImage(systemName: systemImage))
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

    private func baseRowCell(selectionStyle: UITableViewCell.SelectionStyle = .default) -> UITableViewCell {
        let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
        cell.backgroundColor = .secondarySystemGroupedBackground
        cell.selectionStyle = selectionStyle
        return cell
    }

    private func pinRow(_ row: UIStackView, in cell: UITableViewCell, trailing: CGFloat = 16) {
        row.translatesAutoresizingMaskIntoConstraints = false
        cell.contentView.addSubview(row)
        NSLayoutConstraint.activate([
            row.topAnchor.constraint(equalTo: cell.contentView.topAnchor, constant: 10),
            row.bottomAnchor.constraint(equalTo: cell.contentView.bottomAnchor, constant: -10),
            row.leadingAnchor.constraint(equalTo: cell.contentView.leadingAnchor, constant: 16),
            row.trailingAnchor.constraint(equalTo: cell.contentView.trailingAnchor, constant: -trailing),
            row.heightAnchor.constraint(greaterThanOrEqualToConstant: 28),
        ])
    }

    private func makeTitleLabel(_ text: String, color: UIColor = .label) -> UILabel {
        let label = UILabel()
        label.text = text
        label.font = .preferredFont(forTextStyle: .body)
        label.textColor = color
        label.numberOfLines = 0
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return label
    }

    private func makeSwitchCell(
        title: String,
        icon: String,
        tint: UIColor,
        isOn: Bool,
        enabled: Bool = true,
        onChange: @escaping (Bool) -> Void
    ) -> UITableViewCell {
        let cell = baseRowCell(selectionStyle: .none)
        let badge = makeBadge(systemImage: icon, tint: tint)
        let label = makeTitleLabel(title, color: enabled ? .label : .tertiaryLabel)
        let toggle = UISwitch()
        toggle.isOn = isOn
        toggle.isEnabled = enabled
        toggle.addAction(UIAction { [weak toggle] _ in
            guard let toggle else { return }
            onChange(toggle.isOn)
        }, for: .valueChanged)
        let row = UIStackView(arrangedSubviews: [badge, label, toggle])
        row.axis = .horizontal
        row.alignment = .center
        row.spacing = 12
        pinRow(row, in: cell)
        return cell
    }

    private func makeNavCell(
        title: String,
        icon: String,
        tint: UIColor,
        detail: String? = nil,
        monospacedDetail: Bool = false,
        trailingSymbol: String = "chevron.right"
    ) -> UITableViewCell {
        let cell = baseRowCell(selectionStyle: .default)
        let badge = makeBadge(systemImage: icon, tint: tint)
        let label = makeTitleLabel(title)
        var views: [UIView] = [badge, label]
        if let detail, !detail.isEmpty {
            let d = UILabel()
            d.text = detail
            d.font = monospacedDetail
                ? .monospacedDigitSystemFont(ofSize: 15, weight: .regular)
                : .preferredFont(forTextStyle: .subheadline)
            d.textColor = .secondaryLabel
            d.numberOfLines = 0
            d.textAlignment = .right
            d.setContentHuggingPriority(.required, for: .horizontal)
            d.setContentCompressionResistancePriority(.required, for: .horizontal)
            views.append(d)
        }
        let chevron = UIImageView(image: UIImage(systemName: trailingSymbol))
        chevron.tintColor = .tertiaryLabel
        chevron.preferredSymbolConfiguration = .init(pointSize: 12, weight: .semibold)
        chevron.contentMode = .scaleAspectFit
        chevron.setContentHuggingPriority(.required, for: .horizontal)
        chevron.setContentCompressionResistancePriority(.required, for: .horizontal)
        views.append(chevron)

        let row = UIStackView(arrangedSubviews: views)
        row.axis = .horizontal
        row.alignment = .center
        row.spacing = 10
        pinRow(row, in: cell)
        return cell
    }

    private func makeMenuCell(title: String, icon: String, tint: UIColor, value: String, menu: UIMenu) -> UITableViewCell {
        let cell = baseRowCell(selectionStyle: .none)
        let badge = makeBadge(systemImage: icon, tint: tint)
        let label = makeTitleLabel(title)

        let button = UIButton(type: .system)
        var cfg = UIButton.Configuration.plain()
        cfg.title = value
        cfg.image = UIImage(systemName: "chevron.up.chevron.down")
        cfg.imagePlacement = .trailing
        cfg.imagePadding = 5
        cfg.preferredSymbolConfigurationForImage = .init(pointSize: 11, weight: .semibold)
        cfg.baseForegroundColor = .secondaryLabel
        cfg.contentInsets = NSDirectionalEdgeInsets(top: 4, leading: 6, bottom: 4, trailing: 0)
        button.configuration = cfg
        button.menu = menu
        button.showsMenuAsPrimaryAction = true
        button.setContentHuggingPriority(.required, for: .horizontal)
        button.setContentCompressionResistancePriority(.required, for: .horizontal)

        let row = UIStackView(arrangedSubviews: [badge, label, button])
        row.axis = .horizontal
        row.alignment = .center
        row.spacing = 10
        pinRow(row, in: cell)
        return cell
    }

    private func makeTimeoutCell() -> UITableViewCell {
        let cell = baseRowCell(selectionStyle: .none)
        let badge = makeBadge(systemImage: "clock.fill", tint: .systemOrange)
        let label = makeTitleLabel(String(localized: "Connection Timeout"))
        let valueLabel = UILabel()
        valueLabel.text = String(localized: "\(store.timeout) s")
        valueLabel.font = .monospacedDigitSystemFont(ofSize: 15, weight: .regular)
        valueLabel.textColor = .secondaryLabel
        valueLabel.setContentHuggingPriority(.required, for: .horizontal)

        let stepper = UIStepper()
        stepper.minimumValue = 2
        stepper.maximumValue = 30
        stepper.stepValue = 1
        stepper.value = Double(store.timeout)
        stepper.addAction(UIAction { [weak self, weak valueLabel] action in
            guard let self, let s = action.sender as? UIStepper else { return }
            let next = Int(s.value.rounded())
            self.store.timeout = next
            valueLabel?.text = String(localized: "\(next) s")
        }, for: .valueChanged)

        let row = UIStackView(arrangedSubviews: [badge, label, valueLabel, stepper])
        row.axis = .horizontal
        row.alignment = .center
        row.spacing = 10
        pinRow(row, in: cell)
        return cell
    }

    private func makeForgetKeysCell() -> UITableViewCell {
        let enabled = hostKeyCount > 0
        let cell = baseRowCell(selectionStyle: enabled ? .default : .none)
        let badge = makeBadge(systemImage: "key.slash.fill", tint: .systemRed)
        let label = makeTitleLabel(String(localized: "Forget Saved Host Keys"), color: enabled ? .systemRed : .tertiaryLabel)
        let countLabel = UILabel()
        countLabel.text = "\(hostKeyCount)"
        countLabel.font = .monospacedDigitSystemFont(ofSize: 15, weight: .regular)
        countLabel.textColor = enabled ? .secondaryLabel : .tertiaryLabel
        countLabel.setContentHuggingPriority(.required, for: .horizontal)
        let row = UIStackView(arrangedSubviews: [badge, label, countLabel])
        row.axis = .horizontal
        row.alignment = .center
        row.spacing = 12
        pinRow(row, in: cell)
        return cell
    }

    private func makeAIProvidersCell(iconSource: AIProviderIconSource, activeName: String) -> UITableViewCell {
        let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
        cell.backgroundColor = .secondarySystemGroupedBackground
        cell.selectionStyle = .default
        let iconBox = UIView()
        iconBox.backgroundColor = UIColor.systemPurple.withAlphaComponent(0.11)
        iconBox.layer.cornerRadius = 8
        iconBox.layer.cornerCurve = .continuous
        iconBox.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            iconBox.widthAnchor.constraint(equalToConstant: 28),
            iconBox.heightAnchor.constraint(equalToConstant: 28),
        ])
        let iconView = AIProviderInlineIconUIView(source: iconSource, size: 20)
        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconBox.addSubview(iconView)
        NSLayoutConstraint.activate([
            iconView.centerXAnchor.constraint(equalTo: iconBox.centerXAnchor),
            iconView.centerYAnchor.constraint(equalTo: iconBox.centerYAnchor),
        ])

        let label = makeTitleLabel(String(localized: "AI Providers"))
        let detail = UILabel()
        detail.text = activeName
        detail.font = .preferredFont(forTextStyle: .subheadline)
        detail.textColor = .secondaryLabel
        detail.numberOfLines = 0
        detail.textAlignment = .right
        detail.setContentHuggingPriority(.required, for: .horizontal)
        detail.setContentCompressionResistancePriority(.required, for: .horizontal)

        let chevron = UIImageView(image: UIImage(systemName: "chevron.right"))
        chevron.tintColor = .tertiaryLabel
        chevron.preferredSymbolConfiguration = .init(pointSize: 12, weight: .semibold)
        chevron.contentMode = .scaleAspectFit
        chevron.setContentHuggingPriority(.required, for: .horizontal)
        chevron.setContentCompressionResistancePriority(.required, for: .horizontal)

        let row = UIStackView(arrangedSubviews: [iconBox, label, detail, chevron])
        row.axis = .horizontal
        row.alignment = .center
        row.spacing = 10
        pinRow(row, in: cell)
        return cell
    }

    private func makeUpdateStatusCell() -> UITableViewCell {
        let cell = baseRowCell(selectionStyle: .default)
        let (statusText, badgeTint, badgeLabel) = updateStatusDisplay()
        let badge = makeBadge(systemImage: "arrow.down.circle.fill", tint: badgeTint)

        let titleLabel = UILabel()
        titleLabel.text = String(localized: "Software Update")
        titleLabel.font = .preferredFont(forTextStyle: .body)
        titleLabel.textColor = .label

        let subLabel = UILabel()
        subLabel.text = statusText
        subLabel.font = .monospacedDigitSystemFont(ofSize: 13, weight: .regular)
        subLabel.textColor = .secondaryLabel
        subLabel.numberOfLines = 0

        let stack = UIStackView(arrangedSubviews: [titleLabel, subLabel])
        stack.axis = .vertical
        stack.spacing = 2
        stack.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        var views: [UIView] = [badge, stack]
        if case .checking = updateCenter.state {
            let spinner = UIActivityIndicatorView(style: .medium)
            spinner.startAnimating()
            spinner.setContentHuggingPriority(.required, for: .horizontal)
            views.append(spinner)
        } else if let badgeLabel {
            let pill = UILabel()
            pill.text = "  \(badgeLabel)  "
            pill.font = .monospacedDigitSystemFont(ofSize: 12, weight: .semibold)
            pill.textColor = badgeTint
            pill.backgroundColor = badgeTint.withAlphaComponent(0.14)
            pill.layer.cornerRadius = 10
            pill.layer.masksToBounds = true
            pill.setContentHuggingPriority(.required, for: .horizontal)
            pill.setContentCompressionResistancePriority(.required, for: .horizontal)
            views.append(pill)
        }
        let chevron = UIImageView(image: UIImage(systemName: "chevron.right"))
        chevron.tintColor = .tertiaryLabel
        chevron.preferredSymbolConfiguration = .init(pointSize: 12, weight: .semibold)
        chevron.contentMode = .scaleAspectFit
        chevron.setContentHuggingPriority(.required, for: .horizontal)
        chevron.setContentCompressionResistancePriority(.required, for: .horizontal)
        views.append(chevron)

        let row = UIStackView(arrangedSubviews: views)
        row.axis = .horizontal
        row.alignment = .center
        row.spacing = 10
        pinRow(row, in: cell)
        return cell
    }

    private func makeAboutCell() -> UITableViewCell {
        let cell = baseRowCell(selectionStyle: .default)
        let logo = UIImageView(image: UIImage(named: "TamioLogo"))
        logo.contentMode = .scaleAspectFit
        logo.layer.cornerRadius = 6.5
        logo.layer.cornerCurve = .continuous
        logo.layer.masksToBounds = true
        logo.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            logo.widthAnchor.constraint(equalToConstant: 28),
            logo.heightAnchor.constraint(equalToConstant: 28),
        ])

        let label = makeTitleLabel(String(localized: "About Tamio"))
        let version = UILabel()
        version.text = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""
        version.font = .monospacedDigitSystemFont(ofSize: 15, weight: .regular)
        version.textColor = .secondaryLabel
        version.setContentHuggingPriority(.required, for: .horizontal)

        let chevron = UIImageView(image: UIImage(systemName: "chevron.right"))
        chevron.tintColor = .tertiaryLabel
        chevron.preferredSymbolConfiguration = .init(pointSize: 12, weight: .semibold)
        chevron.contentMode = .scaleAspectFit
        chevron.setContentHuggingPriority(.required, for: .horizontal)
        chevron.setContentCompressionResistancePriority(.required, for: .horizontal)

        let row = UIStackView(arrangedSubviews: [logo, label, version, chevron])
        row.axis = .horizontal
        row.alignment = .center
        row.spacing = 10
        pinRow(row, in: cell)
        return cell
    }

    private var syncStatusLabel: String {
        switch sync.status {
        case .off: return String(localized: "Off")
        case .syncing: return String(localized: "Syncing…")
        case .synced: return String(localized: "Synced")
        case .locked: return String(localized: "Locked")
        case .unavailable, .unreadable, .failed: return String(localized: "Unavailable")
        }
    }

    private func updateStatusDisplay() -> (String, UIColor, String?) {
        switch updateCenter.state {
        case .checking:
            return (String(localized: "Checking GitHub Releases…"), RXNativeColor.accent, nil)
        case let .available(release):
            return (String(localized: "Tamio \(release.version) is available"), RXNativeColor.accent, "v\(release.version)")
        case let .downloading(release, progress, _, _, _):
            let pct = Int((progress * 100).rounded())
            return (String(localized: "Downloading Tamio \(release.version) (\(pct)%)…"), RXNativeColor.accent, "\(pct)%")
        case let .verifying(release):
            return (String(localized: "Verifying Tamio \(release.version) IPA…"), RXNativeColor.accent, nil)
        case let .readyToSave(release, _, _):
            return (String(localized: "Tamio \(release.version) IPA ready to save"), .systemGreen, String(localized: "Ready"))
        case .upToDate:
            return (String(localized: "Up to date (Tamio \(MobileUpdateCenter.currentVersion))"), .systemGreen, nil)
        case let .failed(message):
            return (message, .systemOrange, nil)
        case .idle:
            let text: String
            if let version = updateCenter.available {
                text = String(localized: "Tamio \(version) is available")
            } else if let last = updateCenter.lastUpdateCheck {
                text = String(localized: "Last checked \(RXFormat.relative(last))")
            } else {
                text = String(localized: "Check GitHub Releases for new IPA builds")
            }
            return (text, RXNativeColor.accent, updateCenter.available.map { "v\($0)" })
        }
    }
}

// MARK: - Pure UIKit iCloud Sync Page

@MainActor
private final class CloudSyncSettingsViewController: UIViewController {
    override func viewDidLoad() {
        super.viewDidLoad()
        title = String(localized: "iCloud Sync")
        navigationItem.largeTitleDisplayMode = .never
        view.backgroundColor = .systemGroupedBackground

        let scroll = UIScrollView()
        scroll.applySoftTopEdgeEffect()
        scroll.alwaysBounceVertical = true
        scroll.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scroll)

        let card = UIView()
        card.backgroundColor = .secondarySystemGroupedBackground
        card.layer.cornerRadius = 16
        card.layer.cornerCurve = .continuous
        card.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(card)

        let syncView = CloudSyncSettingsUIView()
        syncView.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(syncView)

        NSLayoutConstraint.activate([
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: view.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            card.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: 16),
            card.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -16),
            card.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 16),
            card.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -16),
            card.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor, constant: -32),

            syncView.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 16),
            syncView.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -16),
            syncView.topAnchor.constraint(equalTo: card.topAnchor, constant: 16),
            syncView.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -16),
        ])
    }
}

// MARK: - Thin SwiftUI Destination Hosts

private struct GhosttySettingsDestination: View {
    @ObservedObject private var store = TamioStore.shared

    var body: some View {
        GhosttyConfigurationView(
            hostSections: [],
            onApplied: { size in
                if let size {
                    let rounded = Int(size.rounded())
                    if store.terminalFontSize != rounded { store.terminalFontSize = rounded }
                }
            }
        )
        .navigationTitle("Terminal Engine & Themes")
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct CloudSyncSettingsPage: View {
    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                CloudSyncSettings()
                    .padding(16)
                    .background(
                        Color(uiColor: .secondarySystemGroupedBackground),
                        in: RoundedRectangle(cornerRadius: 16, style: .continuous)
                    )
            }
            .padding(16)
        }
        .appleSoftTopEdgeEffect()
        .appleGroupedBackground()
        .navigationTitle("iCloud Sync")
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: - Pure UIKit MCP Agent Activity Page

@MainActor
private final class MobileAgentActivityTableController: UITableViewController {
    private let log = AgentServer.shared.log
    private var selectedServer: String?
    private var expandedIDs: Set<AgentActivity.ID> = []
    private var cancellables = Set<AnyCancellable>()

    init() {
        super.init(style: .insetGrouped)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        tableView.applySoftTopEdgeEffect()
        title = String(localized: "MCP Agent Activity")
        navigationItem.largeTitleDisplayMode = .never
        view.backgroundColor = .systemGroupedBackground
        tableView.backgroundColor = .systemGroupedBackground
        tableView.rowHeight = UITableView.automaticDimension
        tableView.estimatedRowHeight = 72
        log.objectWillChange
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.updateEmptyState()
                self?.tableView.reloadData()
            }
            .store(in: &cancellables)
        updateEmptyState()
    }

    private var servers: [(id: String, name: String)] {
        var names: [String: String] = [:]
        for entry in log.entries {
            for (id, name) in zip(entry.hosts, entry.hostNames) { names[id] = name }
        }
        for machine in TamioStore.shared.machineGroup.machines where names[machine.id.uuidString] != nil {
            names[machine.id.uuidString] = machine.name
        }
        return names.map { (id: $0.key, name: $0.value) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private var shown: [AgentActivity] {
        let filtered = selectedServer.map { id in log.entries.filter { $0.hosts.contains(id) } } ?? log.entries
        return Array(filtered.suffix(50).reversed())
    }

    private func updateEmptyState() {
        if log.entries.isEmpty {
            var cfg = UIContentUnavailableConfiguration.empty()
            cfg.image = UIImage(systemName: "sparkles")
            cfg.text = String(localized: "No Agent Activity Yet")
            cfg.secondaryText = String(localized: "MCP actions approved on your Mac sync here over iCloud so you can review what AI agents did on your servers.")
            contentUnavailableConfiguration = cfg
        } else {
            contentUnavailableConfiguration = nil
        }
    }

    override func numberOfSections(in _: UITableView) -> Int {
        log.entries.isEmpty ? 0 : 2
    }

    override func tableView(_: UITableView, numberOfRowsInSection section: Int) -> Int {
        section == 0 ? 1 : shown.count
    }

    override func tableView(_: UITableView, titleForHeaderInSection section: Int) -> String? {
        section == 1 ? String(localized: "History") : nil
    }

    override func tableView(_: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        if indexPath.section == 0 {
            let cell = UITableViewCell(style: .value1, reuseIdentifier: nil)
            cell.backgroundColor = .secondarySystemGroupedBackground
            cell.selectionStyle = .none
            let label = UILabel()
            label.text = String(localized: "Server")
            label.font = .preferredFont(forTextStyle: .body)
            let button = UIButton(type: .system)
            var cfg = UIButton.Configuration.plain()
            cfg.title = selectedServer.flatMap { id in servers.first { $0.id == id }?.name } ?? String(localized: "All Servers")
            cfg.image = UIImage(systemName: "chevron.up.chevron.down")
            cfg.imagePlacement = .trailing
            cfg.imagePadding = 5
            cfg.baseForegroundColor = .secondaryLabel
            button.configuration = cfg
            button.showsMenuAsPrimaryAction = true
            var actions: [UIAction] = [
                UIAction(title: String(localized: "All Servers"), state: selectedServer == nil ? .on : .off) { [weak self] _ in
                    self?.selectedServer = nil
                    self?.tableView.reloadData()
                },
            ]
            for item in servers {
                actions.append(UIAction(title: item.name, state: selectedServer == item.id ? .on : .off) { [weak self] _ in
                    self?.selectedServer = item.id
                    self?.tableView.reloadData()
                })
            }
            button.menu = UIMenu(children: actions)
            let row = UIStackView(arrangedSubviews: [label, UIView(), button])
            row.axis = .horizontal
            row.alignment = .center
            row.translatesAutoresizingMaskIntoConstraints = false
            cell.contentView.addSubview(row)
            NSLayoutConstraint.activate([
                row.topAnchor.constraint(equalTo: cell.contentView.topAnchor, constant: 8),
                row.bottomAnchor.constraint(equalTo: cell.contentView.bottomAnchor, constant: -8),
                row.leadingAnchor.constraint(equalTo: cell.contentView.leadingAnchor, constant: 16),
                row.trailingAnchor.constraint(equalTo: cell.contentView.trailingAnchor, constant: -12),
            ])
            return cell
        }

        let entry = shown[indexPath.row]
        let expanded = expandedIDs.contains(entry.id)
        let showsHosts = selectedServer == nil
        let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
        cell.backgroundColor = .secondarySystemGroupedBackground

        let iconName = (entry.steps?.count ?? 0) > 1
            ? "list.bullet"
            : (entry.tool == "report" ? "text.bubble" : (entry.tool.hasPrefix("run_") ? "terminal" : "pencil"))
        let iconView = UIImageView(image: UIImage(systemName: iconName))
        iconView.tintColor = RXNativeColor.accent
        iconView.preferredSymbolConfiguration = .init(pointSize: 12, weight: .semibold)
        iconView.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([iconView.widthAnchor.constraint(equalToConstant: 16)])

        let summary = UILabel()
        summary.text = entry.summary
        summary.font = RXNativeFont.bodyStrong
        summary.textColor = RXNativeColor.ink
        summary.numberOfLines = 0

        let time = UILabel()
        time.text = RXFormat.relative(entry.date)
        time.font = RXNativeFont.help
        time.textColor = RXNativeColor.inkSecondary
        time.setContentHuggingPriority(.required, for: .horizontal)
        time.setContentCompressionResistancePriority(.required, for: .horizontal)

        let head = UIStackView(arrangedSubviews: [iconView, summary, time])
        head.axis = .horizontal
        head.alignment = .top
        head.spacing = 8

        let meta = UILabel()
        meta.text = [entry.client, entry.device, showsHosts ? entry.hostNames.joined(separator: ", ") : nil, entry.outcome]
            .compactMap(\.self)
            .filter { !$0.isEmpty }
            .joined(separator: " · ")
        meta.font = RXNativeFont.help
        meta.textColor = entry.outcome.hasPrefix("declined") ? RXNativeColor.warning : RXNativeColor.inkSecondary
        meta.numberOfLines = 0

        let body = UIStackView(arrangedSubviews: [head, meta])
        body.axis = .vertical
        body.spacing = 5
        body.translatesAutoresizingMaskIntoConstraints = false

        let lines = entry.detail.split(separator: "\n").count
        if !entry.detail.isEmpty, !(expanded && (entry.steps?.count ?? 0) > 1) {
            if expanded || lines <= 3 {
                let tv = UITextView()
                tv.text = entry.detail
                tv.font = .monospacedSystemFont(ofSize: 11.5, weight: .regular)
                tv.textColor = RXNativeColor.ink
                tv.backgroundColor = .clear
                tv.isEditable = false
                tv.isScrollEnabled = false
                tv.textContainerInset = .zero
                tv.textContainer.lineFragmentPadding = 0
                body.addArrangedSubview(tv)
            } else {
                let more = UILabel()
                more.text = (entry.steps?.count ?? 0) > 1
                    ? String(localized: "Show \(entry.steps?.count ?? 0) steps")
                    : String(localized: "Show \(lines) lines")
                more.font = RXNativeFont.help
                more.textColor = RXNativeColor.accent
                body.addArrangedSubview(more)
            }
        }

        if expanded, let steps = entry.steps, steps.count > 1 {
            for (index, step) in steps.enumerated() {
                let stepTitle = UILabel()
                stepTitle.text = "\(index + 1). \(step.summary) · \(step.outcome)"
                stepTitle.font = RXNativeFont.help
                stepTitle.textColor = (step.outcome.hasPrefix("declined") || step.results.contains { $0.exitCode != 0 })
                    ? RXNativeColor.warning
                    : RXNativeColor.inkSecondary
                stepTitle.numberOfLines = 0
                body.addArrangedSubview(stepTitle)

                let stepDetail = UITextView()
                stepDetail.text = AgentActivity.line(step)
                stepDetail.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
                stepDetail.textColor = RXNativeColor.ink
                stepDetail.backgroundColor = .clear
                stepDetail.isEditable = false
                stepDetail.isScrollEnabled = false
                stepDetail.textContainerInset = .zero
                stepDetail.textContainer.lineFragmentPadding = 0
                body.addArrangedSubview(stepDetail)
            }
        } else if expanded {
            for result in entry.results {
                let exitText = result.exitCode.map { String(localized: "exit \($0)") } ?? String(localized: "no exit code")
                let resultTitle = UILabel()
                resultTitle.text = "\(result.host) · \(exitText)"
                resultTitle.font = RXNativeFont.help
                resultTitle.textColor = result.exitCode == 0 ? RXNativeColor.inkSecondary : RXNativeColor.danger
                resultTitle.numberOfLines = 0
                body.addArrangedSubview(resultTitle)

                if !result.tail.isEmpty {
                    let tail = UITextView()
                    tail.text = result.tail.split(separator: "\n").suffix(6).joined(separator: "\n")
                    tail.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
                    tail.textColor = RXNativeColor.inkSecondary
                    tail.backgroundColor = .clear
                    tail.isEditable = false
                    tail.isScrollEnabled = false
                    tail.textContainerInset = .zero
                    tail.textContainer.lineFragmentPadding = 0
                    body.addArrangedSubview(tail)
                }
            }
        }

        cell.contentView.addSubview(body)
        NSLayoutConstraint.activate([
            body.topAnchor.constraint(equalTo: cell.contentView.topAnchor, constant: 12),
            body.bottomAnchor.constraint(equalTo: cell.contentView.bottomAnchor, constant: -12),
            body.leadingAnchor.constraint(equalTo: cell.contentView.leadingAnchor, constant: 16),
            body.trailingAnchor.constraint(equalTo: cell.contentView.trailingAnchor, constant: -16),
        ])
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        guard indexPath.section == 1 else { return }
        let entry = shown[indexPath.row]
        if expandedIDs.contains(entry.id) {
            expandedIDs.remove(entry.id)
        } else {
            expandedIDs.insert(entry.id)
        }
        tableView.reloadRows(at: [indexPath], with: .automatic)
    }
}

// MARK: - Appearance & Haptics Preferences

enum AppearancePreference: String, CaseIterable {
    case system
    case light
    case dark

    static let key = "sb.moe.tamio.appearance"

    var style: UIUserInterfaceStyle {
        switch self {
        case .system: .unspecified
        case .light: .light
        case .dark: .dark
        }
    }

    @MainActor
    func apply() {
        for scene in UIApplication.shared.connectedScenes {
            for window in (scene as? UIWindowScene)?.windows ?? [] {
                window.overrideUserInterfaceStyle = style
            }
        }
    }

    @MainActor
    static func applyStored() {
        let raw = UserDefaults.standard.string(forKey: key) ?? AppearancePreference.system.rawValue
        (AppearancePreference(rawValue: raw) ?? .system).apply()
    }
}

enum HapticsIntensity: String, CaseIterable, Identifiable {
    case light
    case medium
    case heavy

    var id: String { rawValue }

    var localizedTitle: LocalizedStringKey {
        switch self {
        case .light: "Soft"
        case .medium: "Medium"
        case .heavy: "Heavy"
        }
    }

    var displayString: String {
        switch self {
        case .light: String(localized: "Soft")
        case .medium: String(localized: "Medium")
        case .heavy: String(localized: "Heavy")
        }
    }

    var feedbackStyle: UIImpactFeedbackGenerator.FeedbackStyle {
        switch self {
        case .light: .light
        case .medium: .medium
        case .heavy: .heavy
        }
    }

    var intensityValue: CGFloat {
        switch self {
        case .light: 0.55
        case .medium: 0.80
        case .heavy: 1.0
        }
    }
}

enum HapticsPreference {
    static let enabledKey = "sb.moe.tamio.haptics.enabled"
    static let intensityKey = "sb.moe.tamio.haptics.intensity"

    static var isEnabled: Bool {
        if let stored = UserDefaults.standard.object(forKey: enabledKey) as? Bool {
            return stored
        }
        return true
    }

    static var intensity: HapticsIntensity {
        let raw = UserDefaults.standard.string(forKey: intensityKey) ?? HapticsIntensity.medium.rawValue
        return HapticsIntensity(rawValue: raw) ?? .medium
    }

    @MainActor
    static func impact() {
        guard isEnabled else { return }
        preview(intensity)
    }

    @MainActor
    static func preview(_ level: HapticsIntensity) {
        let generator = UIImpactFeedbackGenerator(style: level.feedbackStyle)
        generator.prepare()
        generator.impactOccurred(intensity: level.intensityValue)
    }

    @MainActor private static var revealEngine: CHHapticEngine?
    @MainActor private static var revealFallbackTask: Task<Void, Never>?
    @MainActor private static var flightPlayer: CHHapticPatternPlayer?
    @MainActor private static var flightFallbackTask: Task<Void, Never>?

    @MainActor
    private static func preparedHapticEngine() throws -> CHHapticEngine? {
        if revealEngine == nil {
            let engine = try CHHapticEngine()
            engine.isAutoShutdownEnabled = true
            engine.resetHandler = {
                Task { @MainActor in
                    revealEngine = nil
                    flightPlayer = nil
                }
            }
            revealEngine = engine
        }
        guard let engine = revealEngine else { return nil }
        try engine.start()
        return engine
    }

    /// Plays a smooth, rhythmic tactile sweep synchronized with the chart
    /// cards' staggered entrance and left-to-right line-draw animation (0.08s–0.78s).
    @MainActor
    static func playChartReveal() {
        guard isEnabled, !UIAccessibility.isReduceMotionEnabled else { return }
        let level = intensity
        let scale = Float(level.intensityValue)

        revealFallbackTask?.cancel()

        if CHHapticEngine.capabilitiesForHardware().supportsHaptics {
            do {
                guard let engine = try preparedHapticEngine() else { return }

                var events: [CHHapticEvent] = []
                events.append(
                    CHHapticEvent(
                        eventType: .hapticContinuous,
                        parameters: [
                            CHHapticEventParameter(parameterID: .hapticIntensity, value: 0.24 * scale),
                            CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.35),
                        ],
                        relativeTime: 0.08,
                        duration: 0.64
                    )
                )

                let steps = 8
                for i in 0 ..< steps {
                    let progress = Float(i) / Float(steps - 1)
                    let time = 0.08 + Double(progress) * 0.62
                    let tickIntensity = (0.28 + 0.34 * progress) * scale
                    let tickSharpness = 0.35 + 0.35 * progress
                    events.append(
                        CHHapticEvent(
                            eventType: .hapticTransient,
                            parameters: [
                                CHHapticEventParameter(parameterID: .hapticIntensity, value: min(1, tickIntensity)),
                                CHHapticEventParameter(parameterID: .hapticSharpness, value: min(1, tickSharpness)),
                            ],
                            relativeTime: time
                        )
                    )
                }

                events.append(
                    CHHapticEvent(
                        eventType: .hapticTransient,
                        parameters: [
                            CHHapticEventParameter(parameterID: .hapticIntensity, value: min(1, 0.72 * scale)),
                            CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.65),
                        ],
                        relativeTime: 0.76
                    )
                )

                let pattern = try CHHapticPattern(events: events, parameters: [])
                let player = try engine.makePlayer(with: pattern)
                try player.start(atTime: CHHapticTimeImmediate)
                return
            } catch {
                // Fall back to timed UIImpactFeedbackGenerator ticks below.
            }
        }

        revealFallbackTask = Task { @MainActor in
            let generator = UIImpactFeedbackGenerator(style: level.feedbackStyle)
            generator.prepare()
            try? await Task.sleep(for: .milliseconds(80))
            let pulses = 6
            for i in 0 ..< pulses {
                if Task.isCancelled { return }
                let progress = CGFloat(i) / CGFloat(pulses - 1)
                generator.impactOccurred(intensity: level.intensityValue * (0.35 + 0.55 * progress))
                try? await Task.sleep(for: .milliseconds(110))
            }
        }
    }

    @MainActor
    static func stopSSHFlight() {
        flightFallbackTask?.cancel()
        flightFallbackTask = nil
        try? flightPlayer?.stop(atTime: CHHapticTimeImmediate)
        flightPlayer = nil
    }

    @MainActor
    static func playSSHFlight(diveDuration: TimeInterval, flightDuration: TimeInterval) {
        stopSSHFlight()
        guard isEnabled, !UIAccessibility.isReduceMotionEnabled else { return }

        let level = intensity
        let scale = Float(level.intensityValue)
        let dive = max(0.0, diveDuration)
        let cruise = max(0.4, flightDuration)

        if CHHapticEngine.capabilitiesForHardware().supportsHaptics {
            do {
                guard let engine = try preparedHapticEngine() else { return }

                var events: [CHHapticEvent] = []
                if dive > 0.14 {
                    events.append(
                        CHHapticEvent(
                            eventType: .hapticContinuous,
                            parameters: [
                                CHHapticEventParameter(parameterID: .hapticIntensity, value: 0.18 * scale),
                                CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.25),
                            ],
                            relativeTime: 0.06,
                            duration: max(0.1, dive - 0.08)
                        )
                    )
                }

                events.append(
                    CHHapticEvent(
                        eventType: .hapticTransient,
                        parameters: [
                            CHHapticEventParameter(parameterID: .hapticIntensity, value: min(1, 0.48 * scale)),
                            CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.55),
                        ],
                        relativeTime: dive
                    )
                )

                events.append(
                    CHHapticEvent(
                        eventType: .hapticContinuous,
                        parameters: [
                            CHHapticEventParameter(parameterID: .hapticIntensity, value: 0.24 * scale),
                            CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.35),
                        ],
                        relativeTime: dive + 0.04,
                        duration: max(0.2, cruise - 0.08)
                    )
                )

                let steps = max(8, min(16, Int((cruise / 0.11).rounded())))
                let tickStart = dive + 0.08
                let tickSpan = max(0.16, cruise - 0.16)
                for i in 0 ..< steps {
                    let progress = Float(i) / Float(steps - 1)
                    let time = tickStart + Double(progress) * tickSpan
                    let tickIntensity = (0.26 + 0.34 * progress) * scale
                    let tickSharpness = 0.35 + 0.35 * progress
                    events.append(
                        CHHapticEvent(
                            eventType: .hapticTransient,
                            parameters: [
                                CHHapticEventParameter(parameterID: .hapticIntensity, value: min(1, tickIntensity)),
                                CHHapticEventParameter(parameterID: .hapticSharpness, value: min(1, tickSharpness)),
                            ],
                            relativeTime: time
                        )
                    )
                }

                let touchdown = dive + cruise
                events.append(
                    CHHapticEvent(
                        eventType: .hapticTransient,
                        parameters: [
                            CHHapticEventParameter(parameterID: .hapticIntensity, value: min(1, 0.78 * scale)),
                            CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.68),
                        ],
                        relativeTime: touchdown
                    )
                )
                events.append(
                    CHHapticEvent(
                        eventType: .hapticTransient,
                        parameters: [
                            CHHapticEventParameter(parameterID: .hapticIntensity, value: min(1, 0.42 * scale)),
                            CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.52),
                        ],
                        relativeTime: touchdown + 0.075
                    )
                )

                let pattern = try CHHapticPattern(events: events, parameters: [])
                let player = try engine.makePlayer(with: pattern)
                flightPlayer = player
                try player.start(atTime: CHHapticTimeImmediate)
                return
            } catch {
                // Fall back to timed UIImpactFeedbackGenerator pulses below.
            }
        }

        flightFallbackTask = Task { @MainActor in
            let generator = UIImpactFeedbackGenerator(style: level.feedbackStyle)
            generator.prepare()

            if dive > 0 {
                try? await Task.sleep(for: .seconds(dive))
            }
            if Task.isCancelled { return }
            generator.impactOccurred(intensity: level.intensityValue * 0.55)

            let pulses = max(6, min(12, Int((cruise / 0.16).rounded())))
            let interval = cruise / Double(pulses)
            for i in 0 ..< pulses {
                try? await Task.sleep(for: .seconds(interval))
                if Task.isCancelled { return }
                let progress = CGFloat(i) / CGFloat(max(1, pulses - 1))
                generator.impactOccurred(intensity: level.intensityValue * (0.32 + 0.48 * progress))
            }

            if Task.isCancelled { return }
            generator.impactOccurred(intensity: level.intensityValue * 0.92)
        }
    }
}
