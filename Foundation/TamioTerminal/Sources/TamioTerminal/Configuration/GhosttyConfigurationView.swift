import Combine
import SwiftUI
import TamioDesign

#if os(macOS)
    import AppKit
#elseif os(iOS) && !targetEnvironment(macCatalyst)
    import UIKit
#endif

/// Rows the app supplies for a group in `ConfigLayout` (General, Connection,
/// About), so its preferences share Settings without coupling this package to
/// TamioStore. The content is the group's rows, usually an `RXDividedStack`.
public struct ConfigHostSettingsSection: Identifiable {
    public let id: String
    let keywords: String
    let content: AnyView

    @MainActor public init(id: String, keywords: String, @ViewBuilder content: () -> some View) {
        self.id = id
        self.keywords = keywords
        self.content = AnyView(content())
    }
}

/// All of Settings: a category column, then the selected category's groups as
/// cards. The categories, their order and their groups come from `ConfigLayout`;
/// Ghostty settings are drawn from the catalog, app rows from `hostSections`.
public struct GhosttyConfigurationView: View {
    /// Not observed here: the parts that show the document or the selected
    /// category observe them, so an edit or another category leaves the rest
    /// of Settings as it is.
    private let model: ConfigEditorModel
    @State private var ownNavigation: ConfigNavigation
    private let externalNavigation: ConfigNavigation?
    private var navigation: ConfigNavigation { externalNavigation ?? ownNavigation }
    @State private var search = ""
    @StateObject private var pageState = ConfigPageState()
    @State private var showPreview = true
    @State private var resetConfirm = false
    /// Width beside the category column; the preview sits beside the settings
    /// only when both fit, and above them otherwise.
    @State private var detailWidth: CGFloat = 1200
    private var previewBeside: Bool { detailWidth >= 1000 }
    private let onApplied: ((Double?) -> Void)?
    private let embedded: Bool
    /// False while the app keeps Settings out of sight: it then adds nothing
    /// to the window toolbar.
    private let active: Bool
    private let hostSections: [String: ConfigHostSettingsSection]

    /// Categories with something to show: app categories need their host rows.
    private var categories: [ConfigLayout.Category] {
        ConfigLayout.categories.filter { category in
            category.groups.contains { group in
                group.items.contains { item in
                    switch item {
                    case let .setting(key): ConfigCatalog.shared.setting(key: key) != nil
                    case let .host(id): hostSections[id] != nil
                    }
                }
            }
        }
    }

    public init(
        embedded: Bool = false,
        hostSections: [ConfigHostSettingsSection] = [],
        navigation: ConfigNavigation? = nil,
        active: Bool = true,
        onApplied: ((Double?) -> Void)? = nil
    ) {
        model = .shared
        // The package's own rows join the app's; the app's win on a clash.
        self.hostSections = Dictionary((hostSections + [RemoteClipboardSettings.section]).map { ($0.id, $0) },
                                       uniquingKeysWith: { first, _ in first })
        externalNavigation = navigation
        _ownNavigation = State(initialValue: navigation ?? ConfigNavigation(hostSections.isEmpty ? "text" : "general"))
        self.embedded = embedded
        self.active = active
        self.onApplied = onApplied
        // Shown wherever a category previews, beside the settings or above
        // them: a toggle for it in the toolbar read as one more unexplained
        // button.
        _showPreview = State(initialValue: true)
    }

    private func installApplyHandler() {
        model.onApplied = onApplied
    }

    public var body: some View {
        #if os(macOS) || targetEnvironment(macCatalyst)
            columns
        #else
            CompactSettingsBridge(
                categories: categories,
                hostSections: hostSections,
                model: model,
                onApplied: onApplied
            )
            .ignoresSafeArea(edges: .bottom)
        #endif
    }

    #if os(macOS) || targetEnvironment(macCatalyst)
        /// macOS: a category column beside the selected category, with the live
        /// preview beside or above it.
        private var columns: some View {
            HStack(spacing: 0) {
                ConfigCategoryColumn(categories: categories, navigation: navigation, model: model, search: $search)
                    .frame(width: 216)
                VStack(spacing: 0) {
                    HStack(alignment: .top, spacing: RX.Space.s4) {
                        content
                            .frame(minWidth: 440, maxWidth: .infinity, maxHeight: .infinity)
                        ConfigPreviewBeside(
                            categories: categories, navigation: navigation, model: model,
                            visible: active && showPreview && previewBeside && search.isEmpty
                        )
                    }
                    ConfigErrorBar(model: model)
                }
                .readWidth($detailWidth)
            }
            // Embedded in Tamio, the window material is drawn behind every page.
            .background {
                if !embedded { RXWindowBackground().ignoresSafeArea() }
            }
            .rxClearToolbar()
            // Only search in the toolbar: undo, redo and reset are on the page,
            // beside its title, where they apply.
            .configSearch(text: $search, active: active)
            .onAppear {
                installApplyHandler()
                #if DEBUG
                    if let text = ProcessInfo.processInfo.environment["TAMIO_PREVIEW_SEARCH"] { search = text }
                    if ProcessInfo.processInfo.environment["TAMIO_PREVIEW_PREVIEW"] != nil { showPreview = true }
                #endif
                if !categories.contains(where: { $0.id == navigation.selection }) {
                    navigation.go(categories.first?.id ?? "text")
                }
                pageState.previewAbove = active && showPreview && !previewBeside
            }
            .onChange(of: active && showPreview && !previewBeside) { _, newValue in pageState.previewAbove = newValue }
            // Settings stays in the window; a search left behind would cover the
            // category it is next opened at.
            .onChange(of: active) { _, newValue in
                if !newValue {
                    search = ""
                    model.flushPendingSave()
                }
            }
            .onDisappear { model.flushPendingSave() }
            .animation(.easeOut(duration: 0.18), value: search.isEmpty)
            .frame(minWidth: embedded ? 700 : 960, minHeight: 560)
        }
    #endif

    // MARK: Content

    @ViewBuilder private var content: some View {
        #if targetEnvironment(macCatalyst)
            ZStack {
                ConfigPageDeck(
                    categories: categories, navigation: navigation, hostSections: hostSections, model: model,
                    previewAbove: pageState.previewAbove, jump: pageState.jump, active: active
                )
                .ignoresSafeArea(.container, edges: .vertical)
                .opacity(search.isEmpty ? 1 : 0)
                .allowsHitTesting(search.isEmpty)
                .accessibilityHidden(!search.isEmpty)
                if !search.isEmpty {
                    searchContent
                }
            }
        #else
            if !search.isEmpty {
                searchContent
            } else {
                ConfigSelectedCategory(categories: categories, navigation: navigation, hostSections: hostSections, model: model, state: pageState)
            }
        #endif
    }

    // MARK: Search

    @ViewBuilder private var searchContent: some View {
        #if os(macOS)
            ConfigSearchResultsMacBridge(
                categories: categories,
                hostSections: hostSections,
                model: model,
                query: search,
                onJump: { catID, key in
                    pageState.jump = key.map { .init(category: catID, key: $0) }
                    navigation.go(catID)
                    search = ""
                }
            )
        #else
            EmptyView()
        #endif
    }
}

private enum ConfigSearchEngine {
    struct CategoryMatch {
        let category: ConfigLayout.Category
        let groups: [(group: ConfigLayout.Group, keys: [String])]
    }

    static func matches(
        query: String,
        categories: [ConfigLayout.Category],
        hostSections: [String: ConfigHostSettingsSection]
    ) -> (sections: [CategoryMatch], totalCount: Int) {
        let tokens = query.lowercased().split(whereSeparator: \.isWhitespace)
        var settings = Set<String>()
        var hosts = Set<String>()
        for category in categories {
            for group in category.groups {
                for item in group.items {
                    switch item {
                    case let .host(id):
                        guard let section = hostSections[id] else { continue }
                        let text = "\(category.englishTitle) \(category.title) \(group.englishTitle) \(group.title) \(section.keywords)".lowercased()
                        if tokens.allSatisfy({ text.contains($0) }) { hosts.insert(id) }
                    case let .setting(key):
                        guard let setting = ConfigCatalog.shared.setting(key: key) else { continue }
                        let haystack = [
                            setting.key, setting.name, setting.description,
                            ConfigLayout.englishTitle(setting), ConfigLayout.englishSummary(setting),
                            ConfigLayout.title(setting), ConfigLayout.summary(setting),
                            category.englishTitle, category.title,
                            group.englishTitle, group.title,
                        ].joined(separator: " ").lowercased()
                        if tokens.allSatisfy({ haystack.contains($0) }) { settings.insert(key) }
                    }
                }
            }
        }
        var sections: [CategoryMatch] = []
        for category in categories {
            let groups = category.groups.compactMap { group -> (ConfigLayout.Group, [String])? in
                let hostMatch = group.items.contains { item in
                    if case let .host(id) = item { return hosts.contains(id) }
                    return false
                }
                let keys = group.items.compactMap { item -> String? in
                    if case let .setting(key) = item, settings.contains(key) { return key }
                    return nil
                }
                return hostMatch || !keys.isEmpty ? (group, keys) : nil
            }
            if !groups.isEmpty {
                sections.append(CategoryMatch(category: category, groups: groups))
            }
        }
        return (sections, settings.count + hosts.count)
    }

    static func subtitle(count: Int, query: String) -> String {
        if count == 0 {
            ConfigLayout.tr("search.nothing_found", default: "Nothing found")
        } else if count == 1 {
            String(format: ConfigLayout.tr("search.matches_single", default: "1 match for “%@”"), query)
        } else {
            String(format: ConfigLayout.tr("search.matches_multiple", default: "%d matches for “%@”"), count, query)
        }
    }
}

#if os(macOS)
    private struct ConfigSearchResultsMacBridge: NSViewRepresentable {
        let categories: [ConfigLayout.Category]
        let hostSections: [String: ConfigHostSettingsSection]
        let model: ConfigEditorModel
        let query: String
        let onJump: (String, String?) -> Void

        func makeNSView(context _: Context) -> ConfigSearchResultsNSView {
            ConfigSearchResultsNSView(model: model)
        }

        func updateNSView(_ nsView: ConfigSearchResultsNSView, context _: Context) {
            nsView.onJump = onJump
            nsView.configure(query: query, categories: categories, hostSections: hostSections)
        }
    }

    private final class FlippedSearchDocView: NSView {
        override var isFlipped: Bool { true }
    }

    @MainActor
    private final class ConfigSearchResultsNSView: NSScrollView {
        var onJump: ((String, String?) -> Void)?
        private let model: ConfigEditorModel
        private let stack = NSStackView()
        private var lastQuery: String?

        init(model: ConfigEditorModel) {
            self.model = model
            super.init(frame: .zero)
            drawsBackground = false
            hasVerticalScroller = true
            autohidesScrollers = true
            borderType = .noBorder

            let doc = FlippedSearchDocView()
            doc.translatesAutoresizingMaskIntoConstraints = false
            documentView = doc

            stack.orientation = .vertical
            stack.alignment = .leading
            stack.spacing = RX.Space.s6
            stack.translatesAutoresizingMaskIntoConstraints = false
            doc.addSubview(stack)

            NSLayoutConstraint.activate([
                doc.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
                doc.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
                doc.topAnchor.constraint(equalTo: contentView.topAnchor),

                stack.leadingAnchor.constraint(equalTo: doc.leadingAnchor, constant: RX.Space.s6),
                stack.trailingAnchor.constraint(equalTo: doc.trailingAnchor, constant: -RX.Space.s6),
                stack.topAnchor.constraint(equalTo: doc.topAnchor, constant: RX.Space.s3),
                stack.bottomAnchor.constraint(equalTo: doc.bottomAnchor, constant: -RX.Space.s6),
            ])
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) { fatalError() }

        func configure(query: String, categories: [ConfigLayout.Category], hostSections: [String: ConfigHostSettingsSection]) {
            guard query != lastQuery else { return }
            lastQuery = query

            for sub in stack.arrangedSubviews {
                stack.removeArrangedSubview(sub)
                sub.removeFromSuperview()
            }

            let (sections, total) = ConfigSearchEngine.matches(query: query, categories: categories, hostSections: hostSections)

            let title = NSTextField(labelWithString: ConfigLayout.tr("search.results.title", default: "Search Results"))
            title.font = RXNativeFont.pageTitle
            title.textColor = RXNativeColor.ink
            let sub = NSTextField(labelWithString: ConfigSearchEngine.subtitle(count: total, query: query))
            sub.font = RXNativeFont.help
            sub.textColor = RXNativeColor.inkSecondary
            let header = NSStackView(views: [title, sub])
            header.orientation = .vertical
            header.alignment = .leading
            header.spacing = 2
            stack.addArrangedSubview(header)

            for section in sections {
                let secStack = NSStackView()
                secStack.orientation = .vertical
                secStack.alignment = .leading
                secStack.spacing = RX.Space.s3
                secStack.translatesAutoresizingMaskIntoConstraints = false

                let catIcon = NSImageView()
                let img = RXIcon.appKitImage(section.category.icon) ?? NSImage(systemSymbolName: section.category.icon, accessibilityDescription: nil)
                img?.isTemplate = true
                catIcon.image = img
                catIcon.contentTintColor = RXNativeColor.ink
                catIcon.translatesAutoresizingMaskIntoConstraints = false
                NSLayoutConstraint.activate([
                    catIcon.widthAnchor.constraint(equalToConstant: 15),
                    catIcon.heightAnchor.constraint(equalToConstant: 15),
                ])

                let catLabel = NSTextField(labelWithString: section.category.title)
                catLabel.font = RXNativeFont.bodyStrong
                catLabel.textColor = RXNativeColor.ink

                let catID = section.category.id
                let firstKey = section.groups.first?.keys.first
                let jumpBtn = ClosureSearchButton(
                    title: String(format: ConfigLayout.tr("search.show_in_category", default: "Show in %@"), section.category.title)
                ) { [weak self] in
                    self?.onJump?(catID, firstKey)
                }
                jumpBtn.isBordered = false
                jumpBtn.contentTintColor = RXNativeColor.accent
                jumpBtn.font = RXNativeFont.help

                let catRow = NSStackView(views: [catIcon, catLabel, NSView(), jumpBtn])
                catRow.orientation = .horizontal
                catRow.alignment = .centerY
                catRow.spacing = 6
                secStack.addArrangedSubview(catRow)
                catRow.widthAnchor.constraint(equalTo: secStack.widthAnchor).isActive = true

                for (group, keys) in section.groups {
                    if section.category.id == "diagnostics" {
                        let card = RXNativeCardView()
                        card.cornerRadius = RX.Radius.card
                        let gTitle = NSTextField(labelWithString: group.title)
                        gTitle.font = RXNativeFont.bodyStrong
                        gTitle.textColor = RXNativeColor.ink
                        let gDesc = NSTextField(wrappingLabelWithString: ConfigLayout.tr("diagnostics.search.summary", default: "Inspect live runtime logs, previous session crashes, and process OSLog entries."))
                        gDesc.font = RXNativeFont.help
                        gDesc.textColor = RXNativeColor.inkSecondary
                        let textCol = NSStackView(views: [gTitle, gDesc])
                        textCol.orientation = .vertical
                        textCol.alignment = .leading
                        textCol.spacing = 2
                        let openBtn = ClosureSearchButton(
                            title: ConfigLayout.tr("diagnostics.search.open", default: "Open Diagnostics"),
                            style: .primary
                        ) { [weak self] in
                            self?.onJump?(catID, nil)
                        }
                        let row = NSStackView(views: [textCol, NSView(), openBtn])
                        row.orientation = .horizontal
                        row.alignment = .centerY
                        row.spacing = RX.Space.s3
                        row.translatesAutoresizingMaskIntoConstraints = false
                        card.addSubview(row)
                        NSLayoutConstraint.activate([
                            row.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: RX.Space.s4),
                            row.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -RX.Space.s4),
                            row.topAnchor.constraint(equalTo: card.topAnchor, constant: RX.Space.s4),
                            row.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -RX.Space.s4),
                        ])
                        secStack.addArrangedSubview(card)
                        card.widthAnchor.constraint(equalTo: secStack.widthAnchor).isActive = true
                    } else {
                        let hosts = group.items.compactMap { item -> ConfigHostSettingsSection? in
                            if case let .host(id) = item { return hostSections[id] }
                            return nil
                        }
                        let settings = keys.compactMap { ConfigCatalog.shared.setting(key: $0) }
                        if hosts.isEmpty && settings.isEmpty { continue }

                        let groupStack = NSStackView()
                        groupStack.orientation = .vertical
                        groupStack.alignment = .leading
                        groupStack.spacing = RX.Space.s2

                        let cap = NSTextField(labelWithString: group.title.uppercased())
                        cap.font = .systemFont(ofSize: 10.5, weight: .semibold)
                        cap.textColor = RXNativeColor.inkTertiary
                        let capWrap = NSView()
                        cap.translatesAutoresizingMaskIntoConstraints = false
                        capWrap.addSubview(cap)
                        NSLayoutConstraint.activate([
                            cap.leadingAnchor.constraint(equalTo: capWrap.leadingAnchor, constant: RX.Space.s4),
                            cap.topAnchor.constraint(equalTo: capWrap.topAnchor),
                            cap.bottomAnchor.constraint(equalTo: capWrap.bottomAnchor),
                            cap.trailingAnchor.constraint(lessThanOrEqualTo: capWrap.trailingAnchor),
                        ])
                        groupStack.addArrangedSubview(capWrap)

                        let card = RXNativeCardView()
                        card.cornerRadius = RX.Radius.card
                        let rows = NSStackView()
                        rows.orientation = .vertical
                        rows.alignment = .leading
                        rows.spacing = 0
                        rows.translatesAutoresizingMaskIntoConstraints = false
                        card.addSubview(rows)
                        NSLayoutConstraint.activate([
                            rows.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: RX.Space.s4),
                            rows.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -RX.Space.s4),
                            rows.topAnchor.constraint(equalTo: card.topAnchor),
                            rows.bottomAnchor.constraint(equalTo: card.bottomAnchor),
                        ])
                        for hostSection in hosts {
                            let hv = NSHostingView(rootView: hostSection.content)
                            rows.addArrangedSubview(hv)
                            hv.widthAnchor.constraint(equalTo: rows.widthAnchor).isActive = true
                        }
                        for (idx, setting) in settings.enumerated() {
                            if idx > 0 {
                                let sep = RXNativeHairlineView()
                                sep.translatesAutoresizingMaskIntoConstraints = false
                                sep.heightAnchor.constraint(equalToConstant: 1).isActive = true
                                rows.addArrangedSubview(sep)
                                sep.widthAnchor.constraint(equalTo: rows.widthAnchor).isActive = true
                            }
                            let rowView = ConfigSettingRowNSView(model: model, setting: setting, query: query)
                            rows.addArrangedSubview(rowView)
                            rowView.widthAnchor.constraint(equalTo: rows.widthAnchor).isActive = true
                        }
                        groupStack.addArrangedSubview(card)
                        card.widthAnchor.constraint(equalTo: groupStack.widthAnchor).isActive = true
                        secStack.addArrangedSubview(groupStack)
                        groupStack.widthAnchor.constraint(equalTo: secStack.widthAnchor).isActive = true
                    }
                }
                stack.addArrangedSubview(secStack)
                secStack.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
            }

            if sections.isEmpty {
                let emptyCard = RXNativeCardView()
                emptyCard.cornerRadius = RX.Radius.card
                let msg = NSTextField(labelWithString: String(format: ConfigLayout.tr("search.no_match", default: "No settings match “%@”"), query))
                msg.font = RXNativeFont.bodyStrong
                msg.textColor = RXNativeColor.inkSecondary
                msg.translatesAutoresizingMaskIntoConstraints = false
                emptyCard.addSubview(msg)
                NSLayoutConstraint.activate([
                    msg.centerXAnchor.constraint(equalTo: emptyCard.centerXAnchor),
                    msg.topAnchor.constraint(equalTo: emptyCard.topAnchor, constant: 36),
                    msg.bottomAnchor.constraint(equalTo: emptyCard.bottomAnchor, constant: -36),
                ])
                stack.addArrangedSubview(emptyCard)
                emptyCard.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
            }
        }
    }

    @MainActor
    private final class ClosureSearchButton: RXNativeButton {
        private let onTap: () -> Void
        init(title: String, style: RXNativeButtonStyle = .secondary, onTap: @escaping () -> Void) {
            self.onTap = onTap
            super.init(title: title, style: style, size: .small, target: nil, action: nil)
            target = self
            action = #selector(fired)
        }
        @objc private func fired() { onTap() }
    }
#endif

#if !(os(macOS) || targetEnvironment(macCatalyst))
    @MainActor
    private final class CompactCategoryViewController: UIViewController {
        private let category: ConfigLayout.Category
        private let hostSections: [String: ConfigHostSettingsSection]
        private let model: ConfigEditorModel
        private var cancellables = Set<AnyCancellable>()
        private var showSavedConfirmation = false
        private var previewExpanded = false
        nonisolated(unsafe) private var confirmationTask: Task<Void, Never>?

        private let scrollView = UIScrollView()
        private let contentStack = UIStackView()
        private let errBar = ConfigErrorBarUIView()
        private weak var previewContent: UIView?
        private weak var previewChevron: UIImageView?
        private var previewView: ConfigPreviewUIView?
        private var keybindingView: ConfigKeybindingListUIView?
        private var hostedChildren: [UIViewController] = []

        init(category: ConfigLayout.Category, hostSections: [String: ConfigHostSettingsSection], model: ConfigEditorModel) {
            self.category = category
            self.hostSections = hostSections
            self.model = model
            super.init(nibName: nil, bundle: nil)
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) { fatalError() }

        deinit {
            confirmationTask?.cancel()
        }

        override func viewDidLoad() {
            super.viewDidLoad()
            title = category.title
            navigationItem.title = category.title
            navigationItem.largeTitleDisplayMode = .never
            view.backgroundColor = .systemGroupedBackground

            errBar.onRetry = { [weak self] in _ = self?.model.saveNow() }
            errBar.onDismiss = { [weak self] in self?.model.message = "" }
            errBar.isHidden = model.message.isEmpty

            scrollView.applySoftTopEdgeEffect()
            scrollView.alwaysBounceVertical = true
            scrollView.keyboardDismissMode = .onDrag

            let rootStack = UIStackView(arrangedSubviews: [errBar, scrollView])
            rootStack.axis = .vertical
            rootStack.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(rootStack)

            contentStack.axis = .vertical
            contentStack.spacing = 18
            contentStack.translatesAutoresizingMaskIntoConstraints = false
            scrollView.addSubview(contentStack)

            NSLayoutConstraint.activate([
                rootStack.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                rootStack.trailingAnchor.constraint(equalTo: view.trailingAnchor),
                rootStack.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
                rootStack.bottomAnchor.constraint(equalTo: view.bottomAnchor),

                contentStack.leadingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.leadingAnchor, constant: 16),
                contentStack.trailingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.trailingAnchor, constant: -16),
                contentStack.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor, constant: 12),
                contentStack.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor, constant: -20),
                contentStack.widthAnchor.constraint(equalTo: scrollView.frameLayoutGuide.widthAnchor, constant: -32),
            ])

            buildContent()
            bindModel()
            syncErrorBar()
            syncToolbar()
        }

        override func viewWillAppear(_ animated: Bool) {
            super.viewWillAppear(animated)
            mirrorToolbar()
        }

        override func viewWillDisappear(_ animated: Bool) {
            super.viewWillDisappear(animated)
            confirmationTask?.cancel()
            model.flushPendingSave()
        }

        private func mirrorToolbar() {
            guard let parent, !(parent is UINavigationController) else { return }
            parent.navigationItem.rightBarButtonItem = navigationItem.rightBarButtonItem
        }

        private func bindModel() {
            Publishers.Merge3(model.$document.map { _ in () }, model.$saved.map { _ in () }, model.$message.map { _ in () })
                .receive(on: RunLoop.main)
                .sink { [weak self] in
                    guard let self else { return }
                    self.syncErrorBar()
                    self.syncToolbar()
                    self.previewView?.configure(document: self.model.document)
                    self.keybindingView?.configure(revision: 0)
                }
                .store(in: &cancellables)
            model.$lastSavedAt
                .receive(on: RunLoop.main)
                .sink { [weak self] val in
                    guard let self, val != nil else { return }
                    self.confirmationTask?.cancel()
                    self.showSavedConfirmation = true
                    self.syncToolbar()
                    self.confirmationTask = Task { @MainActor [weak self] in
                        try? await Task.sleep(nanoseconds: 1_800_000_000)
                        guard !Task.isCancelled, let self else { return }
                        self.showSavedConfirmation = false
                        self.syncToolbar()
                    }
                }
                .store(in: &cancellables)
        }

        private func syncErrorBar() {
            let msg = model.message
            errBar.isHidden = msg.isEmpty
            if !msg.isEmpty {
                errBar.configure(message: msg, showRetry: model.isDirty)
            }
        }

        private func syncToolbar() {
            if model.isDirty {
                let save = UIBarButtonItem(
                    title: ConfigLayout.tr("action.save", default: "Save"),
                    style: .done,
                    target: self,
                    action: #selector(saveTapped)
                )
                navigationItem.rightBarButtonItem = save
            } else if showSavedConfirmation {
                let pill = UIStackView()
                pill.axis = .horizontal
                pill.alignment = .center
                pill.spacing = 4
                let icon = UIImageView(image: UIImage(systemName: "checkmark.circle.fill"))
                icon.tintColor = .systemGreen
                icon.preferredSymbolConfiguration = .init(pointSize: 13, weight: .semibold)
                let label = UILabel()
                label.text = ConfigLayout.tr("status.saved", default: "Saved")
                label.font = .preferredFont(forTextStyle: .caption1)
                label.textColor = .systemGreen
                pill.addArrangedSubview(icon)
                pill.addArrangedSubview(label)
                navigationItem.rightBarButtonItem = UIBarButtonItem(customView: pill)
            } else {
                navigationItem.rightBarButtonItem = nil
            }
            mirrorToolbar()
        }

        @objc private func saveTapped() {
            _ = model.saveNow()
        }

        private func buildContent() {
            if category.previews {
                contentStack.addArrangedSubview(makePreviewCard())
            }
            if category.id == "keyboard" {
                let kb = ConfigKeybindingListUIView(model: model)
                keybindingView = kb
                contentStack.addArrangedSubview(kb)
            } else {
                for group in category.groups {
                    if let section = makeGroupView(group) {
                        contentStack.addArrangedSubview(section)
                    }
                }
            }
        }

        private func makePreviewCard() -> UIView {
            let card = UIView()
            card.backgroundColor = .secondarySystemGroupedBackground
            card.layer.cornerRadius = 16
            card.layer.cornerCurve = .continuous

            let eye = UIImageView(image: UIImage(systemName: "eye.fill"))
            eye.tintColor = .systemIndigo
            eye.preferredSymbolConfiguration = .init(pointSize: 12, weight: .semibold)
            let title = UILabel()
            title.text = ConfigLayout.tr("preview.title", default: "Preview")
            title.font = .preferredFont(forTextStyle: .subheadline).withWeight(.semibold)
            title.textColor = .label
            let chevron = UIImageView(image: UIImage(systemName: "chevron.right"))
            chevron.tintColor = .tertiaryLabel
            chevron.preferredSymbolConfiguration = .init(pointSize: 12, weight: .semibold)
            previewChevron = chevron

            let header = UIStackView(arrangedSubviews: [eye, title, UIView(), chevron])
            header.axis = .horizontal
            header.alignment = .center
            header.spacing = 8
            header.isLayoutMarginsRelativeArrangement = true
            header.layoutMargins = UIEdgeInsets(top: 14, left: 14, bottom: 14, right: 14)
            header.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(togglePreview)))
            header.isUserInteractionEnabled = true

            let preview = ConfigPreviewUIView()
            preview.configure(document: model.document)
            preview.clipsToBounds = true
            preview.layer.cornerRadius = 12
            preview.layer.cornerCurve = .continuous
            previewView = preview
            let wrap = UIView()
            wrap.isHidden = true
            preview.translatesAutoresizingMaskIntoConstraints = false
            wrap.addSubview(preview)
            NSLayoutConstraint.activate([
                preview.leadingAnchor.constraint(equalTo: wrap.leadingAnchor, constant: 14),
                preview.trailingAnchor.constraint(equalTo: wrap.trailingAnchor, constant: -14),
                preview.topAnchor.constraint(equalTo: wrap.topAnchor),
                preview.bottomAnchor.constraint(equalTo: wrap.bottomAnchor, constant: -14),
            ])
            previewContent = wrap

            let vstack = UIStackView(arrangedSubviews: [header, wrap])
            vstack.axis = .vertical
            vstack.translatesAutoresizingMaskIntoConstraints = false
            card.addSubview(vstack)
            NSLayoutConstraint.activate([
                vstack.leadingAnchor.constraint(equalTo: card.leadingAnchor),
                vstack.trailingAnchor.constraint(equalTo: card.trailingAnchor),
                vstack.topAnchor.constraint(equalTo: card.topAnchor),
                vstack.bottomAnchor.constraint(equalTo: card.bottomAnchor),
            ])
            return card
        }

        @objc private func togglePreview() {
            previewExpanded.toggle()
            UIView.animate(withDuration: 0.24, delay: 0, usingSpringWithDamping: 0.85, initialSpringVelocity: 0) {
                self.previewContent?.isHidden = !self.previewExpanded
                self.previewChevron?.transform = self.previewExpanded ? CGAffineTransform(rotationAngle: .pi / 2) : .identity
                self.view.layoutIfNeeded()
            }
        }

        private func makeGroupView(_ group: ConfigLayout.Group) -> UIView? {
            let hosts = group.items.compactMap { item -> ConfigHostSettingsSection? in
                if case let .host(id) = item { return hostSections[id] }
                return nil
            }
            let settings = group.items.compactMap { item -> String? in
                if case let .setting(key) = item { return key }
                return nil
            }.compactMap { ConfigCatalog.shared.setting(key: $0) }
            guard !hosts.isEmpty || !settings.isEmpty else { return nil }

            let container = UIStackView()
            container.axis = .vertical
            container.spacing = 8

            let caption = UILabel()
            caption.text = group.title.uppercased()
            caption.font = .preferredFont(forTextStyle: .footnote).withWeight(.medium)
            caption.textColor = .secondaryLabel
            caption.numberOfLines = 0
            let captionWrap = UIView()
            caption.translatesAutoresizingMaskIntoConstraints = false
            captionWrap.addSubview(caption)
            NSLayoutConstraint.activate([
                caption.leadingAnchor.constraint(equalTo: captionWrap.leadingAnchor, constant: 14),
                caption.trailingAnchor.constraint(equalTo: captionWrap.trailingAnchor, constant: -14),
                caption.topAnchor.constraint(equalTo: captionWrap.topAnchor),
                caption.bottomAnchor.constraint(equalTo: captionWrap.bottomAnchor),
            ])
            container.addArrangedSubview(captionWrap)

            let card = UIView()
            card.backgroundColor = .secondarySystemGroupedBackground
            card.layer.cornerRadius = 16
            card.layer.cornerCurve = .continuous
            let rowsStack = UIStackView()
            rowsStack.axis = .vertical
            rowsStack.translatesAutoresizingMaskIntoConstraints = false
            card.addSubview(rowsStack)
            NSLayoutConstraint.activate([
                rowsStack.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 14),
                rowsStack.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -14),
                rowsStack.topAnchor.constraint(equalTo: card.topAnchor),
                rowsStack.bottomAnchor.constraint(equalTo: card.bottomAnchor),
            ])

            for hostSection in hosts {
                let host = UIHostingController(rootView: hostSection.content)
                host.view.backgroundColor = .clear
                addHostedChild(host, into: rowsStack)
            }
            for (idx, setting) in settings.enumerated() {
                if idx > 0 {
                    let sep = UIView()
                    sep.backgroundColor = .separator.withAlphaComponent(0.55)
                    sep.translatesAutoresizingMaskIntoConstraints = false
                    sep.heightAnchor.constraint(equalToConstant: 0.5).isActive = true
                    rowsStack.addArrangedSubview(sep)
                }
                let row = ConfigSettingRowUIView(model: model, setting: setting, query: "")
                rowsStack.addArrangedSubview(row)
            }
            container.addArrangedSubview(card)
            return container
        }

        private func addHostedChild(_ child: UIViewController, into stack: UIStackView) {
            addChild(child)
            hostedChildren.append(child)
            stack.addArrangedSubview(child.view)
            child.didMove(toParent: self)
        }
    }

    private extension UIFont {
        func withWeight(_ weight: UIFont.Weight) -> UIFont {
            let desc = fontDescriptor.addingAttributes([.traits: [UIFontDescriptor.TraitKey.weight: weight]])
            return UIFont(descriptor: desc, size: pointSize)
        }
    }

    /// iPhone and iPad: pure UIKit grouped category list + search results +
    /// native `UISearchController` and toolbar menu pushing `CompactCategoryViewController`.
    private struct CompactSettingsBridge: UIViewControllerRepresentable {
        let categories: [ConfigLayout.Category]
        let hostSections: [String: ConfigHostSettingsSection]
        let model: ConfigEditorModel
        let onApplied: ((Double?) -> Void)?

        func makeUIViewController(context _: Context) -> CompactSettingsViewController {
            CompactSettingsViewController(categories: categories, hostSections: hostSections, model: model, onApplied: onApplied)
        }

        func updateUIViewController(_ vc: CompactSettingsViewController, context _: Context) {
            vc.update(categories: categories, hostSections: hostSections, onApplied: onApplied)
        }
    }

    @MainActor
    private final class CompactSettingsViewController: UIViewController, UISearchResultsUpdating {
        private var categories: [ConfigLayout.Category]
        private var hostSections: [String: ConfigHostSettingsSection]
        private let model: ConfigEditorModel
        private var onApplied: ((Double?) -> Void)?
        private var cancellables = Set<AnyCancellable>()
        private var searchText = ""

        private let errBar = ConfigErrorBarUIView()
        private let tableView: CompactSettingsTableView
        private let searchResultsView: ConfigSearchResultsUIView
        private let searchController = UISearchController(searchResultsController: nil)

        init(
            categories: [ConfigLayout.Category],
            hostSections: [String: ConfigHostSettingsSection],
            model: ConfigEditorModel,
            onApplied: ((Double?) -> Void)?
        ) {
            self.categories = categories
            self.hostSections = hostSections
            self.model = model
            self.onApplied = onApplied
            tableView = CompactSettingsTableView(model: model)
            searchResultsView = ConfigSearchResultsUIView(model: model)
            super.init(nibName: nil, bundle: nil)
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) { fatalError() }

        func update(categories: [ConfigLayout.Category], hostSections: [String: ConfigHostSettingsSection], onApplied: ((Double?) -> Void)?) {
            self.categories = categories
            self.hostSections = hostSections
            self.onApplied = onApplied
            model.onApplied = onApplied
            tableView.configure(categories: categories)
            if !searchText.isEmpty {
                searchResultsView.configure(query: searchText, categories: categories, hostSections: hostSections)
            }
        }

        override func viewDidLoad() {
            super.viewDidLoad()
            view.backgroundColor = .systemGroupedBackground
            model.onApplied = onApplied

            errBar.onRetry = { [weak self] in _ = self?.model.saveNow() }
            errBar.onDismiss = { [weak self] in self?.model.message = "" }
            errBar.isHidden = model.message.isEmpty

            tableView.onSelect = { [weak self] category in
                guard let self else { return }
                let vc = CompactCategoryViewController(category: category, hostSections: self.hostSections, model: self.model)
                self.navigationController?.pushViewController(vc, animated: true)
            }
            tableView.configure(categories: categories)

            searchResultsView.isHidden = true
            searchResultsView.onJump = { [weak self] catID in
                guard let self, let category = self.categories.first(where: { $0.id == catID }) else { return }
                self.searchController.isActive = false
                let vc = CompactCategoryViewController(category: category, hostSections: self.hostSections, model: self.model)
                self.navigationController?.pushViewController(vc, animated: true)
            }

            let contentContainer = UIView()
            tableView.translatesAutoresizingMaskIntoConstraints = false
            searchResultsView.translatesAutoresizingMaskIntoConstraints = false
            contentContainer.addSubview(tableView)
            contentContainer.addSubview(searchResultsView)
            NSLayoutConstraint.activate([
                tableView.leadingAnchor.constraint(equalTo: contentContainer.leadingAnchor),
                tableView.trailingAnchor.constraint(equalTo: contentContainer.trailingAnchor),
                tableView.topAnchor.constraint(equalTo: contentContainer.topAnchor),
                tableView.bottomAnchor.constraint(equalTo: contentContainer.bottomAnchor),
                searchResultsView.leadingAnchor.constraint(equalTo: contentContainer.leadingAnchor),
                searchResultsView.trailingAnchor.constraint(equalTo: contentContainer.trailingAnchor),
                searchResultsView.topAnchor.constraint(equalTo: contentContainer.topAnchor),
                searchResultsView.bottomAnchor.constraint(equalTo: contentContainer.bottomAnchor),
            ])

            let rootStack = UIStackView(arrangedSubviews: [errBar, contentContainer])
            rootStack.axis = .vertical
            rootStack.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(rootStack)
            NSLayoutConstraint.activate([
                rootStack.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                rootStack.trailingAnchor.constraint(equalTo: view.trailingAnchor),
                rootStack.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
                rootStack.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            ])

            searchController.obscuresBackgroundDuringPresentation = false
            searchController.searchResultsUpdater = self
            searchController.searchBar.placeholder = ConfigLayout.tr("search.prompt", default: "Search settings")
            navigationItem.searchController = searchController

            Publishers.Merge3(model.$document.map { _ in () }, model.$saved.map { _ in () }, model.$message.map { _ in () })
                .receive(on: RunLoop.main)
                .sink { [weak self] in
                    self?.syncErrorBar()
                    self?.syncToolbar()
                }
                .store(in: &cancellables)
            syncErrorBar()
            syncToolbar()
        }

        override func viewWillAppear(_ animated: Bool) {
            super.viewWillAppear(animated)
            model.onApplied = onApplied
            mirrorNavItem()
        }

        override func viewWillDisappear(_ animated: Bool) {
            super.viewWillDisappear(animated)
            model.flushPendingSave()
        }

        private func mirrorNavItem() {
            guard let parent, !(parent is UINavigationController) else { return }
            parent.navigationItem.searchController = navigationItem.searchController
            parent.navigationItem.rightBarButtonItems = navigationItem.rightBarButtonItems
        }

        private func syncErrorBar() {
            let msg = model.message
            errBar.isHidden = msg.isEmpty
            if !msg.isEmpty { errBar.configure(message: msg, showRetry: model.isDirty) }
        }

        private func syncToolbar() {
            var items: [UIBarButtonItem] = []
            let moreBtn = UIBarButtonItem(
                image: UIImage(systemName: "ellipsis.circle"),
                menu: makeMoreMenu()
            )
            moreBtn.accessibilityLabel = ConfigLayout.tr("action.more", default: "More")
            items.append(moreBtn)
            if model.isDirty {
                items.append(UIBarButtonItem(
                    title: ConfigLayout.tr("action.save", default: "Save"),
                    style: .done,
                    target: self,
                    action: #selector(saveTapped)
                ))
            }
            navigationItem.rightBarButtonItems = items
            mirrorNavItem()
        }

        private func makeMoreMenu() -> UIMenu {
            var groups: [UIMenu] = []
            if model.isDirty {
                groups.append(UIMenu(options: .displayInline, children: [
                    UIAction(title: ConfigLayout.tr("action.save", default: "Save"), image: UIImage(systemName: "checkmark.circle")) { [weak self] _ in
                        _ = self?.model.saveNow()
                    },
                ]))
            }
            groups.append(UIMenu(options: .displayInline, children: [
                UIAction(
                    title: ConfigLayout.tr("action.undo", default: "Undo"),
                    image: UIImage(systemName: "arrow.uturn.backward"),
                    attributes: model.undoStack.isEmpty ? [.disabled] : []
                ) { [weak self] _ in self?.model.undo() },
                UIAction(
                    title: ConfigLayout.tr("action.redo", default: "Redo"),
                    image: UIImage(systemName: "arrow.uturn.forward"),
                    attributes: model.redoStack.isEmpty ? [.disabled] : []
                ) { [weak self] _ in self?.model.redo() },
            ]))
            groups.append(UIMenu(options: .displayInline, children: [
                UIAction(
                    title: ConfigLayout.tr("action.reset_terminal_settings", default: "Reset Terminal Settings…"),
                    image: UIImage(systemName: "arrow.counterclockwise"),
                    attributes: .destructive
                ) { [weak self] _ in self?.confirmReset() },
            ]))
            return UIMenu(children: groups)
        }

        @objc private func saveTapped() { _ = model.saveNow() }

        private func confirmReset() {
            let alert = UIAlertController(
                title: ConfigLayout.tr("dialog.reset_terminal.title", default: "Reset every terminal setting to its default?"),
                message: ConfigLayout.tr("dialog.reset_terminal.message", default: "Tamio's General and Connection preferences are kept."),
                preferredStyle: .actionSheet
            )
            alert.addAction(UIAlertAction(title: ConfigLayout.tr("action.reset", default: "Reset"), style: .destructive) { [weak self] _ in
                self?.model.edit { $0 = ConfigDocument() }
            })
            alert.addAction(UIAlertAction(title: ConfigLayout.tr("action.cancel", default: "Cancel"), style: .cancel))
            alert.popoverPresentationController?.barButtonItem = navigationItem.rightBarButtonItems?.first
            present(alert, animated: true)
        }

        func updateSearchResults(for searchController: UISearchController) {
            let text = searchController.searchBar.text ?? ""
            guard text != searchText else { return }
            searchText = text
            let empty = text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            tableView.isHidden = !empty
            searchResultsView.isHidden = empty
            if !empty {
                searchResultsView.configure(query: text, categories: categories, hostSections: hostSections)
            }
        }
    }

    @MainActor
    private final class ConfigSearchResultsUIView: UIScrollView {
        var onJump: ((String) -> Void)?
        private let model: ConfigEditorModel
        private let stack = UIStackView()
        private var lastQuery = ""

        init(model: ConfigEditorModel) {
            self.model = model
            super.init(frame: .zero)
            applySoftTopEdgeEffect()
            backgroundColor = .systemGroupedBackground
            keyboardDismissMode = .onDrag
            alwaysBounceVertical = true

            stack.axis = .vertical
            stack.spacing = 20
            stack.translatesAutoresizingMaskIntoConstraints = false
            addSubview(stack)
            NSLayoutConstraint.activate([
                stack.leadingAnchor.constraint(equalTo: contentLayoutGuide.leadingAnchor, constant: 16),
                stack.trailingAnchor.constraint(equalTo: contentLayoutGuide.trailingAnchor, constant: -16),
                stack.topAnchor.constraint(equalTo: contentLayoutGuide.topAnchor, constant: 12),
                stack.bottomAnchor.constraint(equalTo: contentLayoutGuide.bottomAnchor, constant: -24),
                stack.widthAnchor.constraint(equalTo: frameLayoutGuide.widthAnchor, constant: -32),
            ])
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) { fatalError() }

        func configure(query: String, categories: [ConfigLayout.Category], hostSections: [String: ConfigHostSettingsSection]) {
            guard query != lastQuery else { return }
            lastQuery = query

            for sub in stack.arrangedSubviews {
                stack.removeArrangedSubview(sub)
                sub.removeFromSuperview()
            }

            let (sections, total) = ConfigSearchEngine.matches(query: query, categories: categories, hostSections: hostSections)

            let title = UILabel()
            title.text = ConfigLayout.tr("search.results.title", default: "Search Results")
            title.font = .preferredFont(forTextStyle: .title2).withWeight(.bold)
            title.textColor = .label
            let sub = UILabel()
            sub.text = ConfigSearchEngine.subtitle(count: total, query: query)
            sub.font = .preferredFont(forTextStyle: .footnote)
            sub.textColor = .secondaryLabel
            let head = UIStackView(arrangedSubviews: [title, sub])
            head.axis = .vertical
            head.spacing = 2
            stack.addArrangedSubview(head)

            for section in sections {
                let secStack = UIStackView()
                secStack.axis = .vertical
                secStack.spacing = 10

                let icon = UIImageView(image: UIImage(systemName: section.category.icon))
                icon.tintColor = .label
                icon.preferredSymbolConfiguration = .init(pointSize: 14, weight: .semibold)
                let catLbl = UILabel()
                catLbl.text = section.category.title
                catLbl.font = .preferredFont(forTextStyle: .subheadline).withWeight(.semibold)
                catLbl.textColor = .label
                let catID = section.category.id
                let showBtn = UIButton(type: .system)
                showBtn.setTitle(String(format: ConfigLayout.tr("search.show_in_category", default: "Show in %@"), section.category.title), for: .normal)
                showBtn.titleLabel?.font = .preferredFont(forTextStyle: .footnote)
                showBtn.addAction(UIAction { [weak self] _ in self?.onJump?(catID) }, for: .touchUpInside)
                let catRow = UIStackView(arrangedSubviews: [icon, catLbl, UIView(), showBtn])
                catRow.axis = .horizontal
                catRow.alignment = .center
                catRow.spacing = 6
                secStack.addArrangedSubview(catRow)

                for (group, keys) in section.groups {
                    let settings = keys.compactMap { ConfigCatalog.shared.setting(key: $0) }
                    if settings.isEmpty { continue }
                    let cap = UILabel()
                    cap.text = group.title.uppercased()
                    cap.font = .preferredFont(forTextStyle: .footnote).withWeight(.medium)
                    cap.textColor = .secondaryLabel
                    let capWrap = UIView()
                    cap.translatesAutoresizingMaskIntoConstraints = false
                    capWrap.addSubview(cap)
                    NSLayoutConstraint.activate([
                        cap.leadingAnchor.constraint(equalTo: capWrap.leadingAnchor, constant: 14),
                        cap.trailingAnchor.constraint(equalTo: capWrap.trailingAnchor, constant: -14),
                        cap.topAnchor.constraint(equalTo: capWrap.topAnchor),
                        cap.bottomAnchor.constraint(equalTo: capWrap.bottomAnchor),
                    ])
                    secStack.addArrangedSubview(capWrap)

                    let card = UIView()
                    card.backgroundColor = .secondarySystemGroupedBackground
                    card.layer.cornerRadius = 16
                    card.layer.cornerCurve = .continuous
                    let rows = UIStackView()
                    rows.axis = .vertical
                    rows.translatesAutoresizingMaskIntoConstraints = false
                    card.addSubview(rows)
                    NSLayoutConstraint.activate([
                        rows.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 14),
                        rows.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -14),
                        rows.topAnchor.constraint(equalTo: card.topAnchor),
                        rows.bottomAnchor.constraint(equalTo: card.bottomAnchor),
                    ])
                    for (idx, setting) in settings.enumerated() {
                        if idx > 0 {
                            let sep = UIView()
                            sep.backgroundColor = .separator.withAlphaComponent(0.55)
                            sep.translatesAutoresizingMaskIntoConstraints = false
                            sep.heightAnchor.constraint(equalToConstant: 0.5).isActive = true
                            rows.addArrangedSubview(sep)
                        }
                        rows.addArrangedSubview(ConfigSettingRowUIView(model: model, setting: setting, query: query))
                    }
                    secStack.addArrangedSubview(card)
                }
                stack.addArrangedSubview(secStack)
            }

            if sections.isEmpty {
                var cfg = UIContentUnavailableConfiguration.search()
                cfg.text = String(format: ConfigLayout.tr("search.no_match", default: "No settings match “%@”"), query)
                let empty = UIContentUnavailableView(configuration: cfg)
                stack.addArrangedSubview(empty)
            }
        }
    }

    @MainActor
    private final class CompactSettingsTableView: UITableView, UITableViewDataSource, UITableViewDelegate {
        var onSelect: ((ConfigLayout.Category) -> Void)?
        private let model: ConfigEditorModel
        private var sections: [(section: ConfigLayout.Category.Section, members: [ConfigLayout.Category])] = []
        private var lastSig = ""
        private var cancellables = Set<AnyCancellable>()

        private static let cellID = "CompactSettingsCategoryCell"

        init(model: ConfigEditorModel) {
            self.model = model
            super.init(frame: .zero, style: .insetGrouped)
            applySoftTopEdgeEffect()
            backgroundColor = .systemGroupedBackground
            dataSource = self
            delegate = self
            register(CompactCategoryCell.self, forCellReuseIdentifier: Self.cellID)
            Publishers.Merge(model.$document.map { _ in () }, model.$saved.map { _ in () })
                .receive(on: RunLoop.main)
                .sink { [weak self] in self?.reloadData() }
                .store(in: &cancellables)
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) { fatalError() }

        func configure(categories: [ConfigLayout.Category]) {
            let sig = categories.map(\.id).joined(separator: ",")
            guard sig != lastSig else { return }
            lastSig = sig
            sections = [ConfigLayout.Category.Section.app, .terminal, .info].compactMap { section in
                let members = categories.filter { $0.section == section }
                return members.isEmpty ? nil : (section, members)
            }
            reloadData()
        }

        private func customizedCount(_ category: ConfigLayout.Category) -> Int {
            model.document.overrides.keys.filter { ConfigLayout.categoryOfKey[$0]?.id == category.id }.count
        }

        private func hasUnsavedChanges(_ category: ConfigLayout.Category) -> Bool {
            let allKeys = Set(model.document.overrides.keys).union(model.saved.overrides.keys)
            return allKeys.contains { key in
                ConfigLayout.categoryOfKey[key]?.id == category.id
                    && model.document.overrides[key] != model.saved.overrides[key]
            }
        }

        private static func categoryTint(_ id: String) -> UIColor {
            switch id {
            case "text": .systemIndigo
            case "colors": .systemPink
            case "cursor": .systemOrange
            case "window": .systemBlue
            case "input": .systemTeal
            case "keyboard": .systemPurple
            case "advanced": .secondaryLabel
            default: .systemBlue
            }
        }

        func numberOfSections(in _: UITableView) -> Int { sections.count }

        func tableView(_: UITableView, numberOfRowsInSection section: Int) -> Int {
            sections[section].members.count
        }

        func tableView(_: UITableView, titleForHeaderInSection section: Int) -> String? {
            let title = sections[section].section.localizedTitle
            return title.isEmpty ? nil : title
        }

        func tableView(_: UITableView, titleForFooterInSection section: Int) -> String? {
            sections[section].section == .terminal
                ? ConfigLayout.tr("settings.autosave_footer", default: "Changes are saved and applied to terminals automatically.")
                : nil
        }

        func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
            let cell = tableView.dequeueReusableCell(withIdentifier: Self.cellID, for: indexPath) as! CompactCategoryCell
            let category = sections[indexPath.section].members[indexPath.row]
            let tint = Self.categoryTint(category.id)
            if hasUnsavedChanges(category) {
                cell.configure(
                    title: category.title,
                    icon: category.icon,
                    tint: tint,
                    badge: ConfigLayout.tr("status.unsaved", default: "Unsaved"),
                    badgeColor: .systemOrange
                )
            } else {
                let count = customizedCount(category)
                let badge = count > 0 ? String(format: ConfigLayout.tr("category.custom_count", default: "%d custom"), count) : nil
                cell.configure(title: category.title, icon: category.icon, tint: tint, badge: badge, badgeColor: tint)
            }
            return cell
        }

        func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
            tableView.deselectRow(at: indexPath, animated: true)
            let category = sections[indexPath.section].members[indexPath.row]
            onSelect?(category)
        }
    }

    @MainActor
    private final class CompactCategoryCell: UITableViewCell {
        private let iconBox = UIView()
        private let iconView = UIImageView()
        private let titleLabel = UILabel()
        private let badgeBox = UIView()
        private let badgeLabel = UILabel()

        override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
            super.init(style: style, reuseIdentifier: reuseIdentifier)
            accessoryType = .disclosureIndicator

            iconBox.layer.cornerRadius = 8
            iconBox.layer.cornerCurve = .continuous
            iconBox.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                iconBox.widthAnchor.constraint(equalToConstant: 28),
                iconBox.heightAnchor.constraint(equalToConstant: 28),
            ])

            iconView.contentMode = .scaleAspectFit
            iconView.translatesAutoresizingMaskIntoConstraints = false
            iconBox.addSubview(iconView)
            NSLayoutConstraint.activate([
                iconView.centerXAnchor.constraint(equalTo: iconBox.centerXAnchor),
                iconView.centerYAnchor.constraint(equalTo: iconBox.centerYAnchor),
                iconView.widthAnchor.constraint(equalToConstant: 18),
                iconView.heightAnchor.constraint(equalToConstant: 18),
            ])

            titleLabel.font = .preferredFont(forTextStyle: .body)
            titleLabel.textColor = .label
            titleLabel.numberOfLines = 0

            badgeBox.layer.cornerRadius = 10
            badgeBox.layer.cornerCurve = .continuous
            badgeLabel.font = .monospacedDigitSystemFont(ofSize: 12, weight: .semibold)
            badgeLabel.translatesAutoresizingMaskIntoConstraints = false
            badgeBox.addSubview(badgeLabel)
            badgeBox.setContentHuggingPriority(.required, for: .horizontal)
            badgeBox.setContentCompressionResistancePriority(.required, for: .horizontal)
            NSLayoutConstraint.activate([
                badgeLabel.leadingAnchor.constraint(equalTo: badgeBox.leadingAnchor, constant: 8),
                badgeLabel.trailingAnchor.constraint(equalTo: badgeBox.trailingAnchor, constant: -8),
                badgeLabel.topAnchor.constraint(equalTo: badgeBox.topAnchor, constant: 3),
                badgeLabel.bottomAnchor.constraint(equalTo: badgeBox.bottomAnchor, constant: -3),
            ])

            let row = UIStackView(arrangedSubviews: [iconBox, titleLabel, badgeBox])
            row.axis = .horizontal
            row.alignment = .center
            row.spacing = 12
            row.translatesAutoresizingMaskIntoConstraints = false
            contentView.addSubview(row)

            NSLayoutConstraint.activate([
                row.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 16),
                row.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -10),
                row.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 9),
                row.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -9),
            ])
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) { fatalError() }

        func configure(title: String, icon: String, tint: UIColor, badge: String?, badgeColor: UIColor) {
            titleLabel.text = title
            iconBox.backgroundColor = tint.withAlphaComponent(0.13)
            let cfg = UIImage.SymbolConfiguration(pointSize: 13.5, weight: .semibold)
                .applying(UIImage.SymbolConfiguration(hierarchicalColor: tint))
            iconView.image = UIImage(systemName: icon, withConfiguration: cfg)
            if let badge {
                badgeLabel.text = badge
                badgeLabel.textColor = badgeColor
                badgeBox.backgroundColor = badgeColor.withAlphaComponent(0.13)
                badgeBox.isHidden = false
            } else {
                badgeBox.isHidden = true
            }
        }
    }
#endif

#if os(macOS)
    private extension View {
        /// Search in the window toolbar, only while Settings is the page on
        /// screen: Settings stays mounted out of sight. Tamio's own field, plain
        /// like the rest of the toolbar, with no capsule around it.
        @ViewBuilder
        func configSearch(text: Binding<String>, active: Bool) -> some View {
            let field = RXSearchField(ConfigLayout.tr("search.prompt", default: "Search settings"), text: text, width: 200)
            if #available(macOS 26.0, *) {
                rxPlainToolbar {
                    if active {
                        ToolbarSpacer(.flexible)
                        ToolbarItem(placement: .primaryAction) { field }
                    }
                }
            } else {
                rxPlainToolbar {
                    if active {
                        ToolbarItem(placement: .primaryAction) { field }
                    }
                }
            }
        }
    }
#endif
