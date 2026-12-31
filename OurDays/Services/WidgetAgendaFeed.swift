import Foundation

/// Host-side projection. The publisher serializes these operations. Only a
/// freshly issued, single-use local ticket can replace the current selection.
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

    typealias Ticket = UUID

    enum Import {
        /// A failed sync says nothing about the existing local result.
        case offline
        /// The host explicitly has no usable source for this relationship.
        case noSource
        /// Already visible in the app, including an actual empty result.
        case snapshot(Agenda.Snapshot)
    }

    private(set) var access = Access.unpaired
    private(set) var pending: Ticket?
    private(set) var published: Record?

    /// Re-pairing, even with the same person, invalidates every pending read.
    func reset(to level: Access) {
        access = level
        pending = nil
        published = nil
    }

    func begin() -> Ticket? {
        guard access.blocked == nil else { return nil }
        pending = UUID()
        return pending
    }

    @discardableResult
    func finish(_ ticket: Ticket, with result: Import) -> Bool {
        guard ticket == pending, access.blocked == nil else { return false }
        pending = nil
        switch result {
        case .offline: return false
        case .noSource: published = nil
        case .snapshot(let value): published = Record(value, ticket: ticket, access: access)
        }
        return published != nil
    }

    /// The explicit allowlist excludes account, calendar, invitation and
    /// event IDs. Validate decoded bounds before constructing a Swift range.
    struct Record: Codable {
        let ticket: Ticket
        let from: Date
        let until: Date
        var partnerName: String
        var items: [Agenda.Item]

        init?(_ source: Agenda.Snapshot, ticket: Ticket, access: Access) {
            guard access.blocked == nil, !source.coverage.isEmpty,
                  source.coverage.lowerBound >= .distantPast, source.coverage.upperBound <= .distantFuture,
                  !source.partnerName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            self.ticket = ticket
            from = source.coverage.lowerBound
            until = source.coverage.upperBound
            partnerName = source.partnerName
            items = source.items.compactMap { item in
                guard item.start >= .distantPast, item.end <= .distantFuture,
                      item.start < item.end else { return nil }
                return .init(title: access == .titles ? item.title : nil, start: item.start, end: item.end)
            }
        }

        /// Only today's last item can be needed from the past. Keep real
        /// endpoints, including an ongoing event crossing the query boundary.
        func forDisplay(at now: Date, zone: TimeZone, name: String? = nil) -> Self {
            var copy = self
            copy.partnerName = name ?? partnerName
            copy.items = items.filter { $0.end > now }
            if !copy.items.contains(where: { $0.start <= now }),
               let today = ZonedDayTimeline.days(startingWith: now, count: 1, in: zone),
               let last = items.filter({ today.lowerBound <= $0.end && $0.end <= now })
                .max(by: Agenda.endsFirst) {
                copy.items.append(last)
            }
            return copy
        }

        func input(ticket: Ticket, access: Access) -> Agenda.Input {
            if let reason = access.blocked { return .unavailable(reason) }
            guard self.ticket == ticket, from >= .distantPast, until <= .distantFuture, from < until,
                  !partnerName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  items.allSatisfy({ item in
                      item.start >= .distantPast && item.end <= .distantFuture && item.start < item.end
                          && (access == .titles || item.title == nil)
                  })
            else { return .unavailable(.waiting) }
            return .authorized(.init(partnerName: partnerName, coverage: from..<until, items: items))
        }
    }
}
