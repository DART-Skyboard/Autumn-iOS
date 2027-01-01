import SwiftUI
import SceneKit
import simd
import Combine
import QuartzCore
import LEATRCore
import AutumnServices

// MARK: — BRPNSceneViewModel
// Live port of index.html initBRPN / animate / buildOrbMazeGeometry.
// JS names kept in comments. SceneKit, not WKWebView.

@MainActor
public final class BRPNSceneViewModel: ObservableObject {

    @Published public var shellStates: [BRPNShell: String] = [
        .geological: "FOUNDATION", .maritime: "REFLEX", .aerospace: "PERFORMANCE"
    ]
    @Published public var activeNodes: Int = 1
    @Published public var sessionId = String(UUID().uuidString.prefix(8).uppercased())
    @Published public var quantumSocket: Double = 6.9120
    @Published public var mazeCanSolve = false
    @Published public var isSolving = false
    /// Web NODES HUD steps 10/50/100/300/1200/2e6. User-orb default 300 (Justin).
    /// Web `_mantisNodeMax` JS default is 100 (radar contacts); user orbs use this cap.
    @Published public var mantisNodeMax: Int = 120 // perf budget (was 300)
    /// LIVE FEED — hide/show remote live-user buoyancy orbs. Persist (web has no toggle).
    @Published public var liveFeedEnabled: Bool = UserDefaults.standard.object(forKey: AutumnSettingsSync.liveFeedKey) as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(liveFeedEnabled, forKey: AutumnSettingsSync.liveFeedKey)
            applyLiveFeedVisibility()
            if liveFeedEnabled { Task { await pollPresence() } }
            AutumnSettingsSync.noteLocalChange()
        }
    }
    public var localUid: String = "ios-guest"
    public var localSid: String = "ios-guest"
    private var lastAshFire: Date = .distantPast
    private var lastJournalStar: Date = .distantPast
    private var ashStarBroadcastIds: Set<String> = []
    private var sessionOrder: [String] = []
    public var connectedUids: [String] { Array(sessionGroupNodes.keys) }

    public let scene = SCNScene()
    public var shells: [SCNNode] = []
    public var pathMeshNodes: [SCNNode] = []
    public static weak var shared: BRPNSceneViewModel?

    // MARK: — LEATR mind map — alternate 3D view, toggled from the HUD
    // (see BRPNSceneView's toggle next to LIVE FEED). Everything from the
    // buoyancy shell scene stays exactly as it was; this is purely an
    // additional, swappable layer built once and hidden by default.
    @Published public var showMindMapView: Bool = true { // merged: Ash Tree + BRPN one scene, always
        didSet { applyMindMapVisibility() }
    }
    private var mindMapScene: LeatrMindMapScene?

    private func applyMindMapVisibility() {
        if mindMapScene == nil, showMindMapView {
            let built = LeatrMindMapScene()
            mindMapScene = built
            if let built {
                scene.rootNode.addChildNode(built.rootGroup)
                animator.mindMapGroup = built.rootGroup
            }
        }
        mindMapScene?.rootGroup.isHidden = false // merged: tree reflex always visible
        if showMindMapView { mindMapScene?.startThinking() } else { mindMapScene?.stopThinking() }
        // Hide every existing top-level buoyancy-scene node while the mind
        // map is showing, and restore them when it's switched off — rather
        // than restructuring the many call sites elsewhere in this file
        // that add nodes directly under scene.rootNode (shells, particles,
        // mantis contacts, tool shapes, path meshes), which would have
        // meant touching working code across the whole view model just to
        // make room for an alternate view. The camera and lights are left
        // alone since both views share them.
        //
        // TF144: session group nodes (other connected users' own presence
        // in the scene) are a real exception to this, not an oversight —
        // toggling REFLEX MAP is a purely local, per-viewer preference for
        // how *you* see the scene. It should never make other people
        // disappear from it. This was the actual bug behind "nothing's
        // displaying when I'm toggled into the ash tree mode": the blanket
        // hide below, and the same-named per-node guard further down, both
        // caught session nodes along with everything else.
        // Merged scene: BRPN orb/shells/presence AND Ash Tree nodes
        // coexist — nothing is hidden. Tree is scaled around the orb.
        mindMapScene?.rootGroup.scale = SCNVector3(1.35, 1.35, 1.35)
    }

    /// Called at the end of every function elsewhere in this file that adds
    /// a new node directly to scene.rootNode after setup (mantis contacts,
    /// tool shapes) — so nodes created *while* the mind map is showing
    /// don't leak through as visible. Safe to call unconditionally; it's a
    /// no-op when the mind map isn't active. Deliberately NOT called from
    /// session-group creation (see the comment above) — other users' own
    /// presence stays visible regardless of this viewer's local toggle.
    func applyMindMapVisibility(to node: SCNNode) {
        // Merged scene: new nodes stay visible alongside the tree.
    }

    let animator = BRPNAnimator()
    var cameraNode: SCNNode?
    private var coreNode: SCNNode!
    private var mazeOrbGroup: SCNNode!
    private var particleNodes: [SCNNode] = []
    /// Remote buoyancy orbs keyed by session id (sid) — web `_sessionGroups`.
    private var sessionGroupNodes: [String: SCNNode] = [:]
    private var splineGroup: SCNNode?
    private var presenceTimer: Timer?
    private var mantisNodes: [SCNNode] = []
    /// TF134: holds the live-data subscriptions that actually feed
    /// injectMantisContacts — see startMantisLiveSync()'s doc comment for
    /// why this was necessary at all (short answer: nothing was calling
    /// injectMantisContacts, for any traffic type, until now).
    private var mantisCancellables = Set<AnyCancellable>()
    private var toolPivots: [SCNNode] = []

    // JS: shellColors=[0x00ffcc,0x0088ff,0xff4466]; shellRadii=[1.9,1.4,0.9]
    private let shellColors: [UIColor] = [
        ThreeJSGeometry.hex(0x00ffcc),
        ThreeJSGeometry.hex(0x0088ff),
        ThreeJSGeometry.hex(0xff4466),
    ]
    private let shellRadii: [Float] = [1.9, 1.4, 0.9]

    // MARK: — Setup  (JS initBRPN)
    private var didSetupScene = false

    public func setupScene() {
        // TF155: the actual landscape bug. This function used to run in
        // full every time BRPNSceneView's .onAppear refired — which
        // orientation changes do, since the portrait/landscape layout
        // swap changes this view's position in the hierarchy. It
        // unconditionally wiped every node in the scene, including
        // detaching the mind map's own rootGroup with no code path that
        // ever reattached it, then rebuilt the buoyancy shells fresh and
        // visible — with no way to know REFLEX MAP had been toggled on,
        // since didSet only fires on an actual value change, not a scene
        // rebuild. That's why toggling off and back on didn't help either:
        // mindMapScene was still non-nil, so applyMindMapVisibility just
        // flipped .isHidden on a rootGroup that was no longer even
        // attached to anything. sceneVM itself is a single, persistent
        // @StateObject created once at the app root (see AutumnApp.swift)
        // and never recreated by orientation changes — only the UIKit-side
        // SCNView needs reattaching on reappear (makeUIView/updateUIView
        // already do that via v.scene = vm.scene), not the scene graph
        // itself. Guarded so the real setup work only ever happens once.
        guard !didSetupScene else {
            // Scene graph itself doesn't need rebuilding (see above), but
            // presenceTimer was stopped by teardown() on .onDisappear and
            // does need restarting every time this view reappears —
            // invalidate-then-recreate is safe even if it's already nil.
            presenceTimer?.invalidate()
            presenceTimer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
                Task { await self?.pollPresence() }
            }
            return
        }
        didSetupScene = true
        applyMindMapVisibility() // merged Ash Tree in BRPN scene
        NotificationCenter.default.addObserver(
            forName: .autumnVisemePulse, object: nil, queue: .main
        ) { [weak self] note in
            guard let self else { return }
            let openness = (note.userInfo?["openness"] as? Double) ?? 0.4
            let scale = Float(1.0 + openness * 0.35)
            self.coreNode?.runAction(SCNAction.sequence([
                SCNAction.scale(to: CGFloat(scale), duration: 0.07),
                SCNAction.scale(to: 1.0, duration: 0.16)]))
            self.pulseShells(Float(openness) * 0.5)
        }
        Self.shared = self
        scene.background.contents = UIColor.clear

        // Clear previous
        scene.rootNode.childNodes.forEach { $0.removeFromParentNode() }
        shells.removeAll()
        particleNodes.removeAll()
        sessionGroupNodes.removeAll()
        sessionOrder.removeAll()
        pathMeshNodes.removeAll()
        toolPivots.removeAll()
        mantisNodes.removeAll()

        let amb = SCNNode()
        amb.light = { let l = SCNLight(); l.type = .ambient; l.intensity = 280; l.color = UIColor.white; return l }()
        scene.rootNode.addChildNode(amb)
        // Key + rim lights — only Phong materials (the Ash Shard crystal) react;
        // every constant wireframe material keeps its exact web colour.
        let key = SCNNode()
        key.light = { let l = SCNLight(); l.type = .omni; l.intensity = 900; l.color = UIColor.white; return l }()
        key.position = SCNVector3(2.5, 3, 4)
        key.name = "brpnKeyLight"
        scene.rootNode.addChildNode(key)
        let rim = SCNNode()
        rim.light = { let l = SCNLight(); l.type = .directional; l.intensity = 520; l.color = ThreeJSGeometry.hex(0x66e0ff); return l }()
        rim.eulerAngles = SCNVector3(Float(-0.4), Float.pi + 0.6, Float(0))
        rim.name = "brpnRimLight"
        scene.rootNode.addChildNode(rim)

        // Camera — JS: PerspectiveCamera(50,…,0.1,100) position.set(0,1.5,5) lookAt(0,0,0)
        let cam = SCNCamera()
        cam.fieldOfView = 50
        cam.zNear = 0.1
        cam.zFar = 100
        let camNode = SCNNode()
        camNode.camera = cam
        camNode.position = SCNVector3(0, 1.5, 5)
        camNode.look(at: SCNVector3(0, 0, 0))
        camNode.name = "brpnCam"
        scene.rootNode.addChildNode(camNode)
        cameraNode = camNode

        // Buoyancy shells — JS: IcosahedronGeometry(shellRadii[i], 1) opacity 0.18+i*0.08
        for (i, radius) in shellRadii.enumerated() {
            let geo = ThreeJSGeometry.icosahedron(radius: radius, detail: 1)
            geo.materials = [ThreeJSGeometry.wireMat(shellColors[i], opacity: CGFloat(0.18 + Float(i) * 0.08))]
            BRPNShaderFX.makeLuminous(geo.firstMaterial, rimPower: 2.4, rimGain: 1.7, energyGain: 0.9, energyFreq: 5.5 + Float(i))
            let mesh = SCNNode(geometry: geo)
            mesh.name = "shell_\(i)" // GEO / MAR / AERO
            scene.rootNode.addChildNode(mesh)
            shells.append(mesh)
        }

        // Full-liquid scene: each buoyancy shell is its own
        // subsurface liquid-metal orb layer, interacting (counter-
        // rotation, breathing, colour bleed via hue offset).
        for (i, radius) in shellRadii.enumerated() {
            let orb = SCNSphere(radius: CGFloat(radius * 0.55)) // scale cap: never fills scene
            orb.segmentCount = 24
            orb.materials = [BRPNShaderFX.liquid(
                shellColors[i], opacity: CGFloat(0.34 - Float(i) * 0.04),
                hue: Float(i) * 0.33)]
            let node = SCNNode(geometry: orb)
            node.name = "liquid-shell-\(i)"
            node.renderingOrder = 3 - i // inner first, outer last
            node.runAction(SCNAction.repeatForever(SCNAction.rotateBy(
                x: 0, y: CGFloat(i % 2 == 0 ? 1 : -1) * .pi * 2,
                z: 0, duration: 40 - Double(i) * 8)))
            node.runAction(SCNAction.repeatForever(SCNAction.sequence([
                SCNAction.scale(to: 1.025, duration: 1.6 + Double(i) * 0.5),
                SCNAction.scale(to: 0.99, duration: 1.6 + Double(i) * 0.5)])))
            scene.rootNode.addChildNode(node)
        }
        // Session cube: transparent liquid cube around the maze core.
        let cubeGeo = SCNBox(width: 0.9, height: 0.9, length: 0.9,
                             chamferRadius: 0.06)
        cubeGeo.materials = [BRPNShaderFX.liquid(
            ThreeJSGeometry.hex(0x66e0ff), opacity: 0.26, hue: 0.5)]
        let cubeNode = SCNNode(geometry: cubeGeo)
        cubeNode.name = "liquid-session-cube"
        cubeNode.runAction(SCNAction.repeatForever(
            SCNAction.rotateBy(x: 0.6, y: .pi * 2, z: 0, duration: 28)))
        scene.rootNode.addChildNode(cubeNode)
        // Audio waveform ring + shell-to-shell signal pulses.
        for i in 0..<24 {
            let ang = Float(i) / 24 * .pi * 2
            let seg = SCNSphere(radius: 0.02)
            seg.segmentCount = 6
            seg.materials = [BRPNShaderFX.liquid(
                ThreeJSGeometry.hex(0xffd959), opacity: 0.45,
                hue: Float(i) / 24)]
            let n = SCNNode(geometry: seg)
            n.position = SCNVector3(cos(ang) * 1.62,
                                    sin(Float(i) * 0.9) * 0.08,
                                    sin(ang) * 1.62)
            n.name = "liquid-waveform"
            n.runAction(SCNAction.repeatForever(SCNAction.sequence([
                SCNAction.moveBy(x: 0, y: 0.09, z: 0,
                                 duration: 0.5 + Double(i % 7) * 0.07),
                SCNAction.moveBy(x: 0, y: -0.09, z: 0,
                                 duration: 0.5 + Double(i % 7) * 0.07)])))
            scene.rootNode.addChildNode(n)
        }
        for c in 0..<6 {
            let ang = Float(c) / 6 * .pi * 2
            let pulseGeo = SCNSphere(radius: 0.035)
            pulseGeo.segmentCount = 6
            pulseGeo.materials = [BRPNShaderFX.liquid(
                shellColors[(c + 1) % 3], opacity: 0.6,
                hue: Float(c) / 6)]
            let pulse = SCNNode(geometry: pulseGeo)
            pulse.name = "liquid-signal-pulse"
            let from = SCNVector3(cos(ang) * 0.9, -0.4, sin(ang) * 0.9)
            let mid = SCNVector3(cos(ang + 0.9) * 1.4, 0.45,
                                 sin(ang + 0.9) * 1.4)
            let to = SCNVector3(cos(ang + 1.8) * 1.9, -0.3,
                                sin(ang + 1.8) * 1.9)
            pulse.position = from
            pulse.runAction(SCNAction.repeatForever(SCNAction.sequence([
                SCNAction.move(to: mid, duration: 2.2),
                SCNAction.move(to: to, duration: 2.2),
                SCNAction.move(to: from, duration: 0.01),
                SCNAction.wait(duration: Double(c % 5) * 0.4)])))
            scene.rootNode.addChildNode(pulse)
        }

        // Core sphere — JS: SphereGeometry(0.18, 12, 12) opacity 0.18 wireframe 0x00ffcc
        let cg = SCNSphere(radius: 0.18)
        cg.segmentCount = 12
        cg.materials = [ThreeJSGeometry.wireMat(ThreeJSGeometry.hex(0x00ffcc), opacity: 0.18)]
        BRPNShaderFX.makeLuminous(cg.firstMaterial, rimPower: 1.8, rimGain: 2.0, energyGain: 1.1, energyFreq: 14)
        coreNode = SCNNode(geometry: cg)
        coreNode.name = "core"
        scene.rootNode.addChildNode(coreNode)
        // SDF fluid orb (sparse raymarching metaballs, liquid-metal):
        // occupancy skipping via SDF bound, adaptive step budget in
        // shader (28 steps), billboard plane — light on phone GPU.
        let sdfPlane = SCNPlane(width: 1.12, height: 1.12)
        let sdfMat = SCNMaterial()
        sdfMat.isDoubleSided = true
        sdfMat.blendMode = .alpha
        sdfMat.writesToDepthBuffer = false
        sdfMat.lightingModel = .constant
        sdfMat.diffuse.contents = UIColor.clear
        // SceneKit shader modifiers are Metal Shading Language
        // (float2/float3), NOT GLSL (vec2/vec3): the GLSL version
        // failed to compile and SceneKit rendered the plane as a
        // solid magenta square. Miss = alpha 0, never magenta.
        sdfMat.shaderModifiers = [.fragment: """
        #pragma body
        float orbT = scn_frame.time;
        float2 orbUV = _surface.diffuseTexcoord * 2.0 - 1.0;
        float3 orbRO = float3(0.0, 0.0, 2.6);
        float3 orbRD = normalize(float3(orbUV, -1.6));
        float orbDist = 0.0;
        float orbHit = 0.0;
        float3 orbP = orbRO;
        for (int i = 0; i < 20; i++) { // raymarch budget
            orbP = orbRO + orbRD * orbDist;
            float d = 1e5;
            for (int j = 0; j < 5; j++) {
                float fi = float(j);
                float3 c = float3(sin(orbT*0.6+fi*1.7),
                                  cos(orbT*0.48+fi*2.3),
                                  sin(orbT*0.36+fi)) * 0.3;
                float r = 0.34 + 0.1 * sin(orbT*0.6+fi*3.0);
                float sd = length(orbP - c) - r;
                float h = clamp(0.5 + 0.5*(d-sd)/0.45, 0.0, 1.0);
                d = mix(d, sd, h) - 0.45*h*(1.0-h);
            }
            if (d < 0.002) { orbHit = 1.0; break; }
            orbDist += max(d * 0.9, 0.01);
            if (orbDist > 5.0) break;
        }
        if (orbHit < 0.5) {
            _output.color = float4(0.0, 0.0, 0.0, 0.0);
        } else {
            // Liquid metal: gradient normal from the SDF field,
            // fresnel reflection over a teal-to-gold environment.
            float eps = 0.012;
            float3 grad = float3(0.0);
            for (int axis = 0; axis < 3; axis++) {
                float3 off = float3(axis == 0 ? eps : 0.0,
                                    axis == 1 ? eps : 0.0,
                                    axis == 2 ? eps : 0.0);
                float dPlus = 1e5;
                float dMinus = 1e5;
                for (int j = 0; j < 5; j++) {
                    float fi = float(j);
                    float3 c = float3(sin(orbT*0.6+fi*1.7),
                                      cos(orbT*0.48+fi*2.3),
                                      sin(orbT*0.36+fi)) * 0.3;
                    float r = 0.34 + 0.1 * sin(orbT*0.6+fi*3.0);
                    float sdP = length(orbP + off - c) - r;
                    float hP = clamp(0.5 + 0.5*(dPlus-sdP)/0.45, 0.0, 1.0);
                    dPlus = mix(dPlus, sdP, hP) - 0.45*hP*(1.0-hP);
                    float sdM = length(orbP - off - c) - r;
                    float hM = clamp(0.5 + 0.5*(dMinus-sdM)/0.45, 0.0, 1.0);
                    dMinus = mix(dMinus, sdM, hM) - 0.45*hM*(1.0-hM);
                }
                grad[axis] = dPlus - dMinus;
            }
            float3 orbN = normalize(grad);
            float3 orbV = normalize(orbRO - orbP);
            float fres = pow(1.0 - clamp(dot(orbN, orbV), 0.0, 1.0), 3.0);
            float3 refl = reflect(-orbV, orbN);
            float envMix = clamp(refl.y * 0.5 + 0.5, 0.0, 1.0);
            float3 env = mix(float3(0.01, 0.16, 0.22),
                             float3(0.55, 0.42, 0.18), envMix);
            float3 base = mix(float3(0.0, 0.42, 0.55),
                              float3(0.45, 0.55, 0.65), fres);
            float3 lightDir = normalize(float3(0.5, 0.8, 0.6));
            float spec = pow(clamp(dot(refl, lightDir), 0.0, 1.0), 48.0);
            float3 col = base * 0.3 + env * (0.12 + fres * 0.4)
                + float3(0.6) * spec;
            col = col * (2.51 * col + 0.03) / (col * (2.43 * col + 0.59) + 0.14);
            float lum = dot(col, float3(0.299, 0.587, 0.114));
            col = clamp(mix(float3(lum), col, 1.4), 0.0, 0.8);
            _output.color = float4(col * 0.6, 0.6); // premultiplied
        }
        """]
        sdfPlane.materials = [sdfMat]
        let sdfNode = SCNNode(geometry: sdfPlane)
        sdfNode.name = "sdf-fluid-orb"
        sdfNode.constraints = [SCNBillboardConstraint()]
        sdfNode.renderingOrder = 2
        scene.rootNode.addChildNode(sdfNode)

        // LEMAC 3D maze at core — JS: mazeOrbGroup + buildOrbMazeGeometry()
        mazeOrbGroup = SCNNode()
        mazeOrbGroup.name = "mazeOrb"
        scene.rootNode.addChildNode(mazeOrbGroup)
        buildOrbMazeGeometry()

        // Orbital particles — JS: 30 × SphereGeometry(0.025,4,4) r=0.55+rand*1.45
        var pdata: [(r: Float, spd: Float, off: Float, yOff: Float)] = []
        for i in 0..<18 {
            let pg = SCNSphere(radius: 0.025)
            pg.segmentCount = 4
            pg.materials = [ThreeJSGeometry.basicMat(shellColors[i % 3], opacity: 0.7)]
            let p = SCNNode(geometry: pg)
            let r = 0.55 + Float.random(in: 0..<1) * 1.45
            let spd = 0.3 + Float.random(in: 0..<1) * 1.2
            let off = Float.random(in: 0..<(Float.pi * 2))
            let yOff = (Float.random(in: 0..<1) - 0.5) * 1.6
            pdata.append((r, spd, off, yOff))
            scene.rootNode.addChildNode(p)
            particleNodes.append(p)
        }

        spawnToolShapes()

        // Plasma splines, MIST / Ash Shard FX, audio arcs (BRPNEffects.swift).
        animator.fx.install(in: scene.rootNode)
        splineGroup = animator.fx.splineRoot
        animator.fx.onShardArrived = { [weak self] receive in
            self?.pulseShells(receive ? 1.5 : 0.6)
        }
        // Shell 64 x-ray activity node (readnodes.shell64 → Shell64NodeLayer.swift).
        animator.shell64.install(in: scene.rootNode)
        animator.shell64.setLiveFeed(liveFeedEnabled)

        animator.configure(
            shells: shells,
            core: coreNode,
            mazeOrbGroup: mazeOrbGroup,
            particles: particleNodes,
            particleData: pdata,
            camera: camNode,
            shellColors: shellColors
        )
        animator.onPublishedSolve = { [weak self] solving, can in
            DispatchQueue.main.async {
                self?.isSolving = solving
                self?.mazeCanSolve = can
            }
        }
        animator.onRegen = { [weak self] in
            DispatchQueue.main.async { self?.buildOrbMazeGeometry() }
        }
        animator.pathMeshNodes = pathMeshNodes

        presenceTimer?.invalidate()
        presenceTimer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            Task { await self?.pollPresence() }
        }
    }

    // MARK: — Tool shape swarm  (JS makeToolShape / toolDefs)
    private func spawnToolShapes() {
        struct Def { let type: String; let color: UInt32; let count: Int }
        let toolDefs: [Def] = [
            Def(type: "knife", color: 0xff4466, count: 4),
            Def(type: "stick", color: 0x00ffcc, count: 4),
            Def(type: "hammer", color: 0x0088ff, count: 3),
            Def(type: "envelope", color: 0x88ccff, count: 3),
            Def(type: "scissors", color: 0xff8844, count: 3),
        ]
        var insts: [BRPNAnimator.ToolInst] = []
        for def in toolDefs {
            for i in 0..<def.count {
                let shellLayer = i % 3
                let baseR = shellRadii[shellLayer]
                let r = baseR * (0.85 + Float.random(in: 0..<1) * 0.3)
                let spd = 0.004 + Float.random(in: 0..<1) * 0.012
                let off = Float.random(in: 0..<(Float.pi * 2))
                let verts = BRPNToolShapes.verts(def.type)
                guard let mesh = ThreeJSGeometry.lineSegments(verts, color: ThreeJSGeometry.hex(def.color), opacity: 0) else { continue }
                mesh.scale = SCNVector3(0.55, 0.55, 0.55)
                let pivot = SCNNode()
                pivot.addChildNode(mesh)
                scene.rootNode.addChildNode(pivot)
                toolPivots.append(pivot)
                var inst = BRPNAnimator.ToolInst()
                inst.pivot = pivot
                inst.mesh = mesh
                inst.orbitRadius = r
                inst.orbitSpeed = spd
                inst.orbitOffset = off
                inst.shellLayer = shellLayer
                inst.tiltX = (Float.random(in: 0..<1) - 0.5) * Float.pi
                inst.tiltZ = (Float.random(in: 0..<1) - 0.5) * Float.pi
                insts.append(inst)
            }
        }
        animator.tools = insts
    }

    // MARK: — buildOrbMazeGeometry  index.html 13076–13148
    public func buildOrbMazeGeometry() {
        mazeOrbGroup.childNodes.forEach { $0.removeFromParentNode() }
        pathMeshNodes.removeAll()
        animator.mazeOrbState.solveStep = 0
        animator.mazeOrbState.solveActive = false

        let w = animator.mazeOrbState.width
        let h = animator.mazeOrbState.height
        let d = animator.mazeOrbState.depth
        // Ash Tree IDE cubic: randomized far-apart openings + perimeter shell (not a solid lattice).
        let cubic = LEMACEngineASH.generateCubic(w, h, d)
        let grid = cubic.grid
        animator.mazeOrbState.grid = grid
        let solution = LEMACEngineASH.solveCubic(cubic)
        animator.mazeOrbState.solution = solution
        mazeCanSolve = !solution.isEmpty
        isSolving = false

        let u = MazeOrbState.u
        let pair = MazeEngine.cubicShellAndPassageVerts(
            grid: grid, w: w, h: h, d: d, u: u,
            openings: [
                (cubic.start.x, cubic.start.y, cubic.start.z, cubic.start.face),
                (cubic.end.x, cubic.end.y, cubic.end.z, cubic.end.face)
            ]
        )
        if let shell = ThreeJSGeometry.lineSegments(pair.shell, color: ThreeJSGeometry.hex(0x00ffcc), opacity: 0.9) {
            shell.name = "mazeShell"
            shell.geometry?.materials = [BRPNShaderFX.liquid(ThreeJSGeometry.hex(0x00ffcc), opacity: 0.55)]
            mazeOrbGroup.addChildNode(shell)
        }
        if let pass = ThreeJSGeometry.lineSegments(pair.passages, color: ThreeJSGeometry.hex(0x00d9ff), opacity: 0.4) {
            pass.name = "mazePassages"
            BRPNShaderFX.makeEnergyLine(pass.geometry?.firstMaterial, gain: 0.6, freq: 7)
            mazeOrbGroup.addChildNode(pass)
        }

        // Path spheres hidden, revealed during solve — JS: SphereGeometry(u*0.22,4,4) opacity 0
        for pt in solution {
            let pg = SCNSphere(radius: CGFloat(u * 0.22))
            pg.segmentCount = 4
            pg.materials = [BRPNShaderFX.liquid(ThreeJSGeometry.hex(0x00ffff), opacity: 0)]
            let mesh = SCNNode(geometry: pg)
            let c = MazeEngine.orbCellCenter(x: pt.x, y: pt.y, z: pt.z, w: w, h: h, d: d, u: u)
            mesh.position = SCNVector3(c.0, c.1, c.2)
            mesh.name = "pathNode"
            mazeOrbGroup.addChildNode(mesh)
            pathMeshNodes.append(mesh)
        }

        // Start/end sit on the punched openings (Ash Tree), not always (0,0,0).
        func openingPos(_ p: LEMACEngineASH.Perimeter3D) -> SCNVector3 {
            var c = MazeEngine.orbCellCenter(x: p.x, y: p.y, z: p.z, w: w, h: h, d: d, u: u)
            let bump = u * 0.45
            switch p.face {
            case "left": c.0 -= bump
            case "right": c.0 += bump
            case "bottom": c.1 -= bump
            case "top": c.1 += bump
            case "back": c.2 -= bump
            default: c.2 += bump
            }
            return SCNVector3(c.0, c.1, c.2)
        }
        let mgeo = SCNSphere(radius: CGFloat(u * 0.32))
        mgeo.segmentCount = 6
        let sm = SCNNode(geometry: { let g = mgeo.copy() as! SCNSphere; g.materials = [ThreeJSGeometry.basicMat(ThreeJSGeometry.hex(0x00ff88), opacity: 1)]; return g }())
        sm.position = openingPos(cubic.start)
        mazeOrbGroup.addChildNode(sm)
        let em = SCNNode(geometry: { let g = mgeo.copy() as! SCNSphere; g.materials = [ThreeJSGeometry.basicMat(ThreeJSGeometry.hex(0xff4466), opacity: 1)]; return g }())
        em.position = openingPos(cubic.end)
        mazeOrbGroup.addChildNode(em)
        animator.pathMeshNodes = pathMeshNodes
        animator.mazeOrbGroup = mazeOrbGroup
    }

    public func generateNewMaze() {
        // JS: regenOrbMazeCube
        buildOrbMazeGeometry()
        if !animator.looking { dollyInOrbCube() }
        else {
            animator.camIdle = 0
            animator.postSolveIdle = 0
            animator.postRegenIdle = 1
        }
    }

    /// JS: window.solveOrbMazeCube — dolly in + reveal BFS path of the 7×7×7 orb maze
    public func autumnSolveMaze() {
        guard mazeCanSolve, !isSolving else { return }
        dollyInOrbCube()
        animator.mazeOrbState.solveActive = true
        animator.mazeOrbState.solveStep = 0
        animator.mazeOrbState.regenTimer = 0
        for m in pathMeshNodes {
            m.geometry?.firstMaterial?.emission.contents = ThreeJSGeometry.hex(0x00ffff).withAlphaComponent(0)
            m.geometry?.firstMaterial?.diffuse.contents = ThreeJSGeometry.hex(0x00ffff).withAlphaComponent(0)
        }
        isSolving = true
    }

    /// JS: window.dollyInOrbCube
    public func dollyInOrbCube() {
        animator.looking = true
        animator.camMode = "in"
        animator.camIdle = 0
        animator.postSolveIdle = 0
        animator.postRegenIdle = 0
    }

    public func dollyOutOrbCube() {
        if !animator.looking && animator.camMode == "wide" { return }
        animator.camMode = "out"
        animator.postSolveIdle = 0
        animator.postRegenIdle = 0
        animator.camIdle = 0
    }

    /// JS: setOrbThinking(active)
    public func setOrbThinking(_ active: Bool) {
        animator.orbThinking = active
        if active {
            pulseShells(1.2)
        } else {
            if !animator.looking { animator.mazeOrbState.regenTimer = 60 }
            pulseShells(0.6)
        }
    }

    public func pulseShells(_ intensity: Float = 0.4) {
        // JS: shellPulse=Math.min(shellPulse+intensity,3)
        animator.shellPulse = min(animator.shellPulse + intensity, 3)
        if intensity > 0.5 && !animator.looking {
            animator.mazeOrbState.solveActive = true
            animator.mazeOrbState.solveStep = 0
            for m in pathMeshNodes {
                m.geometry?.firstMaterial?.emission.contents = ThreeJSGeometry.hex(0x00ffff).withAlphaComponent(0)
            }
        }
    }

    /// JS getAshCanvasInfluence + _acShellBoost
    public func applyAshInfluence(geo: Double, mar: Double, aero: Double) {
        animator.acInfluence = (Float(geo), Float(mar), Float(aero))
        pulseShells(1.3)
    }

    public func clearAshInfluence() {
        animator.acInfluence = nil
    }

    public func updateFrame() {
        animator.tick()
    }

    public func applyDrag(dx: Float, dy: Float) {
        // JS: rotY+=(e.clientX-prevX)*0.005; rotX+=(e.clientY-prevY)*0.005; clamp rotX ±1.2
        animator.rotY += dx * 0.005
        animator.rotX += dy * 0.005
        animator.rotX = max(-1.2, min(1.2, animator.rotX))
        if animator.looking { animator.camIdle = 0 }
    }

    public func applyZoom(_ delta: Float) {
        guard let cam = cameraNode else { return }
        let minZ: Float = animator.looking ? 0.85 : 2.5
        cam.position.z = max(minZ, min(10, cam.position.z + delta))
        if animator.looking {
            animator.camIdle = 0
            if animator.postSolveIdle > 0 { animator.postSolveIdle = 1 }
            if animator.postRegenIdle > 0 { animator.postRegenIdle = 1 }
        }
    }

    // MARK: — Remote session icosahedrons  JS _makeSessionGroup IcosahedronGeometry(r,1)
    public func bindIdentity(uid: String, sid: String) {
        localUid = uid
        localSid = sid
        sessionId = String(sid.suffix(8)).uppercased()
        MISTModule.shared.bindIdentity(uid: uid, sid: sid)
    }

    public func applyNodeCap() {
        while sessionGroupNodes.count > max(1, mantisNodeMax) {
            if let k = sessionOrder.first { removeRemoteNode(sid: k) } else { break }
        }
        applyLiveFeedVisibility()
    }

    public func applyLiveFeedVisibility() {
        let hide = !liveFeedEnabled
        animator.shell64.setLiveFeed(liveFeedEnabled)   // LIVE FEED off → Shell 64 groups gone at once
        for n in sessionGroupNodes.values { n.isHidden = hide }
        splineGroup?.isHidden = hide
        if hide {
            activeNodes = 1
        } else {
            activeNodes = 1 + sessionGroupNodes.count
        }
    }

    /// Web `_makeSessionGroup` — keyed by session id (sid), never by account uid alone.
    /// `uid` is optional label/metadata (color hash); skip only this device's localSid.
    public func addRemoteNode(sid: String, uid: String = "", emotion: String = "neutral", attribution: String = "") {
        if sid.isEmpty || sid == localSid { return }
        if sessionGroupNodes[sid] != nil { return }
        // Node-cap HUD: drop oldest live orbs so weaker devices stay fluid (per session node).
        while sessionGroupNodes.count >= max(1, mantisNodeMax) {
            let k = sessionOrder.first ?? sessionGroupNodes.keys.first
            if let k {
                sessionGroupNodes[k]?.removeFromParentNode()
                sessionGroupNodes.removeValue(forKey: k)
                sessionOrder.removeAll { $0 == k }
                animator.fx.unregisterSession(k)
                activeNodes = max(1, activeNodes - 1)
            } else { break }
        }
        let pos = nodeBasePosition(uid: sid)
        let group = SCNNode(); group.name = "session_\(sid)"
        let colorKey = uid.isEmpty ? sid : uid
        let colors = uidShellColors(uid: colorKey)
        let miniR: [Float] = [1.9 * 0.28, 1.4 * 0.28, 0.9 * 0.28]
        var miniShells: [SCNNode] = []
        for (i, r) in miniR.enumerated() {
            let geo = ThreeJSGeometry.icosahedron(radius: r, detail: 1)
            geo.materials = [ThreeJSGeometry.wireMat(colors[i], opacity: CGFloat(0.22 + Float(i) * 0.06))]
            BRPNShaderFX.makeLuminous(geo.firstMaterial, rimPower: 2.2, rimGain: 1.5, energyGain: 0.7, energyFreq: 9)
            let shellNode = SCNNode(geometry: geo)
            group.addChildNode(shellNode)
            miniShells.append(shellNode)
        }
        let cg = SCNSphere(radius: 0.032); cg.segmentCount = 6
        cg.materials = [ThreeJSGeometry.wireMat(colors[0], opacity: 0.55)]
        BRPNShaderFX.makeLuminous(cg.firstMaterial, rimPower: 1.6, rimGain: 1.8, energyGain: 0.6, energyFreq: 12)
        group.addChildNode(SCNNode(geometry: cg))
        // JS: sigmatic torus — TorusGeometry(radii[0]*1.35, 0.009, 4, 16), opacity animated.
        let sig = BRPNFXGeometry.torusNode(ringRadius: CGFloat(miniR[0] * 1.35), pipe: 0.009, radialSegments: 4, tubular: 16,
                                           material: { let m = ThreeJSGeometry.basicMat(colors[0], opacity: 1)
                                                       BRPNShaderFX.makeLuminous(m, rimPower: 1.6, rimGain: 1.5, energyGain: 0.5, energyFreq: 10)
                                                       return m }())
        sig.holder.opacity = 0
        group.addChildNode(sig.holder)
        // JS: receiver — RingGeometry(0.036, 0.056, 8) DoubleSide, flashes on incoming pulse.
        let ringGeo = SCNTube(innerRadius: 0.036, outerRadius: 0.056, height: 0.002)
        ringGeo.radialSegmentCount = 8
        let rm = ThreeJSGeometry.basicMat(colors[1], opacity: 1)
        rm.isDoubleSided = true
        ringGeo.materials = [rm]
        let recvInner = SCNNode(geometry: ringGeo)
        recvInner.eulerAngles.x = .pi / 2
        let recv = SCNNode()
        recv.addChildNode(recvInner)
        recv.opacity = 0
        group.addChildNode(recv)
        animator.fx.registerSession(BRPNFXSystem.SessionFX(
            sid: sid, shells: miniShells, sig: sig.holder, recv: recv,
            h: uidHash(colorKey), resonance: patternScore(localSid, sid)
        ))
        if !attribution.isEmpty {
            // Source attribution label above the presence node:
            // who · web/iOS · friend/stranger/admin.
            let text = SCNText(string: attribution, extrusionDepth: 0.01)
            text.font = UIFont.monospacedSystemFont(ofSize: 0.09, weight: .medium)
            text.flatness = 0.2
            let tm = SCNMaterial()
            tm.diffuse.contents = UIColor.white
            tm.emission.contents = UIColor.white
            tm.lightingModel = .constant
            text.materials = [tm]
            let label = SCNNode(geometry: text)
            let (minB, maxB) = text.boundingBox
            label.pivot = SCNMatrix4MakeTranslation(
                (minB.x + maxB.x) / 2, minB.y, 0)
            label.position = SCNVector3(0, miniR[0] + 0.12, 0)
            label.constraints = [SCNBillboardConstraint()]
            label.name = "attribution"
            group.addChildNode(label)
        }
        group.position = SCNVector3(pos.x, pos.y, pos.z)
        group.isHidden = !liveFeedEnabled
        scene.rootNode.addChildNode(group)
        sessionGroupNodes[sid] = group
        sessionOrder.append(sid)
        if liveFeedEnabled { activeNodes += 1 }
    }

    /// Compatibility: GameKit callers historically passed session id as `uid`.
    public func addRemoteNode(uid: String, emotion: String = "neutral") {
        addRemoteNode(sid: uid, uid: "", emotion: emotion)
    }

    private func removeRemoteNode(sid: String) {
        animator.fx.unregisterSession(sid)
        sessionGroupNodes[sid]?.removeFromParentNode()
        sessionGroupNodes.removeValue(forKey: sid)
        sessionOrder.removeAll { $0 == sid }
        activeNodes = max(1, liveFeedEnabled ? 1 + sessionGroupNodes.count : 1)
    }

    /// TF134: the actual first-time wiring for injectMantisContacts —
    /// confirmed via direct search that nothing called it before this,
    /// for aircraft or satellites either, despite both having been fully
    /// built out. Subscribes to RadarFeed's aircraft/satellites and
    /// MaritimeFeed's vessels, and periodically injects a bounded sample of
    /// each into the scene as real activity — not a full 1:1 synced
    /// replica (injectMantisContacts is an add-and-evict-oldest model, not
    /// an update-by-id one), which is why this samples rather than dumping
    /// every live contact in on every tick.
    public func startMantisLiveSync() {
        guard mantisCancellables.isEmpty else { return } // already running
        // Ensure the underlying feeds are actually running — both RadarFeed
        // and MaritimeFeed require an explicit start() and don't fetch on
        // their own, so if this scene is shown without Mantis Radar ever
        // having been opened, the feeds would otherwise sit idle and this
        // sync would just find empty arrays forever.
        RadarFeed.shared.start()
        MaritimeFeed.shared.start()
        Timer.publish(every: 8.0, on: .main, in: .common)
            .autoconnect()
            .sink { [weak self] _ in self?.syncMantisContactsNow() }
            .store(in: &mantisCancellables)
        syncMantisContactsNow()
    }

    private func syncMantisContactsNow() {
        var contacts: [(type: String, lat: Double, lon: Double, alt: Double)] = []
        let feed = RadarFeed.shared
        for a in feed.aircraft.prefix(15) {
            contacts.append((type: "aircraft", lat: a.lat, lon: a.lon, alt: a.altitude ?? 30000))
        }
        for s in feed.satellites.prefix(15) {
            contacts.append((type: "satellite", lat: s.lat, lon: s.lon, alt: 550))
        }
        for v in MaritimeFeed.shared.vessels.prefix(15) {
            contacts.append((type: "vessel", lat: v.lat, lon: v.lon, alt: 0))
        }
        guard !contacts.isEmpty else { return }
        // TF160: real per-type counts for this batch, into the same bus
        // AnalyticsEventLogger already listens to for chat reflex events —
        // aircraft/satellite/vessel data now actually reaches the export
        // pipeline instead of stopping at the scene.
        let counts = Dictionary(grouping: contacts, by: { $0.type }).mapValues(\.count)
        for (kind, count) in counts { ReflexActivityBus.fireRealTimeFeed(kind: kind, count: count) }
        injectMantisContacts(contacts)
    }

    /// JS: _brpnInjectMantisContacts — aircraft TetrahedronGeometry(0.032,0), satellite OctahedronGeometry(0.045,0)
    /// TF134: added "vessel" — IcosahedronGeometry(0.038,0), amber, matching
    /// the boat marker color already used on Mantis Radar's own globe.
    /// Vessels sit essentially at the surface (no orbit altitude term),
    /// unlike satellites (which scale outward with real altitude) and
    /// aircraft (which get a randomized mid-altitude band) — the accurate
    /// representation for something that only ever travels on water.
    public func injectMantisContacts(_ contacts: [(type: String, lat: Double, lon: Double, alt: Double)]) {
        while mantisNodes.count + contacts.count > mantisNodeMax && !mantisNodes.isEmpty {
            let incoming = contacts.first?.type
            var evictIdx = -1
            if let incoming {
                if let i = mantisNodes.firstIndex(where: { $0.name == incoming }) { evictIdx = i }
            }
            let old = evictIdx > -1 ? mantisNodes.remove(at: evictIdx) : mantisNodes.removeFirst()
            old.removeFromParentNode()
        }
        for c in contacts {
            let phi = (90 - c.lat) * (.pi / 180)
            let theta = (c.lon + 180) * (.pi / 180)
            var r: Double
            switch c.type {
            case "satellite": r = 1.6 + (c.alt) / 50000 * 0.6
            case "vessel": r = 1.02
            default: r = 0.9 + Double.random(in: 0..<0.5)
            }
            r = min(r, 2.4)
            let x = r * sin(phi) * cos(theta)
            let y = r * cos(phi)
            let z = r * sin(phi) * sin(theta)
            let geo: SCNGeometry
            let color: UIColor
            switch c.type {
            case "satellite":
                geo = ThreeJSGeometry.octahedron(radius: 0.045, detail: 0)
                color = ThreeJSGeometry.hex(0xff2d78)
            case "vessel":
                geo = ThreeJSGeometry.icosahedron(radius: 0.038, detail: 0)
                color = ThreeJSGeometry.hex(0xffb833)
            default:
                geo = ThreeJSGeometry.tetrahedron(radius: 0.032, detail: 0)
                color = ThreeJSGeometry.hex(0x00e5ff)
            }
            geo.materials = [ThreeJSGeometry.wireMat(color, opacity: 0.55)]
            let mesh = SCNNode(geometry: geo)
            mesh.position = SCNVector3(Float(x), Float(y), Float(z))
            mesh.name = c.type
            scene.rootNode.addChildNode(mesh)
            applyMindMapVisibility(to: mesh)
            mantisNodes.append(mesh)
            animator.addMantis(BRPNAnimator.MantisInst(
                node: mesh,
                spawn: animator.orbFrame,
                type: c.type,
                orbitR: Float(r),
                orbitSpd: Float((c.type == "satellite" ? 0.0008 : (c.type == "vessel" ? 0.0002 : 0.0022)) + Double.random(in: 0..<0.001)),
                orbitOff: Float.random(in: 0..<(Float.pi * 2)),
                alt: Float(y)
            ))
        }
        pulseShells(0.15)
    }

    public func spawnAshStar(color: UIColor = UIColor(red: 1, green: 0.87, blue: 0, alpha: 1), target: String = "all") {
        _ = fireAshStar(thought: "", color: color, toUids: target == "all" ? nil : [target], force: true)
    }

    /// js/mist-module.js fireAshStar — ride plasma to chosen live orbs. 8s cooldown unless force.
    @discardableResult
    public func fireAshStar(thought: String, color: UIColor = UIColor(red: 0, green: 0.83, blue: 1, alpha: 1), toUids: [String]? = nil, force: Bool = false) -> Bool {
        let now = Date()
        if !force && now.timeIntervalSince(lastAshFire) < 8 { return false }
        lastAshFire = now
        rebuildSplines()
        let live = connectedUids
        let targets: [String]
        if let toUids, !toUids.isEmpty {
            targets = toUids.filter { live.contains($0) }
        } else {
            // Autumn's will: all live nodes, or a random subset if many.
            if live.count > 6 {
                targets = Array(live.shuffled().prefix(Int.random(in: 2...min(6, live.count))))
            } else {
                targets = live
            }
        }
        var dests: [SCNVector3] = targets.compactMap { sessionGroupNodes[$0]?.position }
        if dests.isEmpty { dests = [SCNVector3(0.4, 1.8, -0.3)] }
        for dest in dests.prefix(8) {
            let geo = ThreeJSGeometry.icosahedron(radius: 0.2, detail: 0)
            geo.materials = [ThreeJSGeometry.wireMat(color, opacity: 1)]
            let star = SCNNode(geometry: geo)
            let core = SCNSphere(radius: 0.1); core.segmentCount = 12
            let coreMat = SCNMaterial()
            coreMat.diffuse.contents = color; coreMat.emission.contents = color
            coreMat.lightingModel = .constant
            core.materials = [coreMat]
            star.addChildNode(SCNNode(geometry: core))
            star.name = "ashstar"
            scene.rootNode.addChildNode(star)
            let path = sampledSpline(from: SCNVector3(0, 0, 0), to: dest)
            var actions: [SCNAction] = []
            for i in 1..<path.count { actions.append(SCNAction.move(to: path[i], duration: 0.12)) }
            actions.append(SCNAction.fadeOut(duration: 0.4))
            actions.append(SCNAction.removeFromParentNode())
            star.runAction(SCNAction.group([
                SCNAction.repeatForever(SCNAction.rotateBy(x: 0.5, y: 1.4, z: 0.3, duration: 3.2)),
                SCNAction.sequence(actions)
            ]))
            // Visible path Autumn node -> recipient node + arrival ring.
            let simdPath = path.map { SIMD3<Float>($0.x, $0.y, $0.z) }
            if let geo = BRPNFXGeometry.polyline(simdPath) {
                geo.materials = [BRPNShaderFX.glowLine(color)]
                let line = SCNNode(geometry: geo)
                line.opacity = 0.55
                scene.rootNode.addChildNode(line)
                line.runAction(SCNAction.sequence([
                    SCNAction.wait(duration: 2.2),
                    SCNAction.fadeOut(duration: 0.8),
                    SCNAction.removeFromParentNode()]))
            }
            let ring = BRPNFXGeometry.torusNode(
                ringRadius: 0.22, pipe: 0.02, radialSegments: 6,
                tubular: 28, material: BRPNShaderFX.glowWire(color))
            ring.holder.position = dest
            ring.holder.opacity = 0
            scene.rootNode.addChildNode(ring.holder)
            ring.holder.runAction(SCNAction.sequence([
                SCNAction.wait(duration: Double(path.count - 1) * 0.12),
                SCNAction.fadeIn(duration: 0.2),
                SCNAction.scale(by: 1.8, duration: 0.7),
                SCNAction.fadeOut(duration: 0.5),
                SCNAction.removeFromParentNode()]))
        }
        emitMist(fromLocal: true)
        pulseShells(0.6)
        let _ = thought // thought is archived by the caller; network packet is capability-only
        return true
    }

    // MARK: — Ash Shard  (js/ash-shard-module.js _spawnShardAt)
    public func spawnShard(color: UIColor) {
        spawnShard(colors: [color])
    }

    /// Frosted crystal assembly riding an arc line to the chosen live orbs
    /// (or the first live orb / a solo fallback point), 280-frame life,
    /// 3 expanding burst rings on arrival.
    public func spawnShard(colors rawColors: [UIColor], toSids: [String]? = nil, receive: Bool = false) {
        rebuildSplines()
        let palette = rawColors.isEmpty ? [ThreeJSGeometry.hex(0x00e5ff), ThreeJSGeometry.hex(0xbf5fff)] : Array(rawColors.suffix(6))
        let mainCol = palette[0]
        let accentCol = palette[min(1, palette.count - 1)]
        var dests: [SIMD3<Float>] = []
        if let toSids, !toSids.isEmpty {
            dests = toSids.compactMap { sessionGroupNodes[$0]?.position.brpnSIMD }
        }
        if dests.isEmpty, let first = sessionGroupNodes.values.first { dests = [first.position.brpnSIMD] }
        if dests.isEmpty { dests = [SIMD3<Float>(1.6, 0.9, -1.1)] }
        for dest in dests.prefix(8) {
            let from: SIMD3<Float> = receive ? dest : .zero
            let to: SIMD3<Float> = receive ? .zero : dest
            animator.fx.addShard(makeShard(from: from, to: to, main: mainCol, accent: accentCol, palette: palette, receive: receive))
        }
        pulseShells(0.45)
    }

    private func makeShard(from: SIMD3<Float>, to: SIMD3<Float>, main: UIColor, accent: UIColor,
                           palette: [UIColor], receive: Bool) -> BRPNFXSystem.ShardGroup {
        let root = SCNNode(); root.name = "ashShard"
        let body = SCNNode()
        // Primary crystal spire — ConeGeometry(0.13, 0.55, 6), Phong, emissive 0.35, opacity 0.52.
        let cone = SCNCone(topRadius: 0, bottomRadius: 0.2, height: 0.85)
        cone.radialSegmentCount = 6
        cone.materials = [BRPNShaderFX.crystal(main, emissive: 0.35, shininess: 80)]
        let spinner = SCNNode()
        let shard = SCNNode(geometry: cone)
        shard.eulerAngles.z = .pi / 2 // point forward along travel
        spinner.addChildNode(shard)
        spinner.opacity = 0.52
        body.addChildNode(spinner)
        // Inner crystal core — OctahedronGeometry(0.065), bright, opacity 0.8.
        let innerGeo = ThreeJSGeometry.octahedron(radius: 0.065, detail: 0)
        let im = ThreeJSGeometry.basicMat(accent, opacity: 1)
        im.isDoubleSided = true
        BRPNShaderFX.makeLuminous(im, rimPower: 1.4, rimGain: 2.0, energyGain: 0.5, energyFreq: 16)
        innerGeo.materials = [im]
        let inner = SCNNode(geometry: innerGeo)
        inner.opacity = 0.8
        body.addChildNode(inner)
        // Frosted outer shell — IcosahedronGeometry(0.18, 1), opacity 0.12, shininess 200.
        let shellGeo = ThreeJSGeometry.icosahedron(radius: 0.18, detail: 1)
        shellGeo.materials = [BRPNShaderFX.crystal(main, emissive: 0.15, shininess: 140)]
        let shell = SCNNode(geometry: shellGeo)
        shell.opacity = 0.12
        body.addChildNode(shell)
        body.position = SCNVector3(from)
        root.addChildNode(body)
        // Travel path + faint arc line (opacity 0.22).
        let mid = (from + to) * 0.5 + SIMD3<Float>(Float.random(in: -0.6...0.6), 0.8 + Float.random(in: 0...0.6), Float.random(in: -0.6...0.6))
        let curve = BRPNCurve([from, mid, to])
        let arcNode = SCNNode(geometry: BRPNFXGeometry.polyline(curve.sample(40)))
        arcNode.geometry?.materials = [BRPNShaderFX.glowLine(main)]
        arcNode.opacity = 0.22
        root.addChildNode(arcNode)
        let g = BRPNFXSystem.ShardGroup(node: root, body: body, shard: spinner, inner: inner, shell: shell, arc: arcNode,
                                        curve: curve, toPos: to, mainColor: main, receive: receive)
        // Trailing tetrahedra — 10 when sending, 8 when receiving.
        let count = receive ? 8 : 10
        for i in 0..<count {
            let tg = ThreeJSGeometry.tetrahedron(radius: 0.025 + Float.random(in: 0..<0.025), detail: 0)
            let tm = ThreeJSGeometry.basicMat(palette[i % palette.count], opacity: 1)
            tm.isDoubleSided = true
            tg.materials = [tm]
            let tn = SCNNode(geometry: tg)
            tn.position = SCNVector3(from)
            tn.opacity = 0.5
            root.addChildNode(tn)
            g.trail.append((tn, Float(i) * 0.08, SIMD3<Float>(Float.random(in: 0..<0.1), Float.random(in: 0..<0.1), Float.random(in: 0..<0.08))))
        }
        return g
    }

    // MARK: — Plasma splines  (index.html rebuild block in _pollAshNodes + _makePlasmaSpline)
    private var plasmaSpecs: [BRPNPlasmaSpec] = []
    private var plasmaKey = ""

    /// Web `_sessionPatternScore` (hash-distance resonance part).
    func patternScore(_ a: String, _ b: String) -> Float {
        max(0, min(1, 1 - abs(uidHash(a) - uidHash(b)) * 2.5))
    }

    public func rebuildSplines() {
        let sids = sessionOrder.filter { sessionGroupNodes[$0] != nil }
        let key = sids.joined(separator: "|")
        if key == plasmaKey && !plasmaSpecs.isEmpty { return }
        if key == plasmaKey && sids.isEmpty { return }
        plasmaKey = key
        var specs: [BRPNPlasmaSpec] = []
        let origin = SIMD3<Float>(0, 0, 0)
        for (ai, a) in sids.enumerated() {
            guard specs.count < 30, let pa = sessionGroupNodes[a]?.position.brpnSIMD else { continue }
            for b in sids[(ai + 1)...] {
                guard specs.count < 30, let pb = sessionGroupNodes[b]?.position.brpnSIMD else { continue }
                if simd_distance(pa, pb) > 5.5 { continue }
                let res = patternScore(a, b)
                let col = ThreeJSGeometry.hex(res > 0.6 ? 0x00e5ff : (res > 0.3 ? 0xa78bfa : 0x4488ff))
                specs.append(BRPNPlasmaSpec(key: a + ":" + b, aSid: a, bSid: b, curve: plasmaCurve(pa, pb, res),
                                            color: col, resonance: res, isLocal: false))
            }
            if specs.count < 30 && simd_distance(origin, pa) < 6.0 {
                let res = patternScore(localSid, a)
                let col = ThreeJSGeometry.hex(res > 0.5 ? 0x00ffcc : 0x0088ff)
                specs.append(BRPNPlasmaSpec(key: "local:" + a, aSid: nil, bSid: a, curve: plasmaCurve(origin, pa, res),
                                            color: col, resonance: res, isLocal: true))
            }
        }
        plasmaSpecs = specs
        animator.fx.setPlasma(specs)
        splineGroup?.isHidden = !liveFeedEnabled
    }

    /// Web `_makePlasmaSpline` control points — perpendicular bulge scaled by resonance.
    private func plasmaCurve(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ resonance: Float) -> BRPNCurve {
        let mid = (a + b) * 0.5
        let axis = b - a
        var perp = SIMD3<Float>(-axis.z, axis.x, axis.y)
        let pl = simd_length(perp)
        perp = pl > 0.0001 ? perp / pl : SIMD3<Float>(0, 1, 0)
        let bulge = (0.6 + resonance * 1.2) * simd_length(axis) * 0.22
        let cp1 = mid + perp * (bulge * (0.5 + Float.random(in: 0..<0.5)))
        let cp2 = mid - perp * (bulge * (0.3 + Float.random(in: 0..<0.4)))
        return BRPNCurve([a, cp1, cp2, b])
    }

    // MARK: — MIST  (js/mist-module.js SIGNAL PHASES + GEOMETRY)
    /// Slot colours — web SLOT[0..2]: ★ star 0xffdd00, ♥ heart 0xff4488, ◈ mist 0x00e5ff.
    static func mistColor(slot: Int) -> UIColor {
        switch slot {
        case 0: return ThreeJSGeometry.hex(0xffdd00)
        case 1: return ThreeJSGeometry.hex(0xff4488)
        default: return ThreeJSGeometry.hex(0x00e5ff)
        }
    }

    /// Back-compat entry point: local solve = outgoing, otherwise incoming at this orb.
    public func emitMist(fromLocal: Bool) {
        if fromLocal { emitMist(slot: 2) } else { receiveMist(slot: 2, fromSid: nil) }
    }

    /// Web `_phaseSend` visual — mist flows OUT from this orb along plasma curves
    /// to the chosen orbs (or everyone connected).
    public func emitMist(slot: Int, toSids: [String]? = nil, color: UIColor? = nil) {
        rebuildSplines()
        let s = max(0, min(2, slot))
        var routes: [(curve: BRPNCurve, senderT: Float)] = plasmaSpecs
            .filter { $0.isLocal && (toSids == nil || toSids!.isEmpty || toSids!.contains($0.bSid)) }
            .map { (curve: $0.curve, senderT: Float(0)) }
        if routes.isEmpty { routes = fallbackCurves(from: .zero, toSids: toSids) }
        spawnMistOutgoing(slot: s, routes: routes, color: color)
        pulseShells(Self.mistPulse(s) * 0.4)
    }

    /// Web `_phaseReceive` visual — mist converges INWARD at this orb, plus an arrival ring.
    public func receiveMist(slot: Int, fromSid: String?) {
        rebuildSplines()
        let s = max(0, min(2, slot))
        var routes: [(curve: BRPNCurve, senderT: Float)] = []
        if let fromSid {
            routes = plasmaSpecs.filter { $0.isLocal && $0.bSid == fromSid }.map { (curve: $0.curve, senderT: Float(1)) }
        }
        if routes.isEmpty { routes = plasmaSpecs.filter { $0.isLocal }.map { (curve: $0.curve, senderT: Float(1)) } }
        if routes.isEmpty {
            let outer: [SIMD3<Float>] = [SIMD3<Float>(2.5, 1.2, -1.5), SIMD3<Float>(-2, 1.8, 1.2), SIMD3<Float>(1, -2.5, 1)]
            routes = outer.map { (op: SIMD3<Float>) -> (curve: BRPNCurve, senderT: Float) in
                let mid = op * 0.5 + SIMD3<Float>(Float.random(in: -0.3...0.3), Float.random(in: -0.3...0.3), 0)
                return (curve: BRPNCurve([op, mid, .zero]), senderT: Float(0))
            }
        }
        spawnMistIncoming(slot: s, routes: routes, toPos: .zero)
        pulseShells(Self.mistPulse(s) * 0.4)
    }

    /// Web `_phaseObserve` / `_doObserve` — bystanders see a remote node's send or reaction
    /// as an outgoing burst from that node. Buffered until the node exists (10 retries).
    public func observeMist(slot: Int, sid: String, toSids: [String]? = nil) {
        guard let pos = sessionGroupNodes[sid]?.position.brpnSIMD else {
            pendingMistObs.append((slot, sid, toSids, 0))
            return
        }
        rebuildSplines()
        let s = max(0, min(2, slot))
        var routes: [(curve: BRPNCurve, senderT: Float)] = []
        for sp in plasmaSpecs {
            if sp.bSid == sid { routes.append((curve: sp.curve, senderT: Float(1))) }
            else if sp.aSid == sid { routes.append((curve: sp.curve, senderT: Float(0))) }
        }
        if routes.isEmpty {
            routes = fallbackCurves(from: pos, toSids: toSids)
            if toSids == nil || toSids!.isEmpty {
                routes.append((curve: BRPNCurve([pos, SIMD3<Float>(0, 0.8, 0), .zero]), senderT: Float(0)))
            }
        }
        spawnMistOutgoing(slot: s, routes: routes, color: nil)
    }

    private var pendingMistObs: [(slot: Int, sid: String, toSids: [String]?, retries: Int)] = []

    private func retryPendingMistObs() {
        guard !pendingMistObs.isEmpty else { return }
        let pending = pendingMistObs
        pendingMistObs = []
        for ev in pending {
            if sessionGroupNodes[ev.sid] != nil {
                observeMist(slot: ev.slot, sid: ev.sid, toSids: ev.toSids)
            } else if ev.retries < 10 {
                pendingMistObs.append((ev.slot, ev.sid, ev.toSids, ev.retries + 1))
            }
        }
    }

    private static func mistPulse(_ slot: Int) -> Float { [1.4, 1.6, 1.0][max(0, min(2, slot))] }

    /// Web `_fallbackCurves` — from a position to the chosen (or all) orbs, else two defaults.
    private func fallbackCurves(from: SIMD3<Float>, toSids: [String]?) -> [(curve: BRPNCurve, senderT: Float)] {
        var targets: [SIMD3<Float>] = []
        if let toSids, !toSids.isEmpty {
            targets = toSids.compactMap { sessionGroupNodes[$0]?.position.brpnSIMD }
        } else {
            targets = sessionGroupNodes.values.map { $0.position.brpnSIMD }.filter { simd_distance($0, from) > 0.01 }
        }
        if targets.isEmpty { targets = [SIMD3<Float>(2.5, 1.2, -1.5), SIMD3<Float>(-2, 1.8, 1.2)] }
        return targets.prefix(8).map { (tp: SIMD3<Float>) -> (curve: BRPNCurve, senderT: Float) in
            let mid = (from + tp) * 0.5 + SIMD3<Float>(Float.random(in: -0.4...0.4), 1 + Float.random(in: 0..<0.6), Float.random(in: -0.4...0.4))
            return (curve: BRPNCurve([from, mid, tp]), senderT: Float(0))
        }
    }

    /// Web `_mistGeo` — ★ octahedron / ♥ sphere / ◈ tetrahedron, wireframe.
    private func mistGeometry(slot: Int, scale: Float, color: UIColor, opacity: Float) -> SCNNode {
        let geo: SCNGeometry
        switch slot {
        case 0:
            geo = ThreeJSGeometry.octahedron(radius: (0.16 + Float.random(in: 0..<0.10)) * scale, detail: 0)
        case 1:
            let sph = SCNSphere(radius: CGFloat((0.11 + Float.random(in: 0..<0.05)) * scale))
            sph.segmentCount = 5
            geo = sph
        default:
            geo = ThreeJSGeometry.tetrahedron(radius: (0.15 + Float.random(in: 0..<0.09)) * scale, detail: 0)
        }
        let solid = SCNMaterial()
        solid.diffuse.contents = color
        solid.emission.contents = color
        solid.lightingModel = .constant
        geo.materials = [solid]
        let n = SCNNode(geometry: geo)
        n.opacity = CGFloat(opacity)
        // Wire shell around the solid core, web _mistGeo look.
        let shell = SCNNode(geometry: geo)
        shell.geometry = geo.copy() as? SCNGeometry
        shell.geometry?.materials = [BRPNShaderFX.glowWire(color)]
        shell.scale = SCNVector3(1.35, 1.35, 1.35)
        n.addChildNode(shell)
        return n
    }

    private func spawnMistOutgoing(slot: Int, routes: [(curve: BRPNCurve, senderT: Float)], color: UIColor?) {
        let col = color ?? Self.mistColor(slot: slot)
        let root = SCNNode(); root.name = "mistOut"
        let g = BRPNFXSystem.MistGroup(node: root, slot: slot, maxAge: 420, noLoop: false)
        let perSpline = slot == 0 ? 5 : (slot == 1 ? 4 : 6)
        let baseOp: Float = slot == 0 ? 0.9 : (slot == 1 ? 0.85 : 0.7)
        for r in routes {
            let dir: Float = r.senderT == 0 ? 1 : -1
            for i in 0..<perSpline {
                let startT = max(0, min(1, r.senderT + dir * Float(i) / Float(perSpline) * 0.12))
                let n = mistGeometry(slot: slot, scale: 0.85, color: col, opacity: baseOp)
                n.position = SCNVector3(r.curve.point(startT))
                root.addChildNode(n)
                let spd = (0.005 + Float.random(in: 0..<0.004)) * (slot == 1 ? 1.15 : 1)
                g.objs.append(BRPNFXSystem.MistObj(node: n, curve: r.curve, t: startT, spd: spd, dir: dir, senderT: r.senderT,
                                                   rot: SIMD3<Float>(Float.random(in: 0..<0.05), Float.random(in: 0..<0.04), Float.random(in: 0..<0.03))))
            }
        }
        addMistRoutes(g, routes: routes, color: col)
        animator.fx.addMist(g)
    }

    private func spawnMistIncoming(slot: Int, routes: [(curve: BRPNCurve, senderT: Float)], toPos: SIMD3<Float>) {
        let col = Self.mistColor(slot: slot)
        let root = SCNNode(); root.name = "mistIn"
        let g = BRPNFXSystem.MistGroup(node: root, slot: slot, maxAge: 420, noLoop: false)
        let perSpline = slot == 0 ? 5 : (slot == 1 ? 4 : 6)
        let baseOp: Float = slot == 0 ? 0.85 : (slot == 1 ? 0.8 : 0.65)
        for r in routes {
            // Start at the far (sender) end and travel toward the target end.
            let dir: Float = r.senderT == 1 ? -1 : 1
            for i in 0..<perSpline {
                let startT = max(0, min(1, r.senderT - dir * Float(i) / Float(perSpline) * 0.12))
                let n = mistGeometry(slot: slot, scale: 0.78, color: col, opacity: baseOp)
                n.position = SCNVector3(r.curve.point(startT))
                root.addChildNode(n)
                g.objs.append(BRPNFXSystem.MistObj(node: n, curve: r.curve, t: startT, spd: 0.005 + Float.random(in: 0..<0.004),
                                                   dir: dir, senderT: r.senderT,
                                                   rot: SIMD3<Float>(Float.random(in: 0..<0.05), Float.random(in: 0..<0.04), Float.random(in: 0..<0.03))))
            }
        }
        // Arrival ring — TorusGeometry(0.12, 0.014, 4, 16) wireframe, expands 0.6%/frame.
        let ring = BRPNFXGeometry.torusNode(ringRadius: 0.12, pipe: 0.014, radialSegments: 4, tubular: 16,
                                            material: BRPNShaderFX.glowWire(col))
        ring.holder.position = SCNVector3(toPos)
        ring.holder.eulerAngles = SCNVector3(Float.random(in: 0..<Float.pi), Float.random(in: 0..<Float.pi), 0)
        ring.holder.opacity = 0
        root.addChildNode(ring.holder)
        g.rings.append((ring.holder, 0.006))
        addMistRoutes(g, routes: routes, color: col)
        animator.fx.addMist(g)
    }

    /// Faint route arcs (opacity 0.18) — first 6 curves.
    private func addMistRoutes(_ g: BRPNFXSystem.MistGroup, routes: [(curve: BRPNCurve, senderT: Float)], color: UIColor) {
        for r in routes.prefix(6) {
            guard let geo = BRPNFXGeometry.polyline(r.curve.sample(36)) else { continue }
            geo.materials = [BRPNShaderFX.glowLine(color)]
            let n = SCNNode(geometry: geo)
            n.opacity = 0.5
            g.node.addChildNode(n)
            g.routes.append(n)
        }
    }

    /// Audio-reactive arcs follow Autumn's TTS automatically; call this for other
    /// in-app playback. Purely visual — never touches AVAudioSession or the mic.
    public func setAudioPlayback(_ active: Bool) {
        animator.fx.externalAudioActive = active
        if active { pulseShells(0.8) }
    }

    private func sampledSpline(from a: SCNVector3, to b: SCNVector3, steps: Int = 12) -> [SCNVector3] {
        let mid = SCNVector3(
            (a.x + b.x) * 0.5 + Float.random(in: -0.4...0.4),
            (a.y + b.y) * 0.5 + 0.8 + Float.random(in: 0...0.4),
            (a.z + b.z) * 0.5 + Float.random(in: -0.4...0.4)
        )
        var out: [SCNVector3] = []
        for i in 0...steps {
            let t = Float(i) / Float(steps)
            let omt = 1 - t
            out.append(SCNVector3(
                omt * omt * a.x + 2 * omt * t * mid.x + t * t * b.x,
                omt * omt * a.y + 2 * omt * t * mid.y + t * t * b.y,
                omt * omt * a.z + 2 * omt * t * mid.z + t * t * b.z
            ))
        }
        return out
    }

    private func polylineFloats(_ pts: [SCNVector3]) -> [Float] {
        var floats: [Float] = []
        for i in 0..<(pts.count - 1) {
            floats += [pts[i].x, pts[i].y, pts[i].z, pts[i + 1].x, pts[i + 1].y, pts[i + 1].z]
        }
        return floats
    }

    public func teardown() { presenceTimer?.invalidate(); Self.shared = nil }

    private func pollPresence() async {
        MISTModule.shared.bindIdentity(uid: localUid, sid: localSid)
        await MISTModule.shared.refresh()
        let signals = MISTModule.shared.activeSignals
        // Signal.id is session sid (web node key). Keep other sessions sharing localUid.
        let live = Set(signals.map(\.id).filter { $0 != localSid })
        for sid in Array(sessionOrder) where !live.contains(sid) {
            removeRemoteNode(sid: sid)
        }
        if liveFeedEnabled {
            for sig in signals {
                if sig.id == localSid { continue }
                if sessionGroupNodes[sig.id] == nil {
                    addRemoteNode(sid: sig.id, uid: sig.uid, emotion: sig.isAsh ? "inspiring" : "neutral", attribution: sig.attribution)
                } else {
                    sessionGroupNodes[sig.id]?.isHidden = false
                }
            }
            while sessionGroupNodes.count > max(1, mantisNodeMax) {
                if let k = sessionOrder.first { removeRemoteNode(sid: k) } else { break }
            }
        } else {
            for n in sessionGroupNodes.values { n.isHidden = true }
        }
        applyLiveFeedVisibility()
        if liveFeedEnabled { rebuildSplines() }
        retryPendingMistObs()
        // Shell 64: same 5 s readnodes poll (MISTModule.refresh above) — no extra request.
        let shell64Summary = await AutumnGASClient.shared.latestShell64()
        animator.shell64.feed(shell64Summary, liveFeed: liveFeedEnabled)
        maybeAutumnStar()
        // TF160: the fourth thing asked for alongside the three live feeds
        // — the real state of user-to-user buoyancy interaction in the
        // scene, not just this device's own reflexes. connectedUids
        // reflects sessionGroupNodes right after this poll's add/remove
        // pass above, so this is a genuine live count each cycle.
        ReflexActivityBus.firePresence(connectedCount: connectedUids.count)
    }

    /// js _autumnJournalWatch — geometry always; archive only a real journal thought.
    /// TF151: was `guard !connectedUids.isEmpty else { return }` — hard-gated
    /// the ENTIRE autonomous star (geometry included) behind having at
    /// least one other live connected user, which silently blocks it
    /// completely when testing solo. The web version's own comment here
    /// says "geometry always" — fireAshStar already has a sensible
    /// solo-safe fallback destination for exactly this case
    /// (SCNVector3(0.4, 1.8, -0.3) when there's no one to send it to), so
    /// removing this gate lets that fallback actually get reached instead
    /// of never firing at all.
    private func maybeAutumnStar() {
        let now = Date()
        if now.timeIntervalSince(lastJournalStar) < 20 { return }
        lastJournalStar = now
        guard Int.random(in: 0..<4) == 0 else { return }
        let pick = connectedUids.isEmpty ? [] : Array(connectedUids.shuffled().prefix(max(1, connectedUids.count / 3)))
        Task { await self.autumnJournalStar(toUids: pick) }
    }

    private func autumnJournalStar(toUids: [String]) async {
        var thought = ""
        if let raw = await AutumnGASClient.shared.ashread(path: AutumnConfig.journalPath) {
            var seen = ashStarBroadcastIds
            thought = AshStarThought.nextFromJournal(raw, seen: &seen)
            ashStarBroadcastIds = seen
        }
        let fired = fireAshStar(thought: thought, toUids: toUids, force: false)
        guard fired else { return }
        if !thought.isEmpty {
            AshStarArchive.push(AshStarCard(thought: thought, color: "#00d4ff", from: "autumn", uid: "autumn"))
        }
        MISTModule.shared.emitAshStarPacket(thought: thought, toUids: toUids, uid: "autumn")
    }

    public func receiveIncomingStar(thought: String, colorHex: String, uid: String) {
        _ = fireAshStar(thought: thought, color: UIColor.fromSwiftUI(Color(hex: colorHex.isEmpty ? "#00d4ff" : colorHex)), toUids: nil, force: true)
        let t = AshStarThought.sanitize(thought)
        if !t.isEmpty {
            AshStarArchive.push(AshStarCard(thought: t, color: colorHex.isEmpty ? "#00d4ff" : colorHex, from: "autumn", uid: uid))
        }
    }

    /// JS: _nodeBasePos / _uidHash
    private func nodeBasePosition(uid: String) -> (x: Float, y: Float, z: Float) {
        let h = uidHash(uid)
        let h2 = uidHash(uid + "y")
        let h3 = uidHash(uid + "z")
        let theta = h * .pi * 2
        let phi = acos(2 * h2 - 1)
        let r = 3.2 + h3 * 1.6
        return (r * sin(phi) * cos(theta), r * sin(phi) * sin(theta), r * cos(phi))
    }

    private func uidHash(_ uid: String) -> Float {
        // JS: h = 0; for i: h = (h*31 + charCode) & 0x7fffffff; return h / 0x7fffffff
        var h: Int = 0
        for ch in uid.utf8 {
            h = (h &* 31 &+ Int(ch)) & 0x7fffffff
        }
        return Float(h) / Float(0x7fffffff)
    }

    private func uidShellColors(uid: String) -> [UIColor] {
        let h = uidHash(uid)
        let hue = h
        return [
            UIColor(hue: CGFloat(hue), saturation: 0.9, brightness: 0.65, alpha: 1),
            UIColor(hue: CGFloat((hue + 0.333).truncatingRemainder(dividingBy: 1)), saturation: 0.85, brightness: 0.6, alpha: 1),
            UIColor(hue: CGFloat((hue + 0.667).truncatingRemainder(dividingBy: 1)), saturation: 0.8, brightness: 0.55, alpha: 1),
        ]
    }
}

// MARK: — Per-frame animator (JS animate())  not MainActor — called from SCN renderer
final class BRPNAnimator {
    /// TF135: protects `mantis` — read/mutated on the render thread inside
    /// tick(), and appended to on the main thread by
    /// BRPNSceneViewModel.injectMantisContacts. See tick()'s comment above
    /// the mantis loop for why this exists.
    private let mantisLock = NSLock()

    /// Thread-safe append — use this from anywhere outside tick() rather
    /// than mutating `mantis` directly.
    func addMantis(_ inst: MantisInst) {
        mantisLock.lock()
        mantis.append(inst)
        mantisLock.unlock()
    }

    /// Thread-safe removal by index, used by injectMantisContacts' eviction
    /// logic (removeFirst / remove(at:) equivalents) — returns the removed
    /// instance so the caller can still detach its node from the scene.
    func removeMantis(at index: Int) -> MantisInst? {
        mantisLock.lock()
        defer { mantisLock.unlock() }
        guard mantis.indices.contains(index) else { return nil }
        return mantis.remove(at: index)
    }

    struct ToolInst {
        var pivot: SCNNode?
        var mesh: SCNNode?
        var orbitRadius: Float = 1
        var orbitSpeed: Float = 0.008
        var orbitOffset: Float = 0
        var shellLayer: Int = 0
        var active = false
        var spawnT: Int = 0
        var tiltX: Float = 0
        var tiltZ: Float = 0
    }
    struct MantisInst {
        var node: SCNNode
        var spawn: Int
        var type: String
        var orbitR: Float
        var orbitSpd: Float
        var orbitOff: Float
        var alt: Float
    }

    var shells: [SCNNode] = []
    var core: SCNNode?
    var mazeOrbGroup: SCNNode?
    var particles: [SCNNode] = []
    var particleData: [(r: Float, spd: Float, off: Float, yOff: Float)] = []
    var pathMeshNodes: [SCNNode] = []
    var tools: [ToolInst] = []
    var camera: SCNNode?
    var shellColors: [UIColor] = []
    var mantis: [MantisInst] = []
    // TF142: the mind map's root group was never wired into rotX/rotY here,
    // so the existing drag-to-rotate did nothing to it — it only ever
    // rotated the (now-hidden) shells/maze/core directly, never the camera
    // itself. Same rotation formula as core, just applied to this instead.
    var mindMapGroup: SCNNode?
    /// Plasma splines, session rings, audio arcs, MIST + Ash Shard FX (BRPNEffects.swift).
    let fx = BRPNFXSystem()
    /// Shell 64 x-ray figures + nested emblem driven by readnodes.shell64 (Shell64NodeLayer.swift).
    let shell64 = Shell64NodeLayer()

    var rotX: Float = 0
    var rotY: Float = 0
    var orbFrame = 0
    var shellPulse: Float = 0
    // Frame watchdog: quality 2..0, degrade hard, never freeze UI.
    var quality = 2
    private var lastTickTime: TimeInterval = 0
    private var frameMsEMA: Double = 16
    var acInfluence: (geo: Float, mar: Float, aero: Float)? = nil
    var acShellBoost: [Float] = [0, 0, 0]
    var orbThinking = false
    var mazeOrbState = MazeOrbState()
    var looking = false
    var camMode = "wide"
    var camIdle = 0
    var postSolveIdle = 0
    var postRegenIdle = 0
    let home = SCNVector3(0, 1.5, 5)
    let close = SCNVector3(0, 0.32, 1.38)
    var onRegen: (() -> Void)?
    var onPublishedSolve: ((Bool, Bool) -> Void)?
    private var toolSeqTimer = 0
    private var toolSeqIndex = 0
    private let shellRadiiRef: [Float] = [1.9, 1.4, 0.9]

    func configure(shells: [SCNNode], core: SCNNode?, mazeOrbGroup: SCNNode?, particles: [SCNNode],
                   particleData: [(r: Float, spd: Float, off: Float, yOff: Float)], camera: SCNNode?,
                   shellColors: [UIColor]) {
        self.shells = shells
        self.core = core
        self.mazeOrbGroup = mazeOrbGroup
        self.particles = particles
        self.particleData = particleData
        self.camera = camera
        self.shellColors = shellColors
        orbFrame = 0
        rotX = 0
        rotY = 0
        shellPulse = 0
    }

    func tick() {
        let nowT = CACurrentMediaTime()
        if lastTickTime > 0 {
            frameMsEMA = frameMsEMA * 0.85 + (nowT - lastTickTime) * 1000 * 0.15
            if orbFrame % 30 == 0 {
                if frameMsEMA > 30 && quality > 0 { quality -= 1 }
                else if frameMsEMA < 17 && quality < 2 { quality += 1 }
            }
        }
        lastTickTime = nowT
        orbFrame = (orbFrame + 1) % 1_000_000
        let f = Float(orbFrame)
        let isThinking = orbThinking
        let thinkBoost: Float = isThinking ? 1.0 : 0.0

        // Ash Canvas boost — JS _acShellBoost from getAshCanvasInfluence
        if let inf = acInfluence {
            acShellBoost[0] = min(0.14, inf.geo * 0.035)
            if acShellBoost.count > 1 { acShellBoost[1] = min(0.10, inf.mar * 0.028) }
            if acShellBoost.count > 2 { acShellBoost[2] = min(0.08, inf.aero * 0.022) }
        } else {
            for i in 0..<acShellBoost.count { acShellBoost[i] *= 0.92 }
        }

        // Shells — JS: rot x=rotX+f*0.0015*(i+1) y=rotY+f*0.002*(i+1) scale 1+sin(f*0.03+i)*0.03
        for (i, m) in shells.enumerated() {
            m.eulerAngles.x = rotX + f * 0.0015 * Float(i + 1)
            m.eulerAngles.y = rotY + f * 0.002 * Float(i + 1)
            let baseScale = 1 + sin(f * 0.03 + Float(i)) * 0.03
            let pulseExtra = shellPulse * (0.04 + Float(i) * 0.015) * sin(f * 0.06 + Float(i) * 1.2)
            let thinkExtra: Float = isThinking ? sin(f * 0.05 + Float(i) * 2.1) * 0.03 : 0
            let s = baseScale + pulseExtra + thinkExtra
            m.scale = SCNVector3(s, s, s)
            let baseOp = 0.15 + Float(i) * 0.06
            let pulseOp = shellPulse * 0.04 * sin(f * 0.04 + Float(i))
            let thinkOp: Float = isThinking ? 0.06 * sin(f * 0.08 + Float(i)) : 0
            let acBoost = i < acShellBoost.count ? acShellBoost[i] : 0
            let op = max(0.05, min(0.7, baseOp + pulseOp + thinkOp + acBoost))
            if i < shellColors.count {
                let col = shellColors[i].withAlphaComponent(CGFloat(op))
                m.geometry?.firstMaterial?.emission.contents = col
                m.geometry?.firstMaterial?.diffuse.contents = col
            }
        }

        // Core + maze group — JS: mazeOrbGroup.rotation.x=rotX+f*0.003 y=rotY+f*0.004
        let mazePulse = 1 + shellPulse * 0.12 * sin(f * 0.08) + (isThinking ? 0.06 * sin(f * 0.12) : 0)
        let mz = mazePulse * (1 + thinkBoost * 0.04 * sin(f * 0.07))
        mazeOrbGroup?.eulerAngles.x = rotX + f * 0.003
        mazeOrbGroup?.eulerAngles.y = rotY + f * 0.004
        mazeOrbGroup?.scale = SCNVector3(mz, mz, mz)
        core?.eulerAngles.x = rotX + f * 0.002
        core?.eulerAngles.y = rotY + f * 0.003
        let coreOp = 0.1 + shellPulse * 0.06 * sin(f * 0.04)
        core?.geometry?.firstMaterial?.emission.contents = ThreeJSGeometry.hex(0x00ffcc).withAlphaComponent(CGFloat(coreOp))

        // REFLEX MAP — same drag-driven rotation as core/maze above, so
        // orbit controls work on it too instead of only ever affecting the
        // hidden buoyancy scene underneath.
        mindMapGroup?.eulerAngles.x = rotX
        mindMapGroup?.eulerAngles.y = rotY

        if let wall = mazeOrbGroup?.childNodes.first {
            let wop = 0.35 + 0.2 * sin(f * 0.04) + (isThinking ? 0.15 * sin(f * 0.09) : 0) + shellPulse * 0.08
            wall.geometry?.firstMaterial?.emission.contents = ThreeJSGeometry.hex(0x00ffcc).withAlphaComponent(CGFloat(wop))
        }

        mazeOrbState.frame += 1
        if !looking && (isThinking || shellPulse > 0.3) {
            if !mazeOrbState.solveActive && !mazeOrbState.solution.isEmpty {
                mazeOrbState.solveActive = true
                mazeOrbState.solveStep = 0
                for m in pathMeshNodes {
                    m.geometry?.firstMaterial?.emission.contents = ThreeJSGeometry.hex(0x00ffff).withAlphaComponent(0)
                }
                onPublishedSolve?(true, true)
            }
        }
        if mazeOrbState.solveActive {
            let revealEvery = isThinking ? 2 : 4
            if mazeOrbState.frame % revealEvery == 0 && mazeOrbState.solveStep < pathMeshNodes.count {
                let pm = pathMeshNodes[mazeOrbState.solveStep]
                let col = ThreeJSGeometry.hex(isThinking ? 0x00ffff : 0x00ffcc)
                pm.geometry?.firstMaterial?.emission.contents = col.withAlphaComponent(0.9)
                pm.geometry?.firstMaterial?.diffuse.contents = col.withAlphaComponent(0.9)
                mazeOrbState.solveStep += 1
            }
            if mazeOrbState.solveStep >= pathMeshNodes.count {
                mazeOrbState.solveActive = false
                onPublishedSolve?(false, true)
                if looking {
                    mazeOrbState.regenTimer = 0
                    postSolveIdle = 1
                    postRegenIdle = 0
                    camIdle = 0
                } else {
                    mazeOrbState.regenTimer = isThinking ? 90 : 240
                }
            }
        }
        if !looking && mazeOrbState.regenTimer > 0 {
            mazeOrbState.regenTimer -= 1
            if mazeOrbState.regenTimer == 0 {
                onRegen?()
                if isThinking { mazeOrbState.solveActive = true }
            }
        }
        if !isThinking && !mazeOrbState.solveActive {
            for pm in pathMeshNodes {
                if let mat = pm.geometry?.firstMaterial,
                   let c = mat.emission.contents as? UIColor {
                    var a: CGFloat = 0, r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0
                    c.getRed(&r, green: &g, blue: &b, alpha: &a)
                    if a > 0 {
                        let na = max(0, a - 0.008)
                        mat.emission.contents = c.withAlphaComponent(na)
                        mat.diffuse.contents = c.withAlphaComponent(na)
                    }
                }
            }
        }

        // Particles — JS: t=f*0.007*spd+off; x=cos(t)*r; z=sin(t)*r; y=yOff+sin(t*2)*0.2
        for (i, p) in particles.enumerated() where i < particleData.count {
            let d = particleData[i]
            let spd = d.spd * (isThinking ? 1.6 : 1.0)
            let t = f * 0.007 * spd + d.off
            let r = d.r * (1 + shellPulse * 0.1 * sin(f * 0.05))
            p.position = SCNVector3(cos(t) * r, d.yOff + sin(t * 2) * 0.2, sin(t) * r)
        }

        // Tool orbits
        if isThinking {
            toolSeqTimer += 1
            if toolSeqTimer > 22 {
                toolSeqTimer = 0
                toolSeqIndex = (toolSeqIndex + 1) % max(1, tools.count)
                if toolSeqIndex < tools.count {
                    tools[toolSeqIndex].active = true
                    tools[toolSeqIndex].spawnT = orbFrame
                }
            }
        }
        for (ti, ts) in tools.enumerated() {
            guard let pivot = ts.pivot, let mesh = ts.mesh else { continue }
            let t = f * ts.orbitSpeed + ts.orbitOffset
            let shellR = shellRadiiRef[ts.shellLayer]
            let buoyancyT = f * 0.012 + Float(ti) * 1.1
            let layerShift = sin(buoyancyT) * 0.35
            let effectiveR = shellR * (0.72 + 0.28 * abs(sin(buoyancyT))) + layerShift * 0.4
            pivot.position = SCNVector3(cos(t) * effectiveR, sin(t * 0.7) * 0.55, sin(t) * effectiveR)
            mesh.eulerAngles.x = ts.tiltX + f * 0.01
            mesh.eulerAngles.z = ts.tiltZ + f * 0.008
            var op: Float = 0
            if ts.active || isThinking {
                op = min(0.85, 0.35 + 0.25 * abs(sin(f * 0.05 + Float(ti))))
            } else {
                op = 0.08
            }
            mesh.geometry?.firstMaterial?.emission.contents = (mesh.geometry?.firstMaterial?.emission.contents as? UIColor)?.withAlphaComponent(CGFloat(op))
                ?? UIColor.cyan.withAlphaComponent(CGFloat(op))
            let pulseFactor = 1 + 0.18 * sin(f * 0.08 + Float(ti) * 1.3 + shellPulse)
            let sc = pulseFactor * (1 + shellPulse * 0.08) * 0.55
            mesh.scale = SCNVector3(sc, sc, sc)
        }

        // Mantis drift — JS _brpnTickMantisNodes
        // TF135: locked — this runs on the render thread (see the "Do not
        // hop to main" comment on the delegate callback that calls tick()),
        // while injectMantisContacts appends to this same array from the
        // main thread via BRPNSceneViewModel's new periodic sync (build
        // 134). An unsynchronized array mutated on one thread while
        // iterated on another is a real, intermittent crash — exactly
        // "every so often" — not a hypothetical one; this array was never
        // touched from outside tick() before build 134 activated
        // injectMantisContacts for the first time.
        mantisLock.lock()
        var keep: [MantisInst] = []
        for m in mantis {
            let age = orbFrame - m.spawn
            let life = m.type == "satellite" ? 108000 : 1800
            let tt = Float(age) / Float(life)
            if tt >= 1 { m.node.removeFromParentNode(); continue }
            let op: Float = tt < 0.8 ? 0.55 : 0.55 * (1 - (tt - 0.8) / 0.2)
            m.node.geometry?.firstMaterial?.emission.contents = (m.node.geometry?.firstMaterial?.emission.contents as? UIColor)?.withAlphaComponent(CGFloat(op))
            m.node.position.x = m.orbitR * cos(f * m.orbitSpd + m.orbitOff)
            m.node.position.z = m.orbitR * sin(f * m.orbitSpd + m.orbitOff)
            m.node.position.y = m.alt + sin(f * m.orbitSpd * 0.4 + m.orbitOff) * 0.08
            m.node.eulerAngles.x += 0.008
            m.node.eulerAngles.y += 0.012
            keep.append(m)
        }
        mantis = keep
        mantisLock.unlock()

        // Watchdog tiers: heavy FX at 1/2, 1/3 rate when degraded.
        let fxSkip = quality == 0 ? 3 : (quality == 1 ? 2 : 1)
        if orbFrame % fxSkip == 0 {
            fx.tick(frame: orbFrame, thinking: isThinking, activity: min(1, shellPulse / 3))
            shell64.tick()
        }

        shellPulse *= 0.994

        // Camera dolly — JS _orbCam in/out/hold
        if let cam = camera {
            if camMode == "in" {
                cam.position.x += (close.x - cam.position.x) * 0.055
                cam.position.y += (close.y - cam.position.y) * 0.055
                cam.position.z += (close.z - cam.position.z) * 0.055
                cam.look(at: SCNVector3(0, 0, 0))
                if abs(cam.position.z - close.z) < 0.05 { camMode = "hold" }
            } else if camMode == "out" {
                cam.position.x += (home.x - cam.position.x) * 0.055
                cam.position.y += (home.y - cam.position.y) * 0.055
                cam.position.z += (home.z - cam.position.z) * 0.055
                cam.look(at: SCNVector3(0, 0, 0))
                if abs(cam.position.z - home.z) < 0.08 { camMode = "wide"; looking = false }
            } else if looking {
                cam.look(at: SCNVector3(0, 0, 0))
                camIdle += 1
                if postSolveIdle > 0 {
                    postSolveIdle += 1
                    if postSolveIdle > 420 {
                        postSolveIdle = 0
                        onRegen?()
                        postRegenIdle = 1
                        camIdle = 0
                    }
                } else if postRegenIdle > 0 {
                    postRegenIdle += 1
                    if postRegenIdle > 540 {
                        postRegenIdle = 0
                        camMode = "out"
                    }
                } else if camIdle > 720 && !mazeOrbState.solveActive {
                    camMode = "out"
                }
            }
        }
    }
}

// MARK: — JS tool shape extruded profiles (makeKnifeGeometry etc.)
enum BRPNToolShapes {
    static func extrudeProfile(_ profile2d: [[Float]], depth: Float) -> [Float] {
        let d = depth * 0.5
        var pts: [Float] = []
        for seg in profile2d {
            guard seg.count == 4 else { continue }
            let x0 = seg[0], y0 = seg[1], x1 = seg[2], y1 = seg[3]
            pts += [x0, y0, d, x1, y1, d]
            pts += [x0, y0, -d, x1, y1, -d]
        }
        var done = Set<String>()
        for seg in profile2d {
            guard seg.count == 4 else { continue }
            let x0 = seg[0], y0 = seg[1], x1 = seg[2], y1 = seg[3]
            let k0 = String(format: "%.3f,%.3f", x0, y0)
            let k1 = String(format: "%.3f,%.3f", x1, y1)
            if !done.contains(k0) { pts += [x0, y0, d, x0, y0, -d]; done.insert(k0) }
            if !done.contains(k1) { pts += [x1, y1, d, x1, y1, -d]; done.insert(k1) }
        }
        return pts
    }

    static func verts(_ type: String) -> [Float] {
        switch type {
        case "knife":
            return extrudeProfile([
                [-0.18, 0, 0.28, 0.05], [0.28, 0.05, 0.32, 0], [0.32, 0, 0.28, -0.03],
                [0.28, -0.03, -0.18, 0], [-0.18, 0.05, -0.36, 0.05], [-0.36, 0.05, -0.36, -0.05],
                [-0.36, -0.05, -0.18, -0.05], [-0.18, -0.05, -0.18, 0.05], [-0.18, -0.08, -0.18, 0.08]
            ], depth: 0.06)
        case "stick":
            var profile: [[Float]] = [
                [-0.04, -0.3, 0.04, -0.3], [-0.04, -0.3, -0.04, 0.28], [0.04, -0.3, 0.04, 0.28]
            ]
            for i in 0..<8 {
                let a0 = Float(i) / 8 * .pi, a1 = Float(i + 1) / 8 * .pi
                profile.append([cos(a0) * 0.06, 0.28 + sin(a0) * 0.06, cos(a1) * 0.06, 0.28 + sin(a1) * 0.06])
            }
            return extrudeProfile(profile, depth: 0.05)
        case "hammer":
            var pts = extrudeProfile([
                [-0.02, -0.32, 0.02, -0.32], [-0.02, -0.32, -0.02, 0.14],
                [0.02, -0.32, 0.02, 0.14], [-0.02, 0.14, 0.02, 0.14]
            ], depth: 0.04)
            pts += extrudeProfile([
                [-0.14, 0.14, 0.14, 0.14], [0.14, 0.14, 0.14, 0.28],
                [0.14, 0.28, -0.14, 0.28], [-0.14, 0.28, -0.14, 0.14]
            ], depth: 0.12)
            return pts
        case "envelope":
            return extrudeProfile([
                [-0.24, -0.15, 0.24, -0.15], [0.24, -0.15, 0.24, 0.15], [0.24, 0.15, -0.24, 0.15],
                [-0.24, 0.15, -0.24, -0.15], [-0.24, 0.15, 0, 0], [0.24, 0.15, 0, 0],
                [-0.24, -0.15, 0, -0.02], [0.24, -0.15, 0, -0.02]
            ], depth: 0.06)
        default: // scissors
            var profile: [[Float]] = [
                [-0.04, 0.28, 0.22, -0.18], [-0.08, 0.26, 0.19, -0.2],
                [0.04, 0.28, -0.22, -0.18], [0.08, 0.26, -0.19, -0.2],
                [-0.015, 0, 0.015, 0], [0, -0.015, 0, 0.015]
            ]
            for i in 0..<10 {
                let a0 = Float(i) / 10 * .pi * 2, a1 = Float(i + 1) / 10 * .pi * 2
                profile.append([0.12 + cos(a0) * 0.07, -0.22 + sin(a0) * 0.07, 0.12 + cos(a1) * 0.07, -0.22 + sin(a1) * 0.07])
                profile.append([-0.12 + cos(a0) * 0.07, -0.22 + sin(a0) * 0.07, -0.12 + cos(a1) * 0.07, -0.22 + sin(a1) * 0.07])
            }
            return extrudeProfile(profile, depth: 0.04)
        }
    }
}
