import SwiftUI

struct DualZoneSettingsLink: View {
    @Environment(SettingsStore.self) private var settings
    @Environment(\.timeZone) private var viewer
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let strings = settings.strings
        let revision = settings.calendarDisplayRevision
        NavigationLink {
            DualZoneSettingsView(revision: revision)
                .id(revision)
        } label: {
            if let zones = settings.calendarDisplayZones(viewer: viewer) {
                TimelineView(.everyMinute) { context in
                    let difference = strings.dualZonesDifference(minutes: zones.differenceInMinutes(at: context.date))
                    if typeSize > .xLarge {
                        VStack(alignment: .leading) {
                            Text(strings.dualZonesTitle)
                            summary(city: zones.partnerCity, difference: difference)
                        }
                    } else {
                        HStack {
                            Text(strings.dualZonesTitle).fixedSize()
                            Spacer()
                            summary(city: zones.partnerCity, difference: difference)
                        }
                    }
                }
            } else {
                LabeledContent(strings.dualZonesTitle, value: strings.dualZonesOff)
            }
        }
        .accessibilityIdentifier("settings-dual-zones")
    }

    private func summary(city: String, difference: String) -> some View {
        HStack(spacing: 4) {
            Text(city).lineLimit(1)
            Text("· \(difference)").layoutPriority(1)
        }
        .foregroundStyle(OurDaysTheme.secondaryInk)
    }
}

private struct DualZoneSettingsView: View {
    @Environment(SettingsStore.self) private var settings
    @Environment(\.timeZone) private var viewer
    @State private var awaitingSelection = false
    let revision: Int

    private var strings: ShareCalStrings { settings.strings }

    // The initial switch is a draft local to this page until a zone is picked.
    private var enabled: Binding<Bool> {
        Binding {
            awaitingSelection || settings.calendarDisplayZones(viewer: viewer) != nil
        } set: { value in
            guard revision == settings.calendarDisplayRevision else { return }
            awaitingSelection = value && settings.calendarDisplay.partnerZone == nil
            settings.calendarDisplay.isEnabled = value && !awaitingSelection
        }
    }

    var body: some View {
        List {
            Section {
                Toggle(strings.dualZonesToggle, isOn: enabled)
                    .accessibilityIdentifier("dual-zones-enabled")
            } footer: {
                Text(strings.dualZonesHelp)
            }
            .listRowBackground(OurDaysTheme.surface)

            if enabled.wrappedValue {
                Section {
                    LabeledContent(strings.dualZonesDevice, value: regionName(viewer))
                    cityField(.viewer, zone: viewer)
                } header: {
                    Text(strings.meTitle).foregroundStyle(OurDaysIdentity.me.color)
                } footer: {
                    Text(strings.dualZonesCityHint)
                }
                .listRowBackground(OurDaysTheme.surface)

                Section {
                    NavigationLink {
                        RegionZonePicker { zone in
                            guard revision == settings.calendarDisplayRevision else { return }
                            settings.calendarDisplay.selectPartnerZone(zone)
                            awaitingSelection = false
                        }
                    } label: {
                        LabeledContent(strings.dualZonesRegion, value: settings.calendarDisplay.partnerZone.map(regionName) ?? strings.dualZonesChoose)
                    }
                    .accessibilityIdentifier("dual-zones-picker")
                    if let zone = settings.calendarDisplay.partnerZone {
                        cityField(.partner, zone: zone)
                    }
                } header: {
                    Text(settings.partnerDisplayName).foregroundStyle(OurDaysIdentity.partner.color)
                } footer: {
                    if settings.calendarDisplay.partnerZone == nil {
                        Text(strings.dualZonesChooseHint)
                    }
                }
                .listRowBackground(OurDaysTheme.surface)

                if let zones = settings.calendarDisplayZones(viewer: viewer) {
                    Section(strings.dualZonesPreview) {
                        TimelineView(.everyMinute) { context in
                            VStack(spacing: 10) {
                                HStack {
                                    clock(zones.viewerCity, zones.viewer, .me, context.date)
                                    Divider()
                                    clock(zones.partnerCity, zones.partner, .partner, context.date)
                                }
                                Text(previewNote(zones, at: context.date))
                                    .font(.footnote)
                                    .foregroundStyle(OurDaysTheme.secondaryInk)
                            }
                        }
                    }
                    .listRowBackground(OurDaysTheme.surface)
                }
            }
        }
        .listSectionSpacing(20)
        .ourDaysListBackground()
        .ourDaysReadableWidth()
        .scrollDismissesKeyboard(.interactively)
        .navigationTitle(strings.dualZonesTitle)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
    }

    private func city(_ zone: TimeZone) -> String {
        CalendarDisplayPreferences.representativeCity(for: zone, locale: settings.appLanguage.locale)
    }

    private func regionName(_ zone: TimeZone) -> String {
        city(zone) + " · " + CalendarDisplayPreferences.utcOffset(for: zone, at: .now)
    }

    private func cityField(_ member: CalendarDisplayPreferences.Member, zone: TimeZone) -> some View {
        let name = Binding(
            get: { settings.calendarDisplay[member, zone] },
            set: {
                guard revision == settings.calendarDisplayRevision else { return }
                settings.calendarDisplay[member, zone] = $0
            }
        )
        return LabeledContent(strings.dualZonesCity) {
            HStack(spacing: 0) {
                TextField(strings.dualZonesCity, text: name, prompt: Text(city(zone)))
                    .multilineTextAlignment(.trailing)
                    .accessibilityIdentifier(member == .viewer ? "dual-city-viewer" : "dual-city-partner")
                if !name.wrappedValue.isEmpty {
                    Button {
                        name.wrappedValue = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.borderless)
                    .foregroundStyle(OurDaysTheme.secondaryInk)
                    .accessibilityLabel(strings.dualZonesClear)
                }
            }
        }
    }

    private func clock(_ city: String, _ zone: TimeZone, _ member: OurDaysIdentity, _ now: Date) -> some View {
        let day = Date.FormatStyle(locale: settings.appLanguage.locale, timeZone: zone)
            .month(.abbreviated).day().weekday(.abbreviated)
        return VStack(spacing: 4) {
            Text(city).font(.subheadline.bold()).lineLimit(1).foregroundStyle(member.color)
            Text(now.formatted(Date.FormatStyle(date: .omitted, time: .shortened, timeZone: zone)))
                .font(.title2.bold()).monospacedDigit().minimumScaleFactor(0.65).lineLimit(1)
            Text(now.formatted(day)).font(.footnote).foregroundStyle(OurDaysTheme.secondaryInk)
        }
        .frame(maxWidth: .infinity)
    }

    private func previewNote(_ zones: CalendarDisplayZones, at now: Date) -> String {
        if zones.viewer.identifier == zones.partner.identifier && zones.viewerCity == zones.partnerCity {
            return strings.dualZonesSameCity
        }
        if ZonedDayTimeline(containing: now, viewer: zones.viewer, partner: zones.partner)?.sharesScale == true {
            return strings.dualZonesSharedScale
        }
        return strings.dualZonesDifference(minutes: zones.differenceInMinutes(at: now))
    }
}

private struct RegionZonePicker: View {
    @Environment(SettingsStore.self) private var settings
    @Environment(\.dismiss) private var dismiss
    let select: (TimeZone) -> Void

    private static let regions = Dictionary(
        grouping: TimeZone.knownTimeZoneIdentifiers.compactMap { TimeZone(identifier: $0) }
    ) { String($0.identifier.prefix { $0 != "/" }) }

    var body: some View {
        List {
            ForEach(Self.regions.keys.sorted(), id: \.self) { region in
                Section(settings.strings.dualZonesGroup(region)) {
                    ForEach(Self.regions[region] ?? [], id: \.identifier) { zone in
                        Button {
                            select(zone)
                            dismiss()
                        } label: {
                            HStack {
                                VStack(alignment: .leading) {
                                    Text(CalendarDisplayPreferences.representativeCity(for: zone, locale: settings.appLanguage.locale))
                                    Text(zone.identifier).font(.caption).foregroundStyle(OurDaysTheme.secondaryInk)
                                }
                                Spacer()
                                Text(CalendarDisplayPreferences.utcOffset(for: zone, at: .now))
                                    .font(.subheadline).monospacedDigit()
                                if settings.calendarDisplay.partnerZone == zone {
                                    Image(systemName: "checkmark")
                                        .foregroundStyle(OurDaysIdentity.me.color)
                                }
                            }
                            .foregroundStyle(OurDaysTheme.ink)
                        }
                        .accessibilityIdentifier("dual-zone-" + zone.identifier)
                    }
                }
                .listRowBackground(OurDaysTheme.surface)
            }
        }
        .ourDaysListBackground()
        .ourDaysReadableWidth()
        .navigationTitle(settings.strings.dualZonesRegion)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
    }
}
