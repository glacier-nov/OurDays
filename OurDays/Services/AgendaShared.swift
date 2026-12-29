import Foundation

enum AgendaShared {
    static let kind = "OurDaysAgenda"
    static let destination = URL(string: "ourdays-agenda://calendar/today")!
    static func opensToday(_ url: URL) -> Bool { url.absoluteString == destination.absoluteString }

    static var language: AppLanguage {
        Locale.preferredLanguages.first?.lowercased().hasPrefix("zh") == true ? .chinese : .english
    }

    // Both targets must be provisioned for the same group. No fallback to
    // application documents, iCloud Drive or an unprotected temp directory.
    static var store: WidgetAgendaStore? {
        #if LOCAL_SIGNING || targetEnvironment(macCatalyst)
        return nil
        #else
        guard let group = Bundle.main.object(forInfoDictionaryKey: "OurDaysWidgetGroup") as? String,
              group.hasPrefix("group."), group.count > 6,
              let root = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group)
        else { return nil }
        return .init(directory: root.appendingPathComponent("Library/Caches/PartnerAgenda", isDirectory: true))
        #endif
    }

    // Pre-render local clock ticks for one hour. Keep event boundaries and
    // terminate with a hidden entry even if WidgetKit misses the reload.
    static func schedule(_ plan: WidgetAgendaStore.Plan) -> (frames: [WidgetAgendaStore.Frame], reload: Date?) {
        let boundaries = plan.frames
        guard let start = boundaries.first?.date, plan.publication != nil else {
            return (boundaries, plan.timeline.reloadAfter)
        }
        let horizon = start.addingTimeInterval(3600)
        // A timeline can end earlier when it exhausts its entry budget or the
        // source expires. Keep that terminal state even exactly at the horizon.
        let terminal: WidgetAgendaStore.Frame? = boundaries.last.flatMap { frame in
            frame.publication == nil && frame.date <= horizon ? frame : nil
        }
        let cutoff = terminal?.date ?? horizon
        var frames: [WidgetAgendaStore.Frame] = []
        for (index, frame) in boundaries.enumerated() {
            if frame.date >= cutoff { break }
            guard let publication = frame.publication else {
                frames.append(frame)
                return (frames, plan.timeline.reloadAfter)
            }
            // Even a delayed re-render of an earlier tick must respect the
            // terminal frame, without shortening the underlying data lease.
            frames.append(.init(date: frame.date, publication: publication, reason: nil, concealAt: cutoff))
            let next = index + 1 < boundaries.count ? min(boundaries[index + 1].date, cutoff) : cutoff
            for tick in plan.timeline.entries[index].displayTicks(before: next) {
                frames.append(.init(date: tick, publication: publication, reason: nil, concealAt: cutoff))
            }
        }
        frames.append(terminal ?? .placeholder(at: cutoff))
        if cutoff < horizon {
            // A dense agenda can exhaust the entry budget seconds after its
            // last event starts. Give the request time without moving the
            // hidden frame or adding a reload to a naturally expired lease.
            let span = cutoff.timeIntervalSince(start)
            guard let reload = plan.timeline.reloadAfter, span > 600 else {
                return (frames, plan.timeline.reloadAfter)
            }
            return (frames, min(reload, cutoff.addingTimeInterval(-min(600, span / 2))))
        }
        return (frames, min(plan.timeline.reloadAfter ?? horizon, horizon.addingTimeInterval(-600)))
    }
}
