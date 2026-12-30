// The menu bar's version of the app icon (0.11.0): the same bubble and bars, drawn for 18 points,
// with fewer spikes and thicker bars than app/icon/make_icon.swift so it stays clear that small.
//
// A template image: macOS colors it to suit the menu bar.

import AppKit

enum MenuBarMark {
    enum State: Equatable {
        case idle, speaking, muted
    }

    static let size = NSSize(width: 20, height: 18)

    /// Bar heights in points, left to right. At rest they're short and even.
    static let resting: [CGFloat] = [2.4, 2.4, 2.4]
    /// Speaking without motion (Reduce Motion): the app icon's own shape.
    static let still: [CGFloat] = [3.8, 7.6, 4.8]
    static let barRange: ClosedRange<CGFloat> = 2.4...8

    /// After this many seconds the bounce is back where it began, so it can repeat without a jump.
    static let loop: TimeInterval = 6

    /// Bar heights `seconds` into speaking: each bar mixes two waves, so they bounce like a voice
    /// rather than in step. The waves fit 7 and 11 times into the loop.
    static func bouncing(at seconds: TimeInterval) -> [CGFloat] {
        (0..<3).map { bar in
            let i = Double(bar)
            let turn = seconds / loop * 2 * .pi
            let wave = 0.5 + 0.3 * sin(turn * 7 + i * 1.9) + 0.2 * sin(turn * 11 + i * 4.1)
            return barRange.lowerBound + CGFloat(wave) * (barRange.upperBound - barRange.lowerBound)
        }
    }

    static func image(bars: [CGFloat] = resting, muted: Bool = false) -> NSImage {
        let image = NSImage(size: size, flipped: true) { _ in
            NSColor.black.setFill()
            bubble.fill()
            guard let context = NSGraphicsContext.current else { return false }
            // The bars, and the slash's edges, are holes.
            context.compositingOperation = .destinationOut
            // The slash crosses where the bars would be, so a muted bubble has none.
            for bar in barRects(muted ? [] : bars) {
                NSBezierPath(roundedRect: bar, xRadius: barWidth / 2, yRadius: barWidth / 2).fill()
            }
            if muted {
                slash(width: 4).stroke()
                context.compositingOperation = .sourceOver
                slash(width: 1.7).stroke()
            }
            return true
        }
        image.isTemplate = true
        return image
    }

    /// One loop of the bounce, as masks to lay over the bubble without bars: opaque except where the
    /// bars are. Top and bottom are alike, so it doesn't matter which way up a layer draws them.
    static func bouncingMasks(perSecond: Int) -> [CGImage] {
        let scale: CGFloat = 2
        return (0..<Int(loop) * perSecond).compactMap { frame in
            guard let context = CGContext(data: nil, width: Int(size.width * scale), height: Int(size.height * scale),
                                          bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
            context.scaleBy(x: scale, y: scale)
            context.setFillColor(CGColor(gray: 0, alpha: 1))
            context.fill(CGRect(origin: .zero, size: size))
            context.setBlendMode(.clear)
            for bar in barRects(bouncing(at: Double(frame) / Double(perSecond))) {
                context.addPath(CGPath(roundedRect: bar, cornerWidth: barWidth / 2, cornerHeight: barWidth / 2, transform: nil))
            }
            context.fillPath()
            return context.makeImage()
        }
    }

    private static func barRects(_ heights: [CGFloat]) -> [CGRect] {
        zip(barCenters, heights).map { x, height in
            CGRect(x: x - barWidth / 2, y: center.y - height / 2, width: barWidth, height: height)
        }
    }

    // MARK: Shape, in points from the top left

    /// Halfway down the image, which `bouncingMasks` relies on.
    private static let center = CGPoint(x: 10.2, y: 9)
    private static let barWidth: CGFloat = 2.1
    private static let barCenters: [CGFloat] = [6.7, 10.2, 13.7]

    private static func slash(width: CGFloat) -> NSBezierPath {
        let line = NSBezierPath()
        line.move(to: NSPoint(x: 3.4, y: 2))
        line.line(to: NSPoint(x: 17, y: 16))
        line.lineWidth = width
        line.lineCapStyle = .round
        NSColor.black.setStroke()
        return line
    }

    /// Eight spikes; the one at the lower left is longer, as the bubble's tail.
    private static let bubble: NSBezierPath = {
        let spikes = 8, tail = 5
        var corners: [CGPoint] = []
        for i in 0..<(spikes * 2) {
            let angle = CGFloat(i) * .pi / CGFloat(spikes) - .pi / 2
            let isTail = i == tail * 2
            let radius: CGFloat = isTail ? 11.6 : i.isMultiple(of: 2) ? 9 : 6.3
            let turn: CGFloat = isTail ? 0.12 : 0
            corners.append(CGPoint(x: center.x + radius * cos(angle + turn), y: center.y + radius * sin(angle + turn)))
        }
        let path = NSBezierPath()
        for (i, corner) in corners.enumerated() {
            func towards(_ other: CGPoint) -> CGPoint {
                let length = hypot(other.x - corner.x, other.y - corner.y)
                let t = min(0.7, length * 0.45) / length
                return CGPoint(x: corner.x + (other.x - corner.x) * t, y: corner.y + (other.y - corner.y) * t)
            }
            let start = towards(corners[(i + corners.count - 1) % corners.count])
            let end = towards(corners[(i + 1) % corners.count])
            i == 0 ? path.move(to: start) : path.line(to: start)
            // A quadratic curve through the corner, as the cubic NSBezierPath takes on every macOS.
            path.curve(to: end,
                       controlPoint1: CGPoint(x: start.x + (corner.x - start.x) * 2 / 3, y: start.y + (corner.y - start.y) * 2 / 3),
                       controlPoint2: CGPoint(x: end.x + (corner.x - end.x) * 2 / 3, y: end.y + (corner.y - end.y) * 2 / 3))
        }
        path.close()
        return path
    }()
}
