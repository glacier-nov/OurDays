import Foundation

/// Shared by all partner widget sizes. Only authorized, displayable values
/// cross this boundary. The reader checks pairing and access on every read.
enum WidgetAgendaPolicy {
    struct Item: Codable, Equatable {
        /// nil means busy-only. A real title such as "Busy" stays a title.
        let title: String?
        let start: Date
        let end: Date
    }

    struct Snapshot {
        let partnerName: String
        /// The app's actual local query interval. It bounds claims about
        /// empty time, never shortens the duration of a known event.
        let coverage: Range<Date>
        let items: [Item]
    }

    enum Unavailable: String, Codable {
        case unpaired, restricted, waiting
    }

    enum Input {
        case unavailable(Unavailable)
        case authorized(Snapshot)
    }

    enum Upcoming: Equatable {
        case event(Item)
        case noneInSevenDays
        case incomplete
    }

    struct Agenda: Equatable {
        let partnerName: String
        let displayZone: TimeZone
        let usesPartnerTime: Bool
        let today: Date
        let current: Item?
        let additionalCount: Int
        let upcoming: Upcoming
        let previous: Item?
        /// Structural changes only. The running clock counts down separately.
        let nextChange: Date

        var countdownTarget: Date? {
            if let current { return current.end }
            if case let .event(next) = upcoming { return next.start }
            return nil
        }

        func remainingMinutes(at now: Date) -> Int? {
            guard now < nextChange, let target = countdownTarget else { return nil }
            return Int(ceil(target.timeIntervalSince(now) / 60))
        }
    }

    enum State: Equatable {
        case unavailable(Unavailable)
        case ready(Agenda)
    }

    /// Pass nil when dual time is off or unconfigured, even if a saved zone exists.
    static func state(
        for input: Input, at now: Date, viewerZone: TimeZone, activePartnerZone: TimeZone?
    ) -> State {
        let snapshot: Snapshot
        switch input {
        case .unavailable(let reason): return .unavailable(reason)
        case .authorized(let value): snapshot = value
        }
        let zone = activePartnerZone ?? viewerZone
        guard !snapshot.coverage.isEmpty,
              let today = ZonedDayTimeline.days(startingWith: now, count: 1, in: zone),
              let week = ZonedDayTimeline.days(startingWith: now, count: 7, in: zone) else {
            return .unavailable(.waiting)
        }

        let items = snapshot.items.filter { $0.start < $0.end && $0.start < week.upperBound }
        let active = items.filter { $0.start <= now && now < $0.end }
        let current = active.min(by: endsFirst)
        let next = items.filter { now < $0.start }.min(by: startsFirst)
        let inRange = snapshot.coverage.contains(now)
        guard inRange || current != nil || next != nil else { return .unavailable(.waiting) }
        let fullWindow = inRange && snapshot.coverage.upperBound >= week.upperBound
        let upcoming: Upcoming = next.map { .event($0) } ?? (fullWindow ? .noneInSevenDays : .incomplete)

        var previous: Item?
        if current == nil {
            previous = items.filter {
                today.lowerBound <= $0.end && $0.end <= now
            }.max(by: endsFirst)
        }

        var change = today.upperBound
        if now < snapshot.coverage.lowerBound { change = min(change, snapshot.coverage.lowerBound) }
        if inRange && current == nil && next == nil { change = min(change, snapshot.coverage.upperBound) }
        if let current { change = min(change, current.end) }
        if let next { change = min(change, next.start) }
        // Preserve the transition from days to minutes, or from a date
        // to a countdown, even if the minute ticks have run out.
        if let endpoint = current?.end ?? next?.start {
            let changeFormat = endpoint.addingTimeInterval(1 - 86400)
            if changeFormat > now { change = min(change, changeFormat) }
        }
        if let transition = zone.nextDaylightSavingTimeTransition(after: now), transition > now {
            change = min(change, transition)
        }
        return .ready(Agenda(
            partnerName: snapshot.partnerName, displayZone: zone, usesPartnerTime: activePartnerZone != nil,
            today: today.lowerBound, current: current, additionalCount: max(0, active.count - 1),
            upcoming: upcoming, previous: previous, nextChange: change
        ))
    }

    static func endsFirst(_ a: Item, _ b: Item) -> Bool {
        if a.end != b.end { return a.end < b.end }
        return startsFirst(a, b)
    }

    // Equal display values need no persistent record ID to break ties.
    private static func startsFirst(_ a: Item, _ b: Item) -> Bool {
        if a.start != b.start { return a.start < b.start }
        if a.end != b.end { return a.end < b.end }
        if let lhs = a.title, let rhs = b.title { return lhs < rhs }
        return a.title != nil && b.title == nil
    }
}
