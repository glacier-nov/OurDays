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

    struct Display: Codable, Equatable {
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
        /// Opaque host binding. No CloudKit or calendar identifiers.
        let identity: String?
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
              let value = try? JSONDecoder().decode(Gate.self, from: data), value.version == 2
        else { return nil }
        return value
    }

    private func payload(for gate: Gate) -> Payload? {
        guard gate.access.blocked == nil, gate.reason == nil, gate.identity?.isEmpty == false,
              let ticket = gate.ticket, let data = try? Data(contentsOf: payloadURL),
              let payload = try? JSONDecoder().decode(Payload.self, from: data),
              payload.publication == gate.publication, payload.record.ticket == ticket else { return nil }
        return payload
    }

    /// Read the registration on both sides of the file read. Never mix two
    /// publications, even when only the city or disclosure level changed.
    func read(at now: Date, viewer: TimeZone, fallback: AppLanguage, limit: Int = 96) -> Plan {
        func hidden(_ reason: Agenda.Unavailable = .waiting) -> Plan {
            .neutral(at: now, language: fallback, reason: reason)
        }
        func interruptedRead() -> Plan {
            .neutral(at: now, language: fallback, reloadAfter: now.addingTimeInterval(900))
        }
        guard let first = gate() else {
            return FileManager.default.fileExists(atPath: gateURL.path) ? interruptedRead() : hidden()
        }
        if let reason = first.access.blocked ?? first.reason { return hidden(reason) }
        guard let payload = payload(for: first), let ticket = first.ticket else { return interruptedRead() }
        let zone = payload.display.zoneID.flatMap { TimeZone(identifier: $0) }
        guard (payload.display.zoneID == nil && payload.display.city == nil)
                || (zone != nil && payload.display.city?.isEmpty == false) else { return hidden() }
        let input = payload.record.input(ticket: ticket, access: first.access)
        if case .unavailable(let reason) = input { return hidden(reason) }
        let timeline = WidgetAgendaTimeline.plan(
            for: input, at: now, viewerZone: viewer, activePartnerZone: zone,
            partnerCity: payload.display.city, limit: limit, publication: first.publication
        )
        guard gate() == first else { return interruptedRead() }
        if case .unavailable(let reason) = timeline.entries.first?.state { return hidden(reason) }
        return Plan(publication: first.publication, language: payload.display.language, timeline: timeline)
    }

    /// WidgetKit can retain entries long after revocation. A frame is only a
    /// schedule and an opaque publication key. It never contains display data.
    struct Frame {
        let date: Date
        let publication: UUID?
        let reason: Agenda.Unavailable?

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
            guard let store, let publication else { return hidden(.waiting) }
            // Re-select from the current authorization, even when an old
            // tick is rendered late. A pre-render uses its scheduled instant.
            let fresh = store.read(at: effective, viewer: viewer, fallback: fallback, limit: 1)
            guard fresh.publication == publication, let entry = fresh.timeline.entries.first
            else { return hidden(.waiting) }
            return (entry, fresh.language)
        }
    }

    /// The extension only reads. Writers take a short, nonblocking lock per
    /// transaction. A new host claims the writer slot without altering any
    /// current publication. A suspended predecessor cannot write on return.
    final class Publisher {
        enum Failure: Error { case writerUnavailable, invalidated }
        typealias Update = Feed.Import

        private let store: WidgetAgendaStore
        private let reload: () -> Void
        private let lock = NSLock()
        private let feed = Feed()
        private let owner = Data(UUID().uuidString.utf8)
        private var ownerURL: URL { store.directory.appendingPathComponent("agenda-writer") }
        private var identity: String?
        private var display: Display?
        private var name: String?
        private var enabled = false

        init(store: WidgetAgendaStore, reload: @escaping () -> Void) throws {
            self.store = store
            self.reload = reload
            try withWriterLock(claim: true) {
                try write(owner, to: ownerURL)
            }
        }

        var requiresReset: Bool { lock.withLock { !enabled } }

        /// The caller supplies a stable, opaque binding for the local account,
        /// partner and relationship. A cold launch alone changes none of them.
        func bind(identity: String, access: Feed.Access, display: Display) throws {
            guard !identity.isEmpty, access.blocked == nil else {
                try reset(to: access.blocked == nil ? .restricted : access, display: nil)
                return
            }
            var changed = false
            defer { if changed { reload() } }
            try lock.withLock {
                try withWriterLock {
                    self.identity = identity
                    self.display = display
                    name = nil
                    feed.reset(to: access)
                    if let gate = store.gate(), gate.identity == identity, gate.access == access,
                       let payload = store.payload(for: gate), let ticket = gate.ticket,
                       case .authorized = payload.record.input(ticket: ticket, access: access) {
                        enabled = true
                        return
                    }
                    changed = true
                    try replace(reason: .waiting)
                    enabled = true
                }
            }
        }

        /// Explicit loss of authority always invalidates pending callbacks.
        func reset(to level: Feed.Access, display: Display?, reason: Agenda.Unavailable = .waiting) throws {
            defer { reload() }
            try lock.withLock {
                invalidate()
                try withWriterLock {
                    feed.reset(to: level)
                    self.display = level.blocked == nil ? display : nil
                    // Without a host binding, never adopt this publication on restart.
                    if self.display != nil { identity = UUID().uuidString }
                    try replace(reason: level.blocked ?? reason)
                    enabled = true
                }
            }
        }

        func begin() -> Feed.Ticket? {
            lock.withLock {
                guard enabled, display != nil, identity != nil else { return nil }
                return feed.begin()
            }
        }

        @discardableResult
        func finish(_ ticket: Feed.Ticket, with update: Update, at now: Date, viewer: TimeZone = .current) throws -> Bool {
            var changed = false
            defer { if changed { reload() } }
            return try lock.withLock {
                guard enabled, let display, ticket == feed.pending else { return false }
                let accepted = feed.finish(ticket, with: update)
                if case .offline = update { return false }
                changed = true
                return try withWriterLock {
                    guard accepted, let record = feed.published else {
                        try replace(reason: .waiting)
                        return false
                    }
                    let zone = display.zoneID.flatMap { TimeZone(identifier: $0) } ?? viewer
                    try replace(value: (record.forDisplay(at: now, zone: zone, name: name), display))
                    return true
                }
            }
        }

        /// A rename or zone change reuses only a still-authorized file. Do not
        /// resurrect an older payload if a withdrawal or interruption won.
        func redisplay(_ display: Display, at now: Date, viewer: TimeZone, partnerName: String? = nil) throws {
            var changed = false
            defer { if changed { reload() } }
            try lock.withLock {
                guard enabled else { throw Failure.invalidated }
                guard let identity, feed.access.blocked == nil else { return }
                self.display = display
                if let partnerName { name = partnerName }
                try withWriterLock {
                    guard let gate = store.gate(), gate.identity == identity, gate.access == feed.access,
                          let payload = store.payload(for: gate), let ticket = gate.ticket,
                          case .authorized = payload.record.input(ticket: ticket, access: feed.access)
                    else { return }
                    let record = feed.published.flatMap { $0.ticket == ticket ? $0 : nil } ?? payload.record
                    let zone = display.zoneID.flatMap { TimeZone(identifier: $0) } ?? viewer
                    let refreshed = record.forDisplay(at: now, zone: zone, name: name)
                    changed = true
                    // Keep existing frames resolvable when starting up with
                    // identical content or following the device's local zone.
                    guard payload.display != display || payload.record.partnerName != refreshed.partnerName ||
                            payload.record.items != refreshed.items else { return }
                    try replace(value: (refreshed, display))
                }
            }
        }

        private func invalidate() {
            enabled = false
            display = nil
            identity = nil
            name = nil
            feed.reset(to: .restricted)
        }

        private func withWriterLock<T>(claim: Bool = false, _ body: () throws -> T) throws -> T {
            do {
                let path = store.directory.appendingPathComponent("agenda.lock").path
                let fd = open(path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
                guard fd >= 0 else { throw Failure.writerUnavailable }
                defer { close(fd) }
                guard flock(fd, LOCK_EX | LOCK_NB) == 0 else { throw Failure.writerUnavailable }
                guard claim || (try? Data(contentsOf: ownerURL)) == owner else { throw Failure.invalidated }
                return try body()
            } catch {
                invalidate()
                throw error
            }
        }

        private func write(_ data: Data, to url: URL) throws {
            #if os(iOS)
            try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            #else
            try data.write(to: url, options: .atomic)
            #endif
        }

        private func replace(value: (Feed.Record, Display)? = nil, reason: Agenda.Unavailable? = nil) throws {
            let encoder = JSONEncoder()
            let id = UUID()
            let gate = Gate(version: 2, publication: id, access: feed.access, ticket: value?.0.ticket,
                            reason: reason, identity: identity)
            do {
                // A crash between writes leaves a closed or nonmatching gate.
                try write(encoder.encode(gate), to: store.gateURL)
                if let (record, display) = value {
                    let payload = Payload(publication: id, display: display, record: record)
                    try write(encoder.encode(payload), to: store.payloadURL)
                } else {
                    try removeIfPresent(store.payloadURL)
                }
            } catch {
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
