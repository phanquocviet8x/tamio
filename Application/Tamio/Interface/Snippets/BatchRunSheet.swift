//
//  BatchRunSheet.swift
//  Tamio (macOS)
//
//  Pure AppKit batch snippet runner: left `NSTableView` showing per-server
//  state and elapsed time, right Ghostty terminal surfaces mounted directly
//  via `makePlatformView()`, progress bar, Stop, and Done. Keeps a thin
//  `NSViewControllerRepresentable` wrapper for `SheetPresenter`.
//

import AppKit
import SwiftUI
import TamioDesign
import TamioModule
import TamioTerminal

struct BatchRunSheet: View {
    let snippet: RDSnippet
    let machines: [RDMachine.ID]
    let close: () -> Void

    var body: some View {
        BatchRunSheetBridge(snippet: snippet, machines: machines, close: close)
            .frame(width: 820, height: 454)
    }
}

private struct BatchRunSheetBridge: NSViewControllerRepresentable {
    let snippet: RDSnippet
    let machines: [RDMachine.ID]
    let close: () -> Void

    func makeNSViewController(context _: Context) -> BatchRunSheetViewController {
        BatchRunSheetViewController(snippet: snippet, machines: machines, close: close)
    }

    func updateNSViewController(_: BatchRunSheetViewController, context _: Context) {}
}

@MainActor
final class BatchRunSheetViewController: NSViewController, NSTableViewDataSource, NSTableViewDelegate {
    private let snippet: RDSnippet
    private let machines: [RDMachine.ID]
    private let close: () -> Void
    private let context: BatchSnippetExecContext

    private var selection: RDMachine.ID?
    private var settled = false
    private var tick = Date()
    private var flushTask: Task<Void, Never>?
    private var statusTask: Task<Void, Never>?

    private var terminalEntries: [(machine: RDMachine.ID, bufferID: UUID, view: TamioTerminalView, hostView: NSView)] = []

    private let titleLabel = NSTextField(labelWithString: "")
    private let tableView = NSTableView()
    private let outputContainer = NSView()
    private let progressBar = NSProgressIndicator()
    private let statusLabel = NSTextField(labelWithString: "")
    private let stopBtn = RXNativeButton(title: String(localized: "Stop"), style: .destructive)
    private let doneBtn = RXNativeButton(title: String(localized: "Done"), style: .primary)

    init(snippet: RDSnippet, machines: [RDMachine.ID], close: @escaping () -> Void) {
        self.snippet = snippet
        self.machines = machines
        self.close = close
        context = BatchSnippetExecContext(snippet: snippet, machines: machines)
        selection = machines.first
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    private var completedCount: Int { context.safeAccessCompletedMachines.count }
    private var finished: Bool { completedCount >= machines.count }

    override func loadView() {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 820, height: 454))
        root.wantsLayer = true
        view = root
        setupUI()
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        context.start()
        startPolling()
        refreshStatus()
    }

    override func viewDidDisappear() {
        super.viewDidDisappear()
        flushTask?.cancel()
        statusTask?.cancel()
        flushTask = nil
        statusTask = nil
    }

    private func setupUI() {
        titleLabel.stringValue = String(localized: "Run \(snippet.name)")
        titleLabel.font = RXNativeFont.sheetTitle
        titleLabel.textColor = RXNativeColor.ink

        // Left server list card
        let listCard = RXNativeCardView()
        listCard.cornerRadius = RX.Radius.lg
        listCard.translatesAutoresizingMaskIntoConstraints = false
        listCard.widthAnchor.constraint(equalToConstant: 220).isActive = true

        let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("server"))
        col.width = 200
        tableView.addTableColumn(col)
        tableView.headerView = nil
        tableView.backgroundColor = .clear
        tableView.rowHeight = RX.tableRowHeight
        tableView.intercellSpacing = NSSize(width: 0, height: 2)
        tableView.dataSource = self
        tableView.delegate = self

        let listScroll = NSScrollView()
        listScroll.drawsBackground = false
        listScroll.hasVerticalScroller = true
        listScroll.borderType = .noBorder
        listScroll.documentView = tableView
        listScroll.translatesAutoresizingMaskIntoConstraints = false
        listCard.addSubview(listScroll)
        NSLayoutConstraint.activate([
            listScroll.leadingAnchor.constraint(equalTo: listCard.leadingAnchor, constant: 6),
            listScroll.trailingAnchor.constraint(equalTo: listCard.trailingAnchor, constant: -6),
            listScroll.topAnchor.constraint(equalTo: listCard.topAnchor, constant: 6),
            listScroll.bottomAnchor.constraint(equalTo: listCard.bottomAnchor, constant: -6),
        ])

        // Right terminal container
        outputContainer.wantsLayer = true
        outputContainer.layer?.cornerRadius = RX.Radius.lg
        outputContainer.layer?.cornerCurve = .continuous
        outputContainer.layer?.borderWidth = 1
        outputContainer.layer?.borderColor = RXNativeColor.hairline.cgColor
        outputContainer.layer?.masksToBounds = true
        outputContainer.translatesAutoresizingMaskIntoConstraints = false

        for machine in machines {
            let term = TamioTerminalView()
            let platformView = term.makePlatformView()
            platformView.translatesAutoresizingMaskIntoConstraints = false
            platformView.isHidden = (machine != selection)
            outputContainer.addSubview(platformView)
            NSLayoutConstraint.activate([
                platformView.leadingAnchor.constraint(equalTo: outputContainer.leadingAnchor),
                platformView.trailingAnchor.constraint(equalTo: outputContainer.trailingAnchor),
                platformView.topAnchor.constraint(equalTo: outputContainer.topAnchor),
                platformView.bottomAnchor.constraint(equalTo: outputContainer.bottomAnchor),
            ])
            terminalEntries.append((machine: machine, bufferID: UUID(), view: term, hostView: platformView))
        }

        let bodyRow = NSStackView(views: [listCard, outputContainer])
        bodyRow.orientation = .horizontal
        bodyRow.alignment = .top
        bodyRow.spacing = RX.Space.s3
        bodyRow.translatesAutoresizingMaskIntoConstraints = false
        listCard.heightAnchor.constraint(equalToConstant: 320).isActive = true
        outputContainer.heightAnchor.constraint(equalToConstant: 320).isActive = true

        progressBar.isIndeterminate = false
        progressBar.minValue = 0
        progressBar.maxValue = 1
        progressBar.style = .bar
        progressBar.translatesAutoresizingMaskIntoConstraints = false

        statusLabel.font = .monospacedDigitSystemFont(ofSize: 13, weight: .regular)
        statusLabel.textColor = RXNativeColor.inkSecondary

        stopBtn.target = self
        stopBtn.action = #selector(onStop)

        doneBtn.keyEquivalent = "\r"
        doneBtn.target = self
        doneBtn.action = #selector(onDone)

        let footer = NSStackView(views: [statusLabel, NSView(), stopBtn, doneBtn])
        footer.orientation = .horizontal
        footer.alignment = .centerY
        footer.spacing = RX.Space.s2
        footer.translatesAutoresizingMaskIntoConstraints = false

        let rootStack = NSStackView(views: [titleLabel, bodyRow, progressBar, footer])
        rootStack.orientation = .vertical
        rootStack.alignment = .leading
        rootStack.spacing = RX.Space.s3
        rootStack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(rootStack)

        NSLayoutConstraint.activate([
            rootStack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 20),
            rootStack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -20),
            rootStack.topAnchor.constraint(equalTo: view.topAnchor, constant: 18),
            rootStack.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -18),
            bodyRow.widthAnchor.constraint(equalTo: rootStack.widthAnchor),
            progressBar.widthAnchor.constraint(equalTo: rootStack.widthAnchor),
            footer.widthAnchor.constraint(equalTo: rootStack.widthAnchor),
        ])

        if !machines.isEmpty {
            tableView.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
        }
    }

    private func startPolling() {
        flushTask?.cancel()
        statusTask?.cancel()
        flushTask = Task { @MainActor [weak self] in
            while let self, !Task.isCancelled, !self.settled {
                self.flushBuffers()
                try? await Task.sleep(for: .milliseconds(250))
            }
            self?.flushBuffers()
        }
        statusTask = Task { @MainActor [weak self] in
            while let self, !Task.isCancelled, !self.settled {
                try? await Task.sleep(for: .milliseconds(500))
                guard !Task.isCancelled else { return }
                self.tick = Date()
                self.refreshStatus()
                if self.finished {
                    self.settled = true
                    self.flushBuffers()
                    break
                }
            }
        }
    }

    private func flushBuffers() {
        for entry in terminalEntries {
            let incoming = context.requestBuffer(for: entry.bufferID, machine: entry.machine)
            if !incoming.isEmpty {
                entry.view.write(incoming)
            }
        }
    }

    private func refreshStatus() {
        let total = max(1, machines.count)
        let done = completedCount
        progressBar.doubleValue = machines.isEmpty ? 1 : Double(done) / Double(total)
        statusLabel.rxSetNumericText(String(localized: "\(done) of \(machines.count) finished"))
        stopBtn.isHidden = finished
        tableView.reloadData(forRowIndexes: IndexSet(integersIn: 0 ..< machines.count), columnIndexes: IndexSet(integer: 0))
    }

    private func durationString(_ state: BatchSnippetExecContext.MachineState) -> String {
        let seconds: TimeInterval
        switch state {
        case .waiting: return ""
        case let .running(since): seconds = tick.timeIntervalSince(since)
        case let .done(duration), let .failed(duration): seconds = duration
        }
        return String(format: "%.1f s", max(0, seconds))
    }

    func numberOfRows(in _: NSTableView) -> Int { machines.count }

    func tableView(_ tableView: NSTableView, viewFor _: NSTableColumn?, row: Int) -> NSView? {
        let id = NSUserInterfaceItemIdentifier("batchRow")
        let cell: BatchServerRowView
        if let reused = tableView.makeView(withIdentifier: id, owner: self) as? BatchServerRowView {
            cell = reused
        } else {
            cell = BatchServerRowView()
            cell.identifier = id
        }
        let machine = machines[row]
        let name = context.names[machine] ?? String(localized: "Unknown server")
        let state = context.state(for: machine)
        cell.configure(name: name, state: state, duration: durationString(state))
        return cell
    }

    func tableViewSelectionDidChange(_: Notification) {
        let idx = tableView.selectedRow
        guard idx >= 0, idx < machines.count else { return }
        selection = machines[idx]
        for entry in terminalEntries {
            entry.hostView.isHidden = (entry.machine != selection)
        }
    }

    @objc private func onStop() {
        context.stopAll()
    }

    @objc private func onDone() {
        if finished {
            close()
        } else {
            Dialogs.requiresConfirmation(
                message: String(localized: "Stop running \(snippet.name)?"),
                confirmTitle: String(localized: "Stop and Close"),
                destructive: true
            ) { [weak self] confirmed in
                guard confirmed, let self else { return }
                self.context.stopAll()
                self.close()
            }
        }
    }
}

@MainActor
private final class BatchServerRowView: NSTableCellView {
    private let nameLabel = NSTextField(labelWithString: "")
    private let stateIcon = NSImageView()
    private let spinner = NSProgressIndicator()
    private let durationLabel = NSTextField(labelWithString: "")

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        nameLabel.font = RXNativeFont.body
        nameLabel.textColor = RXNativeColor.ink
        nameLabel.lineBreakMode = .byTruncatingTail

        stateIcon.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            stateIcon.widthAnchor.constraint(equalToConstant: 12),
            stateIcon.heightAnchor.constraint(equalToConstant: 12),
        ])

        spinner.style = .spinning
        spinner.controlSize = .mini
        spinner.isDisplayedWhenStopped = false

        durationLabel.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        durationLabel.textColor = RXNativeColor.inkSecondary
        durationLabel.setContentHuggingPriority(.required, for: .horizontal)

        let leftBottom = NSStackView(views: [spinner, stateIcon])
        leftBottom.orientation = .horizontal
        leftBottom.alignment = .centerY
        leftBottom.spacing = 4

        let left = NSStackView(views: [nameLabel, leftBottom])
        left.orientation = .vertical
        left.alignment = .leading
        left.spacing = 1

        let row = NSStackView(views: [left, NSView(), durationLabel])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = RX.Space.s2
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            row.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    func configure(name: String, state: BatchSnippetExecContext.MachineState, duration: String) {
        nameLabel.stringValue = name
        durationLabel.rxSetNumericText(duration)
        switch state {
        case .waiting:
            spinner.stopAnimation(nil)
            stateIcon.isHidden = true
        case .running:
            stateIcon.isHidden = true
            spinner.startAnimation(nil)
        case .done:
            spinner.stopAnimation(nil)
            stateIcon.isHidden = false
            stateIcon.image = NSImage(systemSymbolName: "checkmark", accessibilityDescription: String(localized: "Done"))
            stateIcon.contentTintColor = RXNativeColor.success
        case .failed:
            spinner.stopAnimation(nil)
            stateIcon.isHidden = false
            stateIcon.image = NSImage(systemSymbolName: "xmark", accessibilityDescription: String(localized: "Failed"))
            stateIcon.contentTintColor = RXNativeColor.danger
        }
    }
}
