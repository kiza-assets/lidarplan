import Foundation
import RealityKit
import UIKit
import simd

/// Partie RealityKit du tapis (les données sont préparées dans Core/CarpetData.swift).
extension CarpetMeshData {
    @MainActor
    static func materials(opacity: Float = 0.55) -> [RealityKit.Material] {
        (0..<bandCount).map { n in
            let rgb = HeightColormap.color((Float(n) + 0.5) / Float(bandCount))
            let color = UIColor(red: CGFloat(rgb.r) / 255, green: CGFloat(rgb.g) / 255,
                                blue: CGFloat(rgb.b) / 255, alpha: 1)
            var m = UnlitMaterial(color: color)
            m.blending = .transparent(opacity: .init(floatLiteral: opacity))
            if #available(iOS 18.0, *) { m.faceCulling = .none }
            return m
        }
    }

    /// Matériaux du tapis des murs : 0 = bleu clair (peu de points, à repasser), 1 = bleu franc (bien vu).
    @MainActor
    static func wallMaterials() -> [RealityKit.Material] {
        [(UIColor(red: 0.55, green: 0.80, blue: 1.0, alpha: 1), Float(0.35)),
         (UIColor(red: 0.10, green: 0.40, blue: 0.95, alpha: 1), Float(0.55))].map { color, opacity in
            var m = UnlitMaterial(color: color)
            m.blending = .transparent(opacity: .init(floatLiteral: opacity))
            if #available(iOS 18.0, *) { m.faceCulling = .none }
            return m
        }
    }

    @MainActor
    func makeMesh() throws -> MeshResource? {
        guard !isEmpty else { return nil }
        var desc = MeshDescriptor(name: "tapis")
        desc.positions = MeshBuffers.Positions(positions)
        desc.primitives = .triangles(indices)
        desc.materials = .perFace(faceMaterials)
        return try MeshResource.generate(from: [desc])
    }
}

/// Piquet visé : boule et mât jaunes de 40 cm (le 0 est rouge).
@MainActor
func makeStakeMarker() -> Entity {
    let root = Entity()
    let yellow = UnlitMaterial(color: .systemYellow)
    let ball = ModelEntity(mesh: .generateSphere(radius: 0.015), materials: [yellow])
    let pole = ModelEntity(mesh: .generateBox(size: SIMD3<Float>(0.005, 0.40, 0.005)), materials: [yellow])
    pole.position = SIMD3<Float>(0, 0.20, 0)
    root.addChild(ball)
    root.addChild(pole)
    return root
}

/// Repère du point 0 en réalité augmentée : une bille rouge et un fin mât de 30 cm pour le retrouver de loin.
@MainActor
func makeZeroMarker() -> Entity {
    let root = Entity()
    let red = UnlitMaterial(color: .systemRed)
    let ball = ModelEntity(mesh: .generateSphere(radius: 0.012), materials: [red])
    let pole = ModelEntity(mesh: .generateBox(size: SIMD3<Float>(0.004, 0.30, 0.004)), materials: [red])
    pole.position = SIMD3<Float>(0, 0.15, 0)
    root.addChild(ball)
    root.addChild(pole)
    return root
}
