//
//  MonitorView.swift
//  TamioMobile
//
//  Pure UIKit server monitor page directly mounting `MonitorFactsNativeUIView`,
//  `MonitorDashboardUIView`, and `MonitorPlaceholderUIView` with zero
//  `UIHostingController`.
//

import Combine
import MachineStatus
import MachineStatusView
import SwiftUI
import TamioDesign
import TamioModule
import UIKit

struct MonitorView: View {
    @ObservedObject var session: MonitorSession
    @EnvironmentObject var store: TamioStore
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        MonitorViewBridge(session: session, onClose: { dismiss() })
            .ignoresSafeArea()
            .navigationTitle(store.machineRedacted == .all ? String(localized: "Monitor") : session.machine.name)
            .navigationBarTitleDisplayMode(.inline)
    }
}

private struct MonitorViewBridge: UIViewControllerRepresentable {
    let session: MonitorSession
    let onClose: () -> Void

    func makeUIViewController(context _: Context) -> MonitorViewController {
        MonitorViewController(session: session, onClose: onClose)
    }

    func updateUIViewController(_ vc: MonitorViewController, context _: Context) {
        vc.onClose = onClose
    }
}

@MainActor
private final class MonitorViewController: UIViewController {
    private let session: MonitorSession
    private let store = TamioStore.shared
    var onClose: () -> Void

    private let scrollView = UIScrollView()
    private let stack = UIStackView()
    private var factsView: MonitorFactsNativeUIView?
    private var dashboardView: MonitorDashboardUIView?
    private var placeholderView: MonitorPlaceholderUIView?
    private var showingConnected: Bool?
    private var cancellables = Set<AnyCancellable>()

    init(session: MonitorSession, onClose: @escaping () -> Void) {
        self.session = session
        self.onClose = onClose
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        scrollView.applySoftTopEdgeEffect()
        view.backgroundColor = .systemGroupedBackground
        scrollView.backgroundColor = .systemGroupedBackground
        scrollView.alwaysBounceVertical = true
        scrollView.translatesAutoresizingMaskIntoConstraints = false

        stack.axis = .vertical
        stack.spacing = 16
        stack.translatesAutoresizingMaskIntoConstraints = false

        view.addSubview(scrollView)
        scrollView.addSubview(stack)
        NSLayoutConstraint.activate([
            scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scrollView.topAnchor.constraint(equalTo: view.topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            stack.leadingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.trailingAnchor, constant: -16),
            stack.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor, constant: 16),
            stack.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor, constant: -24),
            stack.widthAnchor.constraint(equalTo: scrollView.frameLayoutGuide.widthAnchor, constant: -32),
        ])

        let termItem = UIBarButtonItem(image: UIImage(systemName: "terminal"), style: .plain, target: self, action: #selector(openTerminal))
        let moreMenu = UIMenu(children: [
            UIAction(title: String(localized: "Open Files"), image: UIImage(systemName: "folder")) { [weak self] _ in
                guard let self else { return }
                FileTransferManager.shared.begin(for: self.session.machine.id)
            },
            UIMenu(options: .displayInline, children: [
                UIAction(title: String(localized: "Close Monitor"), image: UIImage(systemName: "xmark.circle"), attributes: .destructive) { [weak self] _ in
                    guard let self else { return }
                    MonitorCenter.shared.end(self.session.id)
                    self.onClose()
                },
            ]),
        ])
        let moreItem = UIBarButtonItem(image: UIImage(systemName: "ellipsis.circle"), menu: moreMenu)
        navigationItem.rightBarButtonItems = [moreItem, termItem]

        session.$phase
            .combineLatest(session.$lastUpdate)
            .receive(on: RunLoop.main)
            .sink { [weak self] _, _ in self?.refreshContent() }
            .store(in: &cancellables)
        store.$machineRedacted
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.rebuildFacts() }
            .store(in: &cancellables)

        rebuildFacts()
        refreshContent()
    }

    private func rebuildFacts() {
        title = store.machineRedacted == .all ? String(localized: "Monitor") : session.machine.name
        if let old = factsView {
            stack.removeArrangedSubview(old)
            old.removeFromSuperview()
        }
        let fv = MonitorFactsNativeUIView(session: session, redactAddress: store.machineRedacted != .none)
        factsView = fv
        stack.insertArrangedSubview(fv, at: 0)
    }

    private func refreshContent() {
        let connected = session.phase == .connected && session.status.hasData
        guard connected != showingConnected else { return }
        showingConnected = connected
        if let old = dashboardView { stack.removeArrangedSubview(old); old.removeFromSuperview() }
        if let old = placeholderView { stack.removeArrangedSubview(old); old.removeFromSuperview() }
        if connected {
            let dv = MonitorDashboardUIView(session: session)
            dashboardView = dv
            stack.addArrangedSubview(dv)
        } else {
            let pv = MonitorPlaceholderUIView(session: session)
            placeholderView = pv
            stack.addArrangedSubview(pv)
        }
    }

    @objc private func openTerminal() {
        TerminalManager.shared.begin(for: session.machine.id)
    }
}
