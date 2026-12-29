//
//  AppLockManager.swift
//  TamioMobile
//
//  Biometric / passcode app lock and privacy screen blur when switching apps.
//

import Combine
import LocalAuthentication
import SwiftUI
import TamioDesign
import UIKit

@MainActor
final class AppLockManager: ObservableObject {
    static let shared = AppLockManager()

    static let enabledKey = "sb.moe.tamio.mobile.appLock.enabled"
    static let timeoutKey = "sb.moe.tamio.mobile.appLock.timeout"

    @Published private(set) var isLocked = false
    @Published private(set) var showsPrivacyCurtain = false
    @Published private(set) var authError: String?

    private var backgroundedAt: Date?
    private var authenticating = false

    private init() {
        if isEnabled {
            isLocked = true
        }
    }

    var isEnabled: Bool {
        UserDefaults.standard.bool(forKey: Self.enabledKey)
    }

    var timeoutSeconds: TimeInterval {
        let value = UserDefaults.standard.object(forKey: Self.timeoutKey) as? Int ?? 60
        return TimeInterval(max(0, value))
    }

    func handleScenePhase(_ phase: ScenePhase) {
        switch phase {
        case .inactive:
            if isEnabled {
                showsPrivacyCurtain = true
            }
        case .background:
            if isEnabled {
                showsPrivacyCurtain = true
                if backgroundedAt == nil { backgroundedAt = Date() }
            }
        case .active:
            showsPrivacyCurtain = false
            guard isEnabled else {
                isLocked = false
                backgroundedAt = nil
                return
            }
            if let since = backgroundedAt, Date().timeIntervalSince(since) >= timeoutSeconds {
                isLocked = true
            }
            backgroundedAt = nil
            if isLocked {
                authenticate()
            }
        @unknown default:
            break
        }
    }

    func authenticate() {
        guard isLocked, !authenticating else { return }
        authenticating = true
        authError = nil
        let context = LAContext()
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else {
            authenticating = false
            isLocked = false
            return
        }
        context.evaluatePolicy(
            .deviceOwnerAuthentication,
            localizedReason: String(localized: "Unlock Tamio to access your servers and terminals.")
        ) { [weak self] success, evalError in
            Task { @MainActor in
                guard let self else { return }
                self.authenticating = false
                if success {
                    self.isLocked = false
                    self.authError = nil
                } else {
                    self.authError = evalError?.localizedDescription
                }
            }
        }
    }
}

struct AppLockOverlay: UIViewRepresentable {
    func makeUIView(context _: Context) -> AppLockOverlayUIView {
        AppLockOverlayUIView()
    }

    func updateUIView(_: AppLockOverlayUIView, context _: Context) {}
}

@MainActor
final class AppLockOverlayUIView: UIView {
    private let lock = AppLockManager.shared
    private var cancellable: AnyCancellable?
    private let blurView = UIVisualEffectView(effect: UIBlurEffect(style: .systemUltraThinMaterial))
    private let cardStack = UIStackView()
    private let errorLabel = UILabel()
    private let unlockBtn = UIButton(type: .system)

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isUserInteractionEnabled = false

        blurView.translatesAutoresizingMaskIntoConstraints = false
        blurView.alpha = 0
        blurView.isHidden = true
        addSubview(blurView)

        let lockIcon = UIImageView(image: UIImage(systemName: "lock.fill"))
        lockIcon.preferredSymbolConfiguration = .init(pointSize: 44, weight: .semibold)
        lockIcon.tintColor = .tintColor
        lockIcon.contentMode = .scaleAspectFit

        let titleLabel = UILabel()
        titleLabel.text = String(localized: "Tamio is Locked")
        titleLabel.font = .preferredFont(forTextStyle: .title2).withTraits(.traitBold)
        titleLabel.textColor = .label
        titleLabel.textAlignment = .center

        errorLabel.font = .preferredFont(forTextStyle: .footnote)
        errorLabel.textColor = .systemRed
        errorLabel.textAlignment = .center
        errorLabel.numberOfLines = 0
        errorLabel.isHidden = true

        var btnCfg = UIButton.Configuration.rxProminentGlass()
        btnCfg.title = String(localized: "Unlock with Face ID")
        btnCfg.image = UIImage(systemName: "faceid")
        btnCfg.imagePadding = 8
        btnCfg.buttonSize = .large
        btnCfg.cornerStyle = .capsule
        unlockBtn.configuration = btnCfg
        unlockBtn.addAction(UIAction { [weak self] _ in
            self?.lock.authenticate()
        }, for: .touchUpInside)

        cardStack.axis = .vertical
        cardStack.alignment = .center
        cardStack.spacing = 18
        cardStack.addArrangedSubview(lockIcon)
        cardStack.addArrangedSubview(titleLabel)
        cardStack.addArrangedSubview(errorLabel)
        cardStack.addArrangedSubview(unlockBtn)
        cardStack.translatesAutoresizingMaskIntoConstraints = false
        cardStack.isHidden = true
        blurView.contentView.addSubview(cardStack)

        NSLayoutConstraint.activate([
            blurView.leadingAnchor.constraint(equalTo: leadingAnchor),
            blurView.trailingAnchor.constraint(equalTo: trailingAnchor),
            blurView.topAnchor.constraint(equalTo: topAnchor),
            blurView.bottomAnchor.constraint(equalTo: bottomAnchor),

            cardStack.centerXAnchor.constraint(equalTo: blurView.contentView.centerXAnchor),
            cardStack.centerYAnchor.constraint(equalTo: blurView.contentView.centerYAnchor),
            cardStack.leadingAnchor.constraint(greaterThanOrEqualTo: blurView.contentView.leadingAnchor, constant: 24),
            cardStack.trailingAnchor.constraint(lessThanOrEqualTo: blurView.contentView.trailingAnchor, constant: -24),
        ])

        cancellable = lock.objectWillChange
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                DispatchQueue.main.async { self?.render() }
            }
        render(animated: false)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    private func render(animated: Bool = true) {
        let showBlur = lock.showsPrivacyCurtain || lock.isLocked
        isUserInteractionEnabled = showBlur
        cardStack.isHidden = !lock.isLocked
        if let error = lock.authError, !error.isEmpty {
            errorLabel.text = error
            errorLabel.isHidden = false
        } else {
            errorLabel.isHidden = true
        }

        if showBlur {
            blurView.isHidden = false
        }
        let apply = {
            self.blurView.alpha = showBlur ? 1 : 0
        }
        if animated, !UIAccessibility.isReduceMotionEnabled {
            UIView.animate(withDuration: showBlur ? 0.16 : 0.20, delay: 0, options: [.allowUserInteraction], animations: apply) { _ in
                if !self.lock.showsPrivacyCurtain && !self.lock.isLocked {
                    self.blurView.isHidden = true
                }
            }
        } else {
            apply()
            blurView.isHidden = !showBlur
        }
    }
}

private extension UIFont {
    func withTraits(_ traits: UIFontDescriptor.SymbolicTraits) -> UIFont {
        guard let desc = fontDescriptor.withSymbolicTraits(traits) else { return self }
        return UIFont(descriptor: desc, size: pointSize)
    }
}
