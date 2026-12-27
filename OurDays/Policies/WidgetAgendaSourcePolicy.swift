import Foundation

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
