import Foundation

public struct TokenUsage: Equatable {
    public var input: UInt64
    public var output: UInt64
    public var cacheWrite: UInt64
    public var cacheRead: UInt64

    public init(input: UInt64, output: UInt64, cacheWrite: UInt64, cacheRead: UInt64) {
        self.input = input
        self.output = output
        self.cacheWrite = cacheWrite
        self.cacheRead = cacheRead
    }
}

public enum CostCalculator {
    /// USD per 1M tokens: (input, output, cacheWrite, cacheRead)
    private static func rate(model: String) -> (input: Double, output: Double, cacheWrite: Double, cacheRead: Double)? {
        let m = model.lowercased()
        // Check fable|mythos BEFORE opus (substring matching priority)
        if m.contains("fable") || m.contains("mythos") {
            return (input: 10.0, output: 50.0, cacheWrite: 12.5, cacheRead: 1.0)
        } else if m.contains("opus") {
            return (input: 5.0, output: 25.0, cacheWrite: 6.25, cacheRead: 0.5)
        } else if m.contains("sonnet") {
            return (input: 3.0, output: 15.0, cacheWrite: 3.75, cacheRead: 0.3)
        } else if m.contains("haiku") {
            return (input: 1.0, output: 5.0, cacheWrite: 1.25, cacheRead: 0.1)
        } else {
            return nil
        }
    }

    /// Calculate cost in USD for a given model and token usage
    public static func costUSD(model: String, usage: TokenUsage) -> Double? {
        guard let (i, o, cw, cr) = rate(model: model) else {
            return nil
        }
        let millionTokens = 1_000_000.0
        return (Double(usage.input) / millionTokens * i
                + Double(usage.output) / millionTokens * o
                + Double(usage.cacheWrite) / millionTokens * cw
                + Double(usage.cacheRead) / millionTokens * cr)
    }

    /// Calculate total cost across all models (skips unknown models)
    public static func totalCost(byModel: [String: TokenUsage]) -> Double {
        return byModel
            .compactMap { (model, usage) in
                costUSD(model: model, usage: usage)
            }
            .reduce(0.0, +)
    }
}
