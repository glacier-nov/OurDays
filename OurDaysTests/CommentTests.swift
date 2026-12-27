import XCTest
import CloudKit

final class EventCommentAnchorPolicyTests: XCTestCase {
    func testInvitationAnchorUsesInvitationIdAndCreatorForSymmetricRouting() {
        let invitation = EventInvitation(
            id: "invite-1",
            creatorMemberID: "_creator",
            inviteeMemberID: "hashed-invitee",
            title: "Dinner",
            startDate: Date(timeIntervalSince1970: 0),
            endDate: Date(timeIntervalSince1970: 60),
            location: nil,
            notes: nil
        )

        let anchor = EventCommentAnchorPolicy.anchor(forInvitation: invitation)
        // Both partners key the thread off the shared invitation id.
        XCTAssertEqual(anchor.key, "invite-1")
        XCTAssertEqual(anchor.recordName, "invite-1")
        XCTAssertEqual(anchor.ownerMemberID, "_creator")

        // The creator's comment lands in their private zone; the partner's lands in the
        // creator's shared zone. Both devices read both zones back, so the thread is shared.
        XCTAssertEqual(
            CloudKitCommentWritePolicy.destination(eventOwnerMemberID: anchor.ownerMemberID, currentMemberID: "_creator"),
            .privateOwnerZone
        )
        XCTAssertEqual(
            CloudKitCommentWritePolicy.destination(eventOwnerMemberID: anchor.ownerMemberID, currentMemberID: "_partner"),
            .acceptedSharedZone
        )
    }
}

final class EventDetailCommentPolicyTests: XCTestCase {
    private let pairingDay = Date(timeIntervalSince1970: 1_000_000)
    private var windows: [DateInterval] { CalendarSharingWindowPolicy.defaultWindows(now: pairingDay) }

    func testPartnerMirrorAlwaysHasAThread() {
        let partner = TestMirrors.mirror(id: "cal:p:1", mirrorKey: "cal:p:1", ownerMemberID: "_partner", recordName: "cal:p:1")

        let availability = EventDetailCommentPolicy.availability(for: partner, mirrors: [partner], sharingWindows: windows)

        XCTAssertEqual(availability, .available(EventCommentAnchorPolicy.anchor(forMirror: partner)))
    }

    func testOwnUnsyncedEventCanStartAThreadOnlyInsideASharingWindow() {
        // No persisted twin yet (the event was just created). Inside a sharing window the
        // thread still opens, so I can comment first and the partner replies after the sync.
        // The persisted mirror (mine, and the partner's import of it) is named after the
        // mirrorKey, so the unsynced event already knows the key its thread will live under.
        func availability(key: String, offset: TimeInterval, extraWindows: [DateInterval] = []) -> EventCommentAvailability {
            let display = TestMirrors.mirror(
                id: "display:\(key)", mirrorKey: key, ownerMemberID: "_me",
                occurrenceStart: pairingDay.addingTimeInterval(offset)
            )
            return EventDetailCommentPolicy.availability(for: display, mirrors: [], sharingWindows: windows + extraWindows)
        }
        func thread(_ key: String) -> EventCommentAvailability {
            .available(EventCommentAnchor(key: key, ownerMemberID: "_me", recordName: key))
        }
        let history = DateInterval(start: pairingDay.addingTimeInterval(-86_400), end: pairingDay)

        XCTAssertEqual(availability(key: "cal:ev:1", offset: 3_600), thread("cal:ev:1"), "after the pairing day")
        XCTAssertEqual(availability(key: "cal:ev:0", offset: -3_600), .notSharedWithPartner, "before the pairing day")
        XCTAssertEqual(
            availability(key: "cal:ev:0", offset: -3_600, extraWindows: [history]), thread("cal:ev:0"),
            "before the pairing day, inside an approved history request"
        )
    }

    func testOwnEventWithPersistedTwinStaysAvailableEvenOutsideWindow() {
        // A twin means the event was shared (e.g. the window moved after a sync); the
        // existing thread must not vanish. The twin's own id and record name win over the
        // mirrorKey, so a legacy twin whose id is not its mirrorKey keeps its thread.
        let display = TestMirrors.mirror(
            id: "display:cal:ev:0", mirrorKey: "cal:ev:0", ownerMemberID: "_me",
            occurrenceStart: pairingDay.addingTimeInterval(-3_600)
        )
        let twin = TestMirrors.mirror(
            id: "legacy-id", mirrorKey: "cal:ev:0", ownerMemberID: "_me", recordName: "legacy-id",
            occurrenceStart: pairingDay.addingTimeInterval(-3_600)
        )

        let availability = EventDetailCommentPolicy.availability(for: display, mirrors: [twin], sharingWindows: windows)

        XCTAssertEqual(
            availability,
            .available(EventCommentAnchor(key: "legacy-id", ownerMemberID: "_me", recordName: "legacy-id"))
        )
    }
}

enum TestMirrors {
    static func mirror(
        id: String,
        mirrorKey: String,
        ownerMemberID: String = "owner",
        recordName: String? = nil,
        occurrenceStart: Date = Date(timeIntervalSince1970: 0)
    ) -> EventMirror {
        EventMirror(
            id: id,
            ownerMemberID: ownerMemberID,
            mirrorKey: mirrorKey,
            sourceCalendarID: "sharecal",
            sourceCalendarTitle: "ShareCal",
            occurrenceStartDate: occurrenceStart,
            startDate: occurrenceStart,
            endDate: occurrenceStart.addingTimeInterval(60),
            isAllDay: false,
            timeZoneIdentifier: "Asia/Singapore",
            title: "Event",
            location: nil,
            notes: nil,
            urlString: nil,
            calendarColorHex: "#FF2D55",
            visibilityRawValue: EventVisibility.fullDetails.rawValue,
            deletedAt: nil,
            cloudKitRecordName: recordName
        )
    }
}

final class EventCommentIndicatorPolicyTests: XCTestCase {
    func testCommentedAnchorKeysCollectsLiveCommentKeysIgnoringDeleted() {
        let comments = [
            comment(event: "real-1", at: 1),
            comment(event: "real-1", at: 2),
            comment(event: "invite-9", at: 3),
            comment(event: "gone", at: 4, deletedAt: 5),
        ]

        let keys = EventCommentIndicatorPolicy.commentedAnchorKeys(comments)

        XCTAssertEqual(keys, ["real-1", "invite-9"])
    }

    func testIndicatorFollowsTheKeyTheThreadIsStoredUnder() {
        let rows: [(label: String, id: String, mirrorKey: String, commented: Set<String>, twins: [String: String], expected: Bool)] = [
            ("persisted mirror with comments under its id (comment-visibility 0001)",
             "real-1", "key-1", ["real-1"], ["key-1": "real-1"], true),
            // My own calendar event is a transient "display:" mirror; the partner's comment is
            // keyed to the persisted twin's real id. Resolve via the shared mirrorKey.
            ("display mirror resolves to its persisted twin (comment-visibility 0002)",
             "display:key-1", "key-1", ["real-1"], ["key-1": "real-1"], true),
            ("display mirror with no twin and no comments of its own",
             "display:key-2", "key-2", ["real-1"], ["key-1": "real-1"], false),
            // I commented on my own event before it synced: the thread is keyed by the mirrorKey
            // (EventCommentAnchorPolicy.anchor(forOwnDisplayMirror:)), so the dot shows right away.
            ("display mirror with no twin, comments keyed by its mirrorKey (comment-visibility 0003)",
             "display:key-2", "key-2", ["key-2"], [:], true),
            ("persisted mirror whose id has no comments",
             "real-3", "key-3", ["real-1"], ["key-3": "real-3"], false),
        ]

        for row in rows {
            XCTAssertEqual(
                EventCommentIndicatorPolicy.hasComments(
                    mirror: mirror(id: row.id, mirrorKey: row.mirrorKey),
                    commentedKeys: row.commented,
                    persistedIDByMirrorKey: row.twins
                ),
                row.expected,
                row.label
            )
        }
    }

    func testJointEventIndicatorKeysOffInvitationId() {
        let jointEvent = JointScheduleEvent(
            id: "invite-9",
            title: "Dinner",
            startDate: Date(timeIntervalSince1970: 0),
            endDate: Date(timeIntervalSince1970: 60),
            isAllDay: false,
            location: nil,
            notes: nil
        )

        XCTAssertTrue(EventCommentIndicatorPolicy.hasComments(jointEvent: jointEvent, commentedKeys: ["invite-9"]))
        XCTAssertFalse(EventCommentIndicatorPolicy.hasComments(jointEvent: jointEvent, commentedKeys: ["other"]))
    }

    private func comment(event: String, at seconds: TimeInterval, deletedAt: TimeInterval? = nil) -> EventComment {
        EventComment(
            eventMirrorID: event,
            authorMemberID: "author",
            body: "body",
            createdAt: Date(timeIntervalSince1970: seconds),
            deletedAt: deletedAt.map { Date(timeIntervalSince1970: $0) }
        )
    }

    private func mirror(
        id: String,
        mirrorKey: String,
        ownerMemberID: String = "owner",
        recordName: String? = nil
    ) -> EventMirror {
        EventMirror(
            id: id,
            ownerMemberID: ownerMemberID,
            mirrorKey: mirrorKey,
            sourceCalendarID: "sharecal",
            sourceCalendarTitle: "ShareCal",
            occurrenceStartDate: Date(timeIntervalSince1970: 0),
            startDate: Date(timeIntervalSince1970: 0),
            endDate: Date(timeIntervalSince1970: 60),
            isAllDay: false,
            timeZoneIdentifier: "Asia/Singapore",
            title: "Event",
            location: nil,
            notes: nil,
            urlString: nil,
            calendarColorHex: "#FF2D55",
            visibilityRawValue: EventVisibility.fullDetails.rawValue,
            deletedAt: nil,
            cloudKitRecordName: recordName
        )
    }
}

final class CommentServiceTests: XCTestCase {
    func testCommentLifecycleCreateEditDeleteAndMarkRead() {
        let service = CommentService(now: { Date(timeIntervalSince1970: 100) })
        let comment = service.createComment(
            eventMirrorID: "mirror-1",
            authorMemberID: "me",
            body: "See you there"
        )

        XCTAssertEqual(comment.body, "See you there")
        XCTAssertFalse(comment.isRead)

        service.edit(comment, body: "See you at 6")
        XCTAssertEqual(comment.body, "See you at 6")
        XCTAssertNotNil(comment.editedAt)

        service.markRead(comment)
        XCTAssertTrue(comment.isRead)

        service.delete(comment)
        XCTAssertNotNil(comment.deletedAt)
    }
}

final class CommentDeletionPolicyTests: XCTestCase {
    private func comment(id: String, author: String, deletedAt: Date? = nil) -> EventComment {
        EventComment(
            id: id,
            eventMirrorID: "mirror-1",
            authorMemberID: author,
            body: "hi",
            createdAt: Date(timeIntervalSince1970: 0),
            deletedAt: deletedAt
        )
    }

    func testOnlyTheAuthorCanDeleteALiveComment() {
        XCTAssertTrue(CommentDeletionPolicy.canDelete(comment(id: "c1", author: "_me"), currentMemberID: "_me"))
        // The partner's comment on my event lives in my zone, but it is theirs to delete.
        XCTAssertFalse(CommentDeletionPolicy.canDelete(comment(id: "c2", author: "_partner"), currentMemberID: "_me"))
        XCTAssertFalse(
            CommentDeletionPolicy.canDelete(
                comment(id: "c3", author: "_me", deletedAt: Date(timeIntervalSince1970: 5)),
                currentMemberID: "_me"
            )
        )
        XCTAssertFalse(CommentDeletionPolicy.canDelete(comment(id: "c4", author: " "), currentMemberID: " "))
    }

    func testLocalDeleteSurvivesACloudCopyThatHasNotCaughtUp() {
        let deletedAt = Date(timeIntervalSince1970: 10)
        // The bug: import overwrote the local delete with the cloud's nil, so it came back.
        XCTAssertEqual(CommentDeletionPolicy.mergedDeletedAt(local: deletedAt, incoming: nil), deletedAt)
        // A delete made on the other side (or my other device) arrives through import.
        XCTAssertEqual(CommentDeletionPolicy.mergedDeletedAt(local: nil, incoming: deletedAt), deletedAt)
        XCTAssertNil(CommentDeletionPolicy.mergedDeletedAt(local: nil, incoming: nil))
    }

    func testReuploadsOnlyMyDeletesTheCloudStillShows() {
        let deletedAt = Date(timeIntervalSince1970: 10)
        let local = [
            comment(id: "mine-pending", author: "_me", deletedAt: deletedAt),
            comment(id: "mine-landed", author: "_me", deletedAt: deletedAt),
            comment(id: "mine-never-uploaded", author: "_me", deletedAt: deletedAt),
            comment(id: "mine-live", author: "_me"),
            comment(id: "theirs-deleted", author: "_partner", deletedAt: deletedAt),
        ]
        let cloud = [
            comment(id: "mine-pending", author: "_me"),
            comment(id: "mine-landed", author: "_me", deletedAt: deletedAt),
            comment(id: "mine-live", author: "_me"),
            comment(id: "theirs-deleted", author: "_partner"),
        ]

        let ids = CommentDeletionPolicy.deletionsNeedingReupload(
            local: local,
            cloud: cloud,
            currentMemberID: "_me"
        ).map(\.id)

        XCTAssertEqual(ids, ["mine-pending"])
    }

    func testDeletedCommentRecordCarriesDeletedAt() throws {
        let deletedAt = Date(timeIntervalSince1970: 10)
        let zoneID = CKRecordZone.ID(zoneName: "CoupleSpace", ownerName: CKCurrentUserDefaultName)
        let record = CommentRecordMapper.record(
            from: comment(id: "c1", author: "_me", deletedAt: deletedAt),
            zoneID: zoneID
        )
        let roundTripped = try CommentRecordMapper.comment(from: record)
        XCTAssertEqual(roundTripped.deletedAt, deletedAt)
        XCTAssertEqual(roundTripped.id, "c1")
    }
}

final class CommentEditPolicyTests: XCTestCase {
    private func comment(
        id: String,
        author: String,
        body: String = "hi",
        editedAt: Date? = nil,
        deletedAt: Date? = nil
    ) -> EventComment {
        EventComment(
            id: id,
            eventMirrorID: "mirror-1",
            authorMemberID: author,
            body: body,
            createdAt: Date(timeIntervalSince1970: 0),
            editedAt: editedAt,
            deletedAt: deletedAt
        )
    }

    func testOnlyTheAuthorCanEditALiveComment() {
        XCTAssertTrue(CommentEditPolicy.canEdit(comment(id: "c1", author: "_me"), currentMemberID: "_me"))
        XCTAssertFalse(CommentEditPolicy.canEdit(comment(id: "c2", author: "_partner"), currentMemberID: "_me"))
        XCTAssertFalse(
            CommentEditPolicy.canEdit(
                comment(id: "c3", author: "_me", deletedAt: Date(timeIntervalSince1970: 5)),
                currentMemberID: "_me"
            )
        )
    }

    func testEditedBodyIsTrimmedAndNilWhenEmptyOrUnchanged() {
        XCTAssertEqual(CommentEditPolicy.editedBody(original: "hi", draft: "  hello \n"), "hello")
        XCTAssertNil(CommentEditPolicy.editedBody(original: "hi", draft: " hi "))
        XCTAssertNil(CommentEditPolicy.editedBody(original: "hi", draft: "   "))
    }

    func testImportKeepsALocalEditTheCloudHasNotCaughtUpWith() {
        let editedAt = Date(timeIntervalSince1970: 100)
        // The bug this guards: import put the cloud's old body back over my edit.
        let pending = CommentEditPolicy.merged(
            localBody: "new", localEditedAt: editedAt, incomingBody: "old", incomingEditedAt: nil
        )
        XCTAssertEqual(pending.body, "new")
        XCTAssertEqual(pending.editedAt, editedAt)

        // An edit made on the other side (or my other device) arrives through import.
        let remote = CommentEditPolicy.merged(
            localBody: "old", localEditedAt: nil, incomingBody: "theirs", incomingEditedAt: editedAt
        )
        XCTAssertEqual(remote.body, "theirs")
        XCTAssertEqual(remote.editedAt, editedAt)

        // A later edit elsewhere beats my earlier one.
        let later = CommentEditPolicy.merged(
            localBody: "mine",
            localEditedAt: editedAt,
            incomingBody: "later",
            incomingEditedAt: editedAt.addingTimeInterval(60)
        )
        XCTAssertEqual(later.body, "later")
    }

    func testServerRoundingOfEditedAtDoesNotCountAsNewer() {
        let local = Date(timeIntervalSince1970: 100.123_456)
        let fromServer = Date(timeIntervalSince1970: 100.123)
        XCTAssertFalse(CommentEditPolicy.isNewer(local, than: fromServer))
        let merged = CommentEditPolicy.merged(
            localBody: "same", localEditedAt: local, incomingBody: "same", incomingEditedAt: fromServer
        )
        XCTAssertEqual(merged.editedAt, fromServer)
    }

    func testReuploadsOnlyMyEditsTheCloudStillHasTheOldBodyFor() {
        let editedAt = Date(timeIntervalSince1970: 100)
        let local = [
            comment(id: "mine-pending", author: "_me", body: "new", editedAt: editedAt),
            comment(id: "mine-landed", author: "_me", body: "new", editedAt: editedAt),
            comment(id: "mine-never-uploaded", author: "_me", body: "new", editedAt: editedAt),
            comment(id: "mine-unedited", author: "_me"),
            comment(id: "mine-deleted", author: "_me", editedAt: editedAt, deletedAt: editedAt),
            comment(id: "theirs-edited", author: "_partner", body: "new", editedAt: editedAt),
        ]
        let cloud = [
            comment(id: "mine-pending", author: "_me", body: "old"),
            comment(id: "mine-landed", author: "_me", body: "new", editedAt: editedAt),
            comment(id: "mine-unedited", author: "_me"),
            comment(id: "mine-deleted", author: "_me"),
            comment(id: "theirs-edited", author: "_partner", body: "old"),
        ]

        let ids = CommentEditPolicy.editsNeedingReupload(
            local: local,
            cloud: cloud,
            currentMemberID: "_me"
        ).map(\.id)

        XCTAssertEqual(ids, ["mine-pending"])
    }
}
