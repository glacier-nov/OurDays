import SwiftUI
import OSLog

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
