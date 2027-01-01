import CloudKit
import SwiftData
import XCTest

final class LiveAgendaTests: XCTestCase {
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func event() -> EventMirror {
        EventMirror(ownerMemberID: "_other", mirrorKey: "key", sourceCalendarID: "work", sourceCalendarTitle: "Work",
            occurrenceStartDate: now, startDate: now, endDate: now.addingTimeInterval(600), isAllDay: false,
            timeZoneIdentifier: "Europe/London", title: "Planning", location: nil, notes: nil, urlString: nil,
            calendarColorHex: "#3A86FF", visibilityRawValue: EventVisibility.fullDetails.rawValue,
            deletedAt: nil, cloudKitRecordName: "mirror")
    }

    func testOnlyTheFixedCalendarRouteIsAccepted() throws {
        XCTAssertTrue(AgendaShared.opensToday(AgendaShared.destination))
        for suffix in ["?event=1", "#person", "/tomorrow"] {
            let url = try XCTUnwrap(URL(string: AgendaShared.destination.absoluteString + suffix))
            XCTAssertFalse(AgendaShared.opensToday(url))
        }
    }

    @MainActor
    func testIncomingImportDoesNotDependOnMyCalendarOrRefreshAge() throws {
        let id = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: id))
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(id)
        defer {
            defaults.removePersistentDomain(forName: id)
            try? FileManager.default.removeItem(at: dir)
        }
        let settings = SettingsStore(defaults: defaults)
        settings.currentMemberID = "_me"
        settings.partnerShareOwnerID = "_other"
        settings.selectedCalendarIDs = []
        settings.defaultVisibility = .hidden
        settings.partnerNoteName = "Lake"
        let container = try ShareCalModelContainer.make(isStoredInMemoryOnly: true)
        let model = container.mainContext
        let event = event()
        let target = Date.now.addingTimeInterval(60 * 3600)
        event.startDate = target
        event.endDate = target.addingTimeInterval(3600)
        model.insert(event)
        try model.save()
        let store = WidgetAgendaStore(directory: dir)
        let host = try LiveAgenda(store: store) {}
        func current() -> WidgetAgendaPolicy.Item? {
            let plan = store.read(at: target, viewer: .current, fallback: .english)
            guard case .ready(let result) = plan.timeline.entries.first?.state else { return nil }
            return result.current
        }
        let old = try XCTUnwrap(host.begin(settings))
        XCTAssertNil(current())
        host.imported(old, settings: settings, in: model)
        XCTAssertEqual(current()?.title, "Planning")
        settings.partnerNoteName = "Hill"
        host.observe(.init(settings))
        XCTAssertEqual(current()?.title, "Planning")
        let restarted = try LiveAgenda(store: store) {}
        restarted.observe(.init(SettingsStore(defaults: defaults)))
        XCTAssertEqual(current()?.title, "Planning")
        let fresh = try XCTUnwrap(restarted.begin(settings))
        event.visibilityRawValue = EventVisibility.busyOnly.rawValue
        try model.save()
        restarted.imported(fresh, settings: settings, in: model)
        XCTAssertNotNil(current())
        XCTAssertNil(current()?.title)
        event.deletedAt = .now
        try model.save()
        restarted.imported(fresh, settings: settings, in: model)
        XCTAssertNil(current())
        settings.clearPairingState()
        restarted.observe(.init(settings))
        settings.iCloudSharingEnabled = true
        settings.partnerShareOwnerID = "_other"
        event.deletedAt = nil
        try model.save()
        restarted.imported(fresh, settings: settings, in: model)
        XCTAssertNil(current())
    }

    @MainActor
    func testAccountChangeAndNewRequestsFenceOldResults() throws {
        let id = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: id))
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(id)
        defer {
            defaults.removePersistentDomain(forName: id)
            try? FileManager.default.removeItem(at: dir)
        }
        let settings = SettingsStore(defaults: defaults)
        settings.currentMemberID = "_me"
        settings.partnerShareOwnerID = "_other"
        let host = try LiveAgenda(store: .init(directory: dir)) {}
        let first = host.startSync()
        let next = host.startSync()
        XCTAssertFalse(host.isLatest(first))
        XCTAssertTrue(host.isLatest(next))
        host.invalidate()
        XCTAssertFalse(host.isLatest(next))
        let binding = try XCTUnwrap(LiveAgenda.Context(settings).identity)
        settings.agendaAccountChanged = true
        XCTAssertNil(host.begin(settings))
        XCTAssertNil(LiveAgenda.Context(SettingsStore(defaults: defaults)).identity)
        settings.currentMemberID = "_new"
        settings.agendaAccountChanged = false
        XCTAssertNotEqual(binding, LiveAgenda.Context(settings).identity)
    }

    @MainActor
    func testOnlyExplicitIncomingRefusalDisablesThePublication() {
        XCTAssertFalse(LiveAgenda.deniesAccess(CKError(.networkUnavailable)))
        XCTAssertFalse(LiveAgenda.deniesAccess(CKError(.requestRateLimited)))
        XCTAssertTrue(LiveAgenda.deniesAccess(CKError(.permissionFailure)))
        XCTAssertTrue(LiveAgenda.deniesAccess(CKError(.zoneNotFound)))
        let partial = NSError(domain: CKError.errorDomain, code: CKError.Code.partialFailure.rawValue,
                              userInfo: [CKPartialErrorsByItemIDKey: ["zone": CKError(.permissionFailure)]])
        XCTAssertTrue(LiveAgenda.deniesAccess(partial))
    }

    @MainActor
    func testInitialEmptyImportAndLocalInvitationDecisionAfterRestart() throws {
        let id = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: id))
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(id)
        defer {
            defaults.removePersistentDomain(forName: id)
            try? FileManager.default.removeItem(at: dir)
        }
        let settings = SettingsStore(defaults: defaults)
        settings.currentMemberID = "_me"
        settings.partnerShareOwnerID = "_other"
        let container = try ShareCalModelContainer.make(isStoredInMemoryOnly: true)
        let model = container.mainContext
        let store = WidgetAgendaStore(directory: dir)
        let host = try LiveAgenda(store: store) {}
        let request = try XCTUnwrap(host.begin(settings))
        let date = Date.now.addingTimeInterval(3600)
        func plan() -> WidgetAgendaStore.Plan {
            store.read(at: date, viewer: .current, fallback: .english)
        }
        host.imported(request, settings: settings, in: model, awaitingInvitations: true)
        XCTAssertNil(plan().publication)
        let past = event()
        past.startDate = date.addingTimeInterval(-260000)
        past.endDate = date.addingTimeInterval(-259000)
        model.insert(past)
        try model.save()
        host.imported(request, settings: settings, in: model, awaitingInvitations: true)
        XCTAssertNil(plan().publication)
        host.imported(request, settings: settings, in: model)
        let empty = try XCTUnwrap(plan().publication)
        host.imported(request, settings: settings, in: model)
        XCTAssertEqual(plan().publication, empty)
        let joint = EventInvitation(creatorMemberID: "_other", inviteeMemberID: "_me", title: "Lunch",
                                    startDate: date, endDate: date.addingTimeInterval(600), location: nil, notes: nil,
                                    statusRawValue: InvitationStatus.accepted.rawValue, createdLocalEventID: nil)
        model.insert(joint)
        try model.save()
        let restarted = try LiveAgenda(store: store) {}
        restarted.observe(.init(SettingsStore(defaults: defaults)))
        restarted.invitationsChanged(settings: settings, in: model)
        guard case .ready(let first) = plan().timeline.entries.first?.state else { return XCTFail() }
        XCTAssertNotNil(first.current)
        XCTAssertNil(first.current?.title)
        joint.statusRawValue = InvitationStatus.canceled.rawValue
        try model.save()
        // A background launch need not have constructed a WindowGroup.
        let background = try LiveAgenda(store: store) {}
        _ = background.startSync()
        background.invitationsChanged(settings: settings, in: model)
        guard case .ready(let last) = plan().timeline.entries.first?.state else { return XCTFail() }
        XCTAssertNil(last.current)
    }

    @MainActor
    func testIncomingDenialAppliesOnlyToTheCurrentRequestEvenIfAnotherReadFails() async throws {
        let id = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: id))
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(id)
        defer {
            defaults.removePersistentDomain(forName: id)
            try? FileManager.default.removeItem(at: dir)
        }
        let settings = SettingsStore(defaults: defaults)
        settings.currentMemberID = "_me"
        settings.partnerShareOwnerID = "_other"
        let container = try ShareCalModelContainer.make(isStoredInMemoryOnly: true)
        let store = WidgetAgendaStore(directory: dir)
        let host = try LiveAgenda(store: store) {}
        let old = try XCTUnwrap(host.begin(settings))
        let current = try XCTUnwrap(host.begin(settings))
        host.imported(current, settings: settings, in: container.mainContext)
        func publication() -> UUID? { store.read(at: .now, viewer: .current, fallback: .english).publication }
        let published = try XCTUnwrap(publication())
        func fail(_ id: UUID, _ code: CKError.Code) async {
            do {
                try await LiveAgenda.incoming(id, host: host, settings: settings) { () async throws -> Void in
                    throw CKError(code)
                }
                XCTFail("The original read error must still reach the caller")
            } catch { XCTAssertEqual((error as? CKError)?.code, code) }
        }
        await fail(old, .permissionFailure)
        XCTAssertEqual(publication(), published)
        await fail(current, .networkUnavailable)
        XCTAssertEqual(publication(), published)
        await fail(current, .permissionFailure)
        XCTAssertNil(publication())
        host.imported(current, settings: settings, in: container.mainContext)
        XCTAssertNil(publication())
    }
}

extension LiveAgendaTests {
    @MainActor
    func testOnlyNotesConfirmedForTheCurrentPairingEnterTheWidget() throws {
        let key = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: key))
        defer { defaults.removePersistentDomain(forName: key) }
        let settings = SettingsStore(defaults: defaults)
        settings.currentMemberID = "_me"
        settings.partnerShareOwnerID = "_first"
        settings.partnerNoteName = "Cedar"
        XCTAssertTrue(LiveAgenda.Context(settings).safeName.contains("Cedar"))
        settings.partnerShareOwnerID = "_second"
        settings.partnerSyncedDisplayName = "Brook"
        XCTAssertEqual(LiveAgenda.Context(settings).safeName, "Brook")
        XCTAssertEqual(LiveAgenda.Context(SettingsStore(defaults: defaults)).safeName, "Brook")
        var relay = OwnRelayedSettings()
        relay.partnerNote = .init(partnerID: "_second", noteName: "Cedar", avatarOverride: nil,
                                  updatedAt: Date.now.addingTimeInterval(60))
        settings.adoptRelayedSettings(relay, calendars: nil)
        XCTAssertTrue(LiveAgenda.Context(settings).safeName.contains("Cedar"))
        defaults.removeObject(forKey: "agendaNoteRelationship")
        let legacy = SettingsStore(defaults: defaults)
        XCTAssertEqual(legacy.partnerNoteName, "Cedar")
        XCTAssertEqual(LiveAgenda.Context(legacy).safeName, "Brook")
    }
}
