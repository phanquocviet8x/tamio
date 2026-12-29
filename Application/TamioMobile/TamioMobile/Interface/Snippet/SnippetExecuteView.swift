//
//  SnippetExecuteView.swift
//  TamioMobile
//
//  Pure UIKit multi-server snippet execution runner mounting Ghostty terminal
//  views directly via `makePlatformView()`, with a live progress card,
//  running-host chips, and horizontal paged terminal cards.
//

import Combine
import NSRemoteShell
import SwiftUI
import TamioDesign
import TamioModule
import TamioTerminal
import UIKit

struct SnippetExecuteView: View {
    @ObservedObject var context: SnippetExecuteContext
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        SnippetExecuteUIKitBridge(context: context, onClose: { dismiss() })
            .ignoresSafeArea()
            .appleGroupedBackground()
            .navigationTitle(String(localized: "Snippet - \(context.snippet.name)"))
            .navigationBarTitleDisplayMode(.inline)
    }
}

private struct SnippetExecuteUIKitBridge: UIViewControllerRepresentable {
    let context: SnippetExecuteContext
    let onClose: () -> Void

    func makeUIViewController(context _: Context) -> SnippetExecuteViewController {
        SnippetExecuteViewController(execContext: context, onClose: onClose)
    }

    func updateUIViewController(_: SnippetExecuteViewController, context _: Context) {}
}

@MainActor
final class SnippetExecuteViewController: UIViewController {
    private let execContext: SnippetExecuteContext
    private let onClose: () -> Void
    private var cancellables = Set<AnyCancellable>()

    private let headerCard = UIView()
    private let statusIcon = UIImageView()
    private let runningScroll = UIScrollView()
    private let runningStack = UIStackView()
    private let runningCountLabel = UILabel()
    private let runningRow = UIStackView()
    private let progressLabel = UILabel()
    private let progressView = UIProgressView(progressViewStyle: .default)

    private let cardsScroll = UIScrollView()
    private let cardsStack = UIStackView()
    private var cardWidths: [NSLayoutConstraint] = []
    private var closeButtons: [RDMachine.ID: UIButton] = [:]
    private var cardsBuilt = false
    private var lastRunningIDs: [RDMachine.ID] = []

    init(execContext: SnippetExecuteContext, onClose: @escaping () -> Void) {
        self.execContext = execContext
        self.onClose = onClose
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemGroupedBackground
        setupUI()
        bindContext()
        if !execContext.interfaceAllocated {
            execContext.beginBootstrap()
        }
        rebuildCardsIfNeeded()
        updateHeader()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        let closeItem = UIBarButtonItem(
            title: String(localized: "Terminate"),
            image: UIImage(systemName: "xmark"),
            target: self,
            action: #selector(onTerminate)
        )
        navigationItem.rightBarButtonItem = closeItem
        parent?.navigationItem.rightBarButtonItem = closeItem
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let avail = cardsScroll.bounds.width
        guard avail > 20 else { return }
        let target: CGFloat
        if execContext.machineGroup.count == 1 {
            target = avail
        } else {
            target = min(500, max(250, avail))
        }
        for c in cardWidths where abs(c.constant - target) > 0.5 {
            c.constant = target
        }
    }

    private func setupUI() {
        headerCard.backgroundColor = .secondarySystemGroupedBackground
        headerCard.layer.cornerRadius = 12
        headerCard.layer.cornerCurve = .continuous
        headerCard.translatesAutoresizingMaskIntoConstraints = false

        statusIcon.contentMode = .scaleAspectFit
        statusIcon.preferredSymbolConfiguration = .init(pointSize: 18, weight: .semibold)
        statusIcon.translatesAutoresizingMaskIntoConstraints = false
        statusIcon.heightAnchor.constraint(equalToConstant: 24).isActive = true

        let playIcon = UIImageView(image: UIImage(systemName: "play.fill"))
        playIcon.tintColor = .label
        playIcon.contentMode = .scaleAspectFit
        playIcon.setContentHuggingPriority(.required, for: .horizontal)
        playIcon.setContentCompressionResistancePriority(.required, for: .horizontal)

        runningScroll.showsHorizontalScrollIndicator = false
        runningStack.axis = .horizontal
        runningStack.spacing = 6
        runningStack.alignment = .center
        runningStack.translatesAutoresizingMaskIntoConstraints = false
        runningScroll.addSubview(runningStack)
        NSLayoutConstraint.activate([
            runningStack.leadingAnchor.constraint(equalTo: runningScroll.contentLayoutGuide.leadingAnchor),
            runningStack.trailingAnchor.constraint(equalTo: runningScroll.contentLayoutGuide.trailingAnchor),
            runningStack.topAnchor.constraint(equalTo: runningScroll.contentLayoutGuide.topAnchor),
            runningStack.bottomAnchor.constraint(equalTo: runningScroll.contentLayoutGuide.bottomAnchor),
            runningStack.heightAnchor.constraint(equalTo: runningScroll.frameLayoutGuide.heightAnchor),
            runningScroll.heightAnchor.constraint(equalToConstant: 28),
        ])

        runningCountLabel.font = .monospacedDigitSystemFont(ofSize: 14, weight: .semibold)
        runningCountLabel.textColor = .label
        runningCountLabel.setContentHuggingPriority(.required, for: .horizontal)

        runningRow.axis = .horizontal
        runningRow.alignment = .center
        runningRow.spacing = 6
        runningRow.addArrangedSubview(playIcon)
        runningRow.addArrangedSubview(runningScroll)
        runningRow.addArrangedSubview(runningCountLabel)

        progressLabel.font = .systemFont(ofSize: 15, weight: .semibold)
        progressLabel.textColor = .label
        progressLabel.textAlignment = .center

        let headerStack = UIStackView(arrangedSubviews: [statusIcon, runningRow, progressLabel, progressView])
        headerStack.axis = .vertical
        headerStack.spacing = 8
        headerStack.translatesAutoresizingMaskIntoConstraints = false
        headerCard.addSubview(headerStack)

        cardsScroll.showsHorizontalScrollIndicator = true
        cardsScroll.alwaysBounceHorizontal = execContext.machineGroup.count > 1
        cardsScroll.translatesAutoresizingMaskIntoConstraints = false
        cardsStack.axis = .horizontal
        cardsStack.spacing = 10
        cardsStack.alignment = .fill
        cardsStack.translatesAutoresizingMaskIntoConstraints = false
        cardsScroll.addSubview(cardsStack)

        view.addSubview(headerCard)
        view.addSubview(cardsScroll)

        NSLayoutConstraint.activate([
            headerCard.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 16),
            headerCard.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -16),
            headerCard.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 12),

            headerStack.leadingAnchor.constraint(equalTo: headerCard.leadingAnchor, constant: 14),
            headerStack.trailingAnchor.constraint(equalTo: headerCard.trailingAnchor, constant: -14),
            headerStack.topAnchor.constraint(equalTo: headerCard.topAnchor, constant: 12),
            headerStack.bottomAnchor.constraint(equalTo: headerCard.bottomAnchor, constant: -12),

            cardsScroll.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 16),
            cardsScroll.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -16),
            cardsScroll.topAnchor.constraint(equalTo: headerCard.bottomAnchor, constant: 10),
            cardsScroll.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -12),

            cardsStack.leadingAnchor.constraint(equalTo: cardsScroll.contentLayoutGuide.leadingAnchor),
            cardsStack.trailingAnchor.constraint(equalTo: cardsScroll.contentLayoutGuide.trailingAnchor),
            cardsStack.topAnchor.constraint(equalTo: cardsScroll.contentLayoutGuide.topAnchor),
            cardsStack.bottomAnchor.constraint(equalTo: cardsScroll.contentLayoutGuide.bottomAnchor),
            cardsStack.heightAnchor.constraint(equalTo: cardsScroll.frameLayoutGuide.heightAnchor),
        ])
    }

    private func bindContext() {
        execContext.$interfaceAllocated
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.rebuildCardsIfNeeded() }
            .store(in: &cancellables)
        execContext.$running
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.updateHeader() }
            .store(in: &cancellables)
        execContext.$completed
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.updateHeader() }
            .store(in: &cancellables)
        execContext.$completedProgress
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.updateHeader() }
            .store(in: &cancellables)
        execContext.$hasError
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.updateHeader() }
            .store(in: &cancellables)
    }

    private func rebuildCardsIfNeeded() {
        guard execContext.interfaceAllocated, !cardsBuilt else { return }
        cardsBuilt = true
        for idx in 0 ..< execContext.machineGroup.count {
            let machine = execContext.machineGroup[idx]
            let card = UIView()
            card.backgroundColor = .secondarySystemGroupedBackground
            card.layer.cornerRadius = 12
            card.layer.cornerCurve = .continuous
            card.translatesAutoresizingMaskIntoConstraints = false
            let wc = card.widthAnchor.constraint(equalToConstant: 320)
            wc.isActive = true
            cardWidths.append(wc)

            let icon = UIImageView(image: UIImage(systemName: "arrow.right"))
            icon.tintColor = .label
            icon.contentMode = .scaleAspectFit
            icon.setContentHuggingPriority(.required, for: .horizontal)
            icon.setContentCompressionResistancePriority(.required, for: .horizontal)
            let name = UILabel()
            name.text = machine.name
            name.font = .preferredFont(forTextStyle: .headline)
            name.textColor = .label

            let closeBtn = UIButton(type: .system)
            closeBtn.setImage(UIImage(systemName: "xmark"), for: .normal)
            closeBtn.tintColor = .systemRed
            closeBtn.addAction(UIAction { [weak self] _ in
                self?.execContext.close(for: machine.id)
            }, for: .touchUpInside)
            closeBtn.setContentHuggingPriority(.required, for: .horizontal)
            closeButtons[machine.id] = closeBtn

            let top = UIStackView(arrangedSubviews: [icon, name, closeBtn])
            top.axis = .horizontal
            top.alignment = .center
            top.spacing = 6

            let sep = UIView()
            sep.backgroundColor = .separator
            sep.translatesAutoresizingMaskIntoConstraints = false
            sep.heightAnchor.constraint(equalToConstant: 0.5).isActive = true

            let termView = execContext.terminalGroup[idx].makePlatformView()
            termView.translatesAutoresizingMaskIntoConstraints = false
            termView.layer.cornerRadius = 8
            termView.clipsToBounds = true

            let stack = UIStackView(arrangedSubviews: [top, sep, termView])
            stack.axis = .vertical
            stack.spacing = 8
            stack.translatesAutoresizingMaskIntoConstraints = false
            card.addSubview(stack)
            NSLayoutConstraint.activate([
                stack.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 12),
                stack.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -12),
                stack.topAnchor.constraint(equalTo: card.topAnchor, constant: 12),
                stack.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -12),
            ])
            cardsStack.addArrangedSubview(card)
        }
        view.setNeedsLayout()
    }

    private func updateHeader() {
        let isDone = execContext.running.isEmpty
        statusIcon.isHidden = !isDone
        runningRow.isHidden = isDone
        if isDone {
            lastRunningIDs = []
            statusIcon.image = UIImage(systemName: execContext.hasError ? "checkmark.circle.trianglebadge.exclamationmark" : "checkmark.circle.fill")
            statusIcon.tintColor = execContext.hasError ? .systemOrange : .systemGreen
            progressLabel.text = String(localized: "Execution Complete")
        } else {
            progressLabel.text = String(localized: "Execution In Progress")
            let ids = execContext.running.map(\.id)
            if ids != lastRunningIDs {
                lastRunningIDs = ids
                runningStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
                for machine in execContext.running {
                    let chip = UILabel()
                    chip.text = "  \(machine.name)  "
                    chip.font = UIFontMetrics(forTextStyle: .caption1).scaledFont(for: .systemFont(ofSize: 12, weight: .medium))
                    chip.textColor = .tintColor
                    chip.backgroundColor = UIColor.tintColor.withAlphaComponent(0.12)
                    chip.layer.cornerRadius = 6
                    chip.layer.cornerCurve = .continuous
                    chip.clipsToBounds = true
                    runningStack.addArrangedSubview(chip)
                }
            }
            runningCountLabel.rxSetNumericText("\(execContext.running.count)")
        }

        let frac = execContext.totalProgress > 0 ? execContext.completedProgress / execContext.totalProgress : 1
        progressView.setProgress(frac, animated: true)

        let completedIDs = Set(execContext.completed.map(\.id))
        for (id, btn) in closeButtons {
            btn.isEnabled = !completedIDs.contains(id)
        }
    }

    @objc private func onTerminate() {
        if execContext.running.isEmpty {
            onClose()
        } else {
            UIBridge.requiresConfirmation(
                message: String(localized: "Process in progress, terminate them all?")
            ) { [weak self] yes in
                guard yes, let self else { return }
                for machine in self.execContext.machineGroup {
                    self.execContext.close(for: machine.id)
                }
                self.onClose()
            }
        }
    }
}
