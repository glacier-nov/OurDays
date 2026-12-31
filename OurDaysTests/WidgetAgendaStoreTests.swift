import XCTest

final class WidgetAgendaStoreTests: XCTestCase {
    private typealias Store = WidgetAgendaStore
    private typealias Agenda = WidgetAgendaPolicy
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let viewer = TimeZone(identifier: "Europe/London")!
    private let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private var reader: Store { Store(directory: directory) }
    private var writer: Store.Publisher!
    private var reloads = 0
    private var gate: URL { directory.appendingPathComponent("agenda-gate.json") }
    private var payload: URL { directory.appendingPathComponent("agenda.json") }
    private var display: Store.Display {
        var preferences = CalendarDisplayPreferences()
        let zone = TimeZone(identifier: "Asia/Shanghai")!
        preferences.selectPartnerZone(zone)
        preferences[.partner, zone] = "  海口  "
        return Store.Display(language: .chinese, zones: preferences.zones(viewer: viewer, locale: AppLanguage.chinese.locale))
    }

    private func at(_ seconds: TimeInterval) -> Date { now.addingTimeInterval(seconds) }

    override func setUpWithError() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        XCTAssertNil(plan().publication)
        writer = try Store.Publisher(store: reader) { [weak self] in self?.reloads += 1 }
        try writer.bind(identity: "pair-one", access: .titles, display: display)
    }

    override func tearDownWithError() throws {
        writer = nil
        try FileManager.default.removeItem(at: directory)
    }

    private func plan(_ seconds: TimeInterval = 0) -> Store.Plan {
        reader.read(at: at(seconds), viewer: viewer, fallback: .english)
    }

    private func update(empty: Bool = false) -> Store.Publisher.Update {
        let items: [Agenda.Item] = empty ? [] : [
            .init(title: "FIRST_PROBE", start: at(-60), end: at(60)),
            .init(title: "NEXT_PROBE", start: at(60), end: at(180))
        ]
        return .snapshot(.init(partnerName: "River", coverage: at(-600)..<at(700_000), items: items))
    }

    @discardableResult
    private func send(_ update: Store.Publisher.Update) throws -> Bool {
        try writer.finish(XCTUnwrap(writer.begin()), with: update, at: now)
    }

    private func assertHidden(_ value: Store.Plan, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertNil(value.publication, file: file, line: line)
        XCTAssertEqual(value.timeline.entries.count, 1, file: file, line: line)
        for entry in value.timeline.entries {
            XCTAssertNil(entry.header, file: file, line: line)
            XCTAssertNil(entry.timer, file: file, line: line)
            guard case .unavailable = entry.state else { return XCTFail("Expected neutral state", file: file, line: line) }
        }
    }

    func testWithdrawBeforeDowngradeHideUnpairAccountChangeAndRepair() throws {
        for level in [Store.Feed.Access.busyOnly, .restricted, .unpaired, .titles, .titles] {
            try writer.reset(to: .titles, display: display)
            XCTAssertTrue(try send(update()))
            let old = plan()
            let late = try XCTUnwrap(writer.begin())
            let count = reloads
            try writer.reset(to: level, display: display)
            XCTAssertEqual(reloads, count + 1)
            XCTAssertFalse(FileManager.default.fileExists(atPath: payload.path))
            assertHidden(plan())
            XCTAssertFalse(try writer.finish(late, with: update(), at: now))
            assertHidden(plan())
            if level.blocked == nil {
                XCTAssertTrue(try send(update()))
                XCTAssertNotEqual(plan().publication, old.publication)
            } else {
                XCTAssertNil(writer.begin())
                XCTAssertEqual(plan().timeline.entries.first?.state, .unavailable(try XCTUnwrap(level.blocked)))
            }
            for frame in old.frames.prefix(2) {
                let safe = frame.resolve(in: reader, renderedAt: now, viewer: viewer, fallback: .english).entry
                XCTAssertNil(safe.header)
                XCTAssertNil(safe.faceID(at: safe.date))
                for medium in [false, true] {
                    XCTAssertEqual(safe.spokenSummary(at: safe.date, language: .english, includePrevious: medium),
                                   "Waiting for sync")
                }
                XCTAssertEqual(safe.state, .unavailable(.waiting))
            }
        }
    }

    func testFaceIdentitySurvivesTicksButNotHandoffOrReplacement() throws {
        XCTAssertTrue(try send(update()))
        let frames = AgendaShared.schedule(plan()).frames
        func resolve(_ offset: TimeInterval) throws -> WidgetAgendaTimeline.Entry {
            let frame = try XCTUnwrap(frames.first { $0.date == at(offset) })
            return frame.resolve(in: reader, renderedAt: now, viewer: viewer, fallback: .english).entry
        }
        let first = try resolve(0)
        let firstID = try XCTUnwrap(first.faceID(at: now))
        XCTAssertNil(first.faceID(at: at(60)))
        let next = try resolve(60)
        let nextID = try XCTUnwrap(next.faceID(at: at(60)))
        XCTAssertNotEqual(firstID, nextID)
        let tick = try resolve(120)
        XCTAssertEqual(tick.faceID(at: at(120)), nextID)
        for medium in [false, true] {
            let label = next.spokenSummary(at: at(60), language: .english, includePrevious: medium)
            XCTAssertFalse(label.contains("FIRST_PROBE"))
            XCTAssertEqual(label.components(separatedBy: "NEXT_PROBE").count, 2)
        }

        // Same dates and display name; only the authorized publication changes.
        try writer.reset(to: .busyOnly, display: display)
        XCTAssertTrue(try send(update()))
        let replacement = try XCTUnwrap(plan().timeline.entries.first)
        let busyID = try XCTUnwrap(replacement.faceID(at: now))
        XCTAssertEqual(firstID.boundary, busyID.boundary)
        XCTAssertNotEqual(firstID, busyID)
        XCTAssertNil(try resolve(60).faceID(at: at(60)))
        for medium in [false, true] {
            let label = replacement.spokenSummary(at: now, language: .english, includePrevious: medium)
            XCTAssertTrue(label.contains("Busy"))
            XCTAssertFalse(label.contains("PROBE"))
        }
    }

    func testBusyOnlyStripsBothTitlesBeforeWritingOrRendering() throws {
        try writer.reset(to: .busyOnly, display: display)
        XCTAssertTrue(try send(update()))
        let bytes = try Data(contentsOf: payload)
        let raw = String(decoding: bytes, as: UTF8.self)
        XCTAssertFalse(raw.contains("PROBE"))
        XCTAssertFalse(raw.contains("\"title\""))
        let fields = try XCTUnwrap(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        XCTAssertEqual(Set(fields.keys), ["display", "publication", "record"])
        let value = plan()
        XCTAssertEqual(value.timeline.entries.prefix(3).map(\.date), [now, at(60), at(180)])
        XCTAssertFalse(String(describing: value.timeline).contains("PROBE"))
        for (item, frame) in zip(value.timeline.entries.prefix(2), value.frames) {
            guard case .ready(let agenda) = item.state else { return XCTFail("Missing busy item") }
            XCTAssertNotNil(agenda.current)
            XCTAssertNil(agenda.current?.title)
            XCTAssertEqual(item, frame.resolve(in: reader, renderedAt: now, viewer: viewer, fallback: .english).entry)
        }
    }

    func testCancellationWinsEvenAtSameInstantAndOlderRequestsCannotEvictIt() throws {
        XCTAssertTrue(try send(update()))
        let late = try XCTUnwrap(writer.begin())
        XCTAssertTrue(try send(update(empty: true)))
        let publication = plan().publication
        XCTAssertFalse(try writer.finish(late, with: update(), at: now))
        XCTAssertFalse(try writer.finish(late, with: update(), at: at(-300)))
        XCTAssertEqual(plan().publication, publication)
        guard case .ready(let agenda) = plan().timeline.entries.first?.state else { return XCTFail("Missing coverage") }
        XCTAssertNil(agenda.current)
        XCTAssertEqual(agenda.upcoming, .noneInSevenDays)
        XCTAssertFalse(try String(contentsOf: payload, encoding: .utf8).contains("PROBE"))
    }

    // The original schedule inserted a hidden frame after one hour. Keep
    // the request for fresh ticks, but missed reloads must retain handoffs.
    func testMissedReloadPreservesCourseAcrossHourAndNextEventBoundary() throws {
        let first = Agenda.Item(title: "Course", start: at(1800), end: at(5400))
        let next = Agenda.Item(title: "Next", start: first.end, end: at(7200))
        let snapshot = Agenda.Snapshot(partnerName: "River", coverage: now..<at(8000), items: [first, next])
        XCTAssertTrue(try send(.snapshot(snapshot)))
        let schedule = AgendaShared.schedule(plan())
        XCTAssertEqual(schedule.reload, at(3000))
        XCTAssertTrue(schedule.frames.contains { $0.date == at(3600) && $0.publication != nil })
        XCTAssertTrue(schedule.frames.contains { $0.date == next.start && $0.publication != nil })
        let firstFrame = try XCTUnwrap(schedule.frames.first)
        for seconds in [3599.0, 3600, 3601, 5399, 5400] {
            let frame = try XCTUnwrap(schedule.frames.last { $0.date <= at(seconds) })
            for retained in [firstFrame, frame] {
                let entry = retained.resolve(in: reader, renderedAt: at(seconds), viewer: viewer, fallback: .english).entry
                guard case .ready(let agenda) = entry.state else { return XCTFail("Lost offline course") }
                XCTAssertEqual(agenda.current, seconds < 5400 ? first : next)
            }
        }
        XCTAssertEqual(schedule.frames.last?.date, at(8000))
        XCTAssertNil(schedule.frames.last?.publication)
        try writer.reset(to: .restricted, display: nil)
        XCTAssertNil(firstFrame.resolve(in: reader, renderedAt: at(3600), viewer: viewer, fallback: .english).entry.header)
    }

    func testDenseAgendaKeepsSeventyHandoffsAndRetiresLastActiveItemOnBudgetExhaustion() throws {
        let items = (0..<70).map { index in
            Agenda.Item(title: "Item \(index)", start: at(Double(index * 30)), end: at(Double(index * 30 + 30)))
        }
        let snapshot = Agenda.Snapshot(partnerName: "River", coverage: now..<at(700_000), items: items)
        XCTAssertTrue(try send(.snapshot(snapshot)))
        let schedule = AgendaShared.schedule(plan())
        XCTAssertEqual(schedule.frames.map(\.date), Set(schedule.frames.map(\.date)).sorted())
        for item in items {
            let frame = try XCTUnwrap(schedule.frames.first { $0.date == item.start })
            let entry = frame.resolve(in: reader, renderedAt: now, viewer: viewer, fallback: .english).entry
            guard case .ready(let agenda) = entry.state else { return XCTFail("Missed handoff") }
            XCTAssertEqual(agenda.current, item)
        }
        let last = try XCTUnwrap(items.last)
        guard case .ready(let ended) = plan().timeline.entry(at: last.end)?.state else { return XCTFail("No end") }
        XCTAssertNil(ended.current)

        // Force a smaller budget than the actual provider uses. The boundary
        // fallback must not show the last scheduled event as ongoing.
        let limited = reader.read(at: now, viewer: viewer, fallback: .english, limit: 64)
        let exhausted = AgendaShared.schedule(limited)
        XCTAssertEqual(exhausted.reload, at(1320))
        XCTAssertEqual(exhausted.frames.last?.date, at(1920))
        XCTAssertEqual(exhausted.frames.last?.reason, .waiting)
        let retained = try XCTUnwrap(exhausted.frames.first)
        let late = retained.resolve(in: reader, renderedAt: at(1921), viewer: viewer, fallback: .english).entry
        guard case .ready(let recovered) = late.state else { return XCTFail("Lost local agenda") }
        XCTAssertEqual(recovered.current, items[64])
    }

    func testInterruptedReadRetriesWithoutAnIndependentLeaseAndNeverGrantsAccess() throws {
        XCTAssertNil(AgendaShared.schedule(plan()).reload)
        XCTAssertTrue(try send(update()))
        let original = try Data(contentsOf: payload)
        try FileManager.default.removeItem(at: payload)
        for offset in [0.0, 900, 21600] {
            let interrupted = plan(offset)
            assertHidden(interrupted)
            XCTAssertEqual(AgendaShared.schedule(interrupted).reload, at(offset + 900))
        }
        try original.write(to: payload)
        XCTAssertNotNil(plan(21600).publication)
        for level in [Store.Feed.Access.restricted, .unpaired] {
            try writer.reset(to: level, display: nil)
            XCTAssertNil(AgendaShared.schedule(plan()).reload)
        }
    }

    func testOfflineZoneLanguageAndNoteChangesKeepTheLocalResult() throws {
        XCTAssertTrue(try send(update()))
        let original = plan()
        XCTAssertEqual(original.language, .chinese)
        XCTAssertEqual(original.timeline.entries.first?.header?.city, "海口")
        XCTAssertEqual(original.timeline.entries.prefix(3).map(\.date), [now, at(60), at(180)])
        let count = reloads
        XCTAssertFalse(try send(.offline))
        XCTAssertEqual(reloads, count)
        XCTAssertEqual(plan().publication, original.publication)
        let local = Store.Display(language: .english, zones: nil)
        try writer.redisplay(local, at: at(90), viewer: viewer, partnerName: "Lake")
        let changed = plan(90)
        XCTAssertEqual(changed.language, .english)
        XCTAssertEqual(changed.timeline.entries.first?.header?.zone, viewer)
        XCTAssertEqual(changed.timeline.entries.first?.header?.name, "Lake")
        XCTAssertNil(changed.timeline.entries.first?.header?.city)
        XCTAssertEqual(changed.timeline.entries.last?.date, at(700_000))
        XCTAssertNotEqual(changed.publication, original.publication)
        XCTAssertNotNil(plan(180).publication)
        try writer.redisplay(display, at: at(180), viewer: viewer)
        XCTAssertEqual(plan(180).timeline.entries.first?.header?.name, "Lake")
        assertHidden(plan(700_000))
    }

    func testRepeatedProjectionConsumesTicketWithoutReplacingFramesOrReloading() throws {
        XCTAssertTrue(try send(update()))
        let id = try XCTUnwrap(plan().publication)
        let originalGate = try Data(contentsOf: gate)
        let originalPayload = try Data(contentsOf: payload)
        let count = reloads
        let request = try XCTUnwrap(writer.begin())
        XCTAssertTrue(try writer.finish(request, with: update(), at: now))
        XCTAssertFalse(try writer.finish(request, with: update(empty: true), at: now))
        let reversed = Agenda.Snapshot(partnerName: "River", coverage: at(-600)..<at(700_000), items: [
            .init(title: "NEXT_PROBE", start: at(60), end: at(180)),
            .init(title: "FIRST_PROBE", start: at(-60), end: at(60))
        ])
        XCTAssertTrue(try send(.snapshot(reversed)))
        try writer.redisplay(display, at: now, viewer: viewer, partnerName: "River")
        XCTAssertEqual(reloads, count)
        XCTAssertEqual(plan().publication, id)
        XCTAssertEqual(try Data(contentsOf: gate), originalGate)
        XCTAssertEqual(try Data(contentsOf: payload), originalPayload)

        try writer.redisplay(display, at: now, viewer: viewer, forceReload: true)
        XCTAssertEqual(reloads, count + 1)
        XCTAssertEqual(plan().publication, id)
        let narrowed = Agenda.Snapshot(partnerName: "River", coverage: reversed.coverage, items: [
            .init(title: nil, start: at(-60), end: at(60)), reversed.items[0]
        ])
        XCTAssertTrue(try send(.snapshot(narrowed)))
        XCTAssertEqual(reloads, count + 2)
        XCTAssertNotEqual(plan().publication, id)
        XCTAssertFalse(try String(contentsOf: payload, encoding: .utf8).contains("FIRST_PROBE"))
    }

    func testInterruptedReplacementCorruptionUnknownAccessAndReplayFailClosed() throws {
        XCTAssertTrue(try send(update()))
        let first = try Data(contentsOf: payload)
        // Use a real change. An identical import keeps the existing publication.
        XCTAssertTrue(try send(update(empty: true)))
        let current = try Data(contentsOf: payload)
        let validGate = try Data(contentsOf: gate)
        for bytes in [first, Data(), Data("broken".utf8)] {
            try bytes.write(to: payload)
            assertHidden(plan())
        }
        try current.write(to: payload)
        let valid = try XCTUnwrap(JSONSerialization.jsonObject(with: validGate) as? [String: Any])
        let changes: [String: Any] = ["version": 9, "access": "unknown", "ticket": NSNull()]
        for (key, change) in changes {
            var bad = valid
            bad[key] = change
            try JSONSerialization.data(withJSONObject: bad).write(to: gate)
            assertHidden(plan())
        }
        try validGate.write(to: gate)
        XCTAssertNotNil(plan().publication)
        try FileManager.default.removeItem(at: gate)
        assertHidden(plan())
        try writer.redisplay(display, at: now, viewer: viewer)
        assertHidden(plan())
    }

    func testRestartPreservesSameRelationshipAndFencesOlderWritersAndTickets() throws {
        XCTAssertTrue(try send(update()))
        let pending = try XCTUnwrap(writer.begin())
        let old = try XCTUnwrap(writer)
        let before = try XCTUnwrap(plan().publication)
        writer = try Store.Publisher(store: reader, reload: {})
        XCTAssertNil(writer.begin())
        XCTAssertEqual(plan().publication, before)
        try writer.bind(identity: "pair-one", access: .titles, display: display)
        XCTAssertEqual(plan().publication, before)
        XCTAssertFalse(try writer.finish(pending, with: update(), at: now))
        try writer.redisplay(display, at: now, viewer: viewer, partnerName: "River")
        XCTAssertEqual(plan().publication, before)
        try writer.redisplay(display, at: now, viewer: viewer, partnerName: "Lake")
        XCTAssertEqual(plan().timeline.entries.first?.header?.name, "Lake")
        try writer.bind(identity: "pair-two", access: .titles, display: display)
        assertHidden(plan())
        XCTAssertThrowsError(try old.finish(pending, with: update(), at: now))
        XCTAssertThrowsError(try old.reset(to: .titles, display: display))
        assertHidden(plan())
        XCTAssertTrue(try send(update(empty: true)))
        let current = plan().publication
        XCTAssertThrowsError(try old.bind(identity: "pair-one", access: .titles, display: display))
        XCTAssertEqual(plan().publication, current)
        try writer.bind(identity: "pair-two", access: .busyOnly, display: display)
        assertHidden(plan())
        XCTAssertFalse(FileManager.default.fileExists(atPath: payload.path))
    }

    func testWholeCacheEvictionIsRepairedByNextImportOrRevocation() throws {
        XCTAssertTrue(try send(update()))
        let original = try XCTUnwrap(plan().publication)
        try FileManager.default.removeItem(at: directory)
        XCTAssertFalse(writer.hasBoundSnapshot)
        assertHidden(plan())
        XCTAssertTrue(try send(update()))
        XCTAssertTrue(writer.hasBoundSnapshot)
        XCTAssertNotEqual(plan().publication, original)
        let pending = try XCTUnwrap(writer.begin())
        try FileManager.default.removeItem(at: directory)
        try writer.reset(to: .restricted, display: nil)
        XCTAssertEqual(plan().timeline.entries.first?.state, .unavailable(.restricted))
        XCTAssertFalse(try writer.finish(pending, with: update(), at: now))
        XCTAssertFalse(FileManager.default.fileExists(atPath: payload.path))
    }

    func testWithdrawalCannotBeBlockedByLegacyLockOrMissingWriterFiles() throws {
        XCTAssertTrue(try send(update()))
        let oldFrame = try XCTUnwrap(plan().frames.first)
        let late = try XCTUnwrap(writer.begin())
        // Even an unusable path at the old lock location and an evicted
        // writer token must have no bearing on revocation.
        let lock = directory.appendingPathComponent("agenda.lock")
        let token = directory.appendingPathComponent("agenda-writer")
        for url in [lock, token] where FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.removeItem(at: url)
        }
        try FileManager.default.createDirectory(at: lock, withIntermediateDirectories: false)
        try writer.reset(to: .restricted, display: nil)
        assertHidden(plan())
        XCTAssertFalse(writer.hasBoundSnapshot)
        XCTAssertFalse(try writer.finish(late, with: update(), at: now))
        XCTAssertFalse(FileManager.default.fileExists(atPath: payload.path))
        XCTAssertNil(oldFrame.resolve(in: reader, renderedAt: now, viewer: viewer, fallback: .english).entry.header)
    }

    func testBoundSnapshotRequiresCurrentOwnerRelationshipAndReadableContent() throws {
        XCTAssertFalse(writer.hasBoundSnapshot)
        XCTAssertTrue(try send(update(empty: true)))
        XCTAssertTrue(writer.hasBoundSnapshot)
        let old = try XCTUnwrap(writer)
        writer = try Store.Publisher(store: reader, reload: {})
        XCTAssertFalse(old.hasBoundSnapshot)
        XCTAssertFalse(writer.hasBoundSnapshot)
        try writer.bind(identity: "pair-one", access: .titles, display: display)
        XCTAssertTrue(writer.hasBoundSnapshot)
        let restored = try XCTUnwrap(plan().publication)
        XCTAssertThrowsError(try old.reset(to: .unpaired, display: nil))
        XCTAssertEqual(plan().publication, restored)
        try Data().write(to: payload)
        XCTAssertFalse(writer.hasBoundSnapshot)
        XCTAssertTrue(try send(update()))
        try writer.bind(identity: "same-partner-new-relationship", access: .titles, display: display)
        XCTAssertFalse(writer.hasBoundSnapshot)
        assertHidden(plan())
    }

    func testPreviousItemSurvivesRestartAcrossDisplayDayChange() throws {
        // 08:00 UTC, Jan 15. 13:00 UTC, Jan 14 ended yesterday in
        // Shanghai but is still today in Honolulu.
        let previous = Agenda.Item(title: "Latest", start: at(-72000), end: at(-68400))
        let earlier = Agenda.Item(title: "Earlier", start: at(-75600), end: at(-72000))
        let source = Agenda.Snapshot(partnerName: "River", coverage: at(-86400)..<at(700000),
                                     items: [previous, earlier])
        XCTAssertTrue(try send(.snapshot(source)))
        let raw = try String(contentsOf: payload, encoding: .utf8)
        XCTAssertTrue(raw.contains("Latest"))
        XCTAssertFalse(raw.contains("Earlier"))
        guard case .ready(let shanghai) = plan().timeline.entries.first?.state else { return XCTFail("No agenda") }
        XCTAssertNil(shanghai.previous)
        let zone = try XCTUnwrap(TimeZone(identifier: "Pacific/Honolulu"))
        let local = Store.Display(language: .english, zones: nil)
        writer = try Store.Publisher(store: reader, reload: {})
        try writer.bind(identity: "pair-one", access: .titles, display: local)
        XCTAssertTrue(writer.hasBoundSnapshot)
        try writer.redisplay(local, at: now, viewer: zone)
        let result = reader.read(at: now, viewer: zone, fallback: .english)
        guard case .ready(let hawaii) = result.timeline.entries.first?.state else { return XCTFail("No agenda") }
        XCTAssertEqual(hawaii.previous, previous)
    }

    func testUnknownSourceAndLegacyFilesCannotBecomeAnEmptyOrAuthorizedAgenda() throws {
        XCTAssertTrue(try send(update()))
        let prior = try Data(contentsOf: payload)
        var fields = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: gate)) as? [String: Any])
        fields["version"] = 1
        try JSONSerialization.data(withJSONObject: fields).write(to: gate)
        assertHidden(plan())
        try writer.bind(identity: "pair-one", access: .titles, display: display)
        XCTAssertFalse(FileManager.default.fileExists(atPath: payload.path))
        XCTAssertTrue(try send(update()))
        XCTAssertFalse(try send(.noSource))
        assertHidden(plan())
        try prior.write(to: payload)
        assertHidden(plan())
        XCTAssertEqual(plan().timeline.entries.first?.state, .unavailable(.waiting))
    }

    func testKnownOfflineEventsAndRealEmptyResultsThroughThirtyDays() throws {
        let hours = [6, 12, 24, 48, 60, 72, 168, 336, 720]
        let events = hours.map { hour in
            Agenda.Item(title: "Course \(hour)", start: at(Double(hour * 3600)), end: at(Double(hour * 3600 + 3600)))
        }
        let range = Date.distantPast..<Date.distantFuture
        XCTAssertTrue(try send(.snapshot(.init(partnerName: "River", coverage: range, items: events))))
        let original = plan()
        let scheduled = AgendaShared.schedule(original)
        XCTAssertFalse(try send(.offline))
        for event in events {
            let instant = event.start.addingTimeInterval(120)
            let frame = try XCTUnwrap(scheduled.frames.last { $0.date <= instant })
            XCTAssertEqual(frame.date, event.start)
            let live = frame.resolve(in: reader, renderedAt: instant, viewer: viewer, fallback: .english).entry
            for entry in [try XCTUnwrap(original.timeline.entry(at: instant)), live] {
                guard case .ready(let value) = entry.state else { return XCTFail("Lost course") }
                XCTAssertEqual(value.current, event)
                XCTAssertEqual(value.remainingMinutes(at: instant), 58)
            }
        }
        XCTAssertTrue(try send(.snapshot(.init(partnerName: "River", coverage: range, items: []))))
        for event in events {
            let result = reader.read(at: event.start, viewer: viewer, fallback: .english)
            guard case .ready(let empty) = result.timeline.entries.first?.state else { return XCTFail("Lost empty result") }
            XCTAssertNil(empty.current)
            XCTAssertEqual(empty.upcoming, .noneInSevenDays)
        }
    }

    func testScheduledFramesAndPlaceholderCarryNoNamesCitiesOrTitles() throws {
        XCTAssertTrue(try send(update()))
        let frames = plan().frames
        for token in ["PROBE", "River", "海口", "Shanghai"] {
            XCTAssertFalse(String(describing: frames).contains(token))
        }
        func title(_ frame: Store.Frame, _ seconds: TimeInterval) -> String? {
            let content = frame.resolve(in: reader, renderedAt: at(seconds), viewer: viewer, fallback: .english)
            guard case .ready(let agenda) = content.entry.state else { return nil }
            return agenda.current?.title
        }
        let current = try XCTUnwrap(frames.first)
        XCTAssertNil(title(.placeholder(at: now), 0))
        XCTAssertEqual(title(current, 59), "FIRST_PROBE")
        XCTAssertEqual(title(current, 60), "NEXT_PROBE")
        XCTAssertEqual(title(frames[1], 0), "NEXT_PROBE")
        // A remote clock skew or a local rollback does not change authorization.
        XCTAssertEqual(title(frames[1], -1), "NEXT_PROBE")
        XCTAssertNil(title(current, 180))
        XCTAssertNil(title(frames[2], 0))
        XCTAssertNil(current.resolve(in: nil, renderedAt: now, viewer: viewer, fallback: .english).entry.header)
    }

    func testDisplayChangesDuringImportAndFailureDuringWithdrawal() throws {
        let pending = try XCTUnwrap(writer.begin())
        try writer.redisplay(.init(language: .english, zones: nil), at: now, viewer: viewer)
        XCTAssertTrue(try writer.finish(pending, with: update(), at: now))
        XCTAssertEqual(plan().timeline.entries.first?.header?.zone, viewer)
        let late = try XCTUnwrap(writer.begin())
        let count = reloads
        // A directory at the registration path prevents atomic replacement.
        try FileManager.default.removeItem(at: gate)
        try FileManager.default.createDirectory(at: gate, withIntermediateDirectories: false)
        XCTAssertThrowsError(try writer.reset(to: .unpaired, display: nil))
        XCTAssertEqual(reloads, count + 1)
        XCTAssertFalse(try writer.finish(late, with: update(), at: now))
        XCTAssertNil(writer.begin())
        assertHidden(plan())
        XCTAssertFalse(FileManager.default.fileExists(atPath: payload.path))
    }
}
