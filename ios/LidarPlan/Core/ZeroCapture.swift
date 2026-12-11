import Foundation
import simd

/// Prise du point 0 au départ du scan : on vise le point 0 à 30–60 cm et on ne bouge plus.
/// On garde une série de mesures du point visé qui se tiennent (±6 mm en hauteur, ±2 cm à plat) ;
/// au moindre écart la série repart de zéro. Après `needed` mesures, le 0 = médiane de la série.
struct ZeroCapture {
    static let needed = 15
    static let maxVerticalGap: Float = 0.006
    static let maxHorizontalGap: Float = 0.02
    static let minDistance: Float = 0.2
    static let maxDistance: Float = 1.2

    enum Step: Equatable {
        /// Pas de mesure exploitable : consigne à afficher, série remise à zéro.
        case hint(String)
        /// Série en cours : avancement (0…1) et consigne.
        case progress(Float, String)
        /// 0 pris : point (médiane) et dispersion des hauteurs (écart 10–90 %, mètres).
        case captured(SIMD3<Float>, spread: Float)
    }

    private(set) var samples: [SIMD3<Float>] = []
    /// Ce qu'on vise, pour les consignes (« ton point 0 », « le piquet B »).
    var target = "ton point 0"

    mutating func reset() { samples.removeAll() }

    /// Ajoute une mesure du point visé (nil si le LiDAR ne voit rien sous la croix).
    mutating func add(_ p: SIMD3<Float>?, camera: SIMD3<Float>) -> Step {
        guard let p else {
            reset()
            return .hint("Vise \(target) avec la croix, à 30–60 cm")
        }
        let dist = simd_length(p - camera)
        if dist > Self.maxDistance { reset(); return .hint("Rapproche-toi : \(Self.metres(dist)) m (idéal 30–60 cm)") }
        if dist < Self.minDistance { reset(); return .hint("Trop près : recule à 30 cm") }
        if !samples.isEmpty {
            let m = Self.median(samples)
            if abs(p.y - m.y) > Self.maxVerticalGap || simd_length(SIMD2(p.x - m.x, p.z - m.z)) > Self.maxHorizontalGap {
                samples.removeAll()
            }
        }
        samples.append(p)
        if samples.count >= Self.needed, let c = capture() { return c }
        return .progress(Float(samples.count) / Float(Self.needed), "Ne bouge plus… (\(Self.metres(dist)) m)")
    }

    /// Prend le 0 avec la série actuelle (au moins 5 mesures), puis la vide.
    mutating func capture(minimum: Int = 5) -> Step? {
        guard samples.count >= minimum else { return nil }
        let ys = samples.map(\.y).sorted()
        let n = ys.count
        let spread = ys[Int(Float(n - 1) * 0.9)] - ys[Int(Float(n - 1) * 0.1)]
        let m = Self.median(samples)
        samples.removeAll()
        return .captured(m, spread: spread)
    }

    /// Médiane composante par composante.
    static func median(_ v: [SIMD3<Float>]) -> SIMD3<Float> {
        func med(_ a: [Float]) -> Float { let s = a.sorted(); return s[s.count / 2] }
        return SIMD3(med(v.map(\.x)), med(v.map(\.y)), med(v.map(\.z)))
    }

    static func metres(_ v: Float) -> String {
        String(format: "%.2f", v).replacingOccurrences(of: ".", with: ",")
    }
}
