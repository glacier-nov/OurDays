import SwiftUI
import OSLog

#if !targetEnvironment(simulator) || !DEBUG
#error("The synthetic calendar is only for the simulator lab.")
#endif

enum WidgetLabCalendar {
    static var hasSource: Bool {
        ProcessInfo.processInfo.arguments.contains("-WidgetLabSource")
    }

    static func yesterday(now: Date = .now, calendar: Calendar = .current) -> Date {
        calendar.date(byAdding: .day, value: -1, to: calendar.startOfDay(for: now)) ?? now
    }

    // Transient display rows only. Never insert these into SwiftData or EventKit.
    static func events(owner: String, now: Date = .now, calendar: Calendar = .current) -> [EventMirror] {
        [yesterday(now: now, calendar: calendar), calendar.startOfDay(for: now)].enumerated().map { index, day in
            let start = calendar.date(bySettingHour: 12, minute: 0, second: 0, of: day) ?? day
            let key = "widget-lab-\(index)"
            return EventMirror(
                id: "display:\(key)", ownerMemberID: owner, mirrorKey: key,
                sourceCalendarID: "widget-lab", sourceCalendarTitle: "Lab",
                occurrenceStartDate: start, startDate: start, endDate: start.addingTimeInterval(1800),
                isAllDay: false, timeZoneIdentifier: calendar.timeZone.identifier,
                title: index == 0 ? "Sketch" : "Lunch", location: nil, notes: nil, urlString: nil,
                calendarColorHex: "#397C83", visibilityRawValue: EventVisibility.fullDetails.rawValue,
                deletedAt: nil, cloudKitRecordName: nil
            )
        }
    }

    static func recordDayRequest() {
        Logger(subsystem: "org.ourdays.lab", category: "WidgetLab").notice("WidgetLab today day selected")
    }
}

struct WidgetLabHost: View {
    @State private var request: CalendarTodayRequest?

    var body: some View {
        if let rail = ProcessInfo.processInfo.environment["WIDGET_LAB_RAIL"], ["single", "dual", "dual-wide"].contains(rail) {
            railReview(mode: rail)
        } else if let key = ProcessInfo.processInfo.environment["WIDGET_LAB_PROCESS"].flatMap(UUID.init(uuidString:)) {
            WidgetLabProcessView(key: key)
        } else {
            calendar
        }
    }

    // Use the real day view and the same synthetic lunch on both scales.
    private func railReview(mode: String) -> some View {
        let wide = mode == "dual-wide"
        var local = wide ? Calendar(identifier: .gregorian) : Calendar.current
        if wide { local.timeZone = TimeZone(secondsFromGMT: 0)! }
        let now = local.date(from: DateComponents(year: 2027, month: 1, day: 13, hour: 12, minute: 9))!
        let dayStart = local.startOfDay(for: now)
        let lunch = WidgetLabCalendar.events(owner: "viewer", now: now, calendar: local).suffix(1)
        let zones: CalendarDisplayZones
        if wide {
            zones = CalendarDisplayZones(viewer: local.timeZone, partner: TimeZone(identifier: "Australia/Brisbane")!,
                                         viewerCity: "UTC", partnerCity: "Brisbane")
        } else {
            let city = local.timeZone.secondsFromGMT(for: now) == 28800 ? "London" : "Shanghai"
            zones = CalendarDisplayZones(
                viewer: local.timeZone, partner: TimeZone(identifier: city == "London" ? "Europe/London" : "Asia/Shanghai")!,
                viewerCity: "Local", partnerCity: city
            )
        }
        return GeometryReader { proxy in
            DayAlignedTimelineView(
                dayStart: dayStart, myTitle: "Viewer", myEvents: Array(lunch),
                jointEvents: [], focusedJointEventID: nil, partnerTitle: "River", partnerEvents: [],
                isNightExpanded: .constant(false), availableWidth: proxy.size.width,
                onSelect: { _ in }, onSelectJoint: { _ in }, commentedAnchorKeys: [], persistedMirrorIDByKey: [:],
                zones: mode == "single" ? nil : zones, referenceNow: now
            )
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("rail-review")
        }
    }

    private var calendar: some View {
        RootView(todayRequest: request)
            .onOpenURL { url in
                let logger = Logger(subsystem: "org.ourdays.lab", category: "WidgetLab")
                guard WidgetLab.accepts(url) else {
                    logger.notice("WidgetLab route rejected")
                    return
                }
                request = CalendarTodayRequest(action: CalendarTodayRequest.action)
                logger.notice("WidgetLab route accepted")
            }
    }
}

// UI tests only. The normal controls and the extension use a different store.
// A fixed clock isolates actual process/scene changes from elapsed wall time.
private struct WidgetLabProcessView: View {
    let key: UUID
    @Environment(\.scenePhase) private var phase
    @State private var owner: WidgetLabProcess?
    @State private var status = "starting"

    var body: some View {
        Text(verbatim: status)
            .accessibilityIdentifier("lab-" + status)
            .onChange(of: phase, initial: true) { _, value in
                guard status != "failed" else { return }
                do {
                    if value == .active && owner == nil {
                        let restarted = ProcessInfo.processInfo.arguments.contains("-WidgetLabRestart")
                        owner = try WidgetLabProcess(key: key, restarting: restarted)
                        status = restarted ? "restarted" : "published"
                    } else if value == .background, status == "published", let owner {
                        try owner.checkBackground()
                        status = "background"
                    } else if value == .active, status == "background", let owner {
                        try owner.checkReturn()
                        status = "recovered"
                    }
                } catch {
                    status = "failed"
                }
                Logger(subsystem: "org.ourdays.lab", category: "WidgetLab")
                    .notice("WidgetLab process \(self.status, privacy: .public)")
            }
    }
}

@MainActor
private final class WidgetLabProcess {
    typealias Host = WidgetAgendaHost
    enum Failure: Error { case unexpectedState }
    let store: WidgetAgendaStore
    let host: Host
    let version: WidgetUploadReceipt.Version
    let display = WidgetAgendaStore.Display(language: .english, zones: nil)
    private static let instant = Date(timeIntervalSince1970: 1_800_000_000)
    private var ticket: Host.Ticket?
    private var frame: WidgetAgendaStore.Frame?

    private static func read(_ store: WidgetAgendaStore) -> WidgetAgendaStore.Plan {
        store.read(at: instant, viewer: .current, fallback: .english)
    }

    init(key: UUID, restarting: Bool) throws {
        let directory = URL.cachesDirectory.appendingPathComponent("widget-process-" + key.uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let store = WidgetAgendaStore(directory: directory)
        self.store = store
        let before = Self.read(store)
        guard (before.publication != nil) == restarting else { throw Failure.unexpectedState }
        let host = try Host(store: store, reload: {})
        self.host = host
        guard Self.read(store).publication == nil, host.begin() == nil else { throw Failure.unexpectedState }
        let window = Self.instant..<Self.instant.addingTimeInterval(3600)
        let scope = Host.Scope(viewer: "_self", partner: "_peer", epoch: UUID(),
                               outgoingParticipants: ["_peer"], incomingOwners: ["_peer"], hasConflict: false,
                               calendars: ["lab"], occurrenceWindows: [window], busyOnly: false)
        version = .init(scope: scope, revision: 1, upload: UUID())
        if restarting {
            guard let old = before.frames.first,
                  old.resolve(in: store, renderedAt: Self.instant, viewer: .current, fallback: .english)
                    .entry.header == nil else { throw Failure.unexpectedState }
        } else {
            try publish()
            frame = Self.read(store).frames.first
            ticket = host.begin()
        }
    }

    private func publish() throws {
        let scope = version.scope
        let window = scope.occurrenceWindows[0]
        let replacement = Host.Replacement(
            scope: scope, revision: version.revision, verifiedAt: Self.instant,
            validUntil: window.upperBound, partnerName: "River",
            personalRead: .init(accountID: scope.viewer, source: .personal, failedRecordCount: 0, reachedEnd: true),
            sharedRead: .init(accountID: scope.viewer, source: .shared(owner: scope.partner),
                              failedRecordCount: 0, reachedEnd: true),
            mirrorCoverage: window, invitationCoverage: window, mirrors: [], invitations: []
        )
        guard try host.observe(.paired(scope), upload: version, pairingChanges: 0, display: display),
              let request = host.begin(),
              try host.finish(request, with: .complete(replacement), current: .paired(scope), at: Self.instant),
              Self.read(store).publication != nil else { throw Failure.unexpectedState }
    }

    func checkBackground() throws {
        guard let ticket, let id = frame?.publication,
              try host.observe(.paired(version.scope), upload: version, pairingChanges: 0, display: display),
              host.isPending(ticket), Self.read(store).publication == id else { throw Failure.unexpectedState }
    }

    func checkReturn() throws {
        guard let ticket, let frame else { throw Failure.unexpectedState }
        // Simulate an unavailable sender on return, then a verified read.
        _ = try host.observe(.paired(version.scope), upload: nil, pairingChanges: 0, display: display)
        guard Self.read(store).publication == nil, !host.isPending(ticket) else { throw Failure.unexpectedState }
        try publish()
        guard Self.read(store).publication != frame.publication,
              frame.resolve(in: store, renderedAt: Self.instant, viewer: .current, fallback: .english)
                .entry.header == nil else { throw Failure.unexpectedState }
    }
}
