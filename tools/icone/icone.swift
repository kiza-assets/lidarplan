// Icône LidarPlan (1024 × 1024, opaque) : fouille vue de dessus en courbes de niveau, croix de visée, point 0.
// Régénérer sur un Mac : swiftc -O tools/icone/icone.swift -o /tmp/icone && /tmp/icone ios/LidarPlan/Assets.xcassets/AppIcon.appiconset/AppIcon.png
import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

let S = 1024
let out = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "AppIcon.png"
let cs = CGColorSpace(name: CGColorSpace.sRGB)!
let ctx = CGContext(data: nil, width: S, height: S, bitsPerComponent: 8, bytesPerRow: 0, space: cs,
                    bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
func col(_ hex: UInt32, _ a: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat((hex >> 16) & 255) / 255, green: CGFloat((hex >> 8) & 255) / 255,
            blue: CGFloat(hex & 255) / 255, alpha: a)
}
func rr(_ cx: CGFloat, _ cy: CGFloat, _ w: CGFloat, _ h: CGFloat, _ r: CGFloat) -> CGPath {
    CGPath(roundedRect: CGRect(x: cx - w / 2, y: cy - h / 2, width: w, height: h), cornerWidth: r, cornerHeight: r, transform: nil)
}

// Fond : bleu nuit en dégradé.
let grad = CGGradient(colorsSpace: cs, colors: [col(0x174A78), col(0x08172A)] as CFArray, locations: [0, 1])!
ctx.drawLinearGradient(grad, start: CGPoint(x: 0, y: CGFloat(S)), end: CGPoint(x: 0, y: 0), options: [])

// Semis de points LiDAR.
ctx.setFillColor(col(0xFFFFFF, 0.08))
var y: CGFloat = 26
while y < CGFloat(S) {
    var x: CGFloat = 26
    while x < CGFloat(S) { ctx.fillEllipse(in: CGRect(x: x - 3.5, y: y - 3.5, width: 7, height: 7)); x += 46 }
    y += 46
}

// Courbes de niveau de la fouille : un peu décalées, comme une paroi en biseau jamais droite.
let cx: CGFloat = 512, cy: CGFloat = 500
ctx.setLineJoin(.round)
ctx.setLineWidth(36)
// Bord du haut (orange) net comme un plan ; parois (vert d'eau, bleu) irrégulières comme la terre creusée.
ctx.addPath(rr(cx, cy, 730, 548, 96))
ctx.setStrokeColor(col(0xFFA62B))
ctx.strokePath()
/// Contour en « squircle » (|x/a|^n + |y/b|^n = 1) déformé de quelques pixels, fermé.
func terre(_ ox: CGFloat, _ oy: CGFloat, _ a: CGFloat, _ b: CGFloat, _ amp: CGFloat, _ phase: CGFloat) -> CGPath {
    let path = CGMutablePath(), n: CGFloat = 4.2, N = 720
    for i in 0...N {
        let t = CGFloat(i) / CGFloat(N) * 2 * .pi
        let c = cos(t), s = sin(t)
        var x = a * (c < 0 ? -1 : 1) * pow(abs(c), 2 / n)
        var y = b * (s < 0 ? -1 : 1) * pow(abs(s), 2 / n)
        let len = max(1, (x * x + y * y).squareRoot())
        let d = amp * (sin(3 * t + phase) + 0.55 * sin(7 * t + 2.1 * phase) + 0.3 * sin(11 * t + phase / 2))
        x += x / len * d; y += y / len * d
        let pt = CGPoint(x: ox + x, y: oy + y)
        if i == 0 { path.move(to: pt) } else { path.addLine(to: pt) }
    }
    path.closeSubpath()
    return path
}
ctx.addPath(terre(cx + 14, cy - 12, 283, 202, 9, 0.7))
ctx.setStrokeColor(col(0x2EC4B6))
ctx.strokePath()
ctx.addPath(terre(cx + 26, cy - 22, 201, 132, 8, 2.4))
ctx.setStrokeColor(col(0x4D96FF))
ctx.strokePath()
// Fond de la fouille.
ctx.addPath(terre(cx + 34, cy - 28, 128, 62, 5, 4.0))
ctx.setFillColor(col(0x4D96FF, 0.28))
ctx.fillPath()

// Croix de visée (comme dans l'app).
let rc = CGPoint(x: cx + 34, y: cy - 28)
ctx.setStrokeColor(col(0xFFFFFF))
ctx.setLineWidth(20)
ctx.strokeEllipse(in: CGRect(x: rc.x - 82, y: rc.y - 82, width: 164, height: 164))
ctx.setLineCap(.round)
for (ax, ay) in [(1, 0), (-1, 0), (0, 1), (0, -1)] as [(CGFloat, CGFloat)] {
    ctx.move(to: CGPoint(x: rc.x + ax * 120, y: rc.y + ay * 120))
    ctx.addLine(to: CGPoint(x: rc.x + ax * 44, y: rc.y + ay * 44))
}
ctx.strokePath()
ctx.setFillColor(col(0xFFFFFF))
ctx.fillEllipse(in: CGRect(x: rc.x - 15, y: rc.y - 15, width: 30, height: 30))

// Point 0 rouge sur l'angle haut gauche du bord.
let x0 = cx - 365 + 96, y0 = cy + 274 - 96
let z = CGPoint(x: x0 - 96 * 0.7071, y: y0 + 96 * 0.7071)
ctx.setFillColor(col(0xFFFFFF))
ctx.fillEllipse(in: CGRect(x: z.x - 52, y: z.y - 52, width: 104, height: 104))
ctx.setFillColor(col(0xE63946))
ctx.fillEllipse(in: CGRect(x: z.x - 38, y: z.y - 38, width: 76, height: 76))

let img = ctx.makeImage()!
let dest = CGImageDestinationCreateWithURL(URL(fileURLWithPath: out) as CFURL, UTType.png.identifier as CFString, 1, nil)!
CGImageDestinationAddImage(dest, img, nil)
print(CGImageDestinationFinalize(dest) ? "écrit \(out)" : "échec")
