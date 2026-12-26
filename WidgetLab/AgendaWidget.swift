import AppIntents
import OSLog
import SwiftUI
import WidgetKit

#if !targetEnvironment(simulator) || !DEBUG
#error("OurDays widget lab requires a debug simulator.")
#endif

extension WidgetAgendaStore.Frame: TimelineEntry {}

private struct Provider: TimelineProvider {
    typealias Entry = WidgetAgendaStore.Frame

    func placeholder(in context: Context) -> Entry { .placeholder(at: Date()) }

    func getSnapshot(in context: Context, completion: @escaping (Entry) -> Void) {
        completion(placeholder(in: context))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<Entry>) -> Void) {
        let plan = WidgetLab.store.read(at: Date(), viewer: .current, fallback: .english)
        // Use the same expiry boundary as the shipping provider, without the
        // experimental five-second lead used by earlier simulator builds.
        let schedule = AgendaShared.schedule(plan)
        completion(Timeline(entries: schedule.frames, policy: schedule.reload.map { .after($0) } ?? .never))
    }
}

private struct AgendaView: View {
    @Environment(\.widgetFamily) private var family
    let frame: WidgetAgendaStore.Frame

    var body: some View {
        let content = frame.resolve(in: WidgetLab.store, renderedAt: Date(), viewer: .current, fallback: .english)
        // Log stages, never the displayed data. A render can precede display.
        let isSmall = family == .systemSmall
        let scheduled = frame.date.timeIntervalSince1970
        let _ = Logger(subsystem: "org.ourdays.lab", category: "WidgetLab").info(
            "WidgetLab render small=\(isSmall, privacy: .public) hidden=\(content.entry.header == nil, privacy: .public) scheduled=\(scheduled, privacy: .public)"
        )
        PartnerAgendaCard(entry: content.entry, size: isSmall ? .small : .medium,
                          language: content.language)
            .privacySensitive()
            .containerBackground(for: .widget) { OurDaysTheme.paper }
            .widgetURL(WidgetLab.destination)
    }
}

private struct AgendaWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: WidgetLab.kind, provider: Provider()) { AgendaView(frame: $0) }
            .configurationDisplayName("OurDays Lab")
            .description("Synthetic schedule for simulator checks.")
            .supportedFamilies([.systemSmall, .systemMedium])
            .contentMarginsDisabled()
    }
}

// A separate simulator-only control widget leaves the whole agenda tappable.
// It stands in for the host. Neither the provider nor the card writes files.
struct WidgetLabAction: AppIntent {
    static var title: LocalizedStringResource = "Change synthetic agenda"
    @Parameter(title: "Scenario") var scenarioID: String

    init() {}
    init(_ value: WidgetLab.Scenario) { scenarioID = value.rawValue }

    @MainActor
    func perform() async throws -> some IntentResult {
        let logger = Logger(subsystem: "org.ourdays.lab", category: "WidgetLab")
        defer {
            logger.notice("WidgetLab reload requested at \(Date().timeIntervalSince1970, privacy: .public)")
            WidgetCenter.shared.reloadTimelines(ofKind: WidgetLab.kind)
        }
        let now = Date()
        guard let action = WidgetLab.Scenario(rawValue: scenarioID) else { return .result() }
        logger.notice("Synthetic action \(action.rawValue, privacy: .public) at \(now.timeIntervalSince1970, privacy: .public)")
        try WidgetLab.apply(action, to: WidgetLab.store, at: now) {
            logger.notice("WidgetLab gate closed at \(Date().timeIntervalSince1970, privacy: .public)")
            // Ask for withdrawal before preparing a replacement with less
            // access or a different identity. A reload is not a display ack.
            if action == .busy || action == .replace {
                WidgetCenter.shared.reloadTimelines(ofKind: WidgetLab.kind)
            }
        }
        logger.notice("WidgetLab action complete at \(Date().timeIntervalSince1970, privacy: .public)")
        return .result()
    }
}

private struct Controls: Widget {
    struct Entry: TimelineEntry { let date: Date }
    struct StaticProvider: TimelineProvider {
        typealias Entry = Controls.Entry
        func placeholder(in context: Context) -> Entry { Entry(date: Date()) }
        func getSnapshot(in context: Context, completion: @escaping (Entry) -> Void) {
            completion(placeholder(in: context))
        }
        func getTimeline(in context: Context, completion: @escaping (Timeline<Entry>) -> Void) {
            completion(Timeline(entries: [placeholder(in: context)], policy: .never))
        }
    }

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "OurDaysLabDriver", provider: StaticProvider()) { _ in
            VStack {
                Text("Widget lab").font(.headline)
                HStack {
                    Button("Start", intent: WidgetLabAction(.start))
                    Button("Busy only", intent: WidgetLabAction(.busy))
                    Button("Cancel", intent: WidgetLabAction(.cancel))
                }
                HStack {
                    Button("Hide", intent: WidgetLabAction(.hide))
                    Button("Unpair", intent: WidgetLabAction(.unpair))
                    Button("Switch", intent: WidgetLabAction(.replace))
                }
            }
            .buttonStyle(.bordered)
            .font(.caption)
            .containerBackground(for: .widget) { OurDaysTheme.paper }
        }
        .configurationDisplayName("OurDays Lab Controls")
        .description("Change the sample agenda without opening the app.")
        .supportedFamilies([.systemMedium])
    }
}

@main
struct LabBundle: WidgetBundle {
    var body: some Widget {
        AgendaWidget()
        Controls()
    }
}
