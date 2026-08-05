import XCTest
@testable import ClaudeMeterCore

// Ported from claude-meter-tauri/src-tauri/src/usage_api.rs (#[cfg(test)] mod tests).
final class UsageAPITests: XCTestCase {

    // MARK: - parse

    func testParsesFullResponse() throws {
        let json = """
        {
            "five_hour": {"utilization": 42.5, "resets_at": "2026-08-05T18:00:00Z"},
            "seven_day": {"utilization": 12.0, "resets_at": "2026-08-11T00:00:00.000Z"}
        }
        """
        let s = try UsageAPI.parse(Data(json.utf8))
        XCTAssertEqual(s.session?.utilization, 42.5)
        XCTAssertNotNil(s.session?.resetsAt)
        XCTAssertEqual(s.weekly?.utilization, 12.0)
    }

    func testMissingFieldsYieldNone() throws {
        let s = try UsageAPI.parse(Data("{}".utf8))
        XCTAssertNil(s.session)
        XCTAssertNil(s.weekly)
    }

    func testUnknownExtraFieldsAreIgnored() throws {
        let json = #"{"five_hour":{"utilization":1},"future_field":123}"#
        let s = try UsageAPI.parse(Data(json.utf8))
        XCTAssertEqual(s.session?.utilization, 1.0)
    }

    func testInvalidJSONIsError() {
        XCTAssertThrowsError(try UsageAPI.parse(Data("not json".utf8)))
    }

    func testParsesScopedLimitsFromLimitsArray() throws {
        // shape verified against the real endpoint (Task 8 + 2026-08-05 re-check)
        let json = """
        {
            "five_hour": {"utilization": 24.0, "resets_at": "2026-08-05T21:29:59.707245+00:00"},
            "seven_day": {"utilization": 46.0, "resets_at": "2026-08-08T05:59:59.707268+00:00"},
            "limits": [
                {"kind": "session", "group": "session", "percent": 24, "severity": "normal",
                 "resets_at": "2026-08-05T21:29:59.707245+00:00", "scope": null, "is_active": false},
                {"kind": "weekly_all", "group": "weekly", "percent": 46, "severity": "normal",
                 "resets_at": "2026-08-08T05:59:59.707268+00:00", "scope": null, "is_active": false},
                {"kind": "weekly_scoped", "group": "weekly", "percent": 62, "severity": "normal",
                 "resets_at": "2026-08-08T05:59:59.707567+00:00",
                 "scope": {"model": {"id": null, "display_name": "Fable"}, "surface": null},
                 "is_active": true}
            ]
        }
        """
        let s = try UsageAPI.parse(Data(json.utf8))
        XCTAssertEqual(s.scoped.count, 1)
        XCTAssertEqual(s.scoped[0].label, "Fable")
        XCTAssertEqual(s.scoped[0].utilization, 62.0)
        XCTAssertNotNil(s.scoped[0].resetsAt)
    }

    func testScopedWithoutDisplayNameIsSkipped() throws {
        let json = #"{"limits":[{"kind":"weekly_scoped","percent":10,"scope":{"model":{}}}]}"#
        let s = try UsageAPI.parse(Data(json.utf8))
        XCTAssertTrue(s.scoped.isEmpty)
    }

    func testUnparsableResetsAtDegradesToNone() throws {
        let json = #"{"five_hour":{"utilization":42.5,"resets_at":"not-a-date"}}"#
        let s = try UsageAPI.parse(Data(json.utf8))
        XCTAssertEqual(s.session?.utilization, 42.5)
        XCTAssertNil(s.session?.resetsAt)
    }

    // MARK: - classifyStatus

    func testClassifyStatus2xxReturnsNil() {
        XCTAssertNil(UsageAPI.classifyStatus(200))
        XCTAssertNil(UsageAPI.classifyStatus(204))
        XCTAssertNil(UsageAPI.classifyStatus(299))
    }

    func testClassifyStatus401ReturnsUnauthorized() {
        XCTAssertEqual(UsageAPI.classifyStatus(401), .unauthorized)
    }

    func testClassifyStatusOtherCodesReturnHttpError() {
        XCTAssertEqual(UsageAPI.classifyStatus(404), .http(404))
        XCTAssertEqual(UsageAPI.classifyStatus(500), .http(500))
        XCTAssertEqual(UsageAPI.classifyStatus(503), .http(503))
    }
}
