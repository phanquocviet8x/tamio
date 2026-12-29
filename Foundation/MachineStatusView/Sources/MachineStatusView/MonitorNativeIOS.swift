//
//  MonitorNativeIOS.swift
//  MachineStatusView
//
//  Pure UIKit implementations of the monitor cards, facts strip, placeholder,
//  and responsive dashboard, with zero `SwiftUI` imports.
//

#if canImport(UIKit)
    import Combine
    import MachineStatus
    import TamioDesign
    import TamioModule
    import UIKit

    // MARK: - Primitives

    private final class IOSMonitorBarView: UIView {
        private var barHeight: CGFloat = 7
        private var provider: (() -> ([MonitorNativeDraw.Segment], UIColor, CGFloat, Bool))?

        override var intrinsicContentSize: CGSize { CGSize(width: UIView.noIntrinsicMetric, height: barHeight) }

        override init(frame: CGRect) {
            super.init(frame: frame)
            isOpaque = false
            backgroundColor = .clear
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) { fatalError() }

        func update(height: CGFloat = 7, _ provider: @escaping () -> ([MonitorNativeDraw.Segment], UIColor, CGFloat, Bool)) {
            if barHeight != height { barHeight = height; invalidateIntrinsicContentSize() }
            self.provider = provider
            setNeedsDisplay()
        }

        override func draw(_: CGRect) {
            guard let ctx = UIGraphicsGetCurrentContext(), let provider else { return }
            let (segs, track, gap, normalize) = provider()
            MonitorNativeDraw.capsuleBar(in: ctx, bounds: bounds, segments: segs, trackColor: track.resolvedColor(with: traitCollection).cgColor, splitGap: gap, normalize: normalize)
        }
    }

    private final class IOSMonitorRingView: UIView {
        private var fraction: Double = 0
        private var ringColor: UIColor = RXNativeColor.accent
        private let label = UILabel()

        override var intrinsicContentSize: CGSize { CGSize(width: 44, height: 44) }

        override init(frame: CGRect) {
            super.init(frame: frame)
            isOpaque = false
            backgroundColor = .clear
            label.font = .monospacedDigitSystemFont(ofSize: 10.5, weight: .semibold)
            label.textColor = RXNativeColor.ink
            label.textAlignment = .center
            label.translatesAutoresizingMaskIntoConstraints = false
            addSubview(label)
            NSLayoutConstraint.activate([
                widthAnchor.constraint(equalToConstant: 44),
                heightAnchor.constraint(equalToConstant: 44),
                label.centerXAnchor.constraint(equalTo: centerXAnchor),
                label.centerYAnchor.constraint(equalTo: centerYAnchor),
            ])
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) { fatalError() }

        func update(percent: Double, color: UIColor) {
            fraction = max(0, min(1, percent / 100))
            ringColor = color
            label.text = "\(Int(percent.rounded()))%"
            setNeedsDisplay()
        }

        override func draw(_: CGRect) {
            guard let ctx = UIGraphicsGetCurrentContext() else { return }
            let track = RXNativeColor.ink.withAlphaComponent(0.10).resolvedColor(with: traitCollection).cgColor
            let color = ringColor.resolvedColor(with: traitCollection).cgColor
            MonitorNativeDraw.ringGauge(in: ctx, bounds: bounds, fraction: fraction, color: color, trackColor: track, lineWidth: 4.5)
        }
    }

    private final class IOSMonitorSparklineView: UIView {
        private var samples: [Double] = []
        private var color: UIColor = RXNativeColor.accent

        override init(frame: CGRect) {
            super.init(frame: frame)
            isOpaque = false
            backgroundColor = .clear
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) { fatalError() }

        func update(samples: [Double], color: UIColor) {
            self.samples = samples
            self.color = color
            setNeedsDisplay()
        }

        override func draw(_: CGRect) {
            guard let ctx = UIGraphicsGetCurrentContext() else { return }
            let c = color.resolvedColor(with: traitCollection)
            MonitorNativeDraw.sparkline(
                in: ctx,
                bounds: bounds,
                samples: samples,
                lineColor: c.cgColor,
                fillTop: c.withAlphaComponent(0.24).cgColor,
                fillBottom: c.withAlphaComponent(0.01).cgColor,
                baselineColor: RXNativeColor.hairline.resolvedColor(with: traitCollection).cgColor,
                hoveredIndex: nil,
                flipped: true
            )
        }
    }

    @MainActor
    private enum IOSMonitorUI {
        static func makeBadge(_ icon: String, tint: UIColor) -> (UIView, UIImageView) {
            let box = UIView()
            box.backgroundColor = tint.withAlphaComponent(0.12)
            box.layer.cornerRadius = 6
            box.layer.cornerCurve = .continuous
            box.translatesAutoresizingMaskIntoConstraints = false
            let iv = UIImageView(image: UIImage(systemName: icon))
            iv.tintColor = tint
            iv.preferredSymbolConfiguration = .init(pointSize: 11, weight: .semibold)
            iv.translatesAutoresizingMaskIntoConstraints = false
            box.addSubview(iv)
            NSLayoutConstraint.activate([
                box.widthAnchor.constraint(equalToConstant: 20),
                box.heightAnchor.constraint(equalToConstant: 20),
                iv.centerXAnchor.constraint(equalTo: box.centerXAnchor),
                iv.centerYAnchor.constraint(equalTo: box.centerYAnchor),
            ])
            return (box, iv)
        }

        static func makeCaps(_ text: String, color: UIColor = RXNativeColor.inkSecondary) -> UILabel {
            let l = UILabel()
            l.text = text.uppercased()
            l.font = .systemFont(ofSize: 11, weight: .semibold)
            l.textColor = color
            return l
        }

        static func makeMetricRow() -> (UIStackView, UILabel, UILabel) {
            let val = UILabel()
            val.font = RXNativeFont.metricXL
            val.textColor = RXNativeColor.ink
            val.text = "—"
            let unit = UILabel()
            unit.font = .systemFont(ofSize: 13, weight: .medium)
            unit.textColor = RXNativeColor.inkSecondary
            let row = UIStackView(arrangedSubviews: [val, unit])
            row.axis = .horizontal; row.alignment = .firstBaseline; row.spacing = 4
            return (row, val, unit)
        }

        static func makeHeader(icon: String, title: String, tint: UIColor, trailing: UIView? = nil) -> (UIStackView, UIView, UIImageView, UILabel) {
            let (box, iv) = makeBadge(icon, tint: tint)
            let caps = makeCaps(title)
            var views: [UIView] = [box, caps, UIView()]
            if let trailing { views.append(trailing) }
            let row = UIStackView(arrangedSubviews: views)
            row.axis = .horizontal; row.alignment = .center; row.spacing = 6
            return (row, box, iv, caps)
        }

        static func pin(_ stack: UIStackView, in view: UIView, pad: CGFloat = RX.Space.s4) {
            stack.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(stack)
            NSLayoutConstraint.activate([
                stack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: pad),
                stack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -pad),
                stack.topAnchor.constraint(equalTo: view.topAnchor, constant: pad),
                stack.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -pad),
            ])
        }
    }

    // MARK: - Base Card

    @MainActor
    open class MonitorCardBaseUIView: UIView {
        private var cancellables = Set<AnyCancellable>()
        public private(set) weak var session: MonitorSession?

        public init(session: MonitorSession) {
            super.init(frame: .zero)
            backgroundColor = .secondarySystemGroupedBackground
            layer.cornerRadius = RX.Radius.card
            layer.cornerCurve = .continuous
            layer.borderWidth = 0.5
            self.session = session
            updateBorder()
            session.$lastUpdate
                .combineLatest(session.$phase)
                .receive(on: RunLoop.main)
                .sink { [weak self] _, _ in self?.refresh() }
                .store(in: &cancellables)
            registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (self: Self, _) in
                self.updateBorder()
                self.refresh()
            }
        }

        @available(*, unavailable)
        public required init?(coder _: NSCoder) { fatalError() }

        private func updateBorder() {
            layer.borderColor = RXNativeColor.hairline.resolvedColor(with: traitCollection).cgColor
        }

        open func refresh() {}
    }

    // MARK: - Cards

    @MainActor
    public final class SystemCardUIView: MonitorCardBaseUIView {
        private var badgeBox = UIView(); private var badgeIcon = UIImageView()
        private let pill = UILabel()
        private var valLbl = UILabel()
        private let bar = IOSMonitorBarView()
        private let s5 = UILabel(); private let s15 = UILabel(); private let sProcs = UILabel()

        override public init(session: MonitorSession) {
            super.init(session: session)
            pill.font = .systemFont(ofSize: 11, weight: .semibold); pill.layer.cornerRadius = 10; pill.layer.masksToBounds = true
            let (head, b, iv, _) = IOSMonitorUI.makeHeader(icon: "gauge.with.dots.needle.33percent", title: String(localized: "Load"), tint: RXNativeColor.success, trailing: pill)
            badgeBox = b; badgeIcon = iv
            let (m, v, u) = IOSMonitorUI.makeMetricRow(); valLbl = v; u.text = "1 min"
            func sub(_ title: String, _ l: UILabel) -> UIStackView {
                l.font = .monospacedDigitSystemFont(ofSize: 13, weight: .semibold)
                let s = UIStackView(arrangedSubviews: [IOSMonitorUI.makeCaps(title), l]); s.axis = .vertical; s.spacing = 2; return s
            }
            let subs = UIStackView(arrangedSubviews: [sub("5 min", s5), sub("15 min", s15), sub(String(localized: "Processes"), sProcs)])
            subs.axis = .horizontal; subs.spacing = RX.Space.s4; subs.distribution = .fillEqually
            let stack = UIStackView(arrangedSubviews: [head, m, bar, subs]); stack.axis = .vertical; stack.spacing = RX.Space.s3
            IOSMonitorUI.pin(stack, in: self)
            refresh()
        }

        override public func refresh() {
            guard let session else { return }
            let st = session.status
            let info = MonitorNativeDraw.loadState(for: st)
            let c: UIColor = info.level == 2 ? RXNativeColor.danger : (info.level == 1 ? RXNativeColor.warning : RXNativeColor.success)
            badgeBox.backgroundColor = c.withAlphaComponent(0.12); badgeIcon.tintColor = c
            pill.text = "  ● \(info.label)  "; pill.textColor = c; pill.backgroundColor = c.withAlphaComponent(0.12)
            valLbl.rxSetNumericText(String(format: "%.2f", st.system.load1))
            let frac = min(1.0, Double(st.system.load1) / max(1.0, Double(max(1, st.cores)) * 1.25))
            bar.update(height: 5) { ([.init(fraction: frac, color: c.resolvedColor(with: self.traitCollection).cgColor)], RXNativeColor.surfaceSunken, 0, false) }
            s5.rxSetNumericText(String(format: "%.2f", st.system.load5))
            s15.rxSetNumericText(String(format: "%.2f", st.system.load15))
            sProcs.rxSetNumericText("\(st.system.runningProcs)/\(st.system.totalProcs)")
        }
    }

    @MainActor
    public final class ProcessorCardUIView: MonitorCardBaseUIView {
        private var badgeBox = UIView(); private var badgeIcon = UIImageView(); private var titleCaps = UILabel()
        private let seg = RXMailCategoryPickerView(compact: true, scrollEnabled: false)
        private var showCores = false
        private lazy var segItems: [RXMailPickerItem] = [
            RXMailPickerItem(id: "summary", title: String(localized: "Summary"), systemImage: "chart.bar.xaxis", tint: RXNativeColor.accent, showsTitleWhenUnselected: true),
            RXMailPickerItem(id: "cores", title: String(localized: "Cores"), systemImage: "square.grid.2x2", tint: RXNativeColor.series2, showsTitleWhenUnselected: true),
        ]
        private var valLbl = UILabel(); private let ring = IOSMonitorRingView()
        private let summaryBox = UIStackView(); private let bar = IOSMonitorBarView(); private let legend = UILabel()
        private let coresBox = UIStackView()

        override public init(session: MonitorSession) {
            super.init(session: session)
            seg.configure(items: segItems, selectedID: "summary", animated: false)
            seg.setContentHuggingPriority(.required, for: .horizontal)
            seg.setContentCompressionResistancePriority(.required, for: .horizontal)
            seg.onSelect = { [weak self] id in
                guard let self else { return }
                let next = (id == "cores")
                guard next != self.showCores else { return }
                self.showCores = next
                self.seg.configure(items: self.segItems, selectedID: id, animated: true)
                self.refresh()
            }
            let (head, b, iv, caps) = IOSMonitorUI.makeHeader(icon: "cpu", title: String(localized: "Processor"), tint: RXNativeColor.accent, trailing: seg)
            badgeBox = b; badgeIcon = iv; titleCaps = caps
            let (m, v, u) = IOSMonitorUI.makeMetricRow(); valLbl = v; u.text = "%"
            let mRow = UIStackView(arrangedSubviews: [m, UIView(), ring]); mRow.axis = .horizontal; mRow.alignment = .center
            legend.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium); legend.textColor = RXNativeColor.inkSecondary; legend.numberOfLines = 0
            summaryBox.axis = .vertical; summaryBox.spacing = RX.Space.s2
            summaryBox.addArrangedSubview(bar); summaryBox.addArrangedSubview(legend)
            coresBox.axis = .vertical; coresBox.spacing = 6
            let stack = UIStackView(arrangedSubviews: [head, mRow, summaryBox, coresBox]); stack.axis = .vertical; stack.spacing = RX.Space.s3
            IOSMonitorUI.pin(stack, in: self)
            refresh()
        }

        override public func refresh() {
            guard let session else { return }
            let proc = session.status.processor
            let count = proc.cores.count
            titleCaps.text = (count > 0 ? (count == 1 ? String(localized: "Processor · 1 core") : String(localized: "Processor · \(count) cores")) : String(localized: "Processor")).uppercased()
            let s = proc.summary
            let used = Double(s.sumUsed)
            let c = RXNativeColor.usage(used, base: RXNativeColor.accent)
            badgeBox.backgroundColor = c.withAlphaComponent(0.12); badgeIcon.tintColor = c
            valLbl.rxSetNumericText(RXFormat.oneDecimal(used)); ring.update(percent: used, color: c)
            summaryBox.isHidden = showCores; coresBox.isHidden = !showCores
            if showCores {
                for sub in coresBox.arrangedSubviews { coresBox.removeArrangedSubview(sub); sub.removeFromSuperview() }
                let perRow = proc.cores.count > 64 ? 16 : 8
                var i = 0
                while i < proc.cores.count {
                    let row = UIStackView(); row.axis = .horizontal; row.distribution = .fillEqually; row.spacing = 5
                    for j in 0 ..< perRow {
                        if i + j < proc.cores.count {
                            let pct = Double(proc.cores[i + j].sumUsed)
                            let t = UILabel()
                            t.text = "\(Int(pct.rounded()))%"; t.textAlignment = .center
                            t.font = .monospacedDigitSystemFont(ofSize: 9.5, weight: .semibold)
                            let tc = RXNativeColor.usage(pct, base: RXNativeColor.accent)
                            t.backgroundColor = tc.withAlphaComponent(max(0.08, min(0.85, pct / 100)))
                            t.textColor = pct > 55 ? .white : RXNativeColor.ink
                            t.layer.cornerRadius = 6; t.layer.masksToBounds = true
                            t.heightAnchor.constraint(equalToConstant: proc.cores.count > 64 ? 22 : 32).isActive = true
                            row.addArrangedSubview(t)
                        } else { row.addArrangedSubview(UIView()) }
                    }
                    coresBox.addArrangedSubview(row)
                    i += perRow
                }
            } else {
                bar.update(height: 7) { [weak self] in
                    guard let self else { return ([], RXNativeColor.surfaceSunken, 0, false) }
                    return ([
                        .init(fraction: Double(s.sumUser) / 100, color: RXNativeColor.accent.resolvedColor(with: self.traitCollection).cgColor),
                        .init(fraction: Double(s.sumSystem) / 100, color: RXNativeColor.series2.resolvedColor(with: self.traitCollection).cgColor),
                        .init(fraction: Double(s.sumIOWait) / 100, color: RXNativeColor.warning.resolvedColor(with: self.traitCollection).cgColor),
                        .init(fraction: Double(s.sumNice) / 100, color: RXNativeColor.controlBorder.resolvedColor(with: self.traitCollection).cgColor),
                    ], RXNativeColor.surfaceSunken, 0, false)
                }
                legend.rxSetNumericText(String(localized: "User \(RXFormat.oneDecimal(Double(s.sumUser)))% · Sys \(RXFormat.oneDecimal(Double(s.sumSystem)))% · IO \(RXFormat.oneDecimal(Double(s.sumIOWait)))% · Nice \(RXFormat.oneDecimal(Double(s.sumNice)))%"))
            }
        }
    }

    @MainActor
    public final class MemoryCardUIView: MonitorCardBaseUIView {
        private var badgeBox = UIView(); private var badgeIcon = UIImageView(); private var titleCaps = UILabel()
        private let seg = RXMailCategoryPickerView(compact: true, scrollEnabled: false)
        private var showSwap = false
        private lazy var segItems: [RXMailPickerItem] = [
            RXMailPickerItem(id: "ram", title: "RAM", systemImage: "memorychip", tint: RXNativeColor.series2, showsTitleWhenUnselected: true),
            RXMailPickerItem(id: "swap", title: "Swap", systemImage: "arrow.left.arrow.right", tint: RXNativeColor.warning, showsTitleWhenUnselected: true),
        ]
        private var valLbl = UILabel(); private let ring = IOSMonitorRingView()
        private let bar = IOSMonitorBarView(); private let legend = UILabel()

        override public init(session: MonitorSession) {
            super.init(session: session)
            seg.configure(items: segItems, selectedID: "ram", animated: false)
            seg.setContentHuggingPriority(.required, for: .horizontal)
            seg.setContentCompressionResistancePriority(.required, for: .horizontal)
            seg.onSelect = { [weak self] id in
                guard let self else { return }
                let next = (id == "swap")
                guard next != self.showSwap else { return }
                self.showSwap = next
                self.seg.configure(items: self.segItems, selectedID: id, animated: true)
                self.refresh()
            }
            let (head, b, iv, caps) = IOSMonitorUI.makeHeader(icon: "memorychip", title: String(localized: "Memory"), tint: RXNativeColor.series2, trailing: seg)
            badgeBox = b; badgeIcon = iv; titleCaps = caps
            let (m, v, u) = IOSMonitorUI.makeMetricRow(); valLbl = v; u.text = "%"
            let mRow = UIStackView(arrangedSubviews: [m, UIView(), ring]); mRow.axis = .horizontal; mRow.alignment = .center
            legend.font = .monospacedDigitSystemFont(ofSize: 11.5, weight: .medium); legend.textColor = RXNativeColor.inkSecondary; legend.numberOfLines = 0
            let stack = UIStackView(arrangedSubviews: [head, mRow, bar, legend]); stack.axis = .vertical; stack.spacing = RX.Space.s3
            IOSMonitorUI.pin(stack, in: self)
            refresh()
        }

        override public func refresh() {
            guard let session else { return }
            let st = session.status; let mem = st.memory
            let total = Double(mem.memTotal); let swapTotal = Double(mem.swapTotal)
            let swapUsed = max(0, swapTotal - Double(mem.swapFree))
            let swapPct = swapTotal > 0 ? swapUsed / swapTotal * 100 : 0
            let active = showSwap ? swapPct : st.memoryUsedPercent
            let c = RXNativeColor.usage(active, base: RXNativeColor.series2)
            titleCaps.text = (total > 0 ? String(localized: "Memory · \(MonitorNativeDraw.kBString(total))") : String(localized: "Memory")).uppercased()
            badgeBox.backgroundColor = c.withAlphaComponent(0.12); badgeIcon.tintColor = c
            valLbl.rxSetNumericText(showSwap ? RXFormat.percent(swapPct) : RXFormat.oneDecimal(st.memoryUsedPercent))
            ring.update(percent: active, color: c)
            if showSwap {
                bar.update(height: 8) { [weak self] in
                    guard let self else { return ([], RXNativeColor.surfaceSunken, 0, true) }
                    return ([
                        .init(fraction: swapUsed, color: RXNativeColor.accent.resolvedColor(with: self.traitCollection).cgColor),
                        .init(fraction: max(0, swapTotal - swapUsed), color: RXNativeColor.surfaceSunken.resolvedColor(with: self.traitCollection).cgColor, outline: RXNativeColor.hairline.resolvedColor(with: self.traitCollection).cgColor),
                    ], RXNativeColor.surfaceSunken, 2, true)
                }
                legend.rxSetNumericText(swapTotal <= 0 ? String(localized: "No swap") : String(localized: "Used \(MonitorNativeDraw.kBString(swapUsed)) · Free \(MonitorNativeDraw.kBString(Double(mem.swapFree)))"))
            } else {
                bar.update(height: 8) { [weak self] in
                    guard let self else { return ([], RXNativeColor.surfaceSunken, 0, true) }
                    return ([
                        .init(fraction: st.memoryUsedKB, color: RXNativeColor.accent.resolvedColor(with: self.traitCollection).cgColor),
                        .init(fraction: st.memoryCacheKB, color: RXNativeColor.series2.resolvedColor(with: self.traitCollection).cgColor),
                        .init(fraction: Double(mem.memFree), color: RXNativeColor.surfaceSunken.resolvedColor(with: self.traitCollection).cgColor, outline: RXNativeColor.hairline.resolvedColor(with: self.traitCollection).cgColor),
                    ], RXNativeColor.surfaceSunken, 2, true)
                }
                legend.rxSetNumericText(String(localized: "Used \(MonitorNativeDraw.kBString(st.memoryUsedKB)) · Cache \(MonitorNativeDraw.kBString(st.memoryCacheKB)) · Free \(MonitorNativeDraw.kBString(Double(mem.memFree)))"))
            }
        }
    }

    @MainActor
    public final class DiskCardUIView: MonitorCardBaseUIView {
        private let limit: Int?
        private var badgeBox = UIView(); private var badgeIcon = UIImageView()
        private let listStack = UIStackView()

        public init(session: MonitorSession, limit: Int? = nil) {
            self.limit = limit
            super.init(session: session)
            let (head, b, iv, _) = IOSMonitorUI.makeHeader(icon: "internaldrive", title: String(localized: "Disks"), tint: RXNativeColor.accent)
            badgeBox = b; badgeIcon = iv
            listStack.axis = .vertical; listStack.spacing = RX.Space.s2
            let stack = UIStackView(arrangedSubviews: [head, listStack]); stack.axis = .vertical; stack.spacing = RX.Space.s2
            IOSMonitorUI.pin(stack, in: self)
            refresh()
        }

        override public func refresh() {
            guard let session else { return }
            let elements = session.status.fileSystem.elements
            let shown = limit.map { Array(elements.prefix($0)) } ?? elements
            let c = RXNativeColor.usage(Double(elements.map(\.percent).max() ?? 0), base: RXNativeColor.accent)
            badgeBox.backgroundColor = c.withAlphaComponent(0.12); badgeIcon.tintColor = c
            for sub in listStack.arrangedSubviews { listStack.removeArrangedSubview(sub); sub.removeFromSuperview() }
            if shown.isEmpty {
                let l = UILabel(); l.text = String(localized: "No data"); l.font = RXNativeFont.help; l.textColor = RXNativeColor.inkSecondary
                listStack.addArrangedSubview(l); return
            }
            for el in shown {
                let m = UILabel(); m.text = el.mountPoint; m.font = RXNativeFont.mono; m.textColor = RXNativeColor.ink; m.numberOfLines = 0
                let v = UILabel(); v.text = "\(RXFormat.percent(Double(el.percent)))% · \(el.used)/\(el.size)"; v.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium); v.textColor = RXNativeColor.inkSecondary
                v.setContentHuggingPriority(.required, for: .horizontal)
                let top = UIStackView(arrangedSubviews: [m, UIView(), v]); top.axis = .horizontal; top.spacing = 6
                let bar = IOSMonitorBarView()
                let bc = RXNativeColor.usage(Double(el.percent), base: RXNativeColor.accent)
                bar.update(height: 7) { [weak self] in
                    guard let self else { return ([], RXNativeColor.surfaceSunken, 0, false) }
                    return ([.init(fraction: Double(el.percent) / 100, color: bc.resolvedColor(with: self.traitCollection).cgColor)], RXNativeColor.surfaceSunken, 0, false)
                }
                let row = UIStackView(arrangedSubviews: [top, bar]); row.axis = .vertical; row.spacing = 4
                listStack.addArrangedSubview(row)
            }
        }
    }

    @MainActor
    public final class ThroughputCardUIView: MonitorCardBaseUIView {
        public enum Direction { case receive, transmit }
        private let direction: Direction
        private let cardHeight: CGFloat
        private let peakLabel = UILabel()
        private var valLbl = UILabel(); private var unitLbl = UILabel()
        private let spark = IOSMonitorSparklineView()

        public init(session: MonitorSession, direction: Direction, height: CGFloat = 170) {
            self.direction = direction
            cardHeight = height
            super.init(session: session)
            let isRx = direction == .receive
            let tint = isRx ? RXNativeColor.series2 : RXNativeColor.accent
            peakLabel.font = .monospacedDigitSystemFont(ofSize: 10.5, weight: .regular); peakLabel.textColor = RXNativeColor.inkSecondary
            let (head, _, _, _) = IOSMonitorUI.makeHeader(icon: isRx ? "arrow.down.circle.fill" : "arrow.up.circle.fill", title: isRx ? String(localized: "Receive") : String(localized: "Transmit"), tint: tint, trailing: peakLabel)
            let (m, v, u) = IOSMonitorUI.makeMetricRow(); valLbl = v; unitLbl = u
            head.translatesAutoresizingMaskIntoConstraints = false; m.translatesAutoresizingMaskIntoConstraints = false; spark.translatesAutoresizingMaskIntoConstraints = false
            addSubview(head); addSubview(m); addSubview(spark)
            NSLayoutConstraint.activate([
                heightAnchor.constraint(equalToConstant: cardHeight),
                head.leadingAnchor.constraint(equalTo: leadingAnchor, constant: RX.Space.s4),
                head.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -RX.Space.s4),
                head.topAnchor.constraint(equalTo: topAnchor, constant: RX.Space.s4),
                m.leadingAnchor.constraint(equalTo: leadingAnchor, constant: RX.Space.s4),
                m.topAnchor.constraint(equalTo: head.bottomAnchor, constant: RX.Space.s1),
                spark.leadingAnchor.constraint(equalTo: leadingAnchor),
                spark.trailingAnchor.constraint(equalTo: trailingAnchor),
                spark.bottomAnchor.constraint(equalTo: bottomAnchor),
                spark.heightAnchor.constraint(equalToConstant: cardHeight * 0.44),
            ])
            refresh()
        }

        override public func refresh() {
            guard let session else { return }
            let isRx = direction == .receive
            let tint = isRx ? RXNativeColor.series2 : RXNativeColor.accent
            let samples = isRx ? session.history.receive : session.history.transmit
            let current = Double(isRx ? session.status.totalReceivePerSecond : session.status.totalTransmitPerSecond)
            let rate = RXFormat.rate(current)
            valLbl.rxSetNumericText(rate.value); unitLbl.text = rate.unit
            peakLabel.rxSetNumericText((samples.max() ?? 0) > 0 ? String(localized: "peak \(RXFormat.rateString(samples.max() ?? 0))") : "")
            spark.update(samples: samples, color: tint)
        }
    }

    @MainActor
    public final class NetworkCardUIView: MonitorCardBaseUIView {
        private let listStack = UIStackView()

        override public init(session: MonitorSession) {
            super.init(session: session)
            let (head, _, _, _) = IOSMonitorUI.makeHeader(icon: "network", title: String(localized: "Network"), tint: RXNativeColor.series2)
            listStack.axis = .vertical; listStack.spacing = RX.Space.s2
            let stack = UIStackView(arrangedSubviews: [head, listStack]); stack.axis = .vertical; stack.spacing = RX.Space.s2
            IOSMonitorUI.pin(stack, in: self)
            refresh()
        }

        override public func refresh() {
            guard let session else { return }
            let elements = session.status.network.elements.sorted { ($0.rxBytesPerSec + $0.txBytesPerSec) > ($1.rxBytesPerSec + $1.txBytesPerSec) }
            let peak = Double(max(1, elements.map { max($0.rxBytesPerSec, $0.txBytesPerSec) }.max() ?? 1))
            for sub in listStack.arrangedSubviews { listStack.removeArrangedSubview(sub); sub.removeFromSuperview() }
            if elements.isEmpty {
                let l = UILabel(); l.text = String(localized: "No data"); l.font = RXNativeFont.help; l.textColor = RXNativeColor.inkSecondary
                listStack.addArrangedSubview(l); return
            }
            for el in elements {
                let d = UILabel(); d.text = el.device; d.font = RXNativeFont.mono; d.textColor = RXNativeColor.ink
                let v = UILabel(); v.text = "↓ \(RXFormat.rateString(Double(el.rxBytesPerSec))) · ↑ \(RXFormat.rateString(Double(el.txBytesPerSec)))"; v.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium); v.textColor = RXNativeColor.inkSecondary
                let top = UIStackView(arrangedSubviews: [d, UIView(), v]); top.axis = .horizontal; top.spacing = 6
                let bar = IOSMonitorBarView()
                bar.update(height: 7) { [weak self] in
                    guard let self else { return ([], RXNativeColor.surfaceSunken, 0, false) }
                    return ([
                        .init(fraction: Double(el.rxBytesPerSec) / peak / 2, color: RXNativeColor.series2.resolvedColor(with: self.traitCollection).cgColor),
                        .init(fraction: Double(el.txBytesPerSec) / peak / 2, color: RXNativeColor.accent.resolvedColor(with: self.traitCollection).cgColor),
                    ], RXNativeColor.surfaceSunken, 0, false)
                }
                let row = UIStackView(arrangedSubviews: [top, bar]); row.axis = .vertical; row.spacing = 4
                listStack.addArrangedSubview(row)
            }
        }
    }

    @MainActor
    public final class GraphicsCardUIView: MonitorCardBaseUIView {
        private var titleCaps = UILabel(); private let driverLbl = UILabel(); private let listStack = UIStackView()

        override public init(session: MonitorSession) {
            super.init(session: session)
            driverLbl.font = RXNativeFont.help; driverLbl.textColor = RXNativeColor.inkSecondary
            let (head, _, _, caps) = IOSMonitorUI.makeHeader(icon: "display", title: String(localized: "Graphics"), tint: RXNativeColor.accent, trailing: driverLbl)
            titleCaps = caps
            listStack.axis = .vertical; listStack.spacing = RX.Space.s3
            let stack = UIStackView(arrangedSubviews: [head, listStack]); stack.axis = .vertical; stack.spacing = RX.Space.s2
            IOSMonitorUI.pin(stack, in: self)
            refresh()
        }

        override public func refresh() {
            guard let session else { return }
            guard let g = session.status.graphics, !g.units.isEmpty else { isHidden = true; return }
            isHidden = false
            titleCaps.text = (g.units.count == 1 ? String(localized: "Graphics · 1 GPU") : String(localized: "Graphics · \(g.units.count) GPUs")).uppercased()
            driverLbl.text = String(localized: "Driver \(g.version)")
            for sub in listStack.arrangedSubviews { listStack.removeArrangedSubview(sub); sub.removeFromSuperview() }
            for u in g.units {
                let n = UILabel(); n.text = u.name; n.font = RXNativeFont.bodyStrong
                let f = UILabel(); f.text = String(localized: "Fan \(u.fan_speed)"); f.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular); f.textColor = RXNativeColor.inkSecondary
                let head = UIStackView(arrangedSubviews: [n, UIView(), f]); head.axis = .horizontal
                func lBar(_ title: String, pct: Double, base: UIColor) -> UIStackView {
                    let t = IOSMonitorUI.makeCaps(title); t.widthAnchor.constraint(equalToConstant: 40).isActive = true
                    let b = IOSMonitorBarView(); let c = RXNativeColor.usage(pct, base: base)
                    b.update(height: 7) { [weak self] in
                        guard let self else { return ([], RXNativeColor.surfaceSunken, 0, false) }
                        return ([.init(fraction: pct / 100, color: c.resolvedColor(with: self.traitCollection).cgColor)], RXNativeColor.surfaceSunken, 0, false)
                    }
                    let p = UILabel(); p.text = "\(RXFormat.percent(pct))%"; p.font = .monospacedDigitSystemFont(ofSize: 12, weight: .semibold); p.textAlignment = .right; p.widthAnchor.constraint(equalToConstant: 40).isActive = true
                    let r = UIStackView(arrangedSubviews: [t, b, p]); r.axis = .horizontal; r.alignment = .center; r.spacing = 8; return r
                }
                let vram = u.memory.total > 0 ? Double(u.memory.used / u.memory.total) * 100 : 0
                let block = UIStackView(arrangedSubviews: [head, lBar("GPU", pct: Double(u.utilization.gpu_util), base: RXNativeColor.accent), lBar("VRAM", pct: vram, base: RXNativeColor.series2)])
                block.axis = .vertical; block.spacing = 5
                listStack.addArrangedSubview(block)
            }
        }
    }

    @MainActor
    public final class MonitorFactsNativeUIView: MonitorCardBaseUIView {
        private let redactAddress: Bool
        private let h = UILabel(); private let o = UILabel(); private let u = UILabel(); private let a = UILabel()

        public init(session: MonitorSession, redactAddress: Bool) {
            self.redactAddress = redactAddress
            super.init(session: session)
            layer.cornerRadius = RX.Radius.lg
            func item(_ title: String, _ l: UILabel, mono: Bool = false) -> UIStackView {
                l.font = mono ? RXNativeFont.mono : RXNativeFont.body; l.textColor = RXNativeColor.ink; l.numberOfLines = 0
                let s = UIStackView(arrangedSubviews: [IOSMonitorUI.makeCaps(title), l]); s.axis = .vertical; s.spacing = 2; return s
            }
            let r1 = UIStackView(arrangedSubviews: [item(String(localized: "Hostname"), h), item(String(localized: "OS"), o)]); r1.axis = .horizontal; r1.distribution = .fillEqually; r1.spacing = RX.Space.s3
            let r2 = UIStackView(arrangedSubviews: [item(String(localized: "Uptime"), u), item(String(localized: "Address"), a, mono: true)]); r2.axis = .horizontal; r2.distribution = .fillEqually; r2.spacing = RX.Space.s3
            let stack = UIStackView(arrangedSubviews: [r1, r2]); stack.axis = .vertical; stack.spacing = RX.Space.s2
            IOSMonitorUI.pin(stack, in: self, pad: RX.Space.s3)
            refresh()
        }

        override public func refresh() {
            guard let session else { return }
            let sys = session.status.system
            h.text = sys.hostname.isEmpty ? "—" : sys.hostname
            o.text = sys.releaseName.isEmpty ? "—" : sys.releaseName
            u.text = RXFormat.duration(sys.uptimeSec)
            a.text = redactAddress ? "••••••" : session.machine.remoteAddress
        }
    }

    @MainActor
    public final class MonitorPlaceholderUIView: MonitorCardBaseUIView {
        private let retry: (() -> Void)?
        private let icon = UIImageView()
        private let titleLbl = UILabel(); private let subLbl = UILabel()
        private let retryBtn = UIButton(type: .system)

        public init(session: MonitorSession, retry: (() -> Void)? = nil) {
            self.retry = retry
            super.init(session: session)
            icon.preferredSymbolConfiguration = .init(pointSize: 22, weight: .semibold)
            titleLbl.font = RXNativeFont.bodyStrong; titleLbl.textColor = RXNativeColor.ink; titleLbl.textAlignment = .center
            subLbl.font = RXNativeFont.help; subLbl.textColor = RXNativeColor.inkSecondary; subLbl.textAlignment = .center; subLbl.numberOfLines = 0
            var cfg = UIButton.Configuration.filled(); cfg.title = String(localized: "Try Again"); retryBtn.configuration = cfg
            retryBtn.addAction(UIAction { [weak self] _ in self?.retry?() }, for: .touchUpInside)
            let stack = UIStackView(arrangedSubviews: [icon, titleLbl, subLbl, retryBtn]); stack.axis = .vertical; stack.alignment = .center; stack.spacing = RX.Space.s2
            IOSMonitorUI.pin(stack, in: self, pad: 36)
            refresh()
        }

        override public func refresh() {
            guard let session else { return }
            switch session.phase {
            case let .failed(msg):
                icon.image = UIImage(systemName: "exclamationmark.triangle"); icon.tintColor = RXNativeColor.danger
                titleLbl.text = String(localized: "Can't connect"); subLbl.text = msg; retryBtn.isHidden = retry == nil
            case .closed:
                icon.image = UIImage(systemName: "waveform.path.ecg"); icon.tintColor = RXNativeColor.inkSecondary
                titleLbl.text = String(localized: "Monitor closed"); subLbl.text = ""; retryBtn.isHidden = true
            default:
                icon.image = UIImage(systemName: "waveform.path.ecg"); icon.tintColor = RXNativeColor.accent
                titleLbl.text = String(localized: "Connecting…"); subLbl.text = String(localized: "Establishing SSH telemetry stream…"); retryBtn.isHidden = true
            }
        }
    }

    @MainActor
    public final class MonitorDashboardUIView: UIView {
        private let outer = UIStackView()
        private var twoColumns: Bool?

        public init(session: MonitorSession) {
            super.init(frame: .zero)
            let tp = UIStackView(arrangedSubviews: [
                ThroughputCardUIView(session: session, direction: .receive),
                ThroughputCardUIView(session: session, direction: .transmit),
            ])
            tp.axis = .horizontal; tp.distribution = .fillEqually; tp.spacing = RX.Space.s4

            let left = UIStackView(arrangedSubviews: [
                SystemCardUIView(session: session),
                ProcessorCardUIView(session: session),
                MemoryCardUIView(session: session),
                DiskCardUIView(session: session),
            ])
            left.axis = .vertical; left.spacing = RX.Space.s4

            let right = UIStackView(arrangedSubviews: [tp, NetworkCardUIView(session: session), GraphicsCardUIView(session: session)])
            right.axis = .vertical; right.spacing = RX.Space.s4

            outer.axis = .vertical; outer.spacing = RX.Space.s4
            outer.addArrangedSubview(left); outer.addArrangedSubview(right)
            outer.translatesAutoresizingMaskIntoConstraints = false
            addSubview(outer)
            NSLayoutConstraint.activate([
                outer.leadingAnchor.constraint(equalTo: leadingAnchor),
                outer.trailingAnchor.constraint(equalTo: trailingAnchor),
                outer.topAnchor.constraint(equalTo: topAnchor),
                outer.bottomAnchor.constraint(equalTo: bottomAnchor),
            ])
        }

        @available(*, unavailable)
        public required init?(coder _: NSCoder) { fatalError() }

        public override func layoutSubviews() {
            super.layoutSubviews()
            let wantTwo = bounds.width >= 760
            if wantTwo != twoColumns {
                twoColumns = wantTwo
                outer.axis = wantTwo ? .horizontal : .vertical
                outer.distribution = wantTwo ? .fillEqually : .fill
                outer.alignment = wantTwo ? .top : .fill
            }
        }
    }
#endif
