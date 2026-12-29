@preconcurrency import Runestone
import SwiftUI
import TreeSitterBashRunestone
import TreeSitterCPPRunestone
import TreeSitterCRunestone
import TreeSitterCSSRunestone
import TreeSitterGoRunestone
import TreeSitterHTMLRunestone
import TreeSitterJavaRunestone
import TreeSitterJavaScriptRunestone
import TreeSitterJSONRunestone
import TreeSitterLuaRunestone
import TreeSitterMarkdownRunestone
import TreeSitterPerlRunestone
import TreeSitterPHPRunestone
import TreeSitterPythonRunestone
import TreeSitterRubyRunestone
import TreeSitterRustRunestone
import TreeSitterSQLRunestone
import TreeSitterSwiftRunestone
import TreeSitterTOMLRunestone
import TreeSitterTypeScriptRunestone
import TreeSitterYAMLRunestone
import UIKit

extension EditorLanguage {
    var treeSitter: TreeSitterLanguage? {
        switch self {
        case .plain: nil
        case .bash: .bash
        case .c: .c
        case .cpp: .cpp
        case .css: .css
        case .go: .go
        case .html: .html
        case .java: .java
        case .javaScript: .javaScript
        case .json: .json
        case .lua: .lua
        case .markdown: .markdown
        case .perl: .perl
        case .php: .php
        case .python: .python
        case .ruby: .ruby
        case .rust: .rust
        case .sql: .sql
        case .swift: .swift
        case .toml: .toml
        case .typeScript: .typeScript
        case .yaml: .yaml
        }
    }
}

/// Where the caret is, for a status line.
public struct EditorCaret: Equatable, Sendable {
    public let line: Int
    public let column: Int

    public init(line: Int, column: Int) {
        self.line = line
        self.column = column
    }
}

/// Pure UIKit Runestone code editor view: line numbers, syntax highlighting,
/// matching brackets/quotes, indentation detection, and find (⌘F).
@MainActor
public final class CodeEditorUIView: UIView, @preconcurrency TextViewDelegate {
    public let textView = TextView()
    public var onTextChange: ((String) -> Void)?
    public var onCaretChange: ((EditorCaret) -> Void)?

    public private(set) var lastText = ""
    public var language: EditorLanguage = .plain {
        didSet {
            guard language != oldValue else { return }
            textView.setLanguageMode(language.treeSitter.map { TreeSitterLanguageMode(language: $0) } ?? PlainTextLanguageMode())
        }
    }

    public var wrapsLines: Bool = false {
        didSet {
            if textView.isLineWrappingEnabled != wrapsLines {
                textView.isLineWrappingEnabled = wrapsLines
            }
        }
    }

    public var fontSize: CGFloat = 13
    private var loads = 0

    override public init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        textView.backgroundColor = .clear
        textView.editorDelegate = self
        textView.showLineNumbers = true
        textView.lineSelectionDisplayType = .line
        textView.gutterLeadingPadding = 12
        textView.gutterTrailingPadding = 8
        textView.textContainerInset = UIEdgeInsets(top: 8, left: 4, bottom: 8, right: 8)
        textView.lineHeightMultiplier = 1.2
        textView.autocorrectionType = .no
        textView.autocapitalizationType = .none
        textView.smartQuotesType = .no
        textView.smartDashesType = .no
        textView.smartInsertDeleteType = .no
        textView.spellCheckingType = .no
        textView.characterPairs = [Pair("(", ")"), Pair("[", "]"), Pair("{", "}"), Pair("\"", "\""), Pair("'", "'")]
        textView.isFindInteractionEnabled = true
        textView.verticalOverscrollFactor = 0.4
        textView.isLineWrappingEnabled = wrapsLines
        textView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(textView)
        NSLayoutConstraint.activate([
            textView.leadingAnchor.constraint(equalTo: leadingAnchor),
            textView.trailingAnchor.constraint(equalTo: trailingAnchor),
            textView.topAnchor.constraint(equalTo: topAnchor),
            textView.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    @available(*, unavailable)
    public required init?(coder _: NSCoder) { fatalError() }

    /// Parses on a background queue so a large file doesn't stall the UI.
    public func load(text: String, language: EditorLanguage, fontSize: CGFloat? = nil) {
        if let fontSize { self.fontSize = fontSize }
        lastText = text
        self.language = language
        switch EditorIndentation.detect(in: text) {
        case .tabs: textView.indentStrategy = .tab(length: 4)
        case let .spaces(width): textView.indentStrategy = .space(length: width)
        }
        let theme = EditorTheme(size: self.fontSize)
        let loaded = language
        let tsLanguage = loaded.treeSitter
        textView.isEditable = false
        loads += 1
        let loadToken = loads
        nonisolated(unsafe) let weakView = WeakBox(textView)
        nonisolated(unsafe) let sendableTheme = theme
        nonisolated(unsafe) let sendableTS = tsLanguage
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let state: TextViewState = sendableTS.map { TextViewState(text: text, theme: sendableTheme, language: $0) }
                ?? TextViewState(text: text, theme: sendableTheme)
            nonisolated(unsafe) let ready = state
            DispatchQueue.main.async { [weak self] in
                guard let self, self.loads == loadToken, let tv = weakView.value else { return }
                tv.setState(ready)
                tv.isEditable = true
                if self.language != loaded {
                    tv.setLanguageMode(self.language.treeSitter.map { TreeSitterLanguageMode(language: $0) } ?? PlainTextLanguageMode())
                }
            }
        }
    }

    public func textViewDidChange(_ textView: TextView) {
        lastText = textView.text
        onTextChange?(textView.text)
    }

    public func textViewDidChangeSelection(_ textView: TextView) {
        if let location = textView.textLocation(at: textView.selectedRange.location) {
            onCaretChange?(EditorCaret(line: location.lineNumber + 1, column: location.column + 1))
        }
    }
}

/// Thin SwiftUI bridge over `CodeEditorUIView`.
public struct CodeEditor: UIViewRepresentable {
    @Binding var text: String
    let language: EditorLanguage
    let wrapsLines: Bool
    let fontSize: CGFloat
    let onCaretChange: (EditorCaret) -> Void

    public init(
        text: Binding<String>,
        language: EditorLanguage,
        wrapsLines: Bool = false,
        fontSize: CGFloat = 13,
        onCaretChange: @escaping (EditorCaret) -> Void = { _ in }
    ) {
        _text = text
        self.language = language
        self.wrapsLines = wrapsLines
        self.fontSize = fontSize
        self.onCaretChange = onCaretChange
    }

    public func makeUIView(context _: Context) -> CodeEditorUIView {
        let view = CodeEditorUIView()
        view.wrapsLines = wrapsLines
        view.onTextChange = { next in text = next }
        view.onCaretChange = onCaretChange
        view.load(text: text, language: language, fontSize: fontSize)
        return view
    }

    public func updateUIView(_ view: CodeEditorUIView, context _: Context) {
        view.onTextChange = { next in text = next }
        view.onCaretChange = onCaretChange
        view.wrapsLines = wrapsLines
        if text != view.lastText {
            view.load(text: text, language: language, fontSize: fontSize)
        } else if language != view.language {
            view.language = language
        }
    }
}

private struct Pair: CharacterPair {
    let leading: String
    let trailing: String
    init(_ leading: String, _ trailing: String) {
        self.leading = leading
        self.trailing = trailing
    }
}

private final class WeakBox<Value: AnyObject> {
    weak var value: Value?
    init(_ value: Value) { self.value = value }
}
