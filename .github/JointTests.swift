// CI-only. No connection to an account, app group, real calendar or shared defaults.
import CloudKit

final class PickerAgendaIntegrationTests: XCTestCase {
    private typealias Plan = WidgetAgendaStore.Plan

    @MainActor
    private func exercise(_ instant: String, busyOnly: Bool = false, _ body: @MainActor (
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
        ], selected: settings.calendarDisplay.partnerZone, for: .partner)
        let picker = ZoneSearchIndex(zones: zones, language: .chinese, cities: cities)
        let item = EventMirror(ownerMemberID: "_other", mirrorKey: "one", sourceCalendarID: "work",
            sourceCalendarTitle: "Work", occurrenceStartDate: now, startDate: now,
            endDate: now.addingTimeInterval(600), isAllDay: false, timeZoneIdentifier: "Europe/London",
            title: "ORCHID_PROBE", location: nil, notes: nil, urlString: nil, calendarColorHex: "#3A86FF",
            visibilityRawValue: busyOnly ? EventVisibility.busyOnly.rawValue : EventVisibility.fullDetails.rawValue, deletedAt: nil, cloudKitRecordName: "one")
        let marker = AgendaCoverage(owner: "_other", recipient: "_me", share: "share", issued: now,
            busyOnly: busyOnly, digest: try AgendaCoverage.fingerprint([item], owner: "_other", since: now, busyOnly: busyOnly))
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

    // Run the sender policy, local CKRecord mapping and recipient policy without
    // a database. The caller supplies the clock and the active pairing.
    private func sent(_ device: String, at now: Date, mode: OwnZoneReportPolicy.Mode = .following,
                      previous: ZoneReport? = nil) throws -> ZoneReport {
        let input = OwnZoneReportPolicy.Input(device: device, mode: mode, relayConfirmed: true,
            lastSeenDevice: previous?.identifier, explicit: false, isPhoneInForeground: true,
            lastForegroundClaimAt: nil, now: now)
        let decision = OwnZoneReportPolicy.decide(input, cloud: previous)
        return try XCTUnwrap(OwnZoneReportPolicy.report(for: decision, cloud: previous, now: now))
    }

    @MainActor
    private func receive(_ report: ZoneReport?, in settings: SettingsStore, at now: Date,
                         from owner: String = "_other") throws {
        let profile = CloudKitMemberProfile(ownerMemberID: owner, displayName: "Lake", updatedAt: now)
        let record = MemberProfileRecordMapper.record(from: profile, zoneID: CKRecordZone.ID(zoneName: "Sample"))
        if let report { MemberProfileRecordMapper.applyZoneReport(report, to: record) }
        let remote = try MemberProfileRecordMapper.memberProfile(from: record)
        XCTAssertEqual(remote.zoneReport, report)
        if let incoming = MemberProfileDisplayPolicy.partnerZoneReport(
            from: [remote], partnerID: settings.partnerShareOwnerID
        ) {
            var display = settings.calendarDisplay
            if display.adoptPartnerReport(incoming, now: now) { settings.calendarDisplay = display }
        }
    }

    @MainActor
    private func refresh(_ settings: SettingsStore, _ host: LiveAgenda, _ store: WidgetAgendaStore,
                         at now: Date, viewer: TimeZone) -> Plan {
        host.observe(.init(settings), at: now, viewer: viewer)
        return store.read(at: now, viewer: viewer, fallback: .english)
    }

    @MainActor
    func testFollowingCrossesTheYearWithoutMovingTheEventOrReplacingLabels() throws {
        try exercise("2026-12-31T15:30:00Z") { now, picker, settings, defaults, host, store, proof, _ in
            let viewer = try XCTUnwrap(TimeZone(identifier: "Europe/London"))
            let china = try XCTUnwrap(picker.results(for: "北京", at: now).first?.zone)
            XCTAssertEqual(china.identifier, "Asia/Shanghai")
            settings.calendarDisplay.selectPartnerZone(china, now: now)
            XCTAssertEqual(settings.calendarDisplay[.partner, china], "")
            settings.calendarDisplay[.partner, china] = "北京"
            let first = try sent(china.identifier, at: now)
            try receive(first, in: settings, at: now)
            XCTAssertNil(settings.calendarDisplay.manualPartnerZone)
            let home = refresh(settings, host, store, at: now, viewer: viewer)
            XCTAssertEqual(try agenda(home).today, now.addingTimeInterval(-84600))
            XCTAssertEqual(home.timeline.entries.first?.header?.city, "北京")

            let later = now.addingTimeInterval(1)
            let away = try sent("Asia/Tokyo", at: later, previous: first)
            try receive(away, in: settings, at: later)
            let abroad = refresh(settings, host, store, at: later, viewer: viewer)
            let card = try agenda(abroad)
            XCTAssertEqual(card.today, now.addingTimeInterval(-1800))
            XCTAssertEqual(card.current, try agenda(home).current)
            XCTAssertEqual(card.remainingMinutes(at: later), 10)
            XCTAssertEqual(card.displayZone.identifier, "Asia/Tokyo")
            XCTAssertEqual(settings.calendarDisplayZones(viewer: viewer)?.partner, card.displayZone)
            XCTAssertEqual(abroad.timeline.entries.first?.header?.city,
                           settings.calendarDisplayZones(viewer: viewer)?.partnerCity)
            XCTAssertNotEqual(abroad.timeline.entries.first?.header?.city, "北京")
            let restored = SettingsStore(defaults: defaults)
            XCTAssertEqual(restored.calendarDisplay.partnerReport, away)
            let back = later.addingTimeInterval(1)
            try receive(sent(china.identifier, at: back, previous: away), in: restored, at: back)
            let returned = refresh(restored, host, store, at: back, viewer: viewer)
            XCTAssertEqual(returned.timeline.entries.first?.header?.city, "北京")
            XCTAssertEqual(returned.timeline.entries.last?.date, proof.expires)
            restored.calendarDisplay[.partner, china] = ""
            restored.appLanguage = .english
            let english = refresh(restored, host, store, at: back, viewer: viewer)
            XCTAssertEqual(english.timeline.entries.first?.header?.city, "Shanghai")
        }
    }

    @MainActor
    func testManualOverrideSurvivesAnIncomingReportUntilRestoreOrArrival() throws {
        try exercise("2026-12-31T17:00:00Z") { now, picker, settings, defaults, host, store, proof, _ in
            let viewer = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
            let choice = try XCTUnwrap(picker.results(for: "Edinburgh", at: now).first?.zone)
            let pending = try XCTUnwrap(host.begin(.init(settings)))
            try receive(sent("Asia/Shanghai", at: now), in: settings, at: now)
            settings.calendarDisplay.selectPartnerZone(choice, now: now)
            let later = now.addingTimeInterval(1)
            let incoming = try sent("Asia/Shanghai", at: later, mode: .pinned("Asia/Tokyo"))
            try receive(incoming, in: settings, at: later)
            let manual = refresh(settings, host, store, at: later, viewer: viewer)
            XCTAssertEqual(try agenda(manual).displayZone, choice)
            XCTAssertEqual(SettingsStore(defaults: defaults).calendarDisplay.partnerZoneStatus(now: later),
                           .overridden(reported: incoming.zone))
            XCTAssertTrue(host.receivedCoverage(proof, id: pending, at: later))
            settings.calendarDisplay.restorePartnerSync()
            let automatic = refresh(settings, host, store, at: later, viewer: viewer)
            XCTAssertEqual(try agenda(automatic).displayZone.identifier, "Asia/Tokyo")
            settings.calendarDisplay.selectPartnerZone(choice, now: later)
            let next = later.addingTimeInterval(1)
            try receive(sent(choice.identifier, at: next, previous: incoming), in: settings, at: next)
            XCTAssertNil(settings.calendarDisplay.manualPartnerZone)
            XCTAssertEqual(settings.calendarDisplay.partnerZoneStatus(now: next), .synced(reportedAt: next))
            let arrived = refresh(settings, host, store, at: next, viewer: viewer)
            XCTAssertEqual(try agenda(arrived).displayZone, choice)
            XCTAssertEqual(arrived.timeline.entries.last?.date, proof.expires)
        }
    }

    @MainActor
    func testSevenDayBoundaryRetainsTheLastRegionWithoutRenewingAgendaAccess() throws {
        try exercise("2026-12-31T17:00:00Z") { now, _, settings, _, host, store, proof, _ in
            let viewer = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
            let old = try sent("Europe/London", at: now.addingTimeInterval(-604800))
            let london = try XCTUnwrap(old.zone)
            try receive(old, in: settings, at: now)
            XCTAssertEqual(settings.calendarDisplay.partnerZoneStatus(now: now), .synced(reportedAt: old.reportedAt))
            let live = refresh(settings, host, store, at: now, viewer: viewer)
            XCTAssertEqual(try agenda(live).displayZone, london)
            let later = now.addingTimeInterval(1)
            XCTAssertEqual(settings.calendarDisplay.partnerZoneStatus(now: later), .notSynced(.expired(london)))
            let expired = refresh(settings, host, store, at: later, viewer: viewer)
            XCTAssertEqual(try agenda(expired).displayZone, london)
            let fallback = try XCTUnwrap(TimeZone(identifier: "Asia/Shanghai"))
            settings.calendarDisplay.selectPartnerZone(fallback, now: later)
            let manual = refresh(settings, host, store, at: later, viewer: viewer)
            XCTAssertEqual(try agenda(manual).displayZone, fallback)
            let fresh = try sent(london.identifier, at: later, previous: old)
            try receive(fresh, in: settings, at: later)
            let updated = refresh(settings, host, store, at: later, viewer: viewer)
            XCTAssertEqual(try agenda(updated).displayZone, london)
            XCTAssertEqual(updated.timeline.entries.last?.date, proof.expires)
            try receive(sent("Asia/Tokyo", at: proof.expires, previous: fresh), in: settings, at: proof.expires)
            let atExpiry = refresh(settings, host, store, at: proof.expires, viewer: viewer)
            XCTAssertEqual(settings.calendarDisplay.partnerZone?.identifier, "Asia/Tokyo")
            XCTAssertNil(atExpiry.publication)
        }
    }

    @MainActor
    func testStoppedReportingDoesNotRevokeBusyEventsAndReportsCannotRestoreWithdrawnOnes() throws {
        try exercise("2026-12-31T17:00:00Z", busyOnly: true) { now, _, settings, _, host, store, proof, snapshot in
            let viewer = try XCTUnwrap(TimeZone(identifier: "Europe/London"))
            let id = try XCTUnwrap(host.begin(.init(settings)))
            let prior = try sent("Asia/Shanghai", at: now)
            try receive(prior, in: settings, at: now)
            let later = now.addingTimeInterval(1)
            let stopped = try sent("Asia/Tokyo", at: later, mode: .off, previous: prior)
            try receive(stopped, in: settings, at: later)
            let last = try XCTUnwrap(prior.zone)
            XCTAssertEqual(settings.calendarDisplay.partnerZoneStatus(now: later), .notSynced(.stopped(last)))
            let plan = refresh(settings, host, store, at: later, viewer: viewer)
            let card = try agenda(plan)
            XCTAssertEqual(card.displayZone, last)
            XCTAssertEqual(card.current?.start, now)
            XCTAssertNil(card.current?.title)
            XCTAssertEqual(plan.timeline.entries.last?.date, proof.expires)
            let frame = try XCTUnwrap(plan.frames.first)
            let entry = frame.resolve(in: store, renderedAt: later, viewer: viewer, fallback: .english).entry
            for medium in [false, true] {
                let label = entry.spokenSummary(at: later, language: plan.language, includePrevious: medium)
                XCTAssertFalse(label.contains("ORCHID_PROBE"))
                XCTAssertTrue(label.contains("上海"))
            }
            let veto = AgendaCoverage(owner: "_other", recipient: "_me", share: "share", issued: later,
                                      busyOnly: false, digest: nil, withdrawn: true)
            XCTAssertTrue(host.receivedCoverage(veto, id: id, at: later))
            let next = later.addingTimeInterval(1)
            try receive(sent("Asia/Tokyo", at: next, previous: stopped), in: settings, at: next)
            XCTAssertEqual(settings.calendarDisplay.partnerZone?.identifier, "Asia/Tokyo")
            let hidden = refresh(settings, host, store, at: next, viewer: viewer)
            XCTAssertNil(hidden.publication)
            XCTAssertThrowsError(try host.publish(snapshot, marker: proof, share: "share",
                                                   context: .init(settings), id: id, now: next, viewer: viewer))
            XCTAssertNil(frame.resolve(in: store, renderedAt: next, viewer: viewer, fallback: .english).entry.header)
        }
    }

    @MainActor
    func testRePairRejectsOldProfilesNamesFramesAndPendingAgenda() throws {
        try exercise("2026-12-31T17:00:00Z") { now, _, settings, defaults, host, store, proof, snapshot in
            let viewer = try XCTUnwrap(TimeZone(identifier: "Europe/London"))
            let zone = try XCTUnwrap(TimeZone(identifier: "Asia/Shanghai"))
            let report = try sent(zone.identifier, at: now)
            let original = LiveAgenda.Context(settings)
            let pending = try XCTUnwrap(host.begin(original))
            try receive(report, in: settings, at: now)
            settings.calendarDisplay[.viewer, zone] = "Mine"
            settings.calendarDisplay[.partner, zone] = "First"
            let plan = refresh(settings, host, store, at: now, viewer: viewer)
            XCTAssertEqual(plan.timeline.entries.first?.header?.city, "First")
            let old = try XCTUnwrap(plan.frames.first)
            settings.partnerShareOwnerID = "_next"
            settings.outgoingShareParticipantIDs = ["_next"]
            let later = now.addingTimeInterval(1)
            try receive(report, in: settings, at: later)
            let blank = refresh(settings, host, store, at: later, viewer: viewer)
            XCTAssertNil(settings.calendarDisplay.partnerReport)
            XCTAssertNil(blank.publication)
            XCTAssertFalse(host.receivedCoverage(proof, id: pending, at: later))
            XCTAssertThrowsError(try host.publish(snapshot, marker: proof, share: "share", context: original,
                                                   id: pending, now: later, viewer: viewer))
            try receive(report, in: settings, at: later, from: "_next")
            let next = refresh(settings, host, store, at: later, viewer: viewer)
            let restored = SettingsStore(defaults: defaults)
            XCTAssertEqual(restored.calendarDisplay.partnerZone, zone)
            XCTAssertEqual(restored.calendarDisplay[.viewer, zone], "Mine")
            XCTAssertEqual(restored.calendarDisplay[.partner, zone], "")
            XCTAssertEqual(restored.calendarDisplayZones(viewer: viewer)?.partnerCity, "上海")
            XCTAssertNil(next.publication)
            XCTAssertNil(old.resolve(in: store, renderedAt: later, viewer: viewer, fallback: .english).entry.header)
        }
    }

    @MainActor
    func testLegacyOptOutSurvivesProfileSyncAndMyOwnPinNeverMovesMyLocalClock() throws {
        try exercise("2026-12-31T17:00:00Z") { now, _, settings, defaults, host, store, proof, _ in
            let viewer = try XCTUnwrap(TimeZone(identifier: "Europe/London"))
            XCTAssertTrue(settings.calendarDisplay.isEnabled)
            XCTAssertEqual(settings.ownZoneMode, .off)
            let legacy = #"{"isEnabled":false,"partnerIdentifier":"Asia/Shanghai","viewerCities":{},"partnerCities":{"Asia/Shanghai":"East"}}"#
            defaults.set(Data(legacy.utf8), forKey: "calendarDisplay")
            let old = SettingsStore(defaults: defaults)
            try receive(nil, in: old, at: now)
            XCTAssertEqual(old.calendarDisplay.manualPartnerZone?.identifier, "Asia/Shanghai")
            old.setOwnZoneMode(.pinned("America/New_York"), at: now)
            let report = try sent("Asia/Tokyo", at: now)
            try receive(report, in: old, at: now)
            XCTAssertFalse(old.calendarDisplay.isEnabled)
            XCTAssertNil(old.calendarDisplayZones(viewer: viewer))
            let local = refresh(old, host, store, at: now, viewer: viewer)
            XCTAssertFalse(try agenda(local).usesPartnerTime)
            XCTAssertEqual(try agenda(local).displayZone, viewer)
            let restored = SettingsStore(defaults: defaults)
            XCTAssertFalse(restored.calendarDisplay.isEnabled)
            XCTAssertEqual(restored.ownZoneMode, .pinned("America/New_York"))
            restored.calendarDisplay.isEnabled = true
            XCTAssertEqual(restored.calendarDisplayZones(viewer: viewer)?.viewer, viewer)
            let abroad = refresh(restored, host, store, at: now, viewer: viewer)
            XCTAssertEqual(try agenda(abroad).displayZone.identifier, "Asia/Tokyo")
            XCTAssertEqual(abroad.timeline.entries.last?.date, proof.expires)
            let zone = try XCTUnwrap(TimeZone(identifier: "Asia/Shanghai"))
            XCTAssertEqual(restored.calendarDisplay[.partner, zone], "East")
        }
    }
}
