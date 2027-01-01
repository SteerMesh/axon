import Foundation

/// Strict parser for ISO 8601 date-times that carry an explicit UTC offset
/// (`2027-01-01T14:05:00-05:00`, `2027-01-01T19:05Z`). Dates without an offset,
/// date-only values and out-of-range fields (Feb 30, 25:00) are rejected.
enum ISO8601Offset {
    nonisolated(unsafe) private static let pattern = try! Regex(
        #"^(\d{4})-(\d{2})-(\d{2})T(\d{2}):(\d{2})(?::(\d{2})(?:\.(\d{1,9}))?)?(Z|([+-])(\d{2}):(\d{2}))$"#
    )

    static func parse(_ text: String) -> Date? {
        guard text.utf16.count <= 40,
              let match = try? pattern.wholeMatch(in: text) else { return nil }
        func int(_ index: Int) -> Int? {
            guard let sub = match.output[index].substring else { return nil }
            return Int(sub)
        }
        guard let year = int(1), let month = int(2), let day = int(3),
              let hour = int(4), let minute = int(5) else { return nil }
        let second = int(6) ?? 0
        guard (2000...2100).contains(year), (1...12).contains(month), (1...31).contains(day), (0...23).contains(hour),
              (0...59).contains(minute), (0...59).contains(second) else { return nil }

        var offsetSeconds = 0
        if match.output[8].substring != "Z" {
            guard let sign = match.output[9].substring, let oh = int(10), let om = int(11),
                  (0...23).contains(oh), (0...59).contains(om) else { return nil }
            offsetSeconds = (oh * 3600 + om * 60) * (sign == "-" ? -1 : 1)
        }
        guard let zone = TimeZone(secondsFromGMT: offsetSeconds) else { return nil }

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let components = DateComponents(year: year, month: month, day: day,
                                        hour: hour, minute: minute, second: second)
        guard let date = calendar.date(from: components) else { return nil }
        // Reject dates that do not exist (Calendar silently rolls Feb 30 into March).
        let check = calendar.dateComponents([.year, .month, .day], from: date)
        guard check.year == year, check.month == month, check.day == day else { return nil }

        var fraction = 0.0
        if let frac = match.output[7].substring {
            fraction = Double("0." + frac) ?? 0
        }
        return date.addingTimeInterval(fraction)
    }

    /// `2027-01-01T14:05:00-05:00` in the given time zone.
    static func format(_ date: Date, timeZone: TimeZone) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.timeZone = timeZone
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.string(from: date)
    }
}
