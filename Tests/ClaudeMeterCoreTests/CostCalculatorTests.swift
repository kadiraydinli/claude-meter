import XCTest
@testable import ClaudeMeterCore

final class CostCalculatorTests: XCTestCase {
    let mtok = TokenUsage(input: 1_000_000, output: 1_000_000, cacheWrite: 1_000_000, cacheRead: 1_000_000)
    func testOpus() { XCTAssertEqual(CostCalculator.costUSD(model: "claude-opus-5", usage: mtok)!, 36.75, accuracy: 1e-9) }
    func testTiers() {
        XCTAssertEqual(CostCalculator.costUSD(model: "claude-haiku-4-5", usage: mtok)!, 7.35, accuracy: 1e-9)
        XCTAssertEqual(CostCalculator.costUSD(model: "claude-sonnet-5", usage: mtok)!, 22.05, accuracy: 1e-9)
        XCTAssertEqual(CostCalculator.costUSD(model: "claude-fable-5", usage: mtok)!, 73.5, accuracy: 1e-9)
    }
    func testUnknownModelIsNil() { XCTAssertNil(CostCalculator.costUSD(model: "gpt-oss", usage: mtok)) }
    func testTotalSkipsUnknown() {
        let total = CostCalculator.totalCost(byModel: ["claude-haiku-4-5": mtok, "mystery": mtok])
        XCTAssertEqual(total, 7.35, accuracy: 1e-9)
    }
}
