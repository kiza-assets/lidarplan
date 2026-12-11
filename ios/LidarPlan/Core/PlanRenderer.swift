import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

/// Palette des hauteurs : bleu (bas) → cyan → vert → jaune → rouge (haut).
enum HeightColormap {
    struct RGB { var r: UInt8; var g: UInt8; var b: UInt8 }

    private static let stops: [(Float, Float, Float, Float)] = [
        (0.00, 0.17, 0.25, 0.85),
        (0.25, 0.10, 0.70, 0.95),
        (0.50, 0.20, 0.80, 0.30),
        (0.75, 0.98, 0.85, 0.15),
        (1.00, 0.90, 0.20, 0.15),
    ]

    /// t dans [0, 1].
    static func color(_ t: Float) -> RGB {
        let x = min(1, max(0, t.isFinite ? t : 0.5))
        var a = stops[0], b = stops[stops.count - 1]
        for n in 0..<(stops.count - 1) where x >= stops[n].0 && x <= stops[n + 1].0 {
            a = stops[n]; b = stops[n + 1]; break
        }
        let span = max(0.0001, b.0 - a.0)
        let u = (x - a.0) / span
        func mix(_ p: Float, _ q: Float) -> UInt8 { UInt8(max(0, min(255, (p + (q - p) * u) * 255))) }
        return RGB(r: mix(a.1, b.1), g: mix(a.2, b.2), b: mix(a.3, b.3))
    }

    static let wall = RGB(r: 35, g: 35, b: 40)

    /// Plage de couleurs utilisée pour un instantané : percentiles 5–95 % du sol,
    /// élargie à 4 cm minimum (un sol plat reste d'une seule couleur).
    static func range(for s: GridSnapshot) -> (low: Float, high: Float) {
        var lo = s.floorLow, hi = s.floorHigh
        let minSpan: Float = 0.04
        if hi - lo < minSpan {
            let mid = (lo + hi) / 2
            lo = mid - minSpan / 2; hi = mid + minSpan / 2
        }
        return (lo, hi)
    }
}

enum PlanRenderer {

    /// Image du plan vu de dessus : 1 pixel = 1 case. X vers la droite, Z vers le bas.
    static func image(from s: GridSnapshot, low: Float, high: Float) -> CGImage? {
        guard !s.isEmpty else { return nil }
        let w = Int(s.maxI - s.minI + 1), h = Int(s.maxK - s.minK + 1)
        guard w > 0, h > 0, w * h < 16_000_000 else { return nil }
        var buf = [UInt8](repeating: 0, count: w * h * 4)
        let span = max(0.0001, high - low)
        for c in s.columns {
            let px = Int(c.i - s.minI), py = Int(c.k - s.minK)
            let o = (py * w + px) * 4
            let rgb = c.isWall ? HeightColormap.wall : HeightColormap.color((c.floorY - low) / span)
            buf[o] = rgb.r; buf[o + 1] = rgb.g; buf[o + 2] = rgb.b; buf[o + 3] = 255
        }
        let cs = CGColorSpaceCreateDeviceRGB()
        guard let provider = CGDataProvider(data: Data(buf) as CFData) else { return nil }
        return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4,
                       space: cs, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }

    /// Aperçu agrandi avec quadrillage au mètre et barre d'échelle (pour la liste et l'export).
    static func preview(from s: GridSnapshot, maxSide: Int = 1200) -> CGImage? {
        let range = HeightColormap.range(for: s)
        guard let small = image(from: s, low: range.low, high: range.high) else { return nil }
        let margin = 40
        let scale = max(1, min(16, maxSide / max(small.width, small.height)))
        let w = small.width * scale + 2 * margin
        let h = small.height * scale + 2 * margin + 30
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.interpolationQuality = .none
        // CoreGraphics a l'origine en bas : on dessine l'image en haut, au-dessus de la barre d'échelle.
        let imgRect = CGRect(x: margin, y: margin + 30, width: small.width * scale, height: small.height * scale)
        ctx.draw(small, in: imgRect)

        // Quadrillage tous les mètres.
        let pxPerMeter = CGFloat(scale) / CGFloat(s.params.cellSize)
        ctx.setStrokeColor(CGColor(red: 0, green: 0, blue: 0, alpha: 0.15))
        ctx.setLineWidth(1)
        let x0 = CGFloat(s.minI) * CGFloat(s.params.cellSize)
        let z0 = CGFloat(s.minK) * CGFloat(s.params.cellSize)
        var gx = (x0).rounded(.up)
        while CGFloat(gx - x0) * pxPerMeter < imgRect.width {
            let px = imgRect.minX + (gx - x0) * pxPerMeter
            ctx.move(to: CGPoint(x: px, y: imgRect.minY)); ctx.addLine(to: CGPoint(x: px, y: imgRect.maxY))
            gx += 1
        }
        var gz = (z0).rounded(.up)
        while CGFloat(gz - z0) * pxPerMeter < imgRect.height {
            let py = imgRect.maxY - (gz - z0) * pxPerMeter
            ctx.move(to: CGPoint(x: imgRect.minX, y: py)); ctx.addLine(to: CGPoint(x: imgRect.maxX, y: py))
            gz += 1
        }
        ctx.strokePath()

        // Barre d'échelle de 1 m.
        ctx.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1))
        ctx.fill(CGRect(x: CGFloat(margin), y: 18, width: pxPerMeter, height: 6))
        return ctx.makeImage()
    }

    static func pngData(_ image: CGImage) -> Data? {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data as CFMutableData, UTType.png.identifier as CFString, 1, nil)
        else { return nil }
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return data as Data
    }
}
