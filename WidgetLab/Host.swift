import SwiftUI
import OSLog

struct WidgetLabHost: View {
    @State private var request: CalendarTodayRequest?

    @State private var route = "pending"

    var body: some View {
        RootView(todayRequest: request)
            .overlay(alignment: .topTrailing) {
                // The XCTest driver needs positive evidence of URL delivery.
                if route != "pending" {
                    Text("Lab " + route).font(.caption2)
                        .accessibilityIdentifier("lab-route-" + route)
                        .allowsHitTesting(false)
                }
            }
            .onOpenURL { url in
                let logger = Logger(subsystem: "org.ourdays.lab", category: "WidgetLab")
                guard WidgetLab.accepts(url) else {
                    route = "rejected"
                    logger.notice("WidgetLab route rejected")
                    return
                }
                route = "accepted"
                request = CalendarTodayRequest(action: CalendarTodayRequest.action)
                logger.notice("WidgetLab route accepted")
            }
    }
}
