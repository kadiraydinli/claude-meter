import AppKit
import ClaudeMeterCore

/// Menu bar gauge, a vector port of `render_gauge()` in
/// claude-meter-tauri/src-tauri/src/tray.rs.
///
/// The Rust version rasterises a pixel buffer; here the same geometry is
/// stroked with `NSBezierPath` inside an `NSImage` drawing handler, so AppKit
/// re-renders it at whatever backing scale the screen has (crisp on Retina,
/// no @2x buffers to maintain).
enum GaugeIcon {
    /// Faint trace of the not-yet-filled part — legible on light and dark
    /// menu bars (TRACK = [128, 128, 128, 96] in tray.rs, 96/255 ≈ 38%).
    private static let track = NSColor(srgbRed: 128.0 / 255.0, green: 128.0 / 255.0, blue: 128.0 / 255.0, alpha: 96.0 / 255.0)
    /// CREAM position dot at the tip of the fill.
    private static let cream = NSColor(
        srgbRed: 245.0 / 255.0, green: 245.0 / 255.0, blue: 247.0 / 255.0, alpha: 1
    )

    /// Arc geometry in AppKit's y-up coordinates. tray.rs draws in y-down
    /// image space from 135° over a 270° span; mirrored vertically that is a
    /// clockwise sweep from 225° (bottom-left) to −45° (bottom-right), with
    /// the center likewise mirrored (0.54 → 0.46 of the height).
    private static let startAngle: CGFloat = 225
    private static let spanAngle: CGFloat = 270

    /// - Parameters:
    ///   - usedFraction: 0...1 used ratio; `nil` renders the empty track only.
    ///   - pointSize: edge length in points (the status bar wants ~18).
    static func image(usedFraction: Double?, pointSize: CGFloat = 18) -> NSImage {
        let fill = usedFraction.map { Swift.max(0, Swift.min(1, $0)) }
        let size = NSSize(width: pointSize, height: pointSize)

        let image = NSImage(size: size, flipped: false) { _ in
            let s = pointSize
            let center = NSPoint(x: s * 0.5, y: s * 0.46)
            let radius = s * 0.34
            let lineWidth = s * 0.14

            // Track: the full 270° sweep, always drawn underneath.
            let trackPath = NSBezierPath()
            trackPath.appendArc(
                withCenter: center,
                radius: radius,
                startAngle: startAngle,
                endAngle: startAngle - spanAngle,
                clockwise: true
            )
            trackPath.lineWidth = lineWidth
            trackPath.lineCapStyle = .round
            track.setStroke()
            trackPath.stroke()

            guard let fill else { return true }

            let color = HeatScale.color(usedFraction: fill).nsColor
            let tipAngle = startAngle - spanAngle * fill

            if fill <= 0.0001 {
                // A zero-length arc strokes to nothing; draw the rounded cap
                // itself so an unused gauge still shows its starting dot.
                let base = point(center: center, radius: radius, angle: startAngle)
                color.setFill()
                dot(at: base, radius: lineWidth / 2).fill()
            } else {
                let fillPath = NSBezierPath()
                fillPath.appendArc(
                    withCenter: center,
                    radius: radius,
                    startAngle: startAngle,
                    endAngle: tipAngle,
                    clockwise: true
                )
                fillPath.lineWidth = lineWidth
                fillPath.lineCapStyle = .round
                color.setStroke()
                fillPath.stroke()
            }

            // Cream position dot riding the tip of the fill.
            let tip = point(center: center, radius: radius, angle: tipAngle)
            cream.setFill()
            dot(at: tip, radius: lineWidth * 0.30).fill()

            return true
        }
        // The gauge is deliberately colored, not tinted by the menu bar.
        image.isTemplate = false
        return image
    }

    private static func point(center: NSPoint, radius: CGFloat, angle: CGFloat) -> NSPoint {
        let radians = angle * .pi / 180
        return NSPoint(x: center.x + radius * cos(radians), y: center.y + radius * sin(radians))
    }

    private static func dot(at p: NSPoint, radius: CGFloat) -> NSBezierPath {
        NSBezierPath(ovalIn: NSRect(x: p.x - radius, y: p.y - radius, width: radius * 2, height: radius * 2))
    }
}

extension RGBA {
    var nsColor: NSColor {
        NSColor(
            srgbRed: CGFloat(r) / 255.0,
            green: CGFloat(g) / 255.0,
            blue: CGFloat(b) / 255.0,
            alpha: CGFloat(a) / 255.0
        )
    }
}
