import XCTest

final class ZoneSearchIndexTests: XCTestCase {
    private let london = "Europe/London"
    private let shanghai = "Asia/Shanghai"

    private func index(_ ids: [String], _ cities: String = "", language: AppLanguage = .english) -> ZoneSearchIndex {
        ZoneSearchIndex(zones: ids.compactMap(TimeZone.init(identifier:)), language: language, cities: cities)
    }

    func testBundledSearchAndRepresentativeCities() throws {
        let start = Date()
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "ZoneCities", withExtension: "tsv"))
        let data = try String(contentsOf: url, encoding: .utf8)
        XCTAssertFalse(data.isEmpty)
        let zones = CalendarDisplayPreferences().selectableZones(
            TimeZone.knownTimeZoneIdentifiers, selected: nil, for: .partner
        )
        let system = ZoneSearchIndex(zones: zones, language: .chinese)
        let ready = Date()
        let picker = system.addingCities(data)
        let built = Date()
        let rows = picker.sections.flatMap(\.rows)
        XCTAssertEqual(rows.map(\.id), system.sections.flatMap(\.rows).map(\.id))
        for term in ["上海", "Shanghai", "shang"] {
            XCTAssertEqual(system.results(for: term, at: start).first?.id, shanghai, term)
        }
        XCTAssertEqual(rows.first(where: { $0.city == "上海" })?.id, shanghai)
        XCTAssertEqual(Set(rows.map(\.id)), Set(zones.map(\.identifier)))
        XCTAssertEqual(rows.count, zones.count)
        XCTAssertTrue(picker.sections.first(where: { $0.id == "S" })?.rows.contains { $0.id == shanghai } == true)
        XCTAssertTrue(picker.sections.first(where: { $0.id == "L" })?.rows.contains { $0.id == london } == true)
        let queries = [
            (shanghai, ["上海", "SHANGHAI", " shang ", "Asia/Shanghai", "北京", "杭州", "Haikou", "海口", "Hangzhou"]),
            (london, ["伦敦", "LONDON", "lun dun", "Edinburgh", "爱丁堡", "愛丁堡", "aidingbao"]),
            ("America/New_York", ["New York", "New_York", "new-york"]),
            ("America/Sao_Paulo", ["Sao Paulo", "São Paulo"])
        ]
        let queryStart = Date()
        for (zone, terms) in queries {
            for term in terms {
                let results = picker.results(for: term, at: start)
                XCTAssertEqual(results.first?.id, zone, term)
                XCTAssertEqual(results.count, Set(results.map(\.id)).count, term)
            }
        }
        let elapsed = Date().timeIntervalSince(queryStart)
        print("ZONE_PERF cities_bytes", data.utf8.count, "system_s", ready.timeIntervalSince(start),
              "build_s", built.timeIntervalSince(start),
              "queries_s", elapsed, "count", queries.reduce(0) { $0 + $1.1.count })
        XCTAssertTrue(picker.results(for: "海口", at: start).first?.match?.contains("海口") == true)
        XCTAssertTrue(["Asia/Kolkata", "Asia/Calcutta"].contains(picker.results(for: "Mumbai", at: start).first?.id ?? ""))
        let cambridge = picker.results(for: "Cambridge", at: start)
        let required: Set<String> = [london, "America/New_York", "America/Toronto"]
        XCTAssertTrue(required.isSubset(of: Set(cambridge.map(\.id))))
        XCTAssertEqual(Set(cambridge.filter { required.contains($0.id) }.compactMap(\.match)).count, 3)
        let source = Set(data.split(whereSeparator: \.isNewline).compactMap { $0.split(separator: "\t").first.map(String.init) })
        print("ZONE_MISSING", source.subtracting(rows.map(\.id)).sorted())
    }

    func testSearchRanksExactAliasBeforePartialAndNeverCreatesExtraZones() {
        let cities = """
        Europe/London\tGB\tSCT\tShangrila\t\t-
        Asia/Shanghai\tCN\t31\tShang\t\t-
        Europe/London\tGB\tSCT\tShang Hill\t\t-
        """
        let picker = index([london, shanghai], cities)
        XCTAssertEqual(picker.results(for: "shang", at: .now).map(\.id), [shanghai, london])
        XCTAssertNil(picker.results(for: "Shanghai", at: .now).first?.match)
        XCTAssertEqual(picker.sections.map(\.id), ["L", "S"])
        XCTAssertEqual(picker.results(for: " ", at: .now).map(\.id), [london, shanghai])
        XCTAssertTrue(picker.results(for: "no-such-city", at: .now).isEmpty)
    }

    func testMinuteBoundaryOnlyInvalidatesOffsetSearches() throws {
        let transition = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-03-29T01:00:00Z"))
        let before = transition.addingTimeInterval(-1)
        typealias Request = ZoneSearchIndex.Request
        for term in ["Haikou", "海口", "aidingbao", london, "Etc/UTC"] {
            XCTAssertEqual(Request(query: term, at: before), Request(query: term, at: transition))
            XCTAssertNil(Request(query: term, at: transition).minute)
        }
        XCTAssertNotEqual(Request(query: "Haikou", at: before), Request(query: "London", at: before))
        for term in ["UTC", "utc +1", "UTC−05:00"] {
            XCTAssertNotEqual(Request(query: term, at: before), Request(query: term, at: transition))
            XCTAssertEqual(Request(query: term, at: transition), Request(query: term, at: transition.addingTimeInterval(59)))
        }
    }

    func testCompleteSystemQueriesDoNotWaitForCityAliases() throws {
        let system = index([shanghai, london, "Asia/Singapore"])
        let full = system.addingCities("Asia/Shanghai\tCN\t\tHaikou\t海口\t-\r\n")
        let now = Date()
        for term in ["UTC+8", "UTC+08:00", "UTC−05:00", "UTC+14:30", " asia/SHANGHAI "] {
            let initial = try XCTUnwrap(system.systemResults(for: term, at: now))
            XCTAssertEqual(initial.map(\.id), full.results(for: term, at: now).map(\.id))
        }
        for term in ["Haikou", "Asia/Sh", "海口"] {
            XCTAssertNil(system.systemResults(for: term, at: now))
            XCTAssertEqual(full.results(for: term, at: now).first?.id, shanghai)
        }
    }

    func testNamesWithVariantsAndSameCountryAmbiguity() {
        let cities = """
        America/Los_Angeles\tUS\t\tBerkeley\t伯克利\t柏克萊
        Europe/Moscow\tRU\tMoscow\tTroitsk\t\t-
        Asia/Yekaterinburg\tRU\tChelyabinsk\tTroitsk\t\t-
        """
        let picker = index(["America/Los_Angeles", "Europe/Moscow", "Asia/Yekaterinburg"], cities)
        for query in ["柏克萊", "柏克莱"] {
            XCTAssertEqual(picker.results(for: query, at: .now).first?.id, "America/Los_Angeles")
        }
        let hits = picker.results(for: "Troitsk", at: .now)
        XCTAssertEqual(Set(hits.compactMap(\.match)).count, 2)
    }

    func testExactIdentifiersKeepOffsetSigns() {
        let picker = index(["Etc/GMT-1", "Etc/GMT+1"])
        for id in ["Etc/GMT+1", "Etc/GMT-1"] {
            XCTAssertEqual(picker.results(for: id.lowercased(), at: .now).map(\.id), [id])
        }
    }

    func testMissingOrMalformedResourceKeepsSystemSelection() {
        for data in ["", "bad\tdata\nNo/Zone\tAA\tA\tTestTown\t\t-"] {
            let picker = index([london, shanghai], data)
            XCTAssertEqual(picker.results(for: "London", at: .now).first?.id, london)
            XCTAssertTrue(picker.results(for: "TestTown", at: .now).isEmpty)
            XCTAssertEqual(picker.results(for: "上海", at: .now).first?.id, shanghai)
        }
    }

    func testOffsetQueriesUseOneInstantIncludingSeasonalTransitions() throws {
        let ny = "America/New_York"
        let picker = index([london, ny, "Atlantic/Reykjavik", "Asia/Kathmandu", "Asia/Kolkata",
                            shanghai, "Asia/Singapore", "America/St_Johns", "Pacific/Kiritimati", "Pacific/Pago_Pago"])
        let formatter = ISO8601DateFormatter()
        for (iso, id, before, after) in [
            ("2026-03-29T01:00:00Z", london, "UTC+0", "UTC+1"),
            ("2026-10-25T01:00:00Z", london, "UTC+1", "UTC"),
            ("2026-03-08T07:00:00Z", ny, "UTC−05:00", "UTC-4"),
            ("2026-11-01T06:00:00Z", ny, "UTC-4", "UTC-5")
        ] {
            let t = try XCTUnwrap(formatter.date(from: iso))
            XCTAssertTrue(picker.results(for: before, at: t.addingTimeInterval(-1)).contains { $0.id == id })
            XCTAssertFalse(picker.results(for: before, at: t).contains { $0.id == id })
            XCTAssertTrue(picker.results(for: after, at: t).contains { $0.id == id })
        }
        let winter = try XCTUnwrap(formatter.date(from: "2026-12-31T12:00:00Z"))
        func ids(_ query: String) -> Set<String> { Set(picker.results(for: query, at: winter).map(\.id)) }
        XCTAssertEqual(ids("UTC+00:00"), [london, "Atlantic/Reykjavik"])
        XCTAssertEqual(ids("UTC+8"), ids("utc+08:00"))
        XCTAssertEqual(ids("UTC+8"), [shanghai, "Asia/Singapore"])
        XCTAssertEqual(ids("UTC +8"), [shanghai, "Asia/Singapore"])
        XCTAssertEqual(ids("UTC+05:30"), ["Asia/Kolkata"])
        XCTAssertEqual(ids("UTC+5:45"), ["Asia/Kathmandu"])
        XCTAssertEqual(ids("UTC−03:30"), ["America/St_Johns"])
        XCTAssertEqual(ids("UTC+14"), ["Pacific/Kiritimati"])
        XCTAssertEqual(ids("UTC-11"), ["Pacific/Pago_Pago"])
        for invalid in ["UTC+", "UTC--5", "UTC+8:60", "UTC+05:", "UTC+05:3", "UTC+123", "UTC-99", "UTC+14:30"] {
            XCTAssertTrue(ids(invalid).isEmpty, invalid)
        }
    }

    func testLegacyZoneAndUserLabelSurviveSearchSelectionAndRestore() throws {
        var settings = CalendarDisplayPreferences()
        let legacy = try XCTUnwrap(TimeZone(identifier: "Asia/Katmandu"))
        settings[.partner, legacy] = "Home"
        settings[.viewer, legacy] = "Work"
        settings.selectPartnerZone(legacy)
        let zones = settings.selectableZones(
            ["Asia/Katmandu", "Asia/Kathmandu", london], selected: settings.partnerZone, for: .partner
        )
        let picker = ZoneSearchIndex(zones: zones, language: .english,
                                     cities: "Asia/Kathmandu\tNP\t3\tPatan\t\t-")
        let hit = try XCTUnwrap(picker.results(for: "Patan", at: .now).first)
        XCTAssertEqual(hit.id, legacy.identifier)
        XCTAssertEqual(picker.results(for: "Asia/Kathmandu", at: .now).first?.id, legacy.identifier)
        settings.selectPartnerZone(try XCTUnwrap(TimeZone(identifier: london)))
        settings.selectPartnerZone(hit.zone)
        settings.isEnabled = false
        let restored = try JSONDecoder().decode(CalendarDisplayPreferences.self, from: JSONEncoder().encode(settings))
        XCTAssertFalse(restored.isEnabled)
        XCTAssertEqual(restored.partnerZone, legacy)
        XCTAssertEqual(restored[.partner, legacy], "Home")
        XCTAssertEqual(restored[.viewer, legacy], "Work")
    }
}
