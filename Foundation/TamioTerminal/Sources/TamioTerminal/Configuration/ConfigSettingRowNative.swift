//
//  ConfigSettingRowNative.swift
//  TamioTerminal
//
//  Pure AppKit and pure UIKit implementations of `ConfigSettingRow`, directly
//  mounting every native Ghostty configuration widget with zero nested
//  `NSHostingView` / `UIHostingController` instances.
//

#if os(macOS)
    import AppKit
#else
    import UIKit
#endif
import Combine
import Foundation
import TamioDesign

@MainActor
enum ConfigSettingRowMetrics {
    static func widgetType(_ setting: ConfigSetting) -> String {
        setting.widget?.type ?? (setting.repeatable == true ? "repeatable-text" : "text")
    }

    static func isStacked(_ setting: ConfigSetting) -> Bool {
        if setting.key == "keybind" { return true }
        if setting.key.hasPrefix("font-family") { return false }
        if setting.key.hasPrefix("font-variation") || setting.key == "font-feature" || setting.key == "font-codepoint-map" {
            return true
        }
        return ["theme", "palette", "repeatable-text", "feature-list"].contains(widgetType(setting))
    }

    static func effectiveValue(_ setting: ConfigSetting, model: ConfigEditorModel) -> String {
        let raw = model.document.overrides[setting.key]?.first ?? model.document.text(setting.key)
        return raw.isEmpty ? (setting.defaultValue.values.first ?? "") : raw
    }

    static func rawValue(_ setting: ConfigSetting, model: ConfigEditorModel) -> String {
        model.document.overrides[setting.key]?.first ?? model.document.text(setting.key)
    }

    static func rangeHelp(_ widget: ConfigWidget?) -> String {
        switch (widget?.min, widget?.max) {
        case let (min?, max?): String(format: ConfigLayout.tr("range.from_to", default: "From %@ to %@"), min.formatted(), max.formatted())
        case let (min?, nil): String(format: ConfigLayout.tr("range.at_least", default: "At least %@"), min.formatted())
        case let (nil, max?): String(format: ConfigLayout.tr("range.at_most", default: "At most %@"), max.formatted())
        default: ConfigLayout.tr("range.adjust", default: "Adjust")
        }
    }

    static func featureIsOn(_ feature: ConfigFeature, raw: String) -> Bool {
        if raw == "true" || raw == "false" { return raw == "true" }
        var result = feature.defaultValue
        for token in raw.components(separatedBy: ",").map({ $0.trimmingCharacters(in: .whitespaces) }) {
            if token == feature.id { result = true }
            if token == "no-" + feature.id { result = false }
        }
        return result
    }

    static func featureToggled(_ feature: ConfigFeature, features: [ConfigFeature], raw: String) -> String {
        var state = Dictionary(uniqueKeysWithValues: features.map { ($0.id, featureIsOn($0, raw: raw)) })
        state[feature.id] = !(state[feature.id] ?? feature.defaultValue)
        return features.filter { state[$0.id] != $0.defaultValue }
            .map { state[$0.id] == true ? $0.id : "no-" + $0.id }
            .joined(separator: ",")
    }

    static func docURL(_ setting: ConfigSetting) -> URL? {
        URL(string: "https://ghostty.org/docs/config/reference#" + setting.key)
    }

    static func pillItem(settingKey: String, option: ConfigOption) -> RXMailPickerItem {
        let title = ConfigLayout.optionName(settingKey, value: option.value, fallback: option.name)
        let (symbol, tint) = pillVisual(for: option.value)
        return RXMailPickerItem(
            id: option.value,
            title: title,
            systemImage: symbol,
            tint: tint,
            showsTitleWhenUnselected: true
        )
    }

    private static func pillVisual(for raw: String) -> (String, RXPlatformColor) {
        let v = raw.lowercased()
        switch v {
        case "true", "always", "allow", "visible":
            return ("checkmark.circle.fill", RXNativeColor.success)
        case "false", "never", "deny", "hidden":
            return ("xmark.circle.fill", RXNativeColor.inkSecondary)
        case "ask", "detect", "on-demand", "after-first", "unfocused":
            return ("questionmark.circle.fill", RXNativeColor.warning)
        case "", "default", "auto", "system":
            return ("sparkles", RXNativeColor.accent)
        case "top":
            return ("arrow.up.to.line", RXNativeColor.series2)
        case "bottom":
            return ("arrow.down.to.line", RXNativeColor.series2)
        case "current":
            return ("scope", RXNativeColor.series2)
        case "end":
            return ("arrow.right.to.line", RXNativeColor.series2)
        case "new-tab", "tabs":
            return ("plus.rectangle.on.rectangle", RXNativeColor.accent)
        case "new-window", "native":
            return ("macwindow", RXNativeColor.accent)
        case "move":
            return ("arrow.right.circle.fill", RXNativeColor.series2)
        case "remain":
            return ("pin.fill", RXNativeColor.accent)
        case "display-p3":
            return ("paintpalette.fill", RXNativeColor.accent)
        case "srgb":
            return ("circle.lefthalf.filled", RXNativeColor.series2)
        case "clipboard":
            return ("doc.on.clipboard", RXNativeColor.series2)
        case "unicode":
            return ("character.cursor.ibeam", RXNativeColor.accent)
        case "legacy":
            return ("clock.arrow.circlepath", RXNativeColor.warning)
        case "osc8":
            return ("link", RXNativeColor.accent)
        case "exclusive":
            return ("lock.fill", RXNativeColor.warning)
        case "none":
            return ("slash.circle", RXNativeColor.inkSecondary)
        case "8-bit":
            return ("8.circle.fill", RXNativeColor.series2)
        case "16-bit":
            return ("16.circle.fill", RXNativeColor.accent)
        default:
            return ("circle.fill", RXNativeColor.accent)
        }
    }
}

// MARK: - macOS AppKit Setting Row

#if os(macOS)
    @MainActor
    final class ConfigSettingRowNSView: NSView {
        private let model: ConfigEditorModel
        private let setting: ConfigSetting
        private let stacked: Bool
        private var cancellable: AnyCancellable?
        private var revision = 0
        private var query = ""
        private var helpPopover: NSPopover?

        private let titleLabel = NSTextField(labelWithString: "")
        private let summaryLabel = NSTextField(wrappingLabelWithString: "")
        private let helpButton = NSButton()
        private let resetButton = NSButton()
        private var widgetView: NSView!
        private var refreshWidget: ((Int, Bool) -> Void)?
        private var dynamicHeightProvider: ((CGFloat) -> CGFloat)?
        private var retainedHelpers: [AnyObject] = []

        init(model: ConfigEditorModel, setting: ConfigSetting, query: String) {
            self.model = model
            self.setting = setting
            self.query = query
            stacked = ConfigSettingRowMetrics.isStacked(setting)
            super.init(frame: .zero)
            setupUI()
            cancellable = model.scope(setting.key).$revision
                .receive(on: RunLoop.main)
                .sink { [weak self] rev in
                    self?.applyRevision(rev)
                }
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) { fatalError() }

        func configure(query: String, revision: Int) {
            if query != self.query {
                self.query = query
                updateTitle()
            }
            if revision != self.revision {
                applyRevision(revision)
            }
        }

        private func isDark() -> Bool {
            effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        }

        override func viewDidChangeEffectiveAppearance() {
            super.viewDidChangeEffectiveAppearance()
            refreshWidget?(revision, isDark())
        }

        private func applyRevision(_ rev: Int) {
            revision = rev
            let modified = model.document.overrides[setting.key] != nil
            resetButton.isEnabled = modified
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.15
                resetButton.animator().alphaValue = modified ? 1 : 0
            }
            refreshWidget?(rev, isDark())
            invalidateIntrinsicContentSize()
        }

        private func updateTitle() {
            let full = ConfigLayout.title(setting)
            let attr = NSMutableAttributedString(string: full, attributes: [
                .font: RXNativeFont.body,
                .foregroundColor: RXNativeColor.ink,
            ])
            let nsFull = full as NSString
            for token in query.split(whereSeparator: \.isWhitespace) {
                let range = nsFull.range(of: String(token), options: .caseInsensitive)
                if range.location != NSNotFound {
                    attr.addAttributes([
                        .foregroundColor: RXNativeColor.accent,
                        .underlineStyle: NSUnderlineStyle.single.rawValue,
                    ], range: range)
                }
            }
            titleLabel.attributedStringValue = attr
        }

        private func setupUI() {
            updateTitle()
            titleLabel.lineBreakMode = .byWordWrapping
            titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            titleLabel.toolTip = String(format: ConfigLayout.tr("help.ghostty_setting", default: "Ghostty setting: %@"), setting.key)

            let titleLine = NSStackView(views: [titleLabel])
            titleLine.orientation = .horizontal
            titleLine.alignment = .centerY
            titleLine.spacing = 6
            if setting.deprecated != nil {
                let badge = NSTextField(labelWithString: ConfigLayout.tr("badge.deprecated", default: "Deprecated"))
                badge.font = .systemFont(ofSize: 10, weight: .semibold)
                badge.textColor = RXNativeColor.warning
                let pill = NSView()
                pill.wantsLayer = true
                pill.layer?.cornerRadius = 5
                pill.layer?.backgroundColor = RXNativeColor.warning.withAlphaComponent(0.14).cgColor
                badge.translatesAutoresizingMaskIntoConstraints = false
                pill.addSubview(badge)
                NSLayoutConstraint.activate([
                    badge.leadingAnchor.constraint(equalTo: pill.leadingAnchor, constant: 5),
                    badge.trailingAnchor.constraint(equalTo: pill.trailingAnchor, constant: -5),
                    badge.topAnchor.constraint(equalTo: pill.topAnchor, constant: 2),
                    badge.bottomAnchor.constraint(equalTo: pill.bottomAnchor, constant: -2),
                ])
                titleLine.addArrangedSubview(pill)
            }

            let leftStack = NSStackView(views: [titleLine])
            leftStack.orientation = .vertical
            leftStack.alignment = .leading
            leftStack.spacing = 3
            let summary = ConfigLayout.summary(setting)
            if !summary.isEmpty {
                summaryLabel.stringValue = summary
                summaryLabel.font = RXNativeFont.help
                summaryLabel.textColor = RXNativeColor.inkSecondary
                summaryLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
                leftStack.addArrangedSubview(summaryLabel)
            }

            let helpImg = RXIcon.appKitImage("questionmark.circle") ?? NSImage(systemSymbolName: "questionmark.circle", accessibilityDescription: nil)
            helpImg?.isTemplate = true
            helpButton.image = helpImg
            helpButton.isBordered = false
            helpButton.bezelStyle = .inline
            helpButton.contentTintColor = RXNativeColor.inkSecondary
            helpButton.toolTip = String(format: ConfigLayout.tr("action.about_setting", default: "About %@"), ConfigLayout.title(setting))
            helpButton.setAccessibilityLabel(helpButton.toolTip)
            helpButton.target = self
            helpButton.action = #selector(toggleHelp)
            helpButton.setContentHuggingPriority(.required, for: .horizontal)

            let resetImg = RXIcon.appKitImage("arrow.counterclockwise") ?? NSImage(systemSymbolName: "arrow.counterclockwise", accessibilityDescription: nil)
            resetImg?.isTemplate = true
            resetButton.image = resetImg
            resetButton.isBordered = false
            resetButton.bezelStyle = .inline
            resetButton.contentTintColor = RXNativeColor.inkSecondary
            resetButton.toolTip = String(format: ConfigLayout.tr("help.reset_setting_default", default: "Reset %@ to its default"), ConfigLayout.title(setting))
            resetButton.setAccessibilityLabel(resetButton.toolTip)
            resetButton.target = self
            resetButton.action = #selector(resetTapped)
            resetButton.setContentHuggingPriority(.required, for: .horizontal)
            let modified = model.document.overrides[setting.key] != nil
            resetButton.isEnabled = modified
            resetButton.alphaValue = modified ? 1 : 0

            widgetView = makeWidget()
            if setting.disabled == true {
                Self.setEnabled(false, in: widgetView)
            }

            let rightControls = NSStackView()
            rightControls.orientation = .horizontal
            rightControls.alignment = .centerY
            rightControls.spacing = RX.Space.s2
            rightControls.translatesAutoresizingMaskIntoConstraints = false
            rightControls.setContentHuggingPriority(.required, for: .horizontal)
            rightControls.setContentCompressionResistancePriority(.required, for: .horizontal)
            if !stacked {
                rightControls.addArrangedSubview(widgetView)
            }
            rightControls.addArrangedSubview(helpButton)
            rightControls.addArrangedSubview(resetButton)

            leftStack.translatesAutoresizingMaskIntoConstraints = false
            leftStack.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

            let topRow = NSView()
            topRow.translatesAutoresizingMaskIntoConstraints = false
            topRow.addSubview(leftStack)
            topRow.addSubview(rightControls)

            var topConstraints: [NSLayoutConstraint] = [
                leftStack.leadingAnchor.constraint(equalTo: topRow.leadingAnchor),
                leftStack.trailingAnchor.constraint(lessThanOrEqualTo: rightControls.leadingAnchor, constant: -RX.Space.s4),
                leftStack.topAnchor.constraint(greaterThanOrEqualTo: topRow.topAnchor),
                leftStack.bottomAnchor.constraint(lessThanOrEqualTo: topRow.bottomAnchor),
                rightControls.trailingAnchor.constraint(equalTo: topRow.trailingAnchor),
                rightControls.topAnchor.constraint(greaterThanOrEqualTo: topRow.topAnchor),
                rightControls.bottomAnchor.constraint(lessThanOrEqualTo: topRow.bottomAnchor),
            ]
            if stacked {
                topConstraints.append(leftStack.topAnchor.constraint(equalTo: topRow.topAnchor))
                topConstraints.append(rightControls.topAnchor.constraint(equalTo: topRow.topAnchor))
            } else {
                topConstraints.append(leftStack.centerYAnchor.constraint(equalTo: topRow.centerYAnchor))
                topConstraints.append(rightControls.centerYAnchor.constraint(equalTo: topRow.centerYAnchor))
            }
            NSLayoutConstraint.activate(topConstraints)

            let root = NSStackView(views: [topRow])
            root.orientation = .vertical
            root.alignment = .leading
            root.spacing = RX.Space.s3
            root.translatesAutoresizingMaskIntoConstraints = false
            if stacked {
                root.addArrangedSubview(widgetView)
            }
            addSubview(root)

            var constraints = [
                heightAnchor.constraint(greaterThanOrEqualToConstant: RX.formRowMinHeight),
                root.leadingAnchor.constraint(equalTo: leadingAnchor),
                root.trailingAnchor.constraint(equalTo: trailingAnchor),
                root.topAnchor.constraint(equalTo: topAnchor, constant: 12),
                root.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -12),
                topRow.widthAnchor.constraint(equalTo: root.widthAnchor),
            ]
            if stacked {
                constraints.append(widgetView.widthAnchor.constraint(equalTo: root.widthAnchor))
            }
            NSLayoutConstraint.activate(constraints)
            refreshWidget?(revision, isDark())
        }

        private static func setEnabled(_ enabled: Bool, in view: NSView) {
            if let control = view as? NSControl { control.isEnabled = enabled }
            for sub in view.subviews { setEnabled(enabled, in: sub) }
        }

        private static func measureText(_ text: String, font: NSFont, width: CGFloat) -> CGFloat {
            guard !text.isEmpty else { return 0 }
            let rect = (text as NSString).boundingRect(
                with: NSSize(width: max(80, width), height: .greatestFiniteMagnitude),
                options: [.usesLineFragmentOrigin, .usesFontLeading],
                attributes: [.font: font]
            )
            return ceil(rect.height)
        }

        private func estimatedRightReserveWidth() -> CGFloat {
            if stacked { return 52 }
            let type = ConfigSettingRowMetrics.widgetType(setting)
            if setting.key.hasPrefix("font-family") || setting.key.hasPrefix("font-style") {
                return 260
            }
            switch type {
            case "switch": return 96
            case "range": return 260
            case "pill", "dropdown": return 260
            case "color", "custom-color", "number", "custom-number", "duration", "number-units", "dual-number", "scroll-multiplier":
                return 280
            default:
                return 300
            }
        }

        func preferredHeight(forWidth width: CGFloat) -> CGFloat {
            // Pure text/metric measurement: calling `fittingSize`, activating
            // temporary constraints, or calling `layoutSubtreeIfNeeded()` inside
            // SwiftUI's `sizeThatFits` triggers `_postWindowNeedsUpdateConstraints`
            // / `AG::precondition_failure` on live wrapping `NSTextField`s.
            let w = max(200, width)
            let rightReserve = min(w * 0.55, estimatedRightReserveWidth())
            let textW = max(120, w - rightReserve - RX.Space.s4)
            let titleH = Self.measureText(ConfigLayout.title(setting), font: RXNativeFont.body, width: textW)
            let summary = ConfigLayout.summary(setting)
            let summaryH = summary.isEmpty ? 0 : (3 + Self.measureText(summary, font: RXNativeFont.help, width: textW))
            let leftH = max(20, titleH + summaryH)
            if stacked {
                let topH = max(24, leftH)
                let widgetH = dynamicHeightProvider?(w) ?? max(32, widgetView.fittingSize.height)
                return max(RX.formRowMinHeight, ceil(24 + topH + RX.Space.s3 + widgetH))
            }
            let controlH: CGFloat = 30
            return max(RX.formRowMinHeight, ceil(24 + max(leftH, controlH)))
        }

        @objc private func resetTapped() {
            model.reset(setting.key)
        }

        @objc private func toggleHelp() {
            if let pop = helpPopover, pop.isShown {
                pop.performClose(nil)
                return
            }
            let pop = NSPopover()
            pop.behavior = .transient
            pop.contentViewController = ConfigSettingHelpMacController(setting: setting)
            pop.show(relativeTo: helpButton.bounds, of: helpButton, preferredEdge: .minY)
            helpPopover = pop
        }

        // MARK: Native Widget Factory

        private func setRaw(_ newValue: String) {
            let key = setting.key
            model.edit { $0.set(key, [newValue]) }
        }

        private func makeWidget() -> NSView {
            switch setting.key {
            case "font-family":
                let v = ConfigFontFamilyEditorNSView(model: model, key: setting.key, placeholder: ConfigLayout.tr("placeholder.builtin_font", default: "Built-in (JetBrains Mono)"))
                refreshWidget = { rev, _ in v.configure(revision: rev) }
                return v
            case "font-family-bold", "font-family-italic", "font-family-bold-italic":
                let v = ConfigFontFamilyEditorNSView(model: model, key: setting.key, placeholder: ConfigLayout.tr("placeholder.same_as_main_font", default: "Same as main font"))
                refreshWidget = { rev, _ in v.configure(revision: rev) }
                return v
            case "font-style", "font-style-bold", "font-style-italic", "font-style-bold-italic":
                let v = ConfigFontStylePickerNSView(model: model, key: setting.key)
                refreshWidget = { rev, _ in v.configure(revision: rev) }
                return v
            case "scrollback-limit", "image-storage-limit":
                let fallback = setting.defaultValue.values.first ?? "0"
                let v = ConfigByteInputNSView()
                v.onChange = { [weak self] in self?.setRaw($0) }
                refreshWidget = { [weak self] _, _ in
                    guard let self else { return }
                    v.configure(value: ConfigSettingRowMetrics.rawValue(self.setting, model: self.model), fallback: fallback)
                }
                return v
            case "font-feature":
                let v = ConfigFontFeatureEditorNSView(model: model)
                refreshWidget = { rev, _ in v.configure(revision: rev) }
                dynamicHeightProvider = { width in v.preferredHeight(forWidth: width) }
                return v
            case "font-variation", "font-variation-bold", "font-variation-italic", "font-variation-bold-italic":
                let v = ConfigFontVariationEditorNSView(model: model, key: setting.key)
                refreshWidget = { rev, _ in v.configure(revision: rev) }
                return v
            case "font-codepoint-map":
                let v = ConfigCodepointMapNSView(model: model)
                refreshWidget = { rev, _ in v.configure(revision: rev) }
                return v
            default:
                return makeCatalogWidget()
            }
        }

        private func makeCatalogWidget() -> NSView {
            let widget = setting.widget
            let type = ConfigSettingRowMetrics.widgetType(setting)
            switch type {
            case "switch":
                let sw = NSSwitch()
                let cb = CallbackSwitch(sw) { [weak self] on in self?.setRaw(String(on)) }
                retainedHelpers.append(cb)
                refreshWidget = { [weak self] _, _ in
                    guard let self else { return }
                    sw.state = ConfigSettingRowMetrics.effectiveValue(self.setting, model: self.model).lowercased() == "true" ? .on : .off
                }
                return cb.view
            case "range":
                let minV = widget?.min ?? 0
                let maxV = widget?.max ?? 1
                let step = widget?.step ?? 0.01
                let readout = NSTextField(labelWithString: "")
                readout.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
                readout.textColor = RXNativeColor.inkSecondary
                readout.alignment = .right
                readout.translatesAutoresizingMaskIntoConstraints = false
                readout.widthAnchor.constraint(equalToConstant: 44).isActive = true
                let holder = SliderRowHolder(min: minV, max: maxV, step: step, readout: readout) { [weak self] formatted in
                    self?.setRaw(formatted)
                }
                retainedHelpers.append(holder)
                refreshWidget = { [weak self] _, _ in
                    guard let self else { return }
                    let val = Double(ConfigSettingRowMetrics.effectiveValue(self.setting, model: self.model)) ?? minV
                    holder.setValue(val)
                }
                return holder.stack
            case "pill" where (widget?.options ?? []).count <= 4 && !(widget?.options ?? []).isEmpty:
                let options = widget?.options ?? []
                let seg = SegmentedHolder(settingKey: setting.key, options: options) { [weak self] val in
                    self?.setRaw(val)
                }
                retainedHelpers.append(seg)
                refreshWidget = { [weak self] _, _ in
                    guard let self else { return }
                    seg.select(ConfigSettingRowMetrics.effectiveValue(self.setting, model: self.model))
                }
                return seg.control
            case "dropdown", "pill":
                let options = widget?.options ?? []
                let allowEmpty = options.contains { $0.value.isEmpty }
                let popup = PopupOptionHolder(settingKey: setting.key, options: options, allowEmpty: allowEmpty) { [weak self] next in
                    guard let self else { return }
                    if next.isEmpty, !allowEmpty {
                        self.model.reset(self.setting.key)
                    } else {
                        self.setRaw(next)
                    }
                }
                retainedHelpers.append(popup)
                refreshWidget = { [weak self] _, _ in
                    guard let self else { return }
                    popup.select(ConfigSettingRowMetrics.rawValue(self.setting, model: self.model))
                }
                return popup.popup
            case "color":
                return makeColorWidget(isCustom: false, presets: nil)
            case "custom-color":
                return makeColorWidget(isCustom: true, presets: widget?.presets)
            case "number":
                return makeNumericWidget(widget: widget, presets: nil)
            case "custom-number":
                return makeNumericWidget(widget: widget, presets: widget?.presets)
            case "theme":
                let v = ConfigThemePickerNSView()
                v.onChange = { [weak self] in self?.setRaw($0) }
                v.onClear = { [weak self] in self?.model.reset("theme") }
                refreshWidget = { [weak self] _, _ in
                    guard let self else { return }
                    v.configure(value: ConfigSettingRowMetrics.rawValue(self.setting, model: self.model))
                }
                dynamicHeightProvider = { width in v.preferredHeight(forWidth: width) }
                return v
            case "palette":
                let v = ConfigPaletteEditorNSView(model: model)
                refreshWidget = { rev, dark in v.configure(dark: dark, revision: rev) }
                dynamicHeightProvider = { width in v.preferredHeight(forWidth: width) }
                return v
            case "repeatable-text":
                let v = ConfigRepeatableEditorNSView(model: model, key: setting.key, placeholder: ConfigLayout.tr("field.value", default: "Value"))
                refreshWidget = { rev, _ in v.configure(revision: rev) }
                return v
            case "feature-list":
                let features = widget?.features ?? []
                let wrap = ConfigChipWrapNSView()
                refreshWidget = { [weak self] _, _ in
                    guard let self else { return }
                    let raw = ConfigSettingRowMetrics.rawValue(self.setting, model: self.model)
                    wrap.setChips(features.map { feature in
                        (feature.label, ConfigSettingRowMetrics.featureIsOn(feature, raw: raw), feature.description, { [weak self] in
                            guard let self else { return }
                            let cur = ConfigSettingRowMetrics.rawValue(self.setting, model: self.model)
                            self.setRaw(ConfigSettingRowMetrics.featureToggled(feature, features: features, raw: cur))
                        })
                    })
                }
                dynamicHeightProvider = { width in wrap.requiredHeight(forWidth: width) }
                return wrap
            case "dual-number", "scroll-multiplier":
                let defaults = ConfigPairCodec.parse(setting.defaultValue.text, scroll: true).values
                let v = ConfigPairInputNSView(scroll: type == "scroll-multiplier", labels: widget?.labels ?? ["First", "Second"], scrollDefaults: defaults)
                v.onChange = { [weak self] in self?.setRaw($0) }
                refreshWidget = { [weak self] _, _ in
                    guard let self else { return }
                    v.configure(value: ConfigSettingRowMetrics.rawValue(self.setting, model: self.model))
                }
                return v
            case "duration":
                let v = ConfigDurationNSView()
                v.onChange = { [weak self] in self?.setRaw($0) }
                refreshWidget = { [weak self] _, _ in
                    guard let self else { return }
                    v.configure(value: ConfigSettingRowMetrics.rawValue(self.setting, model: self.model), allowEmpty: widget?.allowEmpty == true)
                }
                return v
            case "number-units":
                let v = ConfigUnitInputNSView(units: ["px", "%"])
                v.onChange = { [weak self] in self?.setRaw($0) }
                refreshWidget = { [weak self] _, _ in
                    guard let self else { return }
                    v.configure(value: ConfigSettingRowMetrics.rawValue(self.setting, model: self.model))
                }
                return v
            default:
                if setting.key == "keybind" {
                    let v = ConfigKeybindingListNSView(model: model)
                    refreshWidget = { rev, _ in v.configure(revision: rev) }
                    return v
                }
                let tf = ConfigPlainField(placeholder: widget?.placeholder ?? ConfigLayout.tr("placeholder.not_set", default: "Not set")) { [weak self] text in
                    self?.setRaw(text)
                }
                tf.translatesAutoresizingMaskIntoConstraints = false
                tf.widthAnchor.constraint(equalToConstant: 240).isActive = true
                refreshWidget = { [weak self] _, _ in
                    guard let self else { return }
                    let raw = ConfigSettingRowMetrics.rawValue(self.setting, model: self.model)
                    if tf.currentEditor() == nil, tf.stringValue != raw {
                        tf.stringValue = raw
                    }
                }
                return tf
            }
        }

        private func makeColorWidget(isCustom: Bool, presets: [ConfigOption]?) -> NSView {
            let status = NSTextField(labelWithString: "")
            status.font = RXNativeFont.help
            status.textColor = RXNativeColor.inkSecondary

            let holder = ColorWellHolder(isCustom: isCustom) { [weak self] hex in self?.setRaw(hex) }
            retainedHelpers.append(holder)
            var views: [NSView] = []
            if let presets, !presets.isEmpty {
                views.append(makePresetsButton(presets))
            }
            views.append(contentsOf: [status, holder.well, holder.hexField])
            let row = NSStackView(views: views)
            row.orientation = .horizontal
            row.alignment = .centerY
            row.spacing = RX.Space.s2
            refreshWidget = { [weak self] _, dark in
                guard let self else { return }
                let doc = self.model.document
                let hasOverride = doc.overrides[self.setting.key] != nil
                status.stringValue = hasOverride
                    ? ConfigLayout.tr("option.custom", default: "Custom")
                    : (doc.effectiveTheme(dark: dark) != nil ? ConfigLayout.tr("option.theme", default: "Theme") : ConfigLayout.tr("option.default", default: "Default"))
                let effectiveHex = doc.effectiveColor(self.setting.key, dark: dark)
                let fieldHex = isCustom ? ConfigSettingRowMetrics.rawValue(self.setting, model: self.model) : effectiveHex
                holder.update(swatchHex: effectiveHex, fieldText: fieldHex)
            }
            return row
        }

        private func makeNumericWidget(widget: ConfigWidget?, presets: [ConfigOption]?) -> NSView {
            let placeholder = widget?.placeholder ?? (setting.defaultValue.values.first ?? ConfigLayout.tr("option.default", default: "Default"))
            let holder = NumericHolder(placeholder: placeholder, min: widget?.min, max: widget?.max, step: widget?.step ?? 1) { [weak self] in
                guard let self else { return "0" }
                return ConfigSettingRowMetrics.effectiveValue(self.setting, model: self.model)
            } onChange: { [weak self] val in
                self?.setRaw(val)
            }
            retainedHelpers.append(holder)
            holder.stepper.toolTip = ConfigSettingRowMetrics.rangeHelp(widget)
            var views: [NSView] = []
            if let presets, !presets.isEmpty {
                views.append(makePresetsButton(presets))
            }
            views.append(contentsOf: [holder.field, holder.stepper])
            let row = NSStackView(views: views)
            row.orientation = .horizontal
            row.alignment = .centerY
            row.spacing = RX.Space.s1
            refreshWidget = { [weak self] _, _ in
                guard let self else { return }
                holder.update(raw: ConfigSettingRowMetrics.rawValue(self.setting, model: self.model))
            }
            return row
        }

        private func makePresetsButton(_ presets: [ConfigOption]) -> NSButton {
            var ref: NSButton?
            let btn = CallbackButton(title: ConfigLayout.tr("menu.presets", default: "Presets")) { [weak self] in
                guard let self, let anchor = ref else { return }
                let menu = NSMenu()
                for opt in presets {
                    menu.addItem(PresetMenuItem(title: opt.name) { [weak self] in self?.setRaw(opt.value) })
                }
                menu.popUp(positioning: nil, at: NSPoint(x: 0, y: anchor.bounds.height), in: anchor)
            }
            ref = btn
            btn.controlSize = .small
            btn.toolTip = ConfigLayout.tr("help.choose_common_value", default: "Choose a common value")
            return btn
        }
    }

    @MainActor
    private final class ConfigSettingHelpMacController: NSViewController {
        private let setting: ConfigSetting

        init(setting: ConfigSetting) {
            self.setting = setting
            super.init(nibName: nil, bundle: nil)
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) { fatalError() }

        override func loadView() {
            let title = NSTextField(labelWithString: ConfigLayout.title(setting))
            title.font = RXNativeFont.sheetTitle
            title.textColor = RXNativeColor.ink

            let keyLabel = NSTextField(labelWithString: setting.key)
            keyLabel.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
            keyLabel.textColor = RXNativeColor.inkSecondary
            keyLabel.isSelectable = true

            let descText = (try? AttributedString(markdown: setting.description)) ?? AttributedString(setting.description)
            let descLabel = NSTextField(wrappingLabelWithString: "")
            descLabel.attributedStringValue = NSAttributedString(descText)
            descLabel.font = RXNativeFont.body
            descLabel.textColor = RXNativeColor.ink
            descLabel.isSelectable = true

            let stack = NSStackView(views: [title, keyLabel, descLabel])
            stack.orientation = .vertical
            stack.alignment = .leading
            stack.spacing = RX.Space.s3

            if let note = setting.note {
                let plain = note.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
                let noteLabel = NSTextField(wrappingLabelWithString: plain)
                noteLabel.font = RXNativeFont.help
                noteLabel.textColor = RXNativeColor.inkSecondary
                stack.addArrangedSubview(noteLabel)
            }

            if let url = ConfigSettingRowMetrics.docURL(setting) {
                let linkBtn = CallbackButton(title: ConfigLayout.tr("link.ghostty_docs", default: "Ghostty documentation")) {
                    NSWorkspace.shared.open(url)
                }
                linkBtn.isBordered = false
                linkBtn.bezelStyle = .inline
                linkBtn.contentTintColor = RXNativeColor.accent
                stack.addArrangedSubview(linkBtn)
            }

            let doc = FlippedSettingHelpDocView()
            doc.translatesAutoresizingMaskIntoConstraints = false
            stack.translatesAutoresizingMaskIntoConstraints = false
            doc.addSubview(stack)

            let scroll = NSScrollView()
            scroll.drawsBackground = false
            scroll.hasVerticalScroller = true
            scroll.autohidesScrollers = true
            scroll.borderType = .noBorder
            scroll.documentView = doc

            let root = NSView(frame: NSRect(x: 0, y: 0, width: 430, height: 280))
            scroll.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(scroll)

            NSLayoutConstraint.activate([
                root.widthAnchor.constraint(equalToConstant: 430),
                root.heightAnchor.constraint(lessThanOrEqualToConstant: 500),
                root.heightAnchor.constraint(greaterThanOrEqualToConstant: 160),
                scroll.leadingAnchor.constraint(equalTo: root.leadingAnchor),
                scroll.trailingAnchor.constraint(equalTo: root.trailingAnchor),
                scroll.topAnchor.constraint(equalTo: root.topAnchor),
                scroll.bottomAnchor.constraint(equalTo: root.bottomAnchor),
                doc.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor),
                doc.trailingAnchor.constraint(equalTo: scroll.contentView.trailingAnchor),
                doc.topAnchor.constraint(equalTo: scroll.contentView.topAnchor),
                doc.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
                stack.leadingAnchor.constraint(equalTo: doc.leadingAnchor, constant: RX.Space.s4),
                stack.trailingAnchor.constraint(equalTo: doc.trailingAnchor, constant: -RX.Space.s4),
                stack.topAnchor.constraint(equalTo: doc.topAnchor, constant: RX.Space.s4),
                stack.bottomAnchor.constraint(equalTo: doc.bottomAnchor, constant: -RX.Space.s4),
            ])
            view = root
        }
    }

    private final class FlippedSettingHelpDocView: NSView {
        override var isFlipped: Bool { true }
    }

    @MainActor
    private final class CallbackSwitch: NSObject {
        let view: NSSwitch
        private let onToggle: (Bool) -> Void

        init(_ view: NSSwitch, onToggle: @escaping (Bool) -> Void) {
            self.view = view
            self.onToggle = onToggle
            super.init()
            view.target = self
            view.action = #selector(changed)
        }

        @objc private func changed() { onToggle(view.state == .on) }
    }

    @MainActor
    private final class SliderRowHolder: NSObject {
        private let slider = NSSlider()
        private let readout: NSTextField
        private let step: Double
        private let onChange: (String) -> Void
        let stack: NSStackView

        init(min: Double, max: Double, step: Double, readout: NSTextField, onChange: @escaping (String) -> Void) {
            self.readout = readout
            self.step = step
            self.onChange = onChange
            stack = NSStackView(views: [slider, readout])
            stack.orientation = .horizontal
            stack.alignment = .centerY
            stack.spacing = RX.Space.s2
            super.init()
            slider.minValue = min
            slider.maxValue = max
            slider.isContinuous = true
            slider.target = self
            slider.action = #selector(slid)
            slider.translatesAutoresizingMaskIntoConstraints = false
            slider.widthAnchor.constraint(equalToConstant: 150).isActive = true
        }

        func setValue(_ val: Double) {
            slider.doubleValue = val
            readout.stringValue = String(format: "%g", val)
        }

        @objc private func slid() {
            let snapped = step > 0 ? (slider.doubleValue / step).rounded() * step : slider.doubleValue
            let text = String(format: "%g", snapped)
            readout.stringValue = text
            onChange(text)
        }
    }

    @MainActor
    private final class SegmentedHolder: NSObject {
        let control = RXMailCategoryPickerView(compact: true, scrollEnabled: false)
        private let items: [RXMailPickerItem]
        private var currentValue: String?

        init(settingKey: String, options: [ConfigOption], onSelect: @escaping (String) -> Void) {
            items = options.map { ConfigSettingRowMetrics.pillItem(settingKey: settingKey, option: $0) }
            super.init()
            control.setContentHuggingPriority(.required, for: .horizontal)
            control.setContentCompressionResistancePriority(.required, for: .horizontal)
            control.configure(items: items, selectedID: nil, animated: false)
            control.onSelect = { [weak self] val in
                guard let self, val != self.currentValue else { return }
                self.currentValue = val
                self.control.configure(items: self.items, selectedID: val, animated: true)
                onSelect(val)
            }
        }

        func select(_ value: String) {
            let match = items.contains(where: { $0.id == value }) ? value : nil
            let shouldAnimate = (currentValue != nil && currentValue != match)
            currentValue = match
            control.configure(items: items, selectedID: match, animated: shouldAnimate)
        }
    }

    @MainActor
    private final class PopupOptionHolder: NSObject {
        let popup = NSPopUpButton(frame: .zero, pullsDown: false)
        private let onSelect: (String) -> Void

        init(settingKey: String, options: [ConfigOption], allowEmpty: Bool, onSelect: @escaping (String) -> Void) {
            self.onSelect = onSelect
            super.init()
            popup.addItem(withTitle: ConfigLayout.tr("option.default", default: "Default"))
            popup.lastItem?.representedObject = ""
            popup.menu?.addItem(.separator())
            for opt in options {
                let title = ConfigLayout.optionName(settingKey, value: opt.value, fallback: opt.name)
                let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
                item.representedObject = opt.value
                item.isEnabled = opt.disabled != true
                popup.menu?.addItem(item)
            }
            _ = allowEmpty
            popup.target = self
            popup.action = #selector(changed)
        }

        func select(_ value: String) {
            if !value.isEmpty, !popup.itemArray.contains(where: { ($0.representedObject as? String) == value }) {
                popup.addItem(withTitle: value)
                popup.lastItem?.representedObject = value
            }
            if let item = popup.itemArray.first(where: { ($0.representedObject as? String) == value }) {
                popup.select(item)
            } else {
                popup.selectItem(at: 0)
            }
        }

        @objc private func changed() {
            onSelect(popup.selectedItem?.representedObject as? String ?? "")
        }
    }

    @MainActor
    private final class ColorWellHolder: NSObject, NSTextFieldDelegate {
        let well = NSColorWell()
        let hexField = NSTextField(string: "")
        private let onChange: (String) -> Void

        init(isCustom _: Bool, onChange: @escaping (String) -> Void) {
            self.onChange = onChange
            super.init()
            if #available(macOS 13.0, *) { well.colorWellStyle = .minimal }
            well.supportsAlpha = false
            well.target = self
            well.action = #selector(colorPicked)
            well.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                well.widthAnchor.constraint(equalToConstant: 40),
                well.heightAnchor.constraint(equalToConstant: 24),
            ])
            hexField.placeholderString = "#RRGGBB"
            hexField.font = RXNativeFont.mono
            hexField.delegate = self
            hexField.translatesAutoresizingMaskIntoConstraints = false
            hexField.widthAnchor.constraint(equalToConstant: 96).isActive = true
        }

        func update(swatchHex: String, fieldText: String) {
            well.color = ConfigHexCodec.platformColor(swatchHex)
            if hexField.currentEditor() == nil, hexField.stringValue != fieldText {
                hexField.stringValue = fieldText
            }
        }

        @objc private func colorPicked() {
            let hex = ConfigHexCodec.hexString(well.color)
            hexField.stringValue = hex
            onChange(hex)
        }

        func controlTextDidChange(_: Notification) {
            onChange(hexField.stringValue)
        }
    }

    @MainActor
    private final class NumericHolder: NSObject, NSTextFieldDelegate {
        let field = NSTextField(string: "")
        let stepper = NSStepper()
        private let minV: Double?
        private let maxV: Double?
        private let step: Double
        private let currentProvider: () -> String
        private let onChange: (String) -> Void

        init(placeholder: String, min: Double?, max: Double?, step: Double, currentProvider: @escaping () -> String, onChange: @escaping (String) -> Void) {
            minV = min
            maxV = max
            self.step = step
            self.currentProvider = currentProvider
            self.onChange = onChange
            super.init()
            field.placeholderString = placeholder
            field.alignment = .right
            field.font = RXNativeFont.body
            field.delegate = self
            field.translatesAutoresizingMaskIntoConstraints = false
            field.widthAnchor.constraint(equalToConstant: 96).isActive = true

            stepper.minValue = -1e12
            stepper.maxValue = 1e12
            stepper.increment = 1
            stepper.doubleValue = 0
            stepper.target = self
            stepper.action = #selector(stepped)
        }

        func update(raw: String) {
            if field.currentEditor() == nil, field.stringValue != raw {
                field.stringValue = raw
            }
            stepper.doubleValue = Double(currentProvider()) ?? 0
        }

        @objc private func stepped() {
            let cur = Double(currentProvider()) ?? 0
            let sign: Double = stepper.doubleValue >= cur ? 1 : -1
            let next = Swift.min(maxV ?? .greatestFiniteMagnitude, Swift.max(minV ?? -.greatestFiniteMagnitude, cur + sign * step))
            let text = String(format: "%g", next)
            field.stringValue = text
            stepper.doubleValue = next
            onChange(text)
        }

        func controlTextDidChange(_: Notification) {
            onChange(field.stringValue)
        }
    }

    @MainActor
    private final class ConfigPlainField: NSTextField, NSTextFieldDelegate {
        private let onText: (String) -> Void

        init(placeholder: String, onText: @escaping (String) -> Void) {
            self.onText = onText
            super.init(frame: .zero)
            placeholderString = placeholder
            font = RXNativeFont.body
            delegate = self
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) { fatalError() }

        func controlTextDidChange(_: Notification) { onText(stringValue) }
    }

    @MainActor
    private final class PresetMenuItem: NSMenuItem {
        private let handler: () -> Void

        init(title: String, action: @escaping () -> Void) {
            handler = action
            super.init(title: title, action: #selector(fire), keyEquivalent: "")
            target = self
        }

        @available(*, unavailable)
        required init(coder _: NSCoder) { fatalError() }

        @objc private func fire() { handler() }
    }

#else

    // MARK: - iOS UIKit Setting Row

    @MainActor
    final class ConfigSettingRowUIView: UIView, UIColorPickerViewControllerDelegate {
        private let model: ConfigEditorModel
        private let setting: ConfigSetting
        private let stacked: Bool
        private var cancellable: AnyCancellable?
        private var revision = 0
        private var query = ""

        private let titleLabel = UILabel()
        private let summaryLabel = UILabel()
        private let helpButton = UIButton(type: .system)
        private let resetButton = UIButton(type: .system)
        private var widgetView: UIView!
        private var refreshWidget: ((Int, Bool) -> Void)?
        private var colorPickerCallback: ((String) -> Void)?

        init(model: ConfigEditorModel, setting: ConfigSetting, query: String) {
            self.model = model
            self.setting = setting
            self.query = query
            stacked = ConfigSettingRowMetrics.isStacked(setting)
            super.init(frame: .zero)
            setupUI()
            cancellable = model.scope(setting.key).$revision
                .receive(on: RunLoop.main)
                .sink { [weak self] rev in
                    self?.applyRevision(rev)
                }
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) { fatalError() }

        func configure(query: String, revision: Int) {
            if query != self.query {
                self.query = query
                updateTitle()
            }
            if revision != self.revision {
                applyRevision(revision)
            }
        }

        private func isDark() -> Bool {
            traitCollection.userInterfaceStyle == .dark
        }

        private func applyRevision(_ rev: Int) {
            revision = rev
            let modified = model.document.overrides[setting.key] != nil
            resetButton.isEnabled = modified
            UIView.animate(withDuration: 0.15) {
                self.resetButton.alpha = modified ? 1 : 0
            }
            refreshWidget?(rev, isDark())
            invalidateIntrinsicContentSize()
        }

        private func updateTitle() {
            let full = ConfigLayout.title(setting)
            let attr = NSMutableAttributedString(string: full, attributes: [
                .font: RXNativeFont.body,
                .foregroundColor: RXNativeColor.ink,
            ])
            let nsFull = full as NSString
            for token in query.split(whereSeparator: \.isWhitespace) {
                let range = nsFull.range(of: String(token), options: .caseInsensitive)
                if range.location != NSNotFound {
                    attr.addAttributes([
                        .foregroundColor: RXNativeColor.accent,
                        .underlineStyle: NSUnderlineStyle.single.rawValue,
                    ], range: range)
                }
            }
            titleLabel.attributedText = attr
        }

        private func setupUI() {
            updateTitle()
            titleLabel.numberOfLines = 0

            let titleRow = UIStackView(arrangedSubviews: [titleLabel])
            titleRow.axis = .horizontal
            titleRow.alignment = .center
            titleRow.spacing = 6
            if setting.deprecated != nil {
                let badge = UILabel()
                badge.text = ConfigLayout.tr("badge.deprecated", default: "Deprecated")
                badge.font = .systemFont(ofSize: 10, weight: .semibold)
                badge.textColor = RXNativeColor.warning
                let pill = UIView()
                pill.backgroundColor = RXNativeColor.warning.withAlphaComponent(0.14)
                pill.layer.cornerRadius = 5
                badge.translatesAutoresizingMaskIntoConstraints = false
                pill.addSubview(badge)
                pill.setContentHuggingPriority(.required, for: .horizontal)
                NSLayoutConstraint.activate([
                    badge.leadingAnchor.constraint(equalTo: pill.leadingAnchor, constant: 5),
                    badge.trailingAnchor.constraint(equalTo: pill.trailingAnchor, constant: -5),
                    badge.topAnchor.constraint(equalTo: pill.topAnchor, constant: 2),
                    badge.bottomAnchor.constraint(equalTo: pill.bottomAnchor, constant: -2),
                ])
                titleRow.addArrangedSubview(pill)
            }

            let leftStack = UIStackView(arrangedSubviews: [titleRow])
            leftStack.axis = .vertical
            leftStack.spacing = 3
            let summary = ConfigLayout.summary(setting)
            if !summary.isEmpty {
                summaryLabel.text = summary
                summaryLabel.font = RXNativeFont.help
                summaryLabel.textColor = RXNativeColor.inkSecondary
                summaryLabel.numberOfLines = 0
                leftStack.addArrangedSubview(summaryLabel)
            }

            helpButton.setImage(UIImage(systemName: "questionmark.circle", withConfiguration: UIImage.SymbolConfiguration(pointSize: 14, weight: .regular)), for: .normal)
            helpButton.tintColor = RXNativeColor.inkSecondary
            helpButton.addAction(UIAction { [weak self] _ in self?.presentHelp() }, for: .touchUpInside)
            helpButton.setContentHuggingPriority(.required, for: .horizontal)

            resetButton.setImage(UIImage(systemName: "arrow.counterclockwise", withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .regular)), for: .normal)
            resetButton.tintColor = RXNativeColor.inkSecondary
            resetButton.addAction(UIAction { [weak self] _ in
                guard let self else { return }
                self.model.reset(self.setting.key)
            }, for: .touchUpInside)
            resetButton.setContentHuggingPriority(.required, for: .horizontal)
            let modified = model.document.overrides[setting.key] != nil
            resetButton.isEnabled = modified
            resetButton.alpha = modified ? 1 : 0

            widgetView = makeWidget()
            if setting.disabled == true {
                widgetView.isUserInteractionEnabled = false
                widgetView.alpha = 0.5
            }

            let actions = UIStackView(arrangedSubviews: [helpButton, resetButton])
            actions.axis = .horizontal
            actions.alignment = .center
            actions.spacing = 6
            actions.setContentHuggingPriority(.required, for: .horizontal)

            let topRow = UIStackView(arrangedSubviews: [leftStack, actions])
            topRow.axis = .horizontal
            topRow.alignment = .top
            topRow.spacing = RX.Space.s2

            let root = UIStackView(arrangedSubviews: [topRow, widgetView])
            root.axis = .vertical
            root.alignment = stacked ? .fill : .leading
            root.spacing = RX.Space.s3
            root.translatesAutoresizingMaskIntoConstraints = false
            addSubview(root)

            NSLayoutConstraint.activate([
                heightAnchor.constraint(greaterThanOrEqualToConstant: RX.formRowMinHeight),
                root.leadingAnchor.constraint(equalTo: leadingAnchor),
                root.trailingAnchor.constraint(equalTo: trailingAnchor),
                root.topAnchor.constraint(equalTo: topAnchor, constant: 12),
                root.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -12),
                topRow.widthAnchor.constraint(equalTo: root.widthAnchor),
            ])
            refreshWidget?(revision, isDark())
        }

        private func setRaw(_ newValue: String) {
            let key = setting.key
            model.edit { $0.set(key, [newValue]) }
        }

        private func presentHelp() {
            var r: UIResponder? = next
            while let cur = r {
                if let vc = cur as? UIViewController {
                    let helpVC = ConfigSettingHelpIOSController(setting: setting)
                    let nav = UINavigationController(rootViewController: helpVC)
                    nav.modalPresentationStyle = .popover
                    if let pop = nav.popoverPresentationController {
                        pop.sourceView = helpButton
                        pop.sourceRect = helpButton.bounds
                    }
                    vc.present(nav, animated: true)
                    return
                }
                r = cur.next
            }
        }

        func colorPickerViewControllerDidSelectColor(_ viewController: UIColorPickerViewController) {
            let hex = ConfigHexCodec.hexString(viewController.selectedColor)
            colorPickerCallback?(hex)
        }

        private func makeWidget() -> UIView {
            switch setting.key {
            case "font-family":
                let v = ConfigFontFamilyEditorUIView(model: model, key: setting.key, placeholder: ConfigLayout.tr("placeholder.builtin_font", default: "Built-in (JetBrains Mono)"))
                refreshWidget = { rev, _ in v.configure(revision: rev) }
                return v
            case "font-family-bold", "font-family-italic", "font-family-bold-italic":
                let v = ConfigFontFamilyEditorUIView(model: model, key: setting.key, placeholder: ConfigLayout.tr("placeholder.same_as_main_font", default: "Same as main font"))
                refreshWidget = { rev, _ in v.configure(revision: rev) }
                return v
            case "font-style", "font-style-bold", "font-style-italic", "font-style-bold-italic":
                let v = ConfigFontStylePickerUIView(model: model, key: setting.key)
                refreshWidget = { rev, _ in v.configure(revision: rev) }
                return v
            case "scrollback-limit", "image-storage-limit":
                let fallback = setting.defaultValue.values.first ?? "0"
                let v = ConfigByteInputUIView()
                v.onChange = { [weak self] in self?.setRaw($0) }
                refreshWidget = { [weak self] _, _ in
                    guard let self else { return }
                    v.configure(value: ConfigSettingRowMetrics.rawValue(self.setting, model: self.model), fallback: fallback)
                }
                return v
            case "font-feature":
                let v = ConfigFontFeatureEditorUIView(model: model)
                refreshWidget = { rev, _ in v.configure(revision: rev) }
                return v
            case "font-variation", "font-variation-bold", "font-variation-italic", "font-variation-bold-italic":
                let v = ConfigFontVariationEditorUIView(model: model, key: setting.key)
                refreshWidget = { rev, _ in v.configure(revision: rev) }
                return v
            case "font-codepoint-map":
                let v = ConfigCodepointMapUIView(model: model)
                refreshWidget = { rev, _ in v.configure(revision: rev) }
                return v
            default:
                return makeCatalogWidget()
            }
        }

        private func makeCatalogWidget() -> UIView {
            let widget = setting.widget
            let type = ConfigSettingRowMetrics.widgetType(setting)
            switch type {
            case "switch":
                let sw = UISwitch()
                sw.onTintColor = RXNativeColor.accent
                sw.addAction(UIAction { [weak self, weak sw] _ in self?.setRaw(String(sw?.isOn ?? false)) }, for: .valueChanged)
                refreshWidget = { [weak self] _, _ in
                    guard let self else { return }
                    sw.isOn = ConfigSettingRowMetrics.effectiveValue(self.setting, model: self.model).lowercased() == "true"
                }
                return sw
            case "range":
                let minV = widget?.min ?? 0
                let maxV = widget?.max ?? 1
                let step = widget?.step ?? 0.01
                let slider = UISlider()
                slider.minimumValue = Float(minV)
                slider.maximumValue = Float(maxV)
                slider.tintColor = RXNativeColor.accent
                slider.translatesAutoresizingMaskIntoConstraints = false
                slider.widthAnchor.constraint(greaterThanOrEqualToConstant: 180).isActive = true
                let readout = UILabel()
                readout.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
                readout.textColor = RXNativeColor.inkSecondary
                readout.textAlignment = .right
                readout.translatesAutoresizingMaskIntoConstraints = false
                readout.widthAnchor.constraint(equalToConstant: 44).isActive = true
                slider.addAction(UIAction { [weak self, weak slider, weak readout] _ in
                    guard let self, let slider else { return }
                    let v = Double(slider.value)
                    let snapped = step > 0 ? (v / step).rounded() * step : v
                    let text = String(format: "%g", snapped)
                    readout?.text = text
                    self.setRaw(text)
                }, for: .valueChanged)
                let row = UIStackView(arrangedSubviews: [slider, readout])
                row.axis = .horizontal
                row.alignment = .center
                row.spacing = RX.Space.s2
                refreshWidget = { [weak self] _, _ in
                    guard let self else { return }
                    let val = Double(ConfigSettingRowMetrics.effectiveValue(self.setting, model: self.model)) ?? minV
                    slider.value = Float(val)
                    readout.text = String(format: "%g", val)
                }
                return row
            case "pill" where (widget?.options ?? []).count <= 4 && !(widget?.options ?? []).isEmpty:
                let options = widget?.options ?? []
                let items = options.map { ConfigSettingRowMetrics.pillItem(settingKey: setting.key, option: $0) }
                let picker = RXMailCategoryPickerView(compact: true, scrollEnabled: false)
                picker.setContentHuggingPriority(.required, for: .horizontal)
                picker.setContentCompressionResistancePriority(.required, for: .horizontal)
                var currentValue: String?
                picker.configure(items: items, selectedID: nil, animated: false)
                picker.onSelect = { [weak self, weak picker] val in
                    guard let self, let picker, val != currentValue else { return }
                    currentValue = val
                    picker.configure(items: items, selectedID: val, animated: true)
                    self.setRaw(val)
                }
                refreshWidget = { [weak self, weak picker] _, _ in
                    guard let self, let picker else { return }
                    let cur = ConfigSettingRowMetrics.effectiveValue(self.setting, model: self.model)
                    let match = items.contains(where: { $0.id == cur }) ? cur : nil
                    let shouldAnimate = (currentValue != nil && currentValue != match)
                    currentValue = match
                    picker.configure(items: items, selectedID: match, animated: shouldAnimate)
                }
                return picker
            case "dropdown", "pill":
                let options = widget?.options ?? []
                let allowEmpty = options.contains { $0.value.isEmpty }
                var cfg = UIButton.Configuration.gray()
                cfg.image = UIImage(systemName: "chevron.up.chevron.down", withConfiguration: UIImage.SymbolConfiguration(pointSize: 10, weight: .semibold))
                cfg.imagePlacement = .trailing
                cfg.imagePadding = 6
                let btn = UIButton(configuration: cfg)
                btn.showsMenuAsPrimaryAction = true
                refreshWidget = { [weak self] _, _ in
                    guard let self else { return }
                    let raw = ConfigSettingRowMetrics.rawValue(self.setting, model: self.model)
                    var c = btn.configuration ?? UIButton.Configuration.gray()
                    if raw.isEmpty {
                        c.title = ConfigLayout.tr("option.default", default: "Default")
                    } else if let opt = options.first(where: { $0.value == raw }) {
                        c.title = ConfigLayout.optionName(self.setting.key, value: opt.value, fallback: opt.name)
                    } else {
                        c.title = raw
                    }
                    btn.configuration = c
                    var actions = [UIAction(title: ConfigLayout.tr("option.default", default: "Default"), state: raw.isEmpty ? .on : .off) { [weak self] _ in
                        guard let self else { return }
                        if allowEmpty { self.setRaw("") } else { self.model.reset(self.setting.key) }
                    }]
                    for opt in options {
                        let title = ConfigLayout.optionName(self.setting.key, value: opt.value, fallback: opt.name)
                        actions.append(UIAction(title: title, attributes: opt.disabled == true ? .disabled : [], state: raw == opt.value ? .on : .off) { [weak self] _ in
                            self?.setRaw(opt.value)
                        })
                    }
                    btn.menu = UIMenu(children: actions)
                }
                return btn
            case "color", "custom-color":
                let isCustom = type == "custom-color"
                let swatch = UIButton(type: .custom)
                swatch.layer.cornerRadius = 6
                swatch.layer.borderWidth = 0.75
                swatch.layer.borderColor = RXNativeColor.hairline.cgColor
                swatch.translatesAutoresizingMaskIntoConstraints = false
                NSLayoutConstraint.activate([
                    swatch.widthAnchor.constraint(equalToConstant: 32),
                    swatch.heightAnchor.constraint(equalToConstant: 26),
                ])
                let hexField = UITextField()
                hexField.placeholder = "#RRGGBB"
                hexField.font = RXNativeFont.mono
                hexField.borderStyle = .roundedRect
                hexField.autocapitalizationType = .none
                hexField.autocorrectionType = .no
                hexField.translatesAutoresizingMaskIntoConstraints = false
                hexField.widthAnchor.constraint(equalToConstant: 100).isActive = true
                hexField.addAction(UIAction { [weak self, weak hexField] _ in
                    self?.setRaw(hexField?.text ?? "")
                }, for: .editingChanged)
                swatch.addAction(UIAction { [weak self] _ in
                    guard let self else { return }
                    let currentHex = self.model.document.effectiveColor(self.setting.key, dark: self.isDark())
                    self.colorPickerCallback = { [weak self, weak swatch, weak hexField] newHex in
                        swatch?.backgroundColor = ConfigHexCodec.platformColor(newHex)
                        hexField?.text = newHex
                        self?.setRaw(newHex)
                    }
                    var r: UIResponder? = self.next
                    while let cur = r {
                        if let vc = cur as? UIViewController {
                            let picker = UIColorPickerViewController()
                            picker.supportsAlpha = false
                            picker.selectedColor = ConfigHexCodec.platformColor(currentHex)
                            picker.delegate = self
                            vc.present(picker, animated: true)
                            return
                        }
                        r = cur.next
                    }
                }, for: .touchUpInside)
                let row = UIStackView(arrangedSubviews: [swatch, hexField])
                row.axis = .horizontal
                row.alignment = .center
                row.spacing = RX.Space.s2
                refreshWidget = { [weak self] _, dark in
                    guard let self else { return }
                    let eff = self.model.document.effectiveColor(self.setting.key, dark: dark)
                    swatch.backgroundColor = ConfigHexCodec.platformColor(eff)
                    let text = isCustom ? ConfigSettingRowMetrics.rawValue(self.setting, model: self.model) : eff
                    if !hexField.isFirstResponder, hexField.text != text { hexField.text = text }
                }
                return row
            case "number", "custom-number":
                let field = UITextField()
                field.placeholder = widget?.placeholder ?? (setting.defaultValue.values.first ?? ConfigLayout.tr("option.default", default: "Default"))
                field.textAlignment = .right
                field.font = RXNativeFont.body
                field.borderStyle = .roundedRect
                field.keyboardType = .numbersAndPunctuation
                field.translatesAutoresizingMaskIntoConstraints = false
                field.widthAnchor.constraint(equalToConstant: 96).isActive = true
                field.addAction(UIAction { [weak self, weak field] _ in self?.setRaw(field?.text ?? "") }, for: .editingChanged)
                let stepper = UIStepper()
                stepper.minimumValue = widget?.min ?? -1e12
                stepper.maximumValue = widget?.max ?? 1e12
                stepper.stepValue = widget?.step ?? 1
                stepper.addAction(UIAction { [weak self, weak stepper, weak field] _ in
                    guard let self, let stepper else { return }
                    let text = String(format: "%g", stepper.value)
                    field?.text = text
                    self.setRaw(text)
                }, for: .valueChanged)
                let row = UIStackView(arrangedSubviews: [field, stepper])
                row.axis = .horizontal
                row.alignment = .center
                row.spacing = RX.Space.s1
                refreshWidget = { [weak self] _, _ in
                    guard let self else { return }
                    let raw = ConfigSettingRowMetrics.rawValue(self.setting, model: self.model)
                    if !field.isFirstResponder, field.text != raw { field.text = raw }
                    stepper.value = Double(ConfigSettingRowMetrics.effectiveValue(self.setting, model: self.model)) ?? 0
                }
                return row
            case "theme":
                let v = ConfigThemePickerUIView()
                v.onChange = { [weak self] in self?.setRaw($0) }
                v.onClear = { [weak self] in self?.model.reset("theme") }
                refreshWidget = { [weak self] _, _ in
                    guard let self else { return }
                    v.configure(value: ConfigSettingRowMetrics.rawValue(self.setting, model: self.model))
                }
                return v
            case "palette":
                let v = ConfigPaletteEditorUIView(model: model)
                refreshWidget = { rev, dark in v.configure(dark: dark, revision: rev) }
                return v
            case "repeatable-text":
                let v = ConfigRepeatableEditorUIView(model: model, key: setting.key, placeholder: ConfigLayout.tr("field.value", default: "Value"))
                refreshWidget = { rev, _ in v.configure(revision: rev) }
                return v
            case "feature-list":
                let features = widget?.features ?? []
                let wrap = ConfigChipWrapUIView()
                refreshWidget = { [weak self] _, _ in
                    guard let self else { return }
                    let raw = ConfigSettingRowMetrics.rawValue(self.setting, model: self.model)
                    wrap.setChips(features.map { feature in
                        (feature.label, ConfigSettingRowMetrics.featureIsOn(feature, raw: raw), { [weak self] in
                            guard let self else { return }
                            let cur = ConfigSettingRowMetrics.rawValue(self.setting, model: self.model)
                            self.setRaw(ConfigSettingRowMetrics.featureToggled(feature, features: features, raw: cur))
                        })
                    })
                }
                return wrap
            case "dual-number", "scroll-multiplier":
                let defaults = ConfigPairCodec.parse(setting.defaultValue.text, scroll: true).values
                let v = ConfigPairInputUIView(scroll: type == "scroll-multiplier", labels: widget?.labels ?? ["First", "Second"], scrollDefaults: defaults)
                v.onChange = { [weak self] in self?.setRaw($0) }
                refreshWidget = { [weak self] _, _ in
                    guard let self else { return }
                    v.configure(value: ConfigSettingRowMetrics.rawValue(self.setting, model: self.model))
                }
                return v
            case "duration":
                let v = ConfigDurationUIView()
                v.onChange = { [weak self] in self?.setRaw($0) }
                refreshWidget = { [weak self] _, _ in
                    guard let self else { return }
                    v.configure(value: ConfigSettingRowMetrics.rawValue(self.setting, model: self.model), allowEmpty: widget?.allowEmpty == true)
                }
                return v
            case "number-units":
                let v = ConfigUnitInputUIView(units: ["px", "%"])
                v.onChange = { [weak self] in self?.setRaw($0) }
                refreshWidget = { [weak self] _, _ in
                    guard let self else { return }
                    v.configure(value: ConfigSettingRowMetrics.rawValue(self.setting, model: self.model))
                }
                return v
            default:
                if setting.key == "keybind" {
                    let v = ConfigKeybindingListUIView(model: model)
                    refreshWidget = { rev, _ in v.configure(revision: rev) }
                    return v
                }
                let tf = UITextField()
                tf.placeholder = widget?.placeholder ?? ConfigLayout.tr("placeholder.not_set", default: "Not set")
                tf.font = RXNativeFont.body
                tf.borderStyle = .roundedRect
                tf.autocapitalizationType = .none
                tf.autocorrectionType = .no
                tf.translatesAutoresizingMaskIntoConstraints = false
                tf.widthAnchor.constraint(greaterThanOrEqualToConstant: 220).isActive = true
                tf.addAction(UIAction { [weak self, weak tf] _ in self?.setRaw(tf?.text ?? "") }, for: .editingChanged)
                refreshWidget = { [weak self] _, _ in
                    guard let self else { return }
                    let raw = ConfigSettingRowMetrics.rawValue(self.setting, model: self.model)
                    if !tf.isFirstResponder, tf.text != raw { tf.text = raw }
                }
                return tf
            }
        }
    }

    @MainActor
    private final class ConfigSettingHelpIOSController: UIViewController {
        private let setting: ConfigSetting

        init(setting: ConfigSetting) {
            self.setting = setting
            super.init(nibName: nil, bundle: nil)
            preferredContentSize = CGSize(width: 360, height: 340)
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) { fatalError() }

        override func viewDidLoad() {
            super.viewDidLoad()
            title = ConfigLayout.title(setting)
            view.backgroundColor = .systemGroupedBackground
            navigationItem.rightBarButtonItem = UIBarButtonItem(barButtonSystemItem: .done, target: self, action: #selector(closeTapped))

            let scroll = UIScrollView()
            scroll.applySoftTopEdgeEffect()
            scroll.translatesAutoresizingMaskIntoConstraints = false
            let stack = UIStackView()
            stack.axis = .vertical
            stack.alignment = .leading
            stack.spacing = RX.Space.s3
            stack.translatesAutoresizingMaskIntoConstraints = false

            let keyLabel = UILabel()
            keyLabel.text = setting.key
            keyLabel.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
            keyLabel.textColor = RXNativeColor.inkSecondary
            stack.addArrangedSubview(keyLabel)

            let descLabel = UILabel()
            descLabel.attributedText = NSAttributedString((try? AttributedString(markdown: setting.description)) ?? AttributedString(setting.description))
            descLabel.font = RXNativeFont.body
            descLabel.textColor = RXNativeColor.ink
            descLabel.numberOfLines = 0
            stack.addArrangedSubview(descLabel)

            if let note = setting.note {
                let noteLabel = UILabel()
                noteLabel.text = note.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
                noteLabel.font = RXNativeFont.help
                noteLabel.textColor = RXNativeColor.inkSecondary
                noteLabel.numberOfLines = 0
                stack.addArrangedSubview(noteLabel)
            }
            if let url = ConfigSettingRowMetrics.docURL(setting) {
                let linkBtn = UIButton(type: .system, primaryAction: UIAction(title: ConfigLayout.tr("link.ghostty_docs", default: "Ghostty documentation")) { _ in
                    UIApplication.shared.open(url)
                })
                stack.addArrangedSubview(linkBtn)
            }

            scroll.addSubview(stack)
            view.addSubview(scroll)
            NSLayoutConstraint.activate([
                scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
                scroll.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
                scroll.bottomAnchor.constraint(equalTo: view.bottomAnchor),
                stack.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: 16),
                stack.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -16),
                stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 16),
                stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -20),
                stack.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor, constant: -32),
            ])
        }

        @objc private func closeTapped() { dismiss(animated: true) }
    }
#endif
