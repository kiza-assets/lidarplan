// Banc d'essai « grande pièce » : 10 × 8 m (80 m²), murs de 2,5 m, une porte, une fenêtre,
// et la fouille de 6,00 × 3,30 × 1,15 m au milieu. Maille 5 cm (le cas le plus lourd).
// Simule le parcours réel (2 tours + passage dans le trou + retour au point 0) à 20 images/s,
// et mesure ce que coûte chaque étape de l'app, comme sur l'iPhone.
//
// swiftc -O LidarPlan/Core/*.swift Bench/main.swift -o /tmp/lidarplan-bench
// /tmp/lidarplan-bench [dossier_sortie] [maille_sol] [maille_murs]
// Scénarios (variables d'environnement, cumulables) :
//   BENCH_TALUS=20   parois de la fouille en talus (degrés depuis la verticale, le trou se resserre vers le fond)
//   BENCH_RUGO=0.03  parois en terre rugueuse (amplitude en m, bosses douces de ~20-40 cm)
//   BENCH_DRIFT=0.03 dérive du suivi ARKit (m, croît linéairement jusqu'à la fin du scan)
//   BENCH_PIQUETS=1  4 piquets visés aux angles de la fouille (têtes au niveau du sol), A revu à la fin,
//                    et plan.json à côté de scan.json (distances au ruban simulées à ±2 mm)
import Foundation
import simd

let env = ProcessInfo.processInfo.environment
let talusDeg = Float(env["BENCH_TALUS"] ?? "") ?? 0
let benchRugo = Float(env["BENCH_RUGO"] ?? "") ?? 0
let drift = Float(env["BENCH_DRIFT"] ?? "") ?? 0
let benchStakes = env["BENCH_PIQUETS"] == "1"
if let v = Float(env["BENCH_WALL_NY"] ?? "") { DepthIntegrator.wallNormalMaxY = v }
let scenario = (talusDeg > 0 ? "-talus\(Int(talusDeg))" : "") + (benchRugo > 0 ? "-rugo\(Int((benchRugo * 100).rounded()))cm" : "")
    + (drift > 0 ? "-derive\(Int((drift * 100).rounded()))cm" : "") + (benchStakes ? "-piquets" : "")

struct Room {
    let rx0: Float = -5, rx1: Float = 5, rz0: Float = -8, rz1: Float = 0, wallH: Float = 2.5
    /// Pente des parois : décalage horizontal par mètre de profondeur (tan de l'angle depuis la verticale).
    let k: Float = tan(talusDeg * .pi / 180)
    let rugo: Float = benchRugo
    // Fouille : x ∈ [-3 ; 3], z ∈ [-5,65 ; -2,35], fond ≈ -1,15 (pente 2 cm sur la longueur).
    let hx0: Float = -3, hx1: Float = 3, hz0: Float = -5.65, hz1: Float = -2.35
    func inHole(_ x: Float, _ z: Float) -> Bool { x >= hx0 && x <= hx1 && z >= hz0 && z <= hz1 }
    /// Contour du trou à la profondeur `depth` (> 0) : resserré par le talus.
    func inHole(_ x: Float, _ z: Float, depth: Float) -> Bool {
        let e = k * depth
        return x >= hx0 + e && x <= hx1 - e && z >= hz0 + e && z <= hz1 - e
    }
    /// Bosses de la terre (m), le long de la paroi et en hauteur ; moyenne nulle.
    func bump(_ along: Float, _ y: Float) -> Float {
        rugo == 0 ? 0 : rugo * sin(along * 9.1 + y * 3.7) * sin(y * 11.3 - along * 4.3)
    }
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
            consider(t, inHole(p.x, p.z, depth: -p.y))
        }
        // Parois de la fouille : coord + s·k·y = c (s = +1 côté bas, -1 côté haut : le talus resserre le trou).
        for (axisX, c, s) in [(true, hx0, Float(1)), (true, hx1, -1), (false, hz0, 1), (false, hz1, -1)] {
            let dw = (axisX ? w.x : w.z) + s * k * w.y, oc = (axisX ? o.x : o.z) + s * k * o.y
            guard abs(dw) > 1e-6 else { continue }
            var t = (c - oc) / dw
            var p = o + t * w
            if rugo > 0 {
                // Une itération suffit : les bosses sont douces.
                t = (c - s * bump(axisX ? p.z : p.x, p.y) - oc) / dw
                p = o + t * w
            }
            let e = k * max(0, -p.y)
            let ok = axisX ? (p.z >= hz0 + e - 0.02 && p.z <= hz1 - e + 0.02) : (p.x >= hx0 + e - 0.02 && p.x <= hx1 - e + 0.02)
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

/// Pose vue par ARKit avec dérive : décalage qui croît linéairement (fraction `f` du scan) jusqu'à `drift`.
func drifted(_ T: simd_float4x4, _ f: Float) -> simd_float4x4 {
    guard drift > 0 else { return T }
    var D = T
    let dir = simd_normalize(SIMD3<Float>(0.8, 0.3, 0.5)) * drift * f
    D.columns.3 += SIMD4(dir, 0)
    return D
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
func peakMB() -> Double {
    var info = task_vm_info_data_t()
    var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
    let kr = withUnsafeMutablePointer(to: &info) {
        $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
    }
    return kr == KERN_SUCCESS ? Double(info.ledger_phys_footprint_peak) / 1e6 : -1
}
func pct(_ v: [Double], _ p: Double) -> Double { let s = v.sorted(); return s.isEmpty ? .nan : s[Int(Double(s.count - 1) * p)] }
func pctF(_ v: [Float], _ p: Float) -> Float { let s = v.sorted(); return s.isEmpty ? .nan : s[Int(Float(s.count - 1) * p)] }
var failures = 0
func check(_ c: Bool, _ msg: String) { print((c ? "  OK   " : "  ÉCHEC ") + msg); if !c { failures += 1 } }

let cell: Float = CommandLine.arguments.count > 2 ? Float(CommandLine.arguments[2])! : 0.05
let wallCell: Float = CommandLine.arguments.count > 3 ? Float(CommandLine.arguments[3])! : 0.02
let mem0 = footprintMB()
print(String(format: "Parcours : %d images (%.1f min à 20 images/s), maille %.0f cm, murs %.0f cm", poses.count,
             Double(poses.count) / 20 / 60, cell * 100, wallCell * 100))
if !scenario.isEmpty {
    print(String(format: "Scénario : talus %.0f° · rugosité ±%.0f cm · dérive %.1f cm", talusDeg, benchRugo * 100, drift * 100))
}
/// Contrôles qui supposent des parois verticales et une pose parfaite : informatifs seulement dans un scénario.
func strict(_ c: Bool, _ msg: String) {
    if scenario.isEmpty { check(c, msg) } else { print((c ? "  (ok)   " : "  (écart) ") + msg + " — informatif dans ce scénario") }
}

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
let wallGrid = WallGrid(cellSize: wallCell)
let settings = IntegrationSettings()
let planner = CarpetPlanner()
let wallPlanner = WallCarpetPlanner()
var wallCarpetT: [Double] = [], wallCarpetTiles: [Int] = [], wallAreaT: [Double] = []
var integNoWalls: [Double] = [], integSame: [Double] = []
let scratchGrid = VoxelGrid(params: GridParams(cellSize: cell, layerHeight: 0.02))
var integ: [Double] = [], snapT: [Double] = [], imgT: [Double] = [], carpetT: [Double] = [], carpetTiles: [Int] = []
var renderTime = 0.0
var lastSnap: GridSnapshot?
var traj: [SIMD4<Float>] = []
for (n, T) in poses.enumerated() { autoreleasepool {
    let r0 = Date()
    var f = render(T, time: Double(n) / 20)
    f.cameraTransform = drifted(T, Float(n) / Float(poses.count))
    renderTime += Date().timeIntervalSince(r0)
    let t0 = Date()
    DepthIntegrator.integrate(f, into: grid, walls: wallGrid, settings: settings)
    integ.append(Date().timeIntervalSince(t0) * 1000)
    if n % 8 == 0, env["BENCH_NOSCRATCH"] == nil {
        // Même image, sans la grille des murs, dans une grille jetable : coût de la 0.2.
        let t1 = Date()
        DepthIntegrator.integrate(f, into: scratchGrid, settings: settings)
        integNoWalls.append(Date().timeIntervalSince(t1) * 1000)
        integSame.append(integ.last!)
    }
    if n % 4 == 0 { traj.append(SIMD4(T.columns.3.x, T.columns.3.y, T.columns.3.z, Float(n) / 20)) }
    if env["BENCH_MEMTRACE"] != nil, n % 500 == 0 {
        print(String(format: "    mem %5d : %.0f Mo · voxels %d · murs %d cellules, %d tuiles", n, footprintMB() - mem0,
                     grid.voxelCount, wallGrid.cellCount, wallGrid.tileCount))
    }
    // Rafraîchissement de la carte toutes les 0,5 s, du tapis toutes les 1,5 s (comme l'app).
    if n % 10 == 9 {
        let a = Date()
        let snap = grid.snapshot()
        planner.noteChanged(grid.lastChangedKeys, cellSize: cell)
        wallPlanner.noteChanged(wallGrid.takeChangedTiles(), tileSize: wallGrid.tileSize)
        let b = Date()
        let range = HeightColormap.range(for: snap)
        _ = PlanRenderer.image(from: snap, low: range.low, high: range.high)
        let c = Date()
        snapT.append(b.timeIntervalSince(a) * 1000); imgT.append(c.timeIntervalSince(b) * 1000)
        if n % 30 == 29 {
            let built = planner.plan(snapshot: snap, low: range.low, high: range.high)
            carpetT.append(Date().timeIntervalSince(c) * 1000)
            carpetTiles.append(built.values.reduce(0) { $0 + $1.tileCount })
            let w0 = Date()
            let wb = wallPlanner.plan(walls: wallGrid)
            wallCarpetT.append(Date().timeIntervalSince(w0) * 1000)
            wallCarpetTiles.append(wb.values.reduce(0) { $0 + $1.tileCount })
        }
        if n % 40 == 39 {
            let a0 = Date()
            _ = wallGrid.capturedArea()
            wallAreaT.append(Date().timeIntervalSince(a0) * 1000)
        }
        lastSnap = snap
    }
} }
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
print(String(format: "  tapis des murs : %.1f ms en moyenne, max %.1f ms ; tuiles construites : moyenne %.0f, max %d · surface captée : %.1f ms (max %.1f)",
             wallCarpetT.reduce(0, +) / Double(max(1, wallCarpetT.count)), wallCarpetT.max() ?? 0,
             Double(wallCarpetTiles.reduce(0, +)) / Double(max(1, wallCarpetTiles.count)), wallCarpetTiles.max() ?? 0,
             wallAreaT.reduce(0, +) / Double(max(1, wallAreaT.count)), wallAreaT.max() ?? 0))
check(mismatches == 0, "photo incrémentale identique à l'analyse complète (\(mismatches) écart)")
check((wallCarpetT.max() ?? 0) < 60 && (wallAreaT.max() ?? 0) < 40, "tapis des murs < 60 ms et surface captée < 40 ms sur Mac")
check(pct(integ, 0.95) < 10, "intégration < 10 ms/image (p95) sur Mac")
check((Array(snapT[last...]).max() ?? 0) < 40, "photo incrémentale < 40 ms sur Mac")
check((mem1 - mem0) < 400, "mémoire de la grille < 400 Mo")
let overhead = integSame.reduce(0, +) / max(1e-9, integNoWalls.reduce(0, +)) - 1
print(String(format: "  surcoût de la grille des murs sur l'intégration : %+.0f %% (mêmes images, avec et sans)", overhead * 100))
check(overhead < 0.6, "surcoût des murs < 60 % du temps d'intégration")

// MARK: - Murs (grille fine)
struct TruePlane {
    let axisX: Bool; let c: Float; let a0: Float; let a1: Float; let y0: Float; let y1: Float; let inward: Float; let name: String
    var pit: Bool { y1 <= 0 }
    /// Coordonnée vraie de la paroi à la hauteur y (le talus la rapproche du centre du trou en descendant).
    func coord(_ y: Float) -> Float { pit ? c + inward * room.k * max(0, -y) : c }
}
let planes = [
    TruePlane(axisX: true, c: room.rx0, a0: room.rz0, a1: room.rz1, y0: 0, y1: room.wallH, inward: 1, name: "mur x=-5"),
    TruePlane(axisX: true, c: room.rx1, a0: room.rz0, a1: room.rz1, y0: 0, y1: room.wallH, inward: -1, name: "mur x=5"),
    TruePlane(axisX: false, c: room.rz0, a0: room.rx0, a1: room.rx1, y0: 0, y1: room.wallH, inward: 1, name: "mur z=-8"),
    TruePlane(axisX: false, c: room.rz1, a0: room.rx0, a1: room.rx1, y0: 0, y1: room.wallH, inward: -1, name: "mur z=0"),
    TruePlane(axisX: true, c: room.hx0, a0: room.hz0, a1: room.hz1, y0: -1.17, y1: 0, inward: 1, name: "paroi x=-3"),
    TruePlane(axisX: true, c: room.hx1, a0: room.hz0, a1: room.hz1, y0: -1.17, y1: 0, inward: -1, name: "paroi x=3"),
    TruePlane(axisX: false, c: room.hz0, a0: room.hx0, a1: room.hx1, y0: -1.17, y1: 0, inward: 1, name: "paroi z=-5,65"),
    TruePlane(axisX: false, c: room.hz1, a0: room.hx0, a1: room.hx1, y0: -1.17, y1: 0, inward: -1, name: "paroi z=-2,35"),
]
var wallErr: [Float] = [], wallFar = 0, wallNormalOK = 0, wallExported = 0
// Par vrai plan : moyenne pondérée de l'écart signé des cellules à moins de 5 cm (= plan ajusté, comme la visionneuse).
var planSum = [Double](repeating: 0, count: planes.count), planW = [Double](repeating: 0, count: planes.count)
var slopePts = [[SIMD2<Float>]](repeating: [], count: planes.count)
wallGrid.forEachCell { k, c in
    guard c.isReliable else { return }
    wallExported += 1
    let p = WallGrid.centroid(key: k, c, size: wallGrid.cellSize)
    var best: (Float, Int)?
    for (n, pl) in planes.enumerated() {
        let along = pl.axisX ? p.z : p.x
        guard along >= pl.a0 - 0.05, along <= pl.a1 + 0.05, p.y >= pl.y0 - 0.05, p.y <= pl.y1 + 0.05 else { continue }
        let d = abs((pl.axisX ? p.x : p.z) - pl.coord(p.y))
        if best == nil || d < best!.0 { best = (d, n) }
    }
    guard let (d, idx) = best, d < 0.05 else {
        wallFar += 1
        if ProcessInfo.processInfo.environment["BENCH_FAR"] != nil, wallFar % 50 == 0 {
            let dmin = planes.map { abs(($0.axisX ? p.x : p.z) - $0.coord(p.y)) }.min()!
            let nn = WallGrid.normal(c)
            print(String(format: "    hors mur : x %.2f y %.3f z %.2f · n %d pts · normale (%.2f, %.2f) · plan le plus proche %.2f m",
                         p.x, p.y, p.z, c.count, nn.x, nn.y, dmin))
        }
        return
    }
    let pl = planes[idx]
    wallErr.append(d)
    planSum[idx] += Double(((pl.axisX ? p.x : p.z) - pl.coord(p.y)) * Float(c.count)); planW[idx] += Double(c.count)
    if pl.pit { slopePts[idx].append(SIMD2(p.y, pl.axisX ? p.x : p.z)) }
    let n = WallGrid.normal(c)
    if (pl.axisX ? n.x : n.y) * pl.inward > 0.9 { wallNormalOK += 1 }
}
let planOffsets = (0..<planes.count).map { planW[$0] > 0 ? Float(planSum[$0] / planW[$0]) : .nan }
let worstPlane = planOffsets.map { abs($0) }.max() ?? .nan
let farFrac = Float(wallFar) / Float(max(1, wallExported))
let normalFrac = Float(wallNormalOK) / Float(max(1, wallErr.count))
print(String(format: "  murs : %d cellules de %.0f cm (%d fiables exportées), %.1f m² captés (vrai ≈ 107 m² de murs et parois), %.1f M points",
             wallGrid.cellCount, wallCell * 100, wallExported, wallGrid.capturedArea(), Double(wallGrid.pointCount) / 1e6))
print(String(format: "  murs : plans ajustés à %@ mm des vrais (pire %.1f mm) · cellule par cellule p50 %.1f mm, p95 %.1f mm",
             planOffsets.map { String(format: "%+.1f", $0 * 1000) }.joined(separator: " "), worstPlane * 1000,
             pctF(wallErr, 0.5) * 1000, pctF(wallErr, 0.95) * 1000))
print(String(format: "  murs : cellules fiables hors de tout mur %.1f %% · normales justes %.1f %%", farFrac * 100, normalFrac * 100))
// Pente des parois de la fouille : régression coordonnée = a + b·y sur les cellules de chaque paroi.
var slopeErr: Float = 0
var slopeText: [String] = []
for (i, pl) in planes.enumerated() where pl.pit && slopePts[i].count > 50 {
    let v = slopePts[i]
    let my = v.reduce(0) { $0 + $1.x } / Float(v.count), mc = v.reduce(0) { $0 + $1.y } / Float(v.count)
    var sxy: Float = 0, syy: Float = 0
    for q in v { sxy += (q.x - my) * (q.y - mc); syy += (q.x - my) * (q.x - my) }
    let deg = atan(abs(sxy / syy)) * 180 / .pi
    slopeErr = max(slopeErr, abs(deg - talusDeg))
    slopeText.append(String(format: "%.1f° (%d cases)", deg, v.count))
}
print("  parois de la fouille : pente mesurée " + slopeText.joined(separator: " ") + String(format: " (vraie %.0f°)", talusDeg))
check(slopeErr <= 1.5, "parois : pente à 1,5° près")
if drift > 0 {
    print(String(format: "  murs : plans à %.1f mm du vrai au pire — dérive injectée %.1f cm : informatif", worstPlane * 1000, drift * 100))
} else {
    check(worstPlane <= (benchRugo > 0 ? 0.005 : 0.002), "murs : chaque plan ajusté à \(benchRugo > 0 ? 5 : 2) mm du vrai (simulation sans dérive)")
}
strict(farFrac <= 0.02, "murs : moins de 2 % de cellules fiables hors des vrais murs (sol pris pour un mur)")
check(normalFrac >= 0.95, "murs : normales orientées vers l'intérieur à 95 %")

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
strict(pctF(floorErr, 0.95) < 0.01 && pctF(holeErr, 0.95) < 0.01, "sols à moins de 1 cm (p95)")
strict(abs(wr - wl - 10) < 0.03 && abs(wf - wb - 8) < 0.03, "pièce à 3 cm près")
strict(abs(hr - hl - 6) < 0.03 && abs(hf - hb - 3.3) < 0.03, "fouille à 3 cm près")

// MARK: - Enregistrement
let outDir = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : NSTemporaryDirectory() + "lidarplan-bench"
let folder = URL(fileURLWithPath: outDir).appendingPathComponent("piece-80m2-\(Int(cell * 100))cm" + scenario)
var meta = ScanMeta(id: UUID(), name: "Pièce 80 m² simulée \(Int(cell * 100)) cm" + scenario, createdAt: Date(),
                    durationSeconds: Double(poses.count) / 20, grid: grid.params, integration: settings,
                    pointCount: grid.pointCount, voxelCount: grid.voxelCount, columnCount: grid.columnCount,
                    floorArea: snap.floorArea, footprintLength: snap.footprintLength, footprintWidth: snap.footprintWidth,
                    referenceY: reference.isFinite ? reference : nil, floorMin: snap.floorMin, floorMax: snap.floorMax,
                    floorLow: snap.floorLow, floorHigh: snap.floorHigh, hasMesh: false, device: "banc d'essai", appVersion: "bench")
meta.referencePoint = [zeroPoint.x, reference, zeroPoint.z]
meta.referenceMode = "depart"
// Piquets : têtes au niveau du sol (y = 0) à 30 cm des angles de la fouille, visés à différents moments du
// parcours (la dérive du moment s'applique), A revu à la fin. Bruit de visée : 2 mm en hauteur, 8 mm à plat.
let stakeTruth: [(String, SIMD3<Float>)] = [("A", SIMD3(-3.3, 0, -2.05)), ("B", SIMD3(3.3, 0, -2.05)),
                                            ("C", SIMD3(3.3, 0, -5.95)), ("D", SIMD3(-3.3, 0, -5.95))]
var stakeRng = Rng(s: 42)
if benchStakes {
    let duration = Float(poses.count) / 20
    meta.stakes = [("A", Float(0.02)), ("B", 0.3), ("C", 0.55), ("D", 0.8), ("A", 0.98)].map { n, f in
        let p = stakeTruth.first { $0.0 == n }!.1
        let off = drift > 0 ? simd_normalize(SIMD3<Float>(0.8, 0.3, 0.5)) * drift * f : SIMD3<Float>(repeating: 0)
        let noise = SIMD3<Float>(stakeRng.gauss() * 0.008, stakeRng.gauss() * 0.002, stakeRng.gauss() * 0.008)
        return StakeObservation(name: n, point: p + off + noise, spread: 0.003, t: f * duration)
    }
}
let e0 = Date()
do {
    try? FileManager.default.removeItem(at: folder)
    try ScanExporter.write(meta: meta, grid: grid, walls: wallGrid, snapshot: snap, trajectory: traj, mesh: nil, to: folder)
    if benchStakes {
        var dist: [String: NSDecimalNumber] = [:]
        for (a, b) in [("A", "B"), ("B", "C"), ("C", "D"), ("D", "A"), ("A", "C"), ("B", "D")] {
            let pa = stakeTruth.first { $0.0 == a }!.1, pb = stakeTruth.first { $0.0 == b }!.1
            let d = simd_length(SIMD2(pa.x - pb.x, pa.z - pb.z)) + stakeRng.gauss() * 0.002
            dist["\(a)-\(b)"] = NSDecimalNumber(string: String(format: "%.3f", d))
        }
        let plan: [String: Any] = ["piquets": ["tetes_au_niveau_du_0": true,
                                               "convention": "centre de la tête (banc d'essai)",
                                               "distances_m": dist]]
        try JSONSerialization.data(withJSONObject: plan, options: [.prettyPrinted, .sortedKeys])
            .write(to: folder.appendingPathComponent("plan.json"))
    }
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
print(String(format: "  mémoire : pic %.0f Mo pour tout le processus (rendu simulé compris), après enregistrement", peakMB()))
print(String(format: "  (rendu des images simulées : %.0f s, hors app)", renderTime))
print(failures == 0 ? "\nBANC 80 m² : TOUT PASSE" : "\nBANC 80 m² : \(failures) ÉCHEC(S)")
exit(failures == 0 ? 0 : 1)
