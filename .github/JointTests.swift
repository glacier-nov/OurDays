
// CI-only. No connection to an account, app group, real calendar or shared defaults.
final class PickerAgendaIntegrationTests: XCTestCase {
    private typealias Plan = WidgetAgendaStore.Plan

    @MainActor
    private func exercise(_ instant: String, _ body: @MainActor (
        Date, ZoneSearchIndex, SettingsStore, UserDefaults, LiveAgenda, WidgetAgendaStore,
        AgendaCoverage, WidgetAgendaPolicy.Snapshot
    ) throws -> Void) throws {
        let now = try XCTUnwrap(ISO8601DateFormatter().date(from: instant))
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = SettingsStore(defaults: defaults)
        settings.currentMemberID = "_me"
        settings.partnerShareOwnerID = "_other"
        settings.outgoingShareParticipantIDs = ["_other"]
        settings.iCloudSharingEnabled = true
        settings.selectedCalendarIDs = ["work"]
        settings.appLanguage = .chinese
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        let store = WidgetAgendaStore(directory: directory)
        defer { try? FileManager.default.removeItem(at: directory) }
        let host = try LiveAgenda(store: store) {}
        // Use actual bundled rows, limiting the fixture to four cities to avoid measuring a full rebuild here.
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "ZoneCities", withExtension: "tsv"))
        let cities = try String(contentsOf: url, encoding: .utf8).split(whereSeparator: \.isNewline).filter {
            let columns = $0.split(separator: "\t", omittingEmptySubsequences: false)
            return columns.count == 6 && ["Beijing", "Hangzhou", "Haikou", "Edinburgh"].contains(String(columns[3]))
        }.map(String.init).joined(separator: "\n")
        let zones = settings.calendarDisplay.selectableZones([
            "Asia/Shanghai", "Europe/London", "Asia/Kathmandu", "Asia/Kolkata", "America/New_York"
        ])
        let picker = ZoneSearchIndex(zones: zones, language: .chinese, cities: cities)
        let item = EventMirror(ownerMemberID: "_other", mirrorKey: "one", sourceCalendarID: "work",
            sourceCalendarTitle: "Work", occurrenceStartDate: now, startDate: now,
            endDate: now.addingTimeInterval(600), isAllDay: false, timeZoneIdentifier: "Europe/London",
            title: "ORCHID_PROBE", location: nil, notes: nil, urlString: nil, calendarColorHex: "#3A86FF",
            visibilityRawValue: EventVisibility.fullDetails.rawValue, deletedAt: nil, cloudKitRecordName: "one")
        let marker = AgendaCoverage(owner: "_other", recipient: "_me", share: "share", issued: now,
            busyOnly: false, digest: try AgendaCoverage.fingerprint([item], owner: "_other", since: now, busyOnly: false))
        let value = try marker.snapshot(owner: "_other", recipient: "_me", share: "share", at: now,
            name: "Lake", personal: [], shared: [item], invitations: [])
        let context = LiveAgenda.Context(settings)
        try host.publish(value, marker: marker, share: "share", context: context,
                         id: XCTUnwrap(host.begin(context)), now: now)
        try body(now, picker, settings, defaults, host, store, marker, value)
    }

    private func agenda(_ plan: Plan) throws -> WidgetAgendaPolicy.Agenda {
        let entry = try XCTUnwrap(plan.timeline.entries.first)
        guard case .ready(let value) = entry.state else { throw AgendaCoverage.Failure.incomplete }
        return value
    }

    @MainActor
    func testPickerAliasesAndSavedLabelsReachBothAgendaSummaries() throws {
        try exercise("2026-12-31T17:00:00Z") { now, picker, settings, defaults, host, store, proof, _ in
            let viewer = try XCTUnwrap(TimeZone(identifier: "Europe/London"))
            let zone = try XCTUnwrap(TimeZone(identifier: "Asia/Shanghai"))
            settings.calendarDisplay[.viewer, zone] = "Viewer"
            settings.calendarDisplay[.partner, zone] = "  East Bay  "
            for term in ["北京", "Edinburgh", "海口", "杭州", "上海", "UTC+8"] {
                let hit = try XCTUnwrap(picker.results(for: term, at: now).first)
                let uk = term == "Edinburgh"
                XCTAssertEqual(hit.zone, uk ? viewer : zone)
                settings.calendarDisplay.selectPartnerZone(hit.zone)
                let restored = SettingsStore(defaults: defaults)
                XCTAssertEqual(restored.calendarDisplay.partnerZone, hit.zone)
                XCTAssertEqual(restored.calendarDisplay[.partner, zone], "  East Bay  ")
                XCTAssertEqual(restored.calendarDisplay[.viewer, zone], "Viewer")
                let city = uk ? "伦敦" : "East Bay"
                XCTAssertEqual(restored.calendarDisplayZones(viewer: viewer)?.partnerCity, city)
                host.observe(.init(settings), at: now, viewer: viewer)
                let plan = store.read(at: now, viewer: viewer, fallback: .english)
                let card = try agenda(plan)
                XCTAssertEqual(card.displayZone, hit.zone)
                XCTAssertTrue(card.usesPartnerTime)
                XCTAssertEqual(card.today, now.addingTimeInterval(uk ? -61200 : -3600))
                XCTAssertEqual(plan.timeline.entries.last?.date, proof.expires)
                let frame = try XCTUnwrap(plan.frames.first)
                let entry = frame.resolve(in: store, renderedAt: now, viewer: viewer, fallback: .english).entry
                XCTAssertEqual(entry.header?.city, city)
                for medium in [false, true] {
                    let label = entry.spokenSummary(at: now, language: plan.language, includePrevious: medium)
                    XCTAssertTrue(label.contains(city))
                    XCTAssertTrue(label.contains("ORCHID_PROBE"))
                    XCTAssertFalse(label.contains("Viewer"))
                }
            }
            for blank in ["   ", ""] {
                settings.calendarDisplay[.partner, zone] = blank
                host.observe(.init(settings), at: now, viewer: viewer)
                let plan = store.read(at: now, viewer: viewer, fallback: .english)
                XCTAssertEqual(plan.timeline.entries.first?.header?.city, "上海")
                XCTAssertEqual(try agenda(plan).current?.start, now)
            }
        }
    }

    @MainActor
    func testPickerOffsetsAndLocalFallbackKeepOriginalLease() throws {
        try exercise("2026-12-31T18:30:00Z") { now, picker, settings, defaults, host, store, proof, _ in
            let viewer = try XCTUnwrap(TimeZone(identifier: "Europe/London"))
            let changed = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
            func read(_ zone: TimeZone) -> Plan { store.read(at: now, viewer: zone, fallback: .english) }
            XCTAssertFalse(try agenda(read(viewer)).usesPartnerTime)
            settings.calendarDisplay.isEnabled = true
            host.observe(.init(settings), at: now, viewer: viewer)
            XCTAssertNil(read(viewer).timeline.entries.first?.header?.city)
            XCTAssertEqual(try agenda(read(viewer)).displayZone, viewer)
            for (term, name, elapsed) in [("UTC+05:30", "Asia/Kolkata", 0), ("UTC+05:45", "Asia/Kathmandu", 900)] {
                let zone = try XCTUnwrap(picker.results(for: term, at: now).first?.zone)
                XCTAssertEqual(zone.identifier, name)
                settings.calendarDisplay.selectPartnerZone(zone)
                host.observe(.init(settings), at: now, viewer: viewer)
                XCTAssertEqual(try agenda(read(viewer)).today, now.addingTimeInterval(-Double(elapsed)))
                settings.calendarDisplay.isEnabled = false
                host.observe(.init(settings), at: now, viewer: viewer)
                host.observe(.init(settings), at: now, viewer: changed, systemZoneChanged: true)
                let local = read(changed)
                XCTAssertEqual(try agenda(local).displayZone, changed)
                XCTAssertNil(local.timeline.entries.first?.header?.city)
                XCTAssertFalse(SettingsStore(defaults: defaults).calendarDisplay.isEnabled)
                settings.calendarDisplay.isEnabled = true
                host.observe(.init(settings), at: now, viewer: changed)
                let restored = read(changed)
                XCTAssertEqual(try agenda(restored).displayZone, zone)
                XCTAssertEqual(try agenda(restored).remainingMinutes(at: now), 10)
                XCTAssertEqual(restored.timeline.entries.last?.date, proof.expires)
            }
            settings.calendarDisplay.selectPartnerZone(viewer)
            host.observe(.init(settings), at: proof.expires, viewer: viewer)
            XCTAssertNil(store.read(at: proof.expires, viewer: viewer, fallback: .english).publication)
            XCTAssertNil(read(viewer).publication)
        }
    }

    @MainActor
    func testPickerRegionsRetainAgendaInstantsAcrossFourDSTTransitions() throws {
        let cases = [
            ("2026-03-29T00:59:30Z", "Edinburgh", 0, 3600),
            ("2026-10-25T00:59:30Z", "Edinburgh", 3600, 0),
            ("2026-03-08T06:59:30Z", "America/New_York", -18000, -14400),
            ("2026-11-01T05:59:30Z", "America/New_York", -14400, -18000)
        ]
        for (instant, query, before, after) in cases {
            try exercise(instant) { now, picker, settings, _, host, store, proof, _ in
                let viewer = try XCTUnwrap(TimeZone(identifier: "Asia/Shanghai"))
                let zone = try XCTUnwrap(picker.results(for: query, at: now).first?.zone)
                settings.calendarDisplay.selectPartnerZone(zone)
                host.observe(.init(settings), at: now, viewer: viewer)
                let edge = now.addingTimeInterval(30)
                let first = try agenda(store.read(at: now, viewer: viewer, fallback: .english))
                XCTAssertEqual(first.displayZone.secondsFromGMT(for: now), before)
                XCTAssertEqual(first.nextChange, edge)
                let plan = store.read(at: edge, viewer: viewer, fallback: .english)
                let second = try agenda(plan)
                XCTAssertEqual(second.displayZone.secondsFromGMT(for: edge), after)
                XCTAssertEqual(second.current, first.current)
                XCTAssertEqual(second.current?.end, now.addingTimeInterval(600))
                XCTAssertEqual(second.remainingMinutes(at: edge), 10)
                XCTAssertEqual(plan.timeline.entries.last?.date, proof.expires)
            }
        }
    }

    @MainActor
    func testPickerSwitchCannotRepublishWithdrawnAgenda() throws {
        try exercise("2026-12-31T17:00:00Z") { now, picker, settings, _, host, store, proof, snapshot in
            let viewer = try XCTUnwrap(TimeZone(identifier: "Asia/Shanghai"))
            let plan = store.read(at: now, viewer: viewer, fallback: .english)
            let old = try XCTUnwrap(plan.frames.first)
            XCTAssertEqual(try agenda(plan).current?.title, "ORCHID_PROBE")
            let context = LiveAgenda.Context(settings)
            let late = try XCTUnwrap(host.begin(context))
            let active = try XCTUnwrap(host.begin(context))
            let later = now.addingTimeInterval(1)
            let revoked = AgendaCoverage(owner: "_other", recipient: "_me", share: "share",
                                         issued: later, busyOnly: false, digest: nil, withdrawn: true)
            settings.calendarDisplay.selectPartnerZone(try XCTUnwrap(picker.results(for: "Edinburgh", at: later).first?.zone))
            host.observe(.init(settings), at: later, viewer: viewer)
            XCTAssertTrue(host.receivedCoverage(revoked, id: active, at: later))
            settings.calendarDisplay.selectPartnerZone(viewer)
            settings.calendarDisplay[.partner, viewer] = "East Bay"
            host.observe(.init(settings), at: later, viewer: viewer)
            XCTAssertThrowsError(try host.publish(snapshot, marker: proof, share: "share", context: context,
                                                  id: late, now: later, viewer: viewer))
            let current = LiveAgenda.Context(settings)
            let retry = try XCTUnwrap(host.begin(current))
            XCTAssertThrowsError(try host.publish(snapshot, marker: proof, share: "share", context: current,
                                                  id: retry, now: later, viewer: viewer))
            XCTAssertNil(store.read(at: later, viewer: viewer, fallback: .english).publication)
            let entry = old.resolve(in: store, renderedAt: later, viewer: viewer, fallback: .english).entry
            XCTAssertNil(entry.header)
            for medium in [false, true] {
                let text = entry.spokenSummary(at: later, language: .english, includePrevious: medium)
                XCTAssertFalse(text.contains("ORCHID_PROBE"))
                XCTAssertFalse(text.contains("East Bay"))
            }
        }
    }
}
