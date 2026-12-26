import Foundation

extension CalendarDisplayZones {
    var showsCities: Bool { viewer.identifier != partner.identifier || viewerCity != partnerCity }

    // City names affect the header only. The original folded grid assumes
    // device-local hours and a 24-hour day, including on an otherwise empty page.
    func usesOriginalDay(on date: Date, device: TimeZone = .current) -> Bool {
        guard viewer.identifier == device.identifier, viewer.identifier == partner.identifier,
              let day = ZonedDayTimeline(containing: date, viewer: viewer, partner: partner)
        else { return false }
        return day.duration == 24 * 3600
    }
}

/// The page has one distance scale, even when the two clocks disagree.
struct DayTimelineScale {
    let zones: CalendarDisplayZones
    let day: ZonedDayTimeline
    let marks: [ZonedDayTimeline.Reading]
    let midnights: [Date]
    let hasRightRail: Bool
    private let hourHeight: CGFloat

    init?(dayStart: Date, zones: CalendarDisplayZones, hourHeight: CGFloat) {
        guard let day = ZonedDayTimeline(containing: dayStart, viewer: zones.viewer, partner: zones.partner) else {
            return nil
        }
        self.zones = zones
        self.day = day
        self.hourHeight = hourHeight
        marks = day.marks
        hasRightRail = !day.sharesScale
        midnights = hasRightRail ? day.partnerDayChanges : []
    }

    func y(_ instant: Date) -> CGFloat {
        CGFloat(instant.timeIntervalSince(day.start)) * hourHeight / 3600
    }

    var height: CGFloat { y(day.end) }

    func indicator(at instant: Date) -> DayTimelineNowIndicator? {
        guard day.position(of: instant) != nil else { return nil }
        return DayTimelineNowIndicator(y: y(instant), date: instant)
    }

    /// Keep the upstream opening rule, including its 08:00 local fallback on a blank day.
    func initialTarget(now: Date, starts: [Date]) -> CGFloat {
        let opening = day.position(of: now) != nil ? now : starts.filter { $0 < day.end }.min()
        if let target = opening {
            return max(0, y(target) - CGFloat(DayTimelineScrollTargetPolicy.leadMinutes) * hourHeight / 60)
        }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zones.viewer
        let morning = calendar.date(
            bySettingHour: DayTimelineScrollTargetPolicy.defaultStartHour, minute: 0, second: 0, of: day.start
        )
        return min(height, max(0, y(morning ?? day.start)))
    }

    func frame(start: Date, end: Date) -> DayTimelineEventFrame? {
        guard let visible = day.visibleInterval(from: start, to: end) else { return nil }
        return DayTimelineEventFrame(y: y(visible.lowerBound), height: y(visible.upperBound) - y(visible.lowerBound))
    }

    static func clock(_ instant: Date, in zone: TimeZone) -> String {
        instant.formatted(Date.FormatStyle(date: .omitted, time: .shortened, timeZone: zone))
    }

    /// Compare original endpoints, including a partner midnight on another page.
    func range(start: Date, end: Date, partner: Bool, strings: ShareCalStrings, compact: Bool = false) -> String {
        let zone = partner ? zones.partner : zones.viewer
        var local = Calendar(identifier: .gregorian)
        local.timeZone = zone
        let days = local.dateComponents([.day], from: local.startOfDay(for: start), to: local.startOfDay(for: end)).day ?? 0
        let first = Self.clock(start, in: zone)
        let last = Self.clock(end, in: zone)
        let offset = partner && zones.viewer.identifier != zones.partner.identifier ? max(0, days) : 0
        if compact { return Self.compactRange(first, last, days: offset) }
        let prefix = offset > 0 ? strings.timelineDayLabel(offset) + " " : ""
        return "\(first) - \(prefix)\(last)"
    }

    /// Keep the clock strings in the system time format. Share an identical day
    /// period only when both endpoints are on the same day, in the same period.
    static func compactRange(_ first: String, _ last: String, days: Int) -> String {
        if days > 0 { return "\(first)–\(last) +\(days)" }
        if let i = first.lastIndex(where: { $0.isNumber }),
           let j = last.lastIndex(where: { $0.isNumber }) {
            let suffix = first[first.index(after: i)...]
            if suffix.contains(where: { $0.isLetter }), suffix == last[last.index(after: j)...] {
                return "\(first[...i])–\(last)"
            }
        }
        if let i = first.firstIndex(where: { $0.isNumber }),
           let j = last.firstIndex(where: { $0.isNumber }) {
            let prefix = first[..<i]
            if prefix.contains(where: { $0.isLetter }), prefix == last[..<j] {
                return "\(first)–\(last[j...])"
            }
        }
        return "\(first)–\(last)"
    }

    func partnerDate(_ instant: Date, weekday: Bool, strings: ShareCalStrings) -> String {
        var format = Date.FormatStyle(locale: strings.language.locale, timeZone: zones.partner)
        format = weekday ? format.weekday(.abbreviated) : format.month(.defaultDigits).day()
        return instant.formatted(format)
    }

    func partnerDayDifference(_ instant: Date) -> Int {
        // Map each wall clock to a UTC day number. Only UTC days have
        // fixed 86400-second boundaries. Use the offset at this instant.
        func ordinal(_ zone: TimeZone) -> Int {
            let seconds = instant.timeIntervalSinceReferenceDate + TimeInterval(zone.secondsFromGMT(for: instant))
            return Int((seconds / 86400).rounded(.down))
        }
        return ordinal(zones.partner) - ordinal(zones.viewer)
    }

    /// Use the same clock and caption bounds for layout and drawing on both rails.
    func clockTop(at instant: Date) -> CGFloat { max(0, y(instant) - 7) }

    private func chipBounds(_ nowY: CGFloat) -> Range<CGFloat> {
        let top = min(height - 18, max(0, nowY - 9))
        return top..<(top + 18)
    }

    func changeLabelTop(at instant: Date, nowY: CGFloat?) -> CGFloat {
        let start = clockTop(at: instant) + 14
        guard let nowY else { return start }
        let chip = chipBounds(nowY)
        return chip.overlaps(start..<(start + 13)) ? chip.upperBound : start
    }

    struct MidnightLabel {
        let clockY: CGFloat
        let dateY: CGFloat
        let weekdayY: CGFloat
    }

    /// Keep both adjacent ticks even when the date boundary is at :15, :30
    /// or :45. At :30 there is room for one line on either side of midnight.
    func midnightLabel(at instant: Date, nowY: CGFloat?) -> MidnightLabel {
        let mid = y(instant)
        var occupied = marks.filter { $0.instant != instant }.map { mark in
            let top = max(0, y(mark.instant) - 7)
            return top..<(top + 14)
        }
        if let nowY { occupied.append(chipBounds(nowY)) }
        for mark in marks where mark.partner.change != nil {
            let top = changeLabelTop(at: mark.instant, nowY: nowY)
            occupied.append(top..<(top + 13))
        }

        // A free position is either the preferred one or flush against a
        // neighbour. Reserve the clock first, then the nearest two captions.
        func reserve(_ size: CGFloat, near preferred: CGFloat) -> CGFloat {
            let candidates = [preferred] + occupied.flatMap { [$0.upperBound, $0.lowerBound - size] }
            let top = candidates.filter { start in
                let slot = start..<(start + size)
                return start >= 0 && slot.upperBound <= height && !occupied.contains { $0.overlaps(slot) }
            }.min { abs($0 - preferred) < abs($1 - preferred) } ?? preferred
            occupied.append(top..<(top + size))
            return top
        }

        let clock = reserve(14, near: mid - 7)
        // A skipped midnight can open just below the top of the viewport.
        // Keep the date together on the new day's side of the jump when possible.
        if marks.contains(where: { $0.instant == instant && $0.partner.change != nil }) {
            let afterJump = max(clock + 14, changeLabelTop(at: instant, nowY: nowY) + 13)
            let date = reserve(26, near: afterJump)
            return MidnightLabel(clockY: clock, dateY: date, weekdayY: date + 13)
        }
        let first = reserve(13, near: clock + 14)
        let second = reserve(13, near: first + 13)
        return MidnightLabel(clockY: clock, dateY: min(first, second), weekdayY: max(first, second))
    }

    /// Reserve room below a tick for a two-line cue. A visible midnight
    /// already explains the following hours, but not yesterday's preceding ones.
    func dateHint(in visible: CGRect, now: Date) -> Date? {
        guard hasRightRail else { return nil }
        let chip = indicator(at: now)?.y
        let labels = midnights.map { midnightLabel(at: $0, nowY: chip) }
        for mark in marks {
            let top = y(mark.instant)
            let start = clockTop(at: mark.instant) + 14
            let cue = start..<(start + 26)
            guard top >= visible.minY, cue.upperBound <= visible.maxY else { continue }
            guard partnerDayDifference(mark.instant) != 0 else { return nil }
            guard mark.partner.change == nil,
                  !midnights.contains(where: { boundary in
                      let mid = y(boundary)
                      return abs(mid - top) <= 38 || (mid >= visible.minY && mid <= top)
                  }),
                  chip.map({ abs($0 - (top + 14)) > 25 }) ?? true else { continue }
            // A displaced date can remain readable after its dashed line has
            // scrolled off screen. Do not repeat it or cover the remaining weekday.
            for (boundary, label) in zip(midnights, labels) {
                if boundary <= mark.instant && label.dateY >= visible.minY &&
                    label.dateY + 13 <= visible.maxY { return nil }
            }
            guard !labels.contains(where: { label in
                cue.overlaps(label.clockY..<(label.clockY + 14)) ||
                cue.overlaps(label.dateY..<(label.dateY + 13)) ||
                cue.overlaps(label.weekdayY..<(label.weekdayY + 13))
            }) else { continue }
            return mark.instant
        }
        return nil
    }
}
