import SwiftUI
import WidgetKit

extension WidgetAgendaStore.Frame: TimelineEntry {}

private struct Provider: TimelineProvider {
    typealias Entry = WidgetAgendaStore.Frame
    func placeholder(in context: Context) -> Entry { .placeholder(at: Date()) }

    func getSnapshot(in context: Context, completion: @escaping (Entry) -> Void) {
        completion(placeholder(in: context))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<Entry>) -> Void) {
        let now = Date()
        let plan = AgendaShared.store?.read(at: now, viewer: .current, fallback: AgendaShared.language)
            ?? .neutral(at: now, language: AgendaShared.language)
        let schedule = AgendaShared.schedule(plan)
        completion(Timeline(entries: schedule.frames, policy: schedule.reload.map { .after($0) } ?? .never))
    }
}

private struct AgendaView: View {
    @Environment(\.widgetFamily) private var family
    let frame: WidgetAgendaStore.Frame

    var body: some View {
        let value = frame.resolve(in: AgendaShared.store, renderedAt: Date(), viewer: .current, fallback: AgendaShared.language)
        PartnerAgendaCard(entry: value.entry, size: family == .systemSmall ? .small : .medium, language: value.language)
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
