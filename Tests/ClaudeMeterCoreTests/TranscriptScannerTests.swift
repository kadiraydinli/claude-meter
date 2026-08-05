import XCTest
@testable import ClaudeMeterCore

// Ported from claude-meter-tauri/src-tauri/src/transcript.rs (#[cfg(test)] mod tests).
final class TranscriptScannerTests: XCTestCase {

    static let line = #"{"type":"assistant","timestamp":"2026-08-05T09:00:00.000Z","requestId":"req_1","message":{"id":"msg_1","model":"claude-opus-5","usage":{"input_tokens":10,"output_tokens":20,"cache_creation_input_tokens":5,"cache_read_input_tokens":100}}}"#

    // MARK: - parseLine

    func testParsesAssistantLine() {
        let e = TranscriptScanner.parseLine(Self.line)
        XCTAssertNotNil(e)
        XCTAssertEqual(e?.model, "claude-opus-5")
        XCTAssertEqual(e?.usage.input, 10)
        XCTAssertEqual(e?.usage.cacheRead, 100)
        XCTAssertEqual(e?.dedupeKey, "msg_1:req_1")
    }

    func testSkipsNonAssistantAndGarbage() {
        XCTAssertNil(TranscriptScanner.parseLine(#"{"type":"user","message":{}}"#))
        XCTAssertNil(TranscriptScanner.parseLine("garbage"))
        XCTAssertNil(TranscriptScanner.parseLine(#"{"type":"assistant","message":{"id":"m"}}"#)) // no usage
    }

    // MARK: - aggregate

    func testAggregateDedupesAndFiltersDay() {
        let dayStart = ISO8601DateFormatter().date(from: "2026-08-05T00:00:00Z")!
        let dayEnd = ISO8601DateFormatter().date(from: "2026-08-06T00:00:00Z")!

        let e1 = TranscriptScanner.parseLine(Self.line)!
        let e2 = TranscriptScanner.parseLine(Self.line)! // duplicate
        let base = TranscriptScanner.parseLine(Self.line)!
        let old = TranscriptEntry(
            model: base.model,
            usage: base.usage,
            timestamp: ISO8601DateFormatter().date(from: "2026-08-01T00:00:00Z")!,
            dedupeKey: base.dedupeKey
        )

        let stats = TranscriptScanner.aggregate([e1, e2, old], dayStart: dayStart, dayEnd: dayEnd)
        XCTAssertEqual(stats["claude-opus-5"]?.input, 10) // counted once
    }

    // MARK: - scanToday

    func testScansDirectoryTree() throws {
        let fm = FileManager.default
        let tempDir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let projDir = tempDir.appendingPathComponent("projects").appendingPathComponent("p1")
        try fm.createDirectory(at: projDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempDir) }

        // Build line dynamically from the test's fixed local time to avoid timezone issues.
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone.current
        var comps = DateComponents()
        comps.year = 2026
        comps.month = 8
        comps.day = 5
        comps.hour = 12
        comps.minute = 0
        comps.second = 0
        let now = calendar.date(from: comps)!

        let tsFormatter = ISO8601DateFormatter()
        tsFormatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let tsUTC = tsFormatter.string(from: now)

        let line = """
        {"type":"assistant","timestamp":"\(tsUTC)","requestId":"req_1","message":{"id":"msg_1","model":"claude-opus-5","usage":{"input_tokens":10,"output_tokens":20,"cache_creation_input_tokens":5,"cache_read_input_tokens":100}}}
        """
        let fileContent = "\(line)\nbroken line\n"
        try fileContent.write(to: projDir.appendingPathComponent("a.jsonl"), atomically: true, encoding: .utf8)

        let stats = TranscriptScanner.scanToday(
            root: tempDir.appendingPathComponent("projects"),
            now: now,
            calendar: calendar
        )
        XCTAssertEqual(stats["claude-opus-5"]?.output, 20)
    }
}
