import SwiftUI
import OSLog

#if !targetEnvironment(simulator) || !DEBUG
#error("The synthetic calendar is only for the simulator lab.")
#endif

enum WidgetLabCalendar {
    static var hasSource: Bool {
        ProcessInfo.processInfo.arguments.contains("-WidgetLabSource")
    }

    static func yesterday(now: Date = .now, calendar: Calendar = .current) -> Date {
        calendar.date(byAdding: .day, value: -1, to: calendar.startOfDay(for: now)) ?? now
    }

    // Transient display rows only. Never insert these into SwiftData or EventKit.
    static func events(owner: String, now: Date = .now, calendar: Calendar = .current) -> [EventMirror] {
        [yesterday(now: now, calendar: calendar), calendar.startOfDay(for: now)].enumerated().map { index, day in
            let start = calendar.date(bySettingHour: 12, minute: 0, second: 0, of: day) ?? day
            let key = "widget-lab-\(index)"
            return EventMirror(
                id: "display:\(key)", ownerMemberID: owner, mirrorKey: key,
                sourceCalendarID: "widget-lab", sourceCalendarTitle: "Lab",
                occurrenceStartDate: start, startDate: start, endDate: start.addingTimeInterval(1800),
                isAllDay: false, timeZoneIdentifier: calendar.timeZone.identifier,
                title: index == 0 ? "Sketch" : "Lunch", location: nil, notes: nil, urlString: nil,
                calendarColorHex: "#397C83", visibilityRawValue: EventVisibility.fullDetails.rawValue,
                deletedAt: nil, cloudKitRecordName: nil
            )
        }
    }

    static func recordDayRequest() {
        Logger(subsystem: "org.ourdays.lab", category: "WidgetLab").notice("WidgetLab today day selected")
    }
}

struct WidgetLabHost: View {
    @State private var request: CalendarTodayRequest?

    var body: some View {
        RootView(todayRequest: request)
            .onOpenURL { url in
                let logger = Logger(subsystem: "org.ourdays.lab", category: "WidgetLab")
                guard WidgetLab.accepts(url) else {
                    logger.notice("WidgetLab route rejected")
                    return
                }
                request = CalendarTodayRequest(action: CalendarTodayRequest.action)
                logger.notice("WidgetLab route accepted")
            }
    }
}
