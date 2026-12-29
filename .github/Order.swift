// Characterization only. Passing confirms the observed policy, including its
// surprising outcomes. These fixtures neither run a cloud sync nor prescribe UX.
final class ProfileOrderingCharacterizationTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let london = TimeZone(identifier: "Europe/London")!
    private let tokyo = TimeZone(identifier: "Asia/Tokyo")!
    private let shanghai = TimeZone(identifier: "Asia/Shanghai")!

    private func profile(_ report: ZoneReport) -> CloudKitMemberProfile {
        CloudKitMemberProfile(ownerMemberID: "_first", displayName: "Lake",
                              updatedAt: now, zoneReport: report)
    }

    func testSeparateOlderReadCanReplaceNewerReport() throws {
        let recent = ZoneReport(identifier: tokyo.identifier, reportedAt: now)
        let older = ZoneReport(identifier: london.identifier, reportedAt: now - hour)
        let batch = MemberProfileDisplayPolicy.partnerZoneReport(
            from: [profile(recent), profile(older)], partnerID: "_first")
        XCTAssertEqual(batch, recent)
        var display = CalendarDisplayPreferences()
        for value in [recent, older] {
            let one = try XCTUnwrap(MemberProfileDisplayPolicy.partnerZoneReport(
                from: [profile(value)], partnerID: "_first"))
            XCTAssertTrue(display.adoptPartnerReport(one, now: now))
        }
        XCTAssertEqual(display.partnerReport, older)
        XCTAssertEqual(display.partnerZoneStatus(now: now), .synced(reportedAt: older.reportedAt))
        XCTAssertEqual(display.partnerZone, london)
    }

    func testStoppedReportAndLatePriorReadAreDifferentFromTimestampOrdering() {
        var display = CalendarDisplayPreferences()
        let prior = ZoneReport(identifier: tokyo.identifier, reportedAt: now - hour)
        display.adoptPartnerReport(prior, now: now)
        XCTAssertTrue(display.adoptPartnerReport(.stopped(tokyo.identifier), now: now))
        XCTAssertEqual(display.partnerZoneStatus(now: now), .notSynced(.stopped(tokyo)))
        XCTAssertEqual(display.partnerZone, tokyo)
        XCTAssertTrue(display.adoptPartnerReport(prior, now: now))
        XCTAssertEqual(display.partnerZoneStatus(now: now), .synced(reportedAt: prior.reportedAt))
    }

    func testStoppedOrExpiredSameZoneEndsAnOverrideBeforeNextFreshReport() {
        for value in [ZoneReport.stopped(tokyo.identifier),
                      ZoneReport(identifier: tokyo.identifier, reportedAt: now - 8 * day)] {
            var display = CalendarDisplayPreferences()
            display.adoptPartnerReport(ZoneReport(identifier: london.identifier, reportedAt: now), now: now)
            display.selectPartnerZone(tokyo, now: now)
            XCTAssertEqual(display.partnerZoneStatus(now: now), .overridden(reported: london))
            XCTAssertFalse(value.isFresh(now: now))
            XCTAssertTrue(display.adoptPartnerReport(value, now: now))
            XCTAssertNil(display.manualPartnerZone)
            XCTAssertEqual(display.partnerZone, tokyo)
            XCTAssertEqual(display.partnerZoneStatus(now: now),
                           value.isStopped ? .notSynced(.stopped(tokyo)) : .notSynced(.expired(tokyo)))
            display.adoptPartnerReport(ZoneReport(identifier: shanghai.identifier, reportedAt: now + hour),
                                       now: now + hour)
            XCTAssertEqual(display.partnerZone, shanghai)
        }
    }

    @MainActor
    func testCapturedPartnerAfterAwaitCanRestoreOldZoneWithoutOldAlias() async throws {
        for next in [nil, "_next"] as [String?] {
            let suite = "ProfileOrdering-" + UUID().uuidString
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            let settings = SettingsStore(defaults: defaults)
            settings.currentMemberID = "_me"
            settings.partnerShareOwnerID = "_first"
            settings.calendarDisplay[.partner, tokyo] = "Local alias"
            let epoch = settings.localPairingChangeCount
            let capturedPartner = settings.partnerShareOwnerID
            let previous = ZoneReport(identifier: tokyo.identifier, reportedAt: now)
            let result = [profile(previous)]

            // Force exactly the interval between the pre-read pairing check and
            // consuming the profile. Only scheduling and transport are simulated.
            @MainActor func suspendedRead() async -> [CloudKitMemberProfile] {
                await Task.yield()
                settings.clearPairingState()
                if let next {
                    settings.iCloudSharingEnabled = true
                    settings.partnerShareOwnerID = next
                    settings.calendarDisplay.adoptPartnerReport(
                        ZoneReport(identifier: london.identifier, reportedAt: now), now: now)
                }
                return result
            }
            XCTAssertEqual(epoch, settings.localPairingChangeCount)
            let memberProfiles = await suspendedRead()
            XCTAssertNotEqual(epoch, settings.localPairingChangeCount)
            XCTAssertNil(MemberProfileDisplayPolicy.partnerZoneReport(
                from: memberProfiles, partnerID: settings.partnerShareOwnerID))
            XCTAssertNotEqual(settings.calendarDisplay.partnerZone, tokyo)

            // Replay the profile consumption block of SyncCoordinator.foregroundSync
            // with the ID captured before awaiting, without invoking the coordinator.
            if let report = MemberProfileDisplayPolicy.partnerZoneReport(
                from: memberProfiles, partnerID: capturedPartner
            ) {
                var display = settings.calendarDisplay
                if display.adoptPartnerReport(report, now: now) { settings.calendarDisplay = display }
            }
            XCTAssertEqual(settings.partnerShareOwnerID, next)
            XCTAssertEqual(settings.calendarDisplay.partnerReport, previous)
            XCTAssertEqual(settings.calendarDisplay[.partner, tokyo], "")
            XCTAssertEqual(settings.calendarDisplayZones(viewer: london)?.partner, tokyo)
            XCTAssertEqual(SettingsStore(defaults: defaults).calendarDisplay.partnerZone, tokyo)
        }
    }

    func testFollowingBetweenPinnedAndOffCanRequestTheDeviceZone() throws {
        let suite = "ProfileMode-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = SettingsStore(defaults: defaults)
        settings.setOwnZoneMode(.pinned(london.identifier), at: now)
        XCTAssertFalse(settings.ownZoneFollowsDevice)
        let pinned = ZoneReport(identifier: london.identifier, reportedAt: now)
        func decision(_ confirmed: Bool) -> OwnZoneReportPolicy.Decision {
            OwnZoneReportPolicy.decide(
                .init(device: tokyo.identifier, mode: settings.ownZoneMode, relayConfirmed: confirmed,
                      lastSeenDevice: tokyo.identifier, explicit: settings.ownZoneReportState.reportRequested,
                      isPhoneInForeground: false, lastForegroundClaimAt: nil, now: now + 5),
                cloud: pinned)
        }
        XCTAssertEqual(decision(true), .keep)
        // The toggle setter maps true to following, false to off. A sync
        // between the two edits is a possibility, not a measured network event.
        settings.setOwnZoneMode(.following, at: now + 1)
        XCTAssertEqual(decision(false), .deferred)
        XCTAssertEqual(decision(true), .write(tokyo.identifier, .resumedFollowing))
        settings.setOwnZoneMode(.off, at: now + 2)
        XCTAssertEqual(decision(true), .stop)
    }

    @MainActor
    func testDiscardingAnObsoleteReadProtectsBothTransitions() async throws {
        for next in [nil, "_next"] as [String?] {
            let suite = "ProfileOrdering-" + UUID().uuidString
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            let settings = SettingsStore(defaults: defaults)
            settings.currentMemberID = "_me"
            settings.partnerShareOwnerID = "_first"
            settings.calendarDisplay[.partner, tokyo] = "Local alias"
            let epoch = settings.localPairingChangeCount
            let capturedPartner = settings.partnerShareOwnerID
            let previous = ZoneReport(identifier: tokyo.identifier, reportedAt: now)
            let result = [profile(previous)]

            // Force exactly the interval between the pre-read pairing check and
            // consuming the profile. Only scheduling and transport are simulated.
            @MainActor func suspendedRead() async -> [CloudKitMemberProfile] {
                await Task.yield()
                settings.clearPairingState()
                if let next {
                    settings.iCloudSharingEnabled = true
                    settings.partnerShareOwnerID = next
                    settings.calendarDisplay.adoptPartnerReport(
                        ZoneReport(identifier: london.identifier, reportedAt: now), now: now)
                }
                return result
            }
            XCTAssertEqual(epoch, settings.localPairingChangeCount)
            let memberProfiles = await suspendedRead()
            XCTAssertNotEqual(epoch, settings.localPairingChangeCount)
            XCTAssertNil(MemberProfileDisplayPolicy.partnerZoneReport(
                from: memberProfiles, partnerID: settings.partnerShareOwnerID))
            XCTAssertNotEqual(settings.calendarDisplay.partnerZone, tokyo)

            if epoch == settings.localPairingChangeCount && settings.partnerShareOwnerID == capturedPartner,
               let report = MemberProfileDisplayPolicy.partnerZoneReport(from: memberProfiles, partnerID: capturedPartner) {
                settings.calendarDisplay.adoptPartnerReport(report, now: now)
            }
            XCTAssertEqual(settings.partnerShareOwnerID, next)
            let expected: TimeZone? = next == nil ? nil : london
            XCTAssertEqual(settings.calendarDisplay.partnerZone, expected)
            XCTAssertEqual(SettingsStore(defaults: defaults).calendarDisplay.partnerZone, expected)
        }
    }
}
