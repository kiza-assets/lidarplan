import Foundation
import simd

/// Copie autonome d'une image de profondeur LiDAR et de la pose de la caméra.
/// On copie les données hors de l'ARFrame pour ne jamais la retenir (ARKit la recycle).
struct DepthFrame {
    var width: Int
    var height: Int
    /// Profondeur en mètres, distance le long de l'axe optique (ligne par ligne).
    var depth: [Float]
    /// Confiance ARKit : 0 basse, 1 moyenne, 2 haute.
    var confidence: [UInt8]
    /// Intrinsèques de la caméra pour l'image couleur (imageWidth × imageHeight).
    var intrinsics: simd_float3x3
    var imageWidth: Float
    var imageHeight: Float
    /// Caméra → monde (repère ARKit : la caméra regarde vers son -Z, son +Y est en haut de l'image).
    var cameraTransform: simd_float4x4
    var timestamp: TimeInterval
}

struct IntegrationSettings: Codable, Equatable {
    /// 2 = haute confiance seulement (précis), 1 = moyenne et haute (plus de couverture).
    var minConfidence: UInt8 = 2
    var minRange: Float = 0.30
    var maxRange: Float = 3.5
    /// On prend 1 pixel de profondeur sur `stride` dans chaque direction.
    var stride: Int = 2
    /// Rejet des « pixels volants » sur les arêtes : écart relatif max avec les voisins.
    var edgeThreshold: Float = 0.05
}

enum DepthIntegrator {

    /// Projette un pixel de profondeur dans le repère monde.
    @inline(__always)
    static func worldPoint(px: Int, py: Int, depth d: Float,
                           fx: Float, fy: Float, cx: Float, cy: Float,
                           sx: Float, sy: Float, transform t: simd_float4x4) -> SIMD3<Float> {
        // Centre du pixel de profondeur exprimé en pixels de l'image couleur.
        let u = (Float(px) + 0.5) * sx
        let v = (Float(py) + 0.5) * sy
        // Repère image (x à droite, y vers le bas, z devant) → repère caméra ARKit (y haut, -z devant).
        let xc = (u - cx) / fx * d
        let yc = (v - cy) / fy * d
        let w = t * SIMD4<Float>(xc, -yc, -d, 1)
        return SIMD3<Float>(w.x, w.y, w.z)
    }

    /// Ajoute les points d'une image de profondeur à la grille. Renvoie le nombre de points retenus.
    @discardableResult
    static func integrate(_ f: DepthFrame, into grid: VoxelGrid, settings s: IntegrationSettings) -> Int {
        let fx = f.intrinsics[0][0], fy = f.intrinsics[1][1]
        let cx = f.intrinsics[2][0], cy = f.intrinsics[2][1]
        guard fx > 0, fy > 0, f.width > 2, f.height > 2,
              f.depth.count == f.width * f.height,
              f.confidence.count == f.width * f.height else { return 0 }
        let sx = f.imageWidth / Float(f.width)
        let sy = f.imageHeight / Float(f.height)
        let w = f.width, h = f.height
        let step = max(1, s.stride)
        var added = 0

        f.depth.withUnsafeBufferPointer { D in
            f.confidence.withUnsafeBufferPointer { C in
                var y = 1
                while y < h - 1 {
                    var x = 1
                    while x < w - 1 {
                        let idx = y * w + x
                        let d = D[idx]
                        if C[idx] >= s.minConfidence, d > s.minRange, d < s.maxRange, d.isFinite {
                            let lim = s.edgeThreshold * d
                            if abs(D[idx - 1] - d) <= lim, abs(D[idx + 1] - d) <= lim,
                               abs(D[idx - w] - d) <= lim, abs(D[idx + w] - d) <= lim {
                                let p = worldPoint(px: x, py: y, depth: d, fx: fx, fy: fy, cx: cx, cy: cy,
                                                   sx: sx, sy: sy, transform: f.cameraTransform)
                                grid.add(p)
                                added += 1
                            }
                        }
                        x += step
                    }
                    y += step
                }
            }
        }
        return added
    }

    /// Point visé au centre de l'écran : médiane des profondeurs fiables d'une petite fenêtre centrale.
    static func centerPoint(_ f: DepthFrame, radius: Int = 3) -> SIMD3<Float>? {
        let fx = f.intrinsics[0][0], fy = f.intrinsics[1][1]
        let cx = f.intrinsics[2][0], cy = f.intrinsics[2][1]
        guard fx > 0, fy > 0, f.depth.count == f.width * f.height else { return nil }
        let mx = f.width / 2, my = f.height / 2
        var samples: [Float] = []
        for y in max(0, my - radius)...min(f.height - 1, my + radius) {
            for x in max(0, mx - radius)...min(f.width - 1, mx + radius) {
                let idx = y * f.width + x
                let d = f.depth[idx]
                if f.confidence[idx] >= 1, d > 0.1, d < 6, d.isFinite { samples.append(d) }
            }
        }
        guard samples.count >= 5 else { return nil }
        samples.sort()
        let d = samples[samples.count / 2]
        // Centre géométrique exact de l'image.
        let u = f.imageWidth / 2, v = f.imageHeight / 2
        let xc = (u - cx) / fx * d
        let yc = (v - cy) / fy * d
        let w = f.cameraTransform * SIMD4<Float>(xc, -yc, -d, 1)
        return SIMD3<Float>(w.x, w.y, w.z)
    }
}

/// Filtre de mouvement : on n'intègre pas les images prises pendant un mouvement trop brusque
/// (flou, décalage entre la profondeur et la pose).
struct MotionGate {
    var maxAngularSpeed: Float = 1.5   // rad/s
    var maxLinearSpeed: Float = 1.2    // m/s
    private var lastTransform: simd_float4x4?
    private var lastTime: TimeInterval = 0

    init(maxAngularSpeed: Float = 1.5, maxLinearSpeed: Float = 1.2) {
        self.maxAngularSpeed = maxAngularSpeed
        self.maxLinearSpeed = maxLinearSpeed
    }

    /// Oublie la dernière pose (après une interruption ou une relocalisation, la vitesse calculée
    /// sur un long intervalle n'aurait pas de sens).
    mutating func reset() { lastTransform = nil }

    /// Renvoie true si l'image peut être intégrée. Met à jour la référence dans tous les cas.
    mutating func accept(transform t: simd_float4x4, time: TimeInterval) -> Bool {
        defer { lastTransform = t; lastTime = time }
        guard let prev = lastTransform else { return true }
        let dt = Float(time - lastTime)
        guard dt > 0.001 else { return false }
        let p0 = SIMD3<Float>(prev.columns.3.x, prev.columns.3.y, prev.columns.3.z)
        let p1 = SIMD3<Float>(t.columns.3.x, t.columns.3.y, t.columns.3.z)
        let linear = simd_length(p1 - p0) / dt
        let q0 = simd_quatf(prev), q1 = simd_quatf(t)
        let dq = q1 * q0.inverse
        let angle = 2 * acos(min(1, abs(dq.real)))
        let angular = angle / dt
        return linear <= maxLinearSpeed && angular <= maxAngularSpeed
    }
}
