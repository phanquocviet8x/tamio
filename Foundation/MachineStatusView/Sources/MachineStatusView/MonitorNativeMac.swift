//
//  MonitorNativeMac.swift
//  MachineStatusView
//
//  Pure AppKit implementations of the monitor cards, facts strip, placeholder,
//  and responsive two-column dashboard, with zero `SwiftUI` imports.
//

#if canImport(AppKit) && !targetEnvironment(macCatalyst)
    import AppKit
    import Combine
    import MachineStatus
    import TamioDesign
    import TamioModule

    // MARK: - Primitives

    private final class MacMonitorBarView: NSView {
        private var segmentsProvider: ((NSAppearance) -> ([MonitorNativeDraw.Segment], NSColor, CGFloat, Bool))?

        override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: height) }
        var height: CGFloat = 7 { didSet { invalidateIntrinsicContentSize() } }

        override init(frame frameRect: NSRect) {
            super.init(frame: frameRect)
            wantsLayer = true
            layerContentsRedrawPolicy = .onSetNeedsDisplay
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) { fatalError() }

        func update(height: CGFloat = 7, _ provider: @escaping (NSAppearance) -> ([MonitorNativeDraw.Segment], NSColor, CGFloat, Bool)) {
            if self.height != height { self.height = height }
            segmentsProvider = provider
            needsDisplay = true
        }

        override func viewDidChangeEffectiveAppearance() {
            super.viewDidChangeEffectiveAppearance()
            needsDisplay = true
        }

        override func draw(_: NSRect) {
            guard let ctx = NSGraphicsContext.current?.cgContext, let provider = segmentsProvider else { return }
            effectiveAppearance.performAsCurrentDrawingAppearance {
                let (segs, track, gap, normalize) = provider(effectiveAppearance)
                MonitorNativeDraw.capsuleBar(in: ctx, bounds: bounds, segments: segs, trackColor: track.cgColor, splitGap: gap, normalize: normalize)
            }
        }
    }

    private final class MacMonitorRingView: NSView {
        private var fraction: Double = 0
        private var ringColor: NSColor = RXNativeColor.accent
        private let label = NSTextField(labelWithString: "0%")

        override var intrinsicContentSize: NSSize { NSSize(width: 44, height: 44) }

        override init(frame frameRect: NSRect) {
            super.init(frame: frameRect)
            wantsLayer = true
            label.font = .monospacedDigitSystemFont(ofSize: 10.5, weight: .semibold)
            label.textColor = RXNativeColor.ink
            label.alignment = .center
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

        func update(percent: Double, color: NSColor) {
            fraction = max(0, min(1, percent / 100))
            ringColor = color
            label.stringValue = "\(Int(percent.rounded()))%"
            needsDisplay = true
        }

        override func viewDidChangeEffectiveAppearance() {
            super.viewDidChangeEffectiveAppearance()
            needsDisplay = true
        }

        override func draw(_: NSRect) {
            guard let ctx = NSGraphicsContext.current?.cgContext else { return }
            effectiveAppearance.performAsCurrentDrawingAppearance {
                let track = RXNativeColor.ink.withAlphaComponent(0.10).cgColor
                MonitorNativeDraw.ringGauge(in: ctx, bounds: bounds, fraction: fraction, color: ringColor.cgColor, trackColor: track, lineWidth: 4.5)
            }
        }
    }

    private final class MacMonitorSparklineView: NSView {
        var onHoverIndex: ((Int?) -> Void)?
        private var samples: [Double] = []
        private var color: NSColor = RXNativeColor.accent
        private var hoveredIndex: Int?
        private var tracking: NSTrackingArea?

        override init(frame frameRect: NSRect) {
            super.init(frame: frameRect)
            wantsLayer = true
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) { fatalError() }

        func update(samples: [Double], color: NSColor) {
            self.samples = samples
            self.color = color
            needsDisplay = true
        }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let tracking { removeTrackingArea(tracking) }
            let area = NSTrackingArea(rect: bounds, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow], owner: self, userInfo: nil)
            addTrackingArea(area)
            tracking = area
        }

        override func mouseMoved(with event: NSEvent) {
            guard samples.count >= 2, bounds.width > 4 else { return }
            let x = convert(event.locationInWindow, from: nil).x
            let ratio = max(0, min(1, x / max(1, bounds.width - 4)))
            let idx = min(samples.count - 1, max(0, Int((ratio * CGFloat(samples.count - 1)).rounded())))
            if hoveredIndex != idx {
                hoveredIndex = idx
                onHoverIndex?(idx)
                needsDisplay = true
            }
        }

        override func mouseExited(with _: NSEvent) {
            if hoveredIndex != nil {
                hoveredIndex = nil
                onHoverIndex?(nil)
                needsDisplay = true
            }
        }

        override func viewDidChangeEffectiveAppearance() {
            super.viewDidChangeEffectiveAppearance()
            needsDisplay = true
        }

        override func draw(_: NSRect) {
            guard let ctx = NSGraphicsContext.current?.cgContext else { return }
            effectiveAppearance.performAsCurrentDrawingAppearance {
                MonitorNativeDraw.sparkline(
                    in: ctx,
                    bounds: bounds,
                    samples: samples,
                    lineColor: color.cgColor,
                    fillTop: color.withAlphaComponent(0.24).cgColor,
                    fillBottom: color.withAlphaComponent(0.01).cgColor,
                    baselineColor: RXNativeColor.hairline.cgColor,
                    hoveredIndex: hoveredIndex,
                    flipped: false
                )
            }
        }
    }

    @MainActor
    private enum MacMonitorUI {
        static func makeIconBadge(_ systemName: String, tint: NSColor) -> (NSView, NSImageView) {
            let box = NSView()
            box.wantsLayer = true
            box.layer?.cornerRadius = 6
            box.layer?.cornerCurve = .continuous
            box.layer?.backgroundColor = tint.withAlphaComponent(0.12).cgColor
            box.translatesAutoresizingMaskIntoConstraints = false
            let iv = NSImageView()
            iv.image = NSImage(systemSymbolName: systemName, accessibilityDescription: nil)
            iv.symbolConfiguration = .init(pointSize: 11, weight: .semibold)
            iv.contentTintColor = tint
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

        static func makeCaps(_ text: String, color: NSColor = RXNativeColor.inkSecondary) -> NSTextField {
            let tf = NSTextField(labelWithString: text.uppercased())
            tf.font = .systemFont(ofSize: 11, weight: .semibold)
            tf.textColor = color
            return tf
        }

        static func makeMetricRow() -> (NSView, NSTextField, NSTextField) {
            let val = NSTextField(labelWithString: "—")
            val.font = RXNativeFont.metricXL
            val.textColor = RXNativeColor.ink
            let unit = NSTextField(labelWithString: "")
            unit.font = .systemFont(ofSize: 13, weight: .medium)
            unit.textColor = RXNativeColor.inkSecondary
            let row = NSStackView(views: [val, unit])
            row.orientation = .horizontal
            row.alignment = .firstBaseline
            row.spacing = 4
            return (row, val, unit)
        }

        static func makeHeader(icon: String, title: String, tint: NSColor, trailing: NSView? = nil) -> (NSStackView, NSView, NSImageView, NSTextField) {
            let (badge, iv) = makeIconBadge(icon, tint: tint)
            let caps = makeCaps(title)
            let row = NSStackView()
            row.orientation = .horizontal
            row.alignment = .centerY
            row.spacing = 6
            row.addArrangedSubview(badge)
            row.addArrangedSubview(caps)
            let spacer = NSView()
            spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
            row.addArrangedSubview(spacer)
            if let trailing { row.addArrangedSubview(trailing) }
            row.heightAnchor.constraint(greaterThanOrEqualToConstant: RX.controlHeight).isActive = true
            return (row, badge, iv, caps)
        }

        static func pinStack(_ stack: NSStackView, in card: NSView, padding: CGFloat = RX.Space.s4) {
            stack.setContentHuggingPriority(.required, for: .vertical)
            stack.setContentCompressionResistancePriority(.required, for: .vertical)
            stack.translatesAutoresizingMaskIntoConstraints = false
            card.addSubview(stack)
            NSLayoutConstraint.activate([
                stack.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: padding),
                stack.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -padding),
                stack.topAnchor.constraint(equalTo: card.topAnchor, constant: padding),
                stack.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -padding),
            ])
        }
    }

    // MARK: - Base Card

    @MainActor
    open class MonitorCardBaseNSView: RXNativeCardView {
        private var cancellables = Set<AnyCancellable>()
        public private(set) weak var session: MonitorSession?

        public init(session: MonitorSession) {
            super.init(frame: .zero)
            cornerRadius = RX.Radius.card
            setContentHuggingPriority(.required, for: .vertical)
            setContentCompressionResistancePriority(.required, for: .vertical)
            self.session = session
            bind(session)
        }

        @available(*, unavailable)
        public required init?(coder _: NSCoder) { fatalError() }

        private func bind(_ session: MonitorSession) {
            session.$lastUpdate
                .combineLatest(session.$phase)
                .receive(on: RunLoop.main)
                .sink { [weak self] _, _ in self?.refresh() }
                .store(in: &cancellables)
        }

        open func refresh() {}

        override public func viewDidChangeEffectiveAppearance() {
            super.viewDidChangeEffectiveAppearance()
            refresh()
        }
    }

    // MARK: - System Card

    @MainActor
    public final class SystemCardNSView: MonitorCardBaseNSView {
        private var badgeBox = NSView()
        private var badgeIcon = NSImageView()
        private let pill = NSView()
        private let pillDot = NSView()
        private let pillLabel = NSTextField(labelWithString: "")
        private var valueLabel = NSTextField(labelWithString: "")
        private var unitLabel = NSTextField(labelWithString: "")
        private let bar = MacMonitorBarView()
        private let sub5 = NSTextField(labelWithString: "")
        private let sub15 = NSTextField(labelWithString: "")
        private let subProcs = NSTextField(labelWithString: "")

        override public init(session: MonitorSession) {
            super.init(session: session)
            build()
            refresh()
        }

        private func build() {
            pill.wantsLayer = true
            pill.layer?.cornerRadius = 10
            pillDot.wantsLayer = true
            pillDot.layer?.cornerRadius = 3
            pillDot.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([pillDot.widthAnchor.constraint(equalToConstant: 6), pillDot.heightAnchor.constraint(equalToConstant: 6)])
            pillLabel.font = .systemFont(ofSize: 11, weight: .semibold)
            let pRow = NSStackView(views: [pillDot, pillLabel])
            pRow.orientation = .horizontal; pRow.alignment = .centerY; pRow.spacing = 5
            pRow.translatesAutoresizingMaskIntoConstraints = false
            pill.addSubview(pRow)
            NSLayoutConstraint.activate([
                pRow.leadingAnchor.constraint(equalTo: pill.leadingAnchor, constant: 8),
                pRow.trailingAnchor.constraint(equalTo: pill.trailingAnchor, constant: -8),
                pRow.topAnchor.constraint(equalTo: pill.topAnchor, constant: 3),
                pRow.bottomAnchor.constraint(equalTo: pill.bottomAnchor, constant: -3),
            ])

            let (header, bBox, bIcon, _) = MacMonitorUI.makeHeader(icon: "gauge.with.dots.needle.33percent", title: String(localized: "Load"), tint: RXNativeColor.success, trailing: pill)
            badgeBox = bBox; badgeIcon = bIcon
            let (metric, val, unit) = MacMonitorUI.makeMetricRow()
            valueLabel = val; unitLabel = unit; unitLabel.stringValue = "1 min"

            func subCol(_ title: String, _ field: NSTextField) -> NSStackView {
                let cap = MacMonitorUI.makeCaps(title)
                field.font = .monospacedDigitSystemFont(ofSize: 13, weight: .semibold)
                field.textColor = RXNativeColor.ink
                field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
                let s = NSStackView(views: [cap, field])
                s.orientation = .vertical; s.alignment = .leading; s.spacing = 2
                return s
            }
            subProcs.maximumNumberOfLines = 0
            let subs = NSStackView(views: [subCol("5 min", sub5), subCol("15 min", sub15), subCol(String(localized: "Processes"), subProcs)])
            subs.orientation = .horizontal; subs.spacing = RX.Space.s4; subs.alignment = .top
            subs.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

            let stack = NSStackView(views: [header, metric, bar, subs])
            stack.orientation = .vertical; stack.alignment = .leading; stack.spacing = RX.Space.s3
            bar.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
            header.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
            subs.widthAnchor.constraint(lessThanOrEqualTo: stack.widthAnchor).isActive = true
            MacMonitorUI.pinStack(stack, in: self)
        }

        override public func refresh() {
            guard let session else { return }
            let status = session.status
            let system = status.system
            let info = MonitorNativeDraw.loadState(for: status)
            let color: NSColor = info.level == 2 ? RXNativeColor.danger : (info.level == 1 ? RXNativeColor.warning : RXNativeColor.success)
            effectiveAppearance.performAsCurrentDrawingAppearance {
                badgeBox.layer?.backgroundColor = color.withAlphaComponent(0.12).cgColor
                badgeIcon.contentTintColor = color
                pill.layer?.backgroundColor = color.withAlphaComponent(0.12).cgColor
                pillDot.layer?.backgroundColor = color.cgColor
            }
            pillLabel.stringValue = info.label
            pillLabel.textColor = color
            valueLabel.rxSetNumericText(String(format: "%.2f", system.load1))
            if status.cores > 0 {
                unitLabel.stringValue = status.cores == 1
                    ? String(localized: "1 min · 1 core")
                    : String(localized: "1 min · \(status.cores) cores")
            } else {
                unitLabel.stringValue = "1 min"
            }
            let frac = min(1.0, Double(system.load1) / max(1.0, Double(max(1, status.cores)) * 1.25))
            bar.update(height: 6) { _ in
                ([.init(fraction: frac, color: color.cgColor)], RXNativeColor.surfaceSunken, 0, false)
            }
            sub5.rxSetNumericText(String(format: "%.2f", system.load5))
            sub15.rxSetNumericText(String(format: "%.2f", system.load15))
            subProcs.rxSetNumericText("\(system.runningProcs) / \(system.totalProcs) running")
        }
    }

    // MARK: - Processor Card

    @MainActor
    public final class ProcessorCardNSView: MonitorCardBaseNSView {
        private var badgeBox = NSView()
        private var badgeIcon = NSImageView()
        private var titleCaps = NSTextField(labelWithString: "")
        private let seg = RXMailCategoryPickerView(compact: true, scrollEnabled: false)
        private lazy var segItems: [RXMailPickerItem] = [
            RXMailPickerItem(id: "summary", title: String(localized: "Summary"), systemImage: "chart.bar.xaxis", tint: RXNativeColor.accent, showsTitleWhenUnselected: true),
            RXMailPickerItem(id: "cores", title: String(localized: "Cores"), systemImage: "square.grid.2x2", tint: RXNativeColor.accent, showsTitleWhenUnselected: true),
        ]
        private var valueLabel = NSTextField(labelWithString: "")
        private var unitLabel = NSTextField(labelWithString: "%")
        private let ring = MacMonitorRingView()
        private let summaryBox = NSStackView()
        private let bar = MacMonitorBarView()
        private let legend = NSTextField(labelWithString: "")
        private let coresBox = NSStackView()
        private var showCores = false

        override public init(session: MonitorSession) {
            super.init(session: session)
            build()
            refresh()
        }

        private func build() {
            seg.configure(items: segItems, selectedID: showCores ? "cores" : "summary", animated: false)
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
            let (header, bBox, bIcon, caps) = MacMonitorUI.makeHeader(icon: "cpu", title: String(localized: "Processor"), tint: RXNativeColor.accent, trailing: seg)
            badgeBox = bBox; badgeIcon = bIcon; titleCaps = caps

            let (metric, val, unit) = MacMonitorUI.makeMetricRow()
            valueLabel = val; unitLabel = unit; unitLabel.stringValue = "%"
            let mRow = NSStackView(views: [metric, NSView(), ring])
            mRow.orientation = .horizontal; mRow.alignment = .centerY

            legend.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
            legend.textColor = RXNativeColor.inkSecondary
            legend.maximumNumberOfLines = 0
            legend.lineBreakMode = .byWordWrapping
            legend.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            summaryBox.orientation = .vertical; summaryBox.alignment = .leading; summaryBox.spacing = RX.Space.s2
            summaryBox.addArrangedSubview(bar)
            summaryBox.addArrangedSubview(legend)
            bar.widthAnchor.constraint(equalTo: summaryBox.widthAnchor).isActive = true
            legend.widthAnchor.constraint(lessThanOrEqualTo: summaryBox.widthAnchor).isActive = true

            coresBox.orientation = .vertical; coresBox.alignment = .leading; coresBox.spacing = 6

            let stack = NSStackView(views: [header, mRow, summaryBox, coresBox])
            stack.orientation = .vertical; stack.alignment = .leading; stack.spacing = RX.Space.s3
            header.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
            mRow.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
            summaryBox.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
            coresBox.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
            MacMonitorUI.pinStack(stack, in: self)
        }

        override public func refresh() {
            guard let session else { return }
            let proc = session.status.processor
            let count = proc.cores.count
            titleCaps.stringValue = (count > 0
                ? (count == 1 ? String(localized: "Processor · 1 core") : String(localized: "Processor · \(count) cores"))
                : String(localized: "Processor")).uppercased()
            let s = proc.summary
            let used = Double(s.sumUsed)
            let ringColor = RXNativeColor.usage(used, base: RXNativeColor.accent)
            effectiveAppearance.performAsCurrentDrawingAppearance {
                badgeBox.layer?.backgroundColor = ringColor.withAlphaComponent(0.12).cgColor
                badgeIcon.contentTintColor = ringColor
            }
            valueLabel.rxSetNumericText(RXFormat.oneDecimal(used))
            ring.update(percent: used, color: ringColor)

            summaryBox.isHidden = showCores
            coresBox.isHidden = !showCores
            if showCores {
                rebuildCores(proc.cores)
            } else {
                bar.update(height: 7) { _ in
                    ([
                        .init(fraction: Double(s.sumUser) / 100, color: RXNativeColor.accent.cgColor),
                        .init(fraction: Double(s.sumSystem) / 100, color: RXNativeColor.series2.cgColor),
                        .init(fraction: Double(s.sumIOWait) / 100, color: RXNativeColor.warning.cgColor),
                        .init(fraction: Double(s.sumNice) / 100, color: RXNativeColor.controlBorder.cgColor),
                    ], RXNativeColor.surfaceSunken, 0, false)
                }
                legend.rxSetNumericText(String(localized: "User \(RXFormat.oneDecimal(Double(s.sumUser)))% · Sys \(RXFormat.oneDecimal(Double(s.sumSystem)))% · IO \(RXFormat.oneDecimal(Double(s.sumIOWait)))% · Nice \(RXFormat.oneDecimal(Double(s.sumNice)))%"))
            }
        }

        private func rebuildCores(_ cores: [ServerStatus.ProcessPercentInfo]) {
            for sub in coresBox.arrangedSubviews { coresBox.removeArrangedSubview(sub); sub.removeFromSuperview() }
            if cores.isEmpty {
                let empty = NSTextField(labelWithString: String(localized: "No data"))
                empty.font = RXNativeFont.help; empty.textColor = RXNativeColor.inkSecondary
                coresBox.addArrangedSubview(empty)
                return
            }
            let perRow = cores.count > 64 ? 16 : 8
            let tileH: CGFloat = cores.count > 64 ? 24 : 36
            var i = 0
            while i < cores.count {
                let row = NSStackView()
                row.orientation = .horizontal; row.distribution = .fillEqually; row.spacing = 5
                for j in 0 ..< perRow {
                    if i + j < cores.count {
                        let pct = Double(cores[i + j].sumUsed)
                        let tile = NSView()
                        tile.wantsLayer = true
                        tile.layer?.cornerRadius = 6
                        let c = RXNativeColor.usage(pct, base: RXNativeColor.accent)
                        tile.layer?.backgroundColor = c.withAlphaComponent(max(0.08, min(0.85, pct / 100))).cgColor
                        tile.heightAnchor.constraint(equalToConstant: tileH).isActive = true
                        let lbl = NSTextField(labelWithString: "\(Int(pct.rounded()))%")
                        lbl.font = .monospacedDigitSystemFont(ofSize: cores.count > 64 ? 8 : 10, weight: .semibold)
                        lbl.textColor = pct > 55 ? .white : RXNativeColor.ink
                        lbl.alignment = .center
                        lbl.translatesAutoresizingMaskIntoConstraints = false
                        tile.addSubview(lbl)
                        NSLayoutConstraint.activate([
                            lbl.centerXAnchor.constraint(equalTo: tile.centerXAnchor),
                            lbl.centerYAnchor.constraint(equalTo: tile.centerYAnchor),
                        ])
                        row.addArrangedSubview(tile)
                    } else {
                        row.addArrangedSubview(NSView())
                    }
                }
                coresBox.addArrangedSubview(row)
                row.widthAnchor.constraint(equalTo: coresBox.widthAnchor).isActive = true
                i += perRow
            }
        }
    }

    // MARK: - Memory Card

    @MainActor
    public final class MemoryCardNSView: MonitorCardBaseNSView {
        private var badgeBox = NSView()
        private var badgeIcon = NSImageView()
        private var titleCaps = NSTextField(labelWithString: "")
        private let seg = RXMailCategoryPickerView(compact: true, scrollEnabled: false)
        private lazy var segItems: [RXMailPickerItem] = [
            RXMailPickerItem(id: "ram", title: "RAM", systemImage: "memorychip", tint: RXNativeColor.accent, showsTitleWhenUnselected: true),
            RXMailPickerItem(id: "swap", title: "Swap", systemImage: "arrow.left.arrow.right", tint: RXNativeColor.accent, showsTitleWhenUnselected: true),
        ]
        private var valueLabel = NSTextField(labelWithString: "")
        private let ring = MacMonitorRingView()
        private let bar = MacMonitorBarView()
        private let legend = NSTextField(labelWithString: "")
        private var showSwap = false

        override public init(session: MonitorSession) {
            super.init(session: session)
            build()
            refresh()
        }

        private func build() {
            seg.configure(items: segItems, selectedID: showSwap ? "swap" : "ram", animated: false)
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
            let (header, bBox, bIcon, caps) = MacMonitorUI.makeHeader(icon: "memorychip", title: String(localized: "Memory"), tint: RXNativeColor.series2, trailing: seg)
            badgeBox = bBox; badgeIcon = bIcon; titleCaps = caps
            let (metric, val, unit) = MacMonitorUI.makeMetricRow()
            valueLabel = val; unit.stringValue = "%"
            let mRow = NSStackView(views: [metric, NSView(), ring])
            mRow.orientation = .horizontal; mRow.alignment = .centerY
            legend.font = .monospacedDigitSystemFont(ofSize: 11.5, weight: .medium)
            legend.textColor = RXNativeColor.inkSecondary
            legend.maximumNumberOfLines = 0
            legend.lineBreakMode = .byWordWrapping
            legend.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            let stack = NSStackView(views: [header, mRow, bar, legend])
            stack.orientation = .vertical; stack.alignment = .leading; stack.spacing = RX.Space.s3
            header.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
            mRow.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
            bar.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
            legend.widthAnchor.constraint(lessThanOrEqualTo: stack.widthAnchor).isActive = true
            MacMonitorUI.pinStack(stack, in: self)
        }

        override public func refresh() {
            guard let session else { return }
            let status = session.status
            let mem = status.memory
            let total = Double(mem.memTotal)
            let swapTotal = Double(mem.swapTotal)
            let swapUsed = max(0, swapTotal - Double(mem.swapFree))
            let swapPct = swapTotal > 0 ? swapUsed / swapTotal * 100 : 0
            let activePct = showSwap ? swapPct : status.memoryUsedPercent
            let color = RXNativeColor.usage(activePct, base: RXNativeColor.series2)
            titleCaps.stringValue = (total > 0 ? String(localized: "Memory · \(MonitorNativeDraw.kBString(total))") : String(localized: "Memory")).uppercased()
            effectiveAppearance.performAsCurrentDrawingAppearance {
                badgeBox.layer?.backgroundColor = color.withAlphaComponent(0.12).cgColor
                badgeIcon.contentTintColor = color
            }
            valueLabel.rxSetNumericText(showSwap ? RXFormat.percent(swapPct) : RXFormat.oneDecimal(status.memoryUsedPercent))
            ring.update(percent: activePct, color: color)
            if showSwap {
                bar.update(height: 8) { _ in
                    ([
                        .init(fraction: swapUsed, color: RXNativeColor.accent.cgColor),
                        .init(fraction: max(0, swapTotal - swapUsed), color: RXNativeColor.surfaceSunken.cgColor, outline: RXNativeColor.hairline.cgColor),
                    ], RXNativeColor.surfaceSunken, 2, true)
                }
                legend.rxSetNumericText(swapTotal <= 0
                    ? String(localized: "No swap")
                    : String(localized: "Used \(MonitorNativeDraw.kBString(swapUsed)) · Free \(MonitorNativeDraw.kBString(Double(mem.swapFree)))"))
            } else {
                bar.update(height: 8) { _ in
                    ([
                        .init(fraction: status.memoryUsedKB, color: RXNativeColor.accent.cgColor),
                        .init(fraction: status.memoryCacheKB, color: RXNativeColor.series2.cgColor),
                        .init(fraction: Double(mem.memFree), color: RXNativeColor.surfaceSunken.cgColor, outline: RXNativeColor.hairline.cgColor),
                    ], RXNativeColor.surfaceSunken, 2, true)
                }
                legend.rxSetNumericText(String(localized: "Used \(MonitorNativeDraw.kBString(status.memoryUsedKB)) · Cache \(MonitorNativeDraw.kBString(status.memoryCacheKB)) · Free \(MonitorNativeDraw.kBString(Double(mem.memFree)))"))
            }
        }
    }

    // MARK: - Disk Card

    @MainActor
    public final class DiskCardNSView: MonitorCardBaseNSView {
        private let limit: Int?
        private var badgeBox = NSView()
        private var badgeIcon = NSImageView()
        private let listStack = NSStackView()

        public init(session: MonitorSession, limit: Int? = nil) {
            self.limit = limit
            super.init(session: session)
            build()
            refresh()
        }

        private func build() {
            let (header, bBox, bIcon, _) = MacMonitorUI.makeHeader(icon: "internaldrive", title: String(localized: "Disks"), tint: RXNativeColor.accent)
            badgeBox = bBox; badgeIcon = bIcon
            listStack.orientation = .vertical; listStack.alignment = .leading; listStack.spacing = RX.Space.s3
            listStack.setContentHuggingPriority(.required, for: .vertical)
            let stack = NSStackView(views: [header, listStack])
            stack.orientation = .vertical; stack.alignment = .leading; stack.spacing = RX.Space.s3
            stack.setContentHuggingPriority(.required, for: .vertical)
            setContentHuggingPriority(.required, for: .vertical)
            setContentCompressionResistancePriority(.required, for: .vertical)
            header.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
            listStack.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
            MacMonitorUI.pinStack(stack, in: self)
        }

        override public func refresh() {
            guard let session else { return }
            let elements = session.status.fileSystem.elements
            let shown = limit.map { Array(elements.prefix($0)) } ?? elements
            let maxPct = Double(elements.map(\.percent).max() ?? 0)
            let tint = RXNativeColor.usage(maxPct, base: RXNativeColor.accent)
            effectiveAppearance.performAsCurrentDrawingAppearance {
                badgeBox.layer?.backgroundColor = tint.withAlphaComponent(0.12).cgColor
                badgeIcon.contentTintColor = tint
            }
            for sub in listStack.arrangedSubviews { listStack.removeArrangedSubview(sub); sub.removeFromSuperview() }
            if shown.isEmpty {
                let empty = NSTextField(labelWithString: String(localized: "No data"))
                empty.font = RXNativeFont.help; empty.textColor = RXNativeColor.inkSecondary
                listStack.addArrangedSubview(empty)
                return
            }
            for el in shown {
                let mount = NSTextField(labelWithString: el.mountPoint)
                mount.font = RXNativeFont.mono; mount.textColor = RXNativeColor.ink; mount.lineBreakMode = .byTruncatingMiddle; mount.toolTip = el.mountPoint
                let val = NSTextField(labelWithString: "\(RXFormat.percent(Double(el.percent)))% · \(el.used) of \(el.size)")
                val.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium); val.textColor = RXNativeColor.inkSecondary
                val.setContentHuggingPriority(.required, for: .horizontal)
                let top = NSStackView(views: [mount, NSView(), val])
                top.orientation = .horizontal; top.alignment = .centerY; top.spacing = 8
                let bar = MacMonitorBarView()
                let barColor = RXNativeColor.usage(Double(el.percent), base: RXNativeColor.accent)
                bar.update(height: 7) { _ in ([.init(fraction: Double(el.percent) / 100, color: barColor.cgColor)], RXNativeColor.surfaceSunken, 0, false) }
                let row = NSStackView(views: [top, bar])
                row.orientation = .vertical; row.alignment = .leading; row.spacing = 5
                top.widthAnchor.constraint(equalTo: row.widthAnchor).isActive = true
                bar.widthAnchor.constraint(equalTo: row.widthAnchor).isActive = true
                listStack.addArrangedSubview(row)
                row.widthAnchor.constraint(equalTo: listStack.widthAnchor).isActive = true
            }
        }
    }

    // MARK: - Throughput Card

    @MainActor
    public final class ThroughputCardNSView: MonitorCardBaseNSView {
        public enum Direction { case receive, transmit }
        private let direction: Direction
        private let cardHeight: CGFloat
        private let hintLabel = NSTextField(labelWithString: "")
        private var valueLabel = NSTextField(labelWithString: "")
        private var unitLabel = NSTextField(labelWithString: "")
        private let spark = MacMonitorSparklineView()
        private let collectingLabel = NSTextField(labelWithString: String(localized: "Collecting live samples…"))
        private var hoveredIndex: Int?

        public init(session: MonitorSession, direction: Direction, height: CGFloat = 200) {
            self.direction = direction
            cardHeight = height
            super.init(session: session)
            build()
            refresh()
        }

        private func build() {
            let isRx = direction == .receive
            let compact = cardHeight < 160
            let tint = isRx ? RXNativeColor.series2 : RXNativeColor.accent
            hintLabel.font = .monospacedDigitSystemFont(ofSize: compact ? 10 : 10.5, weight: .regular)
            hintLabel.textColor = RXNativeColor.inkSecondary
            hintLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            let (header, _, _, _) = MacMonitorUI.makeHeader(
                icon: isRx ? "arrow.down.circle.fill" : "arrow.up.circle.fill",
                title: isRx ? String(localized: "Receive") : String(localized: "Transmit"),
                tint: tint,
                trailing: compact ? nil : hintLabel
            )
            let (metric, val, unit) = MacMonitorUI.makeMetricRow()
            if compact {
                val.font = .monospacedDigitSystemFont(ofSize: 22, weight: .semibold)
                unit.font = .systemFont(ofSize: 11.5, weight: .medium)
            }
            valueLabel = val; unitLabel = unit
            spark.onHoverIndex = { [weak self] idx in self?.hoveredIndex = idx; self?.refresh() }
            collectingLabel.font = .systemFont(ofSize: 10.5); collectingLabel.textColor = RXNativeColor.inkTertiary

            header.translatesAutoresizingMaskIntoConstraints = false
            metric.translatesAutoresizingMaskIntoConstraints = false
            spark.translatesAutoresizingMaskIntoConstraints = false
            collectingLabel.translatesAutoresizingMaskIntoConstraints = false
            addSubview(header); addSubview(metric); addSubview(spark); addSubview(collectingLabel)
            if compact {
                hintLabel.translatesAutoresizingMaskIntoConstraints = false
                addSubview(hintLabel)
                NSLayoutConstraint.activate([
                    heightAnchor.constraint(equalToConstant: cardHeight),
                    header.leadingAnchor.constraint(equalTo: leadingAnchor, constant: RX.Space.s3),
                    header.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -RX.Space.s3),
                    header.topAnchor.constraint(equalTo: topAnchor, constant: RX.Space.s3),
                    metric.leadingAnchor.constraint(equalTo: leadingAnchor, constant: RX.Space.s3),
                    metric.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -RX.Space.s3),
                    metric.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 2),
                    hintLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: RX.Space.s3),
                    hintLabel.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -RX.Space.s3),
                    hintLabel.topAnchor.constraint(equalTo: metric.bottomAnchor, constant: 1),
                    spark.leadingAnchor.constraint(equalTo: leadingAnchor),
                    spark.trailingAnchor.constraint(equalTo: trailingAnchor),
                    spark.topAnchor.constraint(greaterThanOrEqualTo: hintLabel.bottomAnchor, constant: 6),
                    spark.bottomAnchor.constraint(equalTo: bottomAnchor),
                    spark.heightAnchor.constraint(equalToConstant: 46),
                    collectingLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: RX.Space.s3),
                    collectingLabel.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -8),
                ])
            } else {
                NSLayoutConstraint.activate([
                    heightAnchor.constraint(equalToConstant: cardHeight),
                    header.leadingAnchor.constraint(equalTo: leadingAnchor, constant: RX.Space.s4),
                    header.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -RX.Space.s4),
                    header.topAnchor.constraint(equalTo: topAnchor, constant: RX.Space.s4),
                    metric.leadingAnchor.constraint(equalTo: leadingAnchor, constant: RX.Space.s4),
                    metric.topAnchor.constraint(equalTo: header.bottomAnchor, constant: RX.Space.s1),
                    spark.leadingAnchor.constraint(equalTo: leadingAnchor),
                    spark.trailingAnchor.constraint(equalTo: trailingAnchor),
                    spark.topAnchor.constraint(greaterThanOrEqualTo: metric.bottomAnchor, constant: 8),
                    spark.bottomAnchor.constraint(equalTo: bottomAnchor),
                    spark.heightAnchor.constraint(equalToConstant: cardHeight * 0.44),
                    collectingLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: RX.Space.s4),
                    collectingLabel.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -12),
                ])
            }
        }

        override public func refresh() {
            guard let session else { return }
            let isRx = direction == .receive
            let tint = isRx ? RXNativeColor.series2 : RXNativeColor.accent
            let samples = isRx ? session.history.receive : session.history.transmit
            let current = Double(isRx ? session.status.totalReceivePerSecond : session.status.totalTransmitPerSecond)
            let shown = hoveredIndex.flatMap { samples.indices.contains($0) ? samples[$0] : nil } ?? current
            let rate = RXFormat.rate(shown)
            valueLabel.rxSetNumericText(rate.value)
            unitLabel.stringValue = rate.unit
            if let idx = hoveredIndex, idx < session.history.timestamps.count {
                hintLabel.stringValue = session.history.timestamps[idx].formatted(date: .omitted, time: .standard)
                hintLabel.textColor = tint
            } else if let peak = samples.max(), peak > 0 {
                hintLabel.rxSetNumericText(String(localized: "peak \(RXFormat.rateString(peak))"))
                hintLabel.textColor = RXNativeColor.inkSecondary
            } else {
                hintLabel.stringValue = ""
            }
            spark.update(samples: samples, color: tint)
            collectingLabel.isHidden = samples.count >= 2
        }
    }

    // MARK: - Network Card

    @MainActor
    public final class NetworkCardNSView: MonitorCardBaseNSView {
        private let initialLimit: Int?
        private var isExpanded = false
        private let countLabel = NSTextField(labelWithString: "")
        private let listStack = NSStackView()
        private let toggleButton = RXNativeButton(title: "", style: .secondary, size: .small)

        public init(session: MonitorSession, initialLimit: Int? = 6) {
            self.initialLimit = initialLimit
            super.init(session: session)
            build()
            refresh()
        }

        private func build() {
            countLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .semibold)
            countLabel.textColor = RXNativeColor.inkSecondary
            let (header, _, _, _) = MacMonitorUI.makeHeader(icon: "network", title: String(localized: "Network"), tint: RXNativeColor.series2, trailing: countLabel)
            listStack.orientation = .vertical; listStack.alignment = .leading; listStack.spacing = RX.Space.s3
            listStack.setContentHuggingPriority(.required, for: .vertical)

            toggleButton.target = self
            toggleButton.action = #selector(toggleExpanded)
            toggleButton.isHidden = true

            let stack = NSStackView(views: [header, listStack, toggleButton])
            stack.orientation = .vertical; stack.alignment = .leading; stack.spacing = RX.Space.s3
            header.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
            listStack.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
            MacMonitorUI.pinStack(stack, in: self)
        }

        @objc private func toggleExpanded() {
            isExpanded.toggle()
            refresh()
        }

        override public func refresh() {
            guard let session else { return }
            let elements = session.status.network.elements.sorted { ($0.rxBytesPerSec + $0.txBytesPerSec) > ($1.rxBytesPerSec + $1.txBytesPerSec) }
            let peak = Double(max(1, elements.map { max($0.rxBytesPerSec, $0.txBytesPerSec) }.max() ?? 1))
            let hasOverflow = initialLimit.map { elements.count > $0 } ?? false
            let shown = if let limit = initialLimit, !isExpanded, elements.count > limit {
                Array(elements.prefix(limit))
            } else {
                elements
            }

            if elements.count > 1 {
                countLabel.stringValue = isExpanded || !hasOverflow ? "\(elements.count)" : "\(shown.count) / \(elements.count)"
                countLabel.isHidden = false
            } else {
                countLabel.isHidden = true
            }

            if hasOverflow {
                toggleButton.isHidden = false
                toggleButton.title = isExpanded
                    ? String(localized: "Show fewer")
                    : String(localized: "Show all \(elements.count) interfaces")
            } else {
                toggleButton.isHidden = true
            }

            for sub in listStack.arrangedSubviews { listStack.removeArrangedSubview(sub); sub.removeFromSuperview() }
            if shown.isEmpty {
                let empty = NSTextField(labelWithString: String(localized: "No data"))
                empty.font = RXNativeFont.help; empty.textColor = RXNativeColor.inkSecondary
                listStack.addArrangedSubview(empty)
                return
            }
            for el in shown {
                let dev = NSTextField(labelWithString: el.device)
                dev.font = RXNativeFont.mono
                dev.textColor = RXNativeColor.ink
                dev.lineBreakMode = .byTruncatingMiddle
                dev.toolTip = el.device
                dev.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
                let val = NSTextField(labelWithString: "↓ \(RXFormat.rateString(Double(el.rxBytesPerSec))) · ↑ \(RXFormat.rateString(Double(el.txBytesPerSec)))")
                val.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium); val.textColor = RXNativeColor.inkSecondary
                val.setContentHuggingPriority(.required, for: .horizontal)
                val.setContentCompressionResistancePriority(.required, for: .horizontal)
                let top = NSStackView(views: [dev, NSView(), val])
                top.orientation = .horizontal; top.alignment = .centerY; top.spacing = 8
                let bar = MacMonitorBarView()
                bar.update(height: 7) { _ in
                    ([
                        .init(fraction: Double(el.rxBytesPerSec) / peak / 2, color: RXNativeColor.series2.cgColor),
                        .init(fraction: Double(el.txBytesPerSec) / peak / 2, color: RXNativeColor.accent.cgColor),
                    ], RXNativeColor.surfaceSunken, 0, false)
                }
                let row = NSStackView(views: [top, bar])
                row.orientation = .vertical; row.alignment = .leading; row.spacing = 5
                top.widthAnchor.constraint(equalTo: row.widthAnchor).isActive = true
                bar.widthAnchor.constraint(equalTo: row.widthAnchor).isActive = true
                listStack.addArrangedSubview(row)
                row.widthAnchor.constraint(equalTo: listStack.widthAnchor).isActive = true
            }
        }
    }

    // MARK: - Graphics Card

    @MainActor
    public final class GraphicsCardNSView: MonitorCardBaseNSView {
        private var titleCaps = NSTextField(labelWithString: "")
        private let driverLabel = NSTextField(labelWithString: "")
        private let listStack = NSStackView()

        override public init(session: MonitorSession) {
            super.init(session: session)
            build()
            refresh()
        }

        private func build() {
            driverLabel.font = RXNativeFont.help; driverLabel.textColor = RXNativeColor.inkSecondary
            let (header, _, _, caps) = MacMonitorUI.makeHeader(icon: "display", title: String(localized: "Graphics"), tint: RXNativeColor.accent, trailing: driverLabel)
            titleCaps = caps
            listStack.orientation = .vertical; listStack.alignment = .leading; listStack.spacing = RX.Space.s3
            let stack = NSStackView(views: [header, listStack])
            stack.orientation = .vertical; stack.alignment = .leading; stack.spacing = RX.Space.s2
            header.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
            listStack.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
            MacMonitorUI.pinStack(stack, in: self)
        }

        override public func refresh() {
            guard let session else { return }
            guard let graphics = session.status.graphics, !graphics.units.isEmpty else {
                isHidden = true
                return
            }
            isHidden = false
            titleCaps.stringValue = (graphics.units.count == 1 ? String(localized: "Graphics · 1 GPU") : String(localized: "Graphics · \(graphics.units.count) GPUs")).uppercased()
            driverLabel.stringValue = String(localized: "Driver \(graphics.version)")
            for sub in listStack.arrangedSubviews { listStack.removeArrangedSubview(sub); sub.removeFromSuperview() }
            for unit in graphics.units {
                let name = NSTextField(labelWithString: unit.name); name.font = RXNativeFont.bodyStrong; name.textColor = RXNativeColor.ink
                let fan = NSTextField(labelWithString: String(localized: "Fan \(unit.fan_speed)")); fan.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular); fan.textColor = RXNativeColor.inkSecondary
                let head = NSStackView(views: [name, NSView(), fan]); head.orientation = .horizontal
                func lBar(_ title: String, pct: Double, base: NSColor) -> NSStackView {
                    let t = MacMonitorUI.makeCaps(title); t.widthAnchor.constraint(equalToConstant: 40).isActive = true
                    let b = MacMonitorBarView(); let c = RXNativeColor.usage(pct, base: base)
                    b.update(height: 7) { _ in ([.init(fraction: pct / 100, color: c.cgColor)], RXNativeColor.surfaceSunken, 0, false) }
                    let p = NSTextField(labelWithString: "\(RXFormat.percent(pct))%"); p.font = .monospacedDigitSystemFont(ofSize: 12, weight: .semibold); p.alignment = .right; p.widthAnchor.constraint(equalToConstant: 40).isActive = true
                    let r = NSStackView(views: [t, b, p]); r.orientation = .horizontal; r.alignment = .centerY; r.spacing = 8
                    return r
                }
                let vram = unit.memory.total > 0 ? Double(unit.memory.used / unit.memory.total) * 100 : 0
                let gpuRow = lBar("GPU", pct: Double(unit.utilization.gpu_util), base: RXNativeColor.accent)
                let vramRow = lBar("VRAM", pct: vram, base: RXNativeColor.series2)
                let block = NSStackView(views: [head, gpuRow, vramRow])
                block.orientation = .vertical; block.alignment = .leading; block.spacing = 6
                head.widthAnchor.constraint(equalTo: block.widthAnchor).isActive = true
                gpuRow.widthAnchor.constraint(equalTo: block.widthAnchor).isActive = true
                vramRow.widthAnchor.constraint(equalTo: block.widthAnchor).isActive = true
                listStack.addArrangedSubview(block)
                block.widthAnchor.constraint(equalTo: listStack.widthAnchor).isActive = true
            }
        }
    }

    // MARK: - Facts / Placeholder / Dashboard

    @MainActor
    public final class MonitorFactsNSView: MonitorCardBaseNSView {
        private let redactAddress: Bool
        private let hostnameVal = NSTextField(labelWithString: "—")
        private let osBadge = NSView()
        private let osIcon = NSImageView()
        private let osVal = NSTextField(labelWithString: "—")
        private let uptimeVal = NSTextField(labelWithString: "—")
        private let addrVal = NSTextField(labelWithString: "—")

        public init(session: MonitorSession, redactAddress: Bool) {
            self.redactAddress = redactAddress
            super.init(session: session)
            cornerRadius = RX.Radius.lg
            osBadge.wantsLayer = true
            osBadge.layer?.cornerRadius = 5
            osBadge.layer?.cornerCurve = .continuous
            osBadge.layer?.borderWidth = 0.5
            osBadge.translatesAutoresizingMaskIntoConstraints = false
            osIcon.imageScaling = .scaleProportionallyUpOrDown
            osIcon.translatesAutoresizingMaskIntoConstraints = false
            osBadge.addSubview(osIcon)
            osBadge.isHidden = true
            NSLayoutConstraint.activate([
                osBadge.widthAnchor.constraint(equalToConstant: 20),
                osBadge.heightAnchor.constraint(equalToConstant: 20),
                osIcon.widthAnchor.constraint(equalToConstant: 13),
                osIcon.heightAnchor.constraint(equalToConstant: 13),
                osIcon.centerXAnchor.constraint(equalTo: osBadge.centerXAnchor),
                osIcon.centerYAnchor.constraint(equalTo: osBadge.centerYAnchor),
            ])
            func item(_ title: String, _ field: NSTextField, mono: Bool = false, leadingView: NSView? = nil) -> NSStackView {
                let cap = MacMonitorUI.makeCaps(title)
                field.font = mono ? RXNativeFont.mono : RXNativeFont.body
                field.textColor = RXNativeColor.ink
                field.maximumNumberOfLines = 0
                field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
                let valueView: NSView
                if let leadingView {
                    let h = NSStackView(views: [leadingView, field])
                    h.orientation = .horizontal; h.alignment = .centerY; h.spacing = 6
                    valueView = h
                } else {
                    valueView = field
                }
                let s = NSStackView(views: [cap, valueView])
                s.orientation = .vertical; s.alignment = .leading; s.spacing = 3
                return s
            }
            let row = NSStackView(views: [
                item(String(localized: "Hostname"), hostnameVal),
                item(String(localized: "OS"), osVal, leadingView: osBadge),
                item(String(localized: "Uptime"), uptimeVal),
                item(String(localized: "Address"), addrVal, mono: true),
            ])
            row.orientation = .horizontal; row.distribution = .fillEqually; row.alignment = .top; row.spacing = RX.Space.s4
            row.translatesAutoresizingMaskIntoConstraints = false
            addSubview(row)
            NSLayoutConstraint.activate([
                row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: RX.Space.s4),
                row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -RX.Space.s4),
                row.topAnchor.constraint(equalTo: topAnchor, constant: RX.Space.s3),
                row.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -RX.Space.s3),
            ])
            refresh()
        }

        override public func refresh() {
            guard let session else { return }
            let sys = session.status.system
            hostnameVal.stringValue = sys.hostname.isEmpty ? "—" : sys.hostname
            osVal.stringValue = sys.releaseName.isEmpty ? "—" : sys.releaseName
            if let img = OSLogo.platformImage(for: sys.releaseName) {
                let tint = OSLogo.platformTintColor(for: sys.releaseName)
                osIcon.image = img
                osIcon.contentTintColor = tint
                osBadge.layer?.backgroundColor = tint.withAlphaComponent(0.14).cgColor
                osBadge.layer?.borderColor = tint.withAlphaComponent(0.24).cgColor
                osBadge.toolTip = sys.releaseName
                osBadge.isHidden = false
            } else {
                osBadge.isHidden = true
            }
            uptimeVal.stringValue = RXFormat.duration(sys.uptimeSec)
            addrVal.stringValue = redactAddress ? "••••••" : session.machine.remoteAddress
        }
    }

    @MainActor
    public final class MonitorPlaceholderNSView: MonitorCardBaseNSView {
        private let retry: (() -> Void)?
        private let iconView = NSImageView()
        private let titleLabel = NSTextField(labelWithString: "")
        private let subLabel = NSTextField(wrappingLabelWithString: "")
        private let retryButton = RXNativeButton(title: String(localized: "Try Again"), style: .primary)

        public init(session: MonitorSession, retry: (() -> Void)? = nil) {
            self.retry = retry
            super.init(session: session)
            iconView.symbolConfiguration = .init(pointSize: 22, weight: .semibold)
            titleLabel.font = RXNativeFont.bodyStrong; titleLabel.textColor = RXNativeColor.ink; titleLabel.alignment = .center
            subLabel.font = RXNativeFont.help; subLabel.textColor = RXNativeColor.inkSecondary; subLabel.alignment = .center
            retryButton.target = self; retryButton.action = #selector(retryTapped)
            let stack = NSStackView(views: [iconView, titleLabel, subLabel, retryButton])
            stack.orientation = .vertical; stack.alignment = .centerX; stack.spacing = RX.Space.s2
            MacMonitorUI.pinStack(stack, in: self, padding: 36)
            refresh()
        }

        @objc private func retryTapped() { retry?() }

        override public func refresh() {
            guard let session else { return }
            switch session.phase {
            case let .failed(msg):
                iconView.image = NSImage(systemSymbolName: "exclamationmark.triangle", accessibilityDescription: nil)
                iconView.contentTintColor = RXNativeColor.danger
                titleLabel.stringValue = String(localized: "Can't connect")
                subLabel.stringValue = msg
                retryButton.isHidden = retry == nil
            case .closed:
                iconView.image = NSImage(systemSymbolName: "waveform.path.ecg", accessibilityDescription: nil)
                iconView.contentTintColor = RXNativeColor.inkSecondary
                titleLabel.stringValue = String(localized: "Monitor closed")
                subLabel.stringValue = ""
                retryButton.isHidden = true
            default:
                iconView.image = NSImage(systemSymbolName: "waveform.path.ecg", accessibilityDescription: nil)
                iconView.contentTintColor = RXNativeColor.accent
                titleLabel.stringValue = String(localized: "Connecting…")
                subLabel.stringValue = String(localized: "Establishing SSH telemetry stream…")
                retryButton.isHidden = true
            }
        }
    }

    @MainActor
    public final class MonitorDashboardNSView: NSView {
        private let left = NSStackView()
        private let right = NSStackView()
        private var twoColConstraints: [NSLayoutConstraint] = []
        private var oneColConstraints: [NSLayoutConstraint] = []
        private var twoColumns: Bool?

        public init(session: MonitorSession) {
            super.init(frame: .zero)
            let tpRow = NSStackView(views: [
                ThroughputCardNSView(session: session, direction: .receive),
                ThroughputCardNSView(session: session, direction: .transmit),
            ])
            tpRow.orientation = .horizontal; tpRow.distribution = .fillEqually; tpRow.spacing = RX.Space.s4
            tpRow.setContentHuggingPriority(.required, for: .vertical)

            left.orientation = .vertical; left.alignment = .leading; left.spacing = RX.Space.s4
            left.setContentHuggingPriority(.required, for: .vertical)
            left.setContentCompressionResistancePriority(.required, for: .vertical)
            left.translatesAutoresizingMaskIntoConstraints = false
            for card in [SystemCardNSView(session: session), ProcessorCardNSView(session: session), MemoryCardNSView(session: session), DiskCardNSView(session: session)] {
                left.addArrangedSubview(card)
                card.widthAnchor.constraint(equalTo: left.widthAnchor).isActive = true
            }

            right.orientation = .vertical; right.alignment = .leading; right.spacing = RX.Space.s4
            right.setContentHuggingPriority(.required, for: .vertical)
            right.setContentCompressionResistancePriority(.required, for: .vertical)
            right.translatesAutoresizingMaskIntoConstraints = false
            for card in [tpRow, NetworkCardNSView(session: session, initialLimit: 6), GraphicsCardNSView(session: session)] {
                right.addArrangedSubview(card)
                card.widthAnchor.constraint(equalTo: right.widthAnchor).isActive = true
            }

            addSubview(left)
            addSubview(right)

            // Low-priority zero height pulls `bottomAnchor` tightly against
            // max(left.bottom, right.bottom) without ever coupling or stretching
            // the shorter column's cards.
            let hugHeight = heightAnchor.constraint(equalToConstant: 0)
            hugHeight.priority = .defaultLow

            twoColConstraints = [
                left.leadingAnchor.constraint(equalTo: leadingAnchor),
                left.topAnchor.constraint(equalTo: topAnchor),
                right.trailingAnchor.constraint(equalTo: trailingAnchor),
                right.topAnchor.constraint(equalTo: topAnchor),
                right.leadingAnchor.constraint(equalTo: left.trailingAnchor, constant: RX.Space.s4),
                left.widthAnchor.constraint(equalTo: right.widthAnchor),
                bottomAnchor.constraint(greaterThanOrEqualTo: left.bottomAnchor),
                bottomAnchor.constraint(greaterThanOrEqualTo: right.bottomAnchor),
                hugHeight,
            ]

            oneColConstraints = [
                left.leadingAnchor.constraint(equalTo: leadingAnchor),
                left.trailingAnchor.constraint(equalTo: trailingAnchor),
                left.topAnchor.constraint(equalTo: topAnchor),
                right.leadingAnchor.constraint(equalTo: leadingAnchor),
                right.trailingAnchor.constraint(equalTo: trailingAnchor),
                right.topAnchor.constraint(equalTo: left.bottomAnchor, constant: RX.Space.s4),
                right.bottomAnchor.constraint(equalTo: bottomAnchor),
            ]

            twoColumns = true
            NSLayoutConstraint.activate(twoColConstraints)
        }

        @available(*, unavailable)
        public required init?(coder _: NSCoder) { fatalError() }

        override public func layout() {
            let wantTwo = bounds.width == 0 ? true : (bounds.width >= 760)
            if wantTwo != twoColumns {
                twoColumns = wantTwo
                if wantTwo {
                    NSLayoutConstraint.deactivate(oneColConstraints)
                    NSLayoutConstraint.activate(twoColConstraints)
                } else {
                    NSLayoutConstraint.deactivate(twoColConstraints)
                    NSLayoutConstraint.activate(oneColConstraints)
                }
            }
            super.layout()
        }
    }
#endif
