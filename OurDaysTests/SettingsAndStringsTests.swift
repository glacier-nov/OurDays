import XCTest

final class CalendarDisplayPreferencesTests: XCTestCase {
    private let london = TimeZone(identifier: "Europe/London")!
    private let shanghai = TimeZone(identifier: "Asia/Shanghai")!
    private let paris = TimeZone(identifier: "Europe/Paris")!
    private let english = AppLanguage.english.locale

    func testRegionListKeepsOneKathmanduAndRestoresTheSavedCity() throws {
        let ids = ["Asia/Kathmandu", "Asia/Katmandu", "Asia/Shanghai"]
        let legacy = try XCTUnwrap(TimeZone(identifier: ids[1]))
        var preferences = CalendarDisplayPreferences()
        XCTAssertEqual(preferences.selectableZones(ids).count, 2)
        XCTAssertEqual(preferences.selectableZones([ids[1]]), [legacy])
        preferences.selectPartnerZone(legacy)
        preferences[.partner, legacy] = "Lalitpur"
        preferences.selectPartnerZone(london)
        let options = preferences.selectableZones(ids)
        XCTAssertEqual(options, [legacy, shanghai])
        preferences.selectPartnerZone(try XCTUnwrap(options.first))
        XCTAssertEqual(preferences.zones(viewer: london, locale: english)?.partnerCity, "Lalitpur")
    }

    func testAbsentOrUnreadableDisplaySettingDoesNotResetPairing() {
        let suite = "CalendarDisplayPreferencesTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set("viewer", forKey: "currentMemberID")
        defaults.set("partner", forKey: "partnerShareOwnerID")
        for data in [nil, Data([0xff])] {
            defaults.set(data, forKey: "calendarDisplay")
            let restored = SettingsStore(defaults: defaults)
            XCTAssertNil(restored.calendarDisplayZones(viewer: london))
            XCTAssertEqual(restored.currentMemberID, "viewer")
            XCTAssertEqual(restored.partnerShareOwnerID, "partner")
        }
    }

    func testNoPartnerZoneCannotEnableDisplay() {
        var preferences = CalendarDisplayPreferences()
        XCTAssertFalse(preferences.isEnabled)
        preferences.isEnabled = true
        XCTAssertNil(preferences.zones(viewer: london, locale: english))
    }

    func testTimedDetailsNameTheViewersCityEvenWhenThePartnerIsOnThePreviousDay() throws {
        // 20:00 in New York on the 13th is 09:00 in Shanghai on the 14th.
        let start = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-01-14T01:00:00Z"))
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = shanghai
        var display = CalendarDisplayPreferences()
        display.selectPartnerZone(try XCTUnwrap(TimeZone(identifier: "America/New_York")))
        let strings = ShareCalStrings(language: .chinese)
        let text = EventDetailTimePolicy.text(
            startDate: start, endDate: start.addingTimeInterval(3600), isAllDay: false,
            strings: strings, locale: strings.language.locale, calendar: calendar, display: display
        )
        XCTAssertTrue(text.contains("14"), text)
        XCTAssertTrue(text.contains("9:00"), text)
        XCTAssertTrue(text.hasSuffix("\n本地时间（上海）"), text)
    }

    func testDetailsKeepTheLocalDateRangeAndFollowTheViewersCityAfterTravel() throws {
        let start = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-01-13T23:30:00Z"))
        var display = CalendarDisplayPreferences()
        display.selectPartnerZone(london)
        display[.viewer, london] = "Edinburgh"
        display[.partner, london] = "Oxford"
        display[.viewer, shanghai] = "Hangzhou"
        for (zone, city) in [(london, "Edinburgh"), (shanghai, "Hangzhou")] {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = zone
            func detail(_ preferences: CalendarDisplayPreferences) -> String {
                EventDetailTimePolicy.text(
                    startDate: start, endDate: start.addingTimeInterval(3600), isAllDay: false,
                    strings: ShareCalStrings(language: .english), locale: english,
                    calendar: calendar, display: preferences
                )
            }
            XCTAssertEqual(detail(display), detail(.init()) + "\nLocal time (\(city))")
        }
    }

    func testDetailsKeepOriginalTextForAllDayOrUnconfiguredDisplay() {
        let start = Date(timeIntervalSince1970: 0)
        func detail(_ display: CalendarDisplayPreferences, allDay: Bool) -> String {
            EventDetailTimePolicy.text(
                startDate: start, endDate: start.addingTimeInterval(86400), isAllDay: allDay,
                strings: ShareCalStrings(language: .english), locale: english, display: display
            )
        }
        var display = CalendarDisplayPreferences()
        display.isEnabled = true
        XCTAssertEqual(detail(display, allDay: false), detail(.init(), allDay: false))
        display.selectPartnerZone(london)
        XCTAssertEqual(detail(display, allDay: true), detail(.init(), allDay: true))
        display.isEnabled = false
        XCTAssertEqual(detail(display, allDay: false), detail(.init(), allDay: false))
    }

    func testNamesAreScopedToMemberAndRegionDuringTravel() {
        var preferences = CalendarDisplayPreferences()
        preferences.selectPartnerZone(shanghai)
        preferences[.viewer, london] = "Edinburgh"
        preferences[.viewer, paris] = "Lyon"
        preferences[.partner, shanghai] = "Haikou"
        preferences[.viewer, shanghai] = "Hangzhou"
        let before = preferences.zones(viewer: london, locale: english)
        XCTAssertEqual(before?.viewerCity, "Edinburgh")
        XCTAssertEqual(before?.partnerCity, "Haikou")
        XCTAssertEqual(preferences.zones(viewer: paris, locale: english)?.viewerCity, "Lyon")
        let sameZone = preferences.zones(viewer: shanghai, locale: english)
        XCTAssertEqual(sameZone?.viewerCity, "Hangzhou")
        XCTAssertEqual(sameZone?.partnerCity, "Haikou")
        preferences.selectPartnerZone(london)
        XCTAssertEqual(preferences.zones(viewer: london, locale: english)?.partnerCity, "London")
        preferences.selectPartnerZone(shanghai)
        XCTAssertEqual(preferences.zones(viewer: london, locale: english), before)
    }

    func testClearingFallsBackToLocalizedRepresentativeCity() {
        XCTAssertEqual(CalendarDisplayPreferences.representativeCity(for: TimeZone(secondsFromGMT: 0)!, locale: english), "GMT")
        var preferences = CalendarDisplayPreferences()
        preferences.selectPartnerZone(shanghai)
        for value in ["Haikou", "   ", ""] {
            preferences[.partner, shanghai] = value
            let zones = preferences.zones(viewer: london, locale: AppLanguage.chinese.locale)
            XCTAssertEqual(zones?.partnerCity, value == "Haikou" ? "Haikou" : "上海")
            XCTAssertEqual(zones?.viewerCity, "伦敦")
        }
    }

    func testSummerAndFractionalOffsetsUseTheSuppliedInstant() throws {
        let winter = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-01-13T12:00:00Z"))
        let summer = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-07-13T12:00:00Z"))
        var preferences = CalendarDisplayPreferences()
        preferences.selectPartnerZone(shanghai)
        let zones = try XCTUnwrap(preferences.zones(viewer: london, locale: english))
        XCTAssertEqual(zones.differenceInMinutes(at: winter), 480)
        XCTAssertEqual(zones.differenceInMinutes(at: summer), 420)
        let nepal = try XCTUnwrap(TimeZone(identifier: "Asia/Kathmandu"))
        preferences.selectPartnerZone(nepal)
        let minutes = try XCTUnwrap(preferences.zones(viewer: london, locale: english)?.differenceInMinutes(at: winter))
        XCTAssertEqual(minutes, 345)
        XCTAssertEqual(CalendarDisplayPreferences.utcOffset(for: nepal, at: winter), "UTC+05:45")
        XCTAssertEqual(ShareCalStrings(language: .chinese).dualZonesDifference(minutes: minutes), "快 5 小时 45 分钟")
        XCTAssertEqual(ShareCalStrings(language: .english).dualZonesDifference(minutes: -minutes), "5h 45m behind")
        XCTAssertEqual(ShareCalStrings(language: .english).dualZonesDifference(minutes: 0), "Same time")
    }

    func testCloseReopenAndRelaunchKeepChoicesUntilIdentityChanges() {
        let suite = "CalendarDisplayPreferencesTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let first = SettingsStore(defaults: defaults)
        XCTAssertNil(first.calendarDisplayZones(viewer: london))
        first.currentMemberID = "viewer"
        first.partnerShareOwnerID = "partner-a"
        first.calendarDisplay[.viewer, london] = "Edinburgh"
        first.calendarDisplay.selectPartnerZone(shanghai)
        first.calendarDisplay[.partner, shanghai] = "Haikou"
        first.calendarDisplay.isEnabled = false
        let restored = SettingsStore(defaults: defaults)
        XCTAssertNil(restored.calendarDisplayZones(viewer: london))
        restored.calendarDisplay.isEnabled = true
        let revision = restored.calendarDisplayRevision
        restored.partnerShareOwnerID = "partner-a"
        XCTAssertEqual(restored.calendarDisplayRevision, revision)
        XCTAssertEqual(restored.calendarDisplayZones(viewer: london)?.partnerCity, "Haikou")
        restored.partnerShareOwnerID = "partner-b"
        XCTAssertNotEqual(restored.calendarDisplayRevision, revision)
        XCTAssertNil(restored.calendarDisplayZones(viewer: london))
        XCTAssertEqual(restored.calendarDisplay[.partner, shanghai], "")
        XCTAssertEqual(restored.calendarDisplay[.viewer, london], "Edinburgh")
        restored.calendarDisplay.selectPartnerZone(paris)
        restored.clearPairingState()
        restored.partnerShareOwnerID = "partner-b"
        XCTAssertNil(restored.calendarDisplay.partnerZone)
        restored.currentMemberID = "another-viewer"
        XCTAssertEqual(SettingsStore(defaults: defaults).calendarDisplay[.viewer, london], "")
    }

    func testPartnerReplacementWhileOnlySharingOutClearsTheirCity() {
        let suite = "CalendarDisplayPreferencesTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = SettingsStore(defaults: defaults)
        store.outgoingShareParticipantIDs = ["a"]
        store.calendarDisplay.selectPartnerZone(shanghai)
        store.calendarDisplay[.partner, shanghai] = "Haikou"
        store.outgoingShareParticipantIDs = ["b"]
        XCTAssertNil(store.calendarDisplayZones(viewer: london))
        XCTAssertEqual(store.calendarDisplay[.partner, shanghai], "")
    }
}

final class AppLanguageSettingsTests: XCTestCase {
    func testFollowsChineseSystemLanguageWhenNoPreferenceExists() {
        let suiteName = "AppLanguageSettingsTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        XCTAssertEqual(AppLanguagePreference.read(from: defaults, preferredLanguages: ["zh-Hans-CN", "en-US"]), .chinese)
        XCTAssertEqual(AppLanguagePreference.read(from: defaults, preferredLanguages: ["zh-Hant-TW"]), .chinese)
    }

    func testFollowsNonChineseSystemLanguageAsEnglish() {
        let suiteName = "AppLanguageSettingsTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        XCTAssertEqual(AppLanguagePreference.read(from: defaults, preferredLanguages: ["en-GB", "zh-Hans-CN"]), .english)
        XCTAssertEqual(AppLanguagePreference.read(from: defaults, preferredLanguages: ["ja-JP"]), .english)
        XCTAssertEqual(AppLanguagePreference.read(from: defaults, preferredLanguages: []), .english)
    }

    func testSelectedLanguageOverridesSystemLanguage() {
        let suiteName = "AppLanguageSettingsTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        AppLanguagePreference.write(.chinese, to: defaults)

        XCTAssertEqual(AppLanguagePreference.read(from: defaults, preferredLanguages: ["en-US"]), .chinese)
    }

    func testPersistsSelectedEnglishLanguage() {
        let suiteName = "AppLanguageSettingsTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        AppLanguagePreference.write(.english, to: defaults)

        let language = AppLanguagePreference.read(from: defaults)

        XCTAssertEqual(language, .english)
    }

}

final class ShareCalStringsTests: XCTestCase {
    func testEnglishKeepsCurrentPrimaryLabels() {
        let strings = ShareCalStrings(language: .english)

        XCTAssertEqual(strings.calendarTab, "Calendar")
        XCTAssertEqual(strings.invitesTab, "Invites")
        XCTAssertEqual(strings.settingsTitle, "Settings")
        XCTAssertEqual(strings.profileSection, "Profile")
        XCTAssertEqual(strings.myNicknameLabel, "My Nickname")
        XCTAssertEqual(strings.partnerNicknameEditLabel, "Partner Note")
        XCTAssertEqual(strings.currentDisplayNameRequiredMessage, "Enter your nickname before pairing.")
        XCTAssertEqual(strings.memberColumnTitle(baseTitle: strings.meTitle, nickname: "partner"), "Me (partner)")
        XCTAssertEqual(strings.memberColumnTitle(baseTitle: strings.partnerTitle, nickname: "yoki"), "Partner (yoki)")
        XCTAssertEqual(strings.memberColumnTitle(baseTitle: strings.partnerTitle, nickname: " "), "Partner")
        XCTAssertEqual(strings.pairingSection, "Pairing")
        XCTAssertEqual(strings.pairingStatusTitle(for: .notPaired), "Not Paired")
        XCTAssertEqual(strings.pairingStatusTitle(for: .waitingForPartner), "Waiting for Partner")
        XCTAssertEqual(strings.pairingStatusTitle(for: .waitingForPartnerToShare), "Waiting for Partner to Share")
        XCTAssertEqual(strings.pairingStatusTitle(for: .waitingForYouToShare), "Waiting for You to Share")
        XCTAssertEqual(strings.pairingStatusTitle(for: .paired), "Paired")
        XCTAssertEqual(
            strings.pairingWaitingForYouToShareDescription,
            "You've accepted your partner's share. Share your calendar back to complete pairing."
        )
        XCTAssertEqual(strings.pairingPartnerLabel, "Pairing Partner")
        XCTAssertEqual(strings.partnerNicknameLabel, "Nickname")
        XCTAssertEqual(strings.sharingMyCalendarLabel, "Sharing My Calendar")
        XCTAssertEqual(strings.partnersCalendarLabel, "Partner's Calendar")
        XCTAssertEqual(strings.startPairingButton(isPreparing: false), "Start Pairing")
        XCTAssertEqual(strings.defaultVisibilityLabel(for: .fullDetails), "Full details")
        XCTAssertEqual(strings.unpairButton, "Unpair")
        XCTAssertEqual(strings.pairingConflictTitle, "Pairing Conflict")
        XCTAssertEqual(strings.keepPartnerButton("Yoki"), "Keep Yoki")
        XCTAssertEqual(strings.pairingReplacementTitle, "Replace Current Pairing?")
        XCTAssertEqual(strings.deleteICloudDataButton, "Delete My iCloud Data")
        XCTAssertEqual(strings.deleteICloudDataSucceeded, "iCloud data deleted.")
    }

    func testChineseProvidesPrimaryLabels() {
        let strings = ShareCalStrings(language: .chinese)

        XCTAssertEqual(strings.calendarTab, "日历")
        XCTAssertEqual(strings.invitesTab, "邀请")
        XCTAssertEqual(strings.settingsTitle, "设置")
        XCTAssertEqual(strings.profileSection, "个人资料")
        XCTAssertEqual(strings.myNicknameLabel, "我的昵称")
        XCTAssertEqual(strings.partnerNicknameEditLabel, "对方备注名")
        XCTAssertEqual(strings.currentDisplayNameRequiredMessage, "配对前请先填写我的昵称。")
        XCTAssertEqual(strings.memberColumnTitle(baseTitle: strings.meTitle, nickname: "partner"), "我（partner）")
        XCTAssertEqual(strings.memberColumnTitle(baseTitle: strings.partnerTitle, nickname: "yoki"), "对方（yoki）")
        XCTAssertEqual(strings.memberColumnTitle(baseTitle: strings.partnerTitle, nickname: " "), "对方")
        XCTAssertEqual(strings.pairingSection, "配对")
        XCTAssertEqual(strings.pairingStatusTitle(for: .notPaired), "未配对")
        XCTAssertEqual(strings.pairingStatusTitle(for: .waitingForPartner), "等待对方接受")
        XCTAssertEqual(strings.pairingStatusTitle(for: .waitingForPartnerToShare), "等待对方共享")
        XCTAssertEqual(strings.pairingStatusTitle(for: .waitingForYouToShare), "等待你共享")
        XCTAssertEqual(strings.pairingStatusTitle(for: .paired), "已配对")
        XCTAssertEqual(
            strings.pairingWaitingForYouToShareDescription,
            "你已接收对方共享。请把你的日历共享给对方以完成配对。"
        )
        XCTAssertEqual(strings.pairingPartnerLabel, "配对对象")
        XCTAssertEqual(strings.partnerNicknameLabel, "昵称")
        XCTAssertEqual(strings.sharingMyCalendarLabel, "我共享给对方")
        XCTAssertEqual(strings.partnersCalendarLabel, "对方共享给我")
        XCTAssertEqual(strings.startPairingButton(isPreparing: false), "发起配对")
        XCTAssertEqual(strings.defaultVisibilityLabel(for: .fullDetails), "完整详情")
        XCTAssertEqual(strings.unpairButton, "解除配对")
        XCTAssertEqual(strings.pairingConflictTitle, "配对冲突")
        XCTAssertEqual(strings.keepPartnerButton("Yoki"), "保留 Yoki")
        XCTAssertEqual(strings.pairingReplacementTitle, "更换配对对象？")
        XCTAssertEqual(strings.deleteICloudDataButton, "删除我的 iCloud 数据")
        XCTAssertEqual(strings.deleteICloudDataSucceeded, "iCloud 数据已删除。")
    }
}

final class MemberAvatarPolicyTests: XCTestCase {
    func testNormalizedTextKeepsThreeLettersOrTwoWideCharacters() {
        XCTAssertEqual(MemberAvatarPolicy.normalizedText("  Leeroy "), "Lee")
        XCTAssertEqual(MemberAvatarPolicy.normalizedText("小雨同学"), "小雨")
        XCTAssertEqual(MemberAvatarPolicy.normalizedText("A雨b"), "A雨")
        XCTAssertNil(MemberAvatarPolicy.normalizedText("   "))
        XCTAssertNil(MemberAvatarPolicy.normalizedText(nil))
    }

    func testNormalizedPrefersPhotoAndDropsEmptyAvatars() {
        let photo = Data([0x01, 0x02])
        XCTAssertEqual(
            MemberAvatarPolicy.normalized(MemberAvatar(text: "Lee", background: .teal, imageData: photo)),
            MemberAvatar(imageData: photo)
        )
        XCTAssertEqual(
            MemberAvatarPolicy.normalized(MemberAvatar(text: " 雨 ", background: .coral)),
            MemberAvatar(text: "雨", background: .coral)
        )
        XCTAssertNil(MemberAvatarPolicy.normalized(MemberAvatar(text: " ", background: .sage, imageData: Data())))
        XCTAssertNil(MemberAvatarPolicy.normalized(nil))
    }

    func testPartnerAvatarPrefersLocalOverrideOverSyncedAvatar() {
        let override = MemberAvatar(text: "雨", background: .coral)
        let synced = MemberAvatar(text: "Rain", background: .lavender)

        XCTAssertEqual(MemberAvatarPolicy.resolvedPartnerAvatar(override: override, synced: synced), override)
        XCTAssertEqual(MemberAvatarPolicy.resolvedPartnerAvatar(override: nil, synced: synced), MemberAvatar(text: "Rai", background: .lavender))
        XCTAssertEqual(
            MemberAvatarPolicy.resolvedPartnerAvatar(override: MemberAvatar(text: " "), synced: synced),
            MemberAvatar(text: "Rai", background: .lavender)
        )
        XCTAssertNil(MemberAvatarPolicy.resolvedPartnerAvatar(override: nil, synced: nil))
    }

    func testInitialsUseFirstCharacterOrFallback() {
        XCTAssertEqual(MemberAvatarPolicy.initials(from: " lee", fallback: "我"), "L")
        XCTAssertEqual(MemberAvatarPolicy.initials(from: "小雨", fallback: "我"), "小")
        XCTAssertEqual(MemberAvatarPolicy.initials(from: "  ", fallback: "我"), "我")
        XCTAssertEqual(MemberAvatarPolicy.initials(from: nil, fallback: "TA"), "TA")
    }
}

final class OurDaysRedesignPolicyTests: XCTestCase {
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        calendar.firstWeekday = 2
        return calendar
    }

    private func date(_ day: Int, _ hour: Int = 0, _ minute: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 6, day: day, hour: hour, minute: minute))!
    }

    func testCollapsedTimelineStartsAtEarliestOfDefaultEventsAndNow() {
        let dayStart = date(16)
        let otherDay = date(20)

        XCTAssertEqual(
            DayTimelineCollapsePolicy.visibleStartHour(eventStartDates: [date(16, 10)], dayStart: dayStart, now: otherDay, isExpanded: false, defaultStartHour: 8, calendar: calendar),
            8
        )
        XCTAssertEqual(
            DayTimelineCollapsePolicy.visibleStartHour(eventStartDates: [date(16, 6, 30), date(17, 1)], dayStart: dayStart, now: otherDay, isExpanded: false, defaultStartHour: 8, calendar: calendar),
            6
        )
        XCTAssertEqual(
            DayTimelineCollapsePolicy.visibleStartHour(eventStartDates: [], dayStart: dayStart, now: date(16, 5, 10), isExpanded: false, defaultStartHour: 8, calendar: calendar),
            5
        )
    }

    func testTimelineShowsWholeNightWhenExpandedOrAnEventCrossesMidnight() {
        let dayStart = date(16)

        XCTAssertEqual(
            DayTimelineCollapsePolicy.visibleStartHour(eventStartDates: [date(15, 22)], dayStart: dayStart, now: date(20), isExpanded: false, defaultStartHour: 8, calendar: calendar),
            0
        )
        XCTAssertEqual(
            DayTimelineCollapsePolicy.visibleStartHour(eventStartDates: [date(16, 12)], dayStart: dayStart, now: date(20), isExpanded: true, defaultStartHour: 8, calendar: calendar),
            0
        )
    }

    func testWeekStripFlagsWhoHasEventsEachDay() {
        let days = WeekStripPolicy.days(
            containing: date(17, 12),
            mine: [DateInterval(start: date(15, 9), end: date(15, 10))],
            partner: [DateInterval(start: date(16, 23), end: date(17, 1))],
            joint: [DateInterval(start: date(18, 0), end: date(18, 0))],
            calendar: calendar
        )

        XCTAssertEqual(days.count, 7)
        XCTAssertEqual(days.first?.date, date(15))
        XCTAssertEqual(days.map(\.hasMine), [true, false, false, false, false, false, false])
        XCTAssertEqual(days.map(\.hasPartner), [false, true, true, false, false, false, false])
        XCTAssertEqual(days.map(\.hasJoint), [false, false, false, true, false, false, false])
    }

    func testWeekStripEventEndingAtMidnightDoesNotSpillIntoNextDay() {
        let event = DateInterval(start: date(16, 22), end: date(17))
        XCTAssertTrue(WeekStripPolicy.overlaps(event, DateInterval(start: date(16), end: date(17))))
        XCTAssertFalse(WeekStripPolicy.overlaps(event, DateInterval(start: date(17), end: date(18))))
    }

    func testActivityFeedSectionsGroupByDayNewestFirst() {
        func item(_ id: String, _ at: Date) -> ActivityFeedItem {
            ActivityFeedItem(
                eventMirrorID: id,
                eventTitle: id,
                latestCommentAt: at,
                latestCommentBody: "",
                latestCommentAuthorMemberID: "_partner",
                commentCount: 1,
                unreadCount: 0
            )
        }

        let sections = ActivityFeedSectionPolicy.sections(
            [item("a", date(15, 9)), item("b", date(16, 21)), item("c", date(16, 8))],
            calendar: calendar
        )

        XCTAssertEqual(sections.map(\.dayStart), [date(16), date(15)])
        XCTAssertEqual(sections.map { $0.items.map(\.eventMirrorID) }, [["b", "c"], ["a"]])
    }

    func testEventDetailTimeCombinesStartAndEndOnOneLine() {
        let strings = ShareCalStrings(language: .english)
        let locale = Locale(identifier: "en_US_POSIX")

        let sameDay = EventDetailTimePolicy.text(startDate: date(16, 19, 30), endDate: date(16, 21, 30), isAllDay: false, strings: strings, locale: locale, calendar: calendar)
        XCTAssertTrue(sameDay.contains(" · "), sameDay)
        XCTAssertFalse(sameDay.contains(" – Jun"), sameDay)

        let allDay = EventDetailTimePolicy.text(startDate: date(16), endDate: date(17), isAllDay: true, strings: strings, locale: locale, calendar: calendar)
        XCTAssertTrue(allDay.hasSuffix(strings.allDay), allDay)
        XCTAssertFalse(allDay.contains("–"), allDay)
    }
}

final class DirectDistributionUpdatePolicyTests: XCTestCase {
    private let macOS27 = OperatingSystemVersion(majorVersion: 27, minorVersion: 2, patchVersion: 1)

    private func feed(
        build: Int = 42,
        downloadURL: String = "https://github.com/siliconhiker/OurDays/releases/download/v2.2/OurDays.dmg",
        minimumSystemVersion: String? = nil
    ) -> DirectDistributionUpdateFeed {
        DirectDistributionUpdateFeed(
            version: "2.2",
            build: build,
            downloadURL: URL(string: downloadURL)!,
            releaseNotesURL: nil,
            notesZh: "中文说明",
            notesEn: nil,
            minimumSystemVersion: minimumSystemVersion
        )
    }

    func testDecodesTheFeedTheReleaseScriptWrites() throws {
        let json = """
        {"version":"2.2","build":42,"downloadURL":"https://github.com/siliconhiker/OurDays/releases/download/v2.2/OurDays.dmg",
         "releaseNotesURL":"https://github.com/siliconhiker/OurDays/releases/tag/v2.2","notesZh":"修复","notesEn":"Fixes","minimumSystemVersion":"15.0"}
        """
        let decoded = try XCTUnwrap(DirectDistributionUpdatePolicy.decode(Data(json.utf8)))
        XCTAssertEqual(decoded.build, 42)
        XCTAssertEqual(decoded.minimumSystemVersion, "15.0")
    }

    func testRejectsFeedsThatPointAnywhereElse() {
        for url in ["http://github.com/x.dmg", "https://evil.example/OurDays.dmg", "https://github.com.evil.example/x.dmg"] {
            let json = #"{"version":"2.2","build":42,"downloadURL":"\#(url)"}"#
            XCTAssertNil(DirectDistributionUpdatePolicy.decode(Data(json.utf8)), url)
        }
        XCTAssertNil(DirectDistributionUpdatePolicy.decode(Data("not json".utf8)))
        XCTAssertNotNil(DirectDistributionUpdatePolicy.decode(Data(#"{"version":"2.2","build":42,"downloadURL":"https://ourdays.cn/mac/OurDays.dmg"}"#.utf8)))
    }

    func testOffersOnlyAHigherBuild() {
        XCTAssertNotNil(DirectDistributionUpdatePolicy.availableUpdate(feed: feed(build: 42), currentBuild: "41", systemVersion: macOS27))
        XCTAssertNil(DirectDistributionUpdatePolicy.availableUpdate(feed: feed(build: 41), currentBuild: "41", systemVersion: macOS27))
        XCTAssertNil(DirectDistributionUpdatePolicy.availableUpdate(feed: feed(build: 40), currentBuild: "41", systemVersion: macOS27))
        XCTAssertNil(DirectDistributionUpdatePolicy.availableUpdate(feed: feed(build: 42), currentBuild: nil, systemVersion: macOS27))
        XCTAssertNil(DirectDistributionUpdatePolicy.availableUpdate(feed: nil, currentBuild: "41", systemVersion: macOS27))
    }

    func testSkipsABuildThisMacCannotRun() {
        XCTAssertNil(DirectDistributionUpdatePolicy.availableUpdate(feed: feed(minimumSystemVersion: "28.0"), currentBuild: "41", systemVersion: macOS27))
        XCTAssertNotNil(DirectDistributionUpdatePolicy.availableUpdate(feed: feed(minimumSystemVersion: "27.2"), currentBuild: "41", systemVersion: macOS27))
        XCTAssertNotNil(DirectDistributionUpdatePolicy.availableUpdate(feed: feed(minimumSystemVersion: "garbage"), currentBuild: "41", systemVersion: macOS27))
    }

    func testPromptsOncePerNewBuild() {
        XCTAssertTrue(DirectDistributionUpdatePolicy.shouldPrompt(update: feed(build: 42), dismissedBuild: nil))
        XCTAssertFalse(DirectDistributionUpdatePolicy.shouldPrompt(update: feed(build: 42), dismissedBuild: 42))
        XCTAssertTrue(DirectDistributionUpdatePolicy.shouldPrompt(update: feed(build: 43), dismissedBuild: 42))
        XCTAssertFalse(DirectDistributionUpdatePolicy.shouldPrompt(update: nil, dismissedBuild: nil))
    }

    func testChecksAtMostEverySixHours() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertTrue(DirectDistributionUpdatePolicy.shouldCheck(lastCheckedAt: nil, now: now))
        XCTAssertFalse(DirectDistributionUpdatePolicy.shouldCheck(lastCheckedAt: now.addingTimeInterval(-3600), now: now))
        XCTAssertTrue(DirectDistributionUpdatePolicy.shouldCheck(lastCheckedAt: now.addingTimeInterval(-6 * 3600), now: now))
        XCTAssertTrue(DirectDistributionUpdatePolicy.shouldCheck(lastCheckedAt: now.addingTimeInterval(3600), now: now))
    }

    func testNotesFallBackToTheOtherLanguage() {
        XCTAssertEqual(DirectDistributionUpdatePolicy.notes(feed(), language: .chinese), "中文说明")
        XCTAssertEqual(DirectDistributionUpdatePolicy.notes(feed(), language: .english), "中文说明")
    }

    func testOnlyTheDirectBuildChecksForUpdates() {
        // Unit tests are built without DIRECT_DISTRIBUTION, like the App Store build.
        XCTAssertFalse(DirectDistribution.isEnabled)
    }
}
