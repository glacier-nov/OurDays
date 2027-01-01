import Foundation
import Observation

@Observable
final class SettingsStore {
    var currentMemberID: String {
        didSet {
            if currentMemberID != oldValue {
                agendaRelationship = UUID()
                calendarDisplayRevision += 1
                calendarDisplay = CalendarDisplayPreferences()
                resetOwnZone()
            }
            defaults.set(currentMemberID, forKey: Key.currentMemberID)
        }
    }
    var currentDisplayName: String {
        didSet {
            defaults.set(currentDisplayName, forKey: Key.currentDisplayName)
            if currentDisplayName != oldValue { currentProfileUpdatedAt = .now }
        }
    }
    var currentICloudEmailAddress: String {
        didSet { defaults.set(currentICloudEmailAddress, forKey: Key.currentICloudEmailAddress) }
    }
    var partnerNoteName: String {
        didSet {
            defaults.set(partnerNoteName, forKey: Key.partnerNoteName)
            agendaNoteRelationship = agendaRelationship
            markRelayedEdit(\.partnerNoteUpdatedAt)
        }
    }
    var partnerShareOwnerID: String? {
        didSet {
            if partnerShareOwnerID != oldValue {
                agendaRelationship = UUID()
                clearPartnerDisplay()
                // What the last partner saw; the next sync reads what is there now.
                if ownZoneReportState.reportedIdentifier != nil { ownZoneReportState.reportedIdentifier = nil }
            }
            saveOptionalString(partnerShareOwnerID, forKey: Key.partnerShareOwnerID)
        }
    }
    var partnerSyncedDisplayName: String? {
        didSet { saveOptionalString(partnerSyncedDisplayName, forKey: Key.partnerSyncedDisplayName) }
    }
    /// My own avatar; synced to the partner inside my MemberProfile record.
    var currentAvatar: MemberAvatar? {
        didSet {
            saveAvatar(currentAvatar, forKey: Key.currentAvatar)
            if currentAvatar != oldValue { currentProfileUpdatedAt = .now }
        }
    }
    /// When this device last changed `currentDisplayName` / `currentAvatar`, or the cloud
    /// time of the copy it adopted. Another device on the same Apple ID writes the same
    /// MemberProfile record; `OwnMemberProfileMergePolicy` lets the newer edit win.
    var currentProfileUpdatedAt: Date? {
        didSet { saveOptionalDate(currentProfileUpdatedAt, forKey: Key.currentProfileUpdatedAt) }
    }
    /// The partner's avatar as they set it, imported from their MemberProfile record.
    var partnerSyncedAvatar: MemberAvatar? {
        didSet { saveAvatar(partnerSyncedAvatar, forKey: Key.partnerSyncedAvatar) }
    }
    /// A local-only avatar I picked for the partner; wins over `partnerSyncedAvatar`,
    /// like `partnerNoteName` wins over `partnerSyncedDisplayName`.
    var partnerAvatarOverride: MemberAvatar? {
        didSet {
            saveAvatar(partnerAvatarOverride, forKey: Key.partnerAvatarOverride)
            markRelayedEdit(\.partnerNoteUpdatedAt)
        }
    }
    var hasCompletedInitialProfilePrompt: Bool {
        didSet { defaults.set(hasCompletedInitialProfilePrompt, forKey: Key.hasCompletedInitialProfilePrompt) }
    }
    var hasPromptedPartnerNoteForCurrentPairing: Bool {
        didSet { defaults.set(hasPromptedPartnerNoteForCurrentPairing, forKey: Key.hasPromptedPartnerNoteForCurrentPairing) }
    }
    var hasShownPairingSafetyNoticeForCurrentPairing: Bool {
        didSet { defaults.set(hasShownPairingSafetyNoticeForCurrentPairing, forKey: Key.hasShownPairingSafetyNoticeForCurrentPairing) }
    }
    /// The partner I sent my own invite link back to (receiver side of the pairing guide).
    var sentInviteBackToOwnerID: String? {
        didSet { defaults.set(sentInviteBackToOwnerID, forKey: Key.sentInviteBackToOwnerID) }
    }
    /// The partner whose share I was last prompted to answer with my own link.
    var shareBackPromptShownForOwnerID: String? {
        didSet { defaults.set(shareBackPromptShownForOwnerID, forKey: Key.shareBackPromptShownForOwnerID) }
    }
    /// The invite link I asked to join (an invite-only share that allows access
    /// requests), while I wait for its owner to let me in. Kept across launches so the
    /// waiting card stays up; cleared once a new shared zone shows up in sync.
    var pendingShareAccessRequestURL: String? {
        didSet { defaults.set(pendingShareAccessRequestURL, forKey: Key.pendingShareAccessRequestURL) }
    }
    /// The shared zones I could already read when I asked, so only a new one answers it.
    var pendingShareAccessRequestZoneOwnerIDs: [String] {
        didSet { defaults.set(pendingShareAccessRequestZoneOwnerIDs, forKey: Key.pendingShareAccessRequestZoneOwnerIDs) }
    }
    var hasResolvedExistingICloudDataPrompt: Bool {
        didSet { defaults.set(hasResolvedExistingICloudDataPrompt, forKey: Key.hasResolvedExistingICloudDataPrompt) }
    }
    var outgoingShareParticipantIDs: [String] {
        didSet {
            if partnerShareOwnerID == nil, Set(outgoingShareParticipantIDs) != Set(oldValue) {
                clearPartnerDisplay()
            }
            defaults.set(outgoingShareParticipantIDs, forKey: Key.outgoingShareParticipantIDs)
        }
    }
    var pairingConflict: TwoPersonPairingConflict? {
        didSet { savePairingConflict() }
    }
    var iCloudSharingEnabled: Bool {
        didSet { defaults.set(iCloudSharingEnabled, forKey: Key.iCloudSharingEnabled) }
    }
    var hasStartedPairing: Bool {
        didSet { defaults.set(hasStartedPairing, forKey: Key.hasStartedPairing) }
    }
    var pairingDate: Date? {
        didSet { saveOptionalDate(pairingDate, forKey: Key.pairingDate) }
    }
    /// The pairing date came from the share root after a reinstall or on a new device,
    /// not from seeing the pairing begin here; a relayed date replaces it (pairing-sync-integrity decision 0014).
    var pairingDateIsRecovered: Bool {
        didSet { defaults.set(pairingDateIsRecovered, forKey: Key.pairingDateIsRecovered) }
    }
    /// When this device last unpaired or switched partner.
    var pairingClearedAt: Date? {
        didSet { saveOptionalDate(pairingClearedAt, forKey: Key.pairingClearedAt) }
    }
    /// When this device last found its pairing still in place after an unpair was on
    /// record (pairing-sync-integrity decision 0021).
    var pairingConfirmedAt: Date? {
        didSet { saveOptionalDate(pairingConfirmedAt, forKey: Key.pairingConfirmedAt) }
    }
    var selectedCalendarIDs: Set<String> {
        didSet {
            saveSelectedCalendarIDs()
            uncheckedCalendars = uncheckedCalendars.filter { !selectedCalendarIDs.contains($0.id) }
        }
    }
    /// Calendars unchecked on this device until a sync has taken their events back: the
    /// calendar may be deleted before that sync, and then nothing else says it was
    /// unchecked (pairing-sync-integrity decision 0027).
    private(set) var uncheckedCalendars: Set<UncheckedCalendar> {
        didSet { defaults.set(try? JSONEncoder().encode(uncheckedCalendars), forKey: Key.uncheckedCalendars) }
    }
    var defaultVisibility: EventVisibility {
        didSet {
            defaults.set(defaultVisibility.rawValue, forKey: Key.defaultVisibility)
            markRelayedEdit(\.defaultVisibilityUpdatedAt)
        }
    }
    /// Not relayed to iCloud. Each device chooses how to display the same instants.
    var calendarDisplay: CalendarDisplayPreferences {
        didSet { defaults.set(try? JSONEncoder().encode(calendarDisplay), forKey: Key.calendarDisplay) }
    }

    /// In-flight picker and text field callbacks belong to the pairing that opened them.
    private(set) var calendarDisplayRevision = 0

    private func clearPartnerDisplay() {
        calendarDisplayRevision += 1
        calendarDisplay.clearPartner()
        zoneSyncReminderSentAt = nil
    }

    func calendarDisplayZones(viewer: TimeZone) -> CalendarDisplayZones? {
        calendarDisplay.zones(viewer: viewer, locale: appLanguage.locale)
    }

    // MARK: The zone my partner sees (calendar-ux-fixes decision 0008)

    /// Whether my partner sees this device's zone; off until I turn it on. Relayed to my
    /// other devices with the fixed zone. A person's change goes through `setOwnZoneMode`;
    /// assigning these only stores them. What applies now is `ownZoneMode`.
    private var ownZoneFollowsDevice: Bool {
        didSet { defaults.set(ownZoneFollowsDevice, forKey: Key.ownZoneFollowsDevice) }
    }
    /// The zone I fixed for my partner; always nil while following.
    private var ownZonePin: String? {
        didSet { saveOptionalString(ownZonePin, forKey: Key.ownZonePin) }
    }
    /// The partner I set them for. Unpairing keeps it, so the setting is there again when
    /// we pair again, and never applies to someone new.
    private var ownZonePartnerID: String? {
        didSet { saveOptionalString(ownZonePartnerID, forKey: Key.ownZonePartnerID) }
    }
    /// When I last changed any of them.
    private(set) var ownZonePinUpdatedAt: Date? {
        didSet { saveOptionalDate(ownZonePinUpdatedAt, forKey: Key.ownZonePinUpdatedAt) }
    }
    /// Counts the syncs asked for here since launch: RootView syncs on each one, and a sync
    /// already under way sees that what it judged is out of date.
    private(set) var ownZoneSyncRequestCount = 0
    /// What `OwnZoneReportPolicy` remembers between syncs. This device only.
    var ownZoneReportState: OwnZoneReportPolicy.LocalState {
        didSet {
            saveOptionalString(ownZoneReportState.lastSeenDevice, forKey: Key.lastSeenDeviceZoneIdentifier)
            defaults.set(ownZoneReportState.reportRequested, forKey: Key.ownZoneReportRequested)
            saveOptionalDate(ownZoneReportState.foregroundClaimAt, forKey: Key.ownZoneForegroundClaimAt)
            saveOptionalString(ownZoneReportState.reportedIdentifier, forKey: Key.ownReportedZoneIdentifier)
        }
    }
    /// When I last asked the partner to sync their zone.
    var zoneSyncReminderSentAt: Date? {
        didSet { saveOptionalDate(zoneSyncReminderSentAt, forKey: Key.zoneSyncReminderSentAt) }
    }

    private var ownZoneReader: String? {
        OwnZoneReportPolicy.reader(partnerID: partnerShareOwnerID, acceptedParticipantIDs: outgoingShareParticipantIDs)
    }

    /// Whether there is someone I can share my zone with.
    var hasOwnZoneReader: Bool { ownZoneReader != nil }

    private var storedOwnZoneMode: OwnZoneReportPolicy.Mode {
        .init(followsDevice: ownZoneFollowsDevice, pinnedIdentifier: ownZonePin)
    }

    /// What applies to the person who can read my zone now; nil when nothing I set does.
    var ownZoneMode: OwnZoneReportPolicy.Mode? {
        OwnZoneReportPolicy.effectiveMode(stored: storedOwnZoneMode, grantedTo: ownZonePartnerID, reader: ownZoneReader)
    }

    /// The setting as I made it, whoever it was for: what my devices relay and compare.
    private var storedOwnZone: OwnRelayedSettings.OwnZone? {
        ownZonePinUpdatedAt.map { .init(mode: storedOwnZoneMode, partnerID: ownZonePartnerID, updatedAt: $0) }
    }

    private func storeOwnZone(_ mode: OwnZoneReportPolicy.Mode, partnerID: String?) {
        ownZoneFollowsDevice = mode.followsDevice
        ownZonePin = mode.pinnedIdentifier
        ownZonePartnerID = partnerID
    }

    /// My own change, for the partner I have now. Following reports this device's zone on
    /// the next sync; off leaves what my partner sees as it is.
    func setOwnZoneMode(_ mode: OwnZoneReportPolicy.Mode, at date: Date = .now) {
        guard let reader = ownZoneReader else { return }
        storeOwnZone(mode, partnerID: reader)
        // Edit times are whole seconds and a tie keeps the cloud copy, so a second change
        // within one second must still count as the later one.
        let stamp = OwnSettingsRelayClock.stamp(date)
        ownZonePinUpdatedAt = ownZonePinUpdatedAt.map { max(stamp, $0.addingTimeInterval(1)) } ?? stamp
        ownZoneReportState.reportRequested = mode == .following
        requestOwnZoneSync()
    }

    /// Has RootView sync once, now or after the sync under way: who can read my zone may
    /// have changed, though my setting didn't.
    func requestOwnZoneSync() {
        ownZoneSyncRequestCount += 1
    }

    /// Another account: nothing of this one's zone may be reported or relayed there, and
    /// no edit time is made up that could beat that account's own setting.
    private func resetOwnZone() {
        storeOwnZone(.off, partnerID: nil)
        ownZonePinUpdatedAt = nil
        ownZoneReportState = .initial
        zoneSyncReminderSentAt = nil
    }

    var appLanguage: AppLanguage {
        didSet {
            AppLanguagePreference.write(appLanguage, to: defaults)
            markRelayedEdit(\.appLanguageUpdatedAt)
        }
    }
    /// When a person last changed each setting that follows them to their other devices
    /// (`OwnRelayedSettings`), or the edit time of the copy adopted from another device.
    var partnerNoteUpdatedAt: Date? {
        didSet { saveOptionalDate(partnerNoteUpdatedAt, forKey: Key.partnerNoteUpdatedAt) }
    }
    var calendarSelectionUpdatedAt: Date? {
        didSet { saveOptionalDate(calendarSelectionUpdatedAt, forKey: Key.calendarSelectionUpdatedAt) }
    }
    var defaultVisibilityUpdatedAt: Date? {
        didSet { saveOptionalDate(defaultVisibilityUpdatedAt, forKey: Key.defaultVisibilityUpdatedAt) }
    }
    var appLanguageUpdatedAt: Date? {
        didSet { saveOptionalDate(appLanguageUpdatedAt, forKey: Key.appLanguageUpdatedAt) }
    }
    /// The calendar selection of all my devices, by account and title. Holds the
    /// calendars this device doesn't have, so its own edits don't drop them.
    var relayedCalendarReferences: Set<CalendarReference> {
        didSet { saveCalendarReferences(relayedCalendarReferences, forKey: Key.relayedCalendarReferences) }
    }
    /// What the cloud held after this device's last relay, its own selection included.
    private var lastRelayedCalendarReferences: Set<CalendarReference> {
        didSet { saveCalendarReferences(lastRelayedCalendarReferences, forKey: Key.lastRelayedCalendarReferences) }
    }
    /// What this device has acted on of the selection my devices share; a calendar my other
    /// device checked that isn't in here yet still has to be checked here
    /// (pairing-sync-integrity decision 0028). Nil until this version first relays.
    private var appliedCalendarSelection: AppliedCalendarSelection? {
        didSet {
            if let data = try? JSONEncoder().encode(appliedCalendarSelection) {
                defaults.set(data, forKey: Key.appliedCalendarSelection)
            }
        }
    }
    /// True while a copy from another device is being applied: those writes are not
    /// this device's edits and must not get a new edit time.
    @ObservationIgnored private var isAdoptingRelayedSettings = false
    var lastSyncAt: Date? {
        didSet { defaults.set(lastSyncAt, forKey: Key.lastSyncAt) }
    }
    /// Local, per-device marker for when the user last viewed the 动态 (activity) tab.
    /// Drives the unread comment count. Deliberately NOT synced (unlike EventComment.isRead).
    var lastSeenActivityAt: Date? {
        didSet { defaults.set(lastSeenActivityAt, forKey: Key.lastSeenActivityAt) }
    }
    /// When a Mac of mine last uploaded its own events (relayed, see
    /// `OwnRelayedSettings.macUploadsOwnEventsAt`).
    var macUploadsOwnEventsAt: Date? {
        didSet { defaults.set(macUploadsOwnEventsAt, forKey: Key.macUploadsOwnEventsAt) }
    }
    /// Local high-water mark for the last time local notifications were evaluated, so
    /// the same partner activity is never notified twice. Nil until the first sync.
    var lastNotifiedAt: Date? {
        didSet { defaults.set(lastNotifiedAt, forKey: Key.lastNotifiedAt) }
    }
    /// Record names of the visible pushes this device saw arrive in the foreground
    /// or get tapped (`SeenPushPolicy`), so the sync does not announce them again.
    var seenPushRecordNames: [String] {
        didSet { defaults.set(seenPushRecordNames, forKey: Key.seenPushRecordNames) }
    }
    /// App Store rating moments already used on this install (`ReviewPromptPolicy`).
    /// Kept across unpair/re-pair: each moment asks once per install.
    /// Accepted invitations whose joint event this device has seen in its own system
    /// calendar; only those may be auto-canceled when the event disappears
    /// (`InvitationLocalEventSyncPolicy.reconcileAcceptedInvitations`).
    var invitationIDsWithLocalEventSeen: Set<String> {
        didSet {
            guard invitationIDsWithLocalEventSeen != oldValue else { return }
            defaults.set(invitationIDsWithLocalEventSeen.sorted(), forKey: Key.invitationIDsWithLocalEventSeen)
        }
    }
    /// The calendar the "+" sheet last added an event of one's own to; it starts there
    /// next time (`InviteCalendarChoicePolicy`). This device only.
    var lastOwnEventCalendarID: String? {
        didSet { saveOptionalString(lastOwnEventCalendarID, forKey: Key.lastOwnEventCalendarID) }
    }
    var reviewPromptedMoments: Set<ReviewPromptMoment> {
        didSet { defaults.set(reviewPromptedMoments.map(\.rawValue).sorted(), forKey: Key.reviewPromptedMoments) }
    }
    var lastReviewPromptAt: Date? {
        didSet { saveOptionalDate(lastReviewPromptAt, forKey: Key.lastReviewPromptAt) }
    }
    var lastSyncError: String?
    var syncPhase: SyncPhase = .idle
    /// The partner whose share CloudKit is accepting right now. Not saved: it only lets
    /// the pairing card move on during the several-second accept, and a relaunch
    /// mid-accept simply shows the step it was on.
    var acceptingShareOwnerID: String?
    /// Why the last accept failed, shown on the pairing card it stepped back to.
    var shareAcceptanceFailureMessage: String?
    /// The incoming half of the pairing as the UI shows it: the accepted partner, or the
    /// one being accepted.
    var displayedIncomingOwnerID: String? {
        partnerShareOwnerID ?? acceptingShareOwnerID
    }
    /// True while the step shown is ahead of CloudKit.
    var isConfirmingShareAcceptance: Bool {
        partnerShareOwnerID == nil && acceptingShareOwnerID != nil
    }
    /// Bumped whenever this device changes the pairing itself: an unpair, or a share
    /// it just accepted. A sync that read the cloud before that change must not write
    /// its stale view of the pairing back (`SyncCoordinator`).
    var localPairingChangeCount = 0

    // The same two people can leave and rejoin. A previous home screen
    // snapshot must never be restored for a different relationship.
    var agendaAccountChanged: Bool {
        didSet { defaults.set(agendaAccountChanged, forKey: "agendaAccountChanged") }
    }
    // Notes predate per-pairing widget state. Never attach an unbound
    // note to a different person's Home Screen or accessibility summary.
    private var agendaNoteRelationship: UUID? {
        didSet { defaults.set(agendaNoteRelationship?.uuidString, forKey: "agendaNoteRelationship") }
    }
    var agendaPartnerNote: String {
        agendaNoteRelationship == agendaRelationship ? partnerNoteName : ""
    }
    private(set) var agendaRelationship: UUID {
        didSet { defaults.set(agendaRelationship.uuidString, forKey: "agendaRelationship") }
    }

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        agendaAccountChanged = defaults.bool(forKey: "agendaAccountChanged")
        let relationship = defaults.string(forKey: "agendaRelationship").flatMap(UUID.init(uuidString:)) ?? UUID()
        agendaRelationship = relationship
        agendaNoteRelationship = defaults.string(forKey: "agendaNoteRelationship").flatMap(UUID.init(uuidString:))
        defaults.set(relationship.uuidString, forKey: "agendaRelationship")
        calendarDisplay = defaults.data(forKey: Key.calendarDisplay).flatMap {
            try? JSONDecoder().decode(CalendarDisplayPreferences.self, from: $0)
        } ?? CalendarDisplayPreferences()
        currentMemberID = MemberIDPolicy.normalized(defaults.string(forKey: Key.currentMemberID)) ?? MemberIDPolicy.unsyncedMemberID
        let resolvedCurrentDisplayName = MemberIDPolicy.normalized(defaults.string(forKey: Key.currentDisplayName)) ?? ""
        currentDisplayName = resolvedCurrentDisplayName
        currentICloudEmailAddress = defaults.string(forKey: Key.currentICloudEmailAddress) ?? ""
        partnerNoteName = MemberIDPolicy.normalized(defaults.string(forKey: Key.partnerNoteName)) ?? ""
        partnerShareOwnerID = defaults.string(forKey: Key.partnerShareOwnerID)
        partnerSyncedDisplayName = MemberIDPolicy.normalized(defaults.string(forKey: Key.partnerSyncedDisplayName))
        currentAvatar = Self.storedAvatar(defaults: defaults, forKey: Key.currentAvatar)
        currentProfileUpdatedAt = defaults.object(forKey: Key.currentProfileUpdatedAt) as? Date
        partnerSyncedAvatar = Self.storedAvatar(defaults: defaults, forKey: Key.partnerSyncedAvatar)
        partnerAvatarOverride = Self.storedAvatar(defaults: defaults, forKey: Key.partnerAvatarOverride)
        let storedHasCompletedInitialProfilePrompt = defaults.object(forKey: Key.hasCompletedInitialProfilePrompt) as? Bool ?? false
        if storedHasCompletedInitialProfilePrompt,
           MemberIDPolicy.normalized(resolvedCurrentDisplayName) == nil {
            hasCompletedInitialProfilePrompt = false
            defaults.set(false, forKey: Key.hasCompletedInitialProfilePrompt)
        } else {
            hasCompletedInitialProfilePrompt = storedHasCompletedInitialProfilePrompt
        }
        hasPromptedPartnerNoteForCurrentPairing = defaults.object(forKey: Key.hasPromptedPartnerNoteForCurrentPairing) as? Bool ?? false
        hasShownPairingSafetyNoticeForCurrentPairing = defaults.object(forKey: Key.hasShownPairingSafetyNoticeForCurrentPairing) as? Bool ?? false
        sentInviteBackToOwnerID = MemberIDPolicy.normalized(defaults.string(forKey: Key.sentInviteBackToOwnerID))
        shareBackPromptShownForOwnerID = MemberIDPolicy.normalized(defaults.string(forKey: Key.shareBackPromptShownForOwnerID))
        pendingShareAccessRequestURL = MemberIDPolicy.normalized(defaults.string(forKey: Key.pendingShareAccessRequestURL))
        pendingShareAccessRequestZoneOwnerIDs = defaults.stringArray(forKey: Key.pendingShareAccessRequestZoneOwnerIDs) ?? []
        hasResolvedExistingICloudDataPrompt = defaults.object(forKey: Key.hasResolvedExistingICloudDataPrompt) as? Bool ?? false
        outgoingShareParticipantIDs = defaults.stringArray(forKey: Key.outgoingShareParticipantIDs) ?? []
        pairingConflict = (defaults.data(forKey: Key.pairingConflict)).flatMap {
            try? JSONDecoder().decode(TwoPersonPairingConflict.self, from: $0)
        }
        iCloudSharingEnabled = defaults.object(forKey: Key.iCloudSharingEnabled) as? Bool ?? true
        hasStartedPairing = defaults.object(forKey: Key.hasStartedPairing) as? Bool ?? false
        pairingDate = defaults.object(forKey: Key.pairingDate) as? Date
        pairingDateIsRecovered = defaults.object(forKey: Key.pairingDateIsRecovered) as? Bool ?? false
        pairingClearedAt = defaults.object(forKey: Key.pairingClearedAt) as? Date
        pairingConfirmedAt = defaults.object(forKey: Key.pairingConfirmedAt) as? Date
        selectedCalendarIDs = Set(defaults.stringArray(forKey: Key.selectedCalendarIDs) ?? [])
        uncheckedCalendars = defaults.data(forKey: Key.uncheckedCalendars).flatMap {
            try? JSONDecoder().decode(Set<UncheckedCalendar>.self, from: $0)
        } ?? []
        defaultVisibility = EventVisibility(rawValue: defaults.string(forKey: Key.defaultVisibility) ?? "") ?? .fullDetails
        appLanguage = AppLanguagePreference.read(from: defaults)
        let storedOwnZoneMode = OwnZoneReportPolicy.Mode(
            followsDevice: defaults.bool(forKey: Key.ownZoneFollowsDevice),
            pinnedIdentifier: defaults.string(forKey: Key.ownZonePin)
        )
        ownZoneFollowsDevice = storedOwnZoneMode.followsDevice
        ownZonePin = storedOwnZoneMode.pinnedIdentifier
        ownZonePartnerID = defaults.string(forKey: Key.ownZonePartnerID)
        ownZonePinUpdatedAt = defaults.object(forKey: Key.ownZonePinUpdatedAt) as? Date
        ownZoneReportState = OwnZoneReportPolicy.LocalState(
            lastSeenDevice: defaults.string(forKey: Key.lastSeenDeviceZoneIdentifier),
            reportRequested: defaults.bool(forKey: Key.ownZoneReportRequested),
            foregroundClaimAt: defaults.object(forKey: Key.ownZoneForegroundClaimAt) as? Date,
            reportedIdentifier: defaults.string(forKey: Key.ownReportedZoneIdentifier)
        )
        zoneSyncReminderSentAt = defaults.object(forKey: Key.zoneSyncReminderSentAt) as? Date
        partnerNoteUpdatedAt = defaults.object(forKey: Key.partnerNoteUpdatedAt) as? Date
        calendarSelectionUpdatedAt = defaults.object(forKey: Key.calendarSelectionUpdatedAt) as? Date
        defaultVisibilityUpdatedAt = defaults.object(forKey: Key.defaultVisibilityUpdatedAt) as? Date
        appLanguageUpdatedAt = defaults.object(forKey: Key.appLanguageUpdatedAt) as? Date
        relayedCalendarReferences = Self.calendarReferences(in: defaults, forKey: Key.relayedCalendarReferences)
        lastRelayedCalendarReferences = Self.calendarReferences(in: defaults, forKey: Key.lastRelayedCalendarReferences)
        appliedCalendarSelection = defaults.data(forKey: Key.appliedCalendarSelection).flatMap {
            try? JSONDecoder().decode(AppliedCalendarSelection.self, from: $0)
        }
        lastSyncAt = defaults.object(forKey: Key.lastSyncAt) as? Date
        lastSeenActivityAt = defaults.object(forKey: Key.lastSeenActivityAt) as? Date
        macUploadsOwnEventsAt = defaults.object(forKey: Key.macUploadsOwnEventsAt) as? Date
        lastNotifiedAt = defaults.object(forKey: Key.lastNotifiedAt) as? Date
        seenPushRecordNames = defaults.stringArray(forKey: Key.seenPushRecordNames) ?? []
        invitationIDsWithLocalEventSeen = Set(defaults.stringArray(forKey: Key.invitationIDsWithLocalEventSeen) ?? [])
        reviewPromptedMoments = Set((defaults.stringArray(forKey: Key.reviewPromptedMoments) ?? []).compactMap(ReviewPromptMoment.init(rawValue:)))
        lastReviewPromptAt = defaults.object(forKey: Key.lastReviewPromptAt) as? Date
        lastOwnEventCalendarID = defaults.string(forKey: Key.lastOwnEventCalendarID)
    }

    var hasSyncedMemberID: Bool {
        currentMemberID != MemberIDPolicy.unsyncedMemberID
    }

    static func storedPartnerShareOwnerID(defaults: UserDefaults = .standard) -> String? {
        MemberIDPolicy.normalized(defaults.string(forKey: Key.partnerShareOwnerID))
    }

    static func storedOutgoingShareParticipantIDs(defaults: UserDefaults = .standard) -> [String] {
        defaults.stringArray(forKey: Key.outgoingShareParticipantIDs) ?? []
    }

    /// A person's pick in Settings, from the `calendars` listed on this device. The automatic
    /// ShareCal selection elsewhere is not an edit, so it never wins over the selection
    /// made on another device.
    func toggleCalendarSelection(_ calendarID: String, isSelected: Bool, calendars: [CalendarDescriptor]) {
        if isSelected {
            selectedCalendarIDs.insert(calendarID)
        } else if selectedCalendarIDs.remove(calendarID) != nil {
            let unchecked = UncheckedCalendar(id: calendarID, calendars: calendars)
            uncheckedCalendars.insert(unchecked)
            // Or Settings would say it is still on on my other device once it is deleted here.
            if let reference = unchecked.reference { relayedCalendarReferences.remove(reference) }
        }
        if let calendar = calendars.first(where: { $0.id == calendarID }),
           let reference = CalendarSelectionRelayPolicy.reference(for: calendar) {
            appliedCalendarSelection?.references.insert(reference)
        }
        markRelayedEdit(\.calendarSelectionUpdatedAt)
    }

    /// Call once a sync has taken their events back.
    func forgetUncheckedCalendars(_ settled: Set<UncheckedCalendar>) {
        if !settled.isEmpty { uncheckedCalendars.subtract(settled) }
    }

    private func markRelayedEdit(_ stamp: ReferenceWritableKeyPath<SettingsStore, Date?>) {
        guard !isAdoptingRelayedSettings else { return }
        self[keyPath: stamp] = OwnSettingsRelayClock.stamp()
    }

    private func saveCalendarReferences(_ references: Set<CalendarReference>, forKey key: String) {
        if let data = try? JSONEncoder().encode(references.sorted()) {
            defaults.set(data, forKey: key)
        }
    }

    private static func calendarReferences(in defaults: UserDefaults, forKey key: String) -> Set<CalendarReference> {
        Set(defaults.data(forKey: key).flatMap { try? JSONDecoder().decode([CalendarReference].self, from: $0) } ?? [])
    }

    // MARK: Settings that follow me to my other devices (pairing-sync-integrity 0013)

    /// Settings edited before edit times existed still travel, as the oldest possible
    /// edit: they win over a device that never set them and lose to any real edit.
    private var effectivePartnerNoteUpdatedAt: Date? {
        guard hasPromptedPartnerNoteForCurrentPairing else { return partnerNoteUpdatedAt }
        return partnerNoteUpdatedAt ?? .distantPast
    }

    private var effectiveCalendarSelectionUpdatedAt: Date? {
        guard !selectedCalendarIDs.isEmpty || !relayedCalendarReferences.isEmpty else { return calendarSelectionUpdatedAt }
        return calendarSelectionUpdatedAt ?? .distantPast
    }

    private var effectiveDefaultVisibilityUpdatedAt: Date? {
        defaultVisibilityUpdatedAt ?? (defaultVisibility == .fullDetails ? nil : .distantPast)
    }

    private var effectiveAppLanguageUpdatedAt: Date? {
        appLanguageUpdatedAt ?? (AppLanguagePreference.hasExplicitChoice(in: defaults) ? .distantPast : nil)
    }

    /// This device's copy of the relayed settings. `calendars` is nil without calendar
    /// access; the selection then travels as last relayed.
    ///
    /// `cloudCalendars` is the selection the cloud holds now. It names the calendars only my
    /// other devices have, and an empty selection is sent only to clear it: without that,
    /// unchecking the last calendar would never reach them, and they would share it again.
    func relayedSettingsSnapshot(
        calendars: [CalendarDescriptor]?,
        cloudCalendars: OwnRelayedSettings.Calendars? = nil
    ) -> OwnRelayedSettings {
        var snapshot = OwnRelayedSettings()
        if hasPromptedPartnerNoteForCurrentPairing,
           let partnerID = MemberIDPolicy.normalized(partnerShareOwnerID),
           let updatedAt = effectivePartnerNoteUpdatedAt {
            snapshot.partnerNote = OwnRelayedSettings.PartnerNote(
                partnerID: partnerID,
                noteName: partnerNoteName,
                avatarOverride: MemberAvatarPolicy.normalized(partnerAvatarOverride),
                updatedAt: updatedAt
            )
        }
        let references = calendars.map {
            CalendarSelectionRelayPolicy.references(
                relayed: cloudCalendars.map { Set($0.references) } ?? relayedCalendarReferences,
                localSelection: selectedCalendarIDs,
                calendars: $0,
                unchecked: uncheckedCalendars
            )
        } ?? relayedCalendarReferences
        let clearsCloudSelection = calendars != nil && cloudCalendars?.references.isEmpty == false
        if !references.isEmpty || clearsCloudSelection, let updatedAt = effectiveCalendarSelectionUpdatedAt {
            snapshot.calendars = OwnRelayedSettings.Calendars(references: references.sorted(), updatedAt: updatedAt)
        }
        if let updatedAt = effectiveDefaultVisibilityUpdatedAt {
            snapshot.defaultVisibility = OwnRelayedSettings.Value(rawValue: defaultVisibility.rawValue, updatedAt: updatedAt)
        }
        if let updatedAt = effectiveAppLanguageUpdatedAt {
            snapshot.language = OwnRelayedSettings.Value(rawValue: appLanguage.rawValue, updatedAt: updatedAt)
        }
        snapshot.lastSeenActivityAt = lastSeenActivityAt
        if let pairingDate, !pairingDateIsRecovered, let partnerID = MemberIDPolicy.normalized(partnerShareOwnerID) {
            snapshot.pairing = OwnRelayedSettings.Pairing(partnerID: partnerID, date: pairingDate, confirmedAt: pairingConfirmedAt)
        }
        snapshot.pairingClearedAt = pairingClearedAt
        snapshot.macUploadsOwnEventsAt = macUploadsOwnEventsAt
        snapshot.ownZone = storedOwnZone
        return snapshot
    }

    /// Checks the calendars that arrived here after my other device checked them. Call it
    /// before `relayedSettingsSnapshot`, which takes a calendar that is here and off for one
    /// a person unchecked. Not an edit, like the automatic ShareCal selection.
    func checkArrivedCalendars(cloudCalendars: OwnRelayedSettings.Calendars?, calendars: [CalendarDescriptor]?) {
        guard let cloudCalendars, let calendars, let appliedCalendarSelection else { return }
        let ids = CalendarSelectionRelayPolicy.arrivedIDs(
            relayed: cloudCalendars,
            applied: appliedCalendarSelection,
            calendars: calendars
        )
        if !ids.isSubset(of: selectedCalendarIDs) { selectedCalendarIDs.formUnion(ids) }
    }

    /// Call once the cloud holds `relayed`. The device that made a selection never adopts
    /// it, so this is how it later tells "unchecked on my other device" from "never relayed".
    func rememberRelayedCalendars(_ relayed: OwnRelayedSettings, calendars: [CalendarDescriptor]?) {
        guard let calendars, let relayedCalendars = relayed.calendars else { return }
        let references = Set(relayedCalendars.references)
        if lastRelayedCalendarReferences != references { lastRelayedCalendarReferences = references }
        noteAppliedCalendars(relayedCalendars, calendars: calendars)
    }

    /// Call when the cloud holds `relayed`, before or after a save of other settings.
    private func noteAppliedCalendars(_ relayed: OwnRelayedSettings.Calendars, calendars: [CalendarDescriptor]) {
        let applied = CalendarSelectionRelayPolicy.applied(
            relayed: relayed,
            previous: appliedCalendarSelection,
            adoptedReferences: relayedCalendarReferences,
            editedAt: calendarSelectionUpdatedAt,
            calendars: calendars
        )
        if appliedCalendarSelection != applied { appliedCalendarSelection = applied }
    }

    /// Takes each part of `relayed` that is newer than this device's own edit. Safe to
    /// call again later in the same sync (after the partner is known); taken parts no
    /// longer compare newer.
    func adoptRelayedSettings(_ relayed: OwnRelayedSettings, calendars: [CalendarDescriptor]?) {
        isAdoptingRelayedSettings = true
        defer { isAdoptingRelayedSettings = false }

        if let note = relayed.partnerNote,
           OwnSettingsRelayAdoptionPolicy.adoptsPartnerNote(note, currentPartnerID: partnerShareOwnerID),
           OwnSettingsRelayAdoptionPolicy.shouldAdopt(relayedAt: note.updatedAt, localAt: effectivePartnerNoteUpdatedAt) {
            if partnerNoteName != note.noteName { partnerNoteName = note.noteName }
            // A newly adopted note can have exactly the same spelling.
            if agendaNoteRelationship != agendaRelationship { agendaNoteRelationship = agendaRelationship }
            let avatar = MemberAvatarPolicy.normalized(note.avatarOverride)
            if partnerAvatarOverride != avatar { partnerAvatarOverride = avatar }
            partnerNoteUpdatedAt = note.updatedAt
            // The note and pairing-safety prompts were answered on that device.
            if !hasPromptedPartnerNoteForCurrentPairing { hasPromptedPartnerNoteForCurrentPairing = true }
            if !hasShownPairingSafetyNoticeForCurrentPairing { hasShownPairingSafetyNoticeForCurrentPairing = true }
        }
        if let relayedCalendars = relayed.calendars,
           let calendars,
           OwnSettingsRelayAdoptionPolicy.shouldAdopt(
               relayedAt: relayedCalendars.updatedAt,
               localAt: effectiveCalendarSelectionUpdatedAt
           ) {
            if let ids = OwnSettingsRelayAdoptionPolicy.calendarSelection(
                relayed: relayedCalendars,
                calendars: calendars,
                localSelection: selectedCalendarIDs,
                previousReferences: relayedCalendarReferences.union(lastRelayedCalendarReferences)
            ),
               ids != selectedCalendarIDs {
                let unchecked = calendars.map(\.id).filter { selectedCalendarIDs.contains($0) && !ids.contains($0) }
                selectedCalendarIDs = ids
                uncheckedCalendars.formUnion(unchecked.map { UncheckedCalendar(id: $0, calendars: calendars) })
            }
            let references = Set(relayedCalendars.references)
            if relayedCalendarReferences != references { relayedCalendarReferences = references }
            uncheckedCalendars = UncheckedCalendarPolicy.remaining(uncheckedCalendars, afterAdopting: references)
            calendarSelectionUpdatedAt = relayedCalendars.updatedAt
            noteAppliedCalendars(relayedCalendars, calendars: calendars)
        }
        if let visibility = relayed.defaultVisibility,
           let value = EventVisibility(rawValue: visibility.rawValue),
           OwnSettingsRelayAdoptionPolicy.shouldAdopt(relayedAt: visibility.updatedAt, localAt: effectiveDefaultVisibilityUpdatedAt) {
            if defaultVisibility != value { defaultVisibility = value }
            defaultVisibilityUpdatedAt = visibility.updatedAt
        }
        if let language = relayed.language,
           let value = AppLanguage(rawValue: language.rawValue),
           OwnSettingsRelayAdoptionPolicy.shouldAdopt(relayedAt: language.updatedAt, localAt: effectiveAppLanguageUpdatedAt) {
            if appLanguage != value { appLanguage = value }
            appLanguageUpdatedAt = language.updatedAt
        }
        if let zone = relayed.ownZone,
           OwnSettingsRelayAdoptionPolicy.adoptsOwnZone(relayed: zone, local: storedOwnZone) {
            storeOwnZone(zone.mode, partnerID: zone.partnerID)
            ownZonePinUpdatedAt = zone.updatedAt
            // An older request to report this device's zone is overruled by that change.
            ownZoneReportState.reportRequested = false
        }
        if let seen = relayed.lastSeenActivityAt, seen > (lastSeenActivityAt ?? .distantPast) {
            lastSeenActivityAt = seen
        }
        if let macUploads = relayed.macUploadsOwnEventsAt, macUploads > (macUploadsOwnEventsAt ?? .distantPast) {
            macUploadsOwnEventsAt = macUploads
        }
        if let cleared = relayed.pairingClearedAt, cleared > (pairingClearedAt ?? .distantPast) {
            pairingClearedAt = cleared
        }
        if let pairing = relayed.pairing,
           PairingDateRelayPolicy.adoptsPairingDate(
               pairing,
               currentPartnerID: partnerShareOwnerID,
               localDate: pairingDate,
               localDateIsRecovered: pairingDateIsRecovered,
               clearedAt: pairingClearedAt
           ) {
            pairingDate = pairing.date
            pairingDateIsRecovered = false
            pairingConfirmedAt = pairing.confirmedAt
        } else if let pairing = relayed.pairing,
                  let confirmedAt = pairing.confirmedAt,
                  confirmedAt > (pairingConfirmedAt ?? .distantPast),
                  MemberIDPolicy.normalized(pairing.partnerID) == MemberIDPolicy.normalized(partnerShareOwnerID),
                  pairing.date == pairingDate {
            pairingConfirmedAt = confirmedAt
        }
    }

    private func saveSelectedCalendarIDs() {
        defaults.set(Array(selectedCalendarIDs).sorted(), forKey: Key.selectedCalendarIDs)
    }

    private func saveOptionalString(_ value: String?, forKey key: String) {
        if let value {
            defaults.set(value, forKey: key)
        } else {
            defaults.removeObject(forKey: key)
        }
    }

    /// Back to not paired: everything this device knew about the partner and both
    /// halves of the pairing. Used when I unpair and when the partner unpairs me.
    func clearPairingState() {
        localPairingChangeCount += 1
        agendaRelationship = UUID()
        clearPartnerDisplay()
        iCloudSharingEnabled = false
        hasStartedPairing = false
        partnerShareOwnerID = nil
        partnerNoteName = ""
        hasPromptedPartnerNoteForCurrentPairing = false
        hasShownPairingSafetyNoticeForCurrentPairing = false
        partnerSyncedDisplayName = nil
        clearPartnerAvatars()
        outgoingShareParticipantIDs = []
        pairingConflict = nil
        sentInviteBackToOwnerID = nil
        shareBackPromptShownForOwnerID = nil
        clearPendingShareAccessRequest()
        clearPairingDate()
    }

    func clearPendingShareAccessRequest() {
        pendingShareAccessRequestURL = nil
        pendingShareAccessRequestZoneOwnerIDs = []
    }

    /// Forgets everything about the partner's avatar; called wherever pairing is torn down.
    func clearPartnerAvatars() {
        partnerSyncedAvatar = nil
        partnerAvatarOverride = nil
    }

    private func saveAvatar(_ avatar: MemberAvatar?, forKey key: String) {
        if let avatar = MemberAvatarPolicy.normalized(avatar), let data = try? JSONEncoder().encode(avatar) {
            defaults.set(data, forKey: key)
        } else {
            defaults.removeObject(forKey: key)
        }
    }

    private static func storedAvatar(defaults: UserDefaults, forKey key: String) -> MemberAvatar? {
        defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(MemberAvatar.self, from: $0) }
    }

    func markPairingDateIfNeeded(at date: Date = .now, calendar: Calendar = .current) {
        guard pairingDate == nil else { return }
        pairingDate = PairingDatePolicy.normalizedPairingDate(date, calendar: calendar)
        pairingDateIsRecovered = false
        pairingConfirmedAt = nil
    }

    /// The pairing date read back from the share root (reinstall, or a new device).
    func setRecoveredPairingDate(_ date: Date) {
        pairingDate = date
        pairingDateIsRecovered = true
        pairingConfirmedAt = nil
    }

    /// Takes the nickname/avatar another device of mine saved, keeping its edit time so
    /// this device doesn't count the copy as a newer local edit.
    func adoptOwnProfile(_ profile: CloudKitMemberProfile) {
        currentDisplayName = profile.displayName
        currentAvatar = MemberAvatarPolicy.normalized(profile.avatar)
        currentProfileUpdatedAt = profile.updatedAt
    }

    func markReviewPrompted(_ moment: ReviewPromptMoment, at date: Date = .now) {
        reviewPromptedMoments.insert(moment)
        lastReviewPromptAt = date
    }

    func clearPairingDate(at date: Date = .now) {
        pairingDate = nil
        pairingDateIsRecovered = false
        pairingConfirmedAt = nil
        pairingClearedAt = OwnSettingsRelayClock.stamp(date)
    }

    private func savePairingConflict() {
        if let pairingConflict, let data = try? JSONEncoder().encode(pairingConflict) {
            defaults.set(data, forKey: Key.pairingConflict)
        } else {
            defaults.removeObject(forKey: Key.pairingConflict)
        }
    }

    private func saveOptionalDate(_ value: Date?, forKey key: String) {
        if let value {
            defaults.set(value, forKey: key)
        } else {
            defaults.removeObject(forKey: key)
        }
    }

    private enum Key {
        static let currentMemberID = "currentMemberID"
        static let calendarDisplay = "calendarDisplay"
        static let ownZoneFollowsDevice = "ownZoneFollowsDevice"
        static let ownZonePin = "ownZonePin"
        static let ownZonePartnerID = "ownZonePartnerID"
        static let ownZonePinUpdatedAt = "ownZonePinUpdatedAt"
        static let lastSeenDeviceZoneIdentifier = "lastSeenDeviceZoneIdentifier"
        static let ownZoneReportRequested = "ownZoneReportRequested"
        static let ownZoneForegroundClaimAt = "ownZoneForegroundClaimAt"
        static let ownReportedZoneIdentifier = "ownReportedZoneIdentifier"
        static let zoneSyncReminderSentAt = "zoneSyncReminderSentAt"
        static let currentDisplayName = "currentDisplayName"
        static let currentICloudEmailAddress = "currentICloudEmailAddress"
        static let partnerNoteName = "partnerNoteName"
        static let partnerShareOwnerID = "partnerShareOwnerID"
        static let partnerSyncedDisplayName = "partnerSyncedDisplayName"
        static let currentAvatar = "currentAvatar"
        static let currentProfileUpdatedAt = "currentProfileUpdatedAt"
        static let partnerSyncedAvatar = "partnerSyncedAvatar"
        static let partnerAvatarOverride = "partnerAvatarOverride"
        static let hasCompletedInitialProfilePrompt = "hasCompletedInitialProfilePrompt"
        static let hasPromptedPartnerNoteForCurrentPairing = "hasPromptedPartnerNoteForCurrentPairing"
        static let hasShownPairingSafetyNoticeForCurrentPairing = "hasShownPairingSafetyNoticeForCurrentPairing"
        static let sentInviteBackToOwnerID = "sentInviteBackToOwnerID"
        static let shareBackPromptShownForOwnerID = "shareBackPromptShownForOwnerID"
        static let hasResolvedExistingICloudDataPrompt = "hasResolvedExistingICloudDataPrompt"
        static let pendingShareAccessRequestURL = "pendingShareAccessRequestURL"
        static let pendingShareAccessRequestZoneOwnerIDs = "pendingShareAccessRequestZoneOwnerIDs"
        static let outgoingShareParticipantIDs = "outgoingShareParticipantIDs"
        static let pairingConflict = "pairingConflict"
        static let iCloudSharingEnabled = "iCloudSharingEnabled"
        static let hasStartedPairing = "hasStartedPairing"
        static let pairingDate = "pairingDate"
        static let selectedCalendarIDs = "selectedCalendarIDs"
        static let uncheckedCalendars = "uncheckedCalendars"
        static let defaultVisibility = "defaultVisibility"
        static let lastSyncAt = "lastSyncAt"
        static let lastSeenActivityAt = "lastSeenActivityAt"
        static let macUploadsOwnEventsAt = "macUploadsOwnEventsAt"
        static let lastNotifiedAt = "lastNotifiedAt"
        static let seenPushRecordNames = "seenPushRecordNames"
        static let reviewPromptedMoments = "reviewPromptedMoments"
        static let invitationIDsWithLocalEventSeen = "invitationIDsWithLocalEventSeen"
        static let lastReviewPromptAt = "lastReviewPromptAt"
        static let lastOwnEventCalendarID = "lastOwnEventCalendarID"
        static let partnerNoteUpdatedAt = "partnerNoteUpdatedAt"
        static let calendarSelectionUpdatedAt = "calendarSelectionUpdatedAt"
        static let defaultVisibilityUpdatedAt = "defaultVisibilityUpdatedAt"
        static let appLanguageUpdatedAt = "appLanguageUpdatedAt"
        static let relayedCalendarReferences = "relayedCalendarReferences"
        static let lastRelayedCalendarReferences = "lastRelayedCalendarReferences"
        static let appliedCalendarSelection = "appliedCalendarSelection"
        static let pairingDateIsRecovered = "pairingDateIsRecovered"
        static let pairingClearedAt = "pairingClearedAt"
        static let pairingConfirmedAt = "pairingConfirmedAt"
    }
}

extension SettingsStore {
    var strings: ShareCalStrings {
        ShareCalStrings(language: appLanguage)
    }

    var partnerDisplayName: String {
        PairingSettingsPolicy.partnerDisplayName(
            partnerNoteName: partnerNoteName,
            partnerSyncedDisplayName: partnerSyncedDisplayName,
            fallback: strings.partnerTitle
        )
    }

    var partnerStatusDisplayName: String {
        PairingSettingsPolicy.partnerStatusDisplayName(
            partnerNoteName: partnerNoteName,
            partnerSyncedDisplayName: partnerSyncedDisplayName,
            fallback: strings.partnerTitle,
            language: appLanguage
        )
    }

    var partnerOwnerIDForLocalData: String {
        partnerShareOwnerID ?? MemberIDPolicy.unknownPartnerID
    }

    var partnerAvatar: MemberAvatar? {
        MemberAvatarPolicy.resolvedPartnerAvatar(override: partnerAvatarOverride, synced: partnerSyncedAvatar)
    }
}
