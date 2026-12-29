//
//  TerminalFindBar.swift
//  TamioMobile
//
//  Pure UIKit Terminal Find dock driving Ghostty's native `search:`,
//  `navigate_search:next`, `navigate_search:previous`, and `end_search` binding
//  actions while displaying live match counts and recent search pills inside a
//  floating frosted-glass bar. Keeps a thin `UIViewRepresentable` bridge.
//

import Combine
import SwiftUI
import TamioDesign
import TamioTerminal
import UIKit

@MainActor
final class TerminalFindState: ObservableObject {
    @Published var isPresented = false
    @Published var query = ""
    @Published private(set) var matchCount = 0
    @Published private(set) var recentQueries: [String] = []

    private static let historyKey = "sb.moe.tamio.terminal.findHistory"
    private static let maxHistory = 8

    init() {
        recentQueries = UserDefaults.standard.stringArray(forKey: Self.historyKey) ?? []
    }

    func present(on terminal: TamioTerminalView) {
        isPresented = true
        _ = terminal.performBindingAction("start_search")
        if !query.isEmpty {
            applyQuery(on: terminal)
        }
    }

    func dismiss(on terminal: TamioTerminalView) {
        isPresented = false
        _ = terminal.performBindingAction("end_search")
    }

    func toggle(on terminal: TamioTerminalView) {
        if isPresented {
            dismiss(on: terminal)
        } else {
            present(on: terminal)
        }
    }

    func applyQuery(on terminal: TamioTerminalView) {
        let trimmed = query.trimmingCharacters(in: .newlines)
        if trimmed.isEmpty {
            matchCount = 0
            _ = terminal.performBindingAction("search:")
            return
        }
        _ = terminal.performBindingAction("search:\(trimmed)")
        recountMatches(needle: trimmed, in: terminal.readTranscript())
        recordHistory(trimmed)
    }

    func next(on terminal: TamioTerminalView) {
        guard !query.isEmpty else { return }
        _ = terminal.performBindingAction("navigate_search:next")
    }

    func previous(on terminal: TamioTerminalView) {
        guard !query.isEmpty else { return }
        _ = terminal.performBindingAction("navigate_search:previous")
    }

    private func recountMatches(needle: String, in haystack: String) {
        let lowerNeedle = needle.lowercased()
        let lowerHaystack = haystack.lowercased()
        var count = 0
        var searchRange = lowerHaystack.startIndex ..< lowerHaystack.endIndex
        while let found = lowerHaystack.range(of: lowerNeedle, range: searchRange) {
            count += 1
            searchRange = found.upperBound ..< lowerHaystack.endIndex
            if count >= 999 { break }
        }
        matchCount = count
    }

    private func recordHistory(_ term: String) {
        var next = recentQueries.filter { $0 != term }
        next.insert(term, at: 0)
        if next.count > Self.maxHistory { next = Array(next.prefix(Self.maxHistory)) }
        recentQueries = next
        UserDefaults.standard.set(next, forKey: Self.historyKey)
    }
}

struct TerminalFindBar: View {
    @ObservedObject var state: TerminalFindState
    let terminal: TamioTerminalView
    var isDarkBackground = true

    var body: some View {
        TerminalFindBarBridge(state: state, terminal: terminal, isDarkBackground: isDarkBackground)
            .fixedSize(horizontal: false, vertical: true)
    }
}

private struct TerminalFindBarBridge: UIViewRepresentable {
    let state: TerminalFindState
    let terminal: TamioTerminalView
    let isDarkBackground: Bool

    func makeUIView(context _: Context) -> TerminalFindBarUIView {
        let view = TerminalFindBarUIView(state: state, terminal: terminal, isDarkBackground: isDarkBackground)
        view.focusField()
        return view
    }

    func updateUIView(_ uiView: TerminalFindBarUIView, context _: Context) {
        uiView.update(state: state, terminal: terminal, isDarkBackground: isDarkBackground)
    }
}

@MainActor
final class TerminalFindBarUIView: UIView, UITextFieldDelegate {
    private var state: TerminalFindState
    private var terminal: TamioTerminalView
    private var cancellables = Set<AnyCancellable>()
    private var isUpdatingFromField = false

    private let outerStack = UIStackView()
    private let historyScroll = UIScrollView()
    private let historyStack = UIStackView()
    private let field = UITextField()
    private let countLabel = UILabel()
    private let clearButton = UIButton(type: .system)
    private let prevButton = UIButton(type: .system)
    private let nextButton = UIButton(type: .system)
    private let closeButton = UIButton(type: .system)

    init(state: TerminalFindState, terminal: TamioTerminalView, isDarkBackground: Bool = true) {
        self.state = state
        self.terminal = terminal
        super.init(frame: .zero)
        overrideUserInterfaceStyle = isDarkBackground ? .dark : .light
        setupUI()
        bind()
        refresh()
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    override var intrinsicContentSize: CGSize {
        let target = CGSize(width: bounds.width > 0 ? bounds.width : 360, height: UIView.layoutFittingCompressedSize.height)
        return systemLayoutSizeFitting(target, withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel)
    }

    func update(state: TerminalFindState, terminal: TamioTerminalView, isDarkBackground: Bool) {
        self.terminal = terminal
        overrideUserInterfaceStyle = isDarkBackground ? .dark : .light
        if self.state !== state {
            self.state = state
            bind()
        }
        refresh()
    }

    func focusField() {
        DispatchQueue.main.async { [weak self] in
            self?.field.becomeFirstResponder()
        }
    }

    private func setupUI() {
        backgroundColor = .clear

        outerStack.translatesAutoresizingMaskIntoConstraints = false
        outerStack.axis = .vertical
        outerStack.spacing = 6

        historyScroll.showsHorizontalScrollIndicator = false
        historyScroll.alwaysBounceHorizontal = true
        historyScroll.translatesAutoresizingMaskIntoConstraints = false
        historyStack.axis = .horizontal
        historyStack.spacing = 6
        historyStack.translatesAutoresizingMaskIntoConstraints = false
        historyScroll.addSubview(historyStack)
        NSLayoutConstraint.activate([
            historyScroll.heightAnchor.constraint(equalToConstant: 28),
            historyStack.topAnchor.constraint(equalTo: historyScroll.topAnchor),
            historyStack.bottomAnchor.constraint(equalTo: historyScroll.bottomAnchor),
            historyStack.leadingAnchor.constraint(equalTo: historyScroll.leadingAnchor, constant: 12),
            historyStack.trailingAnchor.constraint(equalTo: historyScroll.trailingAnchor, constant: -12),
            historyStack.heightAnchor.constraint(equalTo: historyScroll.heightAnchor),
        ])

        let blurPill = UIVisualEffectView(effect: UIBlurEffect(style: .systemMaterial))
        blurPill.layer.cornerRadius = 22
        blurPill.layer.cornerCurve = .continuous
        blurPill.clipsToBounds = true
        blurPill.layer.borderWidth = 0.5
        blurPill.layer.borderColor = UIColor.separator.withAlphaComponent(0.45).cgColor
        blurPill.translatesAutoresizingMaskIntoConstraints = false

        let searchIcon = UIImageView(image: UIImage(systemName: "magnifyingglass"))
        searchIcon.tintColor = RXNativeColor.inkSecondary
        searchIcon.preferredSymbolConfiguration = .init(pointSize: 13, weight: .regular)
        searchIcon.contentMode = .scaleAspectFit
        searchIcon.setContentHuggingPriority(.required, for: .horizontal)
        searchIcon.setContentCompressionResistancePriority(.required, for: .horizontal)

        field.placeholder = String(localized: "Find in terminal")
        field.font = RXNativeFont.body
        field.textColor = RXNativeColor.ink
        field.autocapitalizationType = .none
        field.autocorrectionType = .no
        field.returnKeyType = .search
        field.delegate = self
        field.addTarget(self, action: #selector(textChanged), for: .editingChanged)

        countLabel.font = UIFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        countLabel.setContentHuggingPriority(.required, for: .horizontal)
        countLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        clearButton.setImage(UIImage(systemName: "xmark.circle.fill"), for: .normal)
        clearButton.tintColor = RXNativeColor.inkTertiary
        clearButton.accessibilityLabel = String(localized: "Clear Search")
        clearButton.addTarget(self, action: #selector(clearTapped), for: .touchUpInside)
        clearButton.widthAnchor.constraint(equalToConstant: 28).isActive = true

        let divider = UIView()
        divider.backgroundColor = UIColor.separator
        divider.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            divider.widthAnchor.constraint(equalToConstant: 1 / max(1, traitCollection.displayScale)),
            divider.heightAnchor.constraint(equalToConstant: 18),
        ])

        prevButton.setImage(UIImage(systemName: "chevron.up"), for: .normal)
        prevButton.tintColor = RXNativeColor.ink
        prevButton.accessibilityLabel = String(localized: "Previous Match")
        prevButton.addTarget(self, action: #selector(prevTapped), for: .touchUpInside)
        prevButton.widthAnchor.constraint(equalToConstant: 32).isActive = true

        nextButton.setImage(UIImage(systemName: "chevron.down"), for: .normal)
        nextButton.tintColor = RXNativeColor.ink
        nextButton.accessibilityLabel = String(localized: "Next Match")
        nextButton.addTarget(self, action: #selector(nextTapped), for: .touchUpInside)
        nextButton.widthAnchor.constraint(equalToConstant: 32).isActive = true

        let pillRow = UIStackView(arrangedSubviews: [searchIcon, field, countLabel, clearButton, divider, prevButton, nextButton])
        pillRow.axis = .horizontal
        pillRow.alignment = .center
        pillRow.spacing = 6
        pillRow.translatesAutoresizingMaskIntoConstraints = false
        blurPill.contentView.addSubview(pillRow)
        NSLayoutConstraint.activate([
            blurPill.heightAnchor.constraint(equalToConstant: 44),
            pillRow.leadingAnchor.constraint(equalTo: blurPill.contentView.leadingAnchor, constant: 12),
            pillRow.trailingAnchor.constraint(equalTo: blurPill.contentView.trailingAnchor, constant: -8),
            pillRow.topAnchor.constraint(equalTo: blurPill.contentView.topAnchor),
            pillRow.bottomAnchor.constraint(equalTo: blurPill.contentView.bottomAnchor),
        ])

        let closeBlur = UIVisualEffectView(effect: UIBlurEffect(style: .systemMaterial))
        closeBlur.layer.cornerRadius = 22
        closeBlur.clipsToBounds = true
        closeBlur.layer.borderWidth = 0.5
        closeBlur.layer.borderColor = UIColor.separator.withAlphaComponent(0.45).cgColor
        closeBlur.translatesAutoresizingMaskIntoConstraints = false

        closeButton.setImage(UIImage(systemName: "xmark", withConfiguration: UIImage.SymbolConfiguration(pointSize: 14, weight: .semibold)), for: .normal)
        closeButton.tintColor = RXNativeColor.ink
        closeButton.accessibilityLabel = String(localized: "Close Find")
        closeButton.addTarget(self, action: #selector(closeTapped), for: .touchUpInside)
        closeButton.translatesAutoresizingMaskIntoConstraints = false
        closeBlur.contentView.addSubview(closeButton)
        NSLayoutConstraint.activate([
            closeBlur.widthAnchor.constraint(equalToConstant: 44),
            closeBlur.heightAnchor.constraint(equalToConstant: 44),
            closeButton.topAnchor.constraint(equalTo: closeBlur.contentView.topAnchor),
            closeButton.bottomAnchor.constraint(equalTo: closeBlur.contentView.bottomAnchor),
            closeButton.leadingAnchor.constraint(equalTo: closeBlur.contentView.leadingAnchor),
            closeButton.trailingAnchor.constraint(equalTo: closeBlur.contentView.trailingAnchor),
        ])

        let barRow = UIStackView(arrangedSubviews: [blurPill, closeBlur])
        barRow.axis = .horizontal
        barRow.alignment = .center
        barRow.spacing = 8
        barRow.isLayoutMarginsRelativeArrangement = true
        barRow.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 0, leading: 12, bottom: 8, trailing: 12)

        outerStack.addArrangedSubview(historyScroll)
        outerStack.addArrangedSubview(barRow)
        addSubview(outerStack)
        NSLayoutConstraint.activate([
            outerStack.topAnchor.constraint(equalTo: topAnchor),
            outerStack.leadingAnchor.constraint(equalTo: leadingAnchor),
            outerStack.trailingAnchor.constraint(equalTo: trailingAnchor),
            outerStack.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    private func bind() {
        cancellables.removeAll()
        state.objectWillChange
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                DispatchQueue.main.async { self?.refresh() }
            }
            .store(in: &cancellables)
    }

    private func refresh() {
        if !isUpdatingFromField, field.text != state.query {
            field.text = state.query
        }
        let empty = state.query.isEmpty
        countLabel.isHidden = empty
        clearButton.isHidden = empty
        if !empty {
            countLabel.rxSetNumericText(state.matchCount >= 999 ? "999+" : "\(state.matchCount)")
            countLabel.textColor = state.matchCount == 0 ? RXNativeColor.warning : RXNativeColor.inkSecondary
        }
        prevButton.isEnabled = !empty
        nextButton.isEnabled = !empty

        for v in historyStack.arrangedSubviews {
            historyStack.removeArrangedSubview(v)
            v.removeFromSuperview()
        }
        let showHistory = empty && !state.recentQueries.isEmpty
        historyScroll.isHidden = !showHistory
        if showHistory {
            for (index, term) in state.recentQueries.enumerated() {
                var cfg = UIButton.Configuration.rxGlass()
                cfg.title = term
                if #available(iOS 26.0, *) {
                    cfg.baseBackgroundColor = nil
                } else {
                    cfg.baseBackgroundColor = RXNativeColor.surface.withAlphaComponent(0.92)
                }
                cfg.baseForegroundColor = RXNativeColor.inkSecondary
                cfg.cornerStyle = .capsule
                cfg.contentInsets = NSDirectionalEdgeInsets(top: 4, leading: 10, bottom: 4, trailing: 10)
                cfg.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
                    var out = incoming
                    out.font = RXNativeFont.caption
                    return out
                }
                let btn = UIButton(configuration: cfg)
                btn.tag = index
                btn.addTarget(self, action: #selector(recentTapped(_:)), for: .touchUpInside)
                historyStack.addArrangedSubview(btn)
            }
        }
        invalidateIntrinsicContentSize()
    }

    override var keyCommands: [UIKeyCommand]? {
        [
            UIKeyCommand(input: "g", modifierFlags: .command, action: #selector(nextTapped)),
            UIKeyCommand(input: "g", modifierFlags: [.command, .shift], action: #selector(prevTapped)),
            UIKeyCommand(input: UIKeyCommand.inputEscape, modifierFlags: [], action: #selector(closeTapped)),
        ]
    }

    func textFieldShouldReturn(_: UITextField) -> Bool {
        state.next(on: terminal)
        return true
    }

    @objc private func textChanged() {
        isUpdatingFromField = true
        state.query = field.text ?? ""
        state.applyQuery(on: terminal)
        isUpdatingFromField = false
    }

    @objc private func clearTapped() {
        state.query = ""
        state.applyQuery(on: terminal)
        field.text = ""
        field.becomeFirstResponder()
    }

    @objc private func prevTapped() { state.previous(on: terminal) }
    @objc private func nextTapped() { state.next(on: terminal) }

    @objc private func closeTapped() {
        field.resignFirstResponder()
        state.dismiss(on: terminal)
    }

    @objc private func recentTapped(_ sender: UIButton) {
        guard sender.tag >= 0, sender.tag < state.recentQueries.count else { return }
        state.query = state.recentQueries[sender.tag]
        state.applyQuery(on: terminal)
        field.becomeFirstResponder()
    }
}
