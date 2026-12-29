//
//  LicenseView.swift
//  TamioMobile
//
//  Pure UIKit license text viewer with background resource loading and a
//  selectable `UITextView` inside a rounded grouped card.
//

import SwiftUI
import TamioDesign
import TamioModule
import UIKit

struct LicenseView: View {
    var body: some View {
        LicenseUIKitBridge()
            .ignoresSafeArea()
            .appleGroupedBackground()
            .navigationTitle("License")
            .navigationBarTitleDisplayMode(.inline)
    }
}

private struct LicenseUIKitBridge: UIViewControllerRepresentable {
    func makeUIViewController(context _: Context) -> LicenseViewController {
        LicenseViewController()
    }

    func updateUIViewController(_: LicenseViewController, context _: Context) {}
}

@MainActor
final class LicenseViewController: UIViewController {
    private let scrollView = UIScrollView()
    private let textView = UITextView()
    private let spinner = UIActivityIndicatorView(style: .medium)

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemGroupedBackground

        scrollView.alwaysBounceVertical = true
        scrollView.applySoftTopEdgeEffect()
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scrollView)

        let card = UIView()
        card.backgroundColor = .secondarySystemGroupedBackground
        card.layer.cornerRadius = 16
        card.layer.cornerCurve = .continuous
        card.translatesAutoresizingMaskIntoConstraints = false
        scrollView.addSubview(card)

        textView.isEditable = false
        textView.isSelectable = true
        textView.isScrollEnabled = false
        textView.backgroundColor = .clear
        textView.textContainerInset = .zero
        textView.textContainer.lineFragmentPadding = 0
        textView.font = .preferredFont(forTextStyle: .footnote)
        textView.textColor = .secondaryLabel
        textView.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(textView)

        spinner.translatesAutoresizingMaskIntoConstraints = false
        spinner.startAnimating()
        card.addSubview(spinner)

        NSLayoutConstraint.activate([
            scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scrollView.topAnchor.constraint(equalTo: view.topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            card.leadingAnchor.constraint(equalTo: scrollView.frameLayoutGuide.leadingAnchor, constant: 16),
            card.trailingAnchor.constraint(equalTo: scrollView.frameLayoutGuide.trailingAnchor, constant: -16),
            card.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor, constant: 16),
            card.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor, constant: -24),

            textView.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 16),
            textView.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -16),
            textView.topAnchor.constraint(equalTo: card.topAnchor, constant: 16),
            textView.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -16),
            textView.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),

            spinner.centerXAnchor.constraint(equalTo: card.centerXAnchor),
            spinner.centerYAnchor.constraint(equalTo: card.centerYAnchor),
        ])

        Task { @MainActor [weak self] in
            let text = await LicenseTextView.load(resource: "LICENSE")
            guard let self else { return }
            let paragraph = NSMutableParagraphStyle()
            paragraph.lineSpacing = 3
            self.textView.attributedText = NSAttributedString(
                string: text,
                attributes: [
                    .font: UIFont.preferredFont(forTextStyle: .footnote),
                    .foregroundColor: UIColor.secondaryLabel,
                    .paragraphStyle: paragraph,
                ]
            )
            self.spinner.stopAnimating()
        }
    }
}

/// Shared off-main-thread loader for bundled legal text resources (EULA, LICENSE).
enum LicenseTextView {
    static func load(resource: String) async -> String {
        await Task.detached {
            guard let bundle = Bundle.main.url(forResource: resource, withExtension: nil),
                  let str = try? String(contentsOfFile: bundle.path)
            else {
                return String(localized: "Failed to load license info.")
            }
            return str
        }.value
    }
}
