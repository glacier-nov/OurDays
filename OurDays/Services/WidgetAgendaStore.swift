import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// The caller supplies a dedicated directory, never the app database directory.
/// No fallback to the app's private defaults or to another account's last value.
struct WidgetAgendaStore {
    typealias Feed = WidgetAgendaFeed
    typealias Agenda = WidgetAgendaPolicy

    let directory: URL
    private var gateURL: URL { directory.appendingPathComponent("agenda-gate.json") }
    private var payloadURL: URL { directory.appendingPathComponent("agenda.json") }

    struct Display: Codable {
        let language: AppLanguage
        let zoneID: String?
        let city: String?

        init(language: AppLanguage, zones: CalendarDisplayZones?) {
            self.language = language
            zoneID = zones?.partner.identifier
            city = zones?.partnerCity
        }
    }

    private struct Gate: Codable, Equatable {
        let version: Int
        let publication: UUID
        let access: Feed.Access
        let ticket: Feed.Ticket?
        let reason: Agenda.Unavailable?
        // Scheduling hint only. Older gates omit it. The payload remains
        // mandatory for every display and is checked against its own expiry.
        let retryUntil: Date?

        func retryDate(after now: Date) -> Date? {
            guard access.blocked == nil, reason == nil, ticket != nil,
                  let retryUntil, retryUntil > now else { return nil }
            let remaining = retryUntil.timeIntervalSince(now)
            let delay = min(900, max(60, remaining / 2))
            return delay < remaining ? now.addingTimeInterval(delay) : nil
        }
    }

    private struct Payload: Codable {
        let publication: UUID
        let display: Display
        let record: Feed.Record
    }

    struct Plan {
        let publication: UUID?
        let language: AppLanguage
        let timeline: WidgetAgendaTimeline

        var frames: [Frame] {
            timeline.entries.map { entry in
                if case .unavailable(let reason) = entry.state {
                    return Frame(date: entry.date, publication: nil, reason: reason)
                }
                return Frame(date: entry.date, publication: publication, reason: nil)
            }
        }

        static func neutral(at date: Date, language: AppLanguage, reason: Agenda.Unavailable = .waiting,
                            reloadAfter: Date? = nil) -> Plan {
            Plan(publication: nil, language: language, timeline: .init(
                entries: [.init(date: date, state: .unavailable(reason), header: nil)], reloadAfter: reloadAfter
            ))
        }
    }

    private func gate() -> Gate? {
        guard let data = try? Data(contentsOf: gateURL),
              let value = try? JSONDecoder().decode(Gate.self, from: data), value.version == 1
        else { return nil }
        return value
    }

    /// Read the registration on both sides of the file read. Never mix two
    /// publications, even when only the city or disclosure level changed.
    func read(at now: Date, viewer: TimeZone, fallback: AppLanguage, limit: Int = 64) -> Plan {
        func hidden(_ reason: Agenda.Unavailable = .waiting) -> Plan {
            .neutral(at: now, language: fallback, reason: reason)
        }
        func interruptedRead() -> Plan {
            .neutral(at: now, language: fallback, reloadAfter: gate()?.retryDate(after: now))
        }
        guard let first = gate() else { return hidden() }
        if let reason = first.access.blocked ?? first.reason { return hidden(reason) }
        guard let ticket = first.ticket, let data = try? Data(contentsOf: payloadURL),
              let payload = try? JSONDecoder().decode(Payload.self, from: data),
              payload.publication == first.publication else { return interruptedRead() }
        let zone = payload.display.zoneID.flatMap { TimeZone(identifier: $0) }
        guard (payload.display.zoneID == nil && payload.display.city == nil)
                || (zone != nil && payload.display.city?.isEmpty == false) else { return hidden() }
        let input = payload.record.input(ticket: ticket, access: first.access, at: now)
        if case .unavailable(let reason) = input { return hidden(reason) }
        let timeline = WidgetAgendaTimeline.plan(
            for: input, at: now, viewerZone: viewer, activePartnerZone: zone,
            partnerCity: payload.display.city, limit: limit, publication: first.publication
        )
        guard gate() == first else { return interruptedRead() }
        return Plan(publication: first.publication, language: payload.display.language, timeline: timeline)
    }

    /// WidgetKit can retain entries long after revocation. A frame is only a
    /// schedule and an opaque publication key. It never contains display data.
    struct Frame {
        let date: Date
        let publication: UUID?
        let reason: Agenda.Unavailable?
        // An optional display cutoff can only shorten the source lease.
        var concealAt: Date? = nil

        static func placeholder(at date: Date) -> Frame {
            Frame(date: date, publication: nil, reason: .waiting)
        }

        func resolve(in store: WidgetAgendaStore?, renderedAt instant: Date, viewer: TimeZone,
                     fallback: AppLanguage) -> (entry: WidgetAgendaTimeline.Entry, language: AppLanguage) {
            let effective = max(date, instant)
            func hidden(_ status: Agenda.Unavailable) -> (WidgetAgendaTimeline.Entry, AppLanguage) {
                (.init(date: effective, state: .unavailable(status), header: nil), fallback)
            }
            if let reason { return hidden(reason) }
            if let concealAt, effective >= concealAt { return hidden(.waiting) }
            guard let store, let publication else { return hidden(.waiting) }
            // A future entry can be rendered early. Check authority now as well
            // as at the scheduled instant, including clock rollback.
            if date > instant, store.read(at: instant, viewer: viewer, fallback: fallback, limit: 1).publication != publication {
                return hidden(.waiting)
            }
            let fresh = store.read(at: effective, viewer: viewer, fallback: fallback, limit: 1)
            guard fresh.publication == publication, let entry = fresh.timeline.entries.first
            else { return hidden(.waiting) }
            return (entry, fresh.language)
        }
    }


    /// One host owns the writer lease. On a cold start, reacquire authority and
    /// reset before importing. The extension never constructs a publisher.
    final class Publisher {
        enum Failure: Error { case writerUnavailable, invalidated }
        enum Update {
            case offline, noSource, incomplete
            /// Strictly increasing source order within the current authorization.
            /// Request order and wall clock alone cannot order a cancellation.
            case verified(Agenda.Snapshot, verifiedAt: Date, revision: UInt64)
        }

        private let store: WidgetAgendaStore
        private let lease: Int32
        private let reload: () -> Void
        private let lock = NSLock()
        private let feed = Feed()
        private var access = Feed.Access.unpaired
        private var pending: Feed.Ticket?
        private var revision: UInt64?
        private var display: Display?
        private var enabled = false

        init(store: WidgetAgendaStore, reload: @escaping () -> Void) throws {
            self.store = store
            self.reload = reload
            let path = store.directory.appendingPathComponent("agenda.lock").path
            let fd = open(path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
            guard fd >= 0 else { throw Failure.writerUnavailable }
            guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
                close(fd)
                throw Failure.writerUnavailable
            }
            lease = fd
            try reset(to: .restricted, display: nil)
        }

        deinit { close(lease) }

        var requiresReset: Bool { lock.withLock { !enabled } }

        /// Also required when the account, partner or selected calendars change
        /// at the same disclosure level. No implicit republishing after reset.
        func reset(to level: Feed.Access, display: Display?, reason: Agenda.Unavailable = .waiting) throws {
            defer { reload() }
            try lock.withLock {
                enabled = false
                pending = nil
                revision = nil
                access = level
                self.display = level.blocked == nil ? display : nil
                feed.reset(to: level)
                try replace(reason: level.blocked ?? reason)
                enabled = true
            }
        }

        func begin() -> Feed.Ticket? {
            lock.withLock {
                guard enabled, display != nil else { return nil }
                pending = feed.begin()
                return pending
            }
        }

        @discardableResult
        func finish(_ ticket: Feed.Ticket, with update: Update, at now: Date, viewer: TimeZone = .current) throws -> Bool {
            var changed = false
            defer { if changed { reload() } }
            return try lock.withLock {
                guard enabled, let display, ticket == pending else { return false }
                pending = nil
                let result: Feed.Import
                switch update {
                case .offline: result = .offline
                case .noSource: result = .noSource
                case .incomplete: result = .incomplete
                case .verified(let snapshot, let verifiedAt, let next):
                    guard revision.map({ next > $0 }) ?? true else { return false }
                    revision = next
                    result = .verified(snapshot, verifiedAt: verifiedAt)
                }
                let accepted = feed.finish(ticket, with: result, at: now)
                if case .offline = update { return false }
                changed = true
                if accepted, let record = feed.publishedRecord() {
                    let zone = display.zoneID.flatMap { TimeZone(identifier: $0) } ?? viewer
                    try replace(value: (record.forDisplay(at: now, zone: zone), display))
                    return true
                }
                // A conflicting revision and clock must not leave a stale title.
                let input = feed.input(at: now)
                if case .unavailable(let reason) = input {
                    try replace(reason: reason)
                } else {
                    feed.reset(to: access)
                    try replace(reason: .waiting)
                }
                return false
            }
        }

        /// Changing presentation must neither renew the original expiry nor
        /// bring a discarded or externally damaged publication back to life.
        func redisplay(_ display: Display, at now: Date, viewer: TimeZone, partnerName: String? = nil) throws {
            defer { reload() }
            try lock.withLock {
                guard enabled else { throw Failure.invalidated }
                guard access.blocked == nil else { return }
                self.display = display
                let plan = store.read(at: now, viewer: viewer, fallback: display.language, limit: 1)
                guard plan.publication != nil, case .authorized = feed.input(at: now),
                      let record = feed.publishedRecord() else {
                    try replace(reason: .waiting)
                    return
                }
                let zone = display.zoneID.flatMap { TimeZone(identifier: $0) } ?? viewer
                try replace(value: (record.forDisplay(at: now, zone: zone, name: partnerName), display))
            }
        }

        private func replace(value: (Feed.Record, Display)? = nil, reason: Agenda.Unavailable? = nil) throws {
            let encoder = JSONEncoder()
            let id = UUID()
            let gate = Gate(version: 1, publication: id, access: access, ticket: value?.0.ticket, reason: reason,
                            retryUntil: value.map { min($0.0.validUntil, $0.0.until) })
            do {
                // Revoke before removing or replacing bytes. A crash between
                // writes leaves either a closed gate or nonmatching identifiers.
                try encoder.encode(gate).write(to: store.gateURL, options: .atomic)
                if let (record, display) = value {
                    let payload = Payload(publication: id, display: display, record: record)
                    try encoder.encode(payload).write(to: store.payloadURL, options: .atomic)
                } else {
                    try removeIfPresent(store.payloadURL)
                }
            } catch {
                enabled = false
                pending = nil
                feed.reset(to: .restricted)
                try? removeIfPresent(store.gateURL)
                try? removeIfPresent(store.payloadURL)
                throw error
            }
        }

        private func removeIfPresent(_ url: URL) throws {
            if unlink(url.path) != 0, errno != ENOENT {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
        }
    }
}
