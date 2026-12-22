import Foundation

public enum PauseLength: Int, CaseIterable, Sendable {
    case five = 5, fifteen = 15, thirty = 30, tomorrow = 0

    public var title: String {
        self == .tomorrow ? "Until Tomorrow Morning" : "For \(rawValue) Minutes"
    }

    /// "Tomorrow" ends at 6 AM, so a pause set late in the evening doesn't end at midnight.
    /// After midnight that means the coming morning, unless it is less than three hours away.
    public func end(from now: Date = Date(), calendar: Calendar = .current) -> Date {
        guard self == .tomorrow else { return now.addingTimeInterval(Double(rawValue) * 60) }
        return calendar.nextDate(after: now.addingTimeInterval(3 * 3600), matching: DateComponents(hour: 6), matchingPolicy: .nextTime)
            ?? now.addingTimeInterval(12 * 3600)
    }
}

extension OrraSettings {
    /// When the pause in this app ends, or nil if Orra works there.
    public func pauseEnd(in bundleID: String?, at now: Date = Date()) -> Date? {
        guard let bundleID, let end = appPauses[bundleID], end > now else { return nil }
        return end
    }

    /// Private apps plus the ones paused right now. Typing features stay off in all of them.
    public func blockedBundleIDs(at now: Date = Date()) -> [String] {
        excludedBundleIDs + appPauses.filter { $0.value > now }.keys
    }

    /// Clears pauses that ended, also while Orra wasn't running.
    public mutating func endFinishedPauses(at now: Date = Date()) {
        appPauses = appPauses.filter { $0.value > now }
        if let end = pausedUntil, end <= now {
            paused = false
            pausedUntil = nil
        }
    }
}
