//
//  MobileUpdateCenter.swift
//  TamioMobile
//
//  Native GitHub Releases auto-updater for sideloaded iOS / iPadOS builds:
//  - Periodically checks `zxfccmm4/tamio` GitHub Releases for newer `.ipa` assets.
//  - Streams downloads with live speed & progress, verifies SHA-256 digests when
//    published by GitHub, caches the `.ipa` on disk, and lets the user save a
//    copy to Files (`UIDocumentPickerViewController`) or share directly to a
//    signer app (AltStore, SideStore, Feather, LiveContainer, TrollStore, etc.).
//

import Combine
import SPIndicator
import SwiftUI
import TamioDesign
import TamioModule
import UIKit

@MainActor
final class MobileUpdateBadgeStore: ObservableObject {
    static let shared = MobileUpdateBadgeStore()
    @Published fileprivate(set) var available: String?
    private init() {}
}

@MainActor
final class MobileUpdateCenter: ObservableObject {
    static let shared = MobileUpdateCenter()

    static let repository = GitHubReleaseUpdater.defaultRepository

    typealias ReleaseInfo = GitHubReleaseInfo

    enum State: Equatable {
        case idle
        case checking
        case upToDate(latestRelease: ReleaseInfo?)
        case available(ReleaseInfo)
        case downloading(ReleaseInfo, progress: Double, received: Int64, total: Int64, bytesPerSecond: Double)
        case verifying(ReleaseInfo)
        case readyToSave(ReleaseInfo, ipaURL: URL, verifiedSHA256: Bool)
        case failed(String)
    }

    private static let autoCheckKey = "sb.moe.tamio.ios.updates.autoCheck"
    private static let autoDownloadKey = "sb.moe.tamio.ios.updates.autoDownload"
    private static let lastCheckKey = "sb.moe.tamio.ios.updates.lastCheck"
    private static let skippedVersionKey = "sb.moe.tamio.ios.updates.skippedVersion"
    private static let etagKey = "sb.moe.tamio.ios.updates.etag"

    /// Set when a newer version is available, driving subtle badges in More & Settings.
    @Published private(set) var available: String? {
        didSet {
            if MobileUpdateBadgeStore.shared.available != available {
                MobileUpdateBadgeStore.shared.available = available
            }
        }
    }

    @Published private(set) var state: State = .idle
    @Published var isPresentingSheet = false

    @Published var automaticallyChecksForUpdates: Bool {
        didSet { UserDefaults.standard.set(automaticallyChecksForUpdates, forKey: Self.autoCheckKey) }
    }

    @Published var automaticallyDownloadsUpdates: Bool {
        didSet { UserDefaults.standard.set(automaticallyDownloadsUpdates, forKey: Self.autoDownloadKey) }
    }

    @Published private(set) var lastUpdateCheck: Date?

    var skippedVersion: String? {
        get { UserDefaults.standard.string(forKey: Self.skippedVersionKey) }
        set { UserDefaults.standard.set(newValue, forKey: Self.skippedVersionKey) }
    }

    static var currentVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.0.0"
    }

    static var releasesPageURL: URL {
        URL(string: "https://github.com/\(repository)/releases")!
    }

    private var scheduledLoopTask: Task<Void, Never>?
    private var activeTask: Task<Void, Never>?
    private var activeDownloader: UpdateDownloadSession?
    private var started = false

    private init() {
        automaticallyChecksForUpdates = UserDefaults.standard.object(forKey: Self.autoCheckKey) as? Bool ?? true
        automaticallyDownloadsUpdates = UserDefaults.standard.object(forKey: Self.autoDownloadKey) as? Bool ?? false
        lastUpdateCheck = UserDefaults.standard.object(forKey: Self.lastCheckKey) as? Date
    }

    func start() {
        guard !started else { return }
        started = true

        #if DEBUG
            if let previewState = ProcessInfo.processInfo.environment["TAMIO_PREVIEW_IOS_UPDATE_STATE"], !previewState.isEmpty {
                applyDebugPreviewState(previewState)
                return
            }
        #endif

        scheduledLoopTask?.cancel()
        scheduledLoopTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(6))
            while !Task.isCancelled {
                guard let self else { return }
                if automaticallyChecksForUpdates {
                    let stale = lastUpdateCheck.map { Date().timeIntervalSince($0) >= 6 * 3600 } ?? true
                    if stale {
                        await performCheck(userInitiated: false)
                    }
                }
                try? await Task.sleep(for: .seconds(24 * 3600))
            }
        }
    }

    func checkInBackgroundIfStale() {
        guard started, automaticallyChecksForUpdates else { return }
        #if DEBUG
            if let previewState = ProcessInfo.processInfo.environment["TAMIO_PREVIEW_IOS_UPDATE_STATE"], !previewState.isEmpty {
                return
            }
        #endif
        switch state {
        case .checking, .available, .downloading, .verifying, .readyToSave:
            return
        default:
            break
        }
        let stale = lastUpdateCheck.map { Date().timeIntervalSince($0) >= 6 * 3600 } ?? true
        guard stale else { return }
        activeTask?.cancel()
        activeTask = Task { [weak self] in
            await self?.performCheck(userInitiated: false)
        }
    }

    #if DEBUG
        private func applyDebugPreviewState(_ mode: String) {
            let sample = ReleaseInfo(
                version: "0.6.1",
                tagName: "v0.6.1-b50",
                title: "Tamio v0.6.1-b50",
                notes: """
                ### Changes
                - feat(ios): add native Software Update with IPA download, SHA-256 verification, and Save to Files / Share for self-signing
                - fix(macos): ensure Software Update closes sheets cleanly before restarting
                - perf(monitor): reduce background SSH polling overhead on large fleets

                ---
                ### Downloads
                - **iOS / iPadOS**: `TamioMobile-v0.6.1-b50.ipa` (unsigned sideloadable IPA for AltStore, SideStore, Sideloadly, Feather, or TrollStore)
                - **macOS**: `Tamio-v0.6.1-b50-macOS.dmg` (ad-hoc signed DMG)
                """,
                htmlURL: URL(string: "https://github.com/\(Self.repository)/releases/tag/v0.6.1-b50")!,
                downloadURL: URL(string: "https://github.com/\(Self.repository)/releases/download/v0.6.1-b50/TamioMobile-v0.6.1-b50.ipa")!,
                assetName: "TamioMobile-v0.6.1-b50.ipa",
                assetSize: 38_400_000,
                sha256: "8f3c2a9b4d71e60a1c2d3e4f5a6b7c8d9e0f1a2b3c4d5e6f7a8b9c0d1e2f3a4b",
                publishedAt: Date().addingTimeInterval(-12 * 60)
            )
            let dummyIPA = Self.updatesCacheDirectory().appendingPathComponent(sample.assetName)
            try? FileManager.default.createDirectory(at: dummyIPA.deletingLastPathComponent(), withIntermediateDirectories: true)
            if !FileManager.default.fileExists(atPath: dummyIPA.path) {
                try? Data("preview-ipa".utf8).write(to: dummyIPA)
            }

            switch mode.lowercased() {
            case "checking":
                state = .checking
            case "uptodate":
                lastUpdateCheck = Date().addingTimeInterval(-60)
                state = .upToDate(latestRelease: sample)
            case "available":
                available = sample.version
                state = .available(sample)
            case "downloading":
                available = sample.version
                state = .downloading(sample, progress: 0.74, received: 28_416_000, total: 38_400_000, bytesPerSecond: 12_400_000)
            case "verifying":
                available = sample.version
                state = .verifying(sample)
            case "ready":
                available = sample.version
                state = .readyToSave(sample, ipaURL: dummyIPA, verifiedSHA256: true)
            case "failed":
                state = .failed("Downloaded IPA failed SHA-256 verification. Check your network connection and try again.")
            default:
                available = sample.version
                state = .available(sample)
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) {
                self.isPresentingSheet = true
            }
        }
    #endif

    func checkNow(force: Bool = false) {
        if !force {
            if case let .readyToSave(release, ipaURL, _) = state {
                if FileManager.default.fileExists(atPath: ipaURL.path) {
                    isPresentingSheet = true
                    return
                }
                state = .available(release)
                isPresentingSheet = true
                return
            }
            if case .downloading = state {
                isPresentingSheet = true
                return
            }
            if case .verifying = state {
                isPresentingSheet = true
                return
            }
            if case .available = state {
                isPresentingSheet = true
                return
            }
        }
        isPresentingSheet = true
        activeTask?.cancel()
        activeTask = Task { [weak self] in
            await self?.performCheck(userInitiated: true)
        }
    }

    func downloadIPA(_ release: ReleaseInfo) {
        activeTask?.cancel()
        activeTask = Task { [weak self] in
            await self?.performDownloadAndVerify(release)
        }
    }

    func cancelActiveOperation() {
        activeDownloader?.cancel()
        activeDownloader = nil
        activeTask?.cancel()
        activeTask = nil
        switch state {
        case let .downloading(release, _, _, _, _), let .verifying(release):
            state = .available(release)
        case .checking:
            state = .idle
        default:
            break
        }
    }

    func skipVersion(_ version: String) {
        skippedVersion = version
        if available == version {
            available = nil
        }
        state = .idle
        isPresentingSheet = false
    }

    func deleteCachedIPA(for release: ReleaseInfo) {
        let ipaURL = Self.updatesCacheDirectory().appendingPathComponent(release.assetName)
        try? FileManager.default.removeItem(at: ipaURL)
        state = .available(release)
    }

    // MARK: - Semver Comparison

    nonisolated static func normalizedVersion(_ raw: String) -> String {
        GitHubReleaseUpdater.normalizedVersion(raw)
    }

    nonisolated static func compareVersions(_ lhs: String, _ rhs: String) -> ComparisonResult {
        GitHubReleaseUpdater.compareVersions(lhs, rhs)
    }

    // MARK: - Check Implementation

    private func performCheck(userInitiated: Bool) async {
        if userInitiated {
            state = .checking
        }

        let apiURL: URL = {
            #if DEBUG
                if let custom = ProcessInfo.processInfo.environment["TAMIO_UPDATE_API_URL"],
                   let url = URL(string: custom)
                {
                    return url
                }
            #endif
            return URL(string: "https://api.github.com/repos/\(Self.repository)/releases/latest")!
        }()

        var request = URLRequest(url: apiURL)
        request.timeoutInterval = 20
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("TamioMobile/\(Self.currentVersion)", forHTTPHeaderField: "User-Agent")
        if !userInitiated, let etag = UserDefaults.standard.string(forKey: Self.etagKey), !etag.isEmpty {
            request.setValue(etag, forHTTPHeaderField: "If-None-Match")
        }

        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                if userInitiated { state = .failed(String(localized: "Invalid response from GitHub.")) }
                return
            }

            let now = Date()
            lastUpdateCheck = now
            UserDefaults.standard.set(now, forKey: Self.lastCheckKey)

            if http.statusCode == 304 {
                if userInitiated { state = .upToDate(latestRelease: nil) }
                return
            }

            guard (200 ..< 300).contains(http.statusCode) else {
                if userInitiated {
                    let message = Self.parseGitHubError(data: data) ?? "HTTP \(http.statusCode)"
                    state = .failed(String(localized: "Could not check for updates: \(message)"))
                }
                return
            }

            if let etag = http.value(forHTTPHeaderField: "ETag") {
                UserDefaults.standard.set(etag, forKey: Self.etagKey)
            }

            guard let release = Self.parseGitHubRelease(data: data) else {
                if userInitiated {
                    state = .failed(String(localized: "No iOS IPA package was found in the latest GitHub release."))
                }
                return
            }

            let isNewer = Self.compareVersions(release.version, Self.currentVersion) == .orderedDescending
            guard isNewer else {
                available = nil
                if userInitiated {
                    state = .upToDate(latestRelease: release)
                } else {
                    state = .idle
                }
                return
            }

            if !userInitiated, skippedVersion == release.version {
                return
            }

            withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) {
                available = release.version
            }

            let cachedIPA = Self.updatesCacheDirectory().appendingPathComponent(release.assetName)
            if FileManager.default.fileExists(atPath: cachedIPA.path) {
                let verified = await Self.matchesExpectedDigest(of: cachedIPA, expectedSHA256: release.sha256, expectedSize: release.assetSize)
                if verified {
                    state = .readyToSave(release, ipaURL: cachedIPA, verifiedSHA256: release.sha256 != nil)
                    return
                }
            }

            state = .available(release)

            if !userInitiated, automaticallyDownloadsUpdates {
                await performDownloadAndVerify(release)
            }
        } catch is CancellationError {
            if userInitiated { state = .idle }
        } catch {
            if userInitiated {
                state = .failed(error.localizedDescription)
            }
        }
    }

    // MARK: - Download & Verify IPA

    private func performDownloadAndVerify(_ release: ReleaseInfo) async {
        let updatesDir = Self.updatesCacheDirectory()
        let ipaURL = updatesDir.appendingPathComponent(release.assetName)

        // Reuse an already-downloaded valid IPA for this exact asset.
        if FileManager.default.fileExists(atPath: ipaURL.path) {
            state = .verifying(release)
            let valid = await Self.matchesExpectedDigest(of: ipaURL, expectedSHA256: release.sha256, expectedSize: release.assetSize)
            if valid {
                state = .readyToSave(release, ipaURL: ipaURL, verifiedSHA256: release.sha256 != nil)
                return
            }
            try? FileManager.default.removeItem(at: ipaURL)
        }

        state = .downloading(release, progress: 0, received: 0, total: release.assetSize, bytesPerSecond: 0)

        do {
            try FileManager.default.createDirectory(at: updatesDir, withIntermediateDirectories: true)
            Self.cleanupOldIPAs(in: updatesDir, keeping: release.assetName)

            let downloader = UpdateDownloadSession(tempFileExtension: "ipa", errorDomain: "MobileUpdateCenter")
            activeDownloader = downloader
            let downloadedTempURL = try await downloader.download(from: release.downloadURL) { [weak self] received, total, speed in
                Task { @MainActor [weak self] in
                    guard let self, case .downloading = state else { return }
                    let expected = total > 0 ? total : release.assetSize
                    let progress = expected > 0 ? min(1.0, Double(received) / Double(expected)) : 0
                    state = .downloading(
                        release,
                        progress: progress,
                        received: received,
                        total: expected,
                        bytesPerSecond: speed
                    )
                }
            }
            activeDownloader = nil

            try? FileManager.default.removeItem(at: ipaURL)
            try FileManager.default.moveItem(at: downloadedTempURL, to: ipaURL)

            var verifiedSHA = false
            if let expectedSHA = release.sha256 {
                state = .verifying(release)
                let actualSHA = try await Task.detached(priority: .userInitiated) {
                    try Self.sha256Hex(of: ipaURL)
                }.value
                guard actualSHA.caseInsensitiveCompare(expectedSHA) == .orderedSame else {
                    try? FileManager.default.removeItem(at: ipaURL)
                    state = .failed(String(localized: "Downloaded IPA failed SHA-256 verification."))
                    return
                }
                verifiedSHA = true
            }

            if Self.compareVersions(release.version, Self.currentVersion) == .orderedDescending {
                withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) {
                    available = release.version
                }
            }
            HapticsPreference.impact()
            state = .readyToSave(release, ipaURL: ipaURL, verifiedSHA256: verifiedSHA)
        } catch is CancellationError {
            state = .available(release)
        } catch {
            activeDownloader = nil
            state = .failed(error.localizedDescription)
        }
    }

    // MARK: - GitHub JSON & Disk Helpers

    private nonisolated static func parseGitHubError(data: Data) -> String? {
        GitHubReleaseUpdater.parseError(data: data)
    }

    private nonisolated static func parseGitHubRelease(data: Data) -> ReleaseInfo? {
        GitHubReleaseUpdater.parseRelease(data: data, assetExtension: ".ipa", preferredNameKeywords: ["tamiomobile", "ios"])
    }

    private nonisolated static func updatesCacheDirectory() -> URL {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first!
        return caches.appendingPathComponent("Updates", isDirectory: true)
    }

    private nonisolated static func cleanupOldIPAs(in directory: URL, keeping keepName: String) {
        guard let items = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) else {
            return
        }
        for item in items where item.pathExtension.lowercased() == "ipa" && item.lastPathComponent != keepName {
            try? FileManager.default.removeItem(at: item)
        }
    }

    private nonisolated static func matchesExpectedDigest(
        of fileURL: URL,
        expectedSHA256: String?,
        expectedSize: Int64
    ) async -> Bool {
        await Task.detached(priority: .userInitiated) {
            if let expectedSHA256 {
                guard let actual = try? sha256Hex(of: fileURL) else { return false }
                return actual.caseInsensitiveCompare(expectedSHA256) == .orderedSame
            }
            if expectedSize > 0,
               let attrs = try? FileManager.default.attributesOfItem(atPath: fileURL.path),
               let fileSize = (attrs[.size] as? NSNumber)?.int64Value
            {
                return fileSize == expectedSize
            }
            return FileManager.default.fileExists(atPath: fileURL.path)
        }.value
    }

    private nonisolated static func sha256Hex(of fileURL: URL) throws -> String {
        try GitHubReleaseUpdater.sha256Hex(of: fileURL)
    }
}

// MARK: - Native UIKit IPA Export & Share Presenters

@MainActor
private final class MobileIPAExportCoordinator: NSObject, UIDocumentPickerDelegate {
    static let shared = MobileIPAExportCoordinator()
    private var completion: ((Bool) -> Void)?

    /// Streams the `.ipa` directly from disk to the user's chosen Files location
    /// without loading the entire archive into RAM.
    func saveToFiles(url: URL, completion: @escaping (Bool) -> Void) {
        guard let presenter = UIWindow.shutUpKeyWindow?.topMostViewController else {
            completion(false)
            return
        }
        self.completion = completion
        let picker = UIDocumentPickerViewController(forExporting: [url], asCopy: true)
        picker.delegate = self
        picker.shouldShowFileExtensions = true
        presenter.present(picker, animated: true)
    }

    /// Presents the system Share Sheet so users can hand off the `.ipa` directly
    /// to AltStore, SideStore, Feather, LiveContainer, TrollStore, or AirDrop.
    func shareIPA(url: URL) {
        guard let presenter = UIWindow.shutUpKeyWindow?.topMostViewController else { return }
        let activity = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        if let popover = activity.popoverPresentationController {
            popover.sourceView = presenter.view
            popover.sourceRect = CGRect(
                x: presenter.view.bounds.midX,
                y: presenter.view.bounds.maxY - 80,
                width: 1,
                height: 1
            )
            popover.permittedArrowDirections = [.down, .up]
        }
        presenter.present(activity, animated: true)
    }

    func documentPicker(_: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        let cb = completion
        completion = nil
        cb?(!urls.isEmpty)
    }

    func documentPickerWasCancelled(_: UIDocumentPickerViewController) {
        let cb = completion
        completion = nil
        cb?(false)
    }
}

// MARK: - Root Presentation Host

/// Observes `MobileUpdateCenter.shared` without causing `TamioMobileApp` to
/// re-evaluate its whole scene on every download progress tick.
struct MobileUpdateSheetHost: ViewModifier {
    @ObservedObject private var center = MobileUpdateCenter.shared

    func body(content: Content) -> some View {
        content
            .background(
                Color.clear
                    .sheet(isPresented: $center.isPresentingSheet) {
                        MobileUpdateSheet()
                    }
            )
    }
}

extension View {
    func mobileUpdateSheetHost() -> some View {
        modifier(MobileUpdateSheetHost())
    }
}

// MARK: - Pure UIKit Software Update Sheet

struct MobileUpdateSheet: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        MobileUpdateSheetBridge(onClose: { dismiss() })
            .ignoresSafeArea()
    }
}

private struct MobileUpdateSheetBridge: UIViewControllerRepresentable {
    let onClose: () -> Void

    func makeUIViewController(context _: Context) -> UINavigationController {
        UINavigationController(rootViewController: MobileUpdateSheetViewController(onClose: onClose))
    }

    func updateUIViewController(_: UINavigationController, context _: Context) {}
}

@MainActor
final class MobileUpdateSheetViewController: UIViewController {
    private let center = MobileUpdateCenter.shared
    private let onClose: () -> Void
    private var cancellable: AnyCancellable?
    private var savedConfirmation = false
    private var lastStateKey = ""

    private let scrollView = UIScrollView()
    private let contentStack = UIStackView()
    private let dockView = UIVisualEffectView(effect: UIBlurEffect(style: .systemChromeMaterial))
    private let dockStack = UIStackView()

    private var activeProgress: UIProgressView?
    private var activePctLabel: UILabel?
    private var activeBadgeLabel: UILabel?
    private var activeBytesLabel: UILabel?
    private var activeSpeedLabel: UILabel?

    init(onClose: @escaping () -> Void) {
        self.onClose = onClose
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemGroupedBackground
        title = String(localized: "Software Update")
        navigationItem.rightBarButtonItem = UIBarButtonItem(image: UIImage(systemName: "xmark"), style: .plain, target: self, action: #selector(onCloseTapped))
        setupLayout()
        render(force: true)
        cancellable = center.$state
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.render(force: false) }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let b = dockView.bounds.height
        if abs(scrollView.contentInset.bottom - b) > 0.5 {
            scrollView.contentInset.bottom = b
            scrollView.verticalScrollIndicatorInsets.bottom = b
        }
    }

    private func setupLayout() {
        scrollView.alwaysBounceVertical = true
        scrollView.applySoftTopEdgeEffect()
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scrollView)

        contentStack.axis = .vertical
        contentStack.spacing = 14
        contentStack.alignment = .fill
        contentStack.translatesAutoresizingMaskIntoConstraints = false
        scrollView.addSubview(contentStack)

        dockView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(dockView)
        let hair = UIView()
        hair.backgroundColor = .separator
        hair.translatesAutoresizingMaskIntoConstraints = false
        dockView.contentView.addSubview(hair)

        dockStack.axis = .vertical
        dockStack.spacing = 10
        dockStack.alignment = .fill
        dockStack.translatesAutoresizingMaskIntoConstraints = false
        dockView.contentView.addSubview(dockStack)

        NSLayoutConstraint.activate([
            scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scrollView.topAnchor.constraint(equalTo: view.topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            contentStack.leadingAnchor.constraint(equalTo: scrollView.frameLayoutGuide.leadingAnchor, constant: 18),
            contentStack.trailingAnchor.constraint(equalTo: scrollView.frameLayoutGuide.trailingAnchor, constant: -18),
            contentStack.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor, constant: 12),
            contentStack.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor, constant: -24),

            dockView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            dockView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            dockView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            hair.leadingAnchor.constraint(equalTo: dockView.contentView.leadingAnchor),
            hair.trailingAnchor.constraint(equalTo: dockView.contentView.trailingAnchor),
            hair.topAnchor.constraint(equalTo: dockView.contentView.topAnchor),
            hair.heightAnchor.constraint(equalToConstant: 0.5),
            dockStack.leadingAnchor.constraint(equalTo: dockView.contentView.leadingAnchor, constant: 20),
            dockStack.trailingAnchor.constraint(equalTo: dockView.contentView.trailingAnchor, constant: -20),
            dockStack.topAnchor.constraint(equalTo: dockView.contentView.topAnchor, constant: 12),
            dockStack.bottomAnchor.constraint(equalTo: dockView.safeAreaLayoutGuide.bottomAnchor, constant: -12),
        ])
    }

    private var stateKey: String {
        switch center.state {
        case .idle: "idle"
        case .checking: "checking"
        case .upToDate: "upToDate"
        case let .available(r): "available-\(r.tagName)"
        case let .downloading(r, _, _, _, _): "downloading-\(r.tagName)"
        case let .verifying(r): "verifying-\(r.tagName)"
        case let .readyToSave(r, _, _): "ready-\(r.tagName)"
        case .failed: "failed"
        }
    }

    private func render(force: Bool) {
        let key = stateKey
        if !force, key == lastStateKey, case let .downloading(_, progress, received, total, speed) = center.state {
            let pct = Int((progress * 100).rounded())
            activeProgress?.setProgress(Float(max(0, min(1, progress))), animated: true)
            activePctLabel?.text = "\(pct)%"
            activeBadgeLabel?.text = "\(pct)%"
            activeBytesLabel?.text = "\(RXFormat.bytesString(Double(received))) / \(RXFormat.bytesString(Double(total)))"
            activeSpeedLabel?.text = speed > 0 ? RXFormat.rateString(speed) : ""
            return
        }
        lastStateKey = key
        activeProgress = nil
        activePctLabel = nil
        activeBadgeLabel = nil
        activeBytesLabel = nil
        activeSpeedLabel = nil

        contentStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        dockStack.arrangedSubviews.forEach { $0.removeFromSuperview() }

        switch center.state {
        case .idle:
            contentStack.addArrangedSubview(makeHero(spinner: false, symbol: "arrow.down", tint: RXNativeColor.accent, title: String(localized: "Software Update"), subtitle: String(localized: "Check GitHub Releases for new unsigned iOS IPA builds."), metaPill: String(localized: "Current version \(MobileUpdateCenter.currentVersion)")))
            dockStack.addArrangedSubview(makeLinkButton(String(localized: "View Releases on GitHub"), url: MobileUpdateCenter.releasesPageURL))
            dockStack.addArrangedSubview(makeButtonRow([
                makeBtn(String(localized: "Check Again"), prominent: false) { [weak self] in HapticsPreference.impact(); self?.center.checkNow(force: true) },
                makeBtn(String(localized: "Done"), prominent: true) { [weak self] in self?.onClose() },
            ]))

        case .checking:
            contentStack.addArrangedSubview(makeHero(spinner: true, symbol: nil, tint: RXNativeColor.accent, title: String(localized: "Checking for Updates…"), subtitle: String(localized: "Looking for the latest Tamio IPA release on GitHub."), metaPill: String(localized: "Current version \(MobileUpdateCenter.currentVersion)")))
            dockStack.addArrangedSubview(makeBtn(String(localized: "Cancel"), prominent: false) { [weak self] in self?.center.cancelActiveOperation(); self?.onClose() })

        case let .upToDate(latestRelease):
            let pill: String = {
                if let last = center.lastUpdateCheck {
                    return String(localized: "Version \(MobileUpdateCenter.currentVersion) · Checked \(RXFormat.relative(last))")
                }
                return String(localized: "Version \(MobileUpdateCenter.currentVersion)")
            }()
            contentStack.addArrangedSubview(makeHero(spinner: false, symbol: "checkmark", tint: .systemGreen, title: String(localized: "Tamio Is Up to Date"), subtitle: String(localized: "Tamio \(MobileUpdateCenter.currentVersion) is the latest available release."), metaPill: pill))
            if let latestRelease {
                contentStack.addArrangedSubview(makeLatestDownloadCard(latestRelease))
            }
            dockStack.addArrangedSubview(makeLinkButton(String(localized: "View Releases on GitHub"), url: MobileUpdateCenter.releasesPageURL))
            dockStack.addArrangedSubview(makeButtonRow([
                makeBtn(String(localized: "Check Again"), prominent: false) { [weak self] in HapticsPreference.impact(); self?.center.checkNow(force: true) },
                makeBtn(String(localized: "Done"), prominent: true) { [weak self] in self?.onClose() },
            ]))

        case let .available(release):
            addReleaseCards(release, badgeText: String(localized: "New Update"), symbol: "sparkles", tint: RXNativeColor.accent, statusCard: nil)
            dockStack.addArrangedSubview(makeBtn(String(localized: "Download IPA"), symbol: "arrow.down.circle.fill", prominent: true) { [weak self] in HapticsPreference.impact(); self?.center.downloadIPA(release) })
            dockStack.addArrangedSubview(makePlainRow(left: String(localized: "Skip This Version"), right: String(localized: "Later"), onLeft: { [weak self] in self?.center.skipVersion(release.version) }, onRight: { [weak self] in self?.onClose() }))

        case let .downloading(release, progress, received, total, speed):
            let pct = Int((progress * 100).rounded())
            let pv = UIProgressView(progressViewStyle: .default)
            pv.setProgress(Float(max(0, min(1, progress))), animated: false)
            activeProgress = pv

            let lbl = UILabel()
            lbl.text = String(localized: "Downloading \(release.assetName)")
            lbl.font = .preferredFont(forTextStyle: .subheadline)
            lbl.numberOfLines = 0
            let pctLbl = UILabel()
            pctLbl.text = "\(pct)%"
            pctLbl.font = .monospacedDigitSystemFont(ofSize: 14, weight: .semibold)
            pctLbl.textColor = RXNativeColor.accent
            pctLbl.setContentHuggingPriority(.required, for: .horizontal)
            activePctLabel = pctLbl
            let top = UIStackView(arrangedSubviews: [lbl, pctLbl])
            top.axis = .horizontal
            top.spacing = 8

            let bLbl = UILabel()
            bLbl.text = "\(RXFormat.bytesString(Double(received))) / \(RXFormat.bytesString(Double(total)))"
            bLbl.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
            bLbl.textColor = .secondaryLabel
            activeBytesLabel = bLbl
            let sLbl = UILabel()
            sLbl.text = speed > 0 ? RXFormat.rateString(speed) : ""
            sLbl.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
            sLbl.textColor = .tertiaryLabel
            sLbl.setContentHuggingPriority(.required, for: .horizontal)
            activeSpeedLabel = sLbl
            let bot = UIStackView(arrangedSubviews: [bLbl, sLbl])
            bot.axis = .horizontal

            addReleaseCards(release, badgeText: "\(pct)%", symbol: "arrow.down", tint: RXNativeColor.accent, statusCard: makeStatusCard(tint: RXNativeColor.accent, step: 0, ready: false, inner: [top, pv, bot]))
            dockStack.addArrangedSubview(makeButtonRow([
                makeBtn(String(localized: "Cancel"), prominent: false, destructive: true) { [weak self] in self?.center.cancelActiveOperation() },
                makeBtn(String(localized: "Continue in Background"), prominent: false) { [weak self] in self?.onClose() },
            ]))

        case let .verifying(release):
            let spin = UIActivityIndicatorView(style: .medium)
            spin.startAnimating()
            let lbl = UILabel()
            lbl.text = String(localized: "Verifying SHA-256 checksum…")
            lbl.font = .preferredFont(forTextStyle: .subheadline)
            let row = UIStackView(arrangedSubviews: [spin, lbl])
            row.axis = .horizontal
            row.alignment = .center
            row.spacing = 10
            addReleaseCards(release, badgeText: String(localized: "Verifying"), symbol: "checkmark.shield", tint: RXNativeColor.accent, statusCard: makeStatusCard(tint: RXNativeColor.accent, step: 1, ready: false, inner: [row]))
            dockStack.addArrangedSubview(makeButtonRow([
                makeBtn(String(localized: "Cancel"), prominent: false, destructive: true) { [weak self] in self?.center.cancelActiveOperation() },
                makeBtn(String(localized: "Continue in Background"), prominent: false) { [weak self] in self?.onClose() },
            ]))

        case let .readyToSave(release, ipaURL, verifiedSHA):
            var inner: [UIView] = []
            let headIcon = UIImageView(image: UIImage(systemName: "checkmark.circle.fill"))
            headIcon.tintColor = .systemGreen
            headIcon.contentMode = .scaleAspectFit
            headIcon.setContentHuggingPriority(.required, for: .horizontal)
            headIcon.setContentCompressionResistancePriority(.required, for: .horizontal)
            let t = UILabel()
            t.text = String(localized: "IPA Ready for Self-Signing")
            t.font = .preferredFont(forTextStyle: .subheadline)
            let fn = UILabel()
            fn.text = ipaURL.lastPathComponent
            fn.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
            fn.textColor = .secondaryLabel
            fn.numberOfLines = 0
            let hCol = UIStackView(arrangedSubviews: [t, fn])
            hCol.axis = .vertical
            hCol.spacing = 2
            let hRow = UIStackView(arrangedSubviews: [headIcon, hCol])
            hRow.axis = .horizontal
            hRow.alignment = .top
            hRow.spacing = 10
            inner.append(hRow)
            var badges: [String] = []
            if verifiedSHA { badges.append(String(localized: "SHA-256 Verified")) }
            if let attrs = try? FileManager.default.attributesOfItem(atPath: ipaURL.path), let num = attrs[.size] as? NSNumber {
                badges.append(RXFormat.bytesString(num.doubleValue))
            }
            if !badges.isEmpty {
                let meta = UILabel()
                meta.text = badges.joined(separator: " · ")
                meta.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
                meta.textColor = verifiedSHA ? .systemGreen : .secondaryLabel
                inner.append(meta)
            }
            let tip = UILabel()
            tip.text = String(localized: "Save to Files or share directly to AltStore, SideStore, Feather, LiveContainer, or TrollStore to sign and install.")
            tip.font = .preferredFont(forTextStyle: .footnote)
            tip.textColor = .secondaryLabel
            tip.numberOfLines = 0
            inner.append(tip)

            addReleaseCards(release, badgeText: String(localized: "Ready"), symbol: "checkmark.circle.fill", tint: .systemGreen, statusCard: makeStatusCard(tint: .systemGreen, step: 2, ready: true, inner: inner))

            dockStack.addArrangedSubview(makeBtn(
                savedConfirmation ? String(localized: "Saved — Save Another Copy…") : String(localized: "Save IPA to Files…"),
                symbol: savedConfirmation ? "checkmark.circle.fill" : "folder.badge.plus",
                prominent: true
            ) { [weak self] in
                HapticsPreference.impact()
                MobileIPAExportCoordinator.shared.saveToFiles(url: ipaURL) { saved in
                    guard saved else { return }
                    self?.savedConfirmation = true
                    self?.render(force: true)
                    let indicator = SPIndicatorView(title: String(localized: "IPA Saved to Files"), preset: .done)
                    indicator.presentWindow = UIWindow.shutUpKeyWindow
                    indicator.present(haptic: .success, completion: nil)
                }
            })
            dockStack.addArrangedSubview(makeBtn(String(localized: "Share / Open in Signer…"), symbol: "square.and.arrow.up", prominent: false) {
                HapticsPreference.impact()
                MobileIPAExportCoordinator.shared.shareIPA(url: ipaURL)
            })
            dockStack.addArrangedSubview(makePlainRow(left: String(localized: "Re-download IPA"), right: String(localized: "Done"), onLeft: { [weak self] in
                self?.center.deleteCachedIPA(for: release)
                self?.center.downloadIPA(release)
            }, onRight: { [weak self] in self?.onClose() }))

        case let .failed(message):
            contentStack.addArrangedSubview(makeHero(spinner: false, symbol: "exclamationmark", tint: .systemOrange, title: String(localized: "Update Failed"), subtitle: String(localized: "Tamio could not complete the software update."), metaPill: nil))
            let card = UIView()
            card.backgroundColor = .secondarySystemGroupedBackground
            card.layer.cornerRadius = 14
            let tv = UITextView()
            tv.text = message
            tv.font = .preferredFont(forTextStyle: .footnote)
            tv.textColor = .secondaryLabel
            tv.backgroundColor = .clear
            tv.isEditable = false
            tv.isSelectable = true
            tv.isScrollEnabled = false
            tv.translatesAutoresizingMaskIntoConstraints = false
            card.addSubview(tv)
            NSLayoutConstraint.activate([
                tv.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 12),
                tv.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -12),
                tv.topAnchor.constraint(equalTo: card.topAnchor, constant: 10),
                tv.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -10),
            ])
            contentStack.addArrangedSubview(card)
            dockStack.addArrangedSubview(makeLinkButton(String(localized: "Open Releases Page"), url: MobileUpdateCenter.releasesPageURL))
            dockStack.addArrangedSubview(makeButtonRow([
                makeBtn(String(localized: "Close"), prominent: false) { [weak self] in self?.onClose() },
                makeBtn(String(localized: "Retry"), prominent: true) { [weak self] in HapticsPreference.impact(); self?.center.checkNow(force: true) },
            ]))
        }
    }

    private func addReleaseCards(_ release: MobileUpdateCenter.ReleaseInfo, badgeText: String, symbol: String, tint: UIColor, statusCard: UIView?) {
        let hero = UIView()
        hero.backgroundColor = .secondarySystemGroupedBackground
        hero.layer.cornerRadius = 18
        hero.layer.cornerCurve = .continuous
        let logo = UIImageView(image: UIImage(named: "TamioLogo"))
        logo.contentMode = .scaleAspectFit
        logo.layer.cornerRadius = 13.5
        logo.clipsToBounds = true
        logo.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([logo.widthAnchor.constraint(equalToConstant: 56), logo.heightAnchor.constraint(equalToConstant: 56)])

        let t = UILabel()
        t.text = release.title
        t.font = .preferredFont(forTextStyle: .headline)
        t.numberOfLines = 0
        let bLbl = UILabel()
        bLbl.text = "  \(badgeText)  "
        bLbl.font = .monospacedDigitSystemFont(ofSize: 11, weight: .semibold)
        bLbl.textColor = tint
        bLbl.backgroundColor = tint.withAlphaComponent(0.14)
        bLbl.layer.cornerRadius = 10
        bLbl.clipsToBounds = true
        bLbl.setContentHuggingPriority(.required, for: .horizontal)
        activeBadgeLabel = bLbl
        let top = UIStackView(arrangedSubviews: [t, bLbl])
        top.axis = .horizontal
        top.alignment = .top
        top.spacing = 8

        let target = release.version == MobileUpdateCenter.currentVersion ? release.tagName : "v\(release.version)"
        let ver = UILabel()
        ver.text = " v\(MobileUpdateCenter.currentVersion) → \(target) "
        ver.font = .monospacedDigitSystemFont(ofSize: 12, weight: .semibold)
        ver.textColor = RXNativeColor.accent
        let col = UIStackView(arrangedSubviews: [top, ver])
        col.axis = .vertical
        col.alignment = .leading
        col.spacing = 6
        let hRow = UIStackView(arrangedSubviews: [logo, col])
        hRow.axis = .horizontal
        hRow.alignment = .center
        hRow.spacing = 14

        var metaParts: [String] = []
        if release.assetSize > 0 { metaParts.append(RXFormat.bytesString(Double(release.assetSize))) }
        if let date = release.publishedAt { metaParts.append(RXFormat.relative(date)) }
        if release.sha256 != nil { metaParts.append("SHA-256") }

        let hStack = UIStackView(arrangedSubviews: [hRow])
        hStack.axis = .vertical
        hStack.spacing = 10
        if !metaParts.isEmpty {
            let meta = UILabel()
            meta.text = metaParts.joined(separator: " · ")
            meta.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
            meta.textColor = .secondaryLabel
            hStack.addArrangedSubview(meta)
        }
        hStack.translatesAutoresizingMaskIntoConstraints = false
        hero.addSubview(hStack)
        NSLayoutConstraint.activate([
            hStack.leadingAnchor.constraint(equalTo: hero.leadingAnchor, constant: 16),
            hStack.trailingAnchor.constraint(equalTo: hero.trailingAnchor, constant: -16),
            hStack.topAnchor.constraint(equalTo: hero.topAnchor, constant: 16),
            hStack.bottomAnchor.constraint(equalTo: hero.bottomAnchor, constant: -16),
        ])
        contentStack.addArrangedSubview(hero)
        if let statusCard { contentStack.addArrangedSubview(statusCard) }
        if !release.notes.isEmpty { contentStack.addArrangedSubview(makeNotesCard(release)) }
    }

    private func makeStatusCard(tint: UIColor, step: Int, ready: Bool, inner: [UIView]) -> UIView {
        let card = UIView()
        card.backgroundColor = tint.withAlphaComponent(0.09)
        card.layer.cornerRadius = 16
        card.layer.borderWidth = 0.75
        card.layer.borderColor = tint.withAlphaComponent(0.28).cgColor
        let titles = [String(localized: "Download"), String(localized: "Verify"), String(localized: "Save IPA")]
        let sRow = UIStackView()
        sRow.axis = .horizontal
        sRow.distribution = .equalSpacing
        for (i, label) in titles.enumerated() {
            let isDone = i < step
            let isCur = i == step
            let l = UILabel()
            l.text = isDone ? "✓ \(label)" : (isCur ? "● \(label)" : "○ \(label)")
            l.font = .systemFont(ofSize: 12, weight: isDone || isCur ? .semibold : .medium)
            l.textColor = isDone ? .systemGreen : (isCur ? (ready ? .systemGreen : .label) : .secondaryLabel)
            sRow.addArrangedSubview(l)
        }
        let stack = UIStackView(arrangedSubviews: [sRow] + inner)
        stack.axis = .vertical
        stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 15),
            stack.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -15),
            stack.topAnchor.constraint(equalTo: card.topAnchor, constant: 14),
            stack.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -14),
        ])
        return card
    }

    private func makeNotesCard(_ release: MobileUpdateCenter.ReleaseInfo) -> UIView {
        let card = UIView()
        card.backgroundColor = .secondarySystemGroupedBackground
        card.layer.cornerRadius = 16
        let hdr = UILabel()
        hdr.text = String(localized: "Release Notes").uppercased()
        hdr.font = .systemFont(ofSize: 12, weight: .semibold)
        hdr.textColor = .secondaryLabel
        let link = makeLinkButton(String(localized: "View on GitHub"), url: release.htmlURL)
        link.setContentHuggingPriority(.required, for: .horizontal)
        let top = UIStackView(arrangedSubviews: [hdr, link])
        top.axis = .horizontal
        top.alignment = .center
        let tv = UITextView()
        tv.isEditable = false
        tv.isSelectable = true
        tv.isScrollEnabled = false
        tv.backgroundColor = .clear
        tv.textContainerInset = .zero
        tv.textContainer.lineFragmentPadding = 0
        tv.attributedText = renderNotesAttributed(release.notes)
        let sep = UIView()
        sep.backgroundColor = .separator
        sep.heightAnchor.constraint(equalToConstant: 0.5).isActive = true
        let stack = UIStackView(arrangedSubviews: [top, sep, tv])
        stack.axis = .vertical
        stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 15),
            stack.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -15),
            stack.topAnchor.constraint(equalTo: card.topAnchor, constant: 12),
            stack.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -14),
        ])
        return card
    }

    private func makeLatestDownloadCard(_ release: MobileUpdateCenter.ReleaseInfo) -> UIView {
        let card = UIView()
        card.backgroundColor = .secondarySystemGroupedBackground
        card.layer.cornerRadius = 16
        let t = UILabel()
        t.text = release.title
        t.font = .preferredFont(forTextStyle: .subheadline)
        var parts: [String] = []
        if release.assetSize > 0 { parts.append(RXFormat.bytesString(Double(release.assetSize))) }
        if let d = release.publishedAt { parts.append(RXFormat.relative(d)) }
        let s = UILabel()
        s.text = parts.joined(separator: " · ")
        s.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        s.textColor = .secondaryLabel
        let btn = makeBtn(String(localized: "Download Latest IPA"), symbol: "arrow.down.circle", prominent: false) { [weak self] in
            HapticsPreference.impact()
            self?.center.downloadIPA(release)
        }
        let stack = UIStackView(arrangedSubviews: [t, s, btn])
        stack.axis = .vertical
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 15),
            stack.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -15),
            stack.topAnchor.constraint(equalTo: card.topAnchor, constant: 14),
            stack.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -14),
        ])
        return card
    }

    private func makeHero(spinner: Bool, symbol: String?, tint: UIColor, title: String, subtitle: String, metaPill: String?) -> UIView {
        let stack = UIStackView()
        stack.axis = .vertical
        stack.alignment = .center
        stack.spacing = 12
        stack.isLayoutMarginsRelativeArrangement = true
        stack.layoutMargins = UIEdgeInsets(top: 24, left: 12, bottom: 16, right: 12)
        let logo = UIImageView(image: UIImage(named: "TamioLogo"))
        logo.contentMode = .scaleAspectFit
        logo.layer.cornerRadius = 18
        logo.clipsToBounds = true
        logo.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([logo.widthAnchor.constraint(equalToConstant: 74), logo.heightAnchor.constraint(equalToConstant: 74)])
        let badgeHost = UIView()
        badgeHost.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([badgeHost.widthAnchor.constraint(equalToConstant: 88), badgeHost.heightAnchor.constraint(equalToConstant: 84)])
        badgeHost.addSubview(logo)
        NSLayoutConstraint.activate([logo.centerXAnchor.constraint(equalTo: badgeHost.centerXAnchor), logo.centerYAnchor.constraint(equalTo: badgeHost.centerYAnchor)])
        let badge = UIView()
        badge.layer.cornerRadius = 13
        badge.layer.borderWidth = 2.5
        badge.layer.borderColor = UIColor.systemGroupedBackground.cgColor
        badge.translatesAutoresizingMaskIntoConstraints = false
        badgeHost.addSubview(badge)
        NSLayoutConstraint.activate([badge.widthAnchor.constraint(equalToConstant: 26), badge.heightAnchor.constraint(equalToConstant: 26), badge.trailingAnchor.constraint(equalTo: badgeHost.trailingAnchor), badge.bottomAnchor.constraint(equalTo: badgeHost.bottomAnchor)])
        if spinner {
            badge.backgroundColor = .secondarySystemGroupedBackground
            let sp = UIActivityIndicatorView(style: .medium)
            sp.transform = CGAffineTransform(scaleX: 0.72, y: 0.72)
            sp.startAnimating()
            sp.translatesAutoresizingMaskIntoConstraints = false
            badge.addSubview(sp)
            NSLayoutConstraint.activate([sp.centerXAnchor.constraint(equalTo: badge.centerXAnchor), sp.centerYAnchor.constraint(equalTo: badge.centerYAnchor)])
        } else if let symbol {
            badge.backgroundColor = tint
            let img = UIImageView(image: UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 12, weight: .bold)))
            img.tintColor = .white
            img.translatesAutoresizingMaskIntoConstraints = false
            badge.addSubview(img)
            NSLayoutConstraint.activate([img.centerXAnchor.constraint(equalTo: badge.centerXAnchor), img.centerYAnchor.constraint(equalTo: badge.centerYAnchor)])
        }
        let t = UILabel()
        t.text = title
        t.font = UIFontMetrics(forTextStyle: .title3).scaledFont(for: .systemFont(ofSize: 20, weight: .bold))
        t.textAlignment = .center
        t.numberOfLines = 0
        let s = UILabel()
        s.text = subtitle
        s.font = .preferredFont(forTextStyle: .subheadline)
        s.textColor = .secondaryLabel
        s.textAlignment = .center
        s.numberOfLines = 0
        stack.addArrangedSubview(badgeHost)
        stack.addArrangedSubview(t)
        stack.addArrangedSubview(s)
        if let metaPill {
            let p = UILabel()
            p.text = "   \(metaPill)   "
            p.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
            p.textColor = .secondaryLabel
            p.backgroundColor = .secondarySystemGroupedBackground
            p.layer.cornerRadius = 12
            p.clipsToBounds = true
            p.heightAnchor.constraint(greaterThanOrEqualToConstant: 24).isActive = true
            stack.addArrangedSubview(p)
        }
        return stack
    }

    private func renderNotesAttributed(_ markdown: String) -> NSAttributedString {
        let blocks = MobileReleaseNotesParser.parse(markdown)
        let out = NSMutableAttributedString()
        for (idx, block) in blocks.enumerated() {
            if idx > 0 { out.append(NSAttributedString(string: "\n")) }
            switch block {
            case let .heading(level, text):
                out.append(NSAttributedString(string: text + "\n", attributes: [
                    .font: UIFont.systemFont(ofSize: level <= 2 ? 15 : 13.5, weight: .semibold),
                    .foregroundColor: UIColor.label,
                ]))
            case .divider:
                out.append(NSAttributedString(string: "────────────────\n", attributes: [.foregroundColor: UIColor.separator]))
            case let .bullet(indent, text):
                let pad = String(repeating: "  ", count: indent)
                out.append(NSAttributedString(string: "\(pad)• \(text)\n", attributes: [
                    .font: UIFont.preferredFont(forTextStyle: .footnote),
                    .foregroundColor: UIColor.secondaryLabel,
                ]))
            case let .numbered(number, text):
                out.append(NSAttributedString(string: "\(number). \(text)\n", attributes: [
                    .font: UIFont.monospacedDigitSystemFont(ofSize: 13, weight: .regular),
                    .foregroundColor: UIColor.secondaryLabel,
                ]))
            case let .codeBlock(code):
                out.append(NSAttributedString(string: code + "\n", attributes: [
                    .font: UIFont.monospacedSystemFont(ofSize: 12, weight: .regular),
                    .foregroundColor: UIColor.label,
                    .backgroundColor: UIColor.label.withAlphaComponent(0.06),
                ]))
            case let .paragraph(text):
                out.append(NSAttributedString(string: text + "\n", attributes: [
                    .font: UIFont.preferredFont(forTextStyle: .footnote),
                    .foregroundColor: UIColor.secondaryLabel,
                ]))
            }
        }
        return out
    }

    private func makeBtn(_ title: String, symbol: String? = nil, prominent: Bool, destructive: Bool = false, action: @escaping () -> Void) -> UIButton {
        let btn = UIButton(type: .system)
        var cfg: UIButton.Configuration = {
            if #available(iOS 26.0, *) { return prominent ? .prominentGlass() : .glass() }
            return prominent ? .filled() : .tinted()
        }()
        cfg.title = title
        if let symbol { cfg.image = UIImage(systemName: symbol); cfg.imagePadding = 6 }
        cfg.cornerStyle = .capsule
        cfg.buttonSize = .large
        if prominent { cfg.baseBackgroundColor = RXNativeColor.accentSolid }
        if destructive { cfg.baseForegroundColor = .systemRed }
        btn.configuration = cfg
        btn.addAction(UIAction { _ in action() }, for: .touchUpInside)
        return btn
    }

    private func makeButtonRow(_ buttons: [UIButton]) -> UIStackView {
        let row = UIStackView(arrangedSubviews: buttons)
        row.axis = .horizontal
        row.distribution = .fillEqually
        row.spacing = 10
        return row
    }

    private func makePlainRow(left: String, right: String, onLeft: @escaping () -> Void, onRight: @escaping () -> Void) -> UIStackView {
        let l = UIButton(type: .system)
        l.setTitle(left, for: .normal)
        l.setTitleColor(.secondaryLabel, for: .normal)
        l.addAction(UIAction { _ in onLeft() }, for: .touchUpInside)
        let r = UIButton(type: .system)
        r.setTitle(right, for: .normal)
        r.setTitleColor(RXNativeColor.accent, for: .normal)
        r.addAction(UIAction { _ in onRight() }, for: .touchUpInside)
        let row = UIStackView(arrangedSubviews: [l, UIView(), r])
        row.axis = .horizontal
        return row
    }

    private func makeLinkButton(_ title: String, url: URL) -> UIButton {
        let btn = UIButton(type: .system)
        btn.setTitle("\(title) ↗", for: .normal)
        btn.titleLabel?.font = .preferredFont(forTextStyle: .footnote)
        btn.setTitleColor(RXNativeColor.accent, for: .normal)
        btn.addAction(UIAction { _ in UIApplication.shared.open(url) }, for: .touchUpInside)
        return btn
    }

    @objc private func onCloseTapped() { onClose() }
}

private enum MobileReleaseNotesBlock: Sendable {
    case heading(level: Int, text: String)
    case divider
    case bullet(indent: Int, text: String)
    case numbered(number: String, text: String)
    case codeBlock(String)
    case paragraph(String)
}

private enum MobileReleaseNotesParser {
    static func parse(_ markdown: String) -> [MobileReleaseNotesBlock] {
        let lines = markdown.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        var blocks: [MobileReleaseNotesBlock] = []
        var paragraphBuffer: [String] = []
        var inCodeFence = false
        var codeBuffer: [String] = []

        func flushParagraph() {
            guard !paragraphBuffer.isEmpty else { return }
            blocks.append(.paragraph(paragraphBuffer.joined(separator: " ")))
            paragraphBuffer.removeAll()
        }

        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            if trimmed.hasPrefix("```") {
                flushParagraph()
                if inCodeFence {
                    blocks.append(.codeBlock(codeBuffer.joined(separator: "\n")))
                    codeBuffer.removeAll()
                    inCodeFence = false
                } else {
                    inCodeFence = true
                }
                continue
            }

            if inCodeFence {
                codeBuffer.append(line)
                continue
            }

            if trimmed.isEmpty {
                flushParagraph()
                continue
            }

            if isHorizontalRule(trimmed) {
                flushParagraph()
                blocks.append(.divider)
                continue
            }

            if let (level, heading) = parseHeading(trimmed) {
                flushParagraph()
                blocks.append(.heading(level: level, text: heading))
                continue
            }

            if let (indent, text) = parseBullet(line) {
                flushParagraph()
                blocks.append(.bullet(indent: indent, text: text))
                continue
            }

            if let (number, text) = parseNumbered(trimmed) {
                flushParagraph()
                blocks.append(.numbered(number: number, text: text))
                continue
            }

            paragraphBuffer.append(trimmed)
        }

        if inCodeFence, !codeBuffer.isEmpty {
            blocks.append(.codeBlock(codeBuffer.joined(separator: "\n")))
        }
        flushParagraph()
        return blocks
    }

    private static func isHorizontalRule(_ trimmed: String) -> Bool {
        let stripped = trimmed.replacingOccurrences(of: " ", with: "")
        guard stripped.count >= 3 else { return false }
        return stripped.allSatisfy { $0 == "-" }
            || stripped.allSatisfy { $0 == "*" }
            || stripped.allSatisfy { $0 == "_" }
    }

    private static func parseHeading(_ trimmed: String) -> (Int, String)? {
        var hashes = 0
        for ch in trimmed {
            if ch == "#" { hashes += 1 } else { break }
        }
        guard (1 ... 6).contains(hashes) else { return nil }
        let rest = trimmed.dropFirst(hashes)
        guard rest.first == " " else { return nil }
        let title = rest.trimmingCharacters(in: .whitespaces)
        return title.isEmpty ? nil : (hashes, title)
    }

    private static func parseBullet(_ line: String) -> (Int, String)? {
        let leadingSpaces = line.prefix(while: { $0 == " " || $0 == "\t" })
        let rest = line.dropFirst(leadingSpaces.count)
        guard rest.count >= 2,
              let first = rest.first,
              first == "-" || first == "*" || first == "+",
              rest.dropFirst().first == " "
        else { return nil }
        let text = rest.dropFirst(2).trimmingCharacters(in: .whitespaces)
        let indent = leadingSpaces.contains("\t") ? 1 : (leadingSpaces.count / 2)
        return text.isEmpty ? nil : (min(indent, 2), text)
    }

    private static func parseNumbered(_ trimmed: String) -> (String, String)? {
        let digits = trimmed.prefix(while: \.isNumber)
        guard !digits.isEmpty else { return nil }
        let afterDigits = trimmed.dropFirst(digits.count)
        guard afterDigits.hasPrefix(". ") else { return nil }
        let text = afterDigits.dropFirst(2).trimmingCharacters(in: .whitespaces)
        return text.isEmpty ? nil : (String(digits), text)
    }
}
