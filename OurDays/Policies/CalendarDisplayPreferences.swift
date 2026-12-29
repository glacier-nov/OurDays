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

/// The zone a member told the other one about, and when they last confirmed it.
struct ZoneReport: Codable, Equatable {
    /// A report nobody confirmed for longer than this no longer counts as current.
    static let staleAfter: TimeInterval = 7 * 24 * 60 * 60
    /// The time that says sharing was turned off. A stopped report is never fresh, so it is
    /// handled everywhere as one nobody confirms any more.
    static let stoppedAt = Date(timeIntervalSince1970: 0)

    let identifier: String
    let reportedAt: Date

    /// The last zone shared before sharing was turned off.
    static func stopped(_ identifier: String) -> ZoneReport {
        ZoneReport(identifier: identifier, reportedAt: stoppedAt)
    }

    var isStopped: Bool { reportedAt == Self.stoppedAt }

    /// Nil when this system doesn't know the identifier.
    var zone: TimeZone? { TimeZone(identifier: identifier) }

    /// A time ahead of this device's clock counts as fresh.
    func isFresh(now: Date) -> Bool {
        !isStopped && now.timeIntervalSince(reportedAt) <= Self.staleAfter
    }
}

/// How the partner's zone on this device relates to what they reported. For display only:
/// the zone in effect (`partnerZone`) never changes just because time passes.
enum PartnerZoneStatus: Equatable {
    enum Missing: Equatable {
        case neverReported
        case expired(TimeZone)
        /// They turned sharing off; this is the last zone they shared.
        case stopped(TimeZone)
    }

    case synced(reportedAt: Date)
    /// My own choice is shown instead; `reported` is where they are, nil when that is
    /// unknown or no longer current, `partnerStopped` when that is because they turned it off.
    case overridden(reported: TimeZone?, partnerStopped: Bool = false)
    case notSynced(Missing)

    enum Reminder: Equatable { case push, shareSheet }

    /// How the partner can be asked to sync; nil when there is no need to, and until both
    /// of us share, when they have no switch to turn on.
    func reminder(mutualSharing: Bool) -> Reminder? {
        guard mutualSharing else { return nil }
        return switch self {
        case .synced, .overridden: nil
        // Their app may be too old for the push, or they never turned following on.
        case .notSynced(.neverReported): .shareSheet
        case .notSynced(.expired), .notSynced(.stopped): .push
        }
    }
}

/// The partner's zone follows their reports (calendar-ux-fixes decision 0008). What I
/// choose myself is either an override, while a fresh report says otherwise, or a
/// fallback until one arrives. Without an override a fresh report always clears my
/// choice, so `partnerZone` can prefer the choice without looking at the time.
struct CalendarDisplayPreferences: Codable {
    /// On unless I turn it off: a day without a time difference looks as it always did.
    var isEnabled = true
    /// The zone I chose for the partner.
    private var partnerIdentifier: String?
    // Optional: settings saved before these existed must still decode.
    private(set) var partnerReport: ZoneReport?
    private var overridesPartnerReport: Bool?
    private var viewerCities: [String: String] = [:]
    private var partnerCities: [String: String] = [:]

    var manualPartnerZone: TimeZone? {
        partnerIdentifier.flatMap { TimeZone(identifier: $0) }
    }

    /// The zone in effect for the partner.
    var partnerZone: TimeZone? {
        manualPartnerZone ?? partnerReport?.zone
    }

    private var isOverriding: Bool {
        overridesPartnerReport == true && manualPartnerZone != nil
    }

    private func freshReportedZone(now: Date) -> TimeZone? {
        partnerReport.flatMap { $0.isFresh(now: now) ? $0.zone : nil }
    }

    func partnerZoneStatus(now: Date) -> PartnerZoneStatus {
        let fresh = freshReportedZone(now: now)
        // A choice next to a fresh report without an override only happens when this
        // device's clock went back; calling it an override keeps the way out visible.
        if isOverriding || (manualPartnerZone != nil && fresh != nil) {
            return .overridden(reported: fresh, partnerStopped: partnerReport?.isStopped == true)
        }
        guard let report = partnerReport, let zone = report.zone else { return .notSynced(.neverReported) }
        if report.isStopped { return .notSynced(.stopped(zone)) }
        return fresh == nil ? .notSynced(.expired(zone)) : .synced(reportedAt: report.reportedAt)
    }

    // Some systems list both spellings. Keep the selected identifier and any
    // custom city associated with it, including after switching regions.
    func selectableZones(_ identifiers: [String], selected: TimeZone?, for member: Member) -> [TimeZone] {
        let legacy = "Asia/Katmandu"
        let current = "Asia/Kathmandu"
        let cities = member == .viewer ? viewerCities : partnerCities
        let keepLegacy = selected?.identifier == legacy ||
            (selected?.identifier != current && cities[legacy] != nil && cities[current] == nil)
        let omit = identifiers.contains(legacy) && identifiers.contains(current)
            ? (keepLegacy ? current : legacy) : nil
        return identifiers.compactMap { $0 == omit ? nil : TimeZone(identifier: $0) }
    }

    mutating func selectPartnerZone(_ zone: TimeZone, now: Date = .now) {
        isEnabled = true
        let matchesReport = partnerReport?.zone?.identifier == zone.identifier
        partnerIdentifier = matchesReport ? nil : zone.identifier
        overridesPartnerReport = !matchesReport && freshReportedZone(now: now) != nil
    }

    /// Back to what the partner reports.
    mutating func restorePartnerSync() {
        partnerIdentifier = nil
        overridesPartnerReport = nil
    }

    /// Takes a report read from the partner's profile. Returns whether anything changed.
    @discardableResult
    mutating func adoptPartnerReport(_ report: ZoneReport, now: Date) -> Bool {
        guard report != partnerReport else { return false }
        partnerReport = report
        guard let zone = report.zone else { return true }
        // An override ends when they really are where I put them. A fallback ends with the
        // first fresh report; an old one, read for the first time, must not replace it.
        let choiceIsOver = isOverriding
            ? manualPartnerZone?.identifier == zone.identifier
            : report.isFresh(now: now)
        if choiceIsOver { restorePartnerSync() }
        return true
    }

    /// Pairing runs this too, so it leaves my own switch alone.
    mutating func clearPartner() {
        restorePartnerSync()
        partnerReport = nil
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
