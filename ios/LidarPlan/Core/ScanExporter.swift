import Foundation
import simd

/// Métadonnées d'un enregistrement (meta.json, et en-tête de scan.json).
struct ScanMeta: Codable, Identifiable, Equatable {
    var id: UUID
    var name: String
    var createdAt: Date
    var durationSeconds: Double
    var grid: GridParams
    var integration: IntegrationSettings
    var pointCount: Int
    var voxelCount: Int
    var columnCount: Int
    var floorArea: Float
    var footprintLength: Float
    var footprintWidth: Float
    /// Hauteur (repère ARKit) du « 0 » choisi pendant le scan, si l'utilisateur l'a posé.
    var referenceY: Float?
    var floorMin: Float
    var floorMax: Float
    var floorLow: Float
    var floorHigh: Float
    var hasMesh: Bool
    var device: String
    var appVersion: String
    /// Point 0 complet (x, y, z en mètres, repère ARKit) : la visionneuse le dessine sur le plan.
    var referencePoint: [Float]? = nil
    /// "depart" : 0 pris au début du scan (moyenne de ~15 mesures) ; "visee" : bouton « 0 ici ».
    var referenceMode: String? = nil
    /// Dispersion des mesures du 0 (mètres, écart 10–90 %) : la précision du 0 lui-même.
    var referenceSpread: Float? = nil
    /// Contrôle de dérive : en revisant le point 0 en fin de scan, écart vertical (m)
    /// et écart à plat (m) entre le 0 d'origine et le point revisé.
    var closureDY: Float? = nil
    var closureDH: Float? = nil
    /// Grille fine des murs (0.3) : pas (m), nombre de cellules exportées, surface captée (m², tuiles de 5 cm).
    var wallCell: Float? = nil
    var wallCellCount: Int? = nil
    var wallArea: Float? = nil
    /// Visées de piquets (0.4) : une entrée par visée, un piquet revu apparaît plusieurs fois.
    var stakes: [StakeObservation]? = nil
    /// Nombre de piquets distincts.
    var stakeCount: Int? = nil
}

extension ScanMeta {
    /// JSONEncoder refuse NaN et l'infini : on les remplace par 0 (ou nil pour la référence).
    func sanitized() -> ScanMeta {
        func f(_ v: Float) -> Float { v.isFinite ? v : 0 }
        var m = self
        m.floorArea = f(floorArea); m.footprintLength = f(footprintLength); m.footprintWidth = f(footprintWidth)
        m.floorMin = f(floorMin); m.floorMax = f(floorMax); m.floorLow = f(floorLow); m.floorHigh = f(floorHigh)
        if let r = referenceY, !r.isFinite { m.referenceY = nil }
        if let p = referencePoint, p.count != 3 || !p.allSatisfy({ $0.isFinite }) { m.referencePoint = nil }
        if let v = referenceSpread, !v.isFinite { m.referenceSpread = nil }
        if let v = closureDY, !v.isFinite { m.closureDY = nil }
        if let v = closureDH, !v.isFinite { m.closureDH = nil }
        if let v = wallArea, !v.isFinite { m.wallArea = nil }
        if let s = stakes {
            let ok = s.filter(\.isFinite)
            m.stakes = ok.isEmpty ? nil : ok
            m.stakeCount = ok.isEmpty ? nil : Stakes.names(ok).count
        }
        if !durationSeconds.isFinite { m.durationSeconds = 0 }
        return m
    }
}

/// Maillage ARKit (reconstruction de scène) mis à plat dans le repère monde.
struct MeshExport {
    var vertices: [SIMD3<Float>] = []
    /// 3 indices par face (0-based, dans `vertices`).
    var faces: [UInt32] = []
    /// Classe ARKit par face : 0 aucune, 1 mur, 2 sol, 3 plafond, 4 table, 5 siège, 6 fenêtre, 7 porte.
    var faceClass: [UInt8] = []

    var isEmpty: Bool { faces.isEmpty }

    static let classNames = ["autre", "mur", "sol", "plafond", "table", "siege", "fenetre", "porte"]
}

/// Écrit le dossier d'un enregistrement :
/// - scan.json   : format LidarPlan (métadonnées + toutes les cases + sol + trajet) → serveur / visionneuse
/// - meta.json   : métadonnées seules (liste de l'app)
/// - floor.csv   : une ligne par case du plan (tableur)
/// - points.ply  : barycentres des cases, colorés par hauteur (CloudCompare, MeshLab, Blender)
/// - mesh.obj    : maillage ARKit groupé par classe (mur, sol, porte, fenêtre…)
/// - preview.png : plan vu de dessus
enum ScanExporter {

    static let formatName = "lidarplan-scan"
    /// 2 : ajout de la grille fine des murs (`walls`). 3 : visées de piquets (`stakes`).
    /// Les versions 1 et 2 restent lisibles par la visionneuse.
    static let formatVersion = 3
    /// Une case n'est exportée que si elle a reçu au moins ce nombre de points (anti-bruit).
    static let minVoxelCount: UInt32 = 2

    /// Préfixe des dossiers en cours d'écriture (ignorés par la liste, nettoyés au lancement).
    static let partialPrefix = ".partial-"

    /// Écrit tout dans un dossier temporaire, meta.json en dernier, puis le renomme d'un coup :
    /// un enregistrement interrompu ne peut pas apparaître comme valide.
    /// Renvoie les métadonnées réellement écrites (compteurs = entrées présentes dans les fichiers).
    @discardableResult
    static func write(meta inputMeta: ScanMeta, grid: VoxelGrid, walls: WallGrid? = nil, snapshot: GridSnapshot,
                      trajectory: [SIMD4<Float>], mesh: MeshExport?, to folder: URL) throws -> ScanMeta {
        let fm = FileManager.default
        let tmp = folder.deletingLastPathComponent()
            .appendingPathComponent(partialPrefix + folder.lastPathComponent, isDirectory: true)
        try? fm.removeItem(at: tmp)
        try fm.createDirectory(at: tmp, withIntermediateDirectories: true)

        var meta = inputMeta.sanitized()
        var exported = 0
        grid.forEachLayer { _, _, l in if l.count >= minVoxelCount { exported += 1 } }
        meta.voxelCount = exported
        meta.columnCount = snapshot.columns.count
        meta.hasMesh = !(mesh?.isEmpty ?? true)
        if let walls {
            var n = 0
            walls.forEachCell { _, c in if c.isReliable { n += 1 } }
            meta.wallCell = walls.cellSize
            meta.wallCellCount = n
            meta.wallArea = walls.capturedArea()
        }

        do {
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let metaData = try encoder.encode(meta)

            try scanJSON(metaData: metaData, grid: grid, walls: walls, snapshot: snapshot, trajectory: trajectory,
                         stakes: meta.stakes ?? [])
                .write(to: tmp.appendingPathComponent("scan.json"))
            try floorCSV(snapshot: snapshot, referenceY: meta.referenceY)
                .write(to: tmp.appendingPathComponent("floor.csv"))
            try pointsPLY(grid: grid, snapshot: snapshot)
                .write(to: tmp.appendingPathComponent("points.ply"))
            if let mesh, !mesh.isEmpty {
                try meshOBJ(mesh).write(to: tmp.appendingPathComponent("mesh.obj"))
            }
            if let img = PlanRenderer.preview(from: snapshot), let png = PlanRenderer.pngData(img) {
                try png.write(to: tmp.appendingPathComponent("preview.png"))
            }
            try metaData.write(to: tmp.appendingPathComponent("meta.json"))
            if fm.fileExists(atPath: folder.path) { try fm.removeItem(at: folder) }
            try fm.moveItem(at: tmp, to: folder)
        } catch {
            try? fm.removeItem(at: tmp)
            throw error
        }
        return meta
    }

    @inline(__always)
    static func mm(_ v: Float) -> Int {
        let x = (v * 1000).rounded()
        return x.isFinite && abs(x) < 1e12 ? Int(x) : 0
    }

    /// scan.json — format compact, coordonnées en millimètres entiers.
    static func scanJSON(metaData: Data, grid: VoxelGrid, walls: WallGrid? = nil, snapshot: GridSnapshot,
                         trajectory: [SIMD4<Float>], stakes: [StakeObservation] = []) -> Data {
        var out = String()
        out.reserveCapacity(grid.voxelCount * 40 + snapshot.columns.count * 40 + (walls?.cellCount ?? 0) * 36 + 4096)
        out += "{\n\"format\":\"\(formatName)\",\n\"version\":\(formatVersion),\n"
        out += "\"units\":\"mm\",\n"
        out += "\"axes\":\"repere ARKit : y vertical vers le haut (gravite), x et z horizontaux, origine = debut du scan\",\n"
        out += "\"meta\":"
        out += String(decoding: metaData, as: UTF8.self)
        out += ",\n"

        // Cases : [i, tranche, k, nb_points, x_mm, y_mm, z_mm] — barycentre exact des points de la case.
        out += "\"voxel_fields\":[\"i\",\"layer\",\"k\",\"count\",\"x\",\"y\",\"z\"],\n\"voxels\":[\n"
        let cs = grid.params.cellSize, lh = grid.params.layerHeight
        var first = true
        grid.forEachLayer { i, k, l in
            guard l.count >= minVoxelCount else { return }
            let n = Float(l.count)
            let x = Float(i) * cs + l.sumX / n
            let y = Float(l.index) * lh + l.sumY / n
            let z = Float(k) * cs + l.sumZ / n
            if !first { out += ",\n" }
            first = false
            out += "[\(i),\(l.index),\(k),\(l.count),\(mm(x)),\(mm(y)),\(mm(z))]"
        }
        out += "\n],\n"

        // Sol : une entrée par case du plan.
        out += "\"floor_fields\":[\"i\",\"k\",\"x\",\"z\",\"floor_y\",\"count\",\"wall\",\"top_y\",\"structure\",\"wall_x\",\"wall_z\"],\n\"floor\":[\n"
        first = true
        for c in snapshot.columns {
            if !first { out += ",\n" }
            first = false
            out += "[\(c.i),\(c.k),\(mm(c.x)),\(mm(c.z)),\(mm(c.floorY)),\(c.floorCount),\(c.isWall ? 1 : 0),\(mm(c.topY)),\(mm(c.structureHeight)),\(mm(c.wallX)),\(mm(c.wallZ))]"
        }
        out += "\n],\n"

        // Murs (grille fine) : [x_mm, y_mm, z_mm, nb_points, nx·1000, nz·1000] — barycentre exact et normale
        // horizontale moyenne (orientée vers l'iPhone) de chaque cellule de surface verticale.
        if let walls {
            out += "\"wall_fields\":[\"x\",\"y\",\"z\",\"count\",\"nx\",\"nz\"],\n\"walls\":[\n"
            first = true
            walls.forEachCell { k, c in
                guard c.isReliable else { return }
                let p = WallGrid.centroid(key: k, c, size: walls.cellSize)
                let n = WallGrid.normal(c)
                if !first { out += ",\n" }
                first = false
                out += "[\(mm(p.x)),\(mm(p.y)),\(mm(p.z)),\(c.count),\(Int((n.x * 1000).rounded())),\(Int((n.y * 1000).rounded()))]"
            }
            out += "\n],\n"
        }

        // Piquets : [nom, x_mm, y_mm, z_mm, dispersion_mm (null si visée forcée), t_s] — une ligne par visée.
        if !stakes.isEmpty {
            out += "\"stake_fields\":[\"name\",\"x\",\"y\",\"z\",\"spread\",\"t_s\"],\n\"stakes\":[\n"
            out += stakes.map { s in
                let sp = s.spread.map { String(format: "%.1f", $0 * 1000) } ?? "null"
                let name = s.name.replacingOccurrences(of: "\\", with: "").replacingOccurrences(of: "\"", with: "")
                return "[\"\(name)\",\(mm(s.x)),\(mm(s.y)),\(mm(s.z)),\(sp),\(String(format: "%.1f", s.t))]"
            }.joined(separator: ",\n")
            out += "\n],\n"
        }

        // Trajet de la caméra : [t_ms, x, y, z].
        out += "\"trajectory_fields\":[\"t_ms\",\"x\",\"y\",\"z\"],\n\"trajectory\":["
        first = true
        for p in trajectory {
            if !first { out += "," }
            first = false
            out += "[\(Int((p.w * 1000).rounded())),\(mm(p.x)),\(mm(p.y)),\(mm(p.z))]"
        }
        out += "]\n}\n"
        return Data(out.utf8)
    }

    static func floorCSV(snapshot: GridSnapshot, referenceY: Float?) -> Data {
        var out = "i;k;x_m;z_m;sol_y_m;sol_relatif_m;points;mur;haut_m\n"
        let ref = referenceY ?? 0
        func f(_ v: Float) -> String { String(format: "%.3f", v) }
        for c in snapshot.columns {
            out += "\(c.i);\(c.k);\(f(c.x));\(f(c.z));\(f(c.floorY));\(referenceY == nil ? "" : f(c.floorY - ref));\(c.floorCount);\(c.isWall ? 1 : 0);\(f(c.topY))\n"
        }
        return Data(out.utf8)
    }

    /// PLY binaire : barycentres des cases, couleur selon la hauteur.
    static func pointsPLY(grid: VoxelGrid, snapshot: GridSnapshot) -> Data {
        let range = HeightColormap.range(for: snapshot)
        // Pour colorer tout le volume (murs compris) on étire la plage au-dessus du sol.
        let low = range.low, high = max(range.high, range.low + 0.5)
        let cs = grid.params.cellSize, lh = grid.params.layerHeight
        var body = Data()
        var count = 0
        body.reserveCapacity(grid.voxelCount * 15)
        grid.forEachLayer { i, k, l in
            guard l.count >= minVoxelCount else { return }
            let n = Float(l.count)
            var x = Float(i) * cs + l.sumX / n
            var y = Float(l.index) * lh + l.sumY / n
            var z = Float(k) * cs + l.sumZ / n
            let c = HeightColormap.color((y - low) / (high - low))
            withUnsafeBytes(of: &x) { body.append(contentsOf: $0) }
            withUnsafeBytes(of: &y) { body.append(contentsOf: $0) }
            withUnsafeBytes(of: &z) { body.append(contentsOf: $0) }
            body.append(contentsOf: [c.r, c.g, c.b])
            count += 1
        }
        var header = "ply\nformat binary_little_endian 1.0\n"
        header += "comment LidarPlan - barycentres des cases, metres, repere ARKit (y vertical)\n"
        header += "element vertex \(count)\nproperty float x\nproperty float y\nproperty float z\n"
        header += "property uchar red\nproperty uchar green\nproperty uchar blue\nend_header\n"
        var data = Data(header.utf8)
        data.append(body)
        return data
    }

    /// OBJ du maillage ARKit, une section `g` par classe (mur, sol, porte, fenêtre…).
    static func meshOBJ(_ m: MeshExport) -> Data {
        var out = String()
        out.reserveCapacity(m.vertices.count * 32 + m.faces.count * 12)
        out += "# LidarPlan - maillage ARKit, metres, repere ARKit (y vertical)\n"
        for v in m.vertices {
            out += "v \(String(format: "%.4f %.4f %.4f", v.x, v.y, v.z))\n"
        }
        let faceCount = m.faces.count / 3
        var order = Array(0..<faceCount)
        if m.faceClass.count == faceCount {
            order.sort { m.faceClass[$0] < m.faceClass[$1] }
        }
        var currentClass = -1
        for f in order {
            let cls = m.faceClass.count == faceCount ? Int(m.faceClass[f]) : 0
            if cls != currentClass {
                currentClass = cls
                let name = cls < MeshExport.classNames.count ? MeshExport.classNames[cls] : "classe\(cls)"
                out += "g \(name)\n"
            }
            let a = m.faces[3 * f] + 1, b = m.faces[3 * f + 1] + 1, c = m.faces[3 * f + 2] + 1
            out += "f \(a) \(b) \(c)\n"
        }
        return Data(out.utf8)
    }
}
