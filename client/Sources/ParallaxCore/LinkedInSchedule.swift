import Foundation

/// What LinkedIn's schedule form and stream settings accept.
public enum LinkedInSchedule {
    /// LinkedIn's ingest regions, as its Live Studio lists them.
    public static let regions: [(id: String, name: String)] = [
        ("WEST_US", "US, West"), ("EAST_US_NORTH", "US, Northeast"), ("EAST_US_SOUTH", "US, Southeast"),
        ("SOUTH_CENTRAL_US", "US, South Central"), ("CENTRAL_US", "US, Central"), ("NORTH_EUROPE", "Europe, North"),
        ("WEST_EUROPE", "Europe, West"), ("SOUTH_AMERICA", "South America"),
    ]

    /// The soonest start the schedule form takes for a stream that starts
    /// now: the next quarter hour, as the form writes it ("12/2/2026",
    /// "04:45 PM"). At least `lead` away, so the slot hasn't passed by the
    /// time the form is filled in. LinkedIn lets a stream go live from 15
    /// minutes before its start, so any such slot can start right away.
    public static func nextSlot(after now: Date = .now, lead: TimeInterval = 180, timeZone: TimeZone = .current)
        -> (date: String, time: String) {
        // Round up in local time, for zones that aren't a whole quarter hour from UTC.
        let offset = TimeInterval(timeZone.secondsFromGMT(for: now))
        let local = now.timeIntervalSinceReferenceDate + offset + lead
        let slot = Date(timeIntervalSinceReferenceDate: (local / 900).rounded(.up) * 900 - offset)
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.timeZone = timeZone
        format.dateFormat = "M/d/yyyy"
        let date = format.string(from: slot)
        format.dateFormat = "hh:mm a"
        return (date, format.string(from: slot))
    }
}
