import Foundation

enum WidgetLab {
    static let destination = URL(string: "ourdays-lab://calendar/today")!

    static func accepts(_ url: URL) -> Bool {
        url.absoluteString == destination.absoluteString
    }

    // Intentionally short intervals stress OS scheduling. Real reloads can be delayed.
    static func plan(at date: Date) -> WidgetAgendaTimeline {
        let change = date.addingTimeInterval(60)
        let expiry = date.addingTimeInterval(180)
        let source = WidgetAgendaPolicy.Snapshot(
            partnerName: "River",
            coverage: date.addingTimeInterval(-600)..<date.addingTimeInterval(8 * 86400),
            validUntil: expiry,
            items: [
                .init(title: "Studio", start: date.addingTimeInterval(-540), end: change),
                .init(title: "Gallery", start: change, end: expiry)
            ])
        return .plan(for: .authorized(source), at: date,
                     viewerZone: TimeZone(identifier: "Europe/London")!,
                     activePartnerZone: TimeZone(identifier: "Asia/Shanghai"),
                     partnerCity: "Shanghai")
    }
}
