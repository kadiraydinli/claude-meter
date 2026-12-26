import XCTest
@testable import ClaudeMeterCore

final class TranscriptScannerTests: XCTestCase {
    private var root: URL!
    private let calendar: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "Europe/Istanbul")!
        return c
    }()
    /// 2026-08-05 12:00 in Istanbul
    private let noon = ISO8601DateFormatter().date(from: "2026-08-05T09:00:00Z")!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: root)
    }

    private func parseLine(_ line: String) -> TranscriptEntry? { TranscriptScanner.parseLine(Data(line.utf8)) }

    static let line = #"{"type":"assistant","timestamp":"2026-08-05T09:00:00.000Z","requestId":"req_1","message":{"id":"msg_1","model":"claude-opus-5","usage":{"input_tokens":10,"output_tokens":20,"cache_creation_input_tokens":5,"cache_read_input_tokens":100}}}"#

    // MARK: - parseLine

    func testParsesAssistantLine() {
        let e = parseLine(Self.line)
        XCTAssertNotNil(e)
        XCTAssertEqual(e?.model, "claude-opus-5")
        XCTAssertEqual(e?.usage.input, 10)
        XCTAssertEqual(e?.usage.cacheRead, 100)
        XCTAssertEqual(e?.dedupeKey, "msg_1:req_1")
    }

    func testSkipsNonAssistantAndGarbage() {
        XCTAssertNil(parseLine(#"{"type":"user","message":{}}"#))
        XCTAssertNil(parseLine("garbage"))
        XCTAssertNil(parseLine(#"{"type":"assistant","message":{"id":"m"}}"#)) // no usage
    }

    // MARK: - aggregate

    func testAggregateDedupesAndFiltersDay() {
        let dayStart = ISO8601DateFormatter().date(from: "2026-08-05T00:00:00Z")!
        let dayEnd = ISO8601DateFormatter().date(from: "2026-08-06T00:00:00Z")!

        let e1 = parseLine(Self.line)!
        let e2 = parseLine(Self.line)! // duplicate
        let base = parseLine(Self.line)!
        let old = TranscriptEntry(
            model: base.model,
            usage: base.usage,
            timestamp: ISO8601DateFormatter().date(from: "2026-08-01T00:00:00Z")!,
            dedupeKey: base.dedupeKey
        )

        let stats = TranscriptScanner.aggregate([e1, e2, old], dayStart: dayStart, dayEnd: dayEnd)
        XCTAssertEqual(stats["claude-opus-5"]?.usage.input, 10) // counted once
        // 10 in + 20 out + 5 cache write (5m) + 100 cache read at Opus 5 rates
        XCTAssertEqual(stats["claude-opus-5"]?.cost ?? 0, (10 * 5 + 20 * 25 + 5 * 6.25 + 100 * 0.5) / 1e6, accuracy: 1e-12)
    }

    func testParsesCacheTtlSplitSpeedAndGeo() {
        let line = #"{"type":"assistant","timestamp":"2026-08-05T09:00:00.000Z","requestId":"r","message":{"id":"m","model":"claude-fable-5-2","usage":{"input_tokens":2,"output_tokens":696,"cache_creation_input_tokens":24629,"cache_read_input_tokens":20818,"cache_creation":{"ephemeral_1h_input_tokens":24000,"ephemeral_5m_input_tokens":629},"speed":"fast","inference_geo":"us"}}}"#
        let e = parseLine(line)
        XCTAssertEqual(e?.usage.cacheWrite, 24629)
        XCTAssertEqual(e?.usage.cacheWrite1h, 24000)
        XCTAssertEqual(e?.fast, true)
        XCTAssertEqual(e?.usOnly, true)
        // older transcripts have none of these fields
        let old = parseLine(Self.line)
        XCTAssertEqual(old?.usage.cacheWrite1h, 0)
        XCTAssertEqual(old?.fast, false)
        XCTAssertEqual(old?.usOnly, false)
    }

    // MARK: - scanToday

    private func line(_ id: String, output: Int, at time: String = "2026-08-05T09:00:00.000Z", padding: Int = 0) -> String {
        #"{"pad":"\#(String(repeating: "x", count: padding))","type":"assistant","timestamp":"\#(time)","requestId":"r-\#(id)","message":{"id":"\#(id)","model":"claude-opus-5","usage":{"input_tokens":0,"output_tokens":\#(output)}}}"#
    }

    /// Writes (replacing the file) and gives it an mtime of `noon` + `age`.
    private func write(_ text: String, to name: String, age: TimeInterval = 0) throws {
        let url = root.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
        try touch(name, age: age)
    }

    private func append(_ text: String, to name: String, age: TimeInterval = 1) throws {
        let handle = try FileHandle(forWritingTo: root.appendingPathComponent(name))
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(text.utf8))
        try handle.close()
        try touch(name, age: age)
    }

    private func touch(_ name: String, age: TimeInterval) throws {
        try FileManager.default.setAttributes(
            [.modificationDate: noon.addingTimeInterval(age)], ofItemAtPath: root.appendingPathComponent(name).path
        )
    }

    private func output(_ scanner: TranscriptScanner, now: Date? = nil, calendar: Calendar? = nil) async -> UInt64 {
        await scanner.scanToday(now: now ?? noon, calendar: calendar ?? self.calendar)["claude-opus-5"]?.usage.output ?? 0
    }

    func testScansDirectoryTreeAndSkipsBrokenLines() async throws {
        try write(line("a", output: 1) + "\nbroken line\n\n{\"type\":\"assistant\",\"usage\":\n", to: "p1/a.jsonl")
        try write(line("b", output: 20) + "\n", to: "p1/nested/agent.jsonl")
        try write(line("c", output: 300) + "\n", to: "p1/not-a-transcript.txt")
        let result = await output(TranscriptScanner(root: root))
        XCTAssertEqual(result, 21)
    }

    func testUnchangedTranscriptsGiveExactlyTheSameCost() async throws {
        try write((0..<500).map { line("m\($0)", output: $0 * 7 + 1) }.joined(separator: "\n") + "\n", to: "a.jsonl")
        let first = await TranscriptScanner(root: root).scanToday(now: noon, calendar: calendar)
        for _ in 0..<5 {
            let again = await TranscriptScanner(root: root).scanToday(now: noon, calendar: calendar)
            XCTAssertEqual(again, first)
        }
    }

    func testMissingRootIsEmpty() async {
        let result = await TranscriptScanner(root: root.appendingPathComponent("nope")).scanToday(now: noon, calendar: calendar)
        XCTAssertTrue(result.isEmpty)
    }

    func testAppendedLinesAreAddedOnce() async throws {
        let scanner = TranscriptScanner(root: root)
        try write(line("a", output: 1) + "\n", to: "a.jsonl")
        var result = await output(scanner)
        XCTAssertEqual(result, 1)
        try append(line("a", output: 1) + "\n" + line("b", output: 20) + "\n", to: "a.jsonl")
        result = await output(scanner)
        XCTAssertEqual(result, 21)
        result = await output(scanner) // nothing changed
        XCTAssertEqual(result, 21)
    }

    func testHalfWrittenLastLineIsPickedUpOnceComplete() async throws {
        let scanner = TranscriptScanner(root: root)
        let second = line("b", output: 20)
        try write(line("a", output: 1) + "\n" + second.prefix(60), to: "a.jsonl")
        var result = await output(scanner)
        XCTAssertEqual(result, 1)
        try append(String(second.dropFirst(60)), to: "a.jsonl") // complete, still no newline
        result = await output(scanner)
        XCTAssertEqual(result, 21)
        try append("\n" + line("c", output: 300) + "\n", to: "a.jsonl", age: 2)
        result = await output(scanner)
        XCTAssertEqual(result, 321)
    }

    func testTruncatedReplacedAndDeletedFilesAreNotCountedTwice() async throws {
        let scanner = TranscriptScanner(root: root)
        try write(line("a", output: 1) + "\n" + line("b", output: 20) + "\n", to: "a.jsonl")
        var result = await output(scanner)
        XCTAssertEqual(result, 21)
        // shorter content
        try write(line("c", output: 5) + "\n", to: "a.jsonl", age: 1)
        result = await output(scanner)
        XCTAssertEqual(result, 5)
        // longer content, different from what was read before
        try write((0..<9).map { line("d\($0)", output: 1) }.joined(separator: "\n") + "\n", to: "a.jsonl", age: 2)
        result = await output(scanner)
        XCTAssertEqual(result, 9)
        try FileManager.default.removeItem(at: root.appendingPathComponent("a.jsonl"))
        result = await output(scanner)
        XCTAssertEqual(result, 0)
    }

    func testRewrittenInPlaceWithSameInodeIsReadAgain() async throws {
        let scanner = TranscriptScanner(root: root)
        try write(line("a", output: 1) + "\n", to: "a.jsonl")
        _ = await output(scanner)
        let handle = try FileHandle(forWritingTo: root.appendingPathComponent("a.jsonl"))
        try handle.write(contentsOf: Data((line("x", output: 7) + "\n" + line("y", output: 70) + "\n").utf8))
        try handle.close()
        try touch("a.jsonl", age: 1)
        let result = await output(scanner)
        XCTAssertEqual(result, 77)
    }

    func testLinesLongerThanTheReadBufferAndAcrossItsBorders() async throws {
        var text = "", expected: UInt64 = 0
        for i in 0..<60 {
            text += line("m\(i)", output: i, padding: (i * 37) % 700) + "\n" + #"{"type":"user","text":"\#(String(repeating: "y", count: i * 11))"}"# + "\n"
            expected += UInt64(i)
        }
        try write(text, to: "a.jsonl")
        for chunk in [16, 64, 257, 4096] {
            let result = await output(TranscriptScanner(root: root, chunkSize: chunk))
            XCTAssertEqual(result, expected, "chunk size \(chunk)")
        }
    }

    func testZeroedCopyOfARequestDoesNotHideItsUsage() async throws {
        // Claude Code sometimes logs one copy of a request with all counts 0.
        try write(line("a", output: 0) + "\n" + line("a", output: 50) + "\n", to: "zero-first.jsonl")
        try write(line("b", output: 50) + "\n" + line("b", output: 0) + "\n", to: "zero-last.jsonl")
        let result = await output(TranscriptScanner(root: root))
        XCTAssertEqual(result, 100)
    }

    func testRequestRepeatedInAnotherFileCountsOnce() async throws {
        try write(line("a", output: 50) + "\n", to: "original.jsonl")
        try write(line("a", output: 50) + "\n" + line("b", output: 1) + "\n", to: "resumed.jsonl")
        let result = await output(TranscriptScanner(root: root))
        XCTAssertEqual(result, 51)
    }

    func testDayRolloverAndTimeZoneChange() async throws {
        let scanner = TranscriptScanner(root: root)
        // Istanbul (UTC+3): the day runs from 21:00Z to 21:00Z
        try write([line("yesterday", output: 1, at: "2026-08-04T20:59:59Z"),
                   line("today", output: 20, at: "2026-08-04T21:00:00Z"),
                   line("tomorrow", output: 300, at: "2026-08-05T21:00:00.000Z")].joined(separator: "\n") + "\n",
                  to: "a.jsonl", age: 13 * 3600)
        var result = await output(scanner)
        XCTAssertEqual(result, 20)
        // midnight passes without the file changing
        result = await output(scanner, now: noon.addingTimeInterval(13 * 3600))
        XCTAssertEqual(result, 300)
        // further west the day began earlier, taking in lines dropped above
        var newYork = calendar
        newYork.timeZone = TimeZone(identifier: "America/New_York")! // 04:00Z to 04:00Z
        result = await output(scanner, now: noon, calendar: newYork)
        XCTAssertEqual(result, 300)
        result = await output(scanner, now: noon.addingTimeInterval(-24 * 3600), calendar: newYork)
        XCTAssertEqual(result, 21)
    }

    func testFileUntouchedSinceYesterdayIsSkippedUntilAppendedTo() async throws {
        let scanner = TranscriptScanner(root: root)
        try write(line("a", output: 1) + "\n", to: "a.jsonl", age: -24 * 3600)
        var result = await output(scanner)
        XCTAssertEqual(result, 0)
        try append(line("b", output: 20) + "\n", to: "a.jsonl")
        result = await output(scanner)
        XCTAssertEqual(result, 21)
    }

    func testDaylightSavingDayIsCoveredCompletely() async throws {
        // New York, 2026-11-01: 25 hours, 04:00Z to 05:00Z the next day
        var newYork = calendar
        newYork.timeZone = TimeZone(identifier: "America/New_York")!
        let now = ISO8601DateFormatter().date(from: "2026-11-01T17:00:00Z")!
        try write([line("first", output: 1, at: "2026-11-01T04:00:00Z"),
                   line("last", output: 20, at: "2026-11-02T04:59:59Z"),
                   line("after", output: 300, at: "2026-11-02T05:00:00Z")].joined(separator: "\n"), to: "a.jsonl",
                  age: now.timeIntervalSince(noon))
        let result = await output(TranscriptScanner(root: root), now: now, calendar: newYork)
        XCTAssertEqual(result, 21)
    }

    func testCorruptCountsNeitherCrashNorCount() async throws {
        let huge = line("a", output: 1).replacingOccurrences(of: #""input_tokens":0"#, with: #""input_tokens":-5,"cache_read_input_tokens":9e300"#)
        try write(huge + "\n" + line("b", output: 2) + "\n", to: "a.jsonl")
        let result = await output(TranscriptScanner(root: root))
        XCTAssertEqual(result, 3)
    }
}
