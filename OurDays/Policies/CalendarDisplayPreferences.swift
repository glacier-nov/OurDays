import Foundation

/// Local presentation only. The viewer's zone is always supplied by the device.
struct CalendarDisplayZones: Equatable {
    let viewer: TimeZone
    let partner: TimeZone
    let viewerCity: String
    let partnerCity: String

    func differenceInMinutes(at date: Date) -> Int {
        (partner.secondsFromGMT(for: date) - viewer.secondsFromGMT(for: date)) / 60
    }
}

struct CalendarDisplayPreferences: Codable {
    var isEnabled = false
    private var partnerIdentifier: String?
    private var viewerCities: [String: String] = [:]
    private var partnerCities: [String: String] = [:]

    var partnerZone: TimeZone? {
        partnerIdentifier.flatMap { TimeZone(identifier: $0) }
    }

    func usesDualZoneDay(_ mode: CalendarMode) -> Bool {
        mode == .day && isEnabled && partnerZone != nil
    }

    // Some systems list both spellings. Keep the saved identifier and any
    // custom city associated with it, including after switching regions.
    func selectableZones(_ identifiers: [String]) -> [TimeZone] {
        let legacy = "Asia/Katmandu"
        let current = "Asia/Kathmandu"
        let keepLegacy = partnerIdentifier == legacy ||
            (partnerIdentifier != current && partnerCities[legacy] != nil && partnerCities[current] == nil)
        let omit = identifiers.contains(legacy) && identifiers.contains(current)
            ? (keepLegacy ? current : legacy) : nil
        return identifiers.compactMap { $0 == omit ? nil : TimeZone(identifier: $0) }
    }

    mutating func selectPartnerZone(_ zone: TimeZone) {
        partnerIdentifier = zone.identifier
        isEnabled = true
    }

    mutating func clearPartner() {
        isEnabled = false
        partnerIdentifier = nil
        partnerCities = [:]
    }

    enum Member { case viewer, partner }

    // Keep intermediate spaces during typing. Only trim a name at display time.
    subscript(member: Member, zone: TimeZone) -> String {
        get {
            let cities = member == .viewer ? viewerCities : partnerCities
            return cities[zone.identifier] ?? ""
        }
        set {
            let name = newValue.isEmpty ? nil : newValue
            switch member {
            case .viewer: viewerCities[zone.identifier] = name
            case .partner: partnerCities[zone.identifier] = name
            }
        }
    }

    func zones(viewer: TimeZone, locale: Locale) -> CalendarDisplayZones? {
        guard isEnabled, let partner = partnerZone else { return nil }
        func city(_ member: Member, _ zone: TimeZone) -> String {
            let name = self[member, zone].trimmingCharacters(in: .whitespacesAndNewlines)
            return name.isEmpty ? Self.representativeCity(for: zone, locale: locale) : name
        }
        return CalendarDisplayZones(
            viewer: viewer, partner: partner,
            viewerCity: city(.viewer, viewer), partnerCity: city(.partner, partner)
        )
    }

    static func representativeCity(for zone: TimeZone, locale: Locale) -> String {
        guard zone.identifier.contains("/"), !zone.identifier.hasPrefix("Etc/") else { return zone.identifier }
        let formatter = Date.FormatStyle(locale: locale, timeZone: zone).timeZone(.exemplarLocation)
        let city = Date.now.formatted(formatter)
        return city.isEmpty ? zone.identifier : city
    }

    static func utcOffset(for zone: TimeZone, at date: Date) -> String {
        let minutes = zone.secondsFromGMT(for: date) / 60
        let sign = minutes < 0 ? "−" : "+"
        return String(format: "UTC%@%02d:%02d", sign, abs(minutes) / 60, abs(minutes) % 60)
    }
}
