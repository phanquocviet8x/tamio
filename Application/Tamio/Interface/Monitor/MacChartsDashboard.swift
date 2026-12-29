//
//  MacChartsDashboard.swift
//  Tamio (macOS)
//
//  Pure AppKit CoreGraphics 6-chart real-time telemetry dashboard inside MonitorPage:
//  CPU, Memory / Swap, Disk, Processes, Upload / Download, and TCP / UDP.
//  Replaces 6 live SwiftUI `Charts` views to eliminate per-tick mark diffing overhead.
//

import AppKit
import Combine
import MachineStatus
import MachineStatusView
import SwiftUI
import TamioDesign
import TamioModule

@MainActor
final class MacTelemetryChartsStore: ObservableObject {
    private static var cache: [RDMachine.ID: MacTelemetryChartsStore] = [:]

    static func of(_ id: RDMachine.ID) -> MacTelemetryChartsStore {
        if let existing = cache[id] { return existing }
        let created = MacTelemetryChartsStore()
        cache[id] = created
        return created
    }

    struct Sample: Identifiable, Equatable {
        let id: Int
        let timestamp: Date
        let cpu: Double
        let memory: Double
        let swap: Double
        let disk: Double
        let processes: Double
        let upload: Double
        let download: Double
    }

    struct SocketSample: Identifiable, Equatable {
        let id: Int
        let timestamp: Date
        let tcp: Double
        let udp: Double
    }

    static let capacity = 60

    @Published private(set) var samples: [Sample] = []
    @Published private(set) var socketSamples: [SocketSample] = []
    @Published private(set) var socketProbed = false
    @Published var isPaused = false

    private var nextSampleID = 1
    private var nextSocketID = 1
    private var lastSyncedDate: Date?
    private var pollingSockets = false

    func sync(from session: MonitorSession) {
        guard !isPaused else { return }
        let history = session.history
        guard let updatedAt = session.lastUpdate else { return }
        let cutoff = lastSyncedDate ?? .distantPast
        guard updatedAt > cutoff else { return }

        var next = samples
        for (index, timestamp) in history.timestamps.enumerated() where timestamp > cutoff {
            next.append(Sample(
                id: allocateSampleID(),
                timestamp: timestamp,
                cpu: history.cpu[index],
                memory: history.memory[index],
                swap: history.swap[index],
                disk: history.disk[index],
                processes: history.processes[index],
                upload: history.physicalTransmit[index],
                download: history.physicalReceive[index]
            ))
        }
        samples = Array(next.suffix(Self.capacity))
        lastSyncedDate = updatedAt
    }

    func pollSockets(_ session: MonitorSession) async {
        guard !Task.isCancelled, !isPaused, !pollingSockets, session.phase == .connected else { return }
        pollingSockets = true
        defer { pollingSockets = false }

        let command = """
        if [ "$(uname -s)" = Darwin ]; then \
        printf 'tcp %s\\nudp %s\\n' "$(netstat -an -p tcp 2>/dev/null | grep -c '^tcp')" "$(netstat -an -p udp 2>/dev/null | grep -c '^udp')"; \
        else \
        awk '/^TCP:/ {t+=$3} /^TCP6:/ {t+=$3} /^UDP:/ {u+=$3} /^UDP6:/ {u+=$3} END {printf "tcp %d\\nudp %d\\n", t+0, u+0}' /proc/net/sockstat /proc/net/sockstat6 2>/dev/null; \
        fi
        """
        guard let output = await session.run(command, timeout: 10), !Task.isCancelled else { return }

        var tcp: Double?
        var udp: Double?
        for line in output.split(separator: "\n") {
            let parts = line.split(whereSeparator: \.isWhitespace)
            guard parts.count >= 2, let value = Double(parts[1]) else { continue }
            if parts[0] == "tcp" { tcp = value }
            if parts[0] == "udp" { udp = value }
        }
        guard let tcp, let udp else { return }

        socketProbed = true
        guard !isPaused else { return }
        socketSamples.append(SocketSample(id: allocateSocketID(), timestamp: Date(), tcp: tcp, udp: udp))
        if socketSamples.count > Self.capacity {
            socketSamples.removeFirst(socketSamples.count - Self.capacity)
        }
    }

    private func allocateSampleID() -> Int { defer { nextSampleID += 1 }; return nextSampleID }
    private func allocateSocketID() -> Int { defer { nextSocketID += 1 }; return nextSocketID }
}

// MARK: - Thin Bridge

struct MacChartsDashboard: View {
    let session: MonitorSession

    var body: some View {
        MacChartsBridge(session: session)
            .frame(minHeight: 460)
    }
}

private struct MacChartsBridge: NSViewControllerRepresentable {
    let session: MonitorSession

    func makeNSViewController(context _: Context) -> MacChartsViewController {
        MacChartsViewController(session: session)
    }

    func updateNSViewController(_ vc: MacChartsViewController, context _: Context) {
        vc.updateSession(session)
    }
}

// MARK: - CoreGraphics Chart Canvas

private struct ChartSeriesData {
    let label: String
    let color: NSColor
    let points: [(timestamp: Date, value: Double)]
    let fillsArea: Bool
}

private enum ChartYMode {
    case percentage
    case count(floor: Double)
    case byteRate
}

@MainActor
private final class TelemetryChartCanvasView: NSView {
    var onHoverDate: ((Date?) -> Void)?

    private var series: [ChartSeriesData] = []
    private var yMode: ChartYMode = .percentage
    private var emptyHint: String?
    private var hoveredDate: Date?
    private var trackingArea: NSTrackingArea?

    override var isFlipped: Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    func update(series: [ChartSeriesData], yMode: ChartYMode, emptyHint: String?) {
        self.series = series
        self.yMode = yMode
        self.emptyHint = emptyHint
        needsDisplay = true
    }

    private var plotRect: CGRect {
        CGRect(x: 48, y: 8, width: max(1, bounds.width - 56), height: max(1, bounds.height - 16))
    }

    override func mouseMoved(with event: NSEvent) {
        let all = series.flatMap(\.points)
        guard let first = all.map(\.timestamp).min(), let last = all.map(\.timestamp).max() else { return }
        let pt = convert(event.locationInWindow, from: nil)
        let plot = plotRect
        guard plot.contains(pt) else {
            hoveredDate = nil
            onHoverDate?(nil)
            needsDisplay = true
            return
        }
        let span = max(0.001, last.timeIntervalSince(first))
        let frac = max(0, min(1, Double((pt.x - plot.minX) / plot.width)))
        let date = first.addingTimeInterval(span * frac)
        hoveredDate = date
        onHoverDate?(date)
        needsDisplay = true
    }

    override func mouseExited(with _: NSEvent) {
        hoveredDate = nil
        onHoverDate?(nil)
        needsDisplay = true
    }

    override func draw(_: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext, bounds.width > 60, bounds.height > 40 else { return }
        let plot = plotRect
        let allPoints = series.flatMap(\.points)

        if allPoints.isEmpty {
            let text = (emptyHint ?? String(localized: "Waiting for samples…")) as NSString
            let attrs: [NSAttributedString.Key: Any] = [
                .font: RXNativeFont.caption,
                .foregroundColor: RXNativeColor.inkSecondary,
            ]
            let sz = text.size(withAttributes: attrs)
            text.draw(at: NSPoint(x: (bounds.width - sz.width) * 0.5, y: (bounds.height - sz.height) * 0.5), withAttributes: attrs)
            return
        }

        let yMax: Double = switch yMode {
        case .percentage: 100
        case let .count(floor):
            max(floor, ceil((allPoints.map(\.value).max() ?? 0) * 1.2 / 10) * 10)
        case .byteRate:
            max(1024, (allPoints.map(\.value).max() ?? 0) * 1.25)
        }

        let tickAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 9.5, weight: .regular),
            .foregroundColor: RXNativeColor.inkTertiary,
        ]
        for tick in [0.0, 0.5, 1.0] {
            let y = plot.maxY - CGFloat(tick) * plot.height
            ctx.saveGState()
            ctx.setStrokeColor(RXNativeColor.hairline.withAlphaComponent(0.55).cgColor)
            ctx.setLineWidth(0.6)
            ctx.setLineDash(phase: 0, lengths: [3, 4])
            ctx.move(to: CGPoint(x: plot.minX, y: y))
            ctx.addLine(to: CGPoint(x: plot.maxX, y: y))
            ctx.strokePath()
            ctx.restoreGState()

            let val = yMax * tick
            let label: String = switch yMode {
            case .percentage: "\(Int(val.rounded()))%"
            case .count: "\(Int(val.rounded()))"
            case .byteRate: ShortBytes.string(val)
            }
            let sz = (label as NSString).size(withAttributes: tickAttrs)
            (label as NSString).draw(at: NSPoint(x: max(0, plot.minX - sz.width - 5), y: y - sz.height * 0.5), withAttributes: tickAttrs)
        }

        let firstTime = allPoints.map(\.timestamp).min()!
        let lastTime = allPoints.map(\.timestamp).max()!
        let span = max(1.0, lastTime.timeIntervalSince(firstTime))

        for line in series where !line.points.isEmpty {
            let path = CGMutablePath()
            let area = CGMutablePath()
            var last = CGPoint.zero
            for (idx, pt) in line.points.enumerated() {
                let tx = pt.timestamp.timeIntervalSince(firstTime) / span
                let ty = max(0, min(1, pt.value / yMax))
                let p = CGPoint(x: plot.minX + CGFloat(tx) * plot.width, y: plot.maxY - CGFloat(ty) * plot.height)
                if idx == 0 {
                    path.move(to: p)
                    area.move(to: CGPoint(x: p.x, y: plot.maxY))
                    area.addLine(to: p)
                } else {
                    path.addLine(to: p)
                    area.addLine(to: p)
                }
                last = p
            }
            area.addLine(to: CGPoint(x: last.x, y: plot.maxY))
            area.closeSubpath()

            if line.fillsArea, line.points.count >= 2 {
                ctx.saveGState()
                ctx.addPath(area)
                ctx.clip()
                if let grad = CGGradient(
                    colorsSpace: CGColorSpaceCreateDeviceRGB(),
                    colors: [
                        line.color.withAlphaComponent(0.22).cgColor,
                        line.color.withAlphaComponent(0.01).cgColor,
                    ] as CFArray,
                    locations: [0, 1]
                ) {
                    ctx.drawLinearGradient(grad, start: CGPoint(x: 0, y: plot.minY), end: CGPoint(x: 0, y: plot.maxY), options: [])
                }
                ctx.restoreGState()
            }

            ctx.addPath(path)
            ctx.setStrokeColor(line.color.cgColor)
            ctx.setLineWidth(1.9)
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)
            ctx.strokePath()
        }

        if let hoveredDate {
            let tx = max(0, min(1, hoveredDate.timeIntervalSince(firstTime) / span))
            let x = plot.minX + CGFloat(tx) * plot.width
            ctx.saveGState()
            ctx.setStrokeColor(NSColor.secondaryLabelColor.withAlphaComponent(0.55).cgColor)
            ctx.setLineWidth(1.0)
            ctx.setLineDash(phase: 0, lengths: [3, 3])
            ctx.move(to: CGPoint(x: x, y: plot.minY))
            ctx.addLine(to: CGPoint(x: x, y: plot.maxY))
            ctx.strokePath()
            ctx.restoreGState()
        }
    }
}

@MainActor
private final class TelemetryChartCardView: RXNativeCardView {
    private let titleLabel = NSTextField(labelWithString: "")
    private let unitLabel = NSTextField(labelWithString: "")
    private let canvas = TelemetryChartCanvasView()
    private let legendStack = NSStackView()

    private var latestSeries: [ChartSeriesData] = []
    private var legendItems: [(dot: NSView, label: NSTextField, seriesLabel: String)] = []
    private var formatter: (Double) -> String = { "\($0)" }
    private var defaultUnit = ""

    init(title: String, unit: String, formatter: @escaping (Double) -> String) {
        defaultUnit = String(localized: "Unit: \(unit)")
        self.formatter = formatter
        super.init(frame: .zero)
        cornerRadius = 16

        titleLabel.stringValue = title
        titleLabel.font = RXNativeFont.bodyStrong
        titleLabel.textColor = RXNativeColor.ink

        unitLabel.stringValue = defaultUnit
        unitLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        unitLabel.textColor = RXNativeColor.inkSecondary

        let header = NSStackView(views: [titleLabel, NSView(), unitLabel])
        header.orientation = .horizontal
        header.alignment = .centerY

        canvas.translatesAutoresizingMaskIntoConstraints = false
        canvas.heightAnchor.constraint(equalToConstant: 150).isActive = true
        canvas.onHoverDate = { [weak self] date in
            self?.updateLegendAndHeader(hoverDate: date)
        }

        legendStack.orientation = .horizontal
        legendStack.spacing = 14
        legendStack.alignment = .centerY

        let stack = NSStackView(views: [header, canvas, legendStack])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)

        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 12),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -12),
            header.widthAnchor.constraint(equalTo: stack.widthAnchor),
            canvas.widthAnchor.constraint(equalTo: stack.widthAnchor),
            legendStack.widthAnchor.constraint(equalTo: stack.widthAnchor),
        ])
    }

    func update(series: [ChartSeriesData], yMode: ChartYMode, emptyHint: String? = nil) {
        latestSeries = series
        canvas.update(series: series, yMode: yMode, emptyHint: emptyHint)
        updateLegendAndHeader(hoverDate: nil)
    }

    private func updateLegendAndHeader(hoverDate: Date?) {
        if let hoverDate, let ref = latestSeries.first(where: { !$0.points.isEmpty }),
           let nearest = ref.points.min(by: { abs($0.timestamp.timeIntervalSince(hoverDate)) < abs($1.timestamp.timeIntervalSince(hoverDate)) })
        {
            unitLabel.stringValue = nearest.timestamp.formatted(date: .omitted, time: .standard)
            unitLabel.textColor = RXNativeColor.accent
        } else {
            unitLabel.stringValue = defaultUnit
            unitLabel.textColor = RXNativeColor.inkSecondary
        }

        let needsRebuild = legendItems.count != latestSeries.count
            || zip(legendItems, latestSeries).contains { $0.seriesLabel != $1.label }
        if needsRebuild {
            legendStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
            legendItems.removeAll()
            for line in latestSeries {
                let dot = NSView()
                dot.wantsLayer = true
                dot.layer?.cornerRadius = 3.5
                dot.translatesAutoresizingMaskIntoConstraints = false
                NSLayoutConstraint.activate([dot.widthAnchor.constraint(equalToConstant: 7), dot.heightAnchor.constraint(equalToConstant: 7)])

                let txt = NSTextField(labelWithString: "")
                txt.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
                txt.textColor = RXNativeColor.inkSecondary

                let item = NSStackView(views: [dot, txt])
                item.orientation = .horizontal
                item.alignment = .centerY
                item.spacing = 5
                legendStack.addArrangedSubview(item)
                legendItems.append((dot: dot, label: txt, seriesLabel: line.label))
            }
            legendStack.addArrangedSubview(NSView())
        }
        for (idx, line) in latestSeries.enumerated() {
            let val: Double? = if let hoverDate {
                line.points.min(by: { abs($0.timestamp.timeIntervalSince(hoverDate)) < abs($1.timestamp.timeIntervalSince(hoverDate)) })?.value
            } else {
                line.points.last?.value
            }
            legendItems[idx].dot.layer?.backgroundColor = line.color.cgColor
            legendItems[idx].label.rxSetNumericText(val.map { "\(line.label)  \(formatter($0))" } ?? line.label)
        }
    }
}

// MARK: - Pure AppKit 6-Chart Dashboard Controller

@MainActor
final class MacChartsViewController: NSViewController {
    private var session: MonitorSession
    private var model: MacTelemetryChartsStore
    private var cancellables = Set<AnyCancellable>()
    private var socketTask: Task<Void, Never>?
    private var lastColumns = 0

    private let dotView = NSView()
    private let statusLabel = NSTextField(labelWithString: "")
    private let pauseButton = RXNativeButton(title: "", style: .secondary, size: .small)
    private let gridStack = NSStackView()

    private let cpuCard = TelemetryChartCardView(title: String(localized: "CPU"), unit: "%") { String(format: "%.1f%%", $0) }
    private let memCard = TelemetryChartCardView(title: String(localized: "Memory / Swap"), unit: "%") { String(format: "%.1f%%", $0) }
    private let diskCard = TelemetryChartCardView(title: String(localized: "Disk"), unit: "%") { String(format: "%.0f%%", $0) }
    private let procCard = TelemetryChartCardView(title: String(localized: "Processes"), unit: String(localized: "Count")) { "\(Int($0.rounded()))" }
    private let netCard = TelemetryChartCardView(title: String(localized: "Upload / Download"), unit: "B/s") { "\(ShortBytes.string($0))/s" }
    private let sockCard = TelemetryChartCardView(title: String(localized: "TCP / UDP"), unit: String(localized: "Count")) { "\(Int($0.rounded()))" }

    private var allCards: [TelemetryChartCardView] {
        [cpuCard, memCard, diskCard, procCard, netCard, sockCard]
    }

    init(session: MonitorSession) {
        self.session = session
        model = MacTelemetryChartsStore.of(session.machine.id)
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    func updateSession(_ next: MonitorSession) {
        guard next.id != session.id else { return }
        session = next
        model = MacTelemetryChartsStore.of(session.machine.id)
        rebind()
        restartSocketPolling()
    }

    override func loadView() {
        view = NSView()
        setupUI()
        rebind()
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        model.sync(from: session)
        render()
        restartSocketPolling()
    }

    override func viewDidDisappear() {
        super.viewDidDisappear()
        socketTask?.cancel()
        socketTask = nil
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        let cols = columnCount(for: view.bounds.width)
        if cols != lastColumns {
            rebuildGrid(columns: cols)
        }
    }

    private func setupUI() {
        dotView.wantsLayer = true
        dotView.layer?.cornerRadius = 3.5
        dotView.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([dotView.widthAnchor.constraint(equalToConstant: 7), dotView.heightAnchor.constraint(equalToConstant: 7)])

        statusLabel.font = RXNativeFont.bodyStrong
        statusLabel.textColor = RXNativeColor.ink

        pauseButton.target = self
        pauseButton.action = #selector(onTogglePause)

        let topBar = NSStackView(views: [dotView, statusLabel, NSView(), pauseButton])
        topBar.orientation = .horizontal
        topBar.alignment = .centerY
        topBar.spacing = 8
        topBar.translatesAutoresizingMaskIntoConstraints = false

        gridStack.orientation = .vertical
        gridStack.alignment = .leading
        gridStack.spacing = 12
        gridStack.translatesAutoresizingMaskIntoConstraints = false

        view.addSubview(topBar)
        view.addSubview(gridStack)

        NSLayoutConstraint.activate([
            topBar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            topBar.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            topBar.topAnchor.constraint(equalTo: view.topAnchor),

            gridStack.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            gridStack.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            gridStack.topAnchor.constraint(equalTo: topBar.bottomAnchor, constant: 12),
            gridStack.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        rebuildGrid(columns: 2)
    }

    private func columnCount(for width: CGFloat) -> Int {
        if width >= 1020 { return 3 }
        if width >= 620 { return 2 }
        return 1
    }

    private func rebuildGrid(columns: Int) {
        lastColumns = columns
        let cards = allCards
        for card in cards { card.removeFromSuperview() }
        gridStack.arrangedSubviews.forEach { $0.removeFromSuperview() }

        var idx = 0
        while idx < cards.count {
            let row = NSStackView()
            row.orientation = .horizontal
            row.distribution = .fillEqually
            row.alignment = .top
            row.spacing = 12
            row.translatesAutoresizingMaskIntoConstraints = false
            for c in 0 ..< columns {
                if idx + c < cards.count {
                    row.addArrangedSubview(cards[idx + c])
                } else {
                    row.addArrangedSubview(NSView())
                }
            }
            gridStack.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: gridStack.widthAnchor).isActive = true
            idx += columns
        }
    }

    private func rebind() {
        cancellables.removeAll()
        session.$lastUpdate
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                guard let self else { return }
                self.model.sync(from: self.session)
            }
            .store(in: &cancellables)
        model.$samples
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.renderSystemCards() }
            .store(in: &cancellables)
        model.$socketSamples
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.renderSocketCard() }
            .store(in: &cancellables)
        model.$isPaused
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.renderStatusHeader() }
            .store(in: &cancellables)
    }

    private func restartSocketPolling() {
        socketTask?.cancel()
        socketTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                await self.model.pollSockets(self.session)
                try? await Task.sleep(nanoseconds: UInt64(max(2, self.session.refreshInterval)) * NSEC_PER_SEC)
            }
        }
    }

    private func render() {
        renderStatusHeader()
        renderSystemCards()
        renderSocketCard()
    }

    private func renderStatusHeader() {
        let active = !model.isPaused && session.phase == .connected
        dotView.layer?.backgroundColor = (active ? RXNativeColor.success : RXNativeColor.warning).cgColor
        let stateStr = model.isPaused ? String(localized: "Paused") : String(localized: "Live")
        statusLabel.stringValue = model.samples.isEmpty
            ? "\(stateStr) · \(session.refreshInterval)s"
            : "\(stateStr) · \(String(localized: "\(model.samples.count) samples")) · \(session.refreshInterval)s"
        pauseButton.title = model.isPaused ? String(localized: "Resume") : String(localized: "Pause")
    }

    private func renderSystemCards() {
        renderStatusHeader()
        let s = model.samples
        cpuCard.update(series: [
            .init(label: String(localized: "CPU"), color: .systemOrange, points: s.map { ($0.timestamp, $0.cpu) }, fillsArea: true),
        ], yMode: .percentage)

        memCard.update(series: [
            .init(label: String(localized: "Memory"), color: .systemBlue, points: s.map { ($0.timestamp, $0.memory) }, fillsArea: true),
            .init(label: String(localized: "Swap"), color: .systemIndigo, points: s.map { ($0.timestamp, $0.swap) }, fillsArea: false),
        ], yMode: .percentage)

        diskCard.update(series: [
            .init(label: String(localized: "Disk"), color: .systemPink, points: s.map { ($0.timestamp, $0.disk) }, fillsArea: true),
        ], yMode: .percentage)

        procCard.update(series: [
            .init(label: String(localized: "Processes"), color: .systemTeal, points: s.map { ($0.timestamp, $0.processes) }, fillsArea: true),
        ], yMode: .count(floor: 20))

        netCard.update(series: [
            .init(label: String(localized: "Upload"), color: .systemPurple, points: s.map { ($0.timestamp, $0.upload) }, fillsArea: true),
            .init(label: String(localized: "Download"), color: .systemGreen, points: s.map { ($0.timestamp, $0.download) }, fillsArea: true),
        ], yMode: .byteRate)
    }

    private func renderSocketCard() {
        let sock = model.socketSamples
        sockCard.update(series: [
            .init(label: "TCP", color: .systemCyan, points: sock.map { ($0.timestamp, $0.tcp) }, fillsArea: true),
            .init(label: "UDP", color: .systemBrown, points: sock.map { ($0.timestamp, $0.udp) }, fillsArea: false),
        ], yMode: .count(floor: 20), emptyHint: model.socketProbed ? nil : String(localized: "Sampling sockets…"))
    }

    @objc private func onTogglePause() {
        model.isPaused.toggle()
        if !model.isPaused {
            model.sync(from: session)
        }
    }
}
