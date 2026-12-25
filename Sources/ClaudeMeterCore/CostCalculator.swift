import Foundation

public struct TokenUsage: Equatable, Sendable {
    public var input: UInt64
    public var output: UInt64
    /// All cache-write tokens (5-minute and 1-hour together).
    public var cacheWrite: UInt64
    public var cacheRead: UInt64
    /// The part of `cacheWrite` written to the 1-hour cache, which is priced
    /// at 2x base input instead of 1.25x. Claude Code uses it by default.
    public var cacheWrite1h: UInt64

    public init(input: UInt64, output: UInt64, cacheWrite: UInt64, cacheRead: UInt64, cacheWrite1h: UInt64 = 0) {
        self.input = input
        self.output = output
        self.cacheWrite = cacheWrite
        self.cacheRead = cacheRead
        self.cacheWrite1h = min(cacheWrite1h, cacheWrite)
    }

    public static let zero = TokenUsage(input: 0, output: 0, cacheWrite: 0, cacheRead: 0)

    public var totalTokens: UInt64 { input + output + cacheWrite + cacheRead }

    public static func += (lhs: inout TokenUsage, rhs: TokenUsage) {
        lhs.input += rhs.input
        lhs.output += rhs.output
        lhs.cacheWrite += rhs.cacheWrite
        lhs.cacheRead += rhs.cacheRead
        lhs.cacheWrite1h += rhs.cacheWrite1h
    }
}

/// One model's summed tokens plus the cost of its requests. Cost is summed
/// per request (not derived from the token totals) because some prices depend
/// on the individual request: prompt length, fast mode, inference geography.
public struct ModelTotals: Equatable, Sendable {
    public var usage: TokenUsage
    /// USD; 0 for models missing from the price table.
    public var cost: Double

    public init(usage: TokenUsage = .zero, cost: Double = 0) {
        self.usage = usage
        self.cost = cost
    }

    /// Totals for a single request-sized `usage` at standard pricing.
    public init(model: String, usage: TokenUsage) {
        self.init(usage: usage, cost: CostCalculator.costUSD(model: model, usage: usage) ?? 0)
    }
}

/// Price table from https://platform.claude.com/docs/en/about-claude/pricing
/// (checked 2026-12-26). Estimates only: subscription usage isn't billed per
/// token, and server-tool fees (e.g. web search) are not included.
public enum CostCalculator {
    /// USD per 1M tokens, plus the cache-read multiplier on base input.
    struct Rate: Equatable {
        let input: Double
        let output: Double
        let cacheReadMultiplier: Double
    }

    /// `(major, minor)` following the family name in a model id:
    /// "claude-fable-5-2" → (5, 2), "claude-opus-4-20250514" → (4, 0)
    /// (an 8-digit segment is a date, not a minor version). `nil` when no
    /// version follows the family name.
    static func version(of model: String, family: String) -> (major: Int, minor: Int)? {
        guard let range = model.range(of: family) else { return nil }
        let parts = model[range.upperBound...].split(separator: "-").prefix(2)
        func small(_ s: Substring?) -> Int? {
            guard let s, s.count <= 2, s.allSatisfy(\.isNumber) else { return nil }
            return Int(s)
        }
        guard let major = small(parts.first) else { return nil }
        return (major, small(parts.dropFirst().first) ?? 0)
    }

    /// Rate for one request. `promptTokens` (input + cache writes + cache
    /// reads) only matters for models priced by prompt length.
    static func rate(model: String, promptTokens: UInt64) -> Rate? {
        let m = model.lowercased()
        // An id with no parseable version is assumed to be the newest release.
        func atLeast(_ family: String, _ major: Int, _ minor: Int) -> Bool {
            guard let v = version(of: m, family: family) else { return true }
            return (v.major, v.minor) >= (major, minor)
        }
        // fable|mythos BEFORE opus (substring matching priority)
        for family in ["fable", "mythos"] where m.contains(family) {
            if atLeast(family, 5, 2) { return Rate(input: 8, output: 40, cacheReadMultiplier: 0.025) }
            if atLeast(family, 5, 1) { return Rate(input: 10, output: 50, cacheReadMultiplier: 0.025) }
            return Rate(input: 10, output: 50, cacheReadMultiplier: 0.1)
        }
        if m.contains("opus") {
            if atLeast("opus", 5, 5) { return Rate(input: 4, output: 20, cacheReadMultiplier: 0.05) }
            if atLeast("opus", 4, 5) { return Rate(input: 5, output: 25, cacheReadMultiplier: 0.1) }
            return Rate(input: 15, output: 75, cacheReadMultiplier: 0.1)
        }
        if m.contains("sonnet") {
            if atLeast("sonnet", 5, 5) { return Rate(input: 2, output: 10, cacheReadMultiplier: 0.05) }
            if atLeast("sonnet", 5, 0) { return Rate(input: 2, output: 10, cacheReadMultiplier: 0.1) }
            return Rate(input: 3, output: 15, cacheReadMultiplier: 0.1)
        }
        if m.contains("haiku") {
            if atLeast("haiku", 5, 5) {
                // Haiku 5.5 is priced by prompt length, per request.
                return promptTokens > 100_000
                    ? Rate(input: 0.5, output: 2.5, cacheReadMultiplier: 0.1)
                    : Rate(input: 0.1, output: 0.5, cacheReadMultiplier: 0.1)
            }
            return Rate(input: 1, output: 5, cacheReadMultiplier: 0.1)
        }
        return nil
    }

    /// Cost in USD of **one request**; nil for models not in the price table.
    /// - Parameters:
    ///   - fast: fast mode (`usage.speed == "fast"`), billed at 2x.
    ///   - usOnly: US-only inference (`usage.inference_geo == "us"`), billed at 1.1x.
    public static func costUSD(model: String, usage: TokenUsage, fast: Bool = false, usOnly: Bool = false) -> Double? {
        let prompt = usage.input + usage.cacheWrite + usage.cacheRead
        guard let r = rate(model: model, promptTokens: prompt) else { return nil }
        let write5m = Double(usage.cacheWrite - usage.cacheWrite1h)
        let base = Double(usage.input) * r.input
            + Double(usage.output) * r.output
            + write5m * r.input * 1.25
            + Double(usage.cacheWrite1h) * r.input * 2
            + Double(usage.cacheRead) * r.input * r.cacheReadMultiplier
        return base / 1_000_000 * (fast ? 2 : 1) * (usOnly ? 1.1 : 1)
    }
}
