//
//  MCPView.swift
//  Tamio (macOS)
//
//  Dedicated sidebar tab for Tamio's MCP server, redesigned as an agent-first
//  command center in pure AppKit:
//  - Install: live hero status card with pulsing indicator, animated metric
//    tiles (tools, clients, skills, trusted), inline MCP switch, copyable
//    Unix socket (0600) & quick-copy actions, one-click client grid front and
//    center, compact skill cards, and a concise capabilities reference below.
//  - Tools: interactive tool explorer with Mail-style risk filter pills,
//    live search, animated count, and one-click tool-name copy.
//  - Access: policy summary metrics, safety/approval guardrails, and per-server
//    access controls with status dots and bulk actions.
//  - Activity: compact summary header above the shared AgentActivityViewController.
//

import AppKit
import Combine
import QuartzCore
import SwiftUI
import TamioDesign
import TamioModule

struct MCPView: View {
    enum Section: String, CaseIterable {
        case install
        case tools
        case access
        case activity
    }

    @State private var section: Section = .install
    @State private var isTestingHandshake = false
    @State private var handshakeRequest = 0

    var body: some View {
        PageScaffold(
            scrolls: false,
            fullBleedContent: true,
            primary: ToolbarAction(
                isTestingHandshake ? "Testing…" : "Test Connection",
                systemImage: "bolt.horizontal.circle",
                primary: true
            ) {
                handshakeRequest &+= 1
            }
        ) {
            AlignedWithContent(margin: RX.Space.s6) {
                RXTabs([
                    .init(Section.install, Text("Install")),
                    .init(Section.tools, Text("Tools")),
                    .init(Section.access, Text("Access")),
                    .init(Section.activity, Text("Activity")),
                ], selection: section) { section = $0 }
            }
        } trailing: {} header: {
            PageTitle("MCP")
        } content: {
            MCPContentBridge(
                section: section,
                handshakeRequest: handshakeRequest,
                onTestingChange: { testing in
                    if isTestingHandshake != testing { isTestingHandshake = testing }
                }
            )
        }
    }
}

private struct MCPContentBridge: NSViewControllerRepresentable {
    let section: MCPView.Section
    let handshakeRequest: Int
    let onTestingChange: (Bool) -> Void

    func makeNSViewController(context _: Context) -> MCPContentViewController {
        let vc = MCPContentViewController()
        vc.onTestingChange = onTestingChange
        vc.update(section: section, handshakeRequest: handshakeRequest)
        return vc
    }

    func updateNSViewController(_ vc: MCPContentViewController, context _: Context) {
        vc.onTestingChange = onTestingChange
        vc.update(section: section, handshakeRequest: handshakeRequest)
    }
}

// MARK: - Pure AppKit Agent-First MCP Console

@MainActor
final class MCPContentViewController: NSViewController, NSSearchFieldDelegate, NSMenuDelegate {
    private enum ToolFilter: String {
        case all
        case readOnly
        case approval
        case destructive
    }

    private let bridge = AgentBridge.shared
    private let store = TamioStore.shared
    private let activityLog = AgentServer.shared.log
    private var cancellables = Set<AnyCancellable>()

    private var section: MCPView.Section = .install
    private var lastHandshakeRequest = 0
    private var installVersion = 0
    private var clientStatuses: [MCPClientKind: MCPInstallStatus] = [:]
    private var skillInstallStates: [String: Bool] = [:]
    private var handshakeResult: (ok: Bool, summary: String)?
    private var installerNotice: (isError: Bool, message: String)?

    private var accessSearch = ""
    private var toolSearch = ""
    private var toolFilter: ToolFilter = .all
    private var filteredMachines: [RDMachine] = []
    private var previousMetrics: [String: String] = [:]
    private var heroPulsingDot: MCPPulsingStatusDot?

    var onTestingChange: ((Bool) -> Void)?

    private let scrollView = NSScrollView()
    private let documentView = MCPFlippedView()
    private let mainStack = NSStackView()
    private let bannersStack = NSStackView()
    private let bodyStack = NSStackView()
    private var activityVC: AgentActivityViewController?
    private weak var accessListStack: RXNativeSettingsStack?
    private weak var toolsGroupsStack: NSStackView?
    private weak var toolsCountPill: NSTextField?
    private weak var toolsFilterPicker: RXMailCategoryPickerView?
    private weak var accessSummaryStack: NSStackView?
    private weak var activityTotalValueLabel: NSTextField?
    private weak var activityTodayValueLabel: NSTextField?

    private var toolCount: Int { AgentServer.toolDefinitions.count }

    override func loadView() {
        let root = NSView()
        root.translatesAutoresizingMaskIntoConstraints = false
        view = root
        setupUI()
        bind()
        refreshInstallStatuses()
        render()
    }

    private func setupUI() {
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.scrollerStyle = .overlay
        scrollView.borderType = .noBorder
        scrollView.drawsBackground = false

        documentView.translatesAutoresizingMaskIntoConstraints = false

        mainStack.orientation = .vertical
        mainStack.alignment = .leading
        mainStack.spacing = RX.Space.s4
        mainStack.translatesAutoresizingMaskIntoConstraints = false

        bannersStack.orientation = .vertical
        bannersStack.alignment = .leading
        bannersStack.spacing = RX.Space.s2
        bannersStack.translatesAutoresizingMaskIntoConstraints = false

        bodyStack.orientation = .vertical
        bodyStack.alignment = .leading
        bodyStack.spacing = RX.Space.s5
        bodyStack.translatesAutoresizingMaskIntoConstraints = false

        mainStack.addArrangedSubview(bannersStack)
        mainStack.addArrangedSubview(bodyStack)
        documentView.addSubview(mainStack)
        scrollView.documentView = documentView
        view.addSubview(scrollView)

        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: view.topAnchor),
            scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            documentView.topAnchor.constraint(equalTo: scrollView.contentView.topAnchor),
            documentView.leadingAnchor.constraint(equalTo: scrollView.contentView.leadingAnchor),
            documentView.trailingAnchor.constraint(equalTo: scrollView.contentView.trailingAnchor),
            documentView.widthAnchor.constraint(equalTo: scrollView.widthAnchor),

            mainStack.topAnchor.constraint(equalTo: documentView.topAnchor, constant: 4),
            mainStack.leadingAnchor.constraint(equalTo: documentView.leadingAnchor, constant: RX.Space.s6),
            mainStack.trailingAnchor.constraint(equalTo: documentView.trailingAnchor, constant: -RX.Space.s6),
            mainStack.bottomAnchor.constraint(equalTo: documentView.bottomAnchor, constant: -RX.Space.s6),

            bannersStack.widthAnchor.constraint(equalTo: mainStack.widthAnchor),
            bodyStack.widthAnchor.constraint(equalTo: mainStack.widthAnchor),
        ])
    }

    private func bind() {
        bridge.objectWillChange
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                DispatchQueue.main.async {
                    guard let self else { return }
                    if self.section == .install || self.section == .access { self.render() }
                }
            }
            .store(in: &cancellables)
        store.objectWillChange
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                DispatchQueue.main.async {
                    guard let self else { return }
                    if self.section == .access {
                        self.rebuildAccessSummary()
                        self.rebuildAccessMachineRows()
                    }
                }
            }
            .store(in: &cancellables)
        activityLog.objectWillChange
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                DispatchQueue.main.async {
                    guard let self else { return }
                    if self.section == .activity {
                        self.updateActivityCounters()
                    }
                }
            }
            .store(in: &cancellables)
    }

    func update(section: MCPView.Section, handshakeRequest: Int) {
        if handshakeRequest != lastHandshakeRequest {
            lastHandshakeRequest = handshakeRequest
            runHandshakeTest()
        }
        guard self.section != section else { return }
        self.section = section
        render()
        scrollView.contentView.scroll(to: .zero)
    }

    private func animateMetric(_ field: NSTextField, key: String, value: String) {
        let prev = previousMetrics[key]
        previousMetrics[key] = value
        field.rxAnimateNumericChange(from: prev, to: value)
    }

    private func refreshInstallStatuses() {
        let helperPath = AgentBridge.helperPath
        Task { [weak self] in
            let result = await Task.detached(priority: .userInitiated) {
                var statuses: [MCPClientKind: MCPInstallStatus] = [:]
                for client in MCPClientKind.allCases {
                    statuses[client] = MCPClientInstaller.statusOffMain(for: client, helperPath: helperPath)
                }
                let skills: [String: Bool] = [
                    "~/.claude/skills": AgentBridge.isSkillInstalled(in: "~/.claude/skills"),
                    "~/.agents/skills": AgentBridge.isSkillInstalled(in: "~/.agents/skills"),
                ]
                return (statuses, skills)
            }.value
            guard let self else { return }
            self.clientStatuses = result.0
            self.skillInstallStates = result.1
            if self.section == .install { self.render() }
        }
    }

    private func render() {
        heroPulsingDot?.stop()
        heroPulsingDot = nil
        clearStack(bannersStack)
        clearStack(bodyStack)

        if let handshakeResult {
            let banner = makeBanner(
                isError: !handshakeResult.ok,
                title: handshakeResult.ok ? String(localized: "MCP Ready") : String(localized: "Connection Check Failed"),
                message: handshakeResult.summary,
                action: #selector(dismissHandshake)
            )
            bannersStack.addArrangedSubview(banner)
            banner.widthAnchor.constraint(equalTo: bannersStack.widthAnchor).isActive = true
        }
        if let installerNotice {
            let banner = makeBanner(
                isError: installerNotice.isError,
                title: installerNotice.isError ? String(localized: "Install Issue") : String(localized: "Updated"),
                message: installerNotice.message,
                action: #selector(dismissNotice)
            )
            bannersStack.addArrangedSubview(banner)
            banner.widthAnchor.constraint(equalTo: bannersStack.widthAnchor).isActive = true
        }
        bannersStack.isHidden = bannersStack.arrangedSubviews.isEmpty

        switch section {
        case .install:
            buildInstallSection()
        case .tools:
            buildToolsSection()
        case .access:
            buildAccessSection()
        case .activity:
            buildActivitySection()
        }
    }

    // MARK: Install Section (Agent Command Center)

    private func buildInstallSection() {
        let allClients = MCPClientKind.allCases
        let installedClients = allClients.filter {
            if case .installed = clientStatuses[$0] ?? .notInstalled(clientDetected: false) { return true }
            return false
        }.count
        let detectedPending = allClients.filter {
            switch clientStatuses[$0] ?? .notInstalled(clientDetected: false) {
            case let .notInstalled(d): d
            case .needsUpdate: true
            case .installed: false
            }
        }
        let installedSkills = ["~/.claude/skills", "~/.agents/skills"].filter { skillInstallStates[$0] == true }.count

        // 1. Hero Command Center
        let hero = buildHeroCard(
            installedClients: installedClients,
            totalClients: allClients.count,
            detectedPending: detectedPending.count,
            installedSkills: installedSkills,
            trustedCount: bridge.alwaysAllowed.count
        )
        bodyStack.addArrangedSubview(hero)
        hero.widthAnchor.constraint(equalTo: bodyStack.widthAnchor).isActive = true

        // 2. One-Click Client Setup (promoted above the fold)
        let clientsHeader = NSStackView()
        clientsHeader.orientation = .horizontal
        clientsHeader.alignment = .centerY
        clientsHeader.spacing = RX.Space.s2
        clientsHeader.addArrangedSubview(makeLabel(String(localized: "One-Click Client Setup"), font: RXNativeFont.sectionTitle, color: RXNativeColor.ink))
        let countPill = makeMetricPill(
            text: "\(installedClients)/\(allClients.count)",
            key: "clients.headerPill",
            fg: installedClients == allClients.count ? RXNativeColor.success : RXNativeColor.inkSecondary,
            bg: installedClients == allClients.count ? RXNativeColor.success.withAlphaComponent(0.13) : RXNativeColor.pill
        )
        clientsHeader.addArrangedSubview(countPill)
        clientsHeader.addArrangedSubview(NSView())
        if !detectedPending.isEmpty {
            let installAll = RXNativeSettingsStack.makeButton(
                String(localized: "Install to Detected (\(detectedPending.count))"),
                primary: true,
                target: self,
                action: #selector(installDetectedClients)
            )
            clientsHeader.addArrangedSubview(installAll)
        }

        let clientsSection = NSStackView()
        clientsSection.orientation = .vertical
        clientsSection.alignment = .leading
        clientsSection.spacing = RX.Space.s2 + 2
        clientsSection.addArrangedSubview(clientsHeader)
        clientsHeader.widthAnchor.constraint(equalTo: clientsSection.widthAnchor).isActive = true

        let clientRows = allClients.enumerated().map { idx, client in
            makeClientRow(client, index: idx)
        }
        let clientCard = makeGroupedListCard(rows: clientRows, dividerLeadingInset: 62)
        clientsSection.addArrangedSubview(clientCard)
        clientCard.widthAnchor.constraint(equalTo: clientsSection.widthAnchor).isActive = true
        bodyStack.addArrangedSubview(clientsSection)
        clientsSection.widthAnchor.constraint(equalTo: bodyStack.widthAnchor).isActive = true

        // 3. Agent Skills (matching macOS 26 grouped inset card)
        let skillsSection = NSStackView()
        skillsSection.orientation = .vertical
        skillsSection.alignment = .leading
        skillsSection.spacing = RX.Space.s2 + 2

        let skillsHeader = NSStackView()
        skillsHeader.orientation = .horizontal
        skillsHeader.alignment = .centerY
        skillsHeader.spacing = RX.Space.s2
        skillsHeader.addArrangedSubview(makeLabel(String(localized: "Agent Skills"), font: RXNativeFont.sectionTitle, color: RXNativeColor.ink))
        skillsHeader.addArrangedSubview(makeMetricPill(
            text: "\(installedSkills)/2",
            key: "skills.headerPill",
            fg: installedSkills == 2 ? RXNativeColor.success : RXNativeColor.inkSecondary,
            bg: installedSkills == 2 ? RXNativeColor.success.withAlphaComponent(0.13) : RXNativeColor.pill
        ))
        skillsHeader.addArrangedSubview(NSView())
        skillsSection.addArrangedSubview(skillsHeader)
        skillsHeader.widthAnchor.constraint(equalTo: skillsSection.widthAnchor).isActive = true

        let skillsCard = makeGroupedListCard(rows: [
            makeSkillRow(
                title: String(localized: "Claude Code"),
                path: "~/.claude/skills/tamio",
                description: String(localized: "Reads server history first and manages SSH through Tamio."),
                directory: "~/.claude/skills",
                client: .claudeCode,
                tag: 0
            ),
            makeSkillRow(
                title: String(localized: "Codex & Shared Agents"),
                path: "~/.agents/skills/tamio",
                description: String(localized: "For Codex CLI, Antigravity, and compatible coding agents."),
                directory: "~/.agents/skills",
                client: .codex,
                tag: 1
            ),
        ], dividerLeadingInset: 62)
        skillsSection.addArrangedSubview(skillsCard)
        skillsCard.widthAnchor.constraint(equalTo: skillsSection.widthAnchor).isActive = true
        bodyStack.addArrangedSubview(skillsSection)
        skillsSection.widthAnchor.constraint(equalTo: bodyStack.widthAnchor).isActive = true

        // 4. Compact Capabilities Reference (moved below actionable controls)
        let capSection = NSStackView()
        capSection.orientation = .vertical
        capSection.alignment = .leading
        capSection.spacing = RX.Space.s2
        capSection.addArrangedSubview(makeLabel(String(localized: "What Agents Can Do"), font: RXNativeFont.caption, color: RXNativeColor.inkSecondary))

        let capCard = makePaddedCard(padding: RX.Space.s3, radius: RX.Radius.md)
        let capItems: [(symbol: String, tint: NSColor, title: String, desc: String)] = [
            ("eye", RXNativeColor.accent, String(localized: "Inspect Fleet"), String(localized: "Live metrics & inventory")),
            ("stethoscope", RXNativeColor.series2, String(localized: "Diagnose Issues"), String(localized: "Logs, processes & history")),
            ("slider.horizontal.3", .systemIndigo, String(localized: "Control Tamio"), String(localized: "Tabs, pages & preferences")),
            ("terminal", .systemPink, String(localized: "Run Commands"), String(localized: "Approval & secret redaction")),
            ("key", .systemOrange, String(localized: "Manage Fleet"), String(localized: "Servers, write-only keys & snippets")),
            ("arrow.left.arrow.right", .systemTeal, String(localized: "Port Forwards"), String(localized: "Local, remote & SOCKS5 tunnels")),
        ]
        let capGrid = makeGrid(columns: 3, spacing: RX.Space.s3, views: capItems.map { item in
            let row = NSStackView()
            row.orientation = .horizontal
            row.alignment = .centerY
            row.spacing = RX.Space.s2

            let iconWrap = makeSymbolBadge(item.symbol, tint: item.tint, size: 24)
            let text = NSStackView()
            text.orientation = .vertical
            text.alignment = .leading
            text.spacing = 1
            text.addArrangedSubview(makeLabel(item.title, font: RXNativeFont.caption, color: RXNativeColor.ink))
            text.addArrangedSubview(makeWrappingLabel(item.desc, font: NSFont.systemFont(ofSize: 10.5, weight: .regular), color: RXNativeColor.inkSecondary))
            row.addArrangedSubview(iconWrap)
            row.addArrangedSubview(text)
            return row
        })
        addInsideCard(capGrid, to: capCard, inset: RX.Space.s3)
        capSection.addArrangedSubview(capCard)
        capCard.widthAnchor.constraint(equalTo: capSection.widthAnchor).isActive = true
        bodyStack.addArrangedSubview(capSection)
        capSection.widthAnchor.constraint(equalTo: bodyStack.widthAnchor).isActive = true
    }

    private func buildHeroCard(
        installedClients: Int,
        totalClients: Int,
        detectedPending: Int,
        installedSkills: Int,
        trustedCount: Int
    ) -> NSView {
        let card = RXNativeCardView()
        card.cornerRadius = RX.Radius.card
        card.translatesAutoresizingMaskIntoConstraints = false
        card.layer?.shadowOpacity = 0

        let running = bridge.isRunning
        let statusTint = running ? RXNativeColor.success : RXNativeColor.inkTertiary
        let dot = MCPPulsingStatusDot(color: statusTint, pulsing: running)
        heroPulsingDot = dot

        let headline = makeLabel(
            running ? String(localized: "MCP Server Running") : String(localized: "MCP Server Off"),
            font: NSFont.systemFont(ofSize: 16, weight: .semibold),
            color: RXNativeColor.ink
        )
        let modeBadge = makePill(
            "0600",
            fg: running ? RXNativeColor.success : RXNativeColor.inkSecondary,
            bg: running ? RXNativeColor.success.withAlphaComponent(0.11) : RXNativeColor.pill
        )
        let headlineRow = NSStackView(views: [headline, modeBadge])
        headlineRow.orientation = .horizontal
        headlineRow.alignment = .centerY
        headlineRow.spacing = 8

        let sub = makeWrappingLabel(
            String(localized: "Expose Tamio's \(toolCount) tools over a private local Unix socket (0600). Secrets never leave Tamio."),
            font: RXNativeFont.help,
            color: RXNativeColor.inkSecondary
        )

        let titleCol = NSStackView(views: [headlineRow, sub])
        titleCol.orientation = .vertical
        titleCol.alignment = .leading
        titleCol.spacing = 3

        let toggle = RXNativeSettingsStack.makeSwitch(isOn: bridge.isEnabled, target: self, action: #selector(toggleMCP(_:)))
        let topRow = NSStackView(views: [dot, titleCol, NSView(), toggle])
        topRow.orientation = .horizontal
        topRow.alignment = .centerY
        topRow.spacing = RX.Space.s3

        // Full-width, evenly divided 4-column KPI strip using explicit Auto Layout constraints.
        let kpiTopRule = RXNativeHairlineView()
        kpiTopRule.translatesAutoresizingMaskIntoConstraints = false

        let t1 = makeInlineMetricColumn(title: String(localized: "Tools"), value: "\(toolCount)", sub: String(localized: "Exposed"), symbol: "wrench.and.screwdriver", tint: RXNativeColor.accent, metricKey: "hero.tools")
        let t2 = makeInlineMetricColumn(title: String(localized: "Clients"), value: "\(installedClients)/\(totalClients)", sub: detectedPending > 0 ? String(localized: "\(detectedPending) detected") : String(localized: "Configured"), symbol: "app.connected.to.app.below.fill", tint: RXNativeColor.series2, metricKey: "hero.clients")
        let t3 = makeInlineMetricColumn(title: String(localized: "Skills"), value: "\(installedSkills)/2", sub: installedSkills == 2 ? String(localized: "Installed") : String(localized: "Available"), symbol: "sparkles", tint: .systemTeal, metricKey: "hero.skills")
        let t4 = makeInlineMetricColumn(title: String(localized: "Trusted"), value: "\(trustedCount)", sub: String(localized: "Always allowed"), symbol: "checkmark.shield", tint: trustedCount > 0 ? RXNativeColor.warning : RXNativeColor.success, metricKey: "hero.trusted")

        let metricsRow = NSView()
        metricsRow.translatesAutoresizingMaskIntoConstraints = false
        let d1 = RXNativeHairlineView(); d1.translatesAutoresizingMaskIntoConstraints = false
        let d2 = RXNativeHairlineView(); d2.translatesAutoresizingMaskIntoConstraints = false
        let d3 = RXNativeHairlineView(); d3.translatesAutoresizingMaskIntoConstraints = false
        for subview in [t1, d1, t2, d2, t3, d3, t4] {
            metricsRow.addSubview(subview)
        }
        NSLayoutConstraint.activate([
            t1.leadingAnchor.constraint(equalTo: metricsRow.leadingAnchor),
            t1.topAnchor.constraint(equalTo: metricsRow.topAnchor),
            t1.bottomAnchor.constraint(equalTo: metricsRow.bottomAnchor),

            d1.leadingAnchor.constraint(equalTo: t1.trailingAnchor),
            d1.widthAnchor.constraint(equalToConstant: 1),
            d1.topAnchor.constraint(equalTo: metricsRow.topAnchor, constant: 14),
            d1.bottomAnchor.constraint(equalTo: metricsRow.bottomAnchor, constant: -14),

            t2.leadingAnchor.constraint(equalTo: d1.trailingAnchor),
            t2.widthAnchor.constraint(equalTo: t1.widthAnchor),
            t2.topAnchor.constraint(equalTo: metricsRow.topAnchor),
            t2.bottomAnchor.constraint(equalTo: metricsRow.bottomAnchor),

            d2.leadingAnchor.constraint(equalTo: t2.trailingAnchor),
            d2.widthAnchor.constraint(equalToConstant: 1),
            d2.topAnchor.constraint(equalTo: metricsRow.topAnchor, constant: 14),
            d2.bottomAnchor.constraint(equalTo: metricsRow.bottomAnchor, constant: -14),

            t3.leadingAnchor.constraint(equalTo: d2.trailingAnchor),
            t3.widthAnchor.constraint(equalTo: t1.widthAnchor),
            t3.topAnchor.constraint(equalTo: metricsRow.topAnchor),
            t3.bottomAnchor.constraint(equalTo: metricsRow.bottomAnchor),

            d3.leadingAnchor.constraint(equalTo: t3.trailingAnchor),
            d3.widthAnchor.constraint(equalToConstant: 1),
            d3.topAnchor.constraint(equalTo: metricsRow.topAnchor, constant: 14),
            d3.bottomAnchor.constraint(equalTo: metricsRow.bottomAnchor, constant: -14),

            t4.leadingAnchor.constraint(equalTo: d3.trailingAnchor),
            t4.widthAnchor.constraint(equalTo: t1.widthAnchor),
            t4.trailingAnchor.constraint(equalTo: metricsRow.trailingAnchor),
            t4.topAnchor.constraint(equalTo: metricsRow.topAnchor),
            t4.bottomAnchor.constraint(equalTo: metricsRow.bottomAnchor),
        ])

        // Seamless tinted footer strip (no double border inside card).
        let footerTopRule = RXNativeHairlineView()
        footerTopRule.translatesAutoresizingMaskIntoConstraints = false
        let cmdBar = MCPTintedBox(cornerRadius: 0, borderWidth: 0) {
            (RXNativeColor.surfaceSunken.withAlphaComponent(0.45), .clear)
        }
        cmdBar.layer?.maskedCorners = [.layerMinXMinYCorner, .layerMaxXMinYCorner]
        cmdBar.layer?.cornerRadius = RX.Radius.card
        cmdBar.layer?.cornerCurve = .continuous
        cmdBar.translatesAutoresizingMaskIntoConstraints = false

        let lockIcon = NSImageView(image: NSImage(systemSymbolName: "lock.fill", accessibilityDescription: nil) ?? NSImage())
        lockIcon.symbolConfiguration = .init(pointSize: 10.5, weight: .semibold)
        lockIcon.contentTintColor = running ? RXNativeColor.success : RXNativeColor.inkTertiary
        lockIcon.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([lockIcon.widthAnchor.constraint(equalToConstant: 12), lockIcon.heightAnchor.constraint(equalToConstant: 12)])

        let socketLabel = makeWrappingLabel(AgentSocket.path, font: NSFont.monospacedSystemFont(ofSize: 11, weight: .regular), color: RXNativeColor.inkSecondary)
        socketLabel.isSelectable = true

        let copySockBtn = makeIconActionButton(symbol: "doc.on.doc", toolTip: String(localized: "Unix Socket Path"), action: #selector(copySocketPath))
        let copyHelperBtn = RXNativeSettingsStack.makeButton(String(localized: "Copy Path"), small: true, target: self, action: #selector(copyHelperPath))
        let copyPromptBtn = RXNativeSettingsStack.makeButton(String(localized: "Copy Prompt"), small: true, target: self, action: #selector(copyAgentPrompt))
        let copySkillBtn = RXNativeSettingsStack.makeButton(String(localized: "Copy Command"), small: true, target: self, action: #selector(copySkillCommand))
        let copyConfigPopup = makeConfigPopup()

        let socketRow = NSStackView(views: [lockIcon, socketLabel, copySockBtn, NSView(), copyHelperBtn])
        socketRow.orientation = .horizontal
        socketRow.alignment = .centerY
        socketRow.spacing = RX.Space.s2

        let actionsRow = NSStackView(views: [
            makeLabel(String(localized: "Quick Actions"), font: NSFont.systemFont(ofSize: 11, weight: .medium), color: RXNativeColor.inkTertiary),
            NSView(),
            copySkillBtn,
            copyPromptBtn,
            copyConfigPopup,
        ])
        actionsRow.orientation = .horizontal
        actionsRow.alignment = .centerY
        actionsRow.spacing = RX.Space.s2

        let barSep = RXNativeHairlineView()
        barSep.translatesAutoresizingMaskIntoConstraints = false

        let barStack = NSStackView(views: [socketRow, barSep, actionsRow])
        barStack.orientation = .vertical
        barStack.alignment = .leading
        barStack.spacing = 9
        barStack.translatesAutoresizingMaskIntoConstraints = false
        cmdBar.addSubview(barStack)
        NSLayoutConstraint.activate([
            barStack.topAnchor.constraint(equalTo: cmdBar.topAnchor, constant: 11),
            barStack.bottomAnchor.constraint(equalTo: cmdBar.bottomAnchor, constant: -11),
            barStack.leadingAnchor.constraint(equalTo: cmdBar.leadingAnchor, constant: 18),
            barStack.trailingAnchor.constraint(equalTo: cmdBar.trailingAnchor, constant: -18),
            socketRow.widthAnchor.constraint(equalTo: barStack.widthAnchor),
            barSep.widthAnchor.constraint(equalTo: barStack.widthAnchor),
            actionsRow.widthAnchor.constraint(equalTo: barStack.widthAnchor),
        ])

        topRow.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(topRow)
        card.addSubview(kpiTopRule)
        card.addSubview(metricsRow)
        card.addSubview(footerTopRule)
        card.addSubview(cmdBar)
        NSLayoutConstraint.activate([
            topRow.topAnchor.constraint(equalTo: card.topAnchor, constant: 16),
            topRow.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 18),
            topRow.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -18),

            kpiTopRule.topAnchor.constraint(equalTo: topRow.bottomAnchor, constant: 16),
            kpiTopRule.leadingAnchor.constraint(equalTo: card.leadingAnchor),
            kpiTopRule.trailingAnchor.constraint(equalTo: card.trailingAnchor),

            metricsRow.topAnchor.constraint(equalTo: kpiTopRule.bottomAnchor),
            metricsRow.leadingAnchor.constraint(equalTo: card.leadingAnchor),
            metricsRow.trailingAnchor.constraint(equalTo: card.trailingAnchor),
            metricsRow.heightAnchor.constraint(equalToConstant: 80),

            footerTopRule.topAnchor.constraint(equalTo: metricsRow.bottomAnchor),
            footerTopRule.leadingAnchor.constraint(equalTo: card.leadingAnchor),
            footerTopRule.trailingAnchor.constraint(equalTo: card.trailingAnchor),

            cmdBar.topAnchor.constraint(equalTo: footerTopRule.bottomAnchor),
            cmdBar.leadingAnchor.constraint(equalTo: card.leadingAnchor),
            cmdBar.trailingAnchor.constraint(equalTo: card.trailingAnchor),
            cmdBar.bottomAnchor.constraint(equalTo: card.bottomAnchor),
        ])
        return card
    }

    private func makeInlineMetricColumn(
        title: String,
        value: String,
        sub: String,
        symbol: String,
        tint: NSColor,
        metricKey: String
    ) -> NSView {
        let col = NSView()
        col.translatesAutoresizingMaskIntoConstraints = false
        col.setContentHuggingPriority(.defaultLow, for: .horizontal)
        col.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let badge = makeSymbolBadge(symbol, tint: tint, size: 22)
        let cap = makeLabel(title.uppercased(), font: NSFont.systemFont(ofSize: 10.5, weight: .semibold), color: RXNativeColor.inkSecondary)
        let head = NSStackView(views: [badge, cap, NSView()])
        head.orientation = .horizontal
        head.alignment = .centerY
        head.spacing = 6

        let valLabel = makeLabel(value, font: NSFont.monospacedDigitSystemFont(ofSize: 24, weight: .semibold), color: RXNativeColor.ink)
        animateMetric(valLabel, key: metricKey, value: value)

        let subLabel = makeLabel(sub, font: NSFont.systemFont(ofSize: 11, weight: .regular), color: RXNativeColor.inkTertiary)

        let stack = NSStackView(views: [head, valLabel, subLabel])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 2
        stack.translatesAutoresizingMaskIntoConstraints = false
        col.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerYAnchor.constraint(equalTo: col.centerYAnchor),
            stack.leadingAnchor.constraint(equalTo: col.leadingAnchor, constant: 18),
            stack.trailingAnchor.constraint(equalTo: col.trailingAnchor, constant: -14),
            head.widthAnchor.constraint(equalTo: stack.widthAnchor),
        ])
        return col
    }

    private func makeHeroMetricTile(
        title: String,
        value: String,
        sub: String,
        symbol: String,
        tint: NSColor,
        metricKey: String
    ) -> NSView {
        let tile = MCPTintedBox(cornerRadius: 12, borderWidth: 0.5) {
            (RXNativeColor.surfaceSunken.withAlphaComponent(0.72), RXNativeColor.hairline)
        }
        tile.translatesAutoresizingMaskIntoConstraints = false

        let badge = makeSymbolBadge(symbol, tint: tint, size: 22)
        let cap = makeLabel(title.uppercased(), font: NSFont.systemFont(ofSize: 10, weight: .semibold), color: RXNativeColor.inkSecondary)
        let head = NSStackView(views: [badge, cap, NSView()])
        head.orientation = .horizontal
        head.alignment = .centerY
        head.spacing = 6

        let valLabel = makeLabel(value, font: NSFont.monospacedDigitSystemFont(ofSize: 22, weight: .semibold), color: RXNativeColor.ink)
        animateMetric(valLabel, key: metricKey, value: value)

        let subLabel = makeLabel(sub, font: NSFont.systemFont(ofSize: 10.5, weight: .regular), color: RXNativeColor.inkTertiary)

        let stack = NSStackView(views: [head, valLabel, subLabel])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 4
        stack.translatesAutoresizingMaskIntoConstraints = false
        tile.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: tile.topAnchor, constant: 10),
            stack.bottomAnchor.constraint(equalTo: tile.bottomAnchor, constant: -10),
            stack.leadingAnchor.constraint(equalTo: tile.leadingAnchor, constant: 12),
            stack.trailingAnchor.constraint(equalTo: tile.trailingAnchor, constant: -12),
            head.widthAnchor.constraint(equalTo: stack.widthAnchor),
        ])
        return tile
    }

    private func makeConfigPopup() -> NSPopUpButton {
        let popup = NSPopUpButton(frame: .zero, pullsDown: true)
        popup.controlSize = .small
        popup.addItem(withTitle: String(localized: "Copy Config"))
        popup.addItem(withTitle: String(localized: "Claude Code CLI"))
        popup.item(at: 1)?.target = self
        popup.item(at: 1)?.action = #selector(copyClaudeConfig)
        popup.addItem(withTitle: String(localized: "Codex TOML"))
        popup.item(at: 2)?.target = self
        popup.item(at: 2)?.action = #selector(copyCodexConfig)
        popup.menu?.addItem(.separator())
        let jsonClients: [MCPClientKind] = [.cursor, .claudeDesktop, .windsurf, .vsCode, .geminiCLI]
        for (i, client) in jsonClients.enumerated() {
            let item = NSMenuItem(title: "\(client.displayName) JSON", action: #selector(copyClientConfigFromMenu(_:)), keyEquivalent: "")
            item.target = self
            item.tag = MCPClientKind.allCases.firstIndex(of: client) ?? i
            popup.menu?.addItem(item)
        }
        popup.menu?.addItem(.separator())
        let sock = NSMenuItem(title: String(localized: "Unix Socket Path"), action: #selector(copySocketPath), keyEquivalent: "")
        sock.target = self
        popup.menu?.addItem(sock)
        let prompt = NSMenuItem(title: String(localized: "Agent Prompt"), action: #selector(copyAgentPrompt), keyEquivalent: "")
        prompt.target = self
        popup.menu?.addItem(prompt)
        return popup
    }

    private func makeSkillRow(title: String, path: String, description: String, directory: String, client: MCPClientKind, tag: Int) -> NSView {
        let installed = skillInstallStates[directory] ?? false
        let rowView = MCPHoverRowView()
        let icon = makeClientIconBadge(for: client, size: 34)

        let statusPill = makePill(
            installed ? String(localized: "Installed") : String(localized: "Not Installed"),
            fg: installed ? RXNativeColor.success : RXNativeColor.inkSecondary,
            bg: installed ? RXNativeColor.success.withAlphaComponent(0.13) : RXNativeColor.pill
        )
        let titleLine = NSStackView(views: [
            makeLabel(title, font: RXNativeFont.bodyStrong, color: RXNativeColor.ink),
            statusPill,
        ])
        titleLine.orientation = .horizontal
        titleLine.alignment = .centerY
        titleLine.spacing = 8

        let pathLbl = makeWrappingLabel(path, font: NSFont.monospacedSystemFont(ofSize: 11, weight: .regular), color: RXNativeColor.inkSecondary)
        pathLbl.isSelectable = true
        let descLbl = makeWrappingLabel(description, font: RXNativeFont.help, color: RXNativeColor.inkTertiary)

        let infoCol = NSStackView(views: [titleLine, pathLbl, descLbl])
        infoCol.orientation = .vertical
        infoCol.alignment = .leading
        infoCol.spacing = 2
        infoCol.setContentHuggingPriority(.defaultLow, for: .horizontal)
        infoCol.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let btn = RXNativeSettingsStack.makeButton(
            installed ? String(localized: "Remove") : String(localized: "Install"),
            primary: !installed,
            destructive: installed,
            small: true,
            target: self,
            action: installed ? #selector(removeSkillButton(_:)) : #selector(installSkillButton(_:)),
            tag: tag
        )
        btn.setContentHuggingPriority(.required, for: .horizontal)
        btn.setContentCompressionResistancePriority(.required, for: .horizontal)

        icon.translatesAutoresizingMaskIntoConstraints = false
        infoCol.translatesAutoresizingMaskIntoConstraints = false
        btn.translatesAutoresizingMaskIntoConstraints = false
        rowView.addSubview(icon)
        rowView.addSubview(infoCol)
        rowView.addSubview(btn)
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: rowView.leadingAnchor, constant: 16),
            icon.centerYAnchor.constraint(equalTo: rowView.centerYAnchor),

            btn.trailingAnchor.constraint(equalTo: rowView.trailingAnchor, constant: -16),
            btn.centerYAnchor.constraint(equalTo: rowView.centerYAnchor),

            infoCol.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 12),
            infoCol.trailingAnchor.constraint(lessThanOrEqualTo: btn.leadingAnchor, constant: -16),
            infoCol.topAnchor.constraint(equalTo: rowView.topAnchor, constant: 12),
            infoCol.bottomAnchor.constraint(equalTo: rowView.bottomAnchor, constant: -12),
        ])
        return rowView
    }

    private func makeClientRow(_ client: MCPClientKind, index: Int) -> NSView {
        let status = clientStatuses[client] ?? .notInstalled(clientDetected: false)
        let pillFG: NSColor
        let pillBG: NSColor
        let statusText: String
        switch status {
        case .installed:
            pillFG = RXNativeColor.success
            pillBG = RXNativeColor.success.withAlphaComponent(0.13)
            statusText = String(localized: "Installed")
        case .needsUpdate:
            pillFG = RXNativeColor.warning
            pillBG = RXNativeColor.warning.withAlphaComponent(0.14)
            statusText = String(localized: "Needs Update")
        case let .notInstalled(detected):
            pillFG = detected ? RXNativeColor.accent : RXNativeColor.inkSecondary
            pillBG = detected ? RXNativeColor.accent.withAlphaComponent(0.13) : RXNativeColor.pill
            statusText = detected ? String(localized: "Detected") : String(localized: "Not Installed")
        }

        let rowView = MCPHoverRowView()
        let icon = makeClientIconBadge(for: client, size: 34)

        let titleLine = NSStackView(views: [
            makeLabel(client.displayName, font: RXNativeFont.bodyStrong, color: RXNativeColor.ink),
            makePill(statusText, fg: pillFG, bg: pillBG),
        ])
        titleLine.orientation = .horizontal
        titleLine.alignment = .centerY
        titleLine.spacing = 8

        let pathLabel = makeWrappingLabel(client.displayConfigPath, font: NSFont.monospacedSystemFont(ofSize: 11, weight: .regular), color: RXNativeColor.inkSecondary)
        pathLabel.isSelectable = true

        let infoCol = NSStackView(views: [titleLine, pathLabel])
        infoCol.orientation = .vertical
        infoCol.alignment = .leading
        infoCol.spacing = 2
        infoCol.setContentHuggingPriority(.defaultLow, for: .horizontal)
        infoCol.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        if case let .needsUpdate(existing) = status {
            let warnIcon = NSImageView(image: NSImage(systemSymbolName: "exclamationmark.circle.fill", accessibilityDescription: nil) ?? NSImage())
            warnIcon.symbolConfiguration = .init(pointSize: 10.5, weight: .medium)
            warnIcon.contentTintColor = RXNativeColor.warning
            warnIcon.setContentHuggingPriority(.required, for: .horizontal)
            let warnLabel = makeWrappingLabel(String(localized: "Points to \(existing)"), font: RXNativeFont.help, color: RXNativeColor.inkSecondary)
            let warnRow = NSStackView(views: [warnIcon, warnLabel])
            warnRow.orientation = .horizontal
            warnRow.alignment = .centerY
            warnRow.spacing = 5
            infoCol.addArrangedSubview(warnRow)
            warnRow.widthAnchor.constraint(equalTo: infoCol.widthAnchor).isActive = true
        }

        let actions = NSView()
        actions.translatesAutoresizingMaskIntoConstraints = false
        actions.setContentHuggingPriority(.required, for: .horizontal)
        actions.setContentCompressionResistancePriority(.required, for: .horizontal)
        var actionButtons: [NSView] = []
        switch status {
        case .installed:
            actionButtons.append(RXNativeSettingsStack.makeButton(String(localized: "Remove"), destructive: true, small: true, target: self, action: #selector(uninstallClientButton(_:)), tag: index))
        case .needsUpdate:
            actionButtons.append(RXNativeSettingsStack.makeButton(String(localized: "Update Path"), primary: true, small: true, target: self, action: #selector(installClientButton(_:)), tag: index))
            actionButtons.append(RXNativeSettingsStack.makeButton(String(localized: "Remove"), destructive: true, small: true, target: self, action: #selector(uninstallClientButton(_:)), tag: index))
        case .notInstalled:
            actionButtons.append(RXNativeSettingsStack.makeButton(String(localized: "Install"), primary: true, small: true, target: self, action: #selector(installClientButton(_:)), tag: index))
        }
        actionButtons.append(makeIconActionButton(symbol: "doc.on.doc", toolTip: String(localized: "Copy Config"), action: #selector(copyClientSnippet(_:)), tag: index))
        var prevBtn: NSView?
        for ab in actionButtons {
            ab.translatesAutoresizingMaskIntoConstraints = false
            actions.addSubview(ab)
            NSLayoutConstraint.activate([
                ab.centerYAnchor.constraint(equalTo: actions.centerYAnchor),
                ab.topAnchor.constraint(greaterThanOrEqualTo: actions.topAnchor),
                ab.bottomAnchor.constraint(lessThanOrEqualTo: actions.bottomAnchor),
            ])
            if let prevBtn {
                ab.leadingAnchor.constraint(equalTo: prevBtn.trailingAnchor, constant: 6).isActive = true
            } else {
                ab.leadingAnchor.constraint(equalTo: actions.leadingAnchor).isActive = true
            }
            prevBtn = ab
        }
        if let prevBtn {
            prevBtn.trailingAnchor.constraint(equalTo: actions.trailingAnchor).isActive = true
        }

        icon.translatesAutoresizingMaskIntoConstraints = false
        infoCol.translatesAutoresizingMaskIntoConstraints = false
        rowView.addSubview(icon)
        rowView.addSubview(infoCol)
        rowView.addSubview(actions)
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: rowView.leadingAnchor, constant: 16),
            icon.centerYAnchor.constraint(equalTo: rowView.centerYAnchor),

            actions.trailingAnchor.constraint(equalTo: rowView.trailingAnchor, constant: -16),
            actions.centerYAnchor.constraint(equalTo: rowView.centerYAnchor),

            infoCol.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 12),
            infoCol.trailingAnchor.constraint(lessThanOrEqualTo: actions.leadingAnchor, constant: -16),
            infoCol.topAnchor.constraint(equalTo: rowView.topAnchor, constant: 11),
            infoCol.bottomAnchor.constraint(equalTo: rowView.bottomAnchor, constant: -11),
        ])
        return rowView
    }

    private func makeGroupedListCard(rows: [NSView], dividerLeadingInset: CGFloat) -> RXNativeCardView {
        let card = makePaddedCard(radius: RX.Radius.card)
        card.layer?.masksToBounds = true
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 0
        stack.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: card.topAnchor),
            stack.bottomAnchor.constraint(equalTo: card.bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: card.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: card.trailingAnchor),
        ])
        for (idx, row) in rows.enumerated() {
            if idx > 0 {
                let sepWrap = NSView()
                sepWrap.translatesAutoresizingMaskIntoConstraints = false
                let sep = RXNativeHairlineView()
                sep.translatesAutoresizingMaskIntoConstraints = false
                sepWrap.addSubview(sep)
                NSLayoutConstraint.activate([
                    sepWrap.heightAnchor.constraint(equalToConstant: 1),
                    sep.topAnchor.constraint(equalTo: sepWrap.topAnchor),
                    sep.bottomAnchor.constraint(equalTo: sepWrap.bottomAnchor),
                    sep.leadingAnchor.constraint(equalTo: sepWrap.leadingAnchor, constant: dividerLeadingInset),
                    sep.trailingAnchor.constraint(equalTo: sepWrap.trailingAnchor, constant: -16),
                ])
                stack.addArrangedSubview(sepWrap)
                sepWrap.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
            }
            stack.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
        return card
    }

    // MARK: Tools Section (Interactive Explorer)

    private func buildToolsSection() {
        let filterCard = makePaddedCard(radius: RX.Radius.md)
        let picker = RXMailCategoryPickerView(compact: true, scrollEnabled: true)
        toolsFilterPicker = picker
        let items: [RXMailPickerItem] = [
            RXMailPickerItem(id: ToolFilter.all.rawValue, title: String(localized: "All"), systemImage: "square.grid.2x2", tint: RXNativeColor.accent, showsTitleWhenUnselected: true),
            RXMailPickerItem(id: ToolFilter.readOnly.rawValue, title: String(localized: "Read-only"), systemImage: "eye", tint: RXNativeColor.success, showsTitleWhenUnselected: true),
            RXMailPickerItem(id: ToolFilter.approval.rawValue, title: String(localized: "Approval"), systemImage: "hand.raised", tint: RXNativeColor.warning, showsTitleWhenUnselected: true),
            RXMailPickerItem(id: ToolFilter.destructive.rawValue, title: String(localized: "Destructive"), systemImage: "exclamationmark.triangle", tint: RXNativeColor.danger, showsTitleWhenUnselected: true),
        ]
        picker.configure(items: items, selectedID: toolFilter.rawValue, animated: false)
        picker.onSelect = { [weak self] id in
            guard let self, let next = ToolFilter(rawValue: id), next != self.toolFilter else { return }
            self.toolFilter = next
            self.toolsFilterPicker?.configure(items: items, selectedID: id, animated: true)
            self.rebuildToolsGroups()
        }

        let search = NSSearchField()
        search.placeholderString = String(localized: "Filter tools")
        search.identifier = .init("toolSearch")
        search.stringValue = toolSearch
        search.delegate = self
        search.translatesAutoresizingMaskIntoConstraints = false
        search.widthAnchor.constraint(equalToConstant: 210).isActive = true

        let countPill = makeMetricPill(text: "\(toolCount)/\(toolCount)", key: "tools.count", fg: RXNativeColor.inkSecondary, bg: RXNativeColor.pill)
        toolsCountPill = countPill.subviews.compactMap { $0 as? NSTextField }.first

        let bar = NSStackView(views: [picker, NSView(), countPill, search])
        bar.orientation = .horizontal
        bar.alignment = .centerY
        bar.spacing = RX.Space.s3
        addInsideCard(bar, to: filterCard, inset: RX.Space.s3)
        bodyStack.addArrangedSubview(filterCard)
        filterCard.widthAnchor.constraint(equalTo: bodyStack.widthAnchor).isActive = true

        let groupsStack = NSStackView()
        groupsStack.orientation = .vertical
        groupsStack.alignment = .leading
        groupsStack.spacing = RX.Space.s5
        groupsStack.translatesAutoresizingMaskIntoConstraints = false
        toolsGroupsStack = groupsStack
        bodyStack.addArrangedSubview(groupsStack)
        groupsStack.widthAnchor.constraint(equalTo: bodyStack.widthAnchor).isActive = true
        rebuildToolsGroups()
    }

    private func rebuildToolsGroups() {
        guard let groupsStack = toolsGroupsStack else { return }
        clearStack(groupsStack)

        let groups: [(title: String, subtitle: String, names: [String])] = [
            (
                String(localized: "Tamio Software & Session Control"),
                String(localized: "Inspect app status, open/close Terminal, SFTP Files, or Monitor tabs, navigate pages, and adjust safe preferences."),
                ["get_app_status", "list_sessions", "open_terminal", "open_files", "open_monitor", "close_session", "navigate_app", "update_app_settings"]
            ),
            (
                String(localized: "Servers & Live Metrics"),
                String(localized: "Inventory, live CPU/memory/disk/network metrics, SSH config export, and adding or editing saved servers."),
                ["list_hosts", "get_host", "list_groups", "get_metrics", "export_ssh_config", "add_host", "update_host", "remove_host"]
            ),
            (
                String(localized: "Remote Commands & Snippets"),
                String(localized: "Approval-gated synchronous and background shell execution across one or many servers using Tamio's saved keys."),
                ["run_command", "start_command", "poll_command", "stop_command", "run_snippet"]
            ),
            (
                String(localized: "Identities, Snippets & Port Forwards"),
                String(localized: "Manage SSH key identities (write-only secrets), reusable command snippets, and local/remote/SOCKS5 tunnels."),
                [
                    "list_identities", "add_identity", "remove_identity",
                    "list_snippets", "add_snippet", "update_snippet", "remove_snippet",
                    "list_port_forwards", "add_port_forward", "start_port_forward", "stop_port_forward", "remove_port_forward",
                ]
            ),
            (
                String(localized: "Cross-Mac Agent History"),
                String(localized: "Shared audit trail synced across your Macs so every agent sees prior changes."),
                ["get_activity", "log_activity"]
            ),
        ]

        let defsByName = Dictionary(uniqueKeysWithValues: AgentServer.toolDefinitions.compactMap { def -> (String, JSONValue)? in
            guard let name = def["name"]?.string else { return nil }
            return (name, def)
        })
        let q = toolSearch.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        var shownTotal = 0

        for group in groups {
            let matching = group.names.compactMap { name -> (String, JSONValue)? in
                guard let def = defsByName[name] else { return nil }
                let readOnly = def["annotations"]?["readOnlyHint"]?.bool ?? false
                let destructive = def["annotations"]?["destructiveHint"]?.bool ?? false
                switch toolFilter {
                case .all: break
                case .readOnly: if !readOnly { return nil }
                case .approval: if readOnly || destructive { return nil }
                case .destructive: if !destructive { return nil }
                }
                if !q.isEmpty {
                    let desc = (def["description"]?.string ?? "").lowercased()
                    if !name.lowercased().contains(q) && !desc.contains(q) { return nil }
                }
                return (name, def)
            }
            guard !matching.isEmpty else { continue }
            shownTotal += matching.count

            let sectionStack = NSStackView()
            sectionStack.orientation = .vertical
            sectionStack.alignment = .leading
            sectionStack.spacing = RX.Space.s2

            let secHead = NSStackView()
            secHead.orientation = .horizontal
            secHead.alignment = .centerY
            secHead.spacing = RX.Space.s2
            secHead.addArrangedSubview(makeLabel(group.title, font: RXNativeFont.sectionTitle, color: RXNativeColor.ink))
            secHead.addArrangedSubview(makePill("\(matching.count)", fg: RXNativeColor.inkSecondary, bg: RXNativeColor.pill))
            secHead.addArrangedSubview(NSView())
            sectionStack.addArrangedSubview(secHead)
            secHead.widthAnchor.constraint(equalTo: sectionStack.widthAnchor).isActive = true
            sectionStack.addArrangedSubview(makeWrappingLabel(group.subtitle, font: RXNativeFont.help, color: RXNativeColor.inkSecondary))

            let card = makePaddedCard(radius: RX.Radius.lg)
            let list = RXNativeSettingsStack()
            for (name, def) in matching {
                let readOnly = def["annotations"]?["readOnlyHint"]?.bool ?? false
                let destructive = def["annotations"]?["destructiveHint"]?.bool ?? false
                let desc = def["description"]?.string ?? ""

                let row = NSStackView()
                row.orientation = .horizontal
                row.alignment = .centerY
                row.spacing = RX.Space.s3

                let copyBtn = makeIconActionButton(symbol: "doc.on.doc", toolTip: name, action: #selector(copyToolName(_:)))
                copyBtn.identifier = .init(name)

                let nameLabel = makeLabel(name, font: NSFont.monospacedSystemFont(ofSize: 11.5, weight: .medium), color: RXNativeColor.ink)
                nameLabel.isSelectable = true
                let nameWrap = NSStackView(views: [nameLabel, copyBtn])
                nameWrap.orientation = .horizontal
                nameWrap.alignment = .centerY
                nameWrap.spacing = 4
                nameWrap.translatesAutoresizingMaskIntoConstraints = false
                nameWrap.widthAnchor.constraint(equalToConstant: 204).isActive = true

                let descLabel = makeWrappingLabel(desc, font: RXNativeFont.help, color: RXNativeColor.inkSecondary)
                descLabel.setContentHuggingPriority(.init(1), for: .horizontal)
                descLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

                let pill: NSView
                if readOnly {
                    pill = makePill(String(localized: "Read-only"), fg: RXNativeColor.success, bg: RXNativeColor.success.withAlphaComponent(0.12))
                } else if destructive {
                    pill = makePill(String(localized: "Destructive"), fg: RXNativeColor.danger, bg: RXNativeColor.danger.withAlphaComponent(0.12))
                } else {
                    pill = makePill(String(localized: "Approval"), fg: RXNativeColor.warning, bg: RXNativeColor.warning.withAlphaComponent(0.14))
                }

                row.addArrangedSubview(nameWrap)
                row.addArrangedSubview(descLabel)
                row.addArrangedSubview(pill)
                descLabel.widthAnchor.constraint(greaterThanOrEqualToConstant: 120).isActive = true

                let wrapper = NSView()
                row.translatesAutoresizingMaskIntoConstraints = false
                wrapper.addSubview(row)
                NSLayoutConstraint.activate([
                    row.topAnchor.constraint(equalTo: wrapper.topAnchor, constant: RX.Space.s2),
                    row.leadingAnchor.constraint(equalTo: wrapper.leadingAnchor),
                    row.trailingAnchor.constraint(equalTo: wrapper.trailingAnchor),
                    row.bottomAnchor.constraint(equalTo: wrapper.bottomAnchor, constant: -RX.Space.s2),
                ])
                list.appendDividedRow(wrapper)
            }
            addInsideCard(list, to: card, inset: RX.Space.s3 + 2)
            sectionStack.addArrangedSubview(card)
            card.widthAnchor.constraint(equalTo: sectionStack.widthAnchor).isActive = true
            groupsStack.addArrangedSubview(sectionStack)
            sectionStack.widthAnchor.constraint(equalTo: groupsStack.widthAnchor).isActive = true
        }

        if let toolsCountPill {
            animateMetric(toolsCountPill, key: "tools.count", value: "\(shownTotal)/\(toolCount)")
        }

        if shownTotal == 0 {
            let emptyCard = makePaddedCard()
            addInsideCard(makeLabel(String(localized: "No matching tools"), font: RXNativeFont.body, color: RXNativeColor.inkSecondary), to: emptyCard)
            groupsStack.addArrangedSubview(emptyCard)
            emptyCard.widthAnchor.constraint(equalTo: groupsStack.widthAnchor).isActive = true
        }
    }

    // MARK: Access Section (Guardrails & Policy Console)

    private func buildAccessSection() {
        let summaryStack = NSStackView()
        summaryStack.orientation = .horizontal
        summaryStack.alignment = .top
        summaryStack.distribution = .fillEqually
        summaryStack.spacing = RX.Space.s3
        summaryStack.translatesAutoresizingMaskIntoConstraints = false
        accessSummaryStack = summaryStack
        bodyStack.addArrangedSubview(summaryStack)
        summaryStack.widthAnchor.constraint(equalTo: bodyStack.widthAnchor).isActive = true
        rebuildAccessSummary()

        let safetySection = NSStackView()
        safetySection.orientation = .vertical
        safetySection.alignment = .leading
        safetySection.spacing = RX.Space.s2
        safetySection.addArrangedSubview(makeLabel(String(localized: "Safety & Approvals"), font: RXNativeFont.sectionTitle, color: RXNativeColor.ink))

        let safetyCard = makePaddedCard(radius: RX.Radius.lg)
        let safetyList = RXNativeSettingsStack()
        safetyList.appendDividedRow(RXNativeSettingsStack.makeRow(
            title: String(localized: "MCP server"),
            description: String(localized: "Allows installed MCP clients on this Mac to connect over the private Unix socket."),
            control: RXNativeSettingsStack.makeSwitch(isOn: bridge.isEnabled, target: self, action: #selector(toggleMCP(_:)))
        ))
        safetyList.appendDividedRow(RXNativeSettingsStack.makeRow(
            title: String(localized: "Redact secrets before AI"),
            description: String(localized: "Scrub private keys, tokens, URL passwords and secret assignments from terminal context and command output before sending text to an AI model."),
            control: RXNativeSettingsStack.makeSwitch(isOn: SecretRedactor.isEnabled, target: self, action: #selector(toggleRedact(_:)))
        ))
        safetyList.appendDividedRow(RXNativeSettingsStack.makeRow(
            title: String(localized: "Approval policy"),
            description: String(localized: "Read-only tools run immediately. Commands, UI navigation, settings changes, and fleet mutations ask you first. Destructive commands always prompt again even during a 1-hour allowance.")
        ))
        for (idx, client) in bridge.alwaysAllowed.enumerated() {
            safetyList.appendDividedRow(RXNativeSettingsStack.makeRow(
                title: client,
                description: String(localized: "Always allowed: runs commands and makes changes without asking."),
                control: RXNativeSettingsStack.makeButton(String(localized: "Revoke"), small: true, target: self, action: #selector(revokeAlways(_:)), tag: idx)
            ))
        }
        addInsideCard(safetyList, to: safetyCard, inset: RX.Space.s3 + 2)
        safetySection.addArrangedSubview(safetyCard)
        safetyCard.widthAnchor.constraint(equalTo: safetySection.widthAnchor).isActive = true
        bodyStack.addArrangedSubview(safetySection)
        safetySection.widthAnchor.constraint(equalTo: bodyStack.widthAnchor).isActive = true

        let serversSection = NSStackView()
        serversSection.orientation = .vertical
        serversSection.alignment = .leading
        serversSection.spacing = RX.Space.s2

        let head = NSStackView()
        head.orientation = .horizontal
        head.alignment = .centerY
        head.spacing = RX.Space.s2
        head.addArrangedSubview(makeLabel(String(localized: "Per-Server AI & MCP Access"), font: RXNativeFont.sectionTitle, color: RXNativeColor.ink))
        head.addArrangedSubview(NSView())

        if !store.machineGroup.machines.isEmpty {
            let search = NSSearchField()
            search.placeholderString = String(localized: "Filter servers")
            search.identifier = .init("accessSearch")
            search.stringValue = accessSearch
            search.delegate = self
            search.translatesAutoresizingMaskIntoConstraints = false
            search.widthAnchor.constraint(equalToConstant: 200).isActive = true
            head.addArrangedSubview(search)

            let setAll = NSPopUpButton(frame: .zero, pullsDown: true)
            setAll.addItem(withTitle: String(localized: "Set All"))
            for (idx, access) in RDMachine.AgentAccess.allCases.enumerated() {
                let item = NSMenuItem(title: access.localizedTitle, action: #selector(setAllAccess(_:)), keyEquivalent: "")
                item.target = self
                item.tag = idx
                setAll.menu?.addItem(item)
            }
            head.addArrangedSubview(setAll)
        }
        serversSection.addArrangedSubview(head)
        head.widthAnchor.constraint(equalTo: serversSection.widthAnchor).isActive = true

        if store.machineGroup.machines.isEmpty {
            let emptyCard = makePaddedCard()
            addInsideCard(makeLabel(String(localized: "No saved servers"), font: RXNativeFont.body, color: RXNativeColor.inkSecondary), to: emptyCard)
            serversSection.addArrangedSubview(emptyCard)
            emptyCard.widthAnchor.constraint(equalTo: serversSection.widthAnchor).isActive = true
        } else {
            let card = makePaddedCard(radius: RX.Radius.lg)
            let list = RXNativeSettingsStack()
            accessListStack = list
            addInsideCard(list, to: card, inset: RX.Space.s3 + 2)
            serversSection.addArrangedSubview(card)
            card.widthAnchor.constraint(equalTo: serversSection.widthAnchor).isActive = true
            rebuildAccessMachineRows()
        }

        bodyStack.addArrangedSubview(serversSection)
        serversSection.widthAnchor.constraint(equalTo: bodyStack.widthAnchor).isActive = true
    }

    private func rebuildAccessSummary() {
        guard let summaryStack = accessSummaryStack else { return }
        clearStack(summaryStack)
        let machines = store.machineGroup.machines
        let fullCount = machines.filter { $0.agentAccess == .full }.count
        let readCount = machines.filter { $0.agentAccess == .observe }.count
        let offCount = machines.filter { $0.agentAccess == .disabled }.count
        let trustedCount = bridge.alwaysAllowed.count

        let tiles = [
            makeHeroMetricTile(title: String(localized: "Full Access"), value: "\(fullCount)", sub: String(localized: "Servers"), symbol: "checkmark.circle", tint: RXNativeColor.success, metricKey: "access.full"),
            makeHeroMetricTile(title: String(localized: "Read-Only"), value: "\(readCount)", sub: String(localized: "Servers"), symbol: "eye", tint: RXNativeColor.series2, metricKey: "access.observe"),
            makeHeroMetricTile(title: String(localized: "Disabled"), value: "\(offCount)", sub: String(localized: "Servers"), symbol: "nosign", tint: RXNativeColor.inkTertiary, metricKey: "access.disabled"),
            makeHeroMetricTile(title: String(localized: "Trusted"), value: "\(trustedCount)", sub: String(localized: "Always allowed"), symbol: "checkmark.shield", tint: trustedCount > 0 ? RXNativeColor.warning : RXNativeColor.accent, metricKey: "access.trusted"),
        ]
        tiles.forEach { summaryStack.addArrangedSubview($0) }
    }

    private func rebuildAccessMachineRows() {
        guard let list = accessListStack else { return }
        list.clearRows()
        let q = accessSearch.trimmingCharacters(in: .whitespacesAndNewlines)
        let sorted = store.machineGroup.machines.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        filteredMachines = q.isEmpty ? sorted : sorted.filter { $0.isQualifiedForSearch(text: q) }
        for (idx, machine) in filteredMachines.enumerated() {
            let dotTint: NSColor = switch machine.agentAccess {
            case .full: RXNativeColor.success
            case .observe: RXNativeColor.series2
            case .disabled: RXNativeColor.inkTertiary
            }
            let popup = NSPopUpButton(frame: .zero, pullsDown: false)
            popup.tag = idx
            for access in RDMachine.AgentAccess.allCases {
                popup.addItem(withTitle: access.localizedTitle)
            }
            if let sel = RDMachine.AgentAccess.allCases.firstIndex(of: machine.agentAccess) {
                popup.selectItem(at: sel)
            }
            popup.target = self
            popup.action = #selector(changeMachineAccess(_:))

            let controlRow = NSStackView(views: [makeDot(color: dotTint), popup])
            controlRow.orientation = .horizontal
            controlRow.alignment = .centerY
            controlRow.spacing = RX.Space.s2

            list.appendDividedRow(RXNativeSettingsStack.makeRow(
                title: machine.name,
                description: "\(machine.remoteAddress):\(machine.remotePort)",
                control: controlRow
            ))
        }
    }

    func controlTextDidChange(_ obj: Notification) {
        guard let field = obj.object as? NSSearchField else { return }
        if field.identifier?.rawValue == "toolSearch" {
            toolSearch = field.stringValue
            rebuildToolsGroups()
        } else {
            accessSearch = field.stringValue
            rebuildAccessMachineRows()
        }
    }

    // MARK: Activity Section

    private func buildActivitySection() {
        let total = activityLog.entries.count
        let startOfDay = Calendar.current.startOfDay(for: Date())
        let today = activityLog.entries.filter { $0.date >= startOfDay }.count

        let summary = NSStackView()
        summary.orientation = .horizontal
        summary.alignment = .top
        summary.distribution = .fillEqually
        summary.spacing = RX.Space.s3

        let totalTile = makeHeroMetricTile(title: String(localized: "Activity"), value: "\(total)", sub: String(localized: "Total events"), symbol: "clock.arrow.circlepath", tint: RXNativeColor.accent, metricKey: "activity.total")
        let todayTile = makeHeroMetricTile(title: String(localized: "Today"), value: "\(today)", sub: String(localized: "Recent events"), symbol: "sparkles", tint: RXNativeColor.series2, metricKey: "activity.today")
        activityTotalValueLabel = findHeroMetricLabel(in: totalTile)
        activityTodayValueLabel = findHeroMetricLabel(in: todayTile)

        summary.addArrangedSubview(totalTile)
        summary.addArrangedSubview(todayTile)
        bodyStack.addArrangedSubview(summary)
        summary.widthAnchor.constraint(equalTo: bodyStack.widthAnchor).isActive = true

        if activityVC == nil {
            let vc = AgentActivityViewController(embeddedInFixedCard: false)
            addChild(vc)
            activityVC = vc
        }
        guard let vc = activityVC else { return }
        vc.refreshFromModel()
        let card = makePaddedCard(radius: RX.Radius.lg)
        addInsideCard(vc.view, to: card, inset: RX.Space.s4)
        bodyStack.addArrangedSubview(card)
        card.widthAnchor.constraint(equalTo: bodyStack.widthAnchor).isActive = true
    }

    private func updateActivityCounters() {
        let total = activityLog.entries.count
        let startOfDay = Calendar.current.startOfDay(for: Date())
        let today = activityLog.entries.filter { $0.date >= startOfDay }.count
        if let activityTotalValueLabel {
            animateMetric(activityTotalValueLabel, key: "activity.total", value: "\(total)")
        }
        if let activityTodayValueLabel {
            animateMetric(activityTodayValueLabel, key: "activity.today", value: "\(today)")
        }
    }

    private func findHeroMetricLabel(in tile: NSView) -> NSTextField? {
        guard let stack = tile.subviews.first as? NSStackView,
              stack.arrangedSubviews.count >= 2,
              let label = stack.arrangedSubviews[1] as? NSTextField
        else { return nil }
        return label
    }

    // MARK: Helpers

    private func makeBanner(isError: Bool, title: String, message: String, action: Selector) -> NSView {
        let tint = isError ? RXNativeColor.danger : RXNativeColor.success
        let box = MCPTintedBox(cornerRadius: RX.Radius.md, borderWidth: 0.75) {
            (tint.withAlphaComponent(0.11), tint.withAlphaComponent(0.28))
        }

        let icon = NSImageView(image: NSImage(systemSymbolName: isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill", accessibilityDescription: nil) ?? NSImage())
        icon.contentTintColor = tint

        let text = NSStackView()
        text.orientation = .vertical
        text.alignment = .leading
        text.spacing = 2
        text.addArrangedSubview(makeLabel(title, font: RXNativeFont.bodyStrong, color: RXNativeColor.ink))
        text.addArrangedSubview(makeWrappingLabel(message, font: RXNativeFont.help, color: RXNativeColor.inkSecondary))

        let dismiss = NSButton(image: NSImage(systemSymbolName: "xmark", accessibilityDescription: String(localized: "Dismiss")) ?? NSImage(), target: self, action: action)
        dismiss.isBordered = false
        dismiss.contentTintColor = RXNativeColor.inkSecondary

        let row = NSStackView(views: [icon, text, NSView(), dismiss])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = RX.Space.s3
        row.translatesAutoresizingMaskIntoConstraints = false
        box.addSubview(row)
        NSLayoutConstraint.activate([
            row.topAnchor.constraint(equalTo: box.topAnchor, constant: RX.Space.s2 + 2),
            row.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: RX.Space.s3),
            row.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -RX.Space.s3),
            row.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -(RX.Space.s2 + 2)),
        ])
        return box
    }

    private func makeSymbolBadge(_ symbol: String, tint: NSColor, size: CGFloat) -> NSView {
        let box = NSView()
        box.wantsLayer = true
        box.layer?.cornerRadius = size * 0.28
        box.layer?.cornerCurve = .continuous
        box.layer?.backgroundColor = tint.withAlphaComponent(0.14).cgColor
        box.translatesAutoresizingMaskIntoConstraints = false

        let iv = NSImageView(image: NSImage(systemSymbolName: symbol, accessibilityDescription: nil) ?? NSImage())
        iv.symbolConfiguration = .init(pointSize: size * 0.48, weight: .semibold)
        iv.contentTintColor = tint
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

    private func makeIconActionButton(symbol: String, toolTip: String, action: Selector, tag: Int = 0) -> NSButton {
        let btn = RXNativeButton(style: .ghost, size: .small, systemImage: symbol, target: self, action: action)
        btn.customHeight = 24
        btn.horizontalPaddingOverride = 6
        btn.toolTip = toolTip
        btn.tag = tag
        return btn
    }

    private func makeClientIconBadge(for client: MCPClientKind, size: CGFloat) -> NSView {
        let box = NSView()
        box.wantsLayer = true
        box.layer?.cornerRadius = 7.5
        box.layer?.cornerCurve = .continuous
        box.layer?.borderWidth = 0.5
        box.layer?.backgroundColor = (client.isTemplateIcon ? RXNativeColor.ink.withAlphaComponent(0.08) : client.nativeBrandTint.withAlphaComponent(0.14)).cgColor
        box.layer?.borderColor = (client.isTemplateIcon ? RXNativeColor.ink.withAlphaComponent(0.12) : client.nativeBrandTint.withAlphaComponent(0.24)).cgColor
        box.translatesAutoresizingMaskIntoConstraints = false

        let imgView = NSImageView()
        if let img = NSImage(named: client.iconAssetName) {
            img.isTemplate = client.isTemplateIcon
            imgView.image = img
        }
        imgView.imageScaling = .scaleProportionallyUpOrDown
        if client.isTemplateIcon { imgView.contentTintColor = RXNativeColor.ink }
        imgView.translatesAutoresizingMaskIntoConstraints = false
        box.addSubview(imgView)

        let dim = size * 0.62
        NSLayoutConstraint.activate([
            box.widthAnchor.constraint(equalToConstant: size),
            box.heightAnchor.constraint(equalToConstant: size),
            imgView.widthAnchor.constraint(equalToConstant: dim),
            imgView.heightAnchor.constraint(equalToConstant: dim),
            imgView.centerXAnchor.constraint(equalTo: box.centerXAnchor),
            imgView.centerYAnchor.constraint(equalTo: box.centerYAnchor),
        ])
        return box
    }

    private func makePaddedCard(padding _: CGFloat = RX.Space.s4, radius: CGFloat = RX.Radius.card) -> RXNativeCardView {
        let card = RXNativeCardView()
        card.cornerRadius = radius
        card.translatesAutoresizingMaskIntoConstraints = false
        card.layer?.shadowOpacity = 0
        return card
    }

    private func addInsideCard(_ child: NSView, to card: NSView, inset: CGFloat = RX.Space.s4) {
        child.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(child)
        NSLayoutConstraint.activate([
            child.topAnchor.constraint(equalTo: card.topAnchor, constant: inset),
            child.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: inset),
            child.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -inset),
            child.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -inset),
        ])
    }

    private func makeGrid(columns: Int, spacing: CGFloat, views: [NSView]) -> NSStackView {
        let rowsStack = NSStackView()
        rowsStack.orientation = .vertical
        rowsStack.alignment = .leading
        rowsStack.spacing = spacing
        rowsStack.translatesAutoresizingMaskIntoConstraints = false

        var idx = 0
        while idx < views.count {
            let row = NSStackView()
            row.orientation = .horizontal
            row.alignment = .top
            row.distribution = .fillEqually
            row.spacing = spacing
            row.translatesAutoresizingMaskIntoConstraints = false
            var firstCard: NSView?
            for col in 0 ..< columns {
                let itemIdx = idx + col
                if itemIdx < views.count {
                    let item = views[itemIdx]
                    row.addArrangedSubview(item)
                    if let firstCard {
                        item.heightAnchor.constraint(equalTo: firstCard.heightAnchor).isActive = true
                    } else {
                        firstCard = item
                    }
                } else {
                    row.addArrangedSubview(NSView())
                }
            }
            rowsStack.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: rowsStack.widthAnchor).isActive = true
            idx += columns
        }
        return rowsStack
    }

    private func makeDot(color: NSColor) -> NSView {
        let dot = NSView()
        dot.wantsLayer = true
        dot.layer?.cornerRadius = 3.5
        dot.layer?.backgroundColor = color.cgColor
        dot.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([dot.widthAnchor.constraint(equalToConstant: 7), dot.heightAnchor.constraint(equalToConstant: 7)])
        return dot
    }

    private func makePill(_ text: String, fg: NSColor, bg: NSColor) -> NSView {
        let box = NSView()
        box.wantsLayer = true
        box.layer?.cornerRadius = 8.5
        box.layer?.cornerCurve = .continuous
        box.layer?.backgroundColor = bg.cgColor
        let label = makeLabel(text, font: NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .semibold), color: fg)
        label.translatesAutoresizingMaskIntoConstraints = false
        box.addSubview(label)
        box.setContentHuggingPriority(.required, for: .horizontal)
        box.setContentCompressionResistancePriority(.required, for: .horizontal)
        NSLayoutConstraint.activate([
            label.topAnchor.constraint(equalTo: box.topAnchor, constant: 3),
            label.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -3),
            label.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 8),
            label.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -8),
        ])
        return box
    }

    private func makeMetricPill(text: String, key: String, fg: NSColor, bg: NSColor) -> NSView {
        let box = makePill(text, fg: fg, bg: bg)
        if let label = box.subviews.compactMap({ $0 as? NSTextField }).first {
            animateMetric(label, key: key, value: text)
        }
        return box
    }

    private func makeLabel(_ text: String, font: NSFont, color: NSColor) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.font = font
        label.textColor = color
        return label
    }

    private func makeWrappingLabel(_ text: String, font: NSFont, color: NSColor) -> NSTextField {
        let label = NSTextField(wrappingLabelWithString: text)
        label.font = font
        label.textColor = color
        label.maximumNumberOfLines = 0
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return label
    }

    private func clearStack(_ stack: NSStackView) {
        for view in stack.arrangedSubviews {
            stack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
    }

    // MARK: Actions

    private func runHandshakeTest() {
        onTestingChange?(true)
        Task { [weak self] in
            guard let self else { return }
            let res = await self.bridge.testMCPHandshake()
            self.handshakeResult = (res.ok, res.summary)
            self.onTestingChange?(false)
            self.render()
        }
    }

    @objc private func dismissHandshake() { handshakeResult = nil; render() }
    @objc private func dismissNotice() { installerNotice = nil; render() }
    @objc private func toggleMCP(_ sender: NSSwitch) { bridge.isEnabled = sender.state == .on }
    @objc private func toggleRedact(_ sender: NSSwitch) { SecretRedactor.isEnabled = sender.state == .on }
    @objc private func copySkillCommand() {
        Dialogs.sendPasteboard(str: bridge.skillInstallCommand)
        installerNotice = (false, String(localized: "Copied skill install command."))
        render()
    }
    @objc private func copyAgentPrompt() {
        Dialogs.sendPasteboard(str: bridge.agentPrompt)
        installerNotice = (false, String(localized: "Copied agent prompt."))
        render()
    }
    @objc private func copyHelperPath() {
        Dialogs.sendPasteboard(str: AgentBridge.helperPath)
        installerNotice = (false, String(localized: "Copied tamio-mcp path."))
        render()
    }
    @objc private func copyClaudeConfig() {
        Dialogs.sendPasteboard(str: bridge.claudeCommand)
        installerNotice = (false, String(localized: "Copied Claude Code CLI command."))
        render()
    }
    @objc private func copyCodexConfig() {
        Dialogs.sendPasteboard(str: bridge.codexConfig)
        installerNotice = (false, String(localized: "Copied Codex CLI config snippet."))
        render()
    }
    @objc private func copySocketPath() {
        Dialogs.sendPasteboard(str: AgentSocket.path)
        installerNotice = (false, String(localized: "Copied socket path."))
        render()
    }
    @objc private func copyToolName(_ sender: NSButton) {
        guard let name = sender.identifier?.rawValue, !name.isEmpty else { return }
        Dialogs.sendPasteboard(str: name)
        installerNotice = (false, name)
        render()
    }
    @objc private func copyClientConfigFromMenu(_ sender: NSMenuItem) {
        let all = MCPClientKind.allCases
        guard sender.tag >= 0, sender.tag < all.count else { return }
        let client = all[sender.tag]
        Dialogs.sendPasteboard(str: MCPClientInstaller.configSnippet(for: client))
        installerNotice = (false, String(localized: "Copied \(client.displayName) config snippet."))
        render()
    }
    @objc private func copyClientSnippet(_ sender: NSButton) {
        let all = MCPClientKind.allCases
        guard sender.tag >= 0, sender.tag < all.count else { return }
        let client = all[sender.tag]
        Dialogs.sendPasteboard(str: MCPClientInstaller.configSnippet(for: client))
        installerNotice = (false, String(localized: "Copied \(client.displayName) config snippet."))
        render()
    }
    @objc private func installSkillButton(_ sender: NSButton) {
        let dir = sender.tag == 0 ? "~/.claude/skills" : "~/.agents/skills"
        if let err = bridge.installSkill(to: dir) {
            installerNotice = (true, err)
        } else {
            installVersion &+= 1
            installerNotice = (false, String(localized: "Installed Tamio skill in \(dir)/tamio."))
            refreshInstallStatuses()
        }
        render()
    }
    @objc private func removeSkillButton(_ sender: NSButton) {
        let dir = sender.tag == 0 ? "~/.claude/skills" : "~/.agents/skills"
        if let err = bridge.uninstallSkill(from: dir) {
            installerNotice = (true, err)
        } else {
            installVersion &+= 1
            installerNotice = (false, String(localized: "Removed Tamio skill from \(dir)/tamio."))
            refreshInstallStatuses()
        }
        render()
    }
    @objc private func installDetectedClients() {
        let detected = MCPClientKind.allCases.filter {
            switch clientStatuses[$0] ?? .notInstalled(clientDetected: false) {
            case let .notInstalled(d): d
            case .needsUpdate: true
            case .installed: false
            }
        }
        installClients(detected)
    }
    @objc private func installClientButton(_ sender: NSButton) {
        let all = MCPClientKind.allCases
        guard sender.tag >= 0, sender.tag < all.count else { return }
        installClients([all[sender.tag]])
    }
    @objc private func uninstallClientButton(_ sender: NSButton) {
        let all = MCPClientKind.allCases
        guard sender.tag >= 0, sender.tag < all.count else { return }
        let client = all[sender.tag]
        do {
            try MCPClientInstaller.uninstall(client)
            installVersion &+= 1
            installerNotice = (false, String(localized: "Removed Tamio MCP from \(client.displayName)."))
            refreshInstallStatuses()
        } catch {
            installerNotice = (true, error.localizedDescription)
        }
        render()
    }
    @objc private func revokeAlways(_ sender: NSButton) {
        guard sender.tag >= 0, sender.tag < bridge.alwaysAllowed.count else { return }
        bridge.revokeAlways(bridge.alwaysAllowed[sender.tag])
    }
    @objc private func setAllAccess(_ sender: NSMenuItem) {
        let all = RDMachine.AgentAccess.allCases
        guard sender.tag >= 0, sender.tag < all.count else { return }
        let access = all[sender.tag]
        for machine in store.machineGroup.machines {
            var updated = store.machineGroup[machine.id]
            updated.agentAccess = access
            store.machineGroup.insert(updated)
        }
        rebuildAccessSummary()
        rebuildAccessMachineRows()
    }
    @objc private func changeMachineAccess(_ sender: NSPopUpButton) {
        let machineIdx = sender.tag
        let accessIdx = sender.indexOfSelectedItem
        guard machineIdx >= 0, machineIdx < filteredMachines.count,
              accessIdx >= 0, accessIdx < RDMachine.AgentAccess.allCases.count
        else { return }
        var updated = store.machineGroup[filteredMachines[machineIdx].id]
        updated.agentAccess = RDMachine.AgentAccess.allCases[accessIdx]
        store.machineGroup.insert(updated)
        rebuildAccessSummary()
        rebuildAccessMachineRows()
    }

    private func installClients(_ clients: [MCPClientKind]) {
        var succeeded: [String] = []
        var errors: [String] = []
        for client in clients {
            do {
                try MCPClientInstaller.install(client)
                succeeded.append(client.displayName)
            } catch {
                errors.append("\(client.displayName): \(error.localizedDescription)")
            }
        }
        installVersion &+= 1
        if errors.isEmpty {
            installerNotice = (false, String(localized: "Installed Tamio MCP for \(succeeded.joined(separator: ", ")). Restart your client to reload MCP tools."))
        } else {
            installerNotice = (true, errors.joined(separator: "\n"))
        }
        refreshInstallStatuses()
        render()
    }
}

private final class MCPFlippedView: NSView {
    override var isFlipped: Bool { true }
}

@MainActor
private final class MCPTintedBox: NSView {
    private let colorsProvider: () -> (NSColor, NSColor)

    init(cornerRadius: CGFloat, borderWidth: CGFloat, colors: @escaping () -> (NSColor, NSColor)) {
        colorsProvider = colors
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = cornerRadius
        layer?.cornerCurve = .continuous
        layer?.borderWidth = borderWidth
        applyColors()
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyColors()
    }

    private func applyColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let (bg, border) = colorsProvider()
            layer?.backgroundColor = bg.cgColor
            layer?.borderColor = border.cgColor
        }
    }
}

@MainActor
private final class MCPHoverRowView: NSView {
    private var trackingArea: NSTrackingArea?
    private var isHovered = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        translatesAutoresizingMaskIntoConstraints = false
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self)
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with _: NSEvent) {
        isHovered = true
        updateFill()
    }

    override func mouseExited(with _: NSEvent) {
        isHovered = false
        updateFill()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateFill()
    }

    private func updateFill() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = isHovered ? RXNativeColor.rowHover.withAlphaComponent(0.65).cgColor : NSColor.clear.cgColor
        }
    }
}

@MainActor
private final class MCPPulsingStatusDot: NSView {
    private let squircle = NSView()
    private let core = NSView()
    private let halo = CAShapeLayer()
    private let tint: NSColor
    private var pulsing: Bool

    init(color: NSColor, pulsing: Bool) {
        tint = color
        self.pulsing = pulsing
        super.init(frame: .zero)
        wantsLayer = true
        translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: 40),
            heightAnchor.constraint(equalToConstant: 40),
        ])

        squircle.wantsLayer = true
        squircle.layer?.cornerRadius = 11
        squircle.layer?.cornerCurve = .continuous
        squircle.layer?.borderWidth = 0.5
        squircle.translatesAutoresizingMaskIntoConstraints = false
        addSubview(squircle)

        halo.fillColor = color.withAlphaComponent(0.26).cgColor
        halo.opacity = 0
        squircle.layer?.addSublayer(halo)

        core.wantsLayer = true
        core.layer?.cornerRadius = 5
        core.layer?.backgroundColor = color.cgColor
        core.translatesAutoresizingMaskIntoConstraints = false
        squircle.addSubview(core)

        NSLayoutConstraint.activate([
            squircle.topAnchor.constraint(equalTo: topAnchor),
            squircle.bottomAnchor.constraint(equalTo: bottomAnchor),
            squircle.leadingAnchor.constraint(equalTo: leadingAnchor),
            squircle.trailingAnchor.constraint(equalTo: trailingAnchor),
            core.widthAnchor.constraint(equalToConstant: 10),
            core.heightAnchor.constraint(equalToConstant: 10),
            core.centerXAnchor.constraint(equalTo: squircle.centerXAnchor),
            core.centerYAnchor.constraint(equalTo: squircle.centerYAnchor),
        ])
        applyAppearance()
        startIfNeeded()
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        halo.frame = squircle.bounds
        halo.path = CGPath(ellipseIn: squircle.bounds.insetBy(dx: 15, dy: 15), transform: nil)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyAppearance()
    }

    private func applyAppearance() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            squircle.layer?.backgroundColor = tint.withAlphaComponent(0.11).cgColor
            squircle.layer?.borderColor = tint.withAlphaComponent(0.22).cgColor
            halo.fillColor = tint.withAlphaComponent(0.28).cgColor
            core.layer?.backgroundColor = tint.cgColor
        }
    }

    private func startIfNeeded() {
        halo.removeAllAnimations()
        guard pulsing, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            halo.opacity = 0
            return
        }
        let scale = CABasicAnimation(keyPath: "transform.scale")
        scale.fromValue = 0.9
        scale.toValue = 2.4
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0.65
        fade.toValue = 0.0
        let grp = CAAnimationGroup()
        grp.animations = [scale, fade]
        grp.duration = 2.0
        grp.repeatCount = .infinity
        grp.timingFunction = CAMediaTimingFunction(name: .easeOut)
        halo.add(grp, forKey: "pulse")
    }

    func stop() {
        pulsing = false
        halo.removeAllAnimations()
        halo.opacity = 0
    }
}

private extension MCPClientKind {
    var nativeBrandTint: NSColor {
        switch self {
        case .claudeCode, .claudeDesktop: NSColor(srgbRed: 0.85, green: 0.47, blue: 0.34, alpha: 1)
        case .codex: NSColor(srgbRed: 0.45, green: 0.56, blue: 1.0, alpha: 1)
        case .cursor: RXNativeColor.ink
        case .windsurf: NSColor(srgbRed: 0.04, green: 0.71, blue: 0.64, alpha: 1)
        case .vsCode: NSColor(srgbRed: 0.14, green: 0.66, blue: 0.95, alpha: 1)
        case .geminiCLI: NSColor(srgbRed: 0.25, green: 0.52, blue: 0.96, alpha: 1)
        }
    }
}
