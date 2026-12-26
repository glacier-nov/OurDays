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

    // The extension renders the city clock as text. Fill the three-minute
    // experiment with wall-minute entries, without requesting more reloads.
    // Keep every structural boundary, including subsecond expiry and midnight.
    // Experimental treatment for the three-minute simulator fixture only.
    // Compare against lead zero. No assumption about WidgetKit latency.
    static let expiryLead: TimeInterval = 5

    static func frames(for plan: WidgetAgendaStore.Plan, lead: TimeInterval = 0) -> [WidgetAgendaStore.Frame] {
        let boundaries = plan.frames
        guard let start = boundaries.first?.date, plan.publication != nil else { return boundaries }
        let horizon = start.addingTimeInterval(180)
        var result: [WidgetAgendaStore.Frame] = []
        for (index, frame) in boundaries.enumerated() {
            result.append(frame)
            guard let publication = frame.publication, index + 1 < boundaries.count else { continue }
            let end = min(boundaries[index + 1].date, horizon)
            let minute = (frame.date.timeIntervalSinceReferenceDate / 60).rounded(.down)
            var tick = Date(timeIntervalSinceReferenceDate: (minute + 1) * 60)
            while tick < end {
                result.append(.init(date: tick, publication: publication, reason: nil))
                tick = tick.addingTimeInterval(60)
            }
        }
        guard lead > 0, lead.isFinite, let last = result.last, last.reason == .expired else {
            return result
        }
        let cutoff = max(start, last.date.addingTimeInterval(-lead))
        // Drop minute ticks in the hidden interval, even after a late reload.
        var guarded = result.prefix { $0.date < cutoff }.map { frame in
            WidgetAgendaStore.Frame(date: frame.date, publication: frame.publication,
                                    reason: frame.reason, concealAt: cutoff)
        }
        if cutoff < last.date { guarded.append(.placeholder(at: cutoff)) }
        guarded.append(last)
        return guarded
    }

    // Both the synthetic driver and reader run inside the lab extension.
    // No dependency on an App Group, account, calendar, or signing identity.
    static var store: WidgetAgendaStore {
        WidgetAgendaStore(directory: FileManager.default.urls(for: .applicationSupportDirectory,
                                                             in: .userDomainMask)[0]
            .appendingPathComponent("SyntheticWidgetLab", isDirectory: true))
    }

    enum Scenario: String, Sendable {
        case start, busy, hide, unpair, replace, cancel
    }

    enum Failure: Error { case failedPublication }

    static func apply(_ scenario: Scenario, to store: WidgetAgendaStore, at date: Date,
                      onWithdrawal: () -> Void = {}) throws {
        try FileManager.default.createDirectory(at: store.directory, withIntermediateDirectories: true)
        let prior = store.read(at: date, viewer: .current, fallback: .english)
        let edit = scenario == .busy || scenario == .cancel
        guard !edit || prior.publication != nil else { return }
        let replacement = scenario == .replace || (edit && prior.timeline.entries.first?.header?.name == "Lake")
        let writer = try WidgetAgendaStore.Publisher(store: store, reload: {})
        let level: WidgetAgendaFeed.Access
        switch scenario {
        case .hide: level = .restricted
        case .unpair: level = .unpaired
        case .busy: level = .busyOnly
        case .start, .replace, .cancel: level = .titles
        }
        var preferences = CalendarDisplayPreferences()
        let zone = TimeZone(identifier: replacement ? "Asia/Kathmandu" : "Asia/Shanghai")!
        preferences.selectPartnerZone(zone)
        preferences[.partner, zone] = replacement ? "Kathmandu" : "Shanghai"
        let display = WidgetAgendaStore.Display(
            language: .english, zones: preferences.zones(viewer: .current, locale: AppLanguage.english.locale)
        )
        try writer.reset(to: level, display: display)
        onWithdrawal()
        guard level.blocked == nil else { return }
        let expiry = edit ? prior.timeline.entries.last?.date ?? date : date.addingTimeInterval(180)
        let start = expiry.addingTimeInterval(-180)
        let change = start.addingTimeInterval(60)
        let empty = scenario == .cancel || (edit && prior.timeline.entries.first?.timer == nil)
        let source = WidgetAgendaPolicy.Snapshot(
            partnerName: replacement ? "Lake" : "River",
            coverage: start.addingTimeInterval(-600)..<start.addingTimeInterval(8 * 86400),
            validUntil: expiry,
            items: empty ? [] : [
                .init(title: replacement ? "Trail" : "Studio", start: start.addingTimeInterval(-540), end: change),
                .init(title: replacement ? "Park" : "Gallery", start: change, end: expiry)
            ])
        guard let ticket = writer.begin(),
              try writer.finish(ticket, with: .verified(source, verifiedAt: date, revision: 1), at: date)
        else { throw Failure.failedPublication }
    }
}
