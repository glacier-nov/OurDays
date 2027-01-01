import CloudKit
import CryptoKit
import Foundation
import SwiftData
import WidgetKit

/// Projects a successful incoming calendar import. No CloudKit client,
/// outgoing calendar selection or independent freshness policy.
@MainActor
final class LiveAgenda {
    private static var instance: LiveAgenda?
    static var shared: LiveAgenda? {
        #if LOCAL_SIGNING || targetEnvironment(macCatalyst)
        return nil
        #else
        if let instance { return instance }
        guard let store = AgendaShared.store else { return nil }
        instance = try? LiveAgenda(store: store) { WidgetCenter.shared.reloadTimelines(ofKind: AgendaShared.kind) }
        return instance
        #endif
    }

    struct Context: Equatable {
        let viewer: String
        let partner: String?
        let relationship: UUID
        let blocked: Bool
        let changes: Int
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

        var safeName: String { displayName ?? ShareCalStrings(language: language).partnerTitle }

        var identity: String? {
            guard !blocked, let partner = MemberIDPolicy.normalized(partner),
                  !viewer.isEmpty, viewer != partner,
                  ![viewer, partner].contains(MemberIDPolicy.unsyncedMemberID),
                  ![viewer, partner].contains(MemberIDPolicy.unknownPartnerID)
            else { return nil }
            let components = [viewer, partner, relationship.uuidString]
            guard let data = try? JSONEncoder().encode(components) else { return nil }
            return Data(SHA256.hash(data: data)).base64EncodedString()
        }

        var display: WidgetAgendaStore.Display { .init(language: language, zones: zones) }

        @MainActor init(_ settings: SettingsStore) {
            viewer = settings.currentMemberID
            partner = settings.partnerShareOwnerID
            relationship = settings.agendaRelationship
            blocked = !settings.iCloudSharingEnabled || settings.acceptingShareOwnerID != nil ||
                settings.pairingConflict != nil || settings.agendaAccountChanged
            changes = settings.localPairingChangeCount
            language = settings.appLanguage
            zones = settings.calendarDisplayZones(viewer: .current)
            note = settings.agendaPartnerNote
            syncedName = settings.partnerSyncedDisplayName
        }
    }

    private let writer: WidgetAgendaStore.Publisher
    private var observed: Context?
    private var latest: UUID?
    private var sync: UUID?
    private var importedIdentity: String?

    func startSync() -> UUID {
        let id = UUID()
        sync = id
        latest = nil
        return id
    }

    func isLatest(_ id: UUID?) -> Bool { id != nil && id == sync }

    init(store: WidgetAgendaStore, reload: @escaping () -> Void) throws {
        try FileManager.default.createDirectory(at: store.directory, withIntermediateDirectories: true)
        writer = try .init(store: store, reload: reload)
    }

    func invalidate(_ reason: WidgetAgendaPolicy.Unavailable = .restricted) {
        sync = nil
        clearPublication(reason)
    }

    private func clearPublication(_ reason: WidgetAgendaPolicy.Unavailable) {
        latest = nil
        importedIdentity = nil
        observed = nil
        try? writer.reset(to: reason == .unpaired ? .unpaired : .restricted, display: nil, reason: reason)
    }

    func observe(_ context: Context, systemZoneChanged: Bool = false) {
        guard let identity = context.identity else {
            invalidate(context.partner == nil ? .unpaired : .restricted)
            return
        }
        guard context != observed || systemZoneChanged || writer.requiresReset else { return }
        do {
            if observed?.identity != identity || writer.requiresReset {
                latest = nil
                importedIdentity = nil
                try writer.bind(identity: identity, access: .titles, display: context.display)
                if writer.hasBoundSnapshot { importedIdentity = identity }
            }
            observed = context
            try writer.redisplay(context.display, at: .now, viewer: .current,
                                 partnerName: context.safeName, forceReload: systemZoneChanged)
        } catch { invalidate() }
    }

    // Issue before starting the shared-zone reads. A new read, even if it
    // later fails, supersedes all older callbacks for this relationship.
    func begin(_ settings: SettingsStore) -> UUID? {
        observe(Context(settings))
        guard observed != nil else { return nil }
        let id = UUID()
        latest = id
        return id
    }

    // Observe a rejection inside the child task itself: a different
    // concurrent read can throw before its sibling is awaited. This helper
    // is deliberately not used for requests that also read the private DB.
    static func incomingZones(
        _ syncID: UUID?, relationship: UUID, host: LiveAgenda?, settings: SettingsStore,
        read: () async throws -> [CKRecordZone.ID]
    ) async throws -> [CKRecordZone.ID] {
        // Observe the inbound result even if the concurrent outgoing read fails.
        // Keep this sync alive: it may be about to import a different partner.
        func clearPrevious() {
            guard let host, host.isLatest(syncID), settings.agendaRelationship == relationship else { return }
            host.clearPublication(.restricted)
        }
        do {
            let zones = try await read()
            if let owner = settings.partnerShareOwnerID, !zones.contains(where: { $0.ownerName == owner }) {
                clearPrevious()
            }
            return zones
        } catch {
            if let failure = error as? CKError, failure.code == .permissionFailure {
                clearPrevious()
            }
            throw error
        }
    }

    static func incoming<T>(
        _ request: UUID?, host: LiveAgenda?, settings: SettingsStore,
        read: () async throws -> T
    ) async throws -> T {
        do { return try await read() }
        catch {
            if deniesAccess(error) { host?.reject(request, settings: settings) }
            throw error
        }
    }

    static func deniesAccess(_ error: Error) -> Bool {
        if CloudKitZoneReadinessPolicy.meansZoneMissing(error) { return true }
        let ns = error as NSError
        guard ns.domain == CKError.errorDomain else { return false }
        if ns.code == CKError.Code.permissionFailure.rawValue { return true }
        guard ns.code == CKError.Code.partialFailure.rawValue,
              let causes = ns.userInfo[CKPartialErrorsByItemIDKey] as? [AnyHashable: Error] else { return false }
        return causes.values.contains { deniesAccess($0) }
    }

    func reject(_ request: UUID?, settings: SettingsStore) {
        guard let request, latest == request, observed?.identity == Context(settings).identity else { return }
        invalidate()
    }

    func imported(_ request: UUID?, settings: SettingsStore, in model: ModelContext, awaitingInvitations: Bool = false) {
        guard let request, latest == request else { return }
        let context = Context(settings)
        guard context.identity == observed?.identity, let partner = context.partner else { return }
        observe(context)
        guard latest == request else { return }
        do {
            let mirrors = try model.fetch(FetchDescriptor<EventMirror>(
                predicate: #Predicate { $0.ownerMemberID == partner && $0.deletedAt == nil }
            ))
            let invitations = try model.fetch(FetchDescriptor<EventInvitation>())
            publish(context, mirrors: mirrors, invitations: invitations, awaitingInvitations: awaitingInvitations)
        } catch {
            // A local commit may already have removed a title.
            invalidate()
        }
    }

    func invitationsChanged(settings: SettingsStore, in model: ModelContext) {
        // A background launch may have no scene to restore a bound file.
        if importedIdentity == nil { observe(Context(settings)) }
        // A local decision is not evidence that the mirror list was read.
        guard let importedIdentity, importedIdentity == Context(settings).identity else { return }
        if latest == nil { latest = UUID() }
        imported(latest, settings: settings, in: model)
    }

    private func publish(_ context: Context, mirrors: [EventMirror], invitations: [EventInvitation],
                         awaitingInvitations: Bool) {
        guard let items = WidgetAgendaSourcePolicy.items(
            currentMemberID: context.viewer, partnerMemberID: context.partner,
            visibleMirrors: mirrors, visibleInvitations: invitations
        ) else { return }
        // Don't invent an empty agenda halfway through a first import.
        // For an existing publication apply deletions/downgrades immediately.
        let now = Date()
        if awaitingInvitations && importedIdentity == nil {
            let zone = context.zones?.partner ?? .current
            guard let window = ZonedDayTimeline.days(startingWith: now, count: 7, in: zone),
                  items.contains(where: { $0.end > now && $0.start < window.upperBound }) else { return }
        }
        guard let ticket = writer.begin() else { return }
        // The receiving-side query above has no date predicate. Seven local
        // days limit the next-event search only, never the life of a record.
        let value = WidgetAgendaPolicy.Snapshot(
            partnerName: context.safeName,
            coverage: Date.distantPast..<Date.distantFuture, items: items
        )
        do {
            if try writer.finish(ticket, with: .snapshot(value), at: now) {
                importedIdentity = context.identity
            }
        } catch { invalidate() }
    }
}
