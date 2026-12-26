import Foundation

/// One request's token usage, from one assistant line of a transcript.
public struct TranscriptEntry: Equatable, Sendable {
    public let model: String
    public let usage: TokenUsage
    public let timestamp: Date
    public let dedupeKey: String
    /// Fast mode request (`usage.speed == "fast"`) — premium pricing.
    public let fast: Bool
    /// US-only inference (`usage.inference_geo == "us"`) — 1.1x pricing.
    public let usOnly: Bool

    public init(model: String, usage: TokenUsage, timestamp: Date, dedupeKey: String,
                fast: Bool = false, usOnly: Bool = false) {
        self.model = model
        self.usage = usage
        self.timestamp = timestamp
        self.dedupeKey = dedupeKey
        self.fast = fast
        self.usOnly = usOnly
    }
}

/// Sums today's token usage from Claude Code's transcripts
/// (`~/.claude/projects/**/*.jsonl`).
///
/// Transcripts are append-only logs that can reach gigabytes, while a refresh
/// usually has a few new lines to look at. So the scanner remembers how far it
/// has read each file and only reads what was appended since; a file that was
/// replaced, truncated or rewritten is read again from the start. Files are
/// streamed in chunks, never loaded whole.
///
/// An actor because it carries that state between scans: overlapping scans
/// queue up instead of racing, off the main actor.
public actor TranscriptScanner {
    private struct FileState {
        var inode: UInt64 = 0
        var size: Int64 = -1
        var modified = timespec()
        /// Everything before this offset (always a line start) is parsed.
        var offset: Int64 = 0
        /// The bytes just before `offset`, to notice a rewritten file.
        var fingerprint: [UInt8] = []
        /// Requests since `dayStart`, by dedupe key.
        var entries: [String: TranscriptEntry] = [:]
    }

    private let root: URL
    private var files: [String: FileState] = [:]
    /// Entries older than this were not kept in `files`.
    private var dayStart: Date?

    static let fingerprintLength = 64
    private let chunkSize: Int

    /// - Parameter root: the projects directory, searched recursively.
    public init(root: URL = TranscriptScanner.defaultProjectsDir()) {
        self.init(root: root, chunkSize: 1 << 20)
    }

    /// `chunkSize` is injectable so tests can force lines across chunk borders.
    init(root: URL, chunkSize: Int) {
        self.root = root
        self.chunkSize = chunkSize
    }

    /// Default `~/.claude/projects` directory.
    public static func defaultProjectsDir() -> URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".claude").appendingPathComponent("projects")
    }

    // MARK: - Scanning

    /// Usage per model for the day containing `now` (in `calendar`'s time
    /// zone). Unreadable files and malformed lines are skipped silently.
    public func scanToday(now: Date, calendar: Calendar) -> [String: ModelTotals] {
        let start = calendar.startOfDay(for: now)
        let end = calendar.date(byAdding: .day, value: 1, to: start) ?? now
        moveDayStart(to: start)

        var present = Set<String>()
        for path in transcriptPaths() {
            present.insert(path)
            update(path, dayStart: start)
        }
        files = files.filter { present.contains($0.key) }

        return TranscriptScanner.aggregate(files.values.lazy.flatMap(\.entries.values), dayStart: start, dayEnd: end)
    }

    private func moveDayStart(to start: Date) {
        defer { dayStart = start }
        guard let previous = dayStart, previous != start else { return }
        if start < previous {
            // The day now begins earlier (time zone or clock change), and
            // entries from before the old start were never kept: start over.
            files = [:]
        } else {
            files = files.mapValues { state in
                var state = state
                state.entries = state.entries.filter { $0.value.timestamp >= start }
                return state
            }
        }
    }

    private func transcriptPaths() -> [String] {
        let fm = FileManager.default
        var paths: [String] = []
        var dirs = [root]
        while let dir = dirs.popLast() {
            guard let items = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.isDirectoryKey])
            else { continue }
            for item in items {
                if (try? item.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true {
                    dirs.append(item)
                } else if item.pathExtension == "jsonl" {
                    paths.append(item.path)
                }
            }
        }
        return paths
    }

    /// Brings one file's state up to date, reading only what is new.
    private func update(_ path: String, dayStart: Date) {
        var info = stat()
        guard stat(path, &info) == 0 else {
            files[path] = nil
            return
        }
        // Not touched since the day began → can't contain today's lines.
        // (Known state is kept: the file may well be appended to later.)
        guard info.st_mtimespec.date >= dayStart else { return }

        var state = files[path] ?? FileState()
        if state.inode == info.st_ino, state.size == info.st_size,
           state.modified.tv_sec == info.st_mtimespec.tv_sec, state.modified.tv_nsec == info.st_mtimespec.tv_nsec {
            return
        }

        let fd = open(path, O_RDONLY | O_CLOEXEC)
        guard fd >= 0 else { return } // unreadable right now; try again next time
        defer { close(fd) }

        if state.inode != info.st_ino || info.st_size < state.offset || !matchesFingerprint(state, fd) {
            state = FileState()
        }
        // Recorded from before the read: lines appended meanwhile make the
        // next scan look again rather than being missed.
        state.inode = info.st_ino
        state.size = info.st_size
        state.modified = info.st_mtimespec

        var entries = state.entries
        state.offset = readAppended(fd, chunkSize: chunkSize, from: state.offset) { line in
            guard let entry = TranscriptScanner.parseLine(line), entry.timestamp >= dayStart else { return }
            TranscriptScanner.keepLarger(entry, in: &entries)
        }
        state.entries = entries
        state.fingerprint = readFingerprint(fd, before: state.offset)
        files[path] = state
    }

    private func matchesFingerprint(_ state: FileState, _ fd: Int32) -> Bool {
        state.fingerprint == readFingerprint(fd, before: state.offset)
    }

    private func readFingerprint(_ fd: Int32, before offset: Int64) -> [UInt8] {
        let length = Int(min(offset, Int64(TranscriptScanner.fingerprintLength)))
        guard length > 0 else { return [] }
        var bytes = [UInt8](repeating: 0, count: length)
        let n = pread(fd, &bytes, length, offset - Int64(length))
        return n == length ? bytes : []
    }

    // MARK: - Parsing

    // Two formatters: RFC3339 with or without fractional seconds.
    private static let fractional = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
    private static let plain = Date.ISO8601FormatStyle()

    private static func parseTimestamp(_ s: String) -> Date? {
        (try? fractional.parse(s)) ?? (try? plain.parse(s))
    }

    /// Parses one JSONL line into a TranscriptEntry.
    /// Only `type == "assistant"` lines with a `message.usage` object are accepted;
    /// everything else (malformed JSON, wrong type, missing usage/model/timestamp) yields nil.
    /// Uses JSONSerialization (rather than Decodable) for tolerance of arbitrary/extra fields.
    static func parseLine(_ line: Data) -> TranscriptEntry? {
        guard let obj = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any],
              obj["type"] as? String == "assistant",
              let message = obj["message"] as? [String: Any],
              let usage = message["usage"] as? [String: Any],
              let model = message["model"] as? String,
              let timestamp = (obj["timestamp"] as? String).flatMap(parseTimestamp) else { return nil }

        func tokens(_ value: Any?) -> UInt64 {
            // Bounded so a corrupt (negative or absurd) count can't overflow the sums.
            UInt64(min(max((value as? NSNumber)?.int64Value ?? 0, 0), 1_000_000_000_000))
        }

        let msgId = (message["id"] as? String) ?? ""
        let requestId = (obj["requestId"] as? String) ?? ""

        return TranscriptEntry(
            model: model,
            usage: TokenUsage(
                input: tokens(usage["input_tokens"]),
                output: tokens(usage["output_tokens"]),
                cacheWrite: tokens(usage["cache_creation_input_tokens"]),
                cacheRead: tokens(usage["cache_read_input_tokens"]),
                cacheWrite1h: tokens((usage["cache_creation"] as? [String: Any])?["ephemeral_1h_input_tokens"])
            ),
            timestamp: timestamp,
            dedupeKey: "\(msgId):\(requestId)",
            fast: (usage["speed"] as? String) == "fast",
            usOnly: (usage["inference_geo"] as? String) == "us"
        )
    }

    /// Claude Code writes one line per content block, repeating the request's
    /// usage; now and then one of the copies has all-zero counts. Keeping the
    /// largest copy counts each request once, in full, whatever the order.
    private static func keepLarger(_ entry: TranscriptEntry, in entries: inout [String: TranscriptEntry]) {
        if let known = entries[entry.dedupeKey], known.usage.totalTokens >= entry.usage.totalTokens { return }
        entries[entry.dedupeKey] = entry
    }

    /// Dedupes entries by `dedupeKey`, keeps only entries within [dayStart, dayEnd), and sums
    /// tokens and per-request cost per model.
    static func aggregate(_ entries: some Sequence<TranscriptEntry>, dayStart: Date, dayEnd: Date) -> [String: ModelTotals] {
        // The same request can also appear in several files (resumed sessions).
        var unique: [String: TranscriptEntry] = [:]
        for entry in entries where entry.timestamp >= dayStart && entry.timestamp < dayEnd {
            keepLarger(entry, in: &unique)
        }
        var byModel: [String: ModelTotals] = [:]
        // In a fixed order: floating point sums depend on it, and unchanged
        // transcripts should give exactly the same cost every time.
        for entry in unique.values.sorted(by: { $0.dedupeKey < $1.dedupeKey }) {
            byModel[entry.model, default: ModelTotals()].add(entry)
        }
        return byModel
    }
}

private extension ModelTotals {
    mutating func add(_ entry: TranscriptEntry) {
        usage += entry.usage
        cost += CostCalculator.costUSD(
            model: entry.model, usage: entry.usage, fast: entry.fast, usOnly: entry.usOnly
        ) ?? 0
    }
}

private extension timespec {
    var date: Date { Date(timeIntervalSince1970: Double(tv_sec) + Double(tv_nsec) / 1e9) }
}

// MARK: - Reading

/// Streams `fd` from `offset` to its end and calls `body` with every line that
/// could be an assistant line with usage. Returns the offset after the last
/// complete line: a trailing line without newline is passed to `body` too, but
/// is read again next time, in case it was still being written.
private func readAppended(_ fd: Int32, chunkSize: Int, from start: Int64, _ body: (Data) -> Void) -> Int64 {
    var offset = start
    var capacity = chunkSize
    var buffer = UnsafeMutableRawPointer.allocate(byteCount: capacity, alignment: 16)
    defer { buffer.deallocate() }
    var filled = 0 // bytes in `buffer`, starting at file offset `offset`

    while true {
        if filled == capacity { // a line longer than the buffer
            let larger = UnsafeMutableRawPointer.allocate(byteCount: capacity * 2, alignment: 16)
            larger.copyMemory(from: buffer, byteCount: filled)
            buffer.deallocate()
            buffer = larger
            capacity *= 2
        }
        let n = pread(fd, buffer + filled, capacity - filled, offset + Int64(filled))
        if n < 0, errno == EINTR { continue }
        if n <= 0 { break }

        // Only the new bytes can contain a newline.
        let lastNewline = UnsafeRawBufferPointer(start: buffer + filled, count: n).lastIndex(of: 0x0A)
        filled += n
        guard let lastNewline else { continue }
        let complete = filled - n + lastNewline + 1
        forEachCandidateLine(UnsafeMutableRawBufferPointer(start: buffer, count: complete), body)
        filled -= complete
        memmove(buffer, buffer + complete, filled)
        offset += Int64(complete)
    }
    if filled > 0 {
        forEachCandidateLine(UnsafeMutableRawBufferPointer(start: buffer, count: filled), body)
    }
    return offset
}

/// Calls `body` for the lines in `bytes` that contain both `"assistant"` and
/// `"usage"`. Most of a transcript is tool output and attachments; searching
/// for the marker skips those without splitting or decoding them. (Inside a
/// JSON string the quotes are escaped, so quoted text doesn't match.)
private func forEachCandidateLine(_ bytes: UnsafeMutableRawBufferPointer, _ body: (Data) -> Void) {
    guard let base = bytes.baseAddress else { return }
    var position = 0
    while position < bytes.count,
          let hit = memmem(base + position, bytes.count - position, "\"assistant\"", 11) {
        let hitOffset = base.distance(to: UnsafeMutableRawPointer(mutating: hit))
        var start = hitOffset
        while start > position, bytes[start - 1] != 0x0A { start -= 1 }
        let newline = memchr(hit, 0x0A, bytes.count - hitOffset)
        let end = newline.map { base.distance(to: $0) } ?? bytes.count
        if memmem(base + start, end - start, "\"usage\"", 7) != nil {
            autoreleasepool {
                body(Data(bytesNoCopy: base + start, count: end - start, deallocator: .none))
            }
        }
        position = end + 1
    }
}
