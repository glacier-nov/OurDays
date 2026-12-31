import Foundation

#if !AGENDA_EXTENSION
/// How wide a tab's scrolling content may grow. A phone-width container keeps its full
/// width; a wide one (the unfolded iPhone Duo, landscape) caps the content at a readable
/// width and centers it, so a row's label and value don't end up a screen apart.
enum ReadableContentWidthPolicy {
    static let maxContentWidth: Double = 640

    /// Extra inset on each side, added on top of the page's own margins: zero until the
    /// container is wider than `maxContentWidth`, so phone layouts don't move.
    static func extraHorizontalInset(containerWidth: Double, maxContentWidth: Double = maxContentWidth) -> Double {
        max(0, (containerWidth - maxContentWidth) / 2)
    }
}

/// The detail header always uses the viewer's calendar, even for a partner's event.
enum EventDetailTimePolicy {
    static func text(
        startDate: Date,
        endDate: Date,
        isAllDay: Bool,
        strings: ShareCalStrings,
        locale: Locale,
        calendar: Calendar = .current,
        display: CalendarDisplayPreferences = .init()
    ) -> String {
        let dayFormatter = DateFormatterCache.formatter(template: "MMMdEEE", locale: locale, calendar: calendar)
        let timeFormatter = DateFormatterCache.formatter(template: "jmm", locale: locale, calendar: calendar)
        if isAllDay {
            // All-day end dates are exclusive (next midnight); show the last covered day.
            let lastDay = max(startDate, endDate.addingTimeInterval(-1))
            if calendar.isDate(startDate, inSameDayAs: lastDay) {
                return "\(dayFormatter.string(from: startDate)) · \(strings.allDay)"
            }
            return "\(dayFormatter.string(from: startDate)) – \(dayFormatter.string(from: lastDay)) · \(strings.allDay)"
        }
        let range: String
        if calendar.isDate(startDate, inSameDayAs: endDate) {
            range = "\(dayFormatter.string(from: startDate)) · \(timeFormatter.string(from: startDate)) – \(timeFormatter.string(from: endDate))"
        } else {
            range = "\(dayFormatter.string(from: startDate)) \(timeFormatter.string(from: startDate)) – \(dayFormatter.string(from: endDate)) \(timeFormatter.string(from: endDate))"
        }
        // Two people in one city have nothing to tell apart, as in the day view's header.
        guard let zones = display.zones(viewer: calendar.timeZone, locale: locale), zones.showsCities else { return range }
        return "\(range)\n\(strings.eventDetailLocalTime(city: zones.viewerCity))"
    }
}

#endif

/// `DateFormatter()` costs milliseconds to build; the display policies format every visible
/// event, so configured formatters are kept per (format, locale, calendar, time zone).
/// A formatter is never mutated after it is cached, which makes it safe to share.
enum DateFormatterCache {
    private static let lock = NSLock()
    private static var formatters: [String: DateFormatter] = [:]

    /// Formatter for a localized template such as `"MMM d"` (via `setLocalizedDateFormatFromTemplate`).
    static func formatter(template: String, locale: Locale, calendar: Calendar, timeZone: TimeZone? = nil) -> DateFormatter {
        formatter(key: "template:\(template)", locale: locale, calendar: calendar, timeZone: timeZone ?? calendar.timeZone) {
            $0.setLocalizedDateFormatFromTemplate(template)
        }
    }

    /// Formatter for a fixed `dateFormat` such as `"yyyy年M月d日"`.
    static func formatter(dateFormat: String, locale: Locale, calendar: Calendar, timeZone: TimeZone? = nil) -> DateFormatter {
        formatter(key: "format:\(dateFormat)", locale: locale, calendar: calendar, timeZone: timeZone ?? calendar.timeZone) {
            $0.dateFormat = dateFormat
        }
    }

    private static func formatter(
        key: String,
        locale: Locale,
        calendar: Calendar,
        timeZone: TimeZone,
        configure: (DateFormatter) -> Void
    ) -> DateFormatter {
        let cacheKey = [
            key,
            locale.identifier,
            "\(calendar.identifier)",
            "\(calendar.firstWeekday)/\(calendar.minimumDaysInFirstWeek)",
            timeZone.identifier
        ].joined(separator: "|")
        return lock.withLock {
            if let cached = formatters[cacheKey] {
                return cached
            }
            let formatter = DateFormatter()
            formatter.calendar = calendar
            formatter.locale = locale
            formatter.timeZone = timeZone
            configure(formatter)
            formatters[cacheKey] = formatter
            return formatter
        }
    }
}

#if !AGENDA_EXTENSION
/// A view draws a time once and keeps it until something it was given changes; the phone
/// landing in another time zone changes nothing of an event. So a view that shows a time takes
/// the zone from `@Environment(\.timeZone)`, where `RootView` puts the current one, and
/// formats with it: SwiftUI then draws it anew.
extension Date.FormatStyle {
    func inZone(_ zone: TimeZone) -> Self {
        var style = self
        style.timeZone = zone
        return style
    }
}

extension Calendar {
    func inZone(_ zone: TimeZone) -> Calendar {
        var calendar = self
        calendar.timeZone = zone
        return calendar
    }
}

/// The short "19:30 - 21:30" (or localized all-day) text used in the calendar, lists,
/// conflict banners and accessibility labels.
enum EventTimeRangeTextPolicy {
    static func text(
        startDate: Date, endDate: Date, isAllDay: Bool, strings: ShareCalStrings,
        timeZone: TimeZone = .autoupdatingCurrent
    ) -> String {
        if isAllDay {
            return strings.allDay
        }
        let clock = Date.FormatStyle(date: .omitted, time: .shortened).inZone(timeZone)
        return "\(startDate.formatted(clock)) - \(endDate.formatted(clock))"
    }

    static func text(for event: EventMirror, strings: ShareCalStrings, timeZone: TimeZone = .autoupdatingCurrent) -> String {
        text(startDate: event.startDate, endDate: event.endDate, isAllDay: event.isAllDay, strings: strings, timeZone: timeZone)
    }

    static func text(for event: JointScheduleEvent, strings: ShareCalStrings, timeZone: TimeZone = .autoupdatingCurrent) -> String {
        text(startDate: event.startDate, endDate: event.endDate, isAllDay: event.isAllDay, strings: strings, timeZone: timeZone)
    }
}

enum CalendarSharingWindowPolicy {
    static let defaultEndDate = Date.distantFuture

    static func defaultWindows(now: Date = .now) -> [DateInterval] {
        [
            DateInterval(
                start: now,
                end: defaultEndDate
            )
        ]
    }

    static func effectiveWindows(
        now: Date = .now,
        accessRequests: [CalendarAccessRequest]
    ) -> [DateInterval] {
        let approvedRequestWindows = accessRequests.compactMap { request -> DateInterval? in
            guard request.source == .privateOwnerZone,
                  request.status == .approved,
                  request.requestedEndDate > request.requestedStartDate else {
                return nil
            }
            return DateInterval(start: request.requestedStartDate, end: request.requestedEndDate)
        }
        return defaultWindows(now: now) + approvedRequestWindows
    }

    static func contains(_ date: Date, in windows: [DateInterval]) -> Bool {
        windows.contains { window in
            date >= window.start && date < window.end
        }
    }

    static func enclosingInterval(for windows: [DateInterval]) -> DateInterval {
        precondition(!windows.isEmpty, "Calendar sharing windows must not be empty.")
        let start = windows.map(\.start).min() ?? windows[0].start
        let end = windows.map(\.end).max() ?? windows[0].end
        return DateInterval(start: start, end: end)
    }
}

enum CalendarMirrorVisibilityPolicy {
    static func memberMirrors(
        _ mirrors: [EventMirror],
        currentMemberID: String,
        partnerShareOwnerID: String?
    ) -> [EventMirror] {
        mirrors.filter { mirror in
            mirror.ownerMemberID == currentMemberID || mirror.ownerMemberID == partnerShareOwnerID
        }
    }
}

enum CalendarSetupGuidanceStep: Equatable {
    case calendarAccess
    case pairing
    /// I accepted the partner's link and still owe them mine.
    case shareBack
}

enum CalendarSetupGuidancePolicy {
    static func step(
        hasCompletedInitialProfilePrompt: Bool,
        currentDisplayName: String,
        authorizationState: CalendarAuthorizationState,
        selectedCalendarIDs: Set<String>,
        pairingStatus: PairingStatus,
        hasSentInviteBack: Bool = false
    ) -> CalendarSetupGuidanceStep? {
        guard hasCompletedInitialProfilePrompt else { return nil }
        guard PairingSettingsPolicy.normalizedDisplayName(currentDisplayName) != nil else { return nil }
        // Sending my link back needs no calendar access, and until I do the partner
        // sees nothing of mine, so it comes before calendar setup.
        if pairingStatus == .waitingForYouToShare {
            return hasSentInviteBack ? nil : .shareBack
        }
        guard authorizationState.canReadEvents && !selectedCalendarIDs.isEmpty else {
            return .calendarAccess
        }

        switch pairingStatus {
        case .notPaired:
            return .pairing
        case .waitingForPartner, .waitingForPartnerToShare, .waitingForYouToShare, .paired:
            return nil
        }
    }
}

enum CalendarDisplayMirrorPolicy {
    static let transientIDPrefix = "display:"

    static func displayMirrors(
        from events: [CalendarSourceEvent],
        ownerMemberID: String,
        keptKeys: [String: String] = [:],
        defaultRecordNames: [String: String]? = nil
    ) -> [EventMirror] {
        let defaults = defaultRecordNames ?? EventMirrorKeyPolicy.defaultRecordNames(
            for: events,
            ownerMemberID: ownerMemberID
        )
        let stableKeys = EventStableKeyPolicy.stableKeys(for: events)
        return events.map { event in
            let localKey = EventMirrorKeyPolicy.makeMirrorKey(for: event)
            let mirrorKey = EventMirrorKeyPolicy.mirrorKey(
                for: event,
                ownerMemberID: ownerMemberID,
                keptKeys: keptKeys,
                defaultRecordNames: defaults
            )
            return EventMirror(
                id: "\(transientIDPrefix)\(mirrorKey)",
                ownerMemberID: ownerMemberID,
                mirrorKey: mirrorKey,
                sourceCalendarID: event.calendarIdentifier,
                sourceCalendarTitle: event.calendarTitle,
                occurrenceStartDate: event.occurrenceStartDate,
                startDate: event.startDate,
                endDate: event.endDate,
                isAllDay: event.isAllDay,
                timeZoneIdentifier: event.timeZoneIdentifier,
                title: event.title,
                location: event.location,
                notes: event.notes,
                urlString: event.url?.absoluteString,
                calendarColorHex: event.calendarColorHex,
                visibilityRawValue: EventVisibility.fullDetails.rawValue,
                deletedAt: nil,
                cloudKitRecordName: nil,
                stableKey: stableKeys[localKey] ?? ""
            )
        }
    }
}

enum OwnEventTwinPolicy {
    /// A display mirror whose key doesn't yet match a persisted (cloud) copy adopts the
    /// persisted own mirror carrying the same `stableKey` (disambiguating by calendar
    /// title and times when two calendars share one external identifier), or falls back
    /// to matching title and times for legacy pre-0016 records. Each persisted key is
    /// claimed by at most one display mirror.
    static func adoptingPersistedKeys(_ display: [EventMirror], persistedOwn: [EventMirror]) -> [EventMirror] {
        let live = persistedOwn.filter {
            $0.deletedAt == nil && !$0.id.hasPrefix(CalendarDisplayMirrorPolicy.transientIDPrefix)
        }
        let knownKeys = Set(live.map(\.mirrorKey))
        let byStableKey = Dictionary(
            grouping: live.filter { !($0.stableKey ?? "").isEmpty },
            by: { $0.stableKey ?? "" }
        )
        let byMatch = Dictionary(grouping: live, by: matchKey(for:))
        // A persisted key stands for one display mirror at most.
        var taken = Set(display.map(\.mirrorKey)).intersection(knownKeys)
        for mirror in display where !knownKeys.contains(mirror.mirrorKey) {
            let stableKey = mirror.stableKey ?? ""
            let stableCandidates = stableKey.isEmpty ? nil : byStableKey[stableKey]?.filter { !taken.contains($0.mirrorKey) }
            let twin: EventMirror?
            if let stableCandidates, !stableCandidates.isEmpty {
                if stableCandidates.count == 1 {
                    twin = stableCandidates[0]
                } else {
                    let sameCalendar = stableCandidates.filter { $0.sourceCalendarTitle == mirror.sourceCalendarTitle }
                    if sameCalendar.count == 1 {
                        twin = sameCalendar[0]
                    } else {
                        let sameContent = (sameCalendar.isEmpty ? stableCandidates : sameCalendar)
                            .filter { matchKey(for: $0) == matchKey(for: mirror) }
                        twin = sameContent.count == 1 ? sameContent[0] : nil
                    }
                }
            } else if let candidates = byMatch[matchKey(for: mirror)]?.filter({ !taken.contains($0.mirrorKey) }),
                      candidates.count == 1 {
                twin = candidates[0]
            } else {
                twin = nil
            }
            guard let twin, !taken.contains(twin.mirrorKey) else { continue }
            taken.insert(twin.mirrorKey)
            mirror.mirrorKey = twin.mirrorKey
            mirror.id = "\(CalendarDisplayMirrorPolicy.transientIDPrefix)\(twin.mirrorKey)"
        }
        return display
    }

    /// Own events shared from calendars this device doesn't have (e.g. an "On My iPhone"
    /// calendar viewed on Mac, or an "On My Mac" calendar viewed on iPhone): the live
    /// persisted copies no display mirror stands for, within `interval`. A copy from any
    /// calendar that exists on this device by title is left out (whether selected and
    /// edited locally, or intentionally deselected).
    static func cloudOnlyMirrors(
        display: [EventMirror],
        persistedOwn: [EventMirror],
        localCalendarTitles: Set<String>,
        in interval: DateInterval
    ) -> [EventMirror] {
        let shownKeys = Set(display.map(\.mirrorKey))
        return persistedOwn.filter { mirror in
            mirror.deletedAt == nil
                && !mirror.id.hasPrefix(CalendarDisplayMirrorPolicy.transientIDPrefix)
                && !shownKeys.contains(mirror.mirrorKey)
                && !localCalendarTitles.contains(mirror.sourceCalendarTitle)
                && mirror.startDate < interval.end
                && max(mirror.endDate, mirror.startDate) >= interval.start
        }
    }

    static func matchKey(for mirror: EventMirror) -> String {
        [
            mirror.title,
            "\(Int(mirror.startDate.timeIntervalSince1970.rounded()))",
            "\(Int(mirror.endDate.timeIntervalSince1970.rounded()))",
            mirror.isAllDay ? "1" : "0"
        ].joined(separator: "|")
    }
}

enum EventDetailMirrorResolutionPolicy {
    /// Resolves a possibly-transient display mirror (my own events render as `display:` mirrors,
    /// see `CalendarDisplayMirrorPolicy`) to its persisted twin, matched by the shared `mirrorKey`,
    /// so the detail's comment thread anchors to the real record id and routes writes correctly.
    /// A real mirror resolves to itself; a display mirror with no synced twin yet resolves to nil
    /// (nothing to comment on — and the partner couldn't have commented on an unsynced event).
    static func persistedTwin(for event: EventMirror, in mirrors: [EventMirror]) -> EventMirror? {
        guard event.id.hasPrefix(CalendarDisplayMirrorPolicy.transientIDPrefix) else {
            return event
        }
        return mirrors.first {
            !$0.id.hasPrefix(CalendarDisplayMirrorPolicy.transientIDPrefix) && $0.mirrorKey == event.mirrorKey
        }
    }
}

#endif
