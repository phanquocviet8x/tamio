//
//  RemoteFileEditorView.swift
//  TamioMobile
//
//  Edits a text file on the server with pure UIKit chrome (navigation bar,
//  toolbar, `UIKeyCommand` ⌘S / ⌘W, native alerts, status bar, loading &
//  error states) wrapping TamioEditor's Runestone `CodeEditor`.
//

import SwiftUI
import TamioDesign
import TamioEditor
import TamioModule
import UIKit

@MainActor
final class RemoteFileEditorViewController: UIViewController, UIAdaptivePresentationControllerDelegate {
    private enum Phase: Equatable {
        case loading
        case editing
        case failed(String)
    }

    private let transferContext: FileTransferContext
    private let remotePath: String
    private let onDismiss: () -> Void

    private var phase = Phase.loading
    private var text = ""
    private var savedText = ""
    private var loadedDocument: RemoteTextDocument?
    private var language = EditorLanguage.plain
    private var caret = EditorCaret(line: 1, column: 1)
    private var wrapsLines = false
    private var saving = false

    private let statusBar = UIView()
    private let languageButton = UIButton(type: .system)
    private let caretLabel = UILabel()
    private let editedLabel = UILabel()
    private let loadingView = UIStackView()
    private let editorView = CodeEditorUIView()

    private var name: String { (remotePath as NSString).lastPathComponent }
    private var isEdited: Bool { phase == .editing && text != savedText }

    init(transferContext: FileTransferContext, remotePath: String, onDismiss: @escaping () -> Void) {
        self.transferContext = transferContext
        self.remotePath = remotePath
        self.onDismiss = onDismiss
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    override var keyCommands: [UIKeyCommand]? {
        [
            UIKeyCommand(input: "s", modifierFlags: .command, action: #selector(saveKeyPressed)),
            UIKeyCommand(input: "w", modifierFlags: .command, action: #selector(closeTapped)),
        ]
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = name
        view.backgroundColor = .systemBackground
        navigationController?.presentationController?.delegate = self
        setupChrome()
        syncToolbar()
        renderPhase()
        Task { await load() }
    }

    private func setupChrome() {
        let spinner = UIActivityIndicatorView(style: .medium)
        spinner.startAnimating()
        let lbl = UILabel()
        lbl.text = String(localized: "Opening \(name)…")
        lbl.font = .preferredFont(forTextStyle: .subheadline)
        lbl.textColor = .secondaryLabel
        loadingView.axis = .vertical
        loadingView.alignment = .center
        loadingView.spacing = 10
        loadingView.addArrangedSubview(spinner)
        loadingView.addArrangedSubview(lbl)
        loadingView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(loadingView)

        statusBar.backgroundColor = .secondarySystemBackground
        statusBar.translatesAutoresizingMaskIntoConstraints = false
        let hairline = UIView()
        hairline.backgroundColor = .separator.withAlphaComponent(0.5)
        hairline.translatesAutoresizingMaskIntoConstraints = false
        statusBar.addSubview(hairline)

        var btnCfg = UIButton.Configuration.plain()
        btnCfg.contentInsets = .zero
        btnCfg.baseForegroundColor = RXNativeColor.inkSecondary
        btnCfg.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var out = incoming
            out.font = .systemFont(ofSize: 12, weight: .medium)
            return out
        }
        languageButton.configuration = btnCfg
        languageButton.showsMenuAsPrimaryAction = true

        caretLabel.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        caretLabel.textColor = RXNativeColor.inkSecondary

        editedLabel.text = String(localized: "Edited")
        editedLabel.font = .systemFont(ofSize: 12, weight: .medium)
        editedLabel.textColor = RXNativeColor.warning
        editedLabel.isHidden = true

        let row = UIStackView(arrangedSubviews: [languageButton, caretLabel, UIView(), editedLabel])
        row.axis = .horizontal
        row.alignment = .center
        row.spacing = RX.Space.s3
        row.translatesAutoresizingMaskIntoConstraints = false
        statusBar.addSubview(row)
        view.addSubview(statusBar)

        editorView.translatesAutoresizingMaskIntoConstraints = false
        editorView.isHidden = true
        editorView.onTextChange = { [weak self] next in
            guard let self else { return }
            self.text = next
            self.syncStatusBar()
            self.syncToolbar()
        }
        editorView.onCaretChange = { [weak self] next in
            self?.caret = next
            self?.syncStatusBar()
        }
        view.insertSubview(editorView, belowSubview: statusBar)

        NSLayoutConstraint.activate([
            loadingView.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            loadingView.centerYAnchor.constraint(equalTo: view.centerYAnchor),

            editorView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            editorView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            editorView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            editorView.bottomAnchor.constraint(equalTo: statusBar.topAnchor),

            statusBar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            statusBar.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            statusBar.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            hairline.leadingAnchor.constraint(equalTo: statusBar.leadingAnchor),
            hairline.trailingAnchor.constraint(equalTo: statusBar.trailingAnchor),
            hairline.topAnchor.constraint(equalTo: statusBar.topAnchor),
            hairline.heightAnchor.constraint(equalToConstant: 0.5),

            row.leadingAnchor.constraint(equalTo: statusBar.leadingAnchor, constant: RX.Space.s4),
            row.trailingAnchor.constraint(equalTo: statusBar.trailingAnchor, constant: -RX.Space.s4),
            row.topAnchor.constraint(equalTo: statusBar.topAnchor),
            row.heightAnchor.constraint(equalToConstant: 30),
            row.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),
        ])
    }

    private func syncToolbar() {
        navigationItem.leftBarButtonItem = UIBarButtonItem(
            title: String(localized: "Close"),
            style: .plain,
            target: self,
            action: #selector(closeTapped)
        )

        let wrapItem = UIBarButtonItem(
            image: UIImage(systemName: "text.word.spacing"),
            style: wrapsLines ? .done : .plain,
            target: self,
            action: #selector(toggleWrap)
        )
        wrapItem.isEnabled = phase == .editing
        wrapItem.accessibilityLabel = String(localized: "Wrap Lines")

        let saveItem: UIBarButtonItem
        if saving {
            let spin = UIActivityIndicatorView(style: .medium)
            spin.startAnimating()
            saveItem = UIBarButtonItem(customView: spin)
        } else {
            saveItem = UIBarButtonItem(
                title: String(localized: "Save"),
                style: .done,
                target: self,
                action: #selector(saveKeyPressed)
            )
            saveItem.isEnabled = isEdited
        }
        navigationItem.rightBarButtonItems = [saveItem, wrapItem]
        isModalInPresentation = isEdited
    }

    private func syncStatusBar() {
        var cfg = languageButton.configuration ?? .plain()
        cfg.title = language.title
        languageButton.configuration = cfg
        languageButton.menu = UIMenu(children: EditorLanguage.allCases.map { lang in
            UIAction(title: lang.title, state: lang == language ? .on : .off) { [weak self] _ in
                self?.language = lang
                self?.editorView.language = lang
                self?.syncStatusBar()
            }
        })
        caretLabel.text = String(localized: "Ln \(caret.line), Col \(caret.column)")
        editedLabel.isHidden = !isEdited
    }

    private func renderPhase() {
        switch phase {
        case .loading:
            contentUnavailableConfiguration = nil
            loadingView.isHidden = false
            statusBar.isHidden = true
            editorView.isHidden = true
        case let .failed(message):
            loadingView.isHidden = true
            statusBar.isHidden = true
            editorView.isHidden = true
            var cfg = UIContentUnavailableConfiguration.empty()
            cfg.image = UIImage(systemName: "doc.badge.ellipsis")
            cfg.text = String(localized: "Can't open \(name)")
            cfg.secondaryText = message
            var btn = UIButton.Configuration.rxProminentGlass()
            btn.title = String(localized: "Try Again")
            btn.cornerStyle = .capsule
            cfg.button = btn
            cfg.buttonProperties.primaryAction = UIAction { [weak self] _ in
                guard let self else { return }
                Task { await self.load() }
            }
            contentUnavailableConfiguration = cfg
        case .editing:
            contentUnavailableConfiguration = nil
            loadingView.isHidden = true
            statusBar.isHidden = false
            editorView.isHidden = false
            editorView.wrapsLines = wrapsLines
            if editorView.lastText != text {
                editorView.load(text: text, language: language)
            } else {
                editorView.language = language
            }
            syncStatusBar()
        }
        syncToolbar()
    }

    private func load() async {
        phase = .loading
        renderPhase()
        nonisolated(unsafe) let ctx = transferContext
        do {
            let document = try await ctx.readTextDocument(at: remotePath)
            loadedDocument = document
            text = document.text
            savedText = document.text
            let firstLine = document.text.prefix { $0 != "\n" }
            language = EditorLanguage.detect(fileName: name, firstLine: String(firstLine))
            phase = .editing
        } catch {
            phase = .failed(error.localizedDescription)
        }
        renderPhase()
    }

    @discardableResult
    private func save(force: Bool = false) async -> Bool {
        let snapshot = text
        let expected = loadedDocument
        saving = true
        syncToolbar()
        defer {
            saving = false
            syncToolbar()
        }
        nonisolated(unsafe) let ctx = transferContext
        do {
            let updated = try await ctx.writeTextDocument(snapshot, to: remotePath, expected: expected, force: force)
            loadedDocument = updated
            savedText = snapshot
            ctx.loadCurrentFileList()
            syncStatusBar()
            return true
        } catch RemoteTextFileError.remoteModified {
            let alert = UIAlertController(
                title: String(localized: "File Changed on Server"),
                message: String(localized: "\(name) was modified on the server after you opened it. Overwrite it with your changes, or reload the latest remote version?"),
                preferredStyle: .alert
            )
            alert.addAction(UIAlertAction(title: String(localized: "Overwrite Remote"), style: .destructive) { [weak self] _ in
                guard let self else { return }
                Task { await self.save(force: true) }
            })
            alert.addAction(UIAlertAction(title: String(localized: "Reload Remote"), style: .default) { [weak self] _ in
                guard let self else { return }
                Task { await self.load() }
            })
            alert.addAction(UIAlertAction(title: String(localized: "Cancel"), style: .cancel))
            present(alert, animated: true)
            return false
        } catch {
            let alert = UIAlertController(
                title: String(localized: "Couldn't Save"),
                message: error.localizedDescription,
                preferredStyle: .alert
            )
            alert.addAction(UIAlertAction(title: String(localized: "OK"), style: .cancel))
            present(alert, animated: true)
            return false
        }
    }

    private func confirmCloseDialog() {
        let sheet = UIAlertController(
            title: String(localized: "Save changes to \(name)?"),
            message: String(localized: "Your changes are lost if you don't save them."),
            preferredStyle: .actionSheet
        )
        sheet.addAction(UIAlertAction(title: String(localized: "Save"), style: .default) { [weak self] _ in
            guard let self else { return }
            Task {
                if await self.save() { self.onDismiss() }
            }
        })
        sheet.addAction(UIAlertAction(title: String(localized: "Don't Save"), style: .destructive) { [weak self] _ in
            self?.onDismiss()
        })
        sheet.addAction(UIAlertAction(title: String(localized: "Cancel"), style: .cancel))
        sheet.popoverPresentationController?.barButtonItem = navigationItem.leftBarButtonItem
        present(sheet, animated: true)
    }

    func presentationControllerDidAttemptToDismiss(_: UIPresentationController) {
        if isEdited { confirmCloseDialog() }
    }

    @objc private func closeTapped() {
        if isEdited { confirmCloseDialog() } else { onDismiss() }
    }

    @objc private func toggleWrap() {
        wrapsLines.toggle()
        editorView.wrapsLines = wrapsLines
        syncToolbar()
    }

    @objc private func saveKeyPressed() {
        guard isEdited, !saving else { return }
        Task { await save() }
    }
}

#if DEBUG
    struct EditorPreviewScreen: View {
        @State private var text = """
        #!/usr/bin/env bash
        # Rotate logs and restart the service.
        set -euo pipefail

        LOG_DIR="/var/log/web"
        KEEP=7

        rotate() {
            local file="$1"
            if [[ -s "$file" ]]; then
                mv "$file" "$file.$(date +%Y%m%d)"
            fi
        }

        for log in "$LOG_DIR"/*.log; do
            rotate "$log"
        done
        find "$LOG_DIR" -name '*.log.*' -mtime +"$KEEP" -delete
        systemctl restart web.service   # pick up new log handles
        """
        @State private var caret = EditorCaret(line: 1, column: 1)

        var body: some View {
            NavigationStack {
                CodeEditor(text: $text, language: .bash) { caret = $0 }
                    .navigationTitle("rotate-logs.sh")
                    .navigationBarTitleDisplayMode(.inline)
                    .safeAreaInset(edge: .bottom, spacing: 0) {
                        HStack {
                            Text("Shell")
                            Text("Ln \(caret.line), Col \(caret.column)").monospacedDigit()
                            Spacer()
                        }
                        .font(.system(size: 12))
                        .foregroundStyle(.rxInkSecondary)
                        .padding(.horizontal, RX.Space.s4)
                        .frame(height: 30)
                        .background(.bar)
                    }
            }
        }
    }
#endif
