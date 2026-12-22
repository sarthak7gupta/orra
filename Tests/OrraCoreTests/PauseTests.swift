import Foundation
import OrraCore
import Testing

@Suite("Timed pauses")
struct PauseTests {
    @Test("Minutes count from now, and tomorrow means 6 AM")
    func lengths() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "Asia/Kolkata"))
        func date(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
            calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute))!
        }
        #expect(PauseLength.fifteen.end(from: date(22, 23, 50), calendar: calendar) == date(23, 0, 5))
        for (now, end) in [(date(22, 9), date(23, 6)), (date(22, 23, 59), date(23, 6)), (date(23, 1), date(23, 6)), (date(23, 5), date(24, 6))] {
            #expect(PauseLength.tomorrow.end(from: now, calendar: calendar) == end)
        }
    }

    @Test("Pauses survive a restart, apply only to their app and end on time")
    func expiry() throws {
        let now = Date(timeIntervalSinceReferenceDate: 800_000_000)
        var settings = OrraSettings(excludedBundleIDs: ["com.bank"])
        settings.paused = true
        settings.pausedUntil = now.addingTimeInterval(300)
        settings.appPauses = ["com.slack": now.addingTimeInterval(300), "com.old": now]
        settings = try JSONDecoder().decode(OrraSettings.self, from: JSONEncoder().encode(settings))

        #expect(settings.pauseEnd(in: "com.slack", at: now) != nil)
        #expect(settings.pauseEnd(in: "com.other", at: now) == nil && settings.pauseEnd(in: nil, at: now) == nil)
        #expect(Set(settings.blockedBundleIDs(at: now)) == ["com.bank", "com.slack"])

        settings.endFinishedPauses(at: now)
        #expect(settings.paused && Array(settings.appPauses.keys) == ["com.slack"])
        settings.endFinishedPauses(at: now.addingTimeInterval(300))
        #expect(!settings.paused && settings.pausedUntil == nil && settings.appPauses.isEmpty)

        // A pause without an end lasts until the user resumes.
        settings.paused = true
        settings.endFinishedPauses(at: .distantFuture)
        #expect(settings.paused)
    }
}
