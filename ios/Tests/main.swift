// Test du moteur LidarPlan sur une fouille simulée (compilé sur macOS, hors de l'app).
// swiftc -O LidarPlan/Core/*.swift Tests/main.swift -o /tmp/lidarplan-tests && /tmp/lidarplan-tests <dossier_sortie>
import Foundation
import simd

// MARK: - Scène : terrain à y = 0, trou de 3,30 × 6,00 m, fond en pente autour de -1,15 m, une bosse de +10 cm.
struct Scene {
    let x0: Float = -1.65, x1: Float = 1.65, z0: Float = -6.0, z1: Float = 0.0
    // Bosse (terre non évacuée) : x ∈ [0,5 ; 1,65], z ∈ [-2 ; -1], +10 cm.
    let bx0: Float = 0.5, bx1: Float = 1.65, bz0: Float = -2.0, bz1: Float = -1.0, bump: Float = 0.10

    func inTrou(_ x: Float, _ z: Float) -> Bool { x >= x0 && x <= x1 && z >= z0 && z <= z1 }
    func inBump(_ x: Float, _ z: Float) -> Bool { x >= bx0 && x <= bx1 && z >= bz0 && z <= bz1 }

    // Fond de base : y = a + bx·x + bz·z
    let a: Float = -1.15 + 0.05 * (3.0 / 3.0)   // -1,15 + 0,05·(z+3)/3  →  a + bz·z
    let bx: Float = 0.03 / 1.65
    let bz: Float = 0.05 / 3.0

    func bottom(_ x: Float, _ z: Float) -> Float {
        a + bx * x + bz * z + (inBump(x, z) ? bump : 0)
    }

    /// Distance le long du rayon jusqu'à la première surface.
    func hit(o: SIMD3<Float>, w: SIMD3<Float>) -> Float? {
        var best = Float.infinity
        func consider(_ t: Float, _ ok: Bool) { if ok && t > 0.01 && t < best { best = t } }
        // Terrain (hors trou).
        if abs(w.y) > 1e-6 {
            let t = -o.y / w.y
            let p = o + t * w
            consider(t, !inTrou(p.x, p.z))
        }
        // Fond de base et fond surélevé (bosse).
        for raised in [false, true] {
            let aa = a + (raised ? bump : 0)
            let den = w.y - bx * w.x - bz * w.z
            if abs(den) > 1e-6 {
                let t = (aa + bx * o.x + bz * o.z - o.y) / den
                let p = o + t * w
                consider(t, inTrou(p.x, p.z) && inBump(p.x, p.z) == raised)
            }
        }
        // Parois verticales du trou.
        for (axisX, c) in [(true, x0), (true, x1), (false, z0), (false, z1)] {
            let dw = axisX ? w.x : w.z
            let oc = axisX ? o.x : o.z
            guard abs(dw) > 1e-6 else { continue }
            let t = (c - oc) / dw
            let p = o + t * w
            let along = axisX ? p.z : p.x
            let inRange = axisX ? (along >= z0 && along <= z1) : (along >= x0 && along <= x1)
            consider(t, inRange && p.y <= 0 && p.y >= bottom(min(max(p.x, x0), x1), min(max(p.z, z0), z1)))
        }
        return best.isFinite ? best : nil
    }
}

// MARK: - Caméra virtuelle (même convention qu'ARKit : regarde vers -Z, +Y en haut de l'image).
func lookAt(eye: SIMD3<Float>, target: SIMD3<Float>) -> simd_float4x4 {
    let back = simd_normalize(eye - target)                 // +Z caméra
    let right = simd_normalize(simd_cross(SIMD3<Float>(0, 1, 0), back))
    let up = simd_cross(back, right)
    return simd_float4x4(SIMD4<Float>(right, 0), SIMD4<Float>(up, 0), SIMD4<Float>(back, 0), SIMD4<Float>(eye, 1))
}

struct Rng {
    var s: UInt64
    mutating func next() -> Float { s = s &* 6364136223846793005 &+ 1442695040888963407; return Float(s >> 40) / Float(1 << 24) }
    mutating func gauss() -> Float { let u = max(1e-7, next()), v = next(); return sqrt(-2 * log(u)) * cos(2 * .pi * v) }
}

let scene = Scene()
var rng = Rng(s: 42)
let W = 256, H = 192
let imageW: Float = 1920, imageH: Float = 1440
let K = simd_float3x3(SIMD3<Float>(1440, 0, 0), SIMD3<Float>(0, 1440, 0), SIMD3<Float>(957, 722, 1))

func render(_ T: simd_float4x4, time: Double) -> DepthFrame {
    var depth = [Float](repeating: 0, count: W * H)
    var conf = [UInt8](repeating: 0, count: W * H)
    let R = simd_float3x3(SIMD3<Float>(T.columns.0.x, T.columns.0.y, T.columns.0.z),
                          SIMD3<Float>(T.columns.1.x, T.columns.1.y, T.columns.1.z),
                          SIMD3<Float>(T.columns.2.x, T.columns.2.y, T.columns.2.z))
    let o = SIMD3<Float>(T.columns.3.x, T.columns.3.y, T.columns.3.z)
    for py in 0..<H {
        for px in 0..<W {
            let u = (Float(px) + 0.5) * imageW / Float(W), v = (Float(py) + 0.5) * imageH / Float(H)
            let rc = SIMD3<Float>((u - K[2][0]) / K[0][0], -(v - K[2][1]) / K[1][1], -1)
            let w = R * rc
            guard let t = scene.hit(o: o, w: w) else { continue }   // t = profondeur (rc.z = -1)
            let idx = py * W + px
            depth[idx] = t + rng.gauss() * (0.004 + 0.003 * t)
            conf[idx] = rng.next() < 0.03 ? 0 : (t < 4 ? 2 : 1)
        }
    }
    return DepthFrame(width: W, height: H, depth: depth, confidence: conf, intrinsics: K,
                      imageWidth: imageW, imageHeight: imageH, cameraTransform: T, timestamp: time)
}

// MARK: - Trajet : tour du trou à 0,8 m du bord, puis quelques vues depuis l'intérieur.
var poses: [simd_float4x4] = []
let ring: [(Float, Float)] = {
    var pts: [(Float, Float)] = []
    let m: Float = 0.8
    let corners: [(Float, Float)] = [(scene.x0 - m, scene.z1 + m), (scene.x1 + m, scene.z1 + m),
                                     (scene.x1 + m, scene.z0 - m), (scene.x0 - m, scene.z0 - m),
                                     (scene.x0 - m, scene.z1 + m)]
    for n in 0..<(corners.count - 1) {
        let (ax, az) = corners[n], (bx, bz) = corners[n + 1]
        let len = hypot(bx - ax, bz - az)
        let steps = Int(len / 0.12)
        for s in 0..<steps { let f = Float(s) / Float(steps); pts.append((ax + (bx - ax) * f, az + (bz - az) * f)) }
    }
    return pts
}()
for (x, z) in ring {
    let eye = SIMD3<Float>(x, 1.45, z)
    let tx = min(max(x, scene.x0 + 0.6), scene.x1 - 0.6), tz = min(max(z, scene.z0 + 0.8), scene.z1 - 0.8)
    poses.append(lookAt(eye: eye, target: SIMD3<Float>(tx * 0.5, -1.15, tz * 0.7 + (-3) * 0.3)))
}
for z in stride(from: Float(-5.4), through: -0.6, by: 0.4) {
    for x in [Float(-0.8), 0.8] {
        let eye = SIMD3<Float>(x, -1.15 + 1.40, z)
        poses.append(lookAt(eye: eye, target: SIMD3<Float>(x * 1.6, -1.15, z - 0.6)))
        poses.append(lookAt(eye: eye, target: SIMD3<Float>(x * 1.9, -0.6, z + 0.4)))
    }
}

// MARK: - Intégration
func runScan(cell: Float) -> (VoxelGrid, Double) {
    let grid = VoxelGrid(params: GridParams(cellSize: cell, layerHeight: 0.02))
    let settings = IntegrationSettings()
    var integrateTime = 0.0
    for (n, T) in poses.enumerated() {
        let f = render(T, time: Double(n) / 10)
        let t0 = Date()
        DepthIntegrator.integrate(f, into: grid, settings: settings)
        integrateTime += Date().timeIntervalSince(t0)
    }
    return (grid, integrateTime / Double(poses.count))
}

func percentile(_ v: [Float], _ p: Float) -> Float {
    guard !v.isEmpty else { return .nan }
    let s = v.sorted(); return s[Int(Float(s.count - 1) * p)]
}

var failures = 0
func check(_ cond: Bool, _ msg: String) {
    print((cond ? "  OK   " : "  ÉCHEC ") + msg)
    if !cond { failures += 1 }
}

let outDir = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : NSTemporaryDirectory() + "lidarplan-test"
print("Poses simulées : \(poses.count)")

for cell in [Float(0.10), 0.05] {
    print("\n=== Maille \(Int(cell * 100)) cm ===")
    let (grid, avg) = runScan(cell: cell)
    let snap = grid.snapshot()
    print(String(format: "  points %d · cases %d · colonnes %d · %.2f ms/image (12k px)",
                 grid.pointCount, grid.voxelCount, grid.columnCount, avg * 1000))

    // Erreur sur le fond (loin des parois et des bords de la bosse).
    var errFloor: [Float] = [], errGround: [Float] = []
    for c in snap.columns where !c.isWall && c.floorCount >= 20 {
        let margin: Float = 0.15
        let insideCore = c.x > scene.x0 + margin && c.x < scene.x1 - margin && c.z > scene.z0 + margin && c.z < scene.z1 - margin
        let inExpanded = c.x > scene.bx0 - margin && c.x < scene.bx1 + margin && c.z > scene.bz0 - margin && c.z < scene.bz1 + margin
        let inShrunk = c.x > scene.bx0 + margin && c.x < scene.bx1 - margin && c.z > scene.bz0 + margin && c.z < scene.bz1 - margin
        let nearBumpEdge = inExpanded && !inShrunk
        let outside = !scene.inTrou(c.x, c.z) && (c.x < scene.x0 - margin || c.x > scene.x1 + margin || c.z < scene.z0 - margin || c.z > scene.z1 + margin)
        if insideCore && !nearBumpEdge { errFloor.append(abs(c.floorY - scene.bottom(c.x, c.z))) }
        if outside { errGround.append(abs(c.floorY)) }
    }
    print(String(format: "  fond : %d cases, erreur médiane %.1f mm, p95 %.1f mm, max %.1f mm",
                 errFloor.count, percentile(errFloor, 0.5) * 1000, percentile(errFloor, 0.95) * 1000, (errFloor.max() ?? .nan) * 1000))
    print(String(format: "  terrain : %d cases, erreur médiane %.1f mm, p95 %.1f mm",
                 errGround.count, percentile(errGround, 0.5) * 1000, percentile(errGround, 0.95) * 1000))
    check(errFloor.count > 500, "fond couvert (\(errFloor.count) cases)")
    check(percentile(errFloor, 0.95) < 0.010, "fond : 95 % des cases à moins de 1 cm")
    check(percentile(errGround, 0.95) < 0.010, "terrain : 95 % des cases à moins de 1 cm")

    // Dimensions du trou : cases dont le sol est sous -0,60 m (murs compris).
    let trou = snap.columns.filter { $0.floorY < -0.6 }
    let xs = trou.map { Float($0.i) * cell }, zs = trou.map { Float($0.k) * cell }
    let lenX = (xs.max()! - xs.min()!) + cell, lenZ = (zs.max()! - zs.min()!) + cell
    print(String(format: "  emprise des cases du trou : %.2f × %.2f m (quantifiée à la maille)", lenX, lenZ))
    // Mesure fine : distance entre faces de parois opposées (barycentre réel des points de mur).
    // Comme dans la visionneuse : chaque paroi = médiane des faces de mur de ce côté (coins exclus).
    let tw = trou.filter { $0.isWall }
    func med(_ v: [Float]) -> Float { percentile(v, 0.5) }
    let right = med(tw.filter { $0.wallX > 1.2 && $0.wallZ > -5.7 && $0.wallZ < -0.3 }.map { $0.wallX })
    let left = med(tw.filter { $0.wallX < -1.2 && $0.wallZ > -5.7 && $0.wallZ < -0.3 }.map { $0.wallX })
    let front = med(tw.filter { $0.wallZ > -0.4 && abs($0.wallX) < 1.35 }.map { $0.wallZ })
    let back = med(tw.filter { $0.wallZ < -5.6 && abs($0.wallX) < 1.35 }.map { $0.wallZ })
    let fineX = right - left, fineZ = front - back
    print(String(format: "  trou mesuré entre parois : %.3f × %.3f m (réel 3,300 × 6,000)", fineX, fineZ))
    check(abs(fineX - 3.30) < 0.03 && abs(fineZ - 6.00) < 0.03, "dimensions du trou à 3 cm près")

    // Murs détectés sur le pourtour du trou.
    let walls = snap.columns.filter { $0.isWall }
    let wallsOnEdge = walls.filter { c in
        let d = min(abs(c.x - scene.x0), abs(c.x - scene.x1), abs(c.z - scene.z0), abs(c.z - scene.z1))
        return d < 0.2
    }
    print("  colonnes « mur » : \(walls.count) dont \(wallsOnEdge.count) sur les parois")
    check(walls.count > 50 && Float(wallsOnEdge.count) / Float(walls.count) > 0.9, "parois détectées comme murs")

    // Gravier : remplir jusqu'à -1,05 m.
    let target: Float = -1.05
    var fill: Double = 0, dig: Double = 0
    for c in trou { let d = Double(target - c.floorY) * Double(cell * cell); if d > 0 { fill += d } else { dig -= d } }
    var trueFill: Double = 0, trueDig: Double = 0
    let step: Float = 0.01
    var x = scene.x0 + step / 2
    while x < scene.x1 { var z = scene.z0 + step / 2
        while z < scene.z1 { let d = Double(target - scene.bottom(x, z)) * Double(step * step); if d > 0 { trueFill += d } else { trueDig -= d }; z += step }
        x += step }
    print(String(format: "  gravier à apporter : %.3f m³ (vrai %.3f) · à creuser : %.3f m³ (vrai %.3f)", fill, trueFill, dig, trueDig))
    check(abs(fill - trueFill) / trueFill < 0.08, "volume de gravier à 8 % près")

    // Export complet.
    let folder = URL(fileURLWithPath: outDir).appendingPathComponent("maille-\(Int(cell * 100))cm")
    let meta = ScanMeta(id: UUID(), name: "Fouille simulée \(Int(cell * 100)) cm", createdAt: Date(), durationSeconds: Double(poses.count) / 10,
                        grid: grid.params, integration: IntegrationSettings(), pointCount: grid.pointCount,
                        voxelCount: grid.voxelCount, columnCount: grid.columnCount, floorArea: snap.floorArea,
                        footprintLength: snap.footprintLength, footprintWidth: snap.footprintWidth, referenceY: 0,
                        floorMin: snap.floorMin, floorMax: snap.floorMax, floorLow: snap.floorLow, floorHigh: snap.floorHigh,
                        hasMesh: false, device: "simulateur", appVersion: "tests")
    let traj = poses.enumerated().map { n, T in SIMD4<Float>(T.columns.3.x, T.columns.3.y, T.columns.3.z, Float(n) / 10) }
    do {
        try ScanExporter.write(meta: meta, grid: grid, snapshot: snap, trajectory: traj, mesh: nil, to: folder)
        let data = try Data(contentsOf: folder.appendingPathComponent("scan.json"))
        let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        let vox = (obj?["voxels"] as? [[Int]])?.count ?? -1
        let flo = (obj?["floor"] as? [[Int]])?.count ?? -1
        print(String(format: "  export : scan.json %.1f Mo, %d cases, %d colonnes", Double(data.count) / 1e6, vox, flo))
        check(vox > 0 && flo == snap.columns.count, "scan.json relisible et complet")
        let ply = try Data(contentsOf: folder.appendingPathComponent("points.ply"))
        check(ply.count > 1000, "points.ply écrit (\(ply.count / 1024) Ko)")
        check(FileManager.default.fileExists(atPath: folder.appendingPathComponent("preview.png").path), "preview.png écrit")
    } catch {
        check(false, "export : \(error)")
    }
}

// MARK: - Point visé et filtre de mouvement
do {
    print("\n=== Visée et mouvement ===")
    let T = lookAt(eye: SIMD3<Float>(0, -1.15 + 1.4, -3), target: SIMD3<Float>(0, -1.15, -3.5))
    let f = render(T, time: 0)
    if let p = DepthIntegrator.centerPoint(f) {
        let err = abs(p.y - scene.bottom(p.x, p.z))
        print(String(format: "  point visé (%.3f, %.3f, %.3f), écart au fond %.1f mm", p.x, p.y, p.z, err * 1000))
        check(err < 0.01, "point visé sur le fond à moins de 1 cm")
    } else { check(false, "point visé introuvable") }
    var gate = MotionGate()
    let a = lookAt(eye: SIMD3<Float>(0, 1.4, 0), target: SIMD3<Float>(0, 0, -1))
    let b = lookAt(eye: SIMD3<Float>(0.01, 1.4, 0), target: SIMD3<Float>(0.05, 0, -1))
    let c = lookAt(eye: SIMD3<Float>(0.01, 1.4, 0), target: SIMD3<Float>(1.5, 0, -1))
    _ = gate.accept(transform: a, time: 0)
    check(gate.accept(transform: b, time: 0.1), "mouvement lent accepté")
    check(!gate.accept(transform: c, time: 0.15), "rotation brusque rejetée")
}

// MARK: - Coût du rafraîchissement sur une très grande zone (objection de relecture)
do {
    print("\n=== Grande zone : 30 × 30 m en maille 5 cm ===")
    let big = VoxelGrid(params: GridParams(cellSize: 0.05, layerHeight: 0.02))
    var r2 = Rng(s: 7)
    for _ in 0..<2_500_000 {
        let x = r2.next() * 30, z = r2.next() * 30
        big.add(SIMD3<Float>(x, 0.02 * sin(x) + r2.gauss() * 0.004, z))
    }
    let t0 = Date()
    let snap = big.snapshot()
    let t1 = Date()
    let range = HeightColormap.range(for: snap)
    _ = PlanRenderer.image(from: snap, low: range.low, high: range.high)
    let t2 = Date()
    print(String(format: "  %d colonnes · snapshot %.0f ms · image %.0f ms", snap.columns.count,
                 t1.timeIntervalSince(t0) * 1000, t2.timeIntervalSince(t1) * 1000))
    check(t2.timeIntervalSince(t0) < 0.4, "rafraîchissement < 400 ms sur Mac (l'app espace ses rafraîchissements au-delà)")
}

// MARK: - Piquets (0.4)
do {
    print("\n=== Piquets ===")
    var obs: [StakeObservation] = []
    check(Stakes.nextName(obs) == "A", "premier piquet = A")
    obs.append(StakeObservation(name: "A", point: SIMD3(1, 0.001, -2), spread: 0.003, t: 2))
    obs.append(StakeObservation(name: "B", point: SIMD3(7, -0.002, -2), spread: nil, t: 40))
    check(Stakes.nextName(obs) == "C", "lettre suivante = C")
    obs.append(StakeObservation(name: "A", point: SIMD3(1.004, 0.013, -2.003), spread: 0.004, t: 180))
    let sums = Stakes.summary(obs)
    check(sums.map(\.name) == ["A", "B"] && sums[0].count == 2 && sums[1].count == 1, "résumé : A (2 visées), B (1)")
    check(abs(sums[0].driftY - 0.012) < 1e-4, "A revu : dérive verticale 12 mm")
    var zc = ZeroCapture()
    if case .hint(let h) = zc.add(nil, camera: .zero) { check(h.contains("ton point 0"), "consigne du 0 inchangée") }
    zc.target = "la tête du piquet B"
    if case .hint(let h) = zc.add(nil, camera: .zero) { check(h.contains("piquet B"), "consigne du piquet") }
    let g = VoxelGrid(params: GridParams(cellSize: 0.05, layerHeight: 0.02))
    for _ in 0..<4 { g.add(SIMD3<Float>(0.01, 0, 0.01)) }
    let data = ScanExporter.scanJSON(metaData: Data("{}".utf8), grid: g, snapshot: g.snapshot(), trajectory: [], stakes: obs)
    let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
    check((json["version"] as? Int) == 3, "scan.json version 3")
    let rows = json["stakes"] as? [[Any]] ?? []
    check(rows.count == 3 && (rows.first?.first as? String) == "A" && rows[1][4] is NSNull,
          "3 visées exportées (visée forcée → dispersion null)")
    check(rows.count == 3 && (rows[2][2] as? Int) == 13, "hauteur exportée en mm entiers")
    var m = ScanMeta(id: UUID(), name: "t", createdAt: Date(), durationSeconds: 1, grid: g.params,
                     integration: IntegrationSettings(), pointCount: 1, voxelCount: 1, columnCount: 1, floorArea: 0,
                     footprintLength: 0, footprintWidth: 0, referenceY: nil, floorMin: 0, floorMax: 0,
                     floorLow: 0, floorHigh: 0, hasMesh: false, device: "t", appVersion: "t")
    m.stakes = obs + [StakeObservation(name: "Z", point: SIMD3(.nan, 0, 0), spread: nil, t: 1)]
    let clean = m.sanitized()
    check(clean.stakes?.count == 3 && clean.stakeCount == 2, "meta : visée invalide écartée, 2 piquets")
}

print(failures == 0 ? "\nTOUS LES TESTS PASSENT" : "\n\(failures) ÉCHEC(S)")
exit(failures == 0 ? 0 : 1)
