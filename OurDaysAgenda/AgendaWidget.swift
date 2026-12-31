import SwiftUI
import WidgetKit

extension AgendaWidgetEntry: TimelineEntry {}

private struct Provider: TimelineProvider {
    typealias Entry = AgendaWidgetEntry
    func placeholder(in context: Context) -> Entry { .live(.placeholder(at: Date())) }

    func getSnapshot(in context: Context, completion: @escaping (Entry) -> Void) {
        completion(.snapshot(isPreview: context.isPreview, at: Date()))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<Entry>) -> Void) {
        let now = Date()
        if context.isPreview {
            completion(Timeline(entries: [.gallery(now)], policy: .never))
            return
        }
        let plan = AgendaShared.store?.read(at: now, viewer: .current, fallback: AgendaShared.language)
            ?? .neutral(at: now, language: AgendaShared.language)
        let schedule = AgendaShared.schedule(plan)
        completion(Timeline(entries: schedule.frames.map(Entry.live), policy: schedule.reload.map { .after($0) } ?? .never))
    }
}

private struct AgendaView: View {
    @Environment(\.widgetFamily) private var family
    @Environment(\.widgetRenderingMode) private var renderingMode
    @Environment(\.showsWidgetContainerBackground) private var showsBackground
    let frame: AgendaWidgetEntry

    var body: some View {
        let value = frame.resolve(in: AgendaShared.store, renderedAt: Date(), viewer: .current, fallback: AgendaShared.language)
        PartnerAgendaCard(entry: value.entry, size: family == .systemSmall ? .small : .medium,
                          language: value.language, referenceDate: value.referenceDate,
                          usesSystemColors: renderingMode != .fullColor || !showsBackground)
            .privacySensitive()
            .containerBackground(for: .widget) { OurDaysTheme.paper }
            .widgetURL(AgendaShared.destination)
    }
}

@main
struct AgendaWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: AgendaShared.kind, provider: Provider()) { AgendaView(frame: $0) }
            .configurationDisplayName("OurDays")
            .supportedFamilies([.systemSmall, .systemMedium])
            .contentMarginsDisabled()
    }
}
