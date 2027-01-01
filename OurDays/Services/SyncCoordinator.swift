import BackgroundTasks
import Foundation
import Observation
import OSLog
import SwiftData
import UIKit
import UserNotifications

private let syncLogger = Logger(
    subsystem: "com.leeberty.CoupleCalendar",
    category: "Sync"
)

private func syncInfo(_ message: String) {
    #if DEBUG
    print("[Sync] \(message)")
    #endif
    syncLogger.info("\(message, privacy: .public)")
}

private struct SyncTimingLog {
    private let startedAt = Date()
    private var previousMark = Date()

    mutating func mark(_ label: String) {
        let now = Date()
        let stepDuration = now.timeIntervalSince(previousMark)
        let totalDuration = now.timeIntervalSince(startedAt)
        previousMark = now
        syncInfo(
            String(
                format: "foregroundSync %@ step=%.3fs total=%.3fs",
                label,
                stepDuration,
                totalDuration
            )
        )
    }
}

/// Posts user-facing local notifications. Abstracted so the (untestable) UNUserNotificationCenter
/// side effects stay out of SyncCoordinator's decision flow.
@MainActor
protocol LocalNotificationScheduling {
    func post(_ notifications: [PlannedLocalNotification], strings: ShareCalStrings, partnerName: String) async
    /// Record names of the visible CloudKit pushes still in Notification Center.
    func deliveredPushRecordNames() async -> Set<String>
}

@MainActor
struct UserNotificationScheduler: LocalNotificationScheduling {
    func deliveredPushRecordNames() async -> Set<String> {
        let delivered = await UNUserNotificationCenter.current().deliveredNotifications()
        return Set(delivered.compactMap {
            CloudKitPushRecordNamePolicy.recordName(fromRemoteNotification: $0.request.content.userInfo)
        })
    }

    func post(_ notifications: [PlannedLocalNotification], strings: ShareCalStrings, partnerName: String) async {
        guard !notifications.isEmpty else { return }
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        guard settings.authorizationStatus == .authorized
            || settings.authorizationStatus == .provisional else { return }

        for planned in notifications {
            let content = UNMutableNotificationContent()
            let text = LocalNotificationContentPolicy.content(
                for: planned.kind,
                strings: strings,
                partnerName: partnerName
            )
            content.title = text.title
            content.body = text.body
            content.sound = .default
            // Reuse the stable id as the request identifier so the same underlying
            // event is coalesced rather than duplicated across syncs.
            let request = UNNotificationRequest(
                identifier: planned.id,
                content: content,
                trigger: nil
            )
            try? await center.add(request)
        }
    }
}

/// Who is asking to join my invite-only share, as the last check found them. In
/// memory only: the requests live on the share, so every check reads them fresh (sync,
/// pull-to-refresh, and a short timer while the pairing card is on screen).
@MainActor
@Observable
final class ShareAccessRequestInbox {
    static let shared = ShareAccessRequestInbox()

    private(set) var offered: [ShareAccessRequester] = []
    /// False after a check found no invite-only share waiting for someone (a link
    /// share, nobody's share yet, or a partner already joined): nothing to poll for.
    /// A failed check leaves it as it was, so a network blip does not stop the polling.
    private(set) var shareTakesRequests = true

    func clear() {
        if !offered.isEmpty { offered = [] }
        shareTakesRequests = false
    }

    func remove(id: String) {
        offered.removeAll { $0.id == id }
    }

    /// Reads the requesters, lets the partner whose share I joined in without a tap
    /// (the second leg of pairing), and keeps the rest that may be offered. Returns
    /// whether someone was let in automatically. Never throws: a failed read leaves
    /// the last list.
    @discardableResult
    func refresh(cloudKit: CloudKitCoupleSpaceService, settings: SettingsStore) async -> Bool {
        guard CloudKitCoupleSpaceService.supportsShareAccessRequests else { return false }
        let requesters: [ShareAccessRequester]?
        do {
            requesters = try await cloudKit.pendingShareAccessRequesters()
        } catch {
            syncInfo("shareAccessRequests read failed error=\(describeCloudKitFailure(error))")
            return false
        }
        guard let requesters else {
            clear()
            return false
        }
        shareTakesRequests = true
        let decisions = CloudKitShareAccessRequestPolicy.decisions(
            for: requesters,
            acceptedParticipantIDs: settings.outgoingShareParticipantIDs,
            partnerShareOwnerID: settings.partnerShareOwnerID
        )
        var approvedAutomatically = false
        for item in decisions where item.decision == .approveAutomatically {
            do {
                approvedAutomatically = try await cloudKit.approveShareAccessRequester(id: item.requester.id) || approvedAutomatically
            } catch {
                syncInfo("shareAccessRequests automatic approval failed error=\(describeCloudKitFailure(error))")
            }
        }
        let offered = decisions.filter { $0.decision == .offer }.map(\.requester)
        if offered != self.offered { self.offered = offered }
        return approvedAutomatically
    }
}

/// Partner side of an invite-only share: asks its owner to let me in, and remembers
/// that I am waiting so the pairing card says so across launches until sync sees the
/// owner's zone.
@MainActor
enum ShareAccessRequestSender {
    /// Posted (object: the share `URL`) when a tapped link turned out to be an
    /// invite-only share I was not let into yet; RootView sends the request.
    static let uninvitedLinkNotification = Notification.Name("ShareCalUninvitedShareLink")

    /// A tapped uninvited link waiting for RootView, which may not be listening yet on a
    /// cold start; it takes the link when it appears as well as on the notification.
    /// `.withoutURL`: iOS handed over the stub metadata of an invite-only share, which
    /// carries no URL (seen on the iOS 26.3 simulator), so the request can only be sent
    /// from the pasted link.
    enum UninvitedLink: Equatable {
        case url(URL)
        case withoutURL
    }

    private(set) static var pendingUninvitedLink: UninvitedLink?

    static func storeUninvitedLink(_ link: UninvitedLink) {
        pendingUninvitedLink = link
        NotificationCenter.default.post(name: uninvitedLinkNotification, object: nil)
    }

    static func consumeUninvitedLink() -> UninvitedLink? {
        defer { pendingUninvitedLink = nil }
        return pendingUninvitedLink
    }

    /// See `CloudKitShareAccessRequestPolicy.shouldLookForApprovedShare`. When a shared
    /// zone is readable, hands it to the accepted-share path (RootView runs a forced
    /// sync and pairing resolution adopts the partner). Returns whether it did.
    @discardableResult
    static func adoptApprovedShareIfAny(cloudKit: CloudKitCoupleSpaceService, settings: SettingsStore) async -> Bool {
        guard CloudKitShareAccessRequestPolicy.shouldLookForApprovedShare(
            supportsAccessRequests: CloudKitCoupleSpaceService.supportsShareAccessRequests,
            partnerShareOwnerID: settings.partnerShareOwnerID,
            outgoingParticipantIDs: settings.outgoingShareParticipantIDs,
            hasPendingRequest: settings.pendingShareAccessRequestURL != nil
        ), let zoneIDs = try? await cloudKit.fetchSharedCoupleSpaceZoneIDs(),
           CloudKitShareAccessRequestPolicy.requestIsAnswered(
               sharedZoneOwnerIDs: zoneIDs.map(\.ownerName),
               zoneOwnerIDsWhenRequested: []
           ) else { return false }
        syncInfo("shareAccessRequests found an approved share asked for outside OurDays")
        ShareCalAcceptedShareSignal.markAccepted(partnerOwnerID: nil)
        return true
    }

    /// False where access requests do not exist (before iOS 26): then only the owner
    /// adding me by phone number or email gets me in.
    static func send(url: URL, cloudKit: CloudKitCoupleSpaceService, settings: SettingsStore) async throws -> Bool {
        guard CloudKitCoupleSpaceService.supportsShareAccessRequests else { return false }
        let zonesBefore = (try? await cloudKit.fetchSharedCoupleSpaceZoneIDs().map(\.ownerName)) ?? []
        guard try await cloudKit.requestShareAccessIfSupported(url: url) else { return false }
        settings.pendingShareAccessRequestZoneOwnerIDs = zonesBefore
        settings.pendingShareAccessRequestURL = url.absoluteString
        return true
    }
}

@MainActor
struct SyncCoordinator {
    let calendarAccess: CalendarAccessService
    let eventMirrorService: EventMirrorService
    let cloudKit: CloudKitCoupleSpaceService?
    var notificationScheduler: LocalNotificationScheduling = UserNotificationScheduler()

    /// The one entry point screens use for a user-visible sync (pull-to-refresh,
    /// `.task`, post-edit). `foregroundSync` sets `syncPhase = .syncing` synchronously on
    /// entry and everything runs on the main actor, so this single guard already prevents
    /// overlapping/reentrant syncs from the UI.
    static func syncIfIdle(services: AppServices, settings: SettingsStore, modelContext: ModelContext) async {
        guard settings.syncPhase != .syncing else { return }
        let coordinator = SyncCoordinator(
            calendarAccess: services.calendarAccess,
            eventMirrorService: services.eventMirrorService,
            cloudKit: services.cloudKitIfAvailable
        )
        // Run the sync in its own task. View-scoped callers (`.task`, `.refreshable`) are
        // cancelled when their view goes away, e.g. closing an event sheet while its
        // open-sync is still running; inherited, that cancellation reaches CloudKit's
        // async calls and aborts a healthy sync. Awaiting `.value` keeps the
        // pull-to-refresh spinner until the sync ends.
        await Task {
            await coordinator.foregroundSync(modelContext: modelContext, settings: settings)
        }.value
    }

    func foregroundSync(
        modelContext: ModelContext,
        settings: SettingsStore,
        forceCloudKit: Bool = false
    ) async {
        settings.syncPhase = .syncing
        settings.lastSyncError = nil
        var timing = SyncTimingLog()
        syncInfo("foregroundSync begin")
        let agenda = LiveAgenda.shared
        let syncID = agenda?.startSync()
        let originalRelationship = settings.agendaRelationship

        do {
            let syncedAt = Date()
            var shouldRunCloudKit = CloudKitForegroundSyncPolicy.shouldRunCloudKit(
                iCloudSharingEnabled: settings.iCloudSharingEnabled,
                hasStartedPairing: settings.hasStartedPairing,
                partnerShareOwnerID: settings.partnerShareOwnerID,
                outgoingShareParticipantIDs: settings.outgoingShareParticipantIDs,
                hasPendingShareAccessRequest: settings.pendingShareAccessRequestURL != nil,
                forceCloudKit: forceCloudKit
            )
            // The member ID must be the CloudKit userRecordID before any mirrors
            // are generated or uploaded; without it, cloud sync cannot run.
            if shouldRunCloudKit, let cloudKit, !settings.hasSyncedMemberID {
                do {
                    let member = try await cloudKit.fetchCurrentUserRecordID()
                    let sameRequest = agenda?.isLatest(syncID) == true && originalRelationship == settings.agendaRelationship
                    settings.currentMemberID = member
                    if sameRequest && settings.agendaAccountChanged { settings.agendaAccountChanged = false }
                    timing.mark("memberIDFetched")
                } catch {
                    settings.lastSyncError = CloudKitSharingFailureMessage.userFacingMessage(for: error)
                    shouldRunCloudKit = false
                    timing.mark("memberIDFetchFailed")
                }
            }
            if shouldRunCloudKit, let cloudKit, settings.hasSyncedMemberID {
                // Only a reported account change needs confirmation. Normal
                // calendar imports add no CloudKit round trips.
                if agenda?.isLatest(syncID) == true, settings.agendaAccountChanged,
                   originalRelationship == settings.agendaRelationship,
                   let user = try? await cloudKit.fetchCurrentUserRecordID(),
                   user == settings.currentMemberID, agenda?.isLatest(syncID) == true,
                   originalRelationship == settings.agendaRelationship {
                    settings.agendaAccountChanged = false
                }
                await cloudKit.rememberZoneChanges(forAccountID: settings.currentMemberID)
            }
            // Before the ShareCal fallback below: a new device takes the calendar
            // selection (and the rest) my other devices already made.
            var relayedSettings: (settings: OwnRelayedSettings, calendars: [CalendarDescriptor]?)?
            if let cloudKit, settings.iCloudSharingEnabled, settings.hasSyncedMemberID {
                relayedSettings = await relayOwnSettings(cloudKit: cloudKit, settings: settings)
                timing.mark("ownSettingsRelayed ok=\(relayedSettings != nil)")
            }
            if settings.selectedCalendarIDs.isEmpty {
                let calendar = try calendarAccess.ensureShareCalCalendar()
                settings.selectedCalendarIDs = ShareCalCalendarBootstrapPolicy.selectedCalendarIDs(
                    afterEnsuring: calendar,
                    currentSelection: settings.selectedCalendarIDs
                )
            }
            timing.mark("calendarSelectionReady selected=\(settings.selectedCalendarIDs.count)")

            let localAccessRequests = try modelContext.fetch(FetchDescriptor<CalendarAccessRequest>())
            if settings.hasStartedPairing || settings.partnerShareOwnerID != nil || !settings.outgoingShareParticipantIDs.isEmpty {
                settings.markPairingDateIfNeeded(at: syncedAt)
            }
            let pairingDate = settings.pairingDate ?? PairingDatePolicy.normalizedPairingDate(syncedAt)
            let sharingWindows = CalendarSharingWindowPolicy.effectiveWindows(
                now: pairingDate,
                accessRequests: localAccessRequests
            )
            let window = CalendarSharingWindowPolicy.enclosingInterval(for: sharingWindows)
            // One selection for the whole sync: the switches can change while it waits on
            // CloudKit, and events read by one selection must not be judged by another.
            let selectedCalendarIDs = settings.selectedCalendarIDs
            let sourceEvents = calendarAccess.events(
                from: window.start,
                to: window.end,
                selectedCalendarIDs: selectedCalendarIDs
            )
            timing.mark("localEventsFetched count=\(sourceEvents.count)")
            if settings.hasSyncedMemberID {
                let migrationDefaults = EventMirrorKeyPolicy.defaultRecordNames(
                    for: sourceEvents,
                    ownerMemberID: settings.currentMemberID
                )
                try migrateUnsyncedLocalStateIfNeeded(
                    currentMemberID: settings.currentMemberID,
                    sourceEvents: sourceEvents,
                    defaultRecordNames: migrationDefaults,
                    modelContext: modelContext
                )
            }
            let existingShadows = try modelContext.fetch(FetchDescriptor<LocalEventShadow>())
            let existingLocalMirrors = try localMirrors(
                ownerMemberID: settings.currentMemberID,
                modelContext: modelContext
            )
            timing.mark(
                "localStateLoaded accessRequests=\(localAccessRequests.count) shadows=\(existingShadows.count) mirrors=\(existingLocalMirrors.count)"
            )
            // Every device reads its own private zone incrementally via `ZoneChangeFeed`
            // before key resolution and uploads symmetrically with opaque record names
            // (pairing-sync-integrity decision 0025).
            let reconcilesWithCloud = OwnMirrorReconciliationPolicy.shouldReconcileWithCloud(existingShadows: existingShadows)
            var cloudOwnMirrors: [EventMirror]?
            if shouldRunCloudKit, let cloudKit {
                cloudOwnMirrors = try await cloudKit.fetchOwnEventMirrors(currentMemberID: settings.currentMemberID)
                timing.mark("cloudOwnMirrorsFetched count=\(cloudOwnMirrors?.count ?? 0)")
            }
            let hardDeletedMirrors = eventMirrorService.mirrorsOutsideSharingWindows(
                existingLocalMirrors,
                sharingWindows: sharingWindows
            )
            let hardDeletedMirrorKeys = Set(hardDeletedMirrors.map(\.mirrorKey))
            let retainedLocalMirrors = existingLocalMirrors.filter { !hardDeletedMirrorKeys.contains($0.mirrorKey) }
            let retainedShadows = existingShadows.filter { !hardDeletedMirrorKeys.contains($0.mirrorKey) }
            let defaultRecordNames = EventMirrorKeyPolicy.defaultRecordNames(
                for: sourceEvents,
                ownerMemberID: settings.currentMemberID,
                existingShadows: retainedShadows
            )
            // An event or a whole series moved to another time keeps its records, so
            // the comments on them stay. Records about to be purged are not reused.
            let localKeptKeys = EventMirrorKeyPolicy.keptKeysForRescheduledEvents(
                sourceEvents,
                existingShadows: retainedShadows,
                existingMirrors: retainedLocalMirrors + (cloudOwnMirrors ?? []),
                defaultRecordNames: defaultRecordNames
            )
            if !localKeptKeys.isEmpty {
                syncInfo("foregroundSync rescheduled events keep their keys count=\(localKeptKeys.count)")
            }
            let sharedEvents = EventMirrorService.sharedEvents(
                sourceEvents,
                selectedCalendarIDs: selectedCalendarIDs,
                sharingWindows: sharingWindows
            )
            let stableKeys = EventStableKeyPolicy.stableKeys(for: sharedEvents)
            let confirmedKeys = Set(existingShadows.filter { $0.lastUploadedAt != nil }.map(\.id))
            let confirmedLiveKeys = Set(existingShadows.filter { $0.lastUploadedAt != nil && !$0.isTombstone }.map(\.id))
            let confirmedTombstoneKeys = confirmedKeys.subtracting(confirmedLiveKeys)
            let ownCalendarIDs = calendarAccess.authorizationState().canReadEvents
                ? Set(calendarAccess.calendars().map(\.id))
                : selectedCalendarIDs
            let adoption = OwnRecordAdoptionPolicy.resolve(
                events: sharedEvents,
                ownerMemberID: settings.currentMemberID,
                defaultRecordNames: defaultRecordNames,
                stableKeys: stableKeys,
                keptKeys: localKeptKeys,
                confirmedKeys: confirmedLiveKeys,
                confirmedTombstoneKeys: confirmedTombstoneKeys,
                shadowCalendarIDs: Dictionary(
                    existingShadows.map { ($0.id, $0.calendarIdentifier) },
                    uniquingKeysWith: { first, _ in first }
                ),
                cloudOwnMirrors: cloudOwnMirrors ?? [],
                cloudCoversWholeZone: cloudOwnMirrors != nil,
                ownCalendarIDs: ownCalendarIDs,
                now: syncedAt
            )
            let keptKeys = adoption.keptKeys
            if !adoption.adoptedKeys.isEmpty || !adoption.heldKeys.isEmpty || !adoption.relinquishedKeys.isEmpty {
                syncInfo(
                    "foregroundSync own records adopted=\(adoption.adoptedKeys.count) held=\(adoption.heldKeys.count) relinquished=\(adoption.relinquishedKeys.count)"
                )
            }
            let mirrors = eventMirrorService.makeMirrors(
                from: sourceEvents,
                selectedCalendarIDs: selectedCalendarIDs,
                ownerMemberID: settings.currentMemberID,
                visibility: settings.defaultVisibility,
                sharingWindows: sharingWindows,
                keptKeys: keptKeys,
                defaultRecordNames: defaultRecordNames
            ).filter { !adoption.heldKeys.contains($0.mirrorKey) }
            // Shadows are recorded without an upload stamp; the stamp is set
            // only after CloudKit writes succeed, so events synced before
            // pairing still upload once a partner exists.
            let activeShadows = eventMirrorService.makeShadows(
                from: sourceEvents,
                selectedCalendarIDs: selectedCalendarIDs,
                ownerMemberID: settings.currentMemberID,
                visibility: settings.defaultVisibility,
                uploadedAt: nil,
                sharingWindows: sharingWindows,
                keptKeys: keptKeys,
                defaultRecordNames: defaultRecordNames
            ).filter { !adoption.heldKeys.contains($0.id) }
            // Held events are still here; relinquished records belong to another device or
            // calendar copy and must not be tombstoned in CloudKit.
            let currentMirrorKeys = Set(mirrors.map(\.mirrorKey))
                .union(adoption.heldKeys)
                .union(adoption.relinquishedKeys)
            let deletedShadows = eventMirrorService.deletedShadows(
                existingEventKeys: currentMirrorKeys,
                shadows: retainedShadows,
                selectedCalendarIDs: selectedCalendarIDs,
                syncWindow: window
            )
            let deletedMirrorsFromShadows = eventMirrorService.deletedMirrorTombstones(
                for: deletedShadows,
                existingMirrors: retainedLocalMirrors,
                deletedAt: syncedAt
            )
            let deletedMirrorsFromExistingLocalState = eventMirrorService.deletedMirrorTombstones(
                existingEventKeys: currentMirrorKeys,
                existingMirrors: retainedLocalMirrors,
                selectedCalendarIDs: selectedCalendarIDs,
                syncWindow: window,
                deletedAt: syncedAt
            )
            var deletedMirrorByKey: [String: EventMirror] = [:]
            for mirror in deletedMirrorsFromShadows + deletedMirrorsFromExistingLocalState {
                deletedMirrorByKey[mirror.mirrorKey] = mirror
            }
            let deletedMirrors = deletedMirrorByKey.keys.sorted().compactMap { deletedMirrorByKey[$0] }
            // A duplicate given up, not a deleted event: nothing should find it by its key.
            for mirror in deletedMirrors where adoption.yieldedKeys.contains(mirror.mirrorKey) {
                mirror.stableKey = ""
            }
            let mirrorsForSync = mirrors + deletedMirrors
            let mirrorsNeedingCloudUpload = OwnRecordUploadFilterPolicy.includingSharedKeyGroups(
                CloudKitMirrorSyncPolicy.mirrorsNeedingUpload(
                    mirrorsForSync,
                    activeShadows: activeShadows,
                    existingShadows: existingShadows,
                    existingLocalMirrors: existingLocalMirrors,
                    cloudOwnMirrors: cloudOwnMirrors
                ),
                among: mirrorsForSync
            )
            syncInfo(
                "foregroundSync mirror upload candidates total=\(mirrorsForSync.count) changed=\(mirrorsNeedingCloudUpload.count) hardDeletes=\(hardDeletedMirrors.count)"
            )

            try upsert(mirrors: mirrorsForSync, modelContext: modelContext)
            try upsert(shadows: activeShadows + deletedShadows, modelContext: modelContext)
            if !adoption.relinquishedKeys.isEmpty {
                try purgeShadows(mirrorKeys: adoption.relinquishedKeys, modelContext: modelContext)
            }
            timing.mark("localMirrorsUpserted mirrors=\(mirrorsForSync.count) shadows=\(activeShadows.count + deletedShadows.count)")
            let localInvitations = try modelContext.fetch(FetchDescriptor<EventInvitation>())
            let invitationCheck = InvitationLocalEventSyncPolicy.reconcileAcceptedInvitations(
                localInvitations,
                seenInvitationIDs: settings.invitationIDsWithLocalEventSeen,
                canReadCalendar: calendarAccess.authorizationState().canReadEvents,
                now: syncedAt,
                localEventExists: { invitation in
                    calendarAccess.localEventExists(for: invitation)
                }
            )
            let canceledInvitations = invitationCheck.canceled
            settings.invitationIDsWithLocalEventSeen = invitationCheck.seenInvitationIDs
            if !canceledInvitations.isEmpty {
                try modelContext.save()
                agenda?.invitationsChanged(settings: settings, in: modelContext)
            }
            if shouldRunCloudKit {
                guard let cloudKit else {
                    settings.lastSyncError = settings.strings.cloudKitSyncDisabledLocalBuild
                    try purge(mirrors: hardDeletedMirrors, modelContext: modelContext)
                    try purgeShadows(mirrorKeys: hardDeletedMirrorKeys, modelContext: modelContext)
                    settings.lastSyncAt = .now
                    settings.syncPhase = .idle
                    timing.mark("finishedWithoutCloudKit")
                    return
                }

                // Resolve who the partner is BEFORE any cloud write: while a
                // pairing conflict is unresolved (e.g. a stranger joined the
                // share), nothing may be uploaded to the still-readable share.
                var pairingChangeCountAtStart = settings.localPairingChangeCount
                // Unpairing (or accepting a share) while this sync waits on CloudKit leaves
                // it holding the old pairing; writing that back would undo the change.
                let pairingChangedMeanwhile = { settings.localPairingChangeCount != pairingChangeCountAtStart }
                async let outgoingParticipantIDsTask = cloudKit.fetchOutgoingShareParticipantIDs(
                    ownerMemberID: settings.currentMemberID
                )
                let listingRelationship = settings.agendaRelationship
                async let sharedZoneIDsTask = LiveAgenda.incomingZones(
                    syncID, relationship: listingRelationship, host: agenda, settings: settings
                ) {
                    try await cloudKit.fetchSharedCoupleSpaceZoneIDs()
                }
                let outgoingParticipantIDs = try await outgoingParticipantIDsTask
                timing.mark("cloudOutgoingParticipantsFetched count=\(outgoingParticipantIDs.count)")
                let fetchedSharedZoneIDs = try await sharedZoneIDsTask
                timing.mark("cloudSharedZonesFetched count=\(fetchedSharedZoneIDs.count)")

                let previousPartnerShareOwnerID = settings.partnerShareOwnerID
                let previousOutgoingParticipantIDs = settings.outgoingShareParticipantIDs
                let resolution = TwoPersonPairingPolicy.resolve(
                    storedPartnerID: previousPartnerShareOwnerID,
                    outgoingAcceptedParticipantIDs: outgoingParticipantIDs,
                    sharedZoneOwnerIDs: fetchedSharedZoneIDs.map(\.ownerName)
                )
                if pairingChangedMeanwhile() {
                    timing.mark("cloudPairingResetDuringSync")
                    settings.lastSyncAt = .now
                    settings.syncPhase = .idle
                    try purge(mirrors: hardDeletedMirrors, modelContext: modelContext)
                    try purgeShadows(mirrorKeys: hardDeletedMirrorKeys, modelContext: modelContext)
                    return
                }
                settings.pairingConflict = resolution.conflict
                settings.outgoingShareParticipantIDs = outgoingParticipantIDs
                if resolution.conflict != nil {
                    // Do not upload, import, or clean up anything until the user
                    // picks a partner; otherwise we could expose fresh data to a
                    // participant who is about to be rejected, or mix two
                    // people's data.
                    agenda?.invalidate()
                    timing.mark("cloudPairingConflictDetected")
                    settings.lastSyncAt = .now
                    settings.syncPhase = .idle
                    try purge(mirrors: hardDeletedMirrors, modelContext: modelContext)
                    try purgeShadows(mirrorKeys: hardDeletedMirrorKeys, modelContext: modelContext)
                    return
                }
                // Both halves of the pairing change together: written across awaits, the
                // status would pass through a half-pairing (an unpairing partner reads as
                // "waiting for you to share" for a moment) and the UI would react to it.
                settings.partnerShareOwnerID = resolution.partnerID
                if agenda?.isLatest(syncID) == true { agenda?.observe(.init(settings)) }
                var pairingDayConfirmed = false
                // Still paired to the same person although an unpair is on record (one
                // of my devices went through a clear this one never saw): say so, so the
                // pairing day keeps travelling (pairing-sync-integrity decision 0021).
                if let confirmedAt = PairingDateRelayPolicy.confirmation(
                    previousPartnerID: previousPartnerShareOwnerID,
                    resolvedPartnerID: resolution.partnerID,
                    hasConflict: resolution.conflict != nil,
                    pairingDate: settings.pairingDate,
                    pairingDateIsRecovered: settings.pairingDateIsRecovered,
                    clearedAt: settings.pairingClearedAt,
                    confirmedAt: settings.pairingConfirmedAt,
                    now: syncedAt
                ) {
                    settings.pairingConfirmedAt = confirmedAt
                    pairingDayConfirmed = true
                    syncInfo("foregroundSync pairing day confirmed after a recorded unpair")
                }
                // The partner note travels per partner; a new device learns who the
                // partner is only here. Same main-actor turn, so the note prompt never
                // sees the partner without the note.
                if let relayedSettings {
                    settings.adoptRelayedSettings(relayedSettings.settings, calendars: relayedSettings.calendars)
                }
                if pairingDayConfirmed, settings.iCloudSharingEnabled {
                    // Upload the confirmation now rather than on the next sync.
                    _ = await relayOwnSettings(cloudKit: cloudKit, settings: settings)
                }

                // After the partner and their note are in place (same main-actor turn
                // above); these await CloudKit.
                if settings.pendingShareAccessRequestURL != nil,
                   CloudKitShareAccessRequestPolicy.requestIsAnswered(
                       sharedZoneOwnerIDs: fetchedSharedZoneIDs.map(\.ownerName),
                       zoneOwnerIDsWhenRequested: settings.pendingShareAccessRequestZoneOwnerIDs
                   ) {
                    settings.clearPendingShareAccessRequest()
                    timing.mark("shareAccessRequestAnswered")
                }
                if outgoingParticipantIDs.isEmpty, settings.hasStartedPairing || settings.partnerShareOwnerID != nil {
                    if await ShareAccessRequestInbox.shared.refresh(cloudKit: cloudKit, settings: settings) {
                        timing.mark("shareAccessRequestApprovedAutomatically")
                    }
                } else {
                    ShareAccessRequestInbox.shared.clear()
                }
                if PartnerDeparturePolicy.partnerHasLeft(
                    previousPartnerID: previousPartnerShareOwnerID,
                    previousOutgoingParticipantIDs: previousOutgoingParticipantIDs,
                    resolvedPartnerID: resolution.partnerID,
                    outgoingParticipantIDs: outgoingParticipantIDs
                ) {
                    // The partner unpaired (left my share, deleted theirs). Take back my
                    // half too, so both of us start over from step 1 instead of me holding
                    // an invitation nobody is coming back to.
                    settings.clearPairingState()
                    pairingChangeCountAtStart = settings.localPairingChangeCount
                    do {
                        try await cloudKit.stopSharing(ownerMemberID: settings.currentMemberID)
                        try await cloudKit.purgeExPartnerRecordsFromPrivateZone(currentMemberID: settings.currentMemberID)
                        timing.mark("cloudPartnerLeftSharingStopped")
                    } catch {
                        timing.mark("cloudPartnerLeftCleanupFailed")
                    }
                    try ShareCalLocalDataCleanupService.purgeSharedOwnerData(
                        ownerMemberIDs: ICloudSharingTeardownPolicy.localOwnerIDsToPurge(
                            partnerShareOwnerID: previousPartnerShareOwnerID
                        ),
                        modelContext: modelContext
                    )
                }

                // Reinstall reconciliation: until this install has confirmed one cloud
                // write (fresh install over existing iCloud data) the ordinary tombstone
                // diff has no trustworthy "previous state", so events that vanished
                // while the app was gone would stay live in the cloud for the partner.
                // Use our own cloud mirrors as that previous state instead.
                var reconciledTombstones: [EventMirror] = []
                // Only records this device has uploaded: on a Mac the persisted own mirrors
                // also hold my other devices' records, which they purge themselves.
                let cloudHardDeletedMirrors = hardDeletedMirrors.filter { confirmedKeys.contains($0.mirrorKey) }
                if reconcilesWithCloud, let cloudOwnMirrors {
                    reconciledTombstones = eventMirrorService.deletedMirrorTombstones(
                        existingEventKeys: currentMirrorKeys,
                        existingMirrors: cloudOwnMirrors,
                        selectedCalendarIDs: selectedCalendarIDs,
                        syncWindow: window,
                        deletedAt: syncedAt
                    )
                    timing.mark("cloudOwnMirrorsReconciled cloud=\(cloudOwnMirrors.count) tombstones=\(reconciledTombstones.count)")
                }
                // What the cloud already holds as it is isn't written again; a record first
                // taken from my other device this sync stands until the event changes here.
                let mirrorsToUpload = OwnRecordUploadFilterPolicy.uploads(
                    mirrorsNeedingCloudUpload + reconciledTombstones,
                    cloudByKey: cloudOwnMirrors.map { copies in
                        Dictionary(copies.map { ($0.mirrorKey, $0) }, uniquingKeysWith: { first, _ in first })
                    },
                    adoptedKeys: adoption.adoptedKeys
                )
                let uploadedMirrorKeys = Set(mirrorsToUpload.map(\.mirrorKey))
                let cloudBackedMirrorKeys = uploadedMirrorKeys.union(cloudOwnMirrors?.map(\.mirrorKey) ?? [])

                let accessRequestsNeedingCloudUpload = CalendarAccessRequestCloudUploadPolicy.requestsNeedingUpload(
                    localAccessRequests,
                    currentMemberID: settings.currentMemberID
                )
                let hasCloudWrites = !mirrorsToUpload.isEmpty
                    || !cloudHardDeletedMirrors.isEmpty
                    || !canceledInvitations.isEmpty
                    || !accessRequestsNeedingCloudUpload.isEmpty
                let shouldUpdateShareRootMetadata = settings.hasStartedPairing
                    || settings.partnerShareOwnerID != nil
                    || !settings.outgoingShareParticipantIDs.isEmpty
                if hasCloudWrites || shouldUpdateShareRootMetadata {
                    try await cloudKit.ensureShareRoot(ownerMemberID: settings.currentMemberID)
                    timing.mark("cloudShareRootReady")
                    if shouldUpdateShareRootMetadata {
                        try await saveCurrentMemberProfileIfPossible(
                            cloudKit: cloudKit,
                            settings: settings,
                            relayConfirmed: relayedSettings != nil
                        )
                        timing.mark("cloudMemberProfileChecked")
                    }
                    if hasCloudWrites {
                        try await cloudKit.saveMirrorsForSync(mirrorsToUpload)
                        try upsert(mirrors: mirrorsToUpload, modelContext: modelContext)
                        timing.mark("cloudMirrorsSaved count=\(mirrorsToUpload.count)")
                        try await cloudKit.deleteMirrorsForSync(cloudHardDeletedMirrors)
                        timing.mark("cloudHardDeletesSaved count=\(cloudHardDeletedMirrors.count)")
                        // CloudKit accepted the mirror writes — stamp only shadows backed
                        // by an uploaded or existing cloud record.
                        for shadow in activeShadows + deletedShadows where cloudBackedMirrorKeys.contains(shadow.id) {
                            shadow.lastUploadedAt = syncedAt
                        }
                        try upsert(shadows: activeShadows + deletedShadows, modelContext: modelContext)
                        for invitation in canceledInvitations {
                            try await cloudKit.saveInvitationForSync(invitation, currentMemberID: settings.currentMemberID)
                        }
                        timing.mark("cloudCanceledInvitationsSaved count=\(canceledInvitations.count)")
                        for request in accessRequestsNeedingCloudUpload {
                            try await cloudKit.saveCalendarAccessRequestForSync(
                                request,
                                currentMemberID: settings.currentMemberID
                            )
                        }
                        timing.mark("cloudAccessRequestsSaved count=\(accessRequestsNeedingCloudUpload.count)")
                    }
                } else {
                    timing.mark("cloudWritesSkipped")
                }
                // Checked against the cloud with nothing to write: the events whose record
                // the cloud holds as it is count as uploaded. Only those: a shadow with no
                // record behind it must not pass for confirmed.
                if !hasCloudWrites, let cloudOwnMirrors {
                    let cloudKeys = Set(cloudOwnMirrors.map(\.mirrorKey))
                    for shadow in activeShadows + deletedShadows
                    where shadow.lastUploadedAt == nil && cloudKeys.contains(shadow.id) {
                        shadow.lastUploadedAt = syncedAt
                    }
                    try upsert(shadows: activeShadows + deletedShadows, modelContext: modelContext)
                }

                if !resolution.sharedZoneOwnerIDsToLeave.isEmpty {
                    try await cloudKit.deleteAcceptedSharedZones(ownerIDs: resolution.sharedZoneOwnerIDsToLeave)
                    try ShareCalLocalDataCleanupService.purgeSharedOwnerData(
                        ownerMemberIDs: Set(resolution.sharedZoneOwnerIDsToLeave),
                        modelContext: modelContext
                    )
                    timing.mark("cloudStaleSharedZonesLeft count=\(resolution.sharedZoneOwnerIDsToLeave.count)")
                }
                let activeSharedZoneIDs = fetchedSharedZoneIDs.filter { $0.ownerName == resolution.partnerID }
                timing.mark("cloudActiveSharedZones selected=\(activeSharedZoneIDs.count)")
                let agendaRequest = agenda?.isLatest(syncID) == true && !activeSharedZoneIDs.isEmpty
                    && !pairingChangedMeanwhile() ? agenda?.begin(settings) : nil

                async let accessRequestsTask = cloudKit.fetchCalendarAccessRequests(sharedZoneIDs: activeSharedZoneIDs)
                async let sharedMirrorsTask = LiveAgenda.incoming(agendaRequest, host: agenda, settings: settings) {
                    try await cloudKit.fetchSharedEventMirrors(sharedZoneIDs: activeSharedZoneIDs)
                }
                async let commentsTask = cloudKit.fetchEventCommentsByZone(sharedZoneIDs: activeSharedZoneIDs)
                // My own zone after the writes above; shares its download with the comments.
                async let ownMirrorsTask = cloudKit.fetchOwnEventMirrors(currentMemberID: settings.currentMemberID)
                async let invitationsTask = cloudKit.fetchEventInvitations(sharedZoneIDs: activeSharedZoneIDs)
                async let memberProfilesTask = LiveAgenda.incoming(agendaRequest, host: agenda, settings: settings) {
                    try await cloudKit.fetchMemberProfiles(sharedZoneIDs: activeSharedZoneIDs)
                }
                if let cloudOwnMirrors {
                    // Persist this device's generated mirrors (not the cloud copy for
                    // un-uploaded adopted records) so subsequent syncs do not mistake a
                    // still-lagging local calendar for a new local edit and overwrite
                    // the cloud copy with stale content.
                    let generatedForPersistence = mirrorsForSync + reconciledTombstones
                    let remainingCloud = cloudOwnMirrors.filter { !hardDeletedMirrorKeys.contains($0.mirrorKey) }
                    let persisted = OwnMirrorReconciliationPolicy.persistedOwnMirrors(
                        generated: generatedForPersistence,
                        cloud: remainingCloud
                    )
                    try replaceOwnMirrors(with: persisted, modelContext: modelContext, ownerMemberID: settings.currentMemberID)
                    timing.mark("cloudOwnMirrorsImported count=\(cloudOwnMirrors.count) persisted=\(persisted.count)")
                }

                // Import only what belongs to this pairing: a record whose other party is
                // neither me nor the resolved partner is an ex-partner's leftover.
                let fetchedAccessRequests = try await accessRequestsTask
                let cloudAccessRequests = PartnerScopedDataPolicy.scoped(
                    fetchedAccessRequests,
                    currentMemberID: settings.currentMemberID,
                    partnerID: resolution.partnerID
                )
                try upsert(accessRequests: cloudAccessRequests, modelContext: modelContext)
                timing.mark("cloudAccessRequestsFetched count=\(cloudAccessRequests.count)")
                if pairingChangedMeanwhile() {
                    timing.mark("cloudPairingResetDuringSync")
                    settings.lastSyncAt = .now
                    settings.syncPhase = .idle
                    try purge(mirrors: hardDeletedMirrors, modelContext: modelContext)
                    try purgeShadows(mirrorKeys: hardDeletedMirrorKeys, modelContext: modelContext)
                    return
                }
                let partnerShareOwnerID = resolution.partnerID
                if partnerShareOwnerID != nil || !settings.outgoingShareParticipantIDs.isEmpty {
                    settings.hasStartedPairing = true
                    settings.markPairingDateIfNeeded(at: syncedAt)
                }
                let memberProfiles = try await memberProfilesTask
                settings.partnerSyncedDisplayName = MemberProfileDisplayPolicy.partnerSyncedDisplayName(
                    from: memberProfiles,
                    partnerID: partnerShareOwnerID
                )
                let partnerSyncedAvatar = MemberProfileDisplayPolicy.partnerSyncedAvatar(
                    from: memberProfiles,
                    partnerID: partnerShareOwnerID
                )
                if settings.partnerSyncedAvatar != partnerSyncedAvatar {
                    settings.partnerSyncedAvatar = partnerSyncedAvatar
                }
                if let report = MemberProfileDisplayPolicy.partnerZoneReport(
                    from: memberProfiles,
                    partnerID: partnerShareOwnerID
                ) {
                    var display = settings.calendarDisplay
                    if display.adoptPartnerReport(report, now: .now) { settings.calendarDisplay = display }
                }
                let sharedMirrors = try await sharedMirrorsTask
                let ownMirrorKeys = Set(
                    (try localMirrors(ownerMemberID: settings.currentMemberID, modelContext: modelContext))
                        .map(\.mirrorKey)
                )
                let importableSharedMirrors = CloudKitSharedDatabaseImportPolicy.importableMirrors(
                    sharedMirrors,
                    currentMemberID: settings.currentMemberID,
                    excludingMirrorKeys: ownMirrorKeys
                )
                timing.mark("cloudSharedMirrorsFetched count=\(sharedMirrors.count) importable=\(importableSharedMirrors.count)")
                let ownerIDsToPurge = Set([previousPartnerShareOwnerID, partnerShareOwnerID].compactMap { $0 })
                do {
                    for ownerID in ownerIDsToPurge {
                        try purgeStalePartnerMirrors(
                            importedMirrors: ownerID == partnerShareOwnerID ? importableSharedMirrors : [],
                            partnerShareOwnerID: ownerID,
                            modelContext: modelContext
                        )
                    }
                    try upsert(mirrors: importableSharedMirrors, modelContext: modelContext)
                } catch {
                    agenda?.reject(agendaRequest, settings: settings)
                    throw error
                }
                // Do not leave a withdrawn title on screen while unrelated
                // comment or invitation downloads are pending.
                agenda?.imported(agendaRequest, settings: settings, in: modelContext, awaitingInvitations: true)
                let fetchedCommentsByZone = try await commentsTask
                let fetchedComments = fetchedCommentsByZone.flatMap(\.comments)
                let cloudComments = PartnerScopedDataPolicy.scoped(
                    fetchedComments,
                    currentMemberID: settings.currentMemberID,
                    partnerID: resolution.partnerID
                )
                try upsert(comments: cloudComments, modelContext: modelContext)
                timing.mark("cloudCommentsFetched count=\(cloudComments.count)")
                let fetchedInvitations = try await invitationsTask
                let cloudInvitations = PartnerScopedDataPolicy.scoped(
                    fetchedInvitations,
                    currentMemberID: settings.currentMemberID,
                    partnerID: resolution.partnerID
                )
                try upsert(invitations: cloudInvitations, modelContext: modelContext)
                agenda?.imported(agendaRequest, settings: settings, in: modelContext)
                timing.mark("cloudInvitationsFetched count=\(cloudInvitations.count)")
                let ownMirrorsAfterWrites = try await ownMirrorsTask
                // Only with my other devices' selection taken in: an old one here could take
                // back, or put back, what I changed there.
                if let relayedSettings, let calendars = relayedSettings.calendars {
                    let sharedCalendarIDs = selectedCalendarIDs.union(settings.selectedCalendarIDs)
                    let unchecked = settings.uncheckedCalendars
                    try await withdrawUncheckedCalendars(
                        CalendarWithdrawalPolicy.plan(
                            cloudOwnMirrors: ownMirrorsAfterWrites,
                            generated: mirrors,
                            currentKeys: currentMirrorKeys,
                            shadows: try modelContext.fetch(FetchDescriptor<LocalEventShadow>()),
                            sharedCalendarIDs: sharedCalendarIDs,
                            calendars: calendars,
                            unchecked: unchecked,
                            selectionIsDeliberate: (settings.calendarSelectionUpdatedAt ?? .distantPast) > .distantPast,
                            syncStartedAt: syncedAt
                        ),
                        cloudKit: cloudKit,
                        modelContext: modelContext
                    )
                    settings.forgetUncheckedCalendars(UncheckedCalendarPolicy.settled(
                        unchecked,
                        sharedCalendarIDs: sharedCalendarIDs,
                        relayedReferences: Set(relayedSettings.settings.calendars?.references ?? []),
                        calendars: calendars
                    ))
                    timing.mark("cloudUncheckedCalendarsWithdrawn")
                }
                try ShareCalLocalDataCleanupService.purgeForeignPartnerData(
                    currentMemberID: settings.currentMemberID,
                    partnerID: resolution.partnerID,
                    modelContext: modelContext
                )

                // Reliability for terminal decisions made in a tab (fire-and-forget
                // upload): re-upload any local decision the just-fetched server copy
                // hasn't caught up to, so a failed/missed one-shot upload self-heals on
                // a later sync rather than being made permanent by the merge guard.
                // Compares against post-import local state; self-limiting once the
                // server agrees. See notifications decision 0003.
                let localRequestsForReupload = try modelContext.fetch(FetchDescriptor<CalendarAccessRequest>())
                let requestsToReupload = CalendarAccessRequestReuploadPolicy.ownerDecisionsNeedingReupload(
                    local: localRequestsForReupload,
                    cloud: cloudAccessRequests,
                    currentMemberID: settings.currentMemberID
                )
                for request in requestsToReupload {
                    try await cloudKit.saveCalendarAccessRequestForSync(request, currentMemberID: settings.currentMemberID)
                }
                timing.mark("cloudAccessRequestDecisionsReuploaded count=\(requestsToReupload.count)")

                let localInvitationsForReupload = try modelContext.fetch(FetchDescriptor<EventInvitation>())
                let invitationsToReupload = InvitationReuploadPolicy.responsesNeedingReupload(
                    local: localInvitationsForReupload,
                    cloud: cloudInvitations,
                    currentMemberID: settings.currentMemberID
                )
                for invitation in invitationsToReupload {
                    try await cloudKit.saveInvitationForSync(invitation, currentMemberID: settings.currentMemberID)
                }
                timing.mark("cloudInvitationResponsesReuploaded count=\(invitationsToReupload.count)")

                // Self-heal optimistic creates (req2): a created invitation whose upload
                // never landed keeps `needsCloudKitUpload` set; re-push it and clear the
                // flag on success so it stops retrying. Creator data lives in our private
                // zone (never read back), so this is flag-driven, not diff-driven.
                let creationsToReupload = InvitationReuploadPolicy.creationsNeedingReupload(
                    local: localInvitationsForReupload,
                    currentMemberID: settings.currentMemberID
                )
                for invitation in creationsToReupload {
                    try await cloudKit.saveInvitationForSync(invitation, currentMemberID: settings.currentMemberID)
                    invitation.needsCloudKitUpload = false
                }
                if !creationsToReupload.isEmpty {
                    try? modelContext.save()
                }
                timing.mark("cloudInvitationCreationsReuploaded count=\(creationsToReupload.count)")

                // Same self-heal for comment deletes and edits: the swipe / edit uploads
                // once; if the cloud copy still shows the comment, or its older body, push
                // it again to the zone the comment was read from.
                let localCommentsForReupload = try modelContext.fetch(FetchDescriptor<EventComment>())
                let commentChangesToReupload = CommentDeletionPolicy.deletionsNeedingReupload(
                    local: localCommentsForReupload,
                    cloud: cloudComments,
                    currentMemberID: settings.currentMemberID
                ) + CommentEditPolicy.editsNeedingReupload(
                    local: localCommentsForReupload,
                    cloud: cloudComments,
                    currentMemberID: settings.currentMemberID
                )
                let commentZoneByID = Dictionary(
                    fetchedCommentsByZone.flatMap { zone in zone.comments.map { ($0.id, zone.zoneID) } },
                    uniquingKeysWith: { first, _ in first }
                )
                for comment in commentChangesToReupload {
                    guard let zoneID = commentZoneByID[comment.id] else { continue }
                    try await cloudKit.saveCommentForSync(comment, inFetchedZone: zoneID)
                }
                timing.mark("cloudCommentChangesReuploaded count=\(commentChangesToReupload.count)")

                // Deleted events leave the cloud for good once their tombstone is 30 days
                // old (`EventTombstonePurgePolicy`). Last and best-effort: the rows stay
                // until the cloud delete succeeds, so a failure is retried next sync.
                let expiredTombstones = EventTombstonePurgePolicy.expiredTombstones(
                    localOwnMirrors: try localMirrors(ownerMemberID: settings.currentMemberID, modelContext: modelContext),
                    cloudOwnMirrors: ownMirrorsAfterWrites,
                    liveKeys: currentMirrorKeys,
                    confirmedKeys: confirmedKeys,
                    ownCalendarIDs: ownCalendarIDs,
                    now: syncedAt
                )
                if !expiredTombstones.isEmpty {
                    do {
                        let ownZoneComments = fetchedCommentsByZone
                            .filter { $0.zoneID == cloudKit.zoneID }
                            .flatMap(\.comments)
                        try await cloudKit.deleteOwnZoneCommentsForSync(
                            EventTombstonePurgePolicy.commentsToPurge(ownZoneComments, purged: expiredTombstones)
                        )
                        try await cloudKit.deleteMirrorsForSync(expiredTombstones)
                        try purgeTombstones(
                            expiredTombstones,
                            ownerMemberID: settings.currentMemberID,
                            modelContext: modelContext
                        )
                        timing.mark("cloudExpiredTombstonesPurged count=\(expiredTombstones.count)")
                    } catch {
                        syncInfo("foregroundSync expired tombstone purge failed; retrying next sync error=\(error.localizedDescription)")
                    }
                }
            } else if !settings.iCloudSharingEnabled {
                agenda?.invalidate(.unpaired)
                settings.partnerShareOwnerID = nil
                settings.partnerSyncedDisplayName = nil
                settings.partnerSyncedAvatar = nil
                settings.outgoingShareParticipantIDs = []
                settings.pairingConflict = nil
                settings.hasStartedPairing = false
            } else {
                timing.mark("cloudSyncSkippedUnpaired")
            }
            try purge(mirrors: hardDeletedMirrors, modelContext: modelContext)
            try purgeShadows(mirrorKeys: hardDeletedMirrorKeys, modelContext: modelContext)

            await postPendingNotifications(modelContext: modelContext, settings: settings, syncedAt: syncedAt)
            settings.lastSyncAt = .now
            settings.syncPhase = .idle
            timing.mark("finished")
        } catch let error where SyncCancellationPolicy.isCancellation(error) {
            // Not a failure: no banner, and `lastSyncAt` stays put so the next
            // automatic sync is not throttled away.
            settings.syncPhase = .idle
            timing.mark("cancelled")
        } catch {
            settings.lastSyncError = CloudKitSharingFailureMessage.userFacingMessage(for: error)
            settings.syncPhase = .failed
            timing.mark("failed")
        }
    }

    /// After a sync imports the partner's latest data, surface anything new since the
    /// last check as system notifications, then advance the high-water mark. Runs only
    /// once a baseline exists (first sync just sets the baseline — see LocalNotificationPolicy).
    private func postPendingNotifications(
        modelContext: ModelContext,
        settings: SettingsStore,
        syncedAt: Date
    ) async {
        var planned: [PlannedLocalNotification]
        do {
            let comments = try modelContext.fetch(FetchDescriptor<EventComment>())
            let mirrors = try modelContext.fetch(FetchDescriptor<EventMirror>())
            let invitations = try modelContext.fetch(FetchDescriptor<EventInvitation>())
            let accessRequests = try modelContext.fetch(FetchDescriptor<CalendarAccessRequest>())
            func pending(pushedRecordNames: Set<String>) -> [PlannedLocalNotification] {
                LocalNotificationPolicy.pending(
                    comments: comments,
                    mirrors: mirrors,
                    invitations: invitations,
                    accessRequests: accessRequests,
                    currentMemberID: settings.currentMemberID,
                    since: settings.lastNotifiedAt,
                    pushedRecordNames: pushedRecordNames
                )
            }
            let seen = Set(settings.seenPushRecordNames)
            planned = pending(pushedRecordNames: seen)
            // Something a visible push may already have shown: look at what is still
            // in Notification Center before repeating it (notifications decision 0004).
            if SeenPushPolicy.mayHaveBeenPushed(planned) {
                let delivered = await notificationScheduler.deliveredPushRecordNames()
                if !delivered.isEmpty {
                    planned = pending(pushedRecordNames: seen.union(delivered))
                }
            }
        } catch {
            // Notifications are best-effort; never let them fail a sync.
            settings.lastNotifiedAt = syncedAt
            return
        }
        if !planned.isEmpty {
            await notificationScheduler.post(
                planned,
                strings: settings.strings,
                partnerName: settings.partnerStatusDisplayName
            )
        }
        settings.lastNotifiedAt = syncedAt
    }

    /// Brings the settings that follow me (note name, calendar selection, visibility,
    /// language, 动态 read position) in line with my other devices
    /// (pairing-sync-integrity 0013). Best-effort: offline, or a Production schema
    /// without the record type, must never fail the sync. Returns the merged copy so it
    /// can be applied again once the partner is known.
    private func relayOwnSettings(
        cloudKit: CloudKitCoupleSpaceService,
        settings: SettingsStore
    ) async -> (settings: OwnRelayedSettings, calendars: [CalendarDescriptor]?)? {
        let calendars = calendarAccess.authorizationState().canReadEvents ? calendarAccess.calendars() : nil
        if ProcessInfo.processInfo.isMacCatalystApp || ProcessInfo.processInfo.isiOSAppOnMac {
            let stamp = OwnEventUploadPolicy.macActivityStamp(previous: settings.macUploadsOwnEventsAt, now: .now)
            if settings.macUploadsOwnEventsAt != stamp { settings.macUploadsOwnEventsAt = stamp }
        }
        do {
            let cloud = try await cloudKit.fetchOwnSettings()
            settings.checkArrivedCalendars(cloudCalendars: cloud?.calendars, calendars: calendars)
            let merged = OwnSettingsRelayMergePolicy.merge(
                local: settings.relayedSettingsSnapshot(calendars: calendars, cloudCalendars: cloud?.calendars),
                cloud: cloud
            )
            settings.adoptRelayedSettings(merged, calendars: calendars)
            if OwnSettingsRelayMergePolicy.needsUpload(merged: merged, cloud: cloud) {
                try await cloudKit.saveOwnSettings(merged)
            }
            settings.rememberRelayedCalendars(merged, calendars: calendars)
            return (merged, calendars)
        } catch {
            syncInfo("relayOwnSettings failed error=\(describeCloudKitFailure(error))")
            return nil
        }
    }

    private func migrateUnsyncedLocalStateIfNeeded(
        currentMemberID: String,
        sourceEvents: [CalendarSourceEvent],
        defaultRecordNames: [String: String],
        modelContext: ModelContext
    ) throws {
        let unsyncedOwner = MemberIDPolicy.unsyncedMemberID
        let unsyncedDescriptor = FetchDescriptor<EventMirror>(
            predicate: #Predicate { $0.ownerMemberID == unsyncedOwner }
        )
        let unsyncedMirrors = try modelContext.fetch(unsyncedDescriptor)
        guard !unsyncedMirrors.isEmpty else { return }

        let allShadows = try modelContext.fetch(FetchDescriptor<LocalEventShadow>())
        let plan = UnsyncedLocalMigrationPolicy.plan(
            currentMemberID: currentMemberID,
            existingMirrors: unsyncedMirrors,
            existingShadows: allShadows,
            sourceEvents: sourceEvents,
            defaultRecordNames: defaultRecordNames
        )
        guard !plan.mirrorKeysToDelete.isEmpty else { return }

        for mirror in unsyncedMirrors where plan.mirrorKeysToDelete.contains(mirror.mirrorKey) {
            modelContext.delete(mirror)
        }
        for shadow in allShadows where plan.shadowIDsToDelete.contains(shadow.id) {
            modelContext.delete(shadow)
        }
        let comments = try modelContext.fetch(FetchDescriptor<EventComment>())
        for comment in comments {
            if comment.authorMemberID == unsyncedOwner {
                comment.authorMemberID = currentMemberID
            }
            if let remapped = plan.commentKeyRemapping[comment.eventMirrorID] {
                comment.eventMirrorID = remapped
            }
        }
        try modelContext.save()
        syncInfo(
            "foregroundSync migrated pre-pairing local state mirrors=\(plan.mirrorKeysToDelete.count) shadows=\(plan.shadowIDsToDelete.count)"
        )
    }

    private func localMirrors(ownerMemberID: String, modelContext: ModelContext) throws -> [EventMirror] {
        let descriptor = FetchDescriptor<EventMirror>(
            predicate: #Predicate { $0.ownerMemberID == ownerMemberID }
        )
        return try modelContext.fetch(descriptor)
    }

    private func saveCurrentMemberProfileIfPossible(
        cloudKit: CloudKitCoupleSpaceService,
        settings: SettingsStore,
        relayConfirmed: Bool
    ) async throws {
        guard let displayName = PairingSettingsPolicy.normalizedDisplayName(settings.currentDisplayName) else {
            return
        }
        // The save awaits the network, and I can change the zone setting meanwhile: judge
        // and settle by what is true now.
        let zoneInput = ownZoneReportInput(settings: settings, relayConfirmed: relayConfirmed)
        let zoneRequestCount = settings.ownZoneSyncRequestCount
        let ownerMemberID = settings.currentMemberID
        let result = try await cloudKit.saveMemberProfileForSync(
            ownerMemberID: ownerMemberID,
            displayName: displayName,
            avatar: settings.currentAvatar,
            localUpdatedAt: settings.currentProfileUpdatedAt,
            zoneReport: { OwnZoneReportPolicy.decide(zoneInput, cloud: $0) }
        )
        // Another account signed in meanwhile starts with a clean state of its own.
        if settings.currentMemberID == ownerMemberID {
            let zoneState = OwnZoneReportPolicy.settle(
                local: settings.ownZoneReportState,
                input: zoneInput,
                outcome: result.zone,
                inputsStillCurrent: settings.ownZoneSyncRequestCount == zoneRequestCount
            )
            if settings.ownZoneReportState != zoneState { settings.ownZoneReportState = zoneState }
        }
        if let newer = result.newerCloudProfile {
            // Changed on my other device: take it instead of writing this device's
            // older copy back (which would also re-push both devices).
            settings.adoptOwnProfile(newer)
        }
    }

    private func ownZoneReportInput(settings: SettingsStore, relayConfirmed: Bool) -> OwnZoneReportPolicy.Input {
        // The system zone is cached per process; a background launch may outlive a flight.
        NSTimeZone.resetSystemTimeZone()
        let isPhone = UIDevice.current.userInterfaceIdiom == .phone && !ProcessInfo.processInfo.isiOSAppOnMac
        return OwnZoneReportPolicy.Input(
            device: TimeZone.autoupdatingCurrent.identifier,
            mode: settings.ownZoneMode,
            relayConfirmed: relayConfirmed,
            lastSeenDevice: settings.ownZoneReportState.lastSeenDevice,
            explicit: settings.ownZoneReportState.reportRequested,
            isPhoneInForeground: isPhone && UIApplication.shared.applicationState == .active,
            lastForegroundClaimAt: settings.ownZoneReportState.foregroundClaimAt,
            now: .now
        )
    }

    /// Every device keeps its own mirrors plus the cloud copies of the rest of my records
    /// (`OwnMirrorReconciliationPolicy.persistedOwnMirrors`).
    private func replaceOwnMirrors(
        with cloudMirrors: [EventMirror],
        modelContext: ModelContext,
        ownerMemberID: String
    ) throws {
        let cloudKeys = Set(cloudMirrors.map(\.mirrorKey))
        for local in try localMirrors(ownerMemberID: ownerMemberID, modelContext: modelContext)
        where !cloudKeys.contains(local.mirrorKey) {
            modelContext.delete(local)
        }
        try upsert(mirrors: cloudMirrors, modelContext: modelContext)
    }

    private func upsert(mirrors: [EventMirror], modelContext: ModelContext) throws {
        for mirror in mirrors {
            try EventMirrorStore.upsert(mirror, modelContext: modelContext)
        }
        try modelContext.save()
    }

    private func upsert(shadows: [LocalEventShadow], modelContext: ModelContext) throws {
        for shadow in shadows {
            let shadowID = shadow.id
            let descriptor = FetchDescriptor<LocalEventShadow>(
                predicate: #Predicate { $0.id == shadowID }
            )
            if let existing = try modelContext.fetch(descriptor).first {
                existing.localEventIdentifier = shadow.localEventIdentifier
                existing.calendarIdentifier = shadow.calendarIdentifier
                existing.occurrenceStartDate = shadow.occurrenceStartDate
                existing.fingerprint = shadow.fingerprint
                existing.cloudKitRecordName = shadow.cloudKitRecordName
                // nil means "upload not confirmed this sync" — never erase a
                // previous confirmation with it.
                existing.lastUploadedAt = shadow.lastUploadedAt ?? existing.lastUploadedAt
                existing.isTombstone = shadow.isTombstone
            } else {
                modelContext.insert(shadow)
            }
        }
        try modelContext.save()
    }

    private func upsert(comments: [EventComment], modelContext: ModelContext) throws {
        for comment in comments {
            let commentID = comment.id
            let descriptor = FetchDescriptor<EventComment>(
                predicate: #Predicate { $0.id == commentID }
            )
            if let existing = try modelContext.fetch(descriptor).first {
                existing.eventMirrorID = comment.eventMirrorID
                existing.authorMemberID = comment.authorMemberID
                // A local edit whose upload hasn't landed keeps its body (CommentEditPolicy).
                let edit = CommentEditPolicy.merged(
                    localBody: existing.body,
                    localEditedAt: existing.editedAt,
                    incomingBody: comment.body,
                    incomingEditedAt: comment.editedAt
                )
                existing.body = edit.body
                existing.createdAt = comment.createdAt
                existing.editedAt = edit.editedAt
                existing.deletedAt = CommentDeletionPolicy.mergedDeletedAt(
                    local: existing.deletedAt,
                    incoming: comment.deletedAt
                )
                existing.isRead = comment.isRead
                existing.cloudKitRecordName = comment.cloudKitRecordName
            } else {
                modelContext.insert(comment)
            }
        }
        try modelContext.save()
    }

    private func upsert(invitations: [EventInvitation], modelContext: ModelContext) throws {
        for invitation in invitations {
            let invitationID = invitation.id
            let descriptor = FetchDescriptor<EventInvitation>(
                predicate: #Predicate { $0.id == invitationID }
            )
            if let existing = try modelContext.fetch(descriptor).first {
                // Same status-aware guard as access requests: never let a stale `pending`
                // server copy roll back a local accept/decline whose upload is still in
                // flight. See InvitationImportMergePolicy / notifications decision 0003.
                guard InvitationImportMergePolicy.shouldApplyIncoming(
                    existingStatus: existing.status,
                    existingUpdatedAt: existing.updatedAt,
                    incomingStatus: invitation.status,
                    incomingUpdatedAt: invitation.updatedAt
                ) else { continue }
                existing.creatorMemberID = invitation.creatorMemberID
                existing.inviteeMemberID = invitation.inviteeMemberID
                existing.title = invitation.title
                existing.startDate = invitation.startDate
                existing.endDate = invitation.endDate
                existing.isAllDay = invitation.isAllDay
                existing.location = invitation.location
                existing.notes = invitation.notes
                existing.statusRawValue = invitation.statusRawValue
                existing.createdAt = invitation.createdAt
                existing.updatedAt = invitation.updatedAt
                // Preserve this device's own EventKit identifier: another device's copy
                // never carries a valid identifier for this device.
                existing.cloudKitRecordName = invitation.cloudKitRecordName
            } else {
                modelContext.insert(invitation)
            }
        }
        try modelContext.save()
    }

    private func upsert(accessRequests: [CalendarAccessRequest], modelContext: ModelContext) throws {
        for request in accessRequests {
            let requestID = request.id
            let descriptor = FetchDescriptor<CalendarAccessRequest>(
                predicate: #Predicate { $0.id == requestID }
            )
            if let existing = try modelContext.fetch(descriptor).first {
                // Status-aware merge: a stale `pending` server copy must never roll back
                // a local decision (e.g. a just-approved request whose upload hasn't
                // landed), and a decision must always win over pending regardless of
                // cross-device clock skew. See CalendarAccessRequestImportMergePolicy.
                guard CalendarAccessRequestImportMergePolicy.shouldApplyIncoming(
                    existingStatus: existing.status,
                    existingUpdatedAt: existing.updatedAt,
                    incomingStatus: request.status,
                    incomingUpdatedAt: request.updatedAt
                ) else { continue }
                existing.requesterMemberID = request.requesterMemberID
                existing.ownerMemberID = request.ownerMemberID
                existing.requestedStartDate = request.requestedStartDate
                existing.requestedEndDate = request.requestedEndDate
                existing.statusRawValue = request.statusRawValue
                existing.createdAt = request.createdAt
                existing.updatedAt = request.updatedAt
                existing.cloudKitRecordName = request.cloudKitRecordName
                existing.sourceRawValue = request.sourceRawValue
            } else {
                modelContext.insert(request)
            }
        }
        try modelContext.save()
    }

    private func purge(
        mirrors: [EventMirror],
        modelContext: ModelContext
    ) throws {
        guard !mirrors.isEmpty else { return }
        let mirrorKeys = Set(mirrors.map(\.mirrorKey))
        let existingMirrors = try modelContext.fetch(FetchDescriptor<EventMirror>())
        for mirror in existingMirrors where mirrorKeys.contains(mirror.mirrorKey) {
            modelContext.delete(mirror)
        }
        try modelContext.save()
    }

    /// Carries out a `CalendarWithdrawalPolicy` plan. The local rows change only once the
    /// cloud has, so a failure leaves everything to be found again next sync.
    private func withdrawUncheckedCalendars(
        _ plan: CalendarWithdrawalPolicy.Plan,
        cloudKit: CloudKitCoupleSpaceService,
        modelContext: ModelContext
    ) async throws {
        let uploads = plan.withdrawals + plan.restorations
        if !uploads.isEmpty {
            syncInfo("foregroundSync unchecked calendars withdrawn=\(plan.withdrawals.count) restored=\(plan.restorations.count)")
            try await cloudKit.saveMirrorsForSync(uploads)
        }
        try upsert(mirrors: uploads + plan.settledMirrors, modelContext: modelContext)
        let goneKeys = plan.settledShadowKeys.union(plan.withdrawals.map(\.mirrorKey))
        guard !goneKeys.isEmpty else { return }
        for shadow in try modelContext.fetch(FetchDescriptor<LocalEventShadow>()) where goneKeys.contains(shadow.id) {
            shadow.isTombstone = true
        }
        try modelContext.save()
    }

    /// Removes my purged tombstones' local rows: the mirror, its shadow and its comments.
    private func purgeTombstones(
        _ tombstones: [EventMirror],
        ownerMemberID: String,
        modelContext: ModelContext
    ) throws {
        let mirrorKeys = Set(tombstones.map(\.mirrorKey))
        let localComments = try modelContext.fetch(FetchDescriptor<EventComment>())
        for comment in EventTombstonePurgePolicy.commentsToPurge(localComments, purged: tombstones) {
            modelContext.delete(comment)
        }
        for mirror in try localMirrors(ownerMemberID: ownerMemberID, modelContext: modelContext)
        where mirrorKeys.contains(mirror.mirrorKey) && mirror.deletedAt != nil {
            modelContext.delete(mirror)
        }
        try purgeShadows(mirrorKeys: mirrorKeys, modelContext: modelContext)
        try modelContext.save()
    }

    private func purgeShadows(
        mirrorKeys: Set<String>,
        modelContext: ModelContext
    ) throws {
        guard !mirrorKeys.isEmpty else { return }
        let existingShadows = try modelContext.fetch(FetchDescriptor<LocalEventShadow>())
        for shadow in existingShadows where mirrorKeys.contains(shadow.mirrorKey) {
            modelContext.delete(shadow)
        }
        try modelContext.save()
    }

    private func purgeStalePartnerMirrors(
        importedMirrors: [EventMirror],
        partnerShareOwnerID: String,
        modelContext: ModelContext
    ) throws {
        let importedMirrorKeys = Set(importedMirrors.map(\.mirrorKey))
        let existingMirrors = try modelContext.fetch(FetchDescriptor<EventMirror>())
        for mirror in existingMirrors
            where mirror.ownerMemberID == partnerShareOwnerID
                && !importedMirrorKeys.contains(mirror.mirrorKey) {
            modelContext.delete(mirror)
        }
        try modelContext.save()
    }
}

/// The 「继续使用现有 iCloud 数据」 path's identity step, shared by RootView and the
/// reinstall smoke diagnostic. The regular sync only imports the partner's zone, so the
/// pairing date and our own nickname/avatar (which the partner already knows us by) would
/// otherwise be lost on a reinstall and overwritten by whatever the fresh install prompted
/// for. Best-effort: anything it cannot read stays as the user entered it.
@MainActor
enum ExistingICloudDataIdentityRecovery {
    static func restore(cloudKit: CloudKitCoupleSpaceService, settings: SettingsStore) async {
        if !settings.hasSyncedMemberID {
            guard let memberID = try? await cloudKit.fetchCurrentUserRecordID() else { return }
            settings.currentMemberID = memberID
        }
        let identity = await cloudKit.fetchExistingICloudIdentity(ownerMemberID: settings.currentMemberID)
        let recovered = ExistingICloudDataRecoveryPolicy.recoveredState(
            shareRootCreatedAt: identity.shareRootCreatedAt,
            ownProfile: identity.ownProfile
        )
        if let pairingDate = recovered.pairingDate {
            settings.setRecoveredPairingDate(pairingDate)
        }
        if let displayName = recovered.displayName {
            settings.currentDisplayName = displayName
            settings.currentAvatar = recovered.avatar
            settings.currentProfileUpdatedAt = identity.ownProfile?.updatedAt
            settings.hasCompletedInitialProfilePrompt = true
        }
    }

    /// Adopts the nickname/avatar this Apple ID already has in the cloud, so a second
    /// device (or a reinstall) skips the first-run nickname prompt instead of writing a
    /// new, newer name over it. Returns whether a profile was adopted.
    @discardableResult
    static func restoreOwnProfile(cloudKit: CloudKitCoupleSpaceService, settings: SettingsStore) async -> Bool {
        if !settings.hasSyncedMemberID {
            guard let memberID = try? await cloudKit.fetchCurrentUserRecordID() else { return false }
            settings.currentMemberID = memberID
        }
        let identity = await cloudKit.fetchExistingICloudIdentity(ownerMemberID: settings.currentMemberID)
        let recovered = ExistingICloudDataRecoveryPolicy.recoveredState(
            shareRootCreatedAt: nil,
            ownProfile: identity.ownProfile
        )
        // The user may have typed a name while the lookup ran; theirs wins.
        guard let displayName = recovered.displayName,
              PairingSettingsPolicy.normalizedDisplayName(settings.currentDisplayName) == nil else { return false }
        settings.currentDisplayName = displayName
        settings.currentAvatar = recovered.avatar
        settings.currentProfileUpdatedAt = identity.ownProfile?.updatedAt
        settings.hasCompletedInitialProfilePrompt = true
        return true
    }
}

/// Runs the sync pipeline from background entry points (silent CloudKit push,
/// BGAppRefresh) — outside the SwiftUI view tree that drives foreground syncs
/// (notifications decision 0002). Holds the SAME SettingsStore/AppServices/container
/// instances the UI uses, so background writes propagate to the live UI and the
/// existing-iCloud-data safety gate is honored everywhere.
///
/// Lives here (not in OurDaysApp.swift) because the @main file is not a member
/// of the test target; the scene delegate that schedules refreshes needs this type
/// visible when the app sources are compiled into the test bundle.
@MainActor
final class ShareCalBackgroundSyncRunner {
    static let shared = ShareCalBackgroundSyncRunner()

    private var modelContainer: ModelContainer?
    private var settings: SettingsStore?
    private var services: AppServices?
    private var isRunning = false

    private init() {}

    func configure(modelContainer: ModelContainer, settings: SettingsStore, services: AppServices) {
        self.modelContainer = modelContainer
        self.settings = settings
        self.services = services
    }

    /// A visible CloudKit push arrived while the app was open, or was tapped: remember
    /// its record so the next sync does not announce the same thing again.
    func notePushSeen(userInfo: [AnyHashable: Any]) {
        guard let settings,
              let recordName = CloudKitPushRecordNamePolicy.recordName(fromRemoteNotification: userInfo) else { return }
        settings.seenPushRecordNames = SeenPushPolicy.remembering(recordName, in: settings.seenPushRecordNames)
    }

    /// Runs the full sync pipeline to completion. Returns true if a sync actually ran
    /// (i.e. new partner data may have been fetched), false if it was skipped.
    @discardableResult
    func runSync() async -> Bool {
        guard let modelContainer, let settings, let services else { return false }
        guard services.isCloudKitEnabled else { return false }
        guard !isRunning, settings.syncPhase != .syncing else { return false }
        // Honor the existing-iCloud-data recovery gate exactly as the foreground callers
        // do (notifications decision 0001): never auto-sync/merge while the user has not
        // decided what to do with pre-existing iCloud data. The gate is a pure function
        // of SettingsStore, so the background path enforces it identically.
        guard !ExistingICloudDataRecoveryPolicy.shouldDeferAutomaticSync(
            hasResolvedPrompt: settings.hasResolvedExistingICloudDataPrompt,
            hasStartedPairing: settings.hasStartedPairing,
            partnerShareOwnerID: settings.partnerShareOwnerID,
            outgoingShareParticipantIDs: settings.outgoingShareParticipantIDs,
            lastSyncAt: settings.lastSyncAt
        ) else { return false }

        isRunning = true
        defer { isRunning = false }

        let context = ModelContext(modelContainer)
        let coordinator = SyncCoordinator(
            calendarAccess: services.calendarAccess,
            eventMirrorService: services.eventMirrorService,
            cloudKit: services.cloudKitIfAvailable
        )
        // A push / BGAppRefresh is itself the authoritative "there may be new data"
        // signal, so force the CloudKit leg (bypasses the time throttle, still guards
        // against concurrent runs above).
        await coordinator.foregroundSync(modelContext: context, settings: settings, forceCloudKit: true)
        return true
    }

    /// Queue the next opportunistic background refresh, when one is worthwhile. No-op
    /// for unpaired or CloudKit-disabled installs (nothing to fetch).
    func scheduleAppRefresh() {
        guard let settings, let services else { return }
        guard BackgroundRefreshSchedulePolicy.shouldSchedule(
            isCloudKitEnabled: services.isCloudKitEnabled,
            hasStartedPairing: settings.hasStartedPairing,
            partnerShareOwnerID: settings.partnerShareOwnerID,
            outgoingShareParticipantIDs: settings.outgoingShareParticipantIDs
        ) else { return }
        let request = BGAppRefreshTaskRequest(identifier: BackgroundRefreshSchedulePolicy.taskIdentifier)
        request.earliestBeginDate = BackgroundRefreshSchedulePolicy.earliestBeginDate(from: Date())
        do {
            try BGTaskScheduler.shared.submit(request)
        } catch {
            // submit fails on the simulator and when over budget; best-effort only.
            NSLog("ShareCal BGAppRefresh submit failed: \(error)")
        }
    }

    /// Run a scheduled BGAppRefresh: chain the next one first (so the cadence survives
    /// even if this run is killed), run the sync within the OS time budget, and always
    /// report completion. Expiration cancels the in-flight sync; the next run catches up
    /// because the pipeline is idempotent and `lastNotifiedAt` only advances after
    /// notifications post.
    func handleAppRefresh(_ task: BGAppRefreshTask) {
        scheduleAppRefresh()
        let work = Task { @MainActor in
            await runSync()
            task.setTaskCompleted(success: !Task.isCancelled)
        }
        task.expirationHandler = { work.cancel() }
    }
}
