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

    /// Taken before the save starts; the save awaits the network, and settling must use
    /// what was judged rather than what is true by then.
    struct Input: Equatable {
        let device: String
        /// The zone I fixed for my partner; nil while following the device.
        let pinned: String?
        /// This sync read my OwnSettings, so a pin made on another device is known here.
        let relayConfirmed: Bool
        /// The device zone when this device last settled; nil on a new install.
        let lastSeenDevice: String?
        /// Following was turned back on here and hasn't been reported yet.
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
        case keep
        case deferred
    }

    static func decide(_ input: Input, cloud: ZoneReport?) -> Decision {
        if let pinned = input.pinned {
            guard let cloud, cloud.identifier == pinned else { return .write(pinned, .pinned) }
            return confirm(cloud, now: input.now)
        }
        // Following, but maybe pinned on another device: reporting could give a trip away.
        guard input.relayConfirmed else { return .deferred }
        guard let cloud else { return .write(input.device, .firstReport) }
        if cloud.identifier == input.device { return confirm(cloud, now: input.now) }

        if input.explicit { return .write(input.device, .resumedFollowing) }
        if let lastSeen = input.lastSeenDevice, lastSeen != input.device {
            return .write(input.device, .deviceMoved)
        }
        if input.isPhoneInForeground, mayClaim(input) { return .write(input.device, .foregroundClaim) }
        // The device that reported it is gone; whichever is alive takes over.
        if input.now.timeIntervalSince(cloud.reportedAt) >= ZoneReport.staleAfter {
            return .write(input.device, .takeover)
        }
        return .keep
    }

    /// `abs`: a time far ahead came from a wrong clock and is repaired the same way.
    private static func confirm(_ cloud: ZoneReport, now: Date) -> Decision {
        abs(now.timeIntervalSince(cloud.reportedAt)) >= heartbeatInterval ? .refresh : .keep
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
        case .keep, .deferred: nil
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

    /// `inputsStillCurrent` is false when I changed the pin while the save was running.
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
