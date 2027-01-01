import Foundation

/// App side only. The caller supplies imported mirrors and visible invitations
/// for this incoming share, independent of the viewer’s own upload settings.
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
        let invitations = PartnerScopedDataPolicy.scoped(
            visibleInvitations, currentMemberID: viewer, partnerID: partner
        ).filter {
            !$0.isAllDay && $0.startDate < $0.endDate &&
                ($0.creatorMemberID == partner || $0.inviteeMemberID == partner)
        }
        let joint = JointSchedulePolicy.jointEvents(
            from: invitations, currentMemberID: viewer, partnerMemberID: partner
        )
        // Use the calendar's classification. An invitation's local event ID
        // cannot establish which busy block on the other device is a copy.
        let ordinary = JointSchedulePolicy.ordinaryMirrors(mirrors, excluding: joint)
        // A shared invitation can contain a title even when the other
        // calendar only shares busy blocks. Do not use it to unmask them.
        var result = joint.map { event in
            let disclosed = mirrors.contains {
                $0.ownerMemberID == partner && $0.visibility != .busyOnly &&
                    $0.title == event.title && $0.startDate == event.startDate && $0.endDate == event.endDate
            }
            return WidgetAgendaPolicy.Item(title: disclosed ? event.title : nil, start: event.startDate, end: event.endDate)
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
