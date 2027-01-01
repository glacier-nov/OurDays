import CloudKit
import CryptoKit
import Foundation
import SwiftData
import UIKit

@MainActor
enum ShareCalLaunchDiagnostics {
    static func runIfRequested(
        services: AppServices,
        settings: SettingsStore,
        modelContext: ModelContext,
        arguments: [String] = ProcessInfo.processInfo.arguments
    ) async {
        #if DEBUG
        // First, so nothing later in this launch works on data about to be deleted.
        if ShareCalLaunchDiagnosticPolicy.shouldPurgeSmokeTestData(arguments: arguments) {
            do {
                let events = try services.calendarAccess.deleteLeftoverShareCalSmokeEvents()
                try services.calendarAccess.removeSmokeCalendar()
                let records = try await services.cloudKit.purgeSmokeTestRecordsFromPrivateZone()
                NSLog("%@ purgeSmokeTestData succeeded records=%d events=%d", diag, records, events)
            } catch {
                NSLog("%@ purgeSmokeTestData failed: %@", diag, String(describing: error))
            }
        }
        if ShareCalLaunchDiagnosticPolicy.shouldDeleteICloudData(arguments: arguments) {
            do {
                try await services.cloudKit.deleteICloudData(ownerMemberID: settings.currentMemberID)
                NSLog("%@ deleteICloudData succeeded", diag)
            } catch {
                NSLog("%@ deleteICloudData failed: %@", diag, String(describing: error))
            }
        }
        if ShareCalLaunchDiagnosticPolicy.shouldHardDeleteOwnTombstones(arguments: arguments) {
            do {
                let records = try await services.cloudKit.hardDeleteOwnTombstonesForSmoke()
                NSLog("%@ hardDeleteOwnTombstones succeeded records=%d", diag, records)
            } catch {
                NSLog("%@ hardDeleteOwnTombstones failed: %@", diag, String(describing: error))
            }
        }
        if let title = ShareCalLaunchDiagnosticPolicy.seedSmokeCalendarEventTitle(arguments: arguments) {
            do {
                let calendar = try services.calendarAccess.createSmokeCalendar(eventTitle: title)
                settings.toggleCalendarSelection(
                    calendar.id, isSelected: true, calendars: services.calendarAccess.calendars()
                )
                NSLog("%@ seedSmokeCalendarEvent succeeded title=%@ source=%@ id=%@", diag, title, calendar.sourceTitle, calendar.id)
            } catch {
                NSLog("%@ seedSmokeCalendarEvent failed: %@", diag, String(describing: error))
            }
        }
        if ShareCalLaunchDiagnosticPolicy.shouldRemoveSmokeCalendar(arguments: arguments) {
            do {
                // They go while still checked, so the next sync deletes their records too. A run
                // that stopped halfway may have left nothing else checked.
                let others = Set(services.calendarAccess.calendars().map(\.id))
                    .subtracting(services.calendarAccess.smokeCalendars().map(\.id))
                if settings.selectedCalendarIDs.isDisjoint(with: others) {
                    let shareCal = try services.calendarAccess.ensureShareCalCalendar()
                    settings.toggleCalendarSelection(
                        shareCal.id, isSelected: true, calendars: services.calendarAccess.calendars()
                    )
                }
                let count = try services.calendarAccess.removeSmokeCalendar()
                NSLog("%@ removeSmokeCalendar succeeded count=%d", diag, count)
            } catch {
                NSLog("%@ removeSmokeCalendar failed: %@", diag, String(describing: error))
            }
        }
        #endif

        if ShareCalLaunchDiagnosticPolicy.shouldSeedCalendarEvent(arguments: arguments) {
            do {
                let eventID = try services.calendarAccess.ensureShareCalSmokeTestEvent(
                    draft: ShareCalLaunchDiagnosticPolicy.seedCalendarEventDraft(arguments: arguments)
                )
                NSLog("ShareCal seeded calendar event: \(eventID)")
            } catch {
                NSLog("ShareCal failed to seed calendar event: \(error)")
            }
        }

        if let title = ShareCalLaunchDiagnosticPolicy.deleteCalendarEventTitle(arguments: arguments) {
            do {
                let count = try services.calendarAccess.deleteShareCalEvents(titled: title)
                NSLog("%@ deleteCalendarEvent succeeded title=%@ count=%d", diag, title, count)
            } catch {
                NSLog("%@ deleteCalendarEvent failed: %@", diag, String(describing: error))
            }
        }

        if let title = ShareCalLaunchDiagnosticPolicy.moveCalendarEventTitle(arguments: arguments) {
            do {
                let count = try services.calendarAccess.moveShareCalEventsOneHourLater(titled: title)
                NSLog("%@ moveCalendarEvent succeeded title=%@ count=%d", diag, title, count)
            } catch {
                NSLog("%@ moveCalendarEvent failed: %@", diag, String(describing: error))
            }
        }

        if let prefix = ShareCalLaunchDiagnosticPolicy.dumpEventIdentifiersTitlePrefix(arguments: arguments) {
            let now = Date()
            let events = services.calendarAccess.authorizedEvents(
                from: now.addingTimeInterval(-60 * 86_400),
                to: now.addingTimeInterval(365 * 86_400)
            )
            let lines = ShareCalLaunchDiagnosticPolicy.eventIdentifierLines(events, titlePrefix: prefix)
            NSLog("%@ dumpEventIdentifiers prefix=%@ count=%d", diag, prefix, lines.count)
            for line in lines {
                NSLog("%@ eventIdentifiers %@", diag, line)
            }
        }

        if let title = ShareCalLaunchDiagnosticPolicy.seedDailySeriesTitle(arguments: arguments) {
            do {
                let eventID = try services.calendarAccess.ensureShareCalDailySeries(titled: title)
                NSLog("%@ seedDailySeries succeeded title=%@ id=%@", diag, title, eventID)
            } catch {
                NSLog("%@ seedDailySeries failed: %@", diag, String(describing: error))
            }
        }

        if let title = ShareCalLaunchDiagnosticPolicy.moveSeriesTitle(arguments: arguments) {
            let fromOccurrence = ShareCalLaunchDiagnosticPolicy.moveSeriesFromOccurrence(arguments: arguments)
            do {
                if let moved = try services.calendarAccess.moveShareCalSeriesOneHourLater(
                    titled: title,
                    fromOccurrence: fromOccurrence
                ) {
                    NSLog(
                        "%@ moveSeries succeeded title=%@ from=%d before=[%@] after=[%@]",
                        diag, title, fromOccurrence,
                        moved.before.joined(separator: " "), moved.after.joined(separator: " ")
                    )
                } else {
                    NSLog("%@ moveSeries failed: no occurrence %d titled '%@'", diag, fromOccurrence, title)
                }
            } catch {
                NSLog("%@ moveSeries failed: %@", diag, String(describing: error))
            }
        }

        if let title = ShareCalLaunchDiagnosticPolicy.deleteSeriesTitle(arguments: arguments) {
            do {
                let count = try services.calendarAccess.deleteShareCalSeries(titled: title)
                NSLog("%@ deleteSeries succeeded title=%@ count=%d", diag, title, count)
            } catch {
                NSLog("%@ deleteSeries failed: %@", diag, String(describing: error))
            }
        }

        if ShareCalLaunchDiagnosticPolicy.shouldRunCloudKitWriteProbe(arguments: arguments) {
            await services.cloudKit.runPrivateDatabaseWriteProbe()
        }

        if ShareCalLaunchDiagnosticPolicy.shouldRunSharedReadProbe(arguments: arguments) {
            let diagnostic = await services.cloudKit.sharedReadDiagnostic()
            NSLog("ShareCal shared read probe:\n\(diagnostic.displayText)")
            NSLog("ShareCal shared read probe proves no access: \(diagnostic.provesNoSharedCalendarReadAccess)")
        }

        if ShareCalLaunchDiagnosticPolicy.shouldRunStopSharingProbe(arguments: arguments) {
            do {
                try await services.cloudKit.stopSharing(ownerMemberID: settings.currentMemberID)
                NSLog("ShareCal stop sharing probe succeeded")
            } catch {
                NSLog("ShareCal stop sharing probe failed: \(error)")
            }
        }

        if ShareCalLaunchDiagnosticPolicy.shouldPreparePairingShare(arguments: arguments) {
            do {
                if !settings.hasSyncedMemberID {
                    settings.currentMemberID = try await services.cloudKit.fetchCurrentUserRecordID()
                }
                if PairingSettingsPolicy.normalizedDisplayName(settings.currentDisplayName) == nil {
                    settings.currentDisplayName = PairingSettingsPolicy.randomDisplayName()
                    settings.hasCompletedInitialProfilePrompt = true
                }
                let preparedShare = try await services.cloudKit.prepareShare(ownerMemberID: settings.currentMemberID)
                try await services.cloudKit.saveMemberProfileForSync(
                    ownerMemberID: settings.currentMemberID,
                    displayName: settings.currentDisplayName,
                    localUpdatedAt: settings.currentProfileUpdatedAt
                )
                settings.iCloudSharingEnabled = true
                settings.hasStartedPairing = true
                settings.markPairingDateIfNeeded()
                NSLog(
                    "%@ %@",
                    ShareCalLaunchDiagnosticPolicy.pairingShareURLLogPrefix,
                    preparedShare.share.url?.absoluteString ?? "missing"
                )
            } catch {
                NSLog("ShareCal prepare pairing share probe failed: \(error)")
            }
        }

        if let shareURL = ShareCalLaunchDiagnosticPolicy.acceptShareURL(arguments: arguments) {
            do {
                let metadata = try await services.cloudKit.fetchShareMetadata(from: shareURL)
                if CloudKitShareAccessRequestPolicy.isUninvitedStub(
                    containerIdentifier: metadata.containerIdentifier,
                    zoneOwnerName: metadata.share.recordID.zoneID.ownerName
                ) {
                    // Like a pasted link: this probe knows the URL the stub lacks.
                    NSLog("ShareCal accept share probe got the uninvited stub; asking to join")
                    ShareAccessRequestSender.storeUninvitedLink(.url(shareURL))
                } else {
                    ShareCalCloudKitShareAcceptanceHandler.handle(metadata: metadata)
                    NSLog("ShareCal accept share probe handled metadata owner=%@", metadata.share.recordID.zoneID.ownerName)
                }
            } catch {
                NSLog("ShareCal accept share probe failed: \(error)")
            }
        }

        if ShareCalLaunchDiagnosticPolicy.shouldRunShareProbe(arguments: arguments) {
            let account = await services.cloudKit.accountDiagnostic()
            NSLog("%@ shareProbe environment=%@ account=%@", diag, CloudKitExpectedConfigurationPolicy.containerEnvironment, account.accountStatus)
            for line in await services.cloudKit.shareCreationProbe() {
                NSLog("%@ shareProbe %@", diag, line)
            }
            NSLog("%@ shareProbe finished", diag)
        }

        await runShareAccessRequestDiagnostics(services: services, arguments: arguments)

        if ShareCalLaunchDiagnosticPolicy.shouldForceSync(arguments: arguments) {
            // Reuses the accepted-share signal channel: RootView consumes it and
            // runs a foreground sync that bypasses the automatic-sync throttle.
            ShareCalAcceptedShareSignal.markAccepted(partnerOwnerID: nil)
        }

        // Joint-event / comment smoke flow. Each handler that needs current data runs
        // its own direct foreground sync (the force-sync signal above is consumed by
        // RootView asynchronously, so it can't be relied on within this task).
        if ShareCalLaunchDiagnosticPolicy.shouldRecoverExistingICloudData(arguments: arguments) {
            await recoverExistingICloudData(services: services, settings: settings, modelContext: modelContext)
        }
        if ShareCalLaunchDiagnosticPolicy.shouldSeedInvitation(arguments: arguments) {
            await seedInvitation(services: services, settings: settings, modelContext: modelContext, arguments: arguments)
        }
        if ShareCalLaunchDiagnosticPolicy.shouldAcceptInvitation(arguments: arguments) {
            await acceptInvitation(services: services, settings: settings, modelContext: modelContext)
        }
        if let invitationID = ShareCalLaunchDiagnosticPolicy.withdrawInvitationID(arguments: arguments) {
            await withdrawInvitation(id: invitationID, services: services, settings: settings, modelContext: modelContext)
        }
        if ShareCalLaunchDiagnosticPolicy.shouldProbeInvitations(arguments: arguments) {
            await probeInvitations(services: services, settings: settings, modelContext: modelContext)
        }
        if let body = ShareCalLaunchDiagnosticPolicy.jointCommentBody(arguments: arguments) {
            await addJointComment(body: body, services: services, settings: settings, modelContext: modelContext)
        }
        if ShareCalLaunchDiagnosticPolicy.shouldProbeJointComments(arguments: arguments) {
            await probeJointComments(services: services, settings: settings, modelContext: modelContext)
        }
        if let body = ShareCalLaunchDiagnosticPolicy.ordinaryCommentBody(arguments: arguments) {
            await seedOrdinaryComment(body: body, services: services, settings: settings, modelContext: modelContext)
        }
        if let body = ShareCalLaunchDiagnosticPolicy.eventCommentBody(arguments: arguments) {
            await addEventComment(
                body: body,
                title: ShareCalLaunchDiagnosticPolicy.eventCommentTitle(arguments: arguments),
                occurrence: ShareCalLaunchDiagnosticPolicy.eventCommentOccurrence(arguments: arguments),
                services: services, settings: settings, modelContext: modelContext
            )
        }
        if let edit = ShareCalLaunchDiagnosticPolicy.editEventComment(arguments: arguments) {
            await editEventComment(
                from: edit.from,
                to: edit.to,
                title: ShareCalLaunchDiagnosticPolicy.eventCommentTitle(arguments: arguments),
                services: services, settings: settings, modelContext: modelContext
            )
        }
        if let body = ShareCalLaunchDiagnosticPolicy.deleteEventCommentBody(arguments: arguments) {
            await deleteEventComment(
                body: body,
                title: ShareCalLaunchDiagnosticPolicy.eventCommentTitle(arguments: arguments),
                services: services, settings: settings, modelContext: modelContext
            )
        }
        if ShareCalLaunchDiagnosticPolicy.shouldProbeEventComments(arguments: arguments) {
            await probeEventComments(
                title: ShareCalLaunchDiagnosticPolicy.eventCommentTitle(arguments: arguments),
                occurrence: ShareCalLaunchDiagnosticPolicy.eventCommentOccurrence(arguments: arguments),
                services: services, settings: settings, modelContext: modelContext
            )
        }
        #if DEBUG
        if let mode = ShareCalLaunchDiagnosticPolicy.ownZoneMode(arguments: arguments) {
            await setOwnZone(mode, services: services, settings: settings, modelContext: modelContext)
        }
        if ShareCalLaunchDiagnosticPolicy.shouldProbeOwnZone(arguments: arguments) {
            await probeOwnZone(services: services, settings: settings, modelContext: modelContext)
        }
        if let isSelected = ShareCalLaunchDiagnosticPolicy.smokeCalendarSelection(arguments: arguments) {
            await selectSmokeCalendar(isSelected, services: services, settings: settings, modelContext: modelContext)
        }
        if ShareCalLaunchDiagnosticPolicy.shouldUncheckAndDeleteSmokeCalendar(arguments: arguments) {
            await selectSmokeCalendar(
                false, deletingIt: true, services: services, settings: settings, modelContext: modelContext
            )
        }
        if ShareCalLaunchDiagnosticPolicy.shouldCheckOnlySmokeCalendar(arguments: arguments) {
            await selectSmokeCalendar(
                true, uncheckingOthers: true, services: services, settings: settings, modelContext: modelContext
            )
        }
        if let title = ShareCalLaunchDiagnosticPolicy.probeSmokeCalendarEventTitle(arguments: arguments) {
            await probeSmokeCalendar(eventTitle: title, services: services, settings: settings, modelContext: modelContext)
        }
        if let title = ShareCalLaunchDiagnosticPolicy.probeLateSmokeCalendarEventTitle(arguments: arguments) {
            await probeSmokeCalendar(
                eventTitle: title, comesLate: true, services: services, settings: settings, modelContext: modelContext
            )
        }
        if let twins = ShareCalLaunchDiagnosticPolicy.twins(arguments: arguments) {
            await runTwins(
                twins.action, title: twins.title, services: services, settings: settings, modelContext: modelContext
            )
        }
        if let key = ShareCalLaunchDiagnosticPolicy.probeEventRecordKey(arguments: arguments) {
            await probeEventRecord(key: key, services: services, settings: settings, modelContext: modelContext)
        }
        // These two go on while the app is used, so they must not hold up the rest of the launch.
        if ShareCalLaunchDiagnosticPolicy.shouldWatchOwnZone(arguments: arguments) {
            Task { await watchOwnZone(services: services, settings: settings) }
        }
        if let move = ShareCalLaunchDiagnosticPolicy.deviceMove(arguments: arguments) {
            Task { await moveDevice(to: move.zone, moment: move.moment, settings: settings) }
        }
        #endif
    }

    #if DEBUG
    /// Called first in the app's `init`, and never returns from a requested check: the app
    /// itself has read, made and synced nothing when a script learns whose account this is
    /// and whether its calendars are there.
    static func checkAndExitIfRequested(arguments: [String] = ProcessInfo.processInfo.arguments) {
        let reportsMemberID = ShareCalLaunchDiagnosticPolicy.shouldReportMemberIDAndExit(arguments: arguments)
        let awaitsCalendar = ShareCalLaunchDiagnosticPolicy.shouldAwaitShareCalCalendarAndExit(arguments: arguments)
        guard reportsMemberID || awaitsCalendar else { return }
        Task.detached {
            if reportsMemberID { await reportMemberID() } else { await awaitShareCalCalendar() }
            exit(0)
        }
        while true { RunLoop.main.run(until: .now.addingTimeInterval(1)) }
    }

    nonisolated private static func reportMemberID() async {
        let prefix = ShareCalLaunchDiagnosticPolicy.diagnosticLogPrefix
        do {
            let recordName = try await CKContainer.default().userRecordID().recordName
            let hash = SHA256.hash(data: Data(recordName.utf8)).map { String(format: "%02x", $0) }.joined()
            NSLog("%@ memberID sha256=%@", prefix, hash)
        } catch {
            NSLog("%@ memberID failed: %@", prefix, String(describing: error))
        }
    }

    nonisolated private static func awaitShareCalCalendar() async {
        let prefix = ShareCalLaunchDiagnosticPolicy.diagnosticLogPrefix
        do {
            guard try await CalendarAccessService().requestFullAccess() else {
                NSLog("%@ shareCalCalendar failed: calendar access was not allowed", prefix)
                return
            }
            // A store made before access was given may keep showing nothing.
            let count = await CalendarAccessService().waitForICloudShareCalCalendars(
                timeout: ShareCalLaunchDiagnosticPolicy.calendarArrivalTimeout
            )
            NSLog("%@ shareCalCalendar inICloud=%d", prefix, count)
        } catch {
            NSLog("%@ shareCalCalendar failed: %@", prefix, String(describing: error))
        }
    }

    /// Flips the throwaway calendar's switch exactly like the row in Settings, then syncs.
    /// `deletingIt`: the calendar is deleted in between, like in the Calendar app.
    private static func selectSmokeCalendar(
        _ isSelected: Bool, uncheckingOthers: Bool = false, deletingIt: Bool = false,
        services: AppServices, settings: SettingsStore, modelContext: ModelContext
    ) async {
        guard let calendar = services.calendarAccess.smokeCalendar() else {
            NSLog("%@ selectSmokeCalendar failed: no smoke calendar on this device", diag)
            return
        }
        // The launch's own sync may be waiting on CloudKit with the old selection, and falls
        // back to the ShareCal calendar when it finds none left: flip once it is done.
        while settings.syncPhase == .syncing { try? await Task.sleep(for: .milliseconds(200)) }
        let calendars = services.calendarAccess.calendars()
        settings.toggleCalendarSelection(calendar.id, isSelected: isSelected, calendars: calendars)
        if uncheckingOthers {
            for id in settings.selectedCalendarIDs where id != calendar.id {
                settings.toggleCalendarSelection(id, isSelected: false, calendars: calendars)
            }
        }
        if deletingIt {
            do {
                try services.calendarAccess.removeSmokeCalendar()
            } catch {
                NSLog("%@ selectSmokeCalendar failed: %@", diag, String(describing: error))
                return
            }
        }
        await runForegroundSync(services: services, settings: settings, modelContext: modelContext)
        guard settings.syncPhase != .failed else {
            NSLog("%@ selectSmokeCalendar failed: %@", diag, settings.lastSyncError ?? "sync failed")
            return
        }
        // Read back: the sync relays the selection, which must not undo the flip.
        let kept = uncheckingOthers
            ? settings.selectedCalendarIDs == [calendar.id]
            : settings.selectedCalendarIDs.contains(calendar.id) == isSelected
        // What my other devices will read: 0 once the last calendar is unchecked.
        let relayed = (try? await services.cloudKit.fetchOwnSettings())?.calendars?.references.count ?? -1
        NSLog("%@ selectSmokeCalendar succeeded selected=%@ keptAfterSync=%@ relayedCalendars=%d",
              diag, isSelected ? "true" : "false", kept ? "true" : "false", relayed)
    }

    /// What this device makes of the throwaway calendar another device of mine created:
    /// waits for iCloud Calendar to bring it, syncs, then reads the switch.
    /// `comesLate`: syncs before the calendar is here, and once it is, flips another switch
    /// there and back before the next sync, as a person may.
    private static func probeSmokeCalendar(
        eventTitle: String, comesLate: Bool = false,
        services: AppServices, settings: SettingsStore, modelContext: ModelContext
    ) async {
        let startedAt = Date.now
        if comesLate {
            while settings.syncPhase == .syncing { try? await Task.sleep(for: .milliseconds(200)) }
            await runForegroundSync(services: services, settings: settings, modelContext: modelContext)
            let isAwaited = CalendarSelectionRelayPolicy
                .unavailable(settings.relayedCalendarReferences, calendars: services.calendarAccess.calendars())
                .contains { $0.title == ShareCalLaunchDiagnosticPolicy.smokeCalendarTitle }
            guard settings.syncPhase != .failed, isAwaited else {
                NSLog("%@ probeSmokeCalendar failed: no selection here that came before its calendar, sync error: %@",
                      diag, settings.lastSyncError ?? "none")
                return
            }
        }
        guard let calendar = await services.calendarAccess.waitForSmokeCalendar(
            eventTitle: eventTitle,
            timeout: ShareCalLaunchDiagnosticPolicy.calendarArrivalTimeout
        ) else {
            NSLog("%@ probeSmokeCalendar failed: iCloud Calendar did not bring '%@' in time", diag, eventTitle)
            return
        }
        let waited = Int(Date.now.timeIntervalSince(startedAt))
        let calendars = services.calendarAccess.calendars()
        if comesLate, let other = calendars.first(where: { $0.title != calendar.title }) {
            let isSelected = settings.selectedCalendarIDs.contains(other.id)
            settings.toggleCalendarSelection(other.id, isSelected: !isSelected, calendars: calendars)
            settings.toggleCalendarSelection(other.id, isSelected: isSelected, calendars: calendars)
        }
        await runForegroundSync(services: services, settings: settings, modelContext: modelContext)
        guard settings.syncPhase != .failed else {
            NSLog("%@ probeSmokeCalendar failed: %@", diag, settings.lastSyncError ?? "sync failed")
            return
        }
        NSLog("%@ smokeCalendar selected=%@ selectedCount=%d waited=%ds source=%@",
              diag, settings.selectedCalendarIDs.contains(calendar.id) ? "true" : "false",
              settings.selectedCalendarIDs.count, waited, calendar.sourceTitle)
    }

    private static func runTwins(
        _ action: ShareCalLaunchDiagnosticPolicy.TwinsAction, title: String,
        services: AppServices, settings: SettingsStore, modelContext: ModelContext
    ) async {
        let access = services.calendarAccess
        let expected: CalendarAccessService.TwinsSpread? = switch action {
        case .seed, .probePartner: nil
        case .check, .move, .probePair: .sameTime
        case .delete, .probeMoved: .hourApart
        case .probeSingle: .single
        }
        do {
            var toCheck: [CalendarDescriptor] = []
            if let expected {
                guard let calendars = await access.waitForTwins(
                    eventTitle: title, expected, timeout: ShareCalLaunchDiagnosticPolicy.calendarArrivalTimeout
                ) else {
                    NSLog("%@ twins failed: iCloud Calendar did not bring the change before '%@' in time", diag, action.rawValue)
                    return
                }
                if action == .check { toCheck = calendars }
            }
            while settings.syncPhase == .syncing { try? await Task.sleep(for: .milliseconds(200)) }
            if action == .seed { toCheck = try access.createTwinCalendars(eventTitle: title) }
            if action == .move { try access.moveOneTwinOneHourLater(titled: title) }
            if action == .delete { try access.deleteEarlierTwin(titled: title) }
            for calendar in toCheck {
                settings.toggleCalendarSelection(calendar.id, isSelected: true, calendars: access.calendars())
            }

            await runForegroundSync(services: services, settings: settings, modelContext: modelContext)
            guard settings.syncPhase != .failed else {
                NSLog("%@ twins failed: %@", diag, settings.lastSyncError ?? "sync failed")
                return
            }
            let records = try await services.cloudKit.ownEventRecordsForProbe(title: title)
            let starts = try modelContext.fetch(FetchDescriptor<EventMirror>())
                .filter {
                    $0.deletedAt == nil && $0.title == title
                        && !$0.id.hasPrefix(CalendarDisplayMirrorPolicy.transientIDPrefix)
                }
                .map { Int($0.startDate.timeIntervalSince1970.rounded()) }
                .sorted()
            NSLog(
                "%@ twins action=%@ own=%d shown=%d starts=[%@] records=[%@]", diag, action.rawValue,
                records.count, starts.count, starts.map(String.init).joined(separator: ","), records.joined(separator: "|")
            )
        } catch {
            NSLog("%@ twins failed: %@", diag, String(describing: error))
        }
    }

    /// Syncs, then reads the record back from the cloud (my own zone, else the partner's
    /// shared one) and from this device's store.
    private static func probeEventRecord(
        key: String, services: AppServices, settings: SettingsStore, modelContext: ModelContext
    ) async {
        await runForegroundSync(services: services, settings: settings, modelContext: modelContext)
        do {
            let own = try await services.cloudKit.fetchOwnEventMirrors(currentMemberID: settings.currentMemberID)
            let shared = try await services.cloudKit.fetchSharedEventMirrors()
            let local = try modelContext.fetch(FetchDescriptor<EventMirror>())
            NSLog(
                "%@ eventRecord key=%@ twins=%d cloud=[%@] local=[%@]", diag, key,
                ShareCalLaunchDiagnosticPolicy.liveTwinCount(of: key, in: own + shared),
                ShareCalLaunchDiagnosticPolicy.eventRecordDescription((own + shared).first { $0.mirrorKey == key }),
                ShareCalLaunchDiagnosticPolicy.eventRecordDescription(local.first {
                    $0.mirrorKey == key && !$0.id.hasPrefix(CalendarDisplayMirrorPolicy.transientIDPrefix)
                })
            )
        } catch {
            NSLog("%@ eventRecord failed: %@", diag, String(describing: error))
        }
    }
    #endif

    private static let diag = ShareCalLaunchDiagnosticPolicy.diagnosticLogPrefix

    #if DEBUG
    /// The switch and the picker on the dual time zone page, without the page.
    private static func setOwnZone(
        _ mode: OwnZoneReportPolicy.Mode, services: AppServices, settings: SettingsStore, modelContext: ModelContext
    ) async {
        while settings.syncPhase == .syncing { try? await Task.sleep(for: .milliseconds(200)) }
        guard settings.hasOwnZoneReader else {
            NSLog("%@ setOwnZone failed: not paired both ways, so the page has no switch", diag)
            return
        }
        settings.setOwnZoneMode(mode)
        await probeOwnZone(services: services, settings: settings, modelContext: modelContext)
    }

    private static func probeOwnZone(
        services: AppServices, settings: SettingsStore, modelContext: ModelContext
    ) async {
        await runForegroundSync(services: services, settings: settings, modelContext: modelContext)
        let phase = settings.syncPhase
        let zone: String
        if let cloudKit = services.cloudKitIfAvailable, settings.hasSyncedMemberID {
            zone = await cloudKit.ownZoneFieldsForProbe(ownerMemberID: settings.currentMemberID)
        } else {
            zone = "not read (no CloudKit or no member ID)"
        }
        NSLog(
            "%@ ownZone %@ me=%@ participants=[%@] partner=%@ dualZones=%@ mode=%@ partnerZone=%@ sync=%@",
            diag, zone, settings.currentMemberID,
            settings.outgoingShareParticipantIDs.joined(separator: ","), settings.partnerShareOwnerID ?? "none",
            settings.calendarDisplay.isEnabled ? "on" : "off",
            ShareCalLaunchDiagnosticPolicy.ownZoneModeDescription(settings.ownZoneMode),
            ShareCalLaunchDiagnosticPolicy.partnerZoneDescription(settings.calendarDisplay, now: .now),
            phase.rawValue
        )
    }

    /// Never syncs, so every change it sees was written by the app itself.
    private static func watchOwnZone(services: AppServices, settings: SettingsStore) async {
        var last = ""
        var lookedAt = Date.now
        while true {
            // iOS stops the app's clock in the background; the script checks that it did.
            let gap = Int(Date.now.timeIntervalSince(lookedAt))
            if gap > 20 { NSLog("%@ zoneWatch paused=%ds", diag, gap) }
            if let cloudKit = services.cloudKitIfAvailable, settings.hasSyncedMemberID {
                let zone = await cloudKit.ownZoneFieldsForProbe(ownerMemberID: settings.currentMemberID)
                if zone != last {
                    last = zone
                    NSLog("%@ zoneWatch cloud=[%@] device=%@", diag, zone, TimeZone.autoupdatingCurrent.identifier)
                }
            }
            lookedAt = .now
            try? await Task.sleep(for: .seconds(3))
        }
    }

    private static var heardZoneChange = false

    private static func moveDevice(
        to zone: String, moment: ShareCalLaunchDiagnosticPolicy.MoveMoment, settings: SettingsStore
    ) async {
        let center = NotificationCenter.default
        let observer = center.addObserver(forName: .NSSystemTimeZoneDidChange, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                heardZoneChange = true
                NSLog("%@ moveDevice heard NSSystemTimeZoneDidChange", diag)
            }
        }
        // Past the launch's own sync, so that the next one can only come from the move.
        try? await Task.sleep(for: .seconds(10))
        while settings.syncPhase == .syncing { try? await Task.sleep(for: .milliseconds(200)) }

        var task = UIBackgroundTaskIdentifier.invalid
        if moment == .background {
            NSLog("%@ moveDevice ready", diag)
            for await _ in center.notifications(named: UIApplication.didEnterBackgroundNotification).map({ _ in () }) { break }
            task = UIApplication.shared.beginBackgroundTask()
            try? await Task.sleep(for: .seconds(2))
        }
        heardZoneChange = false
        let before = TimeZone.autoupdatingCurrent.identifier
        setenv("TZ", zone, 1)
        NSLog("%@ moveDevice moved from=%@ to=%@ state=%@", diag, before, zone,
              UIApplication.shared.applicationState == .background ? "background" : "foreground")
        guard moment == .foreground else {
            UIApplication.shared.endBackgroundTask(task)
            return   // The observer stays: coming back may bring the notification.
        }
        // The script sends the simulator the signal iOS sends when the zone changes. If
        // Foundation makes no notification of it here, the test posts that one itself.
        try? await Task.sleep(for: .seconds(15))
        center.removeObserver(observer)
        if !heardZoneChange {
            NSLog("%@ moveDevice posts NSSystemTimeZoneDidChange itself", diag)
            center.post(name: .NSSystemTimeZoneDidChange, object: nil)
        }
    }
    #endif

    /// Share access requests: request (partner), list and approve (owner), in that order.
    private static func runShareAccessRequestDiagnostics(services: AppServices, arguments: [String]) async {
        let requestURL = ShareCalLaunchDiagnosticPolicy.requestShareAccessURL(arguments: arguments)
        let list = ShareCalLaunchDiagnosticPolicy.shouldListShareRequesters(arguments: arguments)
        let approve = ShareCalLaunchDiagnosticPolicy.shouldApproveShareRequesters(arguments: arguments)
        guard requestURL != nil || list || approve else { return }
        #if compiler(>=6.2)
        guard #available(iOS 26.0, macCatalyst 26.0, *) else {
            NSLog("%@ shareAccessRequests failed: needs iOS 26", diag)
            return
        }
        if let requestURL {
            let before = await services.cloudKit.shareMetadataAccessDescription(url: requestURL)
            NSLog("%@ shareMetadata before request %@", diag, before)
            do {
                try await services.cloudKit.requestShareAccess(url: requestURL)
                NSLog("%@ requestShareAccess succeeded", diag)
            } catch {
                NSLog("%@ requestShareAccess failed: %@", diag, describeCloudKitFailure(error))
            }
        }
        if list {
            do {
                let state = try await services.cloudKit.outgoingShareAccessState()
                NSLog("%@ shareRequesters %@", diag, state?.logDescription ?? "share=missing")
            } catch {
                NSLog("%@ shareRequesters failed: %@", diag, describeCloudKitFailure(error))
            }
        }
        if approve {
            do {
                let added = try await services.cloudKit.approveShareRequesters()
                let state = try await services.cloudKit.outgoingShareAccessState()
                NSLog("%@ approveShareRequesters succeeded added=%d after: %@", diag, added, state?.logDescription ?? "share=missing")
            } catch {
                NSLog("%@ approveShareRequesters failed: %@", diag, describeCloudKitFailure(error))
            }
        }
        #else
        NSLog("%@ shareAccessRequests failed: built without the iOS 26 SDK", diag)
        #endif
    }

    private static func runForegroundSync(
        services: AppServices, settings: SettingsStore, modelContext: ModelContext
    ) async {
        let coordinator = SyncCoordinator(
            calendarAccess: services.calendarAccess,
            eventMirrorService: services.eventMirrorService,
            cloudKit: services.cloudKitIfAvailable
        )
        // A smoke run makes dozens of these syncs. One that lost its connection would leave
        // old data behind, which the script then reads as a wrong answer: try again.
        for attempt in 1...3 {
            await coordinator.foregroundSync(modelContext: modelContext, settings: settings)
            guard settings.syncPhase == .failed else { return }
            NSLog("%@ sync attempt %d of 3 did not succeed: %@", diag, attempt, settings.lastSyncError ?? "unknown error")
            if attempt < 3 { try? await Task.sleep(for: .seconds(10)) }
        }
    }

    private static func acceptedInvitation(in modelContext: ModelContext) -> EventInvitation? {
        let all = (try? modelContext.fetch(FetchDescriptor<EventInvitation>())) ?? []
        // The newest one, the same on both devices: accepted invitations from earlier
        // runs pile up, and an unordered pick let the two sides open different threads.
        return all
            .filter { $0.status == .accepted && $0.archivedAt == nil }
            .max { ($0.createdAt, $0.id) < ($1.createdAt, $1.id) }
    }

    /// Owner side: create an invitation matching the owner's already-seeded smoke event
    /// (so the title/date fallback in `localEventExists` keeps it from being auto-canceled
    /// once the partner's acceptance syncs back), then upload it.
    private static func seedInvitation(
        services: AppServices, settings: SettingsStore, modelContext: ModelContext, arguments: [String]
    ) async {
        do {
            _ = try? services.calendarAccess.ensureShareCalSmokeTestEvent()
            let title = ShareCalLaunchDiagnosticPolicy.seedInvitationTitle(arguments: arguments)
                ?? ShareCalSmokeTestEventPolicy.title
            let window = services.calendarAccess.authorizedEvents(
                from: Date().addingTimeInterval(-2 * 24 * 3600),
                to: Date().addingTimeInterval(8 * 24 * 3600)
            )
            guard let source = window.first(where: { $0.title == title }) else {
                NSLog("%@ seedInvitation failed: no local event titled %@", diag, title)
                return
            }
            let invitation = EventInvitation(
                creatorMemberID: settings.currentMemberID,
                inviteeMemberID: settings.partnerOwnerIDForLocalData,
                title: source.title,
                startDate: source.startDate,
                endDate: source.endDate,
                isAllDay: source.isAllDay,
                location: source.location,
                notes: source.notes,
                statusRawValue: InvitationStatus.pending.rawValue,
                needsCloudKitUpload: services.cloudKitIfAvailable != nil
            )
            modelContext.insert(invitation)
            try modelContext.save()
            if let cloudKit = services.cloudKitIfAvailable {
                try await cloudKit.saveInvitationForSync(invitation, currentMemberID: settings.currentMemberID)
                invitation.needsCloudKitUpload = false
                try? modelContext.save()
            }
            NSLog("%@ seedInvitation succeeded id=%@ title=%@", diag, invitation.id, source.title)
        } catch {
            NSLog("%@ seedInvitation failed: %@", diag, String(describing: error))
        }
    }

    /// Partner side: sync to receive the pending invitation, then accept it via the real
    /// flow (creates a local EventKit event so it isn't auto-canceled) and upload.
    private static func acceptInvitation(
        services: AppServices, settings: SettingsStore, modelContext: ModelContext
    ) async {
        await runForegroundSync(services: services, settings: settings, modelContext: modelContext)
        let all = (try? modelContext.fetch(FetchDescriptor<EventInvitation>())) ?? []
        guard let pending = all.first(where: {
            $0.status == .pending && $0.creatorMemberID != settings.currentMemberID
        }) else {
            NSLog("%@ acceptInvitation none-pending", diag)
            return
        }
        do {
            let draft = services.invitationService.draft(from: pending)
            let createdEvent = try services.calendarAccess.createShareCalEvent(from: draft)
            _ = try services.invitationService.accept(pending, createdLocalEventID: createdEvent.eventIdentifier)
            try modelContext.save()
            if let cloudKit = services.cloudKitIfAvailable {
                try await cloudKit.saveInvitationForSync(pending, currentMemberID: settings.currentMemberID)
            }
            NSLog("%@ acceptInvitation succeeded id=%@", diag, pending.id)
        } catch {
            NSLog("%@ acceptInvitation failed: %@", diag, String(describing: error))
        }
    }

    /// Fresh install over existing iCloud data: what the 「继续使用现有 iCloud 数据」 button
    /// does (identity restore + forced sync), then log the recovered state so the smoke
    /// script can assert the pairing, nickname and imported data came back without a
    /// re-pair. The owner's console also carries the sync's `cloudOwnMirrorsReconciled`
    /// line for the ghost-event tombstones.
    private static func recoverExistingICloudData(
        services: AppServices, settings: SettingsStore, modelContext: ModelContext
    ) async {
        guard let cloudKit = services.cloudKitIfAvailable else {
            NSLog("%@ recoverExistingICloudData failed: CloudKit unavailable", diag)
            return
        }
        let snapshot = await cloudKit.existingICloudDataSnapshot()
        NSLog("%@ recoverExistingICloudData snapshot privateZone=%d outgoingShare=%d sharedZones=%d lookupFailed=%d",
              diag, snapshot.hasPrivateZoneData ? 1 : 0, snapshot.hasOutgoingShare ? 1 : 0,
              snapshot.acceptedSharedZoneCount, snapshot.lookupFailed ? 1 : 0)
        settings.iCloudSharingEnabled = true
        await ExistingICloudDataIdentityRecovery.restore(cloudKit: cloudKit, settings: settings)
        let coordinator = SyncCoordinator(
            calendarAccess: services.calendarAccess,
            eventMirrorService: services.eventMirrorService,
            cloudKit: services.cloudKitIfAvailable
        )
        await coordinator.foregroundSync(modelContext: modelContext, settings: settings, forceCloudKit: true)
        settings.hasResolvedExistingICloudDataPrompt = true

        let partnerID = settings.partnerShareOwnerID ?? "nil"
        let partnerMirrors = ((try? modelContext.fetch(FetchDescriptor<EventMirror>())) ?? [])
            .filter { $0.ownerMemberID == settings.partnerShareOwnerID && $0.deletedAt == nil }.count
        let comments = ((try? modelContext.fetch(FetchDescriptor<EventComment>())) ?? []).count
        let invitations = ((try? modelContext.fetch(FetchDescriptor<EventInvitation>())) ?? []).count
        let pairingDate = settings.pairingDate.map { ISO8601DateFormatter().string(from: $0) } ?? "nil"
        NSLog("%@ recoverExistingICloudData result phase=%@ partner=%@ hasStartedPairing=%d displayName=%@ pairingDate=%@ partnerMirrors=%d comments=%d invitations=%d error=%@",
              diag, settings.syncPhase.rawValue, partnerID, settings.hasStartedPairing ? 1 : 0,
              settings.currentDisplayName, pairingDate, partnerMirrors, comments, invitations,
              settings.lastSyncError ?? "none")
    }

    /// Creator side: withdraw my pending invitation through the real service path
    /// (`InvitationService.cancel` → upload to my private zone), exactly as the
    /// "撤销邀请" button does.
    private static func withdrawInvitation(
        id: String, services: AppServices, settings: SettingsStore, modelContext: ModelContext
    ) async {
        let all = (try? modelContext.fetch(FetchDescriptor<EventInvitation>())) ?? []
        guard let invitation = all.first(where: { $0.id == id }) else {
            NSLog("%@ withdrawInvitation failed: no invitation id=%@", diag, id)
            return
        }
        guard InvitationInteractionPolicy.canWithdraw(invitation, currentMemberID: settings.currentMemberID) else {
            NSLog("%@ withdrawInvitation failed: not withdrawable id=%@ status=%@ creator=%@ me=%@",
                  diag, id, invitation.statusRawValue, invitation.creatorMemberID, settings.currentMemberID)
            return
        }
        do {
            services.invitationService.cancel(invitation)
            try modelContext.save()
            if let cloudKit = services.cloudKitIfAvailable {
                try await cloudKit.saveInvitationForSync(invitation, currentMemberID: settings.currentMemberID)
                invitation.needsCloudKitUpload = false
                try? modelContext.save()
            }
            NSLog("%@ withdrawInvitation succeeded id=%@", diag, id)
        } catch {
            NSLog("%@ withdrawInvitation failed: %@", diag, String(describing: error))
        }
    }

    /// Either side: sync, then log every invitation's id and status so the smoke script
    /// can assert what this device currently believes about each one.
    private static func probeInvitations(
        services: AppServices, settings: SettingsStore, modelContext: ModelContext
    ) async {
        await runForegroundSync(services: services, settings: settings, modelContext: modelContext)
        let all = ((try? modelContext.fetch(FetchDescriptor<EventInvitation>())) ?? [])
            .sorted { $0.createdAt < $1.createdAt }
        let entries = all.map { "\($0.id):\($0.statusRawValue)" }.joined(separator: ",")
        NSLog("%@ invitations count=%d entries=[%@]", diag, all.count, entries)
    }

    /// Either side: sync, find the joint (accepted) invitation, add a comment anchored to
    /// it (routed by `EventCommentAnchorPolicy`), and upload.
    private static func addJointComment(
        body: String, services: AppServices, settings: SettingsStore, modelContext: ModelContext
    ) async {
        await runForegroundSync(services: services, settings: settings, modelContext: modelContext)
        guard let invitation = acceptedInvitation(in: modelContext) else {
            NSLog("%@ addJointComment failed: no accepted invitation", diag)
            return
        }
        let anchor = EventCommentAnchorPolicy.anchor(forInvitation: invitation)
        let comment = services.commentService.createComment(
            eventMirrorID: anchor.key,
            authorMemberID: settings.currentMemberID,
            body: body
        )
        modelContext.insert(comment)
        do {
            try modelContext.save()
            if let cloudKit = services.cloudKitIfAvailable {
                try await cloudKit.saveCommentForSync(
                    comment,
                    eventOwnerMemberID: anchor.ownerMemberID,
                    currentMemberID: settings.currentMemberID,
                    eventRecordName: anchor.recordName
                )
            }
            NSLog("%@ addJointComment succeeded id=%@ anchor=%@ body=%@", diag, comment.id, anchor.key, body)
        } catch {
            NSLog("%@ addJointComment failed: %@", diag, String(describing: error))
        }
    }

    /// Either side: sync, then log every comment on the joint thread (count + bodies), so
    /// the smoke script can assert both partners' comments are present (symmetry).
    private static func probeJointComments(
        services: AppServices, settings: SettingsStore, modelContext: ModelContext
    ) async {
        await runForegroundSync(services: services, settings: settings, modelContext: modelContext)
        guard let invitation = acceptedInvitation(in: modelContext) else {
            NSLog("%@ jointComments count=0 (no accepted invitation)", diag)
            return
        }
        let anchor = EventCommentAnchorPolicy.anchor(forInvitation: invitation)
        let comments = ((try? modelContext.fetch(FetchDescriptor<EventComment>())) ?? [])
            .filter { $0.eventMirrorID == anchor.key && $0.deletedAt == nil }
            .sorted { $0.createdAt < $1.createdAt }
        let bodies = comments.map(\.body).joined(separator: "|")
        NSLog("%@ jointComments count=%d bodies=[%@]", diag, comments.count, bodies)
    }

    /// Either side: comment on the event with the given title. On the owner the event is
    /// found in EventKit and opened exactly like the calendar does — as a transient display
    /// mirror run through `EventDetailCommentPolicy` — so the comment is keyed by the mirrorKey
    /// whether or not the mirror has synced yet (that is the "start a thread on my own event"
    /// path). On the partner there is no such EventKit event, so the imported persisted mirror
    /// is used and the write routes into the owner's shared zone. A sync follows the upload so
    /// an unsynced own mirror lands too and the partner can find the event.
    private static func addEventComment(
        body: String, title: String, occurrence: Int?,
        services: AppServices, settings: SettingsStore, modelContext: ModelContext
    ) async {
        let persisted = (try? modelContext.fetch(FetchDescriptor<EventMirror>())) ?? []
        let selectedCalendarIDs = settings.selectedCalendarIDs
        let now = Date.now
        let ownEvents = services.calendarAccess.authorizedEvents(
            from: now.addingTimeInterval(-7 * 86_400),
            to: now.addingTimeInterval(7 * 86_400)
        ).filter { selectedCalendarIDs.contains($0.calendarIdentifier) && $0.title == title }
        let liveShadows = (try? modelContext.fetch(
            FetchDescriptor<LocalEventShadow>(predicate: #Predicate { $0.isTombstone == false })
        )) ?? []
        let persistedOwn = persisted.filter {
            $0.ownerMemberID == settings.currentMemberID
                && !$0.id.hasPrefix(CalendarDisplayMirrorPolicy.transientIDPrefix)
        }
        let defaultRecordNames = EventMirrorKeyPolicy.defaultRecordNames(
            for: ownEvents,
            ownerMemberID: settings.currentMemberID,
            existingShadows: liveShadows
        )
        let displayMirrors = pick(
            OwnEventTwinPolicy.adoptingPersistedKeys(
                CalendarDisplayMirrorPolicy.displayMirrors(
                    from: ownEvents,
                    ownerMemberID: settings.currentMemberID,
                    keptKeys: EventMirrorKeyPolicy.keptKeysForRescheduledEvents(
                        ownEvents,
                        existingShadows: liveShadows,
                        existingMirrors: persistedOwn,
                        defaultRecordNames: defaultRecordNames,
                        matchesMovedSeries: false
                    ),
                    defaultRecordNames: defaultRecordNames
                ),
                persistedOwn: persistedOwn
            ),
            occurrence: occurrence
        )

        let anchor: EventCommentAnchor
        let resolution: String
        if let display = displayMirrors.first {
            let sharingWindows = CalendarSharingWindowPolicy.effectiveWindows(
                now: settings.pairingDate ?? PairingDatePolicy.normalizedPairingDate(now),
                accessRequests: (try? modelContext.fetch(FetchDescriptor<CalendarAccessRequest>())) ?? []
            )
            switch EventDetailCommentPolicy.availability(for: display, mirrors: persisted, sharingWindows: sharingWindows) {
            case .available(let resolved):
                anchor = resolved
                let twin = EventDetailMirrorResolutionPolicy.persistedTwin(for: display, in: persisted)
                resolution = "own twin=\(twin?.id ?? "none")"
            case .notSharedWithPartner:
                NSLog("%@ addEventComment failed: own event '%@' is outside the sharing windows", diag, title)
                return
            }
        } else if let mirror = pick(
            persisted.filter {
                $0.deletedAt == nil && $0.title == title && !$0.id.hasPrefix(CalendarDisplayMirrorPolicy.transientIDPrefix)
            },
            occurrence: occurrence
        ).first {
            anchor = EventCommentAnchorPolicy.anchor(forMirror: mirror)
            resolution = "persisted owner=\(mirror.ownerMemberID)"
        } else {
            NSLog("%@ addEventComment failed: no event titled '%@' (EventKit or persisted)", diag, title)
            return
        }

        let comment = services.commentService.createComment(
            eventMirrorID: anchor.key,
            authorMemberID: settings.currentMemberID,
            body: body
        )
        modelContext.insert(comment)
        do {
            try modelContext.save()
            if let cloudKit = services.cloudKitIfAvailable {
                try await cloudKit.saveCommentForSync(
                    comment,
                    eventOwnerMemberID: anchor.ownerMemberID,
                    currentMemberID: settings.currentMemberID,
                    eventRecordName: anchor.recordName
                )
            }
        } catch {
            NSLog("%@ addEventComment failed: %@", diag, String(describing: error))
            return
        }
        await runForegroundSync(services: services, settings: settings, modelContext: modelContext)
        NSLog(
            "%@ addEventComment succeeded title=%@ anchor=%@ via=%@ body=%@",
            diag, title, anchor.key, resolution, body
        )
    }

    /// Either side: delete my comment with the given body on the persisted mirror with the
    /// given title, exactly like the swipe in `EventCommentsSection`, then sync.
    private static func deleteEventComment(
        body: String, title: String, services: AppServices, settings: SettingsStore, modelContext: ModelContext
    ) async {
        await runForegroundSync(services: services, settings: settings, modelContext: modelContext)
        let mirrors = (try? modelContext.fetch(FetchDescriptor<EventMirror>())) ?? []
        guard let mirror = mirrors.first(where: {
            $0.deletedAt == nil && $0.title == title && !$0.id.hasPrefix(CalendarDisplayMirrorPolicy.transientIDPrefix)
        }) else {
            NSLog("%@ deleteEventComment failed: no persisted mirror titled '%@'", diag, title)
            return
        }
        let anchor = EventCommentAnchorPolicy.anchor(forMirror: mirror)
        let comments = (try? modelContext.fetch(FetchDescriptor<EventComment>())) ?? []
        guard let comment = comments.first(where: {
            $0.eventMirrorID == anchor.key && $0.body == body && $0.deletedAt == nil
        }) else {
            NSLog("%@ deleteEventComment failed: no live comment '%@' on '%@'", diag, body, title)
            return
        }
        guard CommentDeletionPolicy.canDelete(comment, currentMemberID: settings.currentMemberID) else {
            NSLog("%@ deleteEventComment failed: not the author of '%@'", diag, body)
            return
        }
        services.commentService.delete(comment)
        do {
            try modelContext.save()
            if let cloudKit = services.cloudKitIfAvailable {
                try await cloudKit.saveCommentForSync(
                    comment,
                    eventOwnerMemberID: anchor.ownerMemberID,
                    currentMemberID: settings.currentMemberID,
                    eventRecordName: anchor.recordName
                )
            }
        } catch {
            NSLog("%@ deleteEventComment failed: %@", diag, String(describing: error))
            return
        }
        await runForegroundSync(services: services, settings: settings, modelContext: modelContext)
        let stillDeleted = (try? modelContext.fetch(FetchDescriptor<EventComment>()))?
            .first(where: { $0.id == comment.id })?.deletedAt != nil
        NSLog("%@ deleteEventComment succeeded title=%@ body=%@ stillDeletedAfterSync=%@",
              diag, title, body, stillDeleted ? "true" : "false")
    }

    /// Either side: edit my comment with body `from` to `to` on the persisted mirror with
    /// the given title, exactly like saving from the composer in `EventCommentsSection`,
    /// then sync and check the import kept the new body.
    private static func editEventComment(
        from: String, to: String, title: String,
        services: AppServices, settings: SettingsStore, modelContext: ModelContext
    ) async {
        await runForegroundSync(services: services, settings: settings, modelContext: modelContext)
        let mirrors = (try? modelContext.fetch(FetchDescriptor<EventMirror>())) ?? []
        guard let mirror = mirrors.first(where: {
            $0.deletedAt == nil && $0.title == title && !$0.id.hasPrefix(CalendarDisplayMirrorPolicy.transientIDPrefix)
        }) else {
            NSLog("%@ editEventComment failed: no persisted mirror titled '%@'", diag, title)
            return
        }
        let anchor = EventCommentAnchorPolicy.anchor(forMirror: mirror)
        let comments = (try? modelContext.fetch(FetchDescriptor<EventComment>())) ?? []
        guard let comment = comments.first(where: {
            $0.eventMirrorID == anchor.key && $0.body == from && $0.deletedAt == nil
        }) else {
            NSLog("%@ editEventComment failed: no live comment '%@' on '%@'", diag, from, title)
            return
        }
        guard CommentEditPolicy.canEdit(comment, currentMemberID: settings.currentMemberID),
              let newBody = CommentEditPolicy.editedBody(original: comment.body, draft: to)
        else {
            NSLog("%@ editEventComment failed: not the author of '%@' or nothing to change", diag, from)
            return
        }
        services.commentService.edit(comment, body: newBody)
        do {
            try modelContext.save()
            if let cloudKit = services.cloudKitIfAvailable {
                try await cloudKit.saveCommentForSync(
                    comment,
                    eventOwnerMemberID: anchor.ownerMemberID,
                    currentMemberID: settings.currentMemberID,
                    eventRecordName: anchor.recordName
                )
            }
        } catch {
            NSLog("%@ editEventComment failed: %@", diag, String(describing: error))
            return
        }
        await runForegroundSync(services: services, settings: settings, modelContext: modelContext)
        let afterSync = (try? modelContext.fetch(FetchDescriptor<EventComment>()))?
            .first(where: { $0.id == comment.id })
        let keptEdit = afterSync?.body == newBody && afterSync?.editedAt != nil
        NSLog("%@ editEventComment succeeded title=%@ from=%@ to=%@ keptEditAfterSync=%@",
              diag, title, from, newBody, keptEdit ? "true" : "false")
    }

    /// Either side: sync, then log the thread of the persisted mirror with the given title.
    private static func probeEventComments(
        title: String, occurrence: Int?,
        services: AppServices, settings: SettingsStore, modelContext: ModelContext
    ) async {
        await runForegroundSync(services: services, settings: settings, modelContext: modelContext)
        let mirrors = (try? modelContext.fetch(FetchDescriptor<EventMirror>())) ?? []
        guard let mirror = pick(
            mirrors.filter {
                $0.deletedAt == nil && $0.title == title && !$0.id.hasPrefix(CalendarDisplayMirrorPolicy.transientIDPrefix)
            },
            occurrence: occurrence
        ).first else {
            NSLog("%@ eventComments title=%@ count=0 (no persisted mirror)", diag, title)
            return
        }
        let anchor = EventCommentAnchorPolicy.anchor(forMirror: mirror)
        let comments = ((try? modelContext.fetch(FetchDescriptor<EventComment>())) ?? [])
            .filter { $0.eventMirrorID == anchor.key && $0.deletedAt == nil }
            .sorted { $0.createdAt < $1.createdAt }
        let bodies = comments.map(\.body).joined(separator: "|")
        let edited = comments.filter { $0.editedAt != nil }.map(\.body).joined(separator: "|")
        NSLog(
            "%@ eventComments title=%@ count=%d bodies=[%@] edited=[%@] key=%@",
            diag, title, comments.count, bodies, edited, anchor.key
        )
    }

    /// The mirrors as they are, or only the `occurrence`-th in start order (none when
    /// there are fewer), for the events of a series, which share a title.
    private static func pick(_ mirrors: [EventMirror], occurrence: Int?) -> [EventMirror] {
        guard let occurrence else { return mirrors }
        let sorted = mirrors.sorted { $0.startDate < $1.startDate }
        return sorted.indices.contains(occurrence) ? [sorted[occurrence]] : []
    }

    /// V1b visual check title — a fresh ORDINARY event of my own (no matching invitation, so it
    /// is NOT reclassified as a joint event and stays on the regular EventDetailView path).
    static let ordinaryCommentEventTitle = "V1B Ordinary Event"

    /// V1b: simulate "partner commented on MY ordinary event". Ensure the ordinary event, sync so
    /// my `EventMirror` twin is persisted, then add a partner-authored comment anchored to that
    /// mirror's real id and upload it (survives later syncs). A single simulator can then show the
    /// red dot on my own event and the comment thread + reply box in its detail — exactly req1+req2.
    private static func seedOrdinaryComment(
        body: String, services: AppServices, settings: SettingsStore, modelContext: ModelContext
    ) async {
        _ = try? services.calendarAccess.ensureShareCalSmokeTestEvent(title: ordinaryCommentEventTitle)
        await runForegroundSync(services: services, settings: settings, modelContext: modelContext)
        let mirrors = (try? modelContext.fetch(FetchDescriptor<EventMirror>())) ?? []
        guard let mine = mirrors.first(where: {
            $0.deletedAt == nil
                && $0.ownerMemberID == settings.currentMemberID
                && $0.title == ordinaryCommentEventTitle
                && !$0.id.hasPrefix(CalendarDisplayMirrorPolicy.transientIDPrefix)
        }) else {
            NSLog("%@ seedOrdinaryComment failed: no persisted mirror titled %@", diag, ordinaryCommentEventTitle)
            return
        }
        let anchor = EventCommentAnchorPolicy.anchor(forMirror: mine)
        // Author as the partner (any non-self id renders as "Partner") so it reads as
        // "partner commented on my event".
        let comment = services.commentService.createComment(
            eventMirrorID: anchor.key,
            authorMemberID: "_smoke_partner",
            body: body
        )
        modelContext.insert(comment)
        do {
            try modelContext.save()
            if let cloudKit = services.cloudKitIfAvailable {
                try await cloudKit.saveCommentForSync(
                    comment,
                    eventOwnerMemberID: anchor.ownerMemberID,
                    currentMemberID: settings.currentMemberID,
                    eventRecordName: anchor.recordName
                )
            }
            NSLog("%@ seedOrdinaryComment succeeded mirror=%@ anchor=%@ body=%@", diag, mine.id, anchor.key, body)
        } catch {
            NSLog("%@ seedOrdinaryComment failed: %@", diag, String(describing: error))
        }
    }
}
