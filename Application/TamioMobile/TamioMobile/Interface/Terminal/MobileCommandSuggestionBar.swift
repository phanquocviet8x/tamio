//
//  MobileCommandSuggestionBar.swift
//  TamioMobile
//
//  Pure UIKit horizontal command history suggestion strip for iOS terminals
//  plus the active REC session-log pill and saved logs browser sheet.
//

import SwiftUI
import TamioDesign
import TamioModule
import TamioTerminal
import UIKit

// MARK: - Command History Suggestion Bar

struct MobileCommandSuggestionBarHost: View {
    @ObservedObject var context: TerminalContext
    let isDarkBackground: Bool

    var body: some View {
        if CommandHistoryStore.isEnabled,
           context.remoteType != .local,
           !context.closed,
           !context.commandSuggestions.isEmpty
        {
            MobileCommandSuggestionBarBridge(
                query: context.commandQuery,
                items: context.commandSuggestions,
                isDarkBackground: isDarkBackground,
                onSelect: { [weak context] item in
                    context?.acceptCommandSuggestion(item)
                },
                onDismiss: { [weak context] in
                    context?.dismissCommandSuggestions()
                }
            )
            .frame(height: 38)
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }
}

private struct MobileCommandSuggestionBarBridge: UIViewRepresentable {
    let query: String
    let items: [TerminalCommandSuggestion]
    let isDarkBackground: Bool
    let onSelect: (TerminalCommandSuggestion) -> Void
    let onDismiss: () -> Void

    func makeUIView(context _: Context) -> MobileCommandSuggestionBarUIView {
        MobileCommandSuggestionBarUIView()
    }

    func updateUIView(_ uiView: MobileCommandSuggestionBarUIView, context _: Context) {
        uiView.overrideUserInterfaceStyle = isDarkBackground ? .dark : .light
        uiView.configure(query: query, items: items, onSelect: onSelect, onDismiss: onDismiss)
    }
}

@MainActor
private final class MobileCommandSuggestionBarUIView: UIView {
    private let hairline = UIView()
    private let icon = UIImageView(image: UIImage(systemName: "clock.arrow.circlepath"))
    private let scroll = UIScrollView()
    private let stack = UIStackView()
    private let dismissBtn = UIButton(type: .system)
    private var chipPool: [SuggestionChipControl] = []
    private var lastSignature = ""
    private var onSelect: ((TerminalCommandSuggestion) -> Void)?
    private var onDismiss: (() -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = UIColor.secondarySystemBackground.withAlphaComponent(0.92)

        hairline.backgroundColor = UIColor.label.withAlphaComponent(0.10)
        hairline.translatesAutoresizingMaskIntoConstraints = false

        icon.tintColor = RXNativeColor.accent
        icon.preferredSymbolConfiguration = .init(pointSize: 12, weight: .semibold)
        icon.contentMode = .scaleAspectFit
        icon.translatesAutoresizingMaskIntoConstraints = false

        scroll.showsHorizontalScrollIndicator = false
        scroll.alwaysBounceHorizontal = true
        scroll.translatesAutoresizingMaskIntoConstraints = false

        stack.axis = .horizontal
        stack.alignment = .center
        stack.spacing = 6
        stack.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(stack)

        var xCfg = UIButton.Configuration.plain()
        xCfg.image = UIImage(systemName: "xmark.circle.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 14, weight: .medium))
        xCfg.baseForegroundColor = .tertiaryLabel
        xCfg.contentInsets = .zero
        dismissBtn.configuration = xCfg
        dismissBtn.accessibilityLabel = String(localized: "Dismiss suggestions")
        dismissBtn.translatesAutoresizingMaskIntoConstraints = false
        dismissBtn.addAction(UIAction { [weak self] _ in
            HapticsPreference.impact()
            self?.onDismiss?()
        }, for: .touchUpInside)

        addSubview(hairline)
        addSubview(icon)
        addSubview(scroll)
        addSubview(dismissBtn)

        NSLayoutConstraint.activate([
            hairline.topAnchor.constraint(equalTo: topAnchor),
            hairline.leadingAnchor.constraint(equalTo: leadingAnchor),
            hairline.trailingAnchor.constraint(equalTo: trailingAnchor),
            hairline.heightAnchor.constraint(equalToConstant: 0.5),

            icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            icon.centerYAnchor.constraint(equalTo: centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 16),
            icon.heightAnchor.constraint(equalToConstant: 16),

            scroll.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 6),
            scroll.trailingAnchor.constraint(equalTo: dismissBtn.leadingAnchor, constant: -4),
            scroll.topAnchor.constraint(equalTo: hairline.bottomAnchor),
            scroll.bottomAnchor.constraint(equalTo: bottomAnchor),

            stack.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: 2),
            stack.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -6),
            stack.centerYAnchor.constraint(equalTo: scroll.frameLayoutGuide.centerYAnchor),
            stack.heightAnchor.constraint(equalToConstant: 28),

            dismissBtn.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            dismissBtn.centerYAnchor.constraint(equalTo: centerYAnchor),
            dismissBtn.widthAnchor.constraint(equalToConstant: 26),
            dismissBtn.heightAnchor.constraint(equalToConstant: 26),
        ])
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    func configure(
        query: String,
        items: [TerminalCommandSuggestion],
        onSelect: @escaping (TerminalCommandSuggestion) -> Void,
        onDismiss: @escaping () -> Void
    ) {
        self.onSelect = onSelect
        self.onDismiss = onDismiss

        let visible = Array(items.prefix(8))
        let sig = query + "|" + visible.map { "\($0.command):\($0.count):\($0.isPrefix)" }.joined(separator: "\u{1F}")
        guard sig != lastSignature else { return }
        lastSignature = sig

        while chipPool.count < visible.count {
            let chip = SuggestionChipControl()
            chip.addTarget(self, action: #selector(chipTapped(_:)), for: .touchUpInside)
            chipPool.append(chip)
            stack.addArrangedSubview(chip)
        }

        for (index, chip) in chipPool.enumerated() {
            if index < visible.count {
                let item = visible[index]
                chip.tag = index
                chip.configure(item: item, isTopMatch: index == 0)
                chip.isHidden = false
            } else {
                chip.isHidden = true
                chip.suggestion = nil
            }
        }
        scroll.setContentOffset(.zero, animated: false)
    }

    @objc private func chipTapped(_ sender: SuggestionChipControl) {
        guard let item = sender.suggestion else { return }
        UISelectionFeedbackGenerator().selectionChanged()
        onSelect?(item)
    }
}

@MainActor
private final class SuggestionChipControl: UIControl {
    var suggestion: TerminalCommandSuggestion?
    private let commandLabel = UILabel()
    private let countLabel = UILabel()

    override init(frame: CGRect) {
        super.init(frame: frame)
        layer.cornerRadius = 14
        layer.cornerCurve = .continuous
        layer.borderWidth = 0.75

        commandLabel.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        commandLabel.numberOfLines = 1
        commandLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        countLabel.font = .monospacedDigitSystemFont(ofSize: 10, weight: .semibold)
        countLabel.textColor = .secondaryLabel
        countLabel.setContentHuggingPriority(.required, for: .horizontal)
        countLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        let row = UIStackView(arrangedSubviews: [commandLabel, countLabel])
        row.axis = .horizontal
        row.alignment = .center
        row.spacing = 5
        row.isUserInteractionEnabled = false
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 28),
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            row.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    override var isHighlighted: Bool {
        didSet {
            alpha = isHighlighted ? 0.65 : 1.0
        }
    }

    func configure(item: TerminalCommandSuggestion, isTopMatch: Bool) {
        suggestion = item
        backgroundColor = isTopMatch
            ? RXNativeColor.accent.withAlphaComponent(0.16)
            : UIColor.tertiarySystemBackground.withAlphaComponent(0.85)
        layer.borderColor = (isTopMatch
            ? RXNativeColor.accent.withAlphaComponent(0.45)
            : UIColor.label.withAlphaComponent(0.12)).cgColor

        let normalFont = UIFont.monospacedSystemFont(ofSize: 12, weight: .regular)
        let boldFont = UIFont.monospacedSystemFont(ofSize: 12, weight: .bold)
        let attr = NSMutableAttributedString(
            string: item.command,
            attributes: [.font: normalFont, .foregroundColor: UIColor.label]
        )
        let utf16Count = attr.length
        for idx in item.matchedIndices where idx >= 0 && idx < utf16Count {
            attr.addAttributes(
                [.font: boldFont, .foregroundColor: RXNativeColor.accent],
                range: NSRange(location: idx, length: 1)
            )
        }
        commandLabel.attributedText = attr

        if item.count > 1 {
            countLabel.text = "×\(item.count)"
            countLabel.isHidden = false
        } else {
            countLabel.text = nil
            countLabel.isHidden = true
        }
        accessibilityLabel = item.command
    }
}

// MARK: - Session Log Helpers & Browser

@MainActor
enum SessionLogUIHelper {
    static func toggleLogging(for context: TerminalContext) {
        HapticsPreference.impact()
        do {
            _ = try context.toggleSessionLog()
        } catch {
            UIBridge.presentError(with: error.localizedDescription)
        }
    }

    static func shareLogFile(at url: URL) {
        guard FileManager.default.fileExists(atPath: url.path) else {
            UIBridge.presentError(with: String(localized: "Log file was not found."))
            return
        }
        let activity = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        guard let presenter = UIWindow.shutUpKeyWindow?.topMostViewController else { return }
        activity.popoverPresentationController?.sourceView = presenter.view
        activity.popoverPresentationController?.sourceRect = CGRect(
            x: presenter.view.bounds.midX,
            y: presenter.view.bounds.midY,
            width: 1,
            height: 1
        )
        presenter.present(activity, animated: true)
    }

    static func presentLogsBrowser() {
        guard let presenter = UIWindow.shutUpKeyWindow?.topMostViewController else { return }
        let vc = SessionLogsTableController()
        vc.navigationItem.rightBarButtonItem = UIBarButtonItem(
            systemItem: .done,
            primaryAction: UIAction { [weak vc] _ in vc?.dismiss(animated: true) }
        )
        let nav = UINavigationController(rootViewController: vc)
        presenter.present(nav, animated: true)
    }

    static func presentTemplateEditor(from presenter: UIViewController, onUpdated: @escaping () -> Void) {
        let alert = UIAlertController(
            title: String(localized: "Log Filename Format"),
            message: String(localized: "Supports {name}, {host}, {date}, and {time}."),
            preferredStyle: .alert
        )
        alert.addTextField { field in
            field.text = SessionLogSettings.filenameTemplate
            field.placeholder = SessionLogSettings.defaultFilenameTemplate
            field.autocorrectionType = .no
            field.autocapitalizationType = .none
            field.font = .monospacedSystemFont(ofSize: 13, weight: .regular)
        }
        alert.addAction(UIAlertAction(title: String(localized: "Reset Default"), style: .default) { _ in
            SessionLogSettings.filenameTemplate = SessionLogSettings.defaultFilenameTemplate
            onUpdated()
        })
        alert.addAction(UIAlertAction(title: String(localized: "Cancel"), style: .cancel))
        alert.addAction(UIAlertAction(title: String(localized: "Save"), style: .default) { [weak alert] _ in
            let text = alert?.textFields?.first?.text ?? ""
            SessionLogSettings.filenameTemplate = text
            onUpdated()
        })
        presenter.present(alert, animated: true)
    }
}

@MainActor
final class SessionLogsTableController: UITableViewController {
    private var files: [URL] = []
    private let formatter: ByteCountFormatter = {
        let fmt = ByteCountFormatter()
        fmt.countStyle = .file
        return fmt
    }()
    private let dateFormatter: DateFormatter = {
        let fmt = DateFormatter()
        fmt.dateStyle = .medium
        fmt.timeStyle = .short
        return fmt
    }()

    init() {
        super.init(style: .insetGrouped)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        tableView.applySoftTopEdgeEffect()
        title = String(localized: "Session Logs")
        tableView.backgroundColor = .systemGroupedBackground
        reloadFiles()
    }

    private func reloadFiles() {
        let dir = SessionLogSettings.resolvedDirectoryURL()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        files = SessionLogSettings.savedLogFiles(in: dir)
        if files.isEmpty {
            let empty = UILabel()
            empty.text = String(localized: "No session logs saved yet.")
            empty.font = .preferredFont(forTextStyle: .subheadline)
            empty.textColor = .secondaryLabel
            empty.textAlignment = .center
            tableView.backgroundView = empty
        } else {
            tableView.backgroundView = nil
        }
        tableView.reloadData()
    }

    override func numberOfSections(in _: UITableView) -> Int { 1 }

    override func tableView(_: UITableView, numberOfRowsInSection _: Int) -> Int {
        files.count
    }

    override func tableView(_: UITableView, titleForFooterInSection _: Int) -> String? {
        String(localized: "Saved in Files › On My iPhone › Tamio › SessionLogs.")
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "log") ?? UITableViewCell(style: .subtitle, reuseIdentifier: "log")
        let url = files[indexPath.row]
        var config = cell.defaultContentConfiguration()
        config.text = url.lastPathComponent
        config.textProperties.font = .monospacedSystemFont(ofSize: 13, weight: .medium)
        config.textProperties.numberOfLines = 0
        let vals = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        let sizeText = vals?.fileSize.map { formatter.string(fromByteCount: Int64($0)) } ?? ""
        let dateText = vals?.contentModificationDate.map { dateFormatter.string(from: $0) } ?? ""
        config.secondaryText = [dateText, sizeText].filter { !$0.isEmpty }.joined(separator: " · ")
        config.secondaryTextProperties.color = .secondaryLabel
        config.image = UIImage(systemName: "doc.text")
        config.imageProperties.tintColor = RXNativeColor.accent
        cell.contentConfiguration = config
        cell.accessoryType = .disclosureIndicator
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        let url = files[indexPath.row]
        SessionLogUIHelper.shareLogFile(at: url)
    }

    override func tableView(_: UITableView, trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath) -> UISwipeActionsConfiguration? {
        let url = files[indexPath.row]
        let delete = UIContextualAction(style: .destructive, title: String(localized: "Delete")) { [weak self] _, _, done in
            try? FileManager.default.removeItem(at: url)
            self?.reloadFiles()
            done(true)
        }
        return UISwipeActionsConfiguration(actions: [delete])
    }
}
