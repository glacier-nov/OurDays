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
        let policy = plan.timeline.reloadAfter.map { TimelineReloadPolicy.after($0) } ?? .never
        completion(Timeline(entries: plan.frames, policy: policy))
    }
}

private struct AgendaView: View {
    @Environment(\.widgetFamily) private var family
    let frame: WidgetAgendaStore.Frame

    var body: some View {
        let content = frame.resolve(in: WidgetLab.store, renderedAt: Date(), viewer: .current, fallback: .english)
        PartnerAgendaCard(entry: content.entry, size: family == .systemSmall ? .small : .medium,
                          language: content.language)
            .privacySensitive()
            .containerBackground(for: .widget) { OurDaysTheme.paper }
            .widgetURL(WidgetLab.destination)
            .accessibilityElement(children: .combine)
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
extension WidgetLab.Scenario: AppEnum {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Test scenario"
    static let caseDisplayRepresentations: [WidgetLab.Scenario: DisplayRepresentation] = [
        .start: "Start", .busy: "Busy only", .hide: "Hide", .unpair: "Unpair",
        .replace: "Switch", .cancel: "Cancel"
    ]
}

struct WidgetLabAction: AppIntent {
    static var title: LocalizedStringResource { "Change synthetic agenda" }
    @Parameter(title: "Scenario") var scenario: WidgetLab.Scenario

    init() {}
    init(_ value: WidgetLab.Scenario) { scenario = value }

    @MainActor
    func perform() async throws -> some IntentResult {
        let logger = Logger(subsystem: "org.ourdays.lab", category: "WidgetLab")
        defer { WidgetCenter.shared.reloadTimelines(ofKind: WidgetLab.kind) }
        let now = Date()
        let action = scenario
        try WidgetLab.apply(action, to: WidgetLab.store, at: now)
        logger.notice("Synthetic action \(action.rawValue, privacy: .public) at \(now.timeIntervalSince1970, privacy: .public)")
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
