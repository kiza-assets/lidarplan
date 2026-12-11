import Foundation
import simd

/// Paramètres de la grille.
/// - cellSize : pas horizontal (10 / 7 / 5 cm), c'est la « maille » du plan.
/// - layerHeight : pas vertical (2 cm). Chaque cellule garde le barycentre exact
///   de ses points : la précision en hauteur est bien meilleure que le pas.
struct GridParams: Codable, Equatable {
    var cellSize: Float
    var layerHeight: Float

    static let standard = GridParams(cellSize: 0.10, layerHeight: 0.02)
}

/// Une tranche verticale d'une colonne (un « voxel » de cellSize × layerHeight × cellSize).
/// On ne garde pas les points : seulement leur nombre et la somme de leurs décalages
/// par rapport au coin de la cellule (→ barycentre exact, quelques octets par cellule).
struct Layer {
    var index: Int32
    var count: UInt32
    var sumX: Float
    var sumY: Float
    var sumZ: Float
}

/// Une colonne verticale de la grille (une case du plan vu de dessus).
struct Column {
    /// Tranches triées par index croissant (du bas vers le haut).
    var layers: [Layer] = []
    var total: UInt32 = 0
    /// Modifiée depuis la dernière analyse : à réanalyser au prochain `snapshot`.
    var dirty = false

    /// Ajoute un point. Renvoie (la colonne vient de devenir « modifiée », une tranche a été créée).
    @inline(__always)
    mutating func add(layer l: Int32, dx: Float, dy: Float, dz: Float) -> (becameDirty: Bool, newLayer: Bool) {
        total &+= 1
        let becameDirty = !dirty
        dirty = true
        var lo = 0
        var hi = layers.count
        while lo < hi {
            let mid = (lo + hi) >> 1
            if layers[mid].index < l { lo = mid + 1 } else { hi = mid }
        }
        if lo < layers.count && layers[lo].index == l {
            layers[lo].count &+= 1
            layers[lo].sumX += dx
            layers[lo].sumY += dy
            layers[lo].sumZ += dz
            return (becameDirty, false)
        }
        layers.insert(Layer(index: l, count: 1, sumX: dx, sumY: dy, sumZ: dz), at: lo)
        return (becameDirty, true)
    }
}

/// Réglages de l'analyse d'une colonne (sol, mur).
struct FloorParams: Equatable {
    /// Nombre minimal de points pour qu'une tranche compte (anti-bruit).
    var minAbsCount: UInt32 = 3
    /// Une tranche doit aussi peser au moins cette fraction de la tranche la plus dense.
    var relFraction: Float = 0.05
    /// Épaisseur prise pour calculer la hauteur du sol à partir de la tranche la plus basse.
    var floorWindow: Float = 0.06
    /// On ne regarde les structures verticales qu'au-dessus de sol + cette marge.
    var wallClearance: Float = 0.25
    /// Hauteur cumulée de tranches pleines au-dessus de la marge pour déclarer « mur ».
    var wallMinSpan: Float = 0.30

    static let standard = FloorParams()
}

/// Résultat de l'analyse d'une colonne.
struct ColumnInfo {
    var i: Int32
    var k: Int32
    /// Barycentre horizontal des points du sol (mètres, repère ARKit).
    var x: Float
    var z: Float
    /// Hauteur du sol (mètres, repère ARKit : y vers le haut, aligné sur la gravité).
    var floorY: Float
    /// Nombre de points ayant servi à la hauteur du sol.
    var floorCount: UInt32
    /// Haut de la structure la plus haute vue dans la colonne.
    var topY: Float
    /// Hauteur cumulée de structure verticale au-dessus du sol (murs, meubles…).
    var structureHeight: Float
    var isWall: Bool
    /// Barycentre horizontal des points de structure (au-dessus de sol + marge) : position réelle
    /// de la face du mur dans la case, plus fine que la maille. Égal à (x, z) sans structure.
    var wallX: Float
    var wallZ: Float
}

/// Grille creuse : seules les colonnes réellement vues existent.
/// N'est PAS thread-safe : à n'utiliser que depuis une seule file (la file d'intégration).
/// (`@unchecked Sendable` : on la passe à cette file, jamais à deux files à la fois.)
///
/// Analyse incrémentale : chaque colonne touchée depuis la dernière photo est notée « modifiée » ;
/// `snapshot` ne réanalyse que celles-là (quelques milliers pendant un scan), les autres restent en cache.
/// Le résultat est identique à une analyse complète.
final class VoxelGrid: @unchecked Sendable {
    let params: GridParams
    private(set) var columns: [Int64: Column] = [:]
    private(set) var pointCount: Int = 0
    /// Nombre total de tranches (voxels) dans la grille, tenu à jour à chaque ajout.
    private(set) var voxelCount: Int = 0
    /// Colonnes réanalysées par le dernier `snapshot` (pour ne régénérer que les morceaux du tapis AR concernés).
    private(set) var lastChangedKeys: [Int64] = []
    private var dirtyKeys: [Int64] = []
    private var infoCache: [Int64: ColumnInfo] = [:]
    private var cacheParams: FloorParams?
    private let invCell: Float
    private let invLayer: Float

    init(params: GridParams) {
        self.params = params
        self.invCell = 1 / params.cellSize
        self.invLayer = 1 / params.layerHeight
    }

    @inline(__always)
    static func key(_ i: Int32, _ k: Int32) -> Int64 {
        (Int64(i) << 32) | Int64(UInt32(bitPattern: k))
    }

    @inline(__always)
    static func unkey(_ key: Int64) -> (i: Int32, k: Int32) {
        (Int32(truncatingIfNeeded: key >> 32), Int32(truncatingIfNeeded: key))
    }

    var columnCount: Int { columns.count }

    /// Ajoute un point (mètres, repère monde ARKit).
    @inline(__always)
    func add(_ p: SIMD3<Float>) {
        let fi = (p.x * invCell).rounded(.down)
        let fk = (p.z * invCell).rounded(.down)
        let fl = (p.y * invLayer).rounded(.down)
        // Garde-fou : on ignore les points aberrants (> ~50 km de l'origine).
        guard abs(fi) < 500_000, abs(fk) < 500_000, abs(fl) < 500_000 else { return }
        let dx = p.x - fi * params.cellSize
        let dy = p.y - fl * params.layerHeight
        let dz = p.z - fk * params.cellSize
        let key = Self.key(Int32(fi), Int32(fk))
        let r = columns[key, default: Column()].add(layer: Int32(fl), dx: dx, dy: dy, dz: dz)
        if r.becameDirty { dirtyKeys.append(key) }
        if r.newLayer { voxelCount += 1 }
        pointCount += 1
    }

    /// Analyse d'une colonne : hauteur du sol (tranche significative la plus basse),
    /// haut de structure, et indicateur « mur ».
    func analyze(key: Int64, column c: Column, params p: FloorParams = .standard) -> ColumnInfo? {
        guard !c.layers.isEmpty else { return nil }
        var maxCount: UInt32 = 0
        for l in c.layers where l.count > maxCount { maxCount = l.count }
        let threshold = max(p.minAbsCount, UInt32(Float(maxCount) * p.relFraction))
        guard let first = c.layers.firstIndex(where: { $0.count >= threshold }) else { return nil }

        let lh = Double(params.layerHeight)
        let cs = Double(params.cellSize)
        let (i, k) = Self.unkey(key)
        let base = c.layers[first].index
        let windowLayers = max(1, Int32((p.floorWindow / params.layerHeight).rounded(.up)))

        var n: Double = 0
        var sy: Double = 0
        var sx: Double = 0
        var sz: Double = 0
        var j = first
        while j < c.layers.count && c.layers[j].index < base + windowLayers {
            let l = c.layers[j]
            let cnt = Double(l.count)
            n += cnt
            sy += Double(l.index) * lh * cnt + Double(l.sumY)
            sx += Double(l.sumX)
            sz += Double(l.sumZ)
            j += 1
        }
        guard n > 0 else { return nil }
        let floorY = Float(sy / n)
        let x = Float(Double(i) * cs + sx / n)
        let z = Float(Double(k) * cs + sz / n)

        var topY = floorY
        var structureLayers = 0
        let clearanceY = floorY + p.wallClearance
        for l in c.layers where l.count >= threshold {
            let ly = Float(Double(l.index) * lh + Double(l.sumY) / Double(l.count))
            if ly > topY { topY = ly }
            if ly > clearanceY { structureLayers += 1 }
        }
        let structureHeight = Float(structureLayers) * params.layerHeight

        // Face du mur : seulement la partie verticale, entre sol + marge et sommet - marge.
        // (Au bord d'un trou, le sommet de la colonne est le terrain : il ne doit pas tirer la face vers l'extérieur.)
        var wn: Double = 0, wx: Double = 0, wz: Double = 0
        var an: Double = 0, ax: Double = 0, az: Double = 0
        let upperY = topY - p.wallClearance
        for l in c.layers where l.count >= threshold {
            let ly = Float(Double(l.index) * lh + Double(l.sumY) / Double(l.count))
            guard ly > clearanceY else { continue }
            an += Double(l.count); ax += Double(l.sumX); az += Double(l.sumZ)
            if ly < upperY { wn += Double(l.count); wx += Double(l.sumX); wz += Double(l.sumZ) }
        }
        if wn == 0 { wn = an; wx = ax; wz = az }
        let wallX = wn > 0 ? Float(Double(i) * cs + wx / wn) : x
        let wallZ = wn > 0 ? Float(Double(k) * cs + wz / wn) : z
        return ColumnInfo(i: i, k: k, x: x, z: z,
                          floorY: floorY, floorCount: UInt32(n),
                          topY: topY, structureHeight: structureHeight,
                          isWall: structureHeight >= p.wallMinSpan,
                          wallX: wallX, wallZ: wallZ)
    }

    /// Photo de la grille : réanalyse les colonnes modifiées depuis la dernière photo
    /// (toutes si les réglages d'analyse changent), puis calcule les statistiques d'ensemble.
    func snapshot(params p: FloorParams = .standard) -> GridSnapshot {
        let keys: [Int64]
        if cacheParams != p {
            cacheParams = p
            infoCache.removeAll(keepingCapacity: true)
            keys = Array(columns.keys)
        } else {
            keys = dirtyKeys
        }
        dirtyKeys.removeAll(keepingCapacity: true)
        for key in keys {
            columns[key]?.dirty = false
            guard let col = columns[key] else { continue }
            if let info = analyze(key: key, column: col, params: p) {
                infoCache[key] = info
            } else {
                infoCache.removeValue(forKey: key)
            }
        }
        lastChangedKeys = keys
        return GridSnapshot(params: params, columns: Array(infoCache.values),
                            pointCount: pointCount, voxelCount: voxelCount)
    }

    /// Parcourt toutes les tranches (pour l'export) : (i, index de tranche, k, couche).
    func forEachLayer(_ body: (Int32, Int32, Layer) -> Void) {
        for (key, col) in columns {
            let (i, k) = Self.unkey(key)
            for l in col.layers { body(i, k, l) }
        }
    }
}

/// Photo de la grille à un instant : ce qu'affichent la mini-carte, la surface AR et l'export.
struct GridSnapshot {
    var params: GridParams
    var columns: [ColumnInfo]
    var pointCount: Int
    var voxelCount: Int

    var minI: Int32 = 0, maxI: Int32 = -1, minK: Int32 = 0, maxK: Int32 = -1
    /// Sol (hors murs) : percentiles 5 % / 95 %, min, max.
    var floorLow: Float = 0, floorHigh: Float = 0, floorMin: Float = 0, floorMax: Float = 0
    var floorColumnCount = 0
    var wallColumnCount = 0
    /// Emprise du sol scanné (rectangle orienté par analyse en composantes principales).
    var footprintLength: Float = 0
    var footprintWidth: Float = 0

    var floorArea: Float { Float(floorColumnCount) * params.cellSize * params.cellSize }
    var isEmpty: Bool { columns.isEmpty }

    init(params: GridParams, columns: [ColumnInfo], pointCount: Int, voxelCount: Int) {
        self.params = params
        self.columns = columns
        self.pointCount = pointCount
        self.voxelCount = voxelCount
        computeStats()
    }

    private mutating func computeStats() {
        guard let f = columns.first else { return }
        minI = f.i; maxI = f.i; minK = f.k; maxK = f.k
        var floors: [Float] = []
        floors.reserveCapacity(columns.count)
        var mx: Double = 0, mz: Double = 0
        for c in columns {
            if c.i < minI { minI = c.i }
            if c.i > maxI { maxI = c.i }
            if c.k < minK { minK = c.k }
            if c.k > maxK { maxK = c.k }
            if c.isWall { wallColumnCount += 1 } else {
                floors.append(c.floorY)
                mx += Double(c.x); mz += Double(c.z)
            }
        }
        floorColumnCount = floors.count
        guard !floors.isEmpty else { return }
        floors.sort()
        floorMin = floors.first!
        floorMax = floors.last!
        floorLow = floors[Int(Float(floors.count - 1) * 0.05)]
        floorHigh = floors[Int(Float(floors.count - 1) * 0.95)]

        // Emprise : axes principaux des centres de colonnes de sol.
        let n = Double(floors.count)
        mx /= n; mz /= n
        var cxx: Double = 0, czz: Double = 0, cxz: Double = 0
        for c in columns where !c.isWall {
            let dx = Double(c.x) - mx, dz = Double(c.z) - mz
            cxx += dx * dx; czz += dz * dz; cxz += dx * dz
        }
        let theta = 0.5 * atan2(2 * cxz, cxx - czz)
        let ux = cos(theta), uz = sin(theta)
        var aMin = Double.infinity, aMax = -Double.infinity
        var bMin = Double.infinity, bMax = -Double.infinity
        for c in columns where !c.isWall {
            let dx = Double(c.x) - mx, dz = Double(c.z) - mz
            let a = dx * ux + dz * uz
            let b = -dx * uz + dz * ux
            aMin = min(aMin, a); aMax = max(aMax, a)
            bMin = min(bMin, b); bMax = max(bMax, b)
        }
        // + une maille : chaque centre représente une case entière.
        let cs = Double(params.cellSize)
        let la = aMax - aMin + cs, lb = bMax - bMin + cs
        footprintLength = Float(max(la, lb))
        footprintWidth = Float(min(la, lb))
    }
}
