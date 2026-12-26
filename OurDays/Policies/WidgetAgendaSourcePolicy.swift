import Foundation

/// Local negative evidence only. A quiet service does not prove that the
/// remote sender has finished, or that a timed-out operation did not land.
final class WidgetWriteFence {
    private let lock = NSLock()
    private var generation = UUID()
    private var active = 0
    private var observed: (upload: UUID, generation: UUID?)?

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

    // An upload seen before or during a write cannot certify a later read,
    // even if the next sync retries with the same upload identifier.
    func observe(_ version: WidgetUploadReceipt.Version) {
        lock.withLock {
            if observed?.upload != version.upload {
                observed = (version.upload, active == 0 ? generation : nil)
            }
        }
    }

    func allows(_ version: WidgetUploadReceipt.Version) -> Bool {
        lock.withLock {
            active == 0 && observed?.upload == version.upload && observed?.generation == generation
        }
    }
}

/// App side only. The caller supplies selected mirrors and visible invitations
/// for the verified pair across the entire coverage interval, not a UI page.
/// Invitation IDs use the creator's vocabulary, so pair scope is checked upstream.
enum WidgetAgendaSourcePolicy {
    static func items(
        currentMemberID: String, partnerMemberID: String?,
        visibleMirrors: [EventMirror], visibleInvitations: [EventInvitation]
    ) -> [WidgetAgendaPolicy.Item]? {
        guard let viewer = MemberIDPolicy.normalized(currentMemberID),
              let partner = MemberIDPolicy.normalized(partnerMemberID),
              viewer != partner, viewer != MemberIDPolicy.unknownPartnerID, viewer != MemberIDPolicy.unsyncedMemberID,
              partner != MemberIDPolicy.unknownPartnerID, partner != MemberIDPolicy.unsyncedMemberID
        else { return nil }

        let mirrors = CalendarMirrorVisibilityPolicy.memberMirrors(
            visibleMirrors, currentMemberID: viewer, partnerShareOwnerID: partner
        ).filter { mirror in
            guard let visibility = EventVisibility(rawValue: mirror.visibilityRawValue) else { return false }
            return visibility != .hidden && mirror.deletedAt == nil && !mirror.isAllDay
                && mirror.startDate < mirror.endDate
        }
        let invitations = visibleInvitations.filter { !$0.isAllDay && $0.startDate < $0.endDate }
        let joint = JointSchedulePolicy.jointEvents(
            from: invitations, currentMemberID: viewer, partnerMemberID: partner
        )
        // Include both members when checking whether a busy copy is unique,
        // then discard the viewer's personal events before counting.
        let ordinary = JointSchedulePolicy.ordinaryMirrors(
            mirrors, excluding: joint, dayInvitations: invitations
        )
        var result = joint.map {
            WidgetAgendaPolicy.Item(title: $0.title, start: $0.startDate, end: $0.endDate)
        }
        for mirror in ordinary where mirror.ownerMemberID == partner {
            result.append(.init(
                title: mirror.visibility == .busyOnly ? nil : mirror.title,
                start: mirror.startDate, end: mirror.endDate
            ))
        }
        return result
    }
}

/// In-memory verification contract, not a CloudKit schema. A future source
/// must invalidate its previous version BEFORE writing and independently
/// confirm each step (including successful no-ops) after the last retry.
/// Never synthesize these confirmations from the downloaded records.
struct WidgetUploadReceipt {
    struct Version: Equatable {
        let scope: WidgetAgendaHost.Scope
        let revision: UInt64
        let upload: UUID
    }

    enum Step: CaseIterable {
        case authorizedCalendars, overlappingOccurrences, saves, deletions
        case invitationRetries, personalSnapshot, sharedSnapshot
    }

    // Synthetic writer only. No persisted last-known answer: a new process
    // must establish a new upload before it can answer a reader's challenge.
    struct Writer {
        private var revision: UInt64 = 0
        private var active: Version?
        private var completed = Set<Step>()

        mutating func invalidate() {
            active = nil
            completed.removeAll()
        }

        mutating func begin(_ scope: WidgetAgendaHost.Scope) -> Version? {
            invalidate()
            guard scope.isValid, revision < UInt64.max else { return nil }
            revision += 1
            active = Version(scope: scope, revision: revision, upload: UUID())
            return active
        }

        mutating func acknowledge(_ step: Step, for version: Version) {
            guard active == version else { return }
            completed.insert(step)
        }

        func confirm(_ ticket: WidgetAgendaFeed.Ticket) -> Confirmation? {
            guard let active, completed.count == Step.allCases.count else { return nil }
            return Confirmation(ticket: ticket, version: active)
        }
    }

    struct Confirmation {
        let ticket: WidgetAgendaFeed.Ticket
        let version: Version
    }

    // Capture values, never the importer's mutable model references.
    // These comparisons are for synthetic host validation only. Do not
    // serialize titles, IDs or per-calendar inventories into a shared store.
    struct Contents: Equatable {
        private enum Row: Hashable {
            case mirror(String, String, String, Date, Date, Date, Bool, String, String, Date?)
            case invitation(String, String, String, String, Date, Date, Bool, String, Date, Date, String?)
        }
        private let rows: Set<Row>
        fileprivate let unique: Bool

        init(mirrors: [EventMirror], invitations: [EventInvitation]) {
            var result = Set<Row>()
            for item in mirrors {
                result.insert(.mirror(item.ownerMemberID, item.mirrorKey, item.sourceCalendarID,
                                      item.occurrenceStartDate, item.startDate, item.endDate, item.isAllDay,
                                      item.visibilityRawValue, item.title, item.deletedAt))
            }
            for item in invitations {
                result.insert(.invitation(item.id, item.creatorMemberID, item.inviteeMemberID, item.title,
                                          item.startDate, item.endDate, item.isAllDay, item.statusRawValue,
                                          item.createdAt, item.updatedAt, item.createdLocalEventID))
            }
            rows = result
            unique = result.count == mirrors.count + invitations.count
        }
    }

    let version: Version
    var completed: [Step: Version]
    var verifiedAt: Date
    var validUntil: Date
    let mirrorCoverage: Range<Date>
    var invitationCoverage: Range<Date>
    let expected: Contents

    func matches(scope: WidgetAgendaHost.Scope, before: Version, after: Version, at now: Date,
                 mirrors: [EventMirror], invitations: [EventInvitation]) -> Bool {
        guard scope.isValid, version.scope == scope, version.revision > 0,
              before == version, after == version,
              Step.allCases.allSatisfy({ completed[$0] == version }),
              verifiedAt <= now, now < validUntil,
              scope.occurrenceWindows.contains(where: { $0.contains(now) }),
              mirrorCoverage.contains(now), invitationCoverage.contains(now),
              expected.unique else { return false }
        return expected == Contents(mirrors: mirrors, invitations: invitations)
    }
}

/// One instance per app process. Reconcile on every identity or permission
/// change, before starting a read and again after the last suspension point.
/// No SwiftData objects or authority identifiers cross into the extension.
@MainActor
final class WidgetAgendaHost {
    typealias Store = WidgetAgendaStore
    typealias Ticket = WidgetAgendaFeed.Ticket

    /// Supplied by the paired source, never inferred from the viewer's own
    /// sharing preferences. Change epoch on re-pair or source replacement.
    struct Scope: Equatable {
        let viewer: String
        let partner: String
        let epoch: UUID
        let outgoingParticipants: Set<String>
        let incomingOwners: Set<String>
        let hasConflict: Bool
        let calendars: Set<String>
        let occurrenceWindows: [Range<Date>]
        let busyOnly: Bool

        var isValid: Bool {
            func known(_ id: String) -> Bool {
                MemberIDPolicy.normalized(id) == id && id.hasPrefix("_") && id.count > 1
            }
            return known(viewer) && known(partner) && viewer != partner
                && !hasConflict && outgoingParticipants == [partner] && incomingOwners == [partner]
                && !calendars.isEmpty && calendars.allSatisfy { MemberIDPolicy.normalized($0) == $0 }
                && !occurrenceWindows.isEmpty && occurrenceWindows.allSatisfy { !$0.isEmpty }
        }
    }

    enum Authority: Equatable {
        case unpaired, restricted, unknown
        /// Requires both directions of the resolved pairing and no conflict.
        case paired(Scope)
    }

    /// Only a reconciled replacement can carry coverage. Both intervals
    /// include events already running at their lower bound. Never pass the
    /// enclosing interval of disjoint windows, a UI day or a raw zone delta.
    struct Replacement {
        let scope: Scope
        let revision: UInt64
        let verifiedAt: Date
        let validUntil: Date
        let partnerName: String
        let personalRead: ZoneReadQuality
        let sharedRead: ZoneReadQuality
        let mirrorCoverage: Range<Date>
        let invitationCoverage: Range<Date>
        let mirrors: [EventMirror]
        let invitations: [EventInvitation]
    }

    enum Read {
        case offline, noSource, incomplete
        case complete(Replacement)
    }

    private let writer: Store.Publisher
    private var authority: Authority?
    private var pending: Ticket?
    private var latestRevision: UInt64?
    private var observed: WidgetUploadReceipt.Version?
    private var pairingChanges: Int?
    private var retiredEpochs = Set<UUID>()

    init(store: Store, reload: @escaping () -> Void) throws {
        writer = try Store.Publisher(store: store, reload: reload)
    }

    /// Scene changes and both sync paths share this observation. Checking a
    /// live version never renews a lease or publishes data on its own.
    func observe(_ value: Authority, upload: WidgetUploadReceipt.Version?,
                 pairingChanges: Int, display: Store.Display) throws -> Bool {
        if let previous = observed,
           self.pairingChanges != pairingChanges || value == .unpaired {
            retiredEpochs.insert(previous.scope.epoch)
            observed = nil
        }
        self.pairingChanges = pairingChanges
        guard case .paired(let scope) = value else {
            try reconcile(value, display: display)
            return false
        }
        guard let upload, upload.scope == scope, scope.isValid, upload.revision > 0,
              !retiredEpochs.contains(scope.epoch) else {
            try reconcile(.unknown, display: display)
            return false
        }
        if let previous = observed, upload != previous {
            if previous.scope.epoch != scope.epoch {
                retiredEpochs.insert(previous.scope.epoch)
            } else if upload.revision <= previous.revision {
                // A restarted sender must advance the revision or rotate the
                // epoch. Never reinterpret a conflicting UUID as a new write.
                try reconcile(.unknown, display: display)
                return false
            }
        }
        // One reset retires the old payload and outstanding ticket before
        // any await, including a version change at identical permissions.
        try reconcile(value, display: display, forceReset: upload != observed)
        observed = upload
        return true
    }

    func isPending(_ ticket: Ticket) -> Bool { pending == ticket }

    /// No implicit renewal on a retry or presentation change.
    func reconcile(_ newValue: Authority, display: Store.Display, forceReset: Bool = false) throws {
        guard forceReset || newValue != authority || writer.requiresReset else { return }
        authority = nil
        pending = nil
        latestRevision = nil
        switch newValue {
        case .unpaired: try writer.reset(to: .unpaired, display: nil)
        case .restricted: try writer.reset(to: .restricted, display: nil)
        case .paired(let scope) where scope.isValid:
            try writer.reset(to: scope.busyOnly ? .busyOnly : .titles, display: display)
        case .unknown, .paired:
            try writer.reset(to: .busyOnly, display: nil)
        }
        authority = newValue
    }

    func redisplay(_ display: Store.Display, at now: Date, viewer: TimeZone) throws {
        guard case .paired(let scope) = authority, scope.isValid else { return }
        try writer.redisplay(display, at: now, viewer: viewer)
    }

    func begin() -> Ticket? {
        guard case .paired(let scope) = authority, scope.isValid else { return nil }
        pending = writer.begin()
        return pending
    }

    @discardableResult
    func finish(_ ticket: Ticket, with result: Read, current: Authority, at now: Date) throws -> Bool {
        guard pending == ticket, case .paired(let scope) = authority else { return false }
        guard authority == current else {
            // Invalidate even if the change notification has not arrived yet.
            authority = nil
            pending = nil
            try writer.reset(to: .restricted, display: nil)
            return false
        }
        pending = nil
        let update: Store.Publisher.Update
        switch result {
        case .offline: update = .offline
        case .noSource: update = .noSource
        case .incomplete: update = .incomplete
        case .complete(let batch):
            guard batch.scope == scope,
                  observed.map({ $0.scope == scope && $0.revision == batch.revision }) ?? true else {
                return try writer.finish(ticket, with: .incomplete, at: now)
            }
            guard latestRevision.map({ batch.revision > $0 }) ?? true else {
                return try writer.finish(ticket, with: .offline, at: now)
            }
            latestRevision = batch.revision
            guard let snapshot = Self.project(batch, at: now) else {
                return try writer.finish(ticket, with: .incomplete, at: now)
            }
            update = .verified(snapshot, verifiedAt: batch.verifiedAt, revision: batch.revision)
        }
        return try writer.finish(ticket, with: update, at: now)
    }

    private static func project(_ batch: Replacement, at now: Date) -> WidgetAgendaPolicy.Snapshot? {
        let scope = batch.scope
        let start = max(batch.mirrorCoverage.lowerBound, batch.invitationCoverage.lowerBound)
        guard batch.personalRead.isComplete(account: scope.viewer, expected: .personal),
              batch.sharedRead.isComplete(account: scope.viewer, expected: .shared(owner: scope.partner))
        else { return nil }

        // Never promise a free interval across an authorization gap. An event
        // already in progress may have started in a different authorized window.
        var frontier = now
        for window in scope.occurrenceWindows.sorted(by: { $0.lowerBound < $1.lowerBound }) {
            guard window.lowerBound <= frontier else { break }
            frontier = max(frontier, window.upperBound)
        }
        let end = min(batch.mirrorCoverage.upperBound, batch.invitationCoverage.upperBound, frontier)
        guard start <= now, now < end, batch.verifiedAt <= now,
              let name = MemberIDPolicy.normalized(batch.partnerName),
              name != scope.viewer, name != scope.partner else { return nil }

        // A contradictory or unrecognized record must not turn into a
        // confirmed empty calendar. Resolve tombstones before this boundary.
        var keys: [String: Set<String>] = [:]
        var mirrors: [EventMirror] = []
        for mirror in batch.mirrors {
            let owner = mirror.ownerMemberID
            guard owner == scope.viewer || owner == scope.partner,
                  !mirror.mirrorKey.isEmpty, keys[owner, default: []].insert(mirror.mirrorKey).inserted else { return nil }
            guard mirror.deletedAt == nil, !mirror.isAllDay else { continue }
            guard let visibility = EventVisibility(rawValue: mirror.visibilityRawValue),
                  mirror.startDate < mirror.endDate else { return nil }
            guard visibility != .hidden, mirror.startDate < end, start < mirror.endDate else { continue }
            if owner == scope.partner {
                guard scope.calendars.contains(mirror.sourceCalendarID),
                      scope.occurrenceWindows.contains(where: { $0.contains(mirror.occurrenceStartDate) })
                else { return nil }
            }
            mirrors.append(mirror)
        }

        // The app's day view also accepts creator-local aliases. The widget
        // needs canonical, pair-scoped invitations from the importer first.
        var ids = Set<String>()
        var invitations: [EventInvitation] = []
        for invite in batch.invitations {
            guard !invite.id.isEmpty, ids.insert(invite.id).inserted,
                  let status = InvitationStatus(rawValue: invite.statusRawValue) else { return nil }
            guard status == .accepted, !invite.isAllDay else { continue }
            guard invite.startDate < invite.endDate else { return nil }
            guard invite.startDate < end, start < invite.endDate else { continue }
            guard !invite.needsCloudKitUpload,
                  Set([invite.creatorMemberID, invite.inviteeMemberID]) == Set([scope.viewer, scope.partner])
            else { return nil }
            invitations.append(invite)
        }
        guard let items = WidgetAgendaSourcePolicy.items(
            currentMemberID: scope.viewer, partnerMemberID: scope.partner,
            visibleMirrors: mirrors, visibleInvitations: invitations
        ) else { return nil }
        return .init(partnerName: name, coverage: start..<end,
                     validUntil: min(batch.validUntil, end), items: items)
    }
}

/// The imported models may have been changed in place by SwiftData or a
/// pending local response. Only publish the same decision we actually read.
enum WidgetInvitationReconciliation {
    static func agrees(cloud: [EventInvitation], local: [EventInvitation]) -> Bool {
        var byID: [String: EventInvitation] = [:]
        for item in local {
            guard !item.needsCloudKitUpload, !item.id.isEmpty,
                  byID.updateValue(item, forKey: item.id) == nil else { return false }
        }
        for item in cloud {
            guard let saved = byID.removeValue(forKey: item.id),
                  saved.creatorMemberID == item.creatorMemberID,
                  saved.inviteeMemberID == item.inviteeMemberID,
                  saved.statusRawValue == item.statusRawValue, saved.updatedAt == item.updatedAt,
                  saved.createdAt == item.createdAt, saved.createdLocalEventID == item.createdLocalEventID,
                  saved.startDate == item.startDate, saved.endDate == item.endDate,
                  saved.isAllDay == item.isAllDay, saved.title == item.title else { return false }
        }
        // A local accepted invitation missing from the zone may be a deletion
        // or a decision awaiting upload. Neither proves an empty schedule.
        return byID.values.allSatisfy {
            guard let status = InvitationStatus(rawValue: $0.statusRawValue) else { return false }
            return status != .accepted
        }
    }
}
