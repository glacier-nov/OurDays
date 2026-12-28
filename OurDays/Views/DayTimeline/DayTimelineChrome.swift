import SwiftUI

struct DayTimelineHeader: View {
    @Environment(SettingsStore.self) private var settings
    let railWidth: CGFloat
    let railSpacing: CGFloat
    let laneSpacing: CGFloat
    let laneWidth: CGFloat
    let myTitle: String
    let myCount: Int
    let partnerTitle: String
    let partnerCount: Int
    var zones: CalendarDisplayZones? = nil
    var hasRightRail = false

    var body: some View {
        HStack(alignment: .center, spacing: railSpacing) {
            Color.clear
                .frame(width: railWidth, height: 1)

            HStack(alignment: .center, spacing: laneSpacing) {
                DayTimelineColumnHeader(
                    title: myTitle,
                    count: myCount,
                    identity: .me,
                    width: laneWidth,
                    city: zones?.showsCities == true ? zones?.viewerCity : nil
                )

                DayTimelineColumnHeader(
                    title: partnerTitle,
                    count: partnerCount,
                    identity: .partner,
                    width: laneWidth,
                    city: zones?.showsCities == true ? zones?.partnerCity : nil
                )
            }
            if hasRightRail {
                Color.clear.frame(width: railWidth, height: 1)
            }
        }
    }
}

struct DayTimelineColumnHeader: View {
    @Environment(SettingsStore.self) private var settings
    let title: String
    let count: Int
    let identity: OurDaysIdentity
    let width: CGFloat
    var city: String? = nil

    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        // Use the same layout on both sides, even when one city name is much longer.
        Group {
            if city != nil && (width < 124 || (typeSize >= .xxLarge && width < 164)) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 4) {
                        avatar
                        Spacer(minLength: 0)
                        eventCount
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                    }
                    labels
                }
            } else {
                HStack(spacing: 8) {
                    avatar
                    labels
                    Spacer(minLength: 4)
                    eventCount
                        .layoutPriority(city == nil ? 0 : 1)
                }
            }
        }
        .padding(.horizontal, 4)
        .frame(width: width, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private var avatar: some View {
        switch identity {
        case .me:
            MemberAvatarView(avatar: settings.currentAvatar, fallbackText: settings.myAvatarFallbackText, identity: .me, size: 28)
        case .partner:
            MemberAvatarView(avatar: settings.partnerAvatar, fallbackText: settings.partnerAvatarFallbackText, identity: .partner, size: 28)
        }
    }

    private var labels: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(title)
                .font(.subheadline.weight(.bold))
                .foregroundStyle(OurDaysTheme.ink)
                .lineLimit(1)
                .minimumScaleFactor(0.72)
            if let city {
                Text(city)
                    .font(.caption2)
                    .foregroundStyle(OurDaysTheme.secondaryInk)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
        }
    }

    private var eventCount: some View {
        Text(settings.strings.laneEventCountText(count))
            .font(.caption.weight(.bold))
            .foregroundStyle(identity.onTint)
    }
}

/// All-day events, stacked above the timeline so they stay in view while it scrolls.
struct DayTimelineAllDayRow: View {
    @Environment(SettingsStore.self) private var settings
    let myEvents: [EventMirror]
    let partnerEvents: [EventMirror]
    let jointEvents: [JointScheduleEvent]
    let focusedJointEventID: String?
    let railWidth: CGFloat
    let railSpacing: CGFloat
    let laneSpacing: CGFloat
    let laneWidth: CGFloat
    let onSelect: (EventMirror) -> Void
    let onSelectJoint: (JointScheduleEvent) -> Void
    let commentedAnchorKeys: Set<String>
    let persistedMirrorIDByKey: [String: String]

    @ScaledMetric(relativeTo: .caption) private var chipHeight: CGFloat = 24
    private let chipSpacing: CGFloat = 4

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            chips
            Rectangle()
                .fill(OurDaysTheme.hairline)
                .frame(height: 1)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("timeline-all-day-row")
    }

    private var chips: some View {
        let rowCount = DayTimelineAllDayPolicy.rowCount(
            joint: jointEvents.count, mine: myEvents.count, partner: partnerEvents.count
        )

        return HStack(alignment: .top, spacing: railSpacing) {
            Text(settings.strings.allDay)
                .font(.caption2)
                .foregroundStyle(OurDaysTheme.secondaryInk)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .frame(width: railWidth, height: chipHeight, alignment: .trailing)
                .accessibilityHidden(true)

            ScrollView(.vertical) {
                VStack(spacing: chipSpacing) {
                    ForEach(DayTimelineAllDayPolicy.ordered(jointEvents, start: \.startDate, end: \.endDate)) { event in
                        jointChip(event)
                    }
                    if !myEvents.isEmpty || !partnerEvents.isEmpty {
                        HStack(alignment: .top, spacing: laneSpacing) {
                            lane(myEvents, identity: .me)
                            lane(partnerEvents, identity: .partner)
                        }
                    }
                }
            }
            .scrollBounceBehavior(.basedOnSize)
            .scrollClipDisabled(rowCount <= DayTimelineAllDayPolicy.maxVisibleRows)
            .frame(
                width: laneWidth * 2 + laneSpacing,
                height: DayTimelineAllDayPolicy.visibleHeight(rowCount: rowCount, rowHeight: chipHeight, spacing: chipSpacing)
            )
        }
    }

    private func jointChip(_ event: JointScheduleEvent) -> some View {
        Button {
            onSelectJoint(event)
        } label: {
            DayTimelineJointEventBlock(
                event: event,
                isFocused: event.id == focusedJointEventID,
                style: .allDay,
                hasComments: EventCommentIndicatorPolicy.hasComments(jointEvent: event, commentedKeys: commentedAnchorKeys)
            )
        }
        .buttonStyle(.plain)
        .frame(height: chipHeight)
        .padding(.horizontal, 4)
        .accessibilityLabel("\(event.title), \(EventTimeRangeTextPolicy.text(for: event, strings: settings.strings)), \(event.calendarTitle), \(settings.strings.jointScheduleLabel)")
    }

    private func lane(_ events: [EventMirror], identity: OurDaysIdentity) -> some View {
        VStack(spacing: chipSpacing) {
            ForEach(DayTimelineAllDayPolicy.ordered(events, start: \.startDate, end: \.endDate)) { event in
                Button {
                    onSelect(event)
                } label: {
                    DayTimelineEventBlock(
                        event: event,
                        identity: identity,
                        style: .allDay,
                        hasComments: EventCommentIndicatorPolicy.hasComments(
                            mirror: event,
                            commentedKeys: commentedAnchorKeys,
                            persistedIDByMirrorKey: persistedMirrorIDByKey
                        )
                    )
                }
                .buttonStyle(.plain)
                .frame(height: chipHeight)
                .accessibilityLabel("\(event.title), \(EventTimeRangeTextPolicy.text(for: event, strings: settings.strings))")
            }
        }
        .padding(.horizontal, 4)
        .frame(width: laneWidth)
    }
}

struct DayTimelineHourRail: View {
    let hourHeight: CGFloat
    let startHour: Int
    let width: CGFloat

    var body: some View {
        let offsetY = CGFloat(startHour) * hourHeight
        ZStack(alignment: .topTrailing) {
            ForEach(DayTimelineLayoutPolicy.hourMarks(hourHeight: hourHeight).filter { $0.hour >= startHour }, id: \.hour) { mark in
                Text(String(format: "%02d:00", mark.hour))
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(OurDaysTheme.secondaryInk)
                    .offset(y: max(0, mark.y - offsetY - 7))
            }
        }
        .frame(width: width, height: DayTimelineLayoutPolicy.dayHeight(hourHeight: hourHeight) - offsetY, alignment: .topTrailing)
    }
}

/// The "now" line + time chip drawn over the day timeline. `TimelineView(.everyMinute)`
/// refreshes it cheaply while visible; `DayTimelineNowIndicatorPolicy` returns nil (hiding
/// it) unless the displayed day is today. Non-interactive so it never blocks taps.
struct DayTimelineNowIndicatorOverlay: View {
    let dayStart: Date
    let hourHeight: CGFloat
    let offsetY: CGFloat
    let visibleHeight: CGFloat
    let railWidth: CGFloat
    let railSpacing: CGFloat
    let contentWidth: CGFloat

    var scale: DayTimelineScale? = nil
    var referenceNow: Date? = nil
    var openedToday: Bool = false

    private func indicator(at instant: Date) -> DayTimelineNowIndicator? {
        if let scale { return scale.indicator(at: instant) }
        return DayTimelineNowIndicatorPolicy.indicator(now: instant, dayStart: dayStart, hourHeight: hourHeight)
    }

    private func chip(_ clock: String) -> some View {
        let dual = scale?.hasRightRail == true
        return Text(clock)
            .font(.caption2.monospacedDigit().weight(.bold))
            .foregroundStyle(OurDaysTheme.onInkFill)
            .lineLimit(1)
            .minimumScaleFactor(dual ? 0.55 : (scale == nil ? 0.7 : 0.65))
            .padding(.horizontal, dual ? 2 : 4)
            .frame(width: railWidth + 2, height: 18)
            .background(OurDaysTheme.inkFill, in: Capsule())
    }

    var body: some View {
        let lineX = railWidth + railSpacing
        TimelineView(.everyMinute) { context in
            if let indicator = indicator(at: referenceNow ?? context.date), indicator.y >= offsetY {
                let y = indicator.y - offsetY
                let chipY = scale == nil && !openedToday ? y - 9 : indicator.boundedChipTop(
                    offsetY: offsetY, visibleHeight: visibleHeight, chipHeight: 18
                )
                let width = contentWidth - lineX - (scale?.hasRightRail == true ? lineX : 0)
                ZStack(alignment: .topLeading) {
                    Rectangle()
                        .fill(OurDaysTheme.ink)
                        .frame(width: max(0, width + 4), height: 2)
                        .offset(x: lineX - 4, y: y - 1)

                    let clock = scale.map { DayTimelineScale.clock(indicator.date, in: $0.zones.viewer) }
                    chip(clock ?? indicator.date.formatted(date: .omitted, time: .shortened))
                        .offset(x: -2, y: chipY)
                    if let scale, scale.hasRightRail {
                        chip(DayTimelineScale.clock(indicator.date, in: scale.zones.partner))
                            .offset(x: contentWidth - railWidth, y: chipY)
                    }
                }
                .frame(width: contentWidth, height: visibleHeight, alignment: .topLeading)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
        }
    }
}

struct DayTimelineHourGrid: View {
    let hourHeight: CGFloat
    let startHour: Int
    let railWidth: CGFloat
    let railSpacing: CGFloat
    let contentWidth: CGFloat

    var body: some View {
        let offsetY = CGFloat(startHour) * hourHeight
        ZStack(alignment: .topLeading) {
            ForEach(DayTimelineLayoutPolicy.hourMarks(hourHeight: hourHeight).filter { $0.hour > startHour }, id: \.hour) { mark in
                Rectangle()
                    .fill(OurDaysTheme.hairline)
                    .frame(width: contentWidth - railWidth - railSpacing, height: 1)
                    .offset(x: railWidth + railSpacing, y: mark.y - offsetY)
            }
        }
        .frame(width: contentWidth, height: DayTimelineLayoutPolicy.dayHeight(hourHeight: hourHeight) - offsetY, alignment: .topLeading)
    }
}

/// Viewer-hour rules span the lanes. A change of partner date can fall between them.
struct ZonedDayGrid: View {
    @Environment(SettingsStore.self) private var settings
    let scale: DayTimelineScale
    let railWidth: CGFloat
    let laneX: CGFloat
    let laneWidth: CGFloat
    let laneSpacing: CGFloat
    let contentWidth: CGFloat
    let referenceNow: Date?

    private var rightX: CGFloat { contentWidth - railWidth }
    private var strings: ShareCalStrings { settings.strings }

    var body: some View {
        TimelineView(.everyMinute) { context in
            let instant = referenceNow ?? context.date
            let now = scale.indicator(at: instant)?.y
            ZStack(alignment: .topLeading) {
                ForEach(scale.marks, id: \.instant) { mark in
                    let y = scale.y(mark.instant)
                    if y > 0 {
                        Rectangle()
                            .fill(OurDaysTheme.hairline)
                            .frame(width: laneWidth * 2 + laneSpacing, height: 1)
                            .offset(x: laneX, y: y)
                    }
                    tick(mark, partner: false, now: now)
                    if scale.hasRightRail {
                        tick(mark, partner: true, now: now)
                    }
                }
                ForEach(scale.midnights, id: \.self) { instant in
                    midnight(instant, now: now)
                }
            }
            .frame(width: contentWidth, height: scale.height, alignment: .topLeading)
            .overlay {
                // Resolve the current scroll viewport in grid coordinates. A page or
                // zone change must update the cue even without a scrolling gesture.
                if scale.hasRightRail {
                    GeometryReader { proxy in
                        if let bounds = proxy.bounds(of: .scrollView(axis: .vertical)),
                           let hint = scale.dateHint(in: bounds, now: instant) {
                            VStack(spacing: 0) {
                                caption(strings.timelineDayLabel(scale.partnerDayDifference(hint)))
                                caption(scale.partnerDate(hint, weekday: false, strings: strings))
                            }
                            .foregroundStyle(OurDaysIdentity.partner.onTint)
                            .offset(x: rightX, y: scale.clockTop(at: hint) + 14)
                        }
                    }
                }
            }
            .dynamicTypeSize(...DynamicTypeSize.large)
        }
    }

    private func clock(_ instant: Date, partner: Bool) -> some View {
        Text(DayTimelineScale.clock(instant, in: partner ? scale.zones.partner : scale.zones.viewer))
            .font(.caption2.monospacedDigit())
            .lineLimit(1)
            .minimumScaleFactor(0.65)
            .frame(width: railWidth, alignment: partner ? .leading : .trailing)
    }

    private func caption(_ title: String, partner: Bool = true) -> some View {
        Text(title)
            .font(.caption2.weight(.semibold))
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .frame(width: railWidth, height: 13, alignment: partner ? .leading : .trailing)
    }

    @ViewBuilder
    private func tick(_ mark: ZonedDayTimeline.Reading, partner: Bool, now: CGFloat?) -> some View {
        let x = partner ? rightX : 0
        let change = partner ? mark.partner.change : mark.viewer.change
        let top = scale.clockTop(at: mark.instant)
        let nearChip = now.map { abs(top + 7 - min(scale.height - 9, max(9, $0))) < 16 } ?? false
        let nearDate = partner && scale.midnights.contains(mark.instant)
        if !nearChip && !nearDate {
            clock(mark.instant, partner: partner)
                .foregroundStyle(OurDaysTheme.secondaryInk)
                .offset(x: x, y: top)
        }
        if let change {
            let label = change == .forward ? strings.timelineJump : strings.timelineRollback
            let labelY = scale.changeLabelTop(at: mark.instant, nowY: now)
            caption(label, partner: partner)
                .foregroundStyle(OurDaysTheme.secondaryInk)
                .offset(x: x, y: labelY)
        }
    }

    private func midnight(_ instant: Date, now: CGFloat?) -> some View {
        let y = scale.y(instant)
        let label = scale.midnightLabel(at: instant, nowY: now)
        return ZStack(alignment: .topLeading) {
            Path { path in
                path.move(to: CGPoint(x: laneX + laneWidth + laneSpacing, y: y))
                path.addLine(to: CGPoint(x: rightX, y: y))
            }
            .stroke(OurDaysIdentity.partner.color, style: StrokeStyle(lineWidth: 1, dash: [3, 2]))
            clock(instant, partner: true)
                .offset(x: rightX, y: label.clockY)
            caption(scale.partnerDate(instant, weekday: false, strings: strings))
                .offset(x: rightX, y: label.dateY)
            caption(scale.partnerDate(instant, weekday: true, strings: strings))
                .offset(x: rightX, y: label.weekdayY)
        }
        .foregroundStyle(OurDaysIdentity.partner.onTint)
    }
}
