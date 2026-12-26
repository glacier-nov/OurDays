import SwiftUI

/// Style A, shared by the two supported sizes. The view has no account,
/// calendar, network or storage dependency.
struct PartnerAgendaCard: View {
    enum Size { case small, medium }

    let entry: WidgetAgendaTimeline.Entry
    let size: Size
    let language: AppLanguage
    var referenceDate: Date? = nil

    private var small: Bool { size == .small }
    private var accent: Color { OurDaysIdentity.partner.onTint }

    private func text(_ english: String, _ chinese: String) -> String {
        language == .chinese ? chinese : english
    }

    var body: some View {
        #if AGENDA_EXTENSION
        face(at: referenceDate ?? entry.presentationDate(renderedAt: Date()))
        #else
        if let referenceDate {
            face(at: referenceDate)
        } else {
            TimelineView(.explicit([entry.date] + entry.displayTicks(before: .distantFuture))) { context in
                face(at: entry.presentationDate(renderedAt: max(Date(), context.date)))
            }
        }
        #endif
    }

    private func face(at now: Date) -> some View {
        let identity = entry.faceID(at: now)
        return content(at: now)
            .font(.caption)
            .foregroundStyle(OurDaysTheme.ink)
            .padding(small ? 10 : 13)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(OurDaysTheme.paper)
            .dynamicTypeSize(...DynamicTypeSize.xxLarge)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: entry.spokenSummary(
                at: now, language: language, includePrevious: !small
            )))
            // Replace the label and the complete face together instead of
            // independently transitioning the old and new event subtrees.
            // WidgetKit still chooses when to display each widget's frame.
            .contentTransition(.identity)
            .id(identity)
            .transition(.identity)
            .animation(nil, value: identity)
            .transaction { transaction in
                transaction.animation = nil
                transaction.disablesAnimations = true
            }
    }

    @ViewBuilder
    private func content(at now: Date) -> some View {
        if !entry.isCurrent(at: now) {
            unavailable(.waiting)
        } else if let header = entry.header {
            let clock = WidgetAgendaClock(zone: header.zone, today: now, language: language)
            if small {
                VStack(spacing: 5) {
                    smallHeader(header, clock: clock)
                        .fixedSize(horizontal: false, vertical: true)
                        .layoutPriority(2)
                    ViewThatFits(in: .vertical) {
                        schedule(clock, showCountdown: true).fixedSize(horizontal: false, vertical: true)
                        schedule(clock, showCountdown: false).fixedSize(horizontal: false, vertical: true)
                        // Preserve both endpoints and the next event before compressing a time range.
                        schedule(clock, showCountdown: false, compact: true)
                            .dynamicTypeSize(...DynamicTypeSize.large)
                    }
                }
                // Keep the clock and identity in the same place when a
                // cancellation replaces a full schedule with two short lines.
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            } else {
                HStack(spacing: 12) {
                    mediumHeader(header, clock: clock).frame(width: 102)
                    schedule(clock, showCountdown: true)
                }
            }
        } else if case .unavailable(let reason) = entry.state {
            unavailable(reason)
        }
    }

    private func name(_ header: WidgetAgendaTimeline.Header) -> some View {
        HStack(spacing: 4) {
            Text(String(header.name.suffix(1)))
                .font(.caption.bold())
                .foregroundStyle(accent)
                .frame(width: small ? 21 : 26, height: small ? 21 : 26)
                .background(OurDaysIdentity.partner.tint, in: Circle())
                .overlay(Circle().stroke(OurDaysIdentity.partner.color, lineWidth: 1.5))
                .fixedSize()
                .accessibilityHidden(true)
            Text(header.name).font(small ? .subheadline.bold() : .headline.bold())
        }
    }

    private func digits(_ clock: WidgetAgendaClock) -> some View {
        Text(clock.time(clock.today))
            .font(OurDaysTheme.displayFont(small ? 21 : 27))
            .minimumScaleFactor(small ? 0.47 : 0.43)
            .layoutPriority(1)
    }

    private func smallHeader(_ header: WidgetAgendaTimeline.Header, clock: WidgetAgendaClock) -> some View {
        VStack(spacing: 1) {
            HStack(spacing: 3) {
                name(header)
                Spacer(minLength: 0)
                // Let the clock scale before squeezing out a short name in AM/PM locales.
                digits(clock).frame(maxWidth: 70, alignment: .trailing)
            }
            HStack(spacing: 4) {
                Text(header.city ?? text("Local", "本地时间"))
                Spacer(minLength: 0)
                Text(clock.dateLabel(clock.today)).layoutPriority(1)
            }
            .font(.caption2)
            .dynamicTypeSize(...DynamicTypeSize.xLarge)
            .foregroundStyle(OurDaysTheme.secondaryInk)
        }
        .lineLimit(1)
        .minimumScaleFactor(0.75)
    }

    private func mediumHeader(_ header: WidgetAgendaTimeline.Header, clock: WidgetAgendaClock) -> some View {
        VStack(spacing: 5) {
            name(header)
            Text(header.city ?? text("Local time", "本地时间")).foregroundStyle(OurDaysTheme.secondaryInk)
            digits(clock)
            Text(clock.dateLabel(clock.today)).foregroundStyle(OurDaysTheme.secondaryInk)
        }
        .lineLimit(1)
        .minimumScaleFactor(0.75)
    }

    @ViewBuilder
    private func schedule(_ clock: WidgetAgendaClock, showCountdown: Bool, compact: Bool = false) -> some View {
        switch entry.state {
        case .unavailable(let reason):
            unavailable(reason)
        case .ready(let agenda):
            VStack(alignment: .leading, spacing: compact ? 3 : (small ? 5 : 8)) {
                VStack(alignment: .leading, spacing: 2) {
                    if let current = agenda.current {
                        HStack(spacing: 4) {
                            title(current)
                            if agenda.additionalCount > 0 {
                                Text("+\(agenda.additionalCount)").bold().fixedSize().foregroundStyle(accent)
                            }
                        }
                        interval(current, clock: clock)
                    } else {
                        Text(text("No current event", "暂无日程"))
                            .font(.subheadline.bold())
                            .lineLimit(1).minimumScaleFactor(0.72)
                    }
                    if showCountdown, let remaining = entry.countdown(at: clock.today, language: language) {
                        Text(verbatim: remaining)
                            .font(.caption2)
                            .foregroundStyle(accent)
                            .lineLimit(1)
                            .minimumScaleFactor(0.78)
                    }
                }
                .padding(.horizontal, 7)
                .padding(.vertical, compact ? 3 : (small ? 5 : 8))
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(OurDaysIdentity.partner.tint, in: RoundedRectangle(cornerRadius: 12, style: .continuous))

                upcoming(agenda, clock: clock)
                if !small, agenda.current == nil, let previous = agenda.previous {
                    HStack(spacing: 4) {
                        Text(text("Ended", "上项") + " " + clock.time(previous.end)).layoutPriority(1)
                        Text(previous.title ?? text("Busy", "忙碌"))
                    }
                    .font(.caption2).lineLimit(1).minimumScaleFactor(0.8)
                    .foregroundStyle(OurDaysTheme.secondaryInk)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func title(_ item: WidgetAgendaPolicy.Item) -> some View {
        Text(item.title ?? text("Busy", "忙碌"))
            .font(small ? .subheadline.bold() : .headline)
            .lineLimit(2)
            .minimumScaleFactor(0.8)
    }

    private func interval(_ item: WidgetAgendaPolicy.Item, clock: WidgetAgendaClock) -> some View {
        Text(clock.range(item))
            .font(.caption.weight(.medium))
            .foregroundStyle(accent)
            .lineLimit(2)
            .minimumScaleFactor(0.75)
            .fixedSize(horizontal: false, vertical: small)
            .layoutPriority(1)
    }

    @ViewBuilder
    private func upcoming(_ agenda: WidgetAgendaPolicy.Agenda, clock: WidgetAgendaClock) -> some View {
        switch agenda.upcoming {
        case .event(let next):
            let label = clock.dayLabel(next.start) ?? text("Next", "下项")
            if agenda.current != nil {
                let time = HStack(spacing: 3) {
                    Text(label).foregroundStyle(OurDaysTheme.secondaryInk)
                    Text(clock.time(next.start)).bold()
                }
                let name = Text(next.title ?? text("Busy", "忙碌"))
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 3) {
                        time
                        name
                    }
                    .fixedSize()
                    VStack(alignment: .leading, spacing: 0) {
                        time
                        name
                    }
                }
                .font(.caption2)
                .lineLimit(1)
                .minimumScaleFactor(0.76)
            } else {
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 4) {
                        Text(label).foregroundStyle(OurDaysTheme.secondaryInk).layoutPriority(1)
                        Text(next.title ?? text("Busy", "忙碌")).bold()
                    }
                    .lineLimit(1)
                    .minimumScaleFactor(0.78)
                    Text(clock.range(next, includeDay: false))
                        .lineLimit(2).minimumScaleFactor(0.75)
                }
                .font(.caption)
            }
        case .noneInSevenDays:
            Text(text("No upcoming events in 7 days", "七天内暂无下一项"))
                .font(.caption2).foregroundStyle(OurDaysTheme.secondaryInk)
        case .incomplete:
            Text(text("Upcoming events pending", "下项待同步"))
                .font(.caption2).foregroundStyle(OurDaysTheme.secondaryInk)
        }
    }

    private func unavailable(_ reason: WidgetAgendaPolicy.Unavailable) -> some View {
        return VStack(spacing: 6) {
            if entry.header == nil { Text("OurDays").font(OurDaysTheme.displayFont(17)) }
            Text(reason.message(language)).font(.caption).foregroundStyle(OurDaysTheme.secondaryInk)
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
    }
}

#if DEBUG && !AGENDA_EXTENSION
/// Synthetic only. No preview scene is mounted by the application.
struct PartnerAgendaPreview: View {
    enum Scene {
        case active, overlap, free, overnight, rollback, empty, waiting, expired, longTitle, live
    }

    let size: PartnerAgendaCard.Size
    let scene: Scene
    let language: AppLanguage
    @State private var anchor = Date()

    var body: some View {
        let plan = sample
        Group {
            if scene == .live {
                TimelineView(.explicit(plan.entries.map(\.date))) { context in
                    if let entry = plan.entry(at: max(context.date, Date())) {
                        PartnerAgendaCard(entry: entry, size: size, language: language)
                    }
                }
            } else if let entry = plan.entries.first {
                PartnerAgendaCard(entry: entry, size: size, language: language, referenceDate: entry.date)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
    }

    private var sample: WidgetAgendaTimeline {
        func date(_ iso: String) -> Date { ISO8601DateFormatter().date(from: iso)! }
        func word(_ english: String, _ chinese: String) -> String {
            language == .chinese ? chinese : english
        }
        let london = TimeZone(identifier: "Europe/London")!
        let shanghai = TimeZone(identifier: "Asia/Shanghai")!
        var now = date("2027-01-13T09:30:00Z")
        let name = word("River", "小禾")
        var city = word("Shanghai", "上海")
        var partner = shanghai
        func item(_ title: String, _ start: TimeInterval, _ end: TimeInterval) -> WidgetAgendaPolicy.Item {
            .init(title: title, start: now.addingTimeInterval(start), end: now.addingTimeInterval(end))
        }
        let photo = word("Photography", "城市摄影课")
        let meeting = word("Meeting", "会议")
        let film = word("Screening", "夜间放映")
        var events = [item(photo, -3300, 2700), item(film, 6600, 12600)]
        switch scene {
        case .live:
            now = anchor
            events = [item(meeting, -90, 30), item(photo, -120, 60), item(film, 90, 120)]
        case .overlap:
            events.append(item(meeting, -1800, 900))
        case .free:
            events = [item(photo, -7200, -540), item(film, 6600, 12600)]
        case .overnight:
            now = date("2027-01-13T16:05:00Z")
            events = [item(word("Setup", "布展"), -2100, 1500), item(photo, 28800, 32400)]
        case .rollback:
            now = date("2026-10-25T00:15:00Z")
            partner = london
            city = word("London", "伦敦")
            events = [item(meeting, -300, 3600), item(film, 4200, 7200)]
        case .longTitle:
            city = word("Newcastle upon Tyne", "纽卡斯尔安德莱姆")
            partner = london
            events = [item(word("Photography and urban architecture workshop", "城市摄影与城市建筑专题研讨会"), -3600, 2700),
                      item(word("Evening film screening", "夜间电影放映与交流"), 3300, 6000)]
        case .empty, .waiting, .expired:
            events = []
        case .active:
            break
        }
        let end = now.addingTimeInterval(9 * 86400)
        let snapshot = WidgetAgendaPolicy.Snapshot(
            partnerName: name, coverage: now.addingTimeInterval(-86400)..<end,
            validUntil: scene == .expired ? now : end, items: events
        )
        let source: WidgetAgendaPolicy.Input = scene == .waiting ? .unavailable(.waiting) : .authorized(snapshot)
        return .plan(for: source, at: now, viewerZone: london, activePartnerZone: partner,
                     partnerCity: city, verifiedName: name)
    }
}
#endif
