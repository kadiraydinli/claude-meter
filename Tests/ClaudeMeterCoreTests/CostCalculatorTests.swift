import XCTest
@testable import ClaudeMeterCore

final class CostCalculatorTests: XCTestCase {
    /// 1M of each token kind; all cache writes on the 5-minute cache.
    let mtok = TokenUsage(input: 1_000_000, output: 1_000_000, cacheWrite: 1_000_000, cacheRead: 1_000_000)

    private func cost(_ model: String, _ usage: TokenUsage? = nil, fast: Bool = false, usOnly: Bool = false) -> Double {
        CostCalculator.costUSD(model: model, usage: usage ?? mtok, fast: fast, usOnly: usOnly) ?? .nan
    }

    // input + output + 1.25x write + read, per the pricing page
    func testFableAndMythosByVersion() {
        XCTAssertEqual(cost("claude-fable-5-2"), 8 + 40 + 10 + 0.20, accuracy: 1e-9)
        XCTAssertEqual(cost("claude-mythos-5-2"), 8 + 40 + 10 + 0.20, accuracy: 1e-9)
        XCTAssertEqual(cost("claude-fable-5-1"), 10 + 50 + 12.5 + 0.25, accuracy: 1e-9)
        XCTAssertEqual(cost("claude-fable-5"), 10 + 50 + 12.5 + 1, accuracy: 1e-9)
    }

    func testOpusByVersion() {
        XCTAssertEqual(cost("claude-opus-5-6"), 4 + 20 + 5 + 0.20, accuracy: 1e-9)
        XCTAssertEqual(cost("claude-opus-5-5"), 4 + 20 + 5 + 0.20, accuracy: 1e-9)
        XCTAssertEqual(cost("claude-opus-5"), 36.75, accuracy: 1e-9)
        XCTAssertEqual(cost("claude-opus-4-5-20251101"), 36.75, accuracy: 1e-9)
        XCTAssertEqual(cost("claude-opus-4-1-20250805"), 15 + 75 + 18.75 + 1.5, accuracy: 1e-9)
        // an 8-digit segment is a date, not a minor version → Opus 4.0
        XCTAssertEqual(cost("claude-opus-4-20250514"), 15 + 75 + 18.75 + 1.5, accuracy: 1e-9)
    }

    func testSonnetByVersion() {
        XCTAssertEqual(cost("claude-sonnet-5-6"), 2 + 10 + 2.5 + 0.10, accuracy: 1e-9)
        XCTAssertEqual(cost("claude-sonnet-5"), 2 + 10 + 2.5 + 0.20, accuracy: 1e-9)
        XCTAssertEqual(cost("claude-sonnet-4-6"), 22.05, accuracy: 1e-9)
    }

    func testHaikuByVersionAndPromptLength() {
        XCTAssertEqual(cost("claude-haiku-4-5"), 7.35, accuracy: 1e-9)
        let short = TokenUsage(input: 100_000, output: 1_000_000, cacheWrite: 0, cacheRead: 0)
        XCTAssertEqual(cost("claude-haiku-5-5", short), 0.01 + 0.5, accuracy: 1e-9)
        // cache reads count toward the prompt length → over 100k → higher tier
        let long = TokenUsage(input: 1, output: 1_000_000, cacheWrite: 0, cacheRead: 100_000)
        XCTAssertEqual(cost("claude-haiku-5-5", long), 0.5e-6 + 2.5 + 0.005, accuracy: 1e-9)
    }

    func testOneHourCacheWritesCostTwiceBaseInput() {
        let u = TokenUsage(input: 0, output: 0, cacheWrite: 1_000_000, cacheRead: 0, cacheWrite1h: 600_000)
        // 0.4M × $8 × 1.25 + 0.6M × $8 × 2
        XCTAssertEqual(cost("claude-fable-5-2", u), 4 + 9.6, accuracy: 1e-9)
    }

    func testFastModeAndUSOnlyMultipliers() {
        let u = TokenUsage(input: 1_000_000, output: 1_000_000, cacheWrite: 0, cacheRead: 0)
        XCTAssertEqual(cost("claude-opus-5-6", u, fast: true), 8 + 40, accuracy: 1e-9)
        XCTAssertEqual(cost("claude-opus-5-6", u, usOnly: true), 24 * 1.1, accuracy: 1e-9)
    }

    func testFutureVersionUsesNewestKnownRate() {
        XCTAssertEqual(cost("claude-opus-6"), cost("claude-opus-5-6"), accuracy: 1e-9)
    }

    func testUnknownModelIsNil() {
        XCTAssertNil(CostCalculator.costUSD(model: "gpt-oss", usage: mtok))
    }
}
