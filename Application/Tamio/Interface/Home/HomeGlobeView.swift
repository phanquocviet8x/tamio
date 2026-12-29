//
//  HomeGlobeView.swift
//  Tamio (macOS)
//
//  Pure AppKit + Apple-native on-demand SceneKit visualization for the Home
//  Fleet Overview. Zero SwiftUI layout/rendering runs inside the viewport:
//  - `3D Globe` mode:
//    * Native SceneKit (`SCNView`) with `rendersContinuously = false` (0 FPS idle),
//      `CADisplayLink` frame-aligned inertia drag, pinch zoom, Option/Cmd-scroll
//      zoom, 1024px tiered NASA Blue/Black Marble textures, cached region badge
//      textures, and diffed overlay updates.
//  - `Map` mode:
//    * Pure AppKit `NSView` with CoreGraphics rendering, cached geodesic arcs,
//      cached region badge images, `CADisplayLink` zoom/focus transitions,
//      seamless 360° horizontal wrapping, and pass-through Home scrolling.
//

import AppKit
import Foundation
import MachineStatusView
import QuartzCore
import SceneKit
import SwiftUI
import TamioDesign
import TamioModule

// MARK: - Map Presentation Style

enum HomeGlobeStyle: String, CaseIterable, Identifiable, Sendable {
    case globe
    case map

    static let storageKey = "sb.moe.tamio.homeGlobeStyle"

    var id: String { rawValue }

    var title: LocalizedStringKey {
        switch self {
        case .globe: "3D Globe"
        case .map: "Map"
        }
    }
}

// MARK: - Unified Zoom Command Channel

enum GlobeZoomAction: Equatable {
    case zoomIn
    case zoomOut
    case worldOverview
}

// MARK: - SwiftUI Bridge (Thin Shell Only)

struct HomeGlobeMapView: NSViewRepresentable, Equatable {
    let regions: [FleetRegionSummary]
    let style: HomeGlobeStyle
    let selectedRegionCode: String?
    let resetToken: Int
    let isVisible: Bool
    let usesOnDemandGlobe: Bool
    let onSelectRegion: (String) -> Void

    nonisolated static func == (lhs: HomeGlobeMapView, rhs: HomeGlobeMapView) -> Bool {
        lhs.regions == rhs.regions
            && lhs.style == rhs.style
            && lhs.selectedRegionCode == rhs.selectedRegionCode
            && lhs.resetToken == rhs.resetToken
            && lhs.isVisible == rhs.isVisible
            && lhs.usesOnDemandGlobe == rhs.usesOnDemandGlobe
    }

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeNSView(context _: Context) -> HomeGlobeContainerView {
        let view = HomeGlobeContainerView()
        view.onSelectRegion = onSelectRegion
        view.apply(
            regions: regions,
            style: style,
            selectedRegionCode: selectedRegionCode,
            resetToken: resetToken,
            isDark: colorScheme == .dark,
            reduceMotion: reduceMotion,
            isVisible: isVisible
        )
        return view
    }

    func updateNSView(_ nsView: HomeGlobeContainerView, context _: Context) {
        nsView.onSelectRegion = onSelectRegion
        nsView.apply(
            regions: regions,
            style: style,
            selectedRegionCode: selectedRegionCode,
            resetToken: resetToken,
            isDark: colorScheme == .dark,
            reduceMotion: reduceMotion,
            isVisible: isVisible
        )
    }

    static func dismantleNSView(_ nsView: HomeGlobeContainerView, coordinator _: ()) {
        nsView.teardown()
    }
}

// MARK: - Frame-Aligned Animation Driver (`CADisplayLink`)

@MainActor
private final class GlobeDisplayLinkDriver: NSObject {
    private var displayLink: CADisplayLink?
    private weak var hostView: NSView?
    private var lastTimestamp: CFTimeInterval = 0
    private var stepHandler: ((TimeInterval) -> Bool)?

    func attach(to view: NSView) {
        guard hostView !== view else { return }
        stop()
        hostView = view
    }

    func start(_ step: @escaping (TimeInterval) -> Bool) {
        stepHandler = step
        guard displayLink == nil, let hostView else { return }
        lastTimestamp = CACurrentMediaTime()
        let link = hostView.displayLink(target: self, selector: #selector(handleTick(_:)))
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

// MARK: - Shared Region Badge Cache (AppKit)

@MainActor
private final class RegionBadgeCache {
    struct Key: Hashable {
        let code: String
        let onlineCount: Int
        let totalCount: Int
        let selected: Bool
        let hasOnline: Bool
        let scale: Int
    }

    static let shared = RegionBadgeCache()
    private var cache: [Key: NSImage] = [:]
    private let maxEntries = 64

    func badgeImage(
        code: String,
        onlineCount: Int,
        totalCount: Int,
        selected: Bool,
        hasOnline: Bool,
        tint: NSColor,
        fontSize: CGFloat,
        scale: Int
    ) -> NSImage {
        let key = Key(
            code: code,
            onlineCount: onlineCount,
            totalCount: totalCount,
            selected: selected,
            hasOnline: hasOnline,
            scale: scale
        )
        if let existing = cache[key] {
            return existing
        }
        if cache.count >= maxEntries {
            cache.removeAll(keepingCapacity: true)
        }

        let text = "\(code) \(onlineCount)/\(totalCount)"
        let font = NSFont.monospacedSystemFont(ofSize: fontSize, weight: .bold)
        let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.white]
        let textSize = (text as NSString).size(withAttributes: attrs)
        let padX: CGFloat = fontSize * 0.72
        let padY: CGFloat = fontSize * 0.36
        let dotD: CGFloat = fontSize * 0.50
        let gap: CGFloat = fontSize * 0.38
        let size = NSSize(
            width: ceil(padX * 2 + dotD + gap + textSize.width),
            height: ceil(textSize.height + padY * 2)
        )

        let image = NSImage(size: size, flipped: false) { bounds in
            let strokeWidth: CGFloat = selected ? max(1.5, fontSize * 0.12) : max(1.0, fontSize * 0.08)
            let rect = bounds.insetBy(dx: strokeWidth, dy: strokeWidth)
            let path = NSBezierPath(roundedRect: rect, xRadius: rect.height * 0.5, yRadius: rect.height * 0.5)
            NSColor(srgbRed: 0.06, green: 0.08, blue: 0.13, alpha: 0.90).setFill()
            path.fill()
            tint.withAlphaComponent(selected ? 0.98 : 0.68).setStroke()
            path.lineWidth = strokeWidth
            path.stroke()

            let dotRect = NSRect(x: padX, y: (bounds.height - dotD) * 0.5, width: dotD, height: dotD)
            tint.setFill()
            NSBezierPath(ovalIn: dotRect).fill()

            (text as NSString).draw(
                at: NSPoint(x: padX + dotD + gap, y: (bounds.height - textSize.height) * 0.5),
                withAttributes: attrs
            )
            return true
        }
        cache[key] = image
        return image
    }
}

// MARK: - Pure AppKit Root Container

@MainActor
final class HomeGlobeContainerView: NSView {
    var onSelectRegion: ((String) -> Void)?

    private let backdropLayer = CAGradientLayer()
    private let globeView = TamioGlobeSCNView(frame: .zero, options: nil)
    private lazy var globeController = HomeSceneKitGlobeController(view: globeView) { [weak self] code in
        self?.onSelectRegion?(code)
    }
    private let flatMapView = HomeFlatMapView(frame: .zero)
    private let zoomPill = HomeZoomPillView(frame: .zero)

    private var currentStyle: HomeGlobeStyle?
    private var currentIsDark: Bool?
    private var currentSelectedRegion: String?
    private var currentReduceMotion = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 12
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
        layer?.borderWidth = 0.6

        backdropLayer.type = .radial
        backdropLayer.startPoint = CGPoint(x: 0.5, y: 0.5)
        backdropLayer.endPoint = CGPoint(x: 1.0, y: 1.0)
        layer?.addSublayer(backdropLayer)

        globeView.translatesAutoresizingMaskIntoConstraints = false
        flatMapView.translatesAutoresizingMaskIntoConstraints = false
        zoomPill.translatesAutoresizingMaskIntoConstraints = false

        flatMapView.onSelectRegion = { [weak self] code in
            self?.onSelectRegion?(code)
        }
        zoomPill.onAction = { [weak self] action in
            self?.handleZoomAction(action)
        }

        addSubview(globeView)
        addSubview(flatMapView)
        addSubview(zoomPill)

        NSLayoutConstraint.activate([
            globeView.leadingAnchor.constraint(equalTo: leadingAnchor),
            globeView.trailingAnchor.constraint(equalTo: trailingAnchor),
            globeView.topAnchor.constraint(equalTo: topAnchor),
            globeView.bottomAnchor.constraint(equalTo: bottomAnchor),

            flatMapView.leadingAnchor.constraint(equalTo: leadingAnchor),
            flatMapView.trailingAnchor.constraint(equalTo: trailingAnchor),
            flatMapView.topAnchor.constraint(equalTo: topAnchor),
            flatMapView.bottomAnchor.constraint(equalTo: bottomAnchor),

            zoomPill.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            zoomPill.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -10),
        ])
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        backdropLayer.frame = bounds
        CATransaction.commit()
    }

    func apply(
        regions: [FleetRegionSummary],
        style: HomeGlobeStyle,
        selectedRegionCode: String?,
        resetToken: Int,
        isDark: Bool,
        reduceMotion: Bool,
        isVisible: Bool
    ) {
        currentSelectedRegion = selectedRegionCode
        currentReduceMotion = reduceMotion

        if currentIsDark != isDark {
            currentIsDark = isDark
            updateBackdropColors(isDark: isDark)
            zoomPill.updateAppearance(isDark: isDark)
        }

        let styleChanged = currentStyle != style
        currentStyle = style

        let showingGlobe = (style == .globe)
        if styleChanged {
            let animate = !reduceMotion && window != nil && isVisible
            if animate {
                globeView.isHidden = false
                flatMapView.isHidden = false
                NSAnimationContext.runAnimationGroup { ctx in
                    ctx.duration = 0.20
                    ctx.allowsImplicitAnimation = true
                    globeView.animator().alphaValue = showingGlobe ? 1 : 0
                    flatMapView.animator().alphaValue = showingGlobe ? 0 : 1
                } completionHandler: { [weak self] in
                    MainActor.assumeIsolated {
                        guard let self else { return }
                        self.globeView.isHidden = (self.currentStyle != .globe)
                        self.flatMapView.isHidden = (self.currentStyle != .map)
                    }
                }
            } else {
                globeView.alphaValue = showingGlobe ? 1 : 0
                flatMapView.alphaValue = showingGlobe ? 0 : 1
                globeView.isHidden = !showingGlobe
                flatMapView.isHidden = showingGlobe
            }
        }

        globeController.update(
            regions: regions,
            selectedRegionCode: selectedRegionCode,
            resetToken: resetToken,
            isDark: isDark,
            reduceMotion: reduceMotion,
            isVisible: isVisible && showingGlobe
        )

        flatMapView.update(
            regions: regions,
            selectedRegionCode: selectedRegionCode,
            resetToken: resetToken,
            isDark: isDark,
            reduceMotion: reduceMotion,
            isVisible: isVisible && !showingGlobe
        )
    }

    func teardown() {
        globeController.teardown()
        flatMapView.teardown()
    }

    private func updateBackdropColors(isDark: Bool) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if isDark {
            backdropLayer.colors = [
                NSColor(srgbRed: 0.06, green: 0.11, blue: 0.21, alpha: 1).cgColor,
                NSColor(srgbRed: 0.025, green: 0.04, blue: 0.08, alpha: 1).cgColor,
            ]
            layer?.borderColor = NSColor.white.withAlphaComponent(0.10).cgColor
        } else {
            backdropLayer.colors = [
                NSColor(srgbRed: 0.85, green: 0.91, blue: 0.98, alpha: 1).cgColor,
                NSColor(srgbRed: 0.72, green: 0.82, blue: 0.94, alpha: 1).cgColor,
            ]
            layer?.borderColor = NSColor.black.withAlphaComponent(0.10).cgColor
        }
        CATransaction.commit()
    }

    private func handleZoomAction(_ action: GlobeZoomAction) {
        if action == .worldOverview, let selected = currentSelectedRegion {
            onSelectRegion?(selected)
        }
        if currentStyle == .globe {
            globeController.applyZoom(action)
        } else {
            flatMapView.applyZoom(action, reduceMotion: currentReduceMotion)
        }
    }
}

// MARK: - AppKit Zoom Pill (`NSVisualEffectView`)

@MainActor
private final class HomeZoomPillView: NSVisualEffectView {
    var onAction: ((GlobeZoomAction) -> Void)?

    private let stack = NSStackView()
    private let div1 = NSView()
    private let div2 = NSView()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        material = .hudWindow
        blendingMode = .withinWindow
        state = .active
        wantsLayer = true
        layer?.cornerRadius = 13
        layer?.masksToBounds = true
        layer?.borderWidth = 0.6

        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 1
        stack.edgeInsets = NSEdgeInsets(top: 2, left: 3, bottom: 2, right: 3)
        stack.translatesAutoresizingMaskIntoConstraints = false

        let plusBtn = makeButton(symbol: "plus", toolTip: String(localized: "Zoom In"), action: #selector(onZoomIn))
        let minusBtn = makeButton(symbol: "minus", toolTip: String(localized: "Zoom Out"), action: #selector(onZoomOut))
        let worldBtn = makeButton(symbol: "globe", toolTip: String(localized: "World Overview"), action: #selector(onWorldOverview))

        for div in [div1, div2] {
            div.wantsLayer = true
            div.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                div.widthAnchor.constraint(equalToConstant: 0.7),
                div.heightAnchor.constraint(equalToConstant: 12),
            ])
        }

        stack.addArrangedSubview(plusBtn)
        stack.addArrangedSubview(div1)
        stack.addArrangedSubview(minusBtn)
        stack.addArrangedSubview(div2)
        stack.addArrangedSubview(worldBtn)

        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func updateAppearance(isDark: Bool) {
        layer?.borderColor = NSColor.white.withAlphaComponent(isDark ? 0.16 : 0.35).cgColor
        let dividerColor = (isDark ? NSColor.white : NSColor.black).withAlphaComponent(0.22).cgColor
        div1.layer?.backgroundColor = dividerColor
        div2.layer?.backgroundColor = dividerColor
    }

    private func makeButton(symbol: String, toolTip: String, action: Selector) -> NSButton {
        let button = NSButton(frame: .zero)
        button.isBordered = false
        button.bezelStyle = .inline
        button.setButtonType(.momentaryPushIn)
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: toolTip)?
            .withSymbolConfiguration(.init(pointSize: 10.5, weight: .semibold))
        button.contentTintColor = .labelColor
        button.toolTip = toolTip
        button.target = self
        button.action = action
        button.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            button.widthAnchor.constraint(equalToConstant: 24),
            button.heightAnchor.constraint(equalToConstant: 22),
        ])
        return button
    }

    @objc private func onZoomIn() { onAction?(.zoomIn) }
    @objc private func onZoomOut() { onAction?(.zoomOut) }
    @objc private func onWorldOverview() { onAction?(.worldOverview) }
}

// MARK: - Apple-Native On-Demand SceneKit 3D Earth (0 FPS Idle + CADisplayLink)

private final class TamioGlobeSCNView: SCNView {
    var onDragDelta: ((CGFloat, CGFloat) -> Void)?
    var onDragEnded: ((CGFloat, CGFloat) -> Void)?
    var onTapPoint: ((CGPoint) -> Void)?
    var onZoomScale: ((CGFloat) -> Void)?

    private var lastLocation: NSPoint?
    private var lastDelta: CGPoint = .zero
    private var dragged = false

    override func mouseDown(with event: NSEvent) {
        lastLocation = convert(event.locationInWindow, from: nil)
        lastDelta = .zero
        dragged = false
        NSCursor.closedHand.push()
    }

    override func mouseDragged(with event: NSEvent) {
        let loc = convert(event.locationInWindow, from: nil)
        if let prev = lastLocation {
            let dx = loc.x - prev.x
            let dy = loc.y - prev.y
            if abs(dx) > 0.5 || abs(dy) > 0.5 {
                dragged = true
                lastDelta = CGPoint(x: dx, y: dy)
                onDragDelta?(dx, dy)
            }
        }
        lastLocation = loc
    }

    override func mouseUp(with event: NSEvent) {
        NSCursor.pop()
        let loc = convert(event.locationInWindow, from: nil)
        if !dragged {
            onTapPoint?(loc)
        } else {
            onDragEnded?(lastDelta.x, lastDelta.y)
        }
        lastLocation = nil
        dragged = false
    }

    override func magnify(with event: NSEvent) {
        let factor = CGFloat(exp(-event.magnification))
        onZoomScale?(factor)
    }

    /// Forward plain vertical scroll to the enclosing Home ScrollView; Option/Cmd+scroll zooms.
    override func scrollWheel(with event: NSEvent) {
        let mods = event.modifierFlags.intersection([.option, .command])
        if !mods.isEmpty {
            let factor = CGFloat(exp(Double(-event.scrollingDeltaY) * 0.015))
            onZoomScale?(factor)
        } else {
            nextResponder?.scrollWheel(with: event)
        }
    }
}

@MainActor
private final class HomeSceneKitGlobeController {
    private static let minCameraZ: CGFloat = 1.48
    private static let defaultCameraZ: CGFloat = 3.30
    private static let focusCameraZ: CGFloat = 2.35
    private static let worldOverviewCameraZ: CGFloat = 4.15
    private static let maxCameraZ: CGFloat = 5.60
    /// Dashboard card globe occupies ~340–400px @2x; 1024px cuts RAM/decode ~75% vs 2048px.
    private static let cardTexturePixelSize = 1024

    private weak var view: TamioGlobeSCNView?
    private let onSelectRegion: (String) -> Void

    private let scene = SCNScene()
    private let pitchNode = SCNNode()
    private let yawNode = SCNNode()
    private let earthSphereNode = SCNNode()
    private let atmosphereNode = SCNNode()
    private let markersContainer = SCNNode()
    private let arcsContainer = SCNNode()
    private let cameraNode = SCNNode()
    private let ambientLight = SCNLight()
    private let displayLink = GlobeDisplayLinkDriver()

    // Cached marker nodes & arc topology signature for diffed updates
    private struct MarkerSignature: Equatable {
        let latitude: Double
        let longitude: Double
        let onlineCount: Int
        let totalCount: Int
        let selected: Bool
    }
    private struct ArcSignature: Equatable {
        let code: String
        let latitude: Double
        let longitude: Double
    }
    private var markerNodes: [String: (node: SCNNode, signature: MarkerSignature)] = [:]
    private var lastArcSignature: [ArcSignature] = []

    // Shared small geometries reused across markers
    private let dotGeometryNormal = SCNSphere(radius: 0.018)
    private let dotGeometrySelected = SCNSphere(radius: 0.024)
    private let haloGeometryNormal = SCNSphere(radius: 0.032)
    private let haloGeometrySelected = SCNSphere(radius: 0.042)

    // Motion state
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

    // Synced state
    private var lastRegions: [FleetRegionSummary] = []
    private var lastSelectedCode: String?
    private var lastResetToken = 0
    private var lastIsDark: Bool?
    private var textureTask: Task<Void, Never>?

    init(view: TamioGlobeSCNView, onSelectRegion: @escaping (String) -> Void) {
        self.view = view
        self.onSelectRegion = onSelectRegion

        dotGeometryNormal.segmentCount = 12
        dotGeometrySelected.segmentCount = 12
        haloGeometryNormal.segmentCount = 12
        haloGeometrySelected.segmentCount = 12

        setupScene(in: view)
        displayLink.attach(to: view)

        view.onDragDelta = { [weak self] dx, dy in self?.handleDrag(dx: dx, dy: dy) }
        view.onDragEnded = { [weak self] vx, vy in self?.handleDragEnded(vx: vx, vy: vy) }
        view.onZoomScale = { [weak self] factor in self?.multiplyZoom(by: factor) }
        view.onTapPoint = { [weak self] pt in self?.handleTap(at: pt) }
    }

    private func setupScene(in view: TamioGlobeSCNView) {
        view.backgroundColor = .clear
        view.antialiasingMode = .multisampling2X
        view.autoenablesDefaultLighting = false
        view.rendersContinuously = false
        view.preferredFramesPerSecond = 60
        view.isJitteringEnabled = false

        scene.background.contents = NSColor.clear

        let camera = SCNCamera()
        camera.fieldOfView = 36
        camera.zNear = 0.05
        camera.zFar = 30
        cameraNode.camera = camera
        cameraNode.position = SCNVector3(0, 0, Self.defaultCameraZ)
        scene.rootNode.addChildNode(cameraNode)

        let keyLightNode = SCNNode()
        let keyLight = SCNLight()
        keyLight.type = .directional
        keyLight.intensity = 1050
        keyLight.color = NSColor(srgbRed: 1.0, green: 0.99, blue: 0.96, alpha: 1.0)
        keyLightNode.light = keyLight
        keyLightNode.eulerAngles = SCNVector3(-0.32, 0.42, 0)
        scene.rootNode.addChildNode(keyLightNode)

        let fillLightNode = SCNNode()
        let fillLight = SCNLight()
        fillLight.type = .directional
        fillLight.intensity = 460
        fillLight.color = NSColor(srgbRed: 0.72, green: 0.86, blue: 1.0, alpha: 1.0)
        fillLightNode.light = fillLight
        fillLightNode.eulerAngles = SCNVector3(0.42, -0.82, 0)
        scene.rootNode.addChildNode(fillLightNode)

        let ambientNode = SCNNode()
        ambientLight.type = .ambient
        ambientLight.intensity = 560
        ambientLight.color = NSColor(srgbRed: 0.82, green: 0.90, blue: 1.0, alpha: 1.0)
        ambientNode.light = ambientLight
        scene.rootNode.addChildNode(ambientNode)

        let sphere = SCNSphere(radius: 1.0)
        sphere.segmentCount = 72
        earthSphereNode.geometry = sphere
        yawNode.addChildNode(earthSphereNode)

        let atmo = SCNSphere(radius: 1.015)
        atmo.segmentCount = 48
        let atmoMat = SCNMaterial()
        atmoMat.lightingModel = .constant
        atmoMat.diffuse.contents = NSColor.black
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

        view.scene = scene
        view.pointOfView = cameraNode
    }

    func update(
        regions: [FleetRegionSummary],
        selectedRegionCode: String?,
        resetToken: Int,
        isDark: Bool,
        reduceMotion: Bool,
        isVisible: Bool
    ) {
        self.reduceMotion = reduceMotion
        self.isVisible = isVisible
        if isVisible {
            updateMotion()
        } else {
            displayLink.stop()
        }

        if lastIsDark != isDark {
            lastIsDark = isDark
            ambientLight.intensity = isDark ? 560 : 680
            applyTextures(isDark: isDark)
        }

        let hadNoRegions = lastRegions.isEmpty
        if regions != lastRegions || selectedRegionCode != lastSelectedCode {
            syncOverlays(regions: regions, selectedCode: selectedRegionCode)
            lastRegions = regions
        }

        if hadNoRegions, !regions.isEmpty, selectedRegionCode == nil {
            let focus = overviewAngles(for: regions)
            setTarget(pitch: focus.pitch, yaw: focus.yaw, cameraZ: Self.defaultCameraZ)
        }

        if selectedRegionCode != lastSelectedCode {
            lastSelectedCode = selectedRegionCode
            if let code = selectedRegionCode, let region = regions.first(where: { $0.code == code }) {
                let angles = EarthGeoMath.earthRigAngles(focusingLat: region.latitude, lon: region.longitude)
                setTarget(pitch: angles.pitch, yaw: angles.yaw, cameraZ: Self.focusCameraZ)
            } else {
                let focus = overviewAngles(for: regions)
                setTarget(pitch: focus.pitch, yaw: focus.yaw, cameraZ: Self.defaultCameraZ)
            }
        }

        if resetToken != lastResetToken {
            lastResetToken = resetToken
            if selectedRegionCode == nil {
                let focus = overviewAngles(for: regions)
                setTarget(pitch: focus.pitch, yaw: focus.yaw, cameraZ: Self.defaultCameraZ)
            }
        }
    }

    func applyZoom(_ action: GlobeZoomAction) {
        switch action {
        case .zoomIn:
            multiplyZoom(by: 0.76)
        case .zoomOut:
            multiplyZoom(by: 1.32)
        case .worldOverview:
            let focus = overviewAngles(for: lastRegions)
            setTarget(pitch: focus.pitch, yaw: focus.yaw, cameraZ: Self.worldOverviewCameraZ)
        }
    }

    func teardown() {
        textureTask?.cancel()
        textureTask = nil
        displayLink.stop()
        view?.scene = nil
    }

    private func applyTextures(isDark: Bool) {
        textureTask?.cancel()
        if let cached = EarthTextureCache.shared.cachedTextures(isDark: isDark, maxPixelSize: Self.cardTexturePixelSize) {
            applyTexturePack(cached)
            return
        }
        let placeholder = SCNMaterial()
        placeholder.lightingModel = .phong
        placeholder.diffuse.contents = isDark
            ? NSColor(srgbRed: 0.08, green: 0.16, blue: 0.30, alpha: 1)
            : NSColor(srgbRed: 0.25, green: 0.52, blue: 0.82, alpha: 1)
        earthSphereNode.geometry?.materials = [placeholder]

        textureTask = Task { @MainActor [weak self] in
            let pack = await EarthTextureCache.shared.loadTexturesAsync(isDark: isDark, maxPixelSize: Self.cardTexturePixelSize)
            guard !Task.isCancelled, let self, self.lastIsDark == isDark else { return }
            self.applyTexturePack(pack)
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

    private func syncOverlays(regions: [FleetRegionSummary], selectedCode: String?) {
        // 1. Rebuild geodesic arcs only when the set of online region endpoints changes.
        let online = regions.filter(\.hasOnline).prefix(7)
        let arcSig = online.map { ArcSignature(code: $0.code, latitude: $0.latitude, longitude: $0.longitude) }
        if arcSig != lastArcSignature {
            lastArcSignature = arcSig
            arcsContainer.childNodes.forEach { $0.removeFromParentNode() }
            if online.count >= 2, let anchor = online.first {
                let mat = SCNMaterial()
                mat.lightingModel = .constant
                mat.diffuse.contents = NSColor(srgbRed: 0.42, green: 0.80, blue: 1.0, alpha: 0.88)
                for target in online.dropFirst() {
                    let pts = EarthGeoMath.geodesicPoints(
                        fromLat: anchor.latitude, fromLon: anchor.longitude,
                        toLat: target.latitude, toLon: target.longitude,
                        radius: 1.008,
                        liftHeight: 0.10,
                        steps: 28
                    )
                    let tube = EarthGeoMath.makeTubeGeometry(points: pts, radius: 0.0038, radialSegments: 6)
                    tube.materials = [mat]
                    arcsContainer.addChildNode(SCNNode(geometry: tube))
                }
            }
        }

        // 2. Diff markers per region code so unchanged markers keep their nodes & textures.
        let incomingCodes = Set(regions.map(\.code))
        for (code, existing) in markerNodes where !incomingCodes.contains(code) {
            existing.node.removeFromParentNode()
            markerNodes.removeValue(forKey: code)
        }

        for region in regions {
            let isSelected = (region.code == selectedCode)
            let sig = MarkerSignature(
                latitude: region.latitude,
                longitude: region.longitude,
                onlineCount: region.onlineCount,
                totalCount: region.totalCount,
                selected: isSelected
            )
            if let existing = markerNodes[region.code], existing.signature == sig {
                continue
            }
            markerNodes[region.code]?.node.removeFromParentNode()
            let node = makeMarkerNode(region: region, selected: isSelected)
            markersContainer.addChildNode(node)
            markerNodes[region.code] = (node, sig)
        }
    }

    private func makeMarkerNode(region: FleetRegionSummary, selected: Bool) -> SCNNode {
        let root = SCNNode()
        root.name = "region.\(region.code)"
        let surfacePos = EarthGeoMath.position(lat: region.latitude, lon: region.longitude, radius: 1.012)
        root.position = surfacePos

        let tint: NSColor = region.hasOnline
            ? (selected
                ? NSColor(srgbRed: 0.58, green: 0.56, blue: 1.0, alpha: 1.0)
                : NSColor(srgbRed: 0.36, green: 0.80, blue: 1.0, alpha: 1.0))
            : NSColor.systemGray

        let dotMat = SCNMaterial()
        dotMat.lightingModel = .constant
        dotMat.diffuse.contents = tint
        let dotNode = SCNNode(geometry: selected ? dotGeometrySelected : dotGeometryNormal)
        dotNode.geometry?.materials = [dotMat]
        root.addChildNode(dotNode)

        if region.hasOnline {
            let haloMat = SCNMaterial()
            haloMat.lightingModel = .constant
            haloMat.diffuse.contents = tint.withAlphaComponent(0.32)
            haloMat.writesToDepthBuffer = false
            let haloNode = SCNNode(geometry: selected ? haloGeometrySelected : haloGeometryNormal)
            haloNode.geometry?.materials = [haloMat]
            root.addChildNode(haloNode)
        }

        let labelImage = RegionBadgeCache.shared.badgeImage(
            code: region.code,
            onlineCount: region.onlineCount,
            totalCount: region.totalCount,
            selected: selected,
            hasOnline: region.hasOnline,
            tint: tint,
            fontSize: 22,
            scale: 2
        )
        let aspect = labelImage.size.width / max(1, labelImage.size.height)
        let planeHeight: CGFloat = selected ? 0.105 : 0.088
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
        labelNode.renderingOrder = selected ? 20 : 10
        let billboard = SCNBillboardConstraint()
        billboard.freeAxes = .all
        labelNode.constraints = [billboard]
        root.addChildNode(labelNode)
        return root
    }

    private func handleTap(at point: CGPoint) {
        guard let view else { return }
        let hits = view.hitTest(point, options: [.searchMode: SCNHitTestSearchMode.all.rawValue])
        for hit in hits {
            var node: SCNNode? = hit.node
            while let current = node {
                if let name = current.name, name.hasPrefix("region.") {
                    onSelectRegion(String(name.dropFirst("region.".count)))
                    return
                }
                node = current.parent
            }
        }
    }

    private func setTarget(pitch: CGFloat, yaw: CGFloat, cameraZ: CGFloat) {
        let clampedZ = max(Self.minCameraZ, min(Self.maxCameraZ, cameraZ))
        velocityYaw = 0
        velocityPitch = 0
        targetCameraZ = clampedZ
        if reduceMotion {
            self.pitch = pitch
            self.yaw = yaw
            self.cameraZ = clampedZ
            targetPitch = nil
            targetYaw = nil
            applyImmediate()
        } else {
            targetPitch = pitch
            targetYaw = yaw
            updateMotion()
        }
    }

    private func multiplyZoom(by factor: CGFloat) {
        targetCameraZ = max(Self.minCameraZ, min(Self.maxCameraZ, targetCameraZ * factor))
        if reduceMotion {
            cameraZ = targetCameraZ
            applyImmediate()
        } else {
            updateMotion()
        }
    }

    private func handleDrag(dx: CGFloat, dy: CGFloat) {
        isDragging = true
        targetYaw = nil
        targetPitch = nil
        velocityYaw = 0
        velocityPitch = 0
        let sens: CGFloat = 0.0085 * min(1.15, max(0.42, (cameraZ - 1.0) / 2.3))
        yaw += dx * sens
        pitch = max(-1.18, min(1.18, pitch - dy * sens))
        applyImmediate()
    }

    private func handleDragEnded(vx: CGFloat, vy: CGFloat) {
        isDragging = false
        guard !reduceMotion else { return }
        velocityYaw = max(-0.18, min(0.18, vx * 0.008))
        velocityPitch = max(-0.12, min(0.12, -vy * 0.008))
        updateMotion()
    }

    private var hasMotion: Bool {
        cameraZ != targetCameraZ
            || (!isDragging && (targetYaw != nil || abs(velocityYaw) > 0.0003 || abs(velocityPitch) > 0.0003))
    }

    private func updateMotion() {
        guard isVisible, hasMotion else { return }
        displayLink.start { [weak self] elapsed in self?.stepFrame(elapsed) ?? false }
    }

    private func stepFrame(_ elapsed: TimeInterval) -> Bool {
        guard hasMotion else { return false }
        let dt = CGFloat(min(0.05, max(0.001, elapsed)))

        if abs(cameraZ - targetCameraZ) > 0.002 {
            cameraZ += (targetCameraZ - cameraZ) * min(1.0, dt * 7.0)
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

        applyImmediate()
        return hasMotion
    }

    private func applyImmediate() {
        SCNTransaction.begin()
        SCNTransaction.disableActions = true
        pitchNode.eulerAngles = SCNVector3(pitch, 0, 0)
        yawNode.eulerAngles = SCNVector3(0, yaw, 0)
        cameraNode.position = SCNVector3(0, 0, cameraZ)
        SCNTransaction.commit()
    }

    private func overviewAngles(for regions: [FleetRegionSummary]) -> (pitch: CGFloat, yaw: CGFloat) {
        let coords = regions.map { (lat: $0.latitude, lon: $0.longitude) }
        if let center = EarthGeoMath.centroid(of: coords) {
            return EarthGeoMath.earthRigAngles(focusingLat: center.lat, lon: center.lon)
        }
        return EarthGeoMath.earthRigAngles(focusingLat: 22.0, lon: 118.0)
    }

    private func shortestAngleDelta(from current: CGFloat, to target: CGFloat) -> CGFloat {
        var d = (target - current).truncatingRemainder(dividingBy: .pi * 2)
        if d > .pi { d -= .pi * 2 }
        if d < -.pi { d += .pi * 2 }
        return d
    }
}

// MARK: - Pure AppKit 2D Flat World Map (Cached Arcs + CADisplayLink)

@MainActor
private final class HomeFlatMapView: NSView {
    var onSelectRegion: ((String) -> Void)?

    private static let minZoom: Double = 1.0
    private static let maxZoom: Double = 10.0
    private static let mapTexturePixelSize = 1024

    private let displayLink = GlobeDisplayLinkDriver()
    private var mapImage: CGImage?
    private var textureTask: Task<Void, Never>?

    private var regions: [FleetRegionSummary] = []
    private var cachedArcs: [[(lat: Double, lon: Double)]] = []
    private var hitTargets: [(code: String, rect: CGRect)] = []
    private var selectedRegionCode: String?
    private var lastResetToken = 0
    private var isDark = true
    private var reduceMotion = false
    private var isVisible = false
    private var didFitNonEmptyRegions = false

    private var centerU: Double = 0.82
    private var centerV: Double = 0.38
    private var zoom: Double = 1.35
    private var targetU: Double?
    private var targetV: Double?
    private var targetZoom: Double?
    private var lastDragLocation: NSPoint?
    private var dragged = false

    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        displayLink.attach(to: self)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func update(
        regions: [FleetRegionSummary],
        selectedRegionCode: String?,
        resetToken: Int,
        isDark: Bool,
        reduceMotion: Bool,
        isVisible: Bool
    ) {
        self.reduceMotion = reduceMotion
        self.isVisible = isVisible
        if !isVisible {
            displayLink.stop()
        }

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
                let target = Self.targetViewport(for: regions, selectedCode: selectedRegionCode)
                applyViewport(target, animated: false)
            }
        }

        if selectionChanged {
            self.selectedRegionCode = selectedRegionCode
            let target = Self.targetViewport(for: regions, selectedCode: selectedRegionCode)
            applyViewport(target, animated: !reduceMotion && isVisible)
        }

        if resetToken != lastResetToken {
            lastResetToken = resetToken
            if selectedRegionCode == nil {
                let target = Self.targetViewport(for: regions, selectedCode: nil)
                applyViewport(target, animated: !reduceMotion && isVisible)
            }
        }

        if appearanceChanged || regionsChanged || selectionChanged {
            needsDisplay = true
        }
    }

    func applyZoom(_ action: GlobeZoomAction, reduceMotion: Bool) {
        let baseZoom = targetZoom ?? zoom
        let nextZoom: Double
        var nextV = targetV ?? centerV
        let mapW = fitWorldWidth * baseZoom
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
        _ = mapW
        applyViewport((u: targetU ?? centerU, v: nextV, zoom: nextZoom), animated: !reduceMotion && isVisible)
    }

    func teardown() {
        textureTask?.cancel()
        textureTask = nil
        displayLink.stop()
    }

    private var fitWorldWidth: Double {
        max(1, min(Double(bounds.width), Double(bounds.height) * 2.0))
    }

    private func loadMapImage(isDark: Bool) {
        textureTask?.cancel()
        if let cached = EarthTextureCache.shared.cachedTextures(isDark: isDark, maxPixelSize: Self.mapTexturePixelSize)?.flatMap {
            mapImage = cached
            needsDisplay = true
            return
        }
        textureTask = Task { @MainActor [weak self] in
            let pack = await EarthTextureCache.shared.loadTexturesAsync(isDark: isDark, maxPixelSize: Self.mapTexturePixelSize)
            guard !Task.isCancelled, let self, self.isDark == isDark else { return }
            self.mapImage = pack.flatMap
            self.needsDisplay = true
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
            let latLon = pts3D.map { v3 in
                (
                    lat: asin(max(-1.0, min(1.0, Double(v3.y)))) * 180.0 / .pi,
                    lon: atan2(Double(v3.x), Double(v3.z)) * 180.0 / .pi
                )
            }
            cachedArcs.append(latLon)
        }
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
            displayLink.stop()
            needsDisplay = true
            return
        }
        targetU = unwrappedU
        targetV = target.v
        targetZoom = target.zoom
        displayLink.start { [weak self] dt in self?.stepTransition(dt) ?? false }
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
        needsDisplay = true
        return !done
    }

    override func mouseDown(with event: NSEvent) {
        lastDragLocation = convert(event.locationInWindow, from: nil)
        dragged = false
        targetU = nil
        targetV = nil
        targetZoom = nil
        displayLink.stop()
    }

    override func mouseDragged(with event: NSEvent) {
        let loc = convert(event.locationInWindow, from: nil)
        if let prev = lastDragLocation {
            let dx = Double(loc.x - prev.x)
            let dy = Double(loc.y - prev.y)
            if abs(dx) > 0.5 || abs(dy) > 0.5 {
                dragged = true
                let mapW = fitWorldWidth * zoom
                let mapH = mapW * 0.5
                centerU -= dx / max(1, mapW)
                centerV = Self.clampCenterV(centerV - dy / max(1, mapH), mapHeight: mapH, viewHeight: bounds.height)
                needsDisplay = true
            }
        }
        lastDragLocation = loc
    }

    override func mouseUp(with event: NSEvent) {
        let loc = convert(event.locationInWindow, from: nil)
        if !dragged {
            for target in hitTargets.reversed() where target.rect.contains(loc) {
                onSelectRegion?(target.code)
                break
            }
        } else {
            centerU = Self.wrapUnit(centerU)
        }
        lastDragLocation = nil
        dragged = false
    }

    override func magnify(with event: NSEvent) {
        let factor = exp(Double(event.magnification))
        zoom = max(Self.minZoom, min(Self.maxZoom, zoom * factor))
        centerV = Self.clampCenterV(centerV, mapHeight: fitWorldWidth * zoom * 0.5, viewHeight: bounds.height)
        targetZoom = nil
        needsDisplay = true
    }

    override func scrollWheel(with event: NSEvent) {
        let mods = event.modifierFlags.intersection([.option, .command])
        if !mods.isEmpty {
            let factor = exp(Double(event.scrollingDeltaY) * 0.015)
            zoom = max(Self.minZoom, min(Self.maxZoom, zoom * factor))
            centerV = Self.clampCenterV(centerV, mapHeight: fitWorldWidth * zoom * 0.5, viewHeight: bounds.height)
            targetZoom = nil
            needsDisplay = true
        } else {
            nextResponder?.scrollWheel(with: event)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let width = Double(bounds.width)
        let height = Double(bounds.height)
        guard width > 1, height > 1 else { return }

        // Background ocean fill
        let bgColor = isDark
            ? NSColor(srgbRed: 0.035, green: 0.068, blue: 0.145, alpha: 1).cgColor
            : NSColor(srgbRed: 0.50, green: 0.72, blue: 0.92, alpha: 1).cgColor
        ctx.setFillColor(bgColor)
        ctx.fill(dirtyRect)

        let mapW = fitWorldWidth * zoom
        let mapH = mapW * 0.5
        let wrappedU = Self.wrapUnit(centerU)
        let clampedV = Self.clampCenterV(centerV, mapHeight: mapH, viewHeight: bounds.height)
        let baseOriginX = width * 0.5 - wrappedU * mapW
        let originY = height * 0.5 - clampedV * mapH

        // Wrapped NASA world map tiles
        if let mapImage {
            ctx.saveGState()
            // Flip image draw vertically because view is flipped (top-left origin).
            for tile in -1 ... 1 {
                let tx = baseOriginX + Double(tile) * mapW
                if tx + mapW < -2 || tx > width + 2 { continue }
                ctx.saveGState()
                ctx.translateBy(x: tx, y: originY + mapH)
                ctx.scaleBy(x: 1, y: -1)
                ctx.draw(mapImage, in: CGRect(x: 0, y: 0, width: mapW, height: mapH))
                ctx.restoreGState()
            }
            ctx.restoreGState()
        }

        // Subtle graticule grid
        let gridColor = isDark
            ? NSColor(srgbRed: 0.52, green: 0.78, blue: 1.0, alpha: 0.085).cgColor
            : NSColor(srgbRed: 0.18, green: 0.36, blue: 0.60, alpha: 0.11).cgColor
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

        // Cached geodesic arcs
        let series2 = NSColor(srgbRed: 0.42, green: 0.74, blue: 0.95, alpha: 1.0)
        for arcPoints in cachedArcs where arcPoints.count >= 2 {
            let path = CGMutablePath()
            var prev: CGPoint?
            for p in arcPoints {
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
            ctx.setStrokeColor(series2.withAlphaComponent(isDark ? 0.32 : 0.24).cgColor)
            ctx.setLineWidth(4.0)
            ctx.strokePath()

            ctx.addPath(path)
            ctx.setStrokeColor(series2.withAlphaComponent(0.90).cgColor)
            ctx.setLineWidth(1.5)
            ctx.setLineDash(phase: 0, lengths: [4, 4])
            ctx.strokePath()
            ctx.restoreGState()
        }

        // Beacons + cached region badge pills
        hitTargets.removeAll(keepingCapacity: true)
        let accent = NSColor(srgbRed: 0.52, green: 0.51, blue: 1.0, alpha: 1.0)
        let ordered = regions.sorted { ($0.code == selectedRegionCode ? 1 : 0) < ($1.code == selectedRegionCode ? 1 : 0) }
        for region in ordered {
            let pt = screenPoint(lat: region.latitude, lon: region.longitude, wrappedU: wrappedU, clampedV: clampedV, mapW: mapW, mapH: mapH, width: width, height: height)
            guard pt.x > -60, pt.x < width + 60, pt.y > -40, pt.y < height + 40 else { continue }
            let selected = (region.code == selectedRegionCode)
            let tint: NSColor = region.hasOnline ? (selected ? accent : series2) : .secondaryLabelColor

            if region.hasOnline {
                let haloR: CGFloat = selected ? 11 : 8
                ctx.setFillColor(tint.withAlphaComponent(0.28).cgColor)
                ctx.fillEllipse(in: CGRect(x: pt.x - haloR, y: pt.y - haloR, width: haloR * 2, height: haloR * 2))
            }
            let coreR: CGFloat = selected ? 4.2 : 3.2
            ctx.setFillColor(tint.cgColor)
            ctx.fillEllipse(in: CGRect(x: pt.x - coreR, y: pt.y - coreR, width: coreR * 2, height: coreR * 2))

            let badge = RegionBadgeCache.shared.badgeImage(
                code: region.code,
                onlineCount: region.onlineCount,
                totalCount: region.totalCount,
                selected: selected,
                hasOnline: region.hasOnline,
                tint: tint,
                fontSize: 10,
                scale: Int(window?.backingScaleFactor ?? 2)
            )
            let rect = CGRect(
                x: pt.x - badge.size.width * 0.5,
                y: pt.y - 16 - badge.size.height * 0.5,
                width: badge.size.width,
                height: badge.size.height
            )
            badge.draw(in: rect)
            hitTargets.append((region.code, rect.insetBy(dx: -4, dy: -4)))
        }
    }

    private func screenPoint(
        lat: Double, lon: Double,
        wrappedU: Double, clampedV: Double,
        mapW: Double, mapH: Double,
        width: Double, height: Double
    ) -> CGPoint {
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
        guard !regions.isEmpty else {
            return (u(forLon: 118.0), v(forLat: 22.0), 1.35)
        }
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
        let fittedZoom = min(5.2, max(1.15, min(zoomX, zoomY)))
        return (cu, cv, fittedZoom)
    }
}
