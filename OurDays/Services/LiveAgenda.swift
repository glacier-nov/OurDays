import CloudKit
import CryptoKit
import Foundation
import SwiftData
import WidgetKit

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

    var expires: Date { issued.addingTimeInterval(Self.lifetime) }
    var range: Range<Date> { issued..<issued.addingTimeInterval(Self.horizon) }

    static func fingerprint(_ mirrors: [EventMirror], owner: String, since: Date, busyOnly: Bool) throws -> Data {
        var rows: [String] = []
        var keys = Set<String>()
        let end = since.addingTimeInterval(horizon)
        for mirror in mirrors {
            guard mirror.ownerMemberID == owner, !mirror.mirrorKey.isEmpty,
                  keys.insert(mirror.mirrorKey).inserted else { throw Failure.incomplete }
            guard mirror.deletedAt == nil, !mirror.isAllDay else { continue }
            guard mirror.startDate < mirror.endDate,
                  let visibility = EventVisibility(rawValue: mirror.visibilityRawValue),
                  visibility != .hidden else { throw Failure.incomplete }
            guard mirror.endDate > since && mirror.startDate < end else { continue }
            guard !busyOnly || visibility == .busyOnly else { throw Failure.incomplete }
            let fields = [mirror.mirrorKey, mirror.sourceCalendarID,
                          String(mirror.startDate.timeIntervalSince1970.rounded()),
                          String(mirror.endDate.timeIntervalSince1970.rounded()),
                          visibility.rawValue, visibility == .busyOnly ? "" : mirror.title]
            rows.append(try JSONEncoder().encode(fields).base64EncodedString())
        }
        return Data(SHA256.hash(data: Data(rows.sorted().joined(separator: "\n").utf8)))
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
              unavailable(owner: expected, recipient: viewer, share: current, at: now) == nil, let digest,
              try Self.fingerprint(shared, owner: owner, since: issued, busyOnly: busyOnly) == digest,
              let items = WidgetAgendaSourcePolicy.items(
                  currentMemberID: viewer, partnerMemberID: expected,
                  visibleMirrors: personal + shared, visibleInvitations: invitations
              ) else { throw Failure.incomplete }
        let visible = items.filter { $0.start < range.upperBound && $0.end > range.lowerBound }
        return .init(partnerName: name, coverage: range, validUntil: expires, items: visible)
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
            if prior.share == value.share, prior.recipient == value.recipient,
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
        let language: AppLanguage
        let zones: CalendarDisplayZones?
        let name: String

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
            name = settings.partnerStatusDisplayName
        }
    }

    private let writer: WidgetAgendaStore.Publisher
    private var observed: Context?
    private var pending: UUID?

    init(store: WidgetAgendaStore, reload: @escaping () -> Void) throws {
        try FileManager.default.createDirectory(at: store.directory, withIntermediateDirectories: true)
        writer = try .init(store: store, reload: reload)
    }

    func invalidate(_ reason: WidgetAgendaPolicy.Unavailable = .waiting) {
        pending = nil
        observed = nil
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

    func observe(_ context: Context) {
        guard observed != context || writer.requiresReset else { return }
        invalidate(context.partner == nil ? .unpaired : context.blocked ? .restricted : .waiting)
        observed = context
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
        guard id == pending, observed == context else { return }
        let code = (error as? CKError)?.code
        if code == .networkUnavailable || code == .networkFailure ||
            (error as? URLError)?.code == .notConnectedToInternet {
            pending = nil
        }
    }

    func abort(_ id: UUID) {
        if pending == id { invalidate() }
    }

    func publish(_ snapshot: WidgetAgendaPolicy.Snapshot, busyOnly: Bool, context: Context,
                 id: UUID, now: Date) throws {
        guard observed == context, pending == id else { throw Failure.incomplete }
        try writer.reset(to: busyOnly ? .busyOnly : .titles, display: .init(language: context.language, zones: context.zones))
        guard let ticket = writer.begin(),
              try writer.finish(ticket, with: .verified(snapshot, verifiedAt: now, revision: 1), at: now)
        else { throw Failure.incomplete }
        pending = nil
    }

    func finish(_ id: UUID, settings: SettingsStore, cloud: CloudKitCoupleSpaceService,
                access: CalendarAccessService, started: Date, expectedDigest: Data?,
                zone: CKRecordZone.ID, modelContext: ModelContext) async throws {
        guard let c = observed, let partner = c.partner, partner == zone.ownerName,
              let fence = cloud.widgetWrites.idleGeneration else { throw Failure.incomplete }
        func current() -> Bool {
            pending == id && observed == c && Context(settings) == c && cloud.widgetWrites.idleGeneration == fence
                && !Task.isCancelled
        }
        guard current(), try await cloud.fetchCurrentUserRecordID() == c.viewer else { throw Failure.incomplete }
        let ownShare = try await cloud.agendaShare(cloud.zoneID, in: cloud.privateDatabase)
        let busy = c.visibility == .busyOnly
        let readable = access.authorizationState().canReadEvents && !c.selected.isEmpty &&
            c.selected.isSubset(of: Set(access.calendars().map(\.id)))
        let digest = readable && c.visibility != .hidden ? expectedDigest : nil
        let marker = AgendaCoverage(owner: c.viewer, recipient: partner, share: ownShare, issued: started,
                                    busyOnly: busy, digest: digest,
                                    withdrawn: c.selected.isEmpty || c.visibility == .hidden)
        // An explicit withdrawal cannot rely on the receiver seeing zero rows.
        if digest == nil {
            try await cloud.saveCoverage(marker, stillCurrent: current)
            if marker.withdrawn && current() { invalidate(.restricted) }
            return
        }
        let scope = WidgetAgendaHost.Scope(viewer: c.viewer, partner: partner, epoch: id,
            outgoingParticipants: c.outgoing, incomingOwners: [zone.ownerName], hasConflict: c.blocked,
            calendars: c.selected, occurrenceWindows: [marker.range], busyOnly: busy)
        let before = try? await cloud.readCoverage(zone)
        guard current(), let batch = try await cloud.fetchWidgetZones(scope: scope, sharedZoneIDs: [zone]),
              current() else { throw Failure.incomplete }
        let own = try batch.checkedMirrors(batch.personal, owner: c.viewer)
        guard try AgendaCoverage.fingerprint(own, owner: c.viewer, since: started, busyOnly: busy) == digest
        else { throw Failure.incomplete }
        // Publish our assertion even on the first exchange when the other
        // participant has not yet uploaded theirs.
        try await cloud.saveCoverage(marker, stillCurrent: current)
        guard let before, try await cloud.readCoverage(zone) == before,
              try await cloud.fetchCurrentUserRecordID() == c.viewer else { throw Failure.incomplete }
        let share = try await cloud.agendaShare(zone, in: cloud.sharedDatabase)
        let now = Date()
        guard current(), now < marker.expires, access.authorizationState().canReadEvents else { throw Failure.incomplete }
        if let reason = before.unavailable(owner: partner, recipient: c.viewer, share: share, at: now) {
            invalidate(reason)
            return
        }
        let invitations = try batch.checkedInvitations(local: modelContext.fetch(FetchDescriptor<EventInvitation>()))
        let snapshot = try before.snapshot(owner: partner, recipient: c.viewer, share: share, at: now, name: c.name,
            personal: own, shared: batch.checkedMirrors(batch.shared, owner: partner), invitations: invitations)
        try publish(snapshot, busyOnly: before.busyOnly, context: c, id: id, now: now)
    }
}
