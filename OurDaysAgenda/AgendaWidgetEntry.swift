import Foundation

/// Keep synthetic gallery content separate from the publication keys used at
/// runtime. Neither case carries any personal data.
enum AgendaWidgetEntry {
    case gallery(Date)
    case live(WidgetAgendaStore.Frame)

    var date: Date {
        switch self {
        case .gallery(let date): return date
        case .live(let frame): return frame.date
        }
    }

    static func snapshot(isPreview: Bool, at now: Date) -> Self {
        isPreview ? .gallery(now) : .live(.placeholder(at: now))
    }

    func resolve(in store: @autoclosure () -> WidgetAgendaStore?, renderedAt now: Date,
                 viewer: TimeZone, fallback: AppLanguage)
        -> (entry: WidgetAgendaTimeline.Entry, language: AppLanguage, referenceDate: Date?) {
        switch self {
        case .live(let frame):
            let source = frame.publication == nil ? nil : store()
            let value = frame.resolve(in: source, renderedAt: now, viewer: viewer, fallback: fallback)
            return (value.entry, value.language, nil)
        case .gallery(let date):
            // Never open the shared container for a gallery request. Freeze
            // the sample clock so a cached preview still shows both events.
            let strings = ShareCalStrings(language: fallback)
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = viewer
            let sample = calendar.date(bySettingHour: 10, minute: 30, second: 0, of: date) ?? date
            let snapshot = WidgetAgendaPolicy.Snapshot(
                partnerName: strings.agendaSample,
                coverage: sample.addingTimeInterval(-1800)..<sample.addingTimeInterval(10800),
                items: [
                    .init(title: strings.agendaSampleClass, start: sample.addingTimeInterval(-1800),
                          end: sample.addingTimeInterval(1800)),
                    .init(title: strings.agendaSampleLunch, start: sample.addingTimeInterval(5400),
                          end: sample.addingTimeInterval(9000))
                ]
            )
            let state = WidgetAgendaPolicy.state(for: .authorized(snapshot), at: sample,
                                                 viewerZone: viewer, activePartnerZone: nil)
            let header = WidgetAgendaTimeline.Header(name: strings.agendaSample, zone: viewer,
                                                     city: nil, publication: nil)
            return (.init(date: sample, state: state, header: header), fallback, sample)
        }
    }
}
