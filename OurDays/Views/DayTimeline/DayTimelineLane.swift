import SwiftUI

struct DayTimelineLane: View {
    @Environment(SettingsStore.self) private var settings
    let events: [EventMirror]
    let identity: OurDaysIdentity
    let dayStart: Date
    let hourHeight: CGFloat
    let startHour: Int
    let width: CGFloat
    /// Events that share their time with a joint block and therefore keep only
    /// the outer half of the lane (left half for me, right half for the partner).
    var narrowedEventIDs: Set<String> = []
    let onSelect: (EventMirror) -> Void
    let commentedAnchorKeys: Set<String>
    let persistedMirrorIDByKey: [String: String]
    var scale: DayTimelineScale? = nil

    var offsetY: CGFloat { CGFloat(startHour) * hourHeight }

    private func blockX(isNarrowed: Bool) -> CGFloat {
        guard isNarrowed, identity == .partner else { return 4 }
        return (width / 2) + 4
    }

    private func blockWidth(isNarrowed: Bool) -> CGFloat {
        max(44, (isNarrowed ? width / 2 : width) - 8)
    }

    var dayHeight: CGFloat {
        scale?.height ?? DayTimelineLayoutPolicy.dayHeight(hourHeight: hourHeight) - offsetY
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.clear

            ForEach(events) { event in
                let isNarrowed = narrowedEventIDs.contains(event.id)
                let cardWidth = blockWidth(isNarrowed: isNarrowed)
                let time = scale?.range(
                    start: event.startDate, end: event.endDate,
                    partner: identity == .partner, strings: settings.strings
                )
                let frame = frame(for: event)
                let eventHeight = DayTimelineLayoutPolicy.blockHeight(frameHeight: frame.height, availableHeight: dayHeight)
                let eventY = min(frame.y, max(0, dayHeight - eventHeight))
                let style = DayTimelineLayoutPolicy.blockStyle(height: eventHeight)
                let compactClock = time != nil && cardWidth < (style == .singleLine ? 164 : 128)

                Button {
                    onSelect(event)
                } label: {
                    DayTimelineEventBlock(
                        event: event,
                        identity: identity,
                        style: style,
                        hasComments: EventCommentIndicatorPolicy.hasComments(
                            mirror: event,
                            commentedKeys: commentedAnchorKeys,
                            persistedIDByMirrorKey: persistedMirrorIDByKey
                        ),
                        localTime: compactClock ? scale?.range(
                            start: event.startDate, end: event.endDate,
                            partner: identity == .partner, strings: settings.strings, compact: true
                        ) : time,
                        compactClock: compactClock
                    )
                }
                .buttonStyle(.plain)
                .frame(width: cardWidth, height: eventHeight, alignment: .top)
                .offset(x: blockX(isNarrowed: isNarrowed), y: eventY)
                .accessibilityLabel("\(event.title), \(time ?? EventTimeRangeTextPolicy.text(for: event, strings: settings.strings))")
            }
        }
        .frame(width: width, height: dayHeight, alignment: .topLeading)
    }

    private func frame(for event: EventMirror) -> DayTimelineEventFrame {
        if let frame = scale?.frame(start: event.startDate, end: event.endDate) { return frame }
        let frame = DayTimelineLayoutPolicy.eventFrame(
            startDate: event.startDate,
            endDate: event.endDate,
            dayStart: dayStart,
            hourHeight: hourHeight
        )
        return DayTimelineEventFrame(y: max(0, frame.y - offsetY), height: frame.height)
    }

}

/// Small dot marking a calendar event that has at least one comment. Decorative
/// (`accessibilityHidden`) so it doesn't disturb the buttons' existing accessibility labels;
/// the visibility decision comes from `EventCommentIndicatorPolicy`.
struct CommentIndicatorDot: View {
    let isVisible: Bool
    var color: Color = OurDaysTheme.ink
    var ringColor: Color = OurDaysTheme.surface

    var body: some View {
        if isVisible {
            Circle()
                .fill(color)
                .frame(width: 8, height: 8)
                .overlay(Circle().stroke(ringColor, lineWidth: 1.5))
                .accessibilityHidden(true)
        }
    }
}

private extension DayTimelineBlockStyle {
    func cornerRadius(regular: CGFloat) -> CGFloat {
        switch self {
        case .regular: regular
        case .compact, .singleLine: 8
        case .allDay: .infinity // a pill: the shape caps the radius at half its height
        }
    }
}

struct DayTimelineEventBlock: View {
    @Environment(SettingsStore.self) private var settings
    @Environment(\.timeZone) private var timeZone
    let event: EventMirror
    let identity: OurDaysIdentity
    var style: DayTimelineBlockStyle = .regular
    var hasComments: Bool = false
    var localTime: String? = nil
    var compactClock = false

    var body: some View {
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(identity.tint, in: RoundedRectangle(cornerRadius: style.cornerRadius(regular: 12), style: .continuous))
            .clipped()
            .overlay(alignment: .topTrailing) {
                CommentIndicatorDot(isVisible: hasComments, ringColor: identity.tint)
                    .padding(style == .regular ? 6 : style == .allDay ? 8 : 4)
            }
    }

    @ViewBuilder
    private var content: some View {
        switch style {
        case .regular:
            regularContent
        case .compact:
            compactContent
        case .singleLine:
            singleLineContent
        case .allDay:
            allDayContent
        }
    }

    private var allDayContent: some View {
        HStack(spacing: 5) {
            calendarDot
            Text(event.title)
                .font(.caption.weight(.bold))
                .foregroundStyle(OurDaysTheme.ink)
                .lineLimit(1)
        }
        .padding(.leading, 8)
        .padding(.trailing, hasComments ? 20 : 8)
        .frame(maxHeight: .infinity)
    }

    /// Title, then the time range on the same line; the title gives way first.
    private var singleLineContent: some View {
        HStack(spacing: compactClock ? 1 : 6) {
            Text(event.title)
                .font(compactClock ? .system(size: 10, weight: .bold).width(.condensed) : .caption.weight(.bold))
                .foregroundStyle(OurDaysTheme.ink)
                .lineLimit(1)
            timeLine
                .fixedSize(horizontal: localTime == nil, vertical: true)
                .layoutPriority(localTime == nil ? 0 : 1)
        }
        .padding(.horizontal, compactClock ? 3 : 8)
        .padding(.vertical, 1)
    }

    /// The same two lines as the regular block, packed tight: a short
    /// event's block is only as tall as the event lasts.
    private var compactContent: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(event.title)
                .font(.caption.weight(.bold))
                .foregroundStyle(OurDaysTheme.ink)
                .lineLimit(1)
            timeLine
        }
        .padding(.horizontal, compactClock ? 4 : 8)
        .padding(.vertical, 1)
    }

    private var regularContent: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(event.title)
                .font(.caption.weight(.bold))
                .foregroundStyle(OurDaysTheme.ink)
                .lineLimit(2)
                .multilineTextAlignment(.leading)

            timeLine
        }
        .padding(.horizontal, compactClock ? 4 : 8)
        .padding(.vertical, 6)
    }

    private var clockFont: Font {
        let caption = Font.caption2.weight(.medium)
        guard compactClock else { return caption }
        if style == .singleLine { return .system(size: 9, weight: .medium).width(.compressed) }
        // Reserve space for the day period at the end of a 12-hour range.
        return caption.width(.condensed)
    }

    private var timeLine: some View {
        HStack(spacing: compactClock ? 2 : 4) {
            calendarDot
            Text(localTime ?? timeText)
                .font(clockFont)
                .foregroundStyle(identity.onTint)
                .lineLimit(1)
                .minimumScaleFactor(compactClock && style != .singleLine ? 0.55 : (localTime == nil ? 0.8 : 0.65))
        }
    }

    // The source calendar's own color survives as a small dot, so people
    // who share several calendars can still tell them apart.
    @ViewBuilder
    private var calendarDot: some View {
        if let calendarColor = Color(hex: event.calendarColorHex) {
            Circle()
                .fill(calendarColor)
                .frame(width: 6, height: 6)
                .accessibilityHidden(true)
        }
    }

    private var timeText: String {
        EventTimeRangeTextPolicy.text(for: event, strings: settings.strings, timeZone: timeZone)
    }
}

struct DayTimelineJointEventBlock: View {
    @Environment(SettingsStore.self) private var settings
    @Environment(\.timeZone) private var timeZone
    let event: JointScheduleEvent
    let isFocused: Bool
    var style: DayTimelineBlockStyle = .regular
    var hasComments: Bool = false

    private var cornerRadius: CGFloat { style.cornerRadius(regular: 14) }

    var body: some View {
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(OurDaysTheme.joint, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .clipped()
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .stroke(OurDaysIdentity.me.color, lineWidth: isFocused ? 2 : 0)
            )
            .shadow(color: OurDaysTheme.joint.opacity(isFocused ? 0.35 : 0.12), radius: isFocused ? 8 : 3, x: 0, y: 2)
            .overlay(alignment: .topTrailing) {
                CommentIndicatorDot(isVisible: hasComments, color: OurDaysTheme.onJoint, ringColor: OurDaysTheme.joint)
                    .padding(style == .regular ? 7 : style == .allDay ? 8 : 4)
            }
    }

    @ViewBuilder
    private var content: some View {
        switch style {
        case .regular:
            regularContent
        case .compact:
            compactContent
        case .singleLine:
            singleLineContent
        case .allDay:
            allDayContent
        }
    }

    private var allDayContent: some View {
        HStack(spacing: 6) {
            identityDots
            Text(event.title)
                .font(.caption.weight(.bold))
                .foregroundStyle(OurDaysTheme.onJoint)
                .lineLimit(1)
        }
        .padding(.leading, 10)
        .padding(.trailing, hasComments ? 20 : 10)
        .frame(maxHeight: .infinity)
    }

    /// Dots, title and time range on one line; the title gives way first.
    private var singleLineContent: some View {
        HStack(spacing: 6) {
            identityDots
            Text(event.title)
                .font(.caption.weight(.bold))
                .foregroundStyle(OurDaysTheme.onJoint)
                .lineLimit(1)
            Text(timeText)
                .font(.caption2)
                .foregroundStyle(OurDaysTheme.onJointSecondary)
                .lineLimit(1)
                .fixedSize()
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 1)
    }

    private var identityDots: some View {
        HStack(spacing: -3) {
            Circle().fill(OurDaysIdentity.me.color).frame(width: 8, height: 8)
            Circle().fill(OurDaysIdentity.partner.color).frame(width: 8, height: 8)
        }
        .accessibilityHidden(true)
    }

    /// Two tight lines for a short joint event: the two dots stand in for
    /// the "joint" label in front of the title, then the time.
    private var compactContent: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                identityDots
                Text(event.title)
                    .font(.caption.weight(.bold))
                    .foregroundStyle(OurDaysTheme.onJoint)
                    .lineLimit(1)
            }
            Text(timeText)
                .font(.caption2)
                .foregroundStyle(OurDaysTheme.onJointSecondary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 1)
    }

    private var regularContent: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                identityDots
                Text(settings.strings.jointScheduleLabel)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(OurDaysTheme.onJointSecondary)
                    .lineLimit(1)
            }

            Text(event.title)
                .font(.subheadline.weight(.bold))
                .foregroundStyle(OurDaysTheme.onJoint)
                .lineLimit(2)
                .multilineTextAlignment(.leading)

            Text(detailText)
                .font(.caption2)
                .foregroundStyle(OurDaysTheme.onJointSecondary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
    }

    private var detailText: String {
        if let location = event.location, !location.isEmpty {
            return "\(timeText) · \(location)"
        }
        return timeText
    }

    private var timeText: String {
        EventTimeRangeTextPolicy.text(for: event, strings: settings.strings, timeZone: timeZone)
    }
}
