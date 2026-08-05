import Foundation

/// Port of claude-meter-tauri/src-tauri/src/usage_api.rs.

public struct LimitWindow: Equatable, Sendable {
    public let utilization: Double
    public let resetsAt: Date?

    public init(utilization: Double, resetsAt: Date?) {
        self.utilization = utilization
        self.resetsAt = resetsAt
    }
}

/// A model/surface-scoped limit from the `limits` array (e.g. the separate
/// weekly limit for Fable), labeled with the API's display name.
public struct ScopedLimit: Equatable, Sendable {
    public let label: String
    public let utilization: Double
    public let resetsAt: Date?

    public init(label: String, utilization: Double, resetsAt: Date?) {
        self.label = label
        self.utilization = utilization
        self.resetsAt = resetsAt
    }
}

public struct UsageSnapshot: Equatable, Sendable {
    public let session: LimitWindow?
    public let weekly: LimitWindow?
    public let scoped: [ScopedLimit]

    public init(session: LimitWindow?, weekly: LimitWindow?, scoped: [ScopedLimit]) {
        self.session = session
        self.weekly = weekly
        self.scoped = scoped
    }
}

public enum FetchError: Error, Equatable {
    case unauthorized
    case http(Int)
    case network(String)
    case parse
}

// MARK: - Raw decoding structs (mirror RawUsage/RawWindow/RawLimit/RawScope/RawModel from usage_api.rs)

private struct RawWindow: Decodable {
    let utilization: Double?
    let resetsAt: String?

    enum CodingKeys: String, CodingKey {
        case utilization
        case resetsAt = "resets_at"
    }
}

private struct RawModel: Decodable {
    let displayName: String?

    enum CodingKeys: String, CodingKey {
        case displayName = "display_name"
    }
}

private struct RawScope: Decodable {
    let model: RawModel?
}

private struct RawLimit: Decodable {
    let kind: String?
    let percent: Double?
    let resetsAt: String?
    let scope: RawScope?

    enum CodingKeys: String, CodingKey {
        case kind
        case percent
        case resetsAt = "resets_at"
        case scope
    }
}

private struct RawUsage: Decodable {
    let fiveHour: RawWindow?
    let sevenDay: RawWindow?
    let limits: [RawLimit]?

    enum CodingKeys: String, CodingKey {
        case fiveHour = "five_hour"
        case sevenDay = "seven_day"
        case limits
    }
}

public enum UsageAPI {
    public static let usageURL = URL(string: "https://api.anthropic.com/api/oauth/usage")!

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

    /// Parses an RFC3339 date string, trying fractional-seconds first, then plain.
    /// Returns nil (rather than throwing) if both fail, so callers can degrade gracefully.
    private static func parseDate(_ s: String?) -> Date? {
        guard let s else { return nil }
        return fractionalFormatter.date(from: s) ?? plainFormatter.date(from: s)
    }

    /// Converts a raw window to a structured LimitWindow.
    ///
    /// If the raw window lacks a `utilization` value, returns nil (the window is incomplete).
    /// If `resets_at` is present but fails to parse as RFC3339, it degrades to nil rather than
    /// causing the entire window to fail. This allows the countdown to be omitted gracefully
    /// while still displaying the utilization percentage.
    private static func toWindow(_ raw: RawWindow?) -> LimitWindow? {
        guard let raw, let utilization = raw.utilization else { return nil }
        return LimitWindow(utilization: utilization, resetsAt: parseDate(raw.resetsAt))
    }

    /// Parses a raw usage API response body into a UsageSnapshot.
    /// Unknown fields are ignored (tolerant parsing via JSONDecoder's default behavior).
    public static func parse(_ data: Data) throws -> UsageSnapshot {
        let raw = try JSONDecoder().decode(RawUsage.self, from: data)
        let scoped: [ScopedLimit] = (raw.limits ?? []).compactMap { limit -> ScopedLimit? in
            guard limit.kind == "weekly_scoped" else { return nil }
            guard let label = limit.scope?.model?.displayName else { return nil }
            guard let utilization = limit.percent else { return nil }
            return ScopedLimit(label: label, utilization: utilization, resetsAt: parseDate(limit.resetsAt))
        }
        return UsageSnapshot(
            session: toWindow(raw.fiveHour),
            weekly: toWindow(raw.sevenDay),
            scoped: scoped
        )
    }

    /// Classifies an HTTP status code into a FetchError, or nil for success (2xx).
    public static func classifyStatus(_ code: Int) -> FetchError? {
        switch code {
        case 200...299:
            return nil
        case 401:
            return .unauthorized
        default:
            return .http(code)
        }
    }

    /// Fetches and parses the usage snapshot from the Anthropic OAuth usage endpoint.
    /// The caller's URLSession is responsible for timeout configuration.
    public static func fetch(token: String, session: URLSession) async -> Result<UsageSnapshot, FetchError> {
        var request = URLRequest(url: usageURL)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("oauth-2025-04-20", forHTTPHeaderField: "anthropic-beta")

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            return .failure(.network(error.localizedDescription))
        }

        guard let httpResponse = response as? HTTPURLResponse else {
            return .failure(.network("non-HTTP response"))
        }

        if let err = classifyStatus(httpResponse.statusCode) {
            return .failure(err)
        }

        do {
            return .success(try parse(data))
        } catch {
            return .failure(.parse)
        }
    }
}
