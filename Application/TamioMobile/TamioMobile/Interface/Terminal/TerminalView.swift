//
//  TerminalView.swift
//  TamioMobile
//
//  Non-jailbreak iGhostVT-architecture Ghostty terminal over SSH:
//  - Persistent ZStack mounting all open terminal surfaces simultaneously
//    (hidden tabs pause rendering via `setActive(false)` without teardown,
//    eliminating flicker and grid renegotiation on tab switch)
//  - Regular-width Top Tab Strip (iPad / landscape) & compact Safari-style
//    floating bottom bar that auto-hides while the software keyboard is visible
//  - Liquid Glass SessionStatusOverlay ("Connecting…", "Starting shell…",
//    and centered Reconnect card when disconnected)
//  - Find bar (⌘F / ⌘G / ⇧⌘G), Interaction & Software Keyboard Lock,
//    Snippets drawer (⌥⌘S), Ghostty Theme/Engine picker, Copy Text / Image /
//    Export Transcript, Live Monitor metrics strip, and iPad Multi-Window
//

import Combine
import MachineStatusView
import SwiftUI
import TamioAssistant
import TamioAssistantUI
import TamioDesign
import TamioModule
import TamioTerminal
import UIKit

struct TerminalView: View {
    @ObservedObject private var manager = TerminalManager.shared
    @ObservedObject private var store = TamioStore.shared

    @State private var currentContext: TerminalContext
    @State private var findStates: [UUID: TerminalFindState] = [:]
    @State private var showsSnippets = false
    @State private var showsTabSwitcher = false
    @State private var showsKeyboardEditor = false
    @State private var showsThemeSettings = false
    @State private var showsAICopilot = false
    @State private var keyboardVisible = false

    @Environment(\.dismiss) private var dismiss
    @Environment(\.horizontalSizeClass) private var sizeClass

    init(context: TerminalContext) {
        _currentContext = State(initialValue: context)
        _findStates = State(initialValue: [context.id: TerminalFindState()])
    }

    private var activeContext: TerminalContext {
        if let existing = manager.terminals.first(where: { $0.id == currentContext.id }) {
            return existing
        }
        return currentContext
    }

    private var mountedTerminals: [TerminalContext] {
        if manager.terminals.contains(where: { $0.id == activeContext.id }) {
            return manager.terminals
        }
        return [activeContext] + manager.terminals
    }

    private var activeFindState: TerminalFindState {
        if let existing = findStates[activeContext.id] { return existing }
        return TerminalFindState()
    }

    var body: some View {
        TerminalSessionHost(
            activeContext: activeContext,
            mountedTerminals: mountedTerminals,
            findState: activeFindState,
            sizeClass: sizeClass,
            keyboardVisible: keyboardVisible,
            showsSnippets: $showsSnippets,
            showsTabSwitcher: $showsTabSwitcher,
            showsKeyboardEditor: $showsKeyboardEditor,
            showsThemeSettings: $showsThemeSettings,
            showsAICopilot: $showsAICopilot,
            onSwitchTab: switchTo(_:),
            onSwipePrevious: {
                if let prev = manager.neighbor(of: activeContext.id, delta: -1) { switchTo(prev) }
            },
            onSwipeNext: {
                if let next = manager.neighbor(of: activeContext.id, delta: 1) { switchTo(next) }
            },
            onNewSession: {
                if activeContext.remoteType == .machine, activeContext.machine.isNotPlaceholder() {
                    TerminalManager.shared.begin(for: activeContext.machine.id, force: true)
                }
            },
            onCloseTab: closeSession(_:),
            onCloseAllTabs: closeAllSessions,
            onDismissPage: { dismiss() }
        )
        .sheet(isPresented: $showsSnippets) {
            TerminalSnippetSheet { payload in
                activeContext.termInterface.sendInputText(payload)
            }
        }
        .sheet(isPresented: $showsTabSwitcher) {
            TerminalTabSwitcherSheet(
                activeID: activeContext.id,
                onSelect: { switchTo($0) },
                onNewSession: {
                    if activeContext.remoteType == .machine, activeContext.machine.isNotPlaceholder() {
                        TerminalManager.shared.begin(for: activeContext.machine.id, force: true)
                    }
                },
                onCloseAll: {
                    findStates.removeAll()
                    dismiss()
                }
            )
        }
        .sheet(isPresented: $showsKeyboardEditor) {
            NavigationStack {
                KeyboardBarEditorSheet()
            }
        }
        .sheet(isPresented: $showsThemeSettings) {
            NavigationStack {
                GhosttyConfigurationView(
                    hostSections: [],
                    onApplied: { size in
                        if let size {
                            let rounded = Int(size.rounded())
                            if store.terminalFontSize != rounded { store.terminalFontSize = rounded }
                        }
                    }
                )
                .navigationTitle("Themes & Engine")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { showsThemeSettings = false }
                    }
                }
            }
        }
        .sheet(isPresented: $showsAICopilot) {
            let targetContext = activeContext
            TerminalAICopilotSheet(
                terminalID: targetContext.id,
                existingConversationID: targetContext.copilotConversationID,
                machine: targetContext.remoteType == .machine && targetContext.machine.isNotPlaceholder() ? targetContext.machine : nil,
                terminalTitle: targetContext.remoteType == .machine ? targetContext.machine.name : targetContext.navigationTitle,
                terminal: targetContext.termInterface,
                onConversationChanged: { [weak targetContext] id in
                    targetContext?.copilotConversationID = id
                }
            ) { command, run in
                targetContext.termInterface.sendInputText(run ? command + "\n" : command)
            }
        }
        .onAppear {
            ensureFindState(for: activeContext.id)
            manager.activeTerminalID = activeContext.id
            KeepAwakeController.setTerminalVisible(true)
            syncSurfaceActivation(activeID: activeContext.id)
        }
        .onDisappear {
            TerminalFontPreference.flushPendingSave()
            KeepAwakeController.setTerminalVisible(false)
            for term in mountedTerminals {
                term.termInterface.setActive(false)
            }
        }
        .onChange(of: manager.activeTerminalID) { _, nextID in
            guard let nextID, nextID != activeContext.id,
                  let target = manager.terminals.first(where: { $0.id == nextID })
            else { return }
            switchTo(target)
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in
            withAnimation(.easeOut(duration: 0.2)) { keyboardVisible = true }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
            withAnimation(.easeOut(duration: 0.2)) { keyboardVisible = false }
        }
    }

    private func ensureFindState(for id: UUID) {
        if findStates[id] == nil {
            findStates[id] = TerminalFindState()
        }
    }

    private func syncSurfaceActivation(activeID: UUID) {
        for term in mountedTerminals {
            term.termInterface.setActive(term.id == activeID)
        }
    }

    private func switchTo(_ next: TerminalContext) {
        guard next.id != activeContext.id else { return }
        if let currentFind = findStates[activeContext.id], currentFind.isPresented {
            currentFind.dismiss(on: activeContext.termInterface)
        }
        ensureFindState(for: next.id)
        currentContext = next
        manager.activeTerminalID = next.id
        syncSurfaceActivation(activeID: next.id)
    }

    private func closeSession(_ target: TerminalContext) {
        let performClose = {
            findStates[target.id] = nil
            target.processShutdown()
            TerminalManager.shared.end(for: target.id)
            if target.id == activeContext.id {
                if let fallback = manager.terminals.first(where: { $0.id != target.id }) {
                    switchTo(fallback)
                } else {
                    dismiss()
                }
            }
        }

        if target.closed {
            performClose()
        } else {
            UIBridge.requiresConfirmation(
                message: String(localized: "Close this session?"),
                informative: String(localized: "Anything running in it is stopped."),
                confirmTitle: String(localized: "Close Session"),
                destructive: true
            ) { yes in
                guard yes else { return }
                performClose()
            }
        }
    }

    private func closeAllSessions() {
        let performCloseAll = {
            let all = manager.terminals
            findStates.removeAll()
            for term in all {
                term.processShutdown()
                TerminalManager.shared.end(for: term.id)
            }
            dismiss()
        }
        if manager.terminals.allSatisfy(\.closed) {
            performCloseAll()
        } else {
            UIBridge.requiresConfirmation(
                message: String(localized: "Close all open sessions?"),
                informative: String(localized: "Anything running in them is stopped."),
                confirmTitle: String(localized: "Close All"),
                destructive: true
            ) { yes in
                guard yes else { return }
                performCloseAll()
            }
        }
    }
}

// MARK: - Main Session Host

private struct TerminalSessionHost: View {
    @ObservedObject var activeContext: TerminalContext
    let mountedTerminals: [TerminalContext]
    @ObservedObject var findState: TerminalFindState
    let sizeClass: UserInterfaceSizeClass?
    let keyboardVisible: Bool
    @Binding var showsSnippets: Bool
    @Binding var showsTabSwitcher: Bool
    @Binding var showsKeyboardEditor: Bool
    @Binding var showsThemeSettings: Bool
    @Binding var showsAICopilot: Bool
    let onSwitchTab: (TerminalContext) -> Void
    let onSwipePrevious: () -> Void
    let onSwipeNext: () -> Void
    let onNewSession: () -> Void
    let onCloseTab: (TerminalContext) -> Void
    let onCloseAllTabs: () -> Void
    let onDismissPage: () -> Void

    @ObservedObject private var store = TamioStore.shared
    @ObservedObject private var monitors = MonitorCenter.shared
    @ObservedObject private var flightCoordinator = SSHFlightCoordinator.shared
    @Environment(\.colorScheme) private var colorScheme
    @State private var themeRevision = 0
    @State private var isPushedInStack = false

    private var isCompact: Bool {
        sizeClass != .regular
    }

    private var showsTopTabStrip: Bool {
        sizeClass == .regular && mountedTerminals.count > 1
    }

    private var showsFloatingBottomBar: Bool {
        !findState.isPresented && !keyboardVisible && isCompact
    }

    private var terminalBackdrop: Color {
        _ = themeRevision
        return TamioTerminalAppearance.backgroundColor(dark: colorScheme == .dark)
    }

    private var isTerminalDark: Bool {
        _ = themeRevision
        return TamioTerminalAppearance.isDark(dark: colorScheme == .dark)
    }

    private var preferredChromeScheme: ColorScheme? {
        _ = themeRevision
        return TamioTerminalAppearance.hasDynamicAppearance ? nil : (isTerminalDark ? .dark : .light)
    }

    private var statusDotColor: Color {
        if activeContext.closed { return .orange }
        switch activeContext.bannerState {
        case .ready: return .green
        case .connecting, .awaitingShell: return .yellow
        case .disconnected: return .orange
        }
    }

    var body: some View {
        ZStack {
            terminalBackdrop.ignoresSafeArea()

            VStack(spacing: 0) {
                if showsTopTabStrip {
                    TerminalTopTabStrip(
                        terminals: mountedTerminals,
                        activeID: activeContext.id,
                        onSelect: onSwitchTab,
                        onClose: onCloseTab,
                        onCloseAll: onCloseAllTabs,
                        onNew: onNewSession,
                        isDarkBackground: isTerminalDark
                    )
                } else if isCompact {
                    Color.clear.frame(height: 46)
                }

                if activeContext.isInteractionLocked {
                    lockedBanner
                }

                MobileTerminalLiveAIBannerHost(
                    activeContext: activeContext,
                    showsAICopilot: showsAICopilot
                ) {
                    HapticsPreference.impact()
                    showsAICopilot = true
                }

                // Keep every open terminal surface mounted in one persistent ZStack
                // so switching tabs never tears down Ghostty Metal views or flickers.
                // Full-bleed horizontally and vertically; the backdrop fills behind
                // the floating bar and Home Indicator with zero seam.
                ZStack {
                    ForEach(mountedTerminals) { term in
                        let isActive = term.id == activeContext.id
                        TerminalPaneSurface(
                            context: term,
                            isActive: isActive,
                            fontSize: store.terminalFontSize
                        )
                        .opacity(isActive ? 1 : 0)
                        .allowsHitTesting(isActive)
                        .accessibilityHidden(!isActive)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                MobileCommandSuggestionBarHost(
                    context: activeContext,
                    isDarkBackground: isTerminalDark
                )

                if let session = monitors.session(for: activeContext.machine.id), session.status.hasData {
                    TerminalLiveMetricsStrip(session: session, isDarkBackground: isTerminalDark)
                }

                if showsFloatingBottomBar {
                    Color.clear.frame(height: 60)
                }
            }

            if activeContext.closed, flightCoordinator.activeFlights[activeContext.id] == nil {
                Color.black.opacity(0.28)
                    .ignoresSafeArea()
                    .allowsHitTesting(false)
                    .transition(.opacity)
            }

            if flightCoordinator.activeFlights[activeContext.id] == nil {
                VStack(spacing: 0) {
                    if isCompact {
                        Color.clear.frame(height: 46)
                    } else if showsTopTabStrip {
                        Color.clear.frame(height: 38)
                    }
                    SessionStatusOverlay(
                        context: activeContext,
                        isDarkBackground: isTerminalDark,
                        onClose: { onCloseTab(activeContext) }
                    )
                    if showsFloatingBottomBar {
                        Color.clear.frame(height: 60)
                    }
                }
                .allowsHitTesting(activeContext.closed)
            }

            // Floating theme-matched chrome sits above the full-screen dim (matching iGhostVT).
            VStack(spacing: 0) {
                if isCompact {
                    // Minimal transparent corner controls over the seamless terminal backdrop
                    // (no opaque header or duplicate title, following iGhostVT).
                    TerminalCompactTopBar(
                        isPushed: isPushedInStack,
                        isClosed: activeContext.closed,
                        isLogging: activeContext.isLoggingSession,
                        logFilename: activeContext.currentLogURL?.lastPathComponent,
                        showFiles: !activeContext.closed && activeContext.remoteType == .machine && activeContext.machine.isNotPlaceholder(),
                        isDarkBackground: isTerminalDark,
                        onDismiss: onDismissPage,
                        onOpenCopilot: {
                            HapticsPreference.impact()
                            showsAICopilot = true
                        },
                        onOpenFiles: {
                            HapticsPreference.impact()
                            FileTransferManager.shared.begin(for: activeContext.machine.id)
                        },
                        onReconnect: {
                            HapticsPreference.impact()
                            activeContext.reconnect()
                        },
                        onToggleLog: {
                            SessionLogUIHelper.toggleLogging(for: activeContext)
                        },
                        onShareLog: {
                            if let url = activeContext.currentLogURL ?? activeContext.lastSessionLogURL {
                                SessionLogUIHelper.shareLogFile(at: url)
                            }
                        },
                        onBrowseLogs: {
                            SessionLogUIHelper.presentLogsBrowser()
                        }
                    )
                    .frame(height: 46)
                }

                Spacer(minLength: 0)

                if findState.isPresented {
                    TerminalFindBar(
                        state: findState,
                        terminal: activeContext.termInterface,
                        isDarkBackground: isTerminalDark
                    )
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                } else if showsFloatingBottomBar {
                    TerminalFloatingBar(
                        title: title,
                        subtitle: subtitle,
                        statusDotColor: uiStatusDotColor,
                        tabCount: mountedTerminals.count,
                        isLocked: activeContext.isInteractionLocked,
                        isKeyboardLocked: activeContext.isSoftwareKeyboardLocked,
                        isDarkBackground: isTerminalDark,
                        onSwipePrevious: onSwipePrevious,
                        onSwipeNext: onSwipeNext,
                        onBuildMenu: {
                            TerminalMenuBuilder.build(
                                context: activeContext,
                                mountedCount: mountedTerminals.count,
                                findState: findState,
                                isRegularWidth: false,
                                store: store,
                                onOpenSwitcher: { showsTabSwitcher = true },
                                onOpenCopilot: { showsAICopilot = true },
                                onOpenSnippets: { showsSnippets = true },
                                onOpenThemes: { showsThemeSettings = true },
                                onOpenKeyboardEditor: { showsKeyboardEditor = true },
                                onNewSession: onNewSession,
                                onCloseTab: onCloseTab
                            )
                        },
                        onOpenSwitcher: { showsTabSwitcher = true },
                        onOpenThemes: { showsThemeSettings = true },
                        onToggleLock: { activeContext.isInteractionLocked.toggle() },
                        onOpenKeyboardEditor: { showsKeyboardEditor = true }
                    )
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .animation(.snappy(duration: 0.2), value: findState.isPresented)
            .animation(.snappy(duration: 0.2), value: showsFloatingBottomBar)

            if let flight = flightCoordinator.activeFlights[activeContext.id] {
                MobileSSHFlightOverlayView(flight: flight) {
                    withAnimation(.easeOut(duration: 0.28)) {
                        flightCoordinator.dismiss(contextID: activeContext.id)
                    }
                }
                .id(flight.id)
                .ignoresSafeArea(edges: isCompact ? .all : [.horizontal, .bottom])
                .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.28), value: flightCoordinator.activeFlights[activeContext.id]?.id)
        .animation(.easeOut(duration: 0.2), value: activeContext.closed)
        .background(
            TerminalNavToolbarHost(
                activeContext: activeContext,
                mountedTerminals: mountedTerminals,
                findState: findState,
                isRegularWidth: sizeClass == .regular,
                store: store,
                title: title,
                statusDotColor: uiStatusDotColor,
                onPushedChanged: { pushed in
                    if isPushedInStack != pushed { isPushedInStack = pushed }
                },
                onOpenSwitcher: {
                    HapticsPreference.impact()
                    showsTabSwitcher = true
                },
                onOpenCopilot: {
                    HapticsPreference.impact()
                    showsAICopilot = true
                },
                onOpenSnippets: { showsSnippets = true },
                onOpenThemes: { showsThemeSettings = true },
                onOpenKeyboardEditor: { showsKeyboardEditor = true },
                onNewSession: onNewSession,
                onCloseTab: onCloseTab
            )
            .frame(width: 0, height: 0)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        )
        .onReceive(NotificationCenter.default.publisher(for: TamioTerminalAppearance.didChangeNotification)) { _ in
            themeRevision &+= 1
        }
        .onChange(of: activeContext.closed) { _, _ in
            activeContext.syncBannerState()
            SessionActivityController.shared.sync()
        }
        .toolbar(isCompact ? .hidden : .visible, for: .navigationBar)
        .toolbarColorScheme(isTerminalDark ? .dark : .light, for: .navigationBar)
        .preferredColorScheme(preferredChromeScheme)
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
    }

    private var uiStatusDotColor: UIColor {
        if activeContext.closed { return .systemOrange }
        switch activeContext.bannerState {
        case .ready: return .systemGreen
        case .connecting, .awaitingShell: return .systemYellow
        case .disconnected: return .systemOrange
        }
    }

    private var lockedBanner: some View {
        TerminalLockedBannerBridge(isDarkBackground: isTerminalDark) {
            activeContext.isInteractionLocked = false
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private var title: String {
        switch activeContext.remoteType {
        case .machine: activeContext.machine.name
        default: activeContext.navigationTitle
        }
    }

    private var subtitle: String {
        guard activeContext.remoteType == .machine else { return "" }
        let machine = activeContext.machine
        let identity = machine.associatedIdentity.flatMap(UUID.init(uuidString:)).map { TamioStore.shared.identityGroup[$0] }
        let user = machine.loginUsername(with: identity)
        var text = user.isEmpty ? machine.remoteAddress : "\(user)@\(machine.remoteAddress)"
        if machine.remotePort != "22" { text += ":\(machine.remotePort)" }
        return text
    }
}

// MARK: - Pure UIKit Terminal Navigation Toolbar & Locked Banner

private struct TerminalCompactTopBar: UIViewRepresentable {
    let isPushed: Bool
    let isClosed: Bool
    let isLogging: Bool
    let logFilename: String?
    let showFiles: Bool
    let isDarkBackground: Bool
    let onDismiss: () -> Void
    let onOpenCopilot: () -> Void
    let onOpenFiles: () -> Void
    let onReconnect: () -> Void
    let onToggleLog: () -> Void
    let onShareLog: () -> Void
    let onBrowseLogs: () -> Void

    func makeUIView(context _: Context) -> TerminalCompactTopBarUIView {
        TerminalCompactTopBarUIView()
    }

    func updateUIView(_ uiView: TerminalCompactTopBarUIView, context _: Context) {
        uiView.configure(
            isPushed: isPushed,
            isClosed: isClosed,
            isLogging: isLogging,
            logFilename: logFilename,
            showFiles: showFiles,
            isDarkBackground: isDarkBackground,
            onDismiss: onDismiss,
            onOpenCopilot: onOpenCopilot,
            onOpenFiles: onOpenFiles,
            onReconnect: onReconnect,
            onToggleLog: onToggleLog,
            onShareLog: onShareLog,
            onBrowseLogs: onBrowseLogs
        )
    }
}

@MainActor
private final class TerminalCompactTopBarUIView: UIView {
    private let glassGroup = RXGlassContainerView(spacing: 8)
    private let dismissBtn = UIButton(type: .system)
    private let recPill = UIButton(type: .system)
    private let actionPill = RXGlassSurfaceView(style: .regular, cornerRadius: 19, interactive: true)
    private let reconnectBtn = UIButton(type: .system)
    private let copilotBtn = UIButton(type: .system)
    private let filesBtn = UIButton(type: .system)
    private let pillDivider = UIView()
    private var lastIsPushed: Bool?
    private var isLogging = false
    private var logFilename: String?

    private var onDismiss: (() -> Void)?
    private var onOpenCopilot: (() -> Void)?
    private var onOpenFiles: (() -> Void)?
    private var onReconnect: (() -> Void)?
    private var onToggleLog: (() -> Void)?
    private var onShareLog: (() -> Void)?
    private var onBrowseLogs: (() -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear

        var backCfg: UIButton.Configuration = {
            if #available(iOS 26.0, *) { return .glass() }
            return .tinted()
        }()
        backCfg.cornerStyle = .capsule
        backCfg.baseForegroundColor = .label
        dismissBtn.configuration = backCfg
        dismissBtn.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            dismissBtn.widthAnchor.constraint(equalToConstant: 38),
            dismissBtn.heightAnchor.constraint(equalToConstant: 38),
        ])
        dismissBtn.addAction(UIAction { [weak self] _ in
            HapticsPreference.impact()
            self?.onDismiss?()
        }, for: .touchUpInside)

        var recCfg: UIButton.Configuration = {
            if #available(iOS 26.0, *) { return .glass() }
            return .tinted()
        }()
        recCfg.cornerStyle = .capsule
        recCfg.title = "REC"
        recCfg.image = UIImage(systemName: "record.circle.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 11, weight: .bold))
        recCfg.imagePadding = 4
        recCfg.baseForegroundColor = .systemRed
        recCfg.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 10, bottom: 6, trailing: 10)
        recCfg.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var out = incoming
            out.font = .monospacedSystemFont(ofSize: 11, weight: .bold)
            return out
        }
        recPill.configuration = recCfg
        recPill.isHidden = true
        recPill.showsMenuAsPrimaryAction = true
        recPill.menu = UIMenu(children: [
            UIDeferredMenuElement.uncached { [weak self] completion in
                guard let self else { completion([]); return }
                var actions: [UIMenuElement] = [
                    UIAction(title: String(localized: "Share Current Log…"), image: UIImage(systemName: "square.and.arrow.up")) { _ in
                        self.onShareLog?()
                    },
                    UIAction(title: String(localized: "Browse Saved Logs…"), image: UIImage(systemName: "folder")) { _ in
                        self.onBrowseLogs?()
                    },
                    UIAction(title: String(localized: "Stop Logging"), image: UIImage(systemName: "stop.circle.fill"), attributes: .destructive) { _ in
                        self.onToggleLog?()
                    },
                ]
                if let name = self.logFilename, !name.isEmpty {
                    completion([UIMenu(title: name, options: .displayInline, children: actions)])
                } else {
                    completion(actions)
                }
            },
        ])
        recPill.translatesAutoresizingMaskIntoConstraints = false
        recPill.heightAnchor.constraint(equalToConstant: 32).isActive = true

        actionPill.isCapsule = true
        actionPill.translatesAutoresizingMaskIntoConstraints = false
        actionPill.heightAnchor.constraint(equalToConstant: 38).isActive = true

        configurePillIcon(reconnectBtn, symbol: "arrow.clockwise", color: .systemOrange, label: String(localized: "Reconnect")) { [weak self] in
            self?.onReconnect?()
        }
        configurePillIcon(copilotBtn, symbol: "sparkles", color: .tintColor, label: String(localized: "SSH AI Copilot")) { [weak self] in
            self?.onOpenCopilot?()
        }
        configurePillIcon(filesBtn, symbol: "folder", color: .label, label: String(localized: "Files")) { [weak self] in
            self?.onOpenFiles?()
        }

        pillDivider.backgroundColor = UIColor.separator.withAlphaComponent(0.35)
        pillDivider.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            pillDivider.widthAnchor.constraint(equalToConstant: 0.5),
            pillDivider.heightAnchor.constraint(equalToConstant: 16),
        ])

        let pillStack = UIStackView(arrangedSubviews: [reconnectBtn, copilotBtn, pillDivider, filesBtn])
        pillStack.axis = .horizontal
        pillStack.alignment = .center
        pillStack.spacing = 2
        pillStack.translatesAutoresizingMaskIntoConstraints = false
        actionPill.contentView.addSubview(pillStack)
        NSLayoutConstraint.activate([
            pillStack.leadingAnchor.constraint(equalTo: actionPill.contentView.leadingAnchor, constant: 6),
            pillStack.trailingAnchor.constraint(equalTo: actionPill.contentView.trailingAnchor, constant: -6),
            pillStack.topAnchor.constraint(equalTo: actionPill.contentView.topAnchor),
            pillStack.bottomAnchor.constraint(equalTo: actionPill.contentView.bottomAnchor),
        ])

        glassGroup.translatesAutoresizingMaskIntoConstraints = false
        glassGroup.contentView.addSubview(dismissBtn)
        glassGroup.contentView.addSubview(recPill)
        glassGroup.contentView.addSubview(actionPill)
        addSubview(glassGroup)

        NSLayoutConstraint.activate([
            glassGroup.leadingAnchor.constraint(equalTo: leadingAnchor, constant: RX.Space.s4),
            glassGroup.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -RX.Space.s4),
            glassGroup.topAnchor.constraint(equalTo: topAnchor),
            glassGroup.bottomAnchor.constraint(equalTo: bottomAnchor),

            dismissBtn.leadingAnchor.constraint(equalTo: glassGroup.contentView.leadingAnchor),
            dismissBtn.centerYAnchor.constraint(equalTo: glassGroup.contentView.centerYAnchor),

            recPill.leadingAnchor.constraint(equalTo: dismissBtn.trailingAnchor, constant: 8),
            recPill.centerYAnchor.constraint(equalTo: glassGroup.contentView.centerYAnchor),

            actionPill.trailingAnchor.constraint(equalTo: glassGroup.contentView.trailingAnchor),
            actionPill.centerYAnchor.constraint(equalTo: glassGroup.contentView.centerYAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        updateRecPulse()
    }

    private func updateRecPulse() {
        recPill.imageView?.layer.removeAnimation(forKey: "recPulse")
        guard isLogging, window != nil, !UIAccessibility.isReduceMotionEnabled else {
            recPill.imageView?.layer.opacity = 1
            return
        }
        let anim = CABasicAnimation(keyPath: "opacity")
        anim.fromValue = 1.0
        anim.toValue = 0.28
        anim.duration = 0.85
        anim.autoreverses = true
        anim.repeatCount = .infinity
        recPill.imageView?.layer.add(anim, forKey: "recPulse")
    }

    private func configurePillIcon(_ btn: UIButton, symbol: String, color: UIColor, label: String, action: @escaping () -> Void) {
        var cfg = UIButton.Configuration.plain()
        cfg.image = UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 14, weight: .semibold))
        cfg.baseForegroundColor = color
        cfg.contentInsets = .zero
        btn.configuration = cfg
        btn.accessibilityLabel = label
        btn.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            btn.widthAnchor.constraint(equalToConstant: 36),
            btn.heightAnchor.constraint(equalToConstant: 34),
        ])
        btn.addAction(UIAction { _ in action() }, for: .touchUpInside)
    }

    func configure(
        isPushed: Bool,
        isClosed: Bool,
        isLogging: Bool,
        logFilename: String?,
        showFiles: Bool,
        isDarkBackground: Bool,
        onDismiss: @escaping () -> Void,
        onOpenCopilot: @escaping () -> Void,
        onOpenFiles: @escaping () -> Void,
        onReconnect: @escaping () -> Void,
        onToggleLog: @escaping () -> Void,
        onShareLog: @escaping () -> Void,
        onBrowseLogs: @escaping () -> Void
    ) {
        self.onDismiss = onDismiss
        self.onOpenCopilot = onOpenCopilot
        self.onOpenFiles = onOpenFiles
        self.onReconnect = onReconnect
        self.onToggleLog = onToggleLog
        self.onShareLog = onShareLog
        self.onBrowseLogs = onBrowseLogs
        self.logFilename = logFilename
        let loggingChanged = self.isLogging != isLogging
        self.isLogging = isLogging
        overrideUserInterfaceStyle = isDarkBackground ? .dark : .light

        if lastIsPushed != isPushed {
            lastIsPushed = isPushed
            let symbol = isPushed ? "chevron.backward" : "chevron.down"
            var cfg = dismissBtn.configuration
            cfg?.image = UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 14, weight: .semibold))
            dismissBtn.configuration = cfg
            dismissBtn.accessibilityLabel = isPushed ? String(localized: "Back") : String(localized: "Done")
        }

        recPill.isHidden = !isLogging
        if loggingChanged { updateRecPulse() }
        reconnectBtn.isHidden = !isClosed
        filesBtn.isHidden = !showFiles
        pillDivider.isHidden = !showFiles
    }
}

private struct TerminalLockedBannerBridge: UIViewRepresentable {
    let isDarkBackground: Bool
    let onUnlock: () -> Void

    func makeUIView(context _: Context) -> TerminalLockedBannerUIView {
        TerminalLockedBannerUIView()
    }

    func updateUIView(_ uiView: TerminalLockedBannerUIView, context _: Context) {
        uiView.overrideUserInterfaceStyle = isDarkBackground ? .dark : .light
        uiView.onUnlock = onUnlock
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: TerminalLockedBannerUIView, context _: Context) -> CGSize? {
        let fallbackWidth = uiView.window?.bounds.width ?? 390
        let proposed = proposal.width ?? fallbackWidth
        let width = proposed.isFinite && proposed > 0 ? proposed : fallbackWidth
        let size = uiView.systemLayoutSizeFitting(
            CGSize(width: width, height: UIView.layoutFittingCompressedSize.height),
            withHorizontalFittingPriority: .required,
            verticalFittingPriority: .fittingSizeLevel
        )
        return CGSize(width: width, height: ceil(size.height))
    }
}

@MainActor
private final class TerminalLockedBannerUIView: UIView {
    var onUnlock: (() -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = RXNativeColor.surfaceSunken

        let icon = UIImageView(image: UIImage(systemName: "lock.fill"))
        icon.tintColor = RXNativeColor.warning
        icon.preferredSymbolConfiguration = .init(pointSize: 12, weight: .semibold)
        icon.setContentHuggingPriority(.required, for: .horizontal)

        let label = UILabel()
        label.text = String(localized: "Tab locked against accidental input")
        label.font = .preferredFont(forTextStyle: .caption1)
        label.textColor = RXNativeColor.inkSecondary
        label.numberOfLines = 0

        var cfg = UIButton.Configuration.rxGlass()
        cfg.title = String(localized: "Unlock")
        cfg.buttonSize = .small
        cfg.cornerStyle = .capsule
        let unlock = UIButton(configuration: cfg)
        unlock.setContentHuggingPriority(.required, for: .horizontal)
        unlock.setContentCompressionResistancePriority(.required, for: .horizontal)
        unlock.addAction(UIAction { [weak self] _ in self?.onUnlock?() }, for: .touchUpInside)

        let row = UIStackView(arrangedSubviews: [icon, label, UIView(), unlock])
        row.axis = .horizontal
        row.alignment = .center
        row.spacing = RX.Space.s2
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)

        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: RX.Space.s4),
            row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -RX.Space.s4),
            row.topAnchor.constraint(equalTo: topAnchor, constant: 6),
            row.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -6),
        ])
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }
}

private struct TerminalNavToolbarHost: UIViewControllerRepresentable {
    let activeContext: TerminalContext
    let mountedTerminals: [TerminalContext]
    let findState: TerminalFindState
    let isRegularWidth: Bool
    let store: TamioStore
    let title: String
    let statusDotColor: UIColor
    let onPushedChanged: (Bool) -> Void
    let onOpenSwitcher: () -> Void
    let onOpenCopilot: () -> Void
    let onOpenSnippets: () -> Void
    let onOpenThemes: () -> Void
    let onOpenKeyboardEditor: () -> Void
    let onNewSession: () -> Void
    let onCloseTab: (TerminalContext) -> Void

    func makeUIViewController(context _: Context) -> TerminalNavToolbarController {
        TerminalNavToolbarController()
    }

    func updateUIViewController(_ vc: TerminalNavToolbarController, context _: Context) {
        vc.configure(
            activeContext: activeContext,
            mountedTerminals: mountedTerminals,
            findState: findState,
            isRegularWidth: isRegularWidth,
            store: store,
            title: title,
            statusDotColor: statusDotColor,
            onPushedChanged: onPushedChanged,
            onOpenSwitcher: onOpenSwitcher,
            onOpenCopilot: onOpenCopilot,
            onOpenSnippets: onOpenSnippets,
            onOpenThemes: onOpenThemes,
            onOpenKeyboardEditor: onOpenKeyboardEditor,
            onNewSession: onNewSession,
            onCloseTab: onCloseTab
        )
    }
}

@MainActor
private final class TerminalTitlePillUIView: UIControl {
    private let dot = UIView()
    private let titleLabel = UILabel()
    private let lockIcon = UIImageView(image: UIImage(systemName: "lock.fill"))
    private let countBox = UIView()
    private let countLabel = UILabel()

    override init(frame: CGRect) {
        super.init(frame: frame)
        dot.layer.cornerRadius = 3.5
        dot.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            dot.widthAnchor.constraint(equalToConstant: 7),
            dot.heightAnchor.constraint(equalToConstant: 7),
        ])

        titleLabel.font = .preferredFont(forTextStyle: .subheadline)
        if let desc = titleLabel.font.fontDescriptor.addingAttributes([.traits: [UIFontDescriptor.TraitKey.weight: UIFont.Weight.semibold]]) as UIFontDescriptor? {
            titleLabel.font = UIFont(descriptor: desc, size: titleLabel.font.pointSize)
        }
        titleLabel.textColor = .label
        titleLabel.adjustsFontSizeToFitWidth = true
        titleLabel.minimumScaleFactor = 0.85
        titleLabel.lineBreakMode = .byTruncatingTail

        lockIcon.tintColor = .systemOrange
        lockIcon.preferredSymbolConfiguration = .init(pointSize: 11, weight: .semibold)
        lockIcon.contentMode = .scaleAspectFit
        lockIcon.setContentHuggingPriority(.required, for: .horizontal)
        lockIcon.setContentCompressionResistancePriority(.required, for: .horizontal)
        lockIcon.isHidden = true

        countBox.backgroundColor = UIColor.label.withAlphaComponent(0.08)
        countBox.layer.cornerRadius = 8
        countBox.layer.cornerCurve = .continuous
        countLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .semibold)
        countLabel.textColor = .secondaryLabel
        countLabel.translatesAutoresizingMaskIntoConstraints = false
        countBox.addSubview(countLabel)
        NSLayoutConstraint.activate([
            countLabel.leadingAnchor.constraint(equalTo: countBox.leadingAnchor, constant: 5),
            countLabel.trailingAnchor.constraint(equalTo: countBox.trailingAnchor, constant: -5),
            countLabel.topAnchor.constraint(equalTo: countBox.topAnchor, constant: 1),
            countLabel.bottomAnchor.constraint(equalTo: countBox.bottomAnchor, constant: -1),
        ])

        let row = UIStackView(arrangedSubviews: [dot, titleLabel, lockIcon, countBox])
        row.axis = .horizontal
        row.alignment = .center
        row.spacing = 6
        row.isUserInteractionEnabled = false
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: leadingAnchor),
            row.trailingAnchor.constraint(equalTo: trailingAnchor),
            row.topAnchor.constraint(equalTo: topAnchor),
            row.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    func configure(title: String, dotColor: UIColor, isLocked: Bool, tabCount: Int) {
        dot.backgroundColor = dotColor
        titleLabel.text = title
        lockIcon.isHidden = !isLocked
        countBox.isHidden = tabCount <= 1
        countLabel.rxSetNumericText("\(tabCount)")
        isEnabled = tabCount > 1
        invalidateIntrinsicContentSize()
    }
}

@MainActor
private final class TerminalNavToolbarController: UIViewController {
    private let titlePill = TerminalTitlePillUIView()
    private var activeContext: TerminalContext?
    private var mountedTerminals: [TerminalContext] = []
    private var findState: TerminalFindState?
    private var isRegularWidth = false
    private var store: TamioStore?
    private var onPushedChanged: ((Bool) -> Void)?
    private var onOpenSwitcher: (() -> Void)?
    private var onOpenCopilot: (() -> Void)?
    private var onOpenSnippets: (() -> Void)?
    private var onOpenThemes: (() -> Void)?
    private var onOpenKeyboardEditor: (() -> Void)?
    private var onNewSession: (() -> Void)?
    private var onCloseTab: ((TerminalContext) -> Void)?
    private var lastBarSignature = ""

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        titlePill.addAction(UIAction { [weak self] _ in
            guard let self, self.mountedTerminals.count > 1 else { return }
            self.onOpenSwitcher?()
        }, for: .touchUpInside)
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        applyToParent(force: true)
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        applyToParent(force: true)
    }

    func configure(
        activeContext: TerminalContext,
        mountedTerminals: [TerminalContext],
        findState: TerminalFindState,
        isRegularWidth: Bool,
        store: TamioStore,
        title: String,
        statusDotColor: UIColor,
        onPushedChanged: @escaping (Bool) -> Void,
        onOpenSwitcher: @escaping () -> Void,
        onOpenCopilot: @escaping () -> Void,
        onOpenSnippets: @escaping () -> Void,
        onOpenThemes: @escaping () -> Void,
        onOpenKeyboardEditor: @escaping () -> Void,
        onNewSession: @escaping () -> Void,
        onCloseTab: @escaping (TerminalContext) -> Void
    ) {
        self.activeContext = activeContext
        self.mountedTerminals = mountedTerminals
        self.findState = findState
        self.isRegularWidth = isRegularWidth
        self.store = store
        self.onPushedChanged = onPushedChanged
        self.onOpenSwitcher = onOpenSwitcher
        self.onOpenCopilot = onOpenCopilot
        self.onOpenSnippets = onOpenSnippets
        self.onOpenThemes = onOpenThemes
        self.onOpenKeyboardEditor = onOpenKeyboardEditor
        self.onNewSession = onNewSession
        self.onCloseTab = onCloseTab

        titlePill.configure(
            title: title,
            dotColor: statusDotColor,
            isLocked: activeContext.isInteractionLocked,
            tabCount: mountedTerminals.count
        )
        applyToParent(force: false)
    }

    private func applyToParent(force: Bool) {
        guard let parent, let activeContext else { return }
        if let nav = parent.navigationController {
            let pushed = nav.viewControllers.count > 1
            DispatchQueue.main.async { [weak self] in self?.onPushedChanged?(pushed) }
            if !isRegularWidth, pushed {
                nav.interactivePopGestureRecognizer?.isEnabled = true
                nav.interactivePopGestureRecognizer?.delegate = nil
            }
        }
        guard isRegularWidth else {
            lastBarSignature = "compact"
            return
        }
        let showFiles = activeContext.remoteType == .machine
            && activeContext.machine.isNotPlaceholder()
        let sig = "\(activeContext.id)|\(activeContext.closed)|\(activeContext.isLoggingSession)|\(isRegularWidth)|\(showFiles)"
        guard force || sig != lastBarSignature else { return }
        lastBarSignature = sig

        parent.navigationItem.titleView = titlePill

        let moreName: String = if #available(iOS 26.0, *) { "ellipsis" } else { "ellipsis.circle" }
        let moreMenu = UIMenu(children: [
            UIDeferredMenuElement.uncached { [weak self] completion in
                completion(self?.buildMenuElements() ?? [])
            },
        ])
        let moreItem = UIBarButtonItem(image: UIImage(systemName: moreName), menu: moreMenu)
        moreItem.accessibilityLabel = String(localized: "More")

        var items: [UIBarButtonItem] = [moreItem]
        if showFiles {
            let filesItem = UIBarButtonItem(
                image: UIImage(systemName: "folder"),
                primaryAction: UIAction { [weak self] _ in
                    guard let ctx = self?.activeContext else { return }
                    HapticsPreference.impact()
                    FileTransferManager.shared.begin(for: ctx.machine.id)
                }
            )
            filesItem.accessibilityLabel = String(localized: "Files")
            items.append(filesItem)
        }
        if isRegularWidth {
            let snippetsItem = UIBarButtonItem(
                image: UIImage(systemName: "chevron.left.forwardslash.chevron.right"),
                primaryAction: UIAction { [weak self] _ in
                    HapticsPreference.impact()
                    self?.onOpenSnippets?()
                }
            )
            snippetsItem.accessibilityLabel = String(localized: "Snippets")
            items.append(snippetsItem)

            let findItem = UIBarButtonItem(
                image: UIImage(systemName: "magnifyingglass"),
                primaryAction: UIAction { [weak self] _ in
                    guard let self, let ctx = self.activeContext, let fs = self.findState else { return }
                    HapticsPreference.impact()
                    withAnimation(.snappy(duration: 0.2)) {
                        fs.toggle(on: ctx.termInterface)
                    }
                }
            )
            findItem.accessibilityLabel = String(localized: "Find in Terminal")
            items.append(findItem)
        }
        let copilotItem = UIBarButtonItem(
            image: UIImage(systemName: "sparkles"),
            primaryAction: UIAction { [weak self] _ in
                HapticsPreference.impact()
                self?.onOpenCopilot?()
            }
        )
        copilotItem.tintColor = .tintColor
        copilotItem.accessibilityLabel = String(localized: "SSH AI Copilot")
        items.append(copilotItem)

        if activeContext.isLoggingSession {
            let logMenu = UIMenu(children: [
                UIAction(title: String(localized: "Share Current Log…"), image: UIImage(systemName: "square.and.arrow.up")) { [weak self] _ in
                    if let url = self?.activeContext?.currentLogURL ?? self?.activeContext?.lastSessionLogURL {
                        SessionLogUIHelper.shareLogFile(at: url)
                    }
                },
                UIAction(title: String(localized: "Browse Saved Logs…"), image: UIImage(systemName: "folder")) { _ in
                    SessionLogUIHelper.presentLogsBrowser()
                },
                UIAction(title: String(localized: "Stop Logging"), image: UIImage(systemName: "stop.circle.fill"), attributes: .destructive) { [weak self] _ in
                    guard let ctx = self?.activeContext else { return }
                    SessionLogUIHelper.toggleLogging(for: ctx)
                },
            ])
            let recItem = UIBarButtonItem(image: UIImage(systemName: "record.circle.fill"), menu: logMenu)
            recItem.tintColor = .systemRed
            recItem.accessibilityLabel = String(localized: "Recording Session Log")
            items.append(recItem)
        }

        if activeContext.closed {
            let reconnectItem = UIBarButtonItem(
                image: UIImage(systemName: "arrow.clockwise"),
                primaryAction: UIAction { [weak self] _ in
                    HapticsPreference.impact()
                    self?.activeContext?.reconnect()
                }
            )
            reconnectItem.tintColor = .systemOrange
            reconnectItem.accessibilityLabel = String(localized: "Reconnect")
            items.append(reconnectItem)
        }

        parent.navigationItem.rightBarButtonItems = items
    }

    private func buildMenuElements() -> [UIMenuElement] {
        guard let ctx = activeContext, let store else { return [] }
        return TerminalMenuBuilder.build(
            context: ctx,
            mountedCount: mountedTerminals.count,
            findState: findState,
            isRegularWidth: isRegularWidth,
            store: store,
            onOpenSwitcher: { [weak self] in self?.onOpenSwitcher?() },
            onOpenCopilot: { [weak self] in self?.onOpenCopilot?() },
            onOpenSnippets: { [weak self] in self?.onOpenSnippets?() },
            onOpenThemes: { [weak self] in self?.onOpenThemes?() },
            onOpenKeyboardEditor: { [weak self] in self?.onOpenKeyboardEditor?() },
            onNewSession: { [weak self] in self?.onNewSession?() },
            onCloseTab: { [weak self] target in self?.onCloseTab?(target) }
        )
    }
}

@MainActor
private enum TerminalMenuBuilder {
    static func build(
        context ctx: TerminalContext,
        mountedCount: Int,
        findState fs: TerminalFindState?,
        isRegularWidth: Bool,
        store: TamioStore,
        onOpenSwitcher: @escaping () -> Void,
        onOpenCopilot: @escaping () -> Void,
        onOpenSnippets: @escaping () -> Void,
        onOpenThemes: @escaping () -> Void,
        onOpenKeyboardEditor: @escaping () -> Void,
        onNewSession: @escaping () -> Void,
        onCloseTab: @escaping (TerminalContext) -> Void
    ) -> [UIMenuElement] {
        var primary: [UIMenuElement] = [
            UIAction(
                title: (fs?.isPresented == true) ? String(localized: "Close Find") : String(localized: "Find in Terminal…"),
                image: UIImage(systemName: (fs?.isPresented == true) ? "xmark" : "magnifyingglass")
            ) { _ in
                guard let fs else { return }
                withAnimation(.snappy(duration: 0.2)) { fs.toggle(on: ctx.termInterface) }
            },
            UIAction(title: String(localized: "Run Snippet…"), image: UIImage(systemName: "chevron.left.forwardslash.chevron.right")) { _ in
                onOpenSnippets()
            },
            UIAction(title: String(localized: "All Terminal Tabs (\(mountedCount))"), image: UIImage(systemName: "square.on.square")) { _ in
                onOpenSwitcher()
            },
        ]
        if !isRegularWidth {
            primary.append(UIAction(title: String(localized: "SSH AI Copilot"), image: UIImage(systemName: "sparkles")) { _ in
                onOpenCopilot()
            })
        }
        if ctx.closed, !isRegularWidth, ctx.remoteType == .machine, ctx.machine.isNotPlaceholder() {
            primary.append(UIAction(title: String(localized: "Files"), image: UIImage(systemName: "folder")) { _ in
                FileTransferManager.shared.begin(for: ctx.machine.id)
            })
        }

        let applyFontSize: (Int) -> Void = { size in
            let clamped = min(64, max(4, size))
            HapticsPreference.impact()
            if store.terminalFontSize != clamped {
                store.terminalFontSize = clamped
            }
            TerminalFontPreference.saveDefault(clamped)
        }

        var fontActions: [UIMenuElement] = [
            UIAction(
                title: String(localized: "Larger Text"),
                image: UIImage(systemName: "textformat.size.larger"),
                attributes: store.terminalFontSize >= 30 ? [.disabled] : []
            ) { _ in
                applyFontSize(min(30, store.terminalFontSize + 1))
            },
            UIAction(
                title: String(localized: "Smaller Text"),
                image: UIImage(systemName: "textformat.size.smaller"),
                attributes: store.terminalFontSize <= 6 ? [.disabled] : []
            ) { _ in
                applyFontSize(max(6, store.terminalFontSize - 1))
            },
        ]
        if store.terminalFontSize != 12 {
            fontActions.append(UIAction(title: String(localized: "Reset to 12 pt"), image: UIImage(systemName: "arrow.counterclockwise")) { _ in
                applyFontSize(12)
            })
        }

        let settingsActions: [UIMenuElement] = [
            UIAction(title: String(localized: "Themes & Engine…"), image: UIImage(systemName: "paintpalette")) { _ in
                onOpenThemes()
            },
            UIAction(
                title: String(localized: "Lock Tab (Prevent Input)"),
                image: UIImage(systemName: "lock.fill"),
                state: ctx.isInteractionLocked ? .on : .off
            ) { _ in
                ctx.isInteractionLocked.toggle()
            },
            UIAction(
                title: String(localized: "Lock Software Keyboard"),
                image: UIImage(systemName: "keyboard"),
                state: ctx.isSoftwareKeyboardLocked ? .on : .off
            ) { _ in
                ctx.isSoftwareKeyboardLocked.toggle()
            },
            UIAction(title: String(localized: "Customize Keyboard Bar…"), image: UIImage(systemName: "slider.horizontal.3")) { _ in
                onOpenKeyboardEditor()
            },
        ]

        let exportActions: [UIMenuElement] = [
            UIAction(title: String(localized: "Copy Screen Text"), image: UIImage(systemName: "doc.on.clipboard")) { _ in
                TerminalExportHelper.copyText(from: ctx)
            },
            UIAction(title: String(localized: "Copy as Image"), image: UIImage(systemName: "photo")) { _ in
                TerminalExportHelper.copyImage(from: ctx)
            },
            UIAction(title: String(localized: "Export Transcript…"), image: UIImage(systemName: "arrow.up.right.square")) { _ in
                TerminalExportHelper.exportTranscript(from: ctx)
            },
        ]

        var sections: [UIMenuElement] = [
            UIMenu(options: .displayInline, children: primary),
            UIMenu(title: String(localized: "Font Size: \(store.terminalFontSize) pt"), options: .displayInline, children: fontActions),
            UIMenu(options: .displayInline, children: settingsActions),
            UIMenu(options: .displayInline, children: exportActions),
        ]

        if ctx.remoteType != .local {
            var logActions: [UIMenuElement] = [
                UIAction(
                    title: ctx.isLoggingSession ? String(localized: "Stop Logging") : String(localized: "Start Logging"),
                    image: UIImage(systemName: ctx.isLoggingSession ? "stop.circle.fill" : "record.circle"),
                    attributes: ctx.isLoggingSession ? .destructive : []
                ) { _ in
                    SessionLogUIHelper.toggleLogging(for: ctx)
                },
            ]
            if let logURL = ctx.currentLogURL ?? ctx.lastSessionLogURL {
                logActions.append(UIAction(
                    title: ctx.isLoggingSession ? String(localized: "Share Current Log…") : String(localized: "Share Last Log…"),
                    image: UIImage(systemName: "square.and.arrow.up")
                ) { _ in
                    SessionLogUIHelper.shareLogFile(at: logURL)
                })
            }
            logActions.append(UIAction(
                title: String(localized: "Browse Saved Logs…"),
                image: UIImage(systemName: "folder")
            ) { _ in
                SessionLogUIHelper.presentLogsBrowser()
            })
            sections.append(UIMenu(title: String(localized: "Session Log"), options: .displayInline, children: logActions))
        }

        if ctx.remoteType == .machine, ctx.machine.isNotPlaceholder() {
            var sessionActions: [UIMenuElement] = [
                UIAction(title: String(localized: "Open Monitor"), image: UIImage(systemName: "waveform.path.ecg")) { _ in
                    ServerActions.openMonitor(ctx.machine.id)
                },
                UIAction(title: String(localized: "New Terminal on \(ctx.machine.name)"), image: UIImage(systemName: "plus.rectangle")) { _ in
                    onNewSession()
                },
            ]
            if UIDevice.current.userInterfaceIdiom == .pad {
                sessionActions.append(UIAction(title: String(localized: "New Window"), image: UIImage(systemName: "macwindow.badge.plus")) { _ in
                    UIApplication.shared.requestSceneSessionActivation(nil, userActivity: nil, options: nil)
                })
            }
            sections.append(UIMenu(options: .displayInline, children: sessionActions))
        }

        sections.append(UIMenu(options: .displayInline, children: [
            UIAction(title: String(localized: "Close Session"), image: UIImage(systemName: "xmark.circle"), attributes: .destructive) { _ in
                onCloseTab(ctx)
            },
        ]))

        return sections
    }
}

// MARK: - Persistent Terminal Surface Pane

private struct TerminalPaneSurface: View {
    @ObservedObject var context: TerminalContext
    let isActive: Bool
    let fontSize: Int

    @State private var terminalSize: CGSize = TerminalContext.defaultTerminalSize

    var body: some View {
        GeometryReader { r in
            context.termInterface
                .onChange(of: r.size) { _, _ in
                    guard isActive else { return }
                    updateTerminalSize()
                }
                .onAppear {
                    context.termInterface.setTerminalFontSize(with: fontSize, preferConfigured: false)
                    context.termInterface.setActive(isActive)
                }
                .onChange(of: fontSize) { _, newValue in
                    context.termInterface.setTerminalFontSize(with: newValue)
                }
        }
    }

    private func updateTerminalSize() {
        let core = context.termInterface
        let origSize = terminalSize
        let sizeBinding = $terminalSize
        let shell = context.shell
        Task { @MainActor in
            let newSize = await Task.detached {
                core.requestTerminalSize()
            }.value
            guard newSize.width > 5, newSize.height > 5, newSize != origSize else { return }
            sizeBinding.wrappedValue = newSize
            shell.explicitRequestStatusPickup()
        }
    }
}

// MARK: - iPad / Regular-Width Top Tab Strip (Pure UIKit)

private struct TerminalTopTabStrip: View {
    let terminals: [TerminalContext]
    let activeID: UUID
    let onSelect: (TerminalContext) -> Void
    let onClose: (TerminalContext) -> Void
    let onCloseAll: () -> Void
    let onNew: () -> Void
    var isDarkBackground = true

    var body: some View {
        TerminalTopTabStripBridge(
            terminals: terminals,
            activeID: activeID,
            onSelect: onSelect,
            onClose: onClose,
            onCloseAll: onCloseAll,
            onNew: onNew,
            isDarkBackground: isDarkBackground
        )
        .frame(height: 38)
    }
}

private struct TerminalTopTabStripBridge: UIViewRepresentable {
    let terminals: [TerminalContext]
    let activeID: UUID
    let onSelect: (TerminalContext) -> Void
    let onClose: (TerminalContext) -> Void
    let onCloseAll: () -> Void
    let onNew: () -> Void
    let isDarkBackground: Bool

    func makeUIView(context _: Context) -> TerminalTopTabStripUIView {
        TerminalTopTabStripUIView()
    }

    func updateUIView(_ uiView: TerminalTopTabStripUIView, context _: Context) {
        uiView.overrideUserInterfaceStyle = isDarkBackground ? .dark : .light
        uiView.configure(
            terminals: terminals,
            activeID: activeID,
            onSelect: onSelect,
            onClose: onClose,
            onCloseAll: onCloseAll,
            onNew: onNew
        )
    }
}

@MainActor
private final class TerminalTopTabStripUIView: UIView, UIContextMenuInteractionDelegate {
    private let scroll = UIScrollView()
    private let stack = UIStackView()
    private let addBtn = UIButton(type: .system)
    private var onNew: (() -> Void)?
    private var onClose: ((TerminalContext) -> Void)?
    private var onCloseAll: (() -> Void)?
    private var tabContexts: [UIControl: TerminalContext] = [:]
    private var tabCount = 0

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = UIColor.secondarySystemBackground.withAlphaComponent(0.9)

        scroll.showsHorizontalScrollIndicator = false
        scroll.translatesAutoresizingMaskIntoConstraints = false
        stack.axis = .horizontal
        stack.alignment = .center
        stack.spacing = 6
        stack.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(stack)

        addBtn.setImage(UIImage(systemName: "plus", withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .semibold)), for: .normal)
        addBtn.tintColor = .secondaryLabel
        addBtn.backgroundColor = UIColor.label.withAlphaComponent(0.06)
        addBtn.layer.cornerRadius = 14
        addBtn.accessibilityLabel = String(localized: "New Terminal")
        addBtn.translatesAutoresizingMaskIntoConstraints = false
        addBtn.addAction(UIAction { [weak self] _ in self?.onNew?() }, for: .touchUpInside)

        let hair = UIView()
        hair.backgroundColor = .separator
        hair.translatesAutoresizingMaskIntoConstraints = false

        addSubview(scroll)
        addSubview(addBtn)
        addSubview(hair)

        NSLayoutConstraint.activate([
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: addBtn.leadingAnchor, constant: -6),
            scroll.topAnchor.constraint(equalTo: topAnchor),
            scroll.bottomAnchor.constraint(equalTo: hair.topAnchor),

            stack.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: 10),
            stack.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -10),
            stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor),
            stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor),
            stack.heightAnchor.constraint(equalTo: scroll.frameLayoutGuide.heightAnchor),

            addBtn.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            addBtn.centerYAnchor.constraint(equalTo: centerYAnchor),
            addBtn.widthAnchor.constraint(equalToConstant: 28),
            addBtn.heightAnchor.constraint(equalToConstant: 28),

            hair.leadingAnchor.constraint(equalTo: leadingAnchor),
            hair.trailingAnchor.constraint(equalTo: trailingAnchor),
            hair.bottomAnchor.constraint(equalTo: bottomAnchor),
            hair.heightAnchor.constraint(equalToConstant: 0.5),
        ])
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    private var lastTabKey = ""

    func configure(
        terminals: [TerminalContext],
        activeID: UUID,
        onSelect: @escaping (TerminalContext) -> Void,
        onClose: @escaping (TerminalContext) -> Void,
        onCloseAll: @escaping () -> Void,
        onNew: @escaping () -> Void
    ) {
        self.onNew = onNew
        self.onClose = onClose
        self.onCloseAll = onCloseAll
        tabCount = terminals.count
        let key = "\(activeID.uuidString)|" + terminals.map { term in
            let title = term.machine.isNotPlaceholder() ? term.machine.name : term.navigationTitle
            return "\(term.id.uuidString):\(term.closed ? 1 : 0):\(title)"
        }.joined(separator: ",")
        guard key != lastTabKey else { return }
        lastTabKey = key
        tabContexts.removeAll()
        stack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for term in terminals {
            let selected = (term.id == activeID)
            let pill = UIControl()
            pill.layer.cornerRadius = 13
            pill.layer.cornerCurve = .continuous
            pill.backgroundColor = selected ? .tertiarySystemBackground : .clear
            pill.layer.borderWidth = selected ? 0.6 : 0
            pill.layer.borderColor = UIColor.label.withAlphaComponent(0.12).cgColor
            pill.addAction(UIAction { _ in onSelect(term) }, for: .touchUpInside)
            pill.addInteraction(UIContextMenuInteraction(delegate: self))
            tabContexts[pill] = term

            let dot = UIView()
            dot.layer.cornerRadius = 3
            dot.backgroundColor = term.closed ? .systemOrange : .systemGreen
            dot.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([dot.widthAnchor.constraint(equalToConstant: 6), dot.heightAnchor.constraint(equalToConstant: 6)])

            let lbl = UILabel()
            lbl.text = term.machine.isNotPlaceholder() ? term.machine.name : term.navigationTitle
            lbl.font = .systemFont(ofSize: 12, weight: selected ? .semibold : .regular)
            lbl.textColor = selected ? .label : .secondaryLabel

            // Keep `xBtn` outside the non-interactive `row` stack so taps reach it.
            let row = UIStackView(arrangedSubviews: [dot, lbl])
            row.axis = .horizontal
            row.alignment = .center
            row.spacing = 6
            row.isUserInteractionEnabled = false
            row.translatesAutoresizingMaskIntoConstraints = false

            let xBtn = UIButton(type: .system)
            xBtn.setImage(UIImage(systemName: "xmark", withConfiguration: UIImage.SymbolConfiguration(pointSize: 9, weight: .bold)), for: .normal)
            xBtn.tintColor = .tertiaryLabel
            xBtn.accessibilityLabel = String(localized: "Close Session")
            xBtn.translatesAutoresizingMaskIntoConstraints = false
            xBtn.addAction(UIAction { _ in onClose(term) }, for: .touchUpInside)

            pill.addSubview(row)
            pill.addSubview(xBtn)
            NSLayoutConstraint.activate([
                row.leadingAnchor.constraint(equalTo: pill.leadingAnchor, constant: 10),
                row.topAnchor.constraint(equalTo: pill.topAnchor, constant: 5),
                row.bottomAnchor.constraint(equalTo: pill.bottomAnchor, constant: -5),
                xBtn.leadingAnchor.constraint(equalTo: row.trailingAnchor, constant: 4),
                xBtn.trailingAnchor.constraint(equalTo: pill.trailingAnchor, constant: -4),
                xBtn.centerYAnchor.constraint(equalTo: pill.centerYAnchor),
                xBtn.widthAnchor.constraint(equalToConstant: 22),
                xBtn.heightAnchor.constraint(equalToConstant: 22),
            ])
            stack.addArrangedSubview(pill)
        }
    }

    func contextMenuInteraction(
        _ interaction: UIContextMenuInteraction,
        configurationForMenuAtLocation _: CGPoint
    ) -> UIContextMenuConfiguration? {
        guard let pill = interaction.view as? UIControl,
              let term = tabContexts[pill]
        else { return nil }
        let includeCloseAll = tabCount > 1
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
            var actions: [UIAction] = [
                UIAction(
                    title: String(localized: "Close Session"),
                    image: UIImage(systemName: "xmark.circle"),
                    attributes: .destructive
                ) { _ in
                    self?.onClose?(term)
                },
            ]
            if includeCloseAll {
                actions.append(
                    UIAction(
                        title: String(localized: "Close All Sessions"),
                        image: UIImage(systemName: "xmark.square"),
                        attributes: .destructive
                    ) { _ in
                        self?.onCloseAll?()
                    }
                )
            }
            return UIMenu(children: actions)
        }
    }
}

// MARK: - Session Status Overlay (Pure UIKit)

private struct SessionStatusOverlay: View {
    @ObservedObject var context: TerminalContext
    let isDarkBackground: Bool
    let onClose: () -> Void

    var body: some View {
        if context.closed || context.bannerState == .connecting || context.bannerState == .awaitingShell {
            SessionStatusOverlayBridge(
                closed: context.closed,
                bannerState: context.bannerState,
                isDarkBackground: isDarkBackground,
                onClose: onClose,
                onReconnect: { context.reconnect() }
            )
            .allowsHitTesting(context.closed)
        }
    }
}

private struct SessionStatusOverlayBridge: UIViewRepresentable {
    let closed: Bool
    let bannerState: TerminalContext.ConnectionBannerState
    let isDarkBackground: Bool
    let onClose: () -> Void
    let onReconnect: () -> Void

    func makeUIView(context _: Context) -> SessionStatusOverlayUIView {
        SessionStatusOverlayUIView()
    }

    func updateUIView(_ uiView: SessionStatusOverlayUIView, context _: Context) {
        uiView.overrideUserInterfaceStyle = isDarkBackground ? .dark : .light
        uiView.configure(closed: closed, bannerState: bannerState, onClose: onClose, onReconnect: onReconnect)
    }
}

@MainActor
private final class SessionStatusOverlayUIView: UIView {
    private let card = RXGlassSurfaceView(style: .regular, cornerRadius: 20)
    private let pill = RXGlassSurfaceView(style: .regular, cornerRadius: 18)
    private let pillLabel = UILabel()
    private var onClose: (() -> Void)?
    private var onReconnect: (() -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear

        // Closed / Reconnect Card
        card.translatesAutoresizingMaskIntoConstraints = false
        let icon = UIImageView(image: UIImage(systemName: "bolt.horizontal.circle", withConfiguration: UIImage.SymbolConfiguration(pointSize: 32, weight: .medium)))
        icon.tintColor = .systemOrange
        let t = UILabel()
        t.text = String(localized: "Connection Closed")
        t.font = .preferredFont(forTextStyle: .headline)
        t.textAlignment = .center
        let sub = UILabel()
        sub.text = String(localized: "The remote shell ended or the network dropped.")
        sub.font = .preferredFont(forTextStyle: .caption1)
        sub.textColor = .secondaryLabel
        sub.textAlignment = .center
        sub.numberOfLines = 0
        let closeBtn = UIButton(type: .system)
        var closeCfg: UIButton.Configuration = { if #available(iOS 26.0, *) { return .glass() }; return .tinted() }()
        closeCfg.title = String(localized: "Close")
        closeCfg.cornerStyle = .capsule
        closeBtn.configuration = closeCfg
        closeBtn.addAction(UIAction { [weak self] _ in self?.onClose?() }, for: .touchUpInside)

        let reconBtn = UIButton(type: .system)
        var reconCfg: UIButton.Configuration = { if #available(iOS 26.0, *) { return .prominentGlass() }; return .filled() }()
        reconCfg.title = String(localized: "Reconnect")
        reconCfg.cornerStyle = .capsule
        reconBtn.configuration = reconCfg
        reconBtn.addAction(UIAction { [weak self] _ in self?.onReconnect?() }, for: .touchUpInside)

        let btnRow = UIStackView(arrangedSubviews: [closeBtn, reconBtn])
        btnRow.axis = .horizontal
        btnRow.spacing = 10
        let cardStack = UIStackView(arrangedSubviews: [icon, t, sub, btnRow])
        cardStack.axis = .vertical
        cardStack.alignment = .center
        cardStack.spacing = 10
        cardStack.translatesAutoresizingMaskIntoConstraints = false
        card.contentView.addSubview(cardStack)
        addSubview(card)

        // Connecting / Starting shell pill
        pill.isCapsule = true
        pill.isUserInteractionEnabled = false
        pill.translatesAutoresizingMaskIntoConstraints = false
        let spin = UIActivityIndicatorView(style: .medium)
        spin.transform = CGAffineTransform(scaleX: 0.78, y: 0.78)
        spin.startAnimating()
        pillLabel.font = .systemFont(ofSize: 12, weight: .medium)
        pillLabel.textColor = .label
        let pillRow = UIStackView(arrangedSubviews: [spin, pillLabel])
        pillRow.axis = .horizontal
        pillRow.alignment = .center
        pillRow.spacing = 8
        pillRow.translatesAutoresizingMaskIntoConstraints = false
        pill.contentView.addSubview(pillRow)
        addSubview(pill)

        NSLayoutConstraint.activate([
            card.centerXAnchor.constraint(equalTo: centerXAnchor),
            card.centerYAnchor.constraint(equalTo: centerYAnchor),
            card.widthAnchor.constraint(lessThanOrEqualToConstant: 290),
            cardStack.leadingAnchor.constraint(equalTo: card.contentView.leadingAnchor, constant: 20),
            cardStack.trailingAnchor.constraint(equalTo: card.contentView.trailingAnchor, constant: -20),
            cardStack.topAnchor.constraint(equalTo: card.contentView.topAnchor, constant: 20),
            cardStack.bottomAnchor.constraint(equalTo: card.contentView.bottomAnchor, constant: -20),

            pill.centerXAnchor.constraint(equalTo: centerXAnchor),
            pill.topAnchor.constraint(equalTo: topAnchor, constant: 12),
            pillRow.leadingAnchor.constraint(equalTo: pill.contentView.leadingAnchor, constant: 14),
            pillRow.trailingAnchor.constraint(equalTo: pill.contentView.trailingAnchor, constant: -14),
            pillRow.topAnchor.constraint(equalTo: pill.contentView.topAnchor, constant: 8),
            pillRow.bottomAnchor.constraint(equalTo: pill.contentView.bottomAnchor, constant: -8),
        ])
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    func configure(closed: Bool, bannerState: TerminalContext.ConnectionBannerState, onClose: @escaping () -> Void, onReconnect: @escaping () -> Void) {
        self.onClose = onClose
        self.onReconnect = onReconnect
        backgroundColor = .clear
        card.isHidden = !closed
        pill.isHidden = closed || !(bannerState == .connecting || bannerState == .awaitingShell)
        pillLabel.text = bannerState == .awaitingShell ? String(localized: "Starting shell…") : String(localized: "Connecting…")
    }
}

private struct TerminalLiveMetricsStrip: View {
    let session: MonitorSession
    var isDarkBackground = true

    var body: some View {
        TerminalLiveMetricsStripBridge(session: session, isDarkBackground: isDarkBackground)
            .frame(height: 24)
    }
}

private struct TerminalLiveMetricsStripBridge: UIViewRepresentable {
    let session: MonitorSession
    let isDarkBackground: Bool

    func makeUIView(context _: Context) -> TerminalLiveMetricsStripUIView {
        TerminalLiveMetricsStripUIView(session: session)
    }

    func updateUIView(_ uiView: TerminalLiveMetricsStripUIView, context _: Context) {
        uiView.overrideUserInterfaceStyle = isDarkBackground ? .dark : .light
        uiView.bind(session: session)
    }
}

@MainActor
private final class TerminalLiveMetricsStripUIView: UIView {
    private let leftLabel = UILabel()
    private let rightLabel = UILabel()
    private var cancellable: AnyCancellable?
    private weak var boundSession: MonitorSession?

    init(session: MonitorSession) {
        super.init(frame: .zero)
        backgroundColor = .clear
        let hairline = UIView()
        hairline.backgroundColor = UIColor.label.withAlphaComponent(0.08)
        hairline.translatesAutoresizingMaskIntoConstraints = false
        addSubview(hairline)
        for l in [leftLabel, rightLabel] {
            l.font = .monospacedSystemFont(ofSize: 10.5, weight: .regular)
            l.textColor = .secondaryLabel
        }
        let row = UIStackView(arrangedSubviews: [leftLabel, UIView(), rightLabel])
        row.axis = .horizontal
        row.alignment = .center
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([
            hairline.leadingAnchor.constraint(equalTo: leadingAnchor),
            hairline.trailingAnchor.constraint(equalTo: trailingAnchor),
            hairline.topAnchor.constraint(equalTo: topAnchor),
            hairline.heightAnchor.constraint(equalToConstant: 0.5),
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: RX.Space.s4),
            row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -RX.Space.s4),
            row.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        bind(session: session)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    func bind(session: MonitorSession) {
        guard boundSession !== session else { return }
        boundSession = session
        cancellable = session.$lastUpdate
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.render(session) }
        render(session)
    }

    private func render(_ session: MonitorSession) {
        let cpu = RXFormat.percent(Double(session.status.processor.summary.sumUsed))
        let mem = RXFormat.percent(session.status.memoryUsedPercent)
        let rx = RXFormat.rateString(Double(session.status.totalReceivePerSecond))
        let tx = RXFormat.rateString(Double(session.status.totalTransmitPerSecond))
        leftLabel.text = "CPU \(cpu)%    Mem \(mem)%"
        rightLabel.text = "↓ \(rx) ↑ \(tx)"
    }
}

/// Isolates live SSH operation observation so the outer mobile terminal stack does
/// not re-evaluate on unrelated assistant updates.
private struct MobileTerminalLiveAIBannerHost: View {
    @ObservedObject var activeContext: TerminalContext
    let showsAICopilot: Bool
    let onInspect: () -> Void

    @State private var assistant = ServerAssistant.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var activeOperation: AssistantActivitySummary.SSHOperation? {
        let session = assistant.activeSession
        if session.approvalGate.hasPendingRequest && showsAICopilot {
            return nil
        }
        guard let op = session.activeSSHOperation else { return nil }
        if activeContext.remoteType == .machine, activeContext.machine.isNotPlaceholder() {
            if op.hosts.isEmpty || op.hosts.contains(activeContext.machine.name) || op.hosts.contains(String(localized: "All Hosts")) {
                return op
            }
            return nil
        }
        return showsAICopilot ? op : nil
    }

    var body: some View {
        let op = activeOperation
        Group {
            if let op {
                MobileTerminalLiveAIBanner(operation: op, onInspect: onInspect)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(reduceMotion ? nil : .spring(response: 0.28, dampingFraction: 0.86), value: op?.id)
    }
}

/// Non-intrusive live banner above the SSH terminal while AI executes a remote command (Pure UIKit).
private struct MobileTerminalLiveAIBanner: View {
    let operation: AssistantActivitySummary.SSHOperation
    let onInspect: () -> Void

    var body: some View {
        MobileTerminalLiveAIBannerBridge(command: operation.command, reason: operation.reason, onInspect: onInspect)
    }
}

private struct MobileTerminalLiveAIBannerBridge: UIViewRepresentable {
    let command: String?
    let reason: String?
    let onInspect: () -> Void

    func makeUIView(context _: Context) -> MobileTerminalLiveAIBannerUIView {
        MobileTerminalLiveAIBannerUIView()
    }

    func updateUIView(_ uiView: MobileTerminalLiveAIBannerUIView, context _: Context) {
        uiView.configure(command: command, reason: reason, onInspect: onInspect)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: MobileTerminalLiveAIBannerUIView, context _: Context) -> CGSize? {
        let raw = proposal.width ?? 360
        guard raw.isFinite, raw > 0 else { return nil }
        let w = max(240, raw)
        let sz = uiView.systemLayoutSizeFitting(
            CGSize(width: w, height: UIView.layoutFittingCompressedSize.height),
            withHorizontalFittingPriority: .required,
            verticalFittingPriority: .fittingSizeLevel
        )
        return CGSize(width: w, height: min(76, max(36, sz.height)))
    }
}

@MainActor
private final class MobileTerminalLiveAIBannerUIView: UIView {
    private let pulseRing = UIView()
    private let detailLabel = UILabel()
    private var onInspect: (() -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = UIColor.tintColor.withAlphaComponent(0.14)

        let dotWrap = UIView()
        dotWrap.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([dotWrap.widthAnchor.constraint(equalToConstant: 14), dotWrap.heightAnchor.constraint(equalToConstant: 14)])
        pulseRing.backgroundColor = UIColor.tintColor.withAlphaComponent(0.32)
        pulseRing.layer.cornerRadius = 7
        pulseRing.frame = CGRect(x: 0, y: 0, width: 14, height: 14)
        let dot = UIView(frame: CGRect(x: 3.5, y: 3.5, width: 7, height: 7))
        dot.backgroundColor = .tintColor
        dot.layer.cornerRadius = 3.5
        dotWrap.addSubview(pulseRing)
        dotWrap.addSubview(dot)

        let spark = UIImageView(image: UIImage(systemName: "sparkles", withConfiguration: UIImage.SymbolConfiguration(pointSize: 11, weight: .semibold)))
        spark.tintColor = .tintColor
        spark.contentMode = .scaleAspectFit
        spark.setContentHuggingPriority(.required, for: .horizontal)
        spark.setContentCompressionResistancePriority(.required, for: .horizontal)

        let title = UILabel()
        title.text = String(localized: "AI running on SSH:")
        title.font = .systemFont(ofSize: 11, weight: .semibold)
        title.textColor = .label

        detailLabel.textColor = .secondaryLabel
        detailLabel.numberOfLines = 2

        let col = UIStackView(arrangedSubviews: [title, detailLabel])
        col.axis = .vertical
        col.spacing = 1

        let inspect = UIButton(type: .system)
        var cfg = UIButton.Configuration.rxProminentGlass()
        cfg.title = String(localized: "Inspect")
        cfg.buttonSize = .mini
        cfg.cornerStyle = .capsule
        cfg.baseBackgroundColor = RXNativeColor.accent.withAlphaComponent(0.22)
        cfg.baseForegroundColor = RXNativeColor.accent
        inspect.configuration = cfg
        inspect.setContentHuggingPriority(.required, for: .horizontal)
        inspect.addAction(UIAction { [weak self] _ in self?.onInspect?() }, for: .touchUpInside)

        let row = UIStackView(arrangedSubviews: [dotWrap, spark, col, inspect])
        row.axis = .horizontal
        row.alignment = .center
        row.spacing = 8
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            row.topAnchor.constraint(equalTo: topAnchor, constant: 7),
            row.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -7),
        ])
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        pulseRing.layer.removeAnimation(forKey: "pulse")
        guard window != nil, !UIAccessibility.isReduceMotionEnabled else { return }
        let anim = CABasicAnimation(keyPath: "opacity")
        anim.fromValue = 0.85
        anim.toValue = 0.15
        anim.duration = 0.95
        anim.autoreverses = true
        anim.repeatCount = .infinity
        pulseRing.layer.add(anim, forKey: "pulse")
    }

    func configure(command: String?, reason: String?, onInspect: @escaping () -> Void) {
        self.onInspect = onInspect
        if let command, !command.isEmpty {
            detailLabel.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
            detailLabel.text = "$ \(command)"
            detailLabel.isHidden = false
        } else if let reason, !reason.isEmpty {
            detailLabel.font = .systemFont(ofSize: 11)
            detailLabel.text = reason
            detailLabel.isHidden = false
        } else {
            detailLabel.isHidden = true
        }
    }
}
