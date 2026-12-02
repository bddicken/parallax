import Foundation
import Testing
@testable import ParallaxCore

@Suite struct LinkedInScheduleTests {
    private let phoenix = TimeZone(identifier: "America/Phoenix")!

    private func slot(_ iso: String, in zone: TimeZone? = nil) -> String {
        let now = ISO8601DateFormatter().date(from: iso)!
        let (date, time) = LinkedInSchedule.nextSlot(after: now, timeZone: zone ?? phoenix)
        return "\(date) \(time)"
    }

    @Test func picksTheNextQuarterHourAsTheFormWritesIt() {
        // 4:39 PM in Phoenix.
        #expect(slot("2026-12-01T23:39:00Z") == "12/1/2026 04:45 PM")
        #expect(slot("2026-12-01T16:50:00Z") == "12/1/2026 10:00 AM")
    }

    @Test func skipsASlotThatIsAboutToPass() {
        #expect(slot("2026-12-01T23:43:00Z") == "12/1/2026 05:00 PM")
        #expect(slot("2026-12-01T23:45:00Z") == "12/1/2026 05:00 PM")
    }

    @Test func rollsOverMidnight() {
        #expect(slot("2026-12-02T06:55:00Z") == "12/2/2026 12:00 AM")
    }

    @Test func roundsInLocalTimeWhereTheOffsetIsOdd() {
        // 10:20 PM in Kathmandu (UTC+5:45).
        #expect(slot("2026-12-01T16:35:00Z", in: TimeZone(identifier: "Asia/Kathmandu")!) == "12/1/2026 10:30 PM")
    }
}
