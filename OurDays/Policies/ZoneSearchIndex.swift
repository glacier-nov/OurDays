import Foundation

/// System zones are the selectable values. Cities only supply additional search terms.
struct ZoneSearchIndex: Sendable {
    struct Row: Identifiable, Sendable {
        let zone: TimeZone
        let city: String
        let match: String?
        var id: String { zone.identifier }
    }

    struct Section: Identifiable, Sendable {
        let id: String
        let rows: [Row]
    }

    private struct Entry: Sendable {
        let row: Row
        let keys: [String]
    }

    let sections: [Section]
    private let entries: [Entry]

    // IANA backward links used by older OS releases. Only resolve a link
    // when the identifier supplied by the city export is absent on this OS.
    private static let links = [
        "Asia/Kathmandu": "Asia/Katmandu", "Asia/Kolkata": "Asia/Calcutta",
        "Asia/Yangon": "Asia/Rangoon", "Asia/Ho_Chi_Minh": "Asia/Saigon",
        "Europe/Kyiv": "Europe/Kiev", "America/Nuuk": "America/Godthab",
        "Pacific/Kanton": "Pacific/Enderbury", "Asia/Ulaanbaatar": "Asia/Ulan_Bator",
        "America/Argentina/Buenos_Aires": "America/Buenos_Aires",
        "America/Argentina/Catamarca": "America/Catamarca",
        "America/Argentina/Cordoba": "America/Cordoba",
        "America/Argentina/Jujuy": "America/Jujuy",
        "America/Argentina/Mendoza": "America/Mendoza",
        "America/Indiana/Indianapolis": "America/Indianapolis",
        "America/Kentucky/Louisville": "America/Louisville"
    ]

    static func loadCities(from bundle: Bundle = .main) -> String {
        guard let url = bundle.url(forResource: "ZoneCities", withExtension: "tsv"),
              let text = try? String(contentsOf: url, encoding: .utf8) else { return "" }
        return text
    }

    init(zones: [TimeZone], language: AppLanguage, cities: String) {
        var primary = [String: Row]()
        var terms = [Entry]()
        var groups = [String: [(String, Row)]]()
        let chinese = language == .chinese
        for zone in zones where primary[zone.identifier] == nil {
            let en = CalendarDisplayPreferences.representativeCity(for: zone, locale: AppLanguage.english.locale)
            let zh = CalendarDisplayPreferences.representativeCity(for: zone, locale: AppLanguage.chinese.locale)
            let pinyin = Self.pinyin(zh)
            let row = Row(zone: zone, city: chinese ? zh : en, match: nil)
            let sortKey = Self.key(chinese ? pinyin : en)
            let letter = sortKey.first.flatMap { $0.isASCII && $0.isLetter ? $0.uppercased() : nil } ?? "#"
            groups[letter, default: []].append((sortKey, row))
            primary[row.id] = row
            terms.append(Entry(row: row, keys: [en, zh, pinyin, row.id].map(Self.key)))
        }
        sections = groups.keys.sorted { $0 != "#" && ($1 == "#" || $0 < $1) }.map { letter in
            let sorted = groups[letter, default: []].sorted { ($0.0, $0.1.id) < ($1.0, $1.1.id) }
            return Section(id: letter, rows: sorted.map(\.1))
        }

        for (current, previous) in Self.links {
            if let row = primary[current] ?? primary[previous] {
                let missing = row.id == current ? previous : current
                if primary[missing] == nil {
                    primary[missing] = row
                    terms.append(Entry(row: row, keys: [Self.key(missing)]))
                }
            }
        }

        // Batch ICU conversions rather than creating a transliterator for every city.
        let records = cities.split(whereSeparator: \.isNewline).compactMap { line -> [Substring]? in
            let fields = line.split(separator: "\t", omittingEmptySubsequences: false)
            guard fields.count == 6, fields[1].count == 2, !fields[3].isEmpty else { return nil }
            return fields
        }
        let names = records.map { $0[4] }.joined(separator: "\n")
        let simplified = Self.simplified(names)
        let labels = simplified.components(separatedBy: "\n")
        let readings = Self.pinyin(simplified).components(separatedBy: "\n")
        let countries = Set(records.map { String($0[1]) })
        let localized = Dictionary(uniqueKeysWithValues: countries.map {
            ($0, language.locale.localizedString(forRegionCode: $0) ?? $0)
        })
        for (i, fields) in records.enumerated() {
            let identifier = String(fields[0])
            guard let base = primary[identifier] else { continue }
            let en = String(fields[3])
            let zh = labels.count == records.count ? labels[i] : String(fields[4])
            var keys = [Self.key(en)]
            if !zh.isEmpty {
                keys.append(Self.key(zh))
                if readings.count == records.count { keys.append(Self.key(readings[i])) }
            }
            if fields[5] != "-" {
                for alias in fields[5].split(separator: "|") { keys.append(Self.key(String(alias))) }
            }
            let country = String(fields[1])
            let region = String(fields[2])
            let area = region.allSatisfy(\.isLetter) && !region.isEmpty ? region + " · " : ""
            let place = (chinese && !zh.isEmpty ? zh : en) + " · " + area + (localized[country] ?? country)
            terms.append(Entry(row: Row(zone: base.zone, city: base.city, match: place), keys: keys))
        }
        entries = terms
    }

    func results(for query: String, at date: Date) -> [Row] {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let browse = sections.flatMap(\.rows)
        guard !text.isEmpty else { return browse }
        let utc = text.uppercased().replacingOccurrences(of: "−", with: "-")
        if utc == "UTC" || utc.hasPrefix("UTC+") || utc.hasPrefix("UTC-") {
            guard let seconds = Self.offset(utc) else { return [] }
            return browse.filter { $0.zone.secondsFromGMT(for: date) == seconds }
        }
        let needle = Self.key(Self.simplified(text))
        guard !needle.isEmpty else { return [] }
        var best = [String: (rank: Int, index: Int)]()
        for (i, entry) in entries.enumerated() {
            let id = entry.row.id
            let alias = entry.row.match == nil ? 0 : 1
            if let prior = best[id], prior.rank <= alias { continue }
            for key in entry.keys {
                let rank: Int
                if key == needle { rank = alias }
                else if key.hasPrefix(needle) { rank = 2 + alias }
                else if key.contains(needle) { rank = 4 + alias }
                else { continue }
                if rank < (best[id]?.rank ?? Int.max) { best[id] = (rank, i) }
                if rank == alias { break }
            }
        }
        return best.values.sorted { ($0.rank, $0.index) < ($1.rank, $1.index) }.map { entries[$0.index].row }
    }

    private static func key(_ name: String) -> String {
        let plain = name.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive],
                                 locale: Locale(identifier: "en_US_POSIX"))
        return plain.filter { $0.isLetter || $0.isNumber }
    }

    private static func simplified(_ text: String) -> String {
        text.applyingTransform(StringTransform("Traditional-Simplified"), reverse: false) ?? text
    }

    private static func pinyin(_ text: String) -> String {
        text.applyingTransform(.mandarinToLatin, reverse: false) ?? text
    }

    private static func offset(_ utc: String) -> Int? {
        if utc == "UTC" { return 0 }
        let parts = utc.dropFirst(4).split(separator: ":", omittingEmptySubsequences: false)
        guard (1...2).contains(parts.count), (1...2).contains(parts[0].count),
              parts.allSatisfy({ $0.allSatisfy { $0.isASCII && $0.isNumber } }),
              let hours = Int(parts[0]), hours <= 14 else { return nil }
        var minutes = 0
        if parts.count == 2 {
            guard parts[1].count == 2, let value = Int(parts[1]), value < 60 else { return nil }
            minutes = value
        }
        return (hours * 60 + minutes) * (utc.hasPrefix("UTC-") ? -60 : 60)
    }
}
