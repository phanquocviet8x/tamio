//
//  MacBackupTransfer.swift
//  Tamio (macOS)
//
//  One-click AES-256-GCM encrypted or plain JSON Export & Import backup for
//  macOS, 100% file-format compatible with iOS TamioMobile `.tamiobackup.json`.
//  Pure AppKit settings UI reusing `RXNativeSettingsStack` plus native AppKit
//  sheets for passphrase unlock and import preview.
//

import AppKit
import Foundation
import SwiftUI
import TamioAssistant
import TamioDesign
import TamioModule
import UniformTypeIdentifiers

// Shared backup models & engine live in `TamioAssistant.TamioBackupEngine`.
typealias MacBackupOptions = TamioBackupOptions
typealias MacBackupImportMode = TamioBackupImportMode
typealias MacBackupPayload = TamioBackupPayload
typealias MacBackupEnvelope = TamioBackupEnvelope
typealias MacBackupPreview = TamioBackupPreview
typealias MacBackupInspectResult = TamioBackupInspectResult
typealias MacBackupError = TamioBackupError
typealias MacBackupManager = TamioBackupEngine

// MARK: - Settings UI Bridge

struct MacBackupTransferSettings: View {
    var body: some View {
        MacBackupTransferBridge()
    }
}

private struct MacBackupTransferBridge: NSViewControllerRepresentable {
    func makeNSViewController(context _: Context) -> MacBackupTransferVC {
        MacBackupTransferVC()
    }

    func updateNSViewController(_: MacBackupTransferVC, context _: Context) {}

    func sizeThatFits(_ proposal: ProposedViewSize, nsViewController vc: MacBackupTransferVC, context _: Context) -> CGSize? {
        let raw = proposal.width ?? 620
        guard raw.isFinite, raw > 0 else { return nil }
        let width = max(280, raw)
        return CGSize(width: width, height: vc.measuredHeight(forWidth: width))
    }
}

@MainActor
private final class MacBackupTransferVC: NSViewController, SettingsMeasurableController, NSTextFieldDelegate {
    private let stack = RXNativeSettingsStack()
    private var options = MacBackupOptions()
    private var encryptBackup = true
    private var passphrase = ""
    private var statusMessage: String?

    private weak var exportButton: NSButton?
    private weak var passphraseField: NSSecureTextField?
    private var passphraseRow: NSView?

    private var canExport: Bool {
        options.hasAnySelection
            && (!encryptBackup || passphrase.trimmingCharacters(in: .whitespacesAndNewlines).count >= 4)
    }

    override func loadView() {
        let root = NSView()
        root.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: root.topAnchor),
            stack.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: root.bottomAnchor),
        ])
        view = root
        refreshFromModel()
    }

    func refreshFromModel() {
        stack.clearRows()

        stack.appendDividedRow(RXNativeSettingsStack.makeRow(
            title: String(localized: "Servers & SSH credentials"),
            description: String(localized: "Saved hosts, SSH keys, passwords, and known_hosts entries."),
            control: RXNativeSettingsStack.makeSwitch(isOn: options.includeServersAndCredentials, target: self, action: #selector(toggleOption(_:)), tag: 0)
        ))

        stack.appendDividedRow(RXNativeSettingsStack.makeRow(
            title: String(localized: "Snippets & port forwards"),
            description: String(localized: "Command snippets and saved SSH port forwarding rules."),
            control: RXNativeSettingsStack.makeSwitch(isOn: options.includeSnippetsAndForwards, target: self, action: #selector(toggleOption(_:)), tag: 1)
        ))

        stack.appendDividedRow(RXNativeSettingsStack.makeRow(
            title: String(localized: "AI providers & API keys"),
            description: String(localized: "Configured remote AI endpoints, models, and Keychain API keys."),
            control: RXNativeSettingsStack.makeSwitch(isOn: options.includeAIProvidersAndKeys, target: self, action: #selector(toggleOption(_:)), tag: 2)
        ))

        stack.appendDividedRow(RXNativeSettingsStack.makeRow(
            title: String(localized: "Ops skills & AI preferences"),
            description: String(localized: "Custom SKILL.md runbooks, enabled states, memory, and context budget."),
            control: RXNativeSettingsStack.makeSwitch(isOn: options.includeSkillsAndPreferences, target: self, action: #selector(toggleOption(_:)), tag: 3)
        ))

        stack.appendDividedRow(RXNativeSettingsStack.makeRow(
            title: String(localized: "Encrypt backup with passphrase"),
            description: String(localized: "Exports an AES-256-GCM .tamiobackup.json compatible with Tamio on iPhone, iPad, and Mac."),
            control: RXNativeSettingsStack.makeSwitch(isOn: encryptBackup, target: self, action: #selector(toggleEncrypt(_:)))
        ))

        if encryptBackup {
            let field = NSSecureTextField()
            field.placeholderString = String(localized: "Passphrase")
            field.stringValue = passphrase
            field.delegate = self
            field.translatesAutoresizingMaskIntoConstraints = false
            field.widthAnchor.constraint(equalToConstant: 220).isActive = true
            passphraseField = field
            let row = RXNativeSettingsStack.makeRow(
                title: String(localized: "Passphrase"),
                description: String(localized: "Minimum 4 characters."),
                control: field
            )
            passphraseRow = row
            stack.appendDividedRow(row)
        } else {
            passphraseField = nil
            passphraseRow = nil
        }

        let exportBtn = RXNativeSettingsStack.makeButton(String(localized: "Export Backup…"), primary: true, target: self, action: #selector(exportBackup))
        exportBtn.isEnabled = canExport
        exportButton = exportBtn
        let importBtn = RXNativeSettingsStack.makeButton(String(localized: "Import Backup…"), target: self, action: #selector(importBackup))
        let buttons = NSStackView(views: [exportBtn, importBtn])
        buttons.orientation = .horizontal
        buttons.spacing = RX.Space.s2

        stack.appendDividedRow(RXNativeSettingsStack.makeRow(
            title: String(localized: "Transfer backup"),
            description: statusMessage ?? String(localized: "Export or import selected categories as a .tamiobackup.json file."),
            control: buttons
        ))
    }

    func measuredHeight(forWidth width: CGFloat) -> CGFloat {
        stack.rxMeasureFittingHeight(forWidth: width)
    }

    func controlTextDidChange(_ obj: Notification) {
        if let field = obj.object as? NSSecureTextField, field === passphraseField {
            passphrase = field.stringValue
            exportButton?.isEnabled = canExport
        }
    }

    @objc private func toggleOption(_ sender: NSSwitch) {
        let on = sender.state == .on
        switch sender.tag {
        case 0: options.includeServersAndCredentials = on
        case 1: options.includeSnippetsAndForwards = on
        case 2: options.includeAIProvidersAndKeys = on
        case 3: options.includeSkillsAndPreferences = on
        default: break
        }
        exportButton?.isEnabled = canExport
    }

    @objc private func toggleEncrypt(_ sender: NSSwitch) {
        encryptBackup = sender.state == .on
        refreshFromModel()
    }

    @objc private func exportBackup() {
        do {
            let data = try MacBackupManager.makeExportData(
                options: options,
                passphrase: encryptBackup ? passphrase : nil
            )
            let panel = NSSavePanel()
            panel.nameFieldStringValue = MacBackupManager.suggestedFilename()
            panel.allowedContentTypes = [.json]
            panel.canCreateDirectories = true
            guard panel.runModal() == .OK, let url = panel.url else { return }
            try data.write(to: url, options: .atomic)
            statusMessage = String(localized: "Backup exported to \(url.lastPathComponent).")
            refreshFromModel()
        } catch {
            Dialogs.presentError(with: error.localizedDescription)
        }
    }

    @objc private func importBackup() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json, .data, .item]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let data = try Data(contentsOf: url)
            switch try MacBackupManager.inspect(data: data) {
            case let .ready(preview):
                presentImportPreview(preview)
            case let .needsPassphrase(envelope):
                presentUnlockDialog(envelope: envelope)
            }
        } catch {
            Dialogs.presentError(with: error.localizedDescription)
        }
    }

    private func presentUnlockDialog(envelope: MacBackupEnvelope) {
        let alert = NSAlert()
        alert.messageText = String(localized: "Unlock Backup")
        alert.informativeText = String(localized: "Enter the passphrase used when exporting this backup.")
        let input = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 24))
        input.placeholderString = String(localized: "Passphrase")
        alert.accessoryView = input
        alert.addButton(withTitle: String(localized: "Unlock"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let pw = input.stringValue
        guard !pw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        do {
            let preview = try MacBackupManager.decrypt(envelope: envelope, passphrase: pw)
            presentImportPreview(preview)
        } catch {
            Dialogs.presentError(with: error.localizedDescription)
        }
    }

    private func presentImportPreview(_ preview: MacBackupPreview) {
        let alert = NSAlert()
        alert.messageText = String(localized: "Confirm Import")
        alert.informativeText = String(localized: "Backup exported \(preview.exportedAt.formatted(date: .abbreviated, time: .shortened))")

        let card = RXNativeCardView()
        card.cornerRadius = 10
        card.translatesAutoresizingMaskIntoConstraints = false
        let rowsStack = NSStackView()
        rowsStack.orientation = .vertical
        rowsStack.alignment = .leading
        rowsStack.spacing = 6
        rowsStack.translatesAutoresizingMaskIntoConstraints = false

        let items: [(String, Int)] = [
            (String(localized: "Servers"), preview.serverCount),
            (String(localized: "SSH Keys"), preview.sharedIdentityCount),
            (String(localized: "Snippets"), preview.snippetCount),
            (String(localized: "Port Forwards"), preview.portForwardCount),
            (String(localized: "AI Providers"), preview.aiProviderCount),
            (String(localized: "AI API Keys"), preview.aiKeyCount),
            (String(localized: "Custom Ops Skills"), preview.customSkillCount),
        ]
        for (title, count) in items {
            let row = NSStackView()
            row.orientation = .horizontal
            row.alignment = .centerY
            let left = NSTextField(labelWithString: title)
            left.font = RXNativeFont.body
            left.textColor = RXNativeColor.inkSecondary
            let right = NSTextField(labelWithString: "\(count)")
            right.font = NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .semibold)
            right.textColor = RXNativeColor.ink
            row.addArrangedSubview(left)
            row.addArrangedSubview(NSView())
            row.addArrangedSubview(right)
            rowsStack.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: rowsStack.widthAnchor).isActive = true
        }
        card.addSubview(rowsStack)

        var selectedMode: MacBackupImportMode = .merge
        let modeItems: [RXMailPickerItem] = [
            RXMailPickerItem(
                id: "merge",
                title: String(localized: "Merge (Keep Existing)"),
                systemImage: "arrow.triangle.merge",
                tint: .systemBlue,
                showsTitleWhenUnselected: true
            ),
            RXMailPickerItem(
                id: "replace",
                title: String(localized: "Replace All"),
                systemImage: "arrow.triangle.swap",
                tint: .systemOrange,
                showsTitleWhenUnselected: true
            ),
        ]
        let modePicker = RXMailCategoryPickerView(compact: true, scrollEnabled: false)
        modePicker.configure(items: modeItems, selectedID: "merge", animated: false)
        modePicker.onSelect = { id in
            selectedMode = id == "replace" ? .replace : .merge
            modePicker.configure(items: modeItems, selectedID: id, animated: true)
        }
        modePicker.translatesAutoresizingMaskIntoConstraints = false

        let containerWidth = max(360, ceil(modePicker.preferredSize.width) + 24)
        let container = NSView(frame: NSRect(x: 0, y: 0, width: containerWidth, height: 230))
        container.addSubview(card)
        container.addSubview(modePicker)

        NSLayoutConstraint.activate([
            card.topAnchor.constraint(equalTo: container.topAnchor, constant: 4),
            card.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            card.trailingAnchor.constraint(equalTo: container.trailingAnchor),

            rowsStack.topAnchor.constraint(equalTo: card.topAnchor, constant: 12),
            rowsStack.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 12),
            rowsStack.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -12),
            rowsStack.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -12),

            modePicker.topAnchor.constraint(equalTo: card.bottomAnchor, constant: 12),
            modePicker.centerXAnchor.constraint(equalTo: container.centerXAnchor),
            modePicker.bottomAnchor.constraint(lessThanOrEqualTo: container.bottomAnchor, constant: -4),
        ])
        container.layoutSubtreeIfNeeded()
        alert.accessoryView = container
        alert.addButton(withTitle: String(localized: "Import"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        guard alert.runModal() == .alertFirstButtonReturn else { return }

        let mode = selectedMode
        MacBackupManager.applyImport(preview.payload, mode: mode)
        statusMessage = String(localized: "Configuration imported.")
        refreshFromModel()
    }
}
