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
        let now = Date()
        let plan = WidgetLab.store.read(at: now, viewer: .current, fallback: .english)
        let readEnd = Date()
        let schedule = AgendaShared.schedule(plan)
        let small = context.family == .systemSmall
        let logger = Logger(subsystem: "org.ourdays.lab", category: "WidgetLab")
        logger.notice("WidgetLab provider read small=\(small, privacy: .public) start=\(now.timeIntervalSince1970, privacy: .public) end=\(readEnd.timeIntervalSince1970, privacy: .public) hidden=\(plan.publication == nil, privacy: .public)")
        completion(Timeline(entries: schedule.frames, policy: schedule.reload.map { .after($0) } ?? .never))
    }
}

private struct AgendaView: View {
    @Environment(\.widgetFamily) private var family
    let frame: WidgetAgendaStore.Frame

    var body: some View {
        let now = Date()
        let content = frame.resolve(in: WidgetLab.store, renderedAt: now, viewer: .current, fallback: .english)
        // Log stages, never the displayed data. A render can precede display.
        let isSmall = family == .systemSmall
        let scheduled = frame.date.timeIntervalSince1970
        let _ = Logger(subsystem: "org.ourdays.lab", category: "WidgetLab").info(
            "WidgetLab render small=\(isSmall, privacy: .public) hidden=\(content.entry.header == nil, privacy: .public) scheduled=\(scheduled, privacy: .public) at=\(now.timeIntervalSince1970, privacy: .public)"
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
        let store = WidgetLab.store
        try WidgetLab.apply(action, to: store, at: now) { stage in
            logger.notice("WidgetLab \(stage.rawValue, privacy: .public) at \(Date().timeIntervalSince1970, privacy: .public)")
            if stage == .gateClosed && (action == .busy || action == .replace) {
                logger.notice("WidgetLab withdrawal reload requested at \(Date().timeIntervalSince1970, privacy: .public)")
                WidgetCenter.shared.reloadTimelines(ofKind: WidgetLab.kind)
            }
        }
        let readStart = Date()
        let check = store.read(at: readStart, viewer: .current, fallback: .english)
        let readEnd = Date()
        logger.notice("WidgetLab readback start=\(readStart.timeIntervalSince1970, privacy: .public) end=\(readEnd.timeIntervalSince1970, privacy: .public) hidden=\(check.publication == nil, privacy: .public)")
        if let last = check.timeline.entries.last, last.state == .unavailable(.expired) {
            logger.notice("WidgetLab expires at \(last.date.timeIntervalSince1970, privacy: .public)")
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
                HStack {
                    Button("Local", intent: WidgetLabAction(.local))
                    Button("Custom", intent: WidgetLabAction(.custom))
                }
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
            .controlSize(.small)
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
