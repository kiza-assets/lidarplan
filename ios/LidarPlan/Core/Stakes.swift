import Foundation
import simd

/// Une visée de piquet pendant le scan : point visé (repère ARKit, mètres), dispersion des hauteurs de la série
/// (mètres, nil si la visée a été forcée) et temps d'enregistrement (secondes).
/// Un piquet peut être visé plusieurs fois : l'écart entre la première et la dernière visée mesure la dérive.
struct StakeObservation: Codable, Equatable {
    var name: String
    var x: Float
    var y: Float
    var z: Float
    var spread: Float?
    var t: Float

    init(name: String, point p: SIMD3<Float>, spread: Float?, t: Float) {
        self.name = name
        x = p.x; y = p.y; z = p.z
        self.spread = spread
        self.t = t
    }

    var point: SIMD3<Float> { SIMD3(x, y, z) }
    var isFinite: Bool { x.isFinite && y.isFinite && z.isFinite && t.isFinite && (spread?.isFinite ?? true) }
}

enum Stakes {
    static let letters: [String] = (65...90).map { String(Character(UnicodeScalar(UInt8($0)))) }

    /// Prochaine lettre libre (A, B, C…).
    static func nextName(_ obs: [StakeObservation]) -> String {
        letters.first { l in !obs.contains { $0.name == l } } ?? "P\(names(obs).count + 1)"
    }

    /// Noms dans l'ordre de la première visée.
    static func names(_ obs: [StakeObservation]) -> [String] {
        var seen: [String] = []
        for o in obs where !seen.contains(o.name) { seen.append(o.name) }
        return seen
    }

    struct Summary: Equatable {
        var name: String
        var first: StakeObservation
        var last: StakeObservation
        var count: Int
        /// Écart entre la première et la dernière visée (m) : la dérive du suivi à cet endroit.
        var drift: Float { simd_length(last.point - first.point) }
        var driftY: Float { last.y - first.y }
    }

    static func summary(_ obs: [StakeObservation]) -> [Summary] {
        names(obs).compactMap { n in
            let o = obs.filter { $0.name == n }
            guard let f = o.first, let l = o.last else { return nil }
            return Summary(name: n, first: f, last: l, count: o.count)
        }
    }
}
