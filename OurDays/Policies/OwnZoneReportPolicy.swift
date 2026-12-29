import Foundation

/// How judging and saving my own zone ended (`CloudKitCoupleSpaceService.saveMemberProfileForSync`).
enum OwnZoneReportOutcome: Equatable {
    /// The cloud now holds `cloudAfter`, written just now or already there.
    case settled(cloudAfter: ZoneReport?, decision: OwnZoneReportPolicy.Decision)
    /// Not judged safely, or not saved; the next sync starts over from the same state.
    case deferred
    /// The caller doesn't report a zone.
    case notEvaluated
}

/// Whether this device writes the zone my partner sees (calendar-ux-fixes decision 0008).
/// All my devices share one MemberProfile record and every save pushes the partner, so
/// each rule that writes also removes its own cause: the number of writes is bounded
/// whatever the devices are.
enum OwnZoneReportPolicy {
    /// How often an unchanged zone is confirmed.
    static let heartbeatInterval: TimeInterval = 24 * 60 * 60
    /// How often one phone may claim the zone just by being used.
    static let foregroundClaimInterval: TimeInterval = 24 * 60 * 60

    /// What my partner gets to see. Nothing is reported until I ask for it.
    enum Mode: Equatable {
        /// My partner sees that I turned it off, next to the last zone I shared.
        case off
        case following
        /// The zone I fixed for my partner.
        case pinned(String)

        /// Following wins over a fixed zone left next to it.
        init(followsDevice: Bool, pinnedIdentifier: String?) {
            self = followsDevice ? .following : pinnedIdentifier.map(Mode.pinned) ?? .off
        }

        var followsDevice: Bool { self == .following }
        var pinnedIdentifier: String? {
            if case .pinned(let identifier) = self { identifier } else { nil }
        }
    }

    /// Taken before the save starts; the save awaits the network, and settling must use
    /// what was judged rather than what is true by then.
    struct Input: Equatable {
        let device: String
        /// Nil when nothing I set applies to whoever can read my zone now (`effectiveMode`).
        let mode: Mode?
        /// This sync read my OwnSettings, so a change made on another device is known here.
        let relayConfirmed: Bool
        /// The device zone when this device last settled; nil on a new install.
        let lastSeenDevice: String?
        /// Following was turned on here and hasn't been reported yet.
        let explicit: Bool
        /// An iPhone in use says where I am. A Mac left open at home doesn't.
        let isPhoneInForeground: Bool
        let lastForegroundClaimAt: Date?
        let now: Date
    }

    enum WriteReason: Equatable {
        case pinned, firstReport, resumedFollowing, deviceMoved, foregroundClaim, takeover
    }

    enum Decision: Equatable {
        case write(String, WriteReason)
        /// Same zone, new confirmation time.
        case refresh
        /// Same zone, marked as no longer shared.
        case stop
        /// No zone at all: what is there was meant for someone else.
        case clear
        case keep
        case deferred
    }

    /// The one person who can read my zone: the partner, once they are the only accepted
    /// participant of my share. Nil before the pairing is mutual, while anyone else is on
    /// the share, and when CloudKit doesn't say who the participant is.
    static func reader(partnerID: String?, acceptedParticipantIDs: [String]) -> String? {
        guard let partnerID = MemberIDPolicy.normalized(partnerID),
              Set(MemberIDPolicy.normalizedList(acceptedParticipantIDs)) == [partnerID] else { return nil }
        return partnerID
    }

    /// My setting is meant for one person. For anyone else, or nobody, there is none.
    static func effectiveMode(stored: Mode, grantedTo: String?, reader: String?) -> Mode? {
        guard let reader, reader == grantedTo else { return nil }
        return stored
    }

    /// Every mode writes only when this sync read my OwnSettings. Otherwise I may have
    /// changed the mode on another device: the two would keep undoing each other, or a
    /// trip I no longer share would be given away.
    static func decide(_ input: Input, cloud: ZoneReport?) -> Decision {
        guard let mode = input.mode else {
            // Judged on every sync, so a zone that slipped back in goes away again.
            guard cloud != nil else { return .keep }
            return input.relayConfirmed ? .clear : .deferred
        }
        switch mode {
        case .off:
            guard let cloud, !cloud.isStopped else { return .keep }
            return input.relayConfirmed ? .stop : .deferred
        case .pinned(let pinned):
            guard input.relayConfirmed else { return .deferred }
            guard let cloud, cloud.identifier == pinned else { return .write(pinned, .pinned) }
            return confirm(cloud, now: input.now)
        case .following:
            break
        }
        guard input.relayConfirmed else { return .deferred }
        guard let cloud else { return .write(input.device, .firstReport) }
        if cloud.identifier == input.device { return confirm(cloud, now: input.now) }

        if input.explicit { return .write(input.device, .resumedFollowing) }
        if let lastSeen = input.lastSeenDevice, lastSeen != input.device {
            return .write(input.device, .deviceMoved)
        }
        if input.isPhoneInForeground, mayClaim(input) { return .write(input.device, .foregroundClaim) }
        // The device that reported it is gone; whichever is alive takes over.
        if cloud.isStopped || input.now.timeIntervalSince(cloud.reportedAt) >= ZoneReport.staleAfter {
            return .write(input.device, .takeover)
        }
        return .keep
    }

    /// `abs`: a time far ahead came from a wrong clock and is repaired the same way.
    private static func confirm(_ cloud: ZoneReport, now: Date) -> Decision {
        if cloud.isStopped { return .refresh }
        return abs(now.timeIntervalSince(cloud.reportedAt)) >= heartbeatInterval ? .refresh : .keep
    }

    private static func mayClaim(_ input: Input) -> Bool {
        guard let last = input.lastForegroundClaimAt else { return true }
        return abs(input.now.timeIntervalSince(last)) >= foregroundClaimInterval
    }

    /// What to write for a decision; nil when nothing is.
    static func report(for decision: Decision, cloud: ZoneReport?, now: Date) -> ZoneReport? {
        switch decision {
        case .write(let identifier, _): ZoneReport(identifier: identifier, reportedAt: now)
        case .refresh: cloud.map { ZoneReport(identifier: $0.identifier, reportedAt: now) }
        case .stop: cloud.map { .stopped($0.identifier) }
        case .clear, .keep, .deferred: nil
        }
    }

    /// The part of the rules this device remembers between syncs.
    struct LocalState: Equatable {
        var lastSeenDevice: String?
        var reportRequested: Bool
        var foregroundClaimAt: Date?
        /// What my partner sees now, as far as this device knows.
        var reportedIdentifier: String?

        static let initial = LocalState(
            lastSeenDevice: nil, reportRequested: false, foregroundClaimAt: nil, reportedIdentifier: nil
        )
    }

    /// `inputsStillCurrent` is false when I changed the mode while the save was running.
    /// That change asked for another sync, which must find its request untouched.
    static func settle(
        local: LocalState,
        input: Input,
        outcome: OwnZoneReportOutcome,
        inputsStillCurrent: Bool
    ) -> LocalState {
        guard case .settled(let cloudAfter, let decision) = outcome else { return local }
        var state = local
        state.reportedIdentifier = cloudAfter?.identifier
        guard inputsStillCurrent else { return state }
        state.lastSeenDevice = input.device
        state.reportRequested = false
        if case .write(_, .foregroundClaim) = decision { state.foregroundClaimAt = input.now }
        return state
    }
}

/// What my own part of the dual time zone settings shows besides the city name.
enum OwnZoneSection: Equatable {
    /// Nobody to share a zone with yet: only this device's zone, and nothing about syncing.
    case unpaired
    /// Pairing has begun, but the partner isn't yet the one person who can read my zone.
    case awaitingMutualSharing
    case following
    /// The zone I fixed; my partner can't tell it from following.
    case pinned(String)
    /// My partner sees that I turned it off, next to the last zone I shared.
    case stopped(last: String)
    case notShared

    init(pairingStarted: Bool, hasReader: Bool, mode: OwnZoneReportPolicy.Mode?, reportedIdentifier: String?) {
        guard hasReader else { self = pairingStarted ? .awaitingMutualSharing : .unpaired; return }
        switch mode {
        case nil: self = .notShared
        case .following: self = .following
        case .pinned(let identifier): self = .pinned(identifier)
        case .off: self = reportedIdentifier.map(OwnZoneSection.stopped(last:)) ?? .notShared
        }
    }

    /// Whether the switch to follow this device is here.
    var offersSync: Bool {
        switch self {
        case .unpaired, .awaitingMutualSharing: false
        case .following, .pinned, .stopped, .notShared: true
        }
    }

    /// A fixed zone leaves the switch off, so it needs its own way to stop sharing.
    var offersTurnOff: Bool {
        if case .pinned = self { true } else { false }
    }

    /// Whether I can fix a zone by hand here.
    var offersFixedZone: Bool {
        switch self {
        case .unpaired, .awaitingMutualSharing, .following: false
        case .pinned, .stopped, .notShared: true
        }
    }

    /// The zone the picker marks as chosen. The last zone of a stopped report isn't fixed.
    var fixedIdentifier: String? {
        if case .pinned(let identifier) = self { identifier } else { nil }
    }

    /// The zone my partner sees when it isn't this device's.
    var shownIdentifier: String? {
        switch self {
        case .pinned(let identifier), .stopped(let identifier): identifier
        case .unpaired, .awaitingMutualSharing, .following, .notShared: nil
        }
    }
}
