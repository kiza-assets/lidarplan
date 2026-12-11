// Banc d'essai « grande pièce » : 10 × 8 m (80 m²), murs de 2,5 m, une porte, une fenêtre,
// et la fouille de 6,00 × 3,30 × 1,15 m au milieu. Maille 5 cm (le cas le plus lourd).
// Simule le parcours réel (2 tours + passage dans le trou + retour au point 0) à 20 images/s,
// et mesure ce que coûte chaque étape de l'app, comme sur l'iPhone.
//
// swiftc -O LidarPlan/Core/*.swift Bench/main.swift -o /tmp/lidarplan-bench && /tmp/lidarplan-bench [dossier_sortie]
import Foundation
import simd

struct Room {
    let rx0: Float = -5, rx1: Float = 5, rz0: Float = -8, rz1: Float = 0, wallH: Float = 2.5
    // Fouille : x ∈ [-3 ; 3], z ∈ [-5,65 ; -2,35], fond ≈ -1,15 (pente 2 cm sur la longueur).
    let hx0: Float = -3, hx1: Float = 3, hz0: Float = -5.65, hz1: Float = -2.35
    func inHole(_ x: Float, _ z: Float) -> Bool { x >= hx0 && x <= hx1 && z >= hz0 && z <= hz1 }
    func inRoom(_ x: Float, _ z: Float) -> Bool { x >= rx0 && x <= rx1 && z >= rz0 && z <= rz1 }
    func bottom(_ x: Float) -> Float { -1.15 + 0.02 * (x - hx0) / (hx1 - hx0) }
    // Porte dans le mur z = 0 : x ∈ [2,0 ; 2,9], jusqu'à 2,05 m. Fenêtre dans le mur x = 5 : z ∈ [-5 ; -3,5], y ∈ [0,9 ; 2,1].
    func inDoor(_ x: Float, _ y: Float) -> Bool { x >= 2.0 && x <= 2.9 && y < 2.05 }
    func inWindow(_ z: Float, _ y: Float) -> Bool { z >= -5 && z <= -3.5 && y >= 0.9 && y <= 2.1 }

    func hit(o: SIMD3<Float>, w: SIMD3<Float>) -> Float? {
        var best = Float.infinity
        @inline(__always) func consider(_ t: Float, _ ok: Bool) { if ok && t > 0.01 && t < best { best = t } }
        if abs(w.y) > 1e-6 {
            let t = -o.y / w.y
            let p = o + t * w
            consider(t, inRoom(p.x, p.z) && !inHole(p.x, p.z))
        }
        // Fond : y = -1,15 + 0,02·(x - hx0)/6 → plan.
        let sx: Float = 0.02 / (hx1 - hx0)
        let den = w.y - sx * w.x
        if abs(den) > 1e-6 {
            let t = (-1.15 + sx * (o.x - hx0) - o.y) / den
            let p = o + t * w
            consider(t, inHole(p.x, p.z))
        }
        // Parois de la fouille.
        for (axisX, c) in [(true, hx0), (true, hx1), (false, hz0), (false, hz1)] {
            let dw = axisX ? w.x : w.z, oc = axisX ? o.x : o.z
            guard abs(dw) > 1e-6 else { continue }
            let t = (c - oc) / dw
            let p = o + t * w
            let ok = axisX ? (p.z >= hz0 && p.z <= hz1) : (p.x >= hx0 && p.x <= hx1)
            consider(t, ok && p.y <= 0 && p.y >= bottom(min(max(p.x, hx0), hx1)))
        }
        // Murs de la pièce.
        for (axisX, c) in [(true, rx0), (true, rx1), (false, rz0), (false, rz1)] {
            let dw = axisX ? w.x : w.z, oc = axisX ? o.x : o.z
            guard abs(dw) > 1e-6 else { continue }
            let t = (c - oc) / dw
            let p = o + t * w
            guard p.y >= 0 && p.y <= wallH else { continue }
            let along = axisX ? p.z : p.x
            var ok = axisX ? (along >= rz0 && along <= rz1) : (along >= rx0 && along <= rx1)
            if !axisX && c == rz1 && inDoor(p.x, p.y) { ok = false }
            if axisX && c == rx1 && inWindow(p.z, p.y) { ok = false }
            consider(t, ok)
        }
        return best.isFinite ? best : nil
    }
}

func lookAt(eye: SIMD3<Float>, target: SIMD3<Float>) -> simd_float4x4 {
    let back = simd_normalize(eye - target)
    let right = simd_normalize(simd_cross(SIMD3<Float>(0, 1, 0), back))
    let up = simd_cross(back, right)
    return simd_float4x4(SIMD4<Float>(right, 0), SIMD4<Float>(up, 0), SIMD4<Float>(back, 0), SIMD4<Float>(eye, 1))
}

struct Rng {
    var s: UInt64
    mutating func next() -> Float { s = s &* 6364136223846793005 &+ 1442695040888963407; return Float(s >> 40) / Float(1 << 24) }
    mutating func gauss() -> Float { let u = max(1e-7, next()), v = next(); return sqrt(-2 * log(u)) * cos(2 * .pi * v) }
}

let room = Room()
var rng = Rng(s: 2026)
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
            let w = R * SIMD3<Float>((u - K[2][0]) / K[0][0], -(v - K[2][1]) / K[1][1], -1)
            guard let t = room.hit(o: o, w: w) else { continue }
            let idx = py * W + px
            depth[idx] = t + rng.gauss() * (0.004 + 0.003 * t)
            conf[idx] = rng.next() < 0.03 ? 0 : (t < 4 ? 2 : 1)
        }
    }
    return DepthFrame(width: W, height: H, depth: depth, confidence: conf, intrinsics: K,
                      imageWidth: imageW, imageHeight: imageH, cameraTransform: T, timestamp: time)
}

// MARK: - Parcours (marche à 0,25 m/s, 20 images/s → 1,25 cm entre deux images)
let stepLen: Float = 0.0125
var poses: [simd_float4x4] = []
func walk(_ corners: [(Float, Float)], _ view: (Float, Float, Float) -> simd_float4x4) {
    var s: Float = 0
    for n in 0..<(corners.count - 1) {
        let (ax, az) = corners[n], (bx, bz) = corners[n + 1]
        let len = hypot(bx - ax, bz - az)
        let steps = Int(len / stepLen)
        for i in 0..<steps {
            let f = Float(i) / Float(steps)
            poses.append(view(ax + (bx - ax) * f, az + (bz - az) * f, s))
            s += stepLen
        }
    }
}
let ring: [(Float, Float)] = [(2.45, -1), (4, -1), (4, -7), (-4, -7), (-4, -1), (2.45, -1)]
// Tour 1 : regard vers le mur le plus proche, balayage vertical de 0,1 à 2,0 m toutes les 1,5 m de marche.
walk(ring) { x, z, s in
    let dists = [(x - room.rx0, SIMD3<Float>(room.rx0, 0, z)), (room.rx1 - x, SIMD3<Float>(room.rx1, 0, z)),
                 (z - room.rz0, SIMD3<Float>(x, 0, room.rz0)), (room.rz1 - z, SIMD3<Float>(x, 0, room.rz1))]
    var target = dists.min { $0.0 < $1.0 }!.1
    target.y = 1.05 + 0.95 * sin(s / 1.5 * 2 * .pi)
    return lookAt(eye: SIMD3<Float>(x, 1.4, z), target: target)
}
// Tour 2 : regard vers la fouille (fond et parois).
walk(ring) { x, z, s in
    let tx = min(max(x, room.hx0 + 0.5), room.hx1 - 0.5) * 0.8
    let tz = min(max(z, room.hz0 + 0.5), room.hz1 - 0.5)
    let wob = 0.4 * sin(s / 2 * 2 * .pi)
    return lookAt(eye: SIMD3<Float>(x, 1.4, z), target: SIMD3<Float>(tx + wob, -1.15, tz * 0.6 + (-4) * 0.4))
}
// Dans la fouille : un aller-retour au milieu, regard alterné vers le fond et les parois.
walk([(-2.6, -4), (2.6, -4), (-2.6, -4.01)]) { x, z, s in
    let side: Float = sin(s / 1.2 * 2 * .pi) > 0 ? 1 : -1
    return lookAt(eye: SIMD3<Float>(x, -1.15 + 1.4, z),
                  target: SIMD3<Float>(x + 0.8, -0.8 + 0.3 * side, z + 1.3 * side))
}
// Retour au point 0 (seuil de la porte, au sol) et visée finale.
let zeroPoint = SIMD3<Float>(2.45, 0, -0.5 - 0.3)
for _ in 0..<20 { poses.append(lookAt(eye: SIMD3<Float>(2.45, 0.45, -1.1), target: zeroPoint)) }

// MARK: - Mesures
func footprintMB() -> Double {
    var info = task_vm_info_data_t()
    var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
    let kr = withUnsafeMutablePointer(to: &info) {
        $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
    }
    return kr == KERN_SUCCESS ? Double(info.phys_footprint) / 1e6 : -1
}
func pct(_ v: [Double], _ p: Double) -> Double { let s = v.sorted(); return s.isEmpty ? .nan : s[Int(Double(s.count - 1) * p)] }
func pctF(_ v: [Float], _ p: Float) -> Float { let s = v.sorted(); return s.isEmpty ? .nan : s[Int(Float(s.count - 1) * p)] }
var failures = 0
func check(_ c: Bool, _ msg: String) { print((c ? "  OK   " : "  ÉCHEC ") + msg); if !c { failures += 1 } }

let cell: Float = CommandLine.arguments.count > 2 ? Float(CommandLine.arguments[2])! : 0.05
let mem0 = footprintMB()
print(String(format: "Parcours : %d images (%.1f min à 20 images/s), maille %.0f cm", poses.count, Double(poses.count) / 20 / 60, cell * 100))

// MARK: - Prise du 0 au départ (même logique que l'app)
var zc = ZeroCapture()
var zeroStep: ZeroCapture.Step = .hint("")
var zeroFrames = 0
let zeroEye = SIMD3<Float>(2.45, 0.45, -1.1)
while zeroFrames < 60 {
    // Main qui tremble : ±0,3° autour de la visée.
    let jitter = SIMD3<Float>(rng.gauss(), 0, rng.gauss()) * 0.002
    let f = render(lookAt(eye: zeroEye, target: zeroPoint + jitter), time: Double(zeroFrames) / 15)
    zeroStep = zc.add(DepthIntegrator.centerPoint(f), camera: zeroEye)
    zeroFrames += 1
    if case .captured = zeroStep { break }
}
var reference: Float = .nan
if case .captured(let p, let spread) = zeroStep {
    reference = p.y
    print(String(format: "  0 pris en %d mesures (%.1f s) : y = %+.1f mm (vrai 0), dispersion %.1f mm", zeroFrames,
                 Double(zeroFrames) / 15, p.y * 1000, spread * 1000))
    check(abs(p.y) < 0.004, "point 0 pris à moins de 4 mm")
} else {
    check(false, "point 0 non pris après 60 mesures")
}

// MARK: - Scan
let grid = VoxelGrid(params: GridParams(cellSize: cell, layerHeight: 0.02))
let settings = IntegrationSettings()
let planner = CarpetPlanner()
var integ: [Double] = [], snapT: [Double] = [], imgT: [Double] = [], carpetT: [Double] = [], carpetTiles: [Int] = []
var renderTime = 0.0
var lastSnap: GridSnapshot?
var traj: [SIMD4<Float>] = []
for (n, T) in poses.enumerated() {
    let r0 = Date()
    let f = render(T, time: Double(n) / 20)
    renderTime += Date().timeIntervalSince(r0)
    let t0 = Date()
    DepthIntegrator.integrate(f, into: grid, settings: settings)
    integ.append(Date().timeIntervalSince(t0) * 1000)
    if n % 4 == 0 { traj.append(SIMD4(T.columns.3.x, T.columns.3.y, T.columns.3.z, Float(n) / 20)) }
    // Rafraîchissement de la carte toutes les 0,5 s, du tapis toutes les 1,5 s (comme l'app).
    if n % 10 == 9 {
        let a = Date()
        let snap = grid.snapshot()
        planner.noteChanged(grid.lastChangedKeys, cellSize: cell)
        let b = Date()
        let range = HeightColormap.range(for: snap)
        _ = PlanRenderer.image(from: snap, low: range.low, high: range.high)
        let c = Date()
        snapT.append(b.timeIntervalSince(a) * 1000); imgT.append(c.timeIntervalSince(b) * 1000)
        if n % 30 == 29 {
            let built = planner.plan(snapshot: snap, low: range.low, high: range.high)
            carpetT.append(Date().timeIntervalSince(c) * 1000)
            carpetTiles.append(built.values.reduce(0) { $0 + $1.tileCount })
        }
        lastSnap = snap
    }
}
let snap = grid.snapshot()
let mem1 = footprintMB()

// Analyse complète (ancienne méthode) pour comparer, et contrôle : l'incrémental donne exactement la même chose.
let fa = Date()
var full: [Int64: ColumnInfo] = [:]
for (key, col) in grid.columns { if let info = grid.analyze(key: key, column: col) { full[key] = info } }
let fullMs = Date().timeIntervalSince(fa) * 1000
var mismatches = 0
for c in snap.columns {
    guard let g = full[VoxelGrid.key(c.i, c.k)] else { mismatches += 1; continue }
    if g.floorY != c.floorY || g.isWall != c.isWall || g.wallX != c.wallX || g.topY != c.topY { mismatches += 1 }
}
mismatches += abs(full.count - snap.columns.count)

let last = max(1, snapT.count * 2 / 3)
print(String(format: "  grille : %d colonnes (%d murs), %d cases, %.1f M points · mémoire +%.0f Mo",
             snap.columns.count, snap.wallColumnCount, grid.voxelCount, Double(grid.pointCount) / 1e6, mem1 - mem0))
print(String(format: "  intégration : %.2f ms/image en moyenne, p95 %.2f ms, max %.2f ms (budget 50 ms à 20 images/s)",
             integ.reduce(0, +) / Double(integ.count), pct(integ, 0.95), integ.max() ?? 0))
print(String(format: "  photo incrémentale (dernier tiers du scan) : moyenne %.1f ms, max %.1f ms · analyse complète : %.1f ms",
             Array(snapT[last...]).reduce(0, +) / Double(snapT.count - last), Array(snapT[last...]).max() ?? 0, fullMs))
print(String(format: "  mini-carte : %.1f ms en moyenne, max %.1f ms", imgT.reduce(0, +) / Double(imgT.count), imgT.max() ?? 0))
print(String(format: "  tapis AR : %.1f ms en moyenne, max %.1f ms ; tuiles régénérées : moyenne %.0f, max %d (tapis complet : %d)",
             carpetT.reduce(0, +) / Double(max(1, carpetT.count)), carpetT.max() ?? 0,
             Double(carpetTiles.reduce(0, +)) / Double(max(1, carpetTiles.count)), carpetTiles.max() ?? 0,
             snap.floorColumnCount))
check(mismatches == 0, "photo incrémentale identique à l'analyse complète (\(mismatches) écart)")
check(pct(integ, 0.95) < 10, "intégration < 10 ms/image (p95) sur Mac")
check((Array(snapT[last...]).max() ?? 0) < 40, "photo incrémentale < 40 ms sur Mac")
check((mem1 - mem0) < 400, "mémoire de la grille < 400 Mo")

// MARK: - Justesse
var floorErr: [Float] = [], holeErr: [Float] = []
for c in snap.columns where !c.isWall && c.floorCount >= 10 {
    let m: Float = 0.2
    let nearHole = c.x > room.hx0 - m && c.x < room.hx1 + m && c.z > room.hz0 - m && c.z < room.hz1 + m
    let insideHole = c.x > room.hx0 + m && c.x < room.hx1 - m && c.z > room.hz0 + m && c.z < room.hz1 - m
    let nearWall = c.x < room.rx0 + m || c.x > room.rx1 - m || c.z < room.rz0 + m || c.z > room.rz1 - m
    if !nearHole && !nearWall && room.inRoom(c.x, c.z) { floorErr.append(abs(c.floorY - 0)) }
    if insideHole { holeErr.append(abs(c.floorY - room.bottom(c.x))) }
}
let walls = snap.columns.filter { $0.isWall }
func med(_ v: [Float]) -> Float { pctF(v, 0.5) }
let wl = med(walls.filter { $0.wallX < room.rx0 + 0.3 && $0.wallZ > -7.5 && $0.wallZ < -0.5 }.map { $0.wallX })
let wr = med(walls.filter { $0.wallX > room.rx1 - 0.3 && $0.wallZ > -7.5 && $0.wallZ < -0.5 }.map { $0.wallX })
let wb = med(walls.filter { $0.wallZ < room.rz0 + 0.3 && $0.wallX > -4.5 && $0.wallX < 4.5 }.map { $0.wallZ })
let wf = med(walls.filter { $0.wallZ > room.rz1 - 0.3 && $0.wallX > -4.5 && $0.wallX < 4.5 }.map { $0.wallZ })
let hl = med(walls.filter { abs($0.wallX - room.hx0) < 0.3 && $0.wallZ > -5.4 && $0.wallZ < -2.6 }.map { $0.wallX })
let hr = med(walls.filter { abs($0.wallX - room.hx1) < 0.3 && $0.wallZ > -5.4 && $0.wallZ < -2.6 }.map { $0.wallX })
let hb = med(walls.filter { abs($0.wallZ - room.hz0) < 0.3 && abs($0.wallX) < 2.7 }.map { $0.wallZ })
let hf = med(walls.filter { abs($0.wallZ - room.hz1) < 0.3 && abs($0.wallX) < 2.7 }.map { $0.wallZ })
let floorCover = Float(floorErr.count) * cell * cell
print(String(format: "  sol de la pièce : %.1f m² mesurés, erreur p95 %.1f mm · fond de fouille : erreur p95 %.1f mm",
             floorCover, pctF(floorErr, 0.95) * 1000, pctF(holeErr, 0.95) * 1000))
print(String(format: "  pièce entre murs : %.3f × %.3f m (vrai 10,000 × 8,000) · fouille : %.3f × %.3f m (vrai 6,000 × 3,300)",
             wr - wl, wf - wb, hr - hl, hf - hb))
check(pctF(floorErr, 0.95) < 0.01 && pctF(holeErr, 0.95) < 0.01, "sols à moins de 1 cm (p95)")
check(abs(wr - wl - 10) < 0.03 && abs(wf - wb - 8) < 0.03, "pièce à 3 cm près")
check(abs(hr - hl - 6) < 0.03 && abs(hf - hb - 3.3) < 0.03, "fouille à 3 cm près")

// MARK: - Enregistrement
let outDir = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : NSTemporaryDirectory() + "lidarplan-bench"
let folder = URL(fileURLWithPath: outDir).appendingPathComponent("piece-80m2-\(Int(cell * 100))cm")
var meta = ScanMeta(id: UUID(), name: "Pièce 80 m² simulée \(Int(cell * 100)) cm", createdAt: Date(),
                    durationSeconds: Double(poses.count) / 20, grid: grid.params, integration: settings,
                    pointCount: grid.pointCount, voxelCount: grid.voxelCount, columnCount: grid.columnCount,
                    floorArea: snap.floorArea, footprintLength: snap.footprintLength, footprintWidth: snap.footprintWidth,
                    referenceY: reference.isFinite ? reference : nil, floorMin: snap.floorMin, floorMax: snap.floorMax,
                    floorLow: snap.floorLow, floorHigh: snap.floorHigh, hasMesh: false, device: "banc d'essai", appVersion: "bench")
meta.referencePoint = [zeroPoint.x, reference, zeroPoint.z]
meta.referenceMode = "depart"
let e0 = Date()
do {
    try? FileManager.default.removeItem(at: folder)
    try ScanExporter.write(meta: meta, grid: grid, snapshot: snap, trajectory: traj, mesh: nil, to: folder)
    let ms = Date().timeIntervalSince(e0) * 1000
    let files = try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()
    let sizes = try files.map { f -> String in
        let a = try FileManager.default.attributesOfItem(atPath: folder.appendingPathComponent(f).path)
        return String(format: "%@ %.1f Mo", f, Double((a[.size] as? NSNumber)?.intValue ?? 0) / 1e6)
    }
    print(String(format: "  enregistrement : %.0f ms · ", ms) + sizes.joined(separator: " · "))
    check(ms < 10_000, "enregistrement < 10 s sur Mac")
} catch {
    check(false, "enregistrement : \(error)")
}
print(String(format: "  (rendu des images simulées : %.0f s, hors app)", renderTime))
print(failures == 0 ? "\nBANC 80 m² : TOUT PASSE" : "\nBANC 80 m² : \(failures) ÉCHEC(S)")
exit(failures == 0 ? 0 : 1)
