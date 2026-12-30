import XCTest

final class ActivityFeedPolicyTests: XCTestCase {
    private let me = "me"
    private let partner = "you"

    func testGroupsCommentsByEventSortedByLatestCommentDescending() {
        let mirrors = [mirror(id: "A", title: "Dinner"), mirror(id: "B", title: "Movie")]
        let comments = [
            comment(event: "A", author: me, body: "see you", at: 100),
            comment(event: "A", author: partner, body: "running late", at: 300),
            comment(event: "B", author: partner, body: "tonight?", at: 200),
        ]

        let items = ActivityFeedPolicy.items(
            comments: comments,
            mirrors: mirrors,
            invitations: [],
            currentMemberID: me,
            lastSeenActivityAt: nil
        )

        XCTAssertEqual(items.map(\.eventMirrorID), ["A", "B"])
        XCTAssertEqual(items[0].eventTitle, "Dinner")
        XCTAssertEqual(items[0].commentCount, 2)
        XCTAssertEqual(items[0].latestCommentBody, "running late")
        XCTAssertEqual(items[0].latestCommentAuthorMemberID, partner)
        XCTAssertEqual(items[1].eventMirrorID, "B")
    }

    func testThreadOfAWithdrawnEventIsNeitherListedNorCounted() {
        let withdrawn = mirror(id: "A", title: "Dinner").withdrawn(at: Date(timeIntervalSince1970: 400))
        let comments = [comment(event: "A", author: partner, body: "hi", at: 300)]

        XCTAssertTrue(ActivityFeedPolicy.items(
            comments: comments, mirrors: [withdrawn], invitations: [], currentMemberID: me, lastSeenActivityAt: nil
        ).isEmpty)
        XCTAssertEqual(ActivityFeedPolicy.unreadCount(
            comments: comments, mirrors: [withdrawn], invitations: [], currentMemberID: me, lastSeenActivityAt: nil
        ), 0)
    }

    func testUnreadCountsPartnerCommentsNewerThanLastSeen() {
        let comments = [
            comment(event: "A", author: partner, body: "old", at: 100),
            comment(event: "A", author: partner, body: "new", at: 200),
            // My own comment is never unread, with or without a cursor.
            comment(event: "A", author: me, body: "mine", at: 300),
        ]
        func unread(since lastSeen: Date?) -> Int {
            ActivityFeedPolicy.unreadCount(
                comments: comments,
                mirrors: [mirror(id: "A", title: "Dinner")],
                invitations: [],
                currentMemberID: me,
                lastSeenActivityAt: lastSeen
            )
        }

        XCTAssertEqual(unread(since: Date(timeIntervalSince1970: 150)), 1, "only the partner's comment after the cursor")
        XCTAssertEqual(unread(since: nil), 2, "no cursor yet: every partner comment")
    }

    func testIgnoresDeletedComments() {
        let mirrors = [mirror(id: "A", title: "Dinner")]
        let comments = [
            comment(event: "A", author: partner, body: "kept", at: 200),
            comment(event: "A", author: partner, body: "gone", at: 300, deletedAt: 350),
        ]

        let items = ActivityFeedPolicy.items(
            comments: comments,
            mirrors: mirrors,
            invitations: [],
            currentMemberID: me,
            lastSeenActivityAt: nil
        )

        XCTAssertEqual(items.count, 1)
        XCTAssertEqual(items[0].commentCount, 1)
        XCTAssertEqual(items[0].latestCommentBody, "kept")
        XCTAssertEqual(items[0].unreadCount, 1)
    }

    func testSkipsCommentsWithoutMatchingMirrorOrInvitation() {
        let mirrors = [mirror(id: "A", title: "Dinner")]
        let comments = [
            comment(event: "A", author: partner, body: "real", at: 100),
            comment(event: "ghost", author: partner, body: "orphan", at: 200),
        ]

        let items = ActivityFeedPolicy.items(
            comments: comments,
            mirrors: mirrors,
            invitations: [],
            currentMemberID: me,
            lastSeenActivityAt: nil
        )

        XCTAssertEqual(items.map(\.eventMirrorID), ["A"])
    }

    func testSurfacesJointEventCommentsViaInvitationAndCountsThemUnread() {
        // Joint-event comments are anchored to the invitation id (EventCommentAnchorPolicy),
        // which has no EventMirror. They must still show in the feed (titled by the
        // invitation) AND count toward unread — otherwise the badge points at an invisible row.
        let invitations = [invitation(id: "inv-1", title: "Joint Dinner")]
        let comments = [
            comment(event: "inv-1", author: partner, body: "see you at the joint event", at: 500),
        ]

        let items = ActivityFeedPolicy.items(
            comments: comments,
            mirrors: [],
            invitations: invitations,
            currentMemberID: me,
            lastSeenActivityAt: nil
        )
        XCTAssertEqual(items.map(\.eventMirrorID), ["inv-1"])
        XCTAssertEqual(items[0].eventTitle, "Joint Dinner")
        XCTAssertEqual(items[0].unreadCount, 1)

        let count = ActivityFeedPolicy.unreadCount(
            comments: comments,
            mirrors: [],
            invitations: invitations,
            currentMemberID: me,
            lastSeenActivityAt: nil
        )
        XCTAssertEqual(count, 1)
    }

    func testUnreadCountIgnoresUndisplayableOrphanComments() {
        // A comment whose anchor resolves to neither a mirror nor an invitation can't be
        // shown, so it must not inflate the badge (the bug this guards against).
        let comments = [comment(event: "ghost", author: partner, body: "orphan", at: 100)]

        let count = ActivityFeedPolicy.unreadCount(
            comments: comments,
            mirrors: [],
            invitations: [],
            currentMemberID: me,
            lastSeenActivityAt: nil
        )

        XCTAssertEqual(count, 0)
    }

    private func invitation(id: String, title: String) -> EventInvitation {
        EventInvitation(
            id: id,
            creatorMemberID: me,
            inviteeMemberID: partner,
            title: title,
            startDate: Date(timeIntervalSince1970: 0),
            endDate: Date(timeIntervalSince1970: 3600),
            location: nil,
            notes: nil,
            statusRawValue: InvitationStatus.accepted.rawValue
        )
    }

    private func comment(
        event: String,
        author: String,
        body: String,
        at seconds: TimeInterval,
        deletedAt: TimeInterval? = nil
    ) -> EventComment {
        EventComment(
            eventMirrorID: event,
            authorMemberID: author,
            body: body,
            createdAt: Date(timeIntervalSince1970: seconds),
            deletedAt: deletedAt.map { Date(timeIntervalSince1970: $0) }
        )
    }

    private func mirror(id: String, title: String) -> EventMirror {
        EventMirror(
            id: id,
            ownerMemberID: "owner",
            mirrorKey: id,
            sourceCalendarID: "calendar",
            sourceCalendarTitle: "Calendar",
            occurrenceStartDate: Date(timeIntervalSince1970: 1_000),
            startDate: Date(timeIntervalSince1970: 1_000),
            endDate: Date(timeIntervalSince1970: 1_800),
            isAllDay: false,
            timeZoneIdentifier: "Asia/Singapore",
            title: title,
            location: nil,
            notes: nil,
            urlString: nil,
            calendarColorHex: "#FF2D55",
            visibilityRawValue: EventVisibility.fullDetails.rawValue,
            deletedAt: nil,
            cloudKitRecordName: id
        )
    }
}

final class LocalNotificationPolicyTests: XCTestCase {
    private let me = "me"
    private let partner = "you"
    private let since = Date(timeIntervalSince1970: 1_000)

    func testReturnsEmptyWithoutBaseline() {
        let planned = LocalNotificationPolicy.pending(
            comments: [comment(event: "M1", author: partner, body: "hi", at: 2_000)],
            mirrors: [mirror(id: "M1", owner: me)],
            invitations: [],
            accessRequests: [],
            currentMemberID: me,
            since: nil
        )

        XCTAssertTrue(planned.isEmpty)
    }

    func testNotifiesOnlyPartnerCommentsOnMyEvents() {
        let mirrors = [mirror(id: "M1", owner: me, title: "Dinner"), mirror(id: "P1", owner: partner)]
        let late = comment(event: "M1", author: partner, body: "late", at: 2_000)
        let comments = [
            late,
            comment(event: "M1", author: me, body: "ok", at: 2_100),
            comment(event: "P1", author: partner, body: "mine", at: 2_200),
            comment(event: "M1", author: partner, body: "old", at: 500),
        ]

        let planned = LocalNotificationPolicy.pending(
            comments: comments,
            mirrors: mirrors,
            invitations: [],
            accessRequests: [],
            currentMemberID: me,
            since: since
        )

        XCTAssertEqual(planned.map(\.kind), [.partnerCommentedOnMyEvent(eventTitle: "Dinner", commentBody: "late")])
        XCTAssertEqual(
            planned.map(\.id), ["comment-\(late.id)"],
            "the id is the notification request identifier: the same comment must not notify twice"
        )
    }

    func testNotifiesPartnerCommentsOnAcceptedJointEventsAndSkipsPendingOrArchived() {
        let accepted = invitation(id: "inv-acc", creator: partner, invitee: me, title: "Weekend Trip", status: .accepted, createdAt: 100, updatedAt: 200)
        let pending = invitation(id: "inv-pend", creator: partner, invitee: me, title: "Pending Lunch", status: .pending, createdAt: 100, updatedAt: 200)
        let archived = invitation(id: "inv-arch", creator: me, invitee: partner, title: "Old Trip", status: .accepted, createdAt: 100, updatedAt: 200)
        archived.archivedAt = Date(timeIntervalSince1970: 500)

        let acceptedAnchor = EventCommentAnchorPolicy.anchor(forInvitation: accepted).key
        let pendingAnchor = EventCommentAnchorPolicy.anchor(forInvitation: pending).key
        let archivedAnchor = EventCommentAnchorPolicy.anchor(forInvitation: archived).key

        let comments = [
            comment(event: acceptedAnchor, author: partner, body: "Booked the hotel", at: 2_000),
            comment(event: acceptedAnchor, author: me, body: "Awesome", at: 2_100),
            comment(event: pendingAnchor, author: partner, body: "Ignored pending", at: 2_200),
            comment(event: archivedAnchor, author: partner, body: "Ignored archived", at: 2_300),
        ]

        let planned = LocalNotificationPolicy.pending(
            comments: comments,
            mirrors: [],
            invitations: [accepted, pending, archived],
            accessRequests: [],
            currentMemberID: me,
            since: since
        )

        XCTAssertEqual(planned.map(\.kind), [
            .partnerCommentedOnMyEvent(eventTitle: "Weekend Trip", commentBody: "Booked the hotel"),
        ])
    }

    func testCommentOnAWithdrawnEventDoesNotNotify() {
        let planned = LocalNotificationPolicy.pending(
            comments: [comment(event: "M1", author: partner, body: "hi", at: 2_000)],
            mirrors: [mirror(id: "M1", owner: me, title: "Dinner").withdrawn(at: Date(timeIntervalSince1970: 2_100))],
            invitations: [],
            accessRequests: [],
            currentMemberID: me,
            since: since
        )

        XCTAssertTrue(planned.isEmpty)
    }

    func testSkipsOnlyTheCommentsWhosePushWasSeen() {
        let pushed = comment(event: "M1", author: partner, body: "seen", at: 2_000)
        let dropped = comment(event: "M1", author: partner, body: "never arrived", at: 2_100)

        let planned = LocalNotificationPolicy.pending(
            comments: [pushed, dropped],
            mirrors: [mirror(id: "M1", owner: me, title: "Dinner")],
            invitations: [],
            accessRequests: [],
            currentMemberID: me,
            since: since,
            pushedRecordNames: [pushed.cloudKitRecordName ?? pushed.id]
        )

        XCTAssertEqual(planned.map(\.kind), [
            .partnerCommentedOnMyEvent(eventTitle: "Dinner", commentBody: "never arrived"),
        ])
    }

    func testCommentAlertPushNeedsARealMemberID() {
        XCTAssertTrue(CommentAlertPushPolicy.canSubscribe(currentMemberID: "_abc"))
        XCTAssertFalse(CommentAlertPushPolicy.canSubscribe(currentMemberID: MemberIDPolicy.unsyncedMemberID))
    }

    func testSeenPushesAreRememberedOnceAndCapped() {
        XCTAssertEqual(SeenPushPolicy.remembering("b", in: ["a"]), ["a", "b"])
        XCTAssertEqual(SeenPushPolicy.remembering("a", in: ["a", "b"]), ["a", "b"])

        let now = Date(timeIntervalSince1970: 3_000)
        XCTAssertTrue(SeenPushPolicy.mayHaveBeenPushed([
            PlannedLocalNotification(id: "c", kind: .partnerCommentedOnMyEvent(eventTitle: "E", commentBody: "b"), occurredAt: now),
        ]))
        XCTAssertTrue(SeenPushPolicy.mayHaveBeenPushed([
            PlannedLocalNotification(id: "i", kind: .invitationReceived(title: "Trip"), occurredAt: now),
        ]))
        XCTAssertFalse(SeenPushPolicy.mayHaveBeenPushed([
            PlannedLocalNotification(id: "r", kind: .accessRequestReceived, occurredAt: now),
        ]))

        let full = (0..<SeenPushPolicy.limit).map { "r\($0)" }
        let next = SeenPushPolicy.remembering("new", in: full)
        XCTAssertEqual(next.count, SeenPushPolicy.limit)
        XCTAssertEqual(next.first, "r1")
        XCTAssertEqual(next.last, "new")
    }

    func testSkipsOnlyTheInvitationsWhoseNudgePushWasSeen() {
        let invitations = [
            invitation(id: "new", creator: partner, invitee: me, title: "Trip", status: .pending, createdAt: 2_000, updatedAt: 2_000),
            invitation(id: "quiet", creator: partner, invitee: me, title: "Old app", status: .pending, createdAt: 2_050, updatedAt: 2_050),
            invitation(id: "yes", creator: me, invitee: partner, title: "Yes", status: .accepted, createdAt: 100, updatedAt: 2_100),
            invitation(id: "no", creator: me, invitee: partner, title: "No", status: .declined, createdAt: 100, updatedAt: 2_200),
            invitation(id: "no2", creator: me, invitee: partner, title: "No2", status: .declined, createdAt: 100, updatedAt: 2_300),
        ]

        let planned = LocalNotificationPolicy.pending(
            comments: [], mirrors: [], invitations: invitations, accessRequests: [],
            currentMemberID: me, since: since,
            pushedRecordNames: [
                "nudge:invitation:new",
                "nudge:invitation-accepted:yes",
                "nudge:invitation-declined:no",
                // An accept nudge does not cover a later decline of the same invitation.
                "nudge:invitation-accepted:no2",
            ]
        )

        XCTAssertEqual(planned.map(\.kind), [
            .invitationReceived(title: "Old app"),
            .invitationDeclined(title: "No2"),
        ])
    }

    func testNudgeIsSentForMyNewInvitationAndMyAnswerOnly() {
        let mine = invitation(id: "a", creator: me, invitee: partner, title: "Trip", status: .pending, createdAt: 1, updatedAt: 1)
        XCTAssertEqual(
            PartnerNudgePolicy.nudge(afterSaving: mine, currentMemberID: me),
            PartnerNudge(kind: .invitationReceived, subjectID: "a", text: "Trip")
        )
        let withdrawn = invitation(id: "b", creator: me, invitee: partner, title: "Trip", status: .canceled, createdAt: 1, updatedAt: 2)
        XCTAssertNil(PartnerNudgePolicy.nudge(afterSaving: withdrawn, currentMemberID: me))
        let answeredMine = invitation(id: "c", creator: me, invitee: partner, title: "Trip", status: .accepted, createdAt: 1, updatedAt: 2)
        XCTAssertNil(PartnerNudgePolicy.nudge(afterSaving: answeredMine, currentMemberID: me))

        let accepted = invitation(id: "d", creator: partner, invitee: me, title: "Dinner", status: .accepted, createdAt: 1, updatedAt: 2)
        XCTAssertEqual(
            PartnerNudgePolicy.nudge(afterSaving: accepted, currentMemberID: me),
            PartnerNudge(kind: .invitationAccepted, subjectID: "d", text: "Dinner")
        )
        let declined = invitation(id: "e", creator: partner, invitee: me, title: "Dinner", status: .declined, createdAt: 1, updatedAt: 2)
        XCTAssertEqual(PartnerNudgePolicy.nudge(afterSaving: declined, currentMemberID: me)?.kind, .invitationDeclined)
        let stillPending = invitation(id: "f", creator: partner, invitee: me, title: "Dinner", status: .pending, createdAt: 1, updatedAt: 1)
        XCTAssertNil(PartnerNudgePolicy.nudge(afterSaving: stillPending, currentMemberID: me))
    }

    func testNudgeRecordNamesAndExpiry() {
        XCTAssertEqual(PartnerNudgePolicy.recordName(kind: .invitationReceived, subjectID: "a"), "nudge:invitation:a")
        XCTAssertEqual(PartnerNudgePolicy.subscriptionID(for: .invitationDeclined), "couplecalendar-nudge-invitation-declined-subscription")

        let now = Date(timeIntervalSince1970: 1_000_000)
        XCTAssertFalse(PartnerNudgePolicy.isExpired(createdAt: now.addingTimeInterval(-3_600), now: now))
        XCTAssertTrue(PartnerNudgePolicy.isExpired(createdAt: now.addingTimeInterval(-8 * 24 * 3_600), now: now))
        XCTAssertFalse(PartnerNudgePolicy.isExpired(createdAt: nil, now: now))

    }

    func testTimeZoneReminderIsOnePerUTCDay() throws {
        let formatter = ISO8601DateFormatter()
        let lateOnThe28th = try XCTUnwrap(formatter.date(from: "2026-12-28T23:59:59Z"))
        let earlyOnThe29th = try XCTUnwrap(formatter.date(from: "2026-12-29T00:00:00Z"))
        let nudge = PartnerNudgePolicy.timeZoneSyncNudge(now: lateOnThe28th)
        XCTAssertEqual(
            PartnerNudgePolicy.recordName(kind: nudge.kind, subjectID: nudge.subjectID),
            "nudge:time-zone-sync:2026-12-28"
        )
        XCTAssertEqual(nudge, PartnerNudgePolicy.timeZoneSyncNudge(now: lateOnThe28th.addingTimeInterval(-3_600)))
        XCTAssertNotEqual(nudge, PartnerNudgePolicy.timeZoneSyncNudge(now: earlyOnThe29th))
        XCTAssertTrue(PartnerNudgePolicy.isSameReminderDay(lateOnThe28th, lateOnThe28th.addingTimeInterval(-3_600)))
        XCTAssertFalse(PartnerNudgePolicy.isSameReminderDay(lateOnThe28th, earlyOnThe29th))
    }

    func testNotifiesNewInvitationsToMe() {
        let invitations = [
            invitation(creator: partner, invitee: me, title: "Trip", status: .pending, createdAt: 2_000, updatedAt: 2_000),
            invitation(creator: me, invitee: partner, title: "Mine", status: .pending, createdAt: 2_000, updatedAt: 2_000),
            invitation(creator: partner, invitee: me, title: "Archived", status: .pending, createdAt: 2_000, updatedAt: 2_000, archivedAt: 2_050),
            invitation(creator: partner, invitee: me, title: "Old", status: .pending, createdAt: 500, updatedAt: 500),
        ]

        let planned = LocalNotificationPolicy.pending(
            comments: [], mirrors: [], invitations: invitations, accessRequests: [],
            currentMemberID: me, since: since
        )

        XCTAssertEqual(planned.map(\.kind), [.invitationReceived(title: "Trip")])
    }

    func testNotifiesMyInvitationAcceptedOrDeclinedButNotPendingOrCanceled() {
        let invitations = [
            invitation(creator: me, invitee: partner, title: "Yes", status: .accepted, createdAt: 100, updatedAt: 2_000),
            invitation(creator: me, invitee: partner, title: "No", status: .declined, createdAt: 100, updatedAt: 2_100),
            invitation(creator: me, invitee: partner, title: "Waiting", status: .pending, createdAt: 100, updatedAt: 2_200),
            invitation(creator: me, invitee: partner, title: "Gone", status: .canceled, createdAt: 100, updatedAt: 2_300),
            invitation(creator: me, invitee: partner, title: "Stale", status: .accepted, createdAt: 100, updatedAt: 500),
        ]

        let planned = LocalNotificationPolicy.pending(
            comments: [], mirrors: [], invitations: invitations, accessRequests: [],
            currentMemberID: me, since: since
        )

        XCTAssertEqual(planned.map(\.kind), [
            .invitationAccepted(title: "Yes"),
            .invitationDeclined(title: "No"),
        ])
    }

    func testNotifiesIncomingAccessRequestsAndAnsweredOutgoing() {
        let requests = [
            // Incoming request from the partner lands in my zone (privateOwnerZone).
            accessRequest(requester: partner, owner: me, status: .pending, source: .privateOwnerZone, createdAt: 2_000, updatedAt: 2_000),
            // The partner's reply to MY request comes back via the accepted shared zone.
            accessRequest(requester: me, owner: partner, status: .approved, source: .acceptedSharedZone, createdAt: 100, updatedAt: 2_100),
            accessRequest(requester: me, owner: partner, status: .declined, source: .acceptedSharedZone, createdAt: 100, updatedAt: 2_200),
            // Older incoming request before the cursor — ignored.
            accessRequest(requester: partner, owner: me, status: .pending, source: .privateOwnerZone, createdAt: 500, updatedAt: 500),
            // My freshly-sent outgoing request (still pending, local copy) — not a reply.
            accessRequest(requester: me, owner: partner, status: .pending, source: .localOutgoing, createdAt: 100, updatedAt: 2_050),
        ]

        let planned = LocalNotificationPolicy.pending(
            comments: [], mirrors: [], invitations: [], accessRequests: requests,
            currentMemberID: me, since: since
        )

        XCTAssertEqual(planned.map(\.kind), [
            .accessRequestReceived,
            .accessRequestAnswered(approved: true),
            .accessRequestAnswered(approved: false),
        ])
    }

    func testEventOnlyChangesProduceNoNotifications() {
        // notifications decision 0002 (silent-push model): a sync whose only changes are the
        // partner's calendar events (EventMirror) must produce zero user-facing
        // notifications. This is the invariant that keeps switching the CloudKit
        // push to silent from resurrecting the phantom "动态" notifications — the
        // shared-DB subscription fires on every mirror write, but nothing about a
        // calendar-event change is notification-worthy on its own.
        let planned = LocalNotificationPolicy.pending(
            comments: [],
            mirrors: [
                mirror(id: "P1", owner: partner, title: "New partner event"),
                mirror(id: "P2", owner: partner, title: "Edited partner event"),
                mirror(id: "M1", owner: me, title: "My event"),
            ],
            invitations: [],
            accessRequests: [],
            currentMemberID: me,
            since: since
        )

        XCTAssertTrue(planned.isEmpty)
    }

    private func comment(event: String, author: String, body: String, at seconds: TimeInterval) -> EventComment {
        EventComment(
            eventMirrorID: event,
            authorMemberID: author,
            body: body,
            createdAt: Date(timeIntervalSince1970: seconds)
        )
    }

    private func mirror(id: String, owner: String, title: String = "Event") -> EventMirror {
        EventMirror(
            id: id, ownerMemberID: owner, mirrorKey: id,
            sourceCalendarID: "calendar", sourceCalendarTitle: "Calendar",
            occurrenceStartDate: Date(timeIntervalSince1970: 1_000),
            startDate: Date(timeIntervalSince1970: 1_000),
            endDate: Date(timeIntervalSince1970: 1_800),
            isAllDay: false, timeZoneIdentifier: "Asia/Singapore",
            title: title, location: nil, notes: nil, urlString: nil,
            calendarColorHex: "#FF2D55",
            visibilityRawValue: EventVisibility.fullDetails.rawValue,
            deletedAt: nil, cloudKitRecordName: id
        )
    }

    private func invitation(
        id: String = UUID().uuidString,
        creator: String,
        invitee: String,
        title: String,
        status: InvitationStatus,
        createdAt: TimeInterval,
        updatedAt: TimeInterval,
        archivedAt: TimeInterval? = nil
    ) -> EventInvitation {
        EventInvitation(
            id: id,
            creatorMemberID: creator,
            inviteeMemberID: invitee,
            title: title,
            startDate: Date(timeIntervalSince1970: 0),
            endDate: Date(timeIntervalSince1970: 60),
            location: nil,
            notes: nil,
            statusRawValue: status.rawValue,
            createdAt: Date(timeIntervalSince1970: createdAt),
            updatedAt: Date(timeIntervalSince1970: updatedAt),
            archivedAt: archivedAt.map { Date(timeIntervalSince1970: $0) }
        )
    }

    private func accessRequest(
        id: String = UUID().uuidString,
        requester: String,
        owner: String,
        status: CalendarAccessRequestStatus,
        source: CalendarAccessRequestSource,
        createdAt: TimeInterval,
        updatedAt: TimeInterval
    ) -> CalendarAccessRequest {
        CalendarAccessRequest(
            id: id,
            requesterMemberID: requester,
            ownerMemberID: owner,
            requestedStartDate: Date(timeIntervalSince1970: 0),
            requestedEndDate: Date(timeIntervalSince1970: 60),
            statusRawValue: status.rawValue,
            createdAt: Date(timeIntervalSince1970: createdAt),
            updatedAt: Date(timeIntervalSince1970: updatedAt),
            sourceRawValue: source.rawValue
        )
    }
}

final class LocalNotificationContentPolicyTests: XCTestCase {
    private let strings = ShareCalStrings(language: .english)

    func testEachKindHasItsOwnTitleAndBody() {
        let rows: [(kind: LocalNotificationKind, title: String, body: String)] = [
            (.partnerCommentedOnMyEvent(eventTitle: "Dinner", commentBody: "running late"), strings.notifCommentTitle, "Dinner: running late"),
            (.invitationReceived(title: "Weekend Trip"), strings.notifInviteReceivedTitle, "Weekend Trip"),
            (.invitationAccepted(title: "Weekend Trip"), strings.notifInviteAcceptedTitle, "Weekend Trip"),
            (.invitationDeclined(title: "Weekend Trip"), strings.notifInviteDeclinedTitle, "Weekend Trip"),
            (.accessRequestReceived, strings.notifAccessRequestTitle, strings.notifAccessRequestBody),
            (.accessRequestAnswered(approved: true), strings.notifAccessApprovedTitle, strings.notifAccessAnsweredBody),
            (.accessRequestAnswered(approved: false), strings.notifAccessDeclinedTitle, strings.notifAccessAnsweredBody),
        ]

        for row in rows {
            let content = LocalNotificationContentPolicy.content(for: row.kind, strings: strings, partnerName: "Yoki")
            XCTAssertEqual(content.title, row.title, "\(row.kind)")
            XCTAssertEqual(content.body, row.body, "\(row.kind)")
            XCTAssertFalse(content.title.isEmpty, "\(row.kind)")
        }
        // The expected titles come from the same strings, so two kinds sharing one text
        // (approved and declined, say) would pass the loop.
        XCTAssertEqual(Set(rows.map(\.title)).count, rows.count)
    }
}

final class AppIconBadgePolicyTests: XCTestCase {
    func testBadgeIsTheSumAndNeverNegative() {
        XCTAssertEqual(AppIconBadgePolicy.badgeCount(unreadActivityCount: 2, pendingInviteCount: 3), 5, "sum")
        XCTAssertEqual(AppIconBadgePolicy.badgeCount(unreadActivityCount: 0, pendingInviteCount: 0), 0, "nothing outstanding clears the badge")
        XCTAssertEqual(AppIconBadgePolicy.badgeCount(unreadActivityCount: -1, pendingInviteCount: 0), 0, "never negative")
    }
}

final class ReviewPromptPolicyTests: XCTestCase {
    private let me = "_me"
    private let partner = "_partner"
    private let day: TimeInterval = 24 * 60 * 60
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        return calendar
    }

    private func pairingDate(daysBefore now: Date, _ days: Int) -> Date {
        calendar.date(byAdding: .day, value: -days, to: calendar.startOfDay(for: now))!
    }

    private func moment(
        isPaired: Bool = true,
        pairedDaysAgo: Int? = 0,
        comments: [EventComment] = [],
        prompted: Set<ReviewPromptMoment> = [],
        lastPromptAt: Date? = nil,
        now: Date
    ) -> ReviewPromptMoment? {
        ReviewPromptPolicy.moment(
            isPaired: isPaired,
            pairingDate: pairedDaysAgo.map { pairingDate(daysBefore: now, $0) },
            currentMemberID: me,
            partnerShareOwnerID: partner,
            comments: comments,
            promptedMoments: prompted,
            lastPromptAt: lastPromptAt,
            now: now,
            calendar: calendar
        )
    }

    private func comment(author: String, at date: Date, deleted: Bool = false) -> EventComment {
        EventComment(
            eventMirrorID: "E",
            authorMemberID: author,
            body: "hi",
            createdAt: date,
            deletedAt: deleted ? date : nil
        )
    }

    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    func testPairingDaySevenFiresOnTheSeventhDayNotTheSixth() {
        // Pairing day is day 1, so day 7 is six calendar days later.
        XCTAssertNil(moment(pairedDaysAgo: 5, now: now))
        XCTAssertEqual(moment(pairedDaysAgo: 6, now: now), .pairingDay7)
        XCTAssertEqual(moment(pairedDaysAgo: 40, now: now), .pairingDay7)
    }

    func testNothingFiresWhenNotPaired() {
        XCTAssertNil(moment(isPaired: false, pairedDaysAgo: 30, comments: [comment(author: partner, at: now)], now: now))
    }

    func testFreshPartnerCommentFires() {
        XCTAssertEqual(moment(comments: [comment(author: partner, at: now - 60)], now: now), .firstPartnerComment)
    }

    func testOwnOldOrDeletedCommentsDoNotFire() {
        let comments = [
            comment(author: me, at: now - 60),
            comment(author: partner, at: now - 4 * day),
            comment(author: partner, at: now - 60, deleted: true),
            comment(author: "_exPartner", at: now - 60),
        ]
        XCTAssertNil(moment(comments: comments, now: now))
    }

    func testEachMomentFiresOnlyOnce() {
        XCTAssertNil(moment(comments: [comment(author: partner, at: now)], prompted: [.firstPartnerComment], now: now))
        XCTAssertNil(moment(pairedDaysAgo: 10, prompted: [.pairingDay7], now: now))
        XCTAssertEqual(
            moment(pairedDaysAgo: 10, comments: [comment(author: partner, at: now)], prompted: [.firstPartnerComment], now: now),
            .pairingDay7
        )
    }

    func testPromptsAreKeptApart() {
        let comments = [comment(author: partner, at: now)]
        XCTAssertNil(moment(pairedDaysAgo: 10, comments: comments, prompted: [.pairingDay7], lastPromptAt: now - day, now: now))
        XCTAssertEqual(
            moment(pairedDaysAgo: 10, comments: comments, prompted: [.pairingDay7], lastPromptAt: now - 4 * day, now: now),
            .firstPartnerComment
        )
    }

    func testAutomationLaunchesNeverPrompt() {
        XCTAssertTrue(ReviewPromptPolicy.isAllowed(launchArguments: ["/path/OurDays"]))
        XCTAssertFalse(ReviewPromptPolicy.isAllowed(launchArguments: ["/path/OurDays", "-ShareCalForceSync"]))
        XCTAssertFalse(ReviewPromptPolicy.isAllowed(launchArguments: ["/path/OurDays", "--sharecal-reset-user-defaults"]))
    }

    func testPromptedMomentsPersistAcrossLaunches() throws {
        let suiteName = "ReviewPromptPolicyTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let settings = SettingsStore(defaults: defaults)
        XCTAssertTrue(settings.reviewPromptedMoments.isEmpty)
        settings.markReviewPrompted(.pairingDay7, at: now)

        let relaunched = SettingsStore(defaults: defaults)
        XCTAssertEqual(relaunched.reviewPromptedMoments, [.pairingDay7])
        XCTAssertEqual(relaunched.lastReviewPromptAt, now)

        relaunched.clearPairingState()
        XCTAssertEqual(SettingsStore(defaults: defaults).reviewPromptedMoments, [.pairingDay7])
    }
}
