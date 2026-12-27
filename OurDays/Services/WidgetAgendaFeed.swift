import Foundation

/// In-memory publication boundary. A single owner serializes access changes,
/// imports and reads. No EventKit objects, CloudKit IDs or app database access.
final class WidgetAgendaFeed {
    typealias Agenda = WidgetAgendaPolicy

    enum Access: String, Codable {
        case unpaired, restricted, busyOnly, titles

        var blocked: Agenda.Unavailable? {
            switch self {
            case .unpaired: return .unpaired
            case .restricted: return .restricted
            case .busyOnly, .titles: return nil
            }
        }
    }

    struct Ticket: Codable, Equatable {
        fileprivate let generation: UUID
        fileprivate let request: UUID
    }

    enum Import {
        /// No new evidence about the authorized source. Retain the original expiry.
        case offline
        /// Never treat a missing source, failed record or bare delta as an empty import.
        case noSource, incomplete
        /// All permitted sources succeeded over one continuous, possibly short interval.
        /// The caller verifies pair membership, selection and invitations before projecting the agenda.
        case verified(Agenda.Snapshot, verifiedAt: Date)
    }

    private let lock = NSLock()
    private var access = Access.unpaired
    private var generation = UUID()
    private var pending: Ticket?
    private var published: (ticket: Ticket, data: Data)?
    private var unavailable = Agenda.Unavailable.unpaired
    private var latestVerification: Date?

    /// Call even when re-pairing with the same person or changing the selected
    /// calendars without changing the overall disclosure level.
    func reset(to newAccess: Access) {
        lock.withLock {
            generation = UUID()
            access = newAccess
            pending = nil
            published = nil
            latestVerification = nil
            unavailable = newAccess.blocked ?? .waiting
        }
    }

    func begin() -> Ticket? {
        lock.withLock {
            guard access.blocked == nil else { return nil }
            let ticket = Ticket(generation: generation, request: UUID())
            pending = ticket
            return ticket
        }
    }

    /// Only a complete replacement by the newest request can become readable.
    @discardableResult
    func finish(_ ticket: Ticket, with result: Import, at now: Date) -> Bool {
        lock.withLock {
            guard ticket.generation == generation, ticket == pending, access.blocked == nil else { return false }
            pending = nil
            switch result {
            case .offline: return false
            case .noSource:
                published = nil
                unavailable = .waiting
                return false
            case .incomplete:
                published = nil
                unavailable = .missingCoverage
                return false
            case .verified(let snapshot, let verifiedAt):
                // A newer request may still have received an older source.
                // Never roll back or evict the newer, already verified result.
                if let latestVerification, verifiedAt < latestVerification { return false }
                guard let data = Record.encode(snapshot, verifiedAt: verifiedAt, ticket: ticket, access: access),
                      case .authorized = Record.read(data, ticket: ticket, access: access, at: now)
                else {
                    published = nil
                    unavailable = now >= snapshot.validUntil ? .expired : .missingCoverage
                    return false
                }
                latestVerification = verifiedAt
                published = (ticket, data)
                return true
            }
        }
    }

    /// Resolve the display zone separately when calling WidgetAgendaPolicy.state.
    /// Changing the local setting is not evidence of another successful import.
    func input(at now: Date) -> Agenda.Input {
        lock.withLock {
            guard let published else { return .unavailable(unavailable) }
            let input = Record.read(published.data, ticket: published.ticket, access: access, at: now)
            if case .unavailable(let reason) = input {
                self.published = nil
                unavailable = reason
            }
            return input
        }
    }

    /// The host exports the already filtered value, never its original input.
    func publishedRecord() -> Record? {
        lock.withLock {
            guard let published else { return nil }
            return try? JSONDecoder().decode(Record.self, from: published.data)
        }
    }

    /// Explicit allowlist. Store bounds separately so corrupt ranges can be
    /// rejected before constructing a Swift Range. Keep the actual event ends.
    struct Record: Codable {
        let version: Int
        let ticket: Ticket
        let verifiedAt: Date
        let validUntil: Date
        let from: Date
        let until: Date
        let partnerName: String
        let items: [Agenda.Item]

        /// Keep the zone-independent candidate in the app only. A display
        /// change can republish it from the same verified, redacted record.
        func forDisplay(at now: Date, zone: TimeZone, name: String? = nil) -> Self {
            let today = ZonedDayTimeline.days(startingWith: now, count: 1, in: zone)
            var visible = items.filter { $0.end > now }
            if let today, !visible.contains(where: { $0.start <= now }),
               let last = items.filter({ today.lowerBound <= $0.end && $0.end <= now })
                .max(by: Agenda.endsFirst) {
                visible.append(last)
            }
            return .init(version: version, ticket: ticket, verifiedAt: verifiedAt, validUntil: validUntil,
                         from: from, until: until, partnerName: name ?? partnerName, items: visible)
        }

        static func encode(
            _ source: Agenda.Snapshot, verifiedAt: Date, ticket: Ticket, access: Access
        ) -> Data? {
            guard access.blocked == nil else { return nil }
            var items: [Agenda.Item] = []
            for item in source.items {
                guard item.start < item.end else { return nil }
                guard item.start < source.coverage.upperBound, source.coverage.lowerBound < item.end else { continue }
                items.append(.init(title: access == .titles ? item.title : nil, start: item.start, end: item.end))
            }
            return try? JSONEncoder().encode(Record(
                version: 1, ticket: ticket, verifiedAt: verifiedAt, validUntil: source.validUntil,
                from: source.coverage.lowerBound, until: source.coverage.upperBound,
                partnerName: source.partnerName, items: items
            ))
        }

        static func read(_ data: Data, ticket: Ticket, access: Access, at now: Date) -> Agenda.Input {
            if let reason = access.blocked { return .unavailable(reason) }
            guard let record = try? JSONDecoder().decode(Self.self, from: data) else { return .unavailable(.waiting) }
            return record.input(ticket: ticket, access: access, at: now)
        }

        func input(ticket: Ticket, access: Access, at now: Date) -> Agenda.Input {
            if let reason = access.blocked { return .unavailable(reason) }
            let record = self
            guard record.version == 1, record.ticket == ticket,
                  record.from >= .distantPast, record.until <= .distantFuture,
                  record.verifiedAt >= .distantPast, record.validUntil <= .distantFuture,
                  record.verifiedAt <= now, record.verifiedAt < record.validUntil
            else { return .unavailable(.waiting) }
            guard now < record.validUntil else { return .unavailable(.expired) }
            guard record.from <= now, now < record.until,
                  record.items.allSatisfy({ item in
                      item.start >= .distantPast && item.end <= .distantFuture && item.start < item.end
                          && item.start < record.until && record.from < item.end
                          && (access == .titles || item.title == nil)
                  })
            else { return .unavailable(.missingCoverage) }
            return .authorized(.init(
                partnerName: record.partnerName, coverage: record.from..<record.until,
                validUntil: record.validUntil, items: record.items
            ))
        }
    }
}
