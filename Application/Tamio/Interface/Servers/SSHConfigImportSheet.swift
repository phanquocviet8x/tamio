//
//  SSHConfigImportSheet.swift
//  Tamio (macOS)
//
//  Pure AppKit OpenSSH `~/.ssh/config` importer preserving every trust check,
//  stale-state guard, key-import consent toggle, and effective-settings viewer.
//

import AppKit
import Combine
import SwiftUI
import TamioDesign
import TamioModule

@MainActor
private final class SSHConfigImportModel: ObservableObject {
    @Published var source = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".ssh/config").path
    @Published var scan: OpenSSHScan?
    @Published var candidates: [OpenSSHImportCandidate] = []
    @Published var choices: [String: SSHConfigImportChoice] = [:]
    @Published var busy = false
    @Published var error: String?
    @Published var summary: String?
    @Published var asksForTrust = false
    private var operation: Task<Void, Never>?

    func load(store: TamioStore) {
        cancel()
        scan = nil
        candidates = []
        choices = [:]
        error = nil
        summary = nil
        busy = true
        let path = source
        operation = Task {
            do {
                let worker = Task.detached { try OpenSSHConfigScanner.scan(path: path) }
                let result = try await withTaskCancellationHandler {
                    try await worker.value
                } onCancel: { worker.cancel() }
                try Task.checkCancellation()
                scan = result
                if result.requiresTrust {
                    busy = false
                    asksForTrust = true
                } else {
                    await resolve(result, trusted: false, store: store)
                }
            } catch is CancellationError {
            } catch {
                self.error = error.localizedDescription
                busy = false
            }
        }
    }

    func trust(store: TamioStore) {
        guard let scan else { return }
        busy = true
        operation = Task { await resolve(scan, trusted: true, store: store) }
    }

    private func resolve(_ scan: OpenSSHScan, trusted: Bool, store: TamioStore) async {
        do {
            let resolved = try await OpenSSHConfigResolver.resolve(scan: scan, trusted: trusted)
            try Task.checkCancellation()
            candidates = OpenSSHImportPlanner.plan(
                scan: scan,
                resolved: resolved,
                machines: store.machineGroup.machines,
                identities: store.identityGroup.identities
            )
            choices = Dictionary(uniqueKeysWithValues: candidates.map { candidate in
                var choice = SSHConfigImportChoice()
                choice.selected = candidate.status == .ready && candidate.existing == nil
                if let identity = candidate.machine.associatedIdentity {
                    choice.credential = identity
                } else if candidate.agentSocket != nil {
                    choice.credential = "agent"
                }
                return (candidate.id, choice)
            })
            busy = false
        } catch is CancellationError {
        } catch {
            self.error = error.localizedDescription
            busy = false
        }
    }

    func cancel() {
        operation?.cancel()
        operation = nil
        busy = false
    }

    var selected: [OpenSSHImportCandidate] {
        candidates.filter { choices[$0.id]?.selected == true }
    }

    var canImport: Bool {
        TamioStore.savesChanges && !busy && !selected.isEmpty && selected.allSatisfy { candidate in
            guard candidate.canImport, let choice = choices[candidate.id] else { return false }
            if candidate.existing != nil, !choice.replace { return false }
            if choice.credential.hasPrefix("file:"), !choice.importKey { return false }
            if choice.credential == "none", !choice.reviewed { return false }
            if candidate.status == .needsReview || candidate.status == .needsCredentials || !candidate.diagnostics.isEmpty, !choice.reviewed { return false }
            return true
        }
    }

    func commit(store: TamioStore) {
        guard canImport else { return }
        let machinesBefore = store.machineGroup.machines
        let identitiesBefore = store.identityGroup.identities
        let candidatesBefore = candidates
        let selections = selected.map { candidate in
            let choice = choices[candidate.id] ?? SSHConfigImportChoice()
            let credential: OpenSSHCredentialChoice = if choice.credential.hasPrefix("file:") {
                .importFile(String(choice.credential.dropFirst(5)), passphrase: choice.passphrase)
            } else if choice.credential == "agent", let socket = candidate.agentSocket {
                .agent(socket: socket, publicKey: candidate.agentPublicKey)
            } else if let id = UUID(uuidString: choice.credential) {
                .existing(id)
            } else {
                .none
            }
            return OpenSSHImportSelection(
                alias: candidate.id,
                credential: credential,
                replaceExisting: choice.replace,
                acknowledgeWarnings: choice.reviewed
            )
        }
        busy = true
        operation = Task {
            do {
                let worker = Task.detached {
                    try OpenSSHImportPlanner.prepare(
                        candidates: candidatesBefore,
                        selections: selections,
                        machines: machinesBefore,
                        identities: identitiesBefore
                    )
                }
                let batch = try await withTaskCancellationHandler {
                    try await worker.value
                } onCancel: { worker.cancel() }
                try Task.checkCancellation()
                guard store.machineGroup.machines == machinesBefore,
                      store.identityGroup.identities == identitiesBefore,
                      TamioStore.savesChanges
                else {
                    error = String(localized: "Saved servers or identities changed. Preview again before importing.")
                    busy = false
                    return
                }
                var identities = store.identityGroup
                var machines = store.machineGroup
                identities.items = batch.identities
                machines.items = batch.machines
                store.identityGroup = identities
                store.machineGroup = machines
                summary = String(localized: "Created \(batch.created) servers and updated \(batch.updated) servers.")
                choices = [:]
                candidates = []
                error = nil
                busy = false
            } catch is CancellationError {
            } catch {
                self.error = error.localizedDescription
                busy = false
            }
        }
    }
}

private struct SSHConfigImportChoice {
    var selected = false
    var credential = "none"
    var passphrase = ""
    var importKey = false
    var replace = false
    var reviewed = false
}

@MainActor
final class SSHConfigImportVC: NSViewController, NSTextFieldDelegate {
    var onClose: () -> Void
    private let store = TamioStore.shared
    private let model = SSHConfigImportModel()
    private var cancellables = Set<AnyCancellable>()
    private var expandedOptions = Set<String>()
    private var presentedTrust = false

    private let spinner = NSProgressIndicator()
    private let scrollView = NSScrollView()
    private let contentStack = NSStackView()
    private let sourceField = NSTextField()
    private let useDefaultBtn = RXNativeButton(title: String(localized: "Use ~/.ssh/config"), style: .secondary, size: .small)
    private let chooseBtn = RXNativeButton(title: String(localized: "Choose another config file…"), style: .secondary, size: .small)
    private let previewBtn = RXNativeButton(title: String(localized: "Preview"), style: .tonal, size: .small)
    private let dynamicStack = NSStackView()
    private let footerHint = NSTextField(labelWithString: String(localized: "No changes until confirmed"))
    private let cancelBtn = RXNativeButton(title: String(localized: "Cancel"), style: .secondary)
    private let importBtn = RXNativeButton(title: String(localized: "Import Selected"), style: .primary)

    init(onClose: @escaping () -> Void) {
        self.onClose = onClose
        super.init(nibName: nil, bundle: nil)
        preferredContentSize = NSSize(width: 780, height: 680)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    override func loadView() {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 780, height: 680))
        root.wantsLayer = true
        root.layer?.backgroundColor = RXNativeColor.surface.cgColor
        view = root
        setupUI()
        bind()
        refresh()
    }

    override func viewDidDisappear() {
        super.viewDidDisappear()
        model.cancel()
    }

    private func setupUI() {
        let title = NSTextField(labelWithString: String(localized: "Import from SSH Config"))
        title.font = RXNativeFont.sheetTitle
        title.textColor = RXNativeColor.ink

        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false

        let header = NSStackView(views: [title, NSView(), spinner])
        header.orientation = .horizontal
        header.alignment = .centerY
        header.translatesAutoresizingMaskIntoConstraints = false

        let topLine = RXNativeHairlineView()
        topLine.translatesAutoresizingMaskIntoConstraints = false

        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        scrollView.drawsBackground = false
        scrollView.translatesAutoresizingMaskIntoConstraints = false

        let doc = SSHConfigFlippedView()
        doc.translatesAutoresizingMaskIntoConstraints = false

        contentStack.orientation = .vertical
        contentStack.alignment = .leading
        contentStack.spacing = RX.Space.s4
        contentStack.translatesAutoresizingMaskIntoConstraints = false

        let intro = NSTextField(wrappingLabelWithString: String(localized: "Discover existing OpenSSH hosts and choose what to import."))
        intro.font = RXNativeFont.body
        intro.textColor = RXNativeColor.ink

        sourceField.placeholderString = "~/.ssh/config"
        sourceField.stringValue = model.source
        sourceField.font = RXNativeFont.mono
        sourceField.delegate = self
        sourceField.target = self
        sourceField.action = #selector(previewTapped)

        useDefaultBtn.target = self; useDefaultBtn.action = #selector(useDefaultTapped)
        chooseBtn.target = self; chooseBtn.action = #selector(chooseSource)
        previewBtn.target = self; previewBtn.action = #selector(previewTapped)

        let srcButtons = NSStackView(views: [useDefaultBtn, chooseBtn, previewBtn, NSView()])
        srcButtons.orientation = .horizontal
        srcButtons.spacing = RX.Space.s2

        let srcStack = NSStackView(views: [intro, sourceField, srcButtons])
        srcStack.orientation = .vertical
        srcStack.alignment = .leading
        srcStack.spacing = RX.Space.s2

        dynamicStack.orientation = .vertical
        dynamicStack.alignment = .leading
        dynamicStack.spacing = RX.Space.s3

        contentStack.addArrangedSubview(srcStack)
        contentStack.addArrangedSubview(dynamicStack)
        doc.addSubview(contentStack)
        scrollView.documentView = doc

        let bottomLine = RXNativeHairlineView()
        bottomLine.translatesAutoresizingMaskIntoConstraints = false

        footerHint.font = RXNativeFont.help
        footerHint.textColor = RXNativeColor.inkSecondary

        cancelBtn.keyEquivalent = "\u{1b}"
        cancelBtn.target = self
        cancelBtn.action = #selector(cancelTapped)

        importBtn.target = self
        importBtn.action = #selector(importTapped)

        let footer = NSStackView(views: [footerHint, NSView(), cancelBtn, importBtn])
        footer.orientation = .horizontal
        footer.alignment = .centerY
        footer.spacing = RX.Space.s2
        footer.translatesAutoresizingMaskIntoConstraints = false

        view.addSubview(header)
        view.addSubview(topLine)
        view.addSubview(scrollView)
        view.addSubview(bottomLine)
        view.addSubview(footer)

        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: view.topAnchor, constant: RX.Space.s4),
            header.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: RX.Space.s5),
            header.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -RX.Space.s5),

            topLine.topAnchor.constraint(equalTo: header.bottomAnchor, constant: RX.Space.s4),
            topLine.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            topLine.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            topLine.heightAnchor.constraint(equalToConstant: 1),

            scrollView.topAnchor.constraint(equalTo: topLine.bottomAnchor),
            scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: bottomLine.topAnchor),

            doc.topAnchor.constraint(equalTo: scrollView.contentView.topAnchor),
            doc.leadingAnchor.constraint(equalTo: scrollView.contentView.leadingAnchor),
            doc.trailingAnchor.constraint(equalTo: scrollView.contentView.trailingAnchor),
            doc.widthAnchor.constraint(equalTo: scrollView.widthAnchor),

            contentStack.topAnchor.constraint(equalTo: doc.topAnchor, constant: RX.Space.s5),
            contentStack.leadingAnchor.constraint(equalTo: doc.leadingAnchor, constant: RX.Space.s5),
            contentStack.trailingAnchor.constraint(equalTo: doc.trailingAnchor, constant: -RX.Space.s5),
            contentStack.bottomAnchor.constraint(equalTo: doc.bottomAnchor, constant: -RX.Space.s5),

            srcStack.widthAnchor.constraint(equalTo: contentStack.widthAnchor),
            sourceField.widthAnchor.constraint(equalTo: srcStack.widthAnchor),
            dynamicStack.widthAnchor.constraint(equalTo: contentStack.widthAnchor),

            bottomLine.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            bottomLine.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            bottomLine.bottomAnchor.constraint(equalTo: footer.topAnchor, constant: -RX.Space.s4),
            bottomLine.heightAnchor.constraint(equalToConstant: 1),

            footer.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: RX.Space.s5),
            footer.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -RX.Space.s5),
            footer.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -RX.Space.s4),
        ])
    }

    private func bind() {
        model.objectWillChange
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                DispatchQueue.main.async { self?.refresh() }
            }
            .store(in: &cancellables)
    }

    private func refresh() {
        if model.busy { spinner.startAnimation(nil) } else { spinner.stopAnimation(nil) }
        sourceField.isEnabled = !model.busy
        useDefaultBtn.isEnabled = !model.busy
        chooseBtn.isEnabled = !model.busy
        previewBtn.isEnabled = !model.busy

        footerHint.isHidden = model.summary != nil
        cancelBtn.title = model.summary == nil ? String(localized: "Cancel") : String(localized: "Done")
        importBtn.isHidden = model.summary != nil
        importBtn.isEnabled = model.canImport

        if model.asksForTrust, !presentedTrust {
            presentedTrust = true
            presentTrustAlert()
        } else if !model.asksForTrust {
            presentedTrust = false
        }

        for v in dynamicStack.arrangedSubviews {
            dynamicStack.removeArrangedSubview(v)
            v.removeFromSuperview()
        }

        if !TamioStore.savesChanges {
            let warn = makeWrappingLabel(String(localized: "Import is unavailable while Tamio’s encryption key is locked. Unlock the keychain and reopen Tamio."), font: RXNativeFont.body, color: RXNativeColor.danger)
            dynamicStack.addArrangedSubview(warn)
        }
        if let error = model.error {
            let errLbl = makeWrappingLabel(error, font: RXNativeFont.body, color: RXNativeColor.danger)
            errLbl.isSelectable = true
            dynamicStack.addArrangedSubview(errLbl)
        }
        if let summary = model.summary {
            let ok = makeWrappingLabel("✓ \(summary)", font: RXNativeFont.sectionTitle, color: RXNativeColor.success)
            dynamicStack.addArrangedSubview(ok)
            return
        }

        let safety = makeWrappingLabel(
            [
                String(localized: "The original configuration is never modified. This is a one-time import, not background synchronization."),
                String(localized: "OpenSSH known_hosts is not imported. Tamio keeps its own host-key verification and records a key on first connection; insecure OpenSSH trust settings are not copied."),
                String(localized: "Private keys are copied only when you explicitly choose Import this private key. If Identities iCloud Sync is enabled, imported keys join Tamio’s end-to-end encrypted sync."),
            ].joined(separator: "\n"),
            font: RXNativeFont.help,
            color: RXNativeColor.inkSecondary
        )
        dynamicStack.addArrangedSubview(safety)

        if let scan = model.scan {
            for warning in scan.warnings {
                dynamicStack.addArrangedSubview(makeWrappingLabel(warning, font: RXNativeFont.help, color: RXNativeColor.inkSecondary))
            }
            if scan.requiresTrust, model.candidates.isEmpty, !model.busy {
                dynamicStack.addArrangedSubview(RXNativeSettingsStack.makeButton(String(localized: "Review configuration trust…"), target: self, action: #selector(reviewTrustTapped)))
            }
        }

        if !model.candidates.isEmpty {
            let bar = NSStackView()
            bar.orientation = .horizontal
            bar.alignment = .centerY
            bar.spacing = RX.Space.s2
            bar.addArrangedSubview(NSTextField(labelWithString: String(localized: "\(model.candidates.count) hosts found · \(model.selected.count) selected")))
            bar.addArrangedSubview(NSView())
            bar.addArrangedSubview(RXNativeSettingsStack.makeButton(String(localized: "Select importable hosts"), small: true, target: self, action: #selector(selectImportable)))
            bar.addArrangedSubview(RXNativeSettingsStack.makeButton(String(localized: "Deselect all"), small: true, target: self, action: #selector(deselectAll)))
            dynamicStack.addArrangedSubview(bar)
            bar.widthAnchor.constraint(equalTo: dynamicStack.widthAnchor).isActive = true

            for (idx, candidate) in model.candidates.enumerated() {
                let card = buildCandidateCard(candidate, index: idx)
                dynamicStack.addArrangedSubview(card)
                card.widthAnchor.constraint(equalTo: dynamicStack.widthAnchor).isActive = true
            }
        } else if model.scan != nil, !model.busy, !model.asksForTrust, model.error == nil, model.scan?.requiresTrust == false {
            dynamicStack.addArrangedSubview(makeWrappingLabel(String(localized: "No concrete Host aliases found. Wildcard-only blocks provide defaults, not servers."), font: RXNativeFont.body, color: RXNativeColor.inkSecondary))
        }
    }

    private func buildCandidateCard(_ candidate: OpenSSHImportCandidate, index: Int) -> NSView {
        let choice = model.choices[candidate.id] ?? SSHConfigImportChoice()
        let card = RXNativeCardView()
        card.cornerRadius = 12

        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = RX.Space.s2
        stack.translatesAutoresizingMaskIntoConstraints = false

        let check = NSButton(checkboxWithTitle: candidate.id, target: self, action: #selector(toggleCandidate(_:)))
        check.font = RXNativeFont.sectionTitle
        check.state = choice.selected ? .on : .off
        check.isEnabled = candidate.canImport && !model.busy
        check.tag = index

        let statusText: String = switch candidate.status {
        case .ready: String(localized: "Ready")
        case .needsCredentials: choice.credential == "none" ? String(localized: "Needs credentials") : String(localized: "Needs review")
        case .needsReview: String(localized: "Needs review")
        case .alreadyExists: String(localized: "Already exists")
        case .unsupported: String(localized: "Unsupported")
        }
        let statusLbl = NSTextField(labelWithString: statusText)
        statusLbl.font = RXNativeFont.help
        statusLbl.textColor = RXNativeColor.inkSecondary

        let head = NSStackView(views: [check, NSView(), statusLbl])
        head.orientation = .horizontal
        head.alignment = .centerY
        stack.addArrangedSubview(head)
        head.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        let addr = makeWrappingLabel("\(candidate.machine.username)@\(candidate.machine.remoteAddress):\(candidate.machine.remotePort)", font: RXNativeFont.mono, color: RXNativeColor.ink)
        addr.isSelectable = true
        stack.addArrangedSubview(addr)

        let loc = makeWrappingLabel("\(candidate.host.candidate.source.path):\(candidate.host.candidate.source.line)", font: RXNativeFont.caption, color: RXNativeColor.inkSecondary)
        loc.isSelectable = true
        stack.addArrangedSubview(loc)

        for diag in candidate.diagnostics {
            stack.addArrangedSubview(makeWrappingLabel(diag, font: RXNativeFont.help, color: RXNativeColor.inkSecondary))
        }

        if choice.selected {
            let identities = store.identityGroup.identities.filter {
                $0.hasCredentials && (!$0.isPrivate || $0.id.uuidString == candidate.existing?.associatedIdentity)
            }
            var credValues: [String] = ["none"]
            let popup = NSPopUpButton(frame: .zero, pullsDown: false)
            popup.tag = index
            popup.addItem(withTitle: String(localized: "Configure credentials later"))
            if let socket = candidate.agentSocket {
                let name = socket.isEmpty ? "SSH_AUTH_SOCK" : (socket == RDIdentity.onePasswordAgentSocket ? "1Password" : socket)
                popup.addItem(withTitle: String(localized: "Use the SSH agent this host names (\(name))"))
                credValues.append("agent")
            }
            for id in identities {
                popup.addItem(withTitle: id.displayName)
                credValues.append(id.id.uuidString)
            }
            for path in candidate.identityFiles {
                popup.addItem(withTitle: String(localized: "Import key: \(path)"))
                credValues.append("file:" + path)
            }
            if let sel = credValues.firstIndex(of: choice.credential) {
                popup.selectItem(at: sel)
            }
            popup.target = self
            popup.action = #selector(changeCredential(_:))
            popup.identifier = NSUserInterfaceItemIdentifier(credValues.joined(separator: "\u{1f}"))
            stack.addArrangedSubview(popup)

            if choice.credential.hasPrefix("file:") {
                let keyPath = String(choice.credential.dropFirst(5))
                let pathLbl = makeWrappingLabel(keyPath, font: RXNativeFont.mono, color: RXNativeColor.inkSecondary)
                pathLbl.isSelectable = true
                stack.addArrangedSubview(pathLbl)

                let importKeyCheck = NSButton(checkboxWithTitle: String(localized: "Import this private key into Tamio"), target: self, action: #selector(toggleImportKey(_:)))
                importKeyCheck.state = choice.importKey ? .on : .off
                importKeyCheck.tag = index
                stack.addArrangedSubview(importKeyCheck)

                let pwField = NSSecureTextField()
                pwField.placeholderString = String(localized: "Key passphrase (only if encrypted)")
                pwField.stringValue = choice.passphrase
                pwField.tag = index
                pwField.delegate = self
                pwField.translatesAutoresizingMaskIntoConstraints = false
                pwField.widthAnchor.constraint(lessThanOrEqualToConstant: 360).isActive = true
                stack.addArrangedSubview(pwField)
            }

            if let existing = candidate.existing {
                stack.addArrangedSubview(makeWrappingLabel(String(localized: "Existing: \(existing.name) — \(existing.username)@\(existing.remoteAddress):\(existing.remotePort)"), font: RXNativeFont.help, color: RXNativeColor.inkSecondary))
                let replaceCheck = NSButton(checkboxWithTitle: String(localized: "Replace this existing server’s connection settings"), target: self, action: #selector(toggleReplace(_:)))
                replaceCheck.state = choice.replace ? .on : .off
                replaceCheck.tag = index
                stack.addArrangedSubview(replaceCheck)
            }

            let reviewedCheck = NSButton(checkboxWithTitle: String(localized: "I reviewed the warnings and credential choice"), target: self, action: #selector(toggleReviewed(_:)))
            reviewedCheck.state = choice.reviewed ? .on : .off
            reviewedCheck.tag = index
            stack.addArrangedSubview(reviewedCheck)
        }

        let isExpanded = expandedOptions.contains(candidate.id)
        let toggleOptBtn = NSButton(title: (isExpanded ? "▾ " : "▸ ") + String(localized: "Effective OpenSSH settings"), target: self, action: #selector(toggleOptions(_:)))
        toggleOptBtn.isBordered = false
        toggleOptBtn.font = RXNativeFont.caption
        toggleOptBtn.contentTintColor = RXNativeColor.accent
        toggleOptBtn.tag = index
        stack.addArrangedSubview(toggleOptBtn)

        if isExpanded {
            let lines = candidate.host.options.keys.sorted().map { key in
                "\(key) \((candidate.host.options[key] ?? []).joined(separator: "\n"))"
            }.joined(separator: "\n")
            let optsLbl = makeWrappingLabel(lines, font: RXNativeFont.mono, color: RXNativeColor.inkSecondary)
            optsLbl.isSelectable = true
            stack.addArrangedSubview(optsLbl)
        }

        card.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: card.topAnchor, constant: RX.Space.s4),
            stack.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: RX.Space.s4),
            stack.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -RX.Space.s4),
            stack.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -RX.Space.s4),
        ])
        return card
    }

    private func makeWrappingLabel(_ text: String, font: NSFont, color: NSColor) -> NSTextField {
        let lbl = NSTextField(wrappingLabelWithString: text)
        lbl.font = font
        lbl.textColor = color
        lbl.maximumNumberOfLines = 0
        lbl.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return lbl
    }

    private func presentTrustAlert() {
        let alert = NSAlert()
        alert.messageText = String(localized: "Trust this SSH configuration?")
        alert.informativeText = String(localized: "OpenSSH may execute local commands from Match exec or read files that could not be inspected. Continue only if you trust this configuration and every included file. No SSH connection is opened during resolution.")
        alert.addButton(withTitle: String(localized: "Trust and Resolve"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        if alert.runModal() == .alertFirstButtonReturn {
            model.asksForTrust = false
            model.trust(store: store)
        } else {
            model.asksForTrust = false
        }
    }

    func controlTextDidChange(_ obj: Notification) {
        if let field = obj.object as? NSSecureTextField {
            let idx = field.tag
            guard idx >= 0, idx < model.candidates.count else { return }
            model.choices[model.candidates[idx].id]?.passphrase = field.stringValue
        } else if let field = obj.object as? NSTextField, field === sourceField {
            model.source = field.stringValue
            model.scan = nil
            model.candidates = []
            model.choices = [:]
            model.summary = nil
            model.error = nil
            refresh()
        }
    }

    @objc private func useDefaultTapped() {
        model.source = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".ssh/config").path
        sourceField.stringValue = model.source
        model.load(store: store)
    }

    @objc private func chooseSource() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.showsHiddenFiles = true
        panel.message = String(localized: "Choose an OpenSSH configuration file")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        model.source = url.path
        sourceField.stringValue = model.source
        model.load(store: store)
    }

    @objc private func previewTapped() { model.load(store: store) }
    @objc private func reviewTrustTapped() { model.asksForTrust = true }
    @objc private func cancelTapped() { model.cancel(); onClose() }
    @objc private func importTapped() { model.commit(store: store) }

    @objc private func selectImportable() {
        for candidate in model.candidates where candidate.canImport && candidate.existing == nil {
            model.choices[candidate.id]?.selected = true
        }
        refresh()
    }

    @objc private func deselectAll() {
        for id in model.choices.keys { model.choices[id]?.selected = false }
        refresh()
    }

    @objc private func toggleCandidate(_ sender: NSButton) {
        let idx = sender.tag
        guard idx >= 0, idx < model.candidates.count else { return }
        model.choices[model.candidates[idx].id]?.selected = sender.state == .on
    }

    @objc private func changeCredential(_ sender: NSPopUpButton) {
        let idx = sender.tag
        guard idx >= 0, idx < model.candidates.count,
              let values = sender.identifier?.rawValue.components(separatedBy: "\u{1f}"),
              sender.indexOfSelectedItem >= 0, sender.indexOfSelectedItem < values.count
        else { return }
        let id = model.candidates[idx].id
        model.choices[id]?.credential = values[sender.indexOfSelectedItem]
        model.choices[id]?.importKey = false
        model.choices[id]?.passphrase = ""
        model.choices[id]?.reviewed = false
    }

    @objc private func toggleImportKey(_ sender: NSButton) {
        guard sender.tag >= 0, sender.tag < model.candidates.count else { return }
        model.choices[model.candidates[sender.tag].id]?.importKey = sender.state == .on
    }

    @objc private func toggleReplace(_ sender: NSButton) {
        guard sender.tag >= 0, sender.tag < model.candidates.count else { return }
        model.choices[model.candidates[sender.tag].id]?.replace = sender.state == .on
    }

    @objc private func toggleReviewed(_ sender: NSButton) {
        guard sender.tag >= 0, sender.tag < model.candidates.count else { return }
        model.choices[model.candidates[sender.tag].id]?.reviewed = sender.state == .on
    }

    @objc private func toggleOptions(_ sender: NSButton) {
        guard sender.tag >= 0, sender.tag < model.candidates.count else { return }
        let id = model.candidates[sender.tag].id
        if expandedOptions.contains(id) { expandedOptions.remove(id) } else { expandedOptions.insert(id) }
        refresh()
    }
}

private final class SSHConfigFlippedView: NSView {
    override var isFlipped: Bool { true }
}
