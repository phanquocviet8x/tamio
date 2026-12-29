#if os(macOS)
    import AppKit
#else
    import UIKit
#endif
import CoreText
import SwiftUI
import TamioDesign

/// The fonts installed on this device, read once through CoreText so the same
/// code serves macOS and iOS.
@MainActor
enum FontLibrary {
    struct Face: Sendable {
        let family: String
        let style: String
        let postScriptName: String
        let monospaced: Bool
    }

    struct Family: Identifiable, Hashable, Sendable {
        var id: String { name }
        let name: String
        let monospaced: Bool
    }

    private struct Catalog: Sendable {
        let faces: [Face]
        let families: [Family]
        let facesByFamily: [String: [Face]]
        let monospacedByFamily: [String: Bool]
    }

    private static var catalog: Catalog?
    private static var preloadTask: Task<Catalog, Never>?

    static var isLoaded: Bool { catalog != nil }

    /// Enumerates CoreText fonts off `@MainActor` so opening Terminal Settings
    /// or the font picker never freezes the UI thread.
    static func preloadAsync() async {
        if catalog != nil { return }
        if let existing = preloadTask {
            catalog = await existing.value
            return
        }
        let task = Task.detached(priority: .userInitiated) {
            Self.buildCatalogFromCoreText()
        }
        preloadTask = task
        let built = await task.value
        catalog = built
        preloadTask = nil
    }

    private static func ensureLoaded() -> Catalog {
        if let catalog { return catalog }
        let built = Self.buildCatalogFromCoreText()
        catalog = built
        return built
    }

    private nonisolated static func buildCatalogFromCoreText() -> Catalog {
        let collection = CTFontCollectionCreateFromAvailableFonts(nil)
        let descriptors = CTFontCollectionCreateMatchingFontDescriptors(collection) as? [CTFontDescriptor] ?? []
        var faces: [Face] = []
        faces.reserveCapacity(descriptors.count)
        var facesByFamily: [String: [Face]] = [:]
        var monospacedByFamily: [String: Bool] = [:]

        for descriptor in descriptors {
            guard let family = CTFontDescriptorCopyAttribute(descriptor, kCTFontFamilyNameAttribute) as? String,
                  !family.hasPrefix("."),
                  let name = CTFontDescriptorCopyAttribute(descriptor, kCTFontNameAttribute) as? String
            else { continue }
            let style = CTFontDescriptorCopyAttribute(descriptor, kCTFontStyleNameAttribute) as? String ?? "Regular"
            let traits = CTFontDescriptorCopyAttribute(descriptor, kCTFontTraitsAttribute) as? [CFString: Any]
            let symbolic = (traits?[kCTFontSymbolicTrait] as? NSNumber)?.uint32Value ?? 0
            let monospaced = symbolic & CTFontSymbolicTraits.traitMonoSpace.rawValue != 0
            let face = Face(family: family, style: style, postScriptName: name, monospaced: monospaced)
            faces.append(face)
            facesByFamily[family, default: []].append(face)
            monospacedByFamily[family] = (monospacedByFamily[family] ?? false) || monospaced
        }

        let families = monospacedByFamily
            .map { Family(name: $0.key, monospaced: $0.value) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        return Catalog(
            faces: faces,
            families: families,
            facesByFamily: facesByFamily,
            monospacedByFamily: monospacedByFamily
        )
    }

    static var faces: [Face] { ensureLoaded().faces }
    static var families: [Family] { ensureLoaded().families }

    static func isMonospaced(_ family: String) -> Bool {
        ensureLoaded().monospacedByFamily[family] ?? false
    }

    static func members(of family: String) -> [Face] {
        ensureLoaded().facesByFamily[family] ?? []
    }

    /// Style/feature/axis lookups are cached per family: editors ask for
    /// them on every render, and each miss creates a CTFont and copies its
    /// tables out of CoreText.
    private static var stylesCache: [String: [String]] = [:]
    private static var featuresCache: [String: [Feature]] = [:]
    private static var axesCache: [String: [Axis]] = [:]

    /// Style names offered when the family is Ghostty's built-in font.
    static let builtInStyles = ["Thin", "ExtraLight", "Light", "Regular", "Medium", "SemiBold", "Bold", "ExtraBold"]

    static func styles(of family: String) -> [String] {
        guard !family.isEmpty else { return builtInStyles }
        if let cached = stylesCache[family] { return cached }
        var seen = Set<String>()
        let result = members(of: family).map(\.style).filter { seen.insert($0).inserted }
        stylesCache[family] = result
        return result
    }

    /// The family's regular face, else its first.
    static func font(of family: String) -> CTFont? {
        let members = members(of: family)
        guard let face = members.first(where: { $0.style == "Regular" }) ?? members.first else { return nil }
        return CTFontCreateWithName(face.postScriptName as CFString, 12, nil)
    }

    struct Axis: Identifiable {
        var id: String { tag }
        let tag: String
        let name: String
        let minimum: Double
        let maximum: Double
        let defaultValue: Double
    }

    /// Variable-font axes (weight, width, slant…).
    static func axes(of family: String) -> [Axis] {
        guard !family.isEmpty else { return [] }
        if let cached = axesCache[family] { return cached }
        var result: [Axis] = []
        if let font = font(of: family),
           let raw = CTFontCopyVariationAxes(font) as? [[CFString: Any]]
        {
            result = raw.compactMap { axis in
                guard let identifier = axis[kCTFontVariationAxisIdentifierKey] as? NSNumber else { return nil }
                let value = identifier.uint32Value
                let tag = String(bytes: [24, 16, 8, 0].map { UInt8((value >> $0) & 0xFF) }, encoding: .ascii) ?? "\(value)"
                return Axis(
                    tag: tag,
                    name: axis[kCTFontVariationAxisNameKey] as? String ?? tag,
                    minimum: (axis[kCTFontVariationAxisMinimumValueKey] as? NSNumber)?.doubleValue ?? 0,
                    maximum: (axis[kCTFontVariationAxisMaximumValueKey] as? NSNumber)?.doubleValue ?? 0,
                    defaultValue: (axis[kCTFontVariationAxisDefaultValueKey] as? NSNumber)?.doubleValue ?? 0
                )
            }
        }
        axesCache[family] = result
        return result
    }

    struct Feature: Identifiable, Hashable {
        var id: String { tag }
        let tag: String
        let name: String
        let group: String
        let defaultOn: Bool
    }

    /// OpenType features the family's font actually has, named by the font.
    static func features(of family: String) -> [Feature] {
        guard !family.isEmpty else { return builtInFeatures }
        if let cached = featuresCache[family] { return cached }
        var result: [String: Feature] = [:]
        var order: [String] = []
        if let font = font(of: family), let types = CTFontCopyFeatures(font) as? [[CFString: Any]] {
            for type in types {
                let typeName = type[kCTFontFeatureTypeNameKey] as? String ?? "Other"
                for selector in type[kCTFontFeatureTypeSelectorsKey] as? [[CFString: Any]] ?? [] {
                    guard let tag = selector[kCTFontOpenTypeFeatureTag] as? String else { continue }
                    let value = (selector[kCTFontOpenTypeFeatureValue] as? NSNumber)?.intValue ?? 1
                    let isDefault = (selector[kCTFontFeatureSelectorDefaultKey] as? NSNumber)?.boolValue ?? false
                    let selectorName = selector[kCTFontFeatureSelectorNameKey] as? String ?? tag
                    // Character variants and stylistic sets arrive one feature type
                    // each, with selectors named just "On"/"Off": gather them into one
                    // group and name each by its type.
                    let generic = ["on", "off", "enabled", "disabled"].contains(selectorName.lowercased())
                    let name = generic ? typeName : selectorName
                    let group = featureGroup(tag: tag, fallback: typeName)
                    let existing = result[tag]
                    if existing == nil { order.append(tag) }
                    result[tag] = Feature(
                        tag: tag,
                        name: value != 0 ? name : existing?.name ?? name,
                        group: group,
                        defaultOn: isDefault ? value != 0 : existing?.defaultOn ?? false
                    )
                }
            }
        }
        let features = order.compactMap { result[$0] }
        featuresCache[family] = features
        return features
    }

    /// "cv01"–"cv99" and "ss01"–"ss99" get their own groups.
    private static func featureGroup(tag: String, fallback: String) -> String {
        guard tag.count == 4, tag.dropFirst(2).allSatisfy({ $0.isASCII && $0.isNumber }) else { return fallback }
        if tag.hasPrefix("cv") { return ConfigLayout.tr("font.group.character_variants", default: "Character Variants") }
        if tag.hasPrefix("ss") { return ConfigLayout.tr("font.group.stylistic_sets", default: "Stylistic Sets") }
        return fallback
    }

    /// Ghostty's built-in JetBrains Mono is not installed, so its features are listed here.
    static let builtInFeatures: [Feature] = [
        Feature(tag: "calt", name: "Ligatures (contextual alternates)", group: "Ligatures", defaultOn: true),
        Feature(tag: "zero", name: "Slashed zero", group: "Characters", defaultOn: false),
    ] + (1 ... 20).map { index in
        Feature(tag: String(format: "ss%02d", index), name: "Stylistic set \(index)", group: "Stylistic Sets", defaultOn: false)
    } + (1 ... 20).map { index in
        Feature(tag: String(format: "cv%02d", index), name: "Character variant \(index)", group: "Character Variants", defaultOn: false)
    }
}

/// The family a per-style setting applies to: its own family key, else the main font.
@MainActor
func configFamily(for key: String, prefix: String, in document: ConfigDocument) -> String {
    let own = key.replacingOccurrences(of: prefix, with: "font-family")
    return document.overrides[own]?.first ?? document.overrides["font-family"]?.first ?? ""
}

private enum FontFeatureCodec {
    static func parse(_ entry: String) -> (tag: String, on: Bool) {
        let trimmed = entry.trimmingCharacters(in: .whitespaces)
        if trimmed.hasPrefix("-") { return (String(trimmed.dropFirst()), false) }
        if trimmed.hasPrefix("+") { return (String(trimmed.dropFirst()), true) }
        if let eq = trimmed.firstIndex(of: "=") {
            let value = trimmed[trimmed.index(after: eq)...].lowercased()
            return (String(trimmed[..<eq]), !["0", "off", "false"].contains(value))
        }
        return (trimmed, true)
    }

    static func isOn(_ feature: FontLibrary.Feature, in entries: [String]) -> Bool {
        entries.last { parse($0).tag == feature.tag }.map { parse($0).on } ?? feature.defaultOn
    }

    static func toggle(_ feature: FontLibrary.Feature, on: Bool, entries: [String]) -> [String] {
        var next = entries.filter { parse($0).tag != feature.tag }
        if on != feature.defaultOn { next.append(on ? feature.tag : "-" + feature.tag) }
        return next
    }
}

// MARK: - SwiftUI Bridges

/// A button showing the chosen family in its own typeface; opens the native font list.
struct ConfigFontPicker: View {
    /// Outer width shared by the font and style pickers so they line up.
    static let width: CGFloat = 224

    @Binding var family: String
    /// Shown when no family is set.
    let placeholder: String

    var body: some View {
        #if os(macOS)
            ConfigFontPickerMacBridge(family: family, placeholder: placeholder, onSelect: { family = $0 })
        #else
            ConfigFontPickerIOSBridge(family: family, placeholder: placeholder, onSelect: { family = $0 })
        #endif
    }
}

/// `font-family`: the main font, then fallbacks tried in order for missing glyphs.
struct ConfigFontFamilyEditor: View {
    let model: ConfigEditorModel
    @Environment(\.configRevision) private var revision
    let key: String
    let placeholder: String

    var body: some View {
        #if os(macOS)
            ConfigFontFamilyEditorMacBridge(model: model, key: key, placeholder: placeholder, revision: revision)
        #else
            ConfigFontFamilyEditorIOSBridge(model: model, key: key, placeholder: placeholder, revision: revision)
        #endif
    }
}

/// `font-style…`: the styles the chosen family actually has.
struct ConfigFontStylePicker: View {
    let model: ConfigEditorModel
    @Environment(\.configRevision) private var revision
    let key: String

    var body: some View {
        #if os(macOS)
            ConfigFontStylePickerMacBridge(model: model, key: key, revision: revision)
        #else
            ConfigFontStylePickerIOSBridge(model: model, key: key, revision: revision)
        #endif
    }
}

/// `font-feature`: the chosen font's OpenType features as wrapping native pill chips.
struct ConfigFontFeatureEditor: View {
    let model: ConfigEditorModel
    @Environment(\.configRevision) private var revision

    var body: some View {
        #if os(macOS)
            ConfigFontFeatureEditorMacBridge(model: model, revision: revision)
        #else
            ConfigFontFeatureEditorIOSBridge(model: model, revision: revision)
        #endif
    }
}

/// `font-variation…`: a slider per axis of the chosen variable font.
struct ConfigFontVariationEditor: View {
    let model: ConfigEditorModel
    @Environment(\.configRevision) private var revision
    let key: String

    var body: some View {
        #if os(macOS)
            ConfigFontVariationEditorMacBridge(model: model, key: key, revision: revision)
        #else
            ConfigFontVariationEditorIOSBridge(model: model, key: key, revision: revision)
        #endif
    }
}

/// A byte count edited in megabytes.
struct ConfigByteInput: View {
    @Binding var value: String
    let fallback: String

    fileprivate static let maxMegabytes: Double = 1e12

    var body: some View {
        #if os(macOS)
            ConfigByteInputMacBridge(value: value, fallback: fallback, onChange: { value = $0 })
        #else
            ConfigByteInputIOSBridge(value: value, fallback: fallback, onChange: { value = $0 })
        #endif
    }
}

// MARK: - macOS AppKit Implementations

#if os(macOS)
    private struct ConfigFontPickerMacBridge: NSViewRepresentable {
        let family: String
        let placeholder: String
        let onSelect: (String) -> Void

        func makeNSView(context _: Context) -> ConfigFontPickerNSView {
            ConfigFontPickerNSView()
        }

        func updateNSView(_ nsView: ConfigFontPickerNSView, context _: Context) {
            nsView.onSelect = onSelect
            nsView.configure(family: family, placeholder: placeholder)
        }

        func sizeThatFits(_: ProposedViewSize, nsView _: ConfigFontPickerNSView, context _: Context) -> CGSize? {
            CGSize(width: ConfigFontPicker.width, height: 26)
        }
    }

    @MainActor
    final class ConfigFontPickerNSView: NSView {
        var onSelect: ((String) -> Void)?
        private var family = ""
        private var placeholder = ""
        private let button = RXNativeButton(style: .secondary, size: .small)
        private let titleLabel = NSTextField(labelWithString: "")
        private let chevron = NSImageView()
        private var popover: NSPopover?

        override init(frame frameRect: NSRect) {
            super.init(frame: frameRect)
            translatesAutoresizingMaskIntoConstraints = false
            widthAnchor.constraint(equalToConstant: ConfigFontPicker.width).isActive = true
            heightAnchor.constraint(equalToConstant: 26).isActive = true

            button.title = ""
            button.isCapsule = false
            button.customCornerRadius = 7
            button.customHeight = 26
            button.target = self
            button.action = #selector(openPicker)
            button.toolTip = ConfigLayout.tr("help.choose_installed_font", default: "Choose a font installed on this Mac")
            button.translatesAutoresizingMaskIntoConstraints = false
            addSubview(button)

            titleLabel.lineBreakMode = .byTruncatingTail
            titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            titleLabel.translatesAutoresizingMaskIntoConstraints = false

            let chevImg = RXIcon.appKitImage("chevron.up.chevron.down") ?? NSImage(systemSymbolName: "chevron.up.chevron.down", accessibilityDescription: nil)
            chevImg?.isTemplate = true
            chevron.image = chevImg
            chevron.symbolConfiguration = .init(pointSize: 9, weight: .semibold)
            chevron.contentTintColor = RXNativeColor.inkSecondary
            chevron.translatesAutoresizingMaskIntoConstraints = false

            let overlay = NSStackView(views: [titleLabel, NSView(), chevron])
            overlay.orientation = .horizontal
            overlay.alignment = .centerY
            overlay.spacing = RX.Space.s2
            overlay.translatesAutoresizingMaskIntoConstraints = false
            addSubview(overlay)

            NSLayoutConstraint.activate([
                button.leadingAnchor.constraint(equalTo: leadingAnchor),
                button.trailingAnchor.constraint(equalTo: trailingAnchor),
                button.topAnchor.constraint(equalTo: topAnchor),
                button.bottomAnchor.constraint(equalTo: bottomAnchor),
                overlay.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
                overlay.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
                overlay.centerYAnchor.constraint(equalTo: centerYAnchor),
                chevron.widthAnchor.constraint(equalToConstant: 12),
                chevron.heightAnchor.constraint(equalToConstant: 12),
            ])
            Task { await FontLibrary.preloadAsync() }
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) { fatalError() }

        override func hitTest(_ point: NSPoint) -> NSView? {
            bounds.contains(convert(point, from: superview)) ? button : nil
        }

        func configure(family: String, placeholder: String) {
            self.family = family
            self.placeholder = placeholder
            if family.isEmpty {
                titleLabel.stringValue = placeholder
                titleLabel.font = RXNativeFont.body
                titleLabel.textColor = RXNativeColor.inkSecondary
                titleLabel.toolTip = placeholder
            } else {
                titleLabel.stringValue = family
                titleLabel.font = NSFont(name: family, size: 13) ?? RXNativeFont.body
                titleLabel.textColor = RXNativeColor.ink
                titleLabel.toolTip = family
            }
        }

        @objc private func openPicker() {
            if let popover, popover.isShown {
                popover.performClose(nil)
                return
            }
            let pop = NSPopover()
            pop.behavior = .transient
            let vc = FontFamilyListMacController(selection: family, placeholder: placeholder) { [weak self] picked in
                self?.popover?.performClose(nil)
                self?.onSelect?(picked)
            }
            pop.contentViewController = vc
            pop.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            popover = pop
        }
    }

    @MainActor
    private final class FontFamilyListMacController: NSViewController, NSSearchFieldDelegate, NSTableViewDataSource, NSTableViewDelegate {
        private let placeholder: String
        private let onSelect: (String) -> Void
        private var selection: String
        private var search = ""
        private var monospacedOnly: Bool
        private var loaded = FontLibrary.isLoaded
        private var rows: [(name: String, title: String)] = []

        private let searchField = NSSearchField()
        private let monoCheck = NSButton(checkboxWithTitle: ConfigLayout.tr("font.monospaced_only", default: "Monospaced fonts only"), target: nil, action: nil)
        private let spinner = NSProgressIndicator()
        private let tableView = NSTableView()
        private let scrollView = NSScrollView()
        private let emptyLabel = NSTextField(wrappingLabelWithString: ConfigLayout.tr("font.no_matching_fonts", default: "No installed font matches."))

        private static let colID = NSUserInterfaceItemIdentifier("FontCol")
        private static let cellID = NSUserInterfaceItemIdentifier("FontCell")

        init(selection: String, placeholder: String, onSelect: @escaping (String) -> Void) {
            self.selection = selection
            self.placeholder = placeholder
            self.onSelect = onSelect
            monospacedOnly = selection.isEmpty || (FontLibrary.isLoaded ? FontLibrary.isMonospaced(selection) : true)
            super.init(nibName: nil, bundle: nil)
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) { fatalError() }

        override func loadView() {
            let root = NSView(frame: NSRect(x: 0, y: 0, width: 320, height: 420))
            searchField.placeholderString = "Search fonts"
            searchField.delegate = self
            searchField.target = self
            searchField.action = #selector(searchChanged)

            monoCheck.state = monospacedOnly ? .on : .off
            monoCheck.font = RXNativeFont.help
            monoCheck.target = self
            monoCheck.action = #selector(monoToggled)

            spinner.style = .spinning
            spinner.controlSize = .small
            spinner.isDisplayedWhenStopped = false

            let col = NSTableColumn(identifier: Self.colID)
            col.resizingMask = .autoresizingMask
            tableView.addTableColumn(col)
            tableView.headerView = nil
            tableView.rowHeight = 28
            tableView.dataSource = self
            tableView.delegate = self
            tableView.target = self
            tableView.action = #selector(rowClicked)
            tableView.style = .plain

            scrollView.documentView = tableView
            scrollView.hasVerticalScroller = true
            scrollView.autohidesScrollers = true
            scrollView.borderType = .noBorder
            scrollView.drawsBackground = false

            emptyLabel.font = RXNativeFont.help
            emptyLabel.textColor = RXNativeColor.inkSecondary
            emptyLabel.isHidden = true

            let stack = NSStackView(views: [searchField, monoCheck, spinner, scrollView, emptyLabel])
            stack.orientation = .vertical
            stack.alignment = .leading
            stack.spacing = RX.Space.s2
            stack.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(stack)

            NSLayoutConstraint.activate([
                root.widthAnchor.constraint(equalToConstant: 320),
                root.heightAnchor.constraint(equalToConstant: 420),
                stack.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: RX.Space.s3),
                stack.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -RX.Space.s3),
                stack.topAnchor.constraint(equalTo: root.topAnchor, constant: RX.Space.s3),
                stack.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -RX.Space.s3),
                searchField.widthAnchor.constraint(equalTo: stack.widthAnchor),
                scrollView.widthAnchor.constraint(equalTo: stack.widthAnchor),
                scrollView.heightAnchor.constraint(greaterThanOrEqualToConstant: 200),
                emptyLabel.widthAnchor.constraint(equalTo: stack.widthAnchor),
            ])
            view = root
        }

        override func viewDidLoad() {
            super.viewDidLoad()
            if loaded {
                rebuildRows(scrollToSelection: true)
            } else {
                scrollView.isHidden = true
                spinner.startAnimation(nil)
                Task { [weak self] in
                    await FontLibrary.preloadAsync()
                    guard let self else { return }
                    if !self.selection.isEmpty {
                        self.monospacedOnly = FontLibrary.isMonospaced(self.selection)
                        self.monoCheck.state = self.monospacedOnly ? .on : .off
                    }
                    self.loaded = true
                    self.spinner.stopAnimation(nil)
                    self.scrollView.isHidden = false
                    self.rebuildRows(scrollToSelection: true)
                }
            }
        }

        private func rebuildRows(scrollToSelection: Bool = false) {
            let matching = FontLibrary.families.filter { family in
                (!monospacedOnly || family.monospaced)
                    && (search.isEmpty || family.name.localizedCaseInsensitiveContains(search))
            }
            rows = [("", placeholder)] + matching.map { ($0.name, $0.name) }
            emptyLabel.isHidden = !matching.isEmpty
            tableView.reloadData()
            if scrollToSelection, !selection.isEmpty, let idx = rows.firstIndex(where: { $0.name == selection }) {
                tableView.scrollRowToVisible(idx)
            }
        }

        @objc private func searchChanged() {
            search = searchField.stringValue
            rebuildRows()
        }

        func controlTextDidChange(_ obj: Notification) {
            if let field = obj.object as? NSSearchField {
                search = field.stringValue
                rebuildRows()
            }
        }

        @objc private func monoToggled() {
            monospacedOnly = monoCheck.state == .on
            rebuildRows()
        }

        @objc private func rowClicked() {
            let idx = tableView.clickedRow
            guard rows.indices.contains(idx) else { return }
            selection = rows[idx].name
            onSelect(selection)
        }

        func numberOfRows(in _: NSTableView) -> Int { rows.count }

        func tableView(_ tableView: NSTableView, viewFor _: NSTableColumn?, row: Int) -> NSView? {
            let entry = rows[row]
            let cell = (tableView.makeView(withIdentifier: Self.cellID, owner: self) as? NSTableCellView) ?? {
                let c = NSTableCellView()
                c.identifier = Self.cellID
                let tf = NSTextField(labelWithString: "")
                tf.lineBreakMode = .byTruncatingTail
                tf.translatesAutoresizingMaskIntoConstraints = false
                let iv = NSImageView()
                let img = RXIcon.appKitImage("checkmark") ?? NSImage(systemSymbolName: "checkmark", accessibilityDescription: nil)
                img?.isTemplate = true
                iv.image = img
                iv.contentTintColor = RXNativeColor.accent
                iv.translatesAutoresizingMaskIntoConstraints = false
                c.textField = tf
                c.imageView = iv
                c.addSubview(tf)
                c.addSubview(iv)
                NSLayoutConstraint.activate([
                    tf.leadingAnchor.constraint(equalTo: c.leadingAnchor, constant: 6),
                    tf.trailingAnchor.constraint(lessThanOrEqualTo: iv.leadingAnchor, constant: -6),
                    tf.centerYAnchor.constraint(equalTo: c.centerYAnchor),
                    iv.trailingAnchor.constraint(equalTo: c.trailingAnchor, constant: -8),
                    iv.centerYAnchor.constraint(equalTo: c.centerYAnchor),
                    iv.widthAnchor.constraint(equalToConstant: 14),
                    iv.heightAnchor.constraint(equalToConstant: 14),
                ])
                return c
            }()
            cell.textField?.stringValue = entry.title
            cell.textField?.font = entry.name.isEmpty ? RXNativeFont.body : (NSFont(name: entry.name, size: 14) ?? RXNativeFont.body)
            cell.textField?.textColor = RXNativeColor.ink
            cell.toolTip = entry.title
            cell.imageView?.isHidden = entry.name != selection
            return cell
        }
    }

    // MARK: macOS Font Family Editor

    private struct ConfigFontFamilyEditorMacBridge: NSViewRepresentable {
        let model: ConfigEditorModel
        let key: String
        let placeholder: String
        let revision: Int

        func makeNSView(context _: Context) -> ConfigFontFamilyEditorNSView {
            ConfigFontFamilyEditorNSView(model: model, key: key, placeholder: placeholder)
        }

        func updateNSView(_ nsView: ConfigFontFamilyEditorNSView, context _: Context) {
            nsView.configure(revision: revision)
        }

        func sizeThatFits(_ proposal: ProposedViewSize, nsView: ConfigFontFamilyEditorNSView, context _: Context) -> CGSize? {
            let s = nsView.fittingSize
            let w = max(ConfigFontPicker.width, min(proposal.width ?? max(s.width, 320), 420))
            return CGSize(width: w, height: max(26, s.height))
        }
    }

    @MainActor
    final class ConfigFontFamilyEditorNSView: NSView {
        private let model: ConfigEditorModel
        private let key: String
        private let placeholder: String
        private var addingFallback = false
        private let stack = NSStackView()
        private var lastSig = ""

        init(model: ConfigEditorModel, key: String, placeholder: String) {
            self.model = model
            self.key = key
            self.placeholder = placeholder
            super.init(frame: .zero)
            stack.orientation = .vertical
            stack.alignment = .trailing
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

        func configure(revision _: Int) {
            rebuild(force: false)
        }

        private func write(_ values: [String]) {
            model.setOrRemove(key, values.filter { !$0.isEmpty })
            rebuild(force: true)
        }

        private func rebuild(force: Bool) {
            let families = model.document.overrides[key] ?? []
            let sig = "\(addingFallback)|" + families.joined(separator: "\u{1F}")
            guard force || sig != lastSig else { return }
            lastSig = sig

            for sub in stack.arrangedSubviews { stack.removeArrangedSubview(sub); sub.removeFromSuperview() }

            let mainPicker = ConfigFontPickerNSView()
            mainPicker.configure(family: families.first ?? "", placeholder: placeholder)
            mainPicker.onSelect = { [weak self] name in
                guard let self else { return }
                var next = self.model.document.overrides[self.key] ?? []
                if next.isEmpty { next = [name] } else { next[0] = name }
                self.write(next)
            }
            stack.addArrangedSubview(mainPicker)

            for index in families.indices.dropFirst() {
                let lbl = NSTextField(labelWithString: ConfigLayout.tr("font.fallback", default: "Fallback"))
                lbl.font = RXNativeFont.help
                lbl.textColor = RXNativeColor.inkSecondary

                let picker = ConfigFontPickerNSView()
                picker.configure(family: families[index], placeholder: ConfigLayout.tr("font.choose_placeholder", default: "Choose…"))
                picker.onSelect = { [weak self] name in
                    guard let self else { return }
                    var next = self.model.document.overrides[self.key] ?? []
                    guard next.indices.contains(index) else { return }
                    next[index] = name
                    self.write(next)
                }

                let rm = makeMinusButton(tooltip: ConfigLayout.tr("font.remove_fallback", default: "Remove Fallback")) { [weak self] in
                    guard let self else { return }
                    var next = self.model.document.overrides[self.key] ?? []
                    guard next.indices.contains(index) else { return }
                    next.remove(at: index)
                    self.write(next)
                }

                let row = NSStackView(views: [lbl, picker, rm])
                row.orientation = .horizontal
                row.alignment = .centerY
                row.spacing = RX.Space.s1
                stack.addArrangedSubview(row)
            }

            if addingFallback {
                let lbl = NSTextField(labelWithString: ConfigLayout.tr("font.fallback", default: "Fallback"))
                lbl.font = RXNativeFont.help
                lbl.textColor = RXNativeColor.inkSecondary

                let picker = ConfigFontPickerNSView()
                picker.configure(family: "", placeholder: ConfigLayout.tr("font.choose_placeholder", default: "Choose…"))
                picker.onSelect = { [weak self] name in
                    guard let self else { return }
                    self.addingFallback = false
                    let cur = self.model.document.overrides[self.key] ?? []
                    if !name.isEmpty { self.write(cur + [name]) } else { self.rebuild(force: true) }
                }
                let cancel = makeMinusButton(tooltip: ConfigLayout.tr("action.cancel", default: "Cancel")) { [weak self] in
                    self?.addingFallback = false
                    self?.rebuild(force: true)
                }
                let row = NSStackView(views: [lbl, picker, cancel])
                row.orientation = .horizontal
                row.alignment = .centerY
                row.spacing = RX.Space.s1
                stack.addArrangedSubview(row)
            } else if !families.isEmpty {
                let addBtn = CallbackButton(title: ConfigLayout.tr("font.add_fallback", default: "Add Fallback")) { [weak self] in
                    self?.addingFallback = true
                    self?.rebuild(force: true)
                }
                let img = RXIcon.appKitImage("plus") ?? NSImage(systemSymbolName: "plus", accessibilityDescription: nil)
                img?.isTemplate = true
                addBtn.image = img
                addBtn.imagePosition = .imageLeading
                addBtn.bezelStyle = .inline
                addBtn.isBordered = false
                addBtn.controlSize = .small
                addBtn.contentTintColor = RXNativeColor.accent
                addBtn.toolTip = ConfigLayout.tr("font.fallback_help", default: "Used for characters the main font does not have")
                stack.addArrangedSubview(addBtn)
            }
            invalidateIntrinsicContentSize()
        }

        private func makeMinusButton(tooltip: String, action: @escaping () -> Void) -> NSButton {
            let btn = CallbackButton(title: "", action: action)
            let img = RXIcon.appKitImage("minus.circle") ?? NSImage(systemSymbolName: "minus.circle", accessibilityDescription: nil)
            img?.isTemplate = true
            btn.image = img
            btn.isBordered = false
            btn.bezelStyle = .inline
            btn.contentTintColor = RXNativeColor.inkSecondary
            btn.toolTip = tooltip
            btn.setAccessibilityLabel(tooltip)
            return btn
        }
    }

    @MainActor
    final class CallbackButton: RXNativeButton {
        private let handler: () -> Void

        init(title: String, style: RXNativeButtonStyle = .secondary, size: NSControl.ControlSize = .regular, systemImage: String? = nil, action: @escaping () -> Void) {
            handler = action
            super.init(title: title, style: style, size: size, systemImage: systemImage, target: nil, action: nil)
            target = self
            self.action = #selector(fire)
        }

        @objc private func fire() { handler() }
    }

    // MARK: macOS Font Style Picker

    private struct ConfigFontStylePickerMacBridge: NSViewRepresentable {
        let model: ConfigEditorModel
        let key: String
        let revision: Int

        func makeNSView(context _: Context) -> ConfigFontStylePickerNSView {
            ConfigFontStylePickerNSView(model: model, key: key)
        }

        func updateNSView(_ nsView: ConfigFontStylePickerNSView, context _: Context) {
            nsView.configure(revision: revision)
        }

        func sizeThatFits(_: ProposedViewSize, nsView _: ConfigFontStylePickerNSView, context _: Context) -> CGSize? {
            CGSize(width: ConfigFontPicker.width, height: 26)
        }
    }

    @MainActor
    final class ConfigFontStylePickerNSView: NSView {
        private let model: ConfigEditorModel
        private let key: String
        private let popup = NSPopUpButton(frame: .zero, pullsDown: false)
        private var lastSig = ""

        init(model: ConfigEditorModel, key: String) {
            self.model = model
            self.key = key
            super.init(frame: .zero)
            translatesAutoresizingMaskIntoConstraints = false
            widthAnchor.constraint(equalToConstant: ConfigFontPicker.width).isActive = true
            heightAnchor.constraint(equalToConstant: 26).isActive = true

            popup.target = self
            popup.action = #selector(selectionChanged)
            popup.translatesAutoresizingMaskIntoConstraints = false
            addSubview(popup)
            NSLayoutConstraint.activate([
                popup.leadingAnchor.constraint(equalTo: leadingAnchor),
                popup.trailingAnchor.constraint(equalTo: trailingAnchor),
                popup.centerYAnchor.constraint(equalTo: centerYAnchor),
            ])
            configure(revision: 0)
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) { fatalError() }

        func configure(revision _: Int) {
            let family = configFamily(for: key, prefix: "font-style", in: model.document)
            let current = model.document.overrides[key]?.first ?? model.document.text(key)
            let styles = FontLibrary.styles(of: family)
            let sig = "\(family)|\(current)|" + styles.joined(separator: ",")
            guard sig != lastSig else { return }
            lastSig = sig

            popup.removeAllItems()
            addItem(title: ConfigLayout.tr("option.default", default: "Default"), tagValue: "default")
            if key != "font-style" {
                addItem(title: ConfigLayout.tr("font.style_disabled", default: "Disabled (use regular)"), tagValue: "false")
            }
            popup.menu?.addItem(.separator())
            for style in styles {
                addItem(title: style, tagValue: style)
            }
            if !["default", "false", ""].contains(current), !styles.contains(current) {
                addItem(title: current, tagValue: current)
            }
            let targetValue = current.isEmpty ? "default" : current
            if let item = popup.itemArray.first(where: { ($0.representedObject as? String) == targetValue }) {
                popup.select(item)
            } else {
                popup.selectItem(at: 0)
            }
            popup.toolTip = family.isEmpty
                ? ConfigLayout.tr("font.styles_builtin_help", default: "Styles of the built-in font")
                : String(format: ConfigLayout.tr("font.styles_installed_help", default: "Styles installed for %@"), family)
        }

        private func addItem(title: String, tagValue: String) {
            popup.addItem(withTitle: title)
            popup.lastItem?.representedObject = tagValue
        }

        @objc private func selectionChanged() {
            guard let value = popup.selectedItem?.representedObject as? String else { return }
            model.setOrRemove(key, value == "default" ? [] : [value])
        }
    }

    // MARK: macOS Wrapping Chip View

    @MainActor
    final class ConfigChipWrapNSView: NSView {
        private let spacing: CGFloat = 6
        private var chips: [NSButton] = []

        func setChips(_ items: [(title: String, isOn: Bool, tooltip: String?, action: () -> Void)]) {
            for chip in chips { chip.removeFromSuperview() }
            chips.removeAll()
            for item in items {
                let btn = CallbackButton(title: item.title, action: item.action)
                btn.isBordered = false
                btn.wantsLayer = true
                btn.layer?.cornerRadius = 11
                btn.layer?.cornerCurve = .continuous
                btn.layer?.borderWidth = 0.75
                btn.font = .systemFont(ofSize: 11.5, weight: item.isOn ? .medium : .regular)
                btn.contentTintColor = item.isOn ? RXNativeColor.onAccent : RXNativeColor.ink
                btn.toolTip = item.tooltip
                btn.layer?.backgroundColor = (item.isOn ? RXNativeColor.accentSolid : RXNativeColor.surfaceSunken).cgColor
                btn.layer?.borderColor = (item.isOn ? RXNativeColor.accentSolid : RXNativeColor.hairline).cgColor
                let s = btn.intrinsicContentSize
                btn.frame = NSRect(x: 0, y: 0, width: ceil(s.width) + 18, height: 22)
                addSubview(btn)
                chips.append(btn)
            }
            needsLayout = true
            invalidateIntrinsicContentSize()
        }

        override var isFlipped: Bool { true }

        func requiredHeight(forWidth width: CGFloat) -> CGFloat {
            guard !chips.isEmpty, width > 0 else { return 0 }
            var x: CGFloat = 0
            var y: CGFloat = 0
            for chip in chips {
                let w = min(width, chip.frame.width)
                if x > 0, x + w > width {
                    x = 0
                    y += 22 + spacing
                }
                x += w + spacing
            }
            return y + 22
        }

        override func layout() {
            super.layout()
            let maxW = max(1, bounds.width)
            var x: CGFloat = 0
            var y: CGFloat = 0
            for chip in chips {
                let w = min(maxW, chip.frame.width)
                if x > 0, x + w > maxW {
                    x = 0
                    y += 22 + spacing
                }
                chip.frame = NSRect(x: x, y: y, width: w, height: 22)
                x += w + spacing
            }
        }

        override var intrinsicContentSize: NSSize {
            NSSize(width: NSView.noIntrinsicMetric, height: requiredHeight(forWidth: max(200, bounds.width)))
        }
    }

    // MARK: macOS Font Feature Editor

    private struct ConfigFontFeatureEditorMacBridge: NSViewRepresentable {
        let model: ConfigEditorModel
        let revision: Int

        func makeNSView(context _: Context) -> ConfigFontFeatureEditorNSView {
            ConfigFontFeatureEditorNSView(model: model)
        }

        func updateNSView(_ nsView: ConfigFontFeatureEditorNSView, context _: Context) {
            nsView.configure(revision: revision)
        }

        func sizeThatFits(_ proposal: ProposedViewSize, nsView: ConfigFontFeatureEditorNSView, context _: Context) -> CGSize? {
            let w = max(260, proposal.width ?? 520)
            guard w.isFinite else { return nil }
            return CGSize(width: w, height: nsView.preferredHeight(forWidth: w))
        }
    }

    @MainActor
    final class ConfigFontFeatureEditorNSView: NSView, NSTextFieldDelegate {
        private let model: ConfigEditorModel
        private let stack = NSStackView()
        private let customField = NSTextField(string: "")
        private let addButton = RXNativeButton(title: ConfigLayout.tr("action.add", default: "Add"), style: .primary, size: .small)
        private var chipWraps: [ConfigChipWrapNSView] = []
        private var lastSig = ""

        init(model: ConfigEditorModel) {
            self.model = model
            super.init(frame: .zero)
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
            ])
            customField.placeholderString = ConfigLayout.tr("font.other_feature_placeholder", default: "Other feature, e.g. ss07 or -liga")
            customField.font = RXNativeFont.mono
            customField.delegate = self
            customField.target = self
            customField.action = #selector(addCustom)
            customField.translatesAutoresizingMaskIntoConstraints = false
            customField.widthAnchor.constraint(equalToConstant: 240).isActive = true

            addButton.target = self
            addButton.action = #selector(addCustom)
            addButton.isEnabled = false
            rebuild(force: true)
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) { fatalError() }

        func configure(revision _: Int) {
            rebuild(force: false)
        }

        private func write(_ values: [String]) {
            model.setOrRemove("font-feature", values)
            rebuild(force: true)
        }

        private func rebuild(force: Bool) {
            let family = model.document.overrides["font-family"]?.first ?? ""
            let entries = model.document.overrides["font-feature"] ?? []
            let sig = "\(family)|" + entries.joined(separator: ",")
            guard force || sig != lastSig else { return }
            lastSig = sig

            chipWraps.removeAll()
            for sub in stack.arrangedSubviews { stack.removeArrangedSubview(sub); sub.removeFromSuperview() }

            let features = FontLibrary.features(of: family)
            let known = Set(features.map(\.tag))
            let groups = Dictionary(grouping: features, by: \.group)
            let groupOrder = features.map(\.group).reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }

            if features.isEmpty {
                let help = NSTextField(wrappingLabelWithString: String(format: ConfigLayout.tr("font.no_features_help", default: "%@ has no OpenType features to switch."), family))
                help.font = RXNativeFont.help
                help.textColor = RXNativeColor.inkSecondary
                stack.addArrangedSubview(help)
            }

            for group in groupOrder {
                let title = NSTextField(labelWithString: group.uppercased())
                title.font = .systemFont(ofSize: 10.5, weight: .semibold)
                title.textColor = RXNativeColor.inkSecondary
                let wrap = ConfigChipWrapNSView()
                let items = (groups[group] ?? []).map { feature in
                    let on = FontFeatureCodec.isOn(feature, in: entries)
                    let tip = feature.defaultOn ? String(format: ConfigLayout.tr("font.feature.on_by_default", default: "%@ · on by default"), feature.tag) : feature.tag
                    return (feature.name, on, tip, { [weak self] in
                        guard let self else { return }
                        let current = self.model.document.overrides["font-feature"] ?? []
                        self.write(FontFeatureCodec.toggle(feature, on: !FontFeatureCodec.isOn(feature, in: current), entries: current))
                    })
                }
                wrap.setChips(items)
                chipWraps.append(wrap)
                let grp = NSStackView(views: [title, wrap])
                grp.orientation = .vertical
                grp.alignment = .leading
                grp.spacing = 6
                stack.addArrangedSubview(grp)
                grp.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
                wrap.widthAnchor.constraint(equalTo: grp.widthAnchor).isActive = true
            }

            let others = entries.filter { !known.contains(FontFeatureCodec.parse($0).tag) }
            if !others.isEmpty {
                let title = NSTextField(labelWithString: ConfigLayout.tr("font.other_features", default: "Other").uppercased())
                title.font = .systemFont(ofSize: 10.5, weight: .semibold)
                title.textColor = RXNativeColor.inkSecondary
                let wrap = ConfigChipWrapNSView()
                wrap.setChips(others.map { entry in
                    (entry, true, String(format: ConfigLayout.tr("font.remove_feature", default: "Remove %@"), entry), { [weak self] in
                        guard let self else { return }
                        let current = self.model.document.overrides["font-feature"] ?? []
                        self.write(current.filter { $0 != entry })
                    })
                })
                chipWraps.append(wrap)
                let grp = NSStackView(views: [title, wrap])
                grp.orientation = .vertical
                grp.alignment = .leading
                grp.spacing = 6
                stack.addArrangedSubview(grp)
                grp.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
                wrap.widthAnchor.constraint(equalTo: grp.widthAnchor).isActive = true
            }

            let addRow = NSStackView(views: [customField, addButton])
            addRow.orientation = .horizontal
            addRow.alignment = .centerY
            addRow.spacing = RX.Space.s2
            stack.addArrangedSubview(addRow)

            if family.isEmpty {
                let note = NSTextField(wrappingLabelWithString: ConfigLayout.tr("font.features_builtin_note", default: "Showing the features of the built-in font; choose a font under Font to see its own."))
                note.font = RXNativeFont.help
                note.textColor = RXNativeColor.inkSecondary
                stack.addArrangedSubview(note)
                note.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
            }
            invalidateIntrinsicContentSize()
        }

        func preferredHeight(forWidth width: CGFloat) -> CGFloat {
            var total: CGFloat = 0
            for (idx, sub) in stack.arrangedSubviews.enumerated() {
                if idx > 0 { total += RX.Space.s3 }
                if let grp = sub as? NSStackView, let wrap = grp.arrangedSubviews.last as? ConfigChipWrapNSView {
                    total += 16 + 6 + wrap.requiredHeight(forWidth: width)
                } else if let tf = sub as? NSTextField {
                    let font = tf.font ?? RXNativeFont.help
                    let rect = (tf.stringValue as NSString).boundingRect(
                        with: NSSize(width: max(120, width), height: .greatestFiniteMagnitude),
                        options: [.usesLineFragmentOrigin, .usesFontLeading],
                        attributes: [.font: font]
                    )
                    total += max(18, ceil(rect.height))
                } else {
                    total += 28
                }
            }
            return total
        }

        func controlTextDidChange(_: Notification) {
            addButton.isEnabled = !customField.stringValue.trimmingCharacters(in: .whitespaces).isEmpty
        }

        @objc private func addCustom() {
            let value = customField.stringValue.trimmingCharacters(in: .whitespaces)
            guard !value.isEmpty else { return }
            let current = model.document.overrides["font-feature"] ?? []
            let next = current.filter { FontFeatureCodec.parse($0).tag != FontFeatureCodec.parse(value).tag } + [value]
            customField.stringValue = ""
            addButton.isEnabled = false
            write(next)
        }
    }

    // MARK: macOS Font Variation Editor

    private struct ConfigFontVariationEditorMacBridge: NSViewRepresentable {
        let model: ConfigEditorModel
        let key: String
        let revision: Int

        func makeNSView(context _: Context) -> ConfigFontVariationEditorNSView {
            ConfigFontVariationEditorNSView(model: model, key: key)
        }

        func updateNSView(_ nsView: ConfigFontVariationEditorNSView, context _: Context) {
            nsView.configure(revision: revision)
        }

        func sizeThatFits(_ proposal: ProposedViewSize, nsView: ConfigFontVariationEditorNSView, context _: Context) -> CGSize? {
            let raw = proposal.width ?? 440
            guard raw.isFinite, raw > 0 else { return nil }
            let w = max(260, raw)
            return CGSize(width: w, height: max(24, nsView.fittingSize.height))
        }
    }

    @MainActor
    final class ConfigFontVariationEditorNSView: NSView {
        private let model: ConfigEditorModel
        private let key: String
        private let stack = NSStackView()
        private var lastSig = ""

        init(model: ConfigEditorModel, key: String) {
            self.model = model
            self.key = key
            super.init(frame: .zero)
            stack.orientation = .vertical
            stack.alignment = .trailing
            stack.spacing = RX.Space.s2
            stack.translatesAutoresizingMaskIntoConstraints = false
            addSubview(stack)
            NSLayoutConstraint.activate([
                stack.leadingAnchor.constraint(equalTo: leadingAnchor),
                stack.trailingAnchor.constraint(equalTo: trailingAnchor),
                stack.topAnchor.constraint(equalTo: topAnchor),
                stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            ])
            configure(revision: 0)
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) { fatalError() }

        func configure(revision _: Int) {
            let family = configFamily(for: key, prefix: "font-variation", in: model.document)
            let entries = model.document.overrides[key] ?? []
            let sig = "\(family)|" + entries.joined(separator: ",")
            guard sig != lastSig else { return }
            lastSig = sig

            for sub in stack.arrangedSubviews { stack.removeArrangedSubview(sub); sub.removeFromSuperview() }
            let axes = FontLibrary.axes(of: family)
            if family.isEmpty {
                let help = NSTextField(wrappingLabelWithString: ConfigLayout.tr("font.variation_choose_note", default: "Choose a variable font under Font to adjust its axes."))
                help.font = RXNativeFont.help
                help.textColor = RXNativeColor.inkSecondary
                stack.addArrangedSubview(help)
            } else if axes.isEmpty {
                let help = NSTextField(wrappingLabelWithString: String(format: ConfigLayout.tr("font.not_variable_font", default: "%@ is not a variable font."), family))
                help.font = RXNativeFont.help
                help.textColor = RXNativeColor.inkSecondary
                stack.addArrangedSubview(help)
            }
            for axis in axes {
                let currentVal = Self.axisValue(axis, in: entries)
                let label = NSTextField(labelWithString: axis.name)
                label.font = RXNativeFont.help
                label.textColor = RXNativeColor.inkSecondary
                label.alignment = .right
                label.toolTip = axis.tag
                label.translatesAutoresizingMaskIntoConstraints = false
                label.widthAnchor.constraint(equalToConstant: 80).isActive = true

                let valLabel = NSTextField(labelWithString: Self.formatted(currentVal, axis: axis))
                valLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
                valLabel.textColor = RXNativeColor.ink
                valLabel.alignment = .right
                valLabel.translatesAutoresizingMaskIntoConstraints = false
                valLabel.widthAnchor.constraint(equalToConstant: 48).isActive = true

                let slider = CallbackSlider(value: currentVal, minValue: axis.minimum, maxValue: max(axis.maximum, axis.minimum + 0.01)) { [weak self, weak valLabel] v in
                    guard let self else { return }
                    let step = axis.maximum - axis.minimum > 10 ? 1.0 : 0.01
                    let snapped = (v / step).rounded() * step
                    valLabel?.stringValue = Self.formatted(snapped, axis: axis)
                    var next = (self.model.document.overrides[self.key] ?? []).filter { !$0.hasPrefix(axis.tag + "=") }
                    if abs(snapped - axis.defaultValue) > 0.0001 {
                        next.append("\(axis.tag)=\(snapped.formatted(.number.grouping(.never)))")
                    }
                    self.model.setOrRemove(self.key, next)
                }
                slider.translatesAutoresizingMaskIntoConstraints = false
                slider.widthAnchor.constraint(greaterThanOrEqualToConstant: 140).isActive = true

                let row = NSStackView(views: [label, slider, valLabel])
                row.orientation = .horizontal
                row.alignment = .centerY
                row.spacing = RX.Space.s2
                stack.addArrangedSubview(row)
            }
            invalidateIntrinsicContentSize()
        }

        private static func axisValue(_ axis: FontLibrary.Axis, in entries: [String]) -> Double {
            for entry in entries.reversed() {
                let parts = entry.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
                if parts.count == 2, parts[0] == axis.tag, let number = Double(parts[1]) { return number }
            }
            return axis.defaultValue
        }

        private static func formatted(_ value: Double, axis: FontLibrary.Axis) -> String {
            axis.maximum - axis.minimum > 10 ? String(format: "%.0f", value) : String(format: "%.2f", value)
        }
    }

    @MainActor
    private final class CallbackSlider: NSSlider {
        private let onSlide: (Double) -> Void

        init(value: Double, minValue: Double, maxValue: Double, onSlide: @escaping (Double) -> Void) {
            self.onSlide = onSlide
            super.init(frame: .zero)
            self.minValue = minValue
            self.maxValue = maxValue
            doubleValue = value
            isContinuous = true
            target = self
            action = #selector(changed)
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) { fatalError() }

        @objc private func changed() { onSlide(doubleValue) }
    }

    // MARK: macOS Byte Input

    private struct ConfigByteInputMacBridge: NSViewRepresentable {
        let value: String
        let fallback: String
        let onChange: (String) -> Void

        func makeNSView(context _: Context) -> ConfigByteInputNSView {
            ConfigByteInputNSView()
        }

        func updateNSView(_ nsView: ConfigByteInputNSView, context _: Context) {
            nsView.onChange = onChange
            nsView.configure(value: value, fallback: fallback)
        }

        func sizeThatFits(_: ProposedViewSize, nsView: ConfigByteInputNSView, context _: Context) -> CGSize? {
            let s = nsView.fittingSize
            return CGSize(width: max(150, s.width), height: max(26, s.height))
        }
    }

    @MainActor
    final class ConfigByteInputNSView: NSView, NSTextFieldDelegate {
        var onChange: ((String) -> Void)?
        private var megabytes: Double = 0
        private let field = NSTextField(string: "")
        private let stepper = NSStepper()

        override init(frame frameRect: NSRect) {
            super.init(frame: frameRect)
            field.font = RXNativeFont.body
            field.alignment = .right
            field.delegate = self
            field.translatesAutoresizingMaskIntoConstraints = false
            field.widthAnchor.constraint(equalToConstant: 96).isActive = true

            stepper.minValue = -1e12
            stepper.maxValue = 1e12
            stepper.increment = 1
            stepper.valueWraps = false
            stepper.target = self
            stepper.action = #selector(stepped)

            let unit = NSTextField(labelWithString: ConfigLayout.tr("byte.mb", default: "MB"))
            unit.font = RXNativeFont.body
            unit.textColor = RXNativeColor.inkSecondary

            let row = NSStackView(views: [field, stepper, unit])
            row.orientation = .horizontal
            row.alignment = .centerY
            row.spacing = RX.Space.s1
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

        func configure(value: String, fallback: String) {
            megabytes = (Double(value.isEmpty ? fallback : value) ?? 0) / 1_000_000
            if field.currentEditor() == nil {
                field.stringValue = megabytes.formatted(.number.precision(.fractionLength(0 ... 1)))
            }
            stepper.doubleValue = megabytes
        }

        private func commit(_ mb: Double) {
            let clamped = min(max(0, mb), ConfigByteInput.maxMegabytes)
            megabytes = clamped
            stepper.doubleValue = clamped
            onChange?(String(Int(clamped * 1_000_000)))
        }

        @objc private func stepped() {
            commit(stepper.doubleValue)
            field.stringValue = megabytes.formatted(.number.precision(.fractionLength(0 ... 1)))
        }

        func controlTextDidChange(_: Notification) {
            let cleaned = field.stringValue.replacingOccurrences(of: ",", with: "")
            if let mb = Double(cleaned) {
                commit(mb)
            }
        }
    }
#else

    // MARK: - iOS UIKit Implementations

    private struct ConfigFontPickerIOSBridge: UIViewRepresentable {
        let family: String
        let placeholder: String
        let onSelect: (String) -> Void

        func makeUIView(context _: Context) -> ConfigFontPickerUIView {
            ConfigFontPickerUIView()
        }

        func updateUIView(_ uiView: ConfigFontPickerUIView, context _: Context) {
            uiView.onSelect = onSelect
            uiView.configure(family: family, placeholder: placeholder)
        }

        func sizeThatFits(_: ProposedViewSize, uiView _: ConfigFontPickerUIView, context _: Context) -> CGSize? {
            CGSize(width: ConfigFontPicker.width, height: 34)
        }
    }

    @MainActor
    final class ConfigFontPickerUIView: UIView {
        var onSelect: ((String) -> Void)?
        private var family = ""
        private var placeholder = ""
        private let button = UIButton(type: .system)

        override init(frame: CGRect) {
            super.init(frame: frame)
            translatesAutoresizingMaskIntoConstraints = false
            widthAnchor.constraint(equalToConstant: ConfigFontPicker.width).isActive = true
            heightAnchor.constraint(equalToConstant: 34).isActive = true

            var config = UIButton.Configuration.gray()
            config.image = UIImage(systemName: "chevron.up.chevron.down", withConfiguration: UIImage.SymbolConfiguration(pointSize: 10, weight: .semibold))
            config.imagePlacement = .trailing
            config.imagePadding = 8
            config.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 10, bottom: 6, trailing: 10)
            button.configuration = config
            button.contentHorizontalAlignment = .fill
            button.addTarget(self, action: #selector(openPicker), for: .touchUpInside)
            button.translatesAutoresizingMaskIntoConstraints = false
            addSubview(button)
            NSLayoutConstraint.activate([
                button.leadingAnchor.constraint(equalTo: leadingAnchor),
                button.trailingAnchor.constraint(equalTo: trailingAnchor),
                button.topAnchor.constraint(equalTo: topAnchor),
                button.bottomAnchor.constraint(equalTo: bottomAnchor),
            ])
            Task { await FontLibrary.preloadAsync() }
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) { fatalError() }

        func configure(family: String, placeholder: String) {
            self.family = family
            self.placeholder = placeholder
            var config = button.configuration ?? UIButton.Configuration.gray()
            let font = family.isEmpty ? RXNativeFont.body : (UIFont(name: family, size: 14) ?? RXNativeFont.body)
            let text = family.isEmpty ? placeholder : family
            config.attributedTitle = AttributedString(text, attributes: AttributeContainer([
                .font: font,
                .foregroundColor: family.isEmpty ? RXNativeColor.inkSecondary : RXNativeColor.ink,
            ]))
            button.configuration = config
            button.accessibilityLabel = text
        }

        @objc private func openPicker() {
            guard let hostVC = nearestViewController() else { return }
            let listVC = FontFamilyListIOSController(selection: family, placeholder: placeholder) { [weak self] picked in
                self?.onSelect?(picked)
            }
            let nav = UINavigationController(rootViewController: listVC)
            nav.modalPresentationStyle = .popover
            if let pop = nav.popoverPresentationController {
                pop.sourceView = button
                pop.sourceRect = button.bounds
            }
            hostVC.present(nav, animated: true)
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
    private final class FontFamilyListIOSController: UITableViewController, UISearchResultsUpdating {
        private let placeholder: String
        private let onSelect: (String) -> Void
        private var selection: String
        private var search = ""
        private var monospacedOnly: Bool
        private var loaded = FontLibrary.isLoaded
        private var rows: [(name: String, title: String)] = []
        private let searchController = UISearchController(searchResultsController: nil)
        private let spinner = UIActivityIndicatorView(style: .medium)

        init(selection: String, placeholder: String, onSelect: @escaping (String) -> Void) {
            self.selection = selection
            self.placeholder = placeholder
            self.onSelect = onSelect
            monospacedOnly = selection.isEmpty || (FontLibrary.isLoaded ? FontLibrary.isMonospaced(selection) : true)
            super.init(style: .plain)
            preferredContentSize = CGSize(width: 360, height: 520)
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) { fatalError() }

        override func viewDidLoad() {
            super.viewDidLoad()
            tableView.applySoftTopEdgeEffect()
            title = ConfigLayout.tr("font.picker_title", default: "Fonts")
            navigationItem.leftBarButtonItem = UIBarButtonItem(barButtonSystemItem: .cancel, target: self, action: #selector(closeTapped))
            navigationItem.rightBarButtonItem = UIBarButtonItem(
                title: monospacedOnly ? "Mono" : "All",
                style: .plain,
                target: self,
                action: #selector(toggleMono)
            )
            searchController.searchResultsUpdater = self
            searchController.obscuresBackgroundDuringPresentation = false
            searchController.searchBar.placeholder = "Search fonts"
            navigationItem.searchController = searchController
            navigationItem.hidesSearchBarWhenScrolling = false

            tableView.register(UITableViewCell.self, forCellReuseIdentifier: "FontCell")

            if loaded {
                rebuildRows(scrollToSelection: true)
            } else {
                spinner.startAnimating()
                tableView.backgroundView = spinner
                Task { [weak self] in
                    await FontLibrary.preloadAsync()
                    guard let self else { return }
                    if !self.selection.isEmpty {
                        self.monospacedOnly = FontLibrary.isMonospaced(self.selection)
                        self.navigationItem.rightBarButtonItem?.title = self.monospacedOnly ? "Mono" : "All"
                    }
                    self.loaded = true
                    self.spinner.stopAnimating()
                    self.tableView.backgroundView = nil
                    self.rebuildRows(scrollToSelection: true)
                }
            }
        }

        private func rebuildRows(scrollToSelection: Bool = false) {
            let matching = FontLibrary.families.filter { family in
                (!monospacedOnly || family.monospaced)
                    && (search.isEmpty || family.name.localizedCaseInsensitiveContains(search))
            }
            rows = [("", placeholder)] + matching.map { ($0.name, $0.name) }
            tableView.reloadData()
            if scrollToSelection, !selection.isEmpty, let idx = rows.firstIndex(where: { $0.name == selection }) {
                tableView.scrollToRow(at: IndexPath(row: idx, section: 0), at: .middle, animated: false)
            }
        }

        @objc private func closeTapped() { dismiss(animated: true) }

        @objc private func toggleMono() {
            monospacedOnly.toggle()
            navigationItem.rightBarButtonItem?.title = monospacedOnly ? "Mono" : "All"
            rebuildRows()
        }

        func updateSearchResults(for searchController: UISearchController) {
            search = searchController.searchBar.text ?? ""
            rebuildRows()
        }

        override func tableView(_: UITableView, numberOfRowsInSection _: Int) -> Int { rows.count }

        override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
            let cell = tableView.dequeueReusableCell(withIdentifier: "FontCell", for: indexPath)
            let entry = rows[indexPath.row]
            var cfg = cell.defaultContentConfiguration()
            cfg.text = entry.title
            cfg.textProperties.font = entry.name.isEmpty ? RXNativeFont.body : (UIFont(name: entry.name, size: 15) ?? RXNativeFont.body)
            cell.contentConfiguration = cfg
            cell.accessoryType = entry.name == selection ? .checkmark : .none
            return cell
        }

        override func tableView(_: UITableView, didSelectRowAt indexPath: IndexPath) {
            let entry = rows[indexPath.row]
            selection = entry.name
            dismiss(animated: true) { [onSelect] in onSelect(entry.name) }
        }
    }

    // MARK: iOS Font Family Editor

    private struct ConfigFontFamilyEditorIOSBridge: UIViewRepresentable {
        let model: ConfigEditorModel
        let key: String
        let placeholder: String
        let revision: Int

        func makeUIView(context _: Context) -> ConfigFontFamilyEditorUIView {
            ConfigFontFamilyEditorUIView(model: model, key: key, placeholder: placeholder)
        }

        func updateUIView(_ uiView: ConfigFontFamilyEditorUIView, context _: Context) {
            uiView.configure(revision: revision)
        }

        func sizeThatFits(_ proposal: ProposedViewSize, uiView: ConfigFontFamilyEditorUIView, context _: Context) -> CGSize? {
            let w = max(ConfigFontPicker.width, min(proposal.width ?? 340, 420))
            let target = CGSize(width: w, height: UIView.layoutFittingCompressedSize.height)
            let fitted = uiView.systemLayoutSizeFitting(target, withHorizontalFittingPriority: .fittingSizeLevel, verticalFittingPriority: .fittingSizeLevel)
            return CGSize(width: max(ConfigFontPicker.width, fitted.width), height: max(34, fitted.height))
        }
    }

    @MainActor
    final class ConfigFontFamilyEditorUIView: UIView {
        private let model: ConfigEditorModel
        private let key: String
        private let placeholder: String
        private var addingFallback = false
        private let stack = UIStackView()
        private var lastSig = ""

        init(model: ConfigEditorModel, key: String, placeholder: String) {
            self.model = model
            self.key = key
            self.placeholder = placeholder
            super.init(frame: .zero)
            stack.axis = .vertical
            stack.alignment = .trailing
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
            model.setOrRemove(key, values.filter { !$0.isEmpty })
            rebuild(force: true)
        }

        private func rebuild(force: Bool) {
            let families = model.document.overrides[key] ?? []
            let sig = "\(addingFallback)|" + families.joined(separator: "\u{1F}")
            guard force || sig != lastSig else { return }
            lastSig = sig

            for sub in stack.arrangedSubviews { stack.removeArrangedSubview(sub); sub.removeFromSuperview() }

            let mainPicker = ConfigFontPickerUIView()
            mainPicker.configure(family: families.first ?? "", placeholder: placeholder)
            mainPicker.onSelect = { [weak self] name in
                guard let self else { return }
                var next = self.model.document.overrides[self.key] ?? []
                if next.isEmpty { next = [name] } else { next[0] = name }
                self.write(next)
            }
            stack.addArrangedSubview(mainPicker)

            for index in families.indices.dropFirst() {
                let lbl = UILabel()
                lbl.text = ConfigLayout.tr("font.fallback", default: "Fallback")
                lbl.font = RXNativeFont.help
                lbl.textColor = RXNativeColor.inkSecondary

                let picker = ConfigFontPickerUIView()
                picker.configure(family: families[index], placeholder: ConfigLayout.tr("font.choose_placeholder", default: "Choose…"))
                picker.onSelect = { [weak self] name in
                    guard let self else { return }
                    var next = self.model.document.overrides[self.key] ?? []
                    guard next.indices.contains(index) else { return }
                    next[index] = name
                    self.write(next)
                }

                let rm = UIButton(type: .system, primaryAction: UIAction(image: UIImage(systemName: "minus.circle")) { [weak self] _ in
                    guard let self else { return }
                    var next = self.model.document.overrides[self.key] ?? []
                    guard next.indices.contains(index) else { return }
                    next.remove(at: index)
                    self.write(next)
                })
                rm.tintColor = RXNativeColor.inkSecondary

                let row = UIStackView(arrangedSubviews: [lbl, picker, rm])
                row.axis = .horizontal
                row.alignment = .center
                row.spacing = RX.Space.s1
                stack.addArrangedSubview(row)
            }

            if addingFallback {
                let lbl = UILabel()
                lbl.text = ConfigLayout.tr("font.fallback", default: "Fallback")
                lbl.font = RXNativeFont.help
                lbl.textColor = RXNativeColor.inkSecondary

                let picker = ConfigFontPickerUIView()
                picker.configure(family: "", placeholder: ConfigLayout.tr("font.choose_placeholder", default: "Choose…"))
                picker.onSelect = { [weak self] name in
                    guard let self else { return }
                    self.addingFallback = false
                    let cur = self.model.document.overrides[self.key] ?? []
                    if !name.isEmpty { self.write(cur + [name]) } else { self.rebuild(force: true) }
                }
                let cancel = UIButton(type: .system, primaryAction: UIAction(image: UIImage(systemName: "minus.circle")) { [weak self] _ in
                    self?.addingFallback = false
                    self?.rebuild(force: true)
                })
                cancel.tintColor = RXNativeColor.inkSecondary

                let row = UIStackView(arrangedSubviews: [lbl, picker, cancel])
                row.axis = .horizontal
                row.alignment = .center
                row.spacing = RX.Space.s1
                stack.addArrangedSubview(row)
            } else if !families.isEmpty {
                var cfg = UIButton.Configuration.plain()
                cfg.title = ConfigLayout.tr("font.add_fallback", default: "Add Fallback")
                cfg.image = UIImage(systemName: "plus", withConfiguration: UIImage.SymbolConfiguration(pointSize: 11, weight: .semibold))
                cfg.imagePadding = 4
                cfg.buttonSize = .small
                let addBtn = UIButton(configuration: cfg, primaryAction: UIAction { [weak self] _ in
                    self?.addingFallback = true
                    self?.rebuild(force: true)
                })
                stack.addArrangedSubview(addBtn)
            }
            invalidateIntrinsicContentSize()
        }
    }

    // MARK: iOS Font Style Picker

    private struct ConfigFontStylePickerIOSBridge: UIViewRepresentable {
        let model: ConfigEditorModel
        let key: String
        let revision: Int

        func makeUIView(context _: Context) -> ConfigFontStylePickerUIView {
            ConfigFontStylePickerUIView(model: model, key: key)
        }

        func updateUIView(_ uiView: ConfigFontStylePickerUIView, context _: Context) {
            uiView.configure(revision: revision)
        }

        func sizeThatFits(_: ProposedViewSize, uiView _: ConfigFontStylePickerUIView, context _: Context) -> CGSize? {
            CGSize(width: ConfigFontPicker.width, height: 34)
        }
    }

    @MainActor
    final class ConfigFontStylePickerUIView: UIView {
        private let model: ConfigEditorModel
        private let key: String
        private let button = UIButton(type: .system)
        private var lastSig = ""

        init(model: ConfigEditorModel, key: String) {
            self.model = model
            self.key = key
            super.init(frame: .zero)
            translatesAutoresizingMaskIntoConstraints = false
            widthAnchor.constraint(equalToConstant: ConfigFontPicker.width).isActive = true
            heightAnchor.constraint(equalToConstant: 34).isActive = true

            var cfg = UIButton.Configuration.gray()
            cfg.image = UIImage(systemName: "chevron.up.chevron.down", withConfiguration: UIImage.SymbolConfiguration(pointSize: 10, weight: .semibold))
            cfg.imagePlacement = .trailing
            cfg.imagePadding = 8
            button.configuration = cfg
            button.contentHorizontalAlignment = .fill
            button.showsMenuAsPrimaryAction = true
            button.translatesAutoresizingMaskIntoConstraints = false
            addSubview(button)
            NSLayoutConstraint.activate([
                button.leadingAnchor.constraint(equalTo: leadingAnchor),
                button.trailingAnchor.constraint(equalTo: trailingAnchor),
                button.topAnchor.constraint(equalTo: topAnchor),
                button.bottomAnchor.constraint(equalTo: bottomAnchor),
            ])
            configure(revision: 0)
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) { fatalError() }

        func configure(revision _: Int) {
            let family = configFamily(for: key, prefix: "font-style", in: model.document)
            let current = model.document.overrides[key]?.first ?? model.document.text(key)
            let styles = FontLibrary.styles(of: family)
            let sig = "\(family)|\(current)|" + styles.joined(separator: ",")
            guard sig != lastSig else { return }
            lastSig = sig

            let targetValue = current.isEmpty ? "default" : current
            var topActions = [UIAction(title: ConfigLayout.tr("option.default", default: "Default"), state: targetValue == "default" ? .on : .off) { [weak self] _ in
                self?.model.setOrRemove(self?.key ?? "", [])
            }]
            if key != "font-style" {
                topActions.append(UIAction(title: ConfigLayout.tr("font.style_disabled", default: "Disabled (use regular)"), state: targetValue == "false" ? .on : .off) { [weak self] _ in
                    guard let self else { return }
                    self.model.setOrRemove(self.key, ["false"])
                })
            }
            var styleActions = styles.map { style in
                UIAction(title: style, state: targetValue == style ? .on : .off) { [weak self] _ in
                    guard let self else { return }
                    self.model.setOrRemove(self.key, [style])
                }
            }
            if !["default", "false", ""].contains(current), !styles.contains(current) {
                styleActions.append(UIAction(title: current, state: .on) { [weak self] _ in
                    guard let self else { return }
                    self.model.setOrRemove(self.key, [current])
                })
            }
            button.menu = UIMenu(children: [
                UIMenu(options: .displayInline, children: topActions),
                UIMenu(options: .displayInline, children: styleActions),
            ])
            var cfg = button.configuration ?? UIButton.Configuration.gray()
            cfg.title = switch current {
            case "default", "": ConfigLayout.tr("option.default", default: "Default")
            case "false": ConfigLayout.tr("font.style_disabled", default: "Disabled (use regular)")
            default: current
            }
            button.configuration = cfg
        }
    }

    // MARK: iOS Wrapping Chip View

    @MainActor
    final class ConfigChipWrapUIView: UIView {
        private let spacing: CGFloat = 6
        private var chips: [UIButton] = []

        func setChips(_ items: [(title: String, isOn: Bool, action: () -> Void)]) {
            for chip in chips { chip.removeFromSuperview() }
            chips.removeAll()
            for item in items {
                var cfg = item.isOn ? UIButton.Configuration.filled() : UIButton.Configuration.gray()
                cfg.cornerStyle = .capsule
                cfg.buttonSize = .small
                cfg.baseBackgroundColor = item.isOn ? RXNativeColor.accentSolid : RXNativeColor.surfaceSunken
                cfg.baseForegroundColor = item.isOn ? RXNativeColor.onAccent : RXNativeColor.ink
                cfg.contentInsets = NSDirectionalEdgeInsets(top: 5, leading: 10, bottom: 5, trailing: 10)
                cfg.attributedTitle = AttributedString(item.title, attributes: AttributeContainer([.font: UIFont.systemFont(ofSize: 12, weight: item.isOn ? .medium : .regular)]))
                let btn = UIButton(configuration: cfg, primaryAction: UIAction { _ in item.action() })
                let s = btn.intrinsicContentSize
                btn.frame = CGRect(x: 0, y: 0, width: ceil(s.width), height: max(28, ceil(s.height)))
                addSubview(btn)
                chips.append(btn)
            }
            setNeedsLayout()
            invalidateIntrinsicContentSize()
        }

        func requiredHeight(forWidth width: CGFloat) -> CGFloat {
            guard !chips.isEmpty, width > 0 else { return 0 }
            var x: CGFloat = 0
            var y: CGFloat = 0
            var rowH: CGFloat = 0
            for chip in chips {
                let w = min(width, chip.frame.width)
                let h = chip.frame.height
                if x > 0, x + w > width {
                    x = 0
                    y += rowH + spacing
                    rowH = 0
                }
                rowH = max(rowH, h)
                x += w + spacing
            }
            return y + rowH
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            let maxW = max(1, bounds.width)
            var x: CGFloat = 0
            var y: CGFloat = 0
            var rowH: CGFloat = 0
            for chip in chips {
                let w = min(maxW, chip.frame.width)
                let h = chip.frame.height
                if x > 0, x + w > maxW {
                    x = 0
                    y += rowH + spacing
                    rowH = 0
                }
                chip.frame = CGRect(x: x, y: y, width: w, height: h)
                rowH = max(rowH, h)
                x += w + spacing
            }
        }
    }

    // MARK: iOS Font Feature Editor

    private struct ConfigFontFeatureEditorIOSBridge: UIViewRepresentable {
        let model: ConfigEditorModel
        let revision: Int

        func makeUIView(context _: Context) -> ConfigFontFeatureEditorUIView {
            ConfigFontFeatureEditorUIView(model: model)
        }

        func updateUIView(_ uiView: ConfigFontFeatureEditorUIView, context _: Context) {
            uiView.configure(revision: revision)
        }

        func sizeThatFits(_ proposal: ProposedViewSize, uiView: ConfigFontFeatureEditorUIView, context _: Context) -> CGSize? {
            let w = max(240, proposal.width ?? 340)
            guard w.isFinite else { return nil }
            return CGSize(width: w, height: uiView.preferredHeight(forWidth: w))
        }
    }

    @MainActor
    final class ConfigFontFeatureEditorUIView: UIView, UITextFieldDelegate {
        private let model: ConfigEditorModel
        private let stack = UIStackView()
        private let customField = UITextField()
        private let addButton = UIButton(type: .system)
        private var lastSig = ""

        init(model: ConfigEditorModel) {
            self.model = model
            super.init(frame: .zero)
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
            customField.placeholder = ConfigLayout.tr("font.other_feature_placeholder", default: "Other feature, e.g. ss07 or -liga")
            customField.font = RXNativeFont.mono
            customField.borderStyle = .roundedRect
            customField.autocapitalizationType = .none
            customField.autocorrectionType = .no
            customField.delegate = self
            customField.addTarget(self, action: #selector(customChanged), for: .editingChanged)

            var cfg = UIButton.Configuration.gray()
            cfg.title = ConfigLayout.tr("action.add", default: "Add")
            cfg.buttonSize = .small
            addButton.configuration = cfg
            addButton.isEnabled = false
            addButton.addTarget(self, action: #selector(addCustom), for: .touchUpInside)
            addButton.setContentHuggingPriority(.required, for: .horizontal)
            rebuild(force: true)
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) { fatalError() }

        func configure(revision _: Int) { rebuild(force: false) }

        private func write(_ values: [String]) {
            model.setOrRemove("font-feature", values)
            rebuild(force: true)
        }

        private func rebuild(force: Bool) {
            let family = model.document.overrides["font-family"]?.first ?? ""
            let entries = model.document.overrides["font-feature"] ?? []
            let sig = "\(family)|" + entries.joined(separator: ",")
            guard force || sig != lastSig else { return }
            lastSig = sig

            for sub in stack.arrangedSubviews { stack.removeArrangedSubview(sub); sub.removeFromSuperview() }
            let features = FontLibrary.features(of: family)
            let known = Set(features.map(\.tag))
            let groups = Dictionary(grouping: features, by: \.group)
            let groupOrder = features.map(\.group).reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }

            if features.isEmpty {
                let help = UILabel()
                help.text = String(format: ConfigLayout.tr("font.no_features_help", default: "%@ has no OpenType features to switch."), family)
                help.font = RXNativeFont.help
                help.textColor = RXNativeColor.inkSecondary
                help.numberOfLines = 0
                stack.addArrangedSubview(help)
            }
            for group in groupOrder {
                let title = UILabel()
                title.text = group.uppercased()
                title.font = .systemFont(ofSize: 10.5, weight: .semibold)
                title.textColor = RXNativeColor.inkSecondary
                let wrap = ConfigChipWrapUIView()
                wrap.setChips((groups[group] ?? []).map { feature in
                    let on = FontFeatureCodec.isOn(feature, in: entries)
                    return (feature.name, on, { [weak self] in
                        guard let self else { return }
                        let current = self.model.document.overrides["font-feature"] ?? []
                        self.write(FontFeatureCodec.toggle(feature, on: !FontFeatureCodec.isOn(feature, in: current), entries: current))
                    })
                })
                let grp = UIStackView(arrangedSubviews: [title, wrap])
                grp.axis = .vertical
                grp.spacing = 6
                stack.addArrangedSubview(grp)
            }
            let others = entries.filter { !known.contains(FontFeatureCodec.parse($0).tag) }
            if !others.isEmpty {
                let title = UILabel()
                title.text = ConfigLayout.tr("font.other_features", default: "Other").uppercased()
                title.font = .systemFont(ofSize: 10.5, weight: .semibold)
                title.textColor = RXNativeColor.inkSecondary
                let wrap = ConfigChipWrapUIView()
                wrap.setChips(others.map { entry in
                    (entry, true, { [weak self] in
                        guard let self else { return }
                        let current = self.model.document.overrides["font-feature"] ?? []
                        self.write(current.filter { $0 != entry })
                    })
                })
                let grp = UIStackView(arrangedSubviews: [title, wrap])
                grp.axis = .vertical
                grp.spacing = 6
                stack.addArrangedSubview(grp)
            }
            let addRow = UIStackView(arrangedSubviews: [customField, addButton])
            addRow.axis = .horizontal
            addRow.alignment = .center
            addRow.spacing = RX.Space.s2
            stack.addArrangedSubview(addRow)
            if family.isEmpty {
                let note = UILabel()
                note.text = ConfigLayout.tr("font.features_builtin_note", default: "Showing the features of the built-in font; choose a font under Font to see its own.")
                note.font = RXNativeFont.help
                note.textColor = RXNativeColor.inkSecondary
                note.numberOfLines = 0
                stack.addArrangedSubview(note)
            }
            invalidateIntrinsicContentSize()
        }

        func preferredHeight(forWidth width: CGFloat) -> CGFloat {
            var total: CGFloat = 0
            for (idx, sub) in stack.arrangedSubviews.enumerated() {
                if idx > 0 { total += RX.Space.s3 }
                if let grp = sub as? UIStackView, let wrap = grp.arrangedSubviews.last as? ConfigChipWrapUIView {
                    total += 16 + 6 + wrap.requiredHeight(forWidth: width)
                } else {
                    total += max(34, sub.systemLayoutSizeFitting(CGSize(width: width, height: 0), withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel).height)
                }
            }
            return total
        }

        @objc private func customChanged() {
            addButton.isEnabled = !(customField.text ?? "").trimmingCharacters(in: .whitespaces).isEmpty
        }

        func textFieldShouldReturn(_: UITextField) -> Bool {
            addCustom()
            return true
        }

        @objc private func addCustom() {
            let value = (customField.text ?? "").trimmingCharacters(in: .whitespaces)
            guard !value.isEmpty else { return }
            let current = model.document.overrides["font-feature"] ?? []
            let next = current.filter { FontFeatureCodec.parse($0).tag != FontFeatureCodec.parse(value).tag } + [value]
            customField.text = ""
            addButton.isEnabled = false
            write(next)
        }
    }

    // MARK: iOS Font Variation Editor

    private struct ConfigFontVariationEditorIOSBridge: UIViewRepresentable {
        let model: ConfigEditorModel
        let key: String
        let revision: Int

        func makeUIView(context _: Context) -> ConfigFontVariationEditorUIView {
            ConfigFontVariationEditorUIView(model: model, key: key)
        }

        func updateUIView(_ uiView: ConfigFontVariationEditorUIView, context _: Context) {
            uiView.configure(revision: revision)
        }

        func sizeThatFits(_ proposal: ProposedViewSize, uiView: ConfigFontVariationEditorUIView, context _: Context) -> CGSize? {
            let raw = proposal.width ?? 340
            guard raw.isFinite, raw > 0 else { return nil }
            let w = max(240, raw)
            let fitted = uiView.systemLayoutSizeFitting(CGSize(width: w, height: UIView.layoutFittingCompressedSize.height), withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel)
            return CGSize(width: w, height: max(28, fitted.height))
        }
    }

    @MainActor
    final class ConfigFontVariationEditorUIView: UIView {
        private let model: ConfigEditorModel
        private let key: String
        private let stack = UIStackView()
        private var lastSig = ""

        init(model: ConfigEditorModel, key: String) {
            self.model = model
            self.key = key
            super.init(frame: .zero)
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
            configure(revision: 0)
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) { fatalError() }

        func configure(revision _: Int) {
            let family = configFamily(for: key, prefix: "font-variation", in: model.document)
            let entries = model.document.overrides[key] ?? []
            let sig = "\(family)|" + entries.joined(separator: ",")
            guard sig != lastSig else { return }
            lastSig = sig

            for sub in stack.arrangedSubviews { stack.removeArrangedSubview(sub); sub.removeFromSuperview() }
            let axes = FontLibrary.axes(of: family)
            if family.isEmpty {
                let help = UILabel()
                help.text = ConfigLayout.tr("font.variation_choose_note", default: "Choose a variable font under Font to adjust its axes.")
                help.font = RXNativeFont.help
                help.textColor = RXNativeColor.inkSecondary
                help.numberOfLines = 0
                stack.addArrangedSubview(help)
            } else if axes.isEmpty {
                let help = UILabel()
                help.text = String(format: ConfigLayout.tr("font.not_variable_font", default: "%@ is not a variable font."), family)
                help.font = RXNativeFont.help
                help.textColor = RXNativeColor.inkSecondary
                help.numberOfLines = 0
                stack.addArrangedSubview(help)
            }
            for axis in axes {
                let currentVal = Self.axisValue(axis, in: entries)
                let label = UILabel()
                label.text = axis.name
                label.font = RXNativeFont.help
                label.textColor = RXNativeColor.inkSecondary
                label.translatesAutoresizingMaskIntoConstraints = false
                label.widthAnchor.constraint(equalToConstant: 80).isActive = true

                let valLabel = UILabel()
                valLabel.text = Self.formatted(currentVal, axis: axis)
                valLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
                valLabel.textColor = RXNativeColor.ink
                valLabel.textAlignment = .right
                valLabel.translatesAutoresizingMaskIntoConstraints = false
                valLabel.widthAnchor.constraint(equalToConstant: 46).isActive = true

                let slider = UISlider()
                slider.minimumValue = Float(axis.minimum)
                slider.maximumValue = Float(max(axis.maximum, axis.minimum + 0.01))
                slider.value = Float(currentVal)
                slider.tintColor = RXNativeColor.accent
                slider.addAction(UIAction { [weak self, weak slider, weak valLabel] _ in
                    guard let self, let slider else { return }
                    let step = axis.maximum - axis.minimum > 10 ? 1.0 : 0.01
                    let snapped = (Double(slider.value) / step).rounded() * step
                    valLabel?.text = Self.formatted(snapped, axis: axis)
                    var next = (self.model.document.overrides[self.key] ?? []).filter { !$0.hasPrefix(axis.tag + "=") }
                    if abs(snapped - axis.defaultValue) > 0.0001 {
                        next.append("\(axis.tag)=\(snapped.formatted(.number.grouping(.never)))")
                    }
                    self.model.setOrRemove(self.key, next)
                }, for: .valueChanged)

                let row = UIStackView(arrangedSubviews: [label, slider, valLabel])
                row.axis = .horizontal
                row.alignment = .center
                row.spacing = RX.Space.s2
                stack.addArrangedSubview(row)
            }
            invalidateIntrinsicContentSize()
        }

        private static func axisValue(_ axis: FontLibrary.Axis, in entries: [String]) -> Double {
            for entry in entries.reversed() {
                let parts = entry.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
                if parts.count == 2, parts[0] == axis.tag, let number = Double(parts[1]) { return number }
            }
            return axis.defaultValue
        }

        private static func formatted(_ value: Double, axis: FontLibrary.Axis) -> String {
            axis.maximum - axis.minimum > 10 ? String(format: "%.0f", value) : String(format: "%.2f", value)
        }
    }

    // MARK: iOS Byte Input

    private struct ConfigByteInputIOSBridge: UIViewRepresentable {
        let value: String
        let fallback: String
        let onChange: (String) -> Void

        func makeUIView(context _: Context) -> ConfigByteInputUIView {
            ConfigByteInputUIView()
        }

        func updateUIView(_ uiView: ConfigByteInputUIView, context _: Context) {
            uiView.onChange = onChange
            uiView.configure(value: value, fallback: fallback)
        }

        func sizeThatFits(_: ProposedViewSize, uiView: ConfigByteInputUIView, context _: Context) -> CGSize? {
            let fitted = uiView.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize)
            return CGSize(width: max(200, fitted.width), height: max(34, fitted.height))
        }
    }

    @MainActor
    final class ConfigByteInputUIView: UIView {
        var onChange: ((String) -> Void)?
        private var megabytes: Double = 0
        private let field = UITextField()
        private let stepper = UIStepper()

        override init(frame: CGRect) {
            super.init(frame: frame)
            field.font = RXNativeFont.body
            field.textAlignment = .right
            field.borderStyle = .roundedRect
            field.keyboardType = .decimalPad
            field.addTarget(self, action: #selector(textChanged), for: .editingChanged)
            field.translatesAutoresizingMaskIntoConstraints = false
            field.widthAnchor.constraint(equalToConstant: 84).isActive = true

            stepper.minimumValue = 0
            stepper.maximumValue = ConfigByteInput.maxMegabytes
            stepper.stepValue = 1
            stepper.addTarget(self, action: #selector(stepped), for: .valueChanged)

            let unit = UILabel()
            unit.text = ConfigLayout.tr("byte.mb", default: "MB")
            unit.font = RXNativeFont.body
            unit.textColor = RXNativeColor.inkSecondary

            let row = UIStackView(arrangedSubviews: [field, stepper, unit])
            row.axis = .horizontal
            row.alignment = .center
            row.spacing = RX.Space.s1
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

        func configure(value: String, fallback: String) {
            megabytes = (Double(value.isEmpty ? fallback : value) ?? 0) / 1_000_000
            if !field.isFirstResponder {
                field.text = megabytes.formatted(.number.precision(.fractionLength(0 ... 1)))
            }
            stepper.value = min(max(0, megabytes), ConfigByteInput.maxMegabytes)
        }

        private func commit(_ mb: Double) {
            let clamped = min(max(0, mb), ConfigByteInput.maxMegabytes)
            megabytes = clamped
            stepper.value = clamped
            onChange?(String(Int(clamped * 1_000_000)))
        }

        @objc private func stepped() {
            commit(stepper.value)
            field.text = megabytes.formatted(.number.precision(.fractionLength(0 ... 1)))
        }

        @objc private func textChanged() {
            let cleaned = (field.text ?? "").replacingOccurrences(of: ",", with: "")
            if let mb = Double(cleaned) {
                commit(mb)
            }
        }
    }
#endif
