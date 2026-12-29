//
//  FileTransferView.swift
//  TamioMobile
//
//  Concurrent SFTP built on TamioModule's FileBrowser and TransferQueue:
//  - iPad (regular width >= 720pt): dual-pane browser (Local + Server, or any
//    two servers for direct relay copies), mirroring the Mac app.
//  - iPhone (compact): full-screen browser with instant Local/Remote switcher.
//  - Non-blocking background TransferQueue bar & expandable sheet with speed,
//    progress, cancel, retry, and collision confirmation (Replace / Keep Both /
//    Skip).
//  - Inline Runestone remote text editing via RemoteFileEditorView.
//

import Combine
import SPIndicator
import SwiftUI
import TamioDesign
import TamioModule
import UIKit
import UniformTypeIdentifiers

enum FilesPreference {
    static let showsHiddenKey = "sb.moe.tamio.files.showsHidden"
}

@MainActor
final class MobileFilePaneModel: ObservableObject {
    enum SortColumn: String, CaseIterable {
        case name = "Name"
        case modified = "Modified"
        case size = "Size"
        case kind = "Kind"

        var localizedTitle: String {
            switch self {
            case .name: String(localized: "Name")
            case .modified: String(localized: "Modified")
            case .size: String(localized: "Size")
            case .kind: String(localized: "Kind")
            }
        }
    }

    @Published var browser: FileBrowser
    @Published var filter = ""
    @Published var sort: SortColumn = .name
    @Published var ascending = true

    private struct CacheKey: Equatable {
        let browserID: UUID
        let entriesRevision: UInt64
        let filter: String
        let sort: SortColumn
        let ascending: Bool
        let showsHidden: Bool
    }

    private var cachedKey: CacheKey?
    private var cachedEntries: [FileEntry] = []

    init(browser: FileBrowser) {
        self.browser = browser
        browser.reload()
    }

    func switchTo(_ next: FileBrowser) {
        if let previous = browser as? RemoteBrowser, previous !== next {
            previous.disconnect()
        }
        filter = ""
        cachedKey = nil
        cachedEntries = []
        browser = next
        next.reload()
    }

    func entries(_ all: [FileEntry], showsHidden: Bool) -> [FileEntry] {
        let key = CacheKey(
            browserID: browser.id,
            entriesRevision: browser.entriesRevision,
            filter: filter,
            sort: sort,
            ascending: ascending,
            showsHidden: showsHidden
        )
        if cachedKey == key { return cachedEntries }
        let needle = filter.trimmingCharacters(in: .whitespaces).lowercased()
        let visible = showsHidden ? all : all.filter { !$0.name.hasPrefix(".") }
        let shown = needle.isEmpty ? visible : visible.filter { $0.name.lowercased().contains(needle) }
        let sorted = shown.sorted { lhs, rhs in
            if lhs.isDirectory != rhs.isDirectory { return lhs.isDirectory }
            let ordered: Bool = switch sort {
            case .name: lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
            case .modified: (lhs.modified ?? .distantPast) < (rhs.modified ?? .distantPast)
            case .size: (lhs.size ?? 0) < (rhs.size ?? 0)
            case .kind: lhs.kind.localizedStandardCompare(rhs.kind) == .orderedAscending
            }
            return ascending ? ordered : !ordered
        }
        cachedKey = key
        cachedEntries = sorted
        return sorted
    }
}

struct FileTransferView: View {
    @ObservedObject var context: FileTransferContext
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var queue = TransferQueue.shared
    @State private var queueTrigger = 0

    enum CompactPane: String, CaseIterable {
        case remote = "Server"
        case local = "Local"
    }

    var body: some View {
        FileTransferVCBridge(context: context, queueTrigger: queueTrigger)
            .ignoresSafeArea()
            .appleGroupedBackground()
            .navigationTitle(context.machine.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItemGroup(placement: .primaryAction) {
                    Button {
                        queueTrigger &+= 1
                    } label: {
                        Label("Transfers", systemImage: queue.active.isEmpty ? "arrow.up.arrow.down.circle" : "arrow.up.arrow.down.circle.fill")
                    }
                    .badge(queue.active.count)

                    Button {
                        UIBridge.openFileContainer()
                    } label: {
                        Label("Open Files App", systemImage: "folder")
                    }

                    Button(role: .destructive) {
                        FileTransferManager.shared.end(for: context.id)
                        dismiss()
                    } label: {
                        Label("Close", rx: "xmark")
                    }
                }
            }
    }
}

private struct FileTransferVCBridge: UIViewControllerRepresentable {
    let context: FileTransferContext
    let queueTrigger: Int

    func makeUIViewController(context _: Context) -> FileTransferViewController {
        FileTransferViewController(context: context, managesNavigationItem: false)
    }

    func updateUIViewController(_ vc: FileTransferViewController, context _: Context) {
        vc.handleQueueTrigger(queueTrigger)
    }
}

// MARK: - Pure UIKit Dual-Pane SFTP Controller

@MainActor
final class FileTransferViewController: UIViewController, UIDocumentPickerDelegate {
    private let context: FileTransferContext
    private let managesNavigationItem: Bool
    private let localModel = MobileFilePaneModel(browser: LocalBrowser())
    private let remoteModel: MobileFilePaneModel
    private let queue = TransferQueue.shared

    private var activeCompactPane: FileTransferView.CompactPane = .remote
    private var lastDualPane: Bool?
    private var lastQueueTrigger = 0
    private var followedSerial: Int?
    private var cancellables = Set<AnyCancellable>()
    private weak var uploadTargetPane: MobileBrowserPaneUIView?
    private weak var transfersBarItem: UIBarButtonItem?

    private let panePicker = RXMailCategoryPickerView(compact: true, scrollEnabled: true)
    private let panePickerWrap = UIView()
    private let splitStack = UIStackView()
    private let divider = UIView()
    private lazy var localPane = MobileBrowserPaneUIView(model: localModel, peer: remoteModel, context: context, hostVC: self)
    private lazy var remotePane = MobileBrowserPaneUIView(model: remoteModel, peer: localModel, context: context, hostVC: self)
    private let transferBar = TransferBarStripUIView(onTap: {})
    private var transferBarHeight: NSLayoutConstraint?

    private struct PendingTransfer {
        let sources: [String]
        let from: RDMachine?
        let to: RDMachine?
        let destination: String
        let conflictNames: [String]
        let onDone: () -> Void
    }

    init(context: FileTransferContext, managesNavigationItem: Bool = true) {
        self.context = context
        self.managesNavigationItem = managesNavigationItem
        remoteModel = MobileFilePaneModel(browser: RemoteBrowser(machine: context.machine))
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemGroupedBackground

        if managesNavigationItem {
            navigationItem.title = context.machine.name
            navigationItem.largeTitleDisplayMode = .never
            let transfersBtn = UIBarButtonItem(
                image: UIImage(systemName: queue.active.isEmpty ? "arrow.up.arrow.down.circle" : "arrow.up.arrow.down.circle.fill"),
                style: .plain,
                target: self,
                action: #selector(presentQueueSheet)
            )
            transfersBtn.accessibilityLabel = String(localized: "Transfers")
            transfersBarItem = transfersBtn
            let filesBtn = UIBarButtonItem(
                image: UIImage(systemName: "folder"),
                style: .plain,
                target: self,
                action: #selector(openFilesTapped)
            )
            filesBtn.accessibilityLabel = String(localized: "Open Files App")
            let closeBtn = UIBarButtonItem(
                image: UIImage(systemName: "xmark"),
                style: .plain,
                target: self,
                action: #selector(closeTapped)
            )
            closeBtn.tintColor = .systemRed
            closeBtn.accessibilityLabel = String(localized: "Close")
            navigationItem.rightBarButtonItems = [closeBtn, filesBtn, transfersBtn]
        }

        panePicker.translatesAutoresizingMaskIntoConstraints = false
        panePicker.onSelect = { [weak self] id in
            guard let self else { return }
            self.activeCompactPane = (id == "local") ? .local : .remote
            self.updatePaneVisibility(force: true)
        }
        panePickerWrap.translatesAutoresizingMaskIntoConstraints = false
        panePickerWrap.addSubview(panePicker)
        NSLayoutConstraint.activate([
            panePicker.leadingAnchor.constraint(equalTo: panePickerWrap.leadingAnchor, constant: RX.Space.s4),
            panePicker.trailingAnchor.constraint(equalTo: panePickerWrap.trailingAnchor, constant: -RX.Space.s4),
            panePicker.topAnchor.constraint(equalTo: panePickerWrap.topAnchor, constant: RX.Space.s2),
            panePicker.bottomAnchor.constraint(equalTo: panePickerWrap.bottomAnchor, constant: -RX.Space.s2),
        ])

        divider.backgroundColor = RXNativeColor.hairline
        divider.translatesAutoresizingMaskIntoConstraints = false
        divider.widthAnchor.constraint(equalToConstant: 1).isActive = true

        splitStack.axis = .horizontal
        splitStack.alignment = .fill
        splitStack.distribution = .fill
        splitStack.spacing = 0
        splitStack.translatesAutoresizingMaskIntoConstraints = false
        splitStack.addArrangedSubview(localPane)
        splitStack.addArrangedSubview(divider)
        splitStack.addArrangedSubview(remotePane)

        let equalW = localPane.widthAnchor.constraint(equalTo: remotePane.widthAnchor)
        equalW.priority = .defaultHigh
        equalW.isActive = true

        transferBar.onTap = { [weak self] in self?.presentQueueSheet() }
        transferBar.translatesAutoresizingMaskIntoConstraints = false
        let barH = transferBar.heightAnchor.constraint(equalToConstant: queue.jobs.isEmpty ? 0 : 45)
        barH.isActive = true
        transferBarHeight = barH
        transferBar.isHidden = queue.jobs.isEmpty

        let root = UIStackView(arrangedSubviews: [panePickerWrap, splitStack, transferBar])
        root.axis = .vertical
        root.spacing = 0
        root.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(root)

        NSLayoutConstraint.activate([
            root.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            root.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            root.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            root.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])

        wireQueueCompletion()
        followTerminalDirectory()

        localModel.objectWillChange.receive(on: RunLoop.main).sink { [weak self] _ in
            DispatchQueue.main.async { self?.refreshPanePicker(animated: false) }
        }.store(in: &cancellables)
        remoteModel.objectWillChange.receive(on: RunLoop.main).sink { [weak self] _ in
            DispatchQueue.main.async { self?.refreshPanePicker(animated: false) }
        }.store(in: &cancellables)
        queue.objectWillChange.receive(on: RunLoop.main).sink { [weak self] _ in
            DispatchQueue.main.async { self?.refreshQueueChrome() }
        }.store(in: &cancellables)
        TerminalDirectories.shared.$latest.receive(on: RunLoop.main).sink { [weak self] _ in
            self?.followTerminalDirectory()
        }.store(in: &cancellables)

        refreshPanePicker(animated: false)
        updatePaneVisibility(force: true)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        updatePaneVisibility(force: false)
    }

    func handleQueueTrigger(_ trigger: Int) {
        guard trigger != lastQueueTrigger else { return }
        lastQueueTrigger = trigger
        presentQueueSheet()
    }

    private var isDualPane: Bool {
        traitCollection.horizontalSizeClass == .regular && view.bounds.width >= 720
    }

    private func updatePaneVisibility(force: Bool) {
        let dual = isDualPane
        guard force || lastDualPane != dual else { return }
        lastDualPane = dual
        panePickerWrap.isHidden = dual
        divider.isHidden = !dual
        if dual {
            localPane.isHidden = false
            remotePane.isHidden = false
        } else {
            localPane.isHidden = (activeCompactPane != .local)
            remotePane.isHidden = (activeCompactPane != .remote)
            refreshPanePicker(animated: !force)
        }
    }

    private func refreshPanePicker(animated: Bool) {
        let items = [
            RXMailPickerItem(
                id: "remote",
                title: remoteModel.browser.title,
                systemImage: "externaldrive.connected.to.line.below",
                tint: .systemBlue,
                showsTitleWhenUnselected: true
            ),
            RXMailPickerItem(
                id: "local",
                title: localModel.browser.title,
                systemImage: "iphone",
                tint: .systemTeal,
                showsTitleWhenUnselected: true
            ),
        ]
        panePicker.configure(items: items, selectedID: activeCompactPane == .local ? "local" : "remote", animated: animated)
    }

    private func refreshQueueChrome() {
        let hasJobs = !queue.jobs.isEmpty
        transferBar.isHidden = !hasJobs
        transferBarHeight?.constant = hasJobs ? 45 : 0
        transfersBarItem?.image = UIImage(systemName: queue.active.isEmpty ? "arrow.up.arrow.down.circle" : "arrow.up.arrow.down.circle.fill")
    }

    private func wireQueueCompletion() {
        TransferQueue.shared.onFinish = { [weak localModel, weak remoteModel] job in
            if job.to == nil {
                localModel?.browser.reload()
            }
            if let dest = job.to {
                if remoteModel?.browser.machine?.id == dest.id { remoteModel?.browser.reload() }
                if localModel?.browser.machine?.id == dest.id { localModel?.browser.reload() }
            }
            if job.state == .done {
                let indicator = SPIndicatorView(
                    title: String(localized: "Transfer Completed"),
                    message: job.title,
                    preset: .done
                )
                indicator.presentWindow = UIWindow.shutUpKeyWindow
                indicator.present(haptic: .success, completion: nil)
            }
        }
    }

    private func followTerminalDirectory() {
        guard let report = TerminalDirectories.shared.latest[context.machine.id], report.serial != followedSerial else { return }
        followedSerial = report.serial
        if remoteModel.browser.machine?.id == context.machine.id {
            remoteModel.browser.open(report.path, syncTerminal: false)
        }
    }

    func openEditor(remotePath: String) {
        let nav = UINavigationController()
        let editor = RemoteFileEditorViewController(transferContext: context, remotePath: remotePath) { [weak nav] in
            nav?.dismissModalSheet(animated: true)
        }
        nav.viewControllers = [editor]
        nav.modalPresentationStyle = .fullScreen
        present(nav, animated: true)
    }

    func presentUploadPicker(for pane: MobileBrowserPaneUIView) {
        uploadTargetPane = pane
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.item], asCopy: true)
        picker.allowsMultipleSelection = true
        picker.delegate = self
        present(picker, animated: true)
    }

    func documentPicker(_: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        guard let pane = uploadTargetPane, !urls.isEmpty else { return }
        let browser = pane.model.browser
        startTransfer(
            sources: urls.map(\.path),
            from: nil,
            to: browser.machine,
            destination: browser.path,
            targetEntries: browser.entries
        ) {
            browser.reload()
        }
    }

    func startTransfer(
        sources: [String],
        from: RDMachine?,
        to: RDMachine?,
        destination: String,
        targetEntries: [FileEntry],
        onDone: @escaping () -> Void
    ) {
        guard !sources.isEmpty else { return }
        let existing = Set(targetEntries.map(\.name))
        let conflicts = sources
            .map { ($0 as NSString).lastPathComponent }
            .filter { existing.contains($0) }
        let pending = PendingTransfer(
            sources: sources,
            from: from,
            to: to,
            destination: destination,
            conflictNames: conflicts,
            onDone: onDone
        )
        if conflicts.isEmpty {
            enqueueTransfer(pending, collision: .replace)
        } else {
            presentCollisionPrompt(pending)
        }
    }

    private func presentCollisionPrompt(_ pending: PendingTransfer) {
        let names = pending.conflictNames
        let title = names.count == 1
            ? String(localized: "“\(names[0])” already exists")
            : String(localized: "\(names.count) items already exist")
        let preview = names.prefix(3).joined(separator: ", ")
        let message = String(localized: "Choose how to handle existing items in the destination folder (\(preview)).")
        let alert = UIAlertController(title: title, message: message, preferredStyle: .actionSheet)
        alert.addAction(UIAlertAction(title: String(localized: "Replace"), style: .destructive) { [weak self] _ in
            self?.enqueueTransfer(pending, collision: .replace)
        })
        alert.addAction(UIAlertAction(title: String(localized: "Keep Both"), style: .default) { [weak self] _ in
            self?.enqueueTransfer(pending, collision: .keepBoth)
        })
        alert.addAction(UIAlertAction(title: String(localized: "Skip"), style: .default) { [weak self] _ in
            self?.enqueueTransfer(pending, collision: .skip)
        })
        alert.addAction(UIAlertAction(title: String(localized: "Cancel"), style: .cancel))
        if let pop = alert.popoverPresentationController {
            pop.sourceView = view
            pop.sourceRect = CGRect(x: view.bounds.midX, y: view.bounds.midY, width: 1, height: 1)
            pop.permittedArrowDirections = []
        }
        present(alert, animated: true)
    }

    private func enqueueTransfer(_ pending: PendingTransfer, collision: TransferJob.Collision) {
        if pending.from == nil, pending.to == nil {
            let sources = pending.sources
            let destination = pending.destination
            let onDone = pending.onDone
            Task {
                do {
                    try await Task.detached {
                        try TransferPlacement.copyLocally(sources, into: destination, collision)
                    }.value
                    onDone()
                } catch {
                    UIBridge.presentError(with: error.localizedDescription)
                }
            }
            return
        }
        let direction: TransferJob.Direction = if pending.from == nil {
            .upload
        } else if pending.to == nil {
            .download
        } else {
            .relay
        }
        let fromRemote = [localModel.browser, remoteModel.browser].compactMap { $0 as? RemoteBrowser }.first { $0.server.id == pending.from?.id }
        let toRemote = [localModel.browser, remoteModel.browser].compactMap { $0 as? RemoteBrowser }.first { $0.server.id == pending.to?.id }
        let job = TransferJob(
            direction: direction,
            sources: pending.sources,
            from: pending.from,
            to: pending.to,
            destination: pending.destination,
            collision: collision,
            useSudoFrom: fromRemote?.isSudoActive ?? false,
            sudoPasswordFrom: fromRemote?.activeSudoPassword,
            useSudoTo: toRemote?.isSudoActive ?? false,
            sudoPasswordTo: toRemote?.activeSudoPassword
        )
        TransferQueue.shared.enqueue(job)
        pending.onDone()
    }

    @objc private func presentQueueSheet() {
        let vc = TransferQueueTableController(onClose: { [weak self] in
            self?.dismiss(animated: true)
        })
        let nav = UINavigationController(rootViewController: vc)
        nav.applyZoomTransition { [weak self] in
            guard let self, !self.transferBar.isHidden, self.transferBar.window != nil else { return nil }
            return self.transferBar
        }
        present(nav, animated: true)
    }

    @objc private func openFilesTapped() {
        UIBridge.openFileContainer()
    }

    @objc private func closeTapped() {
        FileTransferManager.shared.end(for: context.id)
        dismiss(animated: true)
    }
}

// MARK: - Pure UIKit Single Browser Pane

@MainActor
final class MobileBrowserPaneUIView: UIView {
    let model: MobileFilePaneModel
    private let peer: MobileFilePaneModel
    private let context: FileTransferContext
    private weak var hostVC: FileTransferViewController?

    private let listVC = MobileFileListTableController()
    private var cancellables = Set<AnyCancellable>()
    private var browserCancellable: AnyCancellable?
    private var observedBrowserID: UUID?
    private var renderScheduled = false
    private var lastPathKey = ""

    private let sourceBtn = UIButton(type: .system)
    private let sudoBtn = UIButton(type: .system)
    private let spinner = UIActivityIndicatorView(style: .medium)
    private let backBtn = UIButton(type: .system)
    private let upBtn = UIButton(type: .system)
    private let moreBtn = UIButton(type: .system)
    private let pathScroll = UIScrollView()
    private let pathStack = UIStackView()

    private var showsHidden: Bool {
        get { UserDefaults.standard.bool(forKey: FilesPreference.showsHiddenKey) }
        set {
            UserDefaults.standard.set(newValue, forKey: FilesPreference.showsHiddenKey)
            scheduleRender()
        }
    }

    init(model: MobileFilePaneModel, peer: MobileFilePaneModel, context: FileTransferContext, hostVC: FileTransferViewController) {
        self.model = model
        self.peer = peer
        self.context = context
        self.hostVC = hostVC
        super.init(frame: .zero)
        buildUI()
        wireList()
        bind()
        render()
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    private func bind() {
        model.objectWillChange.receive(on: RunLoop.main).sink { [weak self] _ in self?.scheduleRender() }.store(in: &cancellables)
        TamioStore.shared.objectWillChange.receive(on: RunLoop.main).sink { [weak self] _ in self?.scheduleRender() }.store(in: &cancellables)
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

    private func buildUI() {
        // Header row
        sourceBtn.showsMenuAsPrimaryAction = true
        sourceBtn.contentHorizontalAlignment = .leading
        sourceBtn.setContentHuggingPriority(.defaultLow, for: .horizontal)
        sourceBtn.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        sourceBtn.menu = UIMenu(children: [
            UIDeferredMenuElement.uncached { [weak self] done in
                done(self?.buildSourceMenuItems() ?? [])
            },
        ])

        sudoBtn.addAction(UIAction { [weak self] _ in self?.sudoTapped() }, for: .touchUpInside)
        sudoBtn.setContentHuggingPriority(.required, for: .horizontal)
        sudoBtn.setContentCompressionResistancePriority(.required, for: .horizontal)

        spinner.hidesWhenStopped = true
        spinner.isHidden = true
        spinner.transform = CGAffineTransform(scaleX: 0.72, y: 0.72)
        spinner.setContentHuggingPriority(.required, for: .horizontal)
        spinner.setContentCompressionResistancePriority(.required, for: .horizontal)

        let uploadBtn = makeHeaderIconBtn("arrow.up.doc", tip: String(localized: "Upload from Files")) { [weak self] in
            guard let self else { return }
            self.hostVC?.presentUploadPicker(for: self)
        }
        let mkdirBtn = makeHeaderIconBtn("folder.badge.plus", tip: String(localized: "New Folder")) { [weak self] in
            self?.askNewFolder()
        }
        let refreshBtn = makeHeaderIconBtn("arrow.clockwise", tip: String(localized: "Refresh")) { [weak self] in
            self?.model.browser.reload()
        }

        var moreCfg = UIButton.Configuration.plain()
        moreCfg.image = UIImage(systemName: "ellipsis")
        moreCfg.baseForegroundColor = RXNativeColor.inkSecondary
        moreCfg.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 4, bottom: 6, trailing: 4)
        moreBtn.configuration = moreCfg
        moreBtn.setContentHuggingPriority(.required, for: .horizontal)
        moreBtn.setContentCompressionResistancePriority(.required, for: .horizontal)
        moreBtn.showsMenuAsPrimaryAction = true
        moreBtn.menu = UIMenu(children: [
            UIDeferredMenuElement.uncached { [weak self] done in
                done(self?.buildMoreMenuItems() ?? [])
            },
        ])

        let headerSpacer = UIView()
        headerSpacer.setContentHuggingPriority(.fittingSizeLevel, for: .horizontal)
        headerSpacer.setContentCompressionResistancePriority(.fittingSizeLevel, for: .horizontal)

        let header = UIStackView(arrangedSubviews: [sourceBtn, headerSpacer, sudoBtn, spinner, uploadBtn, mkdirBtn, refreshBtn, moreBtn])
        header.axis = .horizontal
        header.alignment = .center
        header.spacing = 4
        header.isLayoutMarginsRelativeArrangement = true
        header.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 0, leading: RX.Space.s3, bottom: 0, trailing: RX.Space.s2)
        header.heightAnchor.constraint(equalToConstant: 44).isActive = true

        // Path bar
        configureNavBtn(backBtn, symbol: "chevron.left") { [weak self] in self?.model.browser.goBack() }
        configureNavBtn(upBtn, symbol: "arrow.up") { [weak self] in self?.model.browser.goUp() }
        pathScroll.showsHorizontalScrollIndicator = false
        pathScroll.translatesAutoresizingMaskIntoConstraints = false
        pathStack.axis = .horizontal
        pathStack.alignment = .center
        pathStack.spacing = 4
        pathStack.translatesAutoresizingMaskIntoConstraints = false
        pathScroll.addSubview(pathStack)
        NSLayoutConstraint.activate([
            pathScroll.heightAnchor.constraint(equalToConstant: 32),
            pathStack.leadingAnchor.constraint(equalTo: pathScroll.contentLayoutGuide.leadingAnchor),
            pathStack.trailingAnchor.constraint(equalTo: pathScroll.contentLayoutGuide.trailingAnchor),
            pathStack.topAnchor.constraint(equalTo: pathScroll.contentLayoutGuide.topAnchor),
            pathStack.bottomAnchor.constraint(equalTo: pathScroll.contentLayoutGuide.bottomAnchor),
            pathStack.heightAnchor.constraint(equalTo: pathScroll.frameLayoutGuide.heightAnchor),
        ])

        let pathBar = UIStackView(arrangedSubviews: [backBtn, upBtn, pathScroll])
        pathBar.axis = .horizontal
        pathBar.alignment = .center
        pathBar.spacing = RX.Space.s2
        pathBar.isLayoutMarginsRelativeArrangement = true
        pathBar.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 0, leading: RX.Space.s3, bottom: 0, trailing: RX.Space.s3)
        pathBar.heightAnchor.constraint(equalToConstant: 36).isActive = true

        let h1 = UIView(); h1.backgroundColor = RXNativeColor.hairline; h1.heightAnchor.constraint(equalToConstant: 1).isActive = true
        let h2 = UIView(); h2.backgroundColor = RXNativeColor.hairline; h2.heightAnchor.constraint(equalToConstant: 1).isActive = true

        let root = UIStackView(arrangedSubviews: [header, h1, pathBar, h2, listVC.view])
        root.axis = .vertical
        root.spacing = 0
        root.translatesAutoresizingMaskIntoConstraints = false
        addSubview(root)
        NSLayoutConstraint.activate([
            root.leadingAnchor.constraint(equalTo: leadingAnchor),
            root.trailingAnchor.constraint(equalTo: trailingAnchor),
            root.topAnchor.constraint(equalTo: topAnchor),
            root.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    private func makeHeaderIconBtn(_ symbol: String, tip: String, action: @escaping () -> Void) -> UIButton {
        var cfg = UIButton.Configuration.plain()
        cfg.image = UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 13.5, weight: .regular))
        cfg.baseForegroundColor = RXNativeColor.inkSecondary
        cfg.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 4, bottom: 6, trailing: 4)
        let b = UIButton(configuration: cfg)
        b.accessibilityLabel = tip
        b.setContentHuggingPriority(.required, for: .horizontal)
        b.setContentCompressionResistancePriority(.required, for: .horizontal)
        b.addAction(UIAction { _ in action() }, for: .touchUpInside)
        return b
    }

    private func configureNavBtn(_ button: UIButton, symbol: String, action: @escaping () -> Void) {
        var cfg = UIButton.Configuration.plain()
        cfg.image = UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 12, weight: .semibold))
        cfg.contentInsets = NSDirectionalEdgeInsets(top: 4, leading: 4, bottom: 4, trailing: 4)
        button.configuration = cfg
        button.setContentHuggingPriority(.required, for: .horizontal)
        button.addAction(UIAction { _ in action() }, for: .touchUpInside)
    }

    private func wireList() {
        listVC.onFilterChange = { [weak self] next in
            if self?.model.filter != next { self?.model.filter = next }
        }
        listVC.onRefresh = { [weak self] in self?.model.browser.reload() }
        listVC.onOpenFolder = { [weak self] entry in self?.model.browser.open(entry.path) }
        listVC.onEdit = { [weak self] entry in self?.hostVC?.openEditor(remotePath: entry.path) }
        listVC.onCopyToPeer = { [weak self] entry in
            guard let self else { return }
            self.hostVC?.startTransfer(
                sources: [entry.path],
                from: self.model.browser.machine,
                to: self.peer.browser.machine,
                destination: self.peer.browser.path,
                targetEntries: self.peer.browser.entries
            ) {
                self.peer.browser.reload()
            }
        }
        listVC.onRename = { [weak self] entry in self?.askRename(entry) }
        listVC.onDelete = { [weak self] entry in self?.askDelete(entry) }
    }

    private func render() {
        let browser = model.browser
        if browser.id != observedBrowserID {
            observedBrowserID = browser.id
            browserCancellable?.cancel()
            browserCancellable = browser.objectWillChange
                .receive(on: RunLoop.main)
                .sink { [weak self] _ in self?.scheduleRender() }
        }

        var srcCfg = UIButton.Configuration.plain()
        srcCfg.title = browser.title
        srcCfg.image = UIImage(systemName: browser.machine == nil ? "folder" : "server.rack", withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .semibold))
        srcCfg.imagePadding = 5
        srcCfg.baseForegroundColor = RXNativeColor.ink
        srcCfg.contentInsets = .zero
        srcCfg.titleLineBreakMode = .byWordWrapping
        srcCfg.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var out = incoming
            out.font = RXNativeFont.sectionTitle
            return out
        }
        sourceBtn.configuration = srcCfg

        if let remote = browser as? RemoteBrowser {
            sudoBtn.isHidden = false
            var sCfg = remote.isSudoActive ? UIButton.Configuration.rxProminentGlass() : UIButton.Configuration.rxGlass()
            sCfg.title = "sudo"
            sCfg.image = UIImage(systemName: remote.isSudoActive ? "lock.open.fill" : "shield", withConfiguration: UIImage.SymbolConfiguration(pointSize: 10, weight: .semibold))
            sCfg.imagePadding = 3
            sCfg.cornerStyle = .capsule
            sCfg.titleLineBreakMode = .byClipping
            sCfg.baseForegroundColor = remote.isSudoActive ? .systemOrange : .secondaryLabel
            if #available(iOS 26.0, *) {
                sCfg.baseBackgroundColor = remote.isSudoActive ? UIColor.systemOrange.withAlphaComponent(0.22) : nil
            } else {
                sCfg.baseBackgroundColor = remote.isSudoActive ? UIColor.systemOrange.withAlphaComponent(0.16) : UIColor.label.withAlphaComponent(0.06)
            }
            sCfg.contentInsets = NSDirectionalEdgeInsets(top: 3, leading: 7, bottom: 3, trailing: 7)
            sCfg.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
                var out = incoming
                out.font = .monospacedSystemFont(ofSize: 11, weight: .semibold)
                return out
            }
            sudoBtn.configuration = sCfg
            let busy = browser.isLoading || remote.connecting
            spinner.isHidden = !busy
            if busy { spinner.startAnimating() } else { spinner.stopAnimating() }
        } else {
            sudoBtn.isHidden = true
            spinner.isHidden = !browser.isLoading
            if browser.isLoading { spinner.startAnimating() } else { spinner.stopAnimating() }
        }

        backBtn.isEnabled = !browser.back.isEmpty
        upBtn.isEnabled = (browser.path != "/")
        rebuildPathBarIfNeeded(browser: browser)

        let entries = model.entries(browser.entries, showsHidden: showsHidden)
        listVC.update(
            browser: browser,
            peer: peer.browser,
            entries: entries,
            filter: model.filter,
            error: browser.error,
            isLoading: browser.isLoading
        )
    }

    private func rebuildPathBarIfNeeded(browser: FileBrowser) {
        let parts = URL(fileURLWithPath: browser.path).pathComponents
        var items: [(String, String)] = []
        var running = ""
        for (idx, part) in parts.enumerated() {
            if idx == 0 {
                running = "/"
                items.append(("/", "/"))
            } else {
                running = (running as NSString).appendingPathComponent(part)
                items.append((part, running))
            }
        }
        if items.isEmpty { items = [("/", "/")] }
        let key = items.map(\.1).joined(separator: "|")
        guard key != lastPathKey else { return }
        lastPathKey = key

        for sub in pathStack.arrangedSubviews {
            pathStack.removeArrangedSubview(sub)
            sub.removeFromSuperview()
        }
        for (idx, item) in items.enumerated() {
            let btn = UIButton(type: .system)
            btn.setTitle(item.0, for: .normal)
            btn.titleLabel?.font = .monospacedSystemFont(ofSize: 12, weight: idx == items.count - 1 ? .semibold : .regular)
            btn.setTitleColor(idx == items.count - 1 ? RXNativeColor.ink : RXNativeColor.inkSecondary, for: .normal)
            btn.addAction(UIAction { [weak self] _ in self?.model.browser.open(item.1) }, for: .touchUpInside)
            pathStack.addArrangedSubview(btn)
            if idx != items.count - 1 {
                let chev = UIImageView(image: UIImage(systemName: "chevron.right", withConfiguration: UIImage.SymbolConfiguration(pointSize: 9, weight: .semibold)))
                chev.tintColor = RXNativeColor.inkTertiary
                chev.contentMode = .scaleAspectFit
                chev.setContentHuggingPriority(.required, for: .horizontal)
                chev.setContentCompressionResistancePriority(.required, for: .horizontal)
                pathStack.addArrangedSubview(chev)
            }
        }
    }

    private func buildSourceMenuItems() -> [UIMenuElement] {
        var out: [UIMenuElement] = [
            UIAction(title: String(localized: "Local (Documents)"), image: UIImage(systemName: "folder")) { [weak self] _ in
                self?.model.switchTo(LocalBrowser())
            },
        ]
        let machines = TamioStore.shared.machineGroup.machines
        if !machines.isEmpty {
            let mActions = machines.map { machine in
                UIAction(title: machine.name, image: UIImage(systemName: "server.rack")) { [weak self] _ in
                    self?.model.switchTo(RemoteBrowser(machine: machine))
                }
            }
            out.append(UIMenu(options: .displayInline, children: mActions))
        }
        return out
    }

    private func buildMoreMenuItems() -> [UIMenuElement] {
        let hidden = UIAction(title: String(localized: "Show Hidden Files"), state: showsHidden ? .on : .off) { [weak self] _ in
            self?.showsHidden.toggle()
        }
        let sortActions = MobileFilePaneModel.SortColumn.allCases.map { col in
            UIAction(title: col.localizedTitle, state: model.sort == col ? .on : .off) { [weak self] _ in
                self?.model.sort = col
            }
        }
        let order = UIAction(
            title: model.ascending ? String(localized: "Ascending") : String(localized: "Descending"),
            image: UIImage(systemName: model.ascending ? "arrow.up" : "arrow.down")
        ) { [weak self] _ in
            self?.model.ascending.toggle()
        }
        let goTo = UIAction(title: String(localized: "Go to Folder…"), image: UIImage(systemName: "arrow.right")) { [weak self] _ in
            self?.askGoToPath()
        }
        return [
            UIMenu(options: .displayInline, children: [hidden]),
            UIMenu(title: String(localized: "Sort by"), children: sortActions + [order]),
            UIMenu(options: .displayInline, children: [goTo]),
        ]
    }

    private func sudoTapped() {
        guard let remote = model.browser as? RemoteBrowser else { return }
        if remote.isSudoActive {
            Task {
                await remote.disableSudo()
                if remote.server.id == context.machine.id { await context.disableSudo() }
            }
            return
        }
        let alert = UIAlertController(
            title: String(localized: "Use sudo for remote files"),
            message: String(localized: "Elevates SFTP browsing, transfers, and editing for this session only. Your SSH terminal is not elevated and the password is never saved."),
            preferredStyle: .alert
        )
        alert.addTextField { tf in
            tf.isSecureTextEntry = true
            tf.placeholder = String(localized: "Sudo password (optional)")
        }
        alert.addAction(UIAlertAction(title: String(localized: "Enable sudo"), style: .default) { [weak self] _ in
            guard let self else { return }
            let pw = alert.textFields?.first?.text ?? ""
            Task {
                let passwordArg = pw.isEmpty ? nil : pw
                if let err = await remote.enableSudo(password: passwordArg) {
                    UIBridge.presentError(with: err.message)
                } else if remote.server.id == self.context.machine.id {
                    _ = await self.context.enableSudo(password: passwordArg)
                }
            }
        })
        alert.addAction(UIAlertAction(title: String(localized: "Cancel"), style: .cancel))
        hostVC?.present(alert, animated: true)
    }

    private func askNewFolder() {
        let browser = model.browser
        UIBridge.askForInputText(title: String(localized: "New Folder"), message: "", placeholder: String(localized: "Folder Name"), payload: "", canCancel: true) { name in
            guard name.isValidAsFilename else {
                UIBridge.presentError(with: String(localized: "Invalid folder name."))
                return
            }
            Task {
                if let error = await browser.makeFolder(named: name) {
                    UIBridge.presentError(with: error.message)
                }
            }
        }
    }

    private func askGoToPath() {
        let browser = model.browser
        UIBridge.askForInputText(title: String(localized: "Go to Folder"), message: "", placeholder: "/path/to/folder", payload: browser.path, canCancel: true) { path in
            let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed.hasPrefix("/") else {
                UIBridge.presentError(with: String(localized: "Path must start with /."))
                return
            }
            browser.open(trimmed)
        }
    }

    private func askRename(_ entry: FileEntry) {
        let browser = model.browser
        UIBridge.askForInputText(title: String(localized: "Rename"), message: "", placeholder: entry.name, payload: entry.name, canCancel: true) { next in
            guard next.isValidAsFilename else {
                UIBridge.presentError(with: String(localized: "Invalid filename."))
                return
            }
            Task {
                if let error = await browser.rename(entry, to: next) {
                    UIBridge.presentError(with: error.message)
                }
            }
        }
    }

    private func askDelete(_ entry: FileEntry) {
        let browser = model.browser
        UIBridge.requiresConfirmation(message: String(localized: "Delete \(entry.name)?"), confirmTitle: String(localized: "Delete"), destructive: true) { confirmed in
            guard confirmed else { return }
            Task {
                if let error = await browser.delete([entry]) {
                    UIBridge.presentError(with: error.message)
                }
            }
        }
    }
}

// MARK: - Virtualized UIKit File Browser Table

private final class MobileFileListTableController: UIViewController, UITableViewDataSource, UITableViewDelegate, UISearchBarDelegate {
    private static let cellID = "MobileFileUITableCell"

    private let searchBar = UISearchBar()
    private let tableView = UITableView(frame: .zero, style: .plain)
    private let refreshControl = UIRefreshControl()
    private let stateStack = UIStackView()
    private let stateIcon = UIImageView()
    private let stateTitle = UILabel()
    private let stateMessage = UILabel()
    private let retryButton = UIButton(type: .system)

    private var entries: [FileEntry] = []
    private var browserMachine: RDMachine?
    private var peerMachine: RDMachine?
    private var lastSignature: [String] = []
    private var lastError: String?
    private var lastLoading = false
    private var lastFilter = ""

    var onFilterChange: ((String) -> Void)?
    var onRefresh: (() -> Void)?
    var onOpenFolder: ((FileEntry) -> Void)?
    var onEdit: ((FileEntry) -> Void)?
    var onCopyToPeer: ((FileEntry) -> Void)?
    var onRename: ((FileEntry) -> Void)?
    var onDelete: ((FileEntry) -> Void)?

    override func viewDidLoad() {
        super.viewDidLoad()
        tableView.applySoftTopEdgeEffect()
        view.backgroundColor = .clear

        searchBar.translatesAutoresizingMaskIntoConstraints = false
        searchBar.placeholder = String(localized: "Filter files")
        searchBar.searchBarStyle = .minimal
        searchBar.autocapitalizationType = .none
        searchBar.autocorrectionType = .no
        searchBar.delegate = self

        tableView.translatesAutoresizingMaskIntoConstraints = false
        tableView.backgroundColor = .clear
        tableView.separatorStyle = .singleLine
        tableView.rowHeight = UITableView.automaticDimension
        tableView.estimatedRowHeight = 52
        tableView.keyboardDismissMode = .onDrag
        tableView.dataSource = self
        tableView.delegate = self
        tableView.register(MobileFileUITableCell.self, forCellReuseIdentifier: Self.cellID)
        refreshControl.addTarget(self, action: #selector(handleRefresh), for: .valueChanged)
        tableView.refreshControl = refreshControl

        stateStack.translatesAutoresizingMaskIntoConstraints = false
        stateStack.axis = .vertical
        stateStack.alignment = .center
        stateStack.spacing = 10
        stateIcon.preferredSymbolConfiguration = .init(pointSize: 32, weight: .regular)
        stateIcon.tintColor = RXNativeColor.inkTertiary
        stateTitle.font = RXNativeFont.sectionTitle
        stateTitle.textColor = RXNativeColor.ink
        stateTitle.textAlignment = .center
        stateMessage.font = RXNativeFont.help
        stateMessage.textColor = RXNativeColor.inkSecondary
        stateMessage.textAlignment = .center
        stateMessage.numberOfLines = 0
        var btnConfig = UIButton.Configuration.rxProminentGlass()
        btnConfig.title = String(localized: "Retry")
        btnConfig.cornerStyle = .capsule
        btnConfig.baseBackgroundColor = RXNativeColor.accentSolid
        btnConfig.baseForegroundColor = RXNativeColor.onAccent
        retryButton.configuration = btnConfig
        retryButton.addTarget(self, action: #selector(handleRefresh), for: .touchUpInside)

        stateStack.addArrangedSubview(stateIcon)
        stateStack.addArrangedSubview(stateTitle)
        stateStack.addArrangedSubview(stateMessage)
        stateStack.addArrangedSubview(retryButton)

        view.addSubview(searchBar)
        view.addSubview(tableView)
        view.addSubview(stateStack)

        NSLayoutConstraint.activate([
            searchBar.topAnchor.constraint(equalTo: view.topAnchor),
            searchBar.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 4),
            searchBar.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -4),

            tableView.topAnchor.constraint(equalTo: searchBar.bottomAnchor),
            tableView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            tableView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            tableView.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            stateStack.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            stateStack.centerYAnchor.constraint(equalTo: view.centerYAnchor, constant: 16),
            stateStack.leadingAnchor.constraint(greaterThanOrEqualTo: view.leadingAnchor, constant: 24),
            stateStack.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -24),
        ])
    }

    func update(
        browser: FileBrowser,
        peer: FileBrowser,
        entries: [FileEntry],
        filter: String,
        error: String?,
        isLoading: Bool
    ) {
        browserMachine = browser.machine
        peerMachine = peer.machine
        if searchBar.text != filter, !searchBar.isFirstResponder {
            searchBar.text = filter
        }

        let signature = entries.map { "\($0.path)|\($0.size ?? -1)|\($0.permissions)" }
        let changed = signature != lastSignature || error != lastError || isLoading != lastLoading || filter != lastFilter
        guard changed else { return }

        lastSignature = signature
        lastError = error
        lastLoading = isLoading
        lastFilter = filter
        self.entries = entries

        if !isLoading, refreshControl.isRefreshing {
            refreshControl.endRefreshing()
        }

        if let error {
            searchBar.isHidden = true
            tableView.isHidden = true
            stateStack.isHidden = false
            stateIcon.image = UIImage(systemName: "exclamationmark.triangle")
            stateTitle.text = String(localized: "Could not open folder")
            stateMessage.text = error
            stateMessage.isHidden = false
            retryButton.isHidden = false
        } else if entries.isEmpty, !isLoading {
            searchBar.isHidden = filter.isEmpty
            tableView.isHidden = true
            stateStack.isHidden = false
            stateIcon.image = UIImage(systemName: filter.isEmpty ? "folder" : "magnifyingglass")
            stateTitle.text = filter.isEmpty ? String(localized: "Empty folder") : String(localized: "No matches")
            stateMessage.isHidden = true
            retryButton.isHidden = true
        } else {
            searchBar.isHidden = false
            tableView.isHidden = false
            stateStack.isHidden = true
            tableView.reloadData()
        }
    }

    @objc private func handleRefresh() {
        onRefresh?()
    }

    func searchBar(_: UISearchBar, textDidChange searchText: String) {
        onFilterChange?(searchText)
    }

    func searchBarSearchButtonClicked(_ searchBar: UISearchBar) {
        searchBar.resignFirstResponder()
    }

    private func transferLabel() -> String {
        if browserMachine == nil, let target = peerMachine {
            return String(localized: "Upload to \(target.name)")
        }
        if browserMachine != nil, peerMachine == nil {
            return String(localized: "Download to Device")
        }
        if let target = peerMachine {
            return String(localized: "Copy to \(target.name)")
        }
        return String(localized: "Copy to Other Pane")
    }

    private func makeMenu(for entry: FileEntry) -> UIMenu {
        let tooLarge = (entry.size ?? 0) > FileTransferContext.editableSizeLimit
        var primary: [UIAction] = []
        if entry.isDirectory {
            primary.append(UIAction(title: String(localized: "Open"), image: UIImage(systemName: "arrow.right")) { [weak self] _ in
                self?.onOpenFolder?(entry)
            })
        } else if browserMachine != nil {
            primary.append(UIAction(
                title: tooLarge ? String(localized: "Too Large to Edit") : String(localized: "Edit"),
                image: UIImage(systemName: "pencil"),
                attributes: tooLarge ? [.disabled] : []
            ) { [weak self] _ in
                self?.onEdit?(entry)
            })
        }
        primary.append(UIAction(
            title: transferLabel(),
            image: UIImage(systemName: browserMachine == nil ? "arrow.up.circle" : "arrow.down.circle")
        ) { [weak self] _ in
            self?.onCopyToPeer?(entry)
        })

        let editGroup = UIMenu(options: .displayInline, children: [
            UIAction(title: String(localized: "Rename…"), image: UIImage(systemName: "pencil")) { [weak self] _ in
                self?.onRename?(entry)
            },
            UIAction(title: String(localized: "Copy Path"), image: UIImage(systemName: "doc.on.clipboard")) { _ in
                UIBridge.sendPasteboard(str: entry.path)
            },
        ])

        let dangerGroup = UIMenu(options: .displayInline, children: [
            UIAction(title: String(localized: "Delete…"), image: UIImage(systemName: "trash"), attributes: .destructive) { [weak self] _ in
                self?.onDelete?(entry)
            },
        ])

        return UIMenu(children: primary + [editGroup, dangerGroup])
    }

    // MARK: UITableViewDataSource / Delegate

    func tableView(_: UITableView, numberOfRowsInSection _: Int) -> Int {
        entries.count
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: Self.cellID, for: indexPath) as! MobileFileUITableCell
        let entry = entries[indexPath.row]
        cell.configure(entry: entry, menu: makeMenu(for: entry))
        return cell
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        let entry = entries[indexPath.row]
        let tooLarge = (entry.size ?? 0) > FileTransferContext.editableSizeLimit
        if entry.isDirectory {
            onOpenFolder?(entry)
        } else if browserMachine != nil, !tooLarge {
            onEdit?(entry)
        }
    }

    func tableView(_: UITableView, contextMenuConfigurationForRowAt indexPath: IndexPath, point _: CGPoint) -> UIContextMenuConfiguration? {
        let entry = entries[indexPath.row]
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
            self?.makeMenu(for: entry)
        }
    }

    func tableView(_: UITableView, trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath) -> UISwipeActionsConfiguration? {
        let entry = entries[indexPath.row]
        let del = UIContextualAction(style: .destructive, title: String(localized: "Delete")) { [weak self] _, _, done in
            self?.onDelete?(entry)
            done(true)
        }
        let rename = UIContextualAction(style: .normal, title: String(localized: "Rename")) { [weak self] _, _, done in
            self?.onRename?(entry)
            done(true)
        }
        rename.backgroundColor = RXNativeColor.accentSolid
        return UISwipeActionsConfiguration(actions: [del, rename])
    }
}

private final class MobileFileUITableCell: UITableViewCell {
    private let iconView = UIImageView()
    private let nameLabel = UILabel()
    private let subtitleLabel = UILabel()
    private let menuButton = UIButton(type: .system)

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        backgroundColor = .clear
        contentView.backgroundColor = .clear

        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconView.contentMode = .scaleAspectFit
        iconView.preferredSymbolConfiguration = .init(pointSize: 16, weight: .regular)

        nameLabel.font = RXNativeFont.body
        nameLabel.textColor = RXNativeColor.ink
        nameLabel.numberOfLines = 0
        nameLabel.lineBreakMode = .byCharWrapping

        subtitleLabel.font = UIFont.monospacedSystemFont(ofSize: 11, weight: .regular)
        subtitleLabel.textColor = RXNativeColor.inkSecondary
        subtitleLabel.numberOfLines = 1

        let textStack = UIStackView(arrangedSubviews: [nameLabel, subtitleLabel])
        textStack.axis = .vertical
        textStack.spacing = 2
        textStack.translatesAutoresizingMaskIntoConstraints = false

        menuButton.translatesAutoresizingMaskIntoConstraints = false
        menuButton.setImage(UIImage(systemName: "ellipsis"), for: .normal)
        menuButton.tintColor = RXNativeColor.inkSecondary
        menuButton.showsMenuAsPrimaryAction = true

        contentView.addSubview(iconView)
        contentView.addSubview(textStack)
        contentView.addSubview(menuButton)

        NSLayoutConstraint.activate([
            iconView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 16),
            iconView.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
            iconView.widthAnchor.constraint(equalToConstant: 22),
            iconView.heightAnchor.constraint(equalToConstant: 22),

            textStack.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 12),
            textStack.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 10),
            textStack.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -10),
            textStack.trailingAnchor.constraint(lessThanOrEqualTo: menuButton.leadingAnchor, constant: -8),

            menuButton.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -12),
            menuButton.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
            menuButton.widthAnchor.constraint(equalToConstant: 36),
            menuButton.heightAnchor.constraint(equalToConstant: 36),
        ])
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    func configure(entry: FileEntry, menu: UIMenu) {
        let symbol: String = {
            if entry.isDirectory { return "folder" }
            if entry.isLink { return "link" }
            switch entry.kind {
            case "image": return "photo"
            case "archive": return "doc.zipper"
            case "video": return "film"
            case "script", "json", "yml", "yaml", "toml", "md", "txt", "log": return "doc.text"
            default: return "doc"
            }
        }()
        iconView.image = UIImage(systemName: symbol)
        iconView.tintColor = entry.isDirectory ? RXNativeColor.accent : RXNativeColor.inkSecondary
        nameLabel.text = entry.name
        if entry.isDirectory {
            subtitleLabel.text = entry.permissions
        } else {
            let sizeText = entry.size.map { RXFormat.bytesString(Double($0)) } ?? "—"
            subtitleLabel.text = "\(sizeText) · \(entry.permissions)"
        }
        menuButton.menu = menu
    }
}

// MARK: - Transfer Queue Bar & Sheet (Pure UIKit)

@MainActor
private final class TransferBarStripUIView: UIControl {
    var onTap: () -> Void
    private let queue = TransferQueue.shared
    private var cancellable: AnyCancellable?

    private let blur = UIVisualEffectView(effect: UIBlurEffect(style: .systemChromeMaterial))
    private let doneIcon = UIImageView(image: UIImage(systemName: "checkmark.circle.fill"))
    private let progressView = UIProgressView(progressViewStyle: .default)
    private let titleLabel = UILabel()
    private let moreLabel = UILabel()

    init(onTap: @escaping () -> Void) {
        self.onTap = onTap
        super.init(frame: .zero)
        setupUI()
        cancellable = queue.objectWillChange
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                DispatchQueue.main.async { self?.refresh() }
            }
        refresh()
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    private func setupUI() {
        let hair = UIView()
        hair.backgroundColor = RXNativeColor.hairline
        hair.translatesAutoresizingMaskIntoConstraints = false

        blur.isUserInteractionEnabled = false
        blur.translatesAutoresizingMaskIntoConstraints = false

        doneIcon.tintColor = RXNativeColor.success
        doneIcon.contentMode = .scaleAspectFit
        doneIcon.setContentHuggingPriority(.required, for: .horizontal)
        doneIcon.setContentCompressionResistancePriority(.required, for: .horizontal)
        progressView.tintColor = RXNativeColor.accent
        progressView.translatesAutoresizingMaskIntoConstraints = false
        progressView.widthAnchor.constraint(equalToConstant: 80).isActive = true

        titleLabel.font = RXNativeFont.body
        titleLabel.textColor = RXNativeColor.ink
        titleLabel.lineBreakMode = .byTruncatingMiddle

        moreLabel.font = RXNativeFont.caption
        moreLabel.textColor = RXNativeColor.inkSecondary
        moreLabel.setContentHuggingPriority(.required, for: .horizontal)

        let chevron = UIImageView(image: UIImage(systemName: "chevron.up", withConfiguration: UIImage.SymbolConfiguration(pointSize: 11, weight: .semibold)))
        chevron.tintColor = RXNativeColor.inkSecondary
        chevron.contentMode = .scaleAspectFit
        chevron.setContentHuggingPriority(.required, for: .horizontal)
        chevron.setContentCompressionResistancePriority(.required, for: .horizontal)

        let row = UIStackView(arrangedSubviews: [doneIcon, progressView, titleLabel, moreLabel, UIView(), chevron])
        row.axis = .horizontal
        row.alignment = .center
        row.spacing = RX.Space.s3
        row.isUserInteractionEnabled = false
        row.translatesAutoresizingMaskIntoConstraints = false

        addSubview(blur)
        addSubview(hair)
        blur.contentView.addSubview(row)

        NSLayoutConstraint.activate([
            hair.leadingAnchor.constraint(equalTo: leadingAnchor),
            hair.trailingAnchor.constraint(equalTo: trailingAnchor),
            hair.topAnchor.constraint(equalTo: topAnchor),
            hair.heightAnchor.constraint(equalToConstant: 1),
            blur.leadingAnchor.constraint(equalTo: leadingAnchor),
            blur.trailingAnchor.constraint(equalTo: trailingAnchor),
            blur.topAnchor.constraint(equalTo: hair.bottomAnchor),
            blur.bottomAnchor.constraint(equalTo: bottomAnchor),
            row.leadingAnchor.constraint(equalTo: blur.contentView.leadingAnchor, constant: RX.Space.s4),
            row.trailingAnchor.constraint(equalTo: blur.contentView.trailingAnchor, constant: -RX.Space.s4),
            row.centerYAnchor.constraint(equalTo: blur.contentView.centerYAnchor),
        ])

        addAction(UIAction { [weak self] _ in self?.onTap() }, for: .touchUpInside)
    }

    private func refresh() {
        if queue.active.isEmpty {
            doneIcon.isHidden = false
            progressView.isHidden = true
            let n = queue.jobs.count
            titleLabel.text = String(localized: "\(n) transfer\(n == 1 ? "" : "s") finished")
            moreLabel.isHidden = true
        } else {
            doneIcon.isHidden = true
            progressView.isHidden = false
            progressView.setProgress(Float(queue.overallFraction), animated: true)
            titleLabel.text = queue.active.first?.title ?? String(localized: "Transferring…")
            moreLabel.isHidden = queue.active.count <= 1
            moreLabel.text = "+\(queue.active.count - 1)"
        }
    }
}

@MainActor
private final class TransferQueueTableController: UITableViewController {
    private static let cellID = "TransferJobUITableCell"
    private let queue = TransferQueue.shared
    private let onClose: () -> Void
    private var cancellable: AnyCancellable?
    private weak var clearButton: UIBarButtonItem?

    init(onClose: @escaping () -> Void) {
        self.onClose = onClose
        super.init(style: .insetGrouped)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = String(localized: "Transfers")
        navigationItem.leftBarButtonItem = UIBarButtonItem(title: String(localized: "Done"), style: .plain, target: self, action: #selector(onDoneTapped))
        let clear = UIBarButtonItem(title: String(localized: "Clear Finished"), style: .plain, target: self, action: #selector(onClearTapped))
        clearButton = clear
        navigationItem.rightBarButtonItem = clear

        tableView.applySoftTopEdgeEffect()
        tableView.backgroundColor = RXNativeColor.window
        tableView.rowHeight = UITableView.automaticDimension
        tableView.estimatedRowHeight = 84
        tableView.allowsSelection = false
        tableView.register(TransferJobUITableCell.self, forCellReuseIdentifier: Self.cellID)
        cancellable = queue.$jobs
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.syncEmptyAndActions()
                self?.tableView.reloadData()
            }
        syncEmptyAndActions()
    }

    private func syncEmptyAndActions() {
        clearButton?.isEnabled = queue.jobs.contains { $0.state != .running && $0.state != .queued }
        if queue.jobs.isEmpty {
            var cfg = UIContentUnavailableConfiguration.empty()
            cfg.image = UIImage(systemName: "arrow.up.arrow.down")
            cfg.text = String(localized: "No transfers yet")
            cfg.secondaryText = String(localized: "Uploads, downloads, and server-to-server copies appear here.")
            contentUnavailableConfiguration = cfg
        } else {
            contentUnavailableConfiguration = nil
        }
    }

    @objc private func onDoneTapped() { onClose() }
    @objc private func onClearTapped() { queue.clearFinished() }

    override func tableView(_: UITableView, numberOfRowsInSection _: Int) -> Int {
        queue.jobs.count
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: Self.cellID, for: indexPath) as! TransferJobUITableCell
        cell.configure(job: queue.jobs[indexPath.row])
        return cell
    }
}

private final class TransferJobUITableCell: UITableViewCell {
    private let titleLabel = UILabel()
    private let statusLabel = UILabel()
    private let progressView = UIProgressView(progressViewStyle: .default)
    private let detailLabel = UILabel()
    private let rateLabel = UILabel()
    private let actionButton = UIButton(type: .system)
    private var jobCancellable: AnyCancellable?
    private var job: TransferJob?

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        backgroundColor = RXNativeColor.surface

        titleLabel.font = RXNativeFont.bodyStrong
        titleLabel.textColor = RXNativeColor.ink
        titleLabel.numberOfLines = 0

        statusLabel.font = RXNativeFont.caption
        statusLabel.setContentHuggingPriority(.required, for: .horizontal)
        statusLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        let topRow = UIStackView(arrangedSubviews: [titleLabel, statusLabel])
        topRow.axis = .horizontal
        topRow.alignment = .firstBaseline
        topRow.spacing = 8

        progressView.tintColor = RXNativeColor.accent

        detailLabel.font = RXNativeFont.caption
        detailLabel.textColor = RXNativeColor.inkSecondary
        detailLabel.numberOfLines = 0

        rateLabel.font = UIFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        rateLabel.textColor = RXNativeColor.inkSecondary
        rateLabel.setContentHuggingPriority(.required, for: .horizontal)

        let metaRow = UIStackView(arrangedSubviews: [detailLabel, rateLabel])
        metaRow.axis = .horizontal
        metaRow.alignment = .firstBaseline
        metaRow.spacing = 8

        actionButton.addTarget(self, action: #selector(handleAction), for: .touchUpInside)
        let actionRow = UIStackView(arrangedSubviews: [UIView(), actionButton])
        actionRow.axis = .horizontal

        let stack = UIStackView(arrangedSubviews: [topRow, progressView, metaRow, actionRow])
        stack.axis = .vertical
        stack.spacing = 6
        stack.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(stack)

        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 10),
            stack.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -10),
            stack.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -16),
        ])
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    override func prepareForReuse() {
        super.prepareForReuse()
        jobCancellable = nil
        job = nil
    }

    func configure(job: TransferJob) {
        self.job = job
        render(job)
        jobCancellable = job.objectWillChange
            .receive(on: RunLoop.main)
            .sink { [weak self, weak job] _ in
                DispatchQueue.main.async {
                    guard let self, let job, self.job === job else { return }
                    self.render(job)
                }
            }
    }

    private func render(_ job: TransferJob) {
        titleLabel.text = job.title
        switch job.state {
        case .queued:
            statusLabel.text = String(localized: "Queued")
            statusLabel.textColor = RXNativeColor.inkSecondary
        case .running:
            statusLabel.text = "\(Int((job.fraction * 100).rounded()))%"
            statusLabel.textColor = RXNativeColor.accent
        case .done:
            statusLabel.text = String(localized: "Done")
            statusLabel.textColor = RXNativeColor.success
        case .failed:
            statusLabel.text = String(localized: "Failed")
            statusLabel.textColor = RXNativeColor.danger
        case .cancelled:
            statusLabel.text = String(localized: "Cancelled")
            statusLabel.textColor = RXNativeColor.inkSecondary
        }

        if job.state == .running {
            progressView.isHidden = false
            progressView.setProgress(Float(job.fraction), animated: false)
            detailLabel.text = job.currentFile.isEmpty ? String(localized: "Working…") : job.currentFile
            detailLabel.textColor = RXNativeColor.inkSecondary
            detailLabel.isHidden = false
            rateLabel.rxSetNumericText(job.bytesPerSecond > 0 ? RXFormat.rateString(Double(job.bytesPerSecond)) : "")
            rateLabel.isHidden = job.bytesPerSecond <= 0
        } else if let error = job.error {
            progressView.isHidden = true
            detailLabel.text = error
            detailLabel.textColor = RXNativeColor.danger
            detailLabel.isHidden = false
            rateLabel.isHidden = true
        } else {
            progressView.isHidden = true
            detailLabel.isHidden = true
            rateLabel.isHidden = true
        }

        if job.state == .running || job.state == .queued {
            var cfg = UIButton.Configuration.rxProminentGlass()
            cfg.title = String(localized: "Cancel")
            cfg.baseForegroundColor = RXNativeColor.danger
            cfg.baseBackgroundColor = RXNativeColor.danger.withAlphaComponent(0.16)
            cfg.buttonSize = .small
            cfg.cornerStyle = .capsule
            actionButton.configuration = cfg
            actionButton.isHidden = false
        } else if job.state == .failed || job.state == .cancelled {
            var cfg = UIButton.Configuration.rxGlass()
            cfg.title = String(localized: "Retry")
            cfg.buttonSize = .small
            cfg.cornerStyle = .capsule
            actionButton.configuration = cfg
            actionButton.isHidden = false
        } else {
            actionButton.isHidden = true
        }
    }

    @objc private func handleAction() {
        guard let job else { return }
        if job.state == .running || job.state == .queued {
            TransferQueue.shared.cancel(job)
        } else if job.state == .failed || job.state == .cancelled {
            TransferQueue.shared.retry(job)
        }
    }
}

// MARK: - Modal Presentation & Handler Bridge

extension FileTransferContext {
    struct DefaultPresent: View {
        let context: FileTransferContext

        var body: some View {
            DefaultModalPresenter {
                FileTransferView(context: context)
            }
        }
    }
}

/// Bridges TamioModule's shared file-transfer core to UIKit UI.
final class IOSFileTransferUIHandler: FileTransferUIHandler {
    func presentError(_ message: String) {
        MainActor.assumeIsolated { UIBridge.presentError(with: message) }
    }

    func requiresConfirmation(_ message: String, completion: @escaping (Bool) -> Void) {
        nonisolated(unsafe) let completion = completion
        MainActor.assumeIsolated { UIBridge.requiresConfirmation(message: message, confirmation: completion) }
    }

    func autoOpenInterface(_ context: FileTransferContext) {
        nonisolated(unsafe) let context = context
        MainActor.assumeIsolated { present(context) }
    }

    @MainActor private func present(_ context: FileTransferContext) {
        let vc = FileTransferViewController(context: context, managesNavigationItem: true)
        let nav = UINavigationController(rootViewController: vc)
        if let sourceProvider = ZoomSourceRegistry.take(channel: .transfer, id: context.machine.id) {
            nav.applyZoomTransition(sourceViewProvider: sourceProvider)
        } else {
            nav.modalTransitionStyle = .coverVertical
        }
        nav.modalPresentationStyle = UIDevice.current.userInterfaceIdiom == .phone ? .fullScreen : .formSheet
        nav.preferredContentSize = CGSize(width: 920, height: 680)
        PresentationQueue.present(next: nav)
    }

    func downloadCompleted() {
        Task { @MainActor in
            let indicator = SPIndicatorView(
                title: String(localized: "Download Completed"),
                message: String(localized: "Saved to Files"),
                preset: .done
            )
            indicator.presentWindow = UIWindow.shutUpKeyWindow
            indicator.present(haptic: .success, completion: nil)
        }
    }
}
