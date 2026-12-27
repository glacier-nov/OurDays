import Foundation

#if !targetEnvironment(simulator) || !DEBUG
#error("OurDays widget lab requires a debug simulator.")
#endif

enum WidgetLab {
    static let destination = URL(string: "ourdays-lab://calendar/today")!
    static let kind = "OurDaysLabAgenda"

    static func accepts(_ url: URL) -> Bool {
        url.absoluteString == destination.absoluteString
    }

    // Both the synthetic driver and reader run inside the lab extension.
    // No dependency on an App Group, account, calendar, or signing identity.
    static var store: WidgetAgendaStore {
        WidgetAgendaStore(directory: FileManager.default.urls(for: .applicationSupportDirectory,
                                                             in: .userDomainMask)[0]
            .appendingPathComponent("SyntheticWidgetLab", isDirectory: true))
    }

    enum Scenario: String, Sendable {
        case start, busy, hide, unpair, replace, cancel, local, custom
    }

    enum Stage: String {
        case initBegin, initEnd, resetBegin, gateClosed, publishBegin, published, skipped
    }

    enum Failure: Error { case failedPublication }

    static func apply(_ scenario: Scenario, to store: WidgetAgendaStore, at date: Date,
                      record: (Stage) -> Void = { _ in }) throws {
        try FileManager.default.createDirectory(at: store.directory, withIntermediateDirectories: true)
        let level: WidgetAgendaFeed.Access
        let source: WidgetAgendaPolicy.Snapshot?
        let verifiedAt: Date
        let lifetime: TimeInterval = 180
        var preferences = CalendarDisplayPreferences()

        switch scenario {
        case .start, .replace:
            let replacement = scenario == .replace
            let zone = TimeZone(identifier: replacement ? "Asia/Kathmandu" : "Asia/Shanghai")!
            preferences.selectPartnerZone(zone)
            preferences[.partner, zone] = replacement ? "Kathmandu" : "Shanghai"
            level = .titles
            verifiedAt = date
            let change = date.addingTimeInterval(60)
            source = .init(
                partnerName: replacement ? "Lake" : "River",
                coverage: date.addingTimeInterval(-600)..<date.addingTimeInterval(8 * 86400),
                validUntil: date.addingTimeInterval(lifetime),
                items: [
                    .init(title: replacement ? "Trail" : "Studio", start: date.addingTimeInterval(-540), end: change),
                    // Expiry must conceal an event that would otherwise still be current.
                    .init(title: replacement ? "Park" : "Gallery", start: change, end: date.addingTimeInterval(240))
                ])
        case .hide, .unpair:
            level = scenario == .hide ? .restricted : .unpaired
            source = nil
            verifiedAt = date
        case .busy, .cancel, .local, .custom:
            // Each intent may start a fresh extension process. Reuse only the
            // still-authorized synthetic items and the original verification window.
            let prior = store.read(at: date, viewer: .current, fallback: .english)
            guard prior.publication != nil,
                  let entry = prior.timeline.entries.first, let header = entry.header,
                  case .ready(let agenda) = entry.state, let expiry = prior.timeline.entries.last,
                  expiry.state == .unavailable(.expired) else {
                record(.skipped)
                return
            }
            verifiedAt = expiry.date.addingTimeInterval(-lifetime)
            var items = [agenda.current].compactMap { $0 }
            if case .event(let next) = agenda.upcoming { items.append(next) }
            level = scenario == .busy || items.contains(where: { $0.title == nil }) ? .busyOnly : .titles
            source = .init(partnerName: header.name,
                           coverage: verifiedAt.addingTimeInterval(-600)..<verifiedAt.addingTimeInterval(8 * 86400),
                           validUntil: expiry.date, items: scenario == .cancel ? [] : items)
            if scenario == .custom {
                let zone = TimeZone(identifier: "Asia/Kathmandu")!
                preferences.selectPartnerZone(zone)
                preferences[.partner, zone] = "Valley"
            } else if scenario != .local, let city = header.city {
                preferences.selectPartnerZone(header.zone)
                preferences[.partner, header.zone] = city
            }
        }
        let display = WidgetAgendaStore.Display(
            language: .english, zones: preferences.zones(viewer: .current, locale: AppLanguage.english.locale)
        )
        // Initialization itself resets to restricted. These markers bracket
        // the call, not the exact instant of the underlying atomic file write.
        record(.initBegin)
        let writer = try WidgetAgendaStore.Publisher(store: store, reload: {})
        record(.initEnd)
        record(.resetBegin)
        try writer.reset(to: level, display: display)
        record(.gateClosed)
        guard let source else { return }
        record(.publishBegin)
        guard let ticket = writer.begin(),
              try writer.finish(ticket, with: .verified(source, verifiedAt: verifiedAt, revision: 1), at: date)
        else { throw Failure.failedPublication }
        record(.published)
    }
}
