import Foundation

/// Keep structural updates separate from the short horizon of display ticks.
struct WidgetAgendaTimeline {
    struct Header: Equatable {
        let name: String
        let zone: TimeZone
        let city: String?
        let publication: UUID?
    }

    struct Entry: Equatable {
        let date: Date
        let state: WidgetAgendaPolicy.State
        let header: Header?

        /// Animation key only. Minute ticks share it until the next agenda
        /// boundary or publication. It must not change SwiftUI view identity.
        struct FaceID: Hashable {
            let publication: UUID?
            let boundary: Date
        }

        func faceID(at instant: Date) -> FaceID? {
            guard isCurrent(at: instant), let header, case .ready(let agenda) = state else { return nil }
            return FaceID(publication: header.publication, boundary: agenda.nextChange)
        }

        // A provider can render a scheduled entry before its effective date.
        // Selection still uses isCurrent(at:) with the actual instant.
        func presentationDate(renderedAt instant: Date) -> Date {
            max(date, instant)
        }

        /// Never keep rendering an old title if its next boundary is already past.
        func isCurrent(at instant: Date) -> Bool {
            guard instant >= date else { return false }
            if case .ready(let agenda) = state { return instant < agenda.nextChange }
            return true
        }

        /// A gap can span midnight. Only actual elapsed time controls its label.
        private func deadline(at now: Date) -> Date? {
            guard isCurrent(at: now), case .ready(let agenda) = state,
                  let target = agenda.countdownTarget, now < target,
                  agenda.current != nil || target.timeIntervalSince(now) < 86400 else { return nil }
            return target
        }

        var timer: ClosedRange<Date>? {
            deadline(at: date).map { date...$0 }
        }

        func countdown(at now: Date, language: AppLanguage) -> String? {
            guard let target = deadline(at: now), case .ready(let agenda) = state else { return nil }
            let seconds = target.timeIntervalSince(now)
            let strings = ShareCalStrings(language: language)
            var parts = [agenda.current == nil ? strings.agendaStartsIn : strings.agendaLeft]
            func append(_ value: Int, _ unit: String) {
                if value > 0 { parts.append("\(value) \(unit)") }
            }
            if seconds >= 86400 {
                let hours = Int(seconds / 3600)
                append(hours / 24, strings.agendaDays(hours / 24))
                append(hours % 24, strings.agendaHour)
            } else {
                let minutes = Int(ceil(seconds / 60))
                append(minutes / 60, strings.agendaHour)
                append(minutes % 60, strings.agendaMinute)
            }
            return parts.joined(separator: " ")
        }

        /// Wall minutes drive the clock. Countdown changes are measured backwards
        /// from the endpoint, which can fall between two wall minutes.
        func displayTicks(before cutoff: Date) -> [Date] {
            guard case .ready(let agenda) = state else { return [] }
            let end = min(cutoff, agenda.nextChange)
            var ticks = Set<Date>()
            var wall = Date(timeIntervalSinceReferenceDate: (floor(date.timeIntervalSinceReferenceDate / 60) + 1) * 60)
            while wall < end {
                ticks.insert(wall)
                wall = wall.addingTimeInterval(60)
            }
            if let target = agenda.countdownTarget {
                var cursor = date
                while cursor < end {
                    let seconds = target.timeIntervalSince(cursor)
                    let next: Date
                    if seconds >= 86400 {
                        // At exactly 24h the old rule still applies. Schedule
                        // the next second, not two dates a fraction of a ms apart.
                        let boundary = agenda.current == nil ? 86400 : floor(seconds / 3600) * 3600
                        next = target.addingTimeInterval(1 - boundary)
                    } else {
                        next = target.addingTimeInterval(-(ceil(seconds / 60) - 1) * 60)
                    }
                    guard next > cursor, next < end else { break }
                    ticks.insert(next)
                    cursor = next
                }
            }
            return ticks.sorted()
        }

        // Announce the same authorized endpoints and countdown as the card.
        // Only use the resolved, already redacted entry. Never fetch a title.
        func spokenSummary(at now: Date, language: AppLanguage, includePrevious: Bool) -> String {
            let chinese = language == .chinese
            let strings = ShareCalStrings(language: language)
            let waiting = WidgetAgendaPolicy.Unavailable.waiting.message(language)
            guard isCurrent(at: now) else { return waiting }
            if case .unavailable(let reason) = state { return reason.message(language) }
            guard case .ready(let agenda) = state, let header else { return waiting }
            let clock = WidgetAgendaClock(zone: header.zone, today: now, language: language)
            var parts = [header.name, header.city ?? strings.agendaLocal,
                         clock.dateLabel(now), clock.time(now)]
            let busy = strings.agendaBusy
            if let current = agenda.current {
                parts += [strings.agendaNow, current.title ?? busy, clock.range(current)]
                let count = agenda.additionalCount
                if count > 0 {
                    parts.append(strings.agendaMore(count))
                }
            } else {
                parts.append(strings.agendaFree)
            }
            if let remaining = countdown(at: now, language: language) { parts.append(remaining) }
            switch agenda.upcoming {
            case .event(let next):
                parts += [strings.agendaNext, next.title ?? busy, clock.range(next)]
            case .noneInSevenDays:
                parts.append(strings.agendaEmpty)
            case .incomplete:
                parts.append(strings.agendaPending)
            }
            if includePrevious, agenda.current == nil, let previous = agenda.previous {
                parts += [strings.agendaPrevious, previous.title ?? busy, strings.agendaEnded, clock.time(previous.end)]
            }
            return parts.joined(separator: chinese ? "，" : ", ")
        }
    }

    let entries: [Entry]
    /// Request an earlier reload when a densely packed timeline reaches its budget.
    let reloadAfter: Date?

    func entry(at instant: Date) -> Entry? {
        guard let entry = entries.last(where: { $0.isCurrent(at: instant) }) else { return nil }
        return Entry(date: instant, state: entry.state, header: entry.header)
    }

    /// Reserve structural entries independently of clock ticks. Only the
    /// store's current authorized publication may supply a name.
    static func plan(
        for input: WidgetAgendaPolicy.Input, at now: Date, viewerZone: TimeZone,
        activePartnerZone: TimeZone?, partnerCity: String?,
        limit: Int = 96, publication: UUID? = nil
    ) -> WidgetAgendaTimeline {
        func header(_ name: String) -> Header {
            let city = activePartnerZone.map { zone in
                let custom = partnerCity?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                return custom.isEmpty ? String(zone.identifier.split(separator: "/").last ?? "")
                    .replacingOccurrences(of: "_", with: " ") : custom
            }
            return Header(name: name, zone: activePartnerZone ?? viewerZone, city: city, publication: publication)
        }
        var entries: [Entry] = []
        var date = now
        while entries.count < max(1, limit) {
            let state = WidgetAgendaPolicy.state(
                for: input, at: date, viewerZone: viewerZone, activePartnerZone: activePartnerZone
            )
            switch state {
            case .unavailable:
                entries.append(Entry(date: date, state: state, header: nil))
                return WidgetAgendaTimeline(entries: entries, reloadAfter: nil)
            case .ready(let agenda):
                guard agenda.nextChange > date else { break }
                entries.append(Entry(date: date, state: state, header: header(agenda.partnerName)))
                date = agenda.nextChange
                continue
            }
            break
        }
        // A missed reload cannot leave an old meeting running indefinitely.
        // Use the next real change as a safe stop only for a visible item.
        // An empty calendar does not acquire an artificial expiration date.
        let span = date.timeIntervalSince(now)
        let reload = date.addingTimeInterval(-min(600, span / 2))
        if case .ready(let last) = entries.last?.state,
           last.countdownTarget != nil || last.previous != nil {
            entries.append(Entry(date: date, state: .unavailable(.waiting), header: nil))
        } else if case .unavailable = WidgetAgendaPolicy.state(
            for: input, at: date, viewerZone: viewerZone, activePartnerZone: activePartnerZone
        ) {
            entries.append(Entry(date: date, state: .unavailable(.waiting), header: nil))
        }
        return WidgetAgendaTimeline(entries: entries, reloadAfter: reload)
    }
}

extension WidgetAgendaPolicy.Unavailable {
    func message(_ language: AppLanguage) -> String {
        let strings = ShareCalStrings(language: language)
        switch self {
        case .unpaired: return strings.agendaUnpaired
        case .restricted: return strings.agendaRestricted
        case .waiting: return strings.agendaWaiting
        }
    }
}

/// All endpoints use the same display zone, including the previous event's end.
/// The chosen app language controls captions, the device clock controls AM/PM.
struct WidgetAgendaClock {
    let zone: TimeZone
    let today: Date
    let language: AppLanguage
    var clockLocale: Locale = .autoupdatingCurrent
    private var strings: ShareCalStrings { .init(language: language) }

    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        return calendar
    }

    func dayOffset(_ date: Date, from reference: Date? = nil) -> Int {
        let cal = calendar
        return cal.dateComponents([.day], from: cal.startOfDay(for: reference ?? today),
                                  to: cal.startOfDay(for: date)).day ?? 0
    }

    func dateLabel(_ date: Date) -> String {
        let style = Date.FormatStyle(locale: language.locale, timeZone: zone)
        return date.formatted(style.month(.abbreviated).day().weekday(.abbreviated))
    }

    func dayLabel(_ date: Date) -> String? {
        switch dayOffset(date) {
        case 0: return nil
        case 1: return strings.agendaTomorrow
        case -1: return strings.agendaYesterday
        default:
            let style = Date.FormatStyle(locale: language.locale, timeZone: zone)
            return date.formatted(style.month(.abbreviated).day())
        }
    }

    private func repeated(_ date: Date) -> Bool {
        guard let transition = zone.nextDaylightSavingTimeTransition(after: date.addingTimeInterval(-86400)) else {
            return false
        }
        let seconds = zone.secondsFromGMT(for: transition.addingTimeInterval(-1)) - zone.secondsFromGMT(for: transition)
        let delta = date.timeIntervalSince(transition)
        return seconds > 0 && delta >= -TimeInterval(seconds) && delta < TimeInterval(seconds)
    }

    func time(_ date: Date, clarify: Bool = false) -> String {
        let time = date.formatted(Date.FormatStyle(date: .omitted, time: .shortened, locale: clockLocale, timeZone: zone))
        guard clarify || repeated(date) else { return time }
        let offset = zone.secondsFromGMT(for: date)
        if zone.identifier == "Europe/London", offset == 3600 || offset == 0 {
            return time + (offset == 3600 ? " BST" : " GMT")
        }
        return time + " " + (zone.abbreviation(for: date) ?? date.formatted(Date.FormatStyle(timeZone: zone).timeZone(.iso8601(.short))))
    }

    func range(_ item: WidgetAgendaPolicy.Item, includeDay: Bool = true) -> String {
        let clarify = zone.secondsFromGMT(for: item.start) != zone.secondsFromGMT(for: item.end)
            || repeated(item.start) || repeated(item.end)
        let start = includeDay ? dayLabel(item.start) : nil
        let span = dayOffset(item.end, from: item.start)
        let end: String?
        if span == 0 || dayOffset(item.end) == 0 {
            end = nil
        } else if span == 1 {
            end = strings.agendaNextDay
        } else {
            end = dayLabel(item.end)
        }
        var from = time(item.start, clarify: clarify)
        var to = time(item.end, clarify: clarify)
        // Compact only a shared AM/PM marker, retaining both across noon,
        // midnight or a repeated hour. Some locales put the marker first.
        if span == 0 && !clarify {
            let formatter = DateFormatterCache.formatter(template: "jmm", locale: clockLocale, calendar: calendar)
            for marker in [formatter.amSymbol, formatter.pmSymbol].compactMap({ $0 }) where !marker.isEmpty {
                if from.hasSuffix(marker) && to.hasSuffix(marker) {
                    from = String(from.dropLast(marker.count)).trimmingCharacters(in: .whitespaces)
                } else if from.hasPrefix(marker) && to.hasPrefix(marker) {
                    to = String(to.dropFirst(marker.count)).trimmingCharacters(in: .whitespaces)
                }
            }
        }
        let left = [start, from].compactMap { $0 }.joined(separator: " ")
        let right = [end, to].compactMap { $0 }.joined(separator: " ")
        return "\(left) – \(right)"
    }
}
