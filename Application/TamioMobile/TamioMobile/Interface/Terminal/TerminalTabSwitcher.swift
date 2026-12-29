//
//  TerminalTabSwitcher.swift
//  TamioMobile
//
//  Pure UIKit iGhostVT-inspired mobile terminal navigation chrome:
//  - Safari-style floating Liquid Glass bottom bar with swipe-to-switch capsule,
//    lock indicator, context menu, Find, and Snippets buttons.
//  - Live-thumbnail `UICollectionView` Tab Switcher grid across active SSH sessions.
//  - Copy Text, Copy as Image, and Export Text share sheet helpers.
//

import Combine
import SPIndicator
import SwiftUI
import TamioDesign
import TamioModule
import UIKit

struct TerminalFloatingBar: View {
    let title: String
    let subtitle: String
    let statusDotColor: UIColor
    let tabCount: Int
    let isLocked: Bool
    let isKeyboardLocked: Bool
    let isDarkBackground: Bool
    let onSwipePrevious: () -> Void
    let onSwipeNext: () -> Void
    let onBuildMenu: () -> [UIMenuElement]
    let onOpenSwitcher: () -> Void
    var onOpenThemes: (() -> Void)?
    var onToggleLock: (() -> Void)?
    var onOpenKeyboardEditor: (() -> Void)?

    var body: some View {
        TerminalFloatingBarBridge(
            title: title,
            subtitle: subtitle,
            statusDotColor: statusDotColor,
            tabCount: tabCount,
            isLocked: isLocked,
            isKeyboardLocked: isKeyboardLocked,
            isDarkBackground: isDarkBackground,
            onSwipePrevious: onSwipePrevious,
            onSwipeNext: onSwipeNext,
            onBuildMenu: onBuildMenu,
            onOpenSwitcher: onOpenSwitcher,
            onOpenThemes: onOpenThemes,
            onToggleLock: onToggleLock,
            onOpenKeyboardEditor: onOpenKeyboardEditor
        )
    }
}

private struct TerminalFloatingBarBridge: UIViewRepresentable {
    let title: String
    let subtitle: String
    let statusDotColor: UIColor
    let tabCount: Int
    let isLocked: Bool
    let isKeyboardLocked: Bool
    let isDarkBackground: Bool
    let onSwipePrevious: () -> Void
    let onSwipeNext: () -> Void
    let onBuildMenu: () -> [UIMenuElement]
    let onOpenSwitcher: () -> Void
    let onOpenThemes: (() -> Void)?
    let onToggleLock: (() -> Void)?
    let onOpenKeyboardEditor: (() -> Void)?

    func makeUIView(context _: Context) -> TerminalFloatingBarUIView {
        TerminalFloatingBarUIView()
    }

    func updateUIView(_ uiView: TerminalFloatingBarUIView, context _: Context) {
        uiView.configure(
            title: title,
            subtitle: subtitle,
            statusDotColor: statusDotColor,
            tabCount: tabCount,
            isLocked: isLocked,
            isKeyboardLocked: isKeyboardLocked,
            isDarkBackground: isDarkBackground,
            onSwipePrevious: onSwipePrevious,
            onSwipeNext: onSwipeNext,
            onBuildMenu: onBuildMenu,
            onOpenSwitcher: onOpenSwitcher,
            onOpenThemes: onOpenThemes,
            onToggleLock: onToggleLock,
            onOpenKeyboardEditor: onOpenKeyboardEditor
        )
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView _: TerminalFloatingBarUIView, context _: Context) -> CGSize? {
        CGSize(width: proposal.width ?? 360, height: 44 + RX.Space.s2 * 2)
    }
}

/// iGhostVT-inspired compact bottom bar: swipeable title capsule, `...` tab menu,
/// and `square.on.square` switcher with its count badge mounted outside the glass
/// container so Liquid Glass never draws over the badge.
@MainActor
private final class TerminalFloatingBarUIView: UIView, UIContextMenuInteractionDelegate {
    private let glassContainer = RXGlassContainerView(spacing: 10)
    private let capsuleSurface = RXGlassSurfaceView(style: .regular, cornerRadius: 22, interactive: true)
    private let capsuleControl = UIControl()
    private let statusDot = UIView()
    private let stateIcon = UIImageView()
    private let titleLabel = UILabel()
    private let subtitleLabel = UILabel()
    private let moreBtn = UIButton(type: .system)
    private let switcherBtn = UIButton(type: .system)
    private let countBadge = TerminalTabCountBadgeView()

    private var onSwipePrevious: (() -> Void)?
    private var onSwipeNext: (() -> Void)?
    private var onBuildMenu: (() -> [UIMenuElement])?
    private var onOpenSwitcher: (() -> Void)?
    private var onOpenThemes: (() -> Void)?
    private var onToggleLock: (() -> Void)?
    private var onOpenKeyboardEditor: (() -> Void)?
    private var isLocked = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        setupUI()
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    private func setupUI() {
        capsuleSurface.isCapsule = true
        capsuleSurface.translatesAutoresizingMaskIntoConstraints = false
        capsuleSurface.heightAnchor.constraint(equalToConstant: 44).isActive = true

        capsuleControl.translatesAutoresizingMaskIntoConstraints = false
        capsuleControl.addAction(UIAction { [weak self] _ in
            HapticsPreference.impact()
            self?.onOpenSwitcher?()
        }, for: .touchUpInside)
        capsuleControl.addInteraction(UIContextMenuInteraction(delegate: self))
        let pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
        capsuleControl.addGestureRecognizer(pan)

        statusDot.layer.cornerRadius = 3.5
        statusDot.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            statusDot.widthAnchor.constraint(equalToConstant: 7),
            statusDot.heightAnchor.constraint(equalToConstant: 7),
        ])

        stateIcon.preferredSymbolConfiguration = .init(pointSize: 11, weight: .semibold)
        stateIcon.contentMode = .scaleAspectFit
        stateIcon.setContentHuggingPriority(.required, for: .horizontal)
        stateIcon.setContentCompressionResistancePriority(.required, for: .horizontal)

        titleLabel.font = .systemFont(ofSize: 13.5, weight: .semibold)
        titleLabel.textColor = .label
        titleLabel.adjustsFontSizeToFitWidth = true
        titleLabel.minimumScaleFactor = 0.8
        titleLabel.lineBreakMode = .byTruncatingTail

        subtitleLabel.font = .monospacedSystemFont(ofSize: 10.5, weight: .regular)
        subtitleLabel.textColor = .secondaryLabel
        subtitleLabel.adjustsFontSizeToFitWidth = true
        subtitleLabel.minimumScaleFactor = 0.8
        subtitleLabel.lineBreakMode = .byTruncatingMiddle

        let textStack = UIStackView(arrangedSubviews: [titleLabel, subtitleLabel])
        textStack.axis = .vertical
        textStack.spacing = 0.5

        let row = UIStackView(arrangedSubviews: [statusDot, stateIcon, textStack])
        row.axis = .horizontal
        row.alignment = .center
        row.spacing = 7
        row.isUserInteractionEnabled = false
        row.translatesAutoresizingMaskIntoConstraints = false

        capsuleControl.addSubview(row)
        capsuleSurface.contentView.addSubview(capsuleControl)
        NSLayoutConstraint.activate([
            capsuleControl.leadingAnchor.constraint(equalTo: capsuleSurface.contentView.leadingAnchor),
            capsuleControl.trailingAnchor.constraint(equalTo: capsuleSurface.contentView.trailingAnchor),
            capsuleControl.topAnchor.constraint(equalTo: capsuleSurface.contentView.topAnchor),
            capsuleControl.bottomAnchor.constraint(equalTo: capsuleSurface.contentView.bottomAnchor),
            row.leadingAnchor.constraint(equalTo: capsuleControl.leadingAnchor, constant: 15),
            row.trailingAnchor.constraint(lessThanOrEqualTo: capsuleControl.trailingAnchor, constant: -15),
            row.centerYAnchor.constraint(equalTo: capsuleControl.centerYAnchor),
        ])

        let moreSymbol: String = if #available(iOS 26.0, *) { "ellipsis" } else { "ellipsis.circle" }
        configureCircleButton(moreBtn, symbol: moreSymbol, label: String(localized: "Tab Menu"))
        moreBtn.menu = UIMenu(children: [
            UIDeferredMenuElement.uncached { [weak self] completion in
                completion(self?.onBuildMenu?() ?? [])
            },
        ])
        moreBtn.showsMenuAsPrimaryAction = true

        configureCircleButton(switcherBtn, symbol: "square.on.square", label: String(localized: "Show All Tabs"))
        switcherBtn.addAction(UIAction { [weak self] _ in
            HapticsPreference.impact()
            self?.onOpenSwitcher?()
        }, for: .touchUpInside)

        let barStack = UIStackView(arrangedSubviews: [capsuleSurface, moreBtn, switcherBtn])
        barStack.axis = .horizontal
        barStack.alignment = .center
        barStack.spacing = 10
        barStack.translatesAutoresizingMaskIntoConstraints = false

        glassContainer.translatesAutoresizingMaskIntoConstraints = false
        glassContainer.contentView.addSubview(barStack)
        addSubview(glassContainer)

        countBadge.translatesAutoresizingMaskIntoConstraints = false
        addSubview(countBadge)

        NSLayoutConstraint.activate([
            glassContainer.leadingAnchor.constraint(equalTo: leadingAnchor, constant: RX.Space.s4),
            glassContainer.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -RX.Space.s4),
            glassContainer.topAnchor.constraint(equalTo: topAnchor, constant: RX.Space.s2),
            glassContainer.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -RX.Space.s2),
            barStack.leadingAnchor.constraint(equalTo: glassContainer.contentView.leadingAnchor),
            barStack.trailingAnchor.constraint(equalTo: glassContainer.contentView.trailingAnchor),
            barStack.topAnchor.constraint(equalTo: glassContainer.contentView.topAnchor),
            barStack.bottomAnchor.constraint(equalTo: glassContainer.contentView.bottomAnchor),

            countBadge.topAnchor.constraint(equalTo: switcherBtn.topAnchor, constant: -2),
            countBadge.trailingAnchor.constraint(equalTo: switcherBtn.trailingAnchor, constant: 2),
        ])
    }

    private func configureCircleButton(_ btn: UIButton, symbol: String, label: String) {
        var config: UIButton.Configuration = {
            if #available(iOS 26.0, *) { return .glass() }
            return .tinted()
        }()
        config.image = UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .medium))
        config.cornerStyle = .capsule
        config.baseForegroundColor = .label
        btn.configuration = config
        btn.accessibilityLabel = label
        btn.setContentHuggingPriority(.required, for: .horizontal)
        btn.setContentCompressionResistancePriority(.required, for: .horizontal)
        btn.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            btn.widthAnchor.constraint(equalToConstant: 44),
            btn.heightAnchor.constraint(equalToConstant: 44),
        ])
    }

    func configure(
        title: String,
        subtitle: String,
        statusDotColor: UIColor,
        tabCount: Int,
        isLocked: Bool,
        isKeyboardLocked: Bool,
        isDarkBackground: Bool,
        onSwipePrevious: @escaping () -> Void,
        onSwipeNext: @escaping () -> Void,
        onBuildMenu: @escaping () -> [UIMenuElement],
        onOpenSwitcher: @escaping () -> Void,
        onOpenThemes: (() -> Void)?,
        onToggleLock: (() -> Void)?,
        onOpenKeyboardEditor: (() -> Void)?
    ) {
        self.isLocked = isLocked
        self.onSwipePrevious = onSwipePrevious
        self.onSwipeNext = onSwipeNext
        self.onBuildMenu = onBuildMenu
        self.onOpenSwitcher = onOpenSwitcher
        self.onOpenThemes = onOpenThemes
        self.onToggleLock = onToggleLock
        self.onOpenKeyboardEditor = onOpenKeyboardEditor

        overrideUserInterfaceStyle = isDarkBackground ? .dark : .light
        statusDot.backgroundColor = statusDotColor
        titleLabel.text = title
        subtitleLabel.text = subtitle
        subtitleLabel.isHidden = subtitle.isEmpty
        countBadge.isHidden = tabCount <= 1
        countBadge.setCount(tabCount)
        switcherBtn.accessibilityValue = tabCount > 1 ? "\(tabCount)" : nil

        if isLocked {
            stateIcon.isHidden = false
            stateIcon.image = UIImage(systemName: "lock.fill")
            stateIcon.tintColor = .systemOrange
        } else if isKeyboardLocked {
            stateIcon.isHidden = false
            stateIcon.image = UIImage(systemName: "keyboard.chevron.compact.down")
            stateIcon.tintColor = .tintColor
        } else {
            stateIcon.isHidden = true
        }
    }

    @objc private func handlePan(_ gesture: UIPanGestureRecognizer) {
        let tx = gesture.translation(in: self).x
        switch gesture.state {
        case .changed:
            let clamped = max(-80, min(80, tx))
            capsuleSurface.transform = CGAffineTransform(translationX: clamped * 0.25, y: 0)
        case .ended, .cancelled:
            UIView.animate(withDuration: 0.26, delay: 0, usingSpringWithDamping: 0.85, initialSpringVelocity: 0.3) {
                self.capsuleSurface.transform = .identity
            }
            if tx < -44 {
                HapticsPreference.impact()
                onSwipeNext?()
            } else if tx > 44 {
                HapticsPreference.impact()
                onSwipePrevious?()
            }
        default:
            break
        }
    }

    func contextMenuInteraction(_: UIContextMenuInteraction, configurationForMenuAtLocation _: CGPoint) -> UIContextMenuConfiguration? {
        UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
            guard let self else { return nil }
            var items: [UIMenuElement] = []
            if let onOpenThemes = self.onOpenThemes {
                items.append(UIAction(title: String(localized: "Themes & Engine…"), image: UIImage(systemName: "paintpalette")) { _ in onOpenThemes() })
            }
            if let onOpenKeyboardEditor = self.onOpenKeyboardEditor {
                items.append(UIAction(title: String(localized: "Customize Keyboard Bar…"), image: UIImage(systemName: "slider.horizontal.3")) { _ in onOpenKeyboardEditor() })
            }
            if let onToggleLock = self.onToggleLock {
                items.append(UIAction(
                    title: self.isLocked ? String(localized: "Unlock Tab") : String(localized: "Lock Tab"),
                    image: UIImage(systemName: self.isLocked ? "lock.open" : "lock.fill")
                ) { _ in onToggleLock() })
            }
            if UIDevice.current.userInterfaceIdiom == .pad {
                items.append(UIMenu(options: .displayInline, children: [
                    UIAction(title: String(localized: "New Window"), image: UIImage(systemName: "macwindow.badge.plus")) { _ in
                        UIApplication.shared.requestSceneSessionActivation(nil, userActivity: nil, options: nil)
                    },
                ]))
            }
            return UIMenu(children: items)
        }
    }
}

@MainActor
private final class TerminalTabCountBadgeView: UIView {
    private let label = UILabel()

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        accessibilityElementsHidden = true
        backgroundColor = .tintColor
        layer.cornerRadius = 9
        layer.cornerCurve = .continuous

        label.font = .monospacedDigitSystemFont(ofSize: 10.5, weight: .bold)
        label.textColor = .white
        label.textAlignment = .center
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 18),
            widthAnchor.constraint(greaterThanOrEqualToConstant: 18),
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4.5),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4.5),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    override func tintColorDidChange() {
        super.tintColorDidChange()
        backgroundColor = .tintColor
    }

    func setCount(_ count: Int) {
        label.rxSetNumericText("\(count)")
    }
}

struct TerminalTabSwitcherSheet: View {
    let activeID: UUID
    let onSelect: (TerminalContext) -> Void
    let onNewSession: () -> Void
    var onCloseAll: (() -> Void)?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        TerminalTabSwitcherBridge(
            activeID: activeID,
            onSelect: onSelect,
            onNewSession: onNewSession,
            onCloseAll: onCloseAll,
            onClose: { dismiss() }
        )
        .ignoresSafeArea()
    }
}

private struct TerminalTabSwitcherBridge: UIViewControllerRepresentable {
    let activeID: UUID
    let onSelect: (TerminalContext) -> Void
    let onNewSession: () -> Void
    let onCloseAll: (() -> Void)?
    let onClose: () -> Void

    func makeUIViewController(context _: Context) -> UINavigationController {
        let vc = TerminalTabSwitcherViewController(
            activeID: activeID,
            onSelect: onSelect,
            onNewSession: onNewSession,
            onCloseAll: onCloseAll,
            onClose: onClose
        )
        return UINavigationController(rootViewController: vc)
    }

    func updateUIViewController(_: UINavigationController, context _: Context) {}
}

@MainActor
private final class TerminalTabSwitcherViewController: UIViewController, UICollectionViewDataSource, UICollectionViewDelegate {
    private let manager = TerminalManager.shared
    private let activeID: UUID
    private let onSelect: (TerminalContext) -> Void
    private let onNewSession: () -> Void
    private let onCloseAll: (() -> Void)?
    private let onClose: () -> Void

    private var thumbnails: [UUID: UIImage] = [:]
    private var cancellable: AnyCancellable?
    private lazy var collectionView: UICollectionView = {
        let cv = UICollectionView(frame: .zero, collectionViewLayout: makeLayout())
        cv.backgroundColor = .systemGroupedBackground
        cv.alwaysBounceVertical = true
        cv.dataSource = self
        cv.delegate = self
        cv.applySoftTopEdgeEffect()
        cv.register(TerminalTabCardCell.self, forCellWithReuseIdentifier: TerminalTabCardCell.reuseID)
        cv.translatesAutoresizingMaskIntoConstraints = false
        return cv
    }()

    init(
        activeID: UUID,
        onSelect: @escaping (TerminalContext) -> Void,
        onNewSession: @escaping () -> Void,
        onCloseAll: (() -> Void)?,
        onClose: @escaping () -> Void
    ) {
        self.activeID = activeID
        self.onSelect = onSelect
        self.onNewSession = onNewSession
        self.onCloseAll = onCloseAll
        self.onClose = onClose
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemGroupedBackground
        view.addSubview(collectionView)
        NSLayoutConstraint.activate([
            collectionView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            collectionView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            collectionView.topAnchor.constraint(equalTo: view.topAnchor),
            collectionView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])

        navigationItem.leftBarButtonItem = UIBarButtonItem(title: String(localized: "Done"), style: .plain, target: self, action: #selector(handleDone))
        updateRightBarItems()

        captureThumbnails()
        updateTitle()
        cancellable = manager.$terminals
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.captureThumbnails()
                self?.updateTitle()
                self?.updateRightBarItems()
                self?.collectionView.reloadData()
            }
    }

    private func updateRightBarItems() {
        var rightItems: [UIBarButtonItem] = [
            UIBarButtonItem(image: UIImage(systemName: "plus"), style: .plain, target: self, action: #selector(handleNew)),
        ]
        if UIDevice.current.userInterfaceIdiom == .pad {
            rightItems.append(UIBarButtonItem(image: UIImage(systemName: "macwindow.badge.plus"), style: .plain, target: self, action: #selector(handleNewWindow)))
        }
        if manager.terminals.count > 1 {
            let menu = UIMenu(children: [
                UIAction(
                    title: String(localized: "Close All Sessions"),
                    image: UIImage(systemName: "xmark.circle"),
                    attributes: .destructive
                ) { [weak self] _ in
                    self?.confirmCloseAllSessions()
                },
            ])
            rightItems.append(UIBarButtonItem(image: UIImage(systemName: "ellipsis.circle"), menu: menu))
        }
        navigationItem.rightBarButtonItems = rightItems
    }

    private func confirmCloseAllSessions() {
        let performCloseAll = { [weak self] in
            guard let self else { return }
            let all = self.manager.terminals
            for term in all {
                term.processShutdown()
                TerminalManager.shared.end(for: term.id)
            }
            self.onClose()
            self.onCloseAll?()
        }
        if manager.terminals.allSatisfy(\.closed) {
            performCloseAll()
            return
        }
        UIBridge.requiresConfirmation(
            message: String(localized: "Close all open sessions?"),
            informative: String(localized: "Anything running in them is stopped."),
            confirmTitle: String(localized: "Close All"),
            destructive: true
        ) { yes in
            guard yes else { return }
            performCloseAll()
        }
    }

    private func makeLayout() -> UICollectionViewLayout {
        UICollectionViewCompositionalLayout { _, env in
            let w = env.container.effectiveContentSize.width
            let cols = max(2, Int((w - 32 + RX.Space.s3) / (156 + RX.Space.s3)))
            let item = NSCollectionLayoutItem(layoutSize: .init(widthDimension: .fractionalWidth(1.0 / CGFloat(cols)), heightDimension: .absolute(162)))
            let group = NSCollectionLayoutGroup.horizontal(layoutSize: .init(widthDimension: .fractionalWidth(1), heightDimension: .absolute(162)), repeatingSubitem: item, count: cols)
            group.interItemSpacing = .fixed(RX.Space.s3)
            let sec = NSCollectionLayoutSection(group: group)
            sec.interGroupSpacing = RX.Space.s3
            sec.contentInsets = NSDirectionalEdgeInsets(top: RX.Space.s4, leading: RX.Space.s4, bottom: RX.Space.s4, trailing: RX.Space.s4)
            return sec
        }
    }

    private func updateTitle() {
        title = String(localized: "Terminal Tabs (\(manager.terminals.count))")
    }

    private func captureThumbnails() {
        for context in manager.terminals where thumbnails[context.id] == nil {
            if let image = context.termInterface.snapshotImage() {
                thumbnails[context.id] = image
            }
        }
    }

    func collectionView(_: UICollectionView, numberOfItemsInSection _: Int) -> Int {
        manager.terminals.count
    }

    func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        let cell = collectionView.dequeueReusableCell(withReuseIdentifier: TerminalTabCardCell.reuseID, for: indexPath) as! TerminalTabCardCell
        let context = manager.terminals[indexPath.item]
        cell.configure(context: context, image: thumbnails[context.id], isSelected: context.id == activeID) {
            TerminalManager.shared.end(for: context.id)
        }
        return cell
    }

    func collectionView(_: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        let context = manager.terminals[indexPath.item]
        onSelect(context)
        onClose()
    }

    @objc private func handleDone() { onClose() }
    @objc private func handleNew() { onClose(); onNewSession() }
    @objc private func handleNewWindow() {
        onClose()
        UIApplication.shared.requestSceneSessionActivation(nil, userActivity: nil, options: nil)
    }
}

@MainActor
private final class TerminalTabCardCell: UICollectionViewCell {
    static let reuseID = "TerminalTabCardCell"

    private let dot = UIView()
    private let nameLabel = UILabel()
    private let closeBtn = UIButton(type: .system)
    private let thumbView = UIImageView()
    private let placeholderBg = UIView()
    private let placeholderIcon = UIImageView(image: UIImage(systemName: "terminal"))
    private var onKill: (() -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        contentView.layer.cornerRadius = RX.Radius.card
        contentView.layer.cornerCurve = .continuous
        contentView.clipsToBounds = true
        contentView.layer.borderWidth = 0.75
        contentView.layer.borderColor = RXNativeColor.hairline.cgColor
        contentView.backgroundColor = RXNativeColor.surface

        dot.layer.cornerRadius = 3.5
        dot.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([dot.widthAnchor.constraint(equalToConstant: 7), dot.heightAnchor.constraint(equalToConstant: 7)])

        nameLabel.font = .systemFont(ofSize: 12, weight: .semibold)
        nameLabel.textColor = RXNativeColor.ink
        nameLabel.lineBreakMode = .byTruncatingTail

        closeBtn.setImage(UIImage(systemName: "xmark", withConfiguration: UIImage.SymbolConfiguration(pointSize: 11, weight: .semibold)), for: .normal)
        closeBtn.tintColor = RXNativeColor.inkSecondary
        closeBtn.addAction(UIAction { [weak self] _ in self?.onKill?() }, for: .touchUpInside)
        closeBtn.setContentHuggingPriority(.required, for: .horizontal)

        let header = UIStackView(arrangedSubviews: [dot, nameLabel, closeBtn])
        header.axis = .horizontal
        header.alignment = .center
        header.spacing = 6
        header.isLayoutMarginsRelativeArrangement = true
        header.layoutMargins = UIEdgeInsets(top: 6, left: 10, bottom: 6, right: 8)
        header.backgroundColor = RXNativeColor.surface
        header.translatesAutoresizingMaskIntoConstraints = false

        placeholderBg.backgroundColor = UIColor(red: 0.086, green: 0.090, blue: 0.102, alpha: 1)
        placeholderIcon.tintColor = UIColor(white: 0.55, alpha: 1)
        placeholderIcon.preferredSymbolConfiguration = .init(pointSize: 24)
        placeholderIcon.translatesAutoresizingMaskIntoConstraints = false
        placeholderBg.addSubview(placeholderIcon)
        placeholderIcon.centerXAnchor.constraint(equalTo: placeholderBg.centerXAnchor).isActive = true
        placeholderIcon.centerYAnchor.constraint(equalTo: placeholderBg.centerYAnchor).isActive = true

        thumbView.contentMode = .scaleAspectFill
        thumbView.clipsToBounds = true
        thumbView.translatesAutoresizingMaskIntoConstraints = false
        placeholderBg.translatesAutoresizingMaskIntoConstraints = false

        contentView.addSubview(header)
        contentView.addSubview(placeholderBg)
        contentView.addSubview(thumbView)
        NSLayoutConstraint.activate([
            header.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            header.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            header.topAnchor.constraint(equalTo: contentView.topAnchor),
            header.heightAnchor.constraint(equalToConstant: 34),

            placeholderBg.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            placeholderBg.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            placeholderBg.topAnchor.constraint(equalTo: header.bottomAnchor),
            placeholderBg.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),

            thumbView.leadingAnchor.constraint(equalTo: placeholderBg.leadingAnchor),
            thumbView.trailingAnchor.constraint(equalTo: placeholderBg.trailingAnchor),
            thumbView.topAnchor.constraint(equalTo: placeholderBg.topAnchor),
            thumbView.bottomAnchor.constraint(equalTo: placeholderBg.bottomAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    func configure(context: TerminalContext, image: UIImage?, isSelected: Bool, onKill: @escaping () -> Void) {
        self.onKill = onKill
        dot.backgroundColor = context.closed ? RXNativeColor.warning : RXNativeColor.success
        nameLabel.text = context.machine.isNotPlaceholder() ? context.machine.name : context.navigationTitle
        thumbView.image = image
        thumbView.isHidden = (image == nil)
        contentView.layer.borderWidth = isSelected ? 2 : 0.75
        contentView.layer.borderColor = (isSelected ? RXNativeColor.accent : RXNativeColor.hairline).cgColor
    }
}

@MainActor
enum TerminalExportHelper {
    static func copyText(from context: TerminalContext) {
        let text = context.termInterface.readViewportText() ?? context.termInterface.readTranscript()
        guard !text.isEmpty else {
            UIBridge.presentError(with: String(localized: "There is no terminal text to copy yet."))
            return
        }
        UIBridge.sendPasteboard(str: text)
    }

    static func copyImage(from context: TerminalContext) {
        guard let image = context.termInterface.snapshotImage() else {
            UIBridge.presentError(with: String(localized: "Could not capture terminal snapshot."))
            return
        }
        UIPasteboard.general.image = image
        let indicator = SPIndicatorView(title: String(localized: "Copied Image"), preset: .done)
        indicator.presentWindow = UIWindow.shutUpKeyWindow
        indicator.present(haptic: .success, completion: nil)
    }

    static func exportTranscript(from context: TerminalContext) {
        let text = context.termInterface.readTranscript()
        guard !text.isEmpty else {
            UIBridge.presentError(with: String(localized: "There is no terminal output to export yet."))
            return
        }
        let safeName = (context.machine.isNotPlaceholder() ? context.machine.name : "terminal")
            .replacingOccurrences(of: "/", with: "-")
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(safeName)-transcript.txt")
        do {
            try text.write(to: url, atomically: true, encoding: .utf8)
            let activity = UIActivityViewController(activityItems: [url], applicationActivities: nil)
            if let presenter = UIWindow.shutUpKeyWindow?.topMostViewController {
                activity.popoverPresentationController?.sourceView = presenter.view
                activity.popoverPresentationController?.sourceRect = CGRect(
                    x: presenter.view.bounds.midX, y: presenter.view.bounds.midY, width: 1, height: 1
                )
                presenter.present(activity, animated: true)
            }
        } catch {
            UIBridge.presentError(with: error.localizedDescription)
        }
    }
}
