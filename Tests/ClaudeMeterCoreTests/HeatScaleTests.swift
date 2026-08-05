import XCTest
@testable import ClaudeMeterCore

final class HeatScaleTests: XCTestCase {
    func testAnchors() {
        XCTAssertEqual(HeatScale.color(usedFraction: 0.0), HeatScale.green)
        XCTAssertEqual(HeatScale.color(usedFraction: 0.45), HeatScale.yellow)
        XCTAssertEqual(HeatScale.color(usedFraction: 0.70), HeatScale.orange)
        XCTAssertEqual(HeatScale.color(usedFraction: 0.90), HeatScale.red)
        XCTAssertEqual(HeatScale.color(usedFraction: 1.0), HeatScale.red)
    }
    func testTransitionsAreGradual() {
        XCTAssertNotEqual(HeatScale.color(usedFraction: 0.20), HeatScale.green)
        XCTAssertNotEqual(HeatScale.color(usedFraction: 0.20), HeatScale.yellow)
        XCTAssertNotEqual(HeatScale.color(usedFraction: 0.80), HeatScale.orange)
        XCTAssertNotEqual(HeatScale.color(usedFraction: 0.80), HeatScale.red)
    }
    func testClamps() {
        XCTAssertEqual(HeatScale.color(usedFraction: -1), HeatScale.green)
        XCTAssertEqual(HeatScale.color(usedFraction: 2), HeatScale.red)
    }
}
