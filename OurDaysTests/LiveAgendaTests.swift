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


final class AgendaProjectionRegressionTests: XCTestCase {
    private func mirror(_ title: String, _ start: Date, _ seconds: TimeInterval) -> EventMirror {
        EventMirror(ownerMemberID: "_incoming", mirrorKey: UUID().uuidString,
                    sourceCalendarID: "foreign-device", sourceCalendarTitle: "PrivateSource",
                    occurrenceStartDate: start, startDate: start, endDate: start.addingTimeInterval(seconds),
                    isAllDay: false, timeZoneIdentifier: "UTC", title: title, location: "PrivateRoom",
                    notes: nil, urlString: nil, calendarColorHex: "#336699",
                    visibilityRawValue: EventVisibility.fullDetails.rawValue, deletedAt: nil, cloudKitRecordName: nil)
    }

    @MainActor
    func testSavedDowngradeWinsOverDelayedContextAndOldFrame() throws {
        let key = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: key))
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(key)
        defer {
            defaults.removePersistentDomain(forName: key)
            try? FileManager.default.removeItem(at: folder)
        }
        let settings = SettingsStore(defaults: defaults)
        settings.currentMemberID = "_viewer"
        settings.partnerShareOwnerID = "_incoming"
        settings.iCloudSharingEnabled = true
        settings.defaultVisibility = .hidden
        let container = try ShareCalModelContainer.make(isStoredInMemoryOnly: true)
        let model = ModelContext(container)
        let t = Date.now.addingTimeInterval(216000)
        let lab = mirror("PrivateLab", t, 3000)
        model.insert(lab)
        model.insert(mirror("Second", t.addingTimeInterval(3600), 900))
        model.insert(mirror("Zero", t, 0))
        try model.save()
        let store = WidgetAgendaStore(directory: folder)
        let host = try LiveAgenda(store: store) {}
        let utc = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        func read(_ at: Date) -> WidgetAgendaStore.Plan {
            store.read(at: at, viewer: utc, fallback: .english)
        }
        host.imported(host.begin(settings), settings: settings, in: ModelContext(container))
        let plan = read(t)
        let frame = try XCTUnwrap(plan.frames.first)
        guard case .ready(let first) = plan.timeline.entries.first?.state else { return XCTFail("Missing import") }
        XCTAssertEqual(first.current?.title, "PrivateLab")
        XCTAssertEqual(first.remainingMinutes(at: t), 50)
        XCTAssertEqual(first.additionalCount, 0)
        let late = try XCTUnwrap(host.begin(settings))
        let newer = try XCTUnwrap(host.begin(settings))
        let changed = ModelContext(container)
        let rows = try changed.fetch(FetchDescriptor<EventMirror>())
        let row = try XCTUnwrap(rows.first { $0.title == "PrivateLab" })
        row.visibility = .busyOnly
        try changed.save()
        host.imported(newer, settings: settings, in: ModelContext(container))
        let publication = try XCTUnwrap(read(t).publication)
        host.imported(late, settings: settings, in: model)
        XCTAssertEqual(read(t).publication, publication)
        let stale = frame.resolve(in: store, renderedAt: t, viewer: utc, fallback: .english)
        XCTAssertNil(stale.entry.header)
        let redacted = try XCTUnwrap(read(t).timeline.entries.first)
        guard case .ready(let busy) = redacted.state else { return XCTFail("Lost authorized interval") }
        XCTAssertNotNil(busy.current)
        XCTAssertNil(busy.current?.title)
        let data = try Data(contentsOf: folder.appendingPathComponent("agenda.json"))
        for text in ["PrivateLab", "PrivateRoom", "PrivateSource", "foreign-device", "_incoming", "Zero"] {
            XCTAssertFalse(String(decoding: data, as: UTF8.self).contains(text))
            XCTAssertFalse(redacted.spokenSummary(at: t, language: .english, includePrevious: true).contains(text))
        }
        row.deletedAt = t
        try changed.save()
        host.imported(host.begin(settings), settings: settings, in: ModelContext(container))
        guard case .ready(let gap) = read(t).timeline.entries.first?.state,
              case .event(let next) = gap.upcoming else { return XCTFail("Lost next event") }
        XCTAssertNil(gap.current)
        XCTAssertEqual(next.title, "Second")
        let pending = try XCTUnwrap(host.begin(settings))
        settings.partnerShareOwnerID = nil
        settings.partnerShareOwnerID = "_incoming"
        host.observe(.init(settings))
        host.imported(pending, settings: settings, in: model)
        XCTAssertNil(read(t).publication)
    }

    func testCalendarCopiesCollapseWithoutHidingAnIndependentOverlap() throws {
        let t = Date(timeIntervalSince1970: 1_900_000_000)
        let invitation = EventInvitation(creatorMemberID: "_viewer", inviteeMemberID: "_incoming",
            title: "Talk", startDate: t, endDate: t.addingTimeInterval(1800), location: nil, notes: nil,
            statusRawValue: InvitationStatus.accepted.rawValue)
        let copy = mirror("Talk", t, 1800)
        let secondCopy = mirror("Talk", t, 1800)
        secondCopy.sourceCalendarID = "second-device"
        let independent = mirror("Talk", t, 2700)
        let items = try XCTUnwrap(WidgetAgendaSourcePolicy.items(
            currentMemberID: "_viewer", partnerMemberID: "_incoming",
            visibleMirrors: [independent, secondCopy, copy], visibleInvitations: [invitation]))
        XCTAssertEqual(items.count, 2)
        let input = WidgetAgendaPolicy.Input.authorized(.init(
            partnerName: "A", coverage: t..<t.addingTimeInterval(7200), items: items))
        let zone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        for (offset, remaining, others) in [(300, 25, 1), (1800, 15, 0)] {
            let at = t.addingTimeInterval(Double(offset))
            guard case .ready(let view) = WidgetAgendaPolicy.state(
                for: input, at: at, viewerZone: zone, activePartnerZone: nil
            ) else { return XCTFail("No shared event") }
            XCTAssertEqual(view.additionalCount, others)
            XCTAssertEqual(view.remainingMinutes(at: at), remaining)
            XCTAssertEqual(view.upcoming, .incomplete)
        }
    }

    func testNoSecondImportAtLongIntervalsOrBetweenHalfMinuteEvents() throws {
        let t = Date(timeIntervalSince1970: 1_900_000_000)
        let zone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        let hours = [6, 12, 24, 48, 60, 72, 168, 336, 720]
        let sparse = hours.map { hour -> WidgetAgendaPolicy.Item in
            let date = t.addingTimeInterval(Double(hour) * 3600)
            return .init(title: String(hour), start: date, end: date.addingTimeInterval(1800))
        }
        let dense = (0..<70).map { index -> WidgetAgendaPolicy.Item in
            let date = t.addingTimeInterval(Double(index) * 30)
            return .init(title: String(index), start: date, end: date.addingTimeInterval(30))
        }
        for items in [sparse, dense] {
            let plan = WidgetAgendaTimeline.plan(for: .authorized(.init(
                partnerName: "A", coverage: t..<t.addingTimeInterval(40 * 86400), items: items)),
                at: t, viewerZone: zone, activePartnerZone: nil, partnerCity: nil)
            for item in items {
                guard case .ready(let view) = plan.entry(at: item.start)?.state else {
                    return XCTFail("Missed scheduled boundary at \(item.start)")
                }
                XCTAssertEqual(view.current, item)
                XCTAssertEqual(view.additionalCount, 0)
            }
        }
    }
}


final class AgendaTravelRegressionTests: XCTestCase {
    func testDeviceZoneChangeOnColdStartReselectsPreviousFromTheNewToday() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = WidgetAgendaStore(directory: folder)
        let east = try XCTUnwrap(TimeZone(identifier: "Asia/Shanghai"))
        let west = try XCTUnwrap(TimeZone(identifier: "Europe/London"))
        let now = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-01-13T17:30:00Z"))
        let display = WidgetAgendaStore.Display(language: .english, zones: nil)
        let previous = WidgetAgendaPolicy.Item(title: "Morning", start: now.addingTimeInterval(-34200),
                                               end: now.addingTimeInterval(-32400))
        let snapshot = WidgetAgendaPolicy.Snapshot(partnerName: "Lin",
            coverage: now.addingTimeInterval(-86400)..<now.addingTimeInterval(864000), items: [previous])
        do {
            let host = try WidgetAgendaStore.Publisher(store: store) {}
            try host.bind(identity: "travel", access: .titles, display: display)
            let ticket = try XCTUnwrap(host.begin())
            let ok = try host.finish(ticket, with: .snapshot(snapshot), at: now, viewer: east)
            XCTAssertTrue(ok)
            let local = store.read(at: now, viewer: east, fallback: .english)
            guard case .ready(let view) = local.timeline.entries.first?.state else { return XCTFail("Missing import") }
            XCTAssertNil(view.previous)
        }
        let restarted = try WidgetAgendaStore.Publisher(store: store) {}
        try restarted.bind(identity: "travel", access: .titles, display: display)
        try restarted.redisplay(display, at: now, viewer: west)
        let changed = store.read(at: now, viewer: west, fallback: .english)
        guard case .ready(let view) = changed.timeline.entries.first?.state else { return XCTFail("Missing restart") }
        XCTAssertEqual(view.previous, previous)
    }
}

final class AgendaIdentityAndContextRegressionTests: XCTestCase {
    @MainActor
    func testReplacementDoesNotInheritNoteEvenAfterRestartAndAllowsSameText() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: folder)
        }
        let container = try ShareCalModelContainer.make(isStoredInMemoryOnly: true)
        let store = WidgetAgendaStore(directory: folder)
        let note = "NoteOrchid"
        let settings = SettingsStore(defaults: defaults)
        settings.currentMemberID = "_viewer"
        settings.iCloudSharingEnabled = true
        settings.partnerShareOwnerID = "_first"
        settings.partnerSyncedDisplayName = "Aster"
        settings.partnerNoteName = note
        let now = Date.now
        func check(_ name: String, withNote: Bool) throws {
            let plan = store.read(at: now, viewer: .current, fallback: .english)
            let entry = try XCTUnwrap(plan.timeline.entries.first)
            let caption = try XCTUnwrap(entry.header?.name)
            XCTAssertTrue(caption.contains(name))
            XCTAssertEqual(caption.contains(note), withNote)
            if !withNote { XCTAssertEqual(caption, name) }
            let bytes = try Data(contentsOf: folder.appendingPathComponent("agenda.json"))
            let payload = String(decoding: bytes, as: UTF8.self)
            XCTAssertEqual(payload.contains(note), withNote)
            if name == "Birch" {
                XCTAssertFalse(caption.contains("Aster"))
                XCTAssertFalse(payload.contains("Aster"))
                if !withNote {
                    XCTAssertFalse(entry.spokenSummary(at: now, language: .english, includePrevious: true).contains(note))
                }
            }
        }
        do {
            let host = try LiveAgenda(store: store) {}
            let first = try XCTUnwrap(host.begin(settings))
            host.imported(first, settings: settings, in: container.mainContext)
            try check("Aster", withNote: true)
            // Same settings instance, a newly received profile, no note edit for this partner.
            settings.partnerShareOwnerID = "_second"
            settings.partnerSyncedDisplayName = "Birch"
            let second = try XCTUnwrap(host.begin(settings))
            host.imported(second, settings: settings, in: container.mainContext)
            try check("Birch", withNote: false)
        }
        let restarted = SettingsStore(defaults: defaults)
        XCTAssertEqual(restarted.partnerShareOwnerID, "_second")
        let nextHost = try LiveAgenda(store: store) {}
        nextHost.observe(.init(restarted))
        try check("Birch", withNote: false)
        restarted.partnerNoteName = note
        nextHost.observe(.init(restarted))
        try check("Birch", withNote: true)
    }

    @MainActor
    func testInvitationRefreshFromOlderContextCannotUndoCommittedBusyOnly() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: folder)
        }
        let settings = SettingsStore(defaults: defaults)
        settings.currentMemberID = "_viewer"
        settings.iCloudSharingEnabled = true
        settings.partnerShareOwnerID = "_sender"
        let container = try ShareCalModelContainer.make(isStoredInMemoryOnly: true)
        let foreground = container.mainContext
        let store = WidgetAgendaStore(directory: folder)
        let host = try LiveAgenda(store: store) {}
        let start = Date.now.addingTimeInterval(3600)
        let title = "PrivateOrchid"
        let event = EventMirror(ownerMemberID: "_sender", mirrorKey: "one", sourceCalendarID: "source",
            sourceCalendarTitle: "Work", occurrenceStartDate: start, startDate: start,
            endDate: start.addingTimeInterval(1800), isAllDay: false, timeZoneIdentifier: "UTC",
            title: title, location: nil, notes: nil, urlString: nil, calendarColorHex: "#336699",
            visibilityRawValue: EventVisibility.fullDetails.rawValue, deletedAt: nil, cloudKitRecordName: nil)
        foreground.insert(event)
        try foreground.save()
        let held = try XCTUnwrap(foreground.fetch(FetchDescriptor<EventMirror>()).first)
        XCTAssertEqual(held.title, title)
        XCTAssertEqual(held.visibilityRawValue, EventVisibility.fullDetails.rawValue)
        let initial = try XCTUnwrap(host.begin(settings))
        host.imported(initial, settings: settings, in: foreground)
        func check(_ full: Bool) throws {
            let plan = store.read(at: start, viewer: .current, fallback: .english)
            let entry = try XCTUnwrap(plan.timeline.entries.first)
            guard case .ready(let view) = entry.state else { return XCTFail("Missing authorized interval") }
            let item = try XCTUnwrap(view.current)
            XCTAssertEqual(view.remainingMinutes(at: start), 30)
            XCTAssertEqual(item.title, full ? title : nil)
            let bytes = try Data(contentsOf: folder.appendingPathComponent("agenda.json"))
            XCTAssertEqual(String(decoding: bytes, as: UTF8.self).contains(title), full)
            if !full {
                XCTAssertFalse(entry.spokenSummary(at: start, language: .english, includePrevious: true).contains(title))
            }
        }
        try check(true)
        // A separate import context commits the downgrade while the UI still owns its loaded object.
        let incoming = ModelContext(container)
        let update = try XCTUnwrap(incoming.fetch(FetchDescriptor<EventMirror>()).first)
        XCTAssertFalse(held === update)
        update.visibility = .busyOnly
        try incoming.save()
        let verify = ModelContext(container)
        let committed = try XCTUnwrap(verify.fetch(FetchDescriptor<EventMirror>()).first)
        XCTAssertEqual(committed.visibilityRawValue, EventVisibility.busyOnly.rawValue)
        let changed = try XCTUnwrap(host.begin(settings))
        host.imported(changed, settings: settings, in: incoming)
        try check(false)
        let next = try XCTUnwrap(host.begin(settings))
        XCTAssertNotEqual(next, changed)
        print("AGENDA_CONTEXT heldFull=\(held.visibilityRawValue == EventVisibility.fullDetails.rawValue)")
        try withExtendedLifetime(held) {
            host.invitationsChanged(settings: settings, in: foreground)
            try check(false)
        }
    }
}

final class AgendaSharedZoneRegressionTests: XCTestCase {
    @MainActor
    private final class Fixture {
        let suite: String
        let defaults: UserDefaults
        let settings: SettingsStore
        let folder: URL
        let store: WidgetAgendaStore
        let container: ModelContainer
        let host: LiveAgenda
        let start = Date.now.addingTimeInterval(3600)
        let a = CKRecordZone.ID(zoneName: "CoupleSpace", ownerName: "_first")
        let b = CKRecordZone.ID(zoneName: "CoupleSpace", ownerName: "_second")

        init() throws {
            let key = UUID().uuidString
            let domain = try XCTUnwrap(UserDefaults(suiteName: key))
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent(key)
            let files = WidgetAgendaStore(directory: directory)
            suite = key
            defaults = domain
            settings = SettingsStore(defaults: domain)
            folder = directory
            store = files
            container = try ShareCalModelContainer.make(isStoredInMemoryOnly: true)
            host = try LiveAgenda(store: files) {}
            settings.currentMemberID = "_viewer"
            settings.iCloudSharingEnabled = true
            settings.partnerShareOwnerID = a.ownerName
            for zone in [a, b] {
                let first = zone.ownerName == a.ownerName
                let mirror = EventMirror(ownerMemberID: zone.ownerName, mirrorKey: first ? "one" : "two",
                    sourceCalendarID: "source", sourceCalendarTitle: "Work", occurrenceStartDate: start,
                    startDate: start, endDate: start.addingTimeInterval(1800), isAllDay: false,
                    timeZoneIdentifier: "UTC", title: first ? "FirstCourse" : "SecondCourse",
                    location: nil, notes: nil, urlString: nil, calendarColorHex: "#336699",
                    visibilityRawValue: EventVisibility.fullDetails.rawValue, deletedAt: nil, cloudKitRecordName: nil)
                container.mainContext.insert(mirror)
            }
            try container.mainContext.save()
        }

        func cleanup() {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: folder)
        }

        func plan() -> WidgetAgendaStore.Plan {
            store.read(at: start, viewer: .current, fallback: .english)
        }

        func confirmCourse(_ title: String) throws {
            let entry = try XCTUnwrap(plan().timeline.entries.first)
            guard case .ready(let view) = entry.state else { return XCTFail("Expected a readable schedule") }
            XCTAssertEqual(view.current?.title, title)
            XCTAssertEqual(view.additionalCount, 0)
        }

        func publish(_ title: String) throws -> UUID {
            let request = try XCTUnwrap(host.begin(settings))
            host.imported(request, settings: settings, in: container.mainContext)
            try confirmCourse(title)
            return try XCTUnwrap(plan().publication)
        }

        func readFailure(_ code: CKError.Code, sync: UUID, relationship: UUID) async {
            do {
                _ = try await LiveAgenda.incomingZones(sync, relationship: relationship,
                                                        host: host, settings: settings) {
                    () async throws -> [CKRecordZone.ID] in throw CKError(code)
                }
                XCTFail("Expected the original zone error")
            } catch {
                XCTAssertEqual((error as? CKError)?.code, code)
            }
        }
    }

    @MainActor
    func testZoneListMissingOwnerRetiresOldPublicationAndAllowsReplacementInSameSync() async throws {
        let f = try Fixture()
        defer { f.cleanup() }
        let old = try f.publish("FirstCourse")
        let frame = try XCTUnwrap(f.plan().frames.first)
        let sync = f.host.startSync()
        let relationship = f.settings.agendaRelationship
        let incoming = [f.b]
        let zones = try await LiveAgenda.incomingZones(sync, relationship: relationship,
                                                        host: f.host, settings: f.settings) { incoming }
        XCTAssertEqual(zones.map(\.ownerName), [f.b.ownerName])
        XCTAssertNil(f.plan().publication)
        XCTAssertNil(frame.resolve(in: f.store, renderedAt: f.start, viewer: .current, fallback: .english).entry.header)
        XCTAssertTrue(f.host.isLatest(sync))
        f.settings.partnerShareOwnerID = f.b.ownerName
        XCTAssertNotEqual(f.settings.agendaRelationship, relationship)
        let replacement = try f.publish("SecondCourse")
        XCTAssertNotEqual(old, replacement)
        XCTAssertTrue(f.host.isLatest(sync))
        // A late response for the former relationship has the same sync identifier.
        _ = try await LiveAgenda.incomingZones(sync, relationship: relationship,
                                                host: f.host, settings: f.settings) { [] }
        XCTAssertEqual(f.plan().publication, replacement)
        await f.readFailure(.permissionFailure, sync: sync, relationship: relationship)
        XCTAssertEqual(f.plan().publication, replacement)
        try f.confirmCourse("SecondCourse")
    }

    @MainActor
    func testZonePermissionFailureRetiresCurrentPublicationButNetworkFailureDoesNot() async throws {
        let f = try Fixture()
        defer { f.cleanup() }
        let first = try f.publish("FirstCourse")
        let relationship = f.settings.agendaRelationship
        let sync = f.host.startSync()
        let current = [f.b, f.a]
        _ = try await LiveAgenda.incomingZones(sync, relationship: relationship,
                                                host: f.host, settings: f.settings) { current }
        XCTAssertEqual(f.plan().publication, first)
        await f.readFailure(.networkUnavailable, sync: sync, relationship: relationship)
        XCTAssertEqual(f.plan().publication, first)
        try f.confirmCourse("FirstCourse")
        let retry = f.host.startSync()
        await f.readFailure(.permissionFailure, sync: retry, relationship: relationship)
        XCTAssertNil(f.plan().publication)
    }

    @MainActor
    func testOldZoneReadCannotRevokeNewSyncButCurrentEmptyListDoes() async throws {
        let f = try Fixture()
        defer { f.cleanup() }
        let stale = f.host.startSync()
        let relationship = f.settings.agendaRelationship
        let active = f.host.startSync()
        let first = try f.publish("FirstCourse")
        XCTAssertFalse(f.host.isLatest(stale))
        _ = try await LiveAgenda.incomingZones(stale, relationship: relationship,
                                                host: f.host, settings: f.settings) { [] }
        XCTAssertEqual(f.plan().publication, first)
        await f.readFailure(.permissionFailure, sync: stale, relationship: relationship)
        XCTAssertEqual(f.plan().publication, first)
        XCTAssertTrue(f.host.isLatest(active))
        try f.confirmCourse("FirstCourse")
        _ = try await LiveAgenda.incomingZones(active, relationship: relationship,
                                                host: f.host, settings: f.settings) { [] }
        XCTAssertNil(f.plan().publication)
    }
}

final class AgendaNextItemSequenceTests: XCTestCase {
    @MainActor
    func testLateArrivalThenRescheduleAndDeletionReselectAtEight() throws {
        let key = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: key))
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(key)
        defer {
            defaults.removePersistentDomain(forName: key)
            try? FileManager.default.removeItem(at: folder)
        }
        let settings = SettingsStore(defaults: defaults)
        settings.currentMemberID = "_viewer"
        settings.iCloudSharingEnabled = true
        settings.partnerShareOwnerID = "_sender"
        let container = try ShareCalModelContainer.make(isStoredInMemoryOnly: true)
        let model = container.mainContext
        let store = WidgetAgendaStore(directory: folder)
        let host = try LiveAgenda(store: store) {}
        let utc = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = utc
        let midnight = calendar.startOfDay(for: Date.now).addingTimeInterval(2 * 86400)
        func hour(_ value: Int) -> Date { midnight.addingTimeInterval(Double(value * 3600)) }
        func insert(_ title: String, _ at: Int) -> EventMirror {
            let event = EventMirror(ownerMemberID: "_sender", mirrorKey: title, sourceCalendarID: "remote",
                sourceCalendarTitle: "Work", occurrenceStartDate: hour(at), startDate: hour(at),
                endDate: hour(at).addingTimeInterval(1800), isAllDay: false, timeZoneIdentifier: "UTC",
                title: title, location: nil, notes: nil, urlString: nil, calendarColorHex: "#336699",
                visibilityRawValue: EventVisibility.fullDetails.rawValue, deletedAt: nil, cloudKitRecordName: nil)
            model.insert(event)
            return event
        }
        func verify(_ at: Date, _ title: String, _ nextHour: Int, _ minutes: Int) throws {
            let reader = WidgetAgendaStore(directory: folder)
            let plan = reader.read(at: at, viewer: utc, fallback: .english)
            XCTAssertNotNil(plan.publication)
            let entry = try XCTUnwrap(plan.timeline.entries.first)
            guard case .ready(let agenda) = entry.state,
                  case .event(let next) = agenda.upcoming else { return XCTFail("Expected an upcoming event") }
            XCTAssertNil(agenda.current)
            XCTAssertEqual(next.title, title)
            XCTAssertEqual(next.start, hour(nextHour))
            XCTAssertEqual(next.end, hour(nextHour).addingTimeInterval(1800))
            XCTAssertEqual(agenda.remainingMinutes(at: at), minutes)
        }
        func commitAndReadAtEight(_ title: String, _ nextHour: Int, _ minutes: Int) throws {
            try model.save()
            let request = try XCTUnwrap(host.begin(settings))
            host.imported(request, settings: settings, in: ModelContext(container))
            try verify(hour(8), title, nextHour, minutes)
        }
        let morning = insert("Lab", 11)
        _ = insert("Review", 14)
        try commitAndReadAtEight("Lab", 11, 180)
        let late = insert("Workshop", 9)
        try commitAndReadAtEight("Workshop", 9, 60)
        late.occurrenceStartDate = hour(15)
        late.startDate = hour(15)
        late.endDate = hour(15).addingTimeInterval(1800)
        try commitAndReadAtEight("Lab", 11, 180)
        morning.deletedAt = .now
        try commitAndReadAtEight("Review", 14, 360)
        // The moved item must remain available after the 14:00 event ends.
        try verify(hour(14).addingTimeInterval(1800), "Workshop", 15, 30)
    }
}
