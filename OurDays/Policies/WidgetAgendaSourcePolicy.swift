import Foundation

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
