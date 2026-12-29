#if os(macOS)
    import AppKit
#else
    import UIKit
#endif
import Foundation
import SwiftUI
import TamioDesign

enum ConfigDuration {
    static let units = ["ns", "us", "ms", "s", "m", "h", "d", "y"]
    static let names = ["ns": "nanosecond", "us": "microsecond", "ms": "millisecond", "s": "second", "m": "minute", "h": "hour", "d": "day", "y": "year"]
    static func unitName(_ unit: String, count: Int = 1, bundle: Bundle = .module) -> String {
        let base = names[unit] ?? unit
        let fallback = count == 1 ? base : "\(base)s"
        let key = count == 1 ? "duration.unit.\(unit)" : "duration.unit.\(unit).plural"
        return ConfigLayout.tr(key, default: fallback, bundle: bundle)
    }

    static func parse(_ source: String, allowEmpty: Bool) throws -> [(Int, String)] {
        var remaining = source.trimmingCharacters(in: .whitespacesAndNewlines)
        if remaining.isEmpty {
            if allowEmpty { return [] }; throw ConfigError.message(ConfigLayout.tr("duration.error.required", default: "Value is required"))
        }
        var result: [(Int, String)] = []; var seen: Set<String> = []
        while !remaining.isEmpty {
            remaining = remaining.trimmingCharacters(in: .whitespaces)
            if remaining.isEmpty { break }
            let digits = remaining.prefix { $0.isASCII && $0.isNumber }
            guard !digits.isEmpty, let number = Int(digits) else { throw ConfigError.message(ConfigLayout.tr("duration.error.non_negative", default: "Expected a non-negative integer")) }
            remaining.removeFirst(digits.count)
            guard let unit = units.first(where: { remaining.hasPrefix($0) }) else { throw ConfigError.message(ConfigLayout.tr("duration.error.unknown_unit", default: "Missing or unknown duration unit")) }
            guard seen.insert(unit).inserted else { throw ConfigError.message(String(format: ConfigLayout.tr("duration.error.duplicate_unit", default: "Duplicate unit: %@"), unit)) }
            remaining.removeFirst(unit.count); result.append((number, unit))
        }
        return result
    }

    static func humanize(_ segments: [(Int, String)], bundle: Bundle = .module) -> String {
        segments.map { count, unit in
            let name = unitName(unit, count: count, bundle: bundle)
            let format = ConfigLayout.tr(count == 1 ? "duration.segment_single" : "duration.segment_plural", default: "%d %@", bundle: bundle)
            return String(format: format, count, name)
        }.joined(separator: ConfigLayout.tr("duration.separator", default: ", ", bundle: bundle))
    }

    static func addUnit(_ current: String, _ number: Int, _ unit: String) -> String {
        var segments = (try? parse(current, allowEmpty: true)) ?? []
        if let index = segments.firstIndex(where: { $0.1 == unit }) {
            segments[index].0 += number
        } else {
            segments.append((number, unit))
        }
        return segments.map { "\($0.0)\($0.1)" }.joined()
    }
}

struct ConfigDurationInput: View {
    @Binding var value: String
    let allowEmpty: Bool

    var body: some View {
        #if os(macOS)
            ConfigDurationMacBridge(value: value, allowEmpty: allowEmpty, onChange: { value = $0 })
        #else
            ConfigDurationIOSBridge(value: value, allowEmpty: allowEmpty, onChange: { value = $0 })
        #endif
    }
}

#if os(macOS)
    private struct ConfigDurationMacBridge: NSViewRepresentable {
        let value: String
        let allowEmpty: Bool
        let onChange: (String) -> Void

        func makeNSView(context _: Context) -> ConfigDurationNSView {
            ConfigDurationNSView()
        }

        func updateNSView(_ nsView: ConfigDurationNSView, context _: Context) {
            nsView.onChange = onChange
            nsView.configure(value: value, allowEmpty: allowEmpty)
        }

        func sizeThatFits(_ proposal: ProposedViewSize, nsView: ConfigDurationNSView, context _: Context) -> CGSize? {
            let fitting = nsView.fittingSize
            let maxW = proposal.width ?? fitting.width
            return CGSize(width: min(max(180, fitting.width), max(180, maxW)), height: max(26, fitting.height))
        }
    }

    @MainActor
    final class ConfigDurationNSView: NSView, NSTextFieldDelegate {
        var onChange: ((String) -> Void)?
        private var currentValue = ""
        private var allowEmpty = false

        private let field = NSTextField(string: "")
        private let menuButton = RXNativeButton(style: .secondary, size: .regular, systemImage: "clock")
        private let helpLabel = NSTextField(wrappingLabelWithString: "")

        override init(frame frameRect: NSRect) {
            super.init(frame: frameRect)
            field.placeholderString = "e.g. 1h30m"
            field.font = RXNativeFont.mono
            field.delegate = self
            field.translatesAutoresizingMaskIntoConstraints = false
            field.widthAnchor.constraint(equalToConstant: 140).isActive = true

            menuButton.toolTip = ConfigLayout.tr("duration.help.add_unit", default: "Add a unit")
            menuButton.setAccessibilityLabel(ConfigLayout.tr("duration.units", default: "Units"))
            menuButton.target = self
            menuButton.action = #selector(showMenu)

            let topRow = NSStackView(views: [field, menuButton])
            topRow.orientation = .horizontal
            topRow.alignment = .centerY
            topRow.spacing = RX.Space.s2

            helpLabel.font = RXNativeFont.help
            helpLabel.alignment = .right
            helpLabel.lineBreakMode = .byWordWrapping
            helpLabel.isHidden = true

            let stack = NSStackView(views: [topRow, helpLabel])
            stack.orientation = .vertical
            stack.alignment = .trailing
            stack.spacing = 4
            stack.translatesAutoresizingMaskIntoConstraints = false
            addSubview(stack)

            NSLayoutConstraint.activate([
                stack.leadingAnchor.constraint(equalTo: leadingAnchor),
                stack.trailingAnchor.constraint(equalTo: trailingAnchor),
                stack.topAnchor.constraint(equalTo: topAnchor),
                stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            ])
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) { fatalError() }

        func configure(value: String, allowEmpty: Bool) {
            currentValue = value
            self.allowEmpty = allowEmpty
            if field.currentEditor() == nil, field.stringValue != value {
                field.stringValue = value
            }
            updateHint()
        }

        private func updateHint() {
            switch Result(catching: { try ConfigDuration.parse(currentValue, allowEmpty: allowEmpty) }) {
            case let .success(segments):
                if segments.isEmpty {
                    helpLabel.isHidden = true
                } else {
                    helpLabel.stringValue = ConfigDuration.humanize(segments)
                    helpLabel.textColor = RXNativeColor.inkSecondary
                    helpLabel.isHidden = false
                }
            case let .failure(error):
                helpLabel.stringValue = error.localizedDescription
                helpLabel.textColor = RXNativeColor.danger
                helpLabel.isHidden = false
            }
            invalidateIntrinsicContentSize()
        }

        func controlTextDidChange(_: Notification) {
            currentValue = field.stringValue
            updateHint()
            onChange?(currentValue)
        }

        @objc private func showMenu() {
            let menu = NSMenu()
            for unit in ConfigDuration.units {
                let item = NSMenuItem(
                    title: String(format: ConfigLayout.tr("duration.add_unit", default: "Add 1 %@"), ConfigDuration.unitName(unit)),
                    action: #selector(addUnitTapped(_:)),
                    keyEquivalent: ""
                )
                item.target = self
                item.representedObject = unit
                menu.addItem(item)
            }
            if allowEmpty {
                menu.addItem(.separator())
                let unset = NSMenuItem(title: ConfigLayout.tr("action.unset", default: "Unset"), action: #selector(unsetTapped), keyEquivalent: "")
                unset.target = self
                menu.addItem(unset)
            }
            menu.popUp(positioning: nil, at: NSPoint(x: 0, y: menuButton.bounds.height), in: menuButton)
        }

        @objc private func addUnitTapped(_ sender: NSMenuItem) {
            guard let unit = sender.representedObject as? String else { return }
            currentValue = ConfigDuration.addUnit(currentValue, 1, unit)
            field.stringValue = currentValue
            updateHint()
            onChange?(currentValue)
        }

        @objc private func unsetTapped() {
            currentValue = ""
            field.stringValue = ""
            updateHint()
            onChange?("")
        }
    }
#else
    private struct ConfigDurationIOSBridge: UIViewRepresentable {
        let value: String
        let allowEmpty: Bool
        let onChange: (String) -> Void

        func makeUIView(context _: Context) -> ConfigDurationUIView {
            ConfigDurationUIView()
        }

        func updateUIView(_ uiView: ConfigDurationUIView, context _: Context) {
            uiView.onChange = onChange
            uiView.configure(value: value, allowEmpty: allowEmpty)
        }

        func sizeThatFits(_ proposal: ProposedViewSize, uiView: ConfigDurationUIView, context _: Context) -> CGSize? {
            let width = min(proposal.width ?? 220, 260)
            let target = CGSize(width: max(180, width), height: UIView.layoutFittingCompressedSize.height)
            let fitted = uiView.systemLayoutSizeFitting(target, withHorizontalFittingPriority: .fittingSizeLevel, verticalFittingPriority: .fittingSizeLevel)
            return CGSize(width: max(180, fitted.width), height: max(34, fitted.height))
        }
    }

    @MainActor
    final class ConfigDurationUIView: UIView {
        var onChange: ((String) -> Void)?
        private var currentValue = ""
        private var allowEmpty = false

        private let field = UITextField()
        private let menuButton = UIButton(type: .system)
        private let helpLabel = UILabel()

        override init(frame: CGRect) {
            super.init(frame: frame)
            field.placeholder = "e.g. 1h30m"
            field.font = RXNativeFont.mono
            field.borderStyle = .roundedRect
            field.autocapitalizationType = .none
            field.autocorrectionType = .no
            field.addTarget(self, action: #selector(textChanged), for: .editingChanged)
            field.translatesAutoresizingMaskIntoConstraints = false
            field.widthAnchor.constraint(equalToConstant: 140).isActive = true

            var config = UIButton.Configuration.gray()
            config.image = UIImage(systemName: "clock")
            config.buttonSize = .small
            menuButton.configuration = config
            menuButton.accessibilityLabel = ConfigLayout.tr("duration.units", default: "Units")
            menuButton.showsMenuAsPrimaryAction = true

            let topRow = UIStackView(arrangedSubviews: [field, menuButton])
            topRow.axis = .horizontal
            topRow.alignment = .center
            topRow.spacing = RX.Space.s2

            helpLabel.font = RXNativeFont.help
            helpLabel.textAlignment = .right
            helpLabel.numberOfLines = 0
            helpLabel.isHidden = true

            let stack = UIStackView(arrangedSubviews: [topRow, helpLabel])
            stack.axis = .vertical
            stack.alignment = .trailing
            stack.spacing = 4
            stack.translatesAutoresizingMaskIntoConstraints = false
            addSubview(stack)

            NSLayoutConstraint.activate([
                stack.leadingAnchor.constraint(equalTo: leadingAnchor),
                stack.trailingAnchor.constraint(equalTo: trailingAnchor),
                stack.topAnchor.constraint(equalTo: topAnchor),
                stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            ])
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) { fatalError() }

        func configure(value: String, allowEmpty: Bool) {
            currentValue = value
            if self.allowEmpty != allowEmpty || menuButton.menu == nil {
                self.allowEmpty = allowEmpty
                rebuildMenu()
            }
            if !field.isFirstResponder, field.text != value {
                field.text = value
            }
            updateHint()
        }

        private func rebuildMenu() {
            var actions = ConfigDuration.units.map { unit in
                UIAction(title: String(format: ConfigLayout.tr("duration.add_unit", default: "Add 1 %@"), ConfigDuration.unitName(unit))) { [weak self] _ in
                    guard let self else { return }
                    currentValue = ConfigDuration.addUnit(currentValue, 1, unit)
                    field.text = currentValue
                    updateHint()
                    onChange?(currentValue)
                }
            }
            if allowEmpty {
                let unset = UIAction(title: ConfigLayout.tr("action.unset", default: "Unset"), attributes: .destructive) { [weak self] _ in
                    guard let self else { return }
                    currentValue = ""
                    field.text = ""
                    updateHint()
                    onChange?("")
                }
                actions.append(unset)
            }
            menuButton.menu = UIMenu(children: actions)
        }

        private func updateHint() {
            switch Result(catching: { try ConfigDuration.parse(currentValue, allowEmpty: allowEmpty) }) {
            case let .success(segments):
                if segments.isEmpty {
                    helpLabel.isHidden = true
                } else {
                    helpLabel.text = ConfigDuration.humanize(segments)
                    helpLabel.textColor = RXNativeColor.inkSecondary
                    helpLabel.isHidden = false
                }
            case let .failure(error):
                helpLabel.text = error.localizedDescription
                helpLabel.textColor = RXNativeColor.danger
                helpLabel.isHidden = false
            }
            invalidateIntrinsicContentSize()
        }

        @objc private func textChanged() {
            currentValue = field.text ?? ""
            updateHint()
            onChange?(currentValue)
        }
    }
#endif
