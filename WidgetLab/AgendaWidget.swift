import OSLog
import SwiftUI
import WidgetKit

#if !targetEnvironment(simulator) || !DEBUG
#error("OurDays widget lab is a simulator-only debug fixture.")
#endif

extension WidgetAgendaTimeline.Entry: TimelineEntry {}

private struct Provider: TimelineProvider {
    typealias Entry = WidgetAgendaTimeline.Entry

    func placeholder(in context: Context) -> Entry {
        Entry(date: Date(), state: .unavailable(.waiting), header: nil)
    }

    func getSnapshot(in context: Context, completion: @escaping (Entry) -> Void) {
        completion(WidgetLab.plan(at: Date()).entries[0])
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<Entry>) -> Void) {
        let now = Date()
        let entries = WidgetLab.plan(at: now).entries
        let logger = Logger(subsystem: "org.ourdays.lab", category: "WidgetLab")
        logger.notice("WidgetLab timeline prepared start=\(now.timeIntervalSince1970, privacy: .public) count=\(entries.count, privacy: .public)")
        // Finite synthetic sample. Never restart the first event on expiry.
        completion(Timeline(entries: entries, policy: .never))
    }
}

private struct AgendaView: View {
    @Environment(\.widgetFamily) private var family
    let entry: WidgetAgendaTimeline.Entry

    var body: some View {
        PartnerAgendaCard(entry: entry, size: family == .systemSmall ? .small : .medium,
                          language: .english)
            .containerBackground(for: .widget) { OurDaysTheme.paper }
            .widgetURL(WidgetLab.destination)
            .accessibilityElement(children: .combine)
    }
}

@main
struct OurDaysAgendaWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "OurDaysLabAgenda", provider: Provider()) {
            AgendaView(entry: $0)
        }
        .configurationDisplayName("OurDays Lab")
        .description("Synthetic schedule for simulator checks.")
        .supportedFamilies([.systemSmall, .systemMedium])
        .contentMarginsDisabled()
    }
}
