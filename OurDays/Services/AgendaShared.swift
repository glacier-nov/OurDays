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

    /// Request more local clock ticks after 50 minutes. Even if the system
    /// delays that request, retain the separately planned event boundaries.
    static func schedule(_ plan: WidgetAgendaStore.Plan) -> (frames: [WidgetAgendaStore.Frame], reload: Date?) {
        let boundaries = plan.frames
        guard let start = boundaries.first?.date, let publication = plan.publication else {
            return (boundaries, plan.timeline.reloadAfter)
        }
        // Keep a bounded number of minute and sub-minute ticks. They may
        // never displace an event boundary or end the timeline.
        var remainingTicks = 120
        var frames: [WidgetAgendaStore.Frame] = []
        for (index, frame) in boundaries.enumerated() {
            frames.append(frame)
            guard remainingTicks > 0, frame.publication != nil else { continue }
            let end = frame.date.addingTimeInterval(Double(remainingTicks + 1) * 60)
            let ticks = plan.timeline.entries[index].displayTicks(before: end).prefix(remainingTicks)
            remainingTicks -= ticks.count
            frames.append(contentsOf: ticks.map { .init(date: $0, publication: publication, reason: nil) })
        }
        let request = start.addingTimeInterval(3000)
        if let last = boundaries.last, last.publication == nil, last.date <= request {
            return (frames, plan.timeline.reloadAfter)
        }
        return (frames, min(request, plan.timeline.reloadAfter ?? request))
    }
}
