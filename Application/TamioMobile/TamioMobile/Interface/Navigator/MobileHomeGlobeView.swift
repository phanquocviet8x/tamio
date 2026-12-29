//
//  MobileHomeGlobeView.swift
//  TamioMobile
//
//  Native iOS / iPadOS region visualization for the Home Fleet Overview:
//  - `3D Globe` mode:
//    * On-demand Metal SceneKit 3D Earth using bundled NASA Blue Marble (day)
//      and Black Marble (night city lights), Fresnel atmospheric glow, 3D
//      geodesic arcs, glowing beacons, billboard region badges, inertia drag
//      rotation, pinch-to-zoom, and +/-/World controls. Renders only during
//      interactions or data updates (0 FPS while idle) to prevent thermal
//      throttling during long Home sessions.
//  - `Map` mode:
//    * Interactive NASA 360° flat world map with automatic VPS fleet framing,
//      seamless horizontal wrapping, strictly in-place zoom down to 1.0x full
//      world, great-circle arcs, and clickable region badges.
//

import CoreLocation
import Foundation
import MachineStatusView
import SceneKit
import simd
import TamioDesign
import TamioModule
import UIKit

// MARK: - Map Presentation Style

enum HomeGlobeStyle: String, CaseIterable, Identifiable, Sendable {
    case globe
    case map

    static let storageKey = "sb.moe.tamio.homeGlobeStyle"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .globe: String(localized: "3D Globe")
        case .map: String(localized: "Map")
        }
    }
}

// Shared `FleetRegionSummary` & `FleetRegionCatalog` live in `MachineStatusView`.

// MARK: - Unified Zoom Command Channel

enum GlobeZoomAction: Equatable {
    case zoomIn
    case zoomOut
    case worldOverview
}

private struct GlobeZoomCommand: Equatable {
    let id: Int
    let action: GlobeZoomAction
}

/// Keeps animation work tied strictly to an active gesture or camera transition
/// via UIKit's native `CADisplayLink` (aligned to 60/120Hz ProMotion) so the
/// 3D globe leaves Metal completely idle between interactions.
@MainActor
private final class GlobeMotion: NSObject {
    private var displayLink: CADisplayLink?
    private var lastTimestamp: CFTimeInterval = 0
    private var stepHandler: ((TimeInterval) -> Bool)?

    func start(_ step: @escaping (TimeInterval) -> Bool) {
        stepHandler = step
        guard displayLink == nil else { return }
        lastTimestamp = CACurrentMediaTime()
        let link = CADisplayLink(target: self, selector: #selector(handleTick(_:)))
        link.add(to: .main, forMode: .common)
        displayLink = link
    }

    func stop() {
        displayLink?.invalidate()
        displayLink = nil
        stepHandler = nil
    }

    @objc private func handleTick(_ link: CADisplayLink) {
        guard let stepHandler else {
            stop()
            return
        }
        let now = link.timestamp
        let elapsed = lastTimestamp > 0 ? now - lastTimestamp : (1.0 / 60.0)
        lastTimestamp = now
        let keepRunning = stepHandler(min(0.05, max(0.001, elapsed)))
        if !keepRunning {
            stop()
        }
    }
}

// MARK: - Pure UIKit Globe / Map Switcher Container

@MainActor
final class MobileHomeGlobeMapUIView: UIView {
    var onSelectRegion: ((String) -> Void)?

    private var regions: [FleetRegionSummary] = []
    private var style: HomeGlobeStyle = .globe
    private var selectedRegionCode: String?
    private var resetToken = 0
    private var isVisible = true
    private var zoomCommand: GlobeZoomCommand?
    private var nextZoomID = 1

    private var globeContainer: UIView?
    private var backdropView: MobileEarthSpaceBackdropUIView?
    private var globeView: SCNView?
    private var globeController: MobileGlobeEarthController?
    private var flatMapView: MobileFlatMapUIView?
    private let zoomPill = MobileGlobeZoomPillView()
    private var activeStyle: HomeGlobeStyle?
    nonisolated(unsafe) private var reduceMotionObserver: NSObjectProtocol?

    private var isDarkMode: Bool { traitCollection.userInterfaceStyle == .dark }
    private var reduceMotion: Bool { UIAccessibility.isReduceMotionEnabled }

    override init(frame: CGRect) {
        super.init(frame: frame)
        clipsToBounds = true
        layer.cornerRadius = 12
        layer.cornerCurve = .continuous
        layer.borderWidth = 0.6

        zoomPill.translatesAutoresizingMaskIntoConstraints = false
        zoomPill.onZoom = { [weak self] action in
            self?.handleZoom(action)
        }
        addSubview(zoomPill)
        NSLayoutConstraint.activate([
            zoomPill.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            zoomPill.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -10),
        ])

        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (self: MobileHomeGlobeMapUIView, _) in
            self.refreshAppearanceAndData()
        }
        reduceMotionObserver = NotificationCenter.default.addObserver(
            forName: UIAccessibility.reduceMotionStatusDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.refreshAppearanceAndData() }
        }
        updateBorderColor()
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    deinit {
        if let reduceMotionObserver {
            NotificationCenter.default.removeObserver(reduceMotionObserver)
        }
    }

    override func willMove(toWindow newWindow: UIWindow?) {
        super.willMove(toWindow: newWindow)
        if newWindow == nil {
            globeController?.stopMotion()
            flatMapView?.teardown()
        }
    }

    func apply(
        regions: [FleetRegionSummary],
        style: HomeGlobeStyle,
        selectedRegionCode: String?,
        resetToken: Int,
        isVisible: Bool
    ) {
        self.regions = regions
        self.style = style
        self.selectedRegionCode = selectedRegionCode
        self.resetToken = resetToken
        self.isVisible = isVisible
        ensureActiveViewport(animated: activeStyle != nil && activeStyle != style && !reduceMotion)
        refreshAppearanceAndData()
    }

    private func handleZoom(_ action: GlobeZoomAction) {
        if action == .worldOverview, let selected = selectedRegionCode {
            onSelectRegion?(selected)
        }
        zoomCommand = GlobeZoomCommand(id: nextZoomID, action: action)
        nextZoomID += 1
        refreshAppearanceAndData()
    }

    private func ensureActiveViewport(animated: Bool) {
        guard activeStyle != style else { return }
        let oldView: UIView? = (activeStyle == .globe) ? globeContainer : flatMapView
        activeStyle = style

        let incoming: UIView
        if style == .globe {
            let container = UIView()
            container.translatesAutoresizingMaskIntoConstraints = false
            let backdrop = MobileEarthSpaceBackdropUIView()
            backdrop.translatesAutoresizingMaskIntoConstraints = false
            let scn = SCNView(frame: .zero, options: nil)
            scn.isOpaque = false
            scn.backgroundColor = .clear
            scn.antialiasingMode = .multisampling2X
            scn.autoenablesDefaultLighting = false
            // Render strictly on demand so sitting on Home costs 0 GPU frames/sec.
            scn.rendersContinuously = false
            scn.isPlaying = false
            scn.preferredFramesPerSecond = 60
            scn.isJitteringEnabled = false
            scn.translatesAutoresizingMaskIntoConstraints = false

            let controller = MobileGlobeEarthController { [weak self] code in
                self?.onSelectRegion?(code)
            }
            controller.configure(view: scn, isDark: isDarkMode, regions: regions, reduceMotion: reduceMotion)
            let pan = UIPanGestureRecognizer(target: controller, action: #selector(MobileGlobeEarthController.handlePan(_:)))
            let pinch = UIPinchGestureRecognizer(target: controller, action: #selector(MobileGlobeEarthController.handlePinch(_:)))
            let tap = UITapGestureRecognizer(target: controller, action: #selector(MobileGlobeEarthController.handleTap(_:)))
            scn.addGestureRecognizer(pan)
            scn.addGestureRecognizer(pinch)
            scn.addGestureRecognizer(tap)

            container.addSubview(backdrop)
            container.addSubview(scn)
            insertSubview(container, belowSubview: zoomPill)
            NSLayoutConstraint.activate([
                container.leadingAnchor.constraint(equalTo: leadingAnchor),
                container.trailingAnchor.constraint(equalTo: trailingAnchor),
                container.topAnchor.constraint(equalTo: topAnchor),
                container.bottomAnchor.constraint(equalTo: bottomAnchor),
                backdrop.leadingAnchor.constraint(equalTo: container.leadingAnchor),
                backdrop.trailingAnchor.constraint(equalTo: container.trailingAnchor),
                backdrop.topAnchor.constraint(equalTo: container.topAnchor),
                backdrop.bottomAnchor.constraint(equalTo: container.bottomAnchor),
                scn.leadingAnchor.constraint(equalTo: container.leadingAnchor),
                scn.trailingAnchor.constraint(equalTo: container.trailingAnchor),
                scn.topAnchor.constraint(equalTo: container.topAnchor),
                scn.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            ])
            globeContainer = container
            backdropView = backdrop
            globeView = scn
            globeController = controller
            incoming = container
        } else {
            let map = MobileFlatMapUIView()
            map.translatesAutoresizingMaskIntoConstraints = false
            map.onSelectRegion = { [weak self] code in
                self?.onSelectRegion?(code)
            }
            insertSubview(map, belowSubview: zoomPill)
            NSLayoutConstraint.activate([
                map.leadingAnchor.constraint(equalTo: leadingAnchor),
                map.trailingAnchor.constraint(equalTo: trailingAnchor),
                map.topAnchor.constraint(equalTo: topAnchor),
                map.bottomAnchor.constraint(equalTo: bottomAnchor),
            ])
            flatMapView = map
            incoming = map
        }

        let tearDownOld = { [weak self] in
            if oldView === self?.globeContainer {
                self?.globeController?.stopMotion()
                self?.globeView?.rendersContinuously = false
                self?.globeView?.isPlaying = false
                self?.globeView?.scene = nil
                self?.globeContainer?.removeFromSuperview()
                self?.globeContainer = nil
                self?.backdropView = nil
                self?.globeView = nil
                self?.globeController = nil
            } else if oldView === self?.flatMapView {
                self?.flatMapView?.teardown()
                self?.flatMapView?.removeFromSuperview()
                self?.flatMapView = nil
            } else {
                oldView?.removeFromSuperview()
            }
        }

        if animated, let oldView {
            incoming.alpha = 0
            UIView.animate(withDuration: 0.22, delay: 0, options: [.curveEaseInOut, .allowUserInteraction]) {
                incoming.alpha = 1
                oldView.alpha = 0
            } completion: { _ in
                tearDownOld()
            }
        } else {
            tearDownOld()
        }
    }

    private func refreshAppearanceAndData() {
        updateBorderColor()
        zoomPill.updateAppearance(isDark: isDarkMode)
        if style == .globe {
            backdropView?.setDark(isDarkMode)
            globeController?.onSelectRegion = { [weak self] code in self?.onSelectRegion?(code) }
            globeController?.update(
                regions: regions,
                selectedRegionCode: selectedRegionCode,
                resetToken: resetToken,
                zoomCommand: zoomCommand,
                isDark: isDarkMode,
                reduceMotion: reduceMotion,
                isVisible: isVisible
            )
        } else {
            flatMapView?.onSelectRegion = { [weak self] code in self?.onSelectRegion?(code) }
            flatMapView?.apply(
                regions: regions,
                selectedRegionCode: selectedRegionCode,
                resetToken: resetToken,
                zoomCommand: zoomCommand,
                isDark: isDarkMode,
                reduceMotion: reduceMotion
            )
        }
    }

    private func updateBorderColor() {
        layer.borderColor = UIColor.label.withAlphaComponent(isDarkMode ? 0.12 : 0.08).cgColor
    }
}

@MainActor
private final class MobileGlobeZoomPillView: UIView {
    var onZoom: ((GlobeZoomAction) -> Void)?

    private let blurView = UIVisualEffectView(effect: UIBlurEffect(style: .systemUltraThinMaterial))
    private let borderLayer = CAShapeLayer()
    private let dividers: [UIView]

    override init(frame: CGRect) {
        let d1 = UIView()
        let d2 = UIView()
        dividers = [d1, d2]
        super.init(frame: frame)

        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = 0.20
        layer.shadowRadius = 6
        layer.shadowOffset = CGSize(width: 0, height: 2)

        blurView.clipsToBounds = true
        blurView.layer.cornerCurve = .continuous
        blurView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(blurView)

        borderLayer.fillColor = nil
        borderLayer.lineWidth = 0.6
        layer.addSublayer(borderLayer)

        let plusBtn = makeButton(systemImage: "plus", label: String(localized: "Zoom In"), action: .zoomIn)
        let minusBtn = makeButton(systemImage: "minus", label: String(localized: "Zoom Out"), action: .zoomOut)
        let worldBtn = makeButton(systemImage: "globe", label: String(localized: "World Overview"), action: .worldOverview)

        for d in dividers {
            d.translatesAutoresizingMaskIntoConstraints = false
            d.widthAnchor.constraint(equalToConstant: 0.5).isActive = true
            d.heightAnchor.constraint(equalToConstant: 14).isActive = true
        }

        let stack = UIStackView(arrangedSubviews: [plusBtn, d1, minusBtn, d2, worldBtn])
        stack.axis = .horizontal
        stack.alignment = .center
        stack.spacing = 1
        stack.translatesAutoresizingMaskIntoConstraints = false
        blurView.contentView.addSubview(stack)

        NSLayoutConstraint.activate([
            blurView.leadingAnchor.constraint(equalTo: leadingAnchor),
            blurView.trailingAnchor.constraint(equalTo: trailingAnchor),
            blurView.topAnchor.constraint(equalTo: topAnchor),
            blurView.bottomAnchor.constraint(equalTo: bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: blurView.contentView.leadingAnchor, constant: 4),
            stack.trailingAnchor.constraint(equalTo: blurView.contentView.trailingAnchor, constant: -4),
            stack.topAnchor.constraint(equalTo: blurView.contentView.topAnchor, constant: 3),
            stack.bottomAnchor.constraint(equalTo: blurView.contentView.bottomAnchor, constant: -3),
        ])
        updateAppearance(isDark: traitCollection.userInterfaceStyle == .dark)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        let radius = bounds.height * 0.5
        blurView.layer.cornerRadius = radius
        let path = UIBezierPath(roundedRect: bounds, cornerRadius: radius).cgPath
        borderLayer.frame = bounds
        borderLayer.path = path
        layer.shadowPath = path
    }

    func updateAppearance(isDark: Bool) {
        borderLayer.strokeColor = UIColor.white.withAlphaComponent(isDark ? 0.16 : 0.35).cgColor
        let sep = UIColor.separator.withAlphaComponent(0.35)
        for d in dividers { d.backgroundColor = sep }
    }

    private func makeButton(systemImage: String, label: String, action: GlobeZoomAction) -> UIButton {
        let btn = UIButton(type: .system)
        let cfg = UIImage.SymbolConfiguration(pointSize: 12, weight: .semibold)
        btn.setImage(UIImage(systemName: systemImage, withConfiguration: cfg), for: .normal)
        btn.tintColor = .label
        btn.accessibilityLabel = label
        btn.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            btn.widthAnchor.constraint(equalToConstant: 30),
            btn.heightAnchor.constraint(equalToConstant: 28),
        ])
        btn.addAction(UIAction { [weak self] _ in
            HapticsPreference.impact()
            self?.onZoom?(action)
        }, for: .touchUpInside)
        return btn
    }
}

@MainActor
private final class MobileEarthSpaceBackdropUIView: UIView {
    override class var layerClass: AnyClass { CAGradientLayer.self }

    private var gradient: CAGradientLayer { layer as! CAGradientLayer }

    override init(frame: CGRect) {
        super.init(frame: frame)
        gradient.type = .radial
        gradient.startPoint = CGPoint(x: 0.5, y: 0.5)
        gradient.endPoint = CGPoint(x: 1.0, y: 1.0)
        setDark(traitCollection.userInterfaceStyle == .dark)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    func setDark(_ isDark: Bool) {
        if isDark {
            gradient.colors = [
                UIColor(red: 0.06, green: 0.11, blue: 0.21, alpha: 1).cgColor,
                UIColor(red: 0.025, green: 0.04, blue: 0.08, alpha: 1).cgColor,
            ]
        } else {
            gradient.colors = [
                UIColor(red: 0.85, green: 0.91, blue: 0.98, alpha: 1).cgColor,
                UIColor(red: 0.72, green: 0.82, blue: 0.94, alpha: 1).cgColor,
            ]
        }
    }
}

// MARK: - On-Demand Metal SceneKit 3D Earth (0 FPS Idle, Full Gesture & Zoom Support)

@MainActor
private final class MobileGlobeEarthController: NSObject {
    @MainActor
    private final class RenderState {
        static let minCameraZ: CGFloat = 1.62
        static let defaultCameraZ: CGFloat = 3.45
        static let maxCameraZ: CGFloat = 5.80

        private let motion = GlobeMotion()
        private let pitchNode: SCNNode
        private let yawNode: SCNNode
        private let cameraNode: SCNNode

        private var yaw: CGFloat = .init(-116.0 * .pi / 180.0)
        private var pitch: CGFloat = .init(18.0 * .pi / 180.0)
        private var velocityYaw: CGFloat = 0
        private var velocityPitch: CGFloat = 0
        private var targetYaw: CGFloat?
        private var targetPitch: CGFloat?
        private var cameraZ: CGFloat = defaultCameraZ
        private var targetCameraZ: CGFloat = defaultCameraZ
        private var isDragging = false
        private var reduceMotion = false
        private var isVisible = true

        init(pitchNode: SCNNode, yawNode: SCNNode, cameraNode: SCNNode) {
            self.pitchNode = pitchNode
            self.yawNode = yawNode
            self.cameraNode = cameraNode
        }

        func setInitial(pitch: CGFloat, yaw: CGFloat, cameraZ: CGFloat, reduceMotion: Bool) {
            self.pitch = pitch
            self.yaw = yaw
            self.cameraZ = cameraZ
            targetCameraZ = cameraZ
            self.reduceMotion = reduceMotion
            applyImmediate(pitch: pitch, yaw: yaw, cameraZ: cameraZ)
        }

        func setFlags(reduceMotion: Bool, isVisible: Bool) {
            self.reduceMotion = reduceMotion
            self.isVisible = isVisible
            if isVisible {
                updateMotion()
            } else {
                motion.stop()
            }
        }

        func setTarget(pitch p: CGFloat, yaw y: CGFloat, cameraZ z: CGFloat) {
            velocityYaw = 0
            velocityPitch = 0
            let clampedZ = max(Self.minCameraZ, min(Self.maxCameraZ, z))
            targetCameraZ = clampedZ
            if reduceMotion {
                pitch = p
                yaw = y
                cameraZ = clampedZ
                targetPitch = nil
                targetYaw = nil
                applyImmediate(pitch: pitch, yaw: yaw, cameraZ: clampedZ)
            } else {
                targetPitch = p
                targetYaw = y
                updateMotion()
            }
        }

        func multiplyZoom(by factor: CGFloat, immediate: Bool = false) {
            let next = max(Self.minCameraZ, min(Self.maxCameraZ, (immediate ? cameraZ : targetCameraZ) * factor))
            targetCameraZ = next
            if immediate || reduceMotion {
                cameraZ = next
                applyImmediate(pitch: pitch, yaw: yaw, cameraZ: cameraZ)
            } else {
                updateMotion()
            }
        }

        func handleDrag(dx: CGFloat, dy: CGFloat) {
            isDragging = true
            targetYaw = nil
            targetPitch = nil
            velocityYaw = 0
            velocityPitch = 0
            let zoomScale = min(1.15, max(0.42, (cameraZ - 1.0) / 2.6))
            let sens: CGFloat = 0.0085 * zoomScale
            yaw += dx * sens
            pitch = max(-1.18, min(1.18, pitch + dy * sens))
            applyImmediate(pitch: pitch, yaw: yaw, cameraZ: cameraZ)
        }

        func handleDragEnded(vx: CGFloat, vy: CGFloat) {
            isDragging = false
            guard !reduceMotion else { return }
            let zoomScale = min(1.1, max(0.45, (cameraZ - 1.0) / 2.6))
            velocityYaw = max(-0.14, min(0.14, vx * 0.00014 * zoomScale))
            velocityPitch = max(-0.08, min(0.08, vy * 0.00014 * zoomScale))
            updateMotion()
        }

        private var hasMotion: Bool {
            cameraZ != targetCameraZ
                || (!isDragging && (targetYaw != nil || abs(velocityYaw) > 0.0003 || abs(velocityPitch) > 0.0003))
        }

        private func updateMotion() {
            guard isVisible, hasMotion else { return }
            motion.start { [weak self] elapsed in self?.stepFrame(elapsed) ?? false }
        }

        private func stepFrame(_ elapsed: TimeInterval) -> Bool {
            guard hasMotion else { return false }
            let dt = CGFloat(min(0.05, max(0.001, elapsed)))

            if abs(cameraZ - targetCameraZ) > 0.002 {
                cameraZ += (targetCameraZ - cameraZ) * min(1.0, dt * 7.5)
            } else {
                cameraZ = targetCameraZ
            }

            if !isDragging {
                if let ty = targetYaw, let tp = targetPitch {
                    let dy = shortestAngleDelta(from: yaw, to: ty)
                    let dp = tp - pitch
                    let step = min(1.0, dt * 6.5)
                    yaw += dy * step
                    pitch += dp * step
                    if abs(dy) < 0.002, abs(dp) < 0.002 {
                        yaw = ty
                        pitch = tp
                        targetYaw = nil
                        targetPitch = nil
                    }
                } else if abs(velocityYaw) > 0.0003 || abs(velocityPitch) > 0.0003 {
                    yaw += velocityYaw
                    pitch = max(-1.18, min(1.18, pitch + velocityPitch))
                    let decay = pow(0.91, dt * 60.0)
                    velocityYaw *= decay
                    velocityPitch *= decay
                }
            }

            applyImmediate(pitch: pitch, yaw: yaw, cameraZ: cameraZ)
            return hasMotion
        }

        private func applyImmediate(pitch: CGFloat, yaw: CGFloat, cameraZ: CGFloat) {
            SCNTransaction.begin()
            SCNTransaction.disableActions = true
            pitchNode.eulerAngles = SCNVector3(pitch, 0, 0)
            yawNode.eulerAngles = SCNVector3(0, yaw, 0)
            cameraNode.position = SCNVector3(0, 0, cameraZ)
            SCNTransaction.commit()
        }

        private func shortestAngleDelta(from current: CGFloat, to target: CGFloat) -> CGFloat {
            var d = (target - current).truncatingRemainder(dividingBy: .pi * 2)
            if d > .pi { d -= .pi * 2 }
            if d < -.pi { d += .pi * 2 }
            return d
        }
    }

    private struct BadgeCacheKey: Hashable {
            let code: String
            let countText: String
            let hasOnline: Bool
            let selected: Bool
        }

        var onSelectRegion: (String) -> Void
        private weak var scnView: SCNView?
        private let pitchNode = SCNNode()
        private let yawNode = SCNNode()
        private let cameraNode = SCNNode()
        private let earthSphereNode = SCNNode()
        private let atmosphereNode = SCNNode()
        private let arcsContainer = SCNNode()
        private let markersContainer = SCNNode()
        private let keyLight = SCNLight()
        private let ambientLight = SCNLight()
        private let renderState: RenderState

        private var lastRegions: [FleetRegionSummary] = []
        private var lastSelectedCode: String?
        private var lastResetToken = 0
        private var lastZoomCommandID = 0
        private var lastIsDark: Bool?
        private var lastPanTranslation: CGPoint = .zero
        private var textureTask: Task<Void, Never>?
        private var badgeCache: [BadgeCacheKey: UIImage] = [:]

        init(onSelectRegion: @escaping (String) -> Void) {
            self.onSelectRegion = onSelectRegion
            renderState = RenderState(pitchNode: pitchNode, yawNode: yawNode, cameraNode: cameraNode)
        }

        func configure(view: SCNView, isDark: Bool, regions: [FleetRegionSummary], reduceMotion: Bool) {
            scnView = view
            let scene = SCNScene()
            scene.background.contents = UIColor.clear

            let camera = SCNCamera()
            camera.fieldOfView = 36
            camera.projectionDirection = .vertical
            camera.zNear = 0.05
            camera.zFar = 30
            cameraNode.camera = camera
            cameraNode.position = SCNVector3(0, 0, RenderState.defaultCameraZ)
            scene.rootNode.addChildNode(cameraNode)

            let keyNode = SCNNode()
            keyLight.type = .directional
            keyLight.intensity = isDark ? 1020 : 1240
            keyLight.color = UIColor(red: 1.0, green: 0.99, blue: 0.96, alpha: 1)
            keyNode.light = keyLight
            keyNode.eulerAngles = SCNVector3(-0.32, 0.42, 0)
            scene.rootNode.addChildNode(keyNode)

            let fillNode = SCNNode()
            let fill = SCNLight()
            fill.type = .directional
            fill.intensity = 460
            fill.color = UIColor(red: 0.72, green: 0.86, blue: 1.0, alpha: 1)
            fillNode.light = fill
            fillNode.eulerAngles = SCNVector3(0.42, -0.82, 0)
            scene.rootNode.addChildNode(fillNode)

            let ambNode = SCNNode()
            ambientLight.type = .ambient
            ambientLight.intensity = isDark ? 560 : 680
            ambientLight.color = UIColor(red: 0.82, green: 0.90, blue: 1.0, alpha: 1)
            ambNode.light = ambientLight
            scene.rootNode.addChildNode(ambNode)

            let sphere = SCNSphere(radius: 1.0)
            sphere.segmentCount = 72
            earthSphereNode.geometry = sphere
            yawNode.addChildNode(earthSphereNode)

            let atmo = SCNSphere(radius: 1.015)
            atmo.segmentCount = 48
            let atmoMat = SCNMaterial()
            atmoMat.lightingModel = .constant
            atmoMat.diffuse.contents = UIColor.black
            atmoMat.isDoubleSided = false
            atmoMat.writesToDepthBuffer = false
            atmoMat.blendMode = .add
            atmoMat.shaderModifiers = [
                .fragment: """
                float ndotv = max(0.0, dot(normalize(_surface.normal), normalize(_surface.view)));
                float fresnel = pow(1.0 - ndotv, 2.8);
                float glow = fresnel * 0.68;
                _output.color = vec4(0.32 * glow, 0.72 * glow, 1.0 * glow, glow);
                """,
            ]
            atmo.firstMaterial = atmoMat
            atmosphereNode.geometry = atmo
            yawNode.addChildNode(atmosphereNode)

            yawNode.addChildNode(arcsContainer)
            yawNode.addChildNode(markersContainer)
            pitchNode.addChildNode(yawNode)
            scene.rootNode.addChildNode(pitchNode)

            applyTextures(isDark: isDark)
            lastIsDark = isDark

            let initialFocus = overviewAngles(for: regions)
            renderState.setInitial(
                pitch: initialFocus.pitch,
                yaw: initialFocus.yaw,
                cameraZ: RenderState.defaultCameraZ,
                reduceMotion: reduceMotion
            )

            view.scene = scene
            view.pointOfView = cameraNode
            rebuildOverlays(regions: regions, selectedCode: nil)
            lastRegions = regions
        }

        func update(
            regions: [FleetRegionSummary],
            selectedRegionCode: String?,
            resetToken: Int,
            zoomCommand: GlobeZoomCommand?,
            isDark: Bool,
            reduceMotion: Bool,
            isVisible: Bool
        ) {
            renderState.setFlags(reduceMotion: reduceMotion, isVisible: isVisible)

            if lastIsDark != isDark {
                lastIsDark = isDark
                keyLight.intensity = isDark ? 1020 : 1240
                ambientLight.intensity = isDark ? 560 : 680
                applyTextures(isDark: isDark)
            }

            let hadNoRegions = lastRegions.isEmpty
            let selectionChanged = selectedRegionCode != lastSelectedCode
            if regions != lastRegions || selectionChanged {
                rebuildOverlays(regions: regions, selectedCode: selectedRegionCode)
                lastRegions = regions
            }

            if hadNoRegions, !regions.isEmpty, selectedRegionCode == nil {
                let focus = overviewAngles(for: regions)
                renderState.setTarget(pitch: focus.pitch, yaw: focus.yaw, cameraZ: RenderState.defaultCameraZ)
            }

            if selectionChanged {
                lastSelectedCode = selectedRegionCode
                if let code = selectedRegionCode, let region = regions.first(where: { $0.code == code }) {
                    let angles = EarthGeoMath.earthRigAngles(focusingLat: region.latitude, lon: region.longitude)
                    renderState.setTarget(pitch: angles.pitch, yaw: angles.yaw, cameraZ: 2.35)
                } else {
                    let focus = overviewAngles(for: regions)
                    renderState.setTarget(pitch: focus.pitch, yaw: focus.yaw, cameraZ: RenderState.defaultCameraZ)
                }
            }

            if resetToken != lastResetToken {
                lastResetToken = resetToken
                if selectedRegionCode == nil {
                    let focus = overviewAngles(for: regions)
                    renderState.setTarget(pitch: focus.pitch, yaw: focus.yaw, cameraZ: RenderState.defaultCameraZ)
                }
            }

            if let cmd = zoomCommand, cmd.id != lastZoomCommandID {
                lastZoomCommandID = cmd.id
                switch cmd.action {
                case .zoomIn:
                    renderState.multiplyZoom(by: 0.76)
                case .zoomOut:
                    renderState.multiplyZoom(by: 1.32)
                case .worldOverview:
                    let focus = overviewAngles(for: regions)
                    renderState.setTarget(pitch: focus.pitch, yaw: focus.yaw, cameraZ: 4.15)
                }
            }
        }

        func stopMotion() {
            textureTask?.cancel()
            textureTask = nil
            renderState.setFlags(reduceMotion: false, isVisible: false)
        }

        @objc func handlePan(_ gesture: UIPanGestureRecognizer) {
            let trans = gesture.translation(in: gesture.view)
            switch gesture.state {
            case .began:
                lastPanTranslation = trans
            case .changed:
                let dx = trans.x - lastPanTranslation.x
                let dy = trans.y - lastPanTranslation.y
                lastPanTranslation = trans
                renderState.handleDrag(dx: dx, dy: dy)
            case .ended, .cancelled:
                let vel = gesture.velocity(in: gesture.view)
                renderState.handleDragEnded(vx: vel.x, vy: vel.y)
            default:
                break
            }
        }

        @objc func handlePinch(_ gesture: UIPinchGestureRecognizer) {
            guard gesture.state == .changed else { return }
            let scale = max(0.5, min(2.0, gesture.scale))
            renderState.multiplyZoom(by: 1.0 / scale, immediate: true)
            gesture.scale = 1.0
        }

        @objc func handleTap(_ gesture: UITapGestureRecognizer) {
            guard let view = scnView else { return }
            let pt = gesture.location(in: view)
            let hits = view.hitTest(pt, options: [.searchMode: SCNHitTestSearchMode.all.rawValue])
            for hit in hits {
                var node: SCNNode? = hit.node
                while let current = node {
                    if let name = current.name, name.hasPrefix("region.") {
                        HapticsPreference.impact()
                        onSelectRegion(String(name.dropFirst("region.".count)))
                        return
                    }
                    node = current.parent
                }
            }
        }

        private func overviewAngles(for regions: [FleetRegionSummary]) -> (pitch: CGFloat, yaw: CGFloat) {
            let coords = regions.map { (lat: $0.latitude, lon: $0.longitude) }
            if let center = EarthGeoMath.centroid(of: coords) {
                // Keep wide multi-continent centroids off the polar cap so southern nodes stay visible.
                let lat = max(-32.0, min(42.0, center.lat))
                return EarthGeoMath.earthRigAngles(focusingLat: lat, lon: center.lon)
            }
            return EarthGeoMath.earthRigAngles(focusingLat: 22.0, lon: 118.0)
        }

        private func applyTextures(isDark: Bool) {
            textureTask?.cancel()
            textureTask = nil
            if let cached = EarthTextureCache.shared.cachedTextures(isDark: isDark, maxPixelSize: 1024) {
                applyTexturePack(cached)
                return
            }
            let placeholder = SCNMaterial()
            placeholder.lightingModel = .phong
            placeholder.diffuse.contents = isDark
                ? UIColor(red: 0.08, green: 0.16, blue: 0.30, alpha: 1)
                : UIColor(red: 0.25, green: 0.52, blue: 0.82, alpha: 1)
            earthSphereNode.geometry?.materials = [placeholder]
            textureTask = Task { @MainActor [weak self] in
                let pack = await EarthTextureCache.shared.loadTexturesAsync(isDark: isDark, maxPixelSize: 1024)
                guard !Task.isCancelled, let self, lastIsDark == isDark else { return }
                applyTexturePack(pack)
            }
        }

        private func applyTexturePack(_ pack: EarthTexturePack) {
            let mat = SCNMaterial()
            mat.lightingModel = .phong
            mat.diffuse.contents = pack.diffuse
            EarthGeoMath.configureCrispSampling(mat.diffuse, maxAnisotropy: 4)
            if let normal = pack.normal {
                mat.normal.contents = normal
                mat.normal.intensity = 0.55
                EarthGeoMath.configureCrispSampling(mat.normal, maxAnisotropy: 4)
            }
            mat.specular.contents = pack.specular
            mat.specular.intensity = 0.24
            EarthGeoMath.configureCrispSampling(mat.specular, maxAnisotropy: 4)
            mat.shininess = 0.18
            if let emission = pack.emission {
                mat.emission.contents = emission
                mat.emission.intensity = 1.65
                EarthGeoMath.configureCrispSampling(mat.emission, maxAnisotropy: 4)
            }
            earthSphereNode.geometry?.materials = [mat]
        }

        private func rebuildOverlays(regions: [FleetRegionSummary], selectedCode: String?) {
            markersContainer.childNodes.forEach { $0.removeFromParentNode() }
            arcsContainer.childNodes.forEach { $0.removeFromParentNode() }

            let online = regions.filter(\.hasOnline)
            if online.count >= 2 {
                let anchor = online[0]
                let arcMat = SCNMaterial()
                arcMat.lightingModel = .constant
                arcMat.diffuse.contents = UIColor(red: 0.42, green: 0.80, blue: 1.0, alpha: 0.88)

                for target in online.dropFirst().prefix(6) {
                    let pts = EarthGeoMath.geodesicPoints(
                        fromLat: anchor.latitude, fromLon: anchor.longitude,
                        toLat: target.latitude, toLon: target.longitude,
                        radius: 1.008,
                        liftHeight: 0.10,
                        steps: 36
                    )
                    let tube = EarthGeoMath.makeTubeGeometry(points: pts, radius: 0.0038, radialSegments: 6)
                    tube.materials = [arcMat]
                    arcsContainer.addChildNode(SCNNode(geometry: tube))
                }
            }

            let hitMat = SCNMaterial()
            hitMat.colorBufferWriteMask = []
            hitMat.writesToDepthBuffer = false

            for region in regions {
                let isSelected = region.code == selectedCode
                let root = SCNNode()
                root.name = "region.\(region.code)"
                let surfacePos = EarthGeoMath.position(lat: region.latitude, lon: region.longitude, radius: 1.012)
                root.position = surfacePos

                let tint: UIColor = region.hasOnline
                    ? (isSelected
                        ? UIColor(red: 0.58, green: 0.56, blue: 1.0, alpha: 1.0)
                        : UIColor(red: 0.36, green: 0.80, blue: 1.0, alpha: 1.0))
                    : UIColor.systemGray

                let dotGeo = SCNSphere(radius: isSelected ? 0.024 : 0.018)
                dotGeo.segmentCount = 16
                let dotMat = SCNMaterial()
                dotMat.lightingModel = .constant
                dotMat.diffuse.contents = tint
                dotGeo.materials = [dotMat]
                root.addChildNode(SCNNode(geometry: dotGeo))

                let hitGeo = SCNSphere(radius: 0.055)
                hitGeo.segmentCount = 8
                hitGeo.materials = [hitMat]
                root.addChildNode(SCNNode(geometry: hitGeo))

                if region.hasOnline {
                    let haloGeo = SCNSphere(radius: isSelected ? 0.042 : 0.032)
                    haloGeo.segmentCount = 16
                    let haloMat = SCNMaterial()
                    haloMat.lightingModel = .constant
                    haloMat.diffuse.contents = tint.withAlphaComponent(0.32)
                    haloMat.writesToDepthBuffer = false
                    haloGeo.materials = [haloMat]
                    root.addChildNode(SCNNode(geometry: haloGeo))
                }

                let countText = "\(region.onlineCount)/\(region.totalCount)"
                let labelImage = cachedBadgeImage(
                    code: region.code,
                    countText: countText,
                    hasOnline: region.hasOnline,
                    tint: tint,
                    selected: isSelected
                )
                let aspect = labelImage.size.width / max(1, labelImage.size.height)
                let planeHeight: CGFloat = isSelected ? 0.115 : 0.096
                let plane = SCNPlane(width: planeHeight * aspect, height: planeHeight)
                let planeMat = SCNMaterial()
                planeMat.lightingModel = .constant
                planeMat.diffuse.contents = labelImage
                planeMat.isDoubleSided = false
                planeMat.writesToDepthBuffer = false
                plane.materials = [planeMat]

                let labelNode = SCNNode(geometry: plane)
                let outward = EarthGeoMath.normalize(surfacePos)
                labelNode.position = SCNVector3(outward.x * 0.095, outward.y * 0.095 + 0.030, outward.z * 0.095)
                labelNode.renderingOrder = isSelected ? 20 : 10
                let billboard = SCNBillboardConstraint()
                billboard.freeAxes = .all
                labelNode.constraints = [billboard]
                root.addChildNode(labelNode)

                markersContainer.addChildNode(root)
            }
        }

        private func cachedBadgeImage(
            code: String,
            countText: String,
            hasOnline: Bool,
            tint: UIColor,
            selected: Bool
        ) -> UIImage {
            let key = BadgeCacheKey(code: code, countText: countText, hasOnline: hasOnline, selected: selected)
            if let cached = badgeCache[key] {
                return cached
            }
            if badgeCache.count >= 64 {
                badgeCache.removeAll(keepingCapacity: true)
            }
            let rendered = makeBadgeImage(code: code, countText: countText, tint: tint, selected: selected)
            badgeCache[key] = rendered
            return rendered
        }

        private func makeBadgeImage(code: String, countText: String, tint: UIColor, selected: Bool) -> UIImage {
            let codeFont = UIFont.monospacedSystemFont(ofSize: 24, weight: .bold)
            let countFont = UIFont.monospacedSystemFont(ofSize: 21, weight: .medium)
            let codeAttrs: [NSAttributedString.Key: Any] = [.font: codeFont, .foregroundColor: UIColor.white]
            let countAttrs: [NSAttributedString.Key: Any] = [.font: countFont, .foregroundColor: UIColor.white.withAlphaComponent(0.78)]
            let codeSize = (code as NSString).size(withAttributes: codeAttrs)
            let countSize = (countText as NSString).size(withAttributes: countAttrs)
            let padX: CGFloat = 18
            let padY: CGFloat = 9
            let dotD: CGFloat = 12
            let gap: CGFloat = 10
            let size = CGSize(
                width: ceil(padX * 2 + dotD + gap + codeSize.width + gap * 0.8 + countSize.width),
                height: ceil(max(codeSize.height, countSize.height) + padY * 2)
            )

            let renderer = UIGraphicsImageRenderer(size: size)
            return renderer.image { _ in
                let bounds = CGRect(origin: .zero, size: size)
                let rect = bounds.insetBy(dx: 2, dy: 2)
                let path = UIBezierPath(roundedRect: rect, cornerRadius: rect.height * 0.5)
                UIColor(red: 0.05, green: 0.07, blue: 0.12, alpha: 0.90).setFill()
                path.fill()
                tint.withAlphaComponent(selected ? 0.98 : 0.72).setStroke()
                path.lineWidth = selected ? 3.2 : 2.0
                path.stroke()

                let dotRect = CGRect(x: padX, y: (bounds.height - dotD) * 0.5, width: dotD, height: dotD)
                tint.setFill()
                UIBezierPath(ovalIn: dotRect).fill()

                let codeX = padX + dotD + gap
                (code as NSString).draw(at: CGPoint(x: codeX, y: (bounds.height - codeSize.height) * 0.5), withAttributes: codeAttrs)
                let countX = codeX + codeSize.width + gap * 0.8
                (countText as NSString).draw(at: CGPoint(x: countX, y: (bounds.height - countSize.height) * 0.5), withAttributes: countAttrs)
            }
        }
}

// MARK: - Pure UIKit 2D Flat World Map (Cached Arcs + Cached Badges + CADisplayLink)

@MainActor
private final class MobileFlatMapUIView: UIView {
    var onSelectRegion: ((String) -> Void)?

    private static let minZoom: Double = 1.0
    private static let maxZoom: Double = 10.0
    private static let mapTexturePixelSize = 1024

    private struct BadgeKey: Hashable {
        let code: String
        let onlineCount: Int
        let totalCount: Int
        let selected: Bool
        let hasOnline: Bool
    }

    private let motion = GlobeMotion()
    private var mapImage: CGImage?
    private var textureTask: Task<Void, Never>?
    private var badgeCache: [BadgeKey: UIImage] = [:]

    private var regions: [FleetRegionSummary] = []
    private var cachedArcs: [[(lat: Double, lon: Double)]] = []
    private var hitTargets: [(code: String, rect: CGRect)] = []
    private var selectedRegionCode: String?
    private var lastResetToken = 0
    private var lastZoomCommandID = 0
    private var isDark = true
    private var reduceMotion = false
    private var didFitNonEmptyRegions = false

    private var centerU: Double = 0.82
    private var centerV: Double = 0.38
    private var zoom: Double = 1.35
    private var targetU: Double?
    private var targetV: Double?
    private var targetZoom: Double?
    private var pinchBaseZoom: Double = 1.35
    private var lastPanPoint: CGPoint?

    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = true
        contentMode = .redraw

        let pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
        let pinch = UIPinchGestureRecognizer(target: self, action: #selector(handlePinch(_:)))
        let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap(_:)))
        addGestureRecognizer(pan)
        addGestureRecognizer(pinch)
        addGestureRecognizer(tap)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    func apply(
        regions: [FleetRegionSummary],
        selectedRegionCode: String?,
        resetToken: Int,
        zoomCommand: GlobeZoomCommand?,
        isDark: Bool,
        reduceMotion: Bool
    ) {
        self.reduceMotion = reduceMotion

        let appearanceChanged = (self.isDark != isDark) || (mapImage == nil)
        if appearanceChanged {
            self.isDark = isDark
            loadMapImage(isDark: isDark)
        }

        let regionsChanged = (self.regions != regions)
        let selectionChanged = (self.selectedRegionCode != selectedRegionCode)
        if regionsChanged {
            self.regions = regions
            rebuildCachedArcs()
            if !didFitNonEmptyRegions, !regions.isEmpty {
                didFitNonEmptyRegions = true
                applyViewport(Self.targetViewport(for: regions, selectedCode: selectedRegionCode), animated: false)
            }
        }

        if selectionChanged {
            self.selectedRegionCode = selectedRegionCode
            applyViewport(Self.targetViewport(for: regions, selectedCode: selectedRegionCode), animated: !reduceMotion)
        }

        if resetToken != lastResetToken {
            lastResetToken = resetToken
            if selectedRegionCode == nil {
                applyViewport(Self.targetViewport(for: regions, selectedCode: nil), animated: !reduceMotion)
            }
        }

        if let cmd = zoomCommand, cmd.id != lastZoomCommandID {
            lastZoomCommandID = cmd.id
            applyZoomCommand(cmd.action)
        }

        if appearanceChanged || regionsChanged || selectionChanged {
            setNeedsDisplay()
        }
    }

    func teardown() {
        textureTask?.cancel()
        textureTask = nil
        motion.stop()
    }

    private var fitWorldWidth: Double {
        max(1, max(Double(bounds.width), Double(bounds.height) * 2.0))
    }

    private func loadMapImage(isDark: Bool) {
        textureTask?.cancel()
        if let cached = EarthTextureCache.shared.cachedTextures(isDark: isDark, maxPixelSize: Self.mapTexturePixelSize)?.flatMap {
            mapImage = cached
            setNeedsDisplay()
            return
        }
        textureTask = Task { @MainActor [weak self] in
            let pack = await EarthTextureCache.shared.loadTexturesAsync(isDark: isDark, maxPixelSize: Self.mapTexturePixelSize)
            guard !Task.isCancelled, let self, self.isDark == isDark else { return }
            self.mapImage = pack.flatMap
            self.setNeedsDisplay()
        }
    }

    private func rebuildCachedArcs() {
        cachedArcs.removeAll(keepingCapacity: true)
        let online = regions.filter(\.hasOnline)
        guard online.count >= 2, let anchor = online.first else { return }
        for target in online.dropFirst().prefix(6) {
            let pts3D = EarthGeoMath.geodesicPointsSIMD(
                fromLat: anchor.latitude, fromLon: anchor.longitude,
                toLat: target.latitude, toLon: target.longitude,
                radius: 1.0,
                liftHeight: 0.0,
                steps: 28
            )
            cachedArcs.append(pts3D.map { v3 in
                (
                    lat: asin(max(-1.0, min(1.0, Double(v3.y)))) * 180.0 / .pi,
                    lon: atan2(Double(v3.x), Double(v3.z)) * 180.0 / .pi
                )
            })
        }
    }

    private func applyZoomCommand(_ action: GlobeZoomAction) {
        let baseZoom = targetZoom ?? zoom
        let nextZoom: Double
        var nextV = targetV ?? centerV
        switch action {
        case .zoomIn:
            nextZoom = min(Self.maxZoom, baseZoom * 1.65)
        case .zoomOut:
            nextZoom = max(Self.minZoom, baseZoom / 1.65)
            nextV = Self.clampCenterV(nextV, mapHeight: fitWorldWidth * nextZoom * 0.5, viewHeight: bounds.height)
        case .worldOverview:
            nextZoom = Self.minZoom
            nextV = 0.5
        }
        applyViewport((u: targetU ?? centerU, v: nextV, zoom: nextZoom), animated: !reduceMotion)
    }

    private func applyViewport(_ target: (u: Double, v: Double, zoom: Double), animated: Bool) {
        let unwrappedU = centerU + Self.shortestDeltaU(from: Self.wrapUnit(centerU), to: target.u)
        if !animated {
            targetU = nil
            targetV = nil
            targetZoom = nil
            centerU = Self.wrapUnit(target.u)
            centerV = Self.clampCenterV(target.v, mapHeight: fitWorldWidth * target.zoom * 0.5, viewHeight: bounds.height)
            zoom = target.zoom
            motion.stop()
            setNeedsDisplay()
            return
        }
        targetU = unwrappedU
        targetV = target.v
        targetZoom = target.zoom
        motion.start { [weak self] dt in self?.stepTransition(dt) ?? false }
    }

    private func stepTransition(_ dt: TimeInterval) -> Bool {
        guard let tu = targetU, let tv = targetV, let tz = targetZoom else { return false }
        let factor = min(1.0, dt * 11.0)
        centerU += (tu - centerU) * factor
        centerV += (tv - centerV) * factor
        zoom += (tz - zoom) * factor

        let done = abs(tu - centerU) < 0.0005 && abs(tv - centerV) < 0.0005 && abs(tz - zoom) < 0.002
        if done {
            centerU = Self.wrapUnit(tu)
            centerV = Self.clampCenterV(tv, mapHeight: fitWorldWidth * tz * 0.5, viewHeight: bounds.height)
            zoom = tz
            targetU = nil
            targetV = nil
            targetZoom = nil
        }
        setNeedsDisplay()
        return !done
    }

    @objc private func handlePan(_ gesture: UIPanGestureRecognizer) {
        let loc = gesture.location(in: self)
        switch gesture.state {
        case .began:
            motion.stop()
            targetU = nil
            targetV = nil
            targetZoom = nil
            lastPanPoint = loc
        case .changed:
            if let prev = lastPanPoint {
                let mapW = fitWorldWidth * zoom
                let mapH = mapW * 0.5
                centerU -= Double(loc.x - prev.x) / max(1, mapW)
                centerV = Self.clampCenterV(centerV - Double(loc.y - prev.y) / max(1, mapH), mapHeight: mapH, viewHeight: bounds.height)
                setNeedsDisplay()
            }
            lastPanPoint = loc
        default:
            lastPanPoint = nil
            centerU = Self.wrapUnit(centerU)
        }
    }

    @objc private func handlePinch(_ gesture: UIPinchGestureRecognizer) {
        switch gesture.state {
        case .began:
            motion.stop()
            targetZoom = nil
            pinchBaseZoom = zoom
        case .changed:
            let nextZoom = max(Self.minZoom, min(Self.maxZoom, pinchBaseZoom * Double(gesture.scale)))
            zoom = nextZoom
            centerV = Self.clampCenterV(centerV, mapHeight: fitWorldWidth * nextZoom * 0.5, viewHeight: bounds.height)
            setNeedsDisplay()
        default:
            break
        }
    }

    @objc private func handleTap(_ gesture: UITapGestureRecognizer) {
        let loc = gesture.location(in: self)
        for target in hitTargets.reversed() where target.rect.contains(loc) {
            HapticsPreference.impact()
            onSelectRegion?(target.code)
            return
        }
    }

    private func cachedBadge(code: String, onlineCount: Int, totalCount: Int, selected: Bool, hasOnline: Bool, tint: UIColor) -> UIImage {
        let key = BadgeKey(code: code, onlineCount: onlineCount, totalCount: totalCount, selected: selected, hasOnline: hasOnline)
        if let hit = badgeCache[key] { return hit }
        if badgeCache.count >= 64 { badgeCache.removeAll(keepingCapacity: true) }

        let codeFont = UIFont.monospacedSystemFont(ofSize: 10, weight: .bold)
        let countFont = UIFont.monospacedSystemFont(ofSize: 9.5, weight: .medium)
        let codeAttrs: [NSAttributedString.Key: Any] = [.font: codeFont, .foregroundColor: UIColor.white]
        let countAttrs: [NSAttributedString.Key: Any] = [.font: countFont, .foregroundColor: UIColor.white.withAlphaComponent(0.78)]
        let countStr = "\(onlineCount)/\(totalCount)"
        let cSize = (code as NSString).size(withAttributes: codeAttrs)
        let nSize = (countStr as NSString).size(withAttributes: countAttrs)
        let padX: CGFloat = 7
        let padY: CGFloat = 3.5
        let dotD: CGFloat = 5.5
        let gap: CGFloat = 4
        let size = CGSize(width: ceil(padX * 2 + dotD + gap + cSize.width + gap + nSize.width), height: ceil(max(cSize.height, nSize.height) + padY * 2))

        let renderer = UIGraphicsImageRenderer(size: size)
        let img = renderer.image { ctx in
            let rect = CGRect(origin: .zero, size: size).insetBy(dx: 0.75, dy: 0.75)
            let pill = UIBezierPath(roundedRect: rect, cornerRadius: rect.height * 0.5)
            UIColor(red: 0.06, green: 0.08, blue: 0.13, alpha: 0.88).setFill()
            pill.fill()
            tint.withAlphaComponent(selected ? 0.95 : 0.62).setStroke()
            pill.lineWidth = selected ? 1.2 : 0.7
            pill.stroke()

            tint.setFill()
            ctx.cgContext.fillEllipse(in: CGRect(x: padX, y: (size.height - dotD) * 0.5, width: dotD, height: dotD))

            let codeX = padX + dotD + gap
            (code as NSString).draw(at: CGPoint(x: codeX, y: (size.height - cSize.height) * 0.5), withAttributes: codeAttrs)
            (countStr as NSString).draw(at: CGPoint(x: codeX + cSize.width + gap, y: (size.height - nSize.height) * 0.5), withAttributes: countAttrs)
        }
        badgeCache[key] = img
        return img
    }

    override func draw(_ rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext(), bounds.width > 1, bounds.height > 1 else { return }
        let width = Double(bounds.width)
        let height = Double(bounds.height)

        let bg = isDark
            ? UIColor(red: 0.035, green: 0.068, blue: 0.145, alpha: 1).cgColor
            : UIColor(red: 0.50, green: 0.72, blue: 0.92, alpha: 1).cgColor
        ctx.setFillColor(bg)
        ctx.fill(rect)

        let mapW = fitWorldWidth * zoom
        let mapH = mapW * 0.5
        let wrappedU = Self.wrapUnit(centerU)
        let clampedV = Self.clampCenterV(centerV, mapHeight: mapH, viewHeight: bounds.height)
        let baseOriginX = width * 0.5 - wrappedU * mapW
        let originY = height * 0.5 - clampedV * mapH

        if let mapImage {
            for tile in -1 ... 1 {
                let tx = baseOriginX + Double(tile) * mapW
                if tx + mapW < -2 || tx > width + 2 { continue }
                ctx.saveGState()
                ctx.translateBy(x: tx, y: originY + mapH)
                ctx.scaleBy(x: 1, y: -1)
                ctx.draw(mapImage, in: CGRect(x: 0, y: 0, width: mapW, height: mapH))
                ctx.restoreGState()
            }
        }

        let gridColor = isDark
            ? UIColor(red: 0.52, green: 0.78, blue: 1.0, alpha: 0.085).cgColor
            : UIColor(red: 0.18, green: 0.36, blue: 0.60, alpha: 0.11).cgColor
        ctx.setStrokeColor(gridColor)
        ctx.setLineWidth(0.65)
        ctx.beginPath()
        for lon in stride(from: -150.0, through: 180.0, by: 30.0) {
            let pt = screenPoint(lat: 0, lon: lon, wrappedU: wrappedU, clampedV: clampedV, mapW: mapW, mapH: mapH, width: width, height: height)
            if pt.x >= -2, pt.x <= width + 2 {
                ctx.move(to: CGPoint(x: pt.x, y: max(0, originY)))
                ctx.addLine(to: CGPoint(x: pt.x, y: min(height, originY + mapH)))
            }
        }
        for lat in stride(from: -60.0, through: 60.0, by: 30.0) {
            let y = originY + Self.v(forLat: lat) * mapH
            if y >= -2, y <= height + 2 {
                ctx.move(to: CGPoint(x: 0, y: y))
                ctx.addLine(to: CGPoint(x: width, y: y))
            }
        }
        ctx.strokePath()

        let series2 = UIColor(red: 0.42, green: 0.74, blue: 0.95, alpha: 1.0)
        for arc in cachedArcs where arc.count >= 2 {
            let path = CGMutablePath()
            var prev: CGPoint?
            for p in arc {
                let pt = screenPoint(lat: p.lat, lon: p.lon, wrappedU: wrappedU, clampedV: clampedV, mapW: mapW, mapH: mapH, width: width, height: height)
                if let prev, abs(pt.x - prev.x) < mapW * 0.45 {
                    path.addLine(to: pt)
                } else {
                    path.move(to: pt)
                }
                prev = pt
            }
            ctx.saveGState()
            ctx.setLineCap(.round)
            ctx.addPath(path)
            ctx.setStrokeColor(series2.withAlphaComponent(isDark ? 0.35 : 0.25).cgColor)
            ctx.setLineWidth(4.0)
            ctx.strokePath()
            ctx.addPath(path)
            ctx.setStrokeColor(series2.withAlphaComponent(0.90).cgColor)
            ctx.setLineWidth(1.5)
            ctx.setLineDash(phase: 0, lengths: [4, 4])
            ctx.strokePath()
            ctx.restoreGState()
        }

        hitTargets.removeAll(keepingCapacity: true)
        let accent = UIColor(red: 0.52, green: 0.51, blue: 1.0, alpha: 1.0)
        let ordered = regions.sorted { ($0.code == selectedRegionCode ? 1 : 0) < ($1.code == selectedRegionCode ? 1 : 0) }
        for region in ordered {
            let pt = screenPoint(lat: region.latitude, lon: region.longitude, wrappedU: wrappedU, clampedV: clampedV, mapW: mapW, mapH: mapH, width: width, height: height)
            guard pt.x > -50, pt.x < width + 50, pt.y > -30, pt.y < height + 30 else { continue }
            let selected = (region.code == selectedRegionCode)
            let tint: UIColor = region.hasOnline ? (selected ? accent : series2) : .secondaryLabel
            if region.hasOnline {
                let r: CGFloat = selected ? 11 : 8
                ctx.setFillColor(tint.withAlphaComponent(0.28).cgColor)
                ctx.fillEllipse(in: CGRect(x: pt.x - r, y: pt.y - r, width: r * 2, height: r * 2))
            }
            let cr: CGFloat = selected ? 4.2 : 3.2
            ctx.setFillColor(tint.cgColor)
            ctx.fillEllipse(in: CGRect(x: pt.x - cr, y: pt.y - cr, width: cr * 2, height: cr * 2))

            let badge = cachedBadge(code: region.code, onlineCount: region.onlineCount, totalCount: region.totalCount, selected: selected, hasOnline: region.hasOnline, tint: tint)
            let drawRect = CGRect(x: pt.x - badge.size.width * 0.5, y: pt.y - 17 - badge.size.height * 0.5, width: badge.size.width, height: badge.size.height)
            badge.draw(in: drawRect)
            hitTargets.append((region.code, drawRect.insetBy(dx: -6, dy: -6)))
        }
    }

    private func screenPoint(lat: Double, lon: Double, wrappedU: Double, clampedV: Double, mapW: Double, mapH: Double, width: Double, height: Double) -> CGPoint {
        let du = Self.shortestDeltaU(from: wrappedU, to: Self.u(forLon: lon))
        let dv = Self.v(forLat: lat) - clampedV
        return CGPoint(x: width * 0.5 + du * mapW, y: height * 0.5 + dv * mapH)
    }

    private static func clampCenterV(_ v: Double, mapHeight: Double, viewHeight: CGFloat) -> Double {
        guard mapHeight > Double(viewHeight) else { return 0.5 }
        let halfVisibleV = (Double(viewHeight) * 0.5) / mapHeight
        return max(halfVisibleV, min(1.0 - halfVisibleV, v))
    }

    private static func u(forLon lon: Double) -> Double { wrapUnit((lon + 180.0) / 360.0) }
    private static func v(forLat lat: Double) -> Double { max(0.0, min(1.0, (90.0 - lat) / 180.0)) }
    private static func wrapUnit(_ x: Double) -> Double {
        let r = x.truncatingRemainder(dividingBy: 1.0)
        return r < 0 ? r + 1.0 : r
    }
    private static func shortestDeltaU(from a: Double, to b: Double) -> Double {
        var d = (b - a).truncatingRemainder(dividingBy: 1.0)
        if d > 0.5 { d -= 1.0 }
        if d < -0.5 { d += 1.0 }
        return d
    }

    private static func targetViewport(for regions: [FleetRegionSummary], selectedCode: String?) -> (u: Double, v: Double, zoom: Double) {
        if let code = selectedCode, let region = regions.first(where: { $0.code == code }) {
            return (u(forLon: region.longitude), v(forLat: region.latitude), 4.6)
        }
        guard !regions.isEmpty else { return (u(forLon: 118.0), v(forLat: 22.0), 1.35) }
        if regions.count == 1, let only = regions.first {
            return (u(forLon: only.longitude), v(forLat: only.latitude), 3.4)
        }
        let coords = regions.map { (lat: $0.latitude, lon: $0.longitude) }
        let centroid = EarthGeoMath.centroid(of: coords) ?? (lat: regions[0].latitude, lon: regions[0].longitude)
        let cu = u(forLon: centroid.lon)
        let cv = v(forLat: centroid.lat)
        var maxDU = 0.0
        var maxDV = 0.0
        for r in regions {
            maxDU = max(maxDU, abs(shortestDeltaU(from: cu, to: u(forLon: r.longitude))))
            maxDV = max(maxDV, abs(v(forLat: r.latitude) - cv))
        }
        let zoomX = 0.64 / max(0.08, maxDU * 2.0)
        let zoomY = 0.62 / max(0.08, maxDV * 2.0)
        return (cu, cv, min(5.2, max(1.15, min(zoomX, zoomY))))
    }
}
