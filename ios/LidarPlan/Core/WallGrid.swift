import Foundation
import simd

/// Une cellule de la grille fine des surfaces verticales : nombre de points, somme de leurs décalages
/// par rapport au coin de la cellule (→ barycentre exact) et somme de leurs normales horizontales.
struct WallCell {
    var count: UInt32 = 0
    var sumX: Float = 0
    var sumY: Float = 0
    var sumZ: Float = 0
    /// Normales (composantes horizontales, orientées vers l'iPhone qui a vu le point).
    var sumNX: Float = 0
    var sumNZ: Float = 0

    /// Ajoute un point ; renvoie le nouveau nombre de points (évite une seconde recherche dans la table).
    @inline(__always) @discardableResult
    mutating func add(_ dx: Float, _ dy: Float, _ dz: Float, _ n: SIMD3<Float>) -> UInt32 {
        count &+= 1
        sumX += dx; sumY += dy; sumZ += dz
        sumNX += n.x; sumNZ += n.z
        return count
    }

    /// Cellule fiable : assez de points et des normales qui s'accordent. Le sol vu de loin en rasant
    /// donne parfois une normale de mur, mais au hasard : la moyenne de ces normales reste courte.
    var isReliable: Bool {
        count >= 3 && simd_length(SIMD2(sumNX, sumNZ)) >= 0.6 * Float(count)
    }
}

/// Grille 3D creuse et fine (1 ou 2 cm) réservée aux points des surfaces quasi verticales :
/// murs, parois de la fouille, côtés des meubles. Le sol reste dans `VoxelGrid`.
///
/// Elle tient aussi une agrégation grossière en « tuiles » de 5 cm (cubes) pour le tapis AR des murs
/// et la surface captée, mise à jour à chaque ajout (pas de recalcul global pendant le scan).
/// N'est PAS thread-safe : à n'utiliser que depuis la file d'intégration, comme `VoxelGrid`.
final class WallGrid: @unchecked Sendable {
    /// Pas retenu sur le banc 80 m² : 1 cm coûte 4× plus de mémoire pour des plans moyens aussi justes,
    /// 5 cm prend 11 % de sol pour du mur.
    static let defaultCellSize: Float = 0.02
    let cellSize: Float
    let tileSize: Float
    private(set) var cells: [Int64: WallCell] = [:]
    private var tileStore: [Int64: WallCell] = [:]
    /// Cellules et tuiles de même taille : une seule table (pas de double mémoire).
    private let sameTiles: Bool
    var tiles: [Int64: WallCell] { sameTiles ? cells : tileStore }
    private(set) var pointCount = 0
    /// Tuiles qui ont changé d'état (apparue, visible, complète) depuis le dernier `takeChangedTiles()`.
    private var changedTiles = Set<Int64>()
    /// Paliers d'une tuile pour le tapis AR : visible à partir de 4 points, complète à partir de 20.
    static let tileVisible: UInt32 = 4
    static let tileSolid: UInt32 = 20
    private let inv: Float
    private let invTile: Float

    init(cellSize: Float, tileSize: Float = 0.05) {
        self.cellSize = cellSize
        self.tileSize = tileSize
        self.inv = 1 / cellSize
        self.invTile = 1 / tileSize
        self.sameTiles = abs(cellSize - tileSize) < 1e-6
    }

    // MARK: Clés : trois entiers signés de 21 bits (±10 km à 1 cm) dans un Int64.

    private static let mask: Int64 = (1 << 21) - 1

    @inline(__always)
    static func key(_ a: Int32, _ b: Int32, _ c: Int32) -> Int64 {
        ((Int64(a) & mask) << 42) | ((Int64(b) & mask) << 21) | (Int64(c) & mask)
    }

    @inline(__always)
    static func unkey(_ k: Int64) -> (Int32, Int32, Int32) {
        @inline(__always) func sx(_ v: Int64) -> Int32 { Int32(truncatingIfNeeded: (v << 43) >> 43) }
        return (sx(k >> 42), sx(k >> 21), sx(k))
    }

    var cellCount: Int { cells.count }
    var tileCount: Int { sameTiles ? cells.count : tileStore.count }

    /// Ajoute un point d'une surface verticale (mètres, repère monde) et sa normale (repère monde, unitaire).
    @inline(__always)
    func add(_ p: SIMD3<Float>, normal n: SIMD3<Float>) {
        pointCount += 1
        let fx = (p.x * inv).rounded(.down), fy = (p.y * inv).rounded(.down), fz = (p.z * inv).rounded(.down)
        guard abs(fx) < 1_000_000, abs(fy) < 1_000_000, abs(fz) < 1_000_000 else { return }
        let k = Self.key(Int32(fx), Int32(fy), Int32(fz))
        // Une seule recherche dans la table : modification en place.
        let c = cells[k, default: WallCell()].add(p.x - fx * cellSize, p.y - fy * cellSize, p.z - fz * cellSize, n)
        if sameTiles {
            if c == Self.tileVisible || c == Self.tileSolid { changedTiles.insert(k) }
            return
        }
        let tx = (p.x * invTile).rounded(.down), ty = (p.y * invTile).rounded(.down), tz = (p.z * invTile).rounded(.down)
        let tk = Self.key(Int32(tx), Int32(ty), Int32(tz))
        let tc = tileStore[tk, default: WallCell()].add(p.x - tx * tileSize, p.y - ty * tileSize, p.z - tz * tileSize, n)
        if tc == Self.tileVisible || tc == Self.tileSolid { changedTiles.insert(tk) }
    }

    /// Tuiles modifiées depuis le dernier appel (puis la liste repart de zéro).
    func takeChangedTiles() -> [Int64] {
        defer { changedTiles.removeAll(keepingCapacity: true) }
        return Array(changedTiles)
    }

    /// Barycentre (mètres) d'une cellule ou d'une tuile.
    @inline(__always)
    static func centroid(key k: Int64, _ c: WallCell, size: Float) -> SIMD3<Float> {
        let (a, b, d) = unkey(k)
        let n = Float(c.count)
        return SIMD3(Float(a) * size + c.sumX / n, Float(b) * size + c.sumY / n, Float(d) * size + c.sumZ / n)
    }

    /// Normale horizontale moyenne (unitaire, ou zéro si les normales s'annulent).
    @inline(__always)
    static func normal(_ c: WallCell) -> SIMD2<Float> {
        let v = SIMD2(c.sumNX, c.sumNZ)
        let l = simd_length(v)
        return l > 1e-6 ? v / l : .zero
    }

    /// Surface captée (m², approchée) : tuiles fiables de 5 cm. Une paroi à cheval sur deux rangées de
    /// tuiles ne compte qu'une fois : on saute une tuile si sa voisine, juste derrière elle le long de
    /// sa normale (axe x ou z dominant), est déjà fiable.
    func capturedArea() -> Float {
        var n = 0
        let source = sameTiles ? cells : tileStore
        for (k, t) in source where t.isReliable {
            let nrm = Self.normal(t)
            let (a, b, c) = Self.unkey(k)
            let prev = abs(nrm.x) >= abs(nrm.y) ? Self.key(a - 1, b, c) : Self.key(a, b, c - 1)
            if let q = source[prev], q.isReliable { continue }
            n += 1
        }
        return Float(n) * tileSize * tileSize
    }

    func forEachCell(_ body: (Int64, WallCell) -> Void) {
        for (k, c) in cells { body(k, c) }
    }
}
