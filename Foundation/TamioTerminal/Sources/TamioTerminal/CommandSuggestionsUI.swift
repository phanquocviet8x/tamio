//
//  CommandSuggestionsUI.swift
//  TamioTerminal
//
//  Shared terminal encoding/menu types plus pure AppKit WindTerm-style
//  command history suggestion popup and ghost-text preview for macOS.
//

import Foundation

/// Supported interactive SSH stream text encodings selectable from the
/// terminal context menu (issue #8).
public enum TerminalTextEncoding: String, CaseIterable, Sendable {
    case utf8 = "utf-8"
    case gb18030 = "gb18030"
    case big5 = "big5"
    case shiftJIS = "shift-jis"
    case isoLatin1 = "iso-8859-1"

    public var displayName: String {
        switch self {
        case .utf8: "UTF-8"
        case .gb18030: "GB18030 (GBK)"
        case .big5: "Big5"
        case .shiftJIS: "Shift-JIS"
        case .isoLatin1: "ISO-8859-1"
        }
    }

    public var stringEncoding: String.Encoding {
        switch self {
        case .utf8:
            return .utf8
        case .gb18030:
            let cf = CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue))
            return String.Encoding(rawValue: cf)
        case .big5:
            let cf = CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.big5.rawValue))
            return String.Encoding(rawValue: cf)
        case .shiftJIS:
            return .shiftJIS
        case .isoLatin1:
            return .isoLatin1
        }
    }

    public static func from(_ encoding: String.Encoding) -> TerminalTextEncoding {
        allCases.first { $0.stringEncoding == encoding } ?? .utf8
    }
}

/// Lightweight command suggestion item passed into `TamioTerminal` without
/// coupling `TamioTerminal` to `TamioModule`.
public struct TerminalCommandSuggestion: Equatable, Sendable {
    public let command: String
    public let count: Int
    public let isPrefix: Bool
    public let matchedIndices: [Int]

    public init(command: String, count: Int, isPrefix: Bool, matchedIndices: [Int]) {
        self.command = command
        self.count = count
        self.isPrefix = isPrefix
        self.matchedIndices = matchedIndices
    }
}

#if os(macOS)
    import AppKit
    import TamioDesign

    /// Session callbacks powering the enhanced macOS terminal right-click menu.
    @MainActor
    public final class TerminalContextMenuActions {
        public var isConnected: () -> Bool = { true }
        public var canReconnect: () -> Bool = { false }
        public var allowsEncodingSwitch: () -> Bool = { false }
        public var currentEncoding: () -> TerminalTextEncoding = { .utf8 }
        public var onSelectEncoding: (TerminalTextEncoding) -> Void = { _ in }
        public var onReconnect: () -> Void = {}
        public var onSearch: () -> Void = {}
        public var allowsSessionLogging: () -> Bool = { false }
        public var isLoggingSession: () -> Bool = { false }
        public var currentLogPath: () -> String? = { nil }
        public var onToggleSessionLog: () -> Void = {}
        public var onRevealLogFolder: () -> Void = {}
        public var onCopyLogPath: () -> Void = {}

        public init() {}
    }

    @MainActor
    final class CommandSuggestionController {
        var onAccept: ((TerminalCommandSuggestion, String) -> Void)?
        /// Fired with `itemsChanged == true` when query/items change, or `false`
        /// when only the highlighted row changes (Up/Down arrow navigation).
        var onStateChange: ((_ itemsChanged: Bool) -> Void)?

        private(set) var query: String = ""
        private(set) var items: [TerminalCommandSuggestion] = []
        private(set) var selectedIndex: Int = 0
        private(set) var previousSelectedIndex: Int = 0
        private(set) var userMovedSelection: Bool = false
        private var dismissedQuery: String?

        var isVisible: Bool {
            !query.isEmpty && !items.isEmpty && dismissedQuery != query
        }

        var selectedItem: TerminalCommandSuggestion? {
            guard isVisible, items.indices.contains(selectedIndex) else { return nil }
            return items[selectedIndex]
        }

        func update(query: String, items: [TerminalCommandSuggestion]) {
            let wasVisible = isVisible
            let prevQuery = self.query
            let prevItems = self.items
            let prevSel = selectedIndex

            if query != dismissedQuery, !query.isEmpty {
                dismissedQuery = nil
            }
            if query != self.query {
                selectedIndex = 0
                userMovedSelection = false
            }
            self.query = query
            self.items = items
            if selectedIndex >= items.count {
                selectedIndex = max(0, items.count - 1)
            }
            previousSelectedIndex = prevSel

            // Skip redundant redraws when nothing visible actually changed.
            let nowVisible = isVisible
            if !wasVisible && !nowVisible { return }
            if wasVisible == nowVisible && prevQuery == query && prevItems == items && prevSel == selectedIndex { return }
            onStateChange?(prevItems != items || wasVisible != nowVisible)
        }

        func moveSelection(delta: Int) {
            guard isVisible, items.count > 1 else { return }
            previousSelectedIndex = selectedIndex
            let count = items.count
            selectedIndex = (selectedIndex + delta + count) % count
            userMovedSelection = true
            onStateChange?(false)
        }

        func dismiss() {
            let wasVisible = isVisible
            dismissedQuery = query
            userMovedSelection = false
            if wasVisible {
                onStateChange?(true)
            }
        }

        @discardableResult
        func acceptSelected() -> Bool {
            guard let item = selectedItem else { return false }
            let q = query
            items = []
            query = ""
            selectedIndex = 0
            previousSelectedIndex = 0
            userMovedSelection = false
            dismissedQuery = nil
            onStateChange?(true)
            onAccept?(item, q)
            return true
        }

        func accept(at index: Int) {
            guard items.indices.contains(index) else { return }
            selectedIndex = index
            acceptSelected()
        }
    }

    /// Lightweight layered AppKit popover using pooled frame-laid-out rows to
    /// eliminate Auto Layout thrash and live `NSVisualEffectView` backdrop blur
    /// stalls when typing over a Metal-backed Ghostty terminal.
    @MainActor
    final class CommandSuggestionPopupNSView: NSView {
        private static let maxPoolSize = 8
        private static let rowHeight: CGFloat = 25
        private static let rowSpacing: CGFloat = 1
        private static let outerPad: CGFloat = 4
        private static let minWidth: CGFloat = 260
        private static let maxWidth: CGFloat = 520

        var onReload: ((_ itemsChanged: Bool) -> Void)?
        private(set) var preferredSize: CGSize = .init(width: minWidth, height: 0)

        private let controller: CommandSuggestionController
        private var rowPool: [SuggestionRowNSView] = []
        private var visibleCount = 0

        init(controller: CommandSuggestionController) {
            self.controller = controller
            super.init(frame: .zero)
            wantsLayer = true
            layer?.cornerRadius = 10
            layer?.cornerCurve = .continuous
            layer?.borderWidth = 0.75
            layer?.masksToBounds = false
            layer?.shadowColor = NSColor.black.cgColor
            layer?.shadowOffset = CGSize(width: 0, height: -4)
            layer?.shadowRadius = 10
            isHidden = true

            // Pre-allocate pooled rows once; never destroy/recreate while typing.
            rowPool.reserveCapacity(Self.maxPoolSize)
            for idx in 0 ..< Self.maxPoolSize {
                let row = SuggestionRowNSView { [weak self] in
                    self?.controller.accept(at: idx)
                }
                row.isHidden = true
                addSubview(row)
                rowPool.append(row)
            }

            controller.onStateChange = { [weak self] itemsChanged in
                self?.reload(itemsChanged: itemsChanged)
            }
            updateColors()
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) { fatalError() }

        override func viewDidChangeEffectiveAppearance() {
            super.viewDidChangeEffectiveAppearance()
            updateColors()
            if controller.isVisible {
                reload(itemsChanged: true)
            }
        }

        private func updateColors() {
            effectiveAppearance.performAsCurrentDrawingAppearance {
                let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                layer?.backgroundColor = (isDark
                    ? NSColor(srgbRed: 0.145, green: 0.150, blue: 0.165, alpha: 0.96)
                    : NSColor(srgbRed: 0.985, green: 0.985, blue: 0.992, alpha: 0.97)).cgColor
                layer?.borderColor = NSColor.separatorColor.withAlphaComponent(isDark ? 0.45 : 0.55).cgColor
                layer?.shadowOpacity = isDark ? 0.36 : 0.14
            }
        }

        func reload(itemsChanged: Bool) {
            guard controller.isVisible, controller.selectedItem != nil else {
                visibleCount = 0
                isHidden = true
                onReload?(true)
                return
            }
            isHidden = false

            if !itemsChanged && visibleCount == min(controller.items.count, Self.maxPoolSize) {
                let oldIdx = controller.previousSelectedIndex
                let newIdx = controller.selectedIndex
                if oldIdx != newIdx {
                    if rowPool.indices.contains(oldIdx), controller.items.indices.contains(oldIdx) {
                        rowPool[oldIdx].setSelected(false, item: controller.items[oldIdx])
                    }
                    if rowPool.indices.contains(newIdx), controller.items.indices.contains(newIdx) {
                        rowPool[newIdx].setSelected(true, item: controller.items[newIdx])
                    }
                }
                onReload?(false)
                return
            }

            let count = min(controller.items.count, Self.maxPoolSize)
            visibleCount = count
            var widest: CGFloat = Self.minWidth
            for idx in 0 ..< Self.maxPoolSize {
                let row = rowPool[idx]
                if idx < count {
                    let item = controller.items[idx]
                    let isSel = idx == controller.selectedIndex
                    let w = row.configure(item: item, selected: isSel)
                    if w > widest { widest = w }
                    row.isHidden = false
                } else {
                    row.isHidden = true
                }
            }

            let popW = min(Self.maxWidth, max(Self.minWidth, ceil(widest)))
            let popH = Self.outerPad * 2 + CGFloat(count) * Self.rowHeight + CGFloat(max(0, count - 1)) * Self.rowSpacing
            preferredSize = CGSize(width: popW, height: popH)
            layoutRows(width: popW, height: popH)
            onReload?(true)
        }

        private func layoutRows(width: CGFloat, height: CGFloat) {
            let rowW = max(0, width - Self.outerPad * 2)
            for idx in 0 ..< visibleCount {
                let y = height - Self.outerPad - CGFloat(idx + 1) * Self.rowHeight - CGFloat(idx) * Self.rowSpacing
                rowPool[idx].frame = NSRect(x: Self.outerPad, y: y, width: rowW, height: Self.rowHeight)
            }
        }
    }

    @MainActor
    private final class SuggestionRowNSView: NSView {
        private static let rowFont = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
        private static let rowFontSelected = NSFont.monospacedSystemFont(ofSize: 12, weight: .medium)
        private static let rowFontBold = NSFont.monospacedSystemFont(ofSize: 12, weight: .bold)
        private static let countFont = NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .medium)

        private let onClick: () -> Void
        private let marker = SuggestionRowNSView.makeStaticLabel()
        private let cmdLabel = SuggestionRowNSView.makeStaticLabel()
        private let countLabel = SuggestionRowNSView.makeStaticLabel()
        private var currentSelected = false
        private var cachedCountWidth: CGFloat = 0

        private static func makeStaticLabel() -> NSTextField {
            let tf = NSTextField(frame: .zero)
            tf.translatesAutoresizingMaskIntoConstraints = true
            tf.isBezeled = false
            tf.isBordered = false
            tf.drawsBackground = false
            tf.isEditable = false
            tf.isSelectable = false
            tf.maximumNumberOfLines = 1
            tf.usesSingleLineMode = true
            tf.preferredMaxLayoutWidth = 0
            return tf
        }

        init(onClick: @escaping () -> Void) {
            self.onClick = onClick
            super.init(frame: .zero)
            translatesAutoresizingMaskIntoConstraints = true
            wantsLayer = true
            layer?.cornerRadius = 6
            layer?.cornerCurve = .continuous

            marker.font = Self.rowFontBold
            cmdLabel.lineBreakMode = .byTruncatingMiddle
            countLabel.font = Self.countFont

            addSubview(marker)
            addSubview(cmdLabel)
            addSubview(countLabel)
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) { fatalError() }

        override func layout() {
            super.layout()
            let h = bounds.height
            let markerW: CGFloat = 11
            let countW: CGFloat = countLabel.isHidden ? 0 : cachedCountWidth + 6
            let labelX: CGFloat = 8 + markerW + 5
            let labelW = max(20, bounds.width - labelX - 8 - countW)
            marker.frame = NSRect(x: 8, y: (h - 16) * 0.5, width: markerW, height: 16)
            cmdLabel.frame = NSRect(x: labelX, y: (h - 16) * 0.5, width: labelW, height: 16)
            if !countLabel.isHidden {
                countLabel.frame = NSRect(x: bounds.width - 8 - cachedCountWidth, y: (h - 14) * 0.5, width: cachedCountWidth, height: 14)
            }
        }

        @discardableResult
        func configure(item: TerminalCommandSuggestion, selected: Bool) -> CGFloat {
            currentSelected = selected
            marker.stringValue = selected ? "›" : " "
            marker.textColor = selected ? RXNativeColor.accent : .tertiaryLabelColor
            let attr = Self.highlighted(item, selected: selected)
            cmdLabel.attributedStringValue = attr
            if item.count > 1 {
                let text = "×\(item.count)"
                countLabel.stringValue = text
                countLabel.textColor = selected ? RXNativeColor.accent.withAlphaComponent(0.85) : .tertiaryLabelColor
                countLabel.isHidden = false
                cachedCountWidth = ceil((text as NSString).size(withAttributes: [.font: Self.countFont]).width) + 2
            } else {
                countLabel.isHidden = true
                cachedCountWidth = 0
            }
            updateBackground()
            let textW = ceil(attr.size().width)
            let countW: CGFloat = countLabel.isHidden ? 0 : cachedCountWidth + 10
            needsLayout = true
            return 8 + 8 + 11 + 5 + textW + countW + 8
        }

        func setSelected(_ selected: Bool, item: TerminalCommandSuggestion) {
            currentSelected = selected
            marker.stringValue = selected ? "›" : " "
            marker.textColor = selected ? RXNativeColor.accent : .tertiaryLabelColor
            cmdLabel.attributedStringValue = Self.highlighted(item, selected: selected)
            if !countLabel.isHidden {
                countLabel.textColor = selected ? RXNativeColor.accent.withAlphaComponent(0.85) : .tertiaryLabelColor
            }
            updateBackground()
        }

        override func viewDidChangeEffectiveAppearance() {
            super.viewDidChangeEffectiveAppearance()
            updateBackground()
        }

        override func mouseDown(with _: NSEvent) {
            onClick()
        }

        private func updateBackground() {
            effectiveAppearance.performAsCurrentDrawingAppearance {
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                layer?.backgroundColor = currentSelected
                    ? RXNativeColor.accent.withAlphaComponent(0.16).cgColor
                    : NSColor.clear.cgColor
                CATransaction.commit()
            }
        }

        private static func highlighted(_ item: TerminalCommandSuggestion, selected: Bool) -> NSAttributedString {
            let attr = NSMutableAttributedString(string: item.command, attributes: [
                .font: selected ? rowFontSelected : rowFont,
                .foregroundColor: NSColor.labelColor,
            ])
            guard !item.matchedIndices.isEmpty else { return attr }
            let highlightAttrs: [NSAttributedString.Key: Any] = [
                .font: rowFontBold,
                .foregroundColor: RXNativeColor.accent,
            ]
            // Fast path: coalesce contiguous matched ranges (always 1 call for prefix & substring).
            let utf16Len = attr.length
            var runStart = item.matchedIndices[0]
            var runEnd = runStart
            for idx in item.matchedIndices.dropFirst() {
                if idx == runEnd + 1 {
                    runEnd = idx
                } else {
                    if runStart >= 0 && runEnd < utf16Len {
                        attr.addAttributes(highlightAttrs, range: NSRange(location: runStart, length: runEnd - runStart + 1))
                    }
                    runStart = idx
                    runEnd = idx
                }
            }
            if runStart >= 0 && runEnd < utf16Len {
                attr.addAttributes(highlightAttrs, range: NSRange(location: runStart, length: runEnd - runStart + 1))
            }
            return attr
        }
    }
#endif
