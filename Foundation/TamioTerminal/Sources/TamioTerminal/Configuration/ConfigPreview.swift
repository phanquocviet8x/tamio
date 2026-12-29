#if os(macOS)
    import AppKit
#else
    import UIKit
#endif
import Combine
import Foundation
import SwiftUI
import TamioDesign

struct ConfigPreview: View {
    @ObservedObject var model: ConfigEditorModel

    var body: some View {
        #if os(macOS)
            ConfigPreviewMacBridge(document: model.document)
        #else
            ConfigPreviewIOSBridge(document: model.document)
        #endif
    }
}

#if os(macOS)
    private struct ConfigPreviewMacBridge: NSViewRepresentable {
        let document: ConfigDocument

        func makeNSView(context _: Context) -> ConfigPreviewNSView {
            ConfigPreviewNSView()
        }

        func updateNSView(_ nsView: ConfigPreviewNSView, context _: Context) {
            nsView.configure(document: document)
        }

        func sizeThatFits(_ proposal: ProposedViewSize, nsView: ConfigPreviewNSView, context _: Context) -> CGSize? {
            let width = max(260, proposal.width ?? 340)
            guard width.isFinite else { return nil }
            let h = nsView.preferredHeight()
            return CGSize(width: width, height: h)
        }
    }

    @MainActor
    final class ConfigPreviewNSView: NSView, NSTextFieldDelegate {
        private let shell = ConfigSandbox()
        private var document = ConfigDocument()
        private var dark = true
        private var minimized = false
        private var cancellables = Set<AnyCancellable>()

        private let modePicker = RXMailCategoryPickerView(compact: true, scrollEnabled: false)
        private let terminalBox = NSView()
        private let headerBar = NSView()
        private let toggleButton = NSButton()
        private let bodyContainer = NSView()
        private let scrollView = NSScrollView()
        private let transcriptView = NSTextView()
        private let promptLabel = NSTextField(labelWithString: "")
        private let commandField = NSTextField(string: "")
        private let paletteBar = ConfigPaletteBarNSView()
        private let selectionLabel = NSTextField(labelWithString: ConfigLayout.tr("preview.selected_text", default: "Selected text"))
        private let selectionBox = NSView()
        private let cursorPreview = ConfigCursorPreviewNSView()

        override init(frame frameRect: NSRect) {
            super.init(frame: frameRect)
            setupUI()
            shell.$lines
                .receive(on: RunLoop.main)
                .sink { [weak self] _ in self?.refreshTranscript() }
                .store(in: &cancellables)
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) { fatalError() }

        private func setupUI() {
            let title = NSTextField(labelWithString: ConfigLayout.tr("preview.title", default: "Preview").uppercased())
            title.font = .systemFont(ofSize: 11, weight: .semibold)
            title.textColor = RXNativeColor.inkSecondary

            modePicker.onSelect = { [weak self] id in
                guard let self else { return }
                self.dark = (id == "dark")
                self.updateModePicker(animated: true)
                self.applyAppearance()
                self.refreshTranscript()
            }
            modePicker.setContentHuggingPriority(.required, for: .horizontal)
            updateModePicker(animated: false)

            let head = NSStackView(views: [title, NSView(), modePicker])
            head.orientation = .horizontal
            head.alignment = .centerY

            terminalBox.wantsLayer = true
            terminalBox.layer?.cornerRadius = RX.Radius.md
            terminalBox.layer?.cornerCurve = .continuous
            terminalBox.layer?.borderWidth = 1
            terminalBox.layer?.masksToBounds = true

            headerBar.wantsLayer = true
            let termIcon = NSImageView()
            let tImg = RXIcon.appKitImage("terminal") ?? NSImage(systemSymbolName: "terminal", accessibilityDescription: nil)
            tImg?.isTemplate = true
            termIcon.image = tImg
            termIcon.contentTintColor = ConfigHexCodec.platformColor("#8E929B")
            termIcon.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([termIcon.widthAnchor.constraint(equalToConstant: 12), termIcon.heightAnchor.constraint(equalToConstant: 12)])

            let headerTitle = NSTextField(labelWithString: "Tamio — playground")
            headerTitle.font = .systemFont(ofSize: 11, weight: .regular)
            headerTitle.textColor = ConfigHexCodec.platformColor("#8E929B")

            toggleButton.isBordered = false
            toggleButton.bezelStyle = .inline
            toggleButton.contentTintColor = ConfigHexCodec.platformColor("#8E929B")
            toggleButton.target = self
            toggleButton.action = #selector(toggleMinimized)
            updateToggleIcon()

            let hStack = NSStackView(views: [termIcon, headerTitle, NSView(), toggleButton])
            hStack.orientation = .horizontal
            hStack.alignment = .centerY
            hStack.spacing = 6
            hStack.translatesAutoresizingMaskIntoConstraints = false
            headerBar.addSubview(hStack)
            NSLayoutConstraint.activate([
                hStack.leadingAnchor.constraint(equalTo: headerBar.leadingAnchor, constant: 10),
                hStack.trailingAnchor.constraint(equalTo: headerBar.trailingAnchor, constant: -10),
                hStack.topAnchor.constraint(equalTo: headerBar.topAnchor, constant: 8),
                hStack.bottomAnchor.constraint(equalTo: headerBar.bottomAnchor, constant: -8),
            ])

            transcriptView.isEditable = false
            transcriptView.isSelectable = true
            transcriptView.drawsBackground = false
            transcriptView.textContainerInset = NSSize(width: 12, height: 10)
            transcriptView.isVerticallyResizable = true
            transcriptView.isHorizontallyResizable = false
            transcriptView.textContainer?.widthTracksTextView = true

            scrollView.documentView = transcriptView
            scrollView.drawsBackground = false
            scrollView.hasVerticalScroller = true
            scrollView.autohidesScrollers = true
            scrollView.borderType = .noBorder
            scrollView.translatesAutoresizingMaskIntoConstraints = false
            scrollView.heightAnchor.constraint(equalToConstant: 210).isActive = true

            promptLabel.setContentHuggingPriority(.required, for: .horizontal)
            commandField.isBordered = false
            commandField.drawsBackground = false
            commandField.focusRingType = .none
            commandField.delegate = self

            let inputRow = NSStackView(views: [promptLabel, commandField])
            inputRow.orientation = .horizontal
            inputRow.alignment = .centerY
            inputRow.spacing = 2
            inputRow.translatesAutoresizingMaskIntoConstraints = false

            let bodyStack = NSStackView(views: [scrollView, inputRow])
            bodyStack.orientation = .vertical
            bodyStack.alignment = .leading
            bodyStack.spacing = 4
            bodyStack.translatesAutoresizingMaskIntoConstraints = false
            bodyContainer.wantsLayer = true
            bodyContainer.addSubview(bodyStack)

            NSLayoutConstraint.activate([
                bodyStack.leadingAnchor.constraint(equalTo: bodyContainer.leadingAnchor),
                bodyStack.trailingAnchor.constraint(equalTo: bodyContainer.trailingAnchor),
                bodyStack.topAnchor.constraint(equalTo: bodyContainer.topAnchor),
                bodyStack.bottomAnchor.constraint(equalTo: bodyContainer.bottomAnchor, constant: -10),
                scrollView.widthAnchor.constraint(equalTo: bodyStack.widthAnchor),
                inputRow.leadingAnchor.constraint(equalTo: bodyStack.leadingAnchor, constant: 12),
                inputRow.trailingAnchor.constraint(equalTo: bodyStack.trailingAnchor, constant: -12),
            ])

            let termStack = NSStackView(views: [headerBar, bodyContainer])
            termStack.orientation = .vertical
            termStack.alignment = .leading
            termStack.spacing = 0
            termStack.translatesAutoresizingMaskIntoConstraints = false
            terminalBox.addSubview(termStack)
            NSLayoutConstraint.activate([
                termStack.leadingAnchor.constraint(equalTo: terminalBox.leadingAnchor),
                termStack.trailingAnchor.constraint(equalTo: terminalBox.trailingAnchor),
                termStack.topAnchor.constraint(equalTo: terminalBox.topAnchor),
                termStack.bottomAnchor.constraint(equalTo: terminalBox.bottomAnchor),
                headerBar.widthAnchor.constraint(equalTo: termStack.widthAnchor),
                bodyContainer.widthAnchor.constraint(equalTo: termStack.widthAnchor),
            ])

            paletteBar.translatesAutoresizingMaskIntoConstraints = false
            paletteBar.heightAnchor.constraint(equalToConstant: 14).isActive = true

            selectionBox.wantsLayer = true
            selectionBox.layer?.cornerRadius = 3
            selectionLabel.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
            selectionLabel.translatesAutoresizingMaskIntoConstraints = false
            selectionBox.addSubview(selectionLabel)
            NSLayoutConstraint.activate([
                selectionLabel.leadingAnchor.constraint(equalTo: selectionBox.leadingAnchor, constant: 5),
                selectionLabel.trailingAnchor.constraint(equalTo: selectionBox.trailingAnchor, constant: -5),
                selectionLabel.topAnchor.constraint(equalTo: selectionBox.topAnchor, constant: 4),
                selectionLabel.bottomAnchor.constraint(equalTo: selectionBox.bottomAnchor, constant: -4),
            ])

            let cursorCaption = NSTextField(labelWithString: ConfigLayout.tr("preview.cursor", default: "Cursor"))
            cursorCaption.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
            cursorCaption.textColor = RXNativeColor.ink

            let footer = NSStackView(views: [selectionBox, NSView(), cursorCaption, cursorPreview])
            footer.orientation = .horizontal
            footer.alignment = .centerY
            footer.spacing = 6

            let root = NSStackView(views: [head, terminalBox, paletteBar, footer])
            root.orientation = .vertical
            root.alignment = .leading
            root.spacing = 14
            root.translatesAutoresizingMaskIntoConstraints = false
            addSubview(root)

            NSLayoutConstraint.activate([
                root.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 18),
                root.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -18),
                root.topAnchor.constraint(equalTo: topAnchor, constant: 18),
                root.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -18),
                head.widthAnchor.constraint(equalTo: root.widthAnchor),
                terminalBox.widthAnchor.constraint(equalTo: root.widthAnchor),
                paletteBar.widthAnchor.constraint(equalTo: root.widthAnchor),
                footer.widthAnchor.constraint(equalTo: root.widthAnchor),
            ])

            applyAppearance()
            refreshTranscript()
        }

        func configure(document: ConfigDocument) {
            self.document = document
            applyAppearance()
            refreshTranscript()
        }

        func preferredHeight() -> CGFloat {
            let terminalH: CGFloat = minimized ? 32 : 280
            return 18 + 24 + 14 + terminalH + 14 + 14 + 14 + 26 + 18
        }

        private func previewFont() -> NSFont {
            let size = CGFloat(min(32, max(8, Double(document.text("font-size")) ?? 14)))
            let family = document.values("font-family").first ?? "Menlo"
            return NSFont(name: family, size: size) ?? .monospacedSystemFont(ofSize: size, weight: .regular)
        }

        private func applyAppearance() {
            let bg = ConfigHexCodec.platformColor(document.effectiveColor("background", dark: dark))
            let fg = ConfigHexCodec.platformColor(document.effectiveColor("foreground", dark: dark))
            let selBg = ConfigHexCodec.platformColor(document.effectiveColor("selection-background", dark: dark))
            let selFg = ConfigHexCodec.platformColor(document.effectiveColor("selection-foreground", dark: dark))
            let font = previewFont()

            effectiveAppearance.performAsCurrentDrawingAppearance {
                terminalBox.layer?.borderColor = RXNativeColor.hairline.cgColor
                headerBar.layer?.backgroundColor = ConfigHexCodec.platformColor("#16181D").cgColor
                bodyContainer.layer?.backgroundColor = bg.cgColor
                selectionBox.layer?.backgroundColor = selBg.cgColor
            }
            selectionLabel.textColor = selFg
            promptLabel.font = font
            promptLabel.textColor = ConfigHexCodec.platformColor(document.effectivePalette(2, dark: dark))
            commandField.font = font
            commandField.textColor = fg

            paletteBar.colors = (0 ..< 16).map { ConfigHexCodec.platformColor(document.effectivePalette($0, dark: dark)) }
            cursorPreview.configure(document: document, dark: dark)
        }

        private func refreshTranscript() {
            let font = previewFont()
            let fg = ConfigHexCodec.platformColor(document.effectiveColor("foreground", dark: dark))
            let output = NSMutableAttributedString()
            for (idx, line) in shell.lines.enumerated() {
                let color = line.palette.map { ConfigHexCodec.platformColor(document.effectivePalette($0, dark: dark)) } ?? fg
                let suffix = idx == shell.lines.count - 1 ? "" : "\n"
                output.append(NSAttributedString(string: line.text + suffix, attributes: [.font: font, .foregroundColor: color]))
            }
            transcriptView.textStorage?.setAttributedString(output)
            promptLabel.stringValue = shell.prompt
            if commandField.currentEditor() == nil {
                commandField.stringValue = shell.input
            }
            if !output.string.isEmpty {
                transcriptView.scrollRangeToVisible(NSRange(location: output.length, length: 0))
            }
        }

        private func updateToggleIcon() {
            let name = minimized ? "chevron.down" : "chevron.up"
            let img = RXIcon.appKitImage(name) ?? NSImage(systemSymbolName: name, accessibilityDescription: nil)
            img?.isTemplate = true
            toggleButton.image = img
            toggleButton.setAccessibilityLabel(minimized ? ConfigLayout.tr("accessibility.expand", default: "Expand") : ConfigLayout.tr("accessibility.collapse", default: "Collapse"))
        }

        private func updateModePicker(animated: Bool) {
            let items: [RXMailPickerItem] = [
                RXMailPickerItem(id: "light", title: ConfigLayout.tr("preview.mode.light", default: "Light"), systemImage: "sun.max.fill", tint: .systemOrange, showsTitleWhenUnselected: true),
                RXMailPickerItem(id: "dark", title: ConfigLayout.tr("preview.mode.dark", default: "Dark"), systemImage: "moon.fill", tint: .systemIndigo, showsTitleWhenUnselected: true),
            ]
            modePicker.configure(items: items, selectedID: dark ? "dark" : "light", animated: animated)
        }

        @objc private func toggleMinimized() {
            minimized.toggle()
            bodyContainer.isHidden = minimized
            updateToggleIcon()
            invalidateIntrinsicContentSize()
        }

        override func viewDidChangeEffectiveAppearance() {
            super.viewDidChangeEffectiveAppearance()
            applyAppearance()
        }

        func controlTextDidChange(_: Notification) {
            shell.input = commandField.stringValue
        }

        func control(_: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
            switch NSStringFromSelector(command) {
            case "insertNewline:": shell.submit()
            case "moveUp:": shell.historyMove(-1)
            case "moveDown:": shell.historyMove(1)
            case "insertTab:": shell.complete()
            case "cancelOperation:":
                shell.output(shell.prompt + shell.input + "^C")
                shell.input = ""
            case "centerSelectionInVisibleArea:": shell.lines.removeAll()
            default: return false
            }
            textView.string = shell.input
            textView.setSelectedRange(NSRange(location: textView.string.utf16.count, length: 0))
            return true
        }
    }

    @MainActor
    private final class ConfigPaletteBarNSView: NSView {
        var colors: [NSColor] = [] { didSet { needsDisplay = true; rebuildToolTips() } }

        override init(frame frameRect: NSRect) {
            super.init(frame: frameRect)
            wantsLayer = true
            layer?.cornerRadius = 3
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

        override func setFrameSize(_ newSize: NSSize) {
            super.setFrameSize(newSize)
            rebuildToolTips()
        }

        private func rebuildToolTips() {
            removeAllToolTips()
            guard !colors.isEmpty, bounds.width > 0 else { return }
            let gap: CGFloat = 2
            let w = max(1, (bounds.width - gap * CGFloat(colors.count - 1)) / CGFloat(colors.count))
            for i in colors.indices {
                let rect = NSRect(x: CGFloat(i) * (w + gap), y: 0, width: w, height: bounds.height)
                addToolTip(rect, owner: String(format: ConfigLayout.tr("preview.palette.format", default: "Palette %d"), i) as NSString, userData: nil)
            }
        }
    }

    @MainActor
    private final class ConfigCursorPreviewNSView: NSView {
        private let letter = NSTextField(labelWithString: "A")
        private let cursorBar = NSView()
        nonisolated(unsafe) private var blinkTimer: Timer?
        private var blinkOn = true
        private var shouldBlink = false
        private var cursorOpacity: CGFloat = 1

        override init(frame frameRect: NSRect) {
            super.init(frame: frameRect)
            translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([widthAnchor.constraint(equalToConstant: 15), heightAnchor.constraint(equalToConstant: 20)])
            letter.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
            letter.alignment = .center
            letter.frame = NSRect(x: 0, y: 1, width: 15, height: 18)
            cursorBar.wantsLayer = true
            addSubview(cursorBar)
            addSubview(letter)
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) { fatalError() }

        func configure(document: ConfigDocument, dark: Bool) {
            let style = document.text("cursor-style")
            shouldBlink = document.text("cursor-style-blink") == "true"
            cursorOpacity = CGFloat(Double(document.text("cursor-opacity")) ?? 1)
            letter.textColor = ConfigHexCodec.platformColor(document.effectiveColor("foreground", dark: dark))
            cursorBar.layer?.backgroundColor = ConfigHexCodec.platformColor(document.effectiveColor("cursor-color", dark: dark)).cgColor
            let w: CGFloat = style == "bar" ? 2 : 11
            let h: CGFloat = style == "underline" ? 2 : 17
            let y: CGFloat = style == "underline" ? 1 : 2
            cursorBar.frame = NSRect(x: 2, y: y, width: w, height: h)
            blinkOn = true
            cursorBar.alphaValue = cursorOpacity
            updateTimer()
        }

        private func updateTimer() {
            if shouldBlink, window != nil {
                guard blinkTimer == nil else { return }
                blinkTimer = Timer.scheduledTimer(withTimeInterval: 0.6, repeats: true) { [weak self] _ in
                    MainActor.assumeIsolated {
                        guard let self else { return }
                        self.blinkOn.toggle()
                        self.cursorBar.alphaValue = self.blinkOn ? self.cursorOpacity : 0
                    }
                }
            } else {
                blinkTimer?.invalidate()
                blinkTimer = nil
                cursorBar.alphaValue = cursorOpacity
            }
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            updateTimer()
        }

        deinit { blinkTimer?.invalidate() }
    }
#else

    // MARK: - iOS UIKit Preview

    private struct ConfigPreviewIOSBridge: UIViewRepresentable {
        let document: ConfigDocument

        func makeUIView(context _: Context) -> ConfigPreviewUIView {
            ConfigPreviewUIView()
        }

        func updateUIView(_ uiView: ConfigPreviewUIView, context _: Context) {
            uiView.configure(document: document)
        }

        func sizeThatFits(_ proposal: ProposedViewSize, uiView: ConfigPreviewUIView, context _: Context) -> CGSize? {
            let width = max(240, proposal.width ?? 340)
            guard width.isFinite else { return nil }
            return CGSize(width: width, height: uiView.preferredHeight())
        }
    }

    @MainActor
    final class ConfigPreviewUIView: UIView, UITextFieldDelegate {
        private let shell = ConfigSandbox()
        private var document = ConfigDocument()
        private var dark = true
        private var minimized = false
        private var cancellables = Set<AnyCancellable>()

        private let modePicker = RXMailCategoryPickerView(compact: true, scrollEnabled: false)
        private let terminalBox = UIView()
        private let headerBar = UIView()
        private let toggleButton = UIButton(type: .system)
        private let bodyContainer = UIView()
        private let transcriptView = UITextView()
        private let promptLabel = UILabel()
        private let commandField = UITextField()
        private let paletteBar = ConfigPaletteBarUIView()
        private let selectionBox = UIView()
        private let selectionLabel = UILabel()
        private let cursorPreview = ConfigCursorPreviewUIView()

        override init(frame: CGRect) {
            super.init(frame: frame)
            setupUI()
            shell.$lines
                .receive(on: RunLoop.main)
                .sink { [weak self] _ in self?.refreshTranscript() }
                .store(in: &cancellables)
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) { fatalError() }

        private func setupUI() {
            let title = UILabel()
            title.text = ConfigLayout.tr("preview.title", default: "Preview").uppercased()
            title.font = .systemFont(ofSize: 11, weight: .semibold)
            title.textColor = RXNativeColor.inkSecondary

            modePicker.onSelect = { [weak self] id in
                guard let self else { return }
                self.dark = (id == "dark")
                self.updateModePicker(animated: true)
                self.applyAppearance()
                self.refreshTranscript()
            }
            modePicker.setContentHuggingPriority(.required, for: .horizontal)
            updateModePicker(animated: false)

            let head = UIStackView(arrangedSubviews: [title, UIView(), modePicker])
            head.axis = .horizontal
            head.alignment = .center

            terminalBox.layer.cornerRadius = RX.Radius.md
            terminalBox.layer.cornerCurve = .continuous
            terminalBox.layer.borderWidth = 1
            terminalBox.clipsToBounds = true

            headerBar.backgroundColor = ConfigHexCodec.platformColor("#16181D")
            let termIcon = UIImageView(image: UIImage(systemName: "terminal", withConfiguration: UIImage.SymbolConfiguration(pointSize: 11, weight: .regular)))
            termIcon.tintColor = ConfigHexCodec.platformColor("#8E929B")
            let headerTitle = UILabel()
            headerTitle.text = "Tamio — playground"
            headerTitle.font = .systemFont(ofSize: 11)
            headerTitle.textColor = ConfigHexCodec.platformColor("#8E929B")
            toggleButton.tintColor = ConfigHexCodec.platformColor("#8E929B")
            toggleButton.addTarget(self, action: #selector(toggleMinimized), for: .touchUpInside)
            updateToggleIcon()

            let hStack = UIStackView(arrangedSubviews: [termIcon, headerTitle, UIView(), toggleButton])
            hStack.axis = .horizontal
            hStack.alignment = .center
            hStack.spacing = 6
            hStack.translatesAutoresizingMaskIntoConstraints = false
            headerBar.addSubview(hStack)
            NSLayoutConstraint.activate([
                hStack.leadingAnchor.constraint(equalTo: headerBar.leadingAnchor, constant: 10),
                hStack.trailingAnchor.constraint(equalTo: headerBar.trailingAnchor, constant: -10),
                hStack.topAnchor.constraint(equalTo: headerBar.topAnchor, constant: 8),
                hStack.bottomAnchor.constraint(equalTo: headerBar.bottomAnchor, constant: -8),
            ])

            transcriptView.isEditable = false
            transcriptView.isSelectable = true
            transcriptView.backgroundColor = .clear
            transcriptView.textContainerInset = UIEdgeInsets(top: 10, left: 10, bottom: 6, right: 10)
            transcriptView.translatesAutoresizingMaskIntoConstraints = false
            transcriptView.heightAnchor.constraint(equalToConstant: 200).isActive = true

            promptLabel.setContentHuggingPriority(.required, for: .horizontal)
            commandField.autocapitalizationType = .none
            commandField.autocorrectionType = .no
            commandField.returnKeyType = .go
            commandField.delegate = self
            commandField.addTarget(self, action: #selector(commandChanged), for: .editingChanged)

            let inputRow = UIStackView(arrangedSubviews: [promptLabel, commandField])
            inputRow.axis = .horizontal
            inputRow.alignment = .center
            inputRow.spacing = 2
            inputRow.isLayoutMarginsRelativeArrangement = true
            inputRow.layoutMargins = UIEdgeInsets(top: 0, left: 12, bottom: 10, right: 12)

            let bodyStack = UIStackView(arrangedSubviews: [transcriptView, inputRow])
            bodyStack.axis = .vertical
            bodyStack.spacing = 4
            bodyStack.translatesAutoresizingMaskIntoConstraints = false
            bodyContainer.addSubview(bodyStack)
            NSLayoutConstraint.activate([
                bodyStack.leadingAnchor.constraint(equalTo: bodyContainer.leadingAnchor),
                bodyStack.trailingAnchor.constraint(equalTo: bodyContainer.trailingAnchor),
                bodyStack.topAnchor.constraint(equalTo: bodyContainer.topAnchor),
                bodyStack.bottomAnchor.constraint(equalTo: bodyContainer.bottomAnchor),
            ])

            let termStack = UIStackView(arrangedSubviews: [headerBar, bodyContainer])
            termStack.axis = .vertical
            termStack.spacing = 0
            termStack.translatesAutoresizingMaskIntoConstraints = false
            terminalBox.addSubview(termStack)
            NSLayoutConstraint.activate([
                termStack.leadingAnchor.constraint(equalTo: terminalBox.leadingAnchor),
                termStack.trailingAnchor.constraint(equalTo: terminalBox.trailingAnchor),
                termStack.topAnchor.constraint(equalTo: terminalBox.topAnchor),
                termStack.bottomAnchor.constraint(equalTo: terminalBox.bottomAnchor),
            ])

            paletteBar.translatesAutoresizingMaskIntoConstraints = false
            paletteBar.heightAnchor.constraint(equalToConstant: 14).isActive = true

            selectionBox.layer.cornerRadius = 3
            selectionLabel.text = ConfigLayout.tr("preview.selected_text", default: "Selected text")
            selectionLabel.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
            selectionLabel.translatesAutoresizingMaskIntoConstraints = false
            selectionBox.addSubview(selectionLabel)
            NSLayoutConstraint.activate([
                selectionLabel.leadingAnchor.constraint(equalTo: selectionBox.leadingAnchor, constant: 5),
                selectionLabel.trailingAnchor.constraint(equalTo: selectionBox.trailingAnchor, constant: -5),
                selectionLabel.topAnchor.constraint(equalTo: selectionBox.topAnchor, constant: 4),
                selectionLabel.bottomAnchor.constraint(equalTo: selectionBox.bottomAnchor, constant: -4),
            ])

            let cursorCaption = UILabel()
            cursorCaption.text = ConfigLayout.tr("preview.cursor", default: "Cursor")
            cursorCaption.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
            cursorCaption.textColor = RXNativeColor.ink

            let footer = UIStackView(arrangedSubviews: [selectionBox, UIView(), cursorCaption, cursorPreview])
            footer.axis = .horizontal
            footer.alignment = .center
            footer.spacing = 6

            let root = UIStackView(arrangedSubviews: [head, terminalBox, paletteBar, footer])
            root.axis = .vertical
            root.spacing = 14
            root.translatesAutoresizingMaskIntoConstraints = false
            addSubview(root)

            NSLayoutConstraint.activate([
                root.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 18),
                root.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -18),
                root.topAnchor.constraint(equalTo: topAnchor, constant: 18),
                root.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -18),
            ])

            applyAppearance()
            refreshTranscript()
        }

        func configure(document: ConfigDocument) {
            self.document = document
            applyAppearance()
            refreshTranscript()
        }

        func preferredHeight() -> CGFloat {
            let terminalH: CGFloat = minimized ? 32 : 270
            return 18 + 30 + 14 + terminalH + 14 + 14 + 14 + 26 + 18
        }

        private func previewFont() -> UIFont {
            let size = CGFloat(min(32, max(8, Double(document.text("font-size")) ?? 14)))
            let family = document.values("font-family").first ?? "Menlo"
            return UIFont(name: family, size: size) ?? .monospacedSystemFont(ofSize: size, weight: .regular)
        }

        private func applyAppearance() {
            let bg = ConfigHexCodec.platformColor(document.effectiveColor("background", dark: dark))
            let fg = ConfigHexCodec.platformColor(document.effectiveColor("foreground", dark: dark))
            let selBg = ConfigHexCodec.platformColor(document.effectiveColor("selection-background", dark: dark))
            let selFg = ConfigHexCodec.platformColor(document.effectiveColor("selection-foreground", dark: dark))
            let font = previewFont()

            terminalBox.layer.borderColor = RXNativeColor.hairline.cgColor
            bodyContainer.backgroundColor = bg
            selectionBox.backgroundColor = selBg
            selectionLabel.textColor = selFg
            promptLabel.font = font
            promptLabel.textColor = ConfigHexCodec.platformColor(document.effectivePalette(2, dark: dark))
            commandField.font = font
            commandField.textColor = fg

            paletteBar.colors = (0 ..< 16).map { ConfigHexCodec.platformColor(document.effectivePalette($0, dark: dark)) }
            cursorPreview.configure(document: document, dark: dark)
        }

        private func refreshTranscript() {
            let font = previewFont()
            let fg = ConfigHexCodec.platformColor(document.effectiveColor("foreground", dark: dark))
            let output = NSMutableAttributedString()
            for (idx, line) in shell.lines.enumerated() {
                let color = line.palette.map { ConfigHexCodec.platformColor(document.effectivePalette($0, dark: dark)) } ?? fg
                let suffix = idx == shell.lines.count - 1 ? "" : "\n"
                output.append(NSAttributedString(string: line.text + suffix, attributes: [.font: font, .foregroundColor: color]))
            }
            transcriptView.attributedText = output
            promptLabel.text = shell.prompt
            if !commandField.isFirstResponder {
                commandField.text = shell.input
            }
            if output.length > 0 {
                transcriptView.scrollRangeToVisible(NSRange(location: output.length - 1, length: 1))
            }
        }

        private func updateToggleIcon() {
            let name = minimized ? "chevron.down" : "chevron.up"
            toggleButton.setImage(UIImage(systemName: name, withConfiguration: UIImage.SymbolConfiguration(pointSize: 10, weight: .semibold)), for: .normal)
            toggleButton.accessibilityLabel = minimized ? ConfigLayout.tr("accessibility.expand", default: "Expand") : ConfigLayout.tr("accessibility.collapse", default: "Collapse")
        }

        private func updateModePicker(animated: Bool) {
            let items: [RXMailPickerItem] = [
                RXMailPickerItem(id: "light", title: ConfigLayout.tr("preview.mode.light", default: "Light"), systemImage: "sun.max.fill", tint: .systemOrange, showsTitleWhenUnselected: true),
                RXMailPickerItem(id: "dark", title: ConfigLayout.tr("preview.mode.dark", default: "Dark"), systemImage: "moon.fill", tint: .systemIndigo, showsTitleWhenUnselected: true),
            ]
            modePicker.configure(items: items, selectedID: dark ? "dark" : "light", animated: animated)
        }

        @objc private func toggleMinimized() {
            minimized.toggle()
            bodyContainer.isHidden = minimized
            updateToggleIcon()
            invalidateIntrinsicContentSize()
        }

        @objc private func commandChanged() {
            shell.input = commandField.text ?? ""
        }

        func textFieldShouldReturn(_ textField: UITextField) -> Bool {
            shell.input = textField.text ?? ""
            shell.submit()
            textField.text = shell.input
            return false
        }
    }

    @MainActor
    private final class ConfigPaletteBarUIView: UIView {
        var colors: [UIColor] = [] { didSet { setNeedsDisplay() } }

        override init(frame: CGRect) {
            super.init(frame: frame)
            backgroundColor = .clear
            layer.cornerRadius = 3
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
    private final class ConfigCursorPreviewUIView: UIView {
        private let letter = UILabel()
        private let cursorBar = UIView()
        nonisolated(unsafe) private var blinkTimer: Timer?
        private var blinkOn = true
        private var shouldBlink = false
        private var cursorOpacity: CGFloat = 1

        override init(frame: CGRect) {
            super.init(frame: frame)
            translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([widthAnchor.constraint(equalToConstant: 15), heightAnchor.constraint(equalToConstant: 20)])
            letter.text = "A"
            letter.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
            letter.textAlignment = .center
            letter.frame = CGRect(x: 0, y: 0, width: 15, height: 20)
            addSubview(cursorBar)
            addSubview(letter)
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) { fatalError() }

        func configure(document: ConfigDocument, dark: Bool) {
            let style = document.text("cursor-style")
            shouldBlink = document.text("cursor-style-blink") == "true"
            cursorOpacity = CGFloat(Double(document.text("cursor-opacity")) ?? 1)
            letter.textColor = ConfigHexCodec.platformColor(document.effectiveColor("foreground", dark: dark))
            cursorBar.backgroundColor = ConfigHexCodec.platformColor(document.effectiveColor("cursor-color", dark: dark))
            let w: CGFloat = style == "bar" ? 2 : 11
            let h: CGFloat = style == "underline" ? 2 : 17
            let y: CGFloat = style == "underline" ? 17 : 1.5
            cursorBar.frame = CGRect(x: 2, y: y, width: w, height: h)
            blinkOn = true
            cursorBar.alpha = cursorOpacity
            updateTimer()
        }

        private func updateTimer() {
            if shouldBlink, window != nil {
                guard blinkTimer == nil else { return }
                blinkTimer = Timer.scheduledTimer(withTimeInterval: 0.6, repeats: true) { [weak self] _ in
                    MainActor.assumeIsolated {
                        guard let self else { return }
                        self.blinkOn.toggle()
                        self.cursorBar.alpha = self.blinkOn ? self.cursorOpacity : 0
                    }
                }
            } else {
                blinkTimer?.invalidate()
                blinkTimer = nil
                cursorBar.alpha = cursorOpacity
            }
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            updateTimer()
        }

        deinit { blinkTimer?.invalidate() }
    }
#endif
