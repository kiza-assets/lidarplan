import ARKit
import simd

extension DepthFrame {
    /// Copie la profondeur LiDAR et la pose d'une ARFrame (sans retenir l'ARFrame).
    init?(frame: ARFrame) {
        guard let sceneDepth = frame.sceneDepth, let confMap = sceneDepth.confidenceMap else { return nil }
        let depthMap = sceneDepth.depthMap
        let w = CVPixelBufferGetWidth(depthMap), h = CVPixelBufferGetHeight(depthMap)
        guard w > 0, h > 0,
              CVPixelBufferGetWidth(confMap) == w, CVPixelBufferGetHeight(confMap) == h,
              CVPixelBufferGetPixelFormatType(depthMap) == kCVPixelFormatType_DepthFloat32 else { return nil }

        CVPixelBufferLockBaseAddress(depthMap, .readOnly)
        CVPixelBufferLockBaseAddress(confMap, .readOnly)
        defer {
            CVPixelBufferUnlockBaseAddress(depthMap, .readOnly)
            CVPixelBufferUnlockBaseAddress(confMap, .readOnly)
        }
        guard let dBase = CVPixelBufferGetBaseAddress(depthMap),
              let cBase = CVPixelBufferGetBaseAddress(confMap) else { return nil }
        let dRow = CVPixelBufferGetBytesPerRow(depthMap)
        let cRow = CVPixelBufferGetBytesPerRow(confMap)

        var depth = [Float](repeating: 0, count: w * h)
        var conf = [UInt8](repeating: 0, count: w * h)
        depth.withUnsafeMutableBufferPointer { dst in
            for y in 0..<h {
                let src = dBase.advanced(by: y * dRow).assumingMemoryBound(to: Float.self)
                (dst.baseAddress! + y * w).update(from: src, count: w)
            }
        }
        conf.withUnsafeMutableBufferPointer { dst in
            for y in 0..<h {
                let src = cBase.advanced(by: y * cRow).assumingMemoryBound(to: UInt8.self)
                (dst.baseAddress! + y * w).update(from: src, count: w)
            }
        }
        let res = frame.camera.imageResolution
        self.init(width: w, height: h, depth: depth, confidence: conf,
                  intrinsics: frame.camera.intrinsics,
                  imageWidth: Float(res.width), imageHeight: Float(res.height),
                  cameraTransform: frame.camera.transform, timestamp: frame.timestamp)
    }
}

extension DepthFrame {
    /// Pourquoi une ARFrame n'a pas de profondeur exploitable (pour le diagnostic).
    static func status(of frame: ARFrame) -> String {
        guard let sceneDepth = frame.sceneDepth else { return "profondeur absente" }
        guard let conf = sceneDepth.confidenceMap else { return "confiance absente" }
        let d = sceneDepth.depthMap
        return "prof \(CVPixelBufferGetWidth(d))×\(CVPixelBufferGetHeight(d)) \(fourCC(CVPixelBufferGetPixelFormatType(d)))"
            + ", conf \(CVPixelBufferGetWidth(conf))×\(CVPixelBufferGetHeight(conf)) \(fourCC(CVPixelBufferGetPixelFormatType(conf)))"
    }

    private static func fourCC(_ v: OSType) -> String {
        let bytes = [24, 16, 8, 0].map { UInt8((v >> $0) & 0xFF) }
        guard bytes.allSatisfy({ (32...126).contains($0) }) else { return "\(v)" }
        return "'" + String(decoding: bytes, as: UTF8.self) + "'"
    }
}

extension MeshExport {
    /// Met à plat (repère monde) le maillage de reconstruction ARKit. À appeler sur la file principale.
    init(anchors: [ARMeshAnchor]) {
        self.init()
        let totalVertices = anchors.reduce(0) { $0 + $1.geometry.vertices.count }
        let totalFaces = anchors.reduce(0) { $0 + $1.geometry.faces.count }
        vertices.reserveCapacity(totalVertices)
        faces.reserveCapacity(totalFaces * 3)
        faceClass.reserveCapacity(totalFaces)
        for anchor in anchors {
            let g = anchor.geometry
            let t = anchor.transform
            let base = UInt32(vertices.count)

            let vs = g.vertices
            let vPtr = vs.buffer.contents()
            for n in 0..<vs.count {
                let p = vPtr.advanced(by: vs.offset + vs.stride * n).assumingMemoryBound(to: Float.self)
                let w = t * SIMD4<Float>(p[0], p[1], p[2], 1)
                vertices.append(SIMD3<Float>(w.x, w.y, w.z))
            }

            let fs = g.faces
            guard fs.indexCountPerPrimitive == 3 else { continue }
            let fPtr = fs.buffer.contents()
            for n in 0..<(fs.count * 3) {
                let idx: UInt32
                if fs.bytesPerIndex == 4 {
                    idx = fPtr.advanced(by: n * 4).assumingMemoryBound(to: UInt32.self).pointee
                } else {
                    idx = UInt32(fPtr.advanced(by: n * 2).assumingMemoryBound(to: UInt16.self).pointee)
                }
                faces.append(base + idx)
            }

            if let cls = g.classification, cls.count == fs.count {
                let cPtr = cls.buffer.contents()
                for n in 0..<fs.count {
                    faceClass.append(cPtr.advanced(by: cls.offset + cls.stride * n)
                        .assumingMemoryBound(to: UInt8.self).pointee)
                }
            } else {
                faceClass.append(contentsOf: [UInt8](repeating: 0, count: fs.count))
            }
        }
    }
}

enum DeviceInfo {
    static var model: String {
        var sys = utsname()
        uname(&sys)
        return withUnsafeBytes(of: &sys.machine) { raw in
            String(decoding: raw.prefix(while: { $0 != 0 }), as: UTF8.self)
        }
    }

    static var appVersion: String {
        let v = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
        let b = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?"
        return "\(v) (\(b))"
    }

    static var supportsLiDAR: Bool {
        ARWorldTrackingConfiguration.isSupported &&
            ARWorldTrackingConfiguration.supportsFrameSemantics(.sceneDepth)
    }
}
