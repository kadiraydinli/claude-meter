import Foundation

/// Port of claude-meter-tauri/src-tauri/src/transcript.rs.

public struct TranscriptEntry: Equatable {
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

public enum TranscriptScanner {
    // Two formatters: RFC3339 with or without fractional seconds.
    private static let fractionalFormatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    private static let plainFormatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    private static func parseTimestamp(_ s: String) -> Date? {
        fractionalFormatter.date(from: s) ?? plainFormatter.date(from: s)
    }

    /// Parses one JSONL line into a TranscriptEntry.
    /// Only `type == "assistant"` lines with a `message.usage` object are accepted;
    /// everything else (malformed JSON, wrong type, missing usage/model/timestamp) yields nil.
    /// Uses JSONSerialization (rather than Decodable) for tolerance of arbitrary/extra fields.
    public static func parseLine(_ line: String) -> TranscriptEntry? {
        guard let data = line.data(using: .utf8) else { return nil }
        guard let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        guard let type = obj["type"] as? String, type == "assistant" else { return nil }
        guard let message = obj["message"] as? [String: Any] else { return nil }
        guard let usage = message["usage"] as? [String: Any] else { return nil }
        guard let model = message["model"] as? String else { return nil }
        guard let tsString = obj["timestamp"] as? String, let timestamp = parseTimestamp(tsString) else { return nil }

        func tokenField(_ key: String) -> UInt64 {
            (usage[key] as? NSNumber)?.uint64Value ?? 0
        }

        let msgId = (message["id"] as? String) ?? ""
        let requestId = (obj["requestId"] as? String) ?? ""

        return TranscriptEntry(
            model: model,
            usage: TokenUsage(
                input: tokenField("input_tokens"),
                output: tokenField("output_tokens"),
                cacheWrite: tokenField("cache_creation_input_tokens"),
                cacheRead: tokenField("cache_read_input_tokens"),
                cacheWrite1h: ((usage["cache_creation"] as? [String: Any])?["ephemeral_1h_input_tokens"]
                    as? NSNumber)?.uint64Value ?? 0
            ),
            timestamp: timestamp,
            dedupeKey: "\(msgId):\(requestId)",
            fast: (usage["speed"] as? String) == "fast",
            usOnly: (usage["inference_geo"] as? String) == "us"
        )
    }

    /// Dedupes entries by `dedupeKey`, keeps only entries within [dayStart, dayEnd), and sums
    /// tokens and per-request cost per model.
    public static func aggregate(_ entries: [TranscriptEntry], dayStart: Date, dayEnd: Date) -> [String: ModelTotals] {
        var seen = Set<String>()
        var byModel: [String: ModelTotals] = [:]
        for entry in entries {
            if entry.timestamp < dayStart || entry.timestamp >= dayEnd { continue }
            guard seen.insert(entry.dedupeKey).inserted else { continue }

            var totals = byModel[entry.model] ?? ModelTotals()
            totals.usage += entry.usage
            totals.cost += CostCalculator.costUSD(
                model: entry.model, usage: entry.usage, fast: entry.fast, usOnly: entry.usOnly
            ) ?? 0
            byModel[entry.model] = totals
        }
        return byModel
    }

    /// Scans `root` (…/.claude/projects) for today's usage relative to `now` (interpreted in
    /// `calendar`'s time zone). Files whose mtime is before the local day start are skipped
    /// (they can't contain today's lines). Unreadable files/directories and malformed lines are
    /// tolerated silently.
    public static func scanToday(root: URL, now: Date, calendar: Calendar) -> [String: ModelTotals] {
        let dayStart = calendar.startOfDay(for: now)
        let dayEnd = calendar.date(byAdding: .day, value: 1, to: dayStart) ?? now

        var entries: [TranscriptEntry] = []
        let fm = FileManager.default
        var dirs = [root]

        while let dir = dirs.popLast() {
            guard let items = try? fm.contentsOfDirectory(
                at: dir,
                includingPropertiesForKeys: [.isDirectoryKey, .contentModificationDateKey]
            ) else { continue }

            for item in items {
                let resourceValues = try? item.resourceValues(forKeys: [.isDirectoryKey, .contentModificationDateKey])
                if resourceValues?.isDirectory == true {
                    dirs.append(item)
                } else if item.pathExtension == "jsonl" {
                    if let mtime = resourceValues?.contentModificationDate, mtime < dayStart {
                        continue // not touched today (or later) → no today entries
                    }
                    if let content = try? String(contentsOf: item, encoding: .utf8) {
                        for line in content.split(separator: "\n", omittingEmptySubsequences: true) {
                            if let entry = parseLine(String(line)) {
                                entries.append(entry)
                            }
                        }
                    }
                }
            }
        }

        return aggregate(entries, dayStart: dayStart, dayEnd: dayEnd)
    }

    /// Default `~/.claude/projects` directory, or nil if the home directory is unavailable.
    public static func defaultProjectsDir() -> URL? {
        let home = FileManager.default.homeDirectoryForCurrentUser
        return home.appendingPathComponent(".claude").appendingPathComponent("projects")
    }
}
