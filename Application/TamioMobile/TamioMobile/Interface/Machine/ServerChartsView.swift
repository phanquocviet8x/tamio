//
//  ServerChartsView.swift
//  TamioMobile
//
//  Pure UIKit + CoreGraphics 6-chart real-time telemetry tab inside ServerDetailView:
//  CPU, Memory / Swap, Disk, Processes, Upload / Download, and TCP / UDP.
//  Eliminates per-tick SwiftUI `Charts` mark diffing on iPhone and iPad.
//

import Combine
import MachineStatus
import MachineStatusView
import SwiftUI
import TamioDesign
import TamioModule
import UIKit

// MARK: - Telemetry History Store

@MainActor
final class MobileTelemetryChartsStore: ObservableObject {
    private static let maxCachedMachines = 10
    private static var cache: [RDMachine.ID: MobileTelemetryChartsStore] = [:]
    private static var accessOrder: [RDMachine.ID] = []
    private static var memoryObserver: NSObjectProtocol?

    static func of(_ id: RDMachine.ID) -> MobileTelemetryChartsStore {
        installMemoryObserverIfNeeded()
        if let existing = cache[id] {
            touch(id)
            return existing
        }
        let created = MobileTelemetryChartsStore()
        cache[id] = created
        touch(id)
        evictIfNeeded()
        return created
    }

    private static func touch(_ id: RDMachine.ID) {
        if let idx = accessOrder.firstIndex(of: id) {
            accessOrder.remove(at: idx)
        }
        accessOrder.append(id)
    }

    private static func evictIfNeeded() {
        while accessOrder.count > maxCachedMachines {
            let oldest = accessOrder.removeFirst()
            cache.removeValue(forKey: oldest)
        }
    }

    private static func installMemoryObserverIfNeeded() {
        guard memoryObserver == nil else { return }
        memoryObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification,
            object: nil,
            queue: .main
        ) { _ in
            Task { @MainActor in
                cache.removeAll()
                accessOrder.removeAll()
            }
        }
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

        if samples.isEmpty, !history.cpu.isEmpty {
            let count = history.cpu.count
            let fallbackInterval = Double(max(1, session.refreshInterval))
            let anchor = session.lastUpdate ?? Date()
            var seeded: [Sample] = []
            seeded.reserveCapacity(count)

            for index in 0 ..< count {
                let ts: Date = if index < history.timestamps.count {
                    history.timestamps[index]
                } else {
                    anchor.addingTimeInterval(Double(index - (count - 1)) * fallbackInterval)
                }
                seeded.append(Sample(
                    id: allocateSampleID(),
                    timestamp: ts,
                    cpu: history.cpu[index],
                    memory: index < history.memory.count ? history.memory[index] : 0,
                    swap: index < history.swap.count ? history.swap[index] : session.status.swapUsedPercent,
                    disk: index < history.disk.count ? history.disk[index] : session.status.primaryDiskUsedPercent,
                    processes: index < history.processes.count ? history.processes[index] : Double(session.status.system.totalProcs),
                    upload: index < history.transmit.count ? history.transmit[index] : 0,
                    download: index < history.receive.count ? history.receive[index] : 0
                ))
            }
            samples = Array(seeded.suffix(Self.capacity))
            lastSyncedDate = session.lastUpdate ?? seeded.last?.timestamp
            return
        }

        guard let updatedAt = session.lastUpdate else { return }
        if let lastSyncedDate, updatedAt <= lastSyncedDate { return }
        lastSyncedDate = updatedAt

        let status = session.status
        guard status.hasData else { return }
        samples.append(Sample(
            id: allocateSampleID(),
            timestamp: updatedAt,
            cpu: Double(status.processor.summary.sumUsed),
            memory: status.memoryUsedPercent,
            swap: status.swapUsedPercent,
            disk: status.primaryDiskUsedPercent,
            processes: Double(status.system.totalProcs),
            upload: Double(status.physicalTransmitPerSecond),
            download: Double(status.physicalReceivePerSecond)
        ))
        if samples.count > Self.capacity {
            samples.removeFirst(samples.count - Self.capacity)
        }
    }

    func pollSockets(_ session: MonitorSession) async {
        guard !isPaused, !pollingSockets, session.phase == .connected else { return }
        pollingSockets = true
        defer { pollingSockets = false }

        let command = """
        if [ "$(uname -s)" = Darwin ]; then \
        printf 'tcp %s\\nudp %s\\n' "$(netstat -an -p tcp 2>/dev/null | grep -c '^tcp')" "$(netstat -an -p udp 2>/dev/null | grep -c '^udp')"; \
        else \
        awk '/^TCP:/ {t+=$3} /^TCP6:/ {t+=$3} /^UDP:/ {u+=$3} /^UDP6:/ {u+=$3} END {printf "tcp %d\\nudp %d\\n", t+0, u+0}' /proc/net/sockstat /proc/net/sockstat6 2>/dev/null; \
        fi
        """
        guard let output = await session.run(command, timeout: 10) else { return }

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

// MARK: - CoreGraphics Chart Canvas & Card

private struct MobileChartSeriesData {
    let label: String
    let color: UIColor
    let points: [(timestamp: Date, value: Double)]
    let fillsArea: Bool
}

private enum MobileChartYMode {
    case percentage
    case count(floor: Double)
    case byteRate
}

private final class MobileTelemetryCanvasView: UIView {
    var onScrubDate: ((Date?) -> Void)?

    private var series: [MobileChartSeriesData] = []
    private var yMode: MobileChartYMode = .percentage
    private var emptyHint: String?
    private var scrubbedDate: Date?

    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = false
        backgroundColor = .clear
        let pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
        addGestureRecognizer(pan)
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: Self, _) in
            view.setNeedsDisplay()
        }
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    func update(series: [MobileChartSeriesData], yMode: MobileChartYMode, emptyHint: String?) {
        self.series = series
        self.yMode = yMode
        self.emptyHint = emptyHint
        setNeedsDisplay()
    }

    private func formatYAxis(_ val: Double) -> String {
        switch yMode {
        case .percentage: "\(Int(val.rounded()))%"
        case .count: "\(Int(val.rounded()))"
        case .byteRate: ShortBytes.string(val)
        }
    }

    private func computeYMax(allPoints: [(timestamp: Date, value: Double)]) -> Double {
        switch yMode {
        case .percentage: 100
        case let .count(floor):
            max(floor, ceil((allPoints.map(\.value).max() ?? 0) * 1.2 / 10) * 10)
        case .byteRate:
            max(1024, (allPoints.map(\.value).max() ?? 0) * 1.25)
        }
    }

    private func plotRect(leftMargin: CGFloat = 46) -> CGRect {
        CGRect(x: leftMargin, y: 10, width: max(1, bounds.width - leftMargin - 8), height: max(1, bounds.height - 20))
    }

    @objc private func handlePan(_ gesture: UIPanGestureRecognizer) {
        let all = series.flatMap(\.points)
        guard let first = all.map(\.timestamp).min(), let last = all.map(\.timestamp).max() else { return }
        switch gesture.state {
        case .began, .changed:
            let yMax = computeYMax(allPoints: all)
            let tickAttrs: [NSAttributedString.Key: Any] = [.font: UIFont.monospacedDigitSystemFont(ofSize: 9.5, weight: .regular)]
            let maxW = [0.0, 0.5, 1.0].map { (formatYAxis(yMax * $0) as NSString).size(withAttributes: tickAttrs).width }.max() ?? 34
            let plot = plotRect(leftMargin: max(42, ceil(maxW) + 8))
            let frac = max(0, min(1, Double((gesture.location(in: self).x - plot.minX) / plot.width)))
            let date = first.addingTimeInterval(max(0.001, last.timeIntervalSince(first)) * frac)
            scrubbedDate = date
            onScrubDate?(date)
            setNeedsDisplay()
        default:
            scrubbedDate = nil
            onScrubDate?(nil)
            setNeedsDisplay()
        }
    }

    override func draw(_: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext(), bounds.width > 60, bounds.height > 40 else { return }
        let allPoints = series.flatMap(\.points)

        if allPoints.isEmpty {
            let text = (emptyHint ?? String(localized: "Waiting for samples…")) as NSString
            let attrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.preferredFont(forTextStyle: .caption1),
                .foregroundColor: UIColor.secondaryLabel,
            ]
            let sz = text.size(withAttributes: attrs)
            text.draw(at: CGPoint(x: (bounds.width - sz.width) * 0.5, y: (bounds.height - sz.height) * 0.5), withAttributes: attrs)
            return
        }

        let yMax = computeYMax(allPoints: allPoints)
        let tickAttrs: [NSAttributedString.Key: Any] = [
            .font: UIFont.monospacedDigitSystemFont(ofSize: 9.5, weight: .regular),
            .foregroundColor: UIColor.tertiaryLabel.resolvedColor(with: traitCollection),
        ]
        let tickLabels = [0.0, 0.5, 1.0].map { formatYAxis(yMax * $0) }
        let maxTickWidth = tickLabels.map { ($0 as NSString).size(withAttributes: tickAttrs).width }.max() ?? 34
        let plot = plotRect(leftMargin: max(42, ceil(maxTickWidth) + 8))

        for (i, tick) in [0.0, 0.5, 1.0].enumerated() {
            let y = plot.maxY - CGFloat(tick) * plot.height
            ctx.saveGState()
            ctx.setStrokeColor(UIColor.separator.withAlphaComponent(0.35).resolvedColor(with: traitCollection).cgColor)
            ctx.setLineWidth(0.5)
            ctx.setLineDash(phase: 0, lengths: [3, 4])
            ctx.move(to: CGPoint(x: plot.minX, y: y))
            ctx.addLine(to: CGPoint(x: plot.maxX, y: y))
            ctx.strokePath()
            ctx.restoreGState()

            let label = tickLabels[i] as NSString
            let sz = label.size(withAttributes: tickAttrs)
            label.draw(at: CGPoint(x: max(0, plot.minX - sz.width - 6), y: y - sz.height * 0.5), withAttributes: tickAttrs)
        }

        let firstTime = allPoints.map(\.timestamp).min()!
        let lastTime = allPoints.map(\.timestamp).max()!
        let rawSpan = lastTime.timeIntervalSince(firstTime)
        let distributeByIndex = rawSpan < 0.5
        let span = max(1.0, rawSpan)

        for line in series where !line.points.isEmpty {
            let resolved = line.color.resolvedColor(with: traitCollection)
            let path = CGMutablePath()
            let area = CGMutablePath()
            var last = CGPoint.zero
            for (idx, pt) in line.points.enumerated() {
                let tx: Double = if line.points.count == 1 {
                    1.0
                } else if distributeByIndex {
                    Double(idx) / Double(max(1, line.points.count - 1))
                } else {
                    max(0, min(1, pt.timestamp.timeIntervalSince(firstTime) / span))
                }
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

            if line.points.count >= 2 {
                if line.fillsArea {
                    ctx.saveGState()
                    ctx.addPath(area)
                    ctx.clip()
                    if let grad = CGGradient(
                        colorsSpace: CGColorSpaceCreateDeviceRGB(),
                        colors: [resolved.withAlphaComponent(0.24).cgColor, resolved.withAlphaComponent(0.01).cgColor] as CFArray,
                        locations: [0, 1]
                    ) {
                        ctx.drawLinearGradient(grad, start: CGPoint(x: 0, y: plot.minY), end: CGPoint(x: 0, y: plot.maxY), options: [])
                    }
                    ctx.restoreGState()
                }
                ctx.addPath(path)
                ctx.setStrokeColor(resolved.cgColor)
                ctx.setLineWidth(2.0)
                ctx.setLineCap(.round)
                ctx.setLineJoin(.round)
                ctx.strokePath()
            } else {
                // Single sample: draw subtle baseline guide so the chart is never blank.
                ctx.saveGState()
                ctx.setStrokeColor(resolved.withAlphaComponent(0.35).cgColor)
                ctx.setLineWidth(1.2)
                ctx.setLineDash(phase: 0, lengths: [3, 3])
                ctx.move(to: CGPoint(x: plot.minX, y: last.y))
                ctx.addLine(to: CGPoint(x: last.x, y: last.y))
                ctx.strokePath()
                ctx.restoreGState()
            }

            // Crisp live trailing endpoint dot with subtle halo.
            ctx.setFillColor(resolved.withAlphaComponent(0.22).cgColor)
            ctx.fillEllipse(in: CGRect(x: last.x - 5.5, y: last.y - 5.5, width: 11, height: 11))
            ctx.setFillColor(resolved.cgColor)
            ctx.fillEllipse(in: CGRect(x: last.x - 2.75, y: last.y - 2.75, width: 5.5, height: 5.5))
        }

        if let scrubbedDate {
            let tx = max(0, min(1, scrubbedDate.timeIntervalSince(firstTime) / span))
            let x = plot.minX + CGFloat(tx) * plot.width
            ctx.saveGState()
            ctx.setStrokeColor(UIColor.secondaryLabel.withAlphaComponent(0.55).resolvedColor(with: traitCollection).cgColor)
            ctx.setLineWidth(1.0)
            ctx.setLineDash(phase: 0, lengths: [3, 3])
            ctx.move(to: CGPoint(x: x, y: plot.minY))
            ctx.addLine(to: CGPoint(x: x, y: plot.maxY))
            ctx.strokePath()
            ctx.restoreGState()
        }
    }
}

private final class MobileTelemetryChartCardView: UIView {
    private let titleLabel = UILabel()
    private let unitLabel = UILabel()
    private let canvas = MobileTelemetryCanvasView()
    private let legendStack = UIStackView()

    private var latestSeries: [MobileChartSeriesData] = []
    private var legendItems: [(dot: UIView, label: UILabel, seriesLabel: String)] = []
    private var formatter: (Double) -> String
    private var defaultUnit: String

    init(title: String, unit: String, formatter: @escaping (Double) -> String) {
        defaultUnit = String(localized: "Unit: \(unit)")
        self.formatter = formatter
        super.init(frame: .zero)

        backgroundColor = .secondarySystemGroupedBackground
        layer.cornerRadius = 16
        layer.cornerCurve = .continuous
        layer.borderWidth = 0.5
        layer.borderColor = UIColor.separator.withAlphaComponent(0.4).resolvedColor(with: traitCollection).cgColor
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: Self, _) in
            view.layer.borderColor = UIColor.separator.withAlphaComponent(0.4).resolvedColor(with: view.traitCollection).cgColor
        }

        titleLabel.text = title
        titleLabel.font = .preferredFont(forTextStyle: .subheadline).withWeight(.semibold)

        unitLabel.text = defaultUnit
        unitLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        unitLabel.textColor = .secondaryLabel

        let header = UIStackView(arrangedSubviews: [titleLabel, UIView(), unitLabel])
        header.alignment = .center

        canvas.translatesAutoresizingMaskIntoConstraints = false
        canvas.heightAnchor.constraint(equalToConstant: 146).isActive = true
        canvas.onScrubDate = { [weak self] date in
            self?.updateLegend(scrubDate: date)
        }

        legendStack.axis = .horizontal
        legendStack.spacing = 12
        legendStack.alignment = .center

        let stack = UIStackView(arrangedSubviews: [header, canvas, legendStack])
        stack.axis = .vertical
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)

        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 13),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -13),
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 12),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -12),
        ])
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    func update(series: [MobileChartSeriesData], yMode: MobileChartYMode, emptyHint: String? = nil) {
        latestSeries = series
        canvas.update(series: series, yMode: yMode, emptyHint: emptyHint)
        updateLegend(scrubDate: nil)
    }

    private func updateLegend(scrubDate: Date?) {
        if let scrubDate, let ref = latestSeries.first(where: { !$0.points.isEmpty }),
           let nearest = ref.points.min(by: { abs($0.timestamp.timeIntervalSince(scrubDate)) < abs($1.timestamp.timeIntervalSince(scrubDate)) })
        {
            unitLabel.text = nearest.timestamp.formatted(date: .omitted, time: .standard)
            unitLabel.textColor = .tintColor
        } else {
            unitLabel.text = defaultUnit
            unitLabel.textColor = .secondaryLabel
        }

        let needsRebuild = legendItems.count != latestSeries.count
            || zip(legendItems, latestSeries).contains { $0.seriesLabel != $1.label }
        if needsRebuild {
            legendStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
            legendItems.removeAll()
            for line in latestSeries {
                let dot = UIView()
                dot.layer.cornerRadius = 3.5
                dot.translatesAutoresizingMaskIntoConstraints = false
                NSLayoutConstraint.activate([dot.widthAnchor.constraint(equalToConstant: 7), dot.heightAnchor.constraint(equalToConstant: 7)])

                let lbl = UILabel()
                lbl.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
                lbl.textColor = .secondaryLabel

                let item = UIStackView(arrangedSubviews: [dot, lbl])
                item.spacing = 5
                item.alignment = .center
                legendStack.addArrangedSubview(item)
                legendItems.append((dot: dot, label: lbl, seriesLabel: line.label))
            }
            legendStack.addArrangedSubview(UIView())
        }
        for (idx, line) in latestSeries.enumerated() {
            let val: Double? = if let scrubDate {
                line.points.min(by: { abs($0.timestamp.timeIntervalSince(scrubDate)) < abs($1.timestamp.timeIntervalSince(scrubDate)) })?.value
            } else {
                line.points.last?.value
            }
            legendItems[idx].dot.backgroundColor = line.color
            legendItems[idx].label.rxSetNumericText(val.map { "\(line.label) \(formatter($0))" } ?? line.label)
        }
    }
}

// MARK: - Main UIKit Charts View Controller

@MainActor
final class MobileChartsViewController: UIViewController {
    private var session: MonitorSession
    private var machineID: RDMachine.ID
    private var model: MobileTelemetryChartsStore
    private var cancellables = Set<AnyCancellable>()
    private var socketTask: Task<Void, Never>?
    private var lastColumns = 0

    private let scrollView = UIScrollView()
    private let rootStack = UIStackView()
    private let gridStack = UIStackView()
    private let dotView = UIView()
    private let statusLabel = UILabel()
    private let pauseButton = UIButton(type: .system)

    private let cpuCard = MobileTelemetryChartCardView(title: String(localized: "CPU"), unit: "%") { String(format: "%.1f%%", $0) }
    private let memCard = MobileTelemetryChartCardView(title: String(localized: "Memory / Swap"), unit: "%") { String(format: "%.1f%%", $0) }
    private let diskCard = MobileTelemetryChartCardView(title: String(localized: "Disk"), unit: "%") { String(format: "%.0f%%", $0) }
    private let procCard = MobileTelemetryChartCardView(title: String(localized: "Processes"), unit: String(localized: "Count")) { "\(Int($0.rounded()))" }
    private let netCard = MobileTelemetryChartCardView(title: String(localized: "Upload / Download"), unit: "B/s") { "\(ShortBytes.string($0))/s" }
    private let sockCard = MobileTelemetryChartCardView(title: String(localized: "TCP / UDP"), unit: String(localized: "Count")) { "\(Int($0.rounded()))" }

    private var allCards: [MobileTelemetryChartCardView] {
        [cpuCard, memCard, diskCard, procCard, netCard, sockCard]
    }

    init(session: MonitorSession, machineID: RDMachine.ID) {
        self.session = session
        self.machineID = machineID
        model = MobileTelemetryChartsStore.of(machineID)
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    func update(session next: MonitorSession, machineID nextID: RDMachine.ID) {
        guard next.id != session.id || nextID != machineID else { return }
        session = next
        machineID = nextID
        model = MobileTelemetryChartsStore.of(nextID)
        rebind()
        restartSocketPolling()
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        scrollView.applySoftTopEdgeEffect()
        view.backgroundColor = .systemGroupedBackground
        setupUI()
        rebind()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        model.sync(from: session)
        render()
        restartSocketPolling()
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        socketTask?.cancel()
        socketTask = nil
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let cols = columnCount(for: view.bounds.width)
        if cols != lastColumns {
            rebuildGrid(columns: cols)
        }
    }

    private func setupUI() {
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scrollView)
        NSLayoutConstraint.activate([
            scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scrollView.topAnchor.constraint(equalTo: view.topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])

        dotView.layer.cornerRadius = 3.5
        dotView.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([dotView.widthAnchor.constraint(equalToConstant: 7), dotView.heightAnchor.constraint(equalToConstant: 7)])

        statusLabel.font = .preferredFont(forTextStyle: .caption1).withWeight(.semibold)
        pauseButton.titleLabel?.font = .preferredFont(forTextStyle: .caption1).withWeight(.semibold)
        pauseButton.addTarget(self, action: #selector(onTogglePause), for: .touchUpInside)

        let statusBar = UIStackView(arrangedSubviews: [dotView, statusLabel, UIView(), pauseButton])
        statusBar.alignment = .center
        statusBar.spacing = 8

        gridStack.axis = .vertical
        gridStack.spacing = 12

        rootStack.axis = .vertical
        rootStack.spacing = 12
        rootStack.translatesAutoresizingMaskIntoConstraints = false
        rootStack.addArrangedSubview(statusBar)
        rootStack.addArrangedSubview(gridStack)
        scrollView.addSubview(rootStack)

        NSLayoutConstraint.activate([
            rootStack.leadingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.leadingAnchor, constant: 14),
            rootStack.trailingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.trailingAnchor, constant: -14),
            rootStack.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor, constant: 12),
            rootStack.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor, constant: -28),
            rootStack.widthAnchor.constraint(equalTo: scrollView.frameLayoutGuide.widthAnchor, constant: -28),
        ])
        rebuildGrid(columns: 1)
    }

    private func columnCount(for width: CGFloat) -> Int {
        if width >= 960 { return 3 }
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
            let row = UIStackView()
            row.axis = .horizontal
            row.distribution = .fillEqually
            row.spacing = 12
            for c in 0 ..< columns {
                row.addArrangedSubview(idx + c < cards.count ? cards[idx + c] : UIView())
            }
            gridStack.addArrangedSubview(row)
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
            .sink { [weak self] _ in self?.render() }
            .store(in: &cancellables)
        model.$socketSamples
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.render() }
            .store(in: &cancellables)
        model.$isPaused
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.render() }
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
        let active = !model.isPaused && session.phase == .connected
        dotView.backgroundColor = active ? .systemGreen : .systemOrange
        dotView.layer.removeAnimation(forKey: "livePulse")
        if active, !UIAccessibility.isReduceMotionEnabled {
            let pulse = CABasicAnimation(keyPath: "opacity")
            pulse.fromValue = 1.0
            pulse.toValue = 0.35
            pulse.duration = 0.9
            pulse.autoreverses = true
            pulse.repeatCount = .infinity
            dotView.layer.add(pulse, forKey: "livePulse")
        }
        let stateStr = model.isPaused ? String(localized: "Paused") : String(localized: "Live")
        statusLabel.text = model.samples.isEmpty
            ? "\(stateStr) · \(session.refreshInterval)s"
            : "\(stateStr) · \(String(localized: "\(model.samples.count) samples")) · \(session.refreshInterval)s"
        pauseButton.setTitle(model.isPaused ? String(localized: "Resume") : String(localized: "Pause"), for: .normal)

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

private extension UIFont {
    func withWeight(_ weight: UIFont.Weight) -> UIFont {
        let desc = fontDescriptor.addingAttributes([.traits: [UIFontDescriptor.TraitKey.weight: weight]])
        return UIFont(descriptor: desc, size: pointSize)
    }
}
