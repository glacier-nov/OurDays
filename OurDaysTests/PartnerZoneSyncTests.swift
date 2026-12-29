import XCTest

private let hour: TimeInterval = 3_600
private let day: TimeInterval = 24 * hour

/// What the partner's reports, my own choice and time do to the zone shown for them
/// (calendar-ux-fixes decision 0008).
final class PartnerZoneStateTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let newYork = TimeZone(identifier: "America/New_York")!
    private let london = TimeZone(identifier: "Europe/London")!
    private let shanghai = TimeZone(identifier: "Asia/Shanghai")!

    private func report(_ zone: TimeZone, age: TimeInterval = 0) -> ZoneReport {
        ZoneReport(identifier: zone.identifier, reportedAt: now.addingTimeInterval(-age))
    }

    private func overriding(_ zone: TimeZone, reported: ZoneReport) -> CalendarDisplayPreferences {
        var preferences = CalendarDisplayPreferences()
        preferences.adoptPartnerReport(reported, now: reported.reportedAt)
        preferences.selectPartnerZone(zone, now: reported.reportedAt)
        return preferences
    }

    func testSettingsSavedBeforeZoneSyncDecodeUnchanged() throws {
        // As PR #101 saved them.
        let json = """
        {"isEnabled":true,"partnerIdentifier":"America/New_York",\
        "viewerCities":{"Europe/London":"Edinburgh"},"partnerCities":{"America/New_York":"Boston"}}
        """
        let restored = try JSONDecoder().decode(CalendarDisplayPreferences.self, from: Data(json.utf8))
        XCTAssertTrue(restored.isEnabled)
        XCTAssertEqual(restored.partnerZone, newYork)
        XCTAssertEqual(restored[.viewer, london], "Edinburgh")
        XCTAssertEqual(restored[.partner, newYork], "Boston")
        XCTAssertEqual(restored.partnerZoneStatus(now: now), .notSynced(.neverReported))

        // Nothing chosen yet: the key is simply absent.
        let empty = #"{"isEnabled":false,"viewerCities":{},"partnerCities":{}}"#
        XCTAssertNil(try JSONDecoder().decode(CalendarDisplayPreferences.self, from: Data(empty.utf8)).partnerZone)
    }

    func testReportAndOverrideSurviveARelaunch() throws {
        let saved = overriding(london, reported: report(newYork))
        let restored = try JSONDecoder().decode(CalendarDisplayPreferences.self, from: JSONEncoder().encode(saved))
        XCTAssertEqual(restored.partnerZone, london)
        XCTAssertEqual(restored.partnerReport, report(newYork))
        XCTAssertEqual(restored.partnerZoneStatus(now: now), .overridden(reported: newYork))
    }

    func testAStoppedReportShowsAtOnceAndEndsWithTheNextOne() throws {
        let stopped = ZoneReport.stopped(newYork.identifier)
        XCTAssertFalse(stopped.isFresh(now: now))
        XCTAssertFalse(report(newYork).isStopped)
        XCTAssertEqual(try JSONDecoder().decode(ZoneReport.self, from: JSONEncoder().encode(stopped)), stopped)

        var preferences = CalendarDisplayPreferences()
        preferences.adoptPartnerReport(report(newYork), now: now)
        XCTAssertTrue(preferences.adoptPartnerReport(stopped, now: now))
        XCTAssertEqual(preferences.partnerZoneStatus(now: now), .notSynced(.stopped(newYork)))
        XCTAssertEqual(preferences.partnerZone, newYork)

        // My choice is only a fallback now.
        preferences.selectPartnerZone(london, now: now)
        XCTAssertFalse(preferences.adoptPartnerReport(stopped, now: now))
        XCTAssertEqual(preferences.partnerZoneStatus(now: now), .notSynced(.stopped(newYork)))
        XCTAssertEqual(preferences.partnerZone, london)
        preferences.adoptPartnerReport(report(shanghai, age: -hour), now: now + hour)
        XCTAssertEqual(preferences.partnerZone, shanghai)
        XCTAssertEqual(preferences.partnerZoneStatus(now: now + hour), .synced(reportedAt: now + hour))

        // An override made while they still shared stays one.
        var overridden = overriding(london, reported: report(newYork))
        overridden.adoptPartnerReport(stopped, now: now)
        XCTAssertEqual(overridden.partnerZoneStatus(now: now), .overridden(reported: nil, partnerStopped: true))
        XCTAssertEqual(overridden.partnerZone, london)
        overridden.restorePartnerSync()
        XCTAssertEqual(overridden.partnerZoneStatus(now: now), .notSynced(.stopped(newYork)))
    }

    func testHowEachStatusRemindsThePartner() {
        let rows: [(PartnerZoneStatus, PartnerZoneStatus.Reminder?)] = [
            (.synced(reportedAt: now), nil), (.overridden(reported: newYork), nil),
            (.notSynced(.neverReported), .shareSheet),
            (.notSynced(.expired(newYork)), .push), (.notSynced(.stopped(newYork)), .push)
        ]
        for (status, reminder) in rows {
            XCTAssertEqual(status.reminder(mutualSharing: true), reminder)
            XCTAssertNil(status.reminder(mutualSharing: false), "they have no switch to turn on yet")
        }
    }

    func testEveryStatusAndTheZoneShownWithIt() {
        let fresh = report(newYork)
        var synced = CalendarDisplayPreferences()
        synced.adoptPartnerReport(fresh, now: now)
        var fallback = CalendarDisplayPreferences()
        fallback.selectPartnerZone(london, now: now)
        var fallbackOverExpired = synced
        fallbackOverExpired.selectPartnerZone(london, now: now + 8 * day)

        let rows: [(String, CalendarDisplayPreferences, Date, PartnerZoneStatus, TimeZone?)] = [
            ("overriding a fresh report", overriding(london, reported: fresh), now, .overridden(reported: newYork), london),
            ("overriding an expired report", overriding(london, reported: fresh), now + 8 * day, .overridden(reported: nil), london),
            ("following a fresh report", synced, now, .synced(reportedAt: now), newYork),
            ("following an expired report", synced, now + 8 * day, .notSynced(.expired(newYork)), newYork),
            ("own choice over an expired report", fallbackOverExpired, now + 8 * day, .notSynced(.expired(newYork)), london),
            ("own choice, never reported", fallback, now, .notSynced(.neverReported), london),
            ("nothing at all", CalendarDisplayPreferences(), now, .notSynced(.neverReported), nil)
        ]
        for (name, preferences, date, status, zone) in rows {
            XCTAssertEqual(preferences.partnerZoneStatus(now: date), status, name)
            XCTAssertEqual(preferences.partnerZone, zone, name)
        }
    }

    func testAReportIsFreshThroughExactlySevenDaysAndWhenDatedInTheFuture() {
        var preferences = CalendarDisplayPreferences()
        preferences.adoptPartnerReport(report(newYork), now: now)
        XCTAssertEqual(preferences.partnerZoneStatus(now: now + 7 * day), .synced(reportedAt: now))
        XCTAssertEqual(preferences.partnerZoneStatus(now: now + 7 * day + 1), .notSynced(.expired(newYork)))
        XCTAssertEqual(preferences.partnerZoneStatus(now: now - 30 * day), .synced(reportedAt: now))
    }

    func testAClockSetBackCannotLeaveMyChoiceWithoutAWayOut() {
        // My fallback over an expired report, then this device's clock goes back.
        var preferences = CalendarDisplayPreferences()
        preferences.adoptPartnerReport(report(newYork), now: now)
        preferences.selectPartnerZone(london, now: now + 8 * day)
        XCTAssertEqual(preferences.partnerZoneStatus(now: now), .overridden(reported: newYork))
        preferences.restorePartnerSync()
        XCTAssertEqual(preferences.partnerZoneStatus(now: now), .synced(reportedAt: now))
    }

    func testChoosingAZoneWhileTheReportIsFresh() {
        var preferences = CalendarDisplayPreferences()
        preferences.adoptPartnerReport(report(newYork), now: now)
        preferences.selectPartnerZone(newYork, now: now)
        XCTAssertTrue(preferences.isEnabled)
        XCTAssertNil(preferences.manualPartnerZone)
        XCTAssertEqual(preferences.partnerZoneStatus(now: now), .synced(reportedAt: now))

        preferences.selectPartnerZone(london, now: now)
        XCTAssertEqual(preferences.partnerZoneStatus(now: now), .overridden(reported: newYork))
        preferences.selectPartnerZone(newYork, now: now)
        XCTAssertEqual(preferences.partnerZoneStatus(now: now), .synced(reportedAt: now))
        XCTAssertNil(preferences.manualPartnerZone)
    }

    func testChoosingAZoneWithoutAFreshReportIsOnlyAFallback() {
        var preferences = CalendarDisplayPreferences()
        preferences.adoptPartnerReport(report(newYork), now: now)
        let later = now + 8 * day
        preferences.selectPartnerZone(london, now: later)
        XCTAssertEqual(preferences.partnerZoneStatus(now: later), .notSynced(.expired(newYork)))
        XCTAssertEqual(preferences.manualPartnerZone, london)
        preferences.selectPartnerZone(newYork, now: later)
        XCTAssertNil(preferences.manualPartnerZone)
        XCTAssertEqual(preferences.partnerZone, newYork)

        // An override that outlived the report becomes a fallback once chosen again.
        var overridden = overriding(london, reported: report(newYork))
        overridden.selectPartnerZone(shanghai, now: later)
        XCTAssertEqual(overridden.partnerZoneStatus(now: later), .notSynced(.expired(newYork)))
    }

    func testAFreshReportReplacesTheFallbackEvenWhenOnlyItsTimeChanged() {
        var preferences = CalendarDisplayPreferences()
        preferences.adoptPartnerReport(report(newYork), now: now)
        let later = now + 8 * day
        preferences.selectPartnerZone(london, now: later)
        let refreshed = ZoneReport(identifier: newYork.identifier, reportedAt: later)
        XCTAssertTrue(preferences.adoptPartnerReport(refreshed, now: later))
        XCTAssertNil(preferences.manualPartnerZone)
        XCTAssertEqual(preferences.partnerZoneStatus(now: later), .synced(reportedAt: later))
        XCTAssertFalse(preferences.adoptPartnerReport(refreshed, now: later))
    }

    func testAFirstReportThatIsAlreadyExpiredKeepsTheFallback() {
        var preferences = CalendarDisplayPreferences()
        preferences.selectPartnerZone(london, now: now)
        XCTAssertTrue(preferences.adoptPartnerReport(report(newYork, age: 10 * day), now: now))
        XCTAssertEqual(preferences.partnerZone, london)
        XCTAssertEqual(preferences.partnerZoneStatus(now: now), .notSynced(.expired(newYork)))

        preferences.adoptPartnerReport(report(newYork), now: now)
        XCTAssertEqual(preferences.partnerZone, newYork)
        XCTAssertEqual(preferences.partnerZoneStatus(now: now), .synced(reportedAt: now))
    }

    func testAnOverrideEndsOnlyWhenThePartnerReallyGetsThere() {
        var preferences = overriding(london, reported: report(newYork, age: hour))
        preferences.adoptPartnerReport(report(shanghai), now: now)
        XCTAssertEqual(preferences.partnerZone, london)
        XCTAssertEqual(preferences.partnerZoneStatus(now: now), .overridden(reported: shanghai))

        let arrived = ZoneReport(identifier: london.identifier, reportedAt: now + hour)
        preferences.adoptPartnerReport(arrived, now: now + hour)
        XCTAssertNil(preferences.manualPartnerZone)
        XCTAssertEqual(preferences.partnerZoneStatus(now: now + hour), .synced(reportedAt: now + hour))
    }

    func testAZoneThisSystemDoesNotKnowChangesNeitherChoiceNorOverride() {
        let unknown = ZoneReport(identifier: "Mars/Olympus_Mons", reportedAt: now)
        var fallback = CalendarDisplayPreferences()
        fallback.selectPartnerZone(london, now: now)
        XCTAssertTrue(fallback.adoptPartnerReport(unknown, now: now))
        XCTAssertEqual(fallback.partnerZone, london)
        XCTAssertEqual(fallback.partnerZoneStatus(now: now), .notSynced(.neverReported))

        var overridden = overriding(london, reported: report(newYork, age: hour))
        overridden.adoptPartnerReport(unknown, now: now)
        XCTAssertEqual(overridden.partnerZone, london)
        XCTAssertEqual(overridden.partnerZoneStatus(now: now), .overridden(reported: nil))
    }

    func testTheDefaultDisplayWaitsForTheReport() {
        var preferences = CalendarDisplayPreferences()
        XCTAssertNil(preferences.zones(viewer: london, locale: AppLanguage.english.locale))
        preferences.adoptPartnerReport(report(newYork), now: now)
        XCTAssertEqual(preferences.zones(viewer: london, locale: AppLanguage.english.locale)?.partner, newYork)
    }

    func testRestoringAndUnpairingForgetWhatTheyShould() {
        var restored = overriding(london, reported: report(newYork))
        restored.restorePartnerSync()
        XCTAssertNil(restored.manualPartnerZone)
        XCTAssertEqual(restored.partnerZoneStatus(now: now), .synced(reportedAt: now))

        var cleared = overriding(london, reported: report(newYork))
        cleared.clearPartner()
        XCTAssertTrue(cleared.isEnabled)
        XCTAssertNil(cleared.partnerZone)
        XCTAssertNil(cleared.partnerReport)
        XCTAssertEqual(cleared.partnerZoneStatus(now: now), .notSynced(.neverReported))
        // Nothing of the override is left for the next partner's first report.
        cleared.adoptPartnerReport(report(shanghai), now: now)
        XCTAssertEqual(cleared.partnerZoneStatus(now: now), .synced(reportedAt: now))
    }

    func testEachPickerKeepsTheSpellingItsOwnMemberUses() throws {
        let ids = ["Asia/Kathmandu", "Asia/Katmandu"]
        let current = try XCTUnwrap(TimeZone(identifier: ids[0]))
        let legacy = try XCTUnwrap(TimeZone(identifier: ids[1]))
        var preferences = CalendarDisplayPreferences()
        XCTAssertEqual(preferences.selectableZones(ids, selected: legacy, for: .viewer), [legacy])
        XCTAssertEqual(preferences.selectableZones(ids, selected: current, for: .viewer), [current])
        preferences[.viewer, legacy] = "Patan"
        XCTAssertEqual(preferences.selectableZones(ids, selected: nil, for: .viewer), [legacy])
        XCTAssertEqual(preferences.selectableZones(ids, selected: nil, for: .partner), [current])
    }
}

/// When this device writes the zone my partner sees.
final class OwnZoneReportPolicyTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let home = "Asia/Shanghai"
    private let away = "America/New_York"
    private let pin = "Europe/London"

    private func input(
        device: String = "Asia/Shanghai",
        mode: OwnZoneReportPolicy.Mode? = .following,
        relayConfirmed: Bool = true,
        lastSeenDevice: String? = "Asia/Shanghai",
        explicit: Bool = false,
        isPhoneInForeground: Bool = false,
        lastForegroundClaimAt: Date? = nil,
        now: Date? = nil
    ) -> OwnZoneReportPolicy.Input {
        OwnZoneReportPolicy.Input(
            device: device, mode: mode, relayConfirmed: relayConfirmed,
            lastSeenDevice: lastSeenDevice, explicit: explicit, isPhoneInForeground: isPhoneInForeground,
            lastForegroundClaimAt: lastForegroundClaimAt, now: now ?? self.now
        )
    }

    private func cloud(_ identifier: String, age: TimeInterval = 0) -> ZoneReport {
        ZoneReport(identifier: identifier, reportedAt: now.addingTimeInterval(-age))
    }

    func testEveryRuleInOrder() {
        let rows: [(String, OwnZoneReportPolicy.Input, ZoneReport?, OwnZoneReportPolicy.Decision)] = [
            ("N nothing applies, nothing in the cloud", input(mode: nil, explicit: true, isPhoneInForeground: true), nil, .keep),
            ("N nothing applies, nothing in the cloud, relay failed", input(mode: nil, relayConfirmed: false), nil, .keep),
            ("N nothing applies, a report", input(mode: nil), cloud(home), .clear),
            ("N nothing applies, an old report", input(mode: nil), cloud(away, age: 30 * day), .clear),
            ("N nothing applies, marked as off", input(mode: nil), .stopped(home), .clear),
            ("N nothing applies, relay failed", input(mode: nil, relayConfirmed: false), cloud(home), .deferred),
            ("N nothing applies, marked as off, relay failed", input(mode: nil, relayConfirmed: false), .stopped(home), .deferred),
            ("0a off, nothing in the cloud", input(mode: .off, explicit: true, isPhoneInForeground: true), nil, .keep),
            ("0b off, marked already", input(mode: .off, isPhoneInForeground: true), .stopped(away), .keep),
            ("0b off, marked already, relay failed", input(mode: .off, relayConfirmed: false), .stopped(away), .keep),
            ("0c off, still shared", input(mode: .off, lastSeenDevice: away), cloud(away), .stop),
            ("0c off, old report", input(mode: .off), cloud(away, age: 30 * day), .stop),
            ("0d off, relay failed", input(mode: .off, relayConfirmed: false), cloud(away, age: day), .deferred),
            ("stopped, then pinned to the same", input(mode: .pinned(pin)), .stopped(pin), .refresh),
            ("stopped, then pinned elsewhere", input(mode: .pinned(pin)), .stopped(home), .write(pin, .pinned)),
            ("stopped, then following from the same zone", input(), .stopped(home), .refresh),
            ("stopped, then following from elsewhere", input(explicit: true), .stopped(away), .write(home, .resumedFollowing)),
            ("stopped, only 6d applies", input(), .stopped(away), .write(home, .takeover)),
            ("stopped, 3 comes first", input(relayConfirmed: false, explicit: true), .stopped(home), .deferred),
            ("1 pinned, nothing in the cloud", input(mode: .pinned(pin)), nil, .write(pin, .pinned)),
            ("1 pinned, cloud differs", input(mode: .pinned(pin)), cloud(home), .write(pin, .pinned)),
            ("1r pinned, relay failed", input(mode: .pinned(pin), relayConfirmed: false), cloud(home), .deferred),
            ("1r pinned, relay failed, nothing in the cloud", input(mode: .pinned(pin), relayConfirmed: false), nil, .deferred),
            ("1r pinned, relay failed, a day old", input(mode: .pinned(pin), relayConfirmed: false), cloud(pin, age: day), .deferred),
            ("1r pinned, relay failed, stopped", input(mode: .pinned(pin), relayConfirmed: false), .stopped(pin), .deferred),
            ("2 pinned, confirmed lately", input(mode: .pinned(pin)), cloud(pin, age: day - 1), .keep),
            ("2 pinned, a day old", input(mode: .pinned(pin)), cloud(pin, age: day), .refresh),
            ("3 following, relay failed", input(relayConfirmed: false), nil, .deferred),
            ("3 before 6a", input(relayConfirmed: false, explicit: true), cloud(away), .deferred),
            ("4 following, nothing in the cloud", input(lastSeenDevice: nil), nil, .write(home, .firstReport)),
            ("5 same zone, confirmed lately", input(), cloud(home, age: day - 1), .keep),
            ("5 same zone, a day old", input(), cloud(home, age: day), .refresh),
            ("5 same zone, dated far ahead", input(), cloud(home, age: -day), .refresh),
            ("5 same zone, slightly ahead", input(), cloud(home, age: -hour), .keep),
            ("6a following again", input(explicit: true), cloud(pin), .write(home, .resumedFollowing)),
            ("6b this device moved", input(lastSeenDevice: away), cloud(away), .write(home, .deviceMoved)),
            ("6c new phone in hand", input(lastSeenDevice: nil, isPhoneInForeground: true), cloud(away),
             .write(home, .foregroundClaim)),
            ("6d nobody confirms it any more", input(), cloud(away, age: 7 * day), .write(home, .takeover)),
            ("6d a date ahead is not old", input(), cloud(away, age: -30 * day), .keep),
            ("6e the Mac at home", input(), cloud(away, age: 6 * day), .keep),
            ("6e a new device not in hand", input(lastSeenDevice: nil), cloud(away), .keep)
        ]
        for (name, input, cloud, expected) in rows {
            XCTAssertEqual(OwnZoneReportPolicy.decide(input, cloud: cloud), expected, name)
        }
    }

    func testTheReaderIsThePartnerAloneOnMyShare() {
        let rows: [(String, String?, [String], String?)] = [
            ("no partner", nil, ["_a"], nil),
            ("blank partner", " ", [" "], nil),
            ("nobody on my share", "_a", [], nil),
            ("just the partner", "_a", ["_a"], "_a"),
            ("the partner and someone else", "_a", ["_a", "_b"], nil),
            ("only someone else", "_a", ["_b"], nil),
            ("known only by email", "_a", ["a@example.com"], nil),
            ("spaces around the IDs", " _a ", ["_a\n"], "_a"),
            ("the partner twice", "_a", ["_a", " _a"], "_a")
        ]
        for (name, partner, participants, reader) in rows {
            XCTAssertEqual(OwnZoneReportPolicy.reader(partnerID: partner, acceptedParticipantIDs: participants), reader, name)
        }
    }

    func testMySettingAppliesOnlyToThePersonItWasMadeFor() {
        func effective(_ grantedTo: String?, _ reader: String?) -> OwnZoneReportPolicy.Mode? {
            OwnZoneReportPolicy.effectiveMode(stored: .pinned(pin), grantedTo: grantedTo, reader: reader)
        }
        XCTAssertEqual(effective("_a", "_a"), .pinned(pin))
        XCTAssertNil(effective("_a", "_b"))
        XCTAssertNil(effective("_a", nil))
        XCTAssertNil(effective(nil, "_a"))
        XCTAssertNil(effective(nil, nil))
    }

    func testAFormerPartnerFoundAgainAfterStoppingInApplesPanelGetsNothing() {
        // Their share is still accepted here, so they are the partner again, but nobody is
        // on my new share yet and a new person may join it next.
        let reader = OwnZoneReportPolicy.reader(partnerID: "_a", acceptedParticipantIDs: [])
        let mode = OwnZoneReportPolicy.effectiveMode(stored: .following, grantedTo: "_a", reader: reader)
        XCTAssertNil(mode)
        let judged = input(mode: mode, lastSeenDevice: away, explicit: true, isPhoneInForeground: true)
        XCTAssertEqual(OwnZoneReportPolicy.decide(judged, cloud: cloud(home)), .clear)
        XCTAssertEqual(OwnZoneReportPolicy.decide(judged, cloud: nil), .keep)
    }

    func testClearingForgetsWhatWasSeenButNotAChangeMadeMeanwhile() {
        let cleared = OwnZoneReportOutcome.settled(cloudAfter: nil, decision: .clear)
        XCTAssertNil(settle(cleared).reportedIdentifier)
        XCTAssertFalse(settle(cleared).reportRequested)
        let changed = settle(cleared, inputsStillCurrent: false)
        XCTAssertNil(changed.reportedIdentifier)
        XCTAssertTrue(changed.reportRequested)
    }

    func testForegroundClaimIsLimitedToOnceADayInEitherDirection() {
        func decide(claimed: TimeInterval) -> OwnZoneReportPolicy.Decision {
            OwnZoneReportPolicy.decide(
                input(isPhoneInForeground: true, lastForegroundClaimAt: now - claimed), cloud: cloud(away)
            )
        }
        XCTAssertEqual(decide(claimed: day - 1), .keep)
        XCTAssertEqual(decide(claimed: day), .write(home, .foregroundClaim))
        // A claim stamped by a clock that ran ahead doesn't lock the phone out.
        XCTAssertEqual(decide(claimed: -2 * day), .write(home, .foregroundClaim))
        XCTAssertEqual(decide(claimed: -hour), .keep)
    }

    func testTheReportEachDecisionWrites() {
        let held = cloud(home, age: 2 * day)
        XCTAssertEqual(OwnZoneReportPolicy.report(for: .write(pin, .pinned), cloud: held, now: now),
                       ZoneReport(identifier: pin, reportedAt: now))
        XCTAssertEqual(OwnZoneReportPolicy.report(for: .refresh, cloud: held, now: now),
                       ZoneReport(identifier: home, reportedAt: now))
        XCTAssertEqual(OwnZoneReportPolicy.report(for: .stop, cloud: held, now: now), .stopped(home))
        XCTAssertNil(OwnZoneReportPolicy.report(for: .clear, cloud: held, now: now))
        XCTAssertNil(OwnZoneReportPolicy.report(for: .keep, cloud: held, now: now))
        XCTAssertNil(OwnZoneReportPolicy.report(for: .deferred, cloud: held, now: now))
    }

    // MARK: Settling

    private let before = OwnZoneReportPolicy.LocalState(
        lastSeenDevice: "America/New_York", reportRequested: true,
        foregroundClaimAt: nil, reportedIdentifier: "America/New_York"
    )

    private func settle(
        _ outcome: OwnZoneReportOutcome,
        inputsStillCurrent: Bool = true
    ) -> OwnZoneReportPolicy.LocalState {
        OwnZoneReportPolicy.settle(local: before, input: input(), outcome: outcome, inputsStillCurrent: inputsStillCurrent)
    }

    func testAnUndecidedOrUnsavedReportChangesNothing() {
        XCTAssertEqual(settle(.deferred), before)
        XCTAssertEqual(settle(.notEvaluated), before)
    }

    func testASettledReportMovesTheBaselineToTheDeviceZoneThatWasJudged() {
        for decision: OwnZoneReportPolicy.Decision in [.keep, .refresh, .write(home, .deviceMoved)] {
            let after = settle(.settled(cloudAfter: cloud(home), decision: decision))
            XCTAssertEqual(after.lastSeenDevice, home)
            XCTAssertFalse(after.reportRequested)
            XCTAssertNil(after.foregroundClaimAt)
            XCTAssertEqual(after.reportedIdentifier, home)
        }
        let claimed = settle(.settled(cloudAfter: cloud(home), decision: .write(home, .foregroundClaim)))
        XCTAssertEqual(claimed.foregroundClaimAt, now)
    }

    func testAChangeMadeDuringTheSaveIsNotSettledAway() {
        let after = settle(
            .settled(cloudAfter: cloud(home), decision: .write(home, .foregroundClaim)), inputsStillCurrent: false
        )
        XCTAssertEqual(after.lastSeenDevice, before.lastSeenDevice)
        XCTAssertTrue(after.reportRequested)
        XCTAssertNil(after.foregroundClaimAt)
        XCTAssertEqual(after.reportedIdentifier, home)
    }

    // MARK: Several devices on one record

    /// One device of mine, syncing against the shared record the way `SyncCoordinator` does.
    private struct Device {
        var zone: String
        var isPhone: Bool
        var mode = OwnZoneReportPolicy.Mode.following
        var state = OwnZoneReportPolicy.LocalState.initial
        var relayConfirmed = true

        /// Returns whether it wrote.
        mutating func sync(_ record: inout ZoneReport?, at now: Date) -> Bool {
            let input = OwnZoneReportPolicy.Input(
                device: zone, mode: mode, relayConfirmed: relayConfirmed, lastSeenDevice: state.lastSeenDevice,
                explicit: state.reportRequested, isPhoneInForeground: isPhone,
                lastForegroundClaimAt: state.foregroundClaimAt, now: now
            )
            let decision = OwnZoneReportPolicy.decide(input, cloud: record)
            let written = OwnZoneReportPolicy.report(for: decision, cloud: record, now: now)
            if let written { record = written }
            state = OwnZoneReportPolicy.settle(
                local: state, input: input,
                outcome: decision == .deferred ? .deferred : .settled(cloudAfter: record, decision: decision), inputsStillCurrent: true
            )
            return written != nil
        }
    }

    func testTheMacAtHomeLeavesTheTravellingPhoneAloneAndWritesStop() {
        var record: ZoneReport?
        var phone = Device(zone: home, isPhone: true)
        var mac = Device(zone: home, isPhone: false)
        XCTAssertTrue(phone.sync(&record, at: now))
        XCTAssertFalse(mac.sync(&record, at: now))

        phone.zone = away
        XCTAssertTrue(phone.sync(&record, at: now + hour))
        // Each writer's push makes the other sync; nobody answers with a write.
        for step in 0..<20 {
            let time = now + hour + TimeInterval(step)
            XCTAssertFalse(mac.sync(&record, at: time))
            XCTAssertFalse(phone.sync(&record, at: time))
        }
        XCTAssertEqual(record?.identifier, away)
    }

    func testANewPhoneCorrectsTheOldOnesZoneTheFirstTimeItIsUsed() {
        var record: ZoneReport? = cloud(away, age: hour)
        var phone = Device(zone: home, isPhone: true)
        XCTAssertTrue(phone.sync(&record, at: now))
        XCTAssertEqual(record?.identifier, home)
        XCTAssertFalse(phone.sync(&record, at: now + 1))
    }

    func testTwoPhonesInUseOverwriteEachOtherAtMostOnceADayEach() {
        var record: ZoneReport?
        var first = Device(zone: home, isPhone: true)
        var second = Device(zone: away, isPhone: true)
        var writes = 0
        for step in 0..<50 {
            let time = now + TimeInterval(step) * 60
            if first.sync(&record, at: time) { writes += 1 }
            if second.sync(&record, at: time) { writes += 1 }
        }
        // First report, then one claim each.
        XCTAssertEqual(writes, 3)
    }

    func testTheMacTakesOverAfterAWeekAndThePhoneTakesItBack() {
        var record: ZoneReport?
        var phone = Device(zone: away, isPhone: true)
        var mac = Device(zone: home, isPhone: false)
        XCTAssertTrue(phone.sync(&record, at: now))
        XCTAssertFalse(mac.sync(&record, at: now + 7 * day - 1))
        XCTAssertTrue(mac.sync(&record, at: now + 7 * day))
        XCTAssertEqual(record?.identifier, home)
        XCTAssertTrue(phone.sync(&record, at: now + 8 * day))
        XCTAssertEqual(record?.identifier, away)
    }

    func testAPinnedZoneIsTheSameFromEveryDevice() {
        var record: ZoneReport? = cloud(home)
        var phone = Device(zone: away, isPhone: true, mode: .pinned(pin))
        var mac = Device(zone: home, isPhone: false, mode: .pinned(pin))
        XCTAssertTrue(phone.sync(&record, at: now))
        XCTAssertFalse(mac.sync(&record, at: now))
        XCTAssertFalse(phone.sync(&record, at: now + 1))
        XCTAssertEqual(record?.identifier, pin)
    }

    func testNothingIsReportedUntilIAskAndTurningOffIsMarkedOnce() {
        var record: ZoneReport?
        var phone = Device(zone: home, isPhone: true, mode: .off)
        var mac = Device(zone: away, isPhone: false, mode: .off)
        for step in 0..<10 {
            XCTAssertFalse(phone.sync(&record, at: now + TimeInterval(step) * day))
            XCTAssertFalse(mac.sync(&record, at: now + TimeInterval(step) * day))
        }
        XCTAssertNil(record)
        XCTAssertEqual(phone.state.lastSeenDevice, home)
        XCTAssertNil(phone.state.reportedIdentifier)

        phone.mode = .following
        phone.state.reportRequested = true
        XCTAssertTrue(phone.sync(&record, at: now + 10 * day))
        XCTAssertEqual(record?.identifier, home)

        // Off again, then a trip: marked once and never touched after that. A Mac that
        // hasn't heard of it leaves the mark alone.
        phone.mode = .off
        phone.zone = pin
        mac.mode = .following
        mac.relayConfirmed = false
        XCTAssertTrue(phone.sync(&record, at: now + 10 * day + hour))
        for step in 11..<30 {
            XCTAssertFalse(phone.sync(&record, at: now + TimeInterval(step) * day))
            XCTAssertFalse(mac.sync(&record, at: now + TimeInterval(step) * day))
        }
        XCTAssertEqual(record, .stopped(home))
        XCTAssertEqual(phone.state.reportedIdentifier, home)
        XCTAssertEqual(phone.state.lastSeenDevice, pin)

        phone.mode = .pinned(away)
        XCTAssertTrue(phone.sync(&record, at: now + 30 * day))
        XCTAssertEqual(record, ZoneReport(identifier: away, reportedAt: now + 30 * day))

        phone.mode = .following
        phone.state.reportRequested = true
        XCTAssertTrue(phone.sync(&record, at: now + 30 * day + 1))
        XCTAssertEqual(record?.identifier, pin)
    }

    func testAPinnedDeviceThatCannotReadMySettingsLeavesTheMarkAlone() {
        var record: ZoneReport? = cloud(pin)
        var phone = Device(zone: home, isPhone: true, mode: .off)
        var mac = Device(zone: away, isPhone: false, mode: .pinned(pin), relayConfirmed: false)
        var writes = 0
        for step in 0..<20 {
            let time = now + TimeInterval(step) * day
            if phone.sync(&record, at: time) { writes += 1 }
            if mac.sync(&record, at: time) { writes += 1 }
        }
        XCTAssertEqual(writes, 1)
        XCTAssertEqual(record, .stopped(pin))

        // Heard of it, then fixed again on the Mac.
        mac.relayConfirmed = true
        phone.mode = .pinned(pin)
        XCTAssertTrue(mac.sync(&record, at: now + 20 * day))
        XCTAssertFalse(phone.sync(&record, at: now + 20 * day))
        XCTAssertEqual(record, cloud(pin, age: -20 * day))
    }

    func testAZoneFixedWhileMySettingsCannotBeSavedWaits() {
        var record: ZoneReport? = .stopped(home)
        var phone = Device(zone: away, isPhone: true, mode: .pinned(pin), relayConfirmed: false)
        var mac = Device(zone: home, isPhone: false, mode: .off)
        for step in 0..<5 {
            XCTAssertFalse(phone.sync(&record, at: now + TimeInterval(step) * hour))
            XCTAssertFalse(mac.sync(&record, at: now + TimeInterval(step) * hour))
        }
        XCTAssertEqual(record, .stopped(home))
        phone.relayConfirmed = true
        mac.mode = .pinned(pin)
        XCTAssertTrue(phone.sync(&record, at: now + 5 * hour))
        XCTAssertFalse(mac.sync(&record, at: now + 5 * hour))
        XCTAssertEqual(record, ZoneReport(identifier: pin, reportedAt: now + 5 * hour))
    }

    func testAStoppedReportIsReplacedWhateverTheClockSays() {
        for now in [Date(timeIntervalSince1970: 0), Date(timeIntervalSince1970: 1_000)] {
            XCTAssertEqual(OwnZoneReportPolicy.decide(input(now: now), cloud: .stopped(home)), .refresh)
            XCTAssertEqual(OwnZoneReportPolicy.decide(input(now: now), cloud: .stopped(away)), .write(home, .takeover))
            XCTAssertFalse(ZoneReport.stopped(home).isFresh(now: now))
        }
    }

    func testFollowingAgainDuringASaveStillReportsTheDeviceNext() {
        // Pinned to New York; the sync judged that when I turned following back on.
        let judged = input(mode: .pinned(away))
        let held = cloud(away)
        XCTAssertEqual(OwnZoneReportPolicy.decide(judged, cloud: held), .keep)
        let requested = OwnZoneReportPolicy.LocalState(
            lastSeenDevice: home, reportRequested: true, foregroundClaimAt: nil, reportedIdentifier: away
        )
        let after = OwnZoneReportPolicy.settle(
            local: requested, input: judged,
            outcome: .settled(cloudAfter: held, decision: .keep), inputsStillCurrent: false
        )
        XCTAssertTrue(after.reportRequested)
        XCTAssertEqual(
            OwnZoneReportPolicy.decide(input(lastSeenDevice: after.lastSeenDevice, explicit: after.reportRequested), cloud: held),
            .write(home, .resumedFollowing)
        )
    }
}

final class OwnZoneSettingsTests: XCTestCase {
    private var suites: [String] = []

    override func tearDown() {
        for suite in suites { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        super.tearDown()
    }

    private func makeDefaults() -> UserDefaults {
        let suite = "OwnZoneSettingsTests-\(UUID().uuidString)"
        suites.append(suite)
        return UserDefaults(suiteName: suite)!
    }

    private let time = Date(timeIntervalSince1970: 1_800_000_000.75)

    private func pair(_ store: SettingsStore, with partner: String, participants: [String]? = nil) {
        store.partnerShareOwnerID = partner
        store.outgoingShareParticipantIDs = participants ?? [partner]
    }

    private func pairedStore(_ defaults: UserDefaults? = nil, with partner: String = "_a") -> SettingsStore {
        let store = SettingsStore(defaults: defaults ?? makeDefaults())
        pair(store, with: partner)
        return store
    }

    private func relayed(_ store: SettingsStore) -> OwnRelayedSettings.OwnZone? {
        store.relayedSettingsSnapshot(calendars: nil).ownZone
    }

    func testFixingAndFollowingAgainAreStampedCountedAndKept() {
        let defaults = makeDefaults()
        let store = pairedStore(defaults)
        XCTAssertNil(relayed(store))
        XCTAssertNil(store.ownZoneMode)

        store.setOwnZoneMode(.pinned("Europe/London"), at: time)
        XCTAssertEqual(store.ownZonePinUpdatedAt, Date(timeIntervalSince1970: 1_800_000_000))
        XCTAssertFalse(store.ownZoneReportState.reportRequested)
        XCTAssertEqual(store.ownZoneSyncRequestCount, 1)

        // Same second: still the later edit, or the cloud copy would win the tie.
        store.setOwnZoneMode(.following, at: time)
        XCTAssertEqual(store.ownZonePinUpdatedAt, Date(timeIntervalSince1970: 1_800_000_001))
        XCTAssertTrue(store.ownZoneReportState.reportRequested)
        XCTAssertEqual(store.ownZoneSyncRequestCount, 2)

        let restored = SettingsStore(defaults: defaults)
        XCTAssertEqual(restored.ownZoneMode, .following)
        XCTAssertEqual(restored.ownZonePinUpdatedAt, store.ownZonePinUpdatedAt)
        XCTAssertEqual(restored.ownZoneReportState, store.ownZoneReportState)
        XCTAssertEqual(restored.ownZoneSyncRequestCount, 0)

        store.setOwnZoneMode(.pinned("Europe/London"), at: time + 60)
        XCTAssertFalse(store.ownZoneReportState.reportRequested)
        XCTAssertEqual(SettingsStore(defaults: defaults).ownZoneMode, .pinned("Europe/London"))

        // Off drops the fixed zone and a request that no sync has picked up yet.
        store.setOwnZoneMode(.following, at: time + 120)
        store.setOwnZoneMode(.off, at: time + 120)
        XCTAssertEqual(SettingsStore(defaults: defaults).ownZoneMode, .off)
        XCTAssertFalse(store.ownZoneReportState.reportRequested)
        XCTAssertEqual(store.ownZonePinUpdatedAt, Date(timeIntervalSince1970: 1_800_000_121))
        XCTAssertEqual(store.relayedSettingsSnapshot(calendars: nil).ownZone?.mode, .off, "off is an edit my other devices need")
    }

    func testTheSettingFollowsMeAndOverrulesAnOlderRequest() throws {
        let phone = pairedStore()
        let mac = pairedStore()
        mac.setOwnZoneMode(.following, at: time)
        phone.setOwnZoneMode(.pinned("Europe/London"), at: time + 60)

        let encoded = try JSONEncoder().encode(phone.relayedSettingsSnapshot(calendars: nil))
        let relayed = try JSONDecoder().decode(OwnRelayedSettings.self, from: encoded)
        XCTAssertEqual(relayed, phone.relayedSettingsSnapshot(calendars: nil))
        mac.adoptRelayedSettings(relayed, calendars: nil)
        XCTAssertEqual(mac.ownZoneMode, .pinned("Europe/London"))
        XCTAssertEqual(mac.ownZonePinUpdatedAt, phone.ownZonePinUpdatedAt)
        XCTAssertFalse(mac.ownZoneReportState.reportRequested)
        XCTAssertEqual(mac.ownZoneSyncRequestCount, 1, "a copy from another device is not my edit here")

        // The older copy, and a record saved before this existed, change nothing.
        mac.setOwnZoneMode(.following, at: time + 120)
        mac.adoptRelayedSettings(relayed, calendars: nil)
        mac.adoptRelayedSettings(try JSONDecoder().decode(OwnRelayedSettings.self, from: Data("{}".utf8)), calendars: nil)
        XCTAssertEqual(mac.ownZoneMode, .following)
        XCTAssertTrue(mac.ownZoneReportState.reportRequested)

        // The phone takes following over while its picker is open; my tap there still wins.
        phone.adoptRelayedSettings(mac.relayedSettingsSnapshot(calendars: nil), calendars: nil)
        XCTAssertEqual(phone.ownZoneMode, .following)
        XCTAssertFalse(phone.ownZoneReportState.reportRequested)
        phone.setOwnZoneMode(.pinned("Asia/Tokyo"), at: time + 120)
        XCTAssertEqual(phone.ownZoneMode, .pinned("Asia/Tokyo"))
        mac.adoptRelayedSettings(phone.relayedSettingsSnapshot(calendars: nil), calendars: nil)
        XCTAssertEqual(mac.ownZoneMode, .pinned("Asia/Tokyo"))
    }

    func testRelayedZoneFormats() throws {
        let rows: [(String, OwnZoneReportPolicy.Mode)] = [
            // Written by development builds before the switch was off by default.
            (#"{"updatedAt":0}"#, .off),
            (#"{"pinnedIdentifier":"Europe/London","updatedAt":0}"#, .pinned("Europe/London")),
            (#"{"followsDevice":false,"updatedAt":0}"#, .off),
            (#"{"followsDevice":true,"updatedAt":0}"#, .following),
            (#"{"followsDevice":true,"pinnedIdentifier":"Europe/London","updatedAt":0}"#, .following),
            (#"{"followsDevice":true,"partnerID":"_a","updatedAt":0}"#, .following)
        ]
        for (json, mode) in rows {
            let zone = try JSONDecoder().decode(OwnRelayedSettings.OwnZone.self, from: Data(json.utf8))
            XCTAssertEqual(zone.mode, mode, json)
            XCTAssertEqual(zone.pinnedIdentifier, mode.pinnedIdentifier, json)
            XCTAssertEqual(zone.partnerID, json.contains("_a") ? "_a" : nil, json)
            XCTAssertEqual(try JSONDecoder().decode(OwnRelayedSettings.OwnZone.self, from: JSONEncoder().encode(zone)), zone)
        }
        let defaults = makeDefaults()
        defaults.set(true, forKey: "ownZoneFollowsDevice")
        defaults.set("Europe/London", forKey: "ownZonePin")
        defaults.set("_a", forKey: "ownZonePartnerID")
        XCTAssertEqual(pairedStore(defaults).ownZoneMode, .following)

        XCTAssertEqual(OwnRelayedSettings.OwnZone(mode: .off, partnerID: " _a\n", updatedAt: time).partnerID, "_a")
        XCTAssertNil(OwnRelayedSettings.OwnZone(mode: .off, partnerID: " ", updatedAt: time).partnerID)
        // A setting that names nobody applies to nobody.
        let store = pairedStore()
        var settings = OwnRelayedSettings()
        settings.ownZone = try JSONDecoder().decode(
            OwnRelayedSettings.OwnZone.self, from: Data(#"{"followsDevice":true,"updatedAt":0}"#.utf8)
        )
        store.adoptRelayedSettings(settings, calendars: nil)
        XCTAssertNil(store.ownZoneMode)
    }

    func testWhatMyOwnSectionShows() {
        let london = "Europe/London", newYork = "America/New_York"
        for mode in [nil, OwnZoneReportPolicy.Mode.off, .following, .pinned(london)] {
            for (started, section) in [(false, OwnZoneSection.unpaired), (true, .awaitingMutualSharing)] {
                XCTAssertEqual(
                    OwnZoneSection(pairingStarted: started, hasReader: false, mode: mode, reportedIdentifier: newYork), section
                )
            }
        }
        let rows: [(OwnZoneReportPolicy.Mode?, String?, OwnZoneSection)] = [
            (.following, newYork, .following),
            (.pinned(london), newYork, .pinned(london)),
            (.off, newYork, .stopped(last: newYork)),
            (.off, nil, .notShared),
            (nil, newYork, .notShared),
            (nil, nil, .notShared)
        ]
        for (mode, reported, section) in rows {
            XCTAssertEqual(OwnZoneSection(pairingStarted: true, hasReader: true, mode: mode, reportedIdentifier: reported), section)
        }
        let offers: [(OwnZoneSection, sync: Bool, fixed: Bool, off: Bool)] = [
            (.unpaired, false, false, false), (.awaitingMutualSharing, false, false, false),
            (.following, true, false, false), (.pinned(london), true, true, true),
            (.stopped(last: newYork), true, true, false), (.notShared, true, true, false)
        ]
        for (section, sync, fixed, off) in offers {
            XCTAssertEqual(section.offersSync, sync, "\(section)")
            XCTAssertEqual(section.offersFixedZone, fixed, "\(section)")
            XCTAssertEqual(section.offersTurnOff, off, "\(section)")
        }
        // The picker marks only a fixed zone, though the row shows the last one as well.
        XCTAssertEqual(OwnZoneSection.pinned(london).fixedIdentifier, london)
        XCTAssertNil(OwnZoneSection.stopped(last: newYork).fixedIdentifier)
        XCTAssertEqual(OwnZoneSection.stopped(last: newYork).shownIdentifier, newYork)
        for language in AppLanguage.allCases {
            let strings = ShareCalStrings(language: language)
            XCTAssertNil(strings.dualZonesOwnNote(.unpaired))
            XCTAssertEqual(strings.dualZonesOwnNote(.awaitingMutualSharing), strings.dualZonesNeedsMutualSharing)
            XCTAssertEqual(strings.dualZonesOwnNote(.following), strings.dualZonesFollowingNote)
            XCTAssertEqual(strings.dualZonesOwnNote(.pinned(london)), strings.dualZonesPinnedNote)
            XCTAssertEqual(strings.dualZonesOwnNote(.stopped(last: london)), strings.dualZonesStoppedNote)
            XCTAssertEqual(strings.dualZonesOwnNote(.notShared), strings.dualZonesNotSharedNote)
        }
    }

    func testNothingCanBeSetWithoutSomeoneToShareItWith() {
        let store = SettingsStore(defaults: makeDefaults())
        func assertNothingHappens(_ name: String) {
            store.setOwnZoneMode(.following, at: time)
            XCTAssertFalse(store.hasOwnZoneReader, name)
            XCTAssertNil(store.ownZoneMode, name)
            XCTAssertNil(store.ownZonePinUpdatedAt, name)
            XCTAssertFalse(store.ownZoneReportState.reportRequested, name)
            XCTAssertEqual(store.ownZoneSyncRequestCount, 0, name)
        }
        assertNothingHappens("not paired")
        pair(store, with: "_a", participants: [])
        assertNothingHappens("they haven't joined my share")
        pair(store, with: "_a", participants: ["_a", "_b"])
        assertNothingHappens("someone else is on my share")
        pair(store, with: "_a")
        XCTAssertTrue(store.hasOwnZoneReader)
        store.setOwnZoneMode(.following, at: time)
        XCTAssertEqual(store.ownZoneMode, .following)
        XCTAssertEqual(relayed(store)?.partnerID, "_a")
    }

    func testTheSettingWaitsForItsPersonAndNeverMovesToAnother() {
        let london = OwnZoneReportPolicy.Mode.pinned("Europe/London")
        let defaults = makeDefaults()
        let store = pairedStore(defaults)
        store.setOwnZoneMode(london, at: time)
        let setForA = relayed(store)
        XCTAssertEqual(setForA?.partnerID, "_a")

        // What applies changes with who can read it; what my devices relay doesn't.
        store.outgoingShareParticipantIDs = []
        XCTAssertNil(store.ownZoneMode)
        XCTAssertEqual(relayed(store), setForA)
        store.outgoingShareParticipantIDs = ["_a"]
        XCTAssertEqual(store.ownZoneMode, london)

        store.ownZoneReportState.reportedIdentifier = "Europe/London"
        pair(store, with: "_b")
        XCTAssertNil(store.ownZoneMode)
        XCTAssertNil(store.ownZoneReportState.reportedIdentifier)
        XCTAssertEqual(relayed(store), setForA)
        pair(store, with: "_a")
        XCTAssertEqual(store.ownZoneMode, london)

        store.clearPairingState()
        XCTAssertNil(store.ownZoneMode)
        XCTAssertEqual(relayed(store), setForA, "unpairing is no edit")
        let relaunched = SettingsStore(defaults: defaults)
        XCTAssertEqual(relayed(relaunched), setForA)
        pair(relaunched, with: "_a")
        XCTAssertEqual(relaunched.ownZoneMode, london)

        // The same zone for the new partner is a choice of its own.
        pair(relaunched, with: "_b")
        relaunched.setOwnZoneMode(london, at: time + 60)
        XCTAssertEqual(relaunched.ownZoneMode, london)
        XCTAssertEqual(relayed(relaunched)?.partnerID, "_b")
        pair(relaunched, with: "_a")
        XCTAssertNil(relaunched.ownZoneMode)
    }

    func testAskingForASyncChangesNoSetting() {
        let store = pairedStore()
        store.setOwnZoneMode(.following, at: time)
        let zone = relayed(store), state = store.ownZoneReportState
        store.requestOwnZoneSync()
        XCTAssertEqual(store.ownZoneSyncRequestCount, 2)
        XCTAssertEqual(relayed(store), zone)
        XCTAssertEqual(store.ownZoneReportState, state)
    }

    func testTwoDevicesChangedInTheSameSecondEndUpAlike() {
        let phone = pairedStore(), mac = pairedStore()
        phone.setOwnZoneMode(.following, at: time)
        mac.setOwnZoneMode(.pinned("Europe/London"), at: time)
        XCTAssertEqual(phone.ownZonePinUpdatedAt, mac.ownZonePinUpdatedAt)

        var cloud: OwnRelayedSettings?
        for store in [phone, mac, phone] {
            let merged = OwnSettingsRelayMergePolicy.merge(local: store.relayedSettingsSnapshot(calendars: nil), cloud: cloud)
            store.adoptRelayedSettings(merged, calendars: nil)
            cloud = merged
        }
        XCTAssertEqual(relayed(phone), relayed(mac))
        XCTAssertEqual(mac.ownZoneMode, .following)
    }

    func testAnotherAccountStartsCleanAndUnpairingKeepsTheSetting() {
        let defaults = makeDefaults()
        let store = SettingsStore(defaults: defaults)
        store.currentMemberID = "_me"
        pair(store, with: "_partner")
        store.setOwnZoneMode(.pinned("Europe/London"), at: time)
        let zone = relayed(store)
        store.ownZoneReportState = .init(
            lastSeenDevice: "Asia/Tokyo", reportRequested: true, foregroundClaimAt: time, reportedIdentifier: "Europe/London"
        )
        store.zoneSyncReminderSentAt = time
        store.partnerShareOwnerID = "_other"
        XCTAssertNil(store.zoneSyncReminderSentAt)
        store.zoneSyncReminderSentAt = time
        store.clearPairingState()
        XCTAssertNil(store.zoneSyncReminderSentAt)
        XCTAssertEqual(relayed(store), zone)

        store.zoneSyncReminderSentAt = time
        store.currentMemberID = "_another"
        for settings in [store, SettingsStore(defaults: defaults)] {
            pair(settings, with: "_partner")
            XCTAssertNil(settings.ownZoneMode)
            XCTAssertNil(settings.ownZonePinUpdatedAt)
            XCTAssertEqual(settings.ownZoneReportState, .initial)
            XCTAssertNil(settings.zoneSyncReminderSentAt)
            XCTAssertNil(relayed(settings))
        }
    }
}

final class DualZoneSyncStringsTests: XCTestCase {
    private let newYork = TimeZone(identifier: "America/New_York")!
    private let london = TimeZone(identifier: "Europe/London")!

    private func notes(_ language: AppLanguage) -> [String?] {
        let strings = ShareCalStrings(language: language)
        let rows: [(PartnerZoneStatus, TimeZone?)] = [
            (.synced(reportedAt: .now), nil),
            (.overridden(reported: newYork), london),
            (.overridden(reported: nil), london),
            (.notSynced(.neverReported), london),
            (.notSynced(.neverReported), nil),
            (.notSynced(.expired(newYork)), nil),
            (.notSynced(.expired(newYork)), london),
            (.notSynced(.stopped(newYork)), nil),
            (.notSynced(.stopped(newYork)), london),
            (.overridden(reported: nil, partnerStopped: true), london)
        ]
        return rows.map { status, manual in
            strings.dualZonesSyncNote(status, manual: manual) {
                CalendarDisplayPreferences.representativeCity(for: $0, locale: language.locale)
            }
        }
    }

    func testEveryStatusHasItsOwnNoteNamingTheRightCity() {
        for (language, newYork, london) in [(AppLanguage.english, "New York", "London"), (.chinese, "纽约", "伦敦")] {
            let notes = notes(language)
            XCTAssertNil(notes[0])
            XCTAssertEqual(Set(notes.compactMap { $0 }).count, 9)
            for (index, cities) in [1: (newYork, london), 2: (london, newYork), 3: (london, newYork), 5: (newYork, london), 6: (london, newYork),
                                    7: (newYork, london), 8: (london, newYork), 9: (london, newYork)] {
                XCTAssertTrue(notes[index]?.contains(cities.0) == true, "\(index)")
                XCTAssertFalse(notes[index]?.contains(cities.1) == true, "\(index)")
            }
        }
    }

    func testSyncedTimeReadsInTheAppsLanguage() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let english = ShareCalStrings(language: .english), chinese = ShareCalStrings(language: .chinese)
        for seconds in [59.0, 0, -600] {
            XCTAssertEqual(english.dualZonesSynced(reportedAt: now - seconds, now: now), "Synced · just now")
            XCTAssertEqual(chinese.dualZonesSynced(reportedAt: now - seconds, now: now), "已自动同步 · 刚刚")
        }
        let hours = english.dualZonesSynced(reportedAt: now - 3 * hour, now: now)
        XCTAssertTrue(hours.hasPrefix("Synced · 3 h") && hours.hasSuffix("ago"), hours)
        let chineseHours = chinese.dualZonesSynced(reportedAt: now - 3 * hour, now: now)
        XCTAssertTrue(chineseHours.contains("3") && chineseHours.hasSuffix("小时前"), chineseHours)
    }

    func testReminderTextsExistInBothLanguages() {
        let english = ShareCalStrings(language: .english), chinese = ShareCalStrings(language: .chinese)
        XCTAssertEqual(english.dualZonesTurnOff, "Turn off time zone sync")
        XCTAssertEqual(chinese.dualZonesTurnOff, "关闭时区同步")
        XCTAssertTrue(english.dualZonesNeedsMutualSharing.contains("both shared"))
        XCTAssertTrue(chinese.dualZonesNeedsMutualSharing.contains("双方都共享"))
        XCTAssertEqual(english.notifTimeZoneSyncPushTitle("Yu"), "Yu asked you to sync your time zone")
        XCTAssertEqual(chinese.notifTimeZoneSyncPushTitle("小鱼干"), "小鱼干 提醒你同步时区")
        XCTAssertNotEqual(english.notifTimeZoneSyncPushBody, chinese.notifTimeZoneSyncPushBody)
        let url = PairingInviteMessagePolicy.anyRegionAppStoreURL.absoluteString
        XCTAssertEqual(url, "https://apps.apple.com/app/id6772868166")
        for strings in [english, chinese] {
            let message = strings.dualZonesShareMessage(appStoreURL: url)
            XCTAssertTrue(message.hasSuffix(url))
            // The way there, by the names the partner sees on screen.
            for name in [strings.usTab, strings.calendarDisplaySection, strings.dualZonesTitle, strings.dualZonesFollowDevice] {
                XCTAssertTrue(message.contains(name), name)
            }
        }
    }
}
