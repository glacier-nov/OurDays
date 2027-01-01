import SwiftUI

/// Style A, shared by the two supported sizes. The view has no account,
/// calendar, network or storage dependency.
struct PartnerAgendaCard: View {
    enum Size { case small, medium }

    let entry: WidgetAgendaTimeline.Entry
    let size: Size
    let language: AppLanguage
    var referenceDate: Date? = nil
    var usesSystemColors = false

    private var small: Bool { size == .small }
    // In tinted and clear appearances WidgetKit recolors opaque fills and
    // text together. Keep the avatar ring and outline the event instead.
    private var ink: Color { usesSystemColors ? .primary : OurDaysTheme.ink }
    private var secondaryInk: Color { usesSystemColors ? .primary : OurDaysTheme.secondaryInk }
    private var accent: Color { usesSystemColors ? .primary : OurDaysIdentity.partner.onTint }
    private var tint: Color { usesSystemColors ? .clear : OurDaysIdentity.partner.tint }

    private var strings: ShareCalStrings { .init(language: language) }

    var body: some View {
        face(at: referenceDate ?? entry.presentationDate(renderedAt: Date()))
    }

    private func face(at now: Date) -> some View {
        let identity = entry.faceID(at: now)
        return content(at: now)
            .font(.caption)
            .foregroundStyle(ink)
            .padding(small ? 10 : 13)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .dynamicTypeSize(...DynamicTypeSize.xxLarge)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: entry.spokenSummary(
                at: now, language: language, includePrevious: !small
            )))
            // Keep the card mounted across publications and event changes.
            // The key suppresses animation without replacing the whole view.
            .contentTransition(.identity)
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
                        schedule(clock, showCountdown: true, compact: true)
                            .fixedSize(horizontal: false, vertical: true)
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
            Text(MemberAvatarPolicy.initials(from: header.name, fallback: strings.partnerTitle))
                .font(.caption.bold())
                .foregroundStyle(accent)
                .lineLimit(1)
                .minimumScaleFactor(0.5)
                .frame(width: small ? 21 : 26, height: small ? 21 : 26)
                .background(tint, in: Circle())
                .overlay(Circle().stroke(usesSystemColors ? ink : OurDaysIdentity.partner.color, lineWidth: 1.5))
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
                Text(header.city ?? strings.agendaShortLocal)
                Spacer(minLength: 0)
                Text(clock.dateLabel(clock.today)).layoutPriority(1)
            }
            .font(.caption2)
            .dynamicTypeSize(...DynamicTypeSize.xLarge)
            .foregroundStyle(secondaryInk)
        }
        .lineLimit(1)
        .minimumScaleFactor(0.75)
    }

    private func mediumHeader(_ header: WidgetAgendaTimeline.Header, clock: WidgetAgendaClock) -> some View {
        VStack(spacing: 5) {
            name(header)
            Text(header.city ?? strings.agendaLocal).foregroundStyle(secondaryInk)
            digits(clock)
            Text(clock.dateLabel(clock.today)).foregroundStyle(secondaryInk)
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
            let remaining = showCountdown ? entry.countdown(at: clock.today, language: language) : nil
            let inlineCountdown = compact && agenda.current != nil && agenda.additionalCount == 0
            VStack(alignment: .leading, spacing: compact ? 3 : (small ? 5 : 8)) {
                VStack(alignment: .leading, spacing: 2) {
                    if let current = agenda.current {
                        if inlineCountdown, let remaining {
                            ViewThatFits(in: .horizontal) {
                                HStack(spacing: 4) {
                                    title(current)
                                    countdown(remaining)
                                }
                                .fixedSize()
                                VStack(alignment: .leading, spacing: 2) {
                                    title(current)
                                    countdown(remaining)
                                }
                            }
                        } else {
                            HStack(spacing: 4) {
                                title(current)
                                if agenda.additionalCount > 0 {
                                    Text("+\(agenda.additionalCount)").bold().fixedSize().foregroundStyle(accent)
                                }
                            }
                        }
                        interval(current, clock: clock)
                    } else {
                        Text(strings.agendaFree)
                            .font(.subheadline.bold())
                            .lineLimit(1).minimumScaleFactor(0.72)
                    }
                    if !inlineCountdown, let remaining {
                        countdown(remaining)
                    }
                }
                .padding(.horizontal, 7)
                .padding(.vertical, compact ? 3 : (small ? 5 : 8))
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(tint, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay {
                    if usesSystemColors {
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(ink.opacity(0.5), lineWidth: 1)
                    }
                }

                upcoming(agenda, clock: clock)
                if !small, agenda.current == nil, let previous = agenda.previous {
                    HStack(spacing: 4) {
                        Text(strings.agendaPreviousEnd + " " + clock.time(previous.end)).layoutPriority(1)
                        Text(previous.title ?? strings.agendaBusy)
                    }
                    .font(.caption2).lineLimit(1).minimumScaleFactor(0.8)
                    .foregroundStyle(secondaryInk)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func countdown(_ remaining: String) -> some View {
        Text(verbatim: remaining)
            .font(.caption2)
            .foregroundStyle(accent)
            .lineLimit(1)
            .minimumScaleFactor(0.78)
    }

    private func title(_ item: WidgetAgendaPolicy.Item) -> some View {
        Text(item.title ?? strings.agendaBusy)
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
            let label = clock.dayLabel(next.start) ?? strings.agendaNext
            if agenda.current != nil {
                let time = HStack(spacing: 3) {
                    Text(label).foregroundStyle(secondaryInk)
                    Text(clock.time(next.start)).bold()
                }
                let name = Text(next.title ?? strings.agendaBusy)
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
                        Text(label).foregroundStyle(secondaryInk).layoutPriority(1)
                        Text(next.title ?? strings.agendaBusy).bold()
                    }
                    .lineLimit(1)
                    .minimumScaleFactor(0.78)
                    Text(clock.range(next, includeDay: false))
                        .lineLimit(2).minimumScaleFactor(0.75)
                }
                .font(.caption)
            }
        case .noneInSevenDays:
            Text(strings.agendaEmpty)
                .font(.caption2).foregroundStyle(secondaryInk)
        case .incomplete:
            Text(strings.agendaPending)
                .font(.caption2).foregroundStyle(secondaryInk)
        }
    }

    private func unavailable(_ reason: WidgetAgendaPolicy.Unavailable) -> some View {
        return VStack(spacing: 6) {
            if entry.header == nil { Text("OurDays").font(OurDaysTheme.displayFont(17)) }
            Text(reason.message(language)).font(.caption).foregroundStyle(secondaryInk)
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
    }
}
