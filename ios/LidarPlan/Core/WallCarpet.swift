import Foundation
import simd

/// Tapis AR des murs : de petites tuiles verticales posées sur les parois déjà captées, pour voir pendant
/// le scan ce qui manque. Bleu clair : peu de points (à repasser), bleu franc : paroi bien vue.
/// Préparé hors de la file principale, par morceaux de 2 m × 2 m (en x, z) comme le tapis du sol.
/// Ne vit que sur la file d'intégration (comme les grilles).
final class WallCarpetPlanner: @unchecked Sendable {
    /// Plafond de tuiles pour tout le tapis des murs : au-delà, une tuile en regroupe 2×2×2, 3×3×3…
    static let maxTiles = 30_000
    private var pending = Set<CarpetChunkID>()
    private var shown = Set<CarpetChunkID>()
    private var step: Int32 = 1
    private(set) var lastBuildTiles = 0

    @inline(__always)
    static func chunk(x: Float, z: Float) -> CarpetChunkID {
        CarpetChunkID(ci: Int32((x / CarpetMeshData.chunkSize).rounded(.down)),
                      ck: Int32((z / CarpetMeshData.chunkSize).rounded(.down)))
    }

    /// Note les morceaux touchés par les tuiles qui ont changé d'état (`WallGrid.takeChangedTiles()`).
    func noteChanged(_ tileKeys: [Int64], tileSize: Float) {
        for k in tileKeys {
            let (a, _, c) = WallGrid.unkey(k)
            pending.insert(Self.chunk(x: (Float(a) + 0.5) * tileSize, z: (Float(c) + 0.5) * tileSize))
        }
    }

    /// Tuile agrégée (positions absolues pondérées) pendant la construction d'un morceau.
    private struct Acc {
        var count: UInt32 = 0
        var sum = SIMD3<Float>(repeating: 0)
        var nsum = SIMD2<Float>(repeating: 0)
    }

    /// Morceaux à (re)construire : ceux qui ont changé, ou tout le tapis si le regroupement change.
    func plan(walls: WallGrid) -> [CarpetChunkID: CarpetMeshData] {
        let tiles = walls.tiles
        let ts = walls.tileSize
        var visible = 0
        for t in tiles.values where t.count >= WallGrid.tileVisible { visible += 1 }
        let newStep = Int32(max(1, Int(ceil(sqrt(Double(visible) / Double(Self.maxTiles))))))
        var wanted = pending
        pending.removeAll(keepingCapacity: true)
        if newStep != step {
            step = newStep
            wanted.formUnion(shown)
            for (k, t) in tiles where t.count >= WallGrid.tileVisible {
                let (a, _, c) = WallGrid.unkey(k)
                wanted.insert(Self.chunk(x: (Float(a) + 0.5) * ts, z: (Float(c) + 0.5) * ts))
            }
        }
        guard !wanted.isEmpty else { return [:] }

        // Regroupement des tuiles par morceau (et par pas, si le tapis est trop grand).
        var acc: [CarpetChunkID: [Int64: Acc]] = [:]
        for id in wanted { acc[id] = [:] }
        let s = step
        for (k, t) in tiles where t.count >= WallGrid.tileVisible {
            let p = WallGrid.centroid(key: k, t, size: ts)
            let id = Self.chunk(x: p.x, z: p.z)
            guard acc[id] != nil else { continue }
            var key = k
            if s > 1 {
                let (a, b, c) = WallGrid.unkey(k)
                key = WallGrid.key(CarpetMeshData.floorDiv(a, s), CarpetMeshData.floorDiv(b, s), CarpetMeshData.floorDiv(c, s))
            }
            let n = Float(t.count)
            acc[id]![key, default: Acc()].count &+= t.count
            acc[id]![key]!.sum += p * n
            acc[id]![key]!.nsum += SIMD2(t.sumNX, t.sumNZ)
        }

        var result: [CarpetChunkID: CarpetMeshData] = [:]
        let size = ts * Float(s)
        let solid = WallGrid.tileSolid * UInt32(s * s)
        var tilesBuilt = 0
        for (id, group) in acc {
            var data = CarpetMeshData()
            for (k, g) in group {
                let nl = simd_length(g.nsum)
                // Normales qui ne s'accordent pas (coin, bruit) : pas de tuile.
                guard nl >= 0.6 * Float(g.count) else { continue }
                let n2 = g.nsum / nl
                // Paroi à cheval sur deux tuiles en profondeur : on n'en montre qu'une.
                let (a, b, c) = WallGrid.unkey(k)
                let behind = abs(n2.x) >= abs(n2.y) ? WallGrid.key(a - 1, b, c) : WallGrid.key(a, b, c - 1)
                if let q = group[behind], q.count >= g.count { continue }
                let center = g.sum / Float(g.count)
                data.appendWallTile(center: center, normal: SIMD3(n2.x, 0, n2.y), half: size * 0.42,
                                    band: g.count >= solid ? 1 : 0)
            }
            if data.isEmpty { shown.remove(id) } else { shown.insert(id); tilesBuilt += data.tileCount }
            result[id] = data
        }
        lastBuildTiles = tilesBuilt
        return result
    }
}

extension CarpetMeshData {
    /// Ajoute une tuile verticale carrée (côté 2·half) centrée sur `center`, face tournée vers `normal`
    /// (horizontale, unitaire, vers l'iPhone). Décollée de 6 mm de la paroi pour rester visible.
    mutating func appendWallTile(center: SIMD3<Float>, normal n: SIMD3<Float>, half h: Float, band: Int) {
        let c = center + n * 0.006
        let t = SIMD3<Float>(-n.z, 0, n.x) * h
        let u = SIMD3<Float>(0, h, 0)
        let b = UInt32(positions.count)
        positions.append(c - t - u)   // p0
        positions.append(c + t - u)   // p1
        positions.append(c + t + u)   // p2
        positions.append(c - t + u)   // p3
        // (p0, p2, p1) et (p0, p3, p2) : face avant tournée vers la normale (vers l'iPhone).
        indices.append(contentsOf: [b, b + 2, b + 1, b, b + 3, b + 2])
        appendBand(band)
    }
}
