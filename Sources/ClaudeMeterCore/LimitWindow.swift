import Foundation

/// One usage limit window (5-hour session or weekly): how much of it is used
/// (0–100) and when it resets, if known.
public struct LimitWindow: Equatable, Sendable {
    public let utilization: Double
    public let resetsAt: Date?

    public init(utilization: Double, resetsAt: Date?) {
        self.utilization = utilization
        self.resetsAt = resetsAt
    }
}
