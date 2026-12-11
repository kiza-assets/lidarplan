import Foundation
import simd

/// Identifiant d'un morceau du tapis AR (carré de `CarpetMeshData.chunkSize` de côté).
struct CarpetChunkID: Hashable {
    var ci: Int32
    var ck: Int32
}

/// Données d'un morceau du « tapis » de cases affiché en réalité augmentée (préparées hors de la file principale).
/// Le tapis est découpé en morceaux de 2 m × 2 m : à chaque mise à jour, seuls les morceaux où la grille
/// a changé sont régénérés. Sur 80 m², on ne refait donc que les 2 à 6 morceaux sous les yeux, pas tout le tapis.
struct CarpetMeshData {
    var positions: [SIMD3<Float>] = []
    var indices: [UInt32] = []
    /// Index de matériau par triangle, dans `bands` (liste compacte des bandes utilisées).
    var faceMaterials: [UInt32] = []
    /// Bandes de couleur réellement utilisées, dans l'ordre des index de `faceMaterials`.
    var bands: [Int] = []
    private var compact = [Int](repeating: -1, count: CarpetMeshData.bandCount)
    var isEmpty: Bool { indices.isEmpty }
    var tileCount: Int { indices.count / 6 }

    static let bandCount = 12
    /// Côté d'un morceau du tapis (mètres).
    static let chunkSize: Float = 2.0
    /// Plafond de tuiles pour tout le tapis : au-delà, une tuile couvre 2×2, 3×3… cases (pas spatial stable).
    static let maxTiles = 60_000

    static func chunkCells(cellSize: Float) -> Int32 {
        max(1, Int32((chunkSize / cellSize).rounded()))
    }

    @inline(__always)
    static func floorDiv(_ a: Int32, _ b: Int32) -> Int32 {
        a >= 0 ? a / b : -((-a + b - 1) / b)
    }

    @inline(__always)
    static func chunk(i: Int32, k: Int32, cells n: Int32) -> CarpetChunkID {
        CarpetChunkID(ci: floorDiv(i, n), ck: floorDiv(k, n))
    }

    /// Ajoute une tuile (une case de sol, ou `step`×`step` cases) colorée par hauteur.
    mutating func appendTile(_ c: ColumnInfo, cellSize cs: Float, step: Int32, low: Float, span: Float) {
        let inset = cs * 0.08
        let x0 = Float(c.i) * cs + inset, x1 = Float(c.i + step) * cs - inset
        let z0 = Float(c.k) * cs + inset, z1 = Float(c.k + step) * cs - inset
        let y = c.floorY + 0.004
        let b = UInt32(positions.count)
        positions.append(SIMD3(x0, y, z0))   // a
        positions.append(SIMD3(x1, y, z0))   // b
        positions.append(SIMD3(x1, y, z1))   // c
        positions.append(SIMD3(x0, y, z1))   // d
        // Triangles orientés vers le haut : (a, c, b) et (a, d, c).
        indices.append(contentsOf: [b, b + 2, b + 1, b, b + 3, b + 2])
        let t = (c.floorY - low) / span
        appendBand(min(Self.bandCount - 1, max(0, Int(t * Float(Self.bandCount)))))
    }

    /// Matériau des deux triangles de la dernière tuile ajoutée (index dans la liste des matériaux).
    mutating func appendBand(_ band: Int) {
        if compact[band] < 0 { compact[band] = bands.count; bands.append(band) }
        let m = UInt32(compact[band])
        faceMaterials.append(m)
        faceMaterials.append(m)
    }

    /// Construit les morceaux demandés (les murs ne sont pas tapissés). Un morceau demandé sans case
    /// de sol revient vide : son affichage doit être retiré.
    static func build(chunks wanted: Set<CarpetChunkID>, from s: GridSnapshot,
                      low: Float, high: Float, step: Int32) -> [CarpetChunkID: CarpetMeshData] {
        var result: [CarpetChunkID: CarpetMeshData] = [:]
        guard !wanted.isEmpty else { return result }
        for id in wanted { result[id] = CarpetMeshData() }
        let n = chunkCells(cellSize: s.params.cellSize)
        let cs = s.params.cellSize
        let span = max(0.0001, high - low)
        for c in s.columns where !c.isWall {
            if step > 1 && (((c.i % step) + step) % step != 0 || ((c.k % step) + step) % step != 0) { continue }
            let id = chunk(i: c.i, k: c.k, cells: n)
            guard wanted.contains(id) else { continue }
            result[id]!.appendTile(c, cellSize: cs, step: step, low: low, span: span)
        }
        return result
    }
}

/// Décide quels morceaux du tapis régénérer. Ne vit que sur la file d'intégration (comme la grille).
final class CarpetPlanner: @unchecked Sendable {
    private var pending = Set<CarpetChunkID>()
    private var shown = Set<CarpetChunkID>()
    private var range: (low: Float, high: Float)?
    private var step: Int32 = 1
    private(set) var lastBuildTiles = 0

    /// À appeler après chaque `snapshot` : note les morceaux touchés par les colonnes réanalysées.
    func noteChanged(_ keys: [Int64], cellSize: Float) {
        let n = CarpetMeshData.chunkCells(cellSize: cellSize)
        for key in keys {
            let (i, k) = VoxelGrid.unkey(key)
            pending.insert(CarpetMeshData.chunk(i: i, k: k, cells: n))
        }
    }

    /// Morceaux à (re)construire. Tout le tapis est refait si l'échelle des couleurs bouge
    /// de plus d'une demi-bande ou si le pas de regroupement change ; sinon seulement les morceaux touchés.
    func plan(snapshot s: GridSnapshot, low: Float, high: Float) -> [CarpetChunkID: CarpetMeshData] {
        let newStep = Int32(max(1, Int(ceil(sqrt(Double(s.floorColumnCount) / Double(CarpetMeshData.maxTiles))))))
        var full = false
        if newStep != step { step = newStep; full = true }
        let halfBand = max(0.0001, high - low) / Float(CarpetMeshData.bandCount) / 2
        if let r = range, abs(r.low - low) < halfBand, abs(r.high - high) < halfBand {
            // Échelle stable : on garde l'ancienne, les couleurs déjà affichées restent justes.
        } else {
            range = (low, high)
            full = true
        }
        var wanted = pending
        pending.removeAll(keepingCapacity: true)
        if full {
            wanted.formUnion(shown)
            let n = CarpetMeshData.chunkCells(cellSize: s.params.cellSize)
            for c in s.columns where !c.isWall { wanted.insert(CarpetMeshData.chunk(i: c.i, k: c.k, cells: n)) }
        }
        guard let r = range, !wanted.isEmpty else { return [:] }
        let built = CarpetMeshData.build(chunks: wanted, from: s, low: r.low, high: r.high, step: step)
        var tiles = 0
        for (id, d) in built {
            if d.isEmpty { shown.remove(id) } else { shown.insert(id); tiles += d.tileCount }
        }
        lastBuildTiles = tiles
        return built
    }
}
