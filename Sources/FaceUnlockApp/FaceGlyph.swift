import AppKit
import SwiftUI

/// The Face Unlock mark: a ring of rounded ticks around two eyes and a smile.
/// It replaces the SF Symbol "faceid", which Apple only allows for its own Face ID.
/// Geometry matches docs/brand/icon.svg (drawn on a 256 × 256 grid).
struct FaceGlyph: View {
    /// Fewer ticks read better at menu bar sizes.
    var ticks: Int = 28
    /// Hides the ring and keeps just the face (used inside the scan ring).
    var showsRing: Bool = true
    var lineScale: CGFloat = 1

    var body: some View {
        Canvas { context, size in
            let side = min(size.width, size.height)
            let origin = CGPoint(x: (size.width - side) / 2, y: (size.height - side) / 2)
            let geometry = FaceGlyphGeometry(side: side, origin: origin, ticks: ticks, lineScale: lineScale)
            let shading = GraphicsContext.Shading.foreground
            if showsRing {
                context.stroke(geometry.ring, with: shading,
                               style: StrokeStyle(lineWidth: geometry.tickWidth, lineCap: .round))
            }
            context.fill(geometry.eyes, with: shading)
            context.stroke(geometry.smile, with: shading,
                           style: StrokeStyle(lineWidth: geometry.smileWidth, lineCap: .round))
        }
        .aspectRatio(1, contentMode: .fit)
        .accessibilityHidden(true)
    }

    /// A template image for the menu bar (macOS tints it for light and dark bars).
    static func menuBarImage(pointSize: CGFloat = 18, dimmed: Bool = false) -> NSImage {
        let image = NSImage(size: NSSize(width: pointSize, height: pointSize), flipped: true) { rect in
            // Template images keep only alpha; 0.55 reads as "off" without vanishing.
            NSColor.black.withAlphaComponent(dimmed ? 0.55 : 1).set()
            // Fewer, heavier ticks so the ring stays crisp at 18 pt (36 px on Retina).
            FaceGlyphGeometry(side: rect.width, origin: .zero, ticks: 12, lineScale: 1.7).drawWithAppKit()
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "Face Unlock"
        return image
    }
}

/// The glyph's paths, in the unflipped (y down) coordinate space SwiftUI uses.
struct FaceGlyphGeometry {
    let side: CGFloat
    let origin: CGPoint
    let ticks: Int
    let lineScale: CGFloat

    private var k: CGFloat { side / 256 }
    private func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: origin.x + x * k, y: origin.y + y * k) }

    var tickWidth: CGFloat { 10.8 * k * lineScale * (28 / CGFloat(max(ticks, 1))).squareRoot() }
    var smileWidth: CGFloat { 12 * k * lineScale }

    var ring: Path {
        var path = Path()
        for i in 0..<ticks {
            let a = CGFloat(i) / CGFloat(ticks) * 2 * .pi - .pi / 2
            let inner: CGFloat = 92.4, outer: CGFloat = 112.8
            path.move(to: p(128 + inner * cos(a), 128 + inner * sin(a)))
            path.addLine(to: p(128 + outer * cos(a), 128 + outer * sin(a)))
        }
        return path
    }

    var eyes: Path {
        var path = Path()
        for x in [CGFloat(93.8), 149.0] {
            let r = CGRect(x: origin.x + x * k, y: origin.y + 99.2 * k, width: 13.2 * k, height: 31.2 * k)
            path.addRoundedRect(in: r, cornerSize: CGSize(width: 6.6 * k, height: 6.6 * k))
        }
        return path
    }

    var smile: Path {
        var path = Path()
        path.move(to: p(94.4, 148.4))
        path.addQuadCurve(to: p(161.6, 148.4), control: p(128, 179.6))
        return path
    }

    /// Draws into the current AppKit context (which must be flipped, y down).
    func drawWithAppKit() {
        let ringPath = NSBezierPath(cgPath: ring.cgPath)
        ringPath.lineWidth = tickWidth
        ringPath.lineCapStyle = .round
        ringPath.stroke()
        NSBezierPath(cgPath: eyes.cgPath).fill()
        let smilePath = NSBezierPath(cgPath: smile.cgPath)
        smilePath.lineWidth = smileWidth
        smilePath.lineCapStyle = .round
        smilePath.stroke()
    }
}
