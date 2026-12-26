import Foundation

// RGBA color structure
public struct RGBA: Equatable, Sendable {
    public let r, g, b, a: UInt8

    public init(r: UInt8, g: UInt8, b: UInt8, a: UInt8) {
        self.r = r
        self.g = g
        self.b = b
        self.a = a
    }
}

public enum HeatScale {
    // Heat scale color anchors
    public static let green = RGBA(r: 50, g: 215, b: 75, a: 255)
    public static let yellow = RGBA(r: 255, g: 214, b: 10, a: 255)
    public static let orange = RGBA(r: 255, g: 159, b: 10, a: 255)
    public static let red = RGBA(r: 255, g: 69, b: 58, a: 255)

    /// Linear interpolation between two RGBA colors
    private static func lerp(_ a: RGBA, _ b: RGBA, _ t: Double) -> RGBA {
        let clamped = max(0.0, min(1.0, t))
        let r = UInt8((Double(a.r) + (Double(b.r) - Double(a.r)) * clamped).rounded())
        let g = UInt8((Double(a.g) + (Double(b.g) - Double(a.g)) * clamped).rounded())
        let bVal = UInt8((Double(a.b) + (Double(b.b) - Double(a.b)) * clamped).rounded())
        let alpha = UInt8((Double(a.a) + (Double(b.a) - Double(a.a)) * clamped).rounded())
        return RGBA(r: r, g: g, b: bVal, a: alpha)
    }

    /// Calculate heat scale color for a given usage fraction
    /// Piecewise linear interpolation between anchors:
    /// - 0.0 → green
    /// - 0.45 → yellow
    /// - 0.70 → orange
    /// - 0.90+ → red
    public static func color(usedFraction: Double) -> RGBA {
        let u = max(0.0, min(1.0, usedFraction))

        if u < 0.45 {
            return lerp(green, yellow, u / 0.45)
        } else if u < 0.70 {
            return lerp(yellow, orange, (u - 0.45) / 0.25)
        } else if u < 0.90 {
            return lerp(orange, red, (u - 0.70) / 0.20)
        } else {
            return red
        }
    }
}
