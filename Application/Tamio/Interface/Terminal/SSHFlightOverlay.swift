//
//  SSHFlightOverlay.swift
//  Tamio (macOS)
//
//  Cinematic 4K NASA 3D Earth airplane flight-route animation on SSH connect:
//  - Phase 0 (Whole Earth Reveal -> Dive-In): Opens showing the entire 4K NASA
//    Earth floating in a twinkling starfield with Rayleigh atmospheric glow,
//    then smoothly rotates and dives in to lock onto `My Location`.
//  - Phase 1 (Earth-Tracking Orbital Flight): Airplane lifts off at 0% and flies
//    along a true 3D spherical great-circle orbital arc wrapping around the
//    curved Earth. The 3D Earth rotates continuously underneath to follow the
//    jet while a GPU-shaded glowing plasma trail, ground track, afterburner
//    sparks, and live GPS telemetry track progress in real time.
//  - Phase 2 (Touchdown Lock-On): Expanding emerald landing shockwave over the
//    destination VPS before revealing the live SSH terminal.
//  - Non-blocking (real SSH handshake runs underneath); click or Skip anytime.
//

import AppKit
import CoreLocation
import Foundation
import MachineStatusView
import SceneKit
import simd
import SwiftUI
import TamioDesign
import TamioModule

// Shared `SSHGeoEndpoint` & `LocalGeoResolver` live in `MachineStatusView`.

// MARK: - Flight Coordinator (Per-Terminal Launch Trigger)

@MainActor
final class SSHFlightCoordinator: ObservableObject {
    static let shared = SSHFlightCoordinator()
    static let enabledKey = "sb.moe.tamio.sshFlightAnimationEnabled"

    struct Flight: Identifiable, Equatable {
        let id: UUID
        let contextID: UUID
        let origin: SSHGeoEndpoint
        var destination: SSHGeoEndpoint
        let remoteAddress: String
        let duration: TimeInterval
        let launchedAt: Date

        init(
            id: UUID = UUID(),
            contextID: UUID,
            origin: SSHGeoEndpoint,
            destination: SSHGeoEndpoint,
            remoteAddress: String,
            duration: TimeInterval,
            launchedAt: Date = Date()
        ) {
            self.id = id
            self.contextID = contextID
            self.origin = origin
            self.destination = destination
            self.remoteAddress = remoteAddress
            self.duration = duration
            self.launchedAt = launchedAt
        }
    }

    @Published private(set) var activeFlights: [UUID: Flight] = [:]

    static var isEnabled: Bool {
        if UserDefaults.standard.object(forKey: enabledKey) == nil {
            return true
        }
        return UserDefaults.standard.bool(forKey: enabledKey)
    }

    func launch(for machine: RDMachine, contextID: UUID) {
        guard Self.isEnabled else { return }
        let origin = LocalGeoResolver.currentOrigin()
        let dest = LocalGeoResolver.destination(for: machine, origin: origin)
        let flight = Flight(
            contextID: contextID,
            origin: origin,
            destination: dest,
            remoteAddress: machine.remoteAddress,
            duration: 1.95
        )
        activeFlights[contextID] = flight

        // For public hosts missing persisted GeoIP coordinates, resolve immediately so the
        // destination can refine during Phase 0 (wholeEarthDive) before takeoff and persist for future launches.
        if !machine.isLocalOrPrivateAddress, !machine.remoteAddress.isEmpty, machine.geoLocation == nil {
            let machineID = machine.id
            let address = machine.remoteAddress
            let flightID = flight.id
            Task { [weak self] in
                guard let geo = await MachineGeoLocator.shared.lookupGeo(for: address) else { return }
                await MainActor.run {
                    let store = TamioStore.shared
                    var updatedMachine = machine
                    if var stored = store.machineGroup.machines.first(where: { $0.id == machineID }) {
                        let before = stored
                        if stored.regionCode == nil {
                            stored.setGeoLocation(geo, updateRegionCode: stored.explicitOrInferredRegionCode == nil)
                        } else if stored.regionCode == geo.regionCode {
                            stored.setGeoLocation(geo, updateRegionCode: false)
                        }
                        if stored != before {
                            store.machineGroup.insert(stored)
                        }
                        updatedMachine = stored
                    } else {
                        updatedMachine.setGeoLocation(geo, updateRegionCode: updatedMachine.explicitOrInferredRegionCode == nil)
                    }

                    guard let self,
                          var active = self.activeFlights[contextID],
                          active.id == flightID,
                          Date().timeIntervalSince(active.launchedAt) < FlightKinematics.wholeEarthDuration - 0.04
                    else { return }

                    let refined = LocalGeoResolver.destination(for: updatedMachine, origin: active.origin)
                    if refined != active.destination {
                        active.destination = refined
                        self.activeFlights[contextID] = active
                    }
                }
            }
        }
    }

    func dismiss(contextID: UUID) {
        activeFlights.removeValue(forKey: contextID)
    }
}

// MARK: - Flight Kinematics & Shared Frame Snapshot

private struct FlightFramePose {
    let phase: Phase
    let elapsed: Double
    let flightProgress: Double // 0.0 -> 1.0
    let pitch: Double
    let yaw: Double
    let cameraZ: Double
    let currentLat: Double
    let currentLon: Double
    let airplaneLocal: SIMD3<Float>
    let airplaneAheadLocal: SIMD3<Float>
    let airplaneBehindLocal: SIMD3<Float>
    let groundLocal: SIMD3<Float>
    let originLocal: SIMD3<Float>
    let destLocal: SIMD3<Float>
    let trailSamplesLocal: [SIMD3<Float>]

    enum Phase {
        case wholeEarthDive
        case inFlight
        case landed
    }
}

private struct FlightKinematics {
    static let fovDegrees: Double = 36.0
    static let wholeEarthDuration: Double = 0.52
    static let postLandingHold: Double = 0.50

    let origin: SSHGeoEndpoint
    let destination: SSHGeoEndpoint
    let flightDuration: Double
    let distanceKm: Double
    let liftHeight: Float
    let cruiseCameraZ: Double
    let originDir: SIMD3<Float>
    let destDir: SIMD3<Float>
    let omega: Double
    let originAngles: (pitch: Double, yaw: Double)
    let startOverviewAngles: (pitch: Double, yaw: Double)
    let arcPoints3D: [SIMD3<Float>]
    let groundPoints3D: [SIMD3<Float>]

    var totalDuration: Double {
        Self.wholeEarthDuration + flightDuration + Self.postLandingHold
    }

    init(flight: SSHFlightCoordinator.Flight) {
        origin = flight.origin
        destination = flight.destination
        flightDuration = max(1.1, flight.duration)
        distanceKm = LocalGeoResolver.distanceKilometers(from: flight.origin.coordinate, to: flight.destination.coordinate)

        // Scale orbital altitude & cruise zoom cleanly to distance so local hops stay tightly framed
        // over the user's city while transoceanic flights show a sweeping orbital arc.
        let shortBlend = min(1.0, max(0.0, distanceKm / 400.0))
        let distRatio = min(1.0, max(0.0, distanceKm / 11000.0))
        liftHeight = Float(0.055 + shortBlend * 0.055 + distRatio * 0.17)
        cruiseCameraZ = 2.12 + shortBlend * 0.30 + distRatio * 0.62

        originDir = simd_normalize(EarthGeoMath.positionSIMD(lat: origin.latitude, lon: origin.longitude, radius: 1.0))
        destDir = simd_normalize(EarthGeoMath.positionSIMD(lat: destination.latitude, lon: destination.longitude, radius: 1.0))
        let dotVal = max(-1.0, min(1.0, Double(simd_dot(originDir, destDir))))
        omega = acos(dotVal)

        let oAng = EarthGeoMath.earthRigAngles(focusingLat: max(-62.0, min(62.0, origin.latitude - 5.8)), lon: origin.longitude)
        originAngles = (Double(oAng.pitch), Double(oAng.yaw))
        // Start slightly pulled back & gently offset in longitude so the whole-Earth reveal sweeps into the origin.
        let startLon = origin.longitude - 24.0
        let startLat = max(-42.0, min(42.0, origin.latitude * 0.55))
        let sAng = EarthGeoMath.earthRigAngles(focusingLat: startLat, lon: startLon)
        startOverviewAngles = (Double(sAng.pitch), Double(sAng.yaw))

        arcPoints3D = EarthGeoMath.geodesicPointsSIMD(
            fromLat: origin.latitude, fromLon: origin.longitude,
            toLat: destination.latitude, toLon: destination.longitude,
            radius: 1.010,
            liftHeight: liftHeight,
            steps: 84
        )
        groundPoints3D = EarthGeoMath.geodesicPointsSIMD(
            fromLat: origin.latitude, fromLon: origin.longitude,
            toLat: destination.latitude, toLon: destination.longitude,
            radius: 1.004,
            liftHeight: 0.0,
            steps: 84
        )
    }

    func pose(at elapsed: Double) -> FlightFramePose {
        let t = max(0, elapsed)

        if t < Self.wholeEarthDuration {
            // Phase 0: Whole 4K Earth floating in space -> smooth cinematic dive onto Origin
            let u = easeInOutCubic(t / Self.wholeEarthDuration)
            let pitch = lerp(startOverviewAngles.pitch, originAngles.pitch, u)
            let yaw = lerpAngle(startOverviewAngles.yaw, originAngles.yaw, u)
            let cameraZ = lerp(3.95, 2.34, u)
            let planePt = sampleArc(at: 0)
            let aheadPt = sampleArc(at: 0.02)
            return FlightFramePose(
                phase: .wholeEarthDive,
                elapsed: t,
                flightProgress: 0,
                pitch: pitch,
                yaw: yaw,
                cameraZ: cameraZ,
                currentLat: origin.latitude,
                currentLon: origin.longitude,
                airplaneLocal: planePt,
                airplaneAheadLocal: aheadPt,
                airplaneBehindLocal: planePt,
                groundLocal: originDir * 1.005,
                originLocal: originDir * 1.012,
                destLocal: destDir * 1.012,
                trailSamplesLocal: []
            )
        }

        let flightElapsed = t - Self.wholeEarthDuration
        let rawFlight = max(0.0, min(1.0, flightElapsed / flightDuration))
        let p = easeInOutCubic(rawFlight)
        let landed = rawFlight >= 0.996

        // True spherical interpolation along the great circle — Earth rotates continuously beneath the jet!
        // Apply a subtle oblique horizon offset (-13° pitch, +7° yaw) during cruise so the high 3D
        // orbital arc visibly arches in 3D profile over the curved Earth and stays above the bottom HUD.
        let dir = slerpDir(at: p)
        let lat = asin(max(-1.0, min(1.0, Double(dir.y)))) * 180.0 / .pi
        let lon = atan2(Double(dir.x), Double(dir.z)) * 180.0 / .pi
        let archOblique = sin(p * .pi)
        let shortBlend = min(1.0, max(0.0, distanceKm / 400.0))
        let viewLat = max(-62.0, min(62.0, lat - (6.0 + 7.0 * shortBlend) * (0.45 + 0.55 * archOblique)))
        let viewLon = lon + (7.5 * shortBlend) * archOblique
        let angles = EarthGeoMath.earthRigAngles(focusingLat: viewLat, lon: viewLon)

        // Dynamic camera altitude: takeoff (2.38) -> cruise apex (cruiseCameraZ) -> landing swoop (2.18)
        let cruiseArch = sin(p * .pi)
        let baseDescent = lerp(2.38, 2.18, p)
        let cameraZ = baseDescent + (cruiseCameraZ - 2.24) * cruiseArch

        let planePt = sampleArc(at: p)
        let aheadPt = sampleArc(at: min(1.0, p + 0.018))
        let behindPt = sampleArc(at: max(0.0, p - 0.018))

        // 14 recent wake samples directly behind the airplane for glowing afterburner sparks
        var sparks: [SIMD3<Float>] = []
        if p > 0.01 {
            let count = 14
            sparks.reserveCapacity(count)
            for i in 0 ..< count {
                let back = Double(i + 1) / Double(count) * min(0.14, p)
                sparks.append(sampleArc(at: max(0.0, p - back)))
            }
        }

        return FlightFramePose(
            phase: landed ? .landed : .inFlight,
            elapsed: t,
            flightProgress: p,
            pitch: Double(angles.pitch),
            yaw: Double(angles.yaw),
            cameraZ: cameraZ,
            currentLat: lat,
            currentLon: lon,
            airplaneLocal: planePt,
            airplaneAheadLocal: aheadPt,
            airplaneBehindLocal: behindPt,
            groundLocal: dir * 1.005,
            originLocal: originDir * 1.012,
            destLocal: destDir * 1.012,
            trailSamplesLocal: sparks
        )
    }

    private func slerpDir(at t: Double) -> SIMD3<Float> {
        let clamped = max(0.0, min(1.0, t))
        if omega < 0.0005 {
            return simd_normalize(originDir * Float(1 - clamped) + destDir * Float(clamped))
        }
        let sinO = sin(omega)
        let w1 = Float(sin((1 - clamped) * omega) / sinO)
        let w2 = Float(sin(clamped * omega) / sinO)
        return simd_normalize(originDir * w1 + destDir * w2)
    }

    private func sampleArc(at t: Double) -> SIMD3<Float> {
        let dir = slerpDir(at: t)
        let r = 1.010 + liftHeight * Float(sin(max(0.0, min(1.0, t)) * .pi))
        return dir * r
    }

    private func lerp(_ a: Double, _ b: Double, _ t: Double) -> Double {
        a + (b - a) * t
    }

    private func lerpAngle(_ a: Double, _ b: Double, _ t: Double) -> Double {
        var delta = (b - a).truncatingRemainder(dividingBy: .pi * 2)
        if delta > .pi { delta -= .pi * 2 }
        if delta < -.pi { delta += .pi * 2 }
        return a + delta * t
    }

    private func easeInOutCubic(_ x: Double) -> Double {
        x < 0.5 ? 4 * x * x * x : 1 - pow(-2 * x + 2, 3) / 2
    }
}

// MARK: - 4K Earth-Tracking SceneKit Flight Engine (AppKit)

private final class PassthroughSCNView: SCNView {
    override func hitTest(_: NSPoint) -> NSView? { nil }
}

@MainActor
private final class SSHFlightSceneController {
    weak var scnView: SCNView?
    private weak var pitchNode: SCNNode?
    private weak var yawNode: SCNNode?
    private weak var cameraNode: SCNNode?
    private weak var routeMaterial: SCNMaterial?
    private weak var groundNode: SCNNode?
    private weak var arcNode: SCNNode?
    private weak var destNode: SCNNode?
    private weak var destBeaconMaterial: SCNMaterial?
    private weak var destHaloMaterial: SCNMaterial?

    func makeView(kinematics: FlightKinematics) -> SCNView {
        let view = PassthroughSCNView(frame: .zero, options: nil)
        view.backgroundColor = .clear
        view.antialiasingMode = .multisampling2X
        view.autoenablesDefaultLighting = false
        view.rendersContinuously = true
        view.preferredFramesPerSecond = 60
        view.isJitteringEnabled = false

        let scene = SCNScene()
        scene.background.contents = NSColor.clear

        // Camera (explicit vertical FOV matching FlightKinematics.fovDegrees for pixel-locked HUD)
        let cameraNode = SCNNode()
        let camera = SCNCamera()
        camera.fieldOfView = CGFloat(FlightKinematics.fovDegrees)
        camera.projectionDirection = .vertical
        camera.zNear = 0.05
        camera.zFar = 30.0
        cameraNode.camera = camera
        cameraNode.position = SCNVector3(0, 0, 3.95)
        scene.rootNode.addChildNode(cameraNode)

        // Cinematic 3-point orbital lighting (angled key sunlight sculpts mountain relief without ocean glare)
        let keyNode = SCNNode()
        let key = SCNLight()
        key.type = .directional
        key.intensity = 1040
        key.color = NSColor(srgbRed: 0.98, green: 0.99, blue: 1.0, alpha: 1.0)
        keyNode.light = key
        keyNode.eulerAngles = SCNVector3(-0.40, 0.78, 0)
        scene.rootNode.addChildNode(keyNode)

        let fillNode = SCNNode()
        let fill = SCNLight()
        fill.type = .directional
        fill.intensity = 440
        fill.color = NSColor(srgbRed: 0.66, green: 0.84, blue: 1.0, alpha: 1.0)
        fillNode.light = fill
        fillNode.eulerAngles = SCNVector3(0.42, -0.85, 0)
        scene.rootNode.addChildNode(fillNode)

        let ambNode = SCNNode()
        let amb = SCNLight()
        amb.type = .ambient
        amb.intensity = 520
        amb.color = NSColor(srgbRed: 0.78, green: 0.88, blue: 1.0, alpha: 1.0)
        ambNode.light = amb
        scene.rootNode.addChildNode(ambNode)

        // Two-axis rig: pitchNode (X) wraps yawNode (Y)
        let pitchNode = SCNNode()
        let yawNode = SCNNode()

        // High-density 4K NASA Earth sphere with 16x anisotropic trilinear filtering
        let sphere = SCNSphere(radius: 1.0)
        sphere.segmentCount = 72
        let pack = EarthTextureCache.shared.textures(isDark: true)
        let earthMat = SCNMaterial()
        earthMat.lightingModel = .phong
        earthMat.diffuse.contents = pack.diffuse
        EarthGeoMath.configureCrispSampling(earthMat.diffuse)
        if let normal = pack.normal {
            earthMat.normal.contents = normal
            earthMat.normal.intensity = 0.65
            EarthGeoMath.configureCrispSampling(earthMat.normal)
        }
        earthMat.specular.contents = pack.specular
        earthMat.specular.intensity = 0.22
        EarthGeoMath.configureCrispSampling(earthMat.specular)
        earthMat.shininess = 0.18
        if let emission = pack.emission {
            earthMat.emission.contents = emission
            earthMat.emission.intensity = 1.85
            EarthGeoMath.configureCrispSampling(earthMat.emission)
        }
        sphere.materials = [earthMat]
        yawNode.addChildNode(SCNNode(geometry: sphere))

        // Horizon-hugging Fresnel atmospheric limb scatter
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
            float fresnel = pow(1.0 - ndotv, 2.7);
            float glow = fresnel * 0.78;
            _output.color = vec4(0.30 * glow, 0.72 * glow, 1.0 * glow, glow);
            """,
        ]
        atmo.materials = [atmoMat]
        yawNode.addChildNode(SCNNode(geometry: atmo))

        // Subtle 3D ground-track ribbon hugging the curved Earth beneath the flight arc
        let groundSCN = kinematics.groundPoints3D.map { SCNVector3(CGFloat($0.x), CGFloat($0.y), CGFloat($0.z)) }
        let groundGeo = EarthGeoMath.makeTubeGeometry(points: groundSCN, radius: 0.0024, radialSegments: 6)
        let groundMat = SCNMaterial()
        groundMat.lightingModel = .constant
        groundMat.diffuse.contents = NSColor(srgbRed: 0.25, green: 0.72, blue: 1.0, alpha: 0.28)
        groundMat.writesToDepthBuffer = false
        groundGeo.materials = [groundMat]
        let groundNode = SCNNode(geometry: groundGeo)
        yawNode.addChildNode(groundNode)

        // True 3D spherical great-circle orbital flight arc with live GPU plasma shader
        let arcSCN = kinematics.arcPoints3D.map { SCNVector3(CGFloat($0.x), CGFloat($0.y), CGFloat($0.z)) }
        let arcGeo = EarthGeoMath.makeTexturedTubeGeometry(points: arcSCN, radius: 0.0062, radialSegments: 8)
        let routeMat = SCNMaterial()
        routeMat.lightingModel = .constant
        routeMat.diffuse.contents = EarthGeoMath.whiteTexelImage
        routeMat.writesToDepthBuffer = false
        routeMat.blendMode = .add
        routeMat.setValue(NSNumber(value: Float(0.0)), forKey: "u_progress")
        routeMat.setValue(NSNumber(value: Float(0.0)), forKey: "u_time")
        routeMat.shaderModifiers = [
            .fragment: """
            uniform float u_progress;
            uniform float u_time;
            #pragma body
            float u = _surface.diffuseTexcoord.x;
            if (u <= u_progress + 0.003) {
                float headDist = max(0.0, u_progress - u);
                float wake = smoothstep(0.0, 1.0, 1.0 - headDist * 1.15);
                float hotTip = exp(-headDist * 22.0);
                float pulse = 0.5 + 0.5 * sin(u * 28.0 - u_time * 9.0);
                float intensity = 0.42 + 0.44 * wake + 0.16 * pulse + hotTip * 1.35;
                vec3 violet = vec3(0.46, 0.50, 1.0);
                vec3 cyan = vec3(0.24, 0.86, 1.0);
                vec3 col = mix(violet, cyan, clamp(u * 1.15, 0.0, 1.0));
                col = mix(col, vec3(1.0, 1.0, 1.0), clamp(hotTip * 0.92, 0.0, 1.0));
                float alpha = clamp(0.95 * (0.38 + 0.62 * wake + hotTip), 0.0, 1.0);
                _output.color = vec4(col * intensity * alpha, alpha);
            } else {
                float dash = smoothstep(0.05, 0.35, sin(u * 140.0));
                float a = 0.30 * dash;
                _output.color = vec4(0.55 * a, 0.85 * a, 1.0 * a, a);
            }
            """,
        ]
        arcGeo.materials = [routeMat]
        let arcNode = SCNNode(geometry: arcGeo)
        arcNode.renderingOrder = 5
        yawNode.addChildNode(arcNode)

        // 3D Origin Beacon (My Location)
        let originNode = makeBeaconNode(
            at: kinematics.originDir * 1.012,
            color: NSColor(srgbRed: 0.28, green: 0.86, blue: 1.0, alpha: 1.0)
        )
        yawNode.addChildNode(originNode.node)

        // 3D Destination Beacon (Target VPS — flashes emerald on touchdown)
        let destNode = makeBeaconNode(
            at: kinematics.destDir * 1.012,
            color: NSColor(srgbRed: 0.58, green: 0.54, blue: 1.0, alpha: 1.0)
        )
        yawNode.addChildNode(destNode.node)

        let initialPose = kinematics.pose(at: 0)
        pitchNode.eulerAngles = SCNVector3(CGFloat(initialPose.pitch), 0, 0)
        yawNode.eulerAngles = SCNVector3(0, CGFloat(initialPose.yaw), 0)
        pitchNode.addChildNode(yawNode)
        scene.rootNode.addChildNode(pitchNode)

        view.scene = scene
        view.pointOfView = cameraNode

        scnView = view
        self.pitchNode = pitchNode
        self.yawNode = yawNode
        self.cameraNode = cameraNode
        self.groundNode = groundNode
        self.arcNode = arcNode
        self.destNode = destNode.node
        routeMaterial = routeMat
        destBeaconMaterial = destNode.coreMat
        destHaloMaterial = destNode.haloMat

        return view
    }

    func updateRoute(kinematics: FlightKinematics) {
        SCNTransaction.begin()
        SCNTransaction.disableActions = true
        let groundSCN = kinematics.groundPoints3D.map { SCNVector3(CGFloat($0.x), CGFloat($0.y), CGFloat($0.z)) }
        let groundGeo = EarthGeoMath.makeTubeGeometry(points: groundSCN, radius: 0.0024, radialSegments: 6)
        if let mat = groundNode?.geometry?.firstMaterial {
            groundGeo.materials = [mat]
        }
        groundNode?.geometry = groundGeo

        let arcSCN = kinematics.arcPoints3D.map { SCNVector3(CGFloat($0.x), CGFloat($0.y), CGFloat($0.z)) }
        let arcGeo = EarthGeoMath.makeTexturedTubeGeometry(points: arcSCN, radius: 0.0062, radialSegments: 8)
        if let routeMaterial {
            arcGeo.materials = [routeMaterial]
        }
        arcNode?.geometry = arcGeo

        let destPos = kinematics.destDir * 1.012
        destNode?.position = SCNVector3(CGFloat(destPos.x), CGFloat(destPos.y), CGFloat(destPos.z))
        SCNTransaction.commit()
    }

    func apply(pose: FlightFramePose) {
        SCNTransaction.begin()
        SCNTransaction.disableActions = true
        pitchNode?.eulerAngles = SCNVector3(CGFloat(pose.pitch), 0, 0)
        yawNode?.eulerAngles = SCNVector3(0, CGFloat(pose.yaw), 0)
        cameraNode?.position = SCNVector3(0, 0, CGFloat(pose.cameraZ))
        routeMaterial?.setValue(NSNumber(value: Float(pose.flightProgress)), forKey: "u_progress")
        routeMaterial?.setValue(NSNumber(value: Float(pose.elapsed)), forKey: "u_time")

        if pose.phase == .landed {
            destBeaconMaterial?.diffuse.contents = NSColor(srgbRed: 0.24, green: 0.90, blue: 0.56, alpha: 1.0)
            destHaloMaterial?.diffuse.contents = NSColor(srgbRed: 0.24, green: 0.90, blue: 0.56, alpha: 0.42)
        }
        SCNTransaction.commit()
    }

    func teardown() {
        scnView?.rendersContinuously = false
        scnView?.scene = nil
    }

    private func makeBeaconNode(at pos: SIMD3<Float>, color: NSColor) -> (node: SCNNode, coreMat: SCNMaterial, haloMat: SCNMaterial) {
        let root = SCNNode()
        root.position = SCNVector3(CGFloat(pos.x), CGFloat(pos.y), CGFloat(pos.z))

        let coreGeo = SCNSphere(radius: 0.017)
        coreGeo.segmentCount = 16
        let coreMat = SCNMaterial()
        coreMat.lightingModel = .constant
        coreMat.diffuse.contents = color
        coreGeo.materials = [coreMat]
        root.addChildNode(SCNNode(geometry: coreGeo))

        let haloGeo = SCNSphere(radius: 0.036)
        haloGeo.segmentCount = 16
        let haloMat = SCNMaterial()
        haloMat.lightingModel = .constant
        haloMat.diffuse.contents = color.withAlphaComponent(0.34)
        haloMat.writesToDepthBuffer = false
        haloMat.blendMode = .add
        haloGeo.materials = [haloMat]
        root.addChildNode(SCNNode(geometry: haloGeo))

        return (root, coreMat, haloMat)
    }
}

// MARK: - Deterministic Starfield

private struct SpaceStar {
    let xFrac: Double
    let yFrac: Double
    let radius: CGFloat
    let phase: Double
    let speed: Double
    let brightness: Double

    static let field: [SpaceStar] = {
        var stars: [SpaceStar] = []
        stars.reserveCapacity(90)
        var seed: UInt64 = 0x5A17_BEEF_1337
        func nextUnit() -> Double {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Double((seed >> 33) & 0xFFFF) / Double(0xFFFF)
        }
        for _ in 0 ..< 90 {
            stars.append(SpaceStar(
                xFrac: nextUnit(),
                yFrac: nextUnit(),
                radius: CGFloat(0.65 + nextUnit() * 1.35),
                phase: nextUnit() * .pi * 2,
                speed: 1.2 + nextUnit() * 2.6,
                brightness: 0.25 + nextUnit() * 0.65
            ))
        }
        return stars
    }()
}

// MARK: - Thin SwiftUI Bridge & Pure AppKit Flight Overlay

struct SSHFlightOverlayView: NSViewRepresentable {
    let flight: SSHFlightCoordinator.Flight
    let onDismiss: () -> Void

    init(flight: SSHFlightCoordinator.Flight, onDismiss: @escaping () -> Void) {
        self.flight = flight
        self.onDismiss = onDismiss
    }

    func makeNSView(context _: Context) -> SSHFlightOverlayNSView {
        SSHFlightOverlayNSView(flight: flight, onDismiss: onDismiss)
    }

    func updateNSView(_ nsView: SSHFlightOverlayNSView, context _: Context) {
        nsView.update(flight: flight, onDismiss: onDismiss)
    }

    static func dismantleNSView(_ nsView: SSHFlightOverlayNSView, coordinator _: ()) {
        nsView.teardown()
    }
}

@MainActor
private final class FlightDisplayLinkProxy: NSObject {
    weak var owner: SSHFlightOverlayNSView?
    init(owner: SSHFlightOverlayNSView) { self.owner = owner }
    @objc func tick(_ link: CADisplayLink) {
        owner?.stepFrame(timestamp: link.timestamp)
    }
}

@MainActor
private final class FlightSpaceBackdropNSView: NSView {
    private var pose: FlightFramePose?
    private let colorSpace = CGColorSpaceCreateDeviceRGB()
    private let spaceColors = [
        NSColor(srgbRed: 0.045, green: 0.085, blue: 0.175, alpha: 1.0).cgColor,
        NSColor(srgbRed: 0.018, green: 0.028, blue: 0.060, alpha: 1.0).cgColor,
    ] as CFArray
    private let coronaColors = [
        NSColor(srgbRed: 0.28, green: 0.70, blue: 1.0, alpha: 0.0).cgColor,
        NSColor(srgbRed: 0.32, green: 0.76, blue: 1.0, alpha: 0.62).cgColor,
        NSColor(srgbRed: 0.22, green: 0.56, blue: 1.0, alpha: 0.22).cgColor,
        NSColor.clear.cgColor,
    ] as CFArray
    private let coronaLocations: [CGFloat] = [0.70, 0.86, 0.94, 1.0]

    override var isFlipped: Bool { true }
    override func hitTest(_: NSPoint) -> NSView? { nil }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    func apply(pose: FlightFramePose) {
        self.pose = pose
        needsDisplay = true
    }

    override func draw(_: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext, let pose, bounds.width > 1, bounds.height > 1 else { return }
        let center = CGPoint(x: bounds.midX, y: bounds.midY)
        let r = max(60, EarthGeoMath.projectedEarthRadius(
            cameraZ: pose.cameraZ,
            fovDegrees: FlightKinematics.fovDegrees,
            viewHeight: bounds.height
        ))

        if let grad = CGGradient(colorsSpace: colorSpace, colors: spaceColors, locations: [0.0, 1.0]) {
            ctx.drawRadialGradient(
                grad,
                startCenter: center,
                startRadius: r * 0.35,
                endCenter: center,
                endRadius: max(bounds.width, bounds.height) * 0.72,
                options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
            )
        }

        let w = Double(bounds.width)
        let h = Double(bounds.height)
        let parallaxX = pose.yaw * 28.0
        let parallaxY = pose.pitch * 22.0
        for star in SpaceStar.field {
            var sx = (star.xFrac * w + parallaxX).truncatingRemainder(dividingBy: w)
            var sy = (star.yFrac * h + parallaxY).truncatingRemainder(dividingBy: h)
            if sx < 0 { sx += w }
            if sy < 0 { sy += h }
            let twinkle = 0.55 + 0.45 * sin(pose.elapsed * star.speed + star.phase)
            let alpha = star.brightness * twinkle
            ctx.setFillColor(red: 0.86, green: 0.93, blue: 1.0, alpha: alpha)
            let sr = star.radius
            ctx.fillEllipse(in: CGRect(x: sx - Double(sr), y: sy - Double(sr), width: Double(sr * 2), height: Double(sr * 2)))
        }

        if let corona = CGGradient(colorsSpace: colorSpace, colors: coronaColors, locations: coronaLocations) {
            ctx.drawRadialGradient(
                corona,
                startCenter: center,
                startRadius: 0,
                endCenter: center,
                endRadius: r * 1.18,
                options: []
            )
        }
    }
}

@MainActor
private final class FlightEndpointBadgeNSView: NSView {
    private let dot = NSView()
    private let flagLabel = NSTextField(labelWithString: "")
    private let titleLabel = NSTextField(labelWithString: "")
    private let row = NSStackView()
    private var cachedKey = ""

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerCurve = .continuous
        layer?.backgroundColor = NSColor(srgbRed: 0.05, green: 0.07, blue: 0.12, alpha: 0.86).cgColor
        layer?.borderWidth = 0.9
        layer?.shadowOpacity = 0.28
        layer?.shadowRadius = 8
        layer?.shadowOffset = CGSize(width: 0, height: -2)

        dot.wantsLayer = true
        dot.layer?.cornerRadius = 3.25
        dot.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            dot.widthAnchor.constraint(equalToConstant: 6.5),
            dot.heightAnchor.constraint(equalToConstant: 6.5),
        ])

        flagLabel.font = .systemFont(ofSize: 10)
        flagLabel.textColor = .white

        titleLabel.font = .systemFont(ofSize: 10, weight: .semibold)
        titleLabel.textColor = .white

        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 5
        row.setViews([dot, flagLabel, titleLabel], in: .leading)
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)

        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 9),
            row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -9),
            row.topAnchor.constraint(equalTo: topAnchor, constant: 4),
            row.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -4),
        ])
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    override func hitTest(_: NSPoint) -> NSView? { nil }

    override func layout() {
        super.layout()
        layer?.cornerRadius = bounds.height * 0.5
    }

    func configure(flag: String?, title: String, tint: NSColor) {
        let key = "\(flag ?? "")|\(title)|\(tint.hashValue)"
        guard key != cachedKey else { return }
        cachedKey = key
        dot.layer?.backgroundColor = tint.cgColor
        layer?.borderColor = tint.withAlphaComponent(0.80).cgColor
        layer?.shadowColor = tint.cgColor
        if let flag, !flag.isEmpty {
            flagLabel.stringValue = flag
            flagLabel.isHidden = false
        } else {
            flagLabel.isHidden = true
        }
        titleLabel.stringValue = title
        layoutSubtreeIfNeeded()
        setFrameSize(fittingSize)
    }
}

@MainActor
private final class FlightEffectsOverlayNSView: NSView {
    private let originBadge = FlightEndpointBadgeNSView()
    private let destBadge = FlightEndpointBadgeNSView()
    private var pose: FlightFramePose?
    private var originFlag: String?
    private var originTitle = ""
    private var destFlag: String?
    private var destTitle = ""
    private let colorSpace = CGColorSpaceCreateDeviceRGB()

    private let airplaneImage: NSImage? = {
        let config = NSImage.SymbolConfiguration(pointSize: 22, weight: .bold)
            .applying(.init(paletteColors: [.white]))
        return NSImage(systemSymbolName: "airplane", accessibilityDescription: nil)?
            .withSymbolConfiguration(config)
    }()

    override var isFlipped: Bool { true }
    override func hitTest(_: NSPoint) -> NSView? { nil }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        originBadge.isHidden = true
        destBadge.isHidden = true
        addSubview(originBadge)
        addSubview(destBadge)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    func updateEndpoints(flight: SSHFlightCoordinator.Flight) {
        originFlag = flight.origin.flag
        originTitle = "\(flight.origin.label) · \(flight.origin.subtitle)"
        destFlag = flight.destination.flag
        destTitle = flight.destination.label
    }

    func apply(pose: FlightFramePose) {
        self.pose = pose
        let size = bounds.size
        if size.width > 2, size.height > 2 {
            let originProj = EarthGeoMath.projectLocalPoint(
                pose.originLocal,
                pitch: pose.pitch, yaw: pose.yaw,
                cameraZ: pose.cameraZ, fovDegrees: FlightKinematics.fovDegrees, viewSize: size
            )
            let destProj = EarthGeoMath.projectLocalPoint(
                pose.destLocal,
                pitch: pose.pitch, yaw: pose.yaw,
                cameraZ: pose.cameraZ, fovDegrees: FlightKinematics.fovDegrees, viewSize: size
            )
            let landed = pose.phase == .landed

            if originProj.visibility > 0.06 {
                originBadge.configure(flag: originFlag, title: originTitle, tint: RXNativeColor.series2)
                let bs = originBadge.frame.size
                let cx = min(max(92, originProj.point.x), max(92, size.width - 92))
                let cy = max(32, originProj.point.y - 26)
                originBadge.frame = CGRect(x: cx - bs.width * 0.5, y: cy - bs.height * 0.5, width: bs.width, height: bs.height)
                originBadge.alphaValue = originProj.visibility
                originBadge.isHidden = false
            } else {
                originBadge.isHidden = true
            }

            if destProj.visibility > 0.06 {
                destBadge.configure(flag: destFlag, title: destTitle, tint: landed ? RXNativeColor.success : RXNativeColor.accent)
                let bs = destBadge.frame.size
                let cx = min(max(92, destProj.point.x), max(92, size.width - 92))
                let cy = max(32, destProj.point.y - 26)
                destBadge.frame = CGRect(x: cx - bs.width * 0.5, y: cy - bs.height * 0.5, width: bs.width, height: bs.height)
                destBadge.alphaValue = destProj.visibility
                destBadge.isHidden = false
            } else {
                destBadge.isHidden = true
            }
        }
        needsDisplay = true
    }

    override func draw(_: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext, let pose, bounds.width > 2, bounds.height > 2 else { return }
        let size = bounds.size
        let originProj = EarthGeoMath.projectLocalPoint(
            pose.originLocal,
            pitch: pose.pitch, yaw: pose.yaw,
            cameraZ: pose.cameraZ, fovDegrees: FlightKinematics.fovDegrees, viewSize: size
        )
        let destProj = EarthGeoMath.projectLocalPoint(
            pose.destLocal,
            pitch: pose.pitch, yaw: pose.yaw,
            cameraZ: pose.cameraZ, fovDegrees: FlightKinematics.fovDegrees, viewSize: size
        )
        let planeProj = EarthGeoMath.projectLocalPoint(
            pose.airplaneLocal,
            pitch: pose.pitch, yaw: pose.yaw,
            cameraZ: pose.cameraZ, fovDegrees: FlightKinematics.fovDegrees, viewSize: size
        )
        let aheadProj = EarthGeoMath.projectLocalPoint(
            pose.airplaneAheadLocal,
            pitch: pose.pitch, yaw: pose.yaw,
            cameraZ: pose.cameraZ, fovDegrees: FlightKinematics.fovDegrees, viewSize: size
        )
        let behindProj = EarthGeoMath.projectLocalPoint(
            pose.airplaneBehindLocal,
            pitch: pose.pitch, yaw: pose.yaw,
            cameraZ: pose.cameraZ, fovDegrees: FlightKinematics.fovDegrees, viewSize: size
        )
        let groundProj = EarthGeoMath.projectLocalPoint(
            pose.groundLocal,
            pitch: pose.pitch, yaw: pose.yaw,
            cameraZ: pose.cameraZ, fovDegrees: FlightKinematics.fovDegrees, viewSize: size
        )

        let headingRad = atan2(
            Double(aheadProj.point.y - behindProj.point.y),
            Double(aheadProj.point.x - behindProj.point.x)
        )
        let landed = pose.phase == .landed
        let series2 = NSColor(srgbRed: 0.42, green: 0.74, blue: 0.95, alpha: 1.0)
        let accent = NSColor(srgbRed: 0.52, green: 0.51, blue: 1.0, alpha: 1.0)
        let success = NSColor(srgbRed: 0.20, green: 0.82, blue: 0.35, alpha: 1.0)

        // 1. Departure concentric radar rings at Origin
        if originProj.visibility > 0.08 {
            ctx.setLineWidth(1.6)
            for ringIdx in 0 ..< 2 {
                let phase = (pose.elapsed * 1.45 + Double(ringIdx) * 0.5).truncatingRemainder(dividingBy: 1.0)
                let radius = CGFloat(6 + phase * 24)
                let alpha = (1.0 - phase) * 0.72 * originProj.visibility
                ctx.setStrokeColor(series2.withAlphaComponent(alpha).cgColor)
                ctx.strokeEllipse(in: CGRect(x: originProj.point.x - radius, y: originProj.point.y - radius, width: radius * 2, height: radius * 2))
            }
        }

        // 2. Destination target lock reticle / emerald touchdown shockwave
        if destProj.visibility > 0.08 {
            let color = landed ? success : accent
            let ringCount = landed ? 3 : 2
            ctx.setLineWidth(landed ? 2.2 : 1.4)
            for ringIdx in 0 ..< ringCount {
                let phase = (pose.elapsed * (landed ? 1.9 : 1.3) + Double(ringIdx) / Double(ringCount)).truncatingRemainder(dividingBy: 1.0)
                let radius = CGFloat(7 + phase * (landed ? 36 : 20))
                let alpha = (1.0 - phase) * (landed ? 0.95 : 0.58) * destProj.visibility
                ctx.setStrokeColor(color.withAlphaComponent(alpha).cgColor)
                ctx.strokeEllipse(in: CGRect(x: destProj.point.x - radius, y: destProj.point.y - radius, width: radius * 2, height: radius * 2))
            }
        }

        // 3. Soft airplane ground shadow on Earth's surface
        if pose.phase != .wholeEarthDive {
            let shadowR = CGFloat(4.5 + sin(pose.flightProgress * .pi) * 6.0)
            ctx.setFillColor(NSColor.black.withAlphaComponent(0.36).cgColor)
            ctx.fillEllipse(in: CGRect(x: groundProj.point.x - shadowR, y: groundProj.point.y - shadowR * 0.55, width: shadowR * 2, height: shadowR * 1.1))
        }

        // 4. Shimmering luminous afterburner micro-sparks trailing directly behind the jet
        if !pose.trailSamplesLocal.isEmpty {
            let total = Double(pose.trailSamplesLocal.count)
            for (idx, sampleLocal) in pose.trailSamplesLocal.enumerated() {
                let sp = EarthGeoMath.projectLocalPoint(
                    sampleLocal,
                    pitch: pose.pitch, yaw: pose.yaw,
                    cameraZ: pose.cameraZ, fovDegrees: FlightKinematics.fovDegrees, viewSize: size
                )
                guard sp.visibility > 0.05 else { continue }
                let decay = 1.0 - Double(idx) / total
                let r = CGFloat(1.2 + decay * 3.4)
                let shimmer = 0.65 + 0.35 * sin(pose.elapsed * 18.0 + Double(idx) * 1.4)
                let c = idx < 4 ? NSColor.white : series2
                ctx.setFillColor(c.withAlphaComponent(decay * decay * 0.85 * shimmer).cgColor)
                ctx.fillEllipse(in: CGRect(x: sp.point.x - r, y: sp.point.y - r, width: r * 2, height: r * 2))
            }
        }

        // 5. Heroic flying jet airplane with pulsing afterburner glow + altitude lift
        let planeAppear = pose.phase == .wholeEarthDive
            ? max(0.0, min(1.0, (pose.elapsed - 0.16) / 0.28))
            : 1.0
        guard planeAppear > 0.01 else { return }

        let primaryGlow = landed ? success : series2
        let outerGlow = landed ? success : accent
        let glowColors = [
            primaryGlow.withAlphaComponent(0.75 * planeAppear).cgColor,
            outerGlow.withAlphaComponent(0.25 * planeAppear).cgColor,
            NSColor.clear.cgColor,
        ] as CFArray
        if let grad = CGGradient(colorsSpace: colorSpace, colors: glowColors, locations: [0.0, 0.48, 1.0]) {
            ctx.drawRadialGradient(
                grad,
                startCenter: planeProj.point,
                startRadius: 2,
                endCenter: planeProj.point,
                endRadius: 26,
                options: []
            )
        }

        if let airplaneImage {
            let scale = CGFloat(1.0 + 0.36 * sin(pose.flightProgress * .pi))
            let imgSize = airplaneImage.size
            ctx.saveGState()
            ctx.setAlpha(CGFloat(planeAppear))
            ctx.translateBy(x: planeProj.point.x, y: planeProj.point.y)
            ctx.rotate(by: CGFloat(headingRad))
            ctx.scaleBy(x: scale, y: scale)
            ctx.setShadow(offset: CGSize(width: 0, height: 0), blur: 8, color: primaryGlow.withAlphaComponent(0.9).cgColor)
            airplaneImage.draw(in: CGRect(x: -imgSize.width * 0.5, y: -imgSize.height * 0.5, width: imgSize.width, height: imgSize.height))
            ctx.restoreGState()
        }
    }
}

@MainActor
private final class FlightStatusBarNSView: NSView {
    private let glass = RXGlassSurfaceView(style: .regular, cornerRadius: 14)
    private let originFlag = NSTextField(labelWithString: "")
    private let originTitle = NSTextField(labelWithString: "")
    private let originSubtitle = NSTextField(labelWithString: "")
    private let statusIcon = NSImageView()
    private let statusLabel = NSTextField(labelWithString: "")
    private let coordLabel = NSTextField(labelWithString: "")
    private let distanceLabel = NSTextField(labelWithString: "")
    private let destFlag = NSTextField(labelWithString: "")
    private let destTitle = NSTextField(labelWithString: "")
    private let destSubtitle = NSTextField(labelWithString: "")
    private let skipBtn = NSButton()
    private let trackView = NSView()
    private let fillLayer = CAGradientLayer()
    private var lastPhase: FlightFramePose.Phase?
    var onSkip: (() -> Void)?

    init(flight: SSHFlightCoordinator.Flight, distanceKm: Double) {
        super.init(frame: .zero)
        appearance = NSAppearance(named: .darkAqua)
        wantsLayer = true
        layer?.masksToBounds = false
        layer?.shadowColor = NSColor.black.cgColor
        layer?.shadowOpacity = 0.32
        layer?.shadowRadius = 18
        layer?.shadowOffset = CGSize(width: 0, height: -6)

        glass.translatesAutoresizingMaskIntoConstraints = false
        addSubview(glass)
        NSLayoutConstraint.activate([
            glass.leadingAnchor.constraint(equalTo: leadingAnchor),
            glass.trailingAnchor.constraint(equalTo: trailingAnchor),
            glass.topAnchor.constraint(equalTo: topAnchor),
            glass.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])

        originFlag.font = .systemFont(ofSize: 13)
        originTitle.font = .systemFont(ofSize: 11, weight: .semibold)
        originTitle.textColor = .white
        originSubtitle.font = .systemFont(ofSize: 10)
        originSubtitle.textColor = NSColor.white.withAlphaComponent(0.65)
        let originText = NSStackView(views: [originTitle, originSubtitle])
        originText.orientation = .vertical
        originText.alignment = .leading
        originText.spacing = 1
        let originBlock = NSStackView(views: [originFlag, originText])
        originBlock.orientation = .horizontal
        originBlock.alignment = .centerY
        originBlock.spacing = 6

        statusIcon.symbolConfiguration = .init(pointSize: 11, weight: .semibold)
        statusLabel.font = .systemFont(ofSize: 11, weight: .semibold)
        statusLabel.textColor = .white
        let statusTop = NSStackView(views: [statusIcon, statusLabel])
        statusTop.orientation = .horizontal
        statusTop.alignment = .centerY
        statusTop.spacing = 5

        coordLabel.font = .monospacedSystemFont(ofSize: 10, weight: .medium)
        coordLabel.textColor = NSColor.white.withAlphaComponent(0.65)
        distanceLabel.font = .monospacedDigitSystemFont(ofSize: 10, weight: .semibold)
        distanceLabel.textColor = NSColor.white.withAlphaComponent(0.65)
        let statusSub = NSStackView(views: [coordLabel, distanceLabel])
        statusSub.orientation = .horizontal
        statusSub.alignment = .centerY
        statusSub.spacing = 8

        let centerBlock = NSStackView(views: [statusTop, statusSub])
        centerBlock.orientation = .vertical
        centerBlock.alignment = .centerX
        centerBlock.spacing = 2.5

        destTitle.font = .systemFont(ofSize: 11, weight: .semibold)
        destTitle.textColor = .white
        destSubtitle.font = .systemFont(ofSize: 10)
        destSubtitle.textColor = NSColor.white.withAlphaComponent(0.65)
        destFlag.font = .systemFont(ofSize: 13)
        let destText = NSStackView(views: [destTitle, destSubtitle])
        destText.orientation = .vertical
        destText.alignment = .trailing
        destText.spacing = 1
        let destBlock = NSStackView(views: [destText, destFlag])
        destBlock.orientation = .horizontal
        destBlock.alignment = .centerY
        destBlock.spacing = 6

        skipBtn.title = String(localized: "Skip")
        skipBtn.font = .systemFont(ofSize: 10.5, weight: .semibold)
        skipBtn.isBordered = false
        skipBtn.wantsLayer = true
        skipBtn.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.10).cgColor
        skipBtn.layer?.cornerRadius = 10
        skipBtn.contentTintColor = NSColor.white.withAlphaComponent(0.82)
        skipBtn.target = self
        skipBtn.action = #selector(skipTapped)
        skipBtn.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            skipBtn.widthAnchor.constraint(greaterThanOrEqualToConstant: 44),
            skipBtn.heightAnchor.constraint(equalToConstant: 21),
        ])

        let topRow = NSStackView(views: [originBlock, NSView(), centerBlock, NSView(), destBlock, skipBtn])
        topRow.orientation = .horizontal
        topRow.alignment = .centerY
        topRow.spacing = 10

        trackView.wantsLayer = true
        trackView.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.14).cgColor
        trackView.layer?.cornerRadius = 2
        trackView.layer?.masksToBounds = false
        trackView.translatesAutoresizingMaskIntoConstraints = false
        trackView.heightAnchor.constraint(equalToConstant: 4).isActive = true

        fillLayer.cornerRadius = 2
        fillLayer.startPoint = CGPoint(x: 0, y: 0.5)
        fillLayer.endPoint = CGPoint(x: 1, y: 0.5)
        fillLayer.shadowRadius = 5
        fillLayer.shadowOpacity = 0.65
        fillLayer.shadowOffset = .zero
        trackView.layer?.addSublayer(fillLayer)

        let outer = NSStackView(views: [topRow, trackView])
        outer.orientation = .vertical
        outer.alignment = .leading
        outer.spacing = 10
        outer.translatesAutoresizingMaskIntoConstraints = false
        topRow.widthAnchor.constraint(equalTo: outer.widthAnchor).isActive = true
        trackView.widthAnchor.constraint(equalTo: outer.widthAnchor).isActive = true

        glass.contentView.addSubview(outer)
        NSLayoutConstraint.activate([
            outer.leadingAnchor.constraint(equalTo: glass.contentView.leadingAnchor, constant: 16),
            outer.trailingAnchor.constraint(equalTo: glass.contentView.trailingAnchor, constant: -16),
            outer.topAnchor.constraint(equalTo: glass.contentView.topAnchor, constant: 12),
            outer.bottomAnchor.constraint(equalTo: glass.contentView.bottomAnchor, constant: -12),
        ])

        configureEndpoints(flight: flight, distanceKm: distanceKm)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    @objc private func skipTapped() { onSkip?() }

    func configureEndpoints(flight: SSHFlightCoordinator.Flight, distanceKm: Double) {
        if let f = flight.origin.flag, !f.isEmpty {
            originFlag.stringValue = f
            originFlag.isHidden = false
        } else {
            originFlag.isHidden = true
        }
        originTitle.stringValue = flight.origin.label
        originSubtitle.stringValue = flight.origin.subtitle

        if let f = flight.destination.flag, !f.isEmpty {
            destFlag.stringValue = f
            destFlag.isHidden = false
        } else {
            destFlag.isHidden = true
        }
        destTitle.stringValue = flight.destination.label
        destSubtitle.stringValue = flight.destination.subtitle

        if flight.destination.isLocal {
            distanceLabel.stringValue = String(localized: "Local")
            distanceLabel.isHidden = false
        } else if distanceKm >= 1 {
            distanceLabel.stringValue = String(format: "%.0f km", distanceKm)
            distanceLabel.isHidden = false
        } else {
            distanceLabel.isHidden = true
        }
    }

    func apply(pose: FlightFramePose) {
        let landed = pose.phase == .landed
        if lastPhase != pose.phase {
            lastPhase = pose.phase
            let symbolName = landed ? "checkmark.circle.fill" : "airplane.departure"
            let tint: NSColor = landed ? .systemGreen : NSColor(srgbRed: 0.42, green: 0.74, blue: 0.95, alpha: 1.0)
            statusIcon.image = NSImage(systemSymbolName: symbolName, accessibilityDescription: nil)
            statusIcon.contentTintColor = tint
            statusLabel.stringValue = switch pose.phase {
            case .wholeEarthDive: String(localized: "Acquiring Origin")
            case .inFlight: String(localized: "Connecting via SSH…")
            case .landed: String(localized: "Connected")
            }
            let accent = NSColor(srgbRed: 0.52, green: 0.51, blue: 1.0, alpha: 1.0).cgColor
            let series2 = NSColor(srgbRed: 0.42, green: 0.74, blue: 0.95, alpha: 1.0).cgColor
            let tail = (landed ? NSColor(srgbRed: 0.20, green: 0.82, blue: 0.35, alpha: 1.0) : NSColor.white).cgColor
            fillLayer.colors = [accent, series2, tail]
            fillLayer.shadowColor = (landed ? NSColor(srgbRed: 0.20, green: 0.82, blue: 0.35, alpha: 1.0) : NSColor(srgbRed: 0.42, green: 0.74, blue: 0.95, alpha: 1.0)).cgColor
        }
        let latDir = pose.currentLat >= 0 ? "N" : "S"
        let lonDir = pose.currentLon >= 0 ? "E" : "W"
        coordLabel.stringValue = String(format: "%.1f°%@  %.1f°%@", abs(pose.currentLat), latDir, abs(pose.currentLon), lonDir)

        let totalW = trackView.bounds.width
        if totalW > 1 {
            let fillW = max(6, totalW * CGFloat(pose.flightProgress))
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            fillLayer.frame = CGRect(x: 0, y: 0, width: fillW, height: 4)
            CATransaction.commit()
        }
    }
}

@MainActor
final class SSHFlightOverlayNSView: NSView {
    private var flight: SSHFlightCoordinator.Flight
    private var kinematics: FlightKinematics
    private var onDismiss: () -> Void
    private let sceneController = SSHFlightSceneController()
    private let spaceView = FlightSpaceBackdropNSView()
    private let scnView: SCNView
    private let effectsView = FlightEffectsOverlayNSView()
    private let statusBar: FlightStatusBarNSView
    nonisolated(unsafe) private var displayLink: CADisplayLink?
    private var startTime: CFTimeInterval?
    private var dismissed = false

    init(flight: SSHFlightCoordinator.Flight, onDismiss: @escaping () -> Void) {
        self.flight = flight
        kinematics = FlightKinematics(flight: flight)
        self.onDismiss = onDismiss
        scnView = sceneController.makeView(kinematics: kinematics)
        statusBar = FlightStatusBarNSView(flight: flight, distanceKm: kinematics.distanceKm)
        super.init(frame: .zero)
        statusBar.onSkip = { [weak self] in
            self?.triggerDismiss()
        }

        appearance = NSAppearance(named: .darkAqua)
        wantsLayer = true
        layer?.cornerRadius = RX.Radius.lg
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
        layer?.borderWidth = 0.75
        layer?.borderColor = NSColor.white.withAlphaComponent(0.14).cgColor

        effectsView.updateEndpoints(flight: flight)

        for v in [spaceView, scnView, effectsView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
            NSLayoutConstraint.activate([
                v.leadingAnchor.constraint(equalTo: leadingAnchor),
                v.trailingAnchor.constraint(equalTo: trailingAnchor),
                v.topAnchor.constraint(equalTo: topAnchor),
                v.bottomAnchor.constraint(equalTo: bottomAnchor),
            ])
        }

        statusBar.translatesAutoresizingMaskIntoConstraints = false
        addSubview(statusBar)
        let preferredWidth = statusBar.widthAnchor.constraint(equalToConstant: 620)
        preferredWidth.priority = .defaultHigh
        NSLayoutConstraint.activate([
            statusBar.centerXAnchor.constraint(equalTo: centerXAnchor),
            statusBar.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 18),
            statusBar.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -18),
            statusBar.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -18),
            statusBar.widthAnchor.constraint(lessThanOrEqualToConstant: 620),
            preferredWidth,
        ])

        let initialPose = kinematics.pose(at: 0)
        apply(pose: initialPose)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    deinit {
        displayLink?.invalidate()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil else {
            stopDisplayLink()
            return
        }
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            guard !dismissed else { return }
            dismissed = true
            DispatchQueue.main.async { [weak self] in
                self?.onDismiss()
            }
            return
        }
        startDisplayLinkIfNeeded()
    }

    override func mouseDown(with _: NSEvent) {
        triggerDismiss()
    }

    func update(flight: SSHFlightCoordinator.Flight, onDismiss: @escaping () -> Void) {
        self.onDismiss = onDismiss
        let destChanged = flight.destination != self.flight.destination
        self.flight = flight
        if destChanged {
            let updated = FlightKinematics(flight: flight)
            kinematics = updated
            sceneController.updateRoute(kinematics: updated)
            effectsView.updateEndpoints(flight: flight)
            statusBar.configureEndpoints(flight: flight, distanceKm: updated.distanceKm)
        }
    }

    func teardown() {
        dismissed = true
        stopDisplayLink()
        sceneController.teardown()
    }

    private func triggerDismiss() {
        guard !dismissed else { return }
        dismissed = true
        stopDisplayLink()
        onDismiss()
    }

    private func startDisplayLinkIfNeeded() {
        guard displayLink == nil, !dismissed else { return }
        let proxy = FlightDisplayLinkProxy(owner: self)
        let link = displayLink(target: proxy, selector: #selector(FlightDisplayLinkProxy.tick(_:)))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
        link.add(to: .main, forMode: .common)
        displayLink = link
    }

    private func stopDisplayLink() {
        displayLink?.invalidate()
        displayLink = nil
    }

    fileprivate func stepFrame(timestamp: CFTimeInterval) {
        guard !dismissed else { return }
        if startTime == nil {
            startTime = timestamp
        }
        let elapsed = max(0, timestamp - (startTime ?? timestamp))
        let pose = kinematics.pose(at: elapsed)
        apply(pose: pose)
        if elapsed >= kinematics.totalDuration {
            triggerDismiss()
        }
    }

    private func apply(pose: FlightFramePose) {
        spaceView.apply(pose: pose)
        sceneController.apply(pose: pose)
        effectsView.apply(pose: pose)
        statusBar.apply(pose: pose)
    }
}
