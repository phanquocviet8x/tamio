//
//  ThirdPartyImportSheet.swift
//  Tamio (macOS)
//
//  Pure AppKit importer for Xshell (.xsh), WindTerm (.sessions),
//  FinalShell (JSON), Termius (JSON), and generic CSV files.
//

import AppKit
import TamioDesign
import TamioModule

@MainActor
final class ThirdPartyImportVC: NSViewController, NSTableViewDataSource, NSTableViewDelegate {
    var onClose: () -> Void
    private let store = TamioStore.shared

    private var format: ThirdPartyImportFormat = .auto
    private var hosts: [ImportedHostRecord] = []
    private var selectedIDs: Set<UUID> = []
    private var warnings: [String] = []
    private var importedCount: Int?
    private var sourceSummary = ""

    private let formatPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let sourceLabel = NSTextField(labelWithString: "")
    private let warningsStack = NSStackView()
    private let statusBanner = NSView()
    private let statusLabel = NSTextField(wrappingLabelWithString: "")
    private let emptyStack = NSStackView()
    private let listControls = NSStackView()
    private let countLabel = NSTextField(labelWithString: "")
    private let scrollView = NSScrollView()
    private let tableView = NSTableView()
    private let importButton = RXNativeButton(title: "", style: .primary)

    private var selectedHosts: [ImportedHostRecord] {
        hosts.filter { selectedIDs.contains($0.id) }
    }

    init(onClose: @escaping () -> Void) {
        self.onClose = onClose
        super.init(nibName: nil, bundle: nil)
        preferredContentSize = NSSize(width: 620, height: 500)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    override func loadView() {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 620, height: 500))
        view = root
        setupUI()
        refresh()
    }

    private func setupUI() {
        let title = NSTextField(labelWithString: String(localized: "Import from Other Clients"))
        title.font = RXNativeFont.sheetTitle
        title.textColor = RXNativeColor.ink

        let closeIcon = NSButton(image: NSImage(systemSymbolName: "xmark", accessibilityDescription: String(localized: "Close")) ?? NSImage(), target: self, action: #selector(handleClose))
        closeIcon.isBordered = false
        closeIcon.contentTintColor = RXNativeColor.inkSecondary
        closeIcon.keyEquivalent = "\u{1b}"

        let header = NSStackView(views: [title, NSView(), closeIcon])
        header.orientation = .horizontal
        header.alignment = .centerY
        header.translatesAutoresizingMaskIntoConstraints = false

        let topLine = RXNativeHairlineView()
        topLine.translatesAutoresizingMaskIntoConstraints = false

        let formatLbl = NSTextField(labelWithString: String(localized: "Format"))
        formatLbl.font = RXNativeFont.body
        formatLbl.textColor = RXNativeColor.inkSecondary

        for item in ThirdPartyImportFormat.allCases {
            formatPopup.addItem(withTitle: item.localizedTitle)
        }
        formatPopup.target = self
        formatPopup.action = #selector(formatChanged(_:))
        formatPopup.translatesAutoresizingMaskIntoConstraints = false
        formatPopup.widthAnchor.constraint(equalToConstant: 200).isActive = true

        let pickBtn = RXNativeSettingsStack.makeButton(String(localized: "Choose Files or Folder…"), primary: true, target: self, action: #selector(pickFiles))

        sourceLabel.font = RXNativeFont.help
        sourceLabel.textColor = RXNativeColor.inkSecondary
        sourceLabel.lineBreakMode = .byTruncatingMiddle

        let controlsRow = NSStackView(views: [formatLbl, formatPopup, pickBtn, sourceLabel, NSView()])
        controlsRow.orientation = .horizontal
        controlsRow.alignment = .centerY
        controlsRow.spacing = RX.Space.s3

        warningsStack.orientation = .vertical
        warningsStack.alignment = .leading
        warningsStack.spacing = 4

        statusBanner.wantsLayer = true
        statusBanner.layer?.cornerRadius = 10
        statusBanner.layer?.backgroundColor = RXNativeColor.surfaceSunken.cgColor
        let okIcon = NSImageView(image: NSImage(systemSymbolName: "checkmark.circle.fill", accessibilityDescription: nil) ?? NSImage())
        okIcon.contentTintColor = RXNativeColor.success
        statusLabel.font = RXNativeFont.body
        statusLabel.textColor = RXNativeColor.ink
        let bannerRow = NSStackView(views: [okIcon, statusLabel])
        bannerRow.orientation = .horizontal
        bannerRow.alignment = .centerY
        bannerRow.spacing = 8
        bannerRow.translatesAutoresizingMaskIntoConstraints = false
        statusBanner.addSubview(bannerRow)
        NSLayoutConstraint.activate([
            bannerRow.topAnchor.constraint(equalTo: statusBanner.topAnchor, constant: RX.Space.s3),
            bannerRow.leadingAnchor.constraint(equalTo: statusBanner.leadingAnchor, constant: RX.Space.s3),
            bannerRow.trailingAnchor.constraint(equalTo: statusBanner.trailingAnchor, constant: -RX.Space.s3),
            bannerRow.bottomAnchor.constraint(equalTo: statusBanner.bottomAnchor, constant: -RX.Space.s3),
        ])

        emptyStack.orientation = .vertical
        emptyStack.alignment = .centerX
        emptyStack.spacing = RX.Space.s2
        let emptyIcon = NSImageView(image: NSImage(systemSymbolName: "square.and.arrow.down", accessibilityDescription: nil) ?? NSImage())
        emptyIcon.symbolConfiguration = .init(pointSize: 28, weight: .regular)
        emptyIcon.contentTintColor = RXNativeColor.inkTertiary
        let emptyTitle = NSTextField(labelWithString: String(localized: "Choose an export file"))
        emptyTitle.font = RXNativeFont.sectionTitle
        emptyTitle.textColor = RXNativeColor.ink
        let emptyMsg = NSTextField(wrappingLabelWithString: String(localized: "Supports Xshell (.xsh files or folders), WindTerm (.sessions), FinalShell (JSON), Termius (JSON), and CSV."))
        emptyMsg.font = RXNativeFont.help
        emptyMsg.textColor = RXNativeColor.inkSecondary
        emptyMsg.alignment = .center
        emptyMsg.preferredMaxLayoutWidth = 380
        emptyStack.addArrangedSubview(emptyIcon)
        emptyStack.addArrangedSubview(emptyTitle)
        emptyStack.addArrangedSubview(emptyMsg)

        countLabel.font = RXNativeFont.help
        countLabel.textColor = RXNativeColor.inkSecondary
        let selAll = RXNativeSettingsStack.makeButton(String(localized: "Select All"), small: true, target: self, action: #selector(selectAllHosts))
        let selNone = RXNativeSettingsStack.makeButton(String(localized: "Select None"), small: true, target: self, action: #selector(selectNone))
        listControls.orientation = .horizontal
        listControls.alignment = .centerY
        listControls.spacing = RX.Space.s2
        listControls.addArrangedSubview(countLabel)
        listControls.addArrangedSubview(NSView())
        listControls.addArrangedSubview(selAll)
        listControls.addArrangedSubview(selNone)

        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        scrollView.drawsBackground = false
        scrollView.translatesAutoresizingMaskIntoConstraints = false

        tableView.headerView = nil
        tableView.style = .plain
        tableView.backgroundColor = .clear
        tableView.selectionHighlightStyle = .none
        tableView.rowHeight = 52
        tableView.intercellSpacing = NSSize(width: 0, height: 6)
        tableView.gridStyleMask = []
        tableView.dataSource = self
        tableView.delegate = self
        let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("host"))
        col.resizingMask = .autoresizingMask
        tableView.addTableColumn(col)
        scrollView.documentView = tableView

        let bodyStack = NSStackView(views: [controlsRow, warningsStack, statusBanner, emptyStack, listControls, scrollView])
        bodyStack.orientation = .vertical
        bodyStack.alignment = .leading
        bodyStack.spacing = RX.Space.s3
        bodyStack.translatesAutoresizingMaskIntoConstraints = false

        let bottomLine = RXNativeHairlineView()
        bottomLine.translatesAutoresizingMaskIntoConstraints = false

        let closeBtn = RXNativeSettingsStack.makeButton(String(localized: "Close"), target: self, action: #selector(handleClose))
        importButton.target = self
        importButton.action = #selector(commitImport)

        let footer = NSStackView(views: [NSView(), closeBtn, importButton])
        footer.orientation = .horizontal
        footer.alignment = .centerY
        footer.spacing = RX.Space.s2
        footer.translatesAutoresizingMaskIntoConstraints = false

        view.addSubview(header)
        view.addSubview(topLine)
        view.addSubview(bodyStack)
        view.addSubview(bottomLine)
        view.addSubview(footer)

        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: view.topAnchor),
            header.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: RX.Space.s5),
            header.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -RX.Space.s5),
            header.heightAnchor.constraint(equalToConstant: 52),

            topLine.topAnchor.constraint(equalTo: header.bottomAnchor),
            topLine.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            topLine.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            topLine.heightAnchor.constraint(equalToConstant: 1),

            controlsRow.widthAnchor.constraint(equalTo: bodyStack.widthAnchor),
            warningsStack.widthAnchor.constraint(equalTo: bodyStack.widthAnchor),
            statusBanner.widthAnchor.constraint(equalTo: bodyStack.widthAnchor),
            emptyStack.widthAnchor.constraint(equalTo: bodyStack.widthAnchor),
            listControls.widthAnchor.constraint(equalTo: bodyStack.widthAnchor),
            scrollView.widthAnchor.constraint(equalTo: bodyStack.widthAnchor),
            emptyStack.heightAnchor.constraint(greaterThanOrEqualToConstant: 240),

            bodyStack.topAnchor.constraint(equalTo: topLine.bottomAnchor, constant: RX.Space.s5),
            bodyStack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: RX.Space.s5),
            bodyStack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -RX.Space.s5),
            bodyStack.bottomAnchor.constraint(equalTo: bottomLine.topAnchor, constant: -RX.Space.s4),

            bottomLine.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            bottomLine.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            bottomLine.bottomAnchor.constraint(equalTo: footer.topAnchor),
            bottomLine.heightAnchor.constraint(equalToConstant: 1),

            footer.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: RX.Space.s5),
            footer.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -RX.Space.s5),
            footer.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            footer.heightAnchor.constraint(equalToConstant: 54),
        ])
    }

    private func refresh() {
        sourceLabel.stringValue = sourceSummary
        for v in warningsStack.arrangedSubviews {
            warningsStack.removeArrangedSubview(v)
            v.removeFromSuperview()
        }
        warningsStack.isHidden = warnings.isEmpty
        for warning in warnings.prefix(5) {
            let lbl = NSTextField(wrappingLabelWithString: "⚠ \(warning)")
            lbl.font = RXNativeFont.help
            lbl.textColor = RXNativeColor.warning
            warningsStack.addArrangedSubview(lbl)
        }

        if let importedCount {
            statusLabel.stringValue = String(localized: "Imported \(importedCount) server(s). Assign keys or passwords in Edit Server when needed.")
            statusBanner.isHidden = false
            emptyStack.isHidden = true
            listControls.isHidden = true
            scrollView.isHidden = true
        } else if hosts.isEmpty {
            statusBanner.isHidden = true
            emptyStack.isHidden = false
            listControls.isHidden = true
            scrollView.isHidden = true
        } else {
            statusBanner.isHidden = true
            emptyStack.isHidden = true
            listControls.isHidden = false
            scrollView.isHidden = false
            countLabel.stringValue = String(localized: "\(selectedHosts.count) of \(hosts.count) selected")
            tableView.reloadData()
        }

        importButton.title = String(localized: "Import \(selectedHosts.count)")
        importButton.isEnabled = !selectedHosts.isEmpty
    }

    private func matchesExisting(_ item: ImportedHostRecord) -> Bool {
        store.machineGroup.machines.contains {
            $0.remoteAddress.caseInsensitiveCompare(item.address) == .orderedSame
                && (Int($0.remotePort) ?? 22) == item.port
                && $0.loginUsername(with: store.associatedIdentity(for: $0)) == item.username
        }
    }

    @objc private func formatChanged(_ sender: NSPopUpButton) {
        let idx = sender.indexOfSelectedItem
        guard idx >= 0, idx < ThirdPartyImportFormat.allCases.count else { return }
        format = ThirdPartyImportFormat.allCases[idx]
    }

    @objc private func pickFiles() {
        Mac.openPanel(
            message: String(localized: "Choose exported server files or a folder of .xsh sessions"),
            prompt: String(localized: "Open"),
            directory: nil,
            canChooseFiles: true,
            canChooseDirectories: true,
            allowsMultipleSelection: true,
            canCreateDirectories: false,
            showsHiddenFiles: true
        ) { [weak self] urls in
            guard let self, !urls.isEmpty else { return }
            let result = ThirdPartyHostImporter.parse(urls: urls, format: self.format)
            self.hosts = result.hosts
            self.warnings = result.warnings
            self.importedCount = nil
            self.sourceSummary = urls.count == 1 ? urls[0].lastPathComponent : String(localized: "\(urls.count) items")
            self.selectedIDs = Set(result.hosts.filter { !self.matchesExisting($0) }.map(\.id))
            self.refresh()
        }
    }

    @objc private func selectAllHosts() {
        selectedIDs = Set(hosts.map(\.id))
        refresh()
    }

    @objc private func selectNone() {
        selectedIDs = []
        refresh()
    }

    @objc private func commitImport() {
        var count = 0
        for item in selectedHosts {
            store.machineGroup.insert(item.toMachine())
            count += 1
        }
        importedCount = count
        hosts = []
        selectedIDs = []
        refresh()
    }

    @objc private func handleClose() { onClose() }

    @objc private func toggleRowCheckbox(_ sender: NSButton) {
        let row = sender.tag
        guard row >= 0, row < hosts.count else { return }
        let id = hosts[row].id
        if sender.state == .on { selectedIDs.insert(id) } else { selectedIDs.remove(id) }
        countLabel.stringValue = String(localized: "\(selectedHosts.count) of \(hosts.count) selected")
        importButton.title = String(localized: "Import \(selectedHosts.count)")
        importButton.isEnabled = !selectedHosts.isEmpty
    }

    func numberOfRows(in _: NSTableView) -> Int { hosts.count }

    func tableView(_ tableView: NSTableView, viewFor _: NSTableColumn?, row: Int) -> NSView? {
        guard row >= 0, row < hosts.count else { return nil }
        let item = hosts[row]
        let cellID = NSUserInterfaceItemIdentifier("thirdPartyHostCell")
        let cell = (tableView.makeView(withIdentifier: cellID, owner: self) as? ThirdPartyHostCell)
            ?? ThirdPartyHostCell(identifier: cellID)
        cell.configure(
            item: item,
            checked: selectedIDs.contains(item.id),
            exists: matchesExisting(item),
            tag: row,
            target: self,
            action: #selector(toggleRowCheckbox(_:))
        )
        return cell
    }
}

private final class ThirdPartyHostCell: NSTableCellView {
    private let checkbox = NSButton(checkboxWithTitle: "", target: nil, action: nil)
    private let nameLabel = NSTextField(labelWithString: "")
    private let metaLabel = NSTextField(labelWithString: "")
    private let tagsLabel = NSTextField(labelWithString: "")

    init(identifier: NSUserInterfaceItemIdentifier) {
        super.init(frame: .zero)
        self.identifier = identifier
        wantsLayer = true
        layer?.cornerRadius = 8
        layer?.backgroundColor = RXNativeColor.surfaceSunken.withAlphaComponent(0.65).cgColor

        nameLabel.font = RXNativeFont.bodyStrong
        nameLabel.textColor = RXNativeColor.ink

        tagsLabel.font = NSFont.systemFont(ofSize: 10.5, weight: .medium)
        tagsLabel.textColor = RXNativeColor.inkSecondary

        metaLabel.font = RXNativeFont.mono
        metaLabel.textColor = RXNativeColor.inkSecondary

        let titleRow = NSStackView(views: [nameLabel, tagsLabel])
        titleRow.orientation = .horizontal
        titleRow.spacing = 6

        let texts = NSStackView(views: [titleRow, metaLabel])
        texts.orientation = .vertical
        texts.alignment = .leading
        texts.spacing = 2

        let row = NSStackView(views: [checkbox, texts, NSView()])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 10
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            row.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    func configure(item: ImportedHostRecord, checked: Bool, exists: Bool, tag: Int, target: AnyObject, action: Selector) {
        checkbox.state = checked ? .on : .off
        checkbox.tag = tag
        checkbox.target = target
        checkbox.action = action
        nameLabel.stringValue = item.name
        var badges: [String] = []
        if !item.group.isEmpty { badges.append("[\(item.group)]") }
        if exists { badges.append(String(localized: "Already saved")) }
        tagsLabel.stringValue = badges.joined(separator: " ")
        metaLabel.stringValue = "\(item.username)@\(item.address):\(item.port)"
    }
}
