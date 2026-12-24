import BackgroundTasks
import CloudKit
import SwiftUI
import SwiftData
import UIKit
import UserNotifications

final class ShareCalAppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        // BGTaskScheduler requires the handler be registered before launch finishes.
        // The launch handler fires minutes-to-hours later, by which time the App's
        // init has configured the shared runner (notifications decision 0002).
        BGTaskScheduler.shared.register(
            forTaskWithIdentifier: BackgroundRefreshSchedulePolicy.taskIdentifier,
            using: nil
        ) { task in
            guard let refreshTask = task as? BGAppRefreshTask else {
                task.setTaskCompleted(success: false)
                return
            }
            Task { @MainActor in
                ShareCalBackgroundSyncRunner.shared.handleAppRefresh(refreshTask)
            }
        }
        return true
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        if notification.request.trigger is UNPushNotificationTrigger {
            // The visible pushes are the partner's new comment (decision 0004) and
            // their invitation nudges (decision 0005). Show
            // it, and kick off a sync so the comment itself is on screen too (the
            // scenePhase sync won't fire — the app is already active). The sync does
            // not post that comment again (LocalNotificationPolicy).
            let userInfo = notification.request.content.userInfo
            Task { @MainActor in
                ShareCalBackgroundSyncRunner.shared.notePushSeen(userInfo: userInfo)
            }
            ShareCalRemoteChangeSignal.notifyChanged()
            completionHandler([.banner, .list, .sound])
        } else {
            // Local notifications (our rich per-item ones) present normally in foreground.
            completionHandler([.banner, .list, .sound, .badge])
        }
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        // Tapping a visible push removes it from Notification Center; remember it so
        // the sync that follows does not post it again.
        if response.notification.request.trigger is UNPushNotificationTrigger {
            let userInfo = response.notification.request.content.userInfo
            Task { @MainActor in
                ShareCalBackgroundSyncRunner.shared.notePushSeen(userInfo: userInfo)
                completionHandler()
            }
        } else {
            completionHandler()
        }
    }

    func application(
        _ application: UIApplication,
        configurationForConnecting connectingSceneSession: UISceneSession,
        options: UIScene.ConnectionOptions
    ) -> UISceneConfiguration {
        let configuration = UISceneConfiguration(
            name: ShareCalSceneDelegateConfigurationPolicy.configurationName,
            sessionRole: connectingSceneSession.role
        )
        configuration.delegateClass = ShareCalSceneDelegateConfigurationPolicy.sceneDelegateClass
        return configuration
    }

    func application(
        _ application: UIApplication,
        userDidAcceptCloudKitShareWith cloudKitShareMetadata: CKShare.Metadata
    ) {
        ShareCalCloudKitShareAcceptanceHandler.handle(metadata: cloudKitShareMetadata)
    }

    func application(
        _ application: UIApplication,
        didReceiveRemoteNotification userInfo: [AnyHashable: Any],
        fetchCompletionHandler completionHandler: @escaping (UIBackgroundFetchResult) -> Void
    ) {
        // CloudKit silent (content-available) push (decision 0002): run the sync to
        // completion right here in the background, then report. The shared runner uses
        // the SAME SettingsStore/AppServices instances as the live UI, so a delivery
        // while the app is foregrounded updates the UI too — no separate signal needed.
        // The pipeline's tail (postPendingNotifications) posts rich local notifications
        // only for comment/invite/access activity, so plain calendar-event changes wake
        // a sync silently without any user-facing banner.
        Task { @MainActor in
            ShareCalBackgroundSyncRunner.shared.scheduleAppRefresh()
            let didRun = await ShareCalBackgroundSyncRunner.shared.runSync()
            completionHandler(didRun ? .newData : .noData)
        }
    }

    func application(
        _ application: UIApplication,
        didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data
    ) {
        NSLog("ShareCal registered for remote notifications")
    }

    func application(
        _ application: UIApplication,
        didFailToRegisterForRemoteNotificationsWithError error: Error
    ) {
        NSLog("ShareCal failed to register for remote notifications: \(error)")
    }
}

@MainActor
enum ShareCalNotificationSetup {
    /// Request notification authorization, register for CloudKit silent pushes, and
    /// ensure the database subscriptions exist. No-op when CloudKit is disabled.
    static func configure(services: AppServices, settings: SettingsStore) async {
        guard services.isCloudKitEnabled else { return }
        let center = UNUserNotificationCenter.current()
        do {
            _ = try await center.requestAuthorization(options: [.alert, .sound, .badge])
        } catch {
            NSLog("ShareCal notification authorization error: \(error)")
        }
        UIApplication.shared.registerForRemoteNotifications()
        guard let cloudKit = services.cloudKitIfAvailable else { return }
        do {
            try await cloudKit.configureDatabaseSubscription()
        } catch {
            NSLog("ShareCal subscription setup error: \(error)")
        }
        // Separate from the silent subscriptions above: if this one is refused (for
        // example a Production schema without the authorMemberID index), comments keep
        // arriving the old way, by silent push + local notification. Saving it does
        // not switch local notifications off; only a push that was seen does.
        let memberID = settings.currentMemberID
        guard CommentAlertPushPolicy.canSubscribe(currentMemberID: memberID) else { return }
        do {
            try await cloudKit.configureCommentAlertSubscription(
                currentMemberID: memberID,
                title: settings.strings.notifCommentPushTitle(settings.partnerStatusDisplayName)
            )
        } catch {
            NSLog("ShareCal comment alert subscription error: \(error)")
        }
        do {
            let strings = settings.strings
            let partnerName = settings.partnerStatusDisplayName
            try await cloudKit.configureNudgeSubscriptions(titles: [
                .invitationReceived: strings.notifInvitePushTitle(partnerName),
                .invitationAccepted: strings.notifInviteAcceptedPushTitle(partnerName),
                .invitationDeclined: strings.notifInviteDeclinedPushTitle(partnerName),
            ])
            await cloudKit.purgeExpiredPartnerNudges()
        } catch {
            NSLog("ShareCal nudge subscription error: \(error)")
        }
    }
}

@MainActor
enum ShareCalUITestLaunchPolicy {
    static let resetUserDefaultsArgument = "--sharecal-reset-user-defaults"

    static func resetUserDefaultsIfRequested(
        arguments: [String] = ProcessInfo.processInfo.arguments,
        defaults: UserDefaults = .standard,
        bundleIdentifier: String? = Bundle.main.bundleIdentifier
    ) {
        guard arguments.contains(resetUserDefaultsArgument),
              let bundleIdentifier else {
            return
        }
        defaults.removePersistentDomain(forName: bundleIdentifier)
    }
}

@main
struct OurDaysApp: App {
    @UIApplicationDelegateAdaptor(ShareCalAppDelegate.self) private var appDelegate
    @State private var settings: SettingsStore
    @State private var services: AppServices

    private let modelContainer: ModelContainer = {
        do {
            return try ShareCalModelContainer.make()
        } catch {
            fatalError("Unable to create SwiftData container: \(error)")
        }
    }()

    init() {
        ShareCalUITestLaunchPolicy.resetUserDefaultsIfRequested()
        let settings = SettingsStore()
        let services = AppServices()
        // Test harness: dismiss the first-run profile / existing-iCloud-data sheets by
        // seeding the app's own UserDefaults before the view tree appears. Inert in
        // normal launches (no -ShareCalSeedProfileName argument).
        if let profileName = ShareCalLaunchDiagnosticPolicy.seedProfileName() {
            settings.currentDisplayName = profileName
            settings.hasCompletedInitialProfilePrompt = true
            settings.hasResolvedExistingICloudDataPrompt = true
            // The post-pairing advisory sheets (partner note, reinstall safety) also
            // cover the calendar; these flags are only reset on partner replacement, so
            // seeding them true keeps automation on the calendar. (notifications 0003)
            settings.hasPromptedPartnerNoteForCurrentPairing = true
            settings.hasShownPairingSafetyNoticeForCurrentPairing = true
        }
        _settings = State(initialValue: settings)
        _services = State(initialValue: services)
        // Share the live instances with the background runner so background syncs
        // update the same observed state the UI renders (notifications decision 0002).
        ShareCalBackgroundSyncRunner.shared.configure(
            modelContainer: modelContainer,
            settings: settings,
            services: services
        )
    }

    var body: some Scene {
        WindowGroup {
            #if DEBUG && targetEnvironment(simulator)
            if let scene = ProcessInfo.processInfo.environment["CLOCK_SCENE"] {
                if scene.hasPrefix("rail-") {
                    RailViewport(scrolled: scene == "rail-scrolled").environment(settings)
                } else if scene == "live" {
                    SyntheticAgendaRun()
                } else if scene == "widgets" {
                    VStack(spacing: 18) {
                        HStack(spacing: 16) {
                            PartnerAgendaPreview(size: .small, scene: .active, language: .chinese)
                                .frame(width: 158, height: 158)
                            PartnerAgendaPreview(size: .small, scene: .longTitle, language: .english)
                                .frame(width: 158, height: 158)
                        }
                        PartnerAgendaPreview(size: .medium, scene: .overlap, language: .chinese)
                            .frame(width: 338, height: 158)
                        PartnerAgendaPreview(size: .medium, scene: .overnight, language: .english)
                            .frame(width: 338, height: 158)
                        PartnerAgendaPreview(size: .medium, scene: .free, language: .chinese)
                            .frame(width: 338, height: 158)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color.gray.opacity(0.25))
                } else {
                    ClockExample(scene: scene).environment(settings)
                }
            } else if ProcessInfo.processInfo.arguments.contains("-Phase9TimelineFixture") {
                SyntheticTimeline().environment(settings)
            } else if ProcessInfo.processInfo.arguments.contains("-Phase9Today") {
                SyntheticTodayEntry()
                    .environment(settings)
                    .environment(services)
                    .modelContainer(modelContainer)
            } else if ProcessInfo.processInfo.arguments.contains("-Phase94Overnight") {
                NavigationStack {
                    CalendarTabView(
                        focusRequest: .constant(nil),
                        todayNavigation: .constant(CalendarTodayNavigation()),
                        todayID: nil,
                        onOpenSettings: { _ in }
                    )
                }
                .environment(settings)
                .environment(services)
                .modelContainer(modelContainer)
            } else {
                defaultRoot
            }
            #else
            defaultRoot
            #endif
        }
    }

    private var defaultRoot: some View {
        RootView()
            .environment(settings)
            .environment(services)
            .modelContainer(modelContainer)
            .task {
                await ShareCalLaunchDiagnostics.runIfRequested(
                    services: services,
                    settings: settings,
                    modelContext: modelContainer.mainContext
                )
                await ShareCalNotificationSetup.configure(services: services, settings: settings)
            }
    }
}

#if DEBUG && targetEnvironment(simulator)
// The trigger stands in for an external tap. Everything below RootView is the app flow.
private struct SyntheticTodayEntry: View {
    @State private var request: CalendarTodayRequest?

    var body: some View {
        RootView(todayRequest: request)
            .safeAreaInset(edge: .bottom) {
                Button("Simulate widget tap") {
                    request = CalendarTodayRequest(action: "calendar.today")
                }
                .buttonStyle(.bordered)
                .accessibilityIdentifier("fixture-open-today")
            }
    }
}

// Keep the clock stopped until the test is ready, even on slow simulators.
private struct SyntheticAgendaRun: View {
    @State private var running = false

    var body: some View {
        if running {
            VStack(spacing: 20) {
                PartnerAgendaPreview(size: .small, scene: .live, language: .chinese)
                    .frame(width: 158, height: 158)
                PartnerAgendaPreview(size: .medium, scene: .live, language: .english)
                    .frame(width: 338, height: 158)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.gray.opacity(0.25))
        } else {
            Button("Start preview") { running = true }
                .accessibilityIdentifier("start-agenda-preview")
        }
    }
}

private struct SyntheticTimeline: View {
    private let early = ProcessInfo.processInfo.arguments.contains("-Phase9Early")
    private let requestID = UUID()

    // No EventKit queries, writes to the model context or network requests.
    private let day = Calendar.current.startOfDay(for: Date(timeIntervalSince1970: 1578916800))

    private func event(_ name: String, start: Int, end: Int) -> EventMirror {
        let begin = day.addingTimeInterval(Double(start * 60))
        return EventMirror(
            id: name, ownerMemberID: name, mirrorKey: name, sourceCalendarID: "sample",
            sourceCalendarTitle: "Sample", occurrenceStartDate: begin, startDate: begin,
            endDate: day.addingTimeInterval(Double(end * 60)), isAllDay: false,
            timeZoneIdentifier: TimeZone.current.identifier, title: name, location: nil,
            notes: nil, urlString: nil, calendarColorHex: "#476DCE",
            visibilityRawValue: EventVisibility.fullDetails.rawValue,
            deletedAt: nil, cloudKitRecordName: nil
        )
    }

    var body: some View {
        GeometryReader { geometry in
            DayAlignedTimelineView(
                dayStart: day, myTitle: "Alex",
                myEvents: [event("Study", start: 600, end: 615)],
                jointEvents: [JointScheduleEvent(
                    id: "shared", title: "Coffee", startDate: day.addingTimeInterval(11 * 3600),
                    endDate: day.addingTimeInterval(11 * 3600 + 900), isAllDay: false,
                    location: nil, notes: nil
                )],
                focusedJointEventID: nil, partnerTitle: "Sam",
                partnerEvents: [event("Studio", start: 600, end: 645)],
                isNightExpanded: .constant(!early), availableWidth: geometry.size.width,
                onSelect: { _ in }, onSelectJoint: { _ in },
                commentedAnchorKeys: [], persistedMirrorIDByKey: [:],
                referenceNow: early ? day.addingTimeInterval(62 * 60) : nil,
                todayID: early ? requestID : nil
            )
        }
    }
}
#endif


#if DEBUG && targetEnvironment(simulator)
// The real grid needs a vertical scroll ancestor for its viewport-dependent date hint.
// Bottom anchoring puts the viewport edge immediately below midnight, or one hour before it.
private struct RailViewport: View {
    let scrolled: Bool
    @State private var measuredY = -1

    var body: some View {
        let now = ISO8601DateFormatter().date(from: "2026-01-13T16:20:00Z")!
        let zones = CalendarDisplayZones(
            viewer: TimeZone(identifier: "Europe/London")!, partner: TimeZone(identifier: "Asia/Shanghai")!,
            viewerCity: "伦敦", partnerCity: "上海"
        )
        let scale = DayTimelineScale(dayStart: now, zones: zones, hourHeight: 60)!
        VStack(spacing: 8) {
            DayTimelineHeader(
                railWidth: 40, railSpacing: 6, laneSpacing: 6, laneWidth: 134,
                myTitle: "Alex", myCount: 0, partnerTitle: "Sam", partnerCount: 0,
                zones: zones, hasRightRail: true
            )
            ScrollView(.vertical) {
                ZStack(alignment: .topLeading) {
                    ZonedDayGrid(
                        scale: scale, railWidth: 40, laneX: 46, laneWidth: 134,
                        laneSpacing: 6, contentWidth: 366, referenceNow: now
                    )
                    .onGeometryChange(for: Int.self) { proxy in
                        guard let bounds = proxy.bounds(of: .scrollView(axis: .vertical)) else { return -1 }
                        return Int(bounds.minY.rounded())
                    } action: { measuredY = $0 }
                    DayTimelineNowIndicatorOverlay(
                        dayStart: scale.day.start, hourHeight: 60, offsetY: 0, visibleHeight: scale.height,
                        railWidth: 40, railSpacing: 6, contentWidth: 366, scale: scale, referenceNow: now
                    )
                }
            }
            .defaultScrollAnchor(.bottom)
            .scrollIndicators(.hidden)
            .frame(width: 366, height: scrolled ? 479 : 540)
            Text("viewport-\(measuredY)").font(.caption.monospacedDigit())
        }
    }
}

private struct ClockExample: View {
    let scene: String
    private var azores: Bool { scene == "azores" }
    private var narrow: Bool { scene == "narrow" || scene == "zh-small" }
    private var same: Bool { scene == "same-zone" }
    private var autumn: Bool { scene == "autumn" }
    private var fractional: Bool { scene == "fractional" }
    private var transition: Bool { autumn || scene == "spring" }
    private var day: Date {
        if azores { return ISO8601DateFormatter().date(from: "2026-03-28T16:00:00Z")! }
        let date = autumn ? "2026-10-24T23:00:00Z" : (transition ? "2026-03-29T00:00:00Z" : "2026-01-13T00:00:00Z")
        return ISO8601DateFormatter().date(from: date)!
    }
    private var pair: CalendarDisplayZones {
        if azores {
            return CalendarDisplayZones(
                viewer: TimeZone(identifier: "Asia/Shanghai")!, partner: TimeZone(identifier: "Atlantic/Azores")!,
                viewerCity: "上海", partnerCity: "蓬塔德尔加达"
            )
        }
        if same || narrow {
            return CalendarDisplayZones(
                viewer: TimeZone(identifier: "Europe/London")!,
                partner: TimeZone(identifier: same ? "Europe/London" : "Asia/Kathmandu")!,
                viewerCity: same ? "伦敦" : "Newcastle upon Tyne",
                partnerCity: same ? "爱丁堡" : "Kathmandu"
            )
        }
        return CalendarDisplayZones(
            viewer: TimeZone(identifier: "Europe/London")!,
            partner: TimeZone(identifier: fractional ? "Asia/Kolkata" : "Asia/Shanghai")!,
            viewerCity: "London", partnerCity: fractional ? "New Delhi" : "Shanghai"
        )
    }
    private func at(_ minutes: Int) -> Date { day.addingTimeInterval(Double(minutes * 60)) }
    private func event(_ name: String, _ start: Int, _ end: Int) -> EventMirror {
        EventMirror(
            id: name, ownerMemberID: name, mirrorKey: name, sourceCalendarID: "sample",
            sourceCalendarTitle: "Sample", occurrenceStartDate: at(start), startDate: at(start),
            endDate: at(end), isAllDay: false, timeZoneIdentifier: pair.viewer.identifier,
            title: name, location: nil, notes: nil, urlString: nil, calendarColorHex: "#476DCE",
            visibilityRawValue: EventVisibility.fullDetails.rawValue,
            deletedAt: nil, cloudKitRecordName: nil
        )
    }

    var body: some View {
        let first = azores ? 540 : (transition ? (autumn ? 90 : 30) : (fractional ? 1080 : 930))
        let study = narrow ? "International visual communication seminar" : "Study"
        let studio = narrow ? "Independent creative writing workshop" : "Studio"
        GeometryReader { geometry in
            DayAlignedTimelineView(
                dayStart: day, myTitle: "Alex", myEvents: [event(study, first, first + 15)],
                jointEvents: [], focusedJointEventID: nil, partnerTitle: "Sam",
                partnerEvents: [event(studio, first, first + 60), event("Talk", first + 60, first + 90)],
                isNightExpanded: .constant(false), availableWidth: geometry.size.width,
                onSelect: { _ in }, onSelectJoint: { _ in },
                commentedAnchorKeys: [], persistedMirrorIDByKey: [:], zones: pair,
                referenceNow: at(azores ? 560 : (transition ? 35 : first + 15))
            )
        }
        .frame(width: narrow ? 320 : nil)
    }
}
#endif
