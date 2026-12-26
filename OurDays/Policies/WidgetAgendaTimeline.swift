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

        /// The whole face changes together when a different publication or
        /// agenda replaces it. Minute ticks keep the same identity. Never use
        /// names, calendar titles or the spoken label as SwiftUI view IDs.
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
            let chinese = language == .chinese
            let prefix = agenda.current == nil ? (chinese ? "还有" : "Starts in") : (chinese ? "还剩" : "Left")
            var parts = [prefix]
            func append(_ value: Int, _ unit: String, _ zh: String) {
                if value > 0 { parts.append(chinese ? "\(value) \(zh)" : "\(value) \(unit)") }
            }
            if seconds >= 86400 {
                let hours = Int(seconds / 3600)
                append(hours / 24, hours / 24 == 1 ? "day" : "days", "天")
                append(hours % 24, "hr", "小时")
            } else {
                let minutes = Int(ceil(seconds / 60))
                append(minutes / 60, "hr", "小时")
                append(minutes % 60, "min", "分钟")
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
            func text(_ english: String, _ zh: String) -> String { chinese ? zh : english }
            let waiting = WidgetAgendaPolicy.Unavailable.waiting.message(language)
            guard isCurrent(at: now) else { return waiting }
            if case .unavailable(let reason) = state { return reason.message(language) }
            guard case .ready(let agenda) = state, let header else { return waiting }
            let clock = WidgetAgendaClock(zone: header.zone, today: now, language: language)
            var parts = [header.name, header.city ?? text("Local time", "本地时间"),
                         clock.dateLabel(now), clock.time(now)]
            let busy = text("Busy", "忙碌")
            if let current = agenda.current {
                parts += [text("Now", "当前"), current.title ?? busy, clock.range(current)]
                let count = agenda.additionalCount
                if count > 0 {
                    parts.append(text(count == 1 ? "1 more event" : "\(count) more events", "另有 \(count) 项同时进行"))
                }
            } else {
                parts.append(text("No current event", "暂无日程"))
            }
            if let remaining = countdown(at: now, language: language) { parts.append(remaining) }
            switch agenda.upcoming {
            case .event(let next):
                parts += [text("Next", "下项"), next.title ?? busy, clock.range(next)]
            case .noneInSevenDays:
                parts.append(text("No upcoming events in 7 days", "七天内暂无下一项"))
            case .incomplete:
                parts.append(text("Upcoming events pending", "下项待同步"))
            }
            if includePrevious, agenda.current == nil, let previous = agenda.previous {
                parts += [text("Previous", "上项"), previous.title ?? busy, text("Ended", "结束于"), clock.time(previous.end)]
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

    /// The caller must revalidate identity independently of event freshness.
    /// Never infer the current partner from an old or expired event snapshot.
    static func plan(
        for input: WidgetAgendaPolicy.Input, at now: Date, viewerZone: TimeZone,
        activePartnerZone: TimeZone?, partnerCity: String?, verifiedName: String? = nil,
        limit: Int = 64, publication: UUID? = nil
    ) -> WidgetAgendaTimeline {
        func header(_ name: String?) -> Header? {
            guard let name else { return nil }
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
            case .unavailable(let reason):
                let hide = reason == .unpaired || reason == .restricted
                entries.append(Entry(date: date, state: state, header: hide ? nil : header(verifiedName)))
                return WidgetAgendaTimeline(entries: entries, reloadAfter: nil)
            case .ready(let agenda):
                guard agenda.nextChange > date else { break }
                entries.append(Entry(date: date, state: state, header: header(agenda.partnerName)))
                date = agenda.nextChange
                continue
            }
            break
        }
        // A reload is not guaranteed. End on a neutral entry if it is delayed.
        let reload = entries.last?.date ?? now
        entries.append(Entry(date: date, state: .unavailable(.waiting), header: nil))
        return WidgetAgendaTimeline(entries: entries, reloadAfter: reload)
    }
}

extension WidgetAgendaPolicy.Unavailable {
    func message(_ language: AppLanguage) -> String {
        let chinese = language == .chinese
        switch self {
        case .unpaired: return chinese ? "尚未配对" : "Not paired"
        case .restricted: return chinese ? "日历已停止共享" : "Calendar sharing stopped"
        case .waiting: return chinese ? "等待同步" : "Waiting for sync"
        case .missingCoverage, .expired: return chinese ? "日程待更新" : "Update needed"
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
        case 1: return language == .chinese ? "明天" : "Tomorrow"
        case -1: return language == .chinese ? "昨天" : "Yesterday"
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
            end = language == .chinese ? "次日" : "Next day"
        } else {
            end = dayLabel(item.end)
        }
        var from = time(item.start, clarify: clarify)
        var to = time(item.end, clarify: clarify)
        // Compact only a shared AM/PM marker, retaining both across noon,
        // midnight or a repeated hour. Some locales put the marker first.
        if span == 0 && !clarify {
            let formatter = DateFormatter()
            formatter.locale = clockLocale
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
