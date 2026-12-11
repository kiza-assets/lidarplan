import ARKit
import AVFoundation
import Combine
import RealityKit
import SwiftUI
import simd

/// Réglages choisis avant un scan.
struct ScanSettings: Equatable {
    var name: String
    var cellSize: Float = 0.10
    var minConfidence: UInt8 = 2
    var maxRange: Float = 3.5
    /// Le scan commence par la prise du point 0 (niveau fini) : rien n'est enregistré avant.
    var startAtZero = true
}

/// Chiffres affichés pendant le scan.
struct LiveStats {
    var pointCount = 0
    var columnCount = 0
    var floorArea: Float = 0
    var footprintLength: Float = 0
    var footprintWidth: Float = 0
    var floorMin: Float = 0
    var floorMax: Float = 0
    var floorLow: Float = 0
    var floorHigh: Float = 0
    var hasFloor = false
    /// Murs et parois captés (m², tuiles de 5 cm fiables) ; mis à jour toutes les 2 s environ.
    var wallArea: Float = 0

    init() {}
    init(_ s: GridSnapshot) {
        pointCount = s.pointCount
        columnCount = s.columns.count
        floorArea = s.floorArea
        footprintLength = s.footprintLength
        footprintWidth = s.footprintWidth
        floorMin = s.floorMin; floorMax = s.floorMax
        floorLow = s.floorLow; floorHigh = s.floorHigh
        hasFloor = s.floorColumnCount > 0
    }
}

/// Image de la mini-carte et son placement dans le repère monde.
struct MinimapState {
    var image: CGImage
    var minI: Int32
    var maxI: Int32
    var minK: Int32
    var maxK: Int32
    var cellSize: Float
    var low: Float
    var high: Float
}

/// Le moteur d'un scan : reçoit les images ARKit, alimente la grille sur une file dédiée,
/// publie la mini-carte, le tapis AR et les chiffres, puis enregistre le résultat.
@MainActor
final class ScanSession: NSObject, ObservableObject, ARSessionDelegate {
    let settings: ScanSettings
    let grid: VoxelGrid
    /// Grille fine (2 cm) des surfaces raides : murs et parois de la fouille.
    let walls = WallGrid(cellSize: WallGrid.defaultCellSize)
    let integration: IntegrationSettings
    let floorParams = FloorParams.standard

    @Published private(set) var isRecording = true
    @Published private(set) var trackingMessage: String? = "Initialisation : bouge doucement l'iPhone"
    @Published private(set) var stats = LiveStats()
    @Published private(set) var minimap: MinimapState?
    @Published private(set) var cameraXZ: SIMD2<Float> = .zero
    /// Direction de visée dans le plan (radians, repère de la carte : x à droite, z vers le bas).
    @Published private(set) var cameraHeading: Float = -.pi / 2
    @Published private(set) var referencePoint: SIMD3<Float>?
    /// Dispersion des mesures du 0 (m), quand il a été pris au départ.
    @Published private(set) var referenceSpread: Float?
    @Published private(set) var aimPoint: SIMD3<Float>?
    /// Étape « départ au point 0 » : on attend que l'utilisateur vise son 0 sans bouger.
    @Published private(set) var awaitingZero = false
    @Published private(set) var zeroProgress: Float = 0
    @Published private(set) var zeroHint = "Vise ton point 0 avec la croix, à 30–60 cm"
    /// Contrôle de dérive en revisant le 0 : (écart vertical, écart à plat) en mètres.
    @Published private(set) var closure: SIMD2<Float>?
    /// Visées de piquets (une entrée par visée ; un piquet revu apparaît plusieurs fois).
    @Published private(set) var stakes: [StakeObservation] = []
    /// Piquet en cours de visée (lettre), nil sinon. Le scan continue pendant la visée.
    @Published private(set) var stakeTarget: String?
    @Published private(set) var stakeProgress: Float = 0
    @Published private(set) var stakeHint = ""
    @Published private(set) var recordingSeconds: TimeInterval = 0
    @Published private(set) var isSaving = false
    /// Vrai dès qu'on a appuyé sur « Terminer » : la session ARKit est arrêtée, on ne peut plus que (ré)enregistrer.
    @Published private(set) var sessionEnded = false
    @Published private(set) var thermalWarning = false
    @Published var errorMessage: String?
    @Published var showMesh = false { didSet { applyDebugOptions() } }
    @Published var showCarpet = true { didSet { carpet.isEnabled = showCarpet } }
    @Published var showWallCarpet = true { didSet { wallCarpet.isEnabled = showWallCarpet } }

    var referenceY: Float? { referencePoint?.y }
    private(set) var referenceMode: String?

    private weak var arView: ARView?
    /// `.workItem` : les objets temporaires du système sont libérés après chaque image (sinon ils s'accumulent,
    /// ~300 Ko par image mesurés sur le banc sans bassin de libération).
    private let queue = DispatchQueue(label: "lidarplan.integration", qos: .userInitiated, autoreleaseFrequency: .workItem)
    private var integrating = false
    private var snapshotPending = false
    private var gate = MotionGate()
    private var trackingNormal = false
    private var lastIntegrationTime: TimeInterval = 0
    private var lastAimTime: TimeInterval = 0
    private var lastPoseUITime: TimeInterval = 0
    private var lastTrajectoryTime: TimeInterval = -1
    private var lastFrameTime: TimeInterval?
    /// Temps d'enregistrement exact ; `recordingSeconds` (publié) n'est rafraîchi qu'à chaque seconde
    /// pour ne pas redessiner l'écran 60 fois par seconde.
    private var recordedTime: TimeInterval = 0
    private var trajectory: [SIMD4<Float>] = []
    private let startDate = Date()
    private var refreshTimer: Timer?
    private var lastRefresh = Date.distantPast
    private var lastCarpetUpdate = Date.distantPast
    /// Intervalles adaptés au coût mesuré (une grande zone ne doit pas étouffer l'intégration).
    private var refreshInterval: TimeInterval = 0.5
    private var carpetInterval: TimeInterval = 1.5
    private var savedMesh: MeshExport?
    private var backgroundTask: UIBackgroundTaskIdentifier = .invalid
    private let anchor = AnchorEntity(world: .zero)
    /// Parent des morceaux du tapis (un ModelEntity par carré de 2 m).
    private let carpet = Entity()
    private var carpetChunks: [CarpetChunkID: ModelEntity] = [:]
    private let carpetPlanner = CarpetPlanner()
    private lazy var carpetMaterials = CarpetMeshData.materials()
    /// Tapis des murs : tuiles verticales sur les parois captées.
    private let wallCarpet = Entity()
    private var wallCarpetChunks: [CarpetChunkID: ModelEntity] = [:]
    private let wallCarpetPlanner = WallCarpetPlanner()
    private lazy var wallCarpetMaterials = CarpetMeshData.wallMaterials()
    private var lastWallArea: Float = 0
    private var lastWallAreaDate = Date.distantPast
    private var zeroMarker: Entity?
    private var zeroCapture = ZeroCapture()
    private var lastZeroSampleTime: TimeInterval = 0
    private var stakeCapture = ZeroCapture()
    private var lastStakeSampleTime: TimeInterval = 0
    private var stakeMarkers: [String: Entity] = [:]
    /// Pose de la dernière image intégrée : une image prise sans bouger n'apporte rien, on la saute.
    private var lastIntegratedTransform: simd_float4x4?

    /// Intégration à 20 images/s au plus (le LiDAR en fournit 60).
    private let integrationInterval: TimeInterval = 1.0 / 20

    // MARK: Diagnostic (écran + Documents/diagnostic.txt)
    /// Ligne d'état technique affichée pendant le scan : images reçues, profondeur, suivi, intégrations.
    @Published private(set) var diagLine = "Diag : démarrage de la caméra…"
    private var config: ARWorldTrackingConfiguration?
    private var runDate: Date?
    private var reran = false
    private var frameCount = 0
    private var windowFrames = 0
    private var windowDepthMissing = 0
    private var windowAimMissing = 0
    private var integrationsDone = 0
    private var lastFrameDate: Date?
    private var lastDiagDate = Date()
    private var lastTickDate: Date?
    private var maxTickLag: TimeInterval = 0
    private var trackingLabel = "aucune image"
    private var depthText = "?"
    private var lastRefreshCost: TimeInterval = 0
    private var stopped = false
    private var renderUpdates = 0
    private var renderSubscription: Cancellable?

    init(settings: ScanSettings) {
        self.settings = settings
        self.grid = VoxelGrid(params: GridParams(cellSize: settings.cellSize, layerHeight: 0.02))
        var integ = IntegrationSettings()
        integ.minConfidence = settings.minConfidence
        integ.maxRange = settings.maxRange
        self.integration = integ
        super.init()
        awaitingZero = settings.startAtZero
        isRecording = !settings.startAtZero
    }

    // MARK: - Cycle de vie

    func attach(to view: ARView) {
        arView = view
        view.session.delegate = self
        view.environment.sceneUnderstanding.options = []
        view.scene.addAnchor(anchor)
        anchor.addChild(carpet)
        carpet.isEnabled = showCarpet
        anchor.addChild(wallCarpet)
        wallCarpet.isEnabled = showWallCarpet
        applyDebugOptions()

        let config = ARWorldTrackingConfiguration()
        config.worldAlignment = .gravity
        config.environmentTexturing = .none
        if ARWorldTrackingConfiguration.supportsFrameSemantics(.sceneDepth) {
            config.frameSemantics.insert(.sceneDepth)
        } else {
            errorMessage = "Cet appareil n'a pas de LiDAR : le scan est impossible."
        }
        if ARWorldTrackingConfiguration.supportsSceneReconstruction(.meshWithClassification) {
            config.sceneReconstruction = .meshWithClassification
        } else if ARWorldTrackingConfiguration.supportsSceneReconstruction(.mesh) {
            config.sceneReconstruction = .mesh
        }
        Diag.shared.log("SCAN ouverture : maille \(Int((settings.cellSize * 100).rounded())) cm, confiance ≥ \(settings.minConfidence), "
            + "portée \(settings.maxRange) m, départ au 0 \(settings.startAtZero) · \(DeviceInfo.model), iOS \(UIDevice.current.systemVersion), "
            + "app \(DeviceInfo.appVersion) · caméra autorisée \(AVCaptureDevice.authorizationStatus(for: .video).rawValue) (3 = oui) · "
            + "sceneDepth \(ARWorldTrackingConfiguration.supportsFrameSemantics(.sceneDepth)), maillage \(config.sceneReconstruction.rawValue), "
            + "format vidéo \(config.videoFormat.imageResolution.width)×\(config.videoFormat.imageResolution.height) à \(config.videoFormat.framesPerSecond) i/s")
        self.config = config
        runDate = Date()
        // Battement du rendu RealityKit : sépare « pas d'image ARKit » de « images reçues mais affichage figé ».
        renderSubscription = view.scene.subscribe(to: SceneEvents.Update.self) { [weak self] _ in
            MainActor.assumeIsolated { self?.renderUpdates += 1 }
        }
        view.session.run(config, options: [.resetTracking, .removeExistingAnchors])
        Diag.shared.log("session.run envoyé (vue dans une fenêtre : \(view.window != nil))")

        refreshTimer?.invalidate()
        refreshTimer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.diagTick()
                self?.refresh()
            }
        }
    }

    func stop() {
        Diag.shared.log("SCAN arrêt : \(frameCount) images reçues, \(integrationsDone) intégrées, \(stats.columnCount) colonnes")
        stopped = true
        refreshTimer?.invalidate()
        refreshTimer = nil
        arView?.session.pause()
    }

    /// L'écran réapparaît après un arrêt (transition SwiftUI) : on relance la caméra au lieu de rester figé.
    func resumeIfStopped() {
        guard stopped, !sessionEnded, let config, let view = arView else { return }
        stopped = false
        Diag.shared.log("écran réapparu après arrêt : relance de la session")
        view.session.run(config)
        refreshTimer?.invalidate()
        refreshTimer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.diagTick()
                self?.refresh()
            }
        }
    }

    /// Toutes les 0,25 s (file principale) : retard de la file principale, chien de garde caméra, ligne de diagnostic.
    private func diagTick() {
        let now = Date()
        if let last = lastTickDate { maxTickLag = max(maxTickLag, now.timeIntervalSince(last) - 0.25) }
        lastTickDate = now

        // Aucune image ARKit 4 s après le lancement : on relance la session une fois.
        if frameCount == 0, !reran, let run = runDate, now.timeIntervalSince(run) > 4, let config, let view = arView {
            reran = true
            Diag.shared.log("ALERTE aucune image ARKit après 4 s (vue dans une fenêtre : \(view.window != nil)) : relance de la session")
            view.session.run(config, options: [.resetTracking, .removeExistingAnchors])
        }

        let span = now.timeIntervalSince(lastDiagDate)
        guard span >= 2 else { return }
        let fps = Double(windowFrames) / span
        let line: String
        if frameCount == 0 {
            let waited = runDate.map { Int(now.timeIntervalSince($0)) } ?? 0
            line = "Diag : aucune image de la caméra depuis \(waited) s"
            if waited >= 8 { trackingMessage = "La caméra ne démarre pas : ferme le scan et rouvre-le" }
        } else if let lf = lastFrameDate, now.timeIntervalSince(lf) > 1.5 {
            line = "Diag : plus d'image depuis \(Int(now.timeIntervalSince(lf))) s (\(trackingLabel))"
        } else {
            let depth = windowDepthMissing == 0 ? "prof OK" : "prof manquante \(windowDepthMissing)× (\(depthText))"
            line = "Diag \(Int(fps.rounded())) i/s · rendu \(Int((Double(renderUpdates) / span).rounded())) · \(depth) · \(trackingLabel) · intégr \(integrationsDone)"
                + " · file \(Int((maxTickLag * 1000).rounded())) ms · carte \(Int((lastRefreshCost * 1000).rounded())) ms"
        }
        if line != diagLine { diagLine = line }
        Diag.shared.log(line + " · rendu \(renderUpdates) en \(Int(span.rounded())) s · visée manquante \(windowAimMissing) · 0 \(awaitingZero ? "en attente" : "pris/ignoré") · enreg \(isRecording)")
        windowFrames = 0
        renderUpdates = 0
        windowDepthMissing = 0
        windowAimMissing = 0
        maxTickLag = 0
        lastDiagDate = now
    }

    func toggleRecording() {
        guard !sessionEnded, !awaitingZero else { return }
        isRecording.toggle()
    }

    func setReferenceAtAim() {
        if let p = aimPoint { applyReference(p, mode: "visee", spread: nil) }
    }

    func clearReference() {
        referencePoint = nil
        referenceMode = nil
        referenceSpread = nil
        closure = nil
        zeroMarker?.removeFromParent()
        zeroMarker = nil
    }

    private func applyReference(_ p: SIMD3<Float>, mode: String, spread: Float?) {
        referencePoint = p
        referenceMode = mode
        referenceSpread = spread
        closure = nil
        if zeroMarker == nil {
            let m = makeZeroMarker()
            anchor.addChild(m)
            zeroMarker = m
        }
        zeroMarker?.position = p
    }

    // MARK: - Départ au point 0

    /// Prend le 0 tout de suite (au moins 5 mesures cohérentes, sinon la dernière visée).
    func captureZeroNow() {
        guard awaitingZero else { return }
        if let step = zeroCapture.capture() {
            apply(step)
        } else if let p = aimPoint {
            applyReference(p, mode: "depart", spread: nil)
            startRecordingAfterZero()
        }
    }

    /// Commencer sans point 0 (on pourra le poser plus tard avec « 0 ici »).
    func skipZero() {
        guard awaitingZero else { return }
        startRecordingAfterZero()
    }

    private func startRecordingAfterZero() {
        zeroCapture.reset()
        awaitingZero = false
        isRecording = true
        UINotificationFeedbackGenerator().notificationOccurred(.success)
    }

    /// Applique le résultat d'une mesure de l'étape du 0 (consigne, avancement ou 0 pris).
    private func apply(_ step: ZeroCapture.Step) {
        switch step {
        case .hint(let h):
            if zeroProgress != 0 { zeroProgress = 0 }
            if zeroHint != h { zeroHint = h }
        case .progress(let f, let h):
            zeroProgress = f
            if zeroHint != h { zeroHint = h }
        case .captured(let p, let spread):
            zeroProgress = 1
            applyReference(p, mode: "depart", spread: spread)
            startRecordingAfterZero()
        }
    }

    // MARK: - Piquets

    /// Commence la visée d'un piquet : `nil` = nouveau piquet (prochaine lettre libre), sinon revoir ce piquet.
    func startStake(_ name: String? = nil) {
        guard !sessionEnded, !awaitingZero else { return }
        let n = name ?? Stakes.nextName(stakes)
        stakeCapture = ZeroCapture()
        stakeCapture.target = "la tête du piquet \(n)"
        stakeTarget = n
        stakeProgress = 0
        stakeHint = "Vise la tête du piquet \(n) avec la croix, à 30–60 cm"
    }

    func cancelStake() {
        stakeTarget = nil
        stakeCapture.reset()
        stakeProgress = 0
    }

    /// Prend la visée tout de suite (au moins 5 mesures cohérentes, sinon la dernière visée, sans dispersion).
    func captureStakeNow() {
        guard stakeTarget != nil else { return }
        if let step = stakeCapture.capture() {
            applyStake(step)
        } else if let p = aimPoint {
            recordStake(p, spread: nil)
        }
    }

    private func applyStake(_ step: ZeroCapture.Step) {
        switch step {
        case .hint(let h):
            if stakeProgress != 0 { stakeProgress = 0 }
            if stakeHint != h { stakeHint = h }
        case .progress(let f, let h):
            stakeProgress = f
            if stakeHint != h { stakeHint = h }
        case .captured(let p, let spread):
            recordStake(p, spread: spread)
        }
    }

    private func recordStake(_ p: SIMD3<Float>, spread: Float?) {
        guard let n = stakeTarget else { return }
        let o = StakeObservation(name: n, point: p, spread: spread, t: Float(recordedTime))
        let again = stakes.contains { $0.name == n }
        stakes.append(o)
        if stakeMarkers[n] == nil {
            let m = makeStakeMarker()
            m.position = p
            anchor.addChild(m)
            stakeMarkers[n] = m
        }
        stakeTarget = nil
        stakeCapture.reset()
        stakeProgress = 0
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        let rel = referencePoint.map { String(format: " · %+.1f cm / 0", (p.y - $0.y) * 100) } ?? ""
        let sp = spread.map { String(format: " · dispersion %.1f mm", $0 * 1000) } ?? " · visée forcée"
        Diag.shared.log("piquet \(n)\(again ? " revu" : "") à \(Int(recordedTime)) s\(rel)\(sp)")
    }

    /// En fin de scan, viser à nouveau le point 0 mesure la dérive accumulée.
    private func noteClosure(_ p: SIMD3<Float>?) {
        guard let p, let ref = referencePoint, isRecording, recordedTime > 20 else { return }
        let dh = simd_length(SIMD2(p.x - ref.x, p.z - ref.z))
        if dh < 0.05 { closure = SIMD2(p.y - ref.y, dh) }
    }

    private func applyDebugOptions() {
        arView?.debugOptions = showMesh ? [.showSceneUnderstanding] : []
    }

    // MARK: - Images ARKit (file principale)

    nonisolated func session(_ session: ARSession, didUpdate frame: ARFrame) {
        MainActor.assumeIsolated { self.handle(frame) }
    }

    nonisolated func session(_ session: ARSession, didFailWithError error: Error) {
        MainActor.assumeIsolated {
            Diag.shared.log("ERREUR ARKit : \(error)")
            self.errorMessage = "Erreur ARKit : \(error.localizedDescription)"
        }
    }

    nonisolated func sessionWasInterrupted(_ session: ARSession) {
        MainActor.assumeIsolated {
            Diag.shared.log("session interrompue")
            self.trackingNormal = false
            self.trackingMessage = "Session interrompue : reste dans l'app pendant le scan"
        }
    }

    nonisolated func sessionInterruptionEnded(_ session: ARSession) {
        MainActor.assumeIsolated {
            Diag.shared.log("fin d'interruption")
            self.gate.reset()
            self.trackingMessage = "Reprise : reviens vers une zone déjà scannée"
        }
    }

    nonisolated func sessionShouldAttemptRelocalization(_ session: ARSession) -> Bool { true }

    private func handle(_ frame: ARFrame) {
        let cam = frame.camera
        let t = cam.transform
        let ts = frame.timestamp
        frameCount += 1
        windowFrames += 1
        lastFrameDate = Date()
        if frameCount == 1 {
            let wait = runDate.map { String(format: "%.1f", Date().timeIntervalSince($0)) } ?? "?"
            Diag.shared.log("1re image ARKit après \(wait) s : image \(Int(cam.imageResolution.width))×\(Int(cam.imageResolution.height)), "
                + "\(DepthFrame.status(of: frame)), suivi \(cam.trackingState)")
        }
        updateTracking(cam.trackingState)

        // Temps d'enregistrement effectif.
        if let last = lastFrameTime, isRecording, trackingNormal {
            recordedTime += min(0.2, max(0, ts - last))
            if Int(recordedTime) != Int(recordingSeconds) { recordingSeconds = recordedTime }
        }
        lastFrameTime = ts

        // Position et cap pour la mini-carte (10 fois par seconde suffit).
        if ts - lastPoseUITime > 0.1 {
            lastPoseUITime = ts
            cameraXZ = SIMD2(t.columns.3.x, t.columns.3.z)
            let fwd = -SIMD3<Float>(t.columns.2.x, t.columns.2.y, t.columns.2.z)
            if abs(fwd.x) + abs(fwd.z) > 0.05 { cameraHeading = atan2(fwd.z, fwd.x) }
        }

        let wantAim = ts - lastAimTime > 0.25
        let wantZero = awaitingZero && trackingNormal && ts - lastZeroSampleTime >= 1.0 / 15
        let wantStake = stakeTarget != nil && trackingNormal && ts - lastStakeSampleTime >= 1.0 / 15
        var wantIntegration = isRecording && trackingNormal && !integrating && ts - lastIntegrationTime >= integrationInterval
        // Image prise sans bouger (< 1 cm, < 1°) : elle n'apporte presque rien, on économise la batterie.
        if wantIntegration, let last = lastIntegratedTransform, ts - lastIntegrationTime < 0.5 {
            let dp = simd_length(SIMD3(t.columns.3.x - last.columns.3.x, t.columns.3.y - last.columns.3.y,
                                       t.columns.3.z - last.columns.3.z))
            let cosA = simd_dot(SIMD3(t.columns.2.x, t.columns.2.y, t.columns.2.z),
                                SIMD3(last.columns.2.x, last.columns.2.y, last.columns.2.z))
            if dp < 0.01 && cosA > 0.99985 { wantIntegration = false }
        }
        guard wantAim || wantZero || wantStake || wantIntegration else { return }
        guard let depthFrame = DepthFrame(frame: frame) else {
            windowDepthMissing += 1
            if windowDepthMissing == 1 { depthText = DepthFrame.status(of: frame) }
            return
        }

        if wantAim || wantZero || wantStake {
            let p = DepthIntegrator.centerPoint(depthFrame)
            if p == nil { windowAimMissing += 1 }
            if wantAim {
                lastAimTime = ts
                aimPoint = p
                noteClosure(p)
            }
            if wantZero {
                lastZeroSampleTime = ts
                apply(zeroCapture.add(p, camera: SIMD3(t.columns.3.x, t.columns.3.y, t.columns.3.z)))
            }
            if wantStake {
                lastStakeSampleTime = ts
                applyStake(stakeCapture.add(p, camera: SIMD3(t.columns.3.x, t.columns.3.y, t.columns.3.z)))
            }
        }

        if isRecording && trackingNormal && ts - lastTrajectoryTime > 0.2 {
            lastTrajectoryTime = ts
            trajectory.append(SIMD4(t.columns.3.x, t.columns.3.y, t.columns.3.z, Float(recordedTime)))
        }

        guard wantIntegration else { return }
        guard gate.accept(transform: t, time: ts) else { return }
        lastIntegrationTime = ts
        lastIntegratedTransform = t
        integrating = true
        let grid = self.grid
        let walls = self.walls
        let settings = self.integration
        queue.async { [weak self] in
            DepthIntegrator.integrate(depthFrame, into: grid, walls: walls, settings: settings)
            DispatchQueue.main.async {
                self?.integrating = false
                self?.integrationsDone += 1
            }
        }
    }

    private func updateTracking(_ state: ARCamera.TrackingState) {
        var message: String?
        var normal = false
        switch state {
        case .normal:
            normal = true
        case .notAvailable:
            message = "Suivi indisponible"
        case .limited(let reason):
            switch reason {
            case .initializing: message = "Initialisation : bouge doucement l'iPhone"
            case .excessiveMotion: message = "Trop rapide : ralentis"
            case .insufficientFeatures: message = "Pas assez de repères : éclaire ou vise des zones texturées"
            case .relocalizing: message = "Relocalisation : reviens vers une zone déjà scannée"
            @unknown default: message = "Suivi limité"
            }
        }
        // Retour au suivi normal (après relocalisation) : on ne juge pas la vitesse sur le saut de pose.
        if normal && !trackingNormal { gate.reset() }
        let label = normal ? "suivi normal" : (message ?? "suivi ?")
        if label != trackingLabel {
            Diag.shared.log("suivi : \(label)")
            trackingLabel = label
        }
        trackingNormal = normal
        if message != trackingMessage { trackingMessage = message }
    }

    // MARK: - Rafraîchissement de la carte et du tapis AR (2 fois par seconde)

    private func refresh() {
        guard !snapshotPending, !isSaving, !sessionEnded,
              Date().timeIntervalSince(lastRefresh) >= refreshInterval else { return }
        lastRefresh = Date()
        snapshotPending = true
        let thermal = ProcessInfo.processInfo.thermalState
        let hot = thermal == .serious || thermal == .critical
        if hot != thermalWarning { thermalWarning = hot }
        let carpetDue = Date().timeIntervalSince(lastCarpetUpdate) > carpetInterval
        let wantCarpet = showCarpet && carpetDue
        let wantWallCarpet = showWallCarpet && carpetDue
        let wantWallArea = Date().timeIntervalSince(lastWallAreaDate) > 2
        if wantWallArea { lastWallAreaDate = Date() }
        let previousWallArea = lastWallArea
        let grid = self.grid
        let walls = self.walls
        let params = self.floorParams
        let planner = self.carpetPlanner
        let wallPlanner = self.wallCarpetPlanner
        queue.async { [weak self] in
            let t0 = CFAbsoluteTimeGetCurrent()
            let snap = grid.snapshot(params: params)
            planner.noteChanged(grid.lastChangedKeys, cellSize: grid.params.cellSize)
            wallPlanner.noteChanged(walls.takeChangedTiles(), tileSize: walls.tileSize)
            let range = HeightColormap.range(for: snap)
            let image = PlanRenderer.image(from: snap, low: range.low, high: range.high)
            let carpetData = wantCarpet ? planner.plan(snapshot: snap, low: range.low, high: range.high) : nil
            let wallCarpetData = wantWallCarpet ? wallPlanner.plan(walls: walls) : nil
            var stats = LiveStats(snap)
            stats.wallArea = wantWallArea ? walls.capturedArea() : previousWallArea
            let minimap = image.map {
                MinimapState(image: $0, minI: snap.minI, maxI: snap.maxI, minK: snap.minK, maxK: snap.maxK,
                             cellSize: snap.params.cellSize, low: range.low, high: range.high)
            }
            let cost = CFAbsoluteTimeGetCurrent() - t0
            DispatchQueue.main.async {
                guard let self else { return }
                self.snapshotPending = false
                self.lastRefreshCost = cost
                // Au plus ~25 % du temps de la file d'intégration consacré au rafraîchissement.
                self.refreshInterval = min(4, max(0.5, cost * 4))
                self.stats = stats
                self.lastWallArea = stats.wallArea
                if let minimap { self.minimap = minimap }
                if carpetData != nil || wallCarpetData != nil { self.lastCarpetUpdate = Date() }
                if let carpetData { self.applyCarpet(carpetData) }
                if let wallCarpetData { self.applyWallCarpet(wallCarpetData) }
            }
        }
    }

    /// Remplace uniquement les morceaux du tapis qui ont changé.
    private func applyCarpet(_ update: [CarpetChunkID: CarpetMeshData]) {
        guard !update.isEmpty else { return }
        let t0 = CFAbsoluteTimeGetCurrent()
        let all = carpetMaterials
        for (id, data) in update {
            guard !data.isEmpty, let mesh = try? data.makeMesh() else {
                carpetChunks[id]?.removeFromParent()
                carpetChunks[id] = nil
                continue
            }
            let entity: ModelEntity
            if let existing = carpetChunks[id] {
                entity = existing
            } else {
                entity = ModelEntity()
                carpet.addChild(entity)
                carpetChunks[id] = entity
            }
            entity.model = ModelComponent(mesh: mesh, materials: data.bands.map { all[$0] })
        }
        // La génération des maillages bloque l'affichage : on l'espace si elle devient coûteuse.
        carpetInterval = min(6, max(1.0, (CFAbsoluteTimeGetCurrent() - t0) * 15))
    }

    /// Remplace uniquement les morceaux du tapis des murs qui ont changé.
    private func applyWallCarpet(_ update: [CarpetChunkID: CarpetMeshData]) {
        guard !update.isEmpty else { return }
        let all = wallCarpetMaterials
        for (id, data) in update {
            guard !data.isEmpty, let mesh = try? data.makeMesh() else {
                wallCarpetChunks[id]?.removeFromParent()
                wallCarpetChunks[id] = nil
                continue
            }
            let entity: ModelEntity
            if let existing = wallCarpetChunks[id] {
                entity = existing
            } else {
                entity = ModelEntity()
                wallCarpet.addChild(entity)
                wallCarpetChunks[id] = entity
            }
            entity.model = ModelComponent(mesh: mesh, materials: data.bands.map { all[$0] })
        }
    }

    // MARK: - Enregistrement

    private func endBackgroundTask() {
        guard backgroundTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundTask)
        backgroundTask = .invalid
    }

    func finish(into store: ScanStore, completion: @escaping (Result<ScanMeta, Error>) -> Void) {
        guard !isSaving else { return }
        isSaving = true
        isRecording = false
        refreshTimer?.invalidate()
        refreshTimer = nil

        // Le maillage n'est lu qu'une fois (au premier appui) : un nouvel essai réutilise la même copie.
        if !sessionEnded {
            sessionEnded = true
            let anchors = arView?.session.currentFrame?.anchors.compactMap { $0 as? ARMeshAnchor } ?? []
            savedMesh = MeshExport(anchors: anchors)
            arView?.session.pause()
        }
        let mesh = savedMesh
        // Laisse le temps de finir l'écriture si l'iPhone passe en arrière-plan.
        backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "lidarplan.save") { [weak self] in
            MainActor.assumeIsolated { self?.endBackgroundTask() }
        }

        let id = UUID()
        let folder = store.folder(for: id)
        let grid = self.grid
        let walls = self.walls
        let params = self.floorParams
        let integration = self.integration
        let trajectory = self.trajectory
        let reference = self.referenceY
        let referencePoint = self.referencePoint
        let referenceMode = self.referenceMode
        let referenceSpread = self.referenceSpread
        let closure = self.closure
        let stakes = self.stakes
        let duration = self.recordedTime
        let created = self.startDate
        let name = settings.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? ScanStore.defaultName(for: created) : settings.name
        let device = DeviceInfo.model
        let version = DeviceInfo.appVersion

        queue.async {
            let snap = grid.snapshot(params: params)
            var meta = ScanMeta(id: id, name: name, createdAt: created, durationSeconds: duration,
                                grid: grid.params, integration: integration,
                                pointCount: grid.pointCount, voxelCount: grid.voxelCount,
                                columnCount: grid.columnCount, floorArea: snap.floorArea,
                                footprintLength: snap.footprintLength, footprintWidth: snap.footprintWidth,
                                referenceY: reference,
                                floorMin: snap.floorMin, floorMax: snap.floorMax,
                                floorLow: snap.floorLow, floorHigh: snap.floorHigh,
                                hasMesh: !(mesh?.isEmpty ?? true), device: device, appVersion: version)
            meta.referencePoint = referencePoint.map { [$0.x, $0.y, $0.z] }
            meta.referenceMode = referenceMode
            meta.referenceSpread = referenceSpread
            meta.closureDY = closure?.x
            meta.closureDH = closure?.y
            meta.stakes = stakes.isEmpty ? nil : stakes
            let result: Result<ScanMeta, Error>
            do {
                let written = try ScanExporter.write(meta: meta, grid: grid, walls: walls, snapshot: snap,
                                                     trajectory: trajectory, mesh: mesh, to: folder)
                result = .success(written)
            } catch {
                result = .failure(error)
            }
            DispatchQueue.main.async {
                self.isSaving = false
                self.endBackgroundTask()
                completion(result)
            }
        }
    }
}
