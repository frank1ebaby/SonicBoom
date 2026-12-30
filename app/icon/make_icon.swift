// Draws the Sonic Boom app icon (0.11.0): a "boom" chat bubble with three sound bars, which also look
// like a face.
//
//   swift app/icon/make_icon.swift <output.png>
//
// A 1024×1024 PNG on Apple's icon grid; scripts/make-icon.sh turns it into AppIcon.icns.

import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

// MARK: The design, in a 100 × 100 tile with the origin at the top left

let tileColor: UInt32 = 0x6A3DF0, bubbleColor: UInt32 = 0xFFFFFF, barColor: UInt32 = 0x3B1AA8

/// The bubble's outline: spikes and notches in turn; the ninth spike is the tail.
let corners: [CGPoint] = [
    (49.90, 10.52), (59.06, 22.19), (71.98, 16.46), (73.13, 30.83), (86.98, 32.60), (80.21, 45.63),
    (90.00, 55.10), (77.71, 62.92), (80.83, 76.67), (66.56, 74.79), (61.35, 88.13), (49.90, 79.79),
    (38.65, 88.13), (33.75, 75.42), (11.88, 83.75), (22.19, 62.92), (9.79, 55.10), (19.58, 45.63),
    (13.13, 32.60), (26.67, 30.83), (27.81, 16.46), (40.83, 22.19),
].map { CGPoint(x: $0.0, y: $0.1) }
let spikeRounding: CGFloat = 4.2, notchRounding: CGFloat = 2.6

/// The three bars: center x and height, all centered on `barsY`.
let bars: [(x: CGFloat, height: CGFloat)] = [(36.7, 14.8), (50, 34.6), (63.3, 20.4)]
let barsY: CGFloat = 49.9, barWidth: CGFloat = 6.6

let bubble: CGPath = {
    let path = CGMutablePath()
    for (i, corner) in corners.enumerated() {
        let rounding = i.isMultiple(of: 2) ? spikeRounding : notchRounding
        /// The point `rounding` away from this corner, towards `other`.
        func towards(_ other: CGPoint) -> CGPoint {
            let length = hypot(other.x - corner.x, other.y - corner.y)
            let t = min(rounding, length * 0.45) / length
            return CGPoint(x: corner.x + (other.x - corner.x) * t, y: corner.y + (other.y - corner.y) * t)
        }
        let start = towards(corners[(i + corners.count - 1) % corners.count])
        i == 0 ? path.move(to: start) : path.addLine(to: start)
        path.addQuadCurve(to: towards(corners[(i + 1) % corners.count]), control: corner)
    }
    path.closeSubpath()
    return path
}()

let barShapes: CGPath = {
    let path = CGMutablePath()
    for bar in bars {
        path.addRoundedRect(in: CGRect(x: bar.x - barWidth / 2, y: barsY - bar.height / 2, width: barWidth, height: bar.height),
                            cornerWidth: barWidth / 2, cornerHeight: barWidth / 2)
    }
    return path
}()

// MARK: Drawing
// Flat colors only. With a fade on the tile or a shadow under the bubble, macOS's Clear style makes the
// tile dark at small sizes and gray at large ones, so it would change as the Dock magnifies it.

let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!

func color(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(colorSpace: sRGB, components: [
        CGFloat((hex >> 16) & 0xFF) / 255, CGFloat((hex >> 8) & 0xFF) / 255,
        CGFloat(hex & 0xFF) / 255, alpha,
    ])!
}

func writePNG(to url: URL) -> Bool {
    let size = 1024
    let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                        space: sRGB, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    // Apple's grid: an 824 pt tile with a soft shadow, centered in 1024.
    let tile = CGRect(x: 100, y: 100, width: 824, height: 824)
    let plate = CGPath(roundedRect: tile, cornerWidth: 185.4, cornerHeight: 185.4, transform: nil)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -10), blur: 20, color: color(0x000000, 0.3))
    ctx.addPath(plate)
    ctx.setFillColor(color(tileColor))
    ctx.fillPath()
    ctx.restoreGState()

    // The design's y axis points down.
    ctx.translateBy(x: tile.minX, y: tile.maxY)
    ctx.scaleBy(x: tile.width / 100, y: -tile.height / 100)
    ctx.addPath(bubble)
    ctx.setFillColor(color(bubbleColor))
    ctx.fillPath()
    ctx.addPath(barShapes)
    ctx.setFillColor(color(barColor))
    ctx.fillPath()

    guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)
    else { return false }
    CGImageDestinationAddImage(destination, ctx.makeImage()!, nil)
    return CGImageDestinationFinalize(destination)
}

guard CommandLine.arguments.count == 2 else {
    FileHandle.standardError.write("usage: make_icon.swift <output.png>\n".data(using: .utf8)!)
    exit(2)
}
guard writePNG(to: URL(fileURLWithPath: CommandLine.arguments[1])) else { exit(1) }
