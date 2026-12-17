// Draws the Sonic Boom app icon (1024×1024 PNG) with Core Graphics.
//
//   swift app/icon/make_icon.swift <output.png>
//
// Design: no plate of its own (macOS supplies one, glass in the Clear style); an orange
// starburst ("boom") with a white-hot core inside three cyan shock-wave rings.
// scripts/make-icon.sh turns the PNG into AppIcon.icns.

import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

let size = 1024
let canvas = CGFloat(size)
let center = CGPoint(x: canvas / 2, y: canvas / 2)
let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!

func color(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(colorSpace: sRGB, components: [
        CGFloat((hex >> 16) & 0xFF) / 255, CGFloat((hex >> 8) & 0xFF) / 255,
        CGFloat(hex & 0xFF) / 255, alpha,
    ])!
}

func gradient(_ stops: [(UInt32, CGFloat, CGFloat)]) -> CGGradient {
    CGGradient(colorsSpace: sRGB, colors: stops.map { color($0.0, $0.1) } as CFArray,
               locations: stops.map { $0.2 })!
}

/// Starburst whose spikes alternate between `outer` and `short` lengths, so it reads as an
/// explosion rather than a sun.
func star(points: Int, outer: CGFloat, short: CGFloat, inner: CGFloat, rotation: CGFloat) -> CGPath {
    let path = CGMutablePath()
    for i in 0..<(points * 2) {
        let radius = i.isMultiple(of: 2) ? (i.isMultiple(of: 4) ? outer : short) : inner
        let angle = rotation + CGFloat(i) * .pi / CGFloat(points)
        let point = CGPoint(x: center.x + radius * cos(angle), y: center.y + radius * sin(angle))
        i == 0 ? path.move(to: point) : path.addLine(to: point)
    }
    path.closeSubpath()
    return path
}

guard CommandLine.arguments.count == 2 else {
    FileHandle.standardError.write("usage: make_icon.swift <output.png>\n".data(using: .utf8)!)
    exit(2)
}

let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                    space: sRGB, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!

// No background plate: macOS puts this glyph on its own icon plate, which becomes glass in the
// Clear icon style, matching the system's apps. The glyph fills the canvas because macOS shrinks
// non-standard icons to fit its plate.

// Shock-wave rings: thinner and fainter as they travel outward.
let rings: [(radius: CGFloat, width: CGFloat, alpha: CGFloat)] = [
    (318, 28, 1.0), (410, 20, 0.7), (494, 14, 0.4),
]
for ring in rings {
    ctx.saveGState()
    ctx.setShadow(offset: .zero, blur: 10, color: color(0x5FD8FF, ring.alpha * 0.6))
    ctx.setStrokeColor(color(0x8FE8FF, ring.alpha))
    ctx.setLineWidth(ring.width)
    ctx.strokeEllipse(in: CGRect(x: center.x - ring.radius, y: center.y - ring.radius,
                                 width: ring.radius * 2, height: ring.radius * 2))
    ctx.restoreGState()
}

// Glow behind the burst.
ctx.drawRadialGradient(gradient([(0xFF8A2A, 0.35, 0), (0xFF5A1F, 0.0, 1)]),
                       startCenter: center, startRadius: 0, endCenter: center, endRadius: 300,
                       options: [])

// The boom: a spiky starburst, hot yellow at the centre, orange-red at the tips.
let burstRadius: CGFloat = 276
let burst = star(points: 14, outer: burstRadius, short: 194, inner: 122, rotation: .pi / 2)
ctx.saveGState()
ctx.setShadow(offset: .zero, blur: 18, color: color(0xFF6A1A, 0.6))
ctx.addPath(burst)
ctx.setFillColor(color(0xFF7A22))
ctx.fillPath()
ctx.restoreGState()

ctx.saveGState()
ctx.addPath(burst)
ctx.clip()
ctx.drawRadialGradient(gradient([(0xFFF6C8, 1, 0), (0xFFD23F, 1, 0.38), (0xFF8A1F, 1, 0.75),
                                 (0xF0461A, 1, 1)]),
                       startCenter: center, startRadius: 0, endCenter: center, endRadius: burstRadius,
                       options: [])
ctx.restoreGState()

// White-hot core.
ctx.saveGState()
ctx.setShadow(offset: .zero, blur: 16, color: color(0xFFFFFF, 0.8))
ctx.setFillColor(color(0xFFFDF2))
ctx.fillEllipse(in: CGRect(x: center.x - 76, y: center.y - 76, width: 152, height: 152))
ctx.restoreGState()

let url = URL(fileURLWithPath: CommandLine.arguments[1])
let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
CGImageDestinationAddImage(destination, ctx.makeImage()!, nil)
guard CGImageDestinationFinalize(destination) else { exit(1) }
print("Wrote \(url.path)")
