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
        try writer.reset(to: .titles, display: display)
    }

    override func tearDownWithError() throws {
        writer = nil
        try FileManager.default.removeItem(at: directory)
    }

    private func plan(_ seconds: TimeInterval = 0) -> Store.Plan {
        reader.read(at: at(seconds), viewer: viewer, fallback: .english)
    }

    private func update(_ revision: UInt64 = 1, empty: Bool = false) -> Store.Publisher.Update {
        let items: [Agenda.Item] = empty ? [] : [
            .init(title: "FIRST_PROBE", start: at(-60), end: at(60)),
            .init(title: "NEXT_PROBE", start: at(60), end: at(180))
        ]
        return .verified(.init(partnerName: "River", coverage: at(-600)..<at(700_000),
                               validUntil: at(180), items: items), verifiedAt: now, revision: revision)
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
            XCTAssertFalse(try writer.finish(late, with: update(99), at: now))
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
        XCTAssertEqual(value.timeline.entries.count, 3)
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
        XCTAssertTrue(try send(update(2, empty: true)))
        let publication = plan().publication
        XCTAssertFalse(try writer.finish(late, with: update(3), at: now))
        XCTAssertFalse(try send(update(1)))
        XCTAssertFalse(try send(update(2)))
        XCTAssertEqual(plan().publication, publication)
        guard case .ready(let agenda) = plan().timeline.entries.first?.state else { return XCTFail("Missing coverage") }
        XCTAssertNil(agenda.current)
        XCTAssertEqual(agenda.upcoming, .noneInSevenDays)
        XCTAssertFalse(try String(contentsOf: payload, encoding: .utf8).contains("PROBE"))
    }

    func testFormalScheduleStopsEarlierFramesAtTheHorizonOrLeaseEnd() throws {
        for lifetime in [180.0, 3600.0, 7200.0] {
            try writer.reset(to: .titles, display: display)
            let event = Agenda.Item(title: "LONG_PROBE", start: now, end: at(8000))
            let snapshot = Agenda.Snapshot(partnerName: "River", coverage: now..<at(700_000),
                                           validUntil: at(lifetime), items: [event])
            XCTAssertTrue(try send(.verified(snapshot, verifiedAt: now, revision: 1)))
            let schedule = AgendaShared.schedule(plan())
            let stop = at(min(lifetime, 3600))
            let terminal = try XCTUnwrap(schedule.frames.last)
            XCTAssertEqual(terminal.date, stop)
            XCTAssertNil(terminal.publication)
            XCTAssertEqual(terminal.reason, lifetime <= 3600 ? .expired : .waiting)
            if lifetime >= 3600 { XCTAssertEqual(schedule.reload, at(3000)) }
            let oldTick = try XCTUnwrap(schedule.frames.dropLast().last)
            XCTAssertNotNil(oldTick.resolve(in: reader, renderedAt: stop.addingTimeInterval(-0.25),
                                            viewer: viewer, fallback: .english).entry.header)
            for frame in schedule.frames {
                let late = frame.resolve(in: reader, renderedAt: stop, viewer: viewer, fallback: .english).entry
                XCTAssertNil(late.header)
                XCTAssertNil(late.timer)
                XCTAssertFalse(late.spokenSummary(at: stop, language: .english, includePrevious: true).contains("PROBE"))
            }
            // A fresh timeline may still use an unexpired offline publication.
            XCTAssertEqual(plan(3600).publication != nil, lifetime > 3600)
        }
    }

    func testFormalScheduleCannotReuseATickAfterItsBoundaryBudgetRunsOut() throws {
        XCTAssertTrue(try send(update()))
        let limited = reader.read(at: now, viewer: viewer, fallback: .english, limit: 1)
        let schedule = AgendaShared.schedule(limited)
        XCTAssertEqual(schedule.reload, now)
        XCTAssertEqual(schedule.frames.last?.date, at(60))
        XCTAssertEqual(schedule.frames.last?.reason, .waiting)
        let retained = try XCTUnwrap(schedule.frames.first)
        let stale = retained.resolve(in: reader, renderedAt: at(61), viewer: viewer, fallback: .english).entry
        XCTAssertNil(stale.header)
        XCTAssertEqual(stale.spokenSummary(at: at(61), language: .english, includePrevious: false), "Waiting for sync")
        XCTAssertNotNil(plan(61).publication)
    }

    func testDenseAgendaRequestsMoreTimeWithoutMovingTheTerminalFrame() throws {
        let items = (0..<70).map { index in
            Agenda.Item(title: "Item \(index)", start: at(Double(index * 10)), end: at(Double(index * 10 + 10)))
        }
        let snapshot = Agenda.Snapshot(partnerName: "River", coverage: now..<at(700_000),
                                       validUntil: at(7200), items: items)
        XCTAssertTrue(try send(.verified(snapshot, verifiedAt: now, revision: 1)))
        let source = plan()
        XCTAssertEqual(source.timeline.reloadAfter, at(630))
        let schedule = AgendaShared.schedule(source)
        XCTAssertEqual(schedule.reload, at(320))
        XCTAssertEqual(schedule.frames.last?.date, at(640))
        XCTAssertEqual(schedule.frames.last?.reason, .waiting)
        let tick = try XCTUnwrap(schedule.frames.first)
        XCTAssertNotNil(tick.resolve(in: reader, renderedAt: at(639), viewer: viewer, fallback: .english).entry.header)
        XCTAssertNil(tick.resolve(in: reader, renderedAt: at(640), viewer: viewer, fallback: .english).entry.header)
    }

    func testInterruptedReadRetriesOnlyInsideTheOriginalLease() throws {
        XCTAssertNil(AgendaShared.schedule(plan()).reload)
        XCTAssertTrue(try send(update()))
        let original = try Data(contentsOf: payload)
        try FileManager.default.removeItem(at: payload)
        let interrupted = plan()
        assertHidden(interrupted)
        let schedule = AgendaShared.schedule(interrupted)
        XCTAssertEqual(schedule.reload, at(90))
        XCTAssertNil(AgendaShared.schedule(plan(120)).reload)
        XCTAssertNil(AgendaShared.schedule(plan(180)).reload)
        try original.write(to: payload)
        let retry = try XCTUnwrap(schedule.reload)
        XCTAssertNotNil(reader.read(at: retry, viewer: viewer, fallback: .english).publication)
        let old = try XCTUnwrap(schedule.frames.first)
        XCTAssertNil(old.resolve(in: reader, renderedAt: retry, viewer: viewer, fallback: .english).entry.header)
        XCTAssertNil(AgendaShared.schedule(plan(180)).reload)
        for access in [Store.Feed.Access.restricted, .unpaired] {
            try writer.reset(to: access, display: nil)
            XCTAssertNil(AgendaShared.schedule(plan()).reload)
        }
    }

    func testRetryHintIsOptionalAndNeverGrantsAccess() throws {
        let snapshot = Agenda.Snapshot(partnerName: "River", coverage: now..<at(700_000),
                                       validUntil: at(7200), items: [])
        XCTAssertTrue(try send(.verified(snapshot, verifiedAt: now, revision: 1)))
        var fields = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: gate)) as? [String: Any])
        fields.removeValue(forKey: "retryUntil")
        let original = try Data(contentsOf: payload)
        try Data().write(to: payload)
        assertHidden(plan())
        XCTAssertEqual(AgendaShared.schedule(plan()).reload, at(900))
        try JSONSerialization.data(withJSONObject: fields).write(to: gate)
        assertHidden(plan())
        XCTAssertNil(AgendaShared.schedule(plan()).reload)
        try original.write(to: payload)
        XCTAssertNotNil(plan().publication)
        assertHidden(plan(7200))
    }

    func testOfflineAndChangingZonesCannotExtendExpiry() throws {
        XCTAssertTrue(try send(update()))
        let original = plan()
        XCTAssertEqual(original.language, .chinese)
        XCTAssertEqual(original.timeline.entries.first?.header?.city, "海口")
        XCTAssertEqual(original.timeline.entries.map(\.date), [now, at(60), at(180)])
        XCTAssertNil(original.timeline.entries.last?.header)
        XCTAssertEqual(original.timeline.entries.last?.state, .unavailable(.expired))
        let count = reloads
        XCTAssertFalse(try send(.offline))
        XCTAssertEqual(reloads, count)
        XCTAssertEqual(plan().publication, original.publication)
        let local = Store.Display(language: .english, zones: nil)
        try writer.redisplay(local, at: at(90), viewer: viewer)
        let changed = plan(90)
        XCTAssertEqual(changed.language, .english)
        XCTAssertEqual(changed.timeline.entries.first?.header?.zone, viewer)
        XCTAssertNil(changed.timeline.entries.first?.header?.city)
        XCTAssertEqual(changed.timeline.entries.last?.date, at(180))
        XCTAssertNotEqual(changed.publication, original.publication)
        assertHidden(plan(180))
        try writer.redisplay(display, at: at(180), viewer: viewer)
        XCTAssertFalse(FileManager.default.fileExists(atPath: payload.path))
    }

    func testInterruptedReplacementCorruptionUnknownAccessAndReplayFailClosed() throws {
        XCTAssertTrue(try send(update()))
        let first = try Data(contentsOf: payload)
        XCTAssertTrue(try send(update(2)))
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

    func testSecondWriterIsRejectedAndRestartDiscardsPreviousAuthority() throws {
        XCTAssertTrue(try send(update()))
        let pending = try XCTUnwrap(writer.begin())
        XCTAssertThrowsError(try Store.Publisher(store: reader, reload: {}))
        XCTAssertNotNil(plan().publication)
        writer = nil
        XCTAssertNotNil(plan().publication)
        writer = try Store.Publisher(store: reader, reload: {})
        assertHidden(plan())
        XCTAssertNil(writer.begin())
        try writer.reset(to: .titles, display: display)
        XCTAssertFalse(try writer.finish(pending, with: update(), at: now))
        assertHidden(plan())
    }

    func testPartialOrMissingSourceIsNotAnEmptyAgenda() throws {
        XCTAssertTrue(try send(update()))
        XCTAssertFalse(try send(.incomplete))
        assertHidden(plan())
        XCTAssertEqual(plan().timeline.entries.first?.state, .unavailable(.missingCoverage))
        XCTAssertFalse(try send(update()))
        XCTAssertTrue(try send(update(2)))
        XCTAssertFalse(try send(.noSource))
        assertHidden(plan())
        XCTAssertEqual(plan().timeline.entries.first?.state, .unavailable(.waiting))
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
        XCTAssertNil(title(frames[1], -1))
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
        XCTAssertFalse(try writer.finish(late, with: update(3), at: now))
        XCTAssertNil(writer.begin())
        assertHidden(plan())
        XCTAssertFalse(FileManager.default.fileExists(atPath: payload.path))
    }
}
