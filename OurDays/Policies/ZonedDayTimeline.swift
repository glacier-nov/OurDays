import Foundation

/// One viewer-local calendar day. Positions are elapsed seconds from its start.
/// The instant, not the local hour, identifies each mark on a repeated hour.
struct ZonedDayTimeline {
    enum Change: Equatable {
        case forward, backward
    }

    struct Clock {
        let hour: Int
        let minute: Int
        let change: Change?
    }

    struct Reading {
        let instant: Date
        let elapsed: TimeInterval
        let viewer: Clock
        let partner: Clock
    }

    private let viewer: Calendar
    private let partner: Calendar
    let start: Date
    let end: Date
    var duration: TimeInterval { end.timeIntervalSince(start) }

    init?(containing instant: Date, viewer: TimeZone, partner: TimeZone) {
        guard let bounds = Self.days(startingWith: instant, count: 1, in: viewer) else { return nil }
        self.viewer = Self.calendar(in: viewer)
        self.partner = Self.calendar(in: partner)
        start = bounds.lowerBound
        end = bounds.upperBound
    }

    private static func calendar(in zone: TimeZone) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        return calendar
    }

    /// Whole local days, including the day containing the supplied instant.
    /// A day can start after 00:00. Never propagate that gap to the next day.
    static func days(startingWith instant: Date, count: Int, in zone: TimeZone) -> Range<Date>? {
        guard count > 0 else { return nil }
        let calendar = calendar(in: zone)
        let start = calendar.startOfDay(for: instant)
        var boundary = start
        for _ in 0..<count {
            guard let day = calendar.dateInterval(of: .day, for: boundary), day.end > boundary else {
                return nil
            }
            boundary = day.end
        }
        return start..<boundary
    }

    func position(of instant: Date) -> TimeInterval? {
        guard start <= instant, instant < end else { return nil }
        return instant.timeIntervalSince(start)
    }

    /// Clip only the geometry. Keep the original endpoints for the event label.
    func visibleInterval(from eventStart: Date, to eventEnd: Date) -> Range<Date>? {
        let lower = max(start, eventStart)
        let upper = min(end, eventEnd)
        guard lower < upper else { return nil }
        return lower..<upper
    }

    var partnerDayChanges: [Date] {
        var dates: [Date] = []
        var cursor = start
        while let next = partner.dateInterval(of: .day, for: cursor)?.end, cursor < next, next < end {
            dates.append(next)
            cursor = next
        }
        return dates
    }

    /// Check every constant-offset segment, including changes between two ticks.
    /// The end belongs to tomorrow.
    var sharesScale: Bool {
        let left = viewer.timeZone
        let right = partner.timeZone
        if left == right { return true }
        var cursor = start
        while cursor < end {
            guard left.secondsFromGMT(for: cursor) == right.secondsFromGMT(for: cursor) else { return false }
            let next = min(
                left.nextDaylightSavingTimeTransition(after: cursor) ?? end,
                right.nextDaylightSavingTimeTransition(after: cursor) ?? end
            )
            guard next > cursor else { return false }
            cursor = next
        }
        return true
    }

    func reading(at instant: Date) -> Reading {
        reading(at: instant, since: instant)
    }

    private func reading(at instant: Date, since previous: Date) -> Reading {
        func clock(_ calendar: Calendar) -> Clock {
            let zone = calendar.timeZone
            let delta = zone.secondsFromGMT(for: instant) - zone.secondsFromGMT(for: previous)
            let change: Change? = delta == 0 ? nil : (delta > 0 ? .forward : .backward)
            return Clock(
                hour: calendar.component(.hour, from: instant),
                minute: calendar.component(.minute, from: instant),
                change: change
            )
        }
        return Reading(
            instant: instant, elapsed: instant.timeIntervalSince(start),
            viewer: clock(viewer), partner: clock(partner)
        )
    }

    /// Walk elapsed time, realigning to the viewer's whole hour after fractional
    /// changes (e.g. Lord Howe). Partner midnight is independent of this grid.
    var marks: [Reading] {
        var marks: [Reading] = []
        var cursor = start
        while cursor < end {
            let minutes = viewer.component(.minute, from: cursor)
            let seconds = viewer.component(.second, from: cursor)
            if minutes == 0, seconds == 0 {
                // A partner transition after yesterday's last line belongs
                // on today's first line, even if it did not happen at midnight.
                let previous = marks.last?.instant ?? viewer.nextDate(
                    after: cursor, matching: DateComponents(minute: 0, second: 0),
                    matchingPolicy: .strict, repeatedTimePolicy: .last, direction: .backward
                ) ?? start.addingTimeInterval(-1)
                marks.append(reading(at: cursor, since: previous))
            }
            let next = cursor.addingTimeInterval(TimeInterval(3600 - minutes * 60 - seconds))
            if let transition = viewer.timeZone.nextDaylightSavingTimeTransition(after: cursor),
               transition > cursor, transition < next {
                cursor = transition
            } else {
                cursor = next
            }
        }
        return marks
    }
}
