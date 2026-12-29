#if os(macOS)
    import AppKit
#else
    import UIKit
#endif
import Foundation
import SwiftUI
import TamioDesign

/// A named set of Unicode ranges, as Ghostty writes them (`U+E000-U+F8FF,U+F0000`).
struct CodepointRangeSet: Identifiable, Hashable {
    let key: String
    let name: String
    let ranges: String
    var id: String { ranges }

    var localizedName: String {
        localizedName(in: .module)
    }

    func localizedName(in bundle: Bundle) -> String {
        ConfigLayout.tr("codepoint.preset.\(key)", default: name, bundle: bundle)
    }

    static let presets: [CodepointRangeSet] = [
        .init(key: "nerd_font", name: "Nerd Font icons", ranges: "U+E000-U+F8FF,U+F0000-U+FFFFD"),
        .init(key: "powerline", name: "Powerline symbols", ranges: "U+E0A0-U+E0D4"),
        .init(key: "cjk", name: "Chinese, Japanese and Korean characters", ranges: "U+3400-U+4DBF,U+4E00-U+9FFF,U+F900-U+FAFF,U+20000-U+2FA1F"),
        .init(key: "kana", name: "Japanese kana", ranges: "U+3040-U+30FF,U+31F0-U+31FF"),
        .init(key: "hangul", name: "Korean Hangul", ranges: "U+1100-U+11FF,U+3130-U+318F,U+AC00-U+D7AF"),
        .init(key: "cjk_punct", name: "CJK punctuation and full-width forms", ranges: "U+3000-U+303F,U+FF00-U+FFEF"),
        .init(key: "emoji", name: "Emoji", ranges: "U+2600-U+27BF,U+1F300-U+1FAFF"),
        .init(key: "box_drawing", name: "Box drawing and blocks", ranges: "U+2500-U+259F"),
        .init(key: "braille", name: "Braille", ranges: "U+2800-U+28FF"),
        .init(key: "arrows", name: "Arrows", ranges: "U+2190-U+21FF"),
        .init(key: "math", name: "Mathematical operators", ranges: "U+2200-U+22FF"),
        .init(key: "greek", name: "Greek", ranges: "U+0370-U+03FF"),
        .init(key: "cyrillic", name: "Cyrillic", ranges: "U+0400-U+04FF"),
        .init(key: "hebrew", name: "Hebrew", ranges: "U+0590-U+05FF"),
        .init(key: "arabic", name: "Arabic", ranges: "U+0600-U+06FF"),
        .init(key: "devanagari", name: "Devanagari", ranges: "U+0900-U+097F"),
        .init(key: "thai", name: "Thai", ranges: "U+0E00-U+0E7F"),
    ]

    /// A preset's name, or the ranges themselves for a custom set.
    static func describe(_ ranges: String, bundle: Bundle = .module) -> String {
        presets.first { $0.ranges.caseInsensitiveCompare(ranges) == .orderedSame }?.localizedName(in: bundle) ?? ranges
    }
}

/// One `font-codepoint-map` entry: `ranges=Family`.
struct CodepointMapping: Equatable {
    var ranges: String
    var family: String

    init(ranges: String, family: String) {
        self.ranges = ranges
        self.family = family
    }

    init?(_ entry: String) {
        guard let eq = entry.lastIndex(of: "=") else { return nil }
        ranges = entry[..<eq].trimmingCharacters(in: .whitespaces)
        family = entry[entry.index(after: eq)...].trimmingCharacters(in: .whitespaces)
    }

    var rendered: String { "\(ranges)=\(family)" }
}

private enum CodepointRangeParser {
    static func parse(_ text: String) -> [(from: String, to: String)] {
        text.split(separator: ",").map { part in
            let bounds = part.split(separator: "-").map {
                $0.trimmingCharacters(in: .whitespaces).uppercased().replacingOccurrences(of: "U+", with: "")
            }
            return (bounds.first ?? "", bounds.count > 1 ? bounds[1] : "")
        }
    }

    static func render(_ rows: [(from: String, to: String)]) -> String? {
        let valid = rows.filter { UInt32($0.from, radix: 16) != nil }
        let text = valid.map { row in
            UInt32(row.to, radix: 16) == nil || row.to.isEmpty ? "U+\(row.from)" : "U+\(row.from)-U+\(row.to)"
        }.joined(separator: ",")
        return text.isEmpty ? nil : text
    }
}

/// `font-codepoint-map`: "these characters use this font", one row per rule,
/// with named character sets and the native font picker.
struct ConfigCodepointMapEditor: View {
    let model: ConfigEditorModel
    @Environment(\.configRevision) private var revision

    var body: some View {
        #if os(macOS)
            ConfigCodepointMapMacBridge(model: model, revision: revision)
        #else
            ConfigCodepointMapIOSBridge(model: model, revision: revision)
        #endif
    }
}

// MARK: - macOS AppKit Implementation

#if os(macOS)
    private struct ConfigCodepointMapMacBridge: NSViewRepresentable {
        let model: ConfigEditorModel
        let revision: Int

        func makeNSView(context _: Context) -> ConfigCodepointMapNSView {
            ConfigCodepointMapNSView(model: model)
        }

        func updateNSView(_ nsView: ConfigCodepointMapNSView, context _: Context) {
            nsView.configure(revision: revision)
        }

        func sizeThatFits(_ proposal: ProposedViewSize, nsView: ConfigCodepointMapNSView, context _: Context) -> CGSize? {
            let raw = proposal.width ?? 560
            guard raw.isFinite, raw > 0 else { return nil }
            let w = max(320, raw)
            return CGSize(width: w, height: max(28, nsView.fittingSize.height))
        }
    }

    @MainActor
    final class ConfigCodepointMapNSView: NSView {
        private let model: ConfigEditorModel
        private let stack = NSStackView()
        private var pending: CodepointMapping?
        private var lastSig = ""
        private var activePopover: NSPopover?

        init(model: ConfigEditorModel) {
            self.model = model
            super.init(frame: .zero)
            stack.orientation = .vertical
            stack.alignment = .leading
            stack.spacing = RX.Space.s2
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

        private func write(_ values: [String]) {
            model.setOrRemove("font-codepoint-map", values)
            rebuild(force: true)
        }

        private func rebuild(force: Bool) {
            let entries = model.document.overrides["font-codepoint-map"] ?? []
            let sig = "\(pending?.rendered ?? "")|" + entries.joined(separator: "\u{1F}")
            guard force || sig != lastSig else { return }
            lastSig = sig

            for sub in stack.arrangedSubviews { stack.removeArrangedSubview(sub); sub.removeFromSuperview() }

            for (index, entry) in entries.enumerated() {
                if let mapping = CodepointMapping(entry) {
                    let row = makeRow(
                        ranges: mapping.ranges,
                        family: mapping.family,
                        onRanges: { [weak self] newRanges in
                            guard let self else { return }
                            var values = self.model.document.overrides["font-codepoint-map"] ?? []
                            guard values.indices.contains(index), var m = CodepointMapping(values[index]) else { return }
                            m.ranges = newRanges
                            values[index] = m.rendered
                            self.write(values)
                        },
                        onFamily: { [weak self] newFamily in
                            guard let self else { return }
                            var values = self.model.document.overrides["font-codepoint-map"] ?? []
                            guard values.indices.contains(index), var m = CodepointMapping(values[index]) else { return }
                            m.family = newFamily
                            values[index] = m.rendered
                            self.write(values)
                        },
                        onRemove: { [weak self] in
                            guard let self else { return }
                            let values = self.model.document.overrides["font-codepoint-map"] ?? []
                            self.write(values.enumerated().filter { $0.offset != index }.map(\.element))
                        }
                    )
                    stack.addArrangedSubview(row)
                } else {
                    let raw = NSTextField(labelWithString: entry)
                    raw.font = RXNativeFont.mono
                    raw.textColor = RXNativeColor.inkSecondary
                    let rm = makeRemoveButton { [weak self] in
                        guard let self else { return }
                        let values = self.model.document.overrides["font-codepoint-map"] ?? []
                        self.write(values.enumerated().filter { $0.offset != index }.map(\.element))
                    }
                    let row = NSStackView(views: [raw, NSView(), rm])
                    row.orientation = .horizontal
                    row.alignment = .centerY
                    stack.addArrangedSubview(row)
                    row.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
                }
            }

            if let pending {
                let row = makeRow(
                    ranges: pending.ranges,
                    family: "",
                    onRanges: { [weak self] newRanges in
                        self?.pending?.ranges = newRanges
                        self?.rebuild(force: true)
                    },
                    onFamily: { [weak self] newFamily in
                        guard let self, !newFamily.isEmpty, let cur = self.pending else { return }
                        let values = self.model.document.overrides["font-codepoint-map"] ?? []
                        self.pending = nil
                        self.write(values + [CodepointMapping(ranges: cur.ranges, family: newFamily).rendered])
                    },
                    onRemove: { [weak self] in
                        self?.pending = nil
                        self?.rebuild(force: true)
                    }
                )
                stack.addArrangedSubview(row)
            } else {
                let addBtn = CallbackButton(title: ConfigLayout.tr("button.add_rule", default: "Add Rule"), style: .tonal, size: .small, systemImage: "plus") { [weak self] in
                    self?.pending = CodepointMapping(ranges: CodepointRangeSet.presets[0].ranges, family: "")
                    self?.rebuild(force: true)
                }
                stack.addArrangedSubview(addBtn)
            }
            invalidateIntrinsicContentSize()
        }

        private func makeRow(
            ranges: String,
            family: String,
            onRanges: @escaping (String) -> Void,
            onFamily: @escaping (String) -> Void,
            onRemove: @escaping () -> Void
        ) -> NSView {
            let rangeBtn = makeRangeMenuButton(ranges: ranges, onRanges: onRanges)
            let useLbl = NSTextField(labelWithString: ConfigLayout.tr("label.use", default: "use"))
            useLbl.font = RXNativeFont.help
            useLbl.textColor = RXNativeColor.inkSecondary

            let fontPicker = ConfigFontPickerNSView()
            fontPicker.configure(family: family, placeholder: ConfigLayout.tr("placeholder.choose_font", default: "Choose a font…"))
            fontPicker.onSelect = onFamily

            let rm = makeRemoveButton(action: onRemove)
            let row = NSStackView(views: [rangeBtn, useLbl, fontPicker, rm])
            row.orientation = .horizontal
            row.alignment = .centerY
            row.spacing = RX.Space.s2
            return row
        }

        private func makeRangeMenuButton(ranges: String, onRanges: @escaping (String) -> Void) -> NSButton {
            var btnRef: NSButton?
            let btn = CallbackButton(title: CodepointRangeSet.describe(ranges)) { [weak self] in
                guard let self, let anchor = btnRef else { return }
                let menu = NSMenu()
                for preset in CodepointRangeSet.presets {
                    let item = MenuActionItem(title: preset.localizedName) { onRanges(preset.ranges) }
                    item.state = preset.ranges == ranges ? .on : .off
                    menu.addItem(item)
                }
                menu.addItem(.separator())
                menu.addItem(MenuActionItem(title: ConfigLayout.tr("button.custom_ranges", default: "Custom Ranges…")) { [weak self, weak anchor] in
                    guard let self, let anchor else { return }
                    let pop = NSPopover()
                    pop.behavior = .transient
                    pop.contentViewController = CustomRangeEditorMacController(ranges: ranges, onChange: onRanges)
                    pop.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .minY)
                    self.activePopover = pop
                })
                menu.popUp(positioning: nil, at: NSPoint(x: 0, y: anchor.bounds.height), in: anchor)
            }
            btnRef = btn
            btn.lineBreakMode = .byTruncatingTail
            btn.toolTip = ranges
            btn.translatesAutoresizingMaskIntoConstraints = false
            btn.widthAnchor.constraint(equalToConstant: 220).isActive = true
            return btn
        }

        private func makeRemoveButton(action: @escaping () -> Void) -> NSButton {
            let btn = CallbackButton(title: "", action: action)
            let img = RXIcon.appKitImage("minus.circle") ?? NSImage(systemSymbolName: "minus.circle", accessibilityDescription: nil)
            img?.isTemplate = true
            btn.image = img
            btn.isBordered = false
            btn.bezelStyle = .inline
            btn.contentTintColor = RXNativeColor.inkSecondary
            btn.toolTip = ConfigLayout.tr("button.remove_rule", default: "Remove Rule")
            btn.setAccessibilityLabel(ConfigLayout.tr("button.remove_rule", default: "Remove Rule"))
            return btn
        }
    }

    @MainActor
    private final class MenuActionItem: NSMenuItem {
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

    @MainActor
    private final class CustomRangeEditorMacController: NSViewController {
        private var rows: [(from: String, to: String)]
        private let onChange: (String) -> Void
        private let stack = NSStackView()

        init(ranges: String, onChange: @escaping (String) -> Void) {
            rows = CodepointRangeParser.parse(ranges)
            if rows.isEmpty { rows = [("", "")] }
            self.onChange = onChange
            super.init(nibName: nil, bundle: nil)
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) { fatalError() }

        override func loadView() {
            let root = NSView(frame: NSRect(x: 0, y: 0, width: 360, height: 180))
            stack.orientation = .vertical
            stack.alignment = .leading
            stack.spacing = RX.Space.s2
            stack.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(stack)
            NSLayoutConstraint.activate([
                root.widthAnchor.constraint(equalToConstant: 360),
                stack.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: RX.Space.s4),
                stack.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -RX.Space.s4),
                stack.topAnchor.constraint(equalTo: root.topAnchor, constant: RX.Space.s4),
                stack.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -RX.Space.s4),
            ])
            view = root
            rebuild()
        }

        private func commit() {
            if let text = CodepointRangeParser.render(rows) {
                onChange(text)
            }
        }

        private func rebuild() {
            for sub in stack.arrangedSubviews { stack.removeArrangedSubview(sub); sub.removeFromSuperview() }
            let title = NSTextField(labelWithString: ConfigLayout.tr("codepoint.character_ranges", default: "Character Ranges"))
            title.font = RXNativeFont.bodyStrong
            let help = NSTextField(wrappingLabelWithString: ConfigLayout.tr("codepoint.help", default: "Hexadecimal code points; leave To empty for a single character."))
            help.font = RXNativeFont.help
            help.textColor = RXNativeColor.inkSecondary
            stack.addArrangedSubview(title)
            stack.addArrangedSubview(help)

            for index in rows.indices {
                let pfx = NSTextField(labelWithString: "U+")
                pfx.font = RXNativeFont.mono
                pfx.textColor = RXNativeColor.inkSecondary

                let fromField = HexField(text: rows[index].from, placeholder: "E000") { [weak self] val in
                    guard let self, self.rows.indices.contains(index) else { return }
                    self.rows[index].from = val.uppercased()
                    self.commit()
                }
                let mid = NSTextField(labelWithString: ConfigLayout.tr("label.to_u_plus", default: "to U+"))
                mid.font = RXNativeFont.mono
                mid.textColor = RXNativeColor.inkSecondary

                let toField = HexField(text: rows[index].to, placeholder: "F8FF") { [weak self] val in
                    guard let self, self.rows.indices.contains(index) else { return }
                    self.rows[index].to = val.uppercased()
                    self.commit()
                }
                let rm = CallbackButton(title: "") { [weak self] in
                    guard let self, self.rows.count > 1, self.rows.indices.contains(index) else { return }
                    self.rows.remove(at: index)
                    self.commit()
                    self.rebuild()
                }
                let img = RXIcon.appKitImage("minus.circle") ?? NSImage(systemSymbolName: "minus.circle", accessibilityDescription: nil)
                img?.isTemplate = true
                rm.image = img
                rm.isBordered = false
                rm.isEnabled = rows.count > 1
                rm.contentTintColor = RXNativeColor.inkSecondary

                let r = NSStackView(views: [pfx, fromField, mid, toField, rm])
                r.orientation = .horizontal
                r.alignment = .centerY
                r.spacing = RX.Space.s1
                stack.addArrangedSubview(r)
            }

            let addBtn = CallbackButton(title: ConfigLayout.tr("button.add_range", default: "Add Range"), style: .tonal, size: .small) { [weak self] in
                self?.rows.append(("", ""))
                self?.rebuild()
            }
            stack.addArrangedSubview(addBtn)
        }
    }

    @MainActor
    private final class HexField: NSTextField, NSTextFieldDelegate {
        private let onText: (String) -> Void

        init(text: String, placeholder: String, onText: @escaping (String) -> Void) {
            self.onText = onText
            super.init(frame: .zero)
            stringValue = text
            placeholderString = placeholder
            font = RXNativeFont.mono
            delegate = self
            translatesAutoresizingMaskIntoConstraints = false
            widthAnchor.constraint(equalToConstant: 80).isActive = true
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) { fatalError() }

        func controlTextDidChange(_: Notification) { onText(stringValue) }
    }
#else

    // MARK: - iOS UIKit Implementation

    private struct ConfigCodepointMapIOSBridge: UIViewRepresentable {
        let model: ConfigEditorModel
        let revision: Int

        func makeUIView(context _: Context) -> ConfigCodepointMapUIView {
            ConfigCodepointMapUIView(model: model)
        }

        func updateUIView(_ uiView: ConfigCodepointMapUIView, context _: Context) {
            uiView.configure(revision: revision)
        }

        func sizeThatFits(_ proposal: ProposedViewSize, uiView: ConfigCodepointMapUIView, context _: Context) -> CGSize? {
            let raw = proposal.width ?? 340
            guard raw.isFinite, raw > 0 else { return nil }
            let w = max(260, raw)
            let fitted = uiView.systemLayoutSizeFitting(CGSize(width: w, height: UIView.layoutFittingCompressedSize.height), withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel)
            return CGSize(width: w, height: max(36, fitted.height))
        }
    }

    @MainActor
    final class ConfigCodepointMapUIView: UIView {
        private let model: ConfigEditorModel
        private let stack = UIStackView()
        private var pending: CodepointMapping?
        private var lastSig = ""

        init(model: ConfigEditorModel) {
            self.model = model
            super.init(frame: .zero)
            stack.axis = .vertical
            stack.alignment = .leading
            stack.spacing = RX.Space.s2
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

        private func write(_ values: [String]) {
            model.setOrRemove("font-codepoint-map", values)
            rebuild(force: true)
        }

        private func rebuild(force: Bool) {
            let entries = model.document.overrides["font-codepoint-map"] ?? []
            let sig = "\(pending?.rendered ?? "")|" + entries.joined(separator: "\u{1F}")
            guard force || sig != lastSig else { return }
            lastSig = sig

            for sub in stack.arrangedSubviews { stack.removeArrangedSubview(sub); sub.removeFromSuperview() }

            for (index, entry) in entries.enumerated() {
                if let mapping = CodepointMapping(entry) {
                    let row = makeRow(
                        ranges: mapping.ranges,
                        family: mapping.family,
                        onRanges: { [weak self] newRanges in
                            guard let self else { return }
                            var values = self.model.document.overrides["font-codepoint-map"] ?? []
                            guard values.indices.contains(index), var m = CodepointMapping(values[index]) else { return }
                            m.ranges = newRanges
                            values[index] = m.rendered
                            self.write(values)
                        },
                        onFamily: { [weak self] newFamily in
                            guard let self else { return }
                            var values = self.model.document.overrides["font-codepoint-map"] ?? []
                            guard values.indices.contains(index), var m = CodepointMapping(values[index]) else { return }
                            m.family = newFamily
                            values[index] = m.rendered
                            self.write(values)
                        },
                        onRemove: { [weak self] in
                            guard let self else { return }
                            let values = self.model.document.overrides["font-codepoint-map"] ?? []
                            self.write(values.enumerated().filter { $0.offset != index }.map(\.element))
                        }
                    )
                    stack.addArrangedSubview(row)
                } else {
                    let raw = UILabel()
                    raw.text = entry
                    raw.font = RXNativeFont.mono
                    raw.textColor = RXNativeColor.inkSecondary
                    raw.numberOfLines = 0
                    let rm = UIButton(type: .system, primaryAction: UIAction(image: UIImage(systemName: "minus.circle")) { [weak self] _ in
                        guard let self else { return }
                        let values = self.model.document.overrides["font-codepoint-map"] ?? []
                        self.write(values.enumerated().filter { $0.offset != index }.map(\.element))
                    })
                    rm.tintColor = RXNativeColor.inkSecondary
                    let row = UIStackView(arrangedSubviews: [raw, rm])
                    row.axis = .horizontal
                    row.alignment = .center
                    stack.addArrangedSubview(row)
                }
            }

            if let pending {
                let row = makeRow(
                    ranges: pending.ranges,
                    family: "",
                    onRanges: { [weak self] newRanges in
                        self?.pending?.ranges = newRanges
                        self?.rebuild(force: true)
                    },
                    onFamily: { [weak self] newFamily in
                        guard let self, !newFamily.isEmpty, let cur = self.pending else { return }
                        let values = self.model.document.overrides["font-codepoint-map"] ?? []
                        self.pending = nil
                        self.write(values + [CodepointMapping(ranges: cur.ranges, family: newFamily).rendered])
                    },
                    onRemove: { [weak self] in
                        self?.pending = nil
                        self?.rebuild(force: true)
                    }
                )
                stack.addArrangedSubview(row)
            } else {
                var cfg = UIButton.Configuration.gray()
                cfg.title = ConfigLayout.tr("button.add_rule", default: "Add Rule")
                cfg.image = UIImage(systemName: "plus", withConfiguration: UIImage.SymbolConfiguration(pointSize: 11, weight: .semibold))
                cfg.imagePadding = 4
                cfg.buttonSize = .small
                let addBtn = UIButton(configuration: cfg, primaryAction: UIAction { [weak self] _ in
                    self?.pending = CodepointMapping(ranges: CodepointRangeSet.presets[0].ranges, family: "")
                    self?.rebuild(force: true)
                })
                stack.addArrangedSubview(addBtn)
            }
            invalidateIntrinsicContentSize()
        }

        private func makeRow(
            ranges: String,
            family: String,
            onRanges: @escaping (String) -> Void,
            onFamily: @escaping (String) -> Void,
            onRemove: @escaping () -> Void
        ) -> UIView {
            var rangeCfg = UIButton.Configuration.gray()
            rangeCfg.title = CodepointRangeSet.describe(ranges)
            rangeCfg.image = UIImage(systemName: "chevron.up.chevron.down", withConfiguration: UIImage.SymbolConfiguration(pointSize: 10, weight: .semibold))
            rangeCfg.imagePlacement = .trailing
            rangeCfg.imagePadding = 6
            let rangeBtn = UIButton(configuration: rangeCfg)
            rangeBtn.showsMenuAsPrimaryAction = true
            let presetActions = CodepointRangeSet.presets.map { preset in
                UIAction(title: preset.localizedName, state: preset.ranges == ranges ? .on : .off) { _ in onRanges(preset.ranges) }
            }
            let customAction = UIAction(title: ConfigLayout.tr("button.custom_ranges", default: "Custom Ranges…")) { [weak self] _ in
                guard let self, let hostVC = self.nearestViewController() else { return }
                let editor = CustomRangeEditorIOSController(ranges: ranges, onChange: onRanges)
                let nav = UINavigationController(rootViewController: editor)
                hostVC.present(nav, animated: true)
            }
            rangeBtn.menu = UIMenu(children: [UIMenu(options: .displayInline, children: presetActions), customAction])

            let fontPicker = ConfigFontPickerUIView()
            fontPicker.configure(family: family, placeholder: ConfigLayout.tr("placeholder.choose_font", default: "Choose a font…"))
            fontPicker.onSelect = onFamily

            let rm = UIButton(type: .system, primaryAction: UIAction(image: UIImage(systemName: "minus.circle")) { _ in onRemove() })
            rm.tintColor = RXNativeColor.inkSecondary

            let top = UIStackView(arrangedSubviews: [rangeBtn, rm])
            top.axis = .horizontal
            top.alignment = .center
            top.spacing = RX.Space.s2

            let stack = UIStackView(arrangedSubviews: [top, fontPicker])
            stack.axis = .vertical
            stack.alignment = .leading
            stack.spacing = 6
            return stack
        }

        private func nearestViewController() -> UIViewController? {
            var r: UIResponder? = next
            while let cur = r {
                if let vc = cur as? UIViewController { return vc }
                r = cur.next
            }
            return nil
        }
    }

    @MainActor
    private final class CustomRangeEditorIOSController: UIViewController {
        private var rows: [(from: String, to: String)]
        private let onChange: (String) -> Void
        private let stack = UIStackView()

        init(ranges: String, onChange: @escaping (String) -> Void) {
            rows = CodepointRangeParser.parse(ranges)
            if rows.isEmpty { rows = [("", "")] }
            self.onChange = onChange
            super.init(nibName: nil, bundle: nil)
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) { fatalError() }

        override func viewDidLoad() {
            super.viewDidLoad()
            title = ConfigLayout.tr("codepoint.character_ranges", default: "Character Ranges")
            view.backgroundColor = .systemGroupedBackground
            navigationItem.rightBarButtonItem = UIBarButtonItem(barButtonSystemItem: .done, target: self, action: #selector(doneTapped))

            stack.axis = .vertical
            stack.spacing = RX.Space.s3
            stack.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(stack)
            NSLayoutConstraint.activate([
                stack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
                stack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),
                stack.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 16),
            ])
            rebuild()
        }

        @objc private func doneTapped() {
            commit()
            dismiss(animated: true)
        }

        private func commit() {
            if let text = CodepointRangeParser.render(rows) {
                onChange(text)
            }
        }

        private func rebuild() {
            for sub in stack.arrangedSubviews { stack.removeArrangedSubview(sub); sub.removeFromSuperview() }
            let help = UILabel()
            help.text = ConfigLayout.tr("codepoint.help", default: "Hexadecimal code points; leave To empty for a single character.")
            help.font = RXNativeFont.help
            help.textColor = RXNativeColor.inkSecondary
            help.numberOfLines = 0
            stack.addArrangedSubview(help)

            for index in rows.indices {
                let fromField = UITextField()
                fromField.text = rows[index].from
                fromField.placeholder = "E000"
                fromField.font = RXNativeFont.mono
                fromField.borderStyle = .roundedRect
                fromField.autocapitalizationType = .allCharacters
                fromField.addAction(UIAction { [weak self, weak fromField] _ in
                    guard let self, self.rows.indices.contains(index) else { return }
                    self.rows[index].from = (fromField?.text ?? "").uppercased()
                    self.commit()
                }, for: .editingChanged)

                let mid = UILabel()
                mid.text = ConfigLayout.tr("label.to_u_plus", default: "to U+")
                mid.font = RXNativeFont.mono
                mid.textColor = RXNativeColor.inkSecondary

                let toField = UITextField()
                toField.text = rows[index].to
                toField.placeholder = "F8FF"
                toField.font = RXNativeFont.mono
                toField.borderStyle = .roundedRect
                toField.autocapitalizationType = .allCharacters
                toField.addAction(UIAction { [weak self, weak toField] _ in
                    guard let self, self.rows.indices.contains(index) else { return }
                    self.rows[index].to = (toField?.text ?? "").uppercased()
                    self.commit()
                }, for: .editingChanged)

                let rm = UIButton(type: .system, primaryAction: UIAction(image: UIImage(systemName: "minus.circle")) { [weak self] _ in
                    guard let self, self.rows.count > 1, self.rows.indices.contains(index) else { return }
                    self.rows.remove(at: index)
                    self.commit()
                    self.rebuild()
                })
                rm.tintColor = RXNativeColor.inkSecondary
                rm.isEnabled = rows.count > 1

                let r = UIStackView(arrangedSubviews: [fromField, mid, toField, rm])
                r.axis = .horizontal
                r.alignment = .center
                r.spacing = 6
                stack.addArrangedSubview(r)
            }

            var cfg = UIButton.Configuration.gray()
            cfg.title = ConfigLayout.tr("button.add_range", default: "Add Range")
            cfg.image = UIImage(systemName: "plus")
            cfg.buttonSize = .small
            let addBtn = UIButton(configuration: cfg, primaryAction: UIAction { [weak self] _ in
                self?.rows.append(("", ""))
                self?.rebuild()
            })
            stack.addArrangedSubview(addBtn)
        }
    }
#endif
