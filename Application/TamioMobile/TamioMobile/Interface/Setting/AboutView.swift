//
//  AboutView.swift
//  TamioMobile
//
//  Pure UIKit About screen (`UITableViewController` .insetGrouped):
//  - Interactive app icon header with copyable version pill and capability tags
//  - Overview, Release (What's New, Software Update, Release Notes, System Info)
//  - Core Capabilities pushing UIKit detail screen
//  - Connect, Special Thanks, and Legal (Privacy Policy, License, EULA)
//

import Combine
import SwiftUI
import TamioDesign
import UIKit

struct AboutView: View {
    var body: some View {
        AboutViewBridge()
            .ignoresSafeArea()
            .navigationTitle("About")
            .navigationBarTitleDisplayMode(.inline)
    }
}

private struct AboutViewBridge: UIViewControllerRepresentable {
    func makeUIViewController(context _: Context) -> AboutTableViewController {
        AboutTableViewController()
    }

    func updateUIViewController(_: AboutTableViewController, context _: Context) {}
}

// MARK: - Models

private struct AboutCapability {
    let title: String
    let subtitle: String
    let detail: String
    let highlights: [String]
    let symbol: String
    let tint: UIColor
    let docsURL: URL?

    static var all: [AboutCapability] {
        [
            AboutCapability(
                title: String(localized: "Ghostty Terminal"),
                subtitle: String(localized: "GPU-accelerated SSH shell with themes, flight animation & keyboard bar"),
                detail: String(localized: "Powered by the native Ghostty terminal engine with full truecolor, Nerd Fonts, themes, scrollback search, 3D Earth SSH flight animation, customizable touch keyboard bar, and Live Activities."),
                highlights: [
                    String(localized: "Persistent ZStack tabs with zero-flicker switching & thumbnails"),
                    String(localized: "Apple Shortcuts, iPad multi-window & auto-reconnect"),
                ],
                symbol: "terminal.fill",
                tint: .systemIndigo,
                docsURL: URL(string: "https://ghostty.org/docs")
            ),
            AboutCapability(
                title: String(localized: "3D Globe & Live Monitor"),
                subtitle: String(localized: "4K NASA globe, 4 card styles & agentless CPU, RAM, disk, net & Docker"),
                detail: String(localized: "Visualize your entire fleet on a 4K NASA 3D Globe or 360° flat map and read live telemetry directly over SSH without installing any daemon—covering 4 Home card styles, animated 6-chart history, per-mount disk I/O, processes, and Docker containers."),
                highlights: [
                    String(localized: "Zero server-side agent installation required"),
                    String(localized: "Animated real-time Charts for CPU, RAM/Swap, Disk, Procs, Net & TCP/UDP"),
                ],
                symbol: "globe.asia.australia.fill",
                tint: .systemGreen,
                docsURL: URL(string: "https://github.com/zxfccmm4/tamio")
            ),
            AboutCapability(
                title: String(localized: "AI Fleet Assistant"),
                subtitle: String(localized: "Multi-provider AI Copilot & approval-gated MCP server ops"),
                detail: String(localized: "Built directly on Tamio's MCP tool engine with Apple Intelligence, OpenAI, Claude, Gemini, DeepSeek, Ollama, live SSH terminal Copilot, and built-in ops skills to audit and manage servers in parallel."),
                highlights: [
                    String(localized: "Every command and host change requires explicit inline approval"),
                    String(localized: "Server passwords and SSH private keys are never sent to AI"),
                ],
                symbol: "sparkles",
                tint: .systemPurple,
                docsURL: URL(string: "https://github.com/zxfccmm4/tamio")
            ),
            AboutCapability(
                title: String(localized: "SFTP File Manager"),
                subtitle: String(localized: "Dual-pane browser, code editor & concurrent transfer queue"),
                detail: String(localized: "Browse remote filesystems alongside local Files documents, edit server configs with syntax highlighting, and queue concurrent uploads and downloads with conflict handling."),
                highlights: [
                    String(localized: "Dual-pane split view on iPad and concurrent transfer queue"),
                    String(localized: "Built-in syntax-highlighted remote file editor"),
                ],
                symbol: "folder.fill",
                tint: .systemBlue,
                docsURL: URL(string: "https://tamio.sh")
            ),
            AboutCapability(
                title: String(localized: "Encrypted Sync & Security"),
                subtitle: String(localized: "End-to-end iCloud sync, AES-256-GCM backup, Keychain & Face ID lock"),
                detail: String(localized: "Credentials are encrypted on device and stored in Apple Keychain. Protect sessions with Face ID / Passcode lock, encrypted backup export/import, app-switcher blur, and strict SSH host key verification."),
                highlights: [
                    String(localized: "Zero-knowledge encrypted iCloud sync across Mac, iPhone, and iPad"),
                    String(localized: "Face ID lock and per-host known_hosts verification"),
                ],
                symbol: "lock.shield.fill",
                tint: .systemTeal,
                docsURL: URL(string: "https://tamio.sh")
            ),
            AboutCapability(
                title: String(localized: "Port Forward & Ghost Remote"),
                subtitle: String(localized: "Local, remote & SOCKS5 SSH tunnels plus LAN terminal discovery"),
                detail: String(localized: "Create local, remote, and dynamic SOCKS5 SSH port forwards on the go, and discover or connect to Ghost Remote sessions over your local network or relay profiles."),
                highlights: [
                    String(localized: "One-tap local, remote, and SOCKS5 SSH tunnel management"),
                    String(localized: "Bonjour LAN discovery and .vtrpsc relay import"),
                ],
                symbol: "arrow.left.arrow.right.circle.fill",
                tint: .systemOrange,
                docsURL: URL(string: "https://github.com/zxfccmm4/tamio")
            ),
        ]
    }
}

private struct AboutLink {
    enum Icon {
        case asset(String)
        case github
        case symbol(String, UIColor)
    }

    let title: String
    let subtitle: String?
    let icon: Icon
    let url: URL?

    static var social: [AboutLink] {
        [
            AboutLink(title: String(localized: "Website"), subtitle: "tamio.sh", icon: .symbol("safari.fill", .systemIndigo), url: URL(string: "https://tamio.sh")),
            AboutLink(title: String(localized: "Follow on X"), subtitle: "@st7evechou", icon: .asset("symbol.twitter.icon"), url: URL(string: "https://twitter.com/st7evechou")),
            AboutLink(title: String(localized: "Join Telegram"), subtitle: "@st7eve", icon: .asset("Telegramicon"), url: URL(string: "https://t.me/st7eve")),
            AboutLink(title: String(localized: "Send Feedback"), subtitle: "zxfccmm@gmail.com", icon: .asset("Mail"), url: URL(string: "mailto:zxfccmm@gmail.com?subject=Feedback%20for%20Tamio")),
            AboutLink(title: String(localized: "GitHub Repository"), subtitle: "zxfccmm4/tamio", icon: .github, url: URL(string: "https://github.com/zxfccmm4/tamio")),
            AboutLink(title: String(localized: "Report a Problem"), subtitle: "github.com/zxfccmm4/tamio/issues", icon: .symbol("ladybug.fill", .systemOrange), url: URL(string: "https://github.com/zxfccmm4/tamio/issues")),
        ]
    }

    static var acknowledgements: [AboutLink] {
        [
            AboutLink(title: String(localized: "Upstream Repository"), subtitle: String(localized: "missuo/tamio — Original Tamio macOS & Foundation project (MIT)"), icon: .github, url: URL(string: "https://github.com/missuo/tamio")),
            AboutLink(title: String(localized: "Contributors"), subtitle: "@zxfccmm4 · @mizorewww · @missuo · @Lakr233 · @sarkrui · @SukkaW · @thedavidweng · @delete-cloud · @FahimFBA · @NyaMisty · @FaiChou · @dong4j · @pengpercy · @wedfkewn", icon: .symbol("person.2.fill", .systemBlue), url: URL(string: "https://github.com/zxfccmm4/tamio/graphs/contributors")),
            AboutLink(title: "Ghostty", subtitle: String(localized: "Native GPU terminal engine & theme catalog (MIT)"), icon: .symbol("terminal.fill", .systemIndigo), url: URL(string: "https://ghostty.org")),
            AboutLink(title: "libssh2 & NSRemoteShell", subtitle: String(localized: "Native SSH2 & SFTP transport layer"), icon: .symbol("lock.fill", .systemGreen), url: URL(string: "https://libssh2.org")),
            AboutLink(title: "catussh · Rayon · iGhostVT", subtitle: String(localized: "Upstream lineage & mobile terminal UX inspiration"), icon: .symbol("sparkles", .systemPurple), url: URL(string: "https://github.com/owngoal-dev/iGhostVT")),
            AboutLink(title: "NASA Blue & Black Marble", subtitle: String(localized: "Public-domain 4K Earth imagery for the 3D Globe & flat map"), icon: .symbol("globe.americas.fill", .systemTeal), url: URL(string: "https://visibleearth.nasa.gov")),
        ]
    }
}

// MARK: - Main UIKit About Controller

@MainActor
final class AboutTableViewController: UITableViewController {
    private let updateBadge = MobileUpdateBadgeStore.shared
    private var cancellable: AnyCancellable?
    private var copiedDiagnostics = false
    private var copiedVersion = false

    private var shortVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? WhatsNewCatalog.currentAppVersion
    }

    private var buildNumber: String {
        Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? ""
    }

    private var formattedVersion: String {
        let base = (buildNumber == shortVersion || buildNumber.isEmpty) ? shortVersion : "\(shortVersion) (\(buildNumber))"
        #if DEBUG
            return "\(base) · Debug"
        #else
            return base
        #endif
    }

    private var diagnosticsString: String {
        let version = (buildNumber == shortVersion || buildNumber.isEmpty) ? shortVersion : "\(shortVersion) (\(buildNumber))"
        let device = UIDevice.current
        return "Tamio \(version) · \(device.systemName) \(device.systemVersion) (\(device.model))"
    }

    init() {
        super.init(style: .insetGrouped)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        tableView.applySoftTopEdgeEffect()
        title = String(localized: "About")
        tableView.backgroundColor = RXNativeColor.window
        tableView.rowHeight = UITableView.automaticDimension
        tableView.estimatedRowHeight = 52
        cancellable = updateBadge.objectWillChange
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                DispatchQueue.main.async { self?.tableView.reloadSections(IndexSet(integer: 2), with: .none) }
            }
    }

    override func numberOfSections(in _: UITableView) -> Int { 8 }

    override func tableView(_: UITableView, titleForHeaderInSection section: Int) -> String? {
        switch section {
        case 1: String(localized: "Overview")
        case 2: String(localized: "Release")
        case 3: String(localized: "Core Capabilities")
        case 4: String(localized: "Connect")
        case 5: String(localized: "Special Thanks")
        case 6: String(localized: "Legal")
        default: nil
        }
    }

    override func tableView(_: UITableView, titleForFooterInSection section: Int) -> String? {
        section == 6 ? String(localized: "Your SSH credentials, private keys, and AI API keys stay strictly in your device Keychain.") : nil
    }

    override func tableView(_: UITableView, numberOfRowsInSection section: Int) -> Int {
        switch section {
        case 0, 1, 7: 1
        case 2: 4
        case 3: AboutCapability.all.count
        case 4: AboutLink.social.count
        case 5: AboutLink.acknowledgements.count
        case 6: 3
        default: 0
        }
    }

    override func tableView(_: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        switch indexPath.section {
        case 0:
            return makeHeaderCell()
        case 1:
            return makeOverviewCell()
        case 2:
            return makeReleaseCell(row: indexPath.row)
        case 3:
            let cap = AboutCapability.all[indexPath.row]
            return makeIconRow(title: cap.title, subtitle: cap.subtitle, icon: .symbol(cap.symbol, cap.tint), trailing: .disclosure)
        case 4:
            let link = AboutLink.social[indexPath.row]
            return makeIconRow(title: link.title, subtitle: link.subtitle, icon: link.icon, trailing: .external)
        case 5:
            let link = AboutLink.acknowledgements[indexPath.row]
            return makeIconRow(title: link.title, subtitle: link.subtitle, icon: link.icon, trailing: .external)
        case 6:
            switch indexPath.row {
            case 0: return makeIconRow(title: String(localized: "Privacy Policy"), subtitle: nil, icon: .symbol("hand.raised.fill", .systemBlue), trailing: .disclosure)
            case 1: return makeIconRow(title: String(localized: "License"), subtitle: nil, icon: .symbol("doc.text.fill", .systemIndigo), trailing: .disclosure)
            default: return makeIconRow(title: String(localized: "End User License Agreement"), subtitle: nil, icon: .symbol("checkmark.seal.fill", .systemTeal), trailing: .disclosure)
            }
        default:
            return makeFooterCell()
        }
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        switch indexPath.section {
        case 2:
            switch indexPath.row {
            case 0:
                HapticsPreference.impact()
                let host = UIHostingController(rootView: MobileWhatsNewSheet(showsCloseButton: true))
                present(host, animated: true)
            case 1:
                HapticsPreference.impact()
                MobileUpdateCenter.shared.checkNow()
            case 2:
                if let url = URL(string: "https://github.com/zxfccmm4/tamio/releases") { UIApplication.shared.open(url) }
            default:
                UIPasteboard.general.string = diagnosticsString
                HapticsPreference.impact()
                copiedDiagnostics = true
                tableView.reloadRows(at: [indexPath], with: .none)
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) { [weak self] in
                    self?.copiedDiagnostics = false
                    self?.tableView.reloadRows(at: [indexPath], with: .none)
                }
            }
        case 3:
            let cap = AboutCapability.all[indexPath.row]
            navigationController?.pushViewController(AboutCapabilityDetailController(capability: cap), animated: true)
        case 4:
            if let url = AboutLink.social[indexPath.row].url { UIApplication.shared.open(url) }
        case 5:
            if let url = AboutLink.acknowledgements[indexPath.row].url { UIApplication.shared.open(url) }
        case 6:
            switch indexPath.row {
            case 0: navigationController?.pushViewController(AboutPrivacyController(), animated: true)
            case 1: navigationController?.pushViewController(AboutDocumentController(resource: "LICENSE", title: String(localized: "License")), animated: true)
            default: navigationController?.pushViewController(AboutDocumentController(resource: "EULA", title: String(localized: "End User License Agreement")), animated: true)
            }
        default:
            break
        }
    }

    // MARK: Cell Builders

    private func makeHeaderCell() -> UITableViewCell {
        let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
        cell.backgroundColor = .clear
        cell.selectionStyle = .none

        let logoBtn = UIButton(type: .custom)
        let logoSize: CGFloat = 86
        logoBtn.setImage(UIImage(named: "TamioLogo"), for: .normal)
        logoBtn.imageView?.contentMode = .scaleAspectFit
        logoBtn.layer.cornerRadius = logoSize * 0.2237
        logoBtn.layer.cornerCurve = .continuous
        logoBtn.clipsToBounds = true
        logoBtn.layer.borderWidth = 0.6
        logoBtn.layer.borderColor = UIColor.label.withAlphaComponent(0.12).cgColor
        logoBtn.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            logoBtn.widthAnchor.constraint(equalToConstant: logoSize),
            logoBtn.heightAnchor.constraint(equalToConstant: logoSize),
        ])
        logoBtn.addTarget(self, action: #selector(logoTapped(_:)), for: .touchUpInside)

        let title = UILabel()
        title.text = "Tamio"
        title.font = UIFont.systemFont(ofSize: 22, weight: .bold)
        title.textColor = RXNativeColor.ink

        let sub = UILabel()
        sub.text = String(localized: "Native SSH Client & AI Fleet Ops")
        sub.font = UIFont.preferredFont(forTextStyle: .subheadline)
        sub.textColor = RXNativeColor.inkSecondary
        sub.textAlignment = .center

        var verCfg = copiedVersion ? UIButton.Configuration.rxProminentGlass() : UIButton.Configuration.rxGlass()
        if #available(iOS 26.0, *) {
            verCfg.baseBackgroundColor = copiedVersion ? UIColor.systemGreen.withAlphaComponent(0.20) : nil
        } else {
            verCfg.baseBackgroundColor = RXNativeColor.surface
        }
        verCfg.baseForegroundColor = copiedVersion ? .systemGreen : RXNativeColor.inkSecondary
        verCfg.cornerStyle = .capsule
        verCfg.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 13, bottom: 6, trailing: 13)
        verCfg.title = copiedVersion ? String(localized: "Copied") : String(localized: "Version \(formattedVersion)")
        verCfg.image = UIImage(systemName: copiedVersion ? "checkmark.circle.fill" : "doc.on.doc", withConfiguration: UIImage.SymbolConfiguration(pointSize: 11, weight: .semibold))
        verCfg.imagePlacement = .trailing
        verCfg.imagePadding = 6
        verCfg.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var out = incoming
            out.font = UIFont.monospacedDigitSystemFont(ofSize: 13, weight: .medium)
            return out
        }
        let verBtn = UIButton(configuration: verCfg)
        if #unavailable(iOS 26.0) {
            verBtn.layer.borderWidth = 0.6
            verBtn.layer.borderColor = (copiedVersion ? UIColor.systemGreen.withAlphaComponent(0.45) : UIColor.separator).cgColor
            verBtn.layer.cornerRadius = 15
        }
        verBtn.addTarget(self, action: #selector(copyVersionTapped), for: .touchUpInside)

        let tagsRow = UIStackView()
        tagsRow.axis = .horizontal
        tagsRow.spacing = 6
        for (label, tint) in [("Ghostty", UIColor.systemIndigo), ("3D Globe", .systemGreen), ("AI + MCP", .systemPurple), ("E2E Sync", .systemTeal)] {
            tagsRow.addArrangedSubview(makeTag(label: label, tint: tint))
        }

        let stack = UIStackView(arrangedSubviews: [logoBtn, title, sub, verBtn, tagsRow])
        stack.axis = .vertical
        stack.alignment = .center
        stack.spacing = 8
        stack.setCustomSpacing(10, after: logoBtn)
        stack.translatesAutoresizingMaskIntoConstraints = false
        cell.contentView.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: cell.contentView.topAnchor, constant: 10),
            stack.bottomAnchor.constraint(equalTo: cell.contentView.bottomAnchor, constant: -4),
            stack.leadingAnchor.constraint(equalTo: cell.contentView.leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: cell.contentView.trailingAnchor, constant: -16),
        ])
        return cell
    }

    private func makeTag(label: String, tint: UIColor) -> UIView {
        let pill = UIView()
        pill.backgroundColor = RXNativeColor.surface
        pill.layer.cornerRadius = 10
        pill.layer.borderWidth = 0.5
        pill.layer.borderColor = UIColor.separator.withAlphaComponent(0.4).cgColor

        let dot = UIView()
        dot.backgroundColor = tint
        dot.layer.cornerRadius = 2.5
        dot.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([dot.widthAnchor.constraint(equalToConstant: 5), dot.heightAnchor.constraint(equalToConstant: 5)])

        let lbl = UILabel()
        lbl.text = label
        lbl.font = UIFont.systemFont(ofSize: 10.5, weight: .medium)
        lbl.textColor = RXNativeColor.inkSecondary

        let row = UIStackView(arrangedSubviews: [dot, lbl])
        row.axis = .horizontal
        row.alignment = .center
        row.spacing = 4
        row.translatesAutoresizingMaskIntoConstraints = false
        pill.addSubview(row)
        NSLayoutConstraint.activate([
            row.topAnchor.constraint(equalTo: pill.topAnchor, constant: 4),
            row.bottomAnchor.constraint(equalTo: pill.bottomAnchor, constant: -4),
            row.leadingAnchor.constraint(equalTo: pill.leadingAnchor, constant: 8),
            row.trailingAnchor.constraint(equalTo: pill.trailingAnchor, constant: -8),
        ])
        return pill
    }

    private func makeOverviewCell() -> UITableViewCell {
        let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
        cell.backgroundColor = RXNativeColor.surface
        cell.selectionStyle = .none

        let p1 = UILabel()
        p1.text = String(localized: "Tamio is a native SSH client and AI-powered server operations hub for iOS, iPadOS, and macOS—combining a GPU-accelerated Ghostty terminal, 4K 3D Globe fleet overview, agentless live telemetry with animated charts, concurrent SFTP, end-to-end encrypted iCloud sync, and an in-app AI Fleet Assistant.")
        p1.font = UIFont.preferredFont(forTextStyle: .subheadline)
        p1.textColor = RXNativeColor.ink
        p1.numberOfLines = 0

        let p2 = UILabel()
        p2.text = String(localized: "Actively developed on top of missuo/tamio with non-jailbreak iGhostVT mobile terminal ergonomics, Apple Shortcuts, and Live Activities.")
        p2.font = UIFont.preferredFont(forTextStyle: .footnote)
        p2.textColor = RXNativeColor.inkSecondary
        p2.numberOfLines = 0

        let stack = UIStackView(arrangedSubviews: [p1, p2])
        stack.axis = .vertical
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        cell.contentView.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: cell.contentView.topAnchor, constant: 12),
            stack.bottomAnchor.constraint(equalTo: cell.contentView.bottomAnchor, constant: -12),
            stack.leadingAnchor.constraint(equalTo: cell.contentView.leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: cell.contentView.trailingAnchor, constant: -16),
        ])
        return cell
    }

    private func makeReleaseCell(row: Int) -> UITableViewCell {
        switch row {
        case 0:
            return makeIconRow(title: String(localized: "What’s New"), subtitle: nil, icon: .symbol("sparkles", .systemIndigo), trailing: .badge("v\(WhatsNewCatalog.currentAppVersion)", RXNativeColor.accent))
        case 1:
            let trailing: RowTrailing = updateBadge.available.map { .badge("v\($0)", RXNativeColor.accent) } ?? .disclosure
            return makeIconRow(title: String(localized: "Software Update"), subtitle: nil, icon: .symbol("arrow.down.circle.fill", RXNativeColor.accent), trailing: trailing)
        case 2:
            return makeIconRow(title: String(localized: "Release Notes"), subtitle: "github.com/zxfccmm4/tamio/releases", icon: .symbol("doc.plaintext.fill", .systemBlue), trailing: .external)
        default:
            return makeIconRow(
                title: String(localized: "Copy System Info"),
                subtitle: diagnosticsString,
                icon: .symbol(copiedDiagnostics ? "checkmark.circle.fill" : "cpu.fill", copiedDiagnostics ? .systemGreen : .systemTeal),
                trailing: copiedDiagnostics ? .text(String(localized: "Copied"), .systemGreen) : .symbol("doc.on.doc")
            )
        }
    }

    private func makeFooterCell() -> UITableViewCell {
        let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
        cell.backgroundColor = .clear
        cell.selectionStyle = .none

        let heart = UIImageView(image: UIImage(systemName: "heart.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 12, weight: .semibold)))
        heart.tintColor = .systemRed
        heart.contentMode = .scaleAspectFit
        heart.setContentHuggingPriority(.required, for: .horizontal)
        heart.setContentCompressionResistancePriority(.required, for: .horizontal)
        let love = UILabel()
        love.text = String(localized: "Made with love by Steve")
        love.font = UIFont.preferredFont(forTextStyle: .footnote)
        love.textColor = RXNativeColor.inkSecondary

        let row = UIStackView(arrangedSubviews: [heart, love])
        row.axis = .horizontal
        row.alignment = .center
        row.spacing = 5

        let copy = UILabel()
        copy.text = "© 2026 MOE AI LLC · MIT License"
        copy.font = UIFont.preferredFont(forTextStyle: .caption2)
        copy.textColor = RXNativeColor.inkTertiary

        let stack = UIStackView(arrangedSubviews: [row, copy])
        stack.axis = .vertical
        stack.alignment = .center
        stack.spacing = 6
        stack.translatesAutoresizingMaskIntoConstraints = false
        cell.contentView.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: cell.contentView.topAnchor, constant: 4),
            stack.bottomAnchor.constraint(equalTo: cell.contentView.bottomAnchor, constant: -10),
            stack.centerXAnchor.constraint(equalTo: cell.contentView.centerXAnchor),
        ])
        return cell
    }

    private enum RowTrailing {
        case disclosure, external, badge(String, UIColor), text(String, UIColor), symbol(String)
    }

    private func makeIconRow(title: String, subtitle: String?, icon: AboutLink.Icon, trailing: RowTrailing) -> UITableViewCell {
        let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
        cell.backgroundColor = RXNativeColor.surface

        let badge = makeIconView(icon)
        let titleLbl = UILabel()
        titleLbl.text = title
        titleLbl.font = RXNativeFont.body
        titleLbl.textColor = RXNativeColor.ink
        titleLbl.numberOfLines = 0

        let textStack = UIStackView(arrangedSubviews: [titleLbl])
        textStack.axis = .vertical
        textStack.spacing = 2
        if let subtitle {
            let subLbl = UILabel()
            subLbl.text = subtitle
            subLbl.font = UIFont.preferredFont(forTextStyle: .footnote)
            subLbl.textColor = RXNativeColor.inkSecondary
            subLbl.numberOfLines = 0
            textStack.addArrangedSubview(subLbl)
        }

        let row = UIStackView(arrangedSubviews: [badge, textStack])
        row.axis = .horizontal
        row.alignment = .center
        row.spacing = 12
        row.translatesAutoresizingMaskIntoConstraints = false

        switch trailing {
        case .disclosure:
            cell.accessoryType = .disclosureIndicator
        case .external:
            let iv = UIImageView(image: UIImage(systemName: "arrow.up.right", withConfiguration: UIImage.SymbolConfiguration(pointSize: 12, weight: .semibold)))
            iv.tintColor = RXNativeColor.inkTertiary
            iv.contentMode = .scaleAspectFit
            iv.setContentHuggingPriority(.required, for: .horizontal)
            iv.setContentCompressionResistancePriority(.required, for: .horizontal)
            row.addArrangedSubview(iv)
        case let .badge(text, color):
            let pill = UILabel()
            pill.text = "  \(text)  "
            pill.font = UIFont.monospacedDigitSystemFont(ofSize: 11, weight: .semibold)
            pill.textColor = color
            pill.backgroundColor = color.withAlphaComponent(0.14)
            pill.layer.cornerRadius = 9
            pill.clipsToBounds = true
            pill.setContentHuggingPriority(.required, for: .horizontal)
            pill.heightAnchor.constraint(equalToConstant: 20).isActive = true
            row.addArrangedSubview(pill)
            cell.accessoryType = .disclosureIndicator
        case let .text(text, color):
            let lbl = UILabel()
            lbl.text = text
            lbl.font = UIFont.systemFont(ofSize: 12, weight: .semibold)
            lbl.textColor = color
            lbl.setContentHuggingPriority(.required, for: .horizontal)
            row.addArrangedSubview(lbl)
        case let .symbol(name):
            let iv = UIImageView(image: UIImage(systemName: name, withConfiguration: UIImage.SymbolConfiguration(pointSize: 12, weight: .semibold)))
            iv.tintColor = RXNativeColor.inkTertiary
            iv.contentMode = .scaleAspectFit
            iv.setContentHuggingPriority(.required, for: .horizontal)
            iv.setContentCompressionResistancePriority(.required, for: .horizontal)
            row.addArrangedSubview(iv)
        }

        cell.contentView.addSubview(row)
        NSLayoutConstraint.activate([
            row.topAnchor.constraint(equalTo: cell.contentView.topAnchor, constant: 10),
            row.bottomAnchor.constraint(equalTo: cell.contentView.bottomAnchor, constant: -10),
            row.leadingAnchor.constraint(equalTo: cell.contentView.leadingAnchor, constant: 16),
            row.trailingAnchor.constraint(equalTo: cell.contentView.trailingAnchor, constant: -12),
        ])
        return cell
    }

    private func makeIconView(_ icon: AboutLink.Icon) -> UIView {
        let size: CGFloat = 30
        let box = UIView()
        box.layer.cornerRadius = size * 0.28
        box.layer.cornerCurve = .continuous
        box.clipsToBounds = true
        box.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([box.widthAnchor.constraint(equalToConstant: size), box.heightAnchor.constraint(equalToConstant: size)])

        let iv = UIImageView()
        iv.contentMode = .scaleAspectFit
        iv.translatesAutoresizingMaskIntoConstraints = false
        box.addSubview(iv)

        switch icon {
        case let .symbol(name, tint):
            box.backgroundColor = tint.withAlphaComponent(0.15)
            iv.image = UIImage(systemName: name, withConfiguration: UIImage.SymbolConfiguration(pointSize: 14, weight: .semibold))
            iv.tintColor = tint
            iv.setContentHuggingPriority(.required, for: .horizontal)
            iv.setContentCompressionResistancePriority(.required, for: .horizontal)
            NSLayoutConstraint.activate([iv.centerXAnchor.constraint(equalTo: box.centerXAnchor), iv.centerYAnchor.constraint(equalTo: box.centerYAnchor)])
        case .github:
            let dark = traitCollection.userInterfaceStyle == .dark
            box.backgroundColor = UIColor.label.withAlphaComponent(dark ? 0.14 : 0.08)
            iv.image = UIImage(named: dark ? "github-mark-white" : "github-mark")
            NSLayoutConstraint.activate([iv.widthAnchor.constraint(equalToConstant: 17), iv.heightAnchor.constraint(equalToConstant: 17), iv.centerXAnchor.constraint(equalTo: box.centerXAnchor), iv.centerYAnchor.constraint(equalTo: box.centerYAnchor)])
        case let .asset(name):
            if name == "symbol.twitter.icon" {
                box.backgroundColor = UIColor(white: 0.15, alpha: 1)
                iv.image = UIImage(named: name)?.withRenderingMode(.alwaysTemplate)
                iv.tintColor = .white
                NSLayoutConstraint.activate([iv.widthAnchor.constraint(equalToConstant: 15), iv.heightAnchor.constraint(equalToConstant: 15), iv.centerXAnchor.constraint(equalTo: box.centerXAnchor), iv.centerYAnchor.constraint(equalTo: box.centerYAnchor)])
            } else {
                iv.image = UIImage(named: name)
                iv.contentMode = .scaleAspectFill
                NSLayoutConstraint.activate([iv.topAnchor.constraint(equalTo: box.topAnchor), iv.bottomAnchor.constraint(equalTo: box.bottomAnchor), iv.leadingAnchor.constraint(equalTo: box.leadingAnchor), iv.trailingAnchor.constraint(equalTo: box.trailingAnchor)])
            }
        }
        return box
    }

    @objc private func logoTapped(_ sender: UIButton) {
        HapticsPreference.impact()
        guard !UIAccessibility.isReduceMotionEnabled else { return }
        UIView.animate(withDuration: 0.18, delay: 0, usingSpringWithDamping: 0.5, initialSpringVelocity: 0.8) {
            sender.transform = CGAffineTransform(rotationAngle: 0.14).scaledBy(x: 1.04, y: 1.04)
        } completion: { _ in
            UIView.animate(withDuration: 0.35, delay: 0.08, usingSpringWithDamping: 0.45, initialSpringVelocity: 0.5) {
                sender.transform = .identity
            }
        }
    }

    @objc private func copyVersionTapped() {
        UIPasteboard.general.string = "Tamio \(formattedVersion)"
        HapticsPreference.impact()
        copiedVersion = true
        tableView.reloadRows(at: [IndexPath(row: 0, section: 0)], with: .none)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            self?.copiedVersion = false
            self?.tableView.reloadRows(at: [IndexPath(row: 0, section: 0)], with: .none)
        }
    }
}

// MARK: - Detail View Controllers (Pure UIKit)

@MainActor
private final class AboutCapabilityDetailController: UITableViewController {
    private let capability: AboutCapability

    init(capability: AboutCapability) {
        self.capability = capability
        super.init(style: .insetGrouped)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        tableView.applySoftTopEdgeEffect()
        title = capability.title
        tableView.backgroundColor = RXNativeColor.window
        tableView.rowHeight = UITableView.automaticDimension
        tableView.estimatedRowHeight = 52
    }

    override func numberOfSections(in _: UITableView) -> Int {
        capability.docsURL == nil ? 3 : 4
    }

    override func tableView(_: UITableView, titleForHeaderInSection section: Int) -> String? {
        switch section {
        case 1: String(localized: "Overview")
        case 2: String(localized: "Highlights")
        case 3: String(localized: "Resources")
        default: nil
        }
    }

    override func tableView(_: UITableView, numberOfRowsInSection section: Int) -> Int {
        section == 2 ? capability.highlights.count : 1
    }

    override func tableView(_: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = UITableViewCell(style: .subtitle, reuseIdentifier: nil)
        cell.backgroundColor = RXNativeColor.surface
        cell.selectionStyle = indexPath.section == 3 ? .default : .none
        switch indexPath.section {
        case 0:
            cell.backgroundColor = .clear
            let iv = UIImageView(image: UIImage(systemName: capability.symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 32, weight: .semibold)))
            iv.tintColor = capability.tint
            iv.contentMode = .scaleAspectFit
            iv.setContentHuggingPriority(.required, for: .horizontal)
            iv.setContentCompressionResistancePriority(.required, for: .horizontal)
            let t = UILabel(); t.text = capability.title; t.font = UIFont.systemFont(ofSize: 22, weight: .bold); t.textColor = RXNativeColor.ink; t.textAlignment = .center
            let s = UILabel(); s.text = capability.subtitle; s.font = UIFont.preferredFont(forTextStyle: .subheadline); s.textColor = RXNativeColor.inkSecondary; s.textAlignment = .center; s.numberOfLines = 0
            let stack = UIStackView(arrangedSubviews: [iv, t, s]); stack.axis = .vertical; stack.alignment = .center; stack.spacing = 8; stack.translatesAutoresizingMaskIntoConstraints = false
            cell.contentView.addSubview(stack)
            NSLayoutConstraint.activate([
                stack.topAnchor.constraint(equalTo: cell.contentView.topAnchor, constant: 12),
                stack.bottomAnchor.constraint(equalTo: cell.contentView.bottomAnchor, constant: -4),
                stack.leadingAnchor.constraint(equalTo: cell.contentView.leadingAnchor, constant: 16),
                stack.trailingAnchor.constraint(equalTo: cell.contentView.trailingAnchor, constant: -16),
            ])
        case 1:
            cell.textLabel?.text = capability.detail
            cell.textLabel?.numberOfLines = 0
            cell.textLabel?.font = RXNativeFont.body
        case 2:
            var cfg = cell.defaultContentConfiguration()
            cfg.image = UIImage(systemName: "checkmark.circle.fill")
            cfg.imageProperties.preferredSymbolConfiguration = .init(pointSize: 16, weight: .semibold)
            cfg.imageProperties.maximumSize = CGSize(width: 22, height: 22)
            cfg.imageProperties.tintColor = capability.tint
            cfg.text = capability.highlights[indexPath.row]
            cfg.textProperties.numberOfLines = 0
            cfg.textProperties.color = RXNativeColor.ink
            cell.contentConfiguration = cfg
        default:
            var cfg = cell.defaultContentConfiguration()
            cfg.image = UIImage(systemName: "safari.fill")
            cfg.imageProperties.preferredSymbolConfiguration = .init(pointSize: 16, weight: .semibold)
            cfg.imageProperties.maximumSize = CGSize(width: 22, height: 22)
            cfg.imageProperties.tintColor = .systemBlue
            cfg.text = String(localized: "Learn More")
            cfg.secondaryText = capability.docsURL?.host()
            cfg.secondaryTextProperties.color = RXNativeColor.inkSecondary
            cell.contentConfiguration = cfg
            cell.accessoryType = .disclosureIndicator
        }
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        if indexPath.section == 3, let url = capability.docsURL {
            UIApplication.shared.open(url)
        }
    }
}

@MainActor
private final class AboutPrivacyController: UITableViewController {
    private let items: [(String, UIColor, String, String)] = [
        ("key.fill", .systemOrange, String(localized: "Local Keychain storage"), String(localized: "All SSH passwords, private keys, passphrases, and AI API keys are stored exclusively in your device Keychain and never leave your control.")),
        ("network", .systemBlue, String(localized: "Direct server connections"), String(localized: "SSH, SFTP, and server monitoring traffic goes directly from your device to your servers with no relay or third-party proxy.")),
        ("sparkles", .systemPurple, String(localized: "Approval-gated AI & MCP"), String(localized: "When you use the AI Assistant with a remote provider, only your prompts and approved tool outputs are sent to the provider you configured—never passwords or private keys.")),
        ("icloud.fill", .systemTeal, String(localized: "End-to-end encrypted iCloud Sync"), String(localized: "Optional iCloud Sync encrypts your server inventory end-to-end before storing it in your private Apple iCloud account.")),
        ("hand.raised.fill", .systemGreen, String(localized: "Zero tracking"), String(localized: "Tamio collects zero analytics, zero crash tracking, and zero advertising telemetry.")),
    ]

    init() { super.init(style: .insetGrouped) }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        tableView.applySoftTopEdgeEffect()
        title = String(localized: "Privacy Policy")
        tableView.backgroundColor = RXNativeColor.window
        tableView.rowHeight = UITableView.automaticDimension
        tableView.estimatedRowHeight = 68
    }

    override func tableView(_: UITableView, numberOfRowsInSection _: Int) -> Int { items.count }

    override func tableView(_: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = UITableViewCell(style: .subtitle, reuseIdentifier: nil)
        cell.backgroundColor = RXNativeColor.surface
        cell.selectionStyle = .none
        let item = items[indexPath.row]
        var cfg = cell.defaultContentConfiguration()
        cfg.image = UIImage(systemName: item.0)
        cfg.imageProperties.preferredSymbolConfiguration = .init(pointSize: 17, weight: .semibold)
        cfg.imageProperties.maximumSize = CGSize(width: 24, height: 24)
        cfg.imageProperties.tintColor = item.1
        cfg.imageToTextPadding = 12
        cfg.text = item.2
        cfg.textProperties.font = UIFont.preferredFont(forTextStyle: .subheadline).withWeight(.semibold)
        cfg.textProperties.color = RXNativeColor.ink
        cfg.secondaryText = item.3
        cfg.secondaryTextProperties.numberOfLines = 0
        cfg.secondaryTextProperties.font = UIFont.preferredFont(forTextStyle: .footnote)
        cfg.secondaryTextProperties.color = RXNativeColor.inkSecondary
        cell.contentConfiguration = cfg
        return cell
    }
}

@MainActor
private final class AboutDocumentController: UIViewController {
    private let resource: String
    private let docTitle: String

    init(resource: String, title: String) {
        self.resource = resource
        docTitle = title
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = docTitle
        view.backgroundColor = RXNativeColor.window

        let textView = UITextView()
        textView.applySoftTopEdgeEffect()
        textView.translatesAutoresizingMaskIntoConstraints = false
        textView.isEditable = false
        textView.backgroundColor = RXNativeColor.surface
        textView.layer.cornerRadius = 16
        textView.layer.cornerCurve = .continuous
        textView.textContainerInset = UIEdgeInsets(top: 16, left: 16, bottom: 16, right: 16)
        textView.font = RXNativeFont.body
        textView.textColor = RXNativeColor.inkSecondary
        if let url = Bundle.main.url(forResource: resource, withExtension: nil),
           let text = try? String(contentsOf: url, encoding: .utf8)
        {
            textView.text = text
        } else {
            textView.text = String(localized: "The text could not be loaded.")
        }
        view.addSubview(textView)
        NSLayoutConstraint.activate([
            textView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 12),
            textView.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -12),
            textView.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            textView.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),
        ])
    }
}

private extension UIFont {
    func withWeight(_ weight: UIFont.Weight) -> UIFont {
        UIFont(descriptor: fontDescriptor.addingAttributes([.traits: [UIFontDescriptor.TraitKey.weight: weight]]), size: pointSize)
    }
}
