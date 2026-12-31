import SwiftUI

struct DayAlignedTimelineView: View {
    @Environment(SettingsStore.self) private var settings
    let dayStart: Date
    let myTitle: String
    let myEvents: [EventMirror]
    let jointEvents: [JointScheduleEvent]
    let focusedJointEventID: String?
    let partnerTitle: String
    let partnerEvents: [EventMirror]
    @Binding var isNightExpanded: Bool
    let availableWidth: CGFloat
    let onSelect: (EventMirror) -> Void
    let onSelectJoint: (JointScheduleEvent) -> Void
    let commentedAnchorKeys: Set<String>
    let persistedMirrorIDByKey: [String: String]
    var zones: CalendarDisplayZones? = nil
    var referenceNow: Date? = nil
    var todayID: UUID? = nil
    @State private var viewportReady = false

    private let hourHeight: CGFloat = 60
    private let railWidth: CGFloat = 40
    private let railSpacing: CGFloat = 6
    private let laneSpacing: CGFloat = 6
    private let horizontalPadding: CGFloat = 12

    // All-day events live in their own row above; the timeline draws only these.
    private var myTimedEvents: [EventMirror] { myEvents.filter { !$0.isAllDay } }
    private var partnerTimedEvents: [EventMirror] { partnerEvents.filter { !$0.isAllDay } }
    private var jointTimedEvents: [JointScheduleEvent] { jointEvents.filter { !$0.isAllDay } }

    private var timedEventStartDates: [Date] {
        myTimedEvents.map(\.startDate) + partnerTimedEvents.map(\.startDate) + jointTimedEvents.map(\.startDate)
    }

    /// First hour drawn; the hours before it fold into the "both free" band.
    func startHour(isExpanded: Bool) -> Int {
        DayTimelineCollapsePolicy.visibleStartHour(
            eventStartDates: timedEventStartDates,
            dayStart: dayStart,
            now: referenceNow ?? .now,
            isExpanded: isExpanded
        )
    }

    private func timedSpans(_ events: [EventMirror]) -> [DayTimelineTimedSpan] {
        events.map { DayTimelineTimedSpan(id: $0.id, startDate: $0.startDate, endDate: $0.endDate) }
    }

    // On a 23/25-hour local day the current line may be outside the
    // fixed 24-hour scale. Reuse the existing single rail for this visit,
    // without enabling a second clock or changing the user's preferences.
    private var displayZones: CalendarDisplayZones? {
        guard zones == nil, todayID != nil else { return zones }
        let viewer = TimeZone.current
        return CalendarDisplayZones(viewer: viewer, partner: viewer, viewerCity: "", partnerCity: "")
    }

    private var usesOriginalScale: Bool {
        displayZones?.usesOriginalDay(on: dayStart) ?? true
    }

    var visibleStartHour: Int { usesOriginalScale ? startHour(isExpanded: isNightExpanded) : 0 }

    var offsetY: CGFloat { CGFloat(visibleStartHour) * hourHeight }

    var body: some View {
        let scale = usesOriginalScale ? nil : displayZones.flatMap { DayTimelineScale(dayStart: dayStart, zones: $0, hourHeight: hourHeight) }
        let split = scale?.hasRightRail == true
        let collapsedStartHour = scale == nil ? startHour(isExpanded: false) : 0
        let dayHeight = scale?.height ?? DayTimelineLayoutPolicy.dayHeight(hourHeight: hourHeight) - offsetY
        let rails = (railWidth + railSpacing) * (split ? 2 : 1)
        let available = availableWidth - (horizontalPadding * 2) - rails - laneSpacing
        let laneWidth = max(split ? 44 : 138, available / 2)
        let contentWidth = rails + (laneWidth * 2) + laneSpacing

        VStack(spacing: 8) {
            DayTimelineHeader(
                railWidth: railWidth,
                railSpacing: railSpacing,
                laneSpacing: laneSpacing,
                laneWidth: laneWidth,
                myTitle: myTitle,
                myCount: myEvents.count,
                partnerTitle: partnerTitle,
                partnerCount: partnerEvents.count,
                zones: zones,
                hasRightRail: split
            )
            .padding(.horizontal, horizontalPadding)

            if (myEvents.contains { $0.isAllDay } || partnerEvents.contains { $0.isAllDay } || jointEvents.contains { $0.isAllDay }) {
                DayTimelineAllDayRow(
                    myEvents: myEvents.filter(\.isAllDay),
                    partnerEvents: partnerEvents.filter(\.isAllDay),
                    jointEvents: jointEvents.filter(\.isAllDay),
                    focusedJointEventID: focusedJointEventID,
                    railWidth: railWidth,
                    railSpacing: railSpacing,
                    laneSpacing: laneSpacing,
                    laneWidth: laneWidth,
                    onSelect: onSelect,
                    onSelectJoint: onSelectJoint,
                    commentedAnchorKeys: commentedAnchorKeys,
                    persistedMirrorIDByKey: persistedMirrorIDByKey
                )
                .padding(.horizontal, horizontalPadding)
            }

            ScrollViewReader { proxy in
                ScrollView(.vertical) {
                    VStack(spacing: 8) {
                        if collapsedStartHour > 0 {
                            nightBand(collapsedStartHour: collapsedStartHour, contentWidth: contentWidth)
                        }

                        ZStack(alignment: .topLeading) {
                            let jointTimedEvents = jointTimedEvents
                            let jointTimedSpans = jointTimedEvents.map {
                                DayTimelineTimedSpan(id: $0.id, startDate: $0.startDate, endDate: $0.endDate)
                            }
                            let jointPlacements = DayTimelineJointLayoutPolicy.placements(for: jointTimedEvents)
                            let mySpans = timedSpans(myTimedEvents)
                            let partnerSpans = timedSpans(partnerTimedEvents)
                            let jointSpans = DayTimelineOverlapPolicy.jointSpans(
                                jointEvents: jointTimedSpans,
                                myEvents: mySpans,
                                partnerEvents: partnerSpans
                            )
                            let narrowedMyEventIDs = DayTimelineOverlapPolicy.narrowedLaneEventIDs(
                                laneEvents: mySpans,
                                jointEvents: jointTimedSpans
                            )
                            let narrowedPartnerEventIDs = DayTimelineOverlapPolicy.narrowedLaneEventIDs(
                                laneEvents: partnerSpans,
                                jointEvents: jointTimedSpans
                            )

                            // Paper-white lane sheets sit under the hour lines; events sit on top.
                            HStack(spacing: laneSpacing) {
                                ForEach(0..<2, id: \.self) { _ in
                                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                                        .fill(OurDaysTheme.surface)
                                        .frame(width: laneWidth, height: dayHeight)
                                }
                            }
                            .offset(x: railWidth + railSpacing)

                            hourGrid(scale: scale, laneWidth: laneWidth, contentWidth: contentWidth)
                                .allowsHitTesting(false)

                            HStack(alignment: .top, spacing: railSpacing) {
                                if scale == nil {
                                    DayTimelineHourRail(hourHeight: hourHeight, startHour: visibleStartHour, width: railWidth)
                                } else {
                                    Color.clear.frame(width: railWidth, height: 1)
                                }

                                HStack(alignment: .top, spacing: laneSpacing) {
                                    DayTimelineLane(
                                        events: myTimedEvents,
                                        identity: .me,
                                        dayStart: dayStart,
                                        hourHeight: hourHeight,
                                        startHour: visibleStartHour,
                                        width: laneWidth,
                                        narrowedEventIDs: narrowedMyEventIDs,
                                        onSelect: onSelect,
                                        commentedAnchorKeys: commentedAnchorKeys,
                                        persistedMirrorIDByKey: persistedMirrorIDByKey,
                                        scale: scale
                                    )

                                    DayTimelineLane(
                                        events: partnerTimedEvents,
                                        identity: .partner,
                                        dayStart: dayStart,
                                        hourHeight: hourHeight,
                                        startHour: visibleStartHour,
                                        width: laneWidth,
                                        narrowedEventIDs: narrowedPartnerEventIDs,
                                        onSelect: onSelect,
                                        commentedAnchorKeys: commentedAnchorKeys,
                                        persistedMirrorIDByKey: persistedMirrorIDByKey,
                                        scale: scale
                                    )
                                }
                            }

                            defaultScrollMarker(scale: scale, dayHeight: dayHeight)

                            ForEach(jointTimedEvents) { event in
                                jointScrollMarker(for: event, scale: scale, dayHeight: dayHeight)
                            }

                            ForEach(jointTimedEvents) { event in
                                let frame = frame(for: event, scale: scale)
                                let eventHeight = DayTimelineLayoutPolicy.blockHeight(frameHeight: frame.height, availableHeight: dayHeight)
                                let eventY = min(frame.y, max(0, dayHeight - eventHeight))
                                // A joint block bridges both lanes, but yields the outer half of
                                // a lane whose own event runs at the same time, so that event
                                // stays visible beside it instead of underneath it.
                                let span = jointSpans[event.id] ?? .full
                                let leadingInset = span.yieldsMyLane ? laneWidth / 2 : 0
                                let trailingInset = span.yieldsPartnerLane ? laneWidth / 2 : 0
                                let jointWidth = (laneWidth * 2) + laneSpacing - leadingInset - trailingInset
                                let placement = jointPlacements[event.id] ?? DayTimelineJointPlacement(columnIndex: 0, columnCount: 1)
                                let slotWidth = max(44, (jointWidth - 8) / CGFloat(placement.columnCount))

                                // A Button (not .onTapGesture) so the joint block hit-tests as
                                // reliably as the regular lane events in DayTimelineLane.
                                Button {
                                    onSelectJoint(event)
                                } label: {
                                    DayTimelineJointEventBlock(
                                        event: event,
                                        isFocused: event.id == focusedJointEventID,
                                        style: DayTimelineLayoutPolicy.blockStyle(height: eventHeight),
                                        hasComments: EventCommentIndicatorPolicy.hasComments(
                                            jointEvent: event,
                                            commentedKeys: commentedAnchorKeys
                                        )
                                    )
                                }
                                .buttonStyle(.plain)
                                .frame(width: max(44, slotWidth - 4), height: eventHeight, alignment: .top)
                                .offset(
                                    x: railWidth + railSpacing + leadingInset + 4 + (CGFloat(placement.columnIndex) * slotWidth),
                                    y: eventY
                                )
                                .accessibilityLabel("\(event.title), \(EventTimeRangeTextPolicy.text(for: event, strings: settings.strings)), \(event.calendarTitle), \(settings.strings.jointScheduleLabel)")
                            }

                            DayTimelineNowIndicatorOverlay(
                                dayStart: dayStart,
                                hourHeight: hourHeight,
                                offsetY: offsetY,
                                visibleHeight: dayHeight,
                                railWidth: railWidth,
                                railSpacing: railSpacing,
                                contentWidth: contentWidth,
                                scale: scale,
                                referenceNow: referenceNow,
                                openedToday: todayID != nil
                            )
                        }
                        .frame(width: contentWidth, height: dayHeight, alignment: .topLeading)
                    }
                    .padding(.horizontal, horizontalPadding)
                    .padding(.bottom, 24)
                }
                .onGeometryChange(for: Bool.self) { viewport in
                    viewport.size.width > 0 && viewport.size.height > 0
                } action: { ready in
                    viewportReady = ready
                }
                // Wait for layout only on a widget open. A second tap on
                // the same day gets a new ID and cancels the previous task.
                .task(id: viewportReady ? todayID : nil) { @MainActor in
                    guard viewportReady, todayID != nil else { return }
                    await Task.yield()
                    guard !Task.isCancelled else { return }
                    withAnimation(.easeInOut(duration: 0.25)) {
                        proxy.scrollTo(defaultScrollID, anchor: .top)
                    }
                }
                .onAppear {
                    if todayID == nil { scrollToInitialTimelinePosition(with: proxy) }
                }
                .onChange(of: focusedJointEventID) { _, _ in
                    if todayID == nil { scrollToInitialTimelinePosition(with: proxy) }
                }
                .onChange(of: dayStart) { _, _ in
                    if todayID == nil { scrollToInitialTimelinePosition(with: proxy) }
                }
            }
        }
    }

    @ViewBuilder
    private func hourGrid(scale: DayTimelineScale?, laneWidth: CGFloat, contentWidth: CGFloat) -> some View {
        if let scale {
            ZonedDayGrid(
                scale: scale, railWidth: railWidth, laneX: railWidth + railSpacing,
                laneWidth: laneWidth, laneSpacing: laneSpacing, contentWidth: contentWidth,
                referenceNow: referenceNow
            )
        } else {
            DayTimelineHourGrid(
                hourHeight: hourHeight,
                startHour: visibleStartHour,
                railWidth: railWidth,
                railSpacing: railSpacing,
                contentWidth: contentWidth
            )
        }
    }

    /// The folded night hours. Tapping it unfolds 00:00 onward (and folds it back).
    private func nightBand(collapsedStartHour: Int, contentWidth: CGFloat) -> some View {
        Button {
            withAnimation(.easeInOut(duration: 0.2)) {
                isNightExpanded.toggle()
            }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: isNightExpanded ? "chevron.up" : "chevron.down")
                    .font(.caption2.weight(.bold))
                Text(settings.strings.nightCollapsedLabel(untilHour: collapsedStartHour))
                    .font(.caption.weight(.medium))
            }
            .foregroundStyle(OurDaysTheme.secondaryInk)
            .frame(maxWidth: .infinity, minHeight: 36)
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(OurDaysTheme.border, style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.leading, railWidth + railSpacing)
        .frame(width: contentWidth)
        .accessibilityIdentifier("timeline-night-band")
    }

    private func frame(for event: JointScheduleEvent, scale: DayTimelineScale?) -> DayTimelineEventFrame {
        if let frame = scale?.frame(start: event.startDate, end: event.endDate) { return frame }
        let frame = DayTimelineLayoutPolicy.eventFrame(
            startDate: event.startDate,
            endDate: event.endDate,
            dayStart: dayStart,
            hourHeight: hourHeight
        )
        return DayTimelineEventFrame(y: max(0, frame.y - offsetY), height: frame.height)
    }

    private func jointScrollID(for eventID: String) -> String {
        "joint-\(eventID)"
    }

    private var defaultScrollID: String {
        "timeline-initial-target"
    }

    private func scrollToInitialTimelinePosition(with proxy: ScrollViewProxy) {
        DispatchQueue.main.async {
            withAnimation(.easeInOut(duration: 0.25)) {
                // An all-day joint event has no marker here: it is in the row above.
                if let focusedJointEventID, jointTimedEvents.contains(where: { $0.id == focusedJointEventID }) {
                    proxy.scrollTo(jointScrollID(for: focusedJointEventID), anchor: .center)
                } else {
                    proxy.scrollTo(defaultScrollID, anchor: .top)
                }
            }
        }
    }

    /// Marks where the timeline opens: the current time on today, otherwise
    /// the day's first event, otherwise 08:00 (`DayTimelineScrollTargetPolicy`).
    private func defaultScrollMarker(scale: DayTimelineScale?, dayHeight: CGFloat) -> some View {
        let targetY = scale?.initialTarget(now: referenceNow ?? .now, starts: timedEventStartDates)
            ?? DayTimelineScrollTargetPolicy.initialTargetY(
                now: referenceNow ?? .now,
                dayStart: dayStart,
                eventStartDates: timedEventStartDates,
                hourHeight: hourHeight
            ) - offsetY

        return VStack(spacing: 0) {
            Color.clear
                .frame(height: max(0, targetY))
            Color.clear
                .frame(width: 1, height: 1)
                .id(defaultScrollID)
            Spacer(minLength: 0)
        }
        .frame(width: 1, height: dayHeight, alignment: .top)
        .allowsHitTesting(false)
    }

    private func jointScrollMarker(for event: JointScheduleEvent, scale: DayTimelineScale?, dayHeight: CGFloat) -> some View {
        let targetY = frame(for: event, scale: scale).y

        return VStack(spacing: 0) {
            Color.clear
                .frame(height: max(0, targetY))
            Color.clear
                .frame(width: 1, height: 1)
                .id(jointScrollID(for: event.id))
            Spacer(minLength: 0)
        }
        .frame(width: 1, height: dayHeight, alignment: .top)
        .allowsHitTesting(false)
    }
}
