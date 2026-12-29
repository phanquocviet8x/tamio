#if os(macOS)
    import AppKit
#else
    import UIKit
#endif
import SwiftUI
import TamioDesign

/// A setting drawn with native AppKit / UIKit controls behind a thin bridge.
struct ConfigSettingRow: View {
    let model: ConfigEditorModel
    let setting: ConfigSetting
    var query = ""
    /// The row is drawn again when its setting changes, not when any does.
    @ObservedObject private var scope: ConfigEditorModel.Scope

    init(model: ConfigEditorModel, setting: ConfigSetting, query: String = "") {
        self.model = model
        self.setting = setting
        self.query = query
        scope = model.scope(setting.key)
    }

    var body: some View {
        #if os(macOS)
            ConfigSettingRowMacBridge(model: model, setting: setting, query: query, revision: scope.revision)
        #else
            ConfigSettingRowIOSBridge(model: model, setting: setting, query: query, revision: scope.revision)
        #endif
    }
}

#if os(macOS)
    private struct ConfigSettingRowMacBridge: NSViewRepresentable {
        let model: ConfigEditorModel
        let setting: ConfigSetting
        let query: String
        let revision: Int

        func makeNSView(context _: Context) -> ConfigSettingRowNSView {
            ConfigSettingRowNSView(model: model, setting: setting, query: query)
        }

        func updateNSView(_ nsView: ConfigSettingRowNSView, context _: Context) {
            nsView.configure(query: query, revision: revision)
        }

        func sizeThatFits(_ proposal: ProposedViewSize, nsView: ConfigSettingRowNSView, context _: Context) -> CGSize? {
            let width = max(280, proposal.width ?? 600)
            guard width.isFinite else { return nil }
            return CGSize(width: width, height: nsView.preferredHeight(forWidth: width))
        }
    }
#else
    private struct ConfigSettingRowIOSBridge: UIViewRepresentable {
        let model: ConfigEditorModel
        let setting: ConfigSetting
        let query: String
        let revision: Int

        func makeUIView(context _: Context) -> ConfigSettingRowUIView {
            ConfigSettingRowUIView(model: model, setting: setting, query: query)
        }

        func updateUIView(_ uiView: ConfigSettingRowUIView, context _: Context) {
            uiView.configure(query: query, revision: revision)
        }

        func sizeThatFits(_ proposal: ProposedViewSize, uiView: ConfigSettingRowUIView, context _: Context) -> CGSize? {
            let width = max(260, proposal.width ?? 360)
            guard width.isFinite else { return nil }
            let fitted = uiView.systemLayoutSizeFitting(
                CGSize(width: width, height: UIView.layoutFittingCompressedSize.height),
                withHorizontalFittingPriority: .required,
                verticalFittingPriority: .fittingSizeLevel
            )
            return CGSize(width: width, height: max(RX.formRowMinHeight, fitted.height))
        }
    }
#endif

extension Color {
    /// The basic CSS color names Ghostty also accepts in a configuration.
    private static let configNamedColors: [String: Color] = [
        "black": Color(red: 0, green: 0, blue: 0),
        "silver": Color(red: 0.75, green: 0.75, blue: 0.75),
        "gray": Color(red: 0.5, green: 0.5, blue: 0.5),
        "grey": Color(red: 0.5, green: 0.5, blue: 0.5),
        "white": Color(red: 1, green: 1, blue: 1),
        "maroon": Color(red: 0.5, green: 0, blue: 0),
        "red": Color(red: 1, green: 0, blue: 0),
        "purple": Color(red: 0.5, green: 0, blue: 0.5),
        "fuchsia": Color(red: 1, green: 0, blue: 1),
        "green": Color(red: 0, green: 0.5, blue: 0),
        "lime": Color(red: 0, green: 1, blue: 0),
        "olive": Color(red: 0.5, green: 0.5, blue: 0),
        "yellow": Color(red: 1, green: 1, blue: 0),
        "navy": Color(red: 0, green: 0, blue: 0.5),
        "blue": Color(red: 0, green: 0, blue: 1),
        "teal": Color(red: 0, green: 0.5, blue: 0.5),
        "aqua": Color(red: 0, green: 1, blue: 1),
        "cyan": Color(red: 0, green: 1, blue: 1),
        "magenta": Color(red: 1, green: 0, blue: 1),
        "orange": Color(red: 1, green: 0.65, blue: 0),
        "pink": Color(red: 1, green: 0.75, blue: 0.8),
        "brown": Color(red: 0.65, green: 0.16, blue: 0.16),
    ]

    init(configHex: String) {
        let raw = configHex.replacingOccurrences(of: "#", with: "")
        if raw.count == 6, let n = UInt64(raw, radix: 16) {
            self.init(red: Double((n >> 16) & 255) / 255, green: Double((n >> 8) & 255) / 255, blue: Double(n & 255) / 255)
        } else if let named = Self.configNamedColors[raw.lowercased()] {
            self = named
        } else {
            self = .black
        }
    }

    var configHex: String {
        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
        #if os(macOS)
            guard let color = NSColor(self).usingColorSpace(.sRGB) else { return "#000000" }
            color.getRed(&red, green: &green, blue: &blue, alpha: &alpha)
        #else
            guard UIColor(self).getRed(&red, green: &green, blue: &blue, alpha: &alpha) else { return "#000000" }
        #endif
        return String(format: "#%02x%02x%02x", Int((red * 255).rounded()), Int((green * 255).rounded()), Int((blue * 255).rounded()))
    }
}

#if os(macOS)
    @MainActor
    final class ConfigUnitInputNSView: NSView, NSTextFieldDelegate {
        var onChange: ((String) -> Void)?
        private let units: [String]
        private let field = NSTextField(string: "")
        private let popup = NSPopUpButton(frame: .zero, pullsDown: false)

        init(units: [String]) {
            self.units = units
            super.init(frame: .zero)
            field.placeholderString = ConfigLayout.tr("option.default", default: "Default")
            field.alignment = .right
            field.font = RXNativeFont.body
            field.delegate = self
            field.translatesAutoresizingMaskIntoConstraints = false
            field.widthAnchor.constraint(equalToConstant: 96).isActive = true

            popup.addItems(withTitles: units)
            popup.target = self
            popup.action = #selector(unitChanged)

            let row = NSStackView(views: [field, popup])
            row.orientation = .horizontal
            row.alignment = .centerY
            row.spacing = RX.Space.s2
            row.translatesAutoresizingMaskIntoConstraints = false
            addSubview(row)
            NSLayoutConstraint.activate([
                row.leadingAnchor.constraint(equalTo: leadingAnchor),
                row.trailingAnchor.constraint(equalTo: trailingAnchor),
                row.topAnchor.constraint(equalTo: topAnchor),
                row.bottomAnchor.constraint(equalTo: bottomAnchor),
            ])
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) { fatalError() }

        func configure(value: String) {
            let matched = units.first(where: { value.hasSuffix($0) })
            let unit = matched ?? units[0]
            let number = matched.map { String(value.dropLast($0.count)) } ?? value
            if field.currentEditor() == nil, field.stringValue != number { field.stringValue = number }
            popup.selectItem(withTitle: unit)
        }

        private func emit() {
            let num = field.stringValue
            let unit = popup.titleOfSelectedItem ?? units[0]
            onChange?(num.isEmpty ? "" : num + (unit == "px" ? "" : unit))
        }

        func controlTextDidChange(_: Notification) { emit() }
        @objc private func unitChanged() { emit() }
    }

    @MainActor
    final class ConfigPairInputNSView: NSView, NSTextFieldDelegate {
        var onChange: ((String) -> Void)?
        private let scroll: Bool
        private let labels: [String]
        private let scrollDefaults: [String]
        private var linked = false
        private let firstField = NSTextField(string: "")
        private let secondField = NSTextField(string: "")
        private let linkButton = NSButton()

        init(scroll: Bool, labels: [String], scrollDefaults: [String]) {
            self.scroll = scroll
            self.labels = labels
            self.scrollDefaults = scrollDefaults
            super.init(frame: .zero)
            let names = scroll
                ? [ConfigLayout.tr("pair.trackpad", default: "Trackpad"), ConfigLayout.tr("pair.wheel", default: "Wheel")]
                : labels.map { ConfigLayout.tr("pair.\($0.lowercased())", default: $0) }

            let l1 = NSTextField(labelWithString: names[0])
            l1.font = RXNativeFont.help
            l1.textColor = RXNativeColor.inkSecondary
            let l2 = NSTextField(labelWithString: names[1])
            l2.font = RXNativeFont.help
            l2.textColor = RXNativeColor.inkSecondary

            for f in [firstField, secondField] {
                f.alignment = .right
                f.font = RXNativeFont.body
                f.delegate = self
                f.translatesAutoresizingMaskIntoConstraints = false
                f.widthAnchor.constraint(equalToConstant: 56).isActive = true
            }
            firstField.placeholderString = names[0]
            secondField.placeholderString = names[1]

            linkButton.isBordered = false
            linkButton.bezelStyle = .inline
            linkButton.contentTintColor = RXNativeColor.inkSecondary
            linkButton.target = self
            linkButton.action = #selector(toggleLink)
            linkButton.isHidden = scroll

            let row = NSStackView(views: [l1, firstField, linkButton, l2, secondField])
            row.orientation = .horizontal
            row.alignment = .centerY
            row.spacing = RX.Space.s2
            row.translatesAutoresizingMaskIntoConstraints = false
            addSubview(row)
            NSLayoutConstraint.activate([
                row.leadingAnchor.constraint(equalTo: leadingAnchor),
                row.trailingAnchor.constraint(equalTo: trailingAnchor),
                row.topAnchor.constraint(equalTo: topAnchor),
                row.bottomAnchor.constraint(equalTo: bottomAnchor),
            ])
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) { fatalError() }

        func configure(value: String) {
            let parsed = ConfigPairCodec.parse(value, scroll: scroll, fallback: scrollDefaults)
            linked = parsed.linked
            if firstField.currentEditor() == nil, firstField.stringValue != parsed.values[0] { firstField.stringValue = parsed.values[0] }
            if secondField.currentEditor() == nil, secondField.stringValue != parsed.values[1] { secondField.stringValue = parsed.values[1] }
            let iconName = linked ? "link" : "link.badge.plus"
            let img = RXIcon.appKitImage(iconName) ?? NSImage(systemSymbolName: iconName, accessibilityDescription: nil)
            img?.isTemplate = true
            linkButton.image = img
        }

        private func emit(_ a: String, _ b: String, _ linked: Bool) {
            onChange?(linked ? a : scroll ? "precision:\(a),discrete:\(b)" : "\(a),\(b)")
        }

        @objc private func toggleLink() {
            linked.toggle()
            emit(firstField.stringValue, secondField.stringValue, linked)
        }

        func controlTextDidChange(_ obj: Notification) {
            if let f = obj.object as? NSTextField, f === firstField {
                emit(firstField.stringValue, linked ? firstField.stringValue : secondField.stringValue, linked)
            } else {
                emit(linked ? secondField.stringValue : firstField.stringValue, secondField.stringValue, linked)
            }
        }
    }

    @MainActor
    final class ConfigRepeatableEditorNSView: NSView {
        private let model: ConfigEditorModel
        private let key: String
        private let placeholder: String
        private let stack = NSStackView()
        private var lastSig = ""

        init(model: ConfigEditorModel, key: String, placeholder: String) {
            self.model = model
            self.key = key
            self.placeholder = placeholder
            super.init(frame: .zero)
            wantsLayer = true
            layer?.cornerRadius = RX.Radius.md
            layer?.cornerCurve = .continuous
            layer?.borderWidth = 0.75
            layer?.masksToBounds = true
            stack.orientation = .vertical
            stack.alignment = .leading
            stack.spacing = 0
            stack.translatesAutoresizingMaskIntoConstraints = false
            addSubview(stack)
            NSLayoutConstraint.activate([
                stack.leadingAnchor.constraint(equalTo: leadingAnchor),
                stack.trailingAnchor.constraint(equalTo: trailingAnchor),
                stack.topAnchor.constraint(equalTo: topAnchor),
                stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            ])
            updateColors()
            rebuild(force: true)
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) { fatalError() }

        override func viewDidChangeEffectiveAppearance() {
            super.viewDidChangeEffectiveAppearance()
            updateColors()
        }

        private func updateColors() {
            effectiveAppearance.performAsCurrentDrawingAppearance {
                layer?.backgroundColor = RXNativeColor.surface.cgColor
                layer?.borderColor = RXNativeColor.hairline.cgColor
            }
        }

        func configure(revision _: Int) { rebuild(force: false) }

        private func rebuild(force: Bool) {
            let values = model.document.values(key)
            let sig = values.joined(separator: "\u{1F}")
            guard force || sig != lastSig else { return }
            lastSig = sig

            for sub in stack.arrangedSubviews { stack.removeArrangedSubview(sub); sub.removeFromSuperview() }
            for (index, val) in values.enumerated() {
                let tf = RepeatableLineField(text: val, placeholder: placeholder) { [weak self] text in
                    guard let self else { return }
                    self.model.edit {
                        var a = $0.values(self.key)
                        guard a.indices.contains(index) else { return }
                        a[index] = text
                        $0.set(self.key, a)
                    }
                }
                let up = makeIconButton("arrow.up", tooltip: ConfigLayout.tr("action.move_up", default: "Move Up"), enabled: index > 0) { [weak self] in
                    guard let self else { return }
                    self.model.edit { var a = $0.values(self.key); a.swapAt(index, index - 1); $0.set(self.key, a) }
                    self.rebuild(force: true)
                }
                let rm = makeIconButton("minus.circle", tooltip: ConfigLayout.tr("action.remove", default: "Remove"), enabled: true) { [weak self] in
                    guard let self else { return }
                    self.model.edit { var a = $0.values(self.key); a.remove(at: index); $0.set(self.key, a) }
                    self.rebuild(force: true)
                }
                let row = NSStackView(views: [tf, up, rm])
                row.orientation = .horizontal
                row.alignment = .centerY
                row.spacing = RX.Space.s1
                let wrap = NSView()
                wrap.translatesAutoresizingMaskIntoConstraints = false
                wrap.heightAnchor.constraint(equalToConstant: RX.controlHeight).isActive = true
                row.translatesAutoresizingMaskIntoConstraints = false
                wrap.addSubview(row)
                NSLayoutConstraint.activate([
                    row.leadingAnchor.constraint(equalTo: wrap.leadingAnchor, constant: RX.Space.s2),
                    row.trailingAnchor.constraint(equalTo: wrap.trailingAnchor, constant: -RX.Space.s2),
                    row.centerYAnchor.constraint(equalTo: wrap.centerYAnchor),
                ])
                stack.addArrangedSubview(wrap)
                wrap.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

                let sep = RXNativeHairlineView()
                stack.addArrangedSubview(sep)
                sep.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
            }

            let addBtn = CallbackButton(title: ConfigLayout.tr("action.add_value", default: "Add Value")) { [weak self] in
                guard let self else { return }
                self.model.edit { $0.set(self.key, $0.values(self.key) + [""]) }
                self.rebuild(force: true)
            }
            let plus = RXIcon.appKitImage("plus") ?? NSImage(systemSymbolName: "plus", accessibilityDescription: nil)
            plus?.isTemplate = true
            addBtn.image = plus
            addBtn.imagePosition = .imageLeading
            addBtn.isBordered = false
            addBtn.alignment = .left
            addBtn.font = RXNativeFont.body
            addBtn.contentTintColor = RXNativeColor.inkSecondary
            let addWrap = NSView()
            addWrap.wantsLayer = true
            addWrap.layer?.backgroundColor = RXNativeColor.surfaceSunken.cgColor
            addWrap.translatesAutoresizingMaskIntoConstraints = false
            addWrap.heightAnchor.constraint(equalToConstant: RX.controlHeight).isActive = true
            addBtn.translatesAutoresizingMaskIntoConstraints = false
            addWrap.addSubview(addBtn)
            NSLayoutConstraint.activate([
                addBtn.leadingAnchor.constraint(equalTo: addWrap.leadingAnchor, constant: RX.Space.s2),
                addBtn.trailingAnchor.constraint(equalTo: addWrap.trailingAnchor, constant: -RX.Space.s2),
                addBtn.centerYAnchor.constraint(equalTo: addWrap.centerYAnchor),
            ])
            stack.addArrangedSubview(addWrap)
            addWrap.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
            invalidateIntrinsicContentSize()
        }

        private func makeIconButton(_ symbol: String, tooltip: String, enabled: Bool, action: @escaping () -> Void) -> NSButton {
            let btn = CallbackButton(title: "", action: action)
            let img = RXIcon.appKitImage(symbol) ?? NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            img?.isTemplate = true
            btn.image = img
            btn.isBordered = false
            btn.bezelStyle = .inline
            btn.isEnabled = enabled
            btn.contentTintColor = RXNativeColor.inkSecondary
            btn.toolTip = tooltip
            btn.setAccessibilityLabel(tooltip)
            return btn
        }
    }

    @MainActor
    private final class RepeatableLineField: NSTextField, NSTextFieldDelegate {
        private let onText: (String) -> Void

        init(text: String, placeholder: String, onText: @escaping (String) -> Void) {
            self.onText = onText
            super.init(frame: .zero)
            stringValue = text
            placeholderString = placeholder
            isBordered = false
            drawsBackground = false
            focusRingType = .none
            font = RXNativeFont.mono
            delegate = self
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) { fatalError() }

        func controlTextDidChange(_: Notification) { onText(stringValue) }
    }
#else
    @MainActor
    final class ConfigUnitInputUIView: UIView {
        var onChange: ((String) -> Void)?
        private let units: [String]
        private var currentUnit: String
        private let field = UITextField()
        private let unitButton = UIButton(type: .system)

        init(units: [String]) {
            self.units = units
            currentUnit = units[0]
            super.init(frame: .zero)
            field.placeholder = ConfigLayout.tr("option.default", default: "Default")
            field.textAlignment = .right
            field.font = RXNativeFont.body
            field.borderStyle = .roundedRect
            field.keyboardType = .decimalPad
            field.addTarget(self, action: #selector(changed), for: .editingChanged)
            field.translatesAutoresizingMaskIntoConstraints = false
            field.widthAnchor.constraint(equalToConstant: 96).isActive = true

            var cfg = UIButton.Configuration.gray()
            cfg.title = currentUnit
            cfg.buttonSize = .small
            unitButton.configuration = cfg
            unitButton.showsMenuAsPrimaryAction = true
            unitButton.menu = UIMenu(children: units.map { u in
                UIAction(title: u) { [weak self] _ in
                    self?.currentUnit = u
                    var c = self?.unitButton.configuration ?? UIButton.Configuration.gray()
                    c.title = u
                    self?.unitButton.configuration = c
                    self?.changed()
                }
            })

            let row = UIStackView(arrangedSubviews: [field, unitButton])
            row.axis = .horizontal
            row.alignment = .center
            row.spacing = RX.Space.s2
            row.translatesAutoresizingMaskIntoConstraints = false
            addSubview(row)
            NSLayoutConstraint.activate([
                row.leadingAnchor.constraint(equalTo: leadingAnchor),
                row.trailingAnchor.constraint(equalTo: trailingAnchor),
                row.topAnchor.constraint(equalTo: topAnchor),
                row.bottomAnchor.constraint(equalTo: bottomAnchor),
            ])
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) { fatalError() }

        func configure(value: String) {
            let matched = units.first(where: { value.hasSuffix($0) })
            currentUnit = matched ?? units[0]
            let num = matched.map { String(value.dropLast($0.count)) } ?? value
            if !field.isFirstResponder, field.text != num { field.text = num }
            var c = unitButton.configuration ?? UIButton.Configuration.gray()
            c.title = currentUnit
            unitButton.configuration = c
        }

        @objc private func changed() {
            let num = field.text ?? ""
            onChange?(num.isEmpty ? "" : num + (currentUnit == "px" ? "" : currentUnit))
        }
    }

    @MainActor
    final class ConfigPairInputUIView: UIView {
        var onChange: ((String) -> Void)?
        private let scroll: Bool
        private let scrollDefaults: [String]
        private var linked = false
        private let firstField = UITextField()
        private let secondField = UITextField()
        private let linkButton = UIButton(type: .system)

        init(scroll: Bool, labels: [String], scrollDefaults: [String]) {
            self.scroll = scroll
            self.scrollDefaults = scrollDefaults
            super.init(frame: .zero)
            let names = scroll
                ? [ConfigLayout.tr("pair.trackpad", default: "Trackpad"), ConfigLayout.tr("pair.wheel", default: "Wheel")]
                : labels.map { ConfigLayout.tr("pair.\($0.lowercased())", default: $0) }

            for (f, name) in [(firstField, names[0]), (secondField, names[1])] {
                f.placeholder = name
                f.textAlignment = .right
                f.font = RXNativeFont.body
                f.borderStyle = .roundedRect
                f.keyboardType = .decimalPad
                f.translatesAutoresizingMaskIntoConstraints = false
                f.widthAnchor.constraint(equalToConstant: 64).isActive = true
            }
            firstField.addAction(UIAction { [weak self] _ in
                guard let self else { return }
                let a = self.firstField.text ?? ""
                self.emit(a, self.linked ? a : (self.secondField.text ?? ""), self.linked)
            }, for: .editingChanged)
            secondField.addAction(UIAction { [weak self] _ in
                guard let self else { return }
                let b = self.secondField.text ?? ""
                self.emit(self.linked ? b : (self.firstField.text ?? ""), b, self.linked)
            }, for: .editingChanged)

            linkButton.isHidden = scroll
            linkButton.tintColor = RXNativeColor.inkSecondary
            linkButton.addAction(UIAction { [weak self] _ in
                guard let self else { return }
                self.linked.toggle()
                self.emit(self.firstField.text ?? "", self.secondField.text ?? "", self.linked)
            }, for: .touchUpInside)

            func pairBox(_ caption: String, _ field: UITextField) -> UIStackView {
                let lbl = UILabel()
                lbl.text = caption
                lbl.font = RXNativeFont.help
                lbl.textColor = RXNativeColor.inkSecondary
                let s = UIStackView(arrangedSubviews: [lbl, field])
                s.axis = .vertical
                s.spacing = 3
                return s
            }
            let row = UIStackView(arrangedSubviews: [pairBox(names[0], firstField), linkButton, pairBox(names[1], secondField)])
            row.axis = .horizontal
            row.alignment = .bottom
            row.spacing = RX.Space.s2
            row.translatesAutoresizingMaskIntoConstraints = false
            addSubview(row)
            NSLayoutConstraint.activate([
                row.leadingAnchor.constraint(equalTo: leadingAnchor),
                row.trailingAnchor.constraint(equalTo: trailingAnchor),
                row.topAnchor.constraint(equalTo: topAnchor),
                row.bottomAnchor.constraint(equalTo: bottomAnchor),
            ])
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) { fatalError() }

        func configure(value: String) {
            let parsed = ConfigPairCodec.parse(value, scroll: scroll, fallback: scrollDefaults)
            linked = parsed.linked
            if !firstField.isFirstResponder, firstField.text != parsed.values[0] { firstField.text = parsed.values[0] }
            if !secondField.isFirstResponder, secondField.text != parsed.values[1] { secondField.text = parsed.values[1] }
            linkButton.setImage(UIImage(systemName: linked ? "link" : "link.badge.plus"), for: .normal)
        }

        private func emit(_ a: String, _ b: String, _ linked: Bool) {
            onChange?(linked ? a : scroll ? "precision:\(a),discrete:\(b)" : "\(a),\(b)")
        }
    }

    @MainActor
    final class ConfigRepeatableEditorUIView: UIView {
        private let model: ConfigEditorModel
        private let key: String
        private let placeholder: String
        private let stack = UIStackView()
        private var lastSig = ""

        init(model: ConfigEditorModel, key: String, placeholder: String) {
            self.model = model
            self.key = key
            self.placeholder = placeholder
            super.init(frame: .zero)
            backgroundColor = RXNativeColor.surface
            layer.cornerRadius = RX.Radius.md
            layer.cornerCurve = .continuous
            layer.borderWidth = 0.75
            layer.borderColor = RXNativeColor.hairline.cgColor
            clipsToBounds = true
            stack.axis = .vertical
            stack.spacing = 0
            stack.translatesAutoresizingMaskIntoConstraints = false
            addSubview(stack)
            NSLayoutConstraint.activate([
                stack.leadingAnchor.constraint(equalTo: leadingAnchor),
                stack.trailingAnchor.constraint(equalTo: trailingAnchor),
                stack.topAnchor.constraint(equalTo: topAnchor),
                stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            ])
            rebuild(force: true)
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) { fatalError() }

        func configure(revision _: Int) { rebuild(force: false) }

        private func rebuild(force: Bool) {
            let values = model.document.values(key)
            let sig = values.joined(separator: "\u{1F}")
            guard force || sig != lastSig else { return }
            lastSig = sig

            for sub in stack.arrangedSubviews { stack.removeArrangedSubview(sub); sub.removeFromSuperview() }
            for (index, val) in values.enumerated() {
                let tf = UITextField()
                tf.text = val
                tf.placeholder = placeholder
                tf.font = RXNativeFont.mono
                tf.autocapitalizationType = .none
                tf.autocorrectionType = .no
                tf.addAction(UIAction { [weak self, weak tf] _ in
                    guard let self else { return }
                    let text = tf?.text ?? ""
                    self.model.edit {
                        var a = $0.values(self.key)
                        guard a.indices.contains(index) else { return }
                        a[index] = text
                        $0.set(self.key, a)
                    }
                }, for: .editingChanged)
                let up = UIButton(type: .system, primaryAction: UIAction(image: UIImage(systemName: "arrow.up")) { [weak self] _ in
                    guard let self else { return }
                    self.model.edit { var a = $0.values(self.key); a.swapAt(index, index - 1); $0.set(self.key, a) }
                    self.rebuild(force: true)
                })
                up.isEnabled = index > 0
                up.tintColor = RXNativeColor.inkSecondary
                let rm = UIButton(type: .system, primaryAction: UIAction(image: UIImage(systemName: "minus.circle")) { [weak self] _ in
                    guard let self else { return }
                    self.model.edit { var a = $0.values(self.key); a.remove(at: index); $0.set(self.key, a) }
                    self.rebuild(force: true)
                })
                rm.tintColor = RXNativeColor.inkSecondary

                let row = UIStackView(arrangedSubviews: [tf, up, rm])
                row.axis = .horizontal
                row.alignment = .center
                row.spacing = RX.Space.s1
                row.isLayoutMarginsRelativeArrangement = true
                row.layoutMargins = UIEdgeInsets(top: 6, left: 10, bottom: 6, right: 10)
                stack.addArrangedSubview(row)

                let sep = UIView()
                sep.backgroundColor = RXNativeColor.hairline
                sep.translatesAutoresizingMaskIntoConstraints = false
                sep.heightAnchor.constraint(equalToConstant: 1.0 / UIScreen.main.scale).isActive = true
                stack.addArrangedSubview(sep)
            }

            var cfg = UIButton.Configuration.plain()
            cfg.title = ConfigLayout.tr("action.add_value", default: "Add Value")
            cfg.image = UIImage(systemName: "plus")
            cfg.imagePadding = 6
            cfg.baseForegroundColor = RXNativeColor.inkSecondary
            let addBtn = UIButton(configuration: cfg, primaryAction: UIAction { [weak self] _ in
                guard let self else { return }
                self.model.edit { $0.set(self.key, $0.values(self.key) + [""]) }
                self.rebuild(force: true)
            })
            addBtn.contentHorizontalAlignment = .leading
            addBtn.backgroundColor = RXNativeColor.surfaceSunken
            addBtn.translatesAutoresizingMaskIntoConstraints = false
            addBtn.heightAnchor.constraint(equalToConstant: 38).isActive = true
            stack.addArrangedSubview(addBtn)
            invalidateIntrinsicContentSize()
        }
    }
#endif

enum ConfigPairCodec {
    static func parse(_ raw: String, scroll: Bool, fallback: [String] = ["1", "3"]) -> (values: [String], linked: Bool) {
        if scroll, raw.isEmpty || raw.contains(":") {
            var values = fallback
            for item in raw.components(separatedBy: ",") {
                let pair = item.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
                if pair.count == 2, Double(pair[1]) != nil {
                    if pair[0] == "precision" { values[0] = pair[1] }
                    if pair[0] == "discrete" { values[1] = pair[1] }
                }
            }
            return (values, false)
        }
        let parts = raw.components(separatedBy: ",")
        let first = parts.first ?? "0"
        return ([first, parts.count > 1 ? parts[1] : first], parts.count < 2)
    }
}
