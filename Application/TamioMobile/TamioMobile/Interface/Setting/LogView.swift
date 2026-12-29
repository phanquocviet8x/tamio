//
//  LogView.swift
//  TamioMobile
//
//  Diagnostic log stream inspired by clean high-density iOS inspection lists:
//  - Large title with circular Actions (`...`) and Search toolbar buttons
//  - Composable `+ Add Filter` pill strip with removable active filter chips
//  - Edge-to-edge plain rows: framed subsystem icon, colored status dot + inline
//    module/context metadata, full unwrapped headline, bottom tag + `#seq HH:mm:ss`,
//    and disclosure chevron pushing a structured Detail Inspector view.
//

import Combine
import SwiftUI
import TamioDesign
import TamioModule
import UIKit

// MARK: - Thin Bridge (used by MoreView NavigationStack)

struct LogView: View {
    var body: some View {
        DiagnosticLogVCBridge()
            .ignoresSafeArea()
            .appleGroupedBackground()
            .navigationTitle("Diagnostic Logs")
            .navigationBarTitleDisplayMode(.large)
    }
}

private struct DiagnosticLogVCBridge: UIViewControllerRepresentable {
    func makeUIViewController(context _: Context) -> DiagnosticLogViewController {
        DiagnosticLogViewController(managesNavigationItem: true)
    }

    func updateUIViewController(_: DiagnosticLogViewController, context _: Context) {}
}

// MARK: - Pure UIKit Diagnostic Logs Screen

@MainActor
final class DiagnosticLogViewController: UIViewController, UISearchResultsUpdating {
    private let model: DiagnosticLogStore
    private let managesNavigationItem: Bool
    nonisolated(unsafe) private var cancellable: AnyCancellable?
    private var renderScheduled = false
    private var lastChipsKey = ""
    private var copiedAll = false
    nonisolated(unsafe) private var copyResetTask: Task<Void, Never>?

    private let filterScroll = UIScrollView()
    private let filterStack = UIStackView()
    private let divider = UIView()
    private let tableVC = MobileDiagnosticLogTableController()
    private let emptyContainer = UIView()
    private var emptyView: UIContentUnavailableView?
    private let searchController = UISearchController(searchResultsController: nil)
    private weak var actionsBarItem: UIBarButtonItem?

    private var hasActiveToolbarState: Bool {
        model.filter.isActive || model.source != .current || !model.liveFollow
    }

    init(model: DiagnosticLogStore = DiagnosticLogStore(), managesNavigationItem: Bool = true) {
        self.model = model
        self.managesNavigationItem = managesNavigationItem
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    deinit {
        cancellable?.cancel()
        copyResetTask?.cancel()
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemGroupedBackground

        if managesNavigationItem {
            navigationItem.title = String(localized: "Diagnostic Logs")
            searchController.obscuresBackgroundDuringPresentation = false
            searchController.searchResultsUpdater = self
            searchController.searchBar.placeholder = String(localized: "Search logs, module, or #line")
            navigationItem.searchController = searchController
            navigationItem.hidesSearchBarWhenScrolling = true

            let actionsBtn = UIBarButtonItem(
                image: UIImage(systemName: "ellipsis"),
                menu: makeActionsMenu()
            )
            actionsBtn.accessibilityLabel = String(localized: "Actions")
            actionsBarItem = actionsBtn
            let searchBtn = UIBarButtonItem(
                image: UIImage(systemName: "magnifyingglass"),
                style: .plain,
                target: self,
                action: #selector(activateSearch)
            )
            searchBtn.accessibilityLabel = String(localized: "Search")
            navigationItem.rightBarButtonItems = [searchBtn, actionsBtn]
        }

        filterScroll.showsHorizontalScrollIndicator = false
        filterScroll.alwaysBounceHorizontal = false
        filterScroll.translatesAutoresizingMaskIntoConstraints = false
        filterStack.axis = .horizontal
        filterStack.alignment = .center
        filterStack.spacing = 8
        filterStack.translatesAutoresizingMaskIntoConstraints = false
        filterScroll.addSubview(filterStack)

        divider.backgroundColor = .separator
        divider.translatesAutoresizingMaskIntoConstraints = false

        addChild(tableVC)
        tableVC.source = model.source
        tableVC.onRefresh = { [weak self] in self?.model.reload(force: true) }
        tableVC.onFilterLevel = { [weak self] level in
            HapticsPreference.impact()
            self?.model.filter.levels = [level]
        }
        tableVC.onFilterSubsystem = { [weak self] sub in
            HapticsPreference.impact()
            self?.model.filter.subsystems = [sub]
        }
        tableVC.view.translatesAutoresizingMaskIntoConstraints = false

        emptyContainer.backgroundColor = .systemGroupedBackground
        emptyContainer.translatesAutoresizingMaskIntoConstraints = false
        let initialEmpty = UIContentUnavailableView(configuration: .empty())
        initialEmpty.translatesAutoresizingMaskIntoConstraints = false
        emptyContainer.addSubview(initialEmpty)
        emptyView = initialEmpty

        view.addSubview(filterScroll)
        view.addSubview(divider)
        view.addSubview(tableVC.view)
        view.addSubview(emptyContainer)
        tableVC.didMove(toParent: self)

        NSLayoutConstraint.activate([
            filterScroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            filterScroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            filterScroll.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 2),
            filterScroll.heightAnchor.constraint(equalToConstant: 44),

            filterStack.leadingAnchor.constraint(equalTo: filterScroll.contentLayoutGuide.leadingAnchor, constant: 16),
            filterStack.trailingAnchor.constraint(equalTo: filterScroll.contentLayoutGuide.trailingAnchor, constant: -16),
            filterStack.centerYAnchor.constraint(equalTo: filterScroll.frameLayoutGuide.centerYAnchor),

            divider.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            divider.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            divider.topAnchor.constraint(equalTo: filterScroll.bottomAnchor, constant: 4),
            divider.heightAnchor.constraint(equalToConstant: 0.5),

            tableVC.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            tableVC.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            tableVC.view.topAnchor.constraint(equalTo: divider.bottomAnchor),
            tableVC.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            emptyContainer.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            emptyContainer.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            emptyContainer.topAnchor.constraint(equalTo: divider.bottomAnchor),
            emptyContainer.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            initialEmpty.leadingAnchor.constraint(equalTo: emptyContainer.leadingAnchor),
            initialEmpty.trailingAnchor.constraint(equalTo: emptyContainer.trailingAnchor),
            initialEmpty.topAnchor.constraint(equalTo: emptyContainer.topAnchor),
            initialEmpty.bottomAnchor.constraint(equalTo: emptyContainer.bottomAnchor),
        ])

        cancellable = model.objectWillChange
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.scheduleRender()
            }

        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (self: DiagnosticLogViewController, _) in
            self.lastChipsKey = ""
            self.render()
        }

        render()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        if managesNavigationItem, let parent, !(parent is UINavigationController) {
            parent.navigationItem.searchController = navigationItem.searchController
            parent.navigationItem.hidesSearchBarWhenScrolling = navigationItem.hidesSearchBarWhenScrolling
            parent.navigationItem.rightBarButtonItems = navigationItem.rightBarButtonItems
        }
        model.start()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        model.stop()
    }

    static func summaryLine(for model: DiagnosticLogStore) -> String {
        let size = ByteCountFormatter.string(fromByteCount: model.fileSizeBytes, countStyle: .file)
        if model.errorCount > 0 {
            return "\(model.entries.count) · \(model.errorCount) \(String(localized: "Errors")) · \(size)"
        }
        return "\(model.entries.count) · \(size)"
    }

    private func scheduleRender() {
        guard !renderScheduled else { return }
        renderScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.renderScheduled = false
            self.render()
        }
    }

    private func render() {
        let shown = model.filteredEntries
        tableVC.source = model.source
        rebuildFilterChipsIfNeeded()

        if shown.isEmpty {
            tableVC.view.isHidden = true
            emptyContainer.isHidden = false
            var cfg = UIContentUnavailableConfiguration.empty()
            cfg.image = UIImage(systemName: model.entries.isEmpty ? "doc.text.magnifyingglass" : "line.3.horizontal.decrease.circle")
            cfg.text = model.entries.isEmpty
                ? String(localized: "No Diagnostic Logs")
                : String(localized: "No Matching Entries")
            cfg.secondaryText = model.entries.isEmpty
                ? String(localized: "Runtime events, SSH diagnostics, and sync logs will appear here.")
                : String(localized: "Try clearing the active filter or search query.")
            if !model.entries.isEmpty, hasActiveToolbarState || !model.searchText.isEmpty {
                var btnCfg = UIButton.Configuration.rxProminentGlass()
                btnCfg.title = String(localized: "Reset Filters")
                btnCfg.cornerStyle = .capsule
                cfg.button = btnCfg
                cfg.buttonProperties.primaryAction = UIAction { [weak self] _ in
                    HapticsPreference.impact()
                    self?.model.resetFilters()
                }
            }
            emptyView?.configuration = cfg
        } else {
            emptyContainer.isHidden = true
            tableVC.view.isHidden = false
            tableVC.apply(entries: shown)
        }
    }

    private func rebuildFilterChipsIfNeeded() {
        let isDark = traitCollection.userInterfaceStyle == .dark
        let chips = model.filter.activeChips
        let key = "\(isDark)|\(model.source.rawValue)|\(model.liveFollow)|" + chips.map { String(describing: $0) }.joined(separator: ",")
        guard key != lastChipsKey else { return }
        lastChipsKey = key

        for sub in filterStack.arrangedSubviews {
            filterStack.removeArrangedSubview(sub)
            sub.removeFromSuperview()
        }

        let addBtn = makeChipButton(
            title: String(localized: "Add Filter"),
            symbol: "plus",
            tint: .tintColor,
            dotColor: nil,
            removable: false,
            isDark: isDark
        )
        addBtn.showsMenuAsPrimaryAction = true
        addBtn.menu = UIMenu(children: [
            UIDeferredMenuElement.uncached { [weak self] completion in
                guard let self else { completion([]); return }
                completion(self.buildFilterMenuItems())
            },
        ])
        filterStack.addArrangedSubview(addBtn)

        if model.source != .current {
            let pill = makeChipButton(
                title: model.source.localizedTitle,
                symbol: model.source.systemImage,
                tint: .systemIndigo,
                dotColor: nil,
                removable: true,
                isDark: isDark
            )
            pill.addAction(UIAction { [weak self] _ in
                HapticsPreference.impact()
                self?.model.source = .current
            }, for: .touchUpInside)
            filterStack.addArrangedSubview(pill)
        }

        if !model.liveFollow {
            let pill = makeChipButton(
                title: String(localized: "Paused"),
                symbol: "pause.fill",
                tint: .systemOrange,
                dotColor: nil,
                removable: true,
                isDark: isDark
            )
            pill.addAction(UIAction { [weak self] _ in
                HapticsPreference.impact()
                self?.model.liveFollow = true
            }, for: .touchUpInside)
            filterStack.addArrangedSubview(pill)
        }

        for chip in chips {
            let (title, tint, dot, sym): (String, UIColor, UIColor?, String?) = switch chip {
            case let .level(level): (level.localizedTitle, level.iosUIColor, level.iosUIColor, nil)
            case let .subsystem(sub): (sub.localizedTitle, .tintColor, nil, sub.systemImage)
            case .stderrOnly: ("stderr", .systemOrange, nil, "exclamationmark.bubble")
            }
            let pill = makeChipButton(title: title, symbol: sym, tint: tint, dotColor: dot, removable: true, isDark: isDark)
            pill.addAction(UIAction { [weak self] _ in
                HapticsPreference.impact()
                self?.model.filter.remove(chip)
            }, for: .touchUpInside)
            filterStack.addArrangedSubview(pill)
        }
    }

    private func makeChipButton(title: String, symbol: String?, tint: UIColor, dotColor: UIColor?, removable: Bool, isDark: Bool) -> UIButton {
        var cfg = UIButton.Configuration.rxProminentGlass()
        cfg.baseBackgroundColor = tint.withAlphaComponent(isDark ? 0.28 : 0.16)
        cfg.baseForegroundColor = tint
        cfg.cornerStyle = .capsule
        cfg.contentInsets = NSDirectionalEdgeInsets(top: 7, leading: removable ? 11 : 13, bottom: 7, trailing: removable ? 11 : 13)
        cfg.title = removable ? "\(title)  ✕" : title
        if let symbol {
            cfg.image = UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: removable ? 10.5 : 12, weight: .semibold))
            cfg.imagePadding = 5
        } else if dotColor != nil {
            cfg.title = "● \(title)  ✕"
        }
        cfg.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var out = incoming
            out.font = .systemFont(ofSize: removable ? 13.5 : 14, weight: .medium)
            return out
        }
        let btn = UIButton(configuration: cfg)
        btn.setContentHuggingPriority(.required, for: .horizontal)
        return btn
    }

    private func buildFilterMenuItems() -> [UIMenuElement] {
        var items: [UIMenuElement] = []

        let levelActions = DiagnosticLogEntry.Level.allCases.map { level -> UIAction in
            let count = countForLevel(level)
            let label = count > 0 ? "\(level.localizedTitle) (\(count))" : level.localizedTitle
            return UIAction(title: label, state: model.filter.levels.contains(level) ? .on : .off) { [weak self] _ in
                HapticsPreference.impact()
                self?.model.filter.toggle(level)
            }
        }
        items.append(UIMenu(title: String(localized: "Level"), children: levelActions))

        let counts = model.subsystemCounts
        let subActions = DiagnosticLogEntry.Subsystem.allCases.compactMap { sub -> UIAction? in
            let count = counts[sub] ?? 0
            let selected = model.filter.subsystems.contains(sub)
            guard count > 0 || selected else { return nil }
            let label = count > 0 ? "\(sub.localizedTitle) (\(count))" : sub.localizedTitle
            return UIAction(title: label, image: UIImage(systemName: sub.systemImage), state: selected ? .on : .off) { [weak self] _ in
                HapticsPreference.impact()
                self?.model.filter.toggle(sub)
            }
        }
        if !subActions.isEmpty {
            items.append(UIMenu(title: String(localized: "Module"), children: subActions))
        }

        items.append(UIMenu(title: String(localized: "Session"), children: buildSessionActions()))
        items.append(UIMenu(title: String(localized: "Stream"), children: [
            UIAction(title: "stderr", state: model.filter.stderrOnly ? .on : .off) { [weak self] _ in
                HapticsPreference.impact()
                self?.model.filter.stderrOnly.toggle()
            },
        ]))

        if model.filter.isActive || model.source != .current {
            items.append(UIAction(title: String(localized: "Reset Filters"), image: UIImage(systemName: "xmark.circle"), attributes: .destructive) { [weak self] _ in
                HapticsPreference.impact()
                self?.model.filter.reset()
                self?.model.source = .current
            })
        }
        return items
    }

    private func buildSessionActions() -> [UIAction] {
        DiagnosticLogSource.allCases.compactMap { src in
            guard src != .previous || model.hasPreviousLog || model.source == .previous else { return nil }
            return UIAction(title: src.localizedFullTitle, image: UIImage(systemName: src.systemImage), state: model.source == src ? .on : .off) { [weak self] _ in
                HapticsPreference.impact()
                self?.model.source = src
            }
        }
    }

    private func makeActionsMenu() -> UIMenu {
        UIMenu(children: [
            UIDeferredMenuElement.uncached { [weak self] completion in
                guard let self else { completion([]); return }
                var sections: [UIMenuElement] = []
                let summary = UIAction(title: Self.summaryLine(for: self.model), attributes: .disabled) { _ in }
                let pause = UIAction(
                    title: self.model.liveFollow ? String(localized: "Pause Live Updates") : String(localized: "Resume Live Updates"),
                    image: UIImage(systemName: self.model.liveFollow ? "pause.circle" : "play.circle")
                ) { [weak self] _ in
                    HapticsPreference.impact()
                    self?.model.liveFollow.toggle()
                }
                let sessionMenu = UIMenu(title: String(localized: "Session"), image: UIImage(systemName: self.model.source.systemImage), children: self.buildSessionActions())
                let sort = UIAction(
                    title: self.model.newestFirst ? String(localized: "Oldest First") : String(localized: "Newest First"),
                    image: UIImage(systemName: "arrow.up.arrow.down")
                ) { [weak self] _ in
                    HapticsPreference.impact()
                    self?.model.newestFirst.toggle()
                }
                sections.append(UIMenu(options: .displayInline, children: [summary, pause, sessionMenu, sort]))

                let hasEntries = !self.model.filteredEntries.isEmpty
                let copy = UIAction(
                    title: self.copiedAll ? String(localized: "Copied") : String(localized: "Copy Visible Logs"),
                    image: UIImage(systemName: self.copiedAll ? "checkmark" : "doc.on.doc"),
                    attributes: hasEntries ? [] : .disabled
                ) { [weak self] _ in
                    guard let self else { return }
                    let text = self.model.rawTextForExport()
                    guard !text.isEmpty else { return }
                    UIBridge.sendPasteboard(str: text)
                    HapticsPreference.impact()
                    self.copiedAll = true
                    self.copyResetTask?.cancel()
                    self.copyResetTask = Task { @MainActor [weak self] in
                        try? await Task.sleep(for: .seconds(1.5))
                        self?.copiedAll = false
                    }
                }
                var exportItems: [UIMenuElement] = [copy]
                if let url = self.model.activeFileURL, FileManager.default.fileExists(atPath: url.path) {
                    exportItems.append(UIAction(title: String(localized: "Share Log File"), image: UIImage(systemName: "square.and.arrow.up")) { [weak self] _ in
                        self?.presentShare(items: [url])
                    })
                } else if hasEntries {
                    exportItems.append(UIAction(title: String(localized: "Share Visible Logs"), image: UIImage(systemName: "square.and.arrow.up")) { [weak self] _ in
                        guard let self else { return }
                        self.presentShare(items: [self.model.rawTextForExport()])
                    })
                }
                sections.append(UIMenu(options: .displayInline, children: exportItems))

                if self.model.source == .current, !self.model.entries.isEmpty {
                    sections.append(UIAction(title: String(localized: "Clear Current Log"), image: UIImage(systemName: "trash"), attributes: .destructive) { [weak self] _ in
                        self?.confirmClear()
                    })
                }
                completion(sections)
            },
        ])
    }

    private func presentShare(items: [Any]) {
        let vc = UIActivityViewController(activityItems: items, applicationActivities: nil)
        vc.popoverPresentationController?.barButtonItem = actionsBarItem
        present(vc, animated: true)
    }

    private func confirmClear() {
        let alert = UIAlertController(
            title: String(localized: "Clear Current Log?"),
            message: String(localized: "This empties the current session log file. Previous session logs are kept."),
            preferredStyle: .actionSheet
        )
        alert.addAction(UIAlertAction(title: String(localized: "Clear Current Log"), style: .destructive) { [weak self] _ in
            HapticsPreference.impact()
            self?.model.clearCurrentLog()
        })
        alert.addAction(UIAlertAction(title: String(localized: "Cancel"), style: .cancel))
        alert.popoverPresentationController?.barButtonItem = actionsBarItem
        present(alert, animated: true)
    }

    @objc private func activateSearch() {
        HapticsPreference.impact()
        searchController.isActive = true
        DispatchQueue.main.async { [weak self] in
            self?.searchController.searchBar.becomeFirstResponder()
        }
    }

    func updateSearchResults(for searchController: UISearchController) {
        let text = searchController.searchBar.text ?? ""
        if model.searchText != text {
            model.searchText = text
        }
    }

    private func countForLevel(_ level: DiagnosticLogEntry.Level) -> Int {
        switch level {
        case .error: model.snapshot.errorCount
        case .warning: model.snapshot.warningCount
        case .info: model.snapshot.infoCount
        case .debug: model.snapshot.debugCount
        }
    }
}

// MARK: - Virtualized UIKit Diagnostic Log Table

private struct MobileDiagnosticLogTableBridge: UIViewControllerRepresentable {
    let entries: [DiagnosticLogEntry]
    let source: DiagnosticLogSource
    let onRefresh: () -> Void
    let onFilterLevel: (DiagnosticLogEntry.Level) -> Void
    let onFilterSubsystem: (DiagnosticLogEntry.Subsystem) -> Void

    func makeUIViewController(context _: Context) -> MobileDiagnosticLogTableController {
        MobileDiagnosticLogTableController()
    }

    func updateUIViewController(_ vc: MobileDiagnosticLogTableController, context _: Context) {
        vc.source = source
        vc.onRefresh = onRefresh
        vc.onFilterLevel = onFilterLevel
        vc.onFilterSubsystem = onFilterSubsystem
        vc.apply(entries: entries)
    }
}

@MainActor
private final class MobileDiagnosticLogTableController: UITableViewController {
    var source: DiagnosticLogSource = .current
    var onRefresh: (() -> Void)?
    var onFilterLevel: ((DiagnosticLogEntry.Level) -> Void)?
    var onFilterSubsystem: ((DiagnosticLogEntry.Subsystem) -> Void)?

    private var entries: [DiagnosticLogEntry] = []

    override func viewDidLoad() {
        super.viewDidLoad()
        tableView.applySoftTopEdgeEffect()
        tableView.backgroundColor = .systemGroupedBackground
        tableView.register(MobileDiagnosticLogCell.self, forCellReuseIdentifier: "logCell")
        tableView.rowHeight = UITableView.automaticDimension
        tableView.estimatedRowHeight = 82
        tableView.separatorInset = UIEdgeInsets(top: 0, left: 16, bottom: 0, right: 0)

        let refresher = UIRefreshControl()
        refresher.addTarget(self, action: #selector(handleRefresh), for: .valueChanged)
        refreshControl = refresher
    }

    func apply(entries: [DiagnosticLogEntry]) {
        let changed = (entries.count != self.entries.count)
            || (entries.first?.id != self.entries.first?.id)
            || (entries.last?.id != self.entries.last?.id)
        self.entries = entries
        if changed {
            tableView.reloadData()
        }
    }

    @objc private func handleRefresh() {
        onRefresh?()
        refreshControl?.endRefreshing()
    }

    override func numberOfSections(in _: UITableView) -> Int { 1 }
    override func tableView(_: UITableView, numberOfRowsInSection _: Int) -> Int { entries.count }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "logCell", for: indexPath) as! MobileDiagnosticLogCell
        cell.configure(entry: entries[indexPath.row])
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        let entry = entries[indexPath.row]
        let detailVC = DiagnosticLogDetailViewController(
            entry: entry,
            source: source,
            onFilterLevel: { [weak self] level in self?.onFilterLevel?(level) },
            onFilterSubsystem: { [weak self] sub in self?.onFilterSubsystem?(sub) }
        )
        if let nav = navigationController {
            nav.pushViewController(detailVC, animated: true)
        } else {
            present(UINavigationController(rootViewController: detailVC), animated: true)
        }
    }

    override func tableView(_: UITableView, contextMenuConfigurationForRowAt indexPath: IndexPath, point _: CGPoint) -> UIContextMenuConfiguration? {
        let entry = entries[indexPath.row]
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
            let copyMsg = UIAction(title: String(localized: "Copy Message"), image: UIImage(systemName: "doc.on.doc")) { _ in
                UIPasteboard.general.string = entry.headline
                HapticsPreference.impact()
            }
            let copyRaw = UIAction(title: String(localized: "Copy Raw Line"), image: UIImage(systemName: "curlybraces")) { _ in
                UIPasteboard.general.string = entry.rawLine
                HapticsPreference.impact()
            }
            let filterSub = UIAction(title: String(localized: "Filter by \(entry.subsystem.localizedTitle)"), image: UIImage(systemName: entry.subsystem.systemImage)) { _ in
                self?.onFilterSubsystem?(entry.subsystem)
            }
            let filterLvl = UIAction(title: String(localized: "Filter by \(entry.level.localizedTitle)"), image: UIImage(systemName: "line.3.horizontal.decrease.circle")) { _ in
                self?.onFilterLevel?(entry.level)
            }
            return UIMenu(children: [copyMsg, copyRaw, UIMenu(options: .displayInline, children: [filterSub, filterLvl])])
        }
    }
}

private final class MobileDiagnosticLogCell: UITableViewCell {
    private let iconBox = UIView()
    private let iconView = UIImageView()
    private let dotView = UIView()
    private let metaLabel = UILabel()
    private let headlineLabel = UILabel()
    private let footerLabel = UILabel()

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        accessoryType = .disclosureIndicator

        iconBox.layer.cornerRadius = 8.5
        iconBox.layer.cornerCurve = .continuous
        iconBox.layer.borderWidth = 0.75
        iconBox.layer.borderColor = UIColor.separator.withAlphaComponent(0.35).cgColor
        iconBox.backgroundColor = .tertiarySystemGroupedBackground
        iconBox.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([iconBox.widthAnchor.constraint(equalToConstant: 36), iconBox.heightAnchor.constraint(equalToConstant: 36)])

        iconView.contentMode = .scaleAspectFit
        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconBox.addSubview(iconView)
        NSLayoutConstraint.activate([
            iconView.centerXAnchor.constraint(equalTo: iconBox.centerXAnchor),
            iconView.centerYAnchor.constraint(equalTo: iconBox.centerYAnchor),
            iconView.widthAnchor.constraint(equalToConstant: 18),
            iconView.heightAnchor.constraint(equalToConstant: 18),
        ])

        dotView.layer.cornerRadius = 3.5
        dotView.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([dotView.widthAnchor.constraint(equalToConstant: 7), dotView.heightAnchor.constraint(equalToConstant: 7)])

        metaLabel.font = .monospacedDigitSystemFont(ofSize: 11.5, weight: .medium)
        metaLabel.numberOfLines = 0

        headlineLabel.font = .systemFont(ofSize: 15, weight: .regular)
        headlineLabel.textColor = .label
        headlineLabel.numberOfLines = 0

        footerLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        footerLabel.textColor = .tertiaryLabel
        footerLabel.numberOfLines = 1

        let metaRow = UIStackView(arrangedSubviews: [dotView, metaLabel])
        metaRow.alignment = .center
        metaRow.spacing = 5

        let textStack = UIStackView(arrangedSubviews: [metaRow, headlineLabel, footerLabel])
        textStack.axis = .vertical
        textStack.spacing = 3

        let root = UIStackView(arrangedSubviews: [iconBox, textStack])
        root.alignment = .center
        root.spacing = 12
        root.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(root)

        NSLayoutConstraint.activate([
            root.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 16),
            root.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -8),
            root.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 10),
            root.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -10),
        ])
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    func configure(entry: DiagnosticLogEntry) {
        let tint: UIColor = switch entry.level {
        case .error: .systemRed
        case .warning: .systemOrange
        case .info, .debug: .secondaryLabel
        }
        iconView.image = UIImage(systemName: entry.subsystem.systemImage)
        iconView.tintColor = tint
        dotView.backgroundColor = tint
        metaLabel.textColor = tint

        let ctx = entry.contextLabel.map { " · \($0)" } ?? (entry.stream == .stderr ? " · stderr" : "")
        metaLabel.text = "\(entry.level.localizedTitle) · \(entry.subsystem.localizedTitle)\(ctx) · \(entry.formattedByteCount)"
        headlineLabel.text = entry.headline
        footerLabel.text = "[\(entry.sourceTag)]  \(entry.sequenceAndTimeText)"
    }
}

// MARK: - Pure UIKit Detail View

@MainActor
private final class DiagnosticLogDetailViewController: UITableViewController {
    private let entry: DiagnosticLogEntry
    private let source: DiagnosticLogSource
    private let onFilterLevel: (DiagnosticLogEntry.Level) -> Void
    private let onFilterSubsystem: (DiagnosticLogEntry.Subsystem) -> Void
    private var copiedKind: CopiedKind?

    private enum CopiedKind: Equatable { case message, raw }

    private var metadataPairs: [(String, String)] {
        var pairs: [(String, String)] = [
            (String(localized: "Line"), "#\(entry.sequence)"),
            (String(localized: "Level"), entry.level.localizedTitle),
            (String(localized: "Module"), entry.subsystem.localizedTitle),
            (String(localized: "Stream"), entry.stream.localizedTitle),
        ]
        if let ctx = entry.contextLabel, !ctx.isEmpty {
            pairs.append((String(localized: "Context"), ctx))
        }
        if let ts = entry.fullTimestampString {
            pairs.append((String(localized: "Timestamp"), ts))
        }
        pairs.append((String(localized: "Size"), entry.formattedByteCount))
        pairs.append((String(localized: "Session"), source.localizedFullTitle))
        return pairs
    }

    init(
        entry: DiagnosticLogEntry,
        source: DiagnosticLogSource,
        onFilterLevel: @escaping (DiagnosticLogEntry.Level) -> Void,
        onFilterSubsystem: @escaping (DiagnosticLogEntry.Subsystem) -> Void
    ) {
        self.entry = entry
        self.source = source
        self.onFilterLevel = onFilterLevel
        self.onFilterSubsystem = onFilterSubsystem
        super.init(style: .insetGrouped)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "#\(entry.sequence)"
        tableView.applySoftTopEdgeEffect()
        tableView.rowHeight = UITableView.automaticDimension
        tableView.estimatedRowHeight = 48
    }

    override func numberOfSections(in _: UITableView) -> Int { 4 }

    override func tableView(_: UITableView, titleForHeaderInSection section: Int) -> String? {
        switch section {
        case 1: String(localized: "Metadata")
        case 2: String(localized: "Raw Entry")
        case 3: String(localized: "Actions")
        default: nil
        }
    }

    override func tableView(_: UITableView, numberOfRowsInSection section: Int) -> Int {
        switch section {
        case 1: metadataPairs.count
        case 3: 5
        default: 1
        }
    }

    override func tableView(_: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let tint: UIColor = switch entry.level {
        case .error: .systemRed
        case .warning: .systemOrange
        case .info: .systemGreen
        case .debug: .secondaryLabel
        }
        switch indexPath.section {
        case 0:
            let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
            cell.selectionStyle = .none
            let badge = UIView()
            badge.backgroundColor = tint.withAlphaComponent(0.14)
            badge.layer.cornerRadius = 9
            badge.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([badge.widthAnchor.constraint(equalToConstant: 38), badge.heightAnchor.constraint(equalToConstant: 38)])
            let icon = UIImageView(image: UIImage(systemName: entry.subsystem.systemImage))
            icon.preferredSymbolConfiguration = .init(pointSize: 17, weight: .semibold)
            icon.tintColor = tint
            icon.translatesAutoresizingMaskIntoConstraints = false
            badge.addSubview(icon)
            NSLayoutConstraint.activate([icon.centerXAnchor.constraint(equalTo: badge.centerXAnchor), icon.centerYAnchor.constraint(equalTo: badge.centerYAnchor)])

            let dot = UIView()
            dot.backgroundColor = tint
            dot.layer.cornerRadius = 3.75
            dot.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([dot.widthAnchor.constraint(equalToConstant: 7.5), dot.heightAnchor.constraint(equalToConstant: 7.5)])

            let lvl = UILabel()
            lvl.text = entry.level.localizedTitle
            lvl.font = .preferredFont(forTextStyle: .subheadline)
            lvl.textColor = tint
            let tag = UILabel()
            tag.text = "  \(entry.sourceTag)  "
            tag.font = .systemFont(ofSize: 11, weight: .semibold)
            tag.textColor = .secondaryLabel
            tag.backgroundColor = UIColor.label.withAlphaComponent(0.08)
            tag.layer.cornerRadius = 4.5
            tag.clipsToBounds = true
            let topRow = UIStackView(arrangedSubviews: [dot, lvl, tag, UIView()])
            topRow.axis = .horizontal
            topRow.alignment = .center
            topRow.spacing = 6

            let time = UILabel()
            time.text = entry.fullTimestampString ?? entry.sequenceAndTimeText
            time.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
            time.textColor = .secondaryLabel
            let headCol = UIStackView(arrangedSubviews: [topRow, time])
            headCol.axis = .vertical
            headCol.spacing = 3

            let headRow = UIStackView(arrangedSubviews: [badge, headCol])
            headRow.axis = .horizontal
            headRow.alignment = .center
            headRow.spacing = 10

            let bodyTV = makeSelectableText(entry.headline, font: .preferredFont(forTextStyle: .body))
            let stack = UIStackView(arrangedSubviews: [headRow, bodyTV])
            stack.axis = .vertical
            stack.spacing = 10
            stack.translatesAutoresizingMaskIntoConstraints = false
            cell.contentView.addSubview(stack)
            NSLayoutConstraint.activate([
                stack.leadingAnchor.constraint(equalTo: cell.contentView.leadingAnchor, constant: 16),
                stack.trailingAnchor.constraint(equalTo: cell.contentView.trailingAnchor, constant: -16),
                stack.topAnchor.constraint(equalTo: cell.contentView.topAnchor, constant: 12),
                stack.bottomAnchor.constraint(equalTo: cell.contentView.bottomAnchor, constant: -12),
            ])
            return cell
        case 1:
            let cell = UITableViewCell(style: .value1, reuseIdentifier: nil)
            cell.selectionStyle = .none
            let pair = metadataPairs[indexPath.row]
            var cfg = cell.defaultContentConfiguration()
            cfg.text = pair.0
            cfg.textProperties.color = .secondaryLabel
            cfg.secondaryText = pair.1
            cfg.secondaryTextProperties.color = .label
            cfg.secondaryTextProperties.font = .monospacedDigitSystemFont(ofSize: 14, weight: .regular)
            cfg.secondaryTextProperties.numberOfLines = 0
            cfg.prefersSideBySideTextAndSecondaryText = true
            cell.contentConfiguration = cfg
            return cell
        case 2:
            let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
            cell.selectionStyle = .none
            let tv = makeSelectableText(entry.rawLine, font: .monospacedSystemFont(ofSize: 12, weight: .regular))
            cell.contentView.addSubview(tv)
            NSLayoutConstraint.activate([
                tv.leadingAnchor.constraint(equalTo: cell.contentView.leadingAnchor, constant: 16),
                tv.trailingAnchor.constraint(equalTo: cell.contentView.trailingAnchor, constant: -16),
                tv.topAnchor.constraint(equalTo: cell.contentView.topAnchor, constant: 10),
                tv.bottomAnchor.constraint(equalTo: cell.contentView.bottomAnchor, constant: -10),
            ])
            return cell
        default:
            let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
            var cfg = cell.defaultContentConfiguration()
            switch indexPath.row {
            case 0:
                cfg.text = copiedKind == .message ? String(localized: "Copied") : String(localized: "Copy Message")
                cfg.image = UIImage(systemName: copiedKind == .message ? "checkmark.circle.fill" : "doc.on.doc")
            case 1:
                cfg.text = copiedKind == .raw ? String(localized: "Copied") : String(localized: "Copy Raw Line")
                cfg.image = UIImage(systemName: copiedKind == .raw ? "checkmark.circle.fill" : "curlybraces")
            case 2:
                cfg.text = String(localized: "Share Entry")
                cfg.image = UIImage(systemName: "square.and.arrow.up")
            case 3:
                cfg.text = String(localized: "Filter by \(entry.subsystem.localizedTitle)")
                cfg.image = UIImage(systemName: entry.subsystem.systemImage)
            default:
                cfg.text = String(localized: "Filter by \(entry.level.localizedTitle)")
                cfg.image = UIImage(systemName: "line.3.horizontal.decrease.circle")
            }
            cfg.textProperties.color = .tintColor
            cfg.imageProperties.tintColor = .tintColor
            cell.contentConfiguration = cfg
            return cell
        }
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        guard indexPath.section == 3 else { return }
        switch indexPath.row {
        case 0:
            UIPasteboard.general.string = entry.headline
            HapticsPreference.impact()
            markCopied(.message)
        case 1:
            UIPasteboard.general.string = entry.rawLine
            HapticsPreference.impact()
            markCopied(.raw)
        case 2:
            let ac = UIActivityViewController(activityItems: [entry.rawLine], applicationActivities: nil)
            if let pop = ac.popoverPresentationController, let cell = tableView.cellForRow(at: indexPath) {
                pop.sourceView = cell
                pop.sourceRect = cell.bounds
            }
            present(ac, animated: true)
        case 3:
            onFilterSubsystem(entry.subsystem)
            navigationController?.popViewController(animated: true)
        default:
            onFilterLevel(entry.level)
            navigationController?.popViewController(animated: true)
        }
    }

    private func markCopied(_ kind: CopiedKind) {
        copiedKind = kind
        tableView.reloadRows(at: [IndexPath(row: 0, section: 3), IndexPath(row: 1, section: 3)], with: .none)
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(1.4))
            guard let self, self.copiedKind == kind else { return }
            self.copiedKind = nil
            self.tableView.reloadRows(at: [IndexPath(row: 0, section: 3), IndexPath(row: 1, section: 3)], with: .none)
        }
    }

    private func makeSelectableText(_ text: String, font: UIFont) -> UITextView {
        let tv = UITextView()
        tv.text = text
        tv.font = font
        tv.textColor = .label
        tv.backgroundColor = .clear
        tv.isEditable = false
        tv.isSelectable = true
        tv.isScrollEnabled = false
        tv.textContainerInset = .zero
        tv.textContainer.lineFragmentPadding = 0
        tv.translatesAutoresizingMaskIntoConstraints = false
        return tv
    }
}

// MARK: - Level Colors

private extension DiagnosticLogEntry.Level {
    var iosUIColor: UIColor {
        switch self {
        case .error: .systemRed
        case .warning: .systemOrange
        case .info: .systemGreen
        case .debug: .secondaryLabel
        }
    }
}
