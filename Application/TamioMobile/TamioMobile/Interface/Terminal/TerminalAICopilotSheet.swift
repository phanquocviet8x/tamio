//
//  TerminalAICopilotSheet.swift
//  TamioMobile
//
//  Pure UIKit outer sheet chrome for the in-terminal AI Assistant drawer:
//  - Context header bar with server chip and pure UIKit SSH Ops / Screen Context toggles
//  - Pure UIKit quick-action cards when the conversation is empty
//  - Pure UIKit `MobileLiveSSHOperationStripUIView` and toast capsule
//  - Embeds `TamioAssistantUI`'s `AssistantTranscriptView` & `UnifiedComposerView`
//    via `UIHostingController` until Stage 6 migrates `TamioAssistantUI`.
//

import Combine
import SwiftUI
import TamioAssistant
import TamioAssistantUI
import TamioDesign
import TamioModule
import TamioTerminal
import UIKit

struct TerminalAICopilotSheet: View {
    let terminalID: UUID
    let existingConversationID: UUID?
    let machine: RDMachine?
    let terminalTitle: String
    let terminal: TamioTerminalView
    let onConversationChanged: (UUID) -> Void
    let onInject: (String, Bool) -> Void

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        TerminalAICopilotBridge(
            terminalID: terminalID,
            existingConversationID: existingConversationID,
            machine: machine,
            terminalTitle: terminalTitle,
            terminal: terminal,
            onConversationChanged: onConversationChanged,
            onInject: onInject,
            onClose: { dismiss() }
        )
        .ignoresSafeArea()
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .presentationBackgroundInteraction(.enabled(upThrough: .medium))
    }
}

private struct TerminalAICopilotBridge: UIViewControllerRepresentable {
    let terminalID: UUID
    let existingConversationID: UUID?
    let machine: RDMachine?
    let terminalTitle: String
    let terminal: TamioTerminalView
    let onConversationChanged: (UUID) -> Void
    let onInject: (String, Bool) -> Void
    let onClose: () -> Void

    func makeUIViewController(context _: Context) -> UINavigationController {
        let vc = TerminalAICopilotViewController(
            terminalID: terminalID,
            existingConversationID: existingConversationID,
            machine: machine,
            terminalTitle: terminalTitle,
            terminal: terminal,
            onConversationChanged: onConversationChanged,
            onInject: onInject,
            onClose: onClose
        )
        return UINavigationController(rootViewController: vc)
    }

    func updateUIViewController(_: UINavigationController, context _: Context) {}
}

@MainActor
private final class CopilotDraftState: ObservableObject {
    @Published var inputText = ""
    @Published var pendingAttachments: [AssistantAttachment] = []
}

@MainActor
final class TerminalAICopilotViewController: UIViewController {
    private let terminalID: UUID
    private var copilotConversationID: UUID?
    private var mountedConversationID: UUID?
    private let machine: RDMachine?
    private let terminalTitle: String
    private let terminal: TamioTerminalView
    private let onConversationChanged: (UUID) -> Void
    private let onInject: (String, Bool) -> Void
    private let onClose: () -> Void

    private let assistant = ServerAssistant.shared
    private let bridge = AssistantAgentBridge.shared
    private let draft = CopilotDraftState()
    private var autoAttachScreenContext = true

    private let notReadyView = UIView()
    private let readyContainer = UIView()
    private let sshOpsBtn = UIButton(type: .system)
    private let screenCtxBtn = UIButton(type: .system)
    private let emptyScroll = UIScrollView()
    private let transcriptContainer = UIView()
    private let liveStrip = MobileLiveSSHOperationStripUIView()
    private let composerContainer = UIView()
    private let toastLabel = UILabel()
    private var toastTask: Task<Void, Never>?
    private var refreshTask: Task<Void, Never>?

    private var transcriptHost: UIHostingController<AnyView>?
    private var composerHost: UIHostingController<AnyView>?

    init(
        terminalID: UUID,
        existingConversationID: UUID?,
        machine: RDMachine?,
        terminalTitle: String,
        terminal: TamioTerminalView,
        onConversationChanged: @escaping (UUID) -> Void,
        onInject: @escaping (String, Bool) -> Void,
        onClose: @escaping () -> Void
    ) {
        self.terminalID = terminalID
        copilotConversationID = existingConversationID
        self.machine = machine
        self.terminalTitle = terminalTitle
        self.terminal = terminal
        self.onConversationChanged = onConversationChanged
        self.onInject = onInject
        self.onClose = onClose
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    private var scopedTarget: AssistantTargetScope {
        if let machine, machine.isNotPlaceholder() {
            return .hosts([machine.id])
        }
        return .all
    }

    private var session: ConversationSession {
        if let copilotConversationID {
            return assistant.session(for: copilotConversationID)
        }
        return assistant.activeSession
    }

    private var hasContent: Bool {
        session.hasVisibleMessages
            || session.isStreaming
            || session.approvalGate.hasPendingRequest
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemGroupedBackground
        title = String(localized: "SSH AI Copilot")

        bridge.inlineApprovalActive = true
        ensureScopedConversation(forceNew: false)

        setupNavBar()
        setupNotReadyView()
        setupReadyStack()
        setupToast()

        syncState()
        startStateObserver()
    }

    private func ensureScopedConversation(forceNew: Bool) {
        let conv = assistant.ensureTerminalConversation(
            existingID: forceNew ? nil : copilotConversationID,
            targetScope: scopedTarget,
            terminalSessionID: terminalID,
            forceNew: forceNew
        )
        copilotConversationID = conv.id
        onConversationChanged(conv.id)
    }

    private func activateConversation(_ conv: AssistantConversation) {
        draft.inputText = ""
        draft.pendingAttachments = []
        copilotConversationID = conv.id
        onConversationChanged(conv.id)
        mountHostedViews()
        syncState()
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        toastTask?.cancel()
        refreshTask?.cancel()
        refreshTask = nil
    }

    private func setupNavBar() {
        let menuBtn = UIBarButtonItem(
            image: UIImage(systemName: "square.and.pencil"),
            primaryAction: UIAction { [weak self] _ in
                self?.createNewConversation()
            },
            menu: makeNewConversationMenu()
        )
        menuBtn.accessibilityLabel = String(localized: "New Conversation")
        navigationItem.largeTitleDisplayMode = .never
        navigationItem.leftBarButtonItem = menuBtn
        navigationItem.rightBarButtonItem = UIBarButtonItem(title: String(localized: "Done"), style: .done, target: self, action: #selector(onDone))
    }

    private func makeNewConversationMenu() -> UIMenu {
        var children: [UIMenuElement] = [
            UIAction(title: String(localized: "New Conversation"), image: UIImage(systemName: "square.and.pencil")) { [weak self] _ in
                self?.createNewConversation()
            },
        ]
        if !assistant.templateStore.templates.isEmpty {
            let tmplActions = assistant.templateStore.templates.map { template in
                UIAction(title: "\(template.icon) \(template.name)") { [weak self] _ in
                    guard let self else { return }
                    let conv = self.assistant.createConversation(from: template)
                    if let machine = self.machine, machine.isNotPlaceholder() {
                        self.assistant.setTargetScope(.hosts([machine.id]), for: conv.id)
                    }
                    self.activateConversation(conv)
                }
            }
            children.append(UIMenu(title: String(localized: "Templates"), children: tmplActions))
        }
        children.append(UIMenu(options: .displayInline, children: [
            UIAction(title: String(localized: "Manage Templates…"), image: UIImage(systemName: "slider.horizontal.3")) { [weak self] _ in
                self?.presentTemplatesSheet()
            },
        ]))
        return UIMenu(children: children)
    }

    private func createNewConversation() {
        draft.inputText = ""
        draft.pendingAttachments = []
        ensureScopedConversation(forceNew: true)
        mountHostedViews()
        syncState()
    }

    private func presentTemplatesSheet() {
        let root = AssistantChatTemplatesSheet(assistant: assistant) { [weak self] template in
            guard let self else { return }
            let conv = self.assistant.createConversation(from: template)
            if let machine = self.machine, machine.isNotPlaceholder() {
                self.assistant.setTargetScope(.hosts([machine.id]), for: conv.id)
            }
            self.activateConversation(conv)
        }
        .tamioAssistantTheme()
        present(UIHostingController(rootView: root), animated: true)
    }

    private func setupNotReadyView() {
        notReadyView.translatesAutoresizingMaskIntoConstraints = false
        let icon = UIImageView(image: UIImage(systemName: "sparkles"))
        icon.preferredSymbolConfiguration = .init(pointSize: 40, weight: .regular)
        icon.tintColor = .secondaryLabel
        let heading = UILabel()
        heading.text = String(localized: "Configure an AI Provider")
        heading.font = .preferredFont(forTextStyle: .title3)
        heading.textAlignment = .center
        let desc = UILabel()
        desc.text = String(localized: "Open the AI Assistant tab to configure Apple Intelligence or a remote AI provider.")
        desc.font = .preferredFont(forTextStyle: .subheadline)
        desc.textColor = .secondaryLabel
        desc.textAlignment = .center
        desc.numberOfLines = 0
        let stack = UIStackView(arrangedSubviews: [icon, heading, desc])
        stack.axis = .vertical
        stack.alignment = .center
        stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false
        notReadyView.addSubview(stack)
        view.addSubview(notReadyView)
        NSLayoutConstraint.activate([
            notReadyView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            notReadyView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            notReadyView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            notReadyView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            stack.centerXAnchor.constraint(equalTo: notReadyView.centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: notReadyView.centerYAnchor),
            stack.leadingAnchor.constraint(greaterThanOrEqualTo: notReadyView.leadingAnchor, constant: 28),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: notReadyView.trailingAnchor, constant: -28),
        ])
    }

    private func setupReadyStack() {
        readyContainer.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(readyContainer)
        NSLayoutConstraint.activate([
            readyContainer.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            readyContainer.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            readyContainer.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            readyContainer.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])

        // Context header bar shares the sheet's background for a seamless top surface.
        let headerBar = UIView()
        headerBar.backgroundColor = .clear
        headerBar.translatesAutoresizingMaskIntoConstraints = false

        let chip = RXGlassSurfaceView(style: .regular, cornerRadius: 16, interactive: false)
        chip.isCapsule = true
        chip.translatesAutoresizingMaskIntoConstraints = false
        let chipLeading: UIView
        if let machine, machine.isNotPlaceholder() {
            let liveDot = UIView()
            liveDot.backgroundColor = .systemGreen
            liveDot.layer.cornerRadius = 3
            liveDot.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                liveDot.widthAnchor.constraint(equalToConstant: 6),
                liveDot.heightAnchor.constraint(equalToConstant: 6),
            ])
            chipLeading = liveDot
        } else {
            let termIcon = UIImageView(image: UIImage(systemName: "terminal.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 10.5, weight: .semibold)))
            termIcon.tintColor = .tintColor
            termIcon.contentMode = .scaleAspectFit
            chipLeading = termIcon
        }
        chipLeading.setContentHuggingPriority(.required, for: .horizontal)
        chipLeading.setContentCompressionResistancePriority(.required, for: .horizontal)
        let chipLbl = UILabel()
        chipLbl.text = terminalTitle
        chipLbl.font = .systemFont(ofSize: 12.5, weight: .semibold)
        chipLbl.textColor = .label
        chipLbl.lineBreakMode = .byTruncatingTail
        chipLbl.setContentHuggingPriority(.required, for: .vertical)
        chipLbl.setContentCompressionResistancePriority(.required, for: .vertical)
        let chipRow = UIStackView(arrangedSubviews: [chipLeading, chipLbl])
        chipRow.axis = .horizontal
        chipRow.alignment = .center
        chipRow.spacing = 6
        chipRow.translatesAutoresizingMaskIntoConstraints = false
        chip.contentView.addSubview(chipRow)
        chip.setContentHuggingPriority(.required, for: .vertical)
        chip.setContentCompressionResistancePriority(.required, for: .vertical)
        NSLayoutConstraint.activate([
            chip.heightAnchor.constraint(greaterThanOrEqualToConstant: 32),
            chipRow.leadingAnchor.constraint(equalTo: chip.contentView.leadingAnchor, constant: 12),
            chipRow.trailingAnchor.constraint(equalTo: chip.contentView.trailingAnchor, constant: -12),
            chipRow.topAnchor.constraint(equalTo: chip.contentView.topAnchor, constant: 6),
            chipRow.bottomAnchor.constraint(equalTo: chip.contentView.bottomAnchor, constant: -6),
        ])

        sshOpsBtn.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            HapticsPreference.impact()
            self.assistant.inlineActivityStepsEnabled.toggle()
            self.refreshToggles(animated: true)
            self.mountHostedViews()
        }, for: .touchUpInside)

        screenCtxBtn.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            HapticsPreference.impact()
            self.autoAttachScreenContext.toggle()
            self.refreshToggles(animated: true)
        }, for: .touchUpInside)

        let spacer = UIView()
        spacer.setContentHuggingPriority(.fittingSizeLevel, for: .horizontal)
        spacer.setContentCompressionResistancePriority(.fittingSizeLevel, for: .horizontal)
        spacer.heightAnchor.constraint(equalToConstant: 0).isActive = true
        chip.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        sshOpsBtn.setContentHuggingPriority(.required, for: .horizontal)
        sshOpsBtn.setContentCompressionResistancePriority(.required, for: .horizontal)
        sshOpsBtn.setContentHuggingPriority(.required, for: .vertical)
        sshOpsBtn.setContentCompressionResistancePriority(.required, for: .vertical)
        screenCtxBtn.setContentHuggingPriority(.required, for: .horizontal)
        screenCtxBtn.setContentCompressionResistancePriority(.required, for: .horizontal)
        screenCtxBtn.setContentHuggingPriority(.required, for: .vertical)
        screenCtxBtn.setContentCompressionResistancePriority(.required, for: .vertical)

        let toggleGroup = RXGlassContainerView(spacing: 6)
        toggleGroup.translatesAutoresizingMaskIntoConstraints = false
        toggleGroup.setContentHuggingPriority(.required, for: .horizontal)
        toggleGroup.setContentCompressionResistancePriority(.required, for: .horizontal)
        toggleGroup.setContentHuggingPriority(.required, for: .vertical)
        toggleGroup.setContentCompressionResistancePriority(.required, for: .vertical)
        let toggleStack = UIStackView(arrangedSubviews: [sshOpsBtn, screenCtxBtn])
        toggleStack.axis = .horizontal
        toggleStack.alignment = .center
        toggleStack.spacing = 6
        toggleStack.translatesAutoresizingMaskIntoConstraints = false
        toggleGroup.contentView.addSubview(toggleStack)
        NSLayoutConstraint.activate([
            toggleStack.leadingAnchor.constraint(equalTo: toggleGroup.contentView.leadingAnchor),
            toggleStack.trailingAnchor.constraint(equalTo: toggleGroup.contentView.trailingAnchor),
            toggleStack.topAnchor.constraint(equalTo: toggleGroup.contentView.topAnchor),
            toggleStack.bottomAnchor.constraint(equalTo: toggleGroup.contentView.bottomAnchor),
        ])

        let headerRow = UIStackView(arrangedSubviews: [chip, spacer, toggleGroup])
        headerRow.axis = .horizontal
        headerRow.alignment = .center
        headerRow.spacing = 8
        headerRow.translatesAutoresizingMaskIntoConstraints = false
        headerRow.setContentHuggingPriority(.required, for: .vertical)
        headerRow.setContentCompressionResistancePriority(.required, for: .vertical)
        headerBar.setContentHuggingPriority(.required, for: .vertical)
        headerBar.setContentCompressionResistancePriority(.required, for: .vertical)
        headerBar.addSubview(headerRow)
        NSLayoutConstraint.activate([
            headerRow.leadingAnchor.constraint(equalTo: headerBar.leadingAnchor, constant: 14),
            headerRow.trailingAnchor.constraint(equalTo: headerBar.trailingAnchor, constant: -14),
            headerRow.topAnchor.constraint(equalTo: headerBar.topAnchor, constant: 6),
            headerRow.bottomAnchor.constraint(equalTo: headerBar.bottomAnchor, constant: -10),
        ])

        let sep = UIView()
        sep.backgroundColor = RXNativeColor.hairline.withAlphaComponent(0.32)
        sep.translatesAutoresizingMaskIntoConstraints = false

        setupEmptyQuickActions()
        emptyScroll.translatesAutoresizingMaskIntoConstraints = false
        emptyScroll.contentInsetAdjustmentBehavior = .never
        emptyScroll.setContentHuggingPriority(.fittingSizeLevel, for: .vertical)
        emptyScroll.setContentCompressionResistancePriority(.fittingSizeLevel, for: .vertical)
        transcriptContainer.translatesAutoresizingMaskIntoConstraints = false
        transcriptContainer.setContentHuggingPriority(.fittingSizeLevel, for: .vertical)
        transcriptContainer.setContentCompressionResistancePriority(.fittingSizeLevel, for: .vertical)
        liveStrip.isHidden = true
        liveStrip.translatesAutoresizingMaskIntoConstraints = false
        composerContainer.translatesAutoresizingMaskIntoConstraints = false
        composerContainer.setContentHuggingPriority(.required, for: .vertical)
        composerContainer.setContentCompressionResistancePriority(.required, for: .vertical)

        let bottomStack = UIStackView(arrangedSubviews: [liveStrip, composerContainer])
        bottomStack.axis = .vertical
        bottomStack.spacing = 0
        bottomStack.translatesAutoresizingMaskIntoConstraints = false
        bottomStack.setContentHuggingPriority(.required, for: .vertical)
        bottomStack.setContentCompressionResistancePriority(.required, for: .vertical)

        // Pin headerBar and liveStrip down at priority 900 (below the 999–1000
        // vertical compression resistance of their labels and buttons) so they
        // always beat emptyScroll / transcriptContainer (priority 50) and hug
        // their own intrinsic height instead of stretching across the sheet.
        // Previously priority 200 lost to UIHostingController's default 250.
        let headerHug = headerBar.heightAnchor.constraint(equalToConstant: 0)
        headerHug.priority = UILayoutPriority(900)
        let liveHug = liveStrip.heightAnchor.constraint(equalToConstant: 0)
        liveHug.priority = UILayoutPriority(900)

        readyContainer.addSubview(headerBar)
        readyContainer.addSubview(sep)
        readyContainer.addSubview(emptyScroll)
        readyContainer.addSubview(transcriptContainer)
        readyContainer.addSubview(bottomStack)

        NSLayoutConstraint.activate([
            headerBar.leadingAnchor.constraint(equalTo: readyContainer.leadingAnchor),
            headerBar.trailingAnchor.constraint(equalTo: readyContainer.trailingAnchor),
            headerBar.topAnchor.constraint(equalTo: readyContainer.topAnchor),
            headerHug,

            sep.leadingAnchor.constraint(equalTo: readyContainer.leadingAnchor),
            sep.trailingAnchor.constraint(equalTo: readyContainer.trailingAnchor),
            sep.topAnchor.constraint(equalTo: headerBar.bottomAnchor),
            sep.heightAnchor.constraint(equalToConstant: 0.5),

            emptyScroll.leadingAnchor.constraint(equalTo: readyContainer.leadingAnchor),
            emptyScroll.trailingAnchor.constraint(equalTo: readyContainer.trailingAnchor),
            emptyScroll.topAnchor.constraint(equalTo: sep.bottomAnchor),
            emptyScroll.bottomAnchor.constraint(equalTo: bottomStack.topAnchor),

            transcriptContainer.leadingAnchor.constraint(equalTo: readyContainer.leadingAnchor),
            transcriptContainer.trailingAnchor.constraint(equalTo: readyContainer.trailingAnchor),
            transcriptContainer.topAnchor.constraint(equalTo: sep.bottomAnchor),
            transcriptContainer.bottomAnchor.constraint(equalTo: bottomStack.topAnchor),

            bottomStack.leadingAnchor.constraint(equalTo: readyContainer.leadingAnchor),
            bottomStack.trailingAnchor.constraint(equalTo: readyContainer.trailingAnchor),
            bottomStack.bottomAnchor.constraint(equalTo: readyContainer.bottomAnchor),
            liveHug,
        ])

        refreshToggles()
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (vc: TerminalAICopilotViewController, _) in
            vc.refreshToggles()
        }
        mountHostedViews()
    }

    private func refreshToggles(animated: Bool = false) {
        let apply = {
            self.applyToggleStyle(self.sshOpsBtn, title: String(localized: "SSH Ops"), icon: "list.bullet.indent", on: self.assistant.inlineActivityStepsEnabled)
            self.applyToggleStyle(self.screenCtxBtn, title: String(localized: "Screen Context"), icon: "text.viewfinder", on: self.autoAttachScreenContext)
        }
        if animated {
            UIView.transition(with: sshOpsBtn, duration: 0.18, options: [.transitionCrossDissolve, .allowUserInteraction]) {
                self.applyToggleStyle(self.sshOpsBtn, title: String(localized: "SSH Ops"), icon: "list.bullet.indent", on: self.assistant.inlineActivityStepsEnabled)
            }
            UIView.transition(with: screenCtxBtn, duration: 0.18, options: [.transitionCrossDissolve, .allowUserInteraction]) {
                self.applyToggleStyle(self.screenCtxBtn, title: String(localized: "Screen Context"), icon: "text.viewfinder", on: self.autoAttachScreenContext)
            }
        } else {
            apply()
        }
    }

    private func applyToggleStyle(_ btn: UIButton, title: String, icon: String, on: Bool) {
        let isDark = traitCollection.userInterfaceStyle == .dark
        let accent = RXNativeColor.accent.resolvedColor(with: traitCollection)
        var cfg: UIButton.Configuration
        if #available(iOS 26.0, *) {
            cfg = on ? .prominentGlass() : .glass()
        } else {
            cfg = on ? .filled() : .tinted()
        }
        cfg.title = title
        cfg.image = UIImage(systemName: icon, withConfiguration: UIImage.SymbolConfiguration(pointSize: 11, weight: .semibold))
        cfg.imagePadding = 5
        cfg.buttonSize = .small
        cfg.cornerStyle = .capsule
        cfg.contentInsets = NSDirectionalEdgeInsets(top: 7, leading: 11, bottom: 7, trailing: 12)
        cfg.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var out = incoming
            out.font = .systemFont(ofSize: 12, weight: .semibold)
            return out
        }
        if on {
            cfg.baseBackgroundColor = accent.withAlphaComponent(isDark ? 0.42 : 0.18)
            cfg.baseForegroundColor = isDark ? .white : accent
            btn.tintColor = accent
        } else {
            if #available(iOS 26.0, *) {
                cfg.baseBackgroundColor = nil
            } else {
                cfg.baseBackgroundColor = .tertiarySystemFill
            }
            cfg.baseForegroundColor = .secondaryLabel
            btn.tintColor = nil
        }
        btn.configuration = cfg
    }

    private func setupEmptyQuickActions() {
        emptyScroll.applySoftTopEdgeEffect()
        emptyScroll.alwaysBounceVertical = true
        let stack = UIStackView()
        stack.axis = .vertical
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        emptyScroll.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: emptyScroll.frameLayoutGuide.leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: emptyScroll.frameLayoutGuide.trailingAnchor, constant: -16),
            stack.topAnchor.constraint(equalTo: emptyScroll.contentLayoutGuide.topAnchor, constant: 16),
            stack.bottomAnchor.constraint(equalTo: emptyScroll.contentLayoutGuide.bottomAnchor, constant: -16),
        ])

        let lead = UILabel()
        lead.text = String(localized: "Ask AI to diagnose terminal output or generate SSH commands to inject directly.")
        lead.font = .preferredFont(forTextStyle: .subheadline)
        lead.textColor = UIColor.label.withAlphaComponent(0.76)
        lead.numberOfLines = 0
        stack.addArrangedSubview(lead)

        let chipsContainer = RXGlassContainerView(spacing: 10)
        chipsContainer.translatesAutoresizingMaskIntoConstraints = false
        let chipsStack = UIStackView()
        chipsStack.axis = .vertical
        chipsStack.spacing = 10
        chipsStack.translatesAutoresizingMaskIntoConstraints = false
        chipsContainer.contentView.addSubview(chipsStack)
        NSLayoutConstraint.activate([
            chipsStack.leadingAnchor.constraint(equalTo: chipsContainer.contentView.leadingAnchor),
            chipsStack.trailingAnchor.constraint(equalTo: chipsContainer.contentView.trailingAnchor),
            chipsStack.topAnchor.constraint(equalTo: chipsContainer.contentView.topAnchor),
            chipsStack.bottomAnchor.constraint(equalTo: chipsContainer.contentView.bottomAnchor),
        ])

        chipsStack.addArrangedSubview(makeQuickChip(
            title: String(localized: "Explain Current Screen & Errors"),
            icon: "stethoscope",
            prompt: String(localized: "Analyze the current SSH terminal screen output, explain any errors or warnings, and give me the exact fix commands.")
        ))
        chipsStack.addArrangedSubview(makeQuickChip(
            title: String(localized: "Inspect Running Services & Ports"),
            icon: "network",
            prompt: String(localized: "Give me a concise shell command to inspect listening ports and failed systemd services on this server.")
        ))
        chipsStack.addArrangedSubview(makeQuickChip(
            title: String(localized: "Check Disk & Memory Pressure"),
            icon: "internaldrive",
            prompt: String(localized: "Help me inspect disk usage, large log directories, and top memory processes on this server.")
        ))
        stack.addArrangedSubview(chipsContainer)
    }

    private func makeQuickChip(title: String, icon: String, prompt: String) -> UIControl {
        let control = CopilotSuggestionCard()
        let glass = RXGlassSurfaceView(style: .regular, cornerRadius: 16, interactive: true)
        glass.isUserInteractionEnabled = false
        glass.translatesAutoresizingMaskIntoConstraints = false
        control.addSubview(glass)

        let img = UIImageView(image: UIImage(systemName: icon, withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .semibold)))
        img.tintColor = RXNativeColor.accent
        img.contentMode = .scaleAspectFit
        img.widthAnchor.constraint(equalToConstant: 22).isActive = true
        let lbl = UILabel()
        lbl.text = title
        lbl.font = .systemFont(ofSize: UIFont.preferredFont(forTextStyle: .subheadline).pointSize, weight: .medium)
        lbl.textColor = .label
        lbl.numberOfLines = 0
        let arrow = UIImageView(image: UIImage(systemName: "arrow.up.right", withConfiguration: UIImage.SymbolConfiguration(pointSize: 12, weight: .semibold)))
        arrow.tintColor = .secondaryLabel
        arrow.contentMode = .scaleAspectFit
        arrow.setContentHuggingPriority(.required, for: .horizontal)
        arrow.setContentCompressionResistancePriority(.required, for: .horizontal)
        let row = UIStackView(arrangedSubviews: [img, lbl, arrow])
        row.axis = .horizontal
        row.alignment = .center
        row.spacing = 12
        row.isUserInteractionEnabled = false
        row.translatesAutoresizingMaskIntoConstraints = false
        glass.contentView.addSubview(row)

        NSLayoutConstraint.activate([
            glass.leadingAnchor.constraint(equalTo: control.leadingAnchor),
            glass.trailingAnchor.constraint(equalTo: control.trailingAnchor),
            glass.topAnchor.constraint(equalTo: control.topAnchor),
            glass.bottomAnchor.constraint(equalTo: control.bottomAnchor),

            row.leadingAnchor.constraint(equalTo: glass.contentView.leadingAnchor, constant: 14),
            row.trailingAnchor.constraint(equalTo: glass.contentView.trailingAnchor, constant: -14),
            row.topAnchor.constraint(equalTo: glass.contentView.topAnchor, constant: 13),
            row.bottomAnchor.constraint(equalTo: glass.contentView.bottomAnchor, constant: -13),
        ])
        control.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            let attached = self.draft.pendingAttachments
            self.draft.pendingAttachments = []
            self.sendPrompt(prompt, explicitAttachments: attached)
        }, for: .touchUpInside)
        return control
    }

    private func mountHostedViews() {
        let currentSession = session
        let currentID = currentSession.conversationID
        mountedConversationID = currentID

        let transcriptRoot = AnyView(
            CopilotTranscriptHost(
                assistant: assistant,
                session: currentSession,
                defaultExpand: assistant.inlineActivityStepsEnabled,
                onInsert: { [weak self] cmd in
                    self?.onInject(cmd, false)
                    HapticsPreference.impact()
                    self?.flashToast(String(localized: "Inserted into terminal"))
                },
                onRun: { [weak self] cmd in
                    self?.onInject(cmd, true)
                    HapticsPreference.impact()
                    self?.flashToast(String(localized: "Executed in SSH terminal"))
                    self?.onClose()
                },
                onSaveSnippet: { [weak self] code, language in
                    self?.saveSnippet(code: code, language: language)
                },
                onRefill: { [weak self] text, atts in
                    self?.draft.inputText = text
                    self?.draft.pendingAttachments = atts
                }
            )
            .id(currentID)
            .tamioAssistantTheme()
        )
        if let transcriptHost {
            transcriptHost.rootView = transcriptRoot
        } else {
            let hc = UIHostingController(rootView: transcriptRoot)
            hc.view.backgroundColor = .clear
            hc.sizingOptions = []
            hc.view.setContentHuggingPriority(.fittingSizeLevel, for: .vertical)
            hc.view.setContentCompressionResistancePriority(.fittingSizeLevel, for: .vertical)
            embed(hc, in: transcriptContainer)
            transcriptHost = hc
        }

        let composerRoot = AnyView(
            CopilotComposerHost(
                assistant: assistant,
                session: currentSession,
                draft: draft,
                onAttachSnapshot: { [weak self] in
                    guard let self else { return }
                    Task { @MainActor in
                        if let snap = await self.captureTerminalSnapshotAsync() {
                            self.draft.pendingAttachments.append(snap)
                        } else {
                            self.flashToast(String(localized: "Terminal screen is empty"))
                        }
                    }
                },
                onSend: { [weak self] text, atts in
                    self?.sendPrompt(text, explicitAttachments: atts)
                }
            )
            .id(currentID)
            .tamioAssistantTheme()
        )
        if let composerHost {
            composerHost.rootView = composerRoot
        } else {
            let hc = UIHostingController(rootView: composerRoot)
            hc.view.backgroundColor = .clear
            hc.sizingOptions = .intrinsicContentSize
            hc.view.setContentHuggingPriority(.required, for: .vertical)
            hc.view.setContentCompressionResistancePriority(.required, for: .vertical)
            embed(hc, in: composerContainer)
            composerHost = hc
        }
    }

    private func embed(_ child: UIViewController, in container: UIView) {
        addChild(child)
        child.view.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(child.view)
        NSLayoutConstraint.activate([
            child.view.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            child.view.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            child.view.topAnchor.constraint(equalTo: container.topAnchor),
            child.view.bottomAnchor.constraint(equalTo: container.bottomAnchor),
        ])
        child.didMove(toParent: self)
    }

    private func setupToast() {
        toastLabel.font = .systemFont(ofSize: 12, weight: .semibold)
        toastLabel.textColor = .white
        toastLabel.backgroundColor = .tintColor
        toastLabel.textAlignment = .center
        toastLabel.layer.cornerRadius = 14
        toastLabel.layer.masksToBounds = true
        toastLabel.alpha = 0
        toastLabel.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(toastLabel)
        NSLayoutConstraint.activate([
            toastLabel.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            toastLabel.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 8),
            toastLabel.heightAnchor.constraint(equalToConstant: 28),
        ])
    }

    private func startStateObserver() {
        refreshTask?.cancel()
        refreshTask = Task { @MainActor [weak self] in
            while let self, !Task.isCancelled {
                self.syncState()
                try? await Task.sleep(for: .milliseconds(220))
            }
        }
    }

    private func syncState() {
        let ready = assistant.isReadyToChat
        notReadyView.isHidden = ready
        readyContainer.isHidden = !ready
        guard ready else { return }
        if mountedConversationID != session.conversationID {
            mountHostedViews()
        }
        let content = hasContent
        emptyScroll.isHidden = content
        transcriptContainer.isHidden = !content

        if !session.approvalGate.hasPendingRequest, let op = session.activeSSHOperation {
            liveStrip.configure(host: op.hosts.first, command: op.command)
            liveStrip.isHidden = false
        } else {
            liveStrip.isHidden = true
        }
    }

    private func captureTerminalSnapshotAsync() async -> AssistantAttachment? {
        let term = terminal
        let title = terminalTitle
        let transcript = await Task.detached(priority: .userInitiated) {
            term.readTranscript().trimmingCharacters(in: .whitespacesAndNewlines)
        }.value
        let screen: String = !transcript.isEmpty ? transcript : (term.readViewportText() ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !screen.isEmpty else { return nil }
        let (attachment, redactionCount) = await Task.detached(priority: .userInitiated) {
            let tail = String(screen.suffix(24000))
            let redacted = SecretRedactor.redactIfEnabled(tail)
            let lineCount = redacted.text.components(separatedBy: .newlines).count
            let subtitle = redacted.didRedact
                ? String(localized: "\(lineCount) lines · redacted \(redacted.redactionCount)")
                : String(localized: "\(lineCount) lines")
            return (AssistantAttachment(kind: .terminalSnapshot, name: title, textContent: redacted.text, subtitle: subtitle), redacted.redactionCount)
        }.value
        if redactionCount > 0 {
            flashToast(String(localized: "Redacted \(redactionCount) secret(s) from terminal context"))
        }
        return attachment
    }

    private func sendPrompt(_ raw: String, explicitAttachments: [AssistantAttachment]) {
        if autoAttachScreenContext, !explicitAttachments.contains(where: { $0.kind == .terminalSnapshot }) {
            Task { @MainActor in
                var attachments = explicitAttachments
                if let snap = await self.captureTerminalSnapshotAsync() { attachments.append(snap) }
                self.session.send(raw, attachments: attachments)
                self.syncState()
            }
            return
        }
        session.send(raw, attachments: explicitAttachments)
        syncState()
    }

    private func saveSnippet(code: String, language: String?) {
        let firstLine = code.components(separatedBy: .newlines).first(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }) ?? "SSH Snippet"
        var snippet = RDSnippet()
        snippet.name = String(firstLine.trimmingCharacters(in: .whitespaces).prefix(48))
        snippet.group = "AI Copilot"
        snippet.code = code
        if let language, !language.isEmpty { snippet.comment = "Saved from SSH AI Copilot (\(language))" }
        TamioStore.shared.snippetGroup.insert(snippet)
        HapticsPreference.impact()
        flashToast(String(localized: "Saved to Snippets"))
    }

    private func flashToast(_ message: String) {
        toastTask?.cancel()
        toastLabel.text = "   \(message)   "
        UIView.animate(withDuration: 0.2) { self.toastLabel.alpha = 1 }
        toastTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(1.6))
            guard !Task.isCancelled, let self else { return }
            UIView.animate(withDuration: 0.2) { self.toastLabel.alpha = 0 }
        }
    }

    @objc private func onDone() { onClose() }
}

private struct CopilotTranscriptHost: View {
    let assistant: ServerAssistant
    let session: ConversationSession
    let defaultExpand: Bool
    let onInsert: @MainActor @Sendable (String) -> Void
    let onRun: @MainActor @Sendable (String) -> Void
    let onSaveSnippet: @MainActor @Sendable (String, String?) -> Void
    let onRefill: @MainActor @Sendable (String, [AssistantAttachment]) -> Void
    @Namespace private var zoomNamespace

    var body: some View {
        AssistantTranscriptView(
            assistant: assistant,
            session: session,
            compact: true,
            zoomNamespace: zoomNamespace,
            maxReadingWidth: nil,
            horizontalPadding: 14,
            bottomPadding: 16,
            defaultExpandSSHOperations: defaultExpand,
            codeActions: AssistantMarkdownCodeActions(
                onInsertShellCommand: onInsert,
                onRunShellCommand: onRun,
                onSaveSnippet: onSaveSnippet
            ),
            onRefillComposer: onRefill
        )
    }
}

private struct CopilotComposerHost: View {
    let assistant: ServerAssistant
    let session: ConversationSession
    @ObservedObject var draft: CopilotDraftState
    let onAttachSnapshot: @MainActor @Sendable () -> Void
    let onSend: @MainActor @Sendable (String, [AssistantAttachment]) -> Void
    @Namespace private var zoomNamespace

    var body: some View {
        UnifiedComposerView(
            assistant: assistant,
            session: session,
            text: $draft.inputText,
            attachments: $draft.pendingAttachments,
            placeholder: String(localized: "Ask AI or generate SSH command…"),
            compact: true,
            onAttachTerminalSnapshot: onAttachSnapshot,
            zoomNamespace: zoomNamespace,
            onSend: onSend
        )
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }
}

@MainActor
private final class MobileLiveSSHOperationStripUIView: UIView {
    private let pulseRing = UIView()
    private let dot = UIView()
    private let hostLabel = UILabel()
    private let commandLabel = UILabel()

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = RXNativeColor.accent.withAlphaComponent(0.08)

        let dotWrap = UIView()
        dotWrap.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([dotWrap.widthAnchor.constraint(equalToConstant: 14), dotWrap.heightAnchor.constraint(equalToConstant: 14)])
        pulseRing.backgroundColor = RXNativeColor.accent.withAlphaComponent(0.28)
        pulseRing.layer.cornerRadius = 7
        pulseRing.frame = CGRect(x: 0, y: 0, width: 14, height: 14)
        dot.backgroundColor = RXNativeColor.accent
        dot.layer.cornerRadius = 3.5
        dot.frame = CGRect(x: 3.5, y: 3.5, width: 7, height: 7)
        dotWrap.addSubview(pulseRing)
        dotWrap.addSubview(dot)

        let caption = UILabel()
        caption.text = String(localized: "Running on SSH")
        caption.font = .systemFont(ofSize: 11, weight: .semibold)
        caption.textColor = RXNativeColor.accent
        caption.setContentHuggingPriority(.required, for: .vertical)
        caption.setContentCompressionResistancePriority(UILayoutPriority(999), for: .vertical)

        hostLabel.font = .monospacedSystemFont(ofSize: 10.5, weight: .medium)
        hostLabel.textColor = .secondaryLabel
        hostLabel.setContentHuggingPriority(.required, for: .vertical)
        hostLabel.setContentCompressionResistancePriority(UILayoutPriority(999), for: .vertical)

        let titleRow = UIStackView(arrangedSubviews: [caption, hostLabel, UIView()])
        titleRow.axis = .horizontal
        titleRow.alignment = .center
        titleRow.spacing = 5

        commandLabel.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        commandLabel.textColor = .label
        commandLabel.numberOfLines = 3
        commandLabel.setContentHuggingPriority(.required, for: .vertical)
        commandLabel.setContentCompressionResistancePriority(UILayoutPriority(999), for: .vertical)

        let textStack = UIStackView(arrangedSubviews: [titleRow, commandLabel])
        textStack.axis = .vertical
        textStack.spacing = 2

        let row = UIStackView(arrangedSubviews: [dotWrap, textStack])
        row.axis = .horizontal
        row.alignment = .top
        row.spacing = 8
        row.translatesAutoresizingMaskIntoConstraints = false

        let hair = UIView()
        hair.backgroundColor = RXNativeColor.hairline
        hair.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        addSubview(hair)

        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            row.topAnchor.constraint(equalTo: topAnchor, constant: 8),
            row.bottomAnchor.constraint(equalTo: hair.topAnchor, constant: -8),
            hair.leadingAnchor.constraint(equalTo: leadingAnchor),
            hair.trailingAnchor.constraint(equalTo: trailingAnchor),
            hair.bottomAnchor.constraint(equalTo: bottomAnchor),
            hair.heightAnchor.constraint(equalToConstant: 1.0 / UIScreen.main.scale),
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

    func configure(host: String?, command: String?) {
        hostLabel.text = host
        hostLabel.isHidden = (host ?? "").isEmpty
        if let command, !command.isEmpty {
            commandLabel.text = "$ \(command)"
            commandLabel.isHidden = false
        } else {
            commandLabel.isHidden = true
        }
    }
}

private final class CopilotSuggestionCard: UIControl {
    override var isHighlighted: Bool {
        didSet {
            UIView.animate(
                withDuration: isHighlighted ? 0.10 : 0.24,
                delay: 0,
                usingSpringWithDamping: 0.78,
                initialSpringVelocity: 0.4,
                options: [.allowUserInteraction]
            ) {
                self.transform = self.isHighlighted ? CGAffineTransform(scaleX: 0.982, y: 0.982) : .identity
                self.alpha = self.isHighlighted ? 0.86 : 1.0
            }
        }
    }
}
