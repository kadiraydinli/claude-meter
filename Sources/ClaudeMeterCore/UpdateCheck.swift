import Foundation

/// Port of claude-meter-tauri/src-tauri/src/update.rs.
///
/// Lightweight daily update check against the GitHub Releases API.
/// Failures (offline, rate limit, private repo) are silently treated as
/// "no update" — the check must never disturb normal operation.
public enum UpdateCheck {
    public static let releasesPageURL = URL(string: "https://github.com/kadiraydinli/claude-meter/releases/latest")!

    private static let defaultAPIURL =
        URL(string: "https://api.github.com/repos/kadiraydinli/claude-meter/releases/latest")!

    /// The endpoint is overridable via env for manual end-to-end testing
    /// (e.g. CLAUDEMETER_RELEASES_API=http://127.0.0.1:8765/latest.json).
    public static func apiURL() -> URL {
        if let raw = ProcessInfo.processInfo.environment["CLAUDEMETER_RELEASES_API"],
           let url = URL(string: raw), !raw.isEmpty {
            return url
        }
        return defaultAPIURL
    }

    private struct RawRelease: Decodable {
        let tagName: String?

        enum CodingKeys: String, CodingKey {
            case tagName = "tag_name"
        }
    }

    /// Fetches the latest release tag (e.g. "v0.2.0"). `nil` on any failure.
    public static func latestReleaseTag(session: URLSession) async -> String? {
        var request = URLRequest(url: apiURL())
        // the GitHub API rejects requests without a User-Agent
        request.setValue("ClaudeMeter", forHTTPHeaderField: "User-Agent")
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            return nil
        }

        guard let httpResponse = response as? HTTPURLResponse,
              (200...299).contains(httpResponse.statusCode) else {
            return nil
        }

        guard let release = try? JSONDecoder().decode(RawRelease.self, from: data) else {
            return nil
        }
        return release.tagName
    }

    /// Parses a version string of the form "vMAJOR.MINOR.PATCH" (leading "v"
    /// optional, patch optional/defaults to 0). `nil` if any present
    /// component fails to parse as an unsigned integer.
    private static func parseSemver(_ v: String) -> (UInt64, UInt64, UInt64)? {
        var trimmed = Substring(v.trimmingCharacters(in: .whitespacesAndNewlines))
        while trimmed.first == "v" {
            trimmed.removeFirst()
        }
        let parts = trimmed.split(separator: ".", maxSplits: 2, omittingEmptySubsequences: false)
        guard parts.count >= 2 else { return nil }
        guard let major = UInt64(parts[0]) else { return nil }
        guard let minor = UInt64(parts[1]) else { return nil }
        let patch: UInt64
        if parts.count >= 3 {
            guard let p = UInt64(parts[2]) else { return nil }
            patch = p
        } else {
            patch = 0
        }
        return (major, minor, patch)
    }

    /// True when `remote` (a release tag) is a strictly newer version than
    /// `current` (the app's version). Unparseable input → false.
    public static func isNewer(remote: String, current: String) -> Bool {
        guard let r = parseSemver(remote), let c = parseSemver(current) else {
            return false
        }
        return r > c
    }
}
