//
//  StatusItem.swift
//  Tamio (macOS)
//
//  Created by Lakr Aream on 2022/3/1.
//
//  The menu bar extra per server: the run cat (frame rate follows CPU load, crash
//  frame when unreachable) and a popover with a pure AppKit header (`Redactable`
//  name, hostname/OS/uptime subtitle, Terminal/Files/Monitor/Close buttons) over
//  the server's live monitor cards.
//

import AppKit
import Combine
import MachineStatus
import MachineStatusView
import SwiftUI
import TamioDesign
import TamioModule

/// One server's menu bar item: its model, and the owner of the popover's content.
@MainActor
class MenubarStatusItem: NSObject, Identifiable {
    nonisolated let id: UUID = .init()
    nonisolated var key: String { id.uuidString }

    let machine: RDMachine
    let identity: RDIdentity?
    let session: MonitorSession
    let item: MacStatusItem

    var cancellables = Set<AnyCancellable>()

    static let frames = (0 ... 4).map { "cat_frame_\($0)" }
    static let crashFrame = "cat_frame_crash"

    init(machine: RDMachine, identity: RDIdentity?, session: MonitorSession? = nil) {
        self.machine = machine
        self.identity = identity
        self.session = session ?? MonitorSession(machine: machine, identity: identity, detailed: false)
        var toggle: (() -> Void)?
        item = MacStatusItem(
            toolTip: machine.name,
            frames: Self.frames.compactMap { NSImage(named: $0) },
            idleFrame: NSImage(named: Self.crashFrame)
        ) { toggle?() }
        super.init()
        toggle = { [weak self] in self?.togglePopover() }
        item.onOpenApp = { Mac.openApp?() }
        item.onNewLocalTerminal = {
            Mac.openApp?()
            AppRouter.shared.openLocalTerminal()
        }
        observeSession()
    }

    deinit {
        debugPrint("\(self) \(#function)")
    }

    enum CatSpeed: TimeInterval {
        case light = 0.05
        case fast = 0.1
        case run = 0.25
        case walk = 0.5
        case hang = 1
        case broken = -1
    }

    func togglePopover() {
        if item.popover == nil {
            item.setContent(popoverContent, width: MenubarPopoverView.width)
        }
        item.toggle()
    }

    var popoverContent: some View {
        MenubarPopoverView(session: session) { [weak self] in
            self?.closeThisItem()
        } dismiss: { [weak self] in
            self?.item.close()
        }
        .environmentObject(TamioStore.shared)
        .environment(\.rxControlsAtRest, true)
    }

    func closeThisItem() {
        item.remove()
        session.shutdown()
        cancellables.removeAll()
        MenubarTool.shared.remove(menubarItem: id)
    }
}

/// Thin bridge keeping `MacStatusItem.setContent(_:width:)` compatible while
/// rendering the popover shell & header in pure AppKit.
struct MenubarPopoverView: View {
    let session: MonitorSession
    let remove: () -> Void
    let dismiss: () -> Void

    static let width: CGFloat = 408

    var body: some View {
        MenubarPopoverBridge(session: session, remove: remove, dismiss: dismiss)
            .frame(width: Self.width, height: 616)
    }
}

private struct MenubarPopoverBridge: NSViewControllerRepresentable {
    let session: MonitorSession
    let remove: () -> Void
    let dismiss: () -> Void

    func makeNSViewController(context _: Context) -> MenubarPopoverVC {
        MenubarPopoverVC(session: session, onRemove: remove, onDismiss: dismiss)
    }

    func updateNSViewController(_ vc: MenubarPopoverVC, context _: Context) {
        vc.onRemove = remove
        vc.onDismiss = dismiss
    }
}

@MainActor
private final class MenubarPopoverVC: NSViewController {
    private let session: MonitorSession
    private let store = TamioStore.shared
    private var cancellables = Set<AnyCancellable>()
    private var showingConnected = false

    var onRemove: () -> Void
    var onDismiss: () -> Void

    private let nameLabel = NSTextField(labelWithString: "")
    private let factsLabel = NSTextField(labelWithString: "")
    private let cardsContainer = NSView()
    private var cardsScroll: NSScrollView?

    init(session: MonitorSession, onRemove: @escaping () -> Void, onDismiss: @escaping () -> Void) {
        self.session = session
        self.onRemove = onRemove
        self.onDismiss = onDismiss
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    override func loadView() {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: MenubarPopoverView.width, height: 616))
        root.wantsLayer = true
        root.layer?.backgroundColor = RXNativeColor.window.cgColor
        view = root
        setupUI()
        bind()
        updateHeader()
        updateCardsHost(force: true)
    }

    private func setupUI() {
        nameLabel.font = RXNativeFont.bodyStrong
        nameLabel.textColor = RXNativeColor.ink
        nameLabel.lineBreakMode = .byTruncatingTail
        nameLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        nameLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)

        factsLabel.font = RXNativeFont.help
        factsLabel.textColor = RXNativeColor.inkSecondary
        factsLabel.maximumNumberOfLines = 2
        factsLabel.lineBreakMode = .byWordWrapping
        factsLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        factsLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let titles = NSStackView(views: [nameLabel, factsLabel])
        titles.orientation = .vertical
        titles.alignment = .leading
        titles.spacing = 2
        titles.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        titles.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let termBtn = makeIconBtn(ServerTool.terminal.systemImage, help: String(localized: "Open Terminal"), action: #selector(openTerminal))
        let filesBtn = makeIconBtn(ServerTool.files.systemImage, help: String(localized: "Open Files"), action: #selector(openFiles))
        let monBtn = makeIconBtn(ServerTool.monitor.systemImage, help: String(localized: "Open Monitor"), action: #selector(openMonitor))
        let sep = RXNativeHairlineView()
        sep.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([sep.widthAnchor.constraint(equalToConstant: 1), sep.heightAnchor.constraint(equalToConstant: 16)])
        let closeBtn = makeIconBtn("xmark", help: String(localized: "Remove from Menu Bar"), action: #selector(handleRemove))

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let header = NSStackView(views: [titles, spacer, termBtn, filesBtn, monBtn, sep, closeBtn])
        header.orientation = .horizontal
        header.alignment = .centerY
        header.spacing = RX.Space.s2
        header.translatesAutoresizingMaskIntoConstraints = false
        nameLabel.widthAnchor.constraint(lessThanOrEqualTo: titles.widthAnchor).isActive = true
        factsLabel.widthAnchor.constraint(lessThanOrEqualTo: titles.widthAnchor).isActive = true

        let hairline = RXNativeHairlineView()
        hairline.translatesAutoresizingMaskIntoConstraints = false

        cardsContainer.translatesAutoresizingMaskIntoConstraints = false

        view.addSubview(header)
        view.addSubview(hairline)
        view.addSubview(cardsContainer)

        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: view.topAnchor, constant: RX.Space.s3),
            header.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: RX.Space.s4),
            header.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -RX.Space.s4),

            hairline.topAnchor.constraint(equalTo: header.bottomAnchor, constant: RX.Space.s3),
            hairline.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            hairline.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            hairline.heightAnchor.constraint(equalToConstant: 1),

            cardsContainer.topAnchor.constraint(equalTo: hairline.bottomAnchor),
            cardsContainer.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            cardsContainer.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            cardsContainer.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
    }

    private func makeIconBtn(_ symbol: String, help: String, action: Selector) -> NSButton {
        let btn = NSButton(image: NSImage(systemSymbolName: symbol, accessibilityDescription: help) ?? NSImage(), target: self, action: action)
        btn.isBordered = false
        btn.contentTintColor = RXNativeColor.inkSecondary
        btn.toolTip = help
        btn.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([btn.widthAnchor.constraint(equalToConstant: 24), btn.heightAnchor.constraint(equalToConstant: 24)])
        return btn
    }

    private func bind() {
        session.$lastUpdate
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.updateHeader()
                self?.updateCardsHost(force: false)
            }
            .store(in: &cancellables)
        session.$phase
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.updateHeader()
                self?.updateCardsHost(force: false)
            }
            .store(in: &cancellables)
        let trackedID = session.machine.id
        store.$machineRedacted
            .removeDuplicates()
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.updateHeader()
            }
            .store(in: &cancellables)
        store.$machineGroup
            .map { $0[trackedID].name }
            .removeDuplicates()
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.updateHeader()
            }
            .store(in: &cancellables)
    }

    private func updateHeader() {
        nameLabel.stringValue = store.machineRedacted == .all ? "••••••" : session.machine.name
        let system = session.status.system
        let hostname = system.hostname == session.machine.name ? "" : system.hostname
        let facts = [
            hostname,
            system.releaseName,
            system.uptimeSec > 0 ? String(localized: "up \(RXFormat.duration(system.uptimeSec))") : "",
        ].filter { !$0.isEmpty }
        factsLabel.stringValue = facts.joined(separator: " · ")
        factsLabel.isHidden = facts.isEmpty
    }

    private func updateCardsHost(force: Bool) {
        let connected = session.phase == .connected && session.status.hasData
        guard force || connected != showingConnected else { return }
        showingConnected = connected
        cardsContainer.subviews.forEach { $0.removeFromSuperview() }
        cardsScroll = nil

        if connected {
            let scroll = NSScrollView()
            scroll.drawsBackground = false
            scroll.hasVerticalScroller = true
            scroll.autohidesScrollers = true
            scroll.borderType = .noBorder
            scroll.translatesAutoresizingMaskIntoConstraints = false

            let doc = PopoverFlippedView()
            doc.translatesAutoresizingMaskIntoConstraints = false
            let tpRow = NSStackView(views: [
                ThroughputCardNSView(session: session, direction: .receive, height: 146),
                ThroughputCardNSView(session: session, direction: .transmit, height: 146),
            ])
            tpRow.orientation = .horizontal
            tpRow.distribution = .fillEqually
            tpRow.spacing = RX.Space.s3

            let stack = NSStackView()
            stack.orientation = .vertical
            stack.alignment = .leading
            stack.spacing = RX.Space.s3
            stack.translatesAutoresizingMaskIntoConstraints = false
            let cards: [NSView] = [
                SystemCardNSView(session: session),
                ProcessorCardNSView(session: session),
                MemoryCardNSView(session: session),
                tpRow,
                NetworkCardNSView(session: session, initialLimit: 4),
                DiskCardNSView(session: session, limit: 4),
                GraphicsCardNSView(session: session),
            ]
            for card in cards {
                stack.addArrangedSubview(card)
                card.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
            }
            doc.addSubview(stack)
            scroll.documentView = doc
            cardsContainer.addSubview(scroll)
            NSLayoutConstraint.activate([
                scroll.topAnchor.constraint(equalTo: cardsContainer.topAnchor),
                scroll.leadingAnchor.constraint(equalTo: cardsContainer.leadingAnchor),
                scroll.trailingAnchor.constraint(equalTo: cardsContainer.trailingAnchor),
                scroll.bottomAnchor.constraint(equalTo: cardsContainer.bottomAnchor),

                doc.topAnchor.constraint(equalTo: scroll.contentView.topAnchor),
                doc.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor),
                doc.trailingAnchor.constraint(equalTo: scroll.contentView.trailingAnchor),
                doc.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),

                stack.topAnchor.constraint(equalTo: doc.topAnchor, constant: RX.Space.s3),
                stack.leadingAnchor.constraint(equalTo: doc.leadingAnchor, constant: RX.Space.s3),
                stack.trailingAnchor.constraint(equalTo: doc.trailingAnchor, constant: -RX.Space.s3),
                stack.bottomAnchor.constraint(equalTo: doc.bottomAnchor, constant: -RX.Space.s3),
            ])
            cardsScroll = scroll
        } else {
            let placeholder = MonitorPlaceholderNSView(session: session)
            placeholder.translatesAutoresizingMaskIntoConstraints = false
            cardsContainer.addSubview(placeholder)
            NSLayoutConstraint.activate([
                placeholder.leadingAnchor.constraint(equalTo: cardsContainer.leadingAnchor, constant: RX.Space.s3),
                placeholder.trailingAnchor.constraint(equalTo: cardsContainer.trailingAnchor, constant: -RX.Space.s3),
                placeholder.centerYAnchor.constraint(equalTo: cardsContainer.centerYAnchor),
            ])
        }
    }

    @objc private func openTerminal() { showTool(.terminal) }
    @objc private func openFiles() { showTool(.files) }
    @objc private func openMonitor() { showTool(.monitor) }
    @objc private func handleRemove() { onRemove() }

    private func showTool(_ tool: ServerTool) {
        onDismiss()
        MainWindow.show()
        tool.show(session.machine.id)
    }
}

private final class PopoverFlippedView: NSView {
    override var isFlipped: Bool { true }
}
