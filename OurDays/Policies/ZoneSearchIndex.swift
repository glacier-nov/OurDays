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
        let searchable: String

        init(row: Row, keys: [String]) {
            self.row = row
            self.keys = keys
            searchable = keys.joined(separator: "\t")
        }
    }

    let sections: [Section]
    private var entries: [Entry]
    private let language: AppLanguage

    // IANA backward links used by older OS releases. Only resolve a link
    // when the identifier supplied by the city export is absent on this OS.
    private static let links = [
        "Asia/Kathmandu": "Asia/Katmandu", "Asia/Kolkata": "Asia/Calcutta",
        "Asia/Yangon": "Asia/Rangoon", "Asia/Ho_Chi_Minh": "Asia/Saigon",
        "Europe/Kyiv": "Europe/Kiev", "America/Nuuk": "America/Godthab",
        "Atlantic/Faroe": "Atlantic/Faeroe", "Africa/Asmara": "Africa/Asmera",
        "Pacific/Pohnpei": "Pacific/Ponape", "Pacific/Chuuk": "Pacific/Truk",
        "Pacific/Kanton": "Pacific/Enderbury", "Asia/Ulaanbaatar": "Asia/Ulan_Bator",
        "America/Argentina/Buenos_Aires": "America/Buenos_Aires",
        "America/Argentina/Catamarca": "America/Catamarca",
        "America/Argentina/Cordoba": "America/Cordoba",
        "America/Argentina/Jujuy": "America/Jujuy",
        "America/Argentina/Mendoza": "America/Mendoza",
        "America/Indiana/Indianapolis": "America/Indianapolis",
        "America/Kentucky/Louisville": "America/Louisville"
    ]

    init(zones: [TimeZone], language: AppLanguage, cities: String = "") {
        self.language = language
        var primary = [String: Row]()
        var terms = [Entry]()
        var secondary = [Entry]()
        var groups = [String: [(key: String, priority: Int, row: Row)]]()
        let chinese = language == .chinese
        for zone in zones where primary[zone.identifier] == nil {
            let en = CalendarDisplayPreferences.representativeCity(for: zone, locale: AppLanguage.english.locale)
            let zh = Self.simplified(CalendarDisplayPreferences.representativeCity(for: zone, locale: AppLanguage.chinese.locale))
            let pinyin = Self.pinyin(zh)
            let row = Row(zone: zone, city: chinese ? zh : en, match: nil)
            let sortKey = Self.key(chinese ? pinyin : en)
            let letter = sortKey.first.flatMap { $0.isASCII && $0.isLetter ? $0.uppercased() : nil } ?? "#"
            primary[row.id] = row
            // System aliases may share an exemplar city (e.g. Chongqing and Shanghai).
            // Break ties in favor of the ID naming that city, without dropping saved IDs.
            let entry = Entry(row: row, keys: [en, zh, pinyin, row.id].map(Self.key))
            let suffix = row.id.split(separator: "/").last.map(String.init) ?? row.id
            let preferred = Self.key(suffix) == Self.key(en)
            groups[letter, default: []].append((sortKey, preferred ? 0 : 1, row))
            if preferred { terms.append(entry) }
            else { secondary.append(entry) }
        }
        sections = groups.keys.sorted { $0 != "#" && ($1 == "#" || $0 < $1) }.map { letter in
            let sorted = groups[letter, default: []].sorted {
                ($0.key, $0.priority, $0.row.id) < ($1.key, $1.priority, $1.row.id)
            }
            return Section(id: letter, rows: sorted.map(\.row))
        }

        terms += secondary
        for (current, previous) in Self.links.sorted(by: { $0.key < $1.key }) {
            if let row = primary[current] ?? primary[previous] {
                let missing = row.id == current ? previous : current
                if primary[missing] == nil {
                    primary[missing] = row
                    terms.append(Entry(row: row, keys: [Self.key(missing)]))
                }
            }
        }

        entries = terms
        if !cities.isEmpty { appendCities(cities) }
    }

    /// Keep the original section order and row identities while the city data loads.
    func addingCities(_ cities: String) -> Self {
        var copy = self
        copy.appendCities(cities)
        return copy
    }

    private mutating func appendCities(_ cities: String) {
        guard !cities.isEmpty, !Task.isCancelled else { return }
        let chinese = language == .chinese
        var primary = Dictionary(uniqueKeysWithValues: sections.flatMap(\.rows).map { ($0.id, $0) })
        for (current, previous) in Self.links {
            if primary[current] == nil { primary[current] = primary[previous] }
            if primary[previous] == nil { primary[previous] = primary[current] }
        }
        // Batch ICU conversions rather than creating a transliterator for every city.
        let lines = Self.simplified(cities).replacingOccurrences(of: "\r", with: "")
        let records = lines.components(separatedBy: "\n").compactMap { line -> [String]? in
            let fields = line.components(separatedBy: "\t")
            guard fields.count == 6, fields[1].count == 2, !fields[3].isEmpty else { return nil }
            return fields
        }
        guard !Task.isCancelled else { return }
        let names = records.map { $0[4] }.joined(separator: "\n")
        let readings = Self.pinyin(names).components(separatedBy: "\n")
        guard !Task.isCancelled else { return }
        let countries = Set(records.map { $0[1] })
        let localized = Dictionary(uniqueKeysWithValues: countries.map {
            ($0, language.locale.localizedString(forRegionCode: $0) ?? $0)
        })
        for (i, fields) in records.enumerated() {
            if i.isMultiple(of: 128), Task.isCancelled { return }
            let identifier = fields[0]
            guard let base = primary[identifier] else { continue }
            let en = fields[3]
            let zh = fields[4]
            var keys = [Self.key(en)]
            if !zh.isEmpty {
                keys.append(Self.key(zh))
                if readings.count == records.count { keys.append(Self.key(readings[i])) }
            }
            if fields[5] != "-" {
                for alias in fields[5].split(separator: "|") { keys.append(Self.key(String(alias))) }
            }
            let country = fields[1]
            let region = fields[2]
            let area = !region.isEmpty ? region + " · " : ""
            let place = (chinese && !zh.isEmpty ? zh : en) + " · " + area + (localized[country] ?? country)
            entries.append(Entry(row: Row(zone: base.zone, city: base.city, match: place), keys: keys))
        }
    }

    /// Only an offset filter can gain or lose matches when the clock changes.
    struct Request: Equatable {
        let query: String
        let minute: Int?

        init(query: String, at date: Date) {
            self.query = query
            minute = ZoneSearchIndex.utcFilter(query) == nil ? nil : Int(date.timeIntervalSinceReferenceDate / 60)
        }
    }

    private static func utcFilter(_ text: String) -> String? {
        let utc = text.uppercased().filter { !$0.isWhitespace }.replacingOccurrences(of: "−", with: "-")
        return utc == "UTC" || utc.hasPrefix("UTC+") || utc.hasPrefix("UTC-") ? utc : nil
    }

    /// A non-nil result is complete even before the supplemental cities have loaded.
    func systemResults(for query: String, at date: Date) -> [Row]? {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return sections.flatMap(\.rows) }
        if text.contains("/"), let exact = sections.lazy.flatMap(\.rows).first(where: { $0.id.caseInsensitiveCompare(text) == .orderedSame }) {
            return [exact]
        }
        if let utc = Self.utcFilter(text) {
            guard let seconds = Self.offset(utc) else { return [] }
            return sections.flatMap(\.rows).filter { $0.zone.secondsFromGMT(for: date) == seconds }
        }
        return nil
    }

    func results(for query: String, at date: Date) -> [Row] {
        if let rows = systemResults(for: query, at: date) { return rows }
        let needle = Self.key(Self.simplified(query))
        guard !needle.isEmpty else { return [] }
        var best = [String: (rank: Int, index: Int)]()
        for (i, entry) in entries.enumerated() {
            if i.isMultiple(of: 128), Task.isCancelled { return [] }
            // Most cities will not match. Check the normalized keys together first.
            guard entry.searchable.range(of: needle, options: .literal) != nil else { continue }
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
        if plain.hasPrefix("etc/gmt") { return plain }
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
        let total = (hours * 60 + minutes) * (utc.hasPrefix("UTC-") ? -60 : 60)
        return (-43_200...50_400).contains(total) ? total : nil
    }
}
