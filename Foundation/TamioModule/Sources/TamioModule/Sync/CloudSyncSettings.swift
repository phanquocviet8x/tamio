//
//  CloudSyncSettings.swift
//  TamioModule
//
//  The rows of Settings › General › iCloud Sync, implemented directly in
//  AppKit (macOS) and UIKit (iOS) behind a thin SwiftUI bridge.
//

import Combine
import SwiftUI
import TamioDesign

public struct CloudSyncSettings: View {
    public init() {}

    public var body: some View {
        #if canImport(AppKit) && !targetEnvironment(macCatalyst)
            CloudSyncSettingsMacBridge()
        #else
            CloudSyncSettingsIOSBridge()
        #endif
    }
}

@MainActor
private enum CloudSyncCopy {
    static func description(sync: CloudSync) -> String {
        (sync.isOn ? nil : sync.problem) ?? String(localized: """
        On unless you turn it off, so your servers and what agents did on them are never lost \
        with a Mac. Everything is encrypted on this device before it goes to iCloud, under a \
        passphrase kept in your iCloud Keychain, so your other Macs sync by themselves. Apple \
        cannot read it.
        """)
    }

    static func statusText(sync: CloudSync) -> String {
        switch sync.status {
        case .off: return ""
        case let .unavailable(reason): return reason
        case .syncing: return String(localized: "Syncing…")
        case let .synced(date):
            return String(localized: "Up to date. Last synced at \(date.formatted(date: .omitted, time: .shortened)).")
        case .locked:
            return String(localized: """
            The passphrase on this device does not open what is in iCloud. Enter the one your \
            other device uses, or replace what is stored with this device's data.
            """)
        case .unreadable:
            return String(localized: "What is in iCloud cannot be read. Replace it with this device's data to go on.")
        case let .failed(reason): return reason
        }
    }

    enum Purpose {
        case create, enter, change
        var chooses: Bool { self != .enter }

        var title: String {
            switch self {
            case .create: return String(localized: "Choose a Passphrase")
            case .enter: return String(localized: "Enter Your Passphrase")
            case .change: return String(localized: "Choose a New Passphrase")
            }
        }

        var lead: String {
            switch self {
            case .create:
                return String(localized: """
                It encrypts your servers and identities before they leave this device. You will \
                enter it once on each of your devices. It cannot be recovered if you forget it.
                """)
            case .enter:
                return String(localized: "iCloud already holds data from one of your devices. Enter the passphrase you chose there.")
            case .change:
                return String(localized: """
                What is in iCloud is replaced with this device's servers and identities, encrypted \
                with the new passphrase. Your other devices will ask for it.
                """)
            }
        }

        var confirmTitle: String {
            self == .change ? String(localized: "Replace") : String(localized: "Turn On")
        }
    }
}

#if canImport(AppKit) && !targetEnvironment(macCatalyst)
    import AppKit

    private struct CloudSyncSettingsMacBridge: NSViewRepresentable {
        func makeNSView(context _: Context) -> CloudSyncSettingsNSView {
            CloudSyncSettingsNSView()
        }

        func updateNSView(_: CloudSyncSettingsNSView, context _: Context) {}

        func sizeThatFits(_ proposal: ProposedViewSize, nsView: CloudSyncSettingsNSView, context _: Context) -> CGSize? {
            let width = proposal.width ?? nsView.fittingSize.width
            guard width.isFinite, width > 10 else { return nil }
            let h: CGFloat
            if nsView.window != nil || abs(nsView.bounds.width - width) < 1.0 {
                h = max(1, nsView.fittingSize.height)
            } else {
                let c = nsView.widthAnchor.constraint(equalToConstant: width)
                c.priority = .init(999)
                c.isActive = true
                h = max(1, nsView.fittingSize.height)
                c.isActive = false
            }
            return CGSize(width: width, height: h)
        }
    }

    @MainActor
    public final class CloudSyncSettingsNSView: NSView {
        private let sync = CloudSync.shared
        private let stack = NSStackView()
        private var cancellables = Set<AnyCancellable>()
        private var shownPassphrase: String?

        override public init(frame frameRect: NSRect) {
            super.init(frame: frameRect)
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
            sync.objectWillChange
                .receive(on: RunLoop.main)
                .sink { [weak self] _ in
                    DispatchQueue.main.async { self?.rebuild() }
                }
                .store(in: &cancellables)
            rebuild()
        }

        @available(*, unavailable)
        public required init?(coder _: NSCoder) { fatalError() }

        private func rebuild() {
            for sub in stack.arrangedSubviews {
                stack.removeArrangedSubview(sub)
                sub.removeFromSuperview()
            }

            let mainToggle = makeSwitch(isOn: sync.isOn, enabled: sync.problem == nil || sync.isOn) { [weak self] on in
                guard let self else { return }
                if on {
                    self.presentPassphraseAlert(purpose: self.sync.hasStoredData ? .enter : .create)
                } else {
                    self.sync.turnOff()
                }
            }
            addRow(title: String(localized: "Sync with iCloud"), description: CloudSyncCopy.description(sync: sync), controls: [mainToggle])

            guard sync.isOn else {
                invalidateIntrinsicContentSize()
                return
            }

            var statusControls: [NSView] = []
            switch sync.status {
            case .locked:
                statusControls.append(makeButton(String(localized: "Enter Passphrase…")) { [weak self] in self?.presentPassphraseAlert(purpose: .enter) })
                statusControls.append(makeButton(String(localized: "Replace…")) { [weak self] in self?.presentPassphraseAlert(purpose: .change) })
            case .unreadable:
                statusControls.append(makeButton(String(localized: "Replace…")) { [weak self] in self?.presentPassphraseAlert(purpose: .change) })
            case .unavailable, .off:
                break
            case .syncing, .synced, .failed:
                let btn = makeButton(String(localized: "Sync Now")) { [weak self] in self?.sync.sync() }
                btn.isEnabled = sync.status != .syncing
                statusControls.append(btn)
            }
            addDivider()
            addRow(title: String(localized: "Status"), description: CloudSyncCopy.statusText(sync: sync), controls: statusControls)

            let categories: [(String, String, Bool, (Bool) -> Void)] = [
                (String(localized: "Servers"), String(localized: "Addresses, names, groups and comments."), sync.syncsServers, { [weak self] in self?.sync.syncsServers = $0 }),
                (String(localized: "Identities"), String(localized: "User names, passwords and private keys."), sync.syncsIdentities, { [weak self] in self?.sync.syncsIdentities = $0 }),
                (String(localized: "Snippets"), String(localized: "Saved commands and their groups."), sync.syncsSnippets, { [weak self] in self?.sync.syncsSnippets = $0 }),
                (String(localized: "Port forwards"), String(localized: "Local and remote forwards, and the server each uses."), sync.syncsPortForwards, { [weak self] in self?.sync.syncsPortForwards = $0 }),
                (String(localized: "Known hosts"), String(localized: "The servers' keys: one trusted on a device is trusted on the others."), sync.syncsKnownHosts, { [weak self] in self?.sync.syncsKnownHosts = $0 }),
                (String(localized: "Settings"), String(localized: "Appearance, the terminal's configuration, sessions, hidden files, the connection timeout and live status."), sync.syncsSettings, { [weak self] in self?.sync.syncsSettings = $0 }),
                (String(localized: "Agent activity"), String(localized: "What agents did on each server, so agents on other devices know."), sync.syncsActivity, { [weak self] in self?.sync.syncsActivity = $0 }),
            ]
            for (title, desc, value, setter) in categories {
                addDivider()
                addRow(title: title, description: desc, controls: [makeSwitch(isOn: value, enabled: true, onChange: setter)])
            }

            addDivider()
            var passControls: [NSView] = []
            if let passphrase = sync.currentPassphrase {
                passControls.append(makeButton(shownPassphrase == nil ? String(localized: "Show") : String(localized: "Hide")) { [weak self] in
                    guard let self else { return }
                    self.shownPassphrase = self.shownPassphrase == nil ? passphrase : nil
                    self.rebuild()
                })
            }
            passControls.append(makeButton(String(localized: "Change…")) { [weak self] in self?.presentPassphraseAlert(purpose: .change) })
            let passDesc = shownPassphrase.map { "\($0) — type it on a device without iCloud Keychain." }
                ?? String(localized: "Your other devices take it from iCloud Keychain, or ask for it.")
            addRow(title: String(localized: "Passphrase"), description: passDesc, controls: passControls)

            addDivider()
            addRow(title: String(localized: "Data in iCloud"), description: String(localized: "Remove it and stop syncing on this device."), controls: [
                makeButton(String(localized: "Delete…")) { [weak self] in self?.confirmDelete() },
            ])
            invalidateIntrinsicContentSize()
        }

        private func addDivider() {
            let line = RXNativeHairlineView()
            line.translatesAutoresizingMaskIntoConstraints = false
            stack.addArrangedSubview(line)
            NSLayoutConstraint.activate([
                line.heightAnchor.constraint(equalToConstant: 1),
                line.widthAnchor.constraint(equalTo: stack.widthAnchor),
            ])
        }

        private func addRow(title: String, description: String, controls: [NSView]) {
            let row = NSView()
            row.translatesAutoresizingMaskIntoConstraints = false

            let titleLbl = NSTextField(wrappingLabelWithString: title)
            titleLbl.font = RXNativeFont.body
            titleLbl.textColor = RXNativeColor.ink
            titleLbl.maximumNumberOfLines = 0
            titleLbl.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

            let descLbl = NSTextField(wrappingLabelWithString: description)
            descLbl.font = RXNativeFont.help
            descLbl.textColor = RXNativeColor.inkSecondary
            descLbl.maximumNumberOfLines = 0
            descLbl.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

            let textStack = NSStackView(views: [titleLbl, descLbl])
            textStack.orientation = .vertical
            textStack.alignment = .leading
            textStack.spacing = 2
            textStack.translatesAutoresizingMaskIntoConstraints = false
            textStack.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            row.addSubview(textStack)

            var constraints: [NSLayoutConstraint] = [
                row.heightAnchor.constraint(greaterThanOrEqualToConstant: RX.formRowMinHeight),
                textStack.leadingAnchor.constraint(equalTo: row.leadingAnchor),
                textStack.topAnchor.constraint(greaterThanOrEqualTo: row.topAnchor, constant: 10),
                textStack.bottomAnchor.constraint(lessThanOrEqualTo: row.bottomAnchor, constant: -10),
                textStack.centerYAnchor.constraint(equalTo: row.centerYAnchor),
            ]
            if !controls.isEmpty {
                let right = NSStackView(views: controls)
                right.orientation = .horizontal
                right.alignment = .centerY
                right.spacing = RX.Space.s2
                right.translatesAutoresizingMaskIntoConstraints = false
                right.setContentHuggingPriority(.required, for: .horizontal)
                right.setContentCompressionResistancePriority(.required, for: .horizontal)
                row.addSubview(right)
                constraints.append(contentsOf: [
                    textStack.trailingAnchor.constraint(lessThanOrEqualTo: right.leadingAnchor, constant: -RX.Space.s4),
                    right.trailingAnchor.constraint(equalTo: row.trailingAnchor),
                    right.topAnchor.constraint(greaterThanOrEqualTo: row.topAnchor, constant: 10),
                    right.bottomAnchor.constraint(lessThanOrEqualTo: row.bottomAnchor, constant: -10),
                    right.centerYAnchor.constraint(equalTo: row.centerYAnchor),
                ])
            } else {
                constraints.append(textStack.trailingAnchor.constraint(equalTo: row.trailingAnchor))
            }
            NSLayoutConstraint.activate(constraints)
            stack.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }

        private func makeSwitch(isOn: Bool, enabled: Bool, onChange: @escaping (Bool) -> Void) -> NSSwitch {
            let sw = NSSwitch()
            sw.state = isOn ? .on : .off
            sw.isEnabled = enabled
            let target = ClosureSwitchTarget(onChange: onChange)
            objc_setAssociatedObject(sw, &ClosureSwitchTarget.key, target, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
            sw.target = target
            sw.action = #selector(ClosureSwitchTarget.fire(_:))
            return sw
        }

        private func makeButton(_ title: String, action: @escaping () -> Void) -> NSButton {
            let btn = NSButton(title: title, target: nil, action: nil)
            btn.bezelStyle = .rounded
            btn.controlSize = .small
            let target = ClosureButtonTarget(action: action)
            objc_setAssociatedObject(btn, &ClosureButtonTarget.key, target, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
            btn.target = target
            btn.action = #selector(ClosureButtonTarget.fire)
            return btn
        }

        private func presentPassphraseAlert(purpose: CloudSyncCopy.Purpose) {
            let alert = NSAlert()
            alert.messageText = purpose.title
            alert.informativeText = purpose.lead
            let ok = alert.addButton(withTitle: purpose.confirmTitle)
            alert.addButton(withTitle: String(localized: "Cancel"))

            let field = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 24))
            field.placeholderString = String(localized: "Passphrase")
            let again = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 24))
            again.placeholderString = String(localized: "Again")
            let box = NSStackView(views: purpose.chooses ? [field, again] : [field])
            box.orientation = .vertical
            box.spacing = 8
            box.setFrameSize(NSSize(width: 280, height: purpose.chooses ? 58 : 26))
            alert.accessoryView = box

            let delegate = PassphraseFieldDelegate {
                if purpose.chooses {
                    ok.isEnabled = field.stringValue.count >= CloudSync.minimumPassphraseLength && again.stringValue == field.stringValue
                } else {
                    ok.isEnabled = !field.stringValue.isEmpty
                }
            }
            field.delegate = delegate
            again.delegate = delegate
            delegate.validate()
            let response = alert.runModal()
            withExtendedLifetime(delegate) {}
            guard response == .alertFirstButtonReturn else { rebuild(); return }
            switch purpose {
            case .create, .enter: sync.turnOn(passphrase: field.stringValue)
            case .change: sync.replaceStoredData(passphrase: field.stringValue)
            }
        }

        private func confirmDelete() {
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = String(localized: "Delete what Tamio keeps in iCloud?")
            alert.informativeText = String(localized: """
            Your servers and identities stay on this device. A device that still syncs will store \
            its own again, so turn sync off there too.
            """)
            alert.addButton(withTitle: String(localized: "Delete"))
            alert.addButton(withTitle: String(localized: "Cancel"))
            if alert.runModal() == .alertFirstButtonReturn {
                sync.deleteStoredData()
            }
        }
    }

    @MainActor
    private final class ClosureSwitchTarget: NSObject {
        nonisolated(unsafe) static var key: UInt8 = 0
        let onChange: (Bool) -> Void
        init(onChange: @escaping (Bool) -> Void) { self.onChange = onChange }
        @objc func fire(_ sender: NSSwitch) { onChange(sender.state == .on) }
    }

    @MainActor
    private final class ClosureButtonTarget: NSObject {
        nonisolated(unsafe) static var key: UInt8 = 0
        let action: () -> Void
        init(action: @escaping () -> Void) { self.action = action }
        @objc func fire() { action() }
    }

    @MainActor
    private final class PassphraseFieldDelegate: NSObject, NSTextFieldDelegate {
        let onChange: () -> Void
        init(onChange: @escaping () -> Void) { self.onChange = onChange }
        func validate() { onChange() }
        func controlTextDidChange(_: Notification) { onChange() }
    }
#else
    import UIKit

    private struct CloudSyncSettingsIOSBridge: UIViewRepresentable {
        func makeUIView(context _: Context) -> CloudSyncSettingsUIView {
            CloudSyncSettingsUIView()
        }

        func updateUIView(_: CloudSyncSettingsUIView, context _: Context) {}

        func sizeThatFits(_ proposal: ProposedViewSize, uiView: CloudSyncSettingsUIView, context _: Context) -> CGSize? {
            let width = proposal.width ?? uiView.bounds.width
            guard width.isFinite, width > 10 else { return nil }
            uiView.frame = CGRect(x: 0, y: 0, width: width, height: max(1, uiView.bounds.height))
            uiView.layoutIfNeeded()
            let fitted = uiView.systemLayoutSizeFitting(
                CGSize(width: width, height: UIView.layoutFittingCompressedSize.height),
                withHorizontalFittingPriority: .required,
                verticalFittingPriority: .fittingSizeLevel
            )
            return CGSize(width: width, height: max(1, fitted.height))
        }
    }

    @MainActor
    public final class CloudSyncSettingsUIView: UIView {
        private let sync = CloudSync.shared
        private let stack = UIStackView()
        private var cancellables = Set<AnyCancellable>()
        private var shownPassphrase: String?

        override public init(frame: CGRect) {
            super.init(frame: frame)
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
            sync.objectWillChange
                .receive(on: RunLoop.main)
                .sink { [weak self] _ in
                    DispatchQueue.main.async { self?.rebuild() }
                }
                .store(in: &cancellables)
            rebuild()
        }

        @available(*, unavailable)
        public required init?(coder _: NSCoder) { fatalError() }

        private func rebuild() {
            for sub in stack.arrangedSubviews {
                stack.removeArrangedSubview(sub)
                sub.removeFromSuperview()
            }

            addRow(
                title: String(localized: "Sync with iCloud"),
                description: CloudSyncCopy.description(sync: sync),
                trailing: [makeSwitch(isOn: sync.isOn, enabled: sync.problem == nil || sync.isOn) { [weak self] on in
                    guard let self else { return }
                    if on {
                        self.presentPassphraseAlert(purpose: self.sync.hasStoredData ? .enter : .create)
                    } else {
                        self.sync.turnOff()
                    }
                }]
            )

            guard sync.isOn else {
                invalidateIntrinsicContentSize()
                return
            }

            var statusButtons: [UIView] = []
            switch sync.status {
            case .locked:
                statusButtons.append(makeButton(String(localized: "Enter Passphrase…")) { [weak self] in self?.presentPassphraseAlert(purpose: .enter) })
                statusButtons.append(makeButton(String(localized: "Replace…")) { [weak self] in self?.presentPassphraseAlert(purpose: .change) })
            case .unreadable:
                statusButtons.append(makeButton(String(localized: "Replace…")) { [weak self] in self?.presentPassphraseAlert(purpose: .change) })
            case .unavailable, .off:
                break
            case .syncing, .synced, .failed:
                let b = makeButton(String(localized: "Sync Now")) { [weak self] in self?.sync.sync() }
                b.isEnabled = sync.status != .syncing
                statusButtons.append(b)
            }
            addDivider()
            addRow(title: String(localized: "Status"), description: CloudSyncCopy.statusText(sync: sync), trailing: statusButtons)

            let categories: [(String, String, Bool, (Bool) -> Void)] = [
                (String(localized: "Servers"), String(localized: "Addresses, names, groups and comments."), sync.syncsServers, { [weak self] in self?.sync.syncsServers = $0 }),
                (String(localized: "Identities"), String(localized: "User names, passwords and private keys."), sync.syncsIdentities, { [weak self] in self?.sync.syncsIdentities = $0 }),
                (String(localized: "Snippets"), String(localized: "Saved commands and their groups."), sync.syncsSnippets, { [weak self] in self?.sync.syncsSnippets = $0 }),
                (String(localized: "Port forwards"), String(localized: "Local and remote forwards, and the server each uses."), sync.syncsPortForwards, { [weak self] in self?.sync.syncsPortForwards = $0 }),
                (String(localized: "Known hosts"), String(localized: "The servers' keys: one trusted on a device is trusted on the others."), sync.syncsKnownHosts, { [weak self] in self?.sync.syncsKnownHosts = $0 }),
                (String(localized: "Settings"), String(localized: "Appearance, the terminal's configuration, sessions, hidden files, the connection timeout and live status."), sync.syncsSettings, { [weak self] in self?.sync.syncsSettings = $0 }),
                (String(localized: "Agent activity"), String(localized: "What agents did on each server, so agents on other devices know."), sync.syncsActivity, { [weak self] in self?.sync.syncsActivity = $0 }),
            ]
            for (title, desc, value, setter) in categories {
                addDivider()
                addRow(title: title, description: desc, trailing: [makeSwitch(isOn: value, enabled: true, onChange: setter)])
            }

            addDivider()
            var passButtons: [UIView] = []
            if let passphrase = sync.currentPassphrase {
                passButtons.append(makeButton(shownPassphrase == nil ? String(localized: "Show") : String(localized: "Hide")) { [weak self] in
                    guard let self else { return }
                    self.shownPassphrase = self.shownPassphrase == nil ? passphrase : nil
                    self.rebuild()
                })
                if shownPassphrase != nil {
                    passButtons.append(makeButton(String(localized: "Copy")) { UIPasteboard.general.string = passphrase })
                }
            }
            passButtons.append(makeButton(String(localized: "Change…")) { [weak self] in self?.presentPassphraseAlert(purpose: .change) })
            let passDesc = shownPassphrase.map { "\($0) — type it on a device without iCloud Keychain." }
                ?? String(localized: "Your other devices take it from iCloud Keychain, or ask for it.")
            addRow(title: String(localized: "Passphrase"), description: passDesc, trailing: passButtons)

            addDivider()
            addRow(title: String(localized: "Data in iCloud"), description: String(localized: "Remove it and stop syncing on this device."), trailing: [
                makeButton(String(localized: "Delete…")) { [weak self] in self?.confirmDelete() },
            ])
            invalidateIntrinsicContentSize()
        }

        private func addDivider() {
            let line = UIView()
            line.backgroundColor = RXNativeColor.hairline
            line.translatesAutoresizingMaskIntoConstraints = false
            line.heightAnchor.constraint(equalToConstant: 0.5).isActive = true
            stack.addArrangedSubview(line)
        }

        private func addRow(title: String, description: String, trailing: [UIView]) {
            let t = UILabel(); t.text = title; t.font = .preferredFont(forTextStyle: .body); t.textColor = RXNativeColor.ink
            let d = UILabel(); d.text = description; d.font = .preferredFont(forTextStyle: .footnote); d.textColor = RXNativeColor.inkSecondary; d.numberOfLines = 0
            let textStack = UIStackView(arrangedSubviews: [t, d]); textStack.axis = .vertical; textStack.spacing = 2
            if trailing.count > 1 {
                let btnRow = UIStackView(arrangedSubviews: trailing + [UIView()])
                btnRow.axis = .horizontal; btnRow.spacing = 8
                let container = UIStackView(arrangedSubviews: [textStack, btnRow])
                container.axis = .vertical; container.spacing = 8
                container.isLayoutMarginsRelativeArrangement = true
                container.layoutMargins = UIEdgeInsets(top: 10, left: 0, bottom: 10, right: 0)
                stack.addArrangedSubview(container)
            } else {
                let row = UIStackView(arrangedSubviews: [textStack] + trailing)
                row.axis = .horizontal; row.alignment = .center; row.spacing = 12
                row.isLayoutMarginsRelativeArrangement = true
                row.layoutMargins = UIEdgeInsets(top: 10, left: 0, bottom: 10, right: 0)
                stack.addArrangedSubview(row)
            }
        }

        private func makeSwitch(isOn: Bool, enabled: Bool, onChange: @escaping (Bool) -> Void) -> UISwitch {
            let sw = UISwitch()
            sw.isOn = isOn
            sw.isEnabled = enabled
            sw.onTintColor = RXNativeColor.accent
            sw.addAction(UIAction { [weak sw] _ in
                guard let sw else { return }
                onChange(sw.isOn)
            }, for: .valueChanged)
            return sw
        }

        private func makeButton(_ title: String, action: @escaping () -> Void) -> UIButton {
            var cfg = UIButton.Configuration.gray()
            cfg.title = title
            cfg.buttonSize = .small
            let btn = UIButton(configuration: cfg)
            btn.addAction(UIAction { _ in action() }, for: .touchUpInside)
            btn.setContentHuggingPriority(.required, for: .horizontal)
            return btn
        }

        private func topPresenter() -> UIViewController? {
            var vc = window?.rootViewController
            while let presented = vc?.presentedViewController { vc = presented }
            return vc
        }

        private func presentPassphraseAlert(purpose: CloudSyncCopy.Purpose) {
            let alert = UIAlertController(title: purpose.title, message: purpose.lead, preferredStyle: .alert)
            alert.addTextField { tf in
                tf.placeholder = String(localized: "Passphrase")
                tf.isSecureTextEntry = true
            }
            if purpose.chooses {
                alert.addTextField { tf in
                    tf.placeholder = String(localized: "Again")
                    tf.isSecureTextEntry = true
                }
            }
            alert.addAction(UIAlertAction(title: String(localized: "Cancel"), style: .cancel) { [weak self] _ in
                self?.rebuild()
            })
            alert.addAction(UIAlertAction(title: purpose.confirmTitle, style: .default) { [weak self, weak alert] _ in
                guard let self, let alert else { return }
                let first = alert.textFields?.first?.text ?? ""
                let second = alert.textFields?.dropFirst().first?.text ?? ""
                if purpose.chooses {
                    guard first.count >= CloudSync.minimumPassphraseLength, first == second else {
                        self.rebuild()
                        return
                    }
                } else if first.isEmpty {
                    self.rebuild()
                    return
                }
                switch purpose {
                case .create, .enter: self.sync.turnOn(passphrase: first)
                case .change: self.sync.replaceStoredData(passphrase: first)
                }
            })
            topPresenter()?.present(alert, animated: true)
        }

        private func confirmDelete() {
            let alert = UIAlertController(
                title: String(localized: "Delete what Tamio keeps in iCloud?"),
                message: String(localized: """
                Your servers and identities stay on this device. A device that still syncs will store \
                its own again, so turn sync off there too.
                """),
                preferredStyle: .alert
            )
            alert.addAction(UIAlertAction(title: String(localized: "Cancel"), style: .cancel))
            alert.addAction(UIAlertAction(title: String(localized: "Delete"), style: .destructive) { [weak self] _ in
                self?.sync.deleteStoredData()
            })
            topPresenter()?.present(alert, animated: true)
        }
    }
#endif
