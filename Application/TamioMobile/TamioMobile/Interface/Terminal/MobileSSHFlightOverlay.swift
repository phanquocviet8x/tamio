//
//  MobileSSHFlightOverlay.swift
//  TamioMobile
//
//  Cinematic 4K NASA 3D Earth airplane flight-route animation on SSH connect
//  for iPhone & iPad:
//  - Phase 0 (Whole Earth Reveal -> Dive-In): Opens showing the entire 4K NASA
//    Earth floating in a twinkling starfield with Rayleigh atmospheric glow,
//    then smoothly rotates and dives in to lock onto `My Location`.
//  - Phase 1 (Earth-Tracking Orbital Flight): Airplane lifts off at 0% and flies
//    along a true 3D spherical great-circle orbital arc wrapping around the
//    curved Earth while the 3D Earth rotates continuously underneath.
//  - Phase 2 (Touchdown Lock-On): Expanding emerald landing shockwave over the
//    destination VPS before revealing the live SSH terminal.
//  - Non-blocking (SSH handshake runs underneath); tap anywhere or Skip anytime.
//

import CoreLocation
import Foundation
import MachineStatusView
import SceneKit
import simd
import SwiftUI
import TamioDesign
import TamioModule
import UIKit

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
    let flightProgress: Double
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
    static let wholeEarthDuration: Double = 0.56
    static let postLandingHold: Double = 0.56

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

        let shortBlend = min(1.0, max(0.0, distanceKm / 400.0))
        let distRatio = min(1.0, max(0.0, distanceKm / 11000.0))
        liftHeight = Float(0.055 + shortBlend * 0.055 + distRatio * 0.17)
        cruiseCameraZ = 2.22 + shortBlend * 0.33 + distRatio * 0.68

        originDir = simd_normalize(EarthGeoMath.positionSIMD(lat: origin.latitude, lon: origin.longitude, radius: 1.0))
        destDir = simd_normalize(EarthGeoMath.positionSIMD(lat: destination.latitude, lon: destination.longitude, radius: 1.0))
        let dotVal = max(-1.0, min(1.0, Double(simd_dot(originDir, destDir))))
        omega = acos(dotVal)

        let oAng = EarthGeoMath.earthRigAngles(focusingLat: max(-62.0, min(62.0, origin.latitude - 5.8)), lon: origin.longitude)
        originAngles = (Double(oAng.pitch), Double(oAng.yaw))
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
            let u = easeInOutCubic(t / Self.wholeEarthDuration)
            let pitch = lerp(startOverviewAngles.pitch, originAngles.pitch, u)
            let yaw = lerpAngle(startOverviewAngles.yaw, originAngles.yaw, u)
            let cameraZ = lerp(4.15, 2.48, u)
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

        let dir = slerpDir(at: p)
        let lat = asin(max(-1.0, min(1.0, Double(dir.y)))) * 180.0 / .pi
        let lon = atan2(Double(dir.x), Double(dir.z)) * 180.0 / .pi
        let archOblique = sin(p * .pi)
        let shortBlend = min(1.0, max(0.0, distanceKm / 400.0))
        let viewLat = max(-62.0, min(62.0, lat - (6.0 + 7.0 * shortBlend) * (0.45 + 0.55 * archOblique)))
        let viewLon = lon + (7.5 * shortBlend) * archOblique
        let angles = EarthGeoMath.earthRigAngles(focusingLat: viewLat, lon: viewLon)

        let cruiseArch = sin(p * .pi)
        let baseDescent = lerp(2.50, 2.30, p)
        let cameraZ = baseDescent + (cruiseCameraZ - 2.35) * cruiseArch

        let planePt = sampleArc(at: p)
        let aheadPt = sampleArc(at: min(1.0, p + 0.018))
        let behindPt = sampleArc(at: max(0.0, p - 0.018))

        var sparks: [SIMD3<Float>] = []
        if p > 0.01 {
            let count = 18
            sparks.reserveCapacity(count)
            for i in 0 ..< count {
                let back = Double(i + 1) / Double(count) * min(0.16, p)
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

// MARK: - 4K Earth-Tracking SceneKit Flight Engine (UIKit)

@MainActor
private final class MobileSSHFlightSceneController {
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
        let view = SCNView(frame: .zero, options: nil)
        view.backgroundColor = .clear
        view.isOpaque = false
        view.isUserInteractionEnabled = false
        view.antialiasingMode = .multisampling2X
        view.autoenablesDefaultLighting = false
        view.rendersContinuously = true
        view.isPlaying = true
        view.preferredFramesPerSecond = 60
        view.isJitteringEnabled = false

        let scene = SCNScene()
        scene.isPaused = false
        scene.background.contents = UIColor.clear

        let cameraNode = SCNNode()
        let camera = SCNCamera()
        camera.fieldOfView = CGFloat(FlightKinematics.fovDegrees)
        camera.projectionDirection = .vertical
        camera.zNear = 0.05
        camera.zFar = 30.0
        cameraNode.camera = camera
        cameraNode.position = SCNVector3(0, 0, Float(4.15))
        scene.rootNode.addChildNode(cameraNode)

        let keyNode = SCNNode()
        let key = SCNLight()
        key.type = .directional
        key.intensity = 1040
        key.color = UIColor(red: 0.98, green: 0.99, blue: 1.0, alpha: 1.0)
        keyNode.light = key
        keyNode.eulerAngles = SCNVector3(-0.40, 0.78, 0)
        scene.rootNode.addChildNode(keyNode)

        let fillNode = SCNNode()
        let fill = SCNLight()
        fill.type = .directional
        fill.intensity = 440
        fill.color = UIColor(red: 0.66, green: 0.84, blue: 1.0, alpha: 1.0)
        fillNode.light = fill
        fillNode.eulerAngles = SCNVector3(0.42, -0.85, 0)
        scene.rootNode.addChildNode(fillNode)

        let ambNode = SCNNode()
        let amb = SCNLight()
        amb.type = .ambient
        amb.intensity = 520
        amb.color = UIColor(red: 0.78, green: 0.88, blue: 1.0, alpha: 1.0)
        ambNode.light = amb
        scene.rootNode.addChildNode(ambNode)

        let pitchNode = SCNNode()
        let yawNode = SCNNode()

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
            float fresnel = pow(1.0 - ndotv, 2.7);
            float glow = fresnel * 0.78;
            _output.color = vec4(0.30 * glow, 0.72 * glow, 1.0 * glow, glow);
            """,
        ]
        atmo.materials = [atmoMat]
        yawNode.addChildNode(SCNNode(geometry: atmo))

        let groundSCN = kinematics.groundPoints3D.map { SCNVector3($0.x, $0.y, $0.z) }
        let groundGeo = EarthGeoMath.makeTubeGeometry(points: groundSCN, radius: 0.0024, radialSegments: 6)
        let groundMat = SCNMaterial()
        groundMat.lightingModel = .constant
        groundMat.diffuse.contents = UIColor(red: 0.25, green: 0.72, blue: 1.0, alpha: 0.28)
        groundMat.writesToDepthBuffer = false
        groundGeo.materials = [groundMat]
        let groundNode = SCNNode(geometry: groundGeo)
        yawNode.addChildNode(groundNode)

        let arcSCN = kinematics.arcPoints3D.map { SCNVector3($0.x, $0.y, $0.z) }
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

        let originNode = makeBeaconNode(
            at: kinematics.originDir * 1.012,
            color: UIColor(red: 0.28, green: 0.86, blue: 1.0, alpha: 1.0)
        )
        yawNode.addChildNode(originNode.node)

        let destNode = makeBeaconNode(
            at: kinematics.destDir * 1.012,
            color: UIColor(red: 0.58, green: 0.54, blue: 1.0, alpha: 1.0)
        )
        yawNode.addChildNode(destNode.node)

        let initialPose = kinematics.pose(at: 0)
        pitchNode.eulerAngles = SCNVector3(Float(initialPose.pitch), 0, 0)
        yawNode.eulerAngles = SCNVector3(0, Float(initialPose.yaw), 0)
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
        let groundSCN = kinematics.groundPoints3D.map { SCNVector3($0.x, $0.y, $0.z) }
        let groundGeo = EarthGeoMath.makeTubeGeometry(points: groundSCN, radius: 0.0024, radialSegments: 6)
        if let mat = groundNode?.geometry?.firstMaterial {
            groundGeo.materials = [mat]
        }
        groundNode?.geometry = groundGeo

        let arcSCN = kinematics.arcPoints3D.map { SCNVector3($0.x, $0.y, $0.z) }
        let arcGeo = EarthGeoMath.makeTexturedTubeGeometry(points: arcSCN, radius: 0.0062, radialSegments: 8)
        if let routeMaterial {
            arcGeo.materials = [routeMaterial]
        }
        arcNode?.geometry = arcGeo

        let destPos = kinematics.destDir * 1.012
        destNode?.position = SCNVector3(destPos.x, destPos.y, destPos.z)
        SCNTransaction.commit()
    }

    func apply(pose: FlightFramePose) {
        SCNTransaction.begin()
        SCNTransaction.disableActions = true
        pitchNode?.eulerAngles = SCNVector3(Float(pose.pitch), 0, 0)
        yawNode?.eulerAngles = SCNVector3(0, Float(pose.yaw), 0)
        cameraNode?.position = SCNVector3(0, 0, Float(pose.cameraZ))
        routeMaterial?.setValue(NSNumber(value: Float(pose.flightProgress)), forKey: "u_progress")
        routeMaterial?.setValue(NSNumber(value: Float(pose.elapsed)), forKey: "u_time")

        if pose.phase == .landed {
            destBeaconMaterial?.diffuse.contents = UIColor(red: 0.24, green: 0.90, blue: 0.56, alpha: 1.0)
            destHaloMaterial?.diffuse.contents = UIColor(red: 0.24, green: 0.90, blue: 0.56, alpha: 0.42)
        }
        SCNTransaction.commit()
    }

    func teardown() {
        scnView?.rendersContinuously = false
        scnView?.scene = nil
    }

    private func makeBeaconNode(at pos: SIMD3<Float>, color: UIColor) -> (node: SCNNode, coreMat: SCNMaterial, haloMat: SCNMaterial) {
        let root = SCNNode()
        root.position = SCNVector3(pos.x, pos.y, pos.z)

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

private struct MobileSpaceStar {
    let xFrac: Double
    let yFrac: Double
    let radius: CGFloat
    let phase: Double
    let speed: Double
    let brightness: Double
    let tint: UIColor

    static let field: [MobileSpaceStar] = {
        var stars: [MobileSpaceStar] = []
        stars.reserveCapacity(110)
        var seed: UInt64 = 0x5A17_BEEF_1337
        func nextUnit() -> Double {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Double((seed >> 33) & 0xFFFF) / Double(0xFFFF)
        }
        let palette: [UIColor] = [
            UIColor(red: 0.86, green: 0.93, blue: 1.0, alpha: 1.0),
            UIColor(red: 0.72, green: 0.86, blue: 1.0, alpha: 1.0),
            UIColor(red: 0.98, green: 0.95, blue: 0.88, alpha: 1.0),
            UIColor(red: 0.78, green: 0.98, blue: 1.0, alpha: 1.0),
        ]
        for _ in 0 ..< 110 {
            let colorIdx = Int(nextUnit() * Double(palette.count)) % palette.count
            stars.append(MobileSpaceStar(
                xFrac: nextUnit(),
                yFrac: nextUnit(),
                radius: CGFloat(0.55 + nextUnit() * 1.45),
                phase: nextUnit() * .pi * 2,
                speed: 1.1 + nextUnit() * 2.8,
                brightness: 0.22 + nextUnit() * 0.68,
                tint: palette[colorIdx]
            ))
        }
        return stars
    }()
}

// MARK: - Thin SwiftUI Bridge & Pure UIKit Flight Overlay (iPhone & iPad)

struct MobileSSHFlightOverlayView: UIViewRepresentable {
    let flight: SSHFlightCoordinator.Flight
    let onDismiss: () -> Void

    init(flight: SSHFlightCoordinator.Flight, onDismiss: @escaping () -> Void) {
        self.flight = flight
        self.onDismiss = onDismiss
    }

    func makeUIView(context _: Context) -> MobileSSHFlightOverlayUIView {
        MobileSSHFlightOverlayUIView(flight: flight, onDismiss: onDismiss)
    }

    func updateUIView(_ uiView: MobileSSHFlightOverlayUIView, context _: Context) {
        uiView.update(flight: flight, onDismiss: onDismiss)
    }

    static func dismantleUIView(_ uiView: MobileSSHFlightOverlayUIView, coordinator _: ()) {
        uiView.teardown()
    }
}

@MainActor
private final class MobileDisplayLinkProxy: NSObject {
    weak var owner: MobileSSHFlightOverlayUIView?
    init(owner: MobileSSHFlightOverlayUIView) { self.owner = owner }
    @objc func tick(_ link: CADisplayLink) {
        owner?.stepFrame(timestamp: link.timestamp)
    }
}

@MainActor
private final class MobileFlightSpaceBackdropUIView: UIView {
    private var pose: FlightFramePose?
    private let colorSpace = CGColorSpaceCreateDeviceRGB()
    private let spaceColors = [
        UIColor(red: 0.045, green: 0.085, blue: 0.175, alpha: 1.0).cgColor,
        UIColor(red: 0.018, green: 0.028, blue: 0.060, alpha: 1.0).cgColor,
    ] as CFArray
    private let coronaColors = [
        UIColor(red: 0.28, green: 0.70, blue: 1.0, alpha: 0.0).cgColor,
        UIColor(red: 0.32, green: 0.76, blue: 1.0, alpha: 0.62).cgColor,
        UIColor(red: 0.22, green: 0.56, blue: 1.0, alpha: 0.22).cgColor,
        UIColor.clear.cgColor,
    ] as CFArray
    private let coronaLocations: [CGFloat] = [0.70, 0.86, 0.94, 1.0]

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        isOpaque = true
        backgroundColor = UIColor(red: 0.018, green: 0.028, blue: 0.060, alpha: 1.0)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    func apply(pose: FlightFramePose) {
        self.pose = pose
        setNeedsDisplay()
    }

    override func draw(_: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext(), let pose, bounds.width > 1, bounds.height > 1 else { return }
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
        for star in MobileSpaceStar.field {
            var sx = (star.xFrac * w + parallaxX).truncatingRemainder(dividingBy: w)
            var sy = (star.yFrac * h + parallaxY).truncatingRemainder(dividingBy: h)
            if sx < 0 { sx += w }
            if sy < 0 { sy += h }
            let twinkle = 0.52 + 0.48 * sin(pose.elapsed * star.speed + star.phase)
            let alpha = star.brightness * twinkle
            ctx.setFillColor(star.tint.withAlphaComponent(alpha).cgColor)
            let sr = Double(star.radius)
            ctx.fillEllipse(in: CGRect(x: sx - sr, y: sy - sr, width: sr * 2, height: sr * 2))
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
private final class MobileFlightEndpointBadgeUIView: UIView {
    private let dot = UIView()
    private let flagLabel = UILabel()
    private let titleLabel = UILabel()
    private let row = UIStackView()
    private var cachedKey = ""

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        backgroundColor = UIColor(red: 0.05, green: 0.07, blue: 0.12, alpha: 0.86)
        layer.borderWidth = 0.9
        layer.cornerCurve = .continuous
        layer.shadowOpacity = 0.28
        layer.shadowRadius = 8
        layer.shadowOffset = CGSize(width: 0, height: 2)

        dot.layer.cornerRadius = 3.25
        dot.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            dot.widthAnchor.constraint(equalToConstant: 6.5),
            dot.heightAnchor.constraint(equalToConstant: 6.5),
        ])

        flagLabel.font = .systemFont(ofSize: 10.5)
        titleLabel.font = .systemFont(ofSize: 10.5, weight: .semibold)
        titleLabel.textColor = .white

        row.axis = .horizontal
        row.alignment = .center
        row.spacing = 5
        row.addArrangedSubview(dot)
        row.addArrangedSubview(flagLabel)
        row.addArrangedSubview(titleLabel)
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

    override func layoutSubviews() {
        super.layoutSubviews()
        layer.cornerRadius = bounds.height * 0.5
    }

    func configure(flag: String?, title: String, tint: UIColor) {
        let key = "\(flag ?? "")|\(title)|\(tint.hashValue)"
        guard key != cachedKey else { return }
        cachedKey = key
        dot.backgroundColor = tint
        layer.borderColor = tint.withAlphaComponent(0.80).cgColor
        layer.shadowColor = tint.cgColor
        if let flag, !flag.isEmpty {
            flagLabel.text = flag
            flagLabel.isHidden = false
        } else {
            flagLabel.isHidden = true
        }
        titleLabel.text = title
        let target = systemLayoutSizeFitting(UIView.layoutFittingCompressedSize)
        bounds.size = target
    }
}

@MainActor
private final class MobileFlightEffectsOverlayUIView: UIView {
    private let originBadge = MobileFlightEndpointBadgeUIView()
    private let destBadge = MobileFlightEndpointBadgeUIView()
    private var pose: FlightFramePose?
    private var originFlag: String?
    private var originTitle = ""
    private var destFlag: String?
    private var destTitle = ""
    private let colorSpace = CGColorSpaceCreateDeviceRGB()

    private let airplaneImage: UIImage? = {
        let cfg = UIImage.SymbolConfiguration(pointSize: 22, weight: .bold)
        return UIImage(systemName: "airplane", withConfiguration: cfg)?
            .withTintColor(.white, renderingMode: .alwaysOriginal)
    }()

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        backgroundColor = .clear
        originBadge.isHidden = true
        destBadge.isHidden = true
        addSubview(originBadge)
        addSubview(destBadge)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    func updateEndpoints(flight: SSHFlightCoordinator.Flight) {
        originFlag = flight.origin.flag
        originTitle = flight.origin.subtitle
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
            let series2 = UIColor(red: 0.42, green: 0.74, blue: 0.95, alpha: 1.0)
            let accent = UIColor(red: 0.52, green: 0.51, blue: 1.0, alpha: 1.0)
            let success = UIColor(red: 0.20, green: 0.82, blue: 0.35, alpha: 1.0)

            if originProj.visibility > 0.06 {
                originBadge.configure(flag: originFlag, title: originTitle, tint: series2)
                let cx = min(max(78, originProj.point.x), max(78, size.width - 78))
                let cy = max(40, originProj.point.y - 26)
                originBadge.center = CGPoint(x: cx, y: cy)
                originBadge.alpha = originProj.visibility
                originBadge.isHidden = false
            } else {
                originBadge.isHidden = true
            }

            if destProj.visibility > 0.06 {
                destBadge.configure(flag: destFlag, title: destTitle, tint: landed ? success : accent)
                let cx = min(max(78, destProj.point.x), max(78, size.width - 78))
                let cy = max(40, destProj.point.y - 26)
                destBadge.center = CGPoint(x: cx, y: cy)
                destBadge.alpha = destProj.visibility
                destBadge.isHidden = false
            } else {
                destBadge.isHidden = true
            }
        }
        setNeedsDisplay()
    }

    override func draw(_: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext(), let pose, bounds.width > 2, bounds.height > 2 else { return }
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
        let series2 = UIColor(red: 0.42, green: 0.74, blue: 0.95, alpha: 1.0)
        let accent = UIColor(red: 0.52, green: 0.51, blue: 1.0, alpha: 1.0)
        let success = UIColor(red: 0.20, green: 0.82, blue: 0.35, alpha: 1.0)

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

        if destProj.visibility > 0.08 {
            let color = landed ? success : accent
            let ringCount = landed ? 3 : 2
            ctx.setLineWidth(landed ? 2.2 : 1.4)
            for ringIdx in 0 ..< ringCount {
                let phase = (pose.elapsed * (landed ? 1.9 : 1.3) + Double(ringIdx) / Double(ringCount)).truncatingRemainder(dividingBy: 1.0)
                let radius = CGFloat(7 + phase * (landed ? 38 : 22))
                let alpha = (1.0 - phase) * (landed ? 0.95 : 0.62) * destProj.visibility
                ctx.setStrokeColor(color.withAlphaComponent(alpha).cgColor)
                ctx.strokeEllipse(in: CGRect(x: destProj.point.x - radius, y: destProj.point.y - radius, width: radius * 2, height: radius * 2))
            }

            if pose.flightProgress > 0.68 || landed {
                let lockProgress = landed ? 1.0 : min(1.0, (pose.flightProgress - 0.68) / 0.30)
                let lockRadius = CGFloat(24.0 - 9.0 * lockProgress)
                let spin = pose.elapsed * (landed ? 0.7 : 2.2)
                let lockAlpha = (0.35 + 0.55 * lockProgress) * destProj.visibility
                ctx.setStrokeColor((landed ? success : series2).withAlphaComponent(lockAlpha).cgColor)
                ctx.setLineWidth(1.6)
                ctx.setLineCap(.round)
                for seg in 0 ..< 4 {
                    let startAngle = spin + Double(seg) * (.pi / 2.0) + 0.18
                    let endAngle = startAngle + (.pi / 2.0) - 0.36
                    ctx.beginPath()
                    ctx.addArc(center: destProj.point, radius: lockRadius, startAngle: CGFloat(startAngle), endAngle: CGFloat(endAngle), clockwise: false)
                    ctx.strokePath()
                }
            }
        }

        if pose.phase != .wholeEarthDive {
            let shadowR = CGFloat(4.5 + sin(pose.flightProgress * .pi) * 6.0)
            ctx.setFillColor(UIColor.black.withAlphaComponent(0.36).cgColor)
            ctx.fillEllipse(in: CGRect(x: groundProj.point.x - shadowR, y: groundProj.point.y - shadowR * 0.55, width: shadowR * 2, height: shadowR * 1.1))
        }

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
                let c = idx < 4 ? UIColor.white : series2
                ctx.setFillColor(c.withAlphaComponent(decay * decay * 0.85 * shimmer).cgColor)
                ctx.fillEllipse(in: CGRect(x: sp.point.x - r, y: sp.point.y - r, width: r * 2, height: r * 2))
            }
        }

        let planeAppear = pose.phase == .wholeEarthDive
            ? max(0.0, min(1.0, (pose.elapsed - 0.16) / 0.28))
            : 1.0
        guard planeAppear > 0.01 else { return }

        let primaryGlow = landed ? success : series2
        let outerGlow = landed ? success : accent

        if pose.phase == .inFlight {
            ctx.saveGState()
            ctx.translateBy(x: planeProj.point.x, y: planeProj.point.y)
            ctx.rotate(by: CGFloat(headingRad))
            let contrailColors = [
                UIColor.clear.cgColor,
                series2.withAlphaComponent(0.32 * planeAppear).cgColor,
                UIColor.white.withAlphaComponent(0.65 * planeAppear).cgColor,
            ] as CFArray
            if let grad = CGGradient(colorsSpace: colorSpace, colors: contrailColors, locations: [0.0, 0.55, 1.0]) {
                ctx.saveGState()
                ctx.clip(to: CGRect(x: -37, y: -2.6, width: 34, height: 5.2))
                ctx.drawLinearGradient(grad, start: CGPoint(x: -37, y: 0), end: CGPoint(x: -3, y: 0), options: [])
                ctx.restoreGState()
            }
            ctx.restoreGState()
        }

        let glowColors = [
            primaryGlow.withAlphaComponent(0.78 * planeAppear).cgColor,
            outerGlow.withAlphaComponent(0.28 * planeAppear).cgColor,
            UIColor.clear.cgColor,
        ] as CFArray
        if let grad = CGGradient(colorsSpace: colorSpace, colors: glowColors, locations: [0.0, 0.50, 1.0]) {
            ctx.drawRadialGradient(
                grad,
                startCenter: planeProj.point,
                startRadius: 2,
                endCenter: planeProj.point,
                endRadius: 28,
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
            ctx.setShadow(offset: .zero, blur: 8, color: primaryGlow.withAlphaComponent(0.95).cgColor)
            airplaneImage.draw(in: CGRect(x: -imgSize.width * 0.5, y: -imgSize.height * 0.5, width: imgSize.width, height: imgSize.height))
            ctx.restoreGState()
        }
    }
}

@MainActor
private final class MobileMiniRouteTrackUIView: UIView {
    private var progress: Double = 0
    private var landed = false
    private let planeImage: UIImage? = {
        let cfg = UIImage.SymbolConfiguration(pointSize: 10, weight: .bold)
        return UIImage(systemName: "airplane", withConfiguration: cfg)?
            .withTintColor(.white, renderingMode: .alwaysOriginal)
    }()
    private let checkImage: UIImage? = {
        let cfg = UIImage.SymbolConfiguration(pointSize: 10, weight: .bold)
        return UIImage(systemName: "checkmark.circle.fill", withConfiguration: cfg)?
            .withTintColor(.systemGreen, renderingMode: .alwaysOriginal)
    }()

    override var intrinsicContentSize: CGSize { CGSize(width: 56, height: 16) }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isOpaque = false
        setContentHuggingPriority(.defaultLow, for: .horizontal)
        widthAnchor.constraint(greaterThanOrEqualToConstant: 34).isActive = true
        widthAnchor.constraint(lessThanOrEqualToConstant: 80).isActive = true
        heightAnchor.constraint(equalToConstant: 16).isActive = true
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    func update(progress: Double, landed: Bool) {
        self.progress = max(0, min(1, progress))
        self.landed = landed
        setNeedsDisplay()
    }

    override func draw(_: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext(), bounds.width > 12 else { return }
        let midY = bounds.midY
        let w = bounds.width
        let planeX = max(7, min(w - 7, w * CGFloat(progress)))
        let series2 = UIColor(red: 0.42, green: 0.74, blue: 0.95, alpha: 1.0)

        ctx.saveGState()
        ctx.setStrokeColor(UIColor.white.withAlphaComponent(0.24).cgColor)
        ctx.setLineWidth(1)
        ctx.setLineDash(phase: 0, lengths: [3, 3])
        ctx.move(to: CGPoint(x: 4, y: midY))
        ctx.addLine(to: CGPoint(x: max(4, w - 4), y: midY))
        ctx.strokePath()
        ctx.restoreGState()

        ctx.setFillColor((landed ? UIColor.systemGreen : series2).cgColor)
        let barPath = UIBezierPath(roundedRect: CGRect(x: 0, y: midY - 0.8, width: planeX, height: 1.6), cornerRadius: 0.8)
        barPath.fill()

        if let img = landed ? checkImage : planeImage {
            let sz = img.size
            ctx.saveGState()
            ctx.setShadow(offset: .zero, blur: 3, color: (landed ? UIColor.systemGreen : series2).withAlphaComponent(0.9).cgColor)
            img.draw(in: CGRect(x: planeX - sz.width * 0.5, y: midY - sz.height * 0.5, width: sz.width, height: sz.height))
            ctx.restoreGState()
        }
    }
}

@MainActor
private final class MobileFlightStatusBarUIView: UIView {
    private let glass = RXGlassSurfaceView(style: .regular, cornerRadius: 18)
    private let regularRow = UIStackView()
    private let compactTopRow = UIStackView()
    private let compactMetaRow = UIStackView()
    private let miniTrack = MobileMiniRouteTrackUIView()
    private let compactDot = UIView()
    private let compactStatusLabel = UILabel()
    private let compactCoordLabel = UILabel()
    private let compactDistLabel = UILabel()
    private let compactPctLabel = UILabel()
    private let regularStatusIcon = UIImageView()
    private let regularStatusLabel = UILabel()
    private let regularCoordLabel = UILabel()
    private let regularDistLabel = UILabel()
    private let trackView = UIView()
    private let fillLayer = CAGradientLayer()
    private let tipLayer = CALayer()
    private let skipBtn = UIButton(type: .system)
    private var lastPhase: FlightFramePose.Phase?

    // Dedicated endpoint labels per layout mode so toggling regular/compact never reparents
    private let rOriginFlag = UILabel(), rOriginTitle = UILabel(), rOriginSub = UILabel()
    private let rDestFlag = UILabel(), rDestTitle = UILabel(), rDestSub = UILabel()
    private let cOriginFlag = UILabel(), cOriginTitle = UILabel(), cOriginSub = UILabel()
    private let cDestFlag = UILabel(), cDestTitle = UILabel(), cDestSub = UILabel()
    private let rSkipHolder = UIView()
    private let cSkipHolder = UIView()
    var onSkip: (() -> Void)?

    init(flight: SSHFlightCoordinator.Flight, distanceKm: Double) {
        super.init(frame: .zero)
        overrideUserInterfaceStyle = .dark
        backgroundColor = .clear
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = 0.35
        layer.shadowRadius = 20
        layer.shadowOffset = CGSize(width: 0, height: 8)

        glass.translatesAutoresizingMaskIntoConstraints = false
        addSubview(glass)
        NSLayoutConstraint.activate([
            glass.leadingAnchor.constraint(equalTo: leadingAnchor),
            glass.trailingAnchor.constraint(equalTo: trailingAnchor),
            glass.topAnchor.constraint(equalTo: topAnchor),
            glass.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])

        var btnCfg = UIButton.Configuration.rxGlass()
        btnCfg.title = String(localized: "Skip")
        btnCfg.baseBackgroundColor = UIColor.white.withAlphaComponent(0.10)
        btnCfg.baseForegroundColor = UIColor.white.withAlphaComponent(0.84)
        btnCfg.cornerStyle = .capsule
        btnCfg.contentInsets = NSDirectionalEdgeInsets(top: 5, leading: 10, bottom: 5, trailing: 10)
        btnCfg.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var out = incoming
            out.font = .systemFont(ofSize: 10.5, weight: .semibold)
            return out
        }
        skipBtn.configuration = btnCfg
        skipBtn.setContentHuggingPriority(.required, for: .horizontal)
        skipBtn.setContentCompressionResistancePriority(.required, for: .horizontal)
        skipBtn.addAction(UIAction { [weak self] _ in self?.onSkip?() }, for: .touchUpInside)

        // Regular layout (iPad)
        let rOrigin = makeEndpoint(flag: rOriginFlag, title: rOriginTitle, sub: rOriginSub, alignRight: false, leadingFlag: true)
        let rDest = makeEndpoint(flag: rDestFlag, title: rDestTitle, sub: rDestSub, alignRight: true, leadingFlag: false)
        regularStatusIcon.preferredSymbolConfiguration = .init(pointSize: 11, weight: .semibold)
        regularStatusLabel.font = .systemFont(ofSize: 11.5, weight: .semibold)
        regularStatusLabel.textColor = .white
        let rStatusTop = UIStackView(arrangedSubviews: [regularStatusIcon, regularStatusLabel])
        rStatusTop.axis = .horizontal; rStatusTop.alignment = .center; rStatusTop.spacing = 5
        regularCoordLabel.font = .monospacedSystemFont(ofSize: 10, weight: .medium)
        regularCoordLabel.textColor = UIColor.white.withAlphaComponent(0.65)
        regularDistLabel.font = .monospacedDigitSystemFont(ofSize: 10, weight: .semibold)
        regularDistLabel.textColor = UIColor.white.withAlphaComponent(0.65)
        let rStatusSub = UIStackView(arrangedSubviews: [regularCoordLabel, regularDistLabel])
        rStatusSub.axis = .horizontal; rStatusSub.alignment = .center; rStatusSub.spacing = 8
        let rCenter = UIStackView(arrangedSubviews: [rStatusTop, rStatusSub])
        rCenter.axis = .vertical; rCenter.alignment = .center; rCenter.spacing = 2.5

        regularRow.axis = .horizontal
        regularRow.alignment = .center
        regularRow.spacing = 10
        regularRow.addArrangedSubview(rOrigin)
        regularRow.addArrangedSubview(UIView())
        regularRow.addArrangedSubview(rCenter)
        regularRow.addArrangedSubview(UIView())
        regularRow.addArrangedSubview(rDest)
        regularRow.addArrangedSubview(rSkipHolder)

        // Compact layout (iPhone)
        let cOrigin = makeEndpoint(flag: cOriginFlag, title: cOriginTitle, sub: cOriginSub, alignRight: false, leadingFlag: true)
        let cDest = makeEndpoint(flag: cDestFlag, title: cDestTitle, sub: cDestSub, alignRight: false, leadingFlag: false)
        compactTopRow.axis = .horizontal
        compactTopRow.alignment = .center
        compactTopRow.spacing = 8
        compactTopRow.addArrangedSubview(cOrigin)
        compactTopRow.addArrangedSubview(miniTrack)
        compactTopRow.addArrangedSubview(cDest)
        compactTopRow.addArrangedSubview(cSkipHolder)

        compactDot.layer.cornerRadius = 3
        compactDot.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            compactDot.widthAnchor.constraint(equalToConstant: 6),
            compactDot.heightAnchor.constraint(equalToConstant: 6),
        ])
        compactStatusLabel.font = .systemFont(ofSize: 11, weight: .semibold)
        compactStatusLabel.textColor = .white
        let cStatusGroup = UIStackView(arrangedSubviews: [compactDot, compactStatusLabel])
        cStatusGroup.axis = .horizontal; cStatusGroup.alignment = .center; cStatusGroup.spacing = 5
        compactCoordLabel.font = .monospacedSystemFont(ofSize: 10, weight: .medium)
        compactCoordLabel.textColor = UIColor.white.withAlphaComponent(0.65)
        compactDistLabel.font = .monospacedDigitSystemFont(ofSize: 10, weight: .semibold)
        compactDistLabel.textColor = UIColor.white.withAlphaComponent(0.65)
        compactPctLabel.font = .monospacedDigitSystemFont(ofSize: 10, weight: .bold)
        compactMetaRow.axis = .horizontal
        compactMetaRow.alignment = .center
        compactMetaRow.spacing = 8
        compactMetaRow.addArrangedSubview(cStatusGroup)
        compactMetaRow.addArrangedSubview(UIView())
        compactMetaRow.addArrangedSubview(compactCoordLabel)
        compactMetaRow.addArrangedSubview(compactDistLabel)
        compactMetaRow.addArrangedSubview(compactPctLabel)

        trackView.backgroundColor = UIColor.white.withAlphaComponent(0.14)
        trackView.layer.cornerRadius = 2
        trackView.clipsToBounds = false
        trackView.translatesAutoresizingMaskIntoConstraints = false
        trackView.heightAnchor.constraint(equalToConstant: 4).isActive = true

        fillLayer.cornerRadius = 2
        fillLayer.startPoint = CGPoint(x: 0, y: 0.5)
        fillLayer.endPoint = CGPoint(x: 1, y: 0.5)
        fillLayer.shadowRadius = 5
        fillLayer.shadowOpacity = 0.70
        fillLayer.shadowOffset = .zero
        trackView.layer.addSublayer(fillLayer)

        tipLayer.backgroundColor = UIColor.white.cgColor
        tipLayer.cornerRadius = 3
        tipLayer.shadowRadius = 4
        tipLayer.shadowOpacity = 1.0
        tipLayer.shadowOffset = .zero
        trackView.layer.addSublayer(tipLayer)

        let outer = UIStackView(arrangedSubviews: [regularRow, compactTopRow, compactMetaRow, trackView])
        outer.axis = .vertical
        outer.spacing = 10
        outer.translatesAutoresizingMaskIntoConstraints = false
        glass.contentView.addSubview(outer)
        NSLayoutConstraint.activate([
            outer.leadingAnchor.constraint(equalTo: glass.contentView.leadingAnchor, constant: 14),
            outer.trailingAnchor.constraint(equalTo: glass.contentView.trailingAnchor, constant: -14),
            outer.topAnchor.constraint(equalTo: glass.contentView.topAnchor, constant: 12),
            outer.bottomAnchor.constraint(equalTo: glass.contentView.bottomAnchor, constant: -12),
        ])

        configureEndpoints(flight: flight, distanceKm: distanceKm)
        applySizeClassLayout()

        registerForTraitChanges([UITraitHorizontalSizeClass.self]) { (self: MobileFlightStatusBarUIView, _) in
            self.applySizeClassLayout()
        }
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    private func makeEndpoint(flag: UILabel, title: UILabel, sub: UILabel, alignRight: Bool, leadingFlag: Bool) -> UIStackView {
        flag.font = .systemFont(ofSize: 13)
        title.font = .systemFont(ofSize: 11, weight: .semibold)
        title.textColor = .white
        title.textAlignment = alignRight ? .right : .left
        sub.font = .systemFont(ofSize: 10)
        sub.textColor = UIColor.white.withAlphaComponent(0.65)
        sub.textAlignment = alignRight ? .right : .left
        let text = UIStackView(arrangedSubviews: [title, sub])
        text.axis = .vertical
        text.alignment = alignRight ? .trailing : .leading
        text.spacing = 1
        let row = UIStackView(arrangedSubviews: leadingFlag ? [flag, text] : [text, flag])
        row.axis = .horizontal
        row.alignment = .center
        row.spacing = 5
        return row
    }

    private func applySizeClassLayout() {
        let isRegular = traitCollection.horizontalSizeClass == .regular
        regularRow.isHidden = !isRegular
        compactTopRow.isHidden = isRegular
        compactMetaRow.isHidden = isRegular

        let holder = isRegular ? rSkipHolder : cSkipHolder
        if skipBtn.superview !== holder {
            skipBtn.removeFromSuperview()
            skipBtn.translatesAutoresizingMaskIntoConstraints = false
            holder.addSubview(skipBtn)
            NSLayoutConstraint.activate([
                skipBtn.leadingAnchor.constraint(equalTo: holder.leadingAnchor),
                skipBtn.trailingAnchor.constraint(equalTo: holder.trailingAnchor),
                skipBtn.topAnchor.constraint(equalTo: holder.topAnchor),
                skipBtn.bottomAnchor.constraint(equalTo: holder.bottomAnchor),
            ])
        }
    }

    func configureEndpoints(flight: SSHFlightCoordinator.Flight, distanceKm: Double) {
        let oFlag = flight.origin.flag ?? ""
        let dFlag = flight.destination.flag ?? ""
        for fl in [rOriginFlag, cOriginFlag] { fl.text = oFlag; fl.isHidden = oFlag.isEmpty }
        for fl in [rDestFlag, cDestFlag] { fl.text = dFlag; fl.isHidden = dFlag.isEmpty }
        for l in [rOriginTitle, cOriginTitle] { l.text = flight.origin.label }
        for l in [rOriginSub, cOriginSub] { l.text = flight.origin.subtitle }
        for l in [rDestTitle, cDestTitle] { l.text = flight.destination.label }
        for l in [rDestSub, cDestSub] { l.text = flight.destination.subtitle }

        let distText: String? = if flight.destination.isLocal {
            String(localized: "Local")
        } else if distanceKm >= 1 {
            String(format: "%.0f km", distanceKm)
        } else {
            nil
        }
        for l in [regularDistLabel, compactDistLabel] {
            l.text = distText
            l.isHidden = (distText == nil)
        }
    }

    func apply(pose: FlightFramePose) {
        let landed = pose.phase == .landed
        let series2 = UIColor(red: 0.42, green: 0.74, blue: 0.95, alpha: 1.0)
        let accent = UIColor(red: 0.52, green: 0.51, blue: 1.0, alpha: 1.0)
        let success = UIColor(red: 0.20, green: 0.82, blue: 0.35, alpha: 1.0)
        if lastPhase != pose.phase {
            lastPhase = pose.phase
            let statusTitle = switch pose.phase {
            case .wholeEarthDive: String(localized: "Acquiring Origin")
            case .inFlight: String(localized: "Connecting via SSH…")
            case .landed: String(localized: "Connected")
            }
            let tint = landed ? UIColor.systemGreen : series2
            regularStatusIcon.image = UIImage(systemName: landed ? "checkmark.circle.fill" : "airplane.departure")
            regularStatusIcon.tintColor = tint
            regularStatusLabel.text = statusTitle
            compactStatusLabel.text = statusTitle
            compactDot.backgroundColor = tint
            compactPctLabel.textColor = tint
            fillLayer.colors = [accent.cgColor, series2.cgColor, (landed ? success : UIColor.white).cgColor]
            fillLayer.shadowColor = (landed ? success : series2).cgColor
            tipLayer.shadowColor = (landed ? success : series2).cgColor
        }

        let latDir = pose.currentLat >= 0 ? "N" : "S"
        let lonDir = pose.currentLon >= 0 ? "E" : "W"
        let coordText = String(format: "%.1f°%@  %.1f°%@", abs(pose.currentLat), latDir, abs(pose.currentLon), lonDir)
        regularCoordLabel.text = coordText
        compactCoordLabel.text = coordText
        compactPctLabel.text = "\(Int((pose.flightProgress * 100).rounded()))%"
        miniTrack.update(progress: pose.flightProgress, landed: landed)

        let totalW = trackView.bounds.width
        if totalW > 1 {
            let fillW = max(6, totalW * CGFloat(pose.flightProgress))
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            fillLayer.frame = CGRect(x: 0, y: 0, width: fillW, height: 4)
            tipLayer.frame = CGRect(x: max(0, fillW - 4), y: -1, width: 6, height: 6)
            CATransaction.commit()
        }
    }
}

@MainActor
final class MobileSSHFlightOverlayUIView: UIView {
    private var flight: SSHFlightCoordinator.Flight
    private var kinematics: FlightKinematics
    private var onDismiss: () -> Void
    private let sceneController = MobileSSHFlightSceneController()
    private let spaceView = MobileFlightSpaceBackdropUIView()
    private let scnView: SCNView
    private let effectsView = MobileFlightEffectsOverlayUIView()
    private let statusBar: MobileFlightStatusBarUIView
    nonisolated(unsafe) private var displayLink: CADisplayLink?
    private var startTime: CFTimeInterval?
    private var hapticsStarted = false
    private var dismissed = false

    init(flight: SSHFlightCoordinator.Flight, onDismiss: @escaping () -> Void) {
        self.flight = flight
        kinematics = FlightKinematics(flight: flight)
        self.onDismiss = onDismiss
        scnView = sceneController.makeView(kinematics: kinematics)
        statusBar = MobileFlightStatusBarUIView(flight: flight, distanceKm: kinematics.distanceKm)
        super.init(frame: .zero)
        overrideUserInterfaceStyle = .dark
        backgroundColor = .clear

        statusBar.onSkip = { [weak self] in
            self?.dismissFlight(withTapHaptic: true)
        }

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
        let idealBottom = statusBar.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -18)
        idealBottom.priority = .defaultHigh
        NSLayoutConstraint.activate([
            statusBar.centerXAnchor.constraint(equalTo: centerXAnchor),
            statusBar.leadingAnchor.constraint(greaterThanOrEqualTo: safeAreaLayoutGuide.leadingAnchor, constant: 14),
            statusBar.trailingAnchor.constraint(lessThanOrEqualTo: safeAreaLayoutGuide.trailingAnchor, constant: -14),
            statusBar.bottomAnchor.constraint(lessThanOrEqualTo: safeAreaLayoutGuide.bottomAnchor, constant: -10),
            statusBar.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor, constant: -18),
            idealBottom,
            statusBar.widthAnchor.constraint(lessThanOrEqualToConstant: 620),
            preferredWidth,
        ])

        let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap))
        tap.cancelsTouchesInView = false
        addGestureRecognizer(tap)

        apply(pose: kinematics.pose(at: 0))
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    deinit {
        displayLink?.invalidate()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard window != nil else {
            stopDisplayLink()
            return
        }
        if UIAccessibility.isReduceMotionEnabled {
            guard !dismissed else { return }
            dismissed = true
            DispatchQueue.main.async { [weak self] in
                self?.onDismiss()
            }
            return
        }
        if !hapticsStarted {
            hapticsStarted = true
            HapticsPreference.playSSHFlight(
                diveDuration: FlightKinematics.wholeEarthDuration,
                flightDuration: kinematics.flightDuration
            )
        }
        startDisplayLinkIfNeeded()
    }

    @objc private func handleTap() {
        dismissFlight(withTapHaptic: true)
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
        HapticsPreference.stopSSHFlight()
        sceneController.teardown()
    }

    private func startDisplayLinkIfNeeded() {
        guard displayLink == nil, !dismissed else { return }
        let proxy = MobileDisplayLinkProxy(owner: self)
        let link = CADisplayLink(target: proxy, selector: #selector(MobileDisplayLinkProxy.tick(_:)))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 120, preferred: 60)
        link.add(to: .main, forMode: .common)
        displayLink = link
    }

    private func stopDisplayLink() {
        displayLink?.invalidate()
        displayLink = nil
    }

    private func dismissFlight(withTapHaptic: Bool) {
        guard !dismissed else { return }
        dismissed = true
        stopDisplayLink()
        HapticsPreference.stopSSHFlight()
        if withTapHaptic {
            HapticsPreference.impact()
        }
        onDismiss()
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
            dismissFlight(withTapHaptic: false)
        }
    }

    private func apply(pose: FlightFramePose) {
        spaceView.apply(pose: pose)
        sceneController.apply(pose: pose)
        effectsView.apply(pose: pose)
        statusBar.apply(pose: pose)
    }
}
