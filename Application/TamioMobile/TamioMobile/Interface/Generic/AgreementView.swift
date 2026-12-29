//
//  AgreementView.swift
//  TamioMobile
//
//  Pure UIKit License Agreement sheet centered around the full, expanded EULA:
//  - Compact branded TamioLogo header
//  - Full EULA parsed from the bundled resource and reflowed into clean cards
//  - Sticky frosted bottom action dock with haptic confirmation
//  Keeps a thin `UIViewControllerRepresentable` wrapper for existing callers.
//

import SwiftUI
import TamioDesign
import TamioModule
import UIKit

struct AgreementView: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        AgreementUIKitBridge { dismiss() }
            .ignoresSafeArea()
    }
}

private struct AgreementUIKitBridge: UIViewControllerRepresentable {
    let onAgree: () -> Void

    func makeUIViewController(context _: Context) -> AgreementViewController {
        AgreementViewController(onAgree: onAgree)
    }

    func updateUIViewController(_: AgreementViewController, context _: Context) {}
}

@MainActor
final class AgreementViewController: UIViewController {
    private let onAgree: () -> Void
    private let scrollView = UIScrollView()
    private let contentStack = UIStackView()
    private let spinner = UIActivityIndicatorView(style: .medium)
    private let dockView = UIVisualEffectView(effect: UIBlurEffect(style: .systemChromeMaterial))
    private var animatedCards: [UIView] = []
    private var hasPlayedEntrance = false

    private var shortVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.5.0"
    }

    init(onAgree: @escaping () -> Void) {
        self.onAgree = onAgree
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemGroupedBackground
        setupLayout()
        loadEULA()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        playEntranceIfNeeded()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let bottomInset = dockView.bounds.height
        if abs(scrollView.contentInset.bottom - bottomInset) > 0.5 {
            scrollView.contentInset.bottom = bottomInset
            scrollView.verticalScrollIndicatorInsets.bottom = bottomInset
        }
    }

    private func setupLayout() {
        scrollView.alwaysBounceVertical = true
        scrollView.applySoftTopEdgeEffect()
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scrollView)

        contentStack.axis = .vertical
        contentStack.spacing = 16
        contentStack.alignment = .fill
        contentStack.translatesAutoresizingMaskIntoConstraints = false
        scrollView.addSubview(contentStack)

        let header = makeCompactHeader()
        contentStack.addArrangedSubview(header)
        animatedCards.append(header)

        spinner.translatesAutoresizingMaskIntoConstraints = false
        spinner.startAnimating()
        let spinnerWrap = UIView()
        spinnerWrap.addSubview(spinner)
        spinnerWrap.heightAnchor.constraint(equalToConstant: 120).isActive = true
        NSLayoutConstraint.activate([
            spinner.centerXAnchor.constraint(equalTo: spinnerWrap.centerXAnchor),
            spinner.centerYAnchor.constraint(equalTo: spinnerWrap.centerYAnchor),
        ])
        contentStack.addArrangedSubview(spinnerWrap)

        // Sticky frosted bottom dock
        dockView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(dockView)

        let hairline = UIView()
        hairline.backgroundColor = .separator
        hairline.translatesAutoresizingMaskIntoConstraints = false
        dockView.contentView.addSubview(hairline)

        let sealIcon = UIImageView(image: UIImage(systemName: "checkmark.seal.fill"))
        sealIcon.preferredSymbolConfiguration = .init(pointSize: 11, weight: .semibold)
        sealIcon.tintColor = .secondaryLabel
        let noteLabel = UILabel()
        noteLabel.text = String(localized: "By continuing, you agree to the terms of the License Agreement.")
        noteLabel.font = .preferredFont(forTextStyle: .caption1)
        noteLabel.textColor = .secondaryLabel
        noteLabel.numberOfLines = 0
        noteLabel.textAlignment = .center

        sealIcon.setContentHuggingPriority(.required, for: .horizontal)
        sealIcon.setContentCompressionResistancePriority(.required, for: .horizontal)
        let noteRow = UIStackView(arrangedSubviews: [sealIcon, noteLabel])
        noteRow.axis = .horizontal
        noteRow.alignment = .center
        noteRow.spacing = 5
        noteRow.translatesAutoresizingMaskIntoConstraints = false
        let noteWrap = UIView()
        noteWrap.addSubview(noteRow)
        NSLayoutConstraint.activate([
            noteRow.centerXAnchor.constraint(equalTo: noteWrap.centerXAnchor),
            noteRow.leadingAnchor.constraint(greaterThanOrEqualTo: noteWrap.leadingAnchor),
            noteRow.trailingAnchor.constraint(lessThanOrEqualTo: noteWrap.trailingAnchor),
            noteRow.topAnchor.constraint(equalTo: noteWrap.topAnchor),
            noteRow.bottomAnchor.constraint(equalTo: noteWrap.bottomAnchor),
        ])

        let agreeBtn = UIButton(type: .system)
        var btnConfig: UIButton.Configuration = {
            if #available(iOS 26.0, *) { return .prominentGlass() }
            return .filled()
        }()
        btnConfig.title = String(localized: "Agree & Continue")
        btnConfig.cornerStyle = .capsule
        btnConfig.buttonSize = .large
        btnConfig.baseBackgroundColor = .tintColor
        btnConfig.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var out = incoming
            out.font = UIFontMetrics(forTextStyle: .body).scaledFont(for: .systemFont(ofSize: 17, weight: .semibold))
            return out
        }
        agreeBtn.configuration = btnConfig
        agreeBtn.addTarget(self, action: #selector(onAgreeTapped), for: .touchUpInside)

        let dockStack = UIStackView(arrangedSubviews: [noteWrap, agreeBtn])
        dockStack.axis = .vertical
        dockStack.alignment = .fill
        dockStack.spacing = 10
        dockStack.translatesAutoresizingMaskIntoConstraints = false
        dockView.contentView.addSubview(dockStack)

        NSLayoutConstraint.activate([
            scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scrollView.topAnchor.constraint(equalTo: view.topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            contentStack.leadingAnchor.constraint(equalTo: scrollView.frameLayoutGuide.leadingAnchor, constant: 16),
            contentStack.trailingAnchor.constraint(equalTo: scrollView.frameLayoutGuide.trailingAnchor, constant: -16),
            contentStack.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor, constant: 22),
            contentStack.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor, constant: -28),

            dockView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            dockView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            dockView.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            hairline.leadingAnchor.constraint(equalTo: dockView.contentView.leadingAnchor),
            hairline.trailingAnchor.constraint(equalTo: dockView.contentView.trailingAnchor),
            hairline.topAnchor.constraint(equalTo: dockView.contentView.topAnchor),
            hairline.heightAnchor.constraint(equalToConstant: 0.5),

            dockStack.leadingAnchor.constraint(equalTo: dockView.contentView.leadingAnchor, constant: 20),
            dockStack.trailingAnchor.constraint(equalTo: dockView.contentView.trailingAnchor, constant: -20),
            dockStack.topAnchor.constraint(equalTo: dockView.contentView.topAnchor, constant: 12),
            dockStack.bottomAnchor.constraint(equalTo: dockView.safeAreaLayoutGuide.bottomAnchor, constant: -12),
        ])
    }

    private func loadEULA() {
        Task { @MainActor [weak self] in
            let raw = await LicenseTextView.load(resource: "EULA")
            let doc = ParsedEULA.parse(raw)
            guard let self else { return }
            self.renderDocument(doc)
        }
    }

    private func renderDocument(_ doc: ParsedEULA) {
        if let spinnerWrap = spinner.superview {
            contentStack.removeArrangedSubview(spinnerWrap)
            spinnerWrap.removeFromSuperview()
        }

        var cards: [UIView] = []
        if !doc.copyrightLines.isEmpty || !doc.licenseParagraphs.isEmpty {
            cards.append(makeAgreementCard(
                icon: "doc.text.fill",
                tint: .systemBlue,
                title: String(localized: "MIT License & Copyright"),
                copyrightLines: doc.copyrightLines,
                paragraphs: doc.licenseParagraphs,
                style: .body
            ))
        }
        if !doc.disclaimerParagraphs.isEmpty {
            cards.append(makeAgreementCard(
                icon: "exclamationmark.shield.fill",
                tint: .systemOrange,
                title: String(localized: "Warranty Disclaimer"),
                copyrightLines: [],
                paragraphs: doc.disclaimerParagraphs,
                style: .footnote
            ))
        }
        if !doc.riskParagraphs.isEmpty {
            cards.append(makeAgreementCard(
                icon: "server.rack",
                tint: .systemIndigo,
                title: String(localized: "SSH Connection & Host Risk Notice"),
                copyrightLines: [],
                paragraphs: doc.riskParagraphs,
                style: .body
            ))
        }
        for card in cards {
            contentStack.addArrangedSubview(card)
            animatedCards.append(card)
        }
        if let closing = doc.closingNote {
            let lbl = UILabel()
            lbl.text = closing
            lbl.font = .preferredFont(forTextStyle: .caption1)
            lbl.textColor = .tertiaryLabel
            lbl.textAlignment = .center
            lbl.numberOfLines = 0
            contentStack.addArrangedSubview(lbl)
        }
        if !UIAccessibility.isReduceMotionEnabled {
            for (idx, card) in cards.enumerated() {
                card.alpha = 1
                card.transform = CGAffineTransform(translationX: 0, y: 10)
                UIView.animate(withDuration: 0.42, delay: Double(idx) * 0.04, usingSpringWithDamping: 0.86, initialSpringVelocity: 0.25, options: [.allowUserInteraction]) {
                    card.transform = .identity
                }
            }
        }
    }

    private func playEntranceIfNeeded() {
        guard !hasPlayedEntrance else { return }
        hasPlayedEntrance = true
        guard !UIAccessibility.isReduceMotionEnabled, let header = animatedCards.first else { return }
        header.alpha = 1
        header.transform = CGAffineTransform(translationX: 0, y: 6)
        UIView.animate(withDuration: 0.36, delay: 0, usingSpringWithDamping: 0.86, initialSpringVelocity: 0.2) {
            header.transform = .identity
        }
    }

    private func makeCompactHeader() -> UIView {
        let iconSize: CGFloat = 52
        let logo = UIImageView(image: UIImage(named: "TamioLogo"))
        logo.contentMode = .scaleAspectFit
        logo.layer.cornerRadius = iconSize * 0.2237
        logo.layer.cornerCurve = .continuous
        logo.clipsToBounds = true
        logo.layer.borderWidth = 0.5
        logo.layer.borderColor = UIColor.label.withAlphaComponent(0.12).cgColor
        logo.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            logo.widthAnchor.constraint(equalToConstant: iconSize),
            logo.heightAnchor.constraint(equalToConstant: iconSize),
        ])

        let title = UILabel()
        title.text = String(localized: "License Agreement")
        title.font = UIFontMetrics(forTextStyle: .title2).scaledFont(for: .systemFont(ofSize: 22, weight: .bold))
        title.textColor = .label

        let sub = UILabel()
        sub.text = "\(String(localized: "End User License Agreement")) · v\(shortVersion)"
        sub.font = .preferredFont(forTextStyle: .footnote)
        sub.textColor = .secondaryLabel
        sub.numberOfLines = 0

        let textStack = UIStackView(arrangedSubviews: [title, sub])
        textStack.axis = .vertical
        textStack.spacing = 3

        let row = UIStackView(arrangedSubviews: [logo, textStack])
        row.axis = .horizontal
        row.alignment = .center
        row.spacing = 14
        row.isLayoutMarginsRelativeArrangement = true
        row.layoutMargins = UIEdgeInsets(top: 0, left: 4, bottom: 0, right: 4)
        return row
    }

    private enum ParagraphStyle { case body, footnote }

    private func makeAgreementCard(
        icon: String,
        tint: UIColor,
        title: String,
        copyrightLines: [String],
        paragraphs: [String],
        style: ParagraphStyle
    ) -> UIView {
        let card = UIView()
        card.backgroundColor = .secondarySystemGroupedBackground
        card.layer.cornerRadius = 18
        card.layer.cornerCurve = .continuous
        card.layer.borderWidth = 0.5
        card.layer.borderColor = UIColor.label.withAlphaComponent(0.06).cgColor

        let badge = UIView()
        badge.backgroundColor = tint.withAlphaComponent(0.14)
        badge.layer.cornerRadius = 8
        badge.layer.cornerCurve = .continuous
        badge.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            badge.widthAnchor.constraint(equalToConstant: 30),
            badge.heightAnchor.constraint(equalToConstant: 30),
        ])
        let iconView = UIImageView(image: UIImage(systemName: icon))
        iconView.preferredSymbolConfiguration = .init(pointSize: 14, weight: .semibold)
        iconView.tintColor = tint
        iconView.translatesAutoresizingMaskIntoConstraints = false
        badge.addSubview(iconView)
        NSLayoutConstraint.activate([
            iconView.centerXAnchor.constraint(equalTo: badge.centerXAnchor),
            iconView.centerYAnchor.constraint(equalTo: badge.centerYAnchor),
        ])

        let heading = UILabel()
        heading.text = title
        heading.font = .preferredFont(forTextStyle: .headline)
        heading.textColor = .label
        heading.numberOfLines = 0

        let headRow = UIStackView(arrangedSubviews: [badge, heading])
        headRow.axis = .horizontal
        headRow.alignment = .center
        headRow.spacing = 10

        let sep = UIView()
        sep.backgroundColor = .separator
        sep.translatesAutoresizingMaskIntoConstraints = false
        sep.heightAnchor.constraint(equalToConstant: 0.5).isActive = true

        let stack = UIStackView(arrangedSubviews: [headRow, sep])
        stack.axis = .vertical
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -16),
            stack.topAnchor.constraint(equalTo: card.topAnchor, constant: 16),
            stack.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -16),
        ])

        if !copyrightLines.isEmpty {
            let box = UIView()
            box.backgroundColor = .tertiarySystemGroupedBackground
            box.layer.cornerRadius = 12
            box.layer.cornerCurve = .continuous
            let copyView = makeSelectableText(
                copyrightLines.joined(separator: "\n"),
                font: UIFontMetrics(forTextStyle: .caption1).scaledFont(for: .systemFont(ofSize: 12, weight: .medium)),
                color: .secondaryLabel,
                lineSpacing: 3
            )
            box.addSubview(copyView)
            NSLayoutConstraint.activate([
                copyView.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 12),
                copyView.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -12),
                copyView.topAnchor.constraint(equalTo: box.topAnchor, constant: 10),
                copyView.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -10),
            ])
            stack.addArrangedSubview(box)
        }

        let font = style == .footnote ? UIFont.preferredFont(forTextStyle: .footnote) : UIFont.preferredFont(forTextStyle: .subheadline)
        let color = style == .footnote ? UIColor.secondaryLabel : UIColor.label.withAlphaComponent(0.9)
        for p in paragraphs {
            stack.addArrangedSubview(makeSelectableText(p, font: font, color: color, lineSpacing: 4))
        }
        return card
    }

    private func makeSelectableText(_ text: String, font: UIFont, color: UIColor, lineSpacing: CGFloat) -> UITextView {
        let tv = UITextView()
        tv.isEditable = false
        tv.isSelectable = true
        tv.isScrollEnabled = false
        tv.backgroundColor = .clear
        tv.textContainerInset = .zero
        tv.textContainer.lineFragmentPadding = 0
        let para = NSMutableParagraphStyle()
        para.lineSpacing = lineSpacing
        tv.attributedText = NSAttributedString(
            string: text,
            attributes: [.font: font, .foregroundColor: color, .paragraphStyle: para]
        )
        tv.translatesAutoresizingMaskIntoConstraints = false
        return tv
    }

    @objc private func onAgreeTapped() {
        HapticsPreference.impact()
        TamioStore.shared.licenseAgreed = true
        onAgree()
    }
}

// MARK: - EULA Parser

private struct ParsedEULA {
    let copyrightLines: [String]
    let licenseParagraphs: [String]
    let disclaimerParagraphs: [String]
    let riskParagraphs: [String]
    let closingNote: String?

    static func parse(_ raw: String) -> ParsedEULA {
        let normalized = raw.replacingOccurrences(of: "\r\n", with: "\n")
        let majorBlocks = normalized
            .components(separatedBy: "\n")
            .reduce(into: [[String]]()) { groups, line in
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                if trimmed.count >= 8, trimmed.allSatisfy({ $0 == "=" || $0 == "-" }) {
                    groups.append([])
                } else {
                    if groups.isEmpty { groups.append([]) }
                    groups[groups.count - 1].append(line)
                }
            }
            .map { $0.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        guard !majorBlocks.isEmpty else {
            return ParsedEULA(copyrightLines: [], licenseParagraphs: [raw.trimmingCharacters(in: .whitespacesAndNewlines)], disclaimerParagraphs: [], riskParagraphs: [], closingNote: nil)
        }

        var copyrightLines: [String] = []
        var licenseParagraphs: [String] = []
        var disclaimerParagraphs: [String] = []
        var riskParagraphs: [String] = []
        var closingNote: String?

        for block in splitParagraphs(majorBlocks[0]) {
            let lines = block.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            if lines.count == 1,
               lines[0].caseInsensitiveCompare("Tamio Application") == .orderedSame
               || lines[0].lowercased().hasPrefix("please scroll down")
            { continue }
            if lines.allSatisfy({ $0.lowercased().hasPrefix("copyright ") }) {
                copyrightLines.append(contentsOf: lines)
            } else {
                let reflowed = lines.joined(separator: " ")
                if reflowed.hasPrefix("THE SOFTWARE IS PROVIDED") {
                    disclaimerParagraphs.append(reflowed)
                } else {
                    licenseParagraphs.append(reflowed)
                }
            }
        }
        if majorBlocks.count >= 2 { riskParagraphs = splitParagraphs(majorBlocks[1]).map(reflow) }
        if majorBlocks.count >= 3 {
            let trailing = majorBlocks.dropFirst(2).flatMap { splitParagraphs($0).map(reflow) }.joined(separator: " ")
            if !trailing.isEmpty { closingNote = trailing }
        }
        return ParsedEULA(copyrightLines: copyrightLines, licenseParagraphs: licenseParagraphs, disclaimerParagraphs: disclaimerParagraphs, riskParagraphs: riskParagraphs, closingNote: closingNote)
    }

    private static func splitParagraphs(_ text: String) -> [String] {
        text.components(separatedBy: "\n\n").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }

    private static func reflow(_ paragraph: String) -> String {
        paragraph.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: " ")
    }
}
