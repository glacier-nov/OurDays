import CloudKit
import CryptoKit
import Foundation
import SwiftData
import WidgetKit

/// Local negative evidence only. A quiet service does not prove that the
/// remote sender has finished, or that a timed-out operation did not land.
final class WidgetWriteFence {
    private let lock = NSLock()
    private var generation = UUID()
    private var active = 0

    var idleGeneration: UUID? { lock.withLock { active == 0 ? generation : nil } }

    func begin() {
        lock.withLock {
            active += 1
            generation = UUID()
        }
    }

    func end() {
        lock.withLock {
            active -= 1
            generation = UUID()
        }
    }
}

/// Sender's short-lived assertion about exactly the visible, timed mirrors.
/// The marker contains no calendar names, event IDs, titles or invitation text.
struct AgendaCoverage: Codable, Equatable {
    enum Failure: Error { case incomplete }
    static let lifetime: TimeInterval = 6 * 3600
    static let horizon: TimeInterval = 9 * 86400
    let owner: String
    let recipient: String
    let share: String
    let issued: Date
    let busyOnly: Bool
    let digest: Data?
    var withdrawn = false
    // Absent on the original wire format. Those grants only attest to events
    // ending after issuance and must never authorize a historical title.
    var previousDigest: Data?

    var expires: Date { issued.addingTimeInterval(Self.lifetime) }
    var range: Range<Date> { Self.bounds(issued, previous: previousDigest != nil) }

    private static func bounds(_ issued: Date, previous: Bool) -> Range<Date> {
        // Cover a local day including a clock rollback, using only mirrors
        // already allowed by the sender's selection and sharing windows.
        let start = previous ? issued.addingTimeInterval(-26 * 3600) : issued
        return start..<issued.addingTimeInterval(horizon)
    }

    static func fingerprint(_ mirrors: [EventMirror], owner: String, since: Date, busyOnly: Bool,
                            previous: Bool = false) throws -> Data {
        var rows: [String] = []
        var keys = Set<String>()
        let range = bounds(since, previous: previous)
        for mirror in mirrors {
            guard mirror.ownerMemberID == owner, !mirror.mirrorKey.isEmpty,
                  keys.insert(mirror.mirrorKey).inserted else { throw Failure.incomplete }
            guard mirror.deletedAt == nil, !mirror.isAllDay else { continue }
            guard mirror.startDate < mirror.endDate,
                  let visibility = EventVisibility(rawValue: mirror.visibilityRawValue),
                  visibility != .hidden else { throw Failure.incomplete }
            guard mirror.endDate > range.lowerBound && mirror.startDate < range.upperBound else { continue }
            guard !busyOnly || visibility == .busyOnly else { throw Failure.incomplete }
            let fields = [mirror.mirrorKey, mirror.sourceCalendarID,
                          String(mirror.startDate.timeIntervalSince1970.rounded()),
                          String(mirror.endDate.timeIntervalSince1970.rounded()),
                          visibility.rawValue, visibility == .busyOnly ? "" : mirror.title]
            rows.append(try JSONEncoder().encode(fields).base64EncodedString())
        }
        let text = (previous ? "previous-v1\n" : "") + rows.sorted().joined(separator: "\n")
        return Data(SHA256.hash(data: Data(text.utf8)))
    }

    func matches(_ mirrors: [EventMirror]) -> Bool {
        guard let digest, (try? Self.fingerprint(mirrors, owner: owner, since: issued, busyOnly: busyOnly)) == digest
        else { return false }
        guard let previousDigest else { return true }
        return (try? Self.fingerprint(mirrors, owner: owner, since: issued, busyOnly: busyOnly,
                                      previous: true)) == previousDigest
    }

    func unavailable(owner expected: String, recipient viewer: String, share current: String,
                     at now: Date) -> WidgetAgendaPolicy.Unavailable? {
        guard owner == expected, recipient == viewer, share == current, !share.isEmpty,
              issued <= now else { return .waiting }
        guard now < expires else { return .expired }
        if withdrawn { return .restricted }
        return digest == nil ? .waiting : nil
    }

    func snapshot(owner expected: String, recipient viewer: String, share current: String, at now: Date,
                  name: String, personal: [EventMirror], shared: [EventMirror],
                  invitations: [EventInvitation]) throws -> WidgetAgendaPolicy.Snapshot {
        guard let name = MemberIDPolicy.normalized(name), name != expected, name != viewer,
              unavailable(owner: expected, recipient: viewer, share: current, at: now) == nil, matches(shared),
              let items = WidgetAgendaSourcePolicy.items(
                  currentMemberID: viewer, partnerMemberID: expected,
                  visibleMirrors: personal + shared, visibleInvitations: invitations
              ) else { throw Failure.incomplete }
        // The latest end is the only possible previous event in any display
        // zone. Never export a list of historical events.
        var visible = items.filter { $0.start < range.upperBound && $0.end > now }
        if let previous = items.filter({ range.lowerBound < $0.end && $0.end <= now })
            .max(by: WidgetAgendaPolicy.endsFirst) {
            visible.append(previous)
        }
        return .init(partnerName: name, coverage: range, validUntil: expires, items: visible)
    }
}


// Sender only. Keep the selected rows independent of mutable SwiftData imports.
// A different device can originate the very same named record under its own
// calendar ID. Use that ID only for a proven adoption, never to match by title.
struct AdoptedAgendaSource {
    private let local: [EventMirror]
    private let selected: Set<String>
    // Copy identifiers before SwiftData upserts. A confirmed shadow binds a
    // record name but cannot attest to the calendar ID on another device.
    private var foreignIDs = [String: String]()
    private var pending = Set<String>()
    private let localCalendars: Set<String>

    private mutating func bind(_ copies: [EventMirror], keys: Set<String>) {
        let byKey = Dictionary(grouping: copies.filter { keys.contains($0.mirrorKey) }, by: \.mirrorKey)
        for row in local where keys.contains(row.mirrorKey) {
            let key = row.mirrorKey
            guard let hits = byKey[key], hits.count == 1, let first = hits.first,
                  first.ownerMemberID == row.ownerMemberID, first.cloudKitRecordName == key,
                  row.cloudKitRecordName == key, OwnRecordUploadFilterPolicy.hasSameContent(row, as: first),
                  let stable = row.stableKey, !stable.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            else { continue }
            let foreign = first.sourceCalendarID
            guard !foreign.isEmpty, foreign == foreign.trimmingCharacters(in: .whitespacesAndNewlines),
                  !localCalendars.contains(foreign) else { continue }
            foreignIDs[key] = foreign
        }
    }

    // Never replace the adoption read or retry a conflicting first observation.
    mutating func bindConfirmed(_ copies: [EventMirror]) {
        let keys = pending
        pending.removeAll()
        bind(copies, keys: keys)
    }

    init?(rows: [EventMirror], selected: Set<String>, owner: String, at issued: Date,
          kept: [String: String], adopted: Set<String>, confirmed: Set<String>,
          firstRead: [EventMirror], localCalendars: Set<String>) {
        let eligible = Set(kept.values).intersection(adopted.union(confirmed))
        guard !eligible.isEmpty else { return nil }
        let relevant = rows.filter {
            $0.deletedAt == nil && !$0.isAllDay && $0.startDate < issued.addingTimeInterval(AgendaCoverage.horizon)
                && $0.endDate > issued.addingTimeInterval(-26 * 3600)
        }
        guard relevant.contains(where: { eligible.contains($0.mirrorKey) }),
              relevant.allSatisfy({ $0.ownerMemberID == owner && selected.contains($0.sourceCalendarID) })
        else { return nil }
        self.selected = selected
        guard selected.isSubset(of: localCalendars) else { return nil }
        self.localCalendars = localCalendars
        self.local = CloudKitSharedDatabaseImportPolicy.identifiedMirrors(relevant, sharedOwnerID: owner)
        let bound = eligible.intersection(relevant.map(\.mirrorKey))
        bind(firstRead, keys: bound)
        pending = bound.intersection(confirmed).subtracting(adopted).subtracting(firstRead.map(\.mirrorKey))
    }

    func missingStableKeys(_ marker: AgendaCoverage, actual: [EventMirror], selected: Set<String>,
                           calendars: Set<String>, now: Date) throws -> Set<String> {
        var missing = Set<String>()
        guard self.selected == selected, selected.isSubset(of: calendars),
              !marker.withdrawn, marker.issued <= now, now < marker.expires,
              marker.previousDigest != nil, marker.matches(local)
        else { throw AgendaCoverage.Failure.incomplete }
        var unmatched = [String: EventMirror]()
        for row in local {
            guard unmatched.updateValue(row, forKey: row.mirrorKey) == nil
            else { throw AgendaCoverage.Failure.incomplete }
        }
        var changed = false
        for record in actual where record.deletedAt == nil && !record.isAllDay
            && record.endDate > marker.range.lowerBound && record.startDate < marker.range.upperBound {
            let key = record.mirrorKey
            guard let row = unmatched.removeValue(forKey: key),
                  record.ownerMemberID == marker.owner, record.cloudKitRecordName == key,
                  row.cloudKitRecordName == key,
                  OwnRecordUploadFilterPolicy.hasSameContent(row, as: record)
            else { throw AgendaCoverage.Failure.incomplete }
            if record.sourceCalendarID != row.sourceCalendarID {
                let foreign = record.sourceCalendarID
                guard let stable = row.stableKey, !stable.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                      !foreign.isEmpty, foreign == foreign.trimmingCharacters(in: .whitespacesAndNewlines),
                      !localCalendars.contains(foreign), !calendars.contains(foreign)
                else { throw AgendaCoverage.Failure.incomplete }
                if pending.contains(key) {
                    missing.insert(stable)
                } else if foreignIDs[key] != foreign {
                    throw AgendaCoverage.Failure.incomplete
                }
                changed = true
            }
        }
        guard unmatched.isEmpty, changed else { throw AgendaCoverage.Failure.incomplete }
        return missing
    }

    func reconcile(_ marker: AgendaCoverage, actual: [EventMirror], selected: Set<String>,
                   calendars: Set<String>, now: Date) throws -> AgendaCoverage {
        let missing = try missingStableKeys(marker, actual: actual, selected: selected, calendars: calendars, now: now)
        guard missing.isEmpty else { throw AgendaCoverage.Failure.incomplete }
        // Keep the wire format and both receiver checks, including calendar IDs.
        let digest = try AgendaCoverage.fingerprint(actual, owner: marker.owner, since: marker.issued,
                                                     busyOnly: marker.busyOnly)
        let previous = try AgendaCoverage.fingerprint(actual, owner: marker.owner, since: marker.issued,
                                                       busyOnly: marker.busyOnly, previous: true)
        return AgendaCoverage(owner: marker.owner, recipient: marker.recipient, share: marker.share,
                              issued: marker.issued, busyOnly: marker.busyOnly, digest: digest, previousDigest: previous)
    }
}

extension CloudKitCoupleSpaceService {
    private func markerID(_ zone: CKRecordZone.ID) -> CKRecord.ID {
        .init(recordName: "widget-coverage-v1", zoneID: zone)
    }

    func agendaShare(_ zone: CKRecordZone.ID, in database: CKDatabase) async throws -> String {
        let root = try await database.record(for: CloudKitShareHierarchyPolicy.rootRecordID(zoneID: zone))
        guard let share = root.share else { throw AgendaCoverage.Failure.incomplete }
        return share.recordID.recordName
    }

    func readCoverage(_ zone: CKRecordZone.ID) async throws -> AgendaCoverage {
        let record = try await sharedDatabase.record(for: markerID(zone))
        guard record.recordType == "AgendaCoverage",
              record.parent?.recordID == CloudKitShareHierarchyPolicy.rootRecordID(zoneID: zone),
              let data = record["payload"] as? Data else { throw AgendaCoverage.Failure.incomplete }
        return try JSONDecoder().decode(AgendaCoverage.self, from: data)
    }

    func saveCoverage(_ value: AgendaCoverage, stillCurrent: @MainActor () -> Bool) async throws {
        let id = markerID(zoneID)
        let record: CKRecord
        do {
            record = try await privateDatabase.record(for: id)
        } catch let error as CKError where error.code == .unknownItem {
            record = CKRecord(recordType: "AgendaCoverage", recordID: id)
        }
        if let data = record["payload"] as? Data,
           let prior = try? JSONDecoder().decode(AgendaCoverage.self, from: data) {
            guard prior.issued <= value.issued else { throw AgendaCoverage.Failure.incomplete }
            if prior.previousDigest == value.previousDigest,
               prior.share == value.share, prior.recipient == value.recipient,
               prior.owner == value.owner, prior.withdrawn == value.withdrawn,
               prior.digest == value.digest, prior.busyOnly == value.busyOnly,
               prior.expires.timeIntervalSince(value.issued) > AgendaCoverage.lifetime / 2 { return }
        }
        CloudKitShareHierarchyPolicy.attach(record, toShareRoot: CloudKitShareHierarchyPolicy.rootRecordID(zoneID: zoneID))
        record["payload"] = try JSONEncoder().encode(value) as CKRecordValue
        guard await stillCurrent() else { throw AgendaCoverage.Failure.incomplete }
        _ = try await privateDatabase.save(record)
    }
}

@MainActor
final class LiveAgenda {
    typealias Failure = AgendaCoverage.Failure
    static let shared: LiveAgenda? = {
        #if LOCAL_SIGNING || targetEnvironment(macCatalyst)
        return nil
        #else
        guard let store = AgendaShared.store else { return nil }
        return try? LiveAgenda(store: store) { WidgetCenter.shared.reloadTimelines(ofKind: AgendaShared.kind) }
        #endif
    }()

    struct Context: Equatable {
        let viewer: String
        let partner: String?
        let outgoing: Set<String>
        let blocked: Bool
        let changes: Int
        let selected: Set<String>
        let visibility: EventVisibility
        private(set) var language: AppLanguage
        private(set) var zones: CalendarDisplayZones?
        private let note: String
        private let syncedName: String?

        // Compare the underlying names, not a localized fallback or the
        // language-specific punctuation between a nickname and a note.
        var displayName: String? {
            let ids = MemberIDPolicy.normalizedList([viewer, partner ?? ""])
            let names = MemberIDPolicy.normalizedList([note, syncedName ?? ""])
            guard !names.contains(where: { ids.contains($0) }) else { return nil }
            let value = PairingSettingsPolicy.partnerStatusDisplayName(
                partnerNoteName: note, partnerSyncedDisplayName: syncedName,
                fallback: ShareCalStrings(language: language).partnerTitle, language: language
            )
            guard let name = MemberIDPolicy.normalized(value), name != viewer, name != partner else { return nil }
            return name
        }

        func sameSource(as other: Context) -> Bool {
            var adjusted = self
            adjusted.zones = other.zones
            adjusted.language = other.language
            return adjusted == other
        }

        var display: WidgetAgendaStore.Display { .init(language: language, zones: zones) }

        @MainActor init(_ settings: SettingsStore) {
            viewer = settings.currentMemberID
            partner = settings.partnerShareOwnerID
            outgoing = Set(settings.outgoingShareParticipantIDs)
            blocked = !settings.iCloudSharingEnabled || settings.acceptingShareOwnerID != nil || settings.pairingConflict != nil
            changes = settings.localPairingChangeCount
            selected = settings.selectedCalendarIDs
            visibility = settings.defaultVisibility
            language = settings.appLanguage
            zones = settings.calendarDisplayZones(viewer: .current)
            note = settings.partnerNoteName
            syncedName = settings.partnerSyncedDisplayName
        }
    }

    private let writer: WidgetAgendaStore.Publisher
    private var observed: Context?
    private var pending: UUID?
    private var published: AgendaCoverage?
    private var publishedInvitations: Data?

    // Independent of the file and request lifetime. Invalidation must not
    // forget a downgrade, even if the next request returns two matching reads.
    private struct Source: Hashable {
        let owner: String
        let recipient: String
        let share: String
    }
    private var latest: [Source: (marker: AgendaCoverage, conflicted: Bool)] = [:]

    init(store: WidgetAgendaStore, reload: @escaping () -> Void) throws {
        try FileManager.default.createDirectory(at: store.directory, withIntermediateDirectories: true)
        writer = try .init(store: store, reload: reload)
    }

    func invalidate(_ reason: WidgetAgendaPolicy.Unavailable = .waiting) {
        pending = nil
        observed = nil
        conceal(reason)
    }

    private func conceal(_ reason: WidgetAgendaPolicy.Unavailable) {
        published = nil
        publishedInvitations = nil
        // With no display a ticket cannot be issued. Never infer withdrawal
        // from an unavailable network, a partial read or a missing marker.
        let access: WidgetAgendaFeed.Access
        switch reason {
        case .unpaired: access = .unpaired
        case .restricted: access = .restricted
        default: access = .busyOnly
        }
        try? writer.reset(to: access, display: nil, reason: reason)
    }

    func observe(_ context: Context, at now: Date = .now, viewer: TimeZone = .current,
                 systemZoneChanged: Bool = false) {
        guard systemZoneChanged || observed != context || writer.requiresReset else { return }
        if !writer.requiresReset, let observed, observed.sameSource(as: context) {
            // Preserve the in-flight check as well: it may return a withdrawal.
            self.observed = context
            if published != nil {
                guard let name = context.displayName else { invalidate(); return }
                do { try writer.redisplay(context.display, at: now, viewer: viewer, partnerName: name) }
                catch { invalidate() }
            }
            return
        }
        invalidate(context.partner == nil ? .unpaired : context.blocked ? .restricted : .waiting)
        observed = context
    }

    /// Negative evidence is effective before the next await. Only a complete
    /// reconciliation can publish again, even if the display changes meanwhile.
    func receivedMirrors(_ rows: [EventMirror], id: UUID) {
        guard pending == id, let published, !published.matches(rows) else { return }
        conceal(.waiting)
    }

    @discardableResult
    func receivedCoverage(_ marker: AgendaCoverage?, id: UUID, at now: Date = .now,
                          stillCurrent: () -> Bool = { true }) -> Bool {
        guard pending == id else { return false }
        // Even the first read can report a downgrade before a sync fails.
        // Remember it as a veto only. Publishing still requires the verified
        // share root and both matching reads.
        if let marker, let context = observed, let partner = context.partner {
            let source = Source(owner: partner, recipient: context.viewer, share: marker.share)
            if latest[source] != nil || marker.withdrawn || marker.busyOnly || marker.digest == nil {
                _ = remember(marker, from: source, at: now)
            }
        }
        if published != nil, marker != published {
            conceal(marker?.withdrawn == true ? .restricted : .waiting)
        }
        // Cancellation or a write during either read prevents continuing
        // the sync, but cannot erase negative evidence for this request.
        return stillCurrent()
    }

    private func remember(_ marker: AgendaCoverage, from source: Source, at now: Date) -> Bool {
        guard marker.owner == source.owner, marker.recipient == source.recipient,
              !source.share.isEmpty, marker.share == source.share,
              marker.issued <= now, now < marker.expires else { return false }
        if let prior = latest[source] {
            guard marker.issued >= prior.marker.issued else { return false }
            if marker.issued == prior.marker.issued {
                guard !prior.conflicted, marker == prior.marker else {
                    latest[source] = (prior.marker, true)
                    return false
                }
                return true
            }
        }
        latest[source] = (marker, false)
        return true
    }

    func confirmCoverage(_ marker: AgendaCoverage, share: String, id: UUID, at now: Date) -> Bool {
        guard pending == id, let context = observed, let partner = context.partner else { return false }
        let source = Source(owner: partner, recipient: context.viewer, share: share)
        let reason = marker.unavailable(owner: partner, recipient: context.viewer, share: share, at: now)
        guard remember(marker, from: source, at: now), reason == nil else {
            invalidate(reason ?? .waiting)
            return false
        }
        return true
    }

    func revalidatePair(_ context: Context, id: UUID) {
        guard pending == id, observed?.sameSource(as: context) != true else { return }
        invalidate(context.partner == nil ? .unpaired : .waiting)
    }

    private static func invitationDigest(_ invitations: [EventInvitation]) throws -> Data {
        let rows = try invitations.filter { $0.statusRawValue == InvitationStatus.accepted.rawValue }.map { item in
            let fields = [item.id, item.creatorMemberID, item.inviteeMemberID, item.title,
                          String(item.startDate.timeIntervalSinceReferenceDate),
                          String(item.endDate.timeIntervalSinceReferenceDate),
                          String(item.isAllDay), item.createdLocalEventID ?? ""]
            return try JSONEncoder().encode(fields).base64EncodedString()
        }
        return Data(SHA256.hash(data: Data(rows.sorted().joined(separator: "\n").utf8)))
    }

    func receivedInvitations(_ invitations: [EventInvitation], id: UUID) {
        guard pending == id, let publishedInvitations,
              (try? Self.invitationDigest(invitations)) != publishedInvitations else { return }
        conceal(.waiting)
    }

    func begin(_ context: Context) -> UUID? {
        observe(context)
        guard !context.blocked, let partner = context.partner, context.outgoing == [partner] else { return nil }
        let id = UUID()
        pending = id
        return id
    }

    // Only a network interruption before pairing discovery may leave the last
    // validated file in place. Never renew its validity or restore an old file.
    func disconnected(_ id: UUID, context: Context, error: Error) {
        guard id == pending, observed?.sameSource(as: context) == true else { return }
        let code = (error as? CKError)?.code
        if code == .networkUnavailable || code == .networkFailure ||
            (error as? URLError)?.code == .notConnectedToInternet {
            pending = nil
        }
    }

    func abort(_ id: UUID) {
        if pending == id { invalidate() }
    }

    func publish(_ snapshot: WidgetAgendaPolicy.Snapshot, marker: AgendaCoverage, share: String, context: Context,
                 id: UUID, now: Date, viewer: TimeZone = .current, invitations: [EventInvitation] = []) throws {
        guard let observed, observed.sameSource(as: context), pending == id, let name = observed.displayName,
              snapshot.validUntil == marker.expires, snapshot.coverage == marker.range,
              confirmCoverage(marker, share: share, id: id, at: now)
        else { throw Failure.incomplete }
        let jointDigest = try Self.invitationDigest(invitations)
        let localized = WidgetAgendaPolicy.Snapshot(partnerName: name, coverage: snapshot.coverage,
                                                     validUntil: snapshot.validUntil, items: snapshot.items)
        try writer.reset(to: marker.busyOnly ? .busyOnly : .titles, display: observed.display)
        guard let ticket = writer.begin(),
              try writer.finish(ticket, with: .verified(localized, verifiedAt: now, revision: 1), at: now, viewer: viewer)
        else { throw Failure.incomplete }
        published = marker
        publishedInvitations = jointDigest
        pending = nil
    }

    func finish(_ id: UUID, settings: SettingsStore, cloud: CloudKitCoupleSpaceService,
                access: CalendarAccessService, started: Date, expectedDigest: Data?, previousDigest: Data?,
                adopted: AdoptedAgendaSource?, zone: CKRecordZone.ID, imported: [EventMirror], modelContext: ModelContext) async throws {
        guard let c = observed, let partner = c.partner, partner == zone.ownerName,
              let fence = cloud.widgetWrites.idleGeneration else { throw Failure.incomplete }
        func current() -> Bool {
            pending == id && observed?.sameSource(as: c) == true && Context(settings).sameSource(as: c)
                && cloud.widgetWrites.idleGeneration == fence
                && !Task.isCancelled
        }
        guard current(), try await cloud.fetchCurrentUserRecordID() == c.viewer, current() else { throw Failure.incomplete }
        let ownShare = try await cloud.agendaShare(cloud.zoneID, in: cloud.privateDatabase)
        guard current() else { throw Failure.incomplete }
        let busy = c.visibility == .busyOnly
        let readable = access.authorizationState().canReadEvents && !c.selected.isEmpty &&
            c.selected.isSubset(of: Set(access.calendars().map(\.id)))
        let digest = readable && c.visibility != .hidden ? expectedDigest : nil
        var marker = AgendaCoverage(owner: c.viewer, recipient: partner, share: ownShare, issued: started,
                                    busyOnly: busy, digest: digest,
                                    withdrawn: c.selected.isEmpty || c.visibility == .hidden,
                                    previousDigest: digest == nil ? nil : previousDigest)
        // An explicit withdrawal cannot rely on the receiver seeing zero rows.
        if digest == nil {
            try await cloud.saveCoverage(marker, stillCurrent: current)
            if marker.withdrawn && current() { invalidate(.restricted) }
            return
        }
        let scope = WidgetZoneBatch.Scope(viewer: c.viewer, partner: partner,
            outgoingParticipants: c.outgoing, incomingOwners: [zone.ownerName], hasConflict: c.blocked,
            calendars: c.selected, occurrenceWindows: [marker.range])
        let before = try? await cloud.readCoverage(zone)
        guard receivedCoverage(before, id: id, stillCurrent: current) else { throw Failure.incomplete }
        let batch = try await cloud.fetchWidgetZones(scope: scope, sharedZoneIDs: [zone])
        guard current() else { throw Failure.incomplete }
        let own = try batch.checkedMirrors(batch.personal, owner: c.viewer)
        if !marker.matches(own) {
            guard var adopted, access.authorizationState().canReadEvents else { throw Failure.incomplete }
            // Only a confirmed, retained name with a foreign calendar ID and
            // otherwise identical content can need a second private-zone read.
            let keys = try adopted.missingStableKeys(marker, actual: own, selected: c.selected,
                calendars: Set(access.calendars().map(\.id)), now: Date())
            if !keys.isEmpty {
                let second = try await cloud.fetchOwnEventMirrors(stableKeys: keys, currentMemberID: c.viewer)
                guard current(), access.authorizationState().canReadEvents else { throw Failure.incomplete }
                adopted.bindConfirmed(second)
            }
            marker = try adopted.reconcile(marker, actual: own, selected: c.selected,
                                           calendars: Set(access.calendars().map(\.id)), now: Date())
        }
        guard marker.matches(own) else { throw Failure.incomplete }
        let shared = try? batch.checkedMirrors(batch.shared, owner: partner)
        let invitations = try? batch.checkedInvitations(local: modelContext.fetch(FetchDescriptor<EventInvitation>()))
        if let shared, let invitations {
            receivedMirrors(shared, id: id)
            receivedInvitations(invitations, id: id)
        } else {
            conceal(.waiting)
        }
        // Publish our assertion even on the first exchange when the other
        // participant has not yet uploaded theirs.
        try await cloud.saveCoverage(marker, stillCurrent: current)
        guard current() else { throw Failure.incomplete }
        let after = try await cloud.readCoverage(zone)
        guard receivedCoverage(after, id: id, stillCurrent: current), let before, after == before,
              try await cloud.fetchCurrentUserRecordID() == c.viewer, current() else { throw Failure.incomplete }
        let share = try await cloud.agendaShare(zone, in: cloud.sharedDatabase)
        let now = Date()
        guard current(), now < marker.expires, access.authorizationState().canReadEvents else { throw Failure.incomplete }
        guard confirmCoverage(before, share: share, id: id, at: now) else { return }
        guard before.matches(imported), let shared, let invitations,
              try WidgetInvitationReconciliation.agrees(
                cloud: invitations, local: modelContext.fetch(FetchDescriptor<EventInvitation>())
              ) else { throw Failure.incomplete }
        let latestContext = Context(settings)
        guard let name = latestContext.displayName else { throw Failure.incomplete }
        let snapshot = try before.snapshot(owner: partner, recipient: c.viewer, share: share, at: now, name: name,
            personal: own, shared: shared, invitations: invitations)
        observe(latestContext, at: now)
        try publish(snapshot, marker: before, share: share, context: c, id: id, now: now, invitations: invitations)
    }
}
