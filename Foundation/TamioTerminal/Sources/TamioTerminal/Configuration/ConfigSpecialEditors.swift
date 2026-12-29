#if os(macOS)
    import AppKit
#else
    import UIKit
#endif
import Foundation
import SwiftUI
import TamioDesign

/// Hex color parsing/formatting shared by the AppKit/UIKit configuration editors.
enum ConfigHexCodec {
    private static let namedRGB: [String: (CGFloat, CGFloat, CGFloat)] = [
        "black": (0, 0, 0),
        "silver": (0.75, 0.75, 0.75),
        "gray": (0.5, 0.5, 0.5),
        "grey": (0.5, 0.5, 0.5),
        "white": (1, 1, 1),
        "maroon": (0.5, 0, 0),
        "red": (1, 0, 0),
        "purple": (0.5, 0, 0.5),
        "fuchsia": (1, 0, 1),
        "green": (0, 0.5, 0),
        "lime": (0, 1, 0),
        "olive": (0.5, 0.5, 0),
        "yellow": (1, 1, 0),
        "navy": (0, 0, 0.5),
        "blue": (0, 0, 1),
        "teal": (0, 0.5, 0.5),
        "aqua": (0, 1, 1),
        "cyan": (0, 1, 1),
        "magenta": (1, 0, 1),
        "orange": (1, 0.65, 0),
        "pink": (1, 0.75, 0.8),
        "brown": (0.65, 0.16, 0.16),
    ]

    static func rgb(_ source: String) -> (r: CGFloat, g: CGFloat, b: CGFloat) {
        let raw = source.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "#", with: "")
        if raw.count == 6, let n = UInt64(raw, radix: 16) {
            return (
                CGFloat((n >> 16) & 0xFF) / 255,
                CGFloat((n >> 8) & 0xFF) / 255,
                CGFloat(n & 0xFF) / 255
            )
        }
        if let named = namedRGB[raw.lowercased()] {
            return named
        }
        return (0, 0, 0)
    }

    static func platformColor(_ source: String) -> RXPlatformColor {
        let c = rgb(source)
        #if os(macOS)
            return NSColor(srgbRed: c.r, green: c.g, blue: c.b, alpha: 1)
        #else
            return UIColor(red: c.r, green: c.g, blue: c.b, alpha: 1)
        #endif
    }

    static func hexString(_ color: RXPlatformColor) -> String {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        #if os(macOS)
            guard let srgb = color.usingColorSpace(.sRGB) else { return "#000000" }
            srgb.getRed(&r, green: &g, blue: &b, alpha: &a)
        #else
            guard color.getRed(&r, green: &g, blue: &b, alpha: &a) else { return "#000000" }
        #endif
        return String(format: "#%02x%02x%02x", Int((r * 255).rounded()), Int((g * 255).rounded()), Int((b * 255).rounded()))
    }
}

// MARK: - SwiftUI Bridges

struct ConfigThemePicker: View {
    @Binding var value: String
    var onClear: (() -> Void)?

    var body: some View {
        #if os(macOS)
            ConfigThemePickerMacBridge(
                value: value,
                onChange: { value = $0 },
                onClear: onClear ?? { value = "" }
            )
        #else
            ConfigThemePickerIOSBridge(
                value: value,
                onChange: { value = $0 },
                onClear: onClear ?? { value = "" }
            )
        #endif
    }
}

/// The 16 (or 256) palette swatches: virtualized collection view with color well, hex field, and reset.
struct ConfigPaletteEditor: View {
    let model: ConfigEditorModel
    /// Its row says when to draw again (see `ConfigEditorModel.Scope`).
    @Environment(\.configRevision) private var revision
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        #if os(macOS)
            ConfigPaletteEditorMacBridge(model: model, dark: scheme == .dark, revision: revision)
        #else
            ConfigPaletteEditorIOSBridge(model: model, dark: scheme == .dark, revision: revision)
        #endif
    }
}

// MARK: - Shared Selection Logic

private enum ConfigThemeSelection {
    static func selected(value: String, darkSide: Bool) -> String {
        guard let sides = ConfigDocument.themeSides(value) else { return value }
        return darkSide ? sides.dark : sides.light
    }

    static func apply(_ name: String, currentValue: String, darkSide: Bool, onChange: (String) -> Void, onClear: () -> Void) {
        if let sides = ConfigDocument.themeSides(currentValue) {
            let light = darkSide ? sides.light : name
            let dark = darkSide ? name : sides.dark
            if light.isEmpty, dark.isEmpty {
                onClear()
            } else {
                onChange("light:\(light),dark:\(dark)")
            }
        } else if name.isEmpty {
            onClear()
        } else {
            onChange(name)
        }
    }

    static func toggleDual(_ enabled: Bool, currentValue: String, darkSide: Bool, onChange: (String) -> Void, onClear: () -> Void) {
        let sel = selected(value: currentValue, darkSide: darkSide)
        if enabled {
            onChange("light:\(currentValue),dark:\(currentValue)")
        } else if sel.isEmpty {
            onClear()
        } else {
            onChange(sel)
        }
    }

    static func filteredNames(query: String) -> [String] {
        guard !query.isEmpty else { return ConfigCatalog.shared.themeNames }
        return ConfigCatalog.shared.themeNames.filter { $0.localizedCaseInsensitiveContains(query) }
    }
}

// MARK: - macOS AppKit Implementations

#if os(macOS)
    private struct ConfigThemePickerMacBridge: NSViewRepresentable {
        let value: String
        let onChange: (String) -> Void
        let onClear: () -> Void

        func makeNSView(context _: Context) -> ConfigThemePickerNSView {
            ConfigThemePickerNSView()
        }

        func updateNSView(_ nsView: ConfigThemePickerNSView, context _: Context) {
            nsView.onChange = onChange
            nsView.onClear = onClear
            nsView.configure(value: value)
        }

        func sizeThatFits(_ proposal: ProposedViewSize, nsView: ConfigThemePickerNSView, context _: Context) -> CGSize? {
            let width = max(240, proposal.width ?? 520)
            guard width.isFinite else { return nil }
            nsView.updateGridColumns(forWidth: width)
            let h = nsView.preferredHeight(forWidth: width)
            return CGSize(width: width, height: h)
        }
    }

    @MainActor
    final class ConfigThemePickerNSView: NSView, NSSearchFieldDelegate, NSCollectionViewDataSource, NSCollectionViewDelegateFlowLayout {
        var onChange: ((String) -> Void)?
        var onClear: (() -> Void)?

        private var value = ""
        private var darkSide = false
        private var query = ""
        private var names: [String] = ConfigCatalog.shared.themeNames
        private var lastItemWidth: CGFloat = 160

        private let dualSwitch = NSSwitch()
        private let sidePicker = RXMailCategoryPickerView(compact: true, scrollEnabled: false)
        private let searchField = NSSearchField()
        private let statusLabel = NSTextField(wrappingLabelWithString: "")
        private let removeButton = NSButton(title: ConfigLayout.tr("action.remove", default: "Remove"), target: nil, action: nil)
        private let warningLabel = NSTextField(wrappingLabelWithString: "")
        private let scrollView = NSScrollView()
        private let collectionView = NSCollectionView()
        private let flowLayout = NSCollectionViewFlowLayout()

        private static let itemID = NSUserInterfaceItemIdentifier("ConfigThemeItem")

        override init(frame frameRect: NSRect) {
            super.init(frame: frameRect)
            setupUI()
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) { fatalError() }

        private func setupUI() {
            let toggleRow = NSStackView()
            toggleRow.orientation = .horizontal
            toggleRow.alignment = .centerY
            toggleRow.spacing = RX.Space.s2

            dualSwitch.controlSize = .small
            dualSwitch.target = self
            dualSwitch.action = #selector(dualToggled)
            let toggleTitle = NSTextField(labelWithString: ConfigLayout.tr("toggle.separate_light_dark_themes", default: "Separate light and dark themes"))
            toggleTitle.font = RXNativeFont.body
            toggleTitle.textColor = RXNativeColor.ink

            sidePicker.onSelect = { [weak self] id in
                guard let self else { return }
                self.darkSide = (id == "dark")
                self.refreshLabels(animated: true)
                self.collectionView.reloadData()
            }
            sidePicker.setContentHuggingPriority(.required, for: .horizontal)
            sidePicker.isHidden = true

            toggleRow.addArrangedSubview(dualSwitch)
            toggleRow.addArrangedSubview(toggleTitle)
            toggleRow.addArrangedSubview(sidePicker)
            toggleRow.addArrangedSubview(NSView())

            searchField.placeholderString = String(format: ConfigLayout.tr("theme.search_placeholder", default: "Search %d themes"), ConfigCatalog.shared.themeNames.count)
            searchField.delegate = self
            searchField.target = self
            searchField.action = #selector(searchChanged)

            statusLabel.font = RXNativeFont.help
            statusLabel.textColor = RXNativeColor.inkSecondary
            statusLabel.lineBreakMode = .byWordWrapping
            statusLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

            removeButton.bezelStyle = .inline
            removeButton.controlSize = .small
            removeButton.isBordered = false
            removeButton.contentTintColor = RXNativeColor.accent
            removeButton.toolTip = ConfigLayout.tr("theme.remove_help", default: "Use no theme; the base colors below apply")
            removeButton.target = self
            removeButton.action = #selector(removeTapped)
            removeButton.setContentHuggingPriority(.required, for: .horizontal)

            let statusRow = NSStackView(views: [statusLabel, removeButton])
            statusRow.orientation = .horizontal
            statusRow.alignment = .centerY
            statusRow.spacing = RX.Space.s2

            warningLabel.font = RXNativeFont.help
            warningLabel.textColor = RXNativeColor.danger
            warningLabel.lineBreakMode = .byWordWrapping
            warningLabel.isHidden = true

            flowLayout.minimumInteritemSpacing = RX.Space.s2
            flowLayout.minimumLineSpacing = RX.Space.s2
            flowLayout.sectionInset = NSEdgeInsets(top: 3, left: 3, bottom: 3, right: 3)

            collectionView.collectionViewLayout = flowLayout
            collectionView.backgroundColors = [.clear]
            collectionView.isSelectable = true
            collectionView.allowsMultipleSelection = false
            collectionView.dataSource = self
            collectionView.delegate = self
            collectionView.register(ConfigThemeMacItem.self, forItemWithIdentifier: Self.itemID)

            scrollView.documentView = collectionView
            scrollView.drawsBackground = false
            scrollView.hasVerticalScroller = true
            scrollView.autohidesScrollers = true
            scrollView.borderType = .noBorder
            scrollView.translatesAutoresizingMaskIntoConstraints = false
            scrollView.heightAnchor.constraint(equalToConstant: 280).isActive = true

            let stack = NSStackView(views: [toggleRow, searchField, statusRow, warningLabel, scrollView])
            stack.orientation = .vertical
            stack.alignment = .leading
            stack.spacing = RX.Space.s3
            stack.translatesAutoresizingMaskIntoConstraints = false
            addSubview(stack)

            NSLayoutConstraint.activate([
                stack.leadingAnchor.constraint(equalTo: leadingAnchor),
                stack.trailingAnchor.constraint(equalTo: trailingAnchor),
                stack.topAnchor.constraint(equalTo: topAnchor),
                stack.bottomAnchor.constraint(equalTo: bottomAnchor),
                toggleRow.widthAnchor.constraint(equalTo: stack.widthAnchor),
                searchField.widthAnchor.constraint(equalTo: stack.widthAnchor),
                statusRow.widthAnchor.constraint(equalTo: stack.widthAnchor),
                warningLabel.widthAnchor.constraint(equalTo: stack.widthAnchor),
                scrollView.widthAnchor.constraint(equalTo: stack.widthAnchor),
            ])
        }

        func configure(value: String) {
            let changed = value != self.value
            self.value = value
            refreshLabels()
            if changed {
                collectionView.reloadData()
            }
        }

        func updateGridColumns(forWidth width: CGFloat) {
            let inner = max(150, width - 6 - 16)
            let cols = max(1, Int((inner + RX.Space.s2) / (150 + RX.Space.s2)))
            let itemW = floor((inner - CGFloat(cols - 1) * RX.Space.s2) / CGFloat(cols))
            guard abs(itemW - lastItemWidth) > 1 else { return }
            lastItemWidth = itemW
            flowLayout.invalidateLayout()
        }

        func preferredHeight(forWidth _: CGFloat) -> CGFloat {
            let base: CGFloat = 280 + 24 + 26 + 22 + RX.Space.s3 * 3
            return warningLabel.isHidden ? base : base + 22 + RX.Space.s3
        }

        private func refreshLabels(animated: Bool = false) {
            let isDual = ConfigDocument.themeSides(value) != nil
            dualSwitch.state = isDual ? .on : .off
            sidePicker.isHidden = !isDual
            sidePicker.configure(
                items: [
                    RXMailPickerItem(id: "light", title: "Light", systemImage: "sun.max.fill", tint: .systemOrange, showsTitleWhenUnselected: true),
                    RXMailPickerItem(id: "dark", title: "Dark", systemImage: "moon.fill", tint: .systemIndigo, showsTitleWhenUnselected: true),
                ],
                selectedID: darkSide ? "dark" : "light",
                animated: animated
            )

            let selected = ConfigThemeSelection.selected(value: value, darkSide: darkSide)
            statusLabel.stringValue = selected.isEmpty
                ? ConfigLayout.tr("theme.no_theme_help", default: "No theme: the base colors below apply.")
                : String(format: ConfigLayout.tr("theme.using_theme", default: "Using %@"), selected)
            removeButton.isHidden = selected.isEmpty

            if !selected.isEmpty, ConfigCatalog.shared.themes[selected] == nil {
                warningLabel.stringValue = String(format: ConfigLayout.tr("theme.not_bundled_warning", default: "“%@” is not a bundled theme, so it is not applied. Pick one below."), selected)
                warningLabel.isHidden = false
            } else {
                warningLabel.isHidden = true
            }
        }

        @objc private func dualToggled() {
            ConfigThemeSelection.toggleDual(
                dualSwitch.state == .on,
                currentValue: value,
                darkSide: darkSide,
                onChange: { [weak self] in self?.onChange?($0) },
                onClear: { [weak self] in self?.onClear?() }
            )
        }

        @objc private func removeTapped() {
            ConfigThemeSelection.apply(
                "",
                currentValue: value,
                darkSide: darkSide,
                onChange: { [weak self] in self?.onChange?($0) },
                onClear: { [weak self] in self?.onClear?() }
            )
        }

        @objc private func searchChanged() {
            applyFilter(searchField.stringValue)
        }

        func controlTextDidChange(_ obj: Notification) {
            if let field = obj.object as? NSSearchField {
                applyFilter(field.stringValue)
            }
        }

        private func applyFilter(_ text: String) {
            guard text != query else { return }
            query = text
            names = ConfigThemeSelection.filteredNames(query: text)
            collectionView.reloadData()
        }

        override func layout() {
            super.layout()
            updateGridColumns(forWidth: bounds.width)
        }

        func collectionView(_: NSCollectionView, numberOfItemsInSection _: Int) -> Int {
            names.count
        }

        func collectionView(_ collectionView: NSCollectionView, itemForRepresentedObjectAt indexPath: IndexPath) -> NSCollectionViewItem {
            let item = collectionView.makeItem(withIdentifier: Self.itemID, for: indexPath) as! ConfigThemeMacItem
            let name = names[indexPath.item]
            let selected = ConfigThemeSelection.selected(value: value, darkSide: darkSide) == name
            item.configure(name: name, theme: ConfigCatalog.shared.themes[name], isSelected: selected)
            return item
        }

        func collectionView(_: NSCollectionView, didSelectItemsAt indexPaths: Set<IndexPath>) {
            guard let indexPath = indexPaths.first, names.indices.contains(indexPath.item) else { return }
            let name = names[indexPath.item]
            ConfigThemeSelection.apply(
                name,
                currentValue: value,
                darkSide: darkSide,
                onChange: { [weak self] in self?.onChange?($0) },
                onClear: { [weak self] in self?.onClear?() }
            )
            collectionView.deselectItems(at: indexPaths)
        }

        func collectionView(_: NSCollectionView, layout _: NSCollectionViewLayout, sizeForItemAt _: IndexPath) -> NSSize {
            NSSize(width: max(150, lastItemWidth), height: 66)
        }
    }

    @MainActor
    private final class ThemeStripNSView: NSView {
        var colors: [NSColor] = [] { didSet { needsDisplay = true } }

        override init(frame frameRect: NSRect) {
            super.init(frame: frameRect)
            wantsLayer = true
            layer?.cornerRadius = 2
            layer?.masksToBounds = true
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) { fatalError() }

        override func draw(_ dirtyRect: NSRect) {
            super.draw(dirtyRect)
            guard !colors.isEmpty else { return }
            let gap: CGFloat = 2
            let w = max(1, (bounds.width - gap * CGFloat(colors.count - 1)) / CGFloat(colors.count))
            for (i, c) in colors.enumerated() {
                c.setFill()
                NSBezierPath(rect: NSRect(x: CGFloat(i) * (w + gap), y: 0, width: w, height: bounds.height)).fill()
            }
        }
    }

    @MainActor
    private final class ConfigThemeMacItem: NSCollectionViewItem {
        private let nameLabel = NSTextField(labelWithString: "")
        private let strip = ThemeStripNSView()
        private let sampleLabel = NSTextField(labelWithString: "❯ tamio ~/project")
        private var isThemeSelected = false

        override func loadView() {
            let box = NSView()
            box.wantsLayer = true
            box.layer?.cornerRadius = RX.Radius.md
            box.layer?.cornerCurve = .continuous

            nameLabel.font = .systemFont(ofSize: 11, weight: .medium)
            nameLabel.lineBreakMode = .byTruncatingTail
            strip.translatesAutoresizingMaskIntoConstraints = false
            strip.heightAnchor.constraint(equalToConstant: 8).isActive = true
            sampleLabel.font = .monospacedSystemFont(ofSize: 10, weight: .regular)

            let stack = NSStackView(views: [nameLabel, strip, sampleLabel])
            stack.orientation = .vertical
            stack.alignment = .leading
            stack.spacing = 6
            stack.translatesAutoresizingMaskIntoConstraints = false
            box.addSubview(stack)

            NSLayoutConstraint.activate([
                stack.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 10),
                stack.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -10),
                stack.centerYAnchor.constraint(equalTo: box.centerYAnchor),
                strip.widthAnchor.constraint(equalTo: stack.widthAnchor),
                nameLabel.widthAnchor.constraint(lessThanOrEqualTo: stack.widthAnchor),
            ])
            view = box
        }

        func configure(name: String, theme: ConfigTheme?, isSelected: Bool) {
            isThemeSelected = isSelected
            let fg = ConfigHexCodec.platformColor(theme?.foreground ?? "#ffffff")
            let bg = ConfigHexCodec.platformColor(theme?.background ?? "#000000")
            nameLabel.stringValue = name
            nameLabel.textColor = fg
            sampleLabel.textColor = fg
            view.toolTip = name
            view.setAccessibilityLabel(name)
            strip.colors = (theme?.palette.prefix(8) ?? []).map { ConfigHexCodec.platformColor($0) }
            view.layer?.backgroundColor = bg.cgColor
            updateBorder()
        }

        private func updateBorder() {
            view.effectiveAppearance.performAsCurrentDrawingAppearance {
                view.layer?.borderWidth = isThemeSelected ? 2 : 1
                view.layer?.borderColor = (isThemeSelected ? RXNativeColor.accent : RXNativeColor.hairline).cgColor
            }
        }
    }

    // MARK: macOS Palette Editor

    private struct ConfigPaletteEditorMacBridge: NSViewRepresentable {
        let model: ConfigEditorModel
        let dark: Bool
        let revision: Int

        func makeNSView(context _: Context) -> ConfigPaletteEditorNSView {
            ConfigPaletteEditorNSView(model: model)
        }

        func updateNSView(_ nsView: ConfigPaletteEditorNSView, context _: Context) {
            nsView.configure(dark: dark, revision: revision)
        }

        func sizeThatFits(_ proposal: ProposedViewSize, nsView: ConfigPaletteEditorNSView, context _: Context) -> CGSize? {
            let width = max(240, proposal.width ?? 520)
            guard width.isFinite else { return nil }
            nsView.updateGridColumns(forWidth: width)
            return CGSize(width: width, height: nsView.preferredHeight(forWidth: width))
        }
    }

    @MainActor
    final class ConfigPaletteEditorNSView: NSView, NSCollectionViewDataSource, NSCollectionViewDelegateFlowLayout {
        private let model: ConfigEditorModel
        private var dark = true
        private var extended = false
        private var lastRevision = -1
        private var lastItemWidth: CGFloat = 154

        private let extendedSwitch = NSSwitch()
        private let scrollView = NSScrollView()
        private let collectionView = NSCollectionView()
        private let flowLayout = NSCollectionViewFlowLayout()
        private var scrollHeightConstraint: NSLayoutConstraint!

        private static let itemID = NSUserInterfaceItemIdentifier("ConfigPaletteItem")

        init(model: ConfigEditorModel) {
            self.model = model
            super.init(frame: .zero)
            setupUI()
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) { fatalError() }

        private func setupUI() {
            extendedSwitch.controlSize = .small
            extendedSwitch.target = self
            extendedSwitch.action = #selector(toggleExtended)
            let label = NSTextField(labelWithString: ConfigLayout.tr("palette.show_all_256", default: "Show all 256 colors"))
            label.font = RXNativeFont.body
            label.textColor = RXNativeColor.ink

            let header = NSStackView(views: [extendedSwitch, label, NSView()])
            header.orientation = .horizontal
            header.alignment = .centerY
            header.spacing = RX.Space.s2

            flowLayout.minimumInteritemSpacing = RX.Space.s2
            flowLayout.minimumLineSpacing = RX.Space.s2
            flowLayout.sectionInset = NSEdgeInsetsZero

            collectionView.collectionViewLayout = flowLayout
            collectionView.backgroundColors = [.clear]
            collectionView.isSelectable = false
            collectionView.dataSource = self
            collectionView.delegate = self
            collectionView.register(ConfigPaletteMacItem.self, forItemWithIdentifier: Self.itemID)

            scrollView.documentView = collectionView
            scrollView.drawsBackground = false
            scrollView.hasVerticalScroller = true
            scrollView.autohidesScrollers = true
            scrollView.borderType = .noBorder
            scrollView.translatesAutoresizingMaskIntoConstraints = false
            scrollHeightConstraint = scrollView.heightAnchor.constraint(equalToConstant: 168)
            scrollHeightConstraint.isActive = true

            let stack = NSStackView(views: [header, scrollView])
            stack.orientation = .vertical
            stack.alignment = .leading
            stack.spacing = RX.Space.s3
            stack.translatesAutoresizingMaskIntoConstraints = false
            addSubview(stack)

            NSLayoutConstraint.activate([
                stack.leadingAnchor.constraint(equalTo: leadingAnchor),
                stack.trailingAnchor.constraint(equalTo: trailingAnchor),
                stack.topAnchor.constraint(equalTo: topAnchor),
                stack.bottomAnchor.constraint(equalTo: bottomAnchor),
                header.widthAnchor.constraint(equalTo: stack.widthAnchor),
                scrollView.widthAnchor.constraint(equalTo: stack.widthAnchor),
            ])
        }

        func configure(dark: Bool, revision: Int) {
            let needsReload = dark != self.dark || revision != lastRevision
            self.dark = dark
            lastRevision = revision
            if needsReload {
                collectionView.reloadData()
            }
        }

        @objc private func toggleExtended() {
            extended = extendedSwitch.state == .on
            updateScrollHeight(forWidth: max(240, bounds.width))
            collectionView.reloadData()
            invalidateIntrinsicContentSize()
        }

        private func columnCount(forWidth width: CGFloat) -> Int {
            max(1, Int((max(150, width - 16) + RX.Space.s2) / (150 + RX.Space.s2)))
        }

        func updateGridColumns(forWidth width: CGFloat) {
            let inner = max(150, width - 16)
            let cols = columnCount(forWidth: width)
            let itemW = floor((inner - CGFloat(cols - 1) * RX.Space.s2) / CGFloat(cols))
            if abs(itemW - lastItemWidth) > 1 {
                lastItemWidth = itemW
                flowLayout.invalidateLayout()
            }
            updateScrollHeight(forWidth: width)
        }

        private func updateScrollHeight(forWidth width: CGFloat) {
            let cols = columnCount(forWidth: width)
            let count = extended ? 256 : 16
            let rows = Int(ceil(Double(count) / Double(cols)))
            let fullH = CGFloat(rows) * 34 + CGFloat(max(0, rows - 1)) * RX.Space.s2
            scrollHeightConstraint.constant = extended ? min(360, fullH) : fullH
        }

        func preferredHeight(forWidth width: CGFloat) -> CGFloat {
            let minCell: CGFloat = extended ? 54 : 68
            let cols = max(2, Int((max(180, width) + RX.Space.s2) / (minCell + RX.Space.s2)))
            let count = extended ? 256 : 16
            let rows = Int(ceil(Double(count) / Double(cols)))
            let fullH = CGFloat(rows) * 34 + CGFloat(max(0, rows - 1)) * RX.Space.s2
            return 22 + RX.Space.s3 + (extended ? min(360, fullH) : fullH)
        }

        override func layout() {
            super.layout()
            updateGridColumns(forWidth: bounds.width)
        }

        func collectionView(_: NSCollectionView, numberOfItemsInSection _: Int) -> Int {
            extended ? 256 : 16
        }

        func collectionView(_ collectionView: NSCollectionView, itemForRepresentedObjectAt indexPath: IndexPath) -> NSCollectionViewItem {
            let item = collectionView.makeItem(withIdentifier: Self.itemID, for: indexPath) as! ConfigPaletteMacItem
            let index = indexPath.item
            let hex = model.document.effectivePalette(index, dark: dark)
            let isOverridden = model.document.paletteOverrides[index] != nil
            item.configure(
                index: index,
                hex: hex,
                isOverridden: isOverridden,
                onChange: { [weak self] newHex in
                    self?.model.edit { $0.setPalette(index, color: newHex) }
                },
                onReset: { [weak self] in
                    self?.model.edit { $0.setPalette(index, color: nil) }
                }
            )
            return item
        }

        func collectionView(_: NSCollectionView, layout _: NSCollectionViewLayout, sizeForItemAt _: IndexPath) -> NSSize {
            NSSize(width: max(150, lastItemWidth), height: 34)
        }
    }

    @MainActor
    private final class ConfigPaletteMacItem: NSCollectionViewItem, NSTextFieldDelegate {
        private let indexLabel = NSTextField(labelWithString: "")
        private let colorWell = NSColorWell()
        private let hexField = NSTextField(string: "")
        private let resetButton = NSButton()
        private var onChange: ((String) -> Void)?
        private var onReset: (() -> Void)?

        override func loadView() {
            let box = NSView()
            box.wantsLayer = true
            box.layer?.cornerRadius = RX.Radius.md
            box.layer?.cornerCurve = .continuous

            indexLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
            indexLabel.textColor = RXNativeColor.inkSecondary
            indexLabel.alignment = .right
            indexLabel.translatesAutoresizingMaskIntoConstraints = false
            indexLabel.widthAnchor.constraint(equalToConstant: 22).isActive = true

            if #available(macOS 13.0, *) {
                colorWell.colorWellStyle = .minimal
            }
            colorWell.supportsAlpha = false
            colorWell.target = self
            colorWell.action = #selector(colorPicked)
            colorWell.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                colorWell.widthAnchor.constraint(equalToConstant: 36),
                colorWell.heightAnchor.constraint(equalToConstant: 22),
            ])

            hexField.isBordered = false
            hexField.drawsBackground = false
            hexField.focusRingType = .none
            hexField.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
            hexField.textColor = RXNativeColor.ink
            hexField.placeholderString = ConfigLayout.tr("palette.color_field", default: "Color")
            hexField.delegate = self

            let resetImg = RXIcon.appKitImage("arrow.counterclockwise") ?? NSImage(systemSymbolName: "arrow.counterclockwise", accessibilityDescription: nil)
            resetImg?.isTemplate = true
            resetButton.image = resetImg
            resetButton.isBordered = false
            resetButton.bezelStyle = .inline
            resetButton.controlSize = .small
            resetButton.contentTintColor = RXNativeColor.inkSecondary
            resetButton.target = self
            resetButton.action = #selector(resetTapped)
            resetButton.setContentHuggingPriority(.required, for: .horizontal)

            let row = NSStackView(views: [indexLabel, colorWell, hexField, resetButton])
            row.orientation = .horizontal
            row.alignment = .centerY
            row.spacing = 6
            row.translatesAutoresizingMaskIntoConstraints = false
            box.addSubview(row)

            NSLayoutConstraint.activate([
                row.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 6),
                row.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -6),
                row.centerYAnchor.constraint(equalTo: box.centerYAnchor),
            ])
            view = box
            updateColors()
        }

        private func updateColors() {
            view.effectiveAppearance.performAsCurrentDrawingAppearance {
                view.layer?.backgroundColor = RXNativeColor.surfaceSunken.cgColor
            }
        }

        func configure(index: Int, hex: String, isOverridden: Bool, onChange: @escaping (String) -> Void, onReset: @escaping () -> Void) {
            self.onChange = onChange
            self.onReset = onReset
            indexLabel.stringValue = "\(index)"
            colorWell.color = ConfigHexCodec.platformColor(hex)
            colorWell.toolTip = String(format: ConfigLayout.tr("palette.color_index", default: "Color %d"), index)
            if hexField.currentEditor() == nil, hexField.stringValue != hex {
                hexField.stringValue = hex
            }
            resetButton.isEnabled = isOverridden
            resetButton.alphaValue = isOverridden ? 1 : 0.35
            resetButton.toolTip = String(format: ConfigLayout.tr("palette.reset_color_index", default: "Reset Color %d"), index)
            updateColors()
        }

        @objc private func colorPicked() {
            let hex = ConfigHexCodec.hexString(colorWell.color)
            hexField.stringValue = hex
            onChange?(hex)
        }

        @objc private func resetTapped() {
            onReset?()
        }

        func controlTextDidChange(_: Notification) {
            onChange?(hexField.stringValue)
        }
    }
#else

    // MARK: - iOS UIKit Implementations

    private struct ConfigThemePickerIOSBridge: UIViewRepresentable {
        let value: String
        let onChange: (String) -> Void
        let onClear: () -> Void

        func makeUIView(context _: Context) -> ConfigThemePickerUIView {
            ConfigThemePickerUIView()
        }

        func updateUIView(_ uiView: ConfigThemePickerUIView, context _: Context) {
            uiView.onChange = onChange
            uiView.onClear = onClear
            uiView.configure(value: value)
        }

        func sizeThatFits(_ proposal: ProposedViewSize, uiView: ConfigThemePickerUIView, context _: Context) -> CGSize? {
            let width = max(240, proposal.width ?? 360)
            guard width.isFinite else { return nil }
            let target = CGSize(width: width, height: UIView.layoutFittingCompressedSize.height)
            let fitted = uiView.systemLayoutSizeFitting(target, withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel)
            return CGSize(width: width, height: max(360, fitted.height))
        }
    }

    @MainActor
    final class ConfigThemePickerUIView: UIView, UISearchBarDelegate, UICollectionViewDataSource, UICollectionViewDelegateFlowLayout {
        var onChange: ((String) -> Void)?
        var onClear: (() -> Void)?

        private var value = ""
        private var darkSide = false
        private var query = ""
        private var names: [String] = ConfigCatalog.shared.themeNames

        private let dualSwitch = UISwitch()
        private let sidePicker = RXMailCategoryPickerView(compact: true, scrollEnabled: false)
        private let searchBar = UISearchBar()
        private let statusLabel = UILabel()
        private let removeButton = UIButton(type: .system)
        private let warningLabel = UILabel()
        private let flowLayout = UICollectionViewFlowLayout()
        private lazy var collectionView = UICollectionView(frame: .zero, collectionViewLayout: flowLayout)

        private static let cellID = "ConfigThemeCell"

        override init(frame: CGRect) {
            super.init(frame: frame)
            setupUI()
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) { fatalError() }

        private func setupUI() {
            let titleLabel = UILabel()
            titleLabel.text = ConfigLayout.tr("toggle.separate_light_dark_themes", default: "Separate light and dark themes")
            titleLabel.font = RXNativeFont.body
            titleLabel.textColor = RXNativeColor.ink
            titleLabel.numberOfLines = 0

            dualSwitch.onTintColor = RXNativeColor.accent
            dualSwitch.addTarget(self, action: #selector(dualToggled), for: .valueChanged)
            dualSwitch.setContentHuggingPriority(.required, for: .horizontal)

            let toggleRow = UIStackView(arrangedSubviews: [titleLabel, dualSwitch])
            toggleRow.axis = .horizontal
            toggleRow.alignment = .center
            toggleRow.spacing = RX.Space.s2

            sidePicker.onSelect = { [weak self] id in
                guard let self else { return }
                self.darkSide = (id == "dark")
                self.refreshLabels(animated: true)
                self.collectionView.reloadData()
            }
            sidePicker.isHidden = true

            searchBar.searchBarStyle = .minimal
            searchBar.placeholder = String(format: ConfigLayout.tr("theme.search_placeholder", default: "Search %d themes"), ConfigCatalog.shared.themeNames.count)
            searchBar.delegate = self

            statusLabel.font = RXNativeFont.help
            statusLabel.textColor = RXNativeColor.inkSecondary
            statusLabel.numberOfLines = 0

            removeButton.setTitle(ConfigLayout.tr("action.remove", default: "Remove"), for: .normal)
            removeButton.titleLabel?.font = .systemFont(ofSize: 12, weight: .medium)
            removeButton.addTarget(self, action: #selector(removeTapped), for: .touchUpInside)
            removeButton.setContentHuggingPriority(.required, for: .horizontal)

            let statusRow = UIStackView(arrangedSubviews: [statusLabel, removeButton])
            statusRow.axis = .horizontal
            statusRow.alignment = .center
            statusRow.spacing = RX.Space.s2

            warningLabel.font = RXNativeFont.help
            warningLabel.textColor = RXNativeColor.danger
            warningLabel.numberOfLines = 0
            warningLabel.isHidden = true

            flowLayout.minimumInteritemSpacing = RX.Space.s2
            flowLayout.minimumLineSpacing = RX.Space.s2
            flowLayout.sectionInset = UIEdgeInsets(top: 3, left: 3, bottom: 3, right: 3)

            collectionView.backgroundColor = .clear
            collectionView.applySoftTopEdgeEffect()
            collectionView.dataSource = self
            collectionView.delegate = self
            collectionView.register(ConfigThemeIOSCell.self, forCellWithReuseIdentifier: Self.cellID)
            collectionView.translatesAutoresizingMaskIntoConstraints = false
            collectionView.heightAnchor.constraint(equalToConstant: 280).isActive = true

            let sideRow = UIStackView(arrangedSubviews: [sidePicker, UIView()])
            sideRow.axis = .horizontal
            let stack = UIStackView(arrangedSubviews: [toggleRow, sideRow, searchBar, statusRow, warningLabel, collectionView])
            stack.axis = .vertical
            stack.spacing = RX.Space.s2
            stack.translatesAutoresizingMaskIntoConstraints = false
            addSubview(stack)

            NSLayoutConstraint.activate([
                stack.leadingAnchor.constraint(equalTo: leadingAnchor),
                stack.trailingAnchor.constraint(equalTo: trailingAnchor),
                stack.topAnchor.constraint(equalTo: topAnchor),
                stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            ])
        }

        func configure(value: String) {
            let changed = value != self.value
            self.value = value
            refreshLabels()
            if changed {
                collectionView.reloadData()
            }
        }

        private func refreshLabels(animated: Bool = false) {
            let isDual = ConfigDocument.themeSides(value) != nil
            dualSwitch.isOn = isDual
            sidePicker.isHidden = !isDual
            sidePicker.configure(
                items: [
                    RXMailPickerItem(id: "light", title: "Light", systemImage: "sun.max.fill", tint: .systemOrange, showsTitleWhenUnselected: true),
                    RXMailPickerItem(id: "dark", title: "Dark", systemImage: "moon.fill", tint: .systemIndigo, showsTitleWhenUnselected: true),
                ],
                selectedID: darkSide ? "dark" : "light",
                animated: animated
            )

            let selected = ConfigThemeSelection.selected(value: value, darkSide: darkSide)
            statusLabel.text = selected.isEmpty
                ? ConfigLayout.tr("theme.no_theme_help", default: "No theme: the base colors below apply.")
                : String(format: ConfigLayout.tr("theme.using_theme", default: "Using %@"), selected)
            removeButton.isHidden = selected.isEmpty

            if !selected.isEmpty, ConfigCatalog.shared.themes[selected] == nil {
                warningLabel.text = String(format: ConfigLayout.tr("theme.not_bundled_warning", default: "“%@” is not a bundled theme, so it is not applied. Pick one below."), selected)
                warningLabel.isHidden = false
            } else {
                warningLabel.isHidden = true
            }
        }

        @objc private func dualToggled() {
            ConfigThemeSelection.toggleDual(
                dualSwitch.isOn,
                currentValue: value,
                darkSide: darkSide,
                onChange: { [weak self] in self?.onChange?($0) },
                onClear: { [weak self] in self?.onClear?() }
            )
        }

        @objc private func removeTapped() {
            ConfigThemeSelection.apply(
                "",
                currentValue: value,
                darkSide: darkSide,
                onChange: { [weak self] in self?.onChange?($0) },
                onClear: { [weak self] in self?.onClear?() }
            )
        }

        func searchBar(_: UISearchBar, textDidChange searchText: String) {
            guard searchText != query else { return }
            query = searchText
            names = ConfigThemeSelection.filteredNames(query: searchText)
            collectionView.reloadData()
        }

        func collectionView(_: UICollectionView, numberOfItemsInSection _: Int) -> Int {
            names.count
        }

        func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
            let cell = collectionView.dequeueReusableCell(withReuseIdentifier: Self.cellID, for: indexPath) as! ConfigThemeIOSCell
            let name = names[indexPath.item]
            let selected = ConfigThemeSelection.selected(value: value, darkSide: darkSide) == name
            cell.configure(name: name, theme: ConfigCatalog.shared.themes[name], isSelected: selected)
            return cell
        }

        func collectionView(_: UICollectionView, didSelectItemAt indexPath: IndexPath) {
            guard names.indices.contains(indexPath.item) else { return }
            let name = names[indexPath.item]
            ConfigThemeSelection.apply(
                name,
                currentValue: value,
                darkSide: darkSide,
                onChange: { [weak self] in self?.onChange?($0) },
                onClear: { [weak self] in self?.onClear?() }
            )
        }

        func collectionView(_ collectionView: UICollectionView, layout _: UICollectionViewLayout, sizeForItemAt _: IndexPath) -> CGSize {
            let inner = max(150, collectionView.bounds.width - 6)
            let cols = max(1, Int((inner + RX.Space.s2) / (150 + RX.Space.s2)))
            let w = floor((inner - CGFloat(cols - 1) * RX.Space.s2) / CGFloat(cols))
            return CGSize(width: max(140, w), height: 68)
        }
    }

    @MainActor
    private final class ThemeStripUIView: UIView {
        var colors: [UIColor] = [] { didSet { setNeedsDisplay() } }

        override init(frame: CGRect) {
            super.init(frame: frame)
            backgroundColor = .clear
            layer.cornerRadius = 2
            layer.masksToBounds = true
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) { fatalError() }

        override func draw(_ rect: CGRect) {
            guard !colors.isEmpty else { return }
            let gap: CGFloat = 2
            let w = max(1, (bounds.width - gap * CGFloat(colors.count - 1)) / CGFloat(colors.count))
            for (i, c) in colors.enumerated() {
                c.setFill()
                UIRectFill(CGRect(x: CGFloat(i) * (w + gap), y: 0, width: w, height: bounds.height))
            }
        }
    }

    @MainActor
    private final class ConfigThemeIOSCell: UICollectionViewCell {
        private let nameLabel = UILabel()
        private let strip = ThemeStripUIView()
        private let sampleLabel = UILabel()

        override init(frame: CGRect) {
            super.init(frame: frame)
            contentView.layer.cornerRadius = RX.Radius.md
            contentView.layer.cornerCurve = .continuous

            nameLabel.font = .systemFont(ofSize: 11, weight: .medium)
            strip.translatesAutoresizingMaskIntoConstraints = false
            strip.heightAnchor.constraint(equalToConstant: 8).isActive = true
            sampleLabel.font = .monospacedSystemFont(ofSize: 10, weight: .regular)
            sampleLabel.text = "❯ tamio ~/project"

            let stack = UIStackView(arrangedSubviews: [nameLabel, strip, sampleLabel])
            stack.axis = .vertical
            stack.spacing = 6
            stack.translatesAutoresizingMaskIntoConstraints = false
            contentView.addSubview(stack)

            NSLayoutConstraint.activate([
                stack.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 10),
                stack.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -10),
                stack.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
            ])
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) { fatalError() }

        func configure(name: String, theme: ConfigTheme?, isSelected: Bool) {
            let fg = ConfigHexCodec.platformColor(theme?.foreground ?? "#ffffff")
            let bg = ConfigHexCodec.platformColor(theme?.background ?? "#000000")
            nameLabel.text = name
            nameLabel.textColor = fg
            sampleLabel.textColor = fg
            accessibilityLabel = name
            strip.colors = (theme?.palette.prefix(8) ?? []).map { ConfigHexCodec.platformColor($0) }
            contentView.backgroundColor = bg
            contentView.layer.borderWidth = isSelected ? 2 : 1
            contentView.layer.borderColor = (isSelected ? RXNativeColor.accent : RXNativeColor.hairline).cgColor
        }
    }

    // MARK: iOS Palette Editor

    private struct ConfigPaletteEditorIOSBridge: UIViewRepresentable {
        let model: ConfigEditorModel
        let dark: Bool
        let revision: Int

        func makeUIView(context _: Context) -> ConfigPaletteEditorUIView {
            ConfigPaletteEditorUIView(model: model)
        }

        func updateUIView(_ uiView: ConfigPaletteEditorUIView, context _: Context) {
            uiView.configure(dark: dark, revision: revision)
        }

        func sizeThatFits(_ proposal: ProposedViewSize, uiView: ConfigPaletteEditorUIView, context _: Context) -> CGSize? {
            let width = max(240, proposal.width ?? 360)
            guard width.isFinite else { return nil }
            return CGSize(width: width, height: uiView.preferredHeight(forWidth: width))
        }
    }

    @MainActor
    final class ConfigPaletteEditorUIView: UIView, UICollectionViewDataSource, UICollectionViewDelegateFlowLayout, UIColorPickerViewControllerDelegate {
        private let model: ConfigEditorModel
        private var dark = true
        private var extended = false
        private var lastRevision = -1
        private var pickingIndex: Int?

        private let extendedSwitch = UISwitch()
        private let flowLayout = UICollectionViewFlowLayout()
        private lazy var collectionView = UICollectionView(frame: .zero, collectionViewLayout: flowLayout)
        private var collectionHeightConstraint: NSLayoutConstraint!

        private static let cellID = "ConfigPaletteCell"

        init(model: ConfigEditorModel) {
            self.model = model
            super.init(frame: .zero)
            setupUI()
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) { fatalError() }

        private func setupUI() {
            let titleLabel = UILabel()
            titleLabel.text = ConfigLayout.tr("palette.show_all_256", default: "Show all 256 colors")
            titleLabel.font = RXNativeFont.body
            titleLabel.textColor = RXNativeColor.ink
            titleLabel.numberOfLines = 0

            extendedSwitch.onTintColor = RXNativeColor.accent
            extendedSwitch.addTarget(self, action: #selector(toggleExtended), for: .valueChanged)
            extendedSwitch.setContentHuggingPriority(.required, for: .horizontal)

            let header = UIStackView(arrangedSubviews: [titleLabel, extendedSwitch])
            header.axis = .horizontal
            header.alignment = .center
            header.spacing = RX.Space.s2

            flowLayout.minimumInteritemSpacing = RX.Space.s2
            flowLayout.minimumLineSpacing = RX.Space.s2
            flowLayout.sectionInset = .zero

            collectionView.backgroundColor = .clear
            collectionView.applySoftTopEdgeEffect()
            collectionView.dataSource = self
            collectionView.delegate = self
            collectionView.register(ConfigPaletteIOSCell.self, forCellWithReuseIdentifier: Self.cellID)
            collectionView.translatesAutoresizingMaskIntoConstraints = false
            collectionHeightConstraint = collectionView.heightAnchor.constraint(equalToConstant: 240)
            collectionHeightConstraint.isActive = true

            let stack = UIStackView(arrangedSubviews: [header, collectionView])
            stack.axis = .vertical
            stack.spacing = RX.Space.s3
            stack.translatesAutoresizingMaskIntoConstraints = false
            addSubview(stack)

            NSLayoutConstraint.activate([
                stack.leadingAnchor.constraint(equalTo: leadingAnchor),
                stack.trailingAnchor.constraint(equalTo: trailingAnchor),
                stack.topAnchor.constraint(equalTo: topAnchor),
                stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            ])
        }

        func configure(dark: Bool, revision: Int) {
            let needsReload = dark != self.dark || revision != lastRevision
            self.dark = dark
            lastRevision = revision
            if needsReload {
                collectionView.reloadData()
            }
        }

        @objc private func toggleExtended() {
            extended = extendedSwitch.isOn
            updateHeight(forWidth: max(240, bounds.width))
            collectionView.reloadData()
            invalidateIntrinsicContentSize()
        }

        private func columnCount(forWidth width: CGFloat) -> Int {
            max(1, Int((max(150, width) + RX.Space.s2) / (150 + RX.Space.s2)))
        }

        private func updateHeight(forWidth width: CGFloat) {
            let cols = columnCount(forWidth: width)
            let count = extended ? 256 : 16
            let rows = Int(ceil(Double(count) / Double(cols)))
            let fullH = CGFloat(rows) * 38 + CGFloat(max(0, rows - 1)) * RX.Space.s2
            collectionHeightConstraint.constant = extended ? min(360, fullH) : fullH
        }

        func preferredHeight(forWidth width: CGFloat) -> CGFloat {
            updateHeight(forWidth: width)
            return 34 + RX.Space.s3 + collectionHeightConstraint.constant
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            updateHeight(forWidth: bounds.width)
        }

        func collectionView(_: UICollectionView, numberOfItemsInSection _: Int) -> Int {
            extended ? 256 : 16
        }

        func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
            let cell = collectionView.dequeueReusableCell(withReuseIdentifier: Self.cellID, for: indexPath) as! ConfigPaletteIOSCell
            let index = indexPath.item
            let hex = model.document.effectivePalette(index, dark: dark)
            let isOverridden = model.document.paletteOverrides[index] != nil
            cell.configure(
                index: index,
                hex: hex,
                isOverridden: isOverridden,
                onPickColor: { [weak self] in self?.presentColorPicker(for: index, hex: hex) },
                onHexChange: { [weak self] newHex in self?.model.edit { $0.setPalette(index, color: newHex) } },
                onReset: { [weak self] in self?.model.edit { $0.setPalette(index, color: nil) } }
            )
            return cell
        }

        func collectionView(_ collectionView: UICollectionView, layout _: UICollectionViewLayout, sizeForItemAt _: IndexPath) -> CGSize {
            let inner = max(150, collectionView.bounds.width)
            let cols = columnCount(forWidth: inner)
            let w = floor((inner - CGFloat(cols - 1) * RX.Space.s2) / CGFloat(cols))
            return CGSize(width: max(140, w), height: 38)
        }

        private func presentColorPicker(for index: Int, hex: String) {
            guard let hostVC = nearestViewController() else { return }
            pickingIndex = index
            let picker = UIColorPickerViewController()
            picker.supportsAlpha = false
            picker.selectedColor = ConfigHexCodec.platformColor(hex)
            picker.title = String(format: ConfigLayout.tr("palette.color_index", default: "Color %d"), index)
            picker.delegate = self
            hostVC.present(picker, animated: true)
        }

        func colorPickerViewControllerDidSelectColor(_ viewController: UIColorPickerViewController) {
            guard let index = pickingIndex else { return }
            let hex = ConfigHexCodec.hexString(viewController.selectedColor)
            model.edit { $0.setPalette(index, color: hex) }
        }

        private func nearestViewController() -> UIViewController? {
            var responder: UIResponder? = next
            while let r = responder {
                if let vc = r as? UIViewController { return vc }
                responder = r.next
            }
            return nil
        }
    }

    @MainActor
    private final class ConfigPaletteIOSCell: UICollectionViewCell {
        private let indexLabel = UILabel()
        private let swatchButton = UIButton(type: .custom)
        private let hexField = UITextField()
        private let resetButton = UIButton(type: .system)
        private var onPickColor: (() -> Void)?
        private var onHexChange: ((String) -> Void)?
        private var onReset: (() -> Void)?

        override init(frame: CGRect) {
            super.init(frame: frame)
            contentView.backgroundColor = RXNativeColor.surfaceSunken
            contentView.layer.cornerRadius = RX.Radius.md
            contentView.layer.cornerCurve = .continuous

            indexLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
            indexLabel.textColor = RXNativeColor.inkSecondary
            indexLabel.textAlignment = .right
            indexLabel.translatesAutoresizingMaskIntoConstraints = false
            indexLabel.widthAnchor.constraint(equalToConstant: 22).isActive = true

            swatchButton.layer.cornerRadius = 6
            swatchButton.layer.borderWidth = 0.75
            swatchButton.layer.borderColor = RXNativeColor.hairline.cgColor
            swatchButton.addTarget(self, action: #selector(swatchTapped), for: .touchUpInside)
            swatchButton.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                swatchButton.widthAnchor.constraint(equalToConstant: 26),
                swatchButton.heightAnchor.constraint(equalToConstant: 22),
            ])

            hexField.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
            hexField.textColor = RXNativeColor.ink
            hexField.placeholder = ConfigLayout.tr("palette.color_field", default: "Color")
            hexField.autocapitalizationType = .none
            hexField.autocorrectionType = .no
            hexField.addTarget(self, action: #selector(hexChanged), for: .editingChanged)

            resetButton.setImage(UIImage(systemName: "arrow.counterclockwise", withConfiguration: UIImage.SymbolConfiguration(pointSize: 11, weight: .medium)), for: .normal)
            resetButton.tintColor = RXNativeColor.inkSecondary
            resetButton.addTarget(self, action: #selector(resetTapped), for: .touchUpInside)
            resetButton.setContentHuggingPriority(.required, for: .horizontal)

            let row = UIStackView(arrangedSubviews: [indexLabel, swatchButton, hexField, resetButton])
            row.axis = .horizontal
            row.alignment = .center
            row.spacing = 6
            row.translatesAutoresizingMaskIntoConstraints = false
            contentView.addSubview(row)

            NSLayoutConstraint.activate([
                row.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 6),
                row.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -6),
                row.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
            ])
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) { fatalError() }

        func configure(index: Int, hex: String, isOverridden: Bool, onPickColor: @escaping () -> Void, onHexChange: @escaping (String) -> Void, onReset: @escaping () -> Void) {
            self.onPickColor = onPickColor
            self.onHexChange = onHexChange
            self.onReset = onReset
            indexLabel.text = "\(index)"
            swatchButton.backgroundColor = ConfigHexCodec.platformColor(hex)
            swatchButton.accessibilityLabel = String(format: ConfigLayout.tr("palette.color_index", default: "Color %d"), index)
            if !hexField.isFirstResponder, hexField.text != hex {
                hexField.text = hex
            }
            resetButton.isEnabled = isOverridden
            resetButton.alpha = isOverridden ? 1 : 0.35
            resetButton.accessibilityLabel = String(format: ConfigLayout.tr("palette.reset_color_index", default: "Reset Color %d"), index)
        }

        @objc private func swatchTapped() { onPickColor?() }
        @objc private func hexChanged() { onHexChange?(hexField.text ?? "") }
        @objc private func resetTapped() { onReset?() }
    }
#endif
