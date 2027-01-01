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
                LabeledContent(strings.dualZonesTitle, value: inactiveSummary)
            }
        }
        .accessibilityIdentifier("settings-dual-zones")
    }

    private var inactiveSummary: String {
        guard settings.calendarDisplay.isEnabled else { return settings.strings.dualZonesOff }
        return settings.partnerShareOwnerID != nil
            ? settings.strings.dualZonesWaiting : settings.strings.dualZonesNoneChosen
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
    @Environment(AppServices.self) private var services
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var isReminding = false
    @State private var reminderError: String?
    let revision: Int

    private var strings: ShareCalStrings { settings.strings }

    private var enabled: Binding<Bool> {
        Binding {
            settings.calendarDisplay.isEnabled
        } set: { value in
            guard revision == settings.calendarDisplayRevision else { return }
            settings.calendarDisplay.isEnabled = value
        }
    }

    /// From here on my profile is uploaded, so what it says about my zone matters even
    /// before the partner accepts.
    private var hasStartedPairing: Bool {
        PairingSettingsPolicy.status(
            hasStartedPairing: settings.hasStartedPairing,
            outgoingParticipantIDs: settings.outgoingShareParticipantIDs,
            incomingOwnerID: settings.displayedIncomingOwnerID
        ) != .notPaired
    }

    private var followsDevice: Binding<Bool> {
        Binding {
            settings.ownZoneMode == .following
        } set: { value in
            guard revision == settings.calendarDisplayRevision, value != (settings.ownZoneMode == .following) else { return }
            settings.setOwnZoneMode(value ? .following : .off)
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

            if hasStartedPairing || enabled.wrappedValue {
                ownSection
            }

            if enabled.wrappedValue {
                Section {
                    if settings.partnerShareOwnerID != nil {
                        TimelineView(.everyMinute) { context in
                            syncRow(settings.calendarDisplay.partnerZoneStatus(now: context.date), now: context.date)
                        }
                    }
                    NavigationLink {
                        RegionZonePicker(selected: settings.calendarDisplay.partnerZone, member: .partner) { zone in
                            guard revision == settings.calendarDisplayRevision else { return }
                            settings.calendarDisplay.selectPartnerZone(zone)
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
                    if settings.partnerShareOwnerID != nil {
                        TimelineView(.everyMinute) { context in
                            syncNote(settings.calendarDisplay.partnerZoneStatus(now: context.date))
                        }
                    } else if settings.calendarDisplay.partnerZone == nil {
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

    private var ownSection: some View {
        let section = OwnZoneSection(
            pairingStarted: hasStartedPairing, hasReader: settings.hasOwnZoneReader, mode: settings.ownZoneMode,
            reportedIdentifier: settings.ownZoneReportState.reportedIdentifier
        )
        return Section {
            if section.offersSync {
                Toggle(strings.dualZonesFollowDevice, isOn: followsDevice)
                    .accessibilityIdentifier("dual-zones-follow-system")
            }
            if section.offersFixedZone {
                let shown = section.shownIdentifier
                let shownZone = shown.flatMap { TimeZone(identifier: $0) }
                NavigationLink {
                    RegionZonePicker(selected: section.fixedIdentifier.flatMap { TimeZone(identifier: $0) }, member: .viewer) { zone in
                        guard revision == settings.calendarDisplayRevision,
                              settings.ownZoneMode != .pinned(zone.identifier) else { return }
                        settings.setOwnZoneMode(.pinned(zone.identifier))
                    }
                } label: {
                    LabeledContent(strings.dualZonesSeenByPartner,
                                   value: shownZone.map(regionName) ?? shown ?? strings.dualZonesOwnNotShared)
                }
                .accessibilityIdentifier("dual-zones-own-pin")
                LabeledContent(strings.dualZonesThisDevice, value: regionName(viewer))
                if section.offersTurnOff {
                    Button(role: .destructive) {
                        guard revision == settings.calendarDisplayRevision else { return }
                        settings.setOwnZoneMode(.off)
                    } label: {
                        Text(strings.dualZonesTurnOff).foregroundStyle(OurDaysTheme.destructive)
                    }
                    .accessibilityIdentifier("dual-zones-turn-off")
                }
            } else {
                LabeledContent(strings.dualZonesRegion, value: regionName(viewer))
            }
            if enabled.wrappedValue {
                cityField(.viewer, zone: viewer)
            }
        } header: {
            Text(strings.meTitle).foregroundStyle(OurDaysIdentity.me.color)
        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                if let note = strings.dualZonesOwnNote(section) {
                    Text(note)
                }
                if enabled.wrappedValue {
                    Text(strings.dualZonesCityHint)
                }
            }
        }
        .listRowBackground(OurDaysTheme.surface)
    }

    private func syncRow(_ status: PartnerZoneStatus, now: Date) -> some View {
        let layout = typeSize > .xLarge
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
            : AnyLayout(HStackLayout(spacing: 8))
        return layout {
            Text(strings.dualZonesSync)
            if typeSize <= .xLarge { Spacer(minLength: 8) }
            HStack(spacing: 10) {
                HStack(spacing: 6) {
                    if case .synced = status {
                        Circle().fill(.green).frame(width: 8, height: 8).accessibilityHidden(true)
                    }
                    Text(statusText(status, now: now)).foregroundStyle(OurDaysTheme.secondaryInk)
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("dual-zones-sync-status")
                statusAction(status, now: now)
                    .buttonStyle(.borderless)
                    .tint(OurDaysIdentity.me.color)
            }
        }
    }

    private func statusText(_ status: PartnerZoneStatus, now: Date) -> String {
        switch status {
        case .synced(let reportedAt): strings.dualZonesSynced(reportedAt: reportedAt, now: now)
        case .overridden: strings.dualZonesOverridden
        case .notSynced(.stopped): strings.dualZonesPartnerStopped
        case .notSynced: strings.dualZonesNotSynced
        }
    }

    @ViewBuilder
    private func statusAction(_ status: PartnerZoneStatus, now: Date) -> some View {
        if case .overridden = status {
            Button(strings.dualZonesRestore) {
                guard revision == settings.calendarDisplayRevision else { return }
                settings.calendarDisplay.restorePartnerSync()
            }
            .accessibilityIdentifier("dual-zones-restore")
        }
        switch status.reminder(mutualSharing: settings.hasOwnZoneReader) {
        case nil:
            EmptyView()
        case .shareSheet:
            ShareLink(item: strings.dualZonesShareMessage(
                appStoreURL: PairingInviteMessagePolicy.anyRegionAppStoreURL.absoluteString
            )) {
                Text(strings.dualZonesRemind)
            }
            .accessibilityIdentifier("dual-zones-remind")
        case .push:
            let reminded = settings.zoneSyncReminderSentAt.map { PartnerNudgePolicy.isSameReminderDay($0, now) } ?? false
            Button {
                remindPartner()
            } label: {
                if isReminding {
                    ProgressView()
                } else {
                    Text(reminded ? strings.dualZonesReminded : strings.dualZonesRemind)
                }
            }
            .disabled(isReminding || reminded || services.cloudKitIfAvailable == nil)
            .accessibilityIdentifier("dual-zones-remind")
        }
    }

    private func syncNote(_ status: PartnerZoneStatus) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            if let note = strings.dualZonesSyncNote(status, manual: settings.calendarDisplay.manualPartnerZone, city: city) {
                Text(note)
            }
            if let reminderError, case .notSynced = status {
                Text(reminderError).foregroundStyle(OurDaysTheme.destructive)
            }
        }
    }

    private func remindPartner() {
        guard revision == settings.calendarDisplayRevision, !isReminding,
              let cloudKit = services.cloudKitIfAvailable,
              let partnerID = settings.partnerShareOwnerID else { return }
        isReminding = true
        reminderError = nil
        Task {
            let now = Date.now
            let result = await cloudKit.sendTimeZoneSyncReminder(partnerMemberID: partnerID, now: now)
            isReminding = false
            // Unpaired or paired with someone else while it was sent.
            guard revision == settings.calendarDisplayRevision else { return }
            switch result {
            case .sent, .alreadySentToday: settings.zoneSyncReminderSentAt = now
            case .failed(let error): reminderError = CloudKitSharingFailureMessage.userFacingMessage(for: error)
            }
        }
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

// Keep indexing and filtering off the main actor, but cancel with the view's task.
private func pickerWork<Result: Sendable>(_ operation: @escaping @Sendable () -> Result) async -> Result {
    let work = Task.detached(priority: .userInitiated) { operation() }
    return await withTaskCancellationHandler {
        await work.value
    } onCancel: {
        work.cancel()
    }
}

private struct RegionZonePicker: View {
    @Environment(SettingsStore.self) private var settings
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var systemIndex: ZoneSearchIndex?
    @State private var searchIndex: ZoneSearchIndex?
    @State private var indexedSection = 0
    @State private var query = ""
    @FocusState private var searchFocused: Bool
    let selected: TimeZone?
    /// Whose zone is chosen; decides which saved city names keep their spelling listed.
    let member: CalendarDisplayPreferences.Member
    let select: (TimeZone) -> Void

    private var strings: ShareCalStrings { settings.strings }
    private var term: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        ZStack {
            if let systemIndex {
                TimelineView(.everyMinute) { context in
                    // Keep the underlying list in place so clearing search restores the same viewport.
                    ZStack {
                        browse(systemIndex.sections, at: context.date)
                            .opacity(term.isEmpty ? 1 : 0)
                            .allowsHitTesting(term.isEmpty)
                            .accessibilityHidden(!term.isEmpty)
                        if !term.isEmpty {
                            // UTC offsets and exact zone IDs need no aliases. Keep the same
                            // results view when the full index arrives to preserve its scroll position.
                            if searchIndex != nil || systemIndex.systemResults(for: term, at: context.date) != nil {
                                ZoneSearchResults(index: searchIndex ?? systemIndex, query: term,
                                                  date: context.date, strings: strings, row: row(_:at:))
                            } else {
                                ProgressView()
                            }
                        }
                    }
                }
            } else {
                ProgressView()
            }
        }
        .ourDaysReadableWidth()
        .navigationTitle(strings.dualZonesRegion)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always),
                    prompt: Text(strings.dualZonesSearch))
        .searchFocused($searchFocused)
        .autocorrectionDisabled()
        .textInputAutocapitalization(.never)
        .task(id: settings.appLanguage) {
            systemIndex = nil
            searchIndex = nil
            let language = settings.appLanguage
            let preferences = settings.calendarDisplay
            let system = await pickerWork { [selected, member] in
                var identifiers = TimeZone.knownTimeZoneIdentifiers
                if let saved = selected?.identifier, !identifiers.contains(saved) {
                    identifiers.append(saved)
                }
                let zones = preferences.selectableZones(identifiers, selected: selected, for: member)
                return ZoneSearchIndex(zones: zones, language: language)
            }
            guard !Task.isCancelled else { return }
            // The index disappears during search. Keep its cursor with the browsing page.
            let selectedID = selected?.identifier
            indexedSection = system.sections.firstIndex { section in
                section.rows.contains { $0.id == selectedID }
            } ?? 0
            systemIndex = system

            // Browsing never waits for aliases. Only publish complete search results.
            let complete = await pickerWork { system.addingCities(Self.loadCities()) }
            guard !Task.isCancelled else { return }
            searchIndex = complete
        }
    }

    private nonisolated static func loadCities() -> String {
        guard let url = Bundle.main.url(forResource: "ZoneCities", withExtension: "tsv"),
              let text = try? String(contentsOf: url, encoding: .utf8) else { return "" }
        return text
    }

    private func browse(_ sections: [ZoneSearchIndex.Section], at date: Date) -> some View {
        ScrollViewReader { proxy in
            List {
                ForEach(sections) { section in
                    Section(section.id) {
                        ForEach(section.rows) { item in
                            row(item, at: date)
                        }
                    }
                    .listRowBackground(OurDaysTheme.surface)
                }
            }
            .ourDaysListBackground()
            .scrollIndicators(.hidden)
            .padding(.trailing, ZoneLetterIndex.width)
            .background(OurDaysTheme.paper)
            .overlay(alignment: .trailing) {
                if term.isEmpty && !sections.isEmpty {
                    ZoneLetterIndex(sections: sections, label: strings.dualZonesIndex, current: $indexedSection,
                                    searchFocused: searchFocused) { section in
                        if let first = section.rows.first {
                            proxy.scrollTo(first.id, anchor: .top)
                        }
                    }
                    .frame(width: ZoneLetterIndex.width)
                    .padding(.vertical, 8)
                }
            }
            .task {
                guard let saved = selected else { return }
                await Task.yield()
                if !Task.isCancelled { proxy.scrollTo(saved.identifier, anchor: .center) }
            }
        }
    }

    private func row(_ item: ZoneSearchIndex.Row, at date: Date) -> some View {
        let isSelected = selected?.identifier == item.id
        let layout = typeSize > .xLarge
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
            : AnyLayout(HStackLayout(spacing: 8))
        return Button {
            select(item.zone)
            dismiss()
        } label: {
            layout {
                VStack(alignment: .leading, spacing: 3) {
                    Text(item.city)
                    Text(item.id).font(.caption).foregroundStyle(OurDaysTheme.secondaryInk)
                    if let match = item.match {
                        Text(strings.dualZonesMatch(match)).font(.subheadline).foregroundStyle(OurDaysIdentity.me.color)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                HStack(spacing: 6) {
                    Text(CalendarDisplayPreferences.utcOffset(for: item.zone, at: date))
                        .font(.subheadline).monospacedDigit()
                    if isSelected {
                        Image(systemName: "checkmark").foregroundStyle(OurDaysIdentity.me.color)
                            .accessibilityHidden(true)
                    }
                }
                .fixedSize(horizontal: !typeSize.isAccessibilitySize, vertical: true)
            }
            .foregroundStyle(OurDaysTheme.ink)
            .padding(.vertical, 2)
            .contentShape(Rectangle())
        }
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier("dual-zone-" + item.id)
    }
}

private struct ZoneSearchResults<Row: View>: View {
    let index: ZoneSearchIndex
    let query: String
    let date: Date
    let strings: ShareCalStrings
    let row: (ZoneSearchIndex.Row, Date) -> Row
    @State private var results: [ZoneSearchIndex.Row] = []
    @State private var displayedRequest: ZoneSearchIndex.Request?
    @State private var displayedDate = Date.now

    var body: some View {
        let request = ZoneSearchIndex.Request(query: query, at: date)
        // Keep offset-filtered rows on the same instant as the filter until it refreshes.
        let rowDate = displayedRequest?.minute == nil ? date : displayedDate
        ZStack {
            OurDaysTheme.paper
            if displayedRequest == request && results.isEmpty {
                ContentUnavailableView {
                    Label(strings.dualZonesNoMatches, systemImage: "magnifyingglass")
                }
            } else if !results.isEmpty {
                List(results) { item in
                    row(item, rowDate).listRowBackground(OurDaysTheme.surface)
                }
                .id(displayedRequest?.query)
                .ourDaysListBackground()
                .scrollDismissesKeyboard(.interactively)
                // Keep the last frame stable during typing, but never allow stale selections.
                .disabled(displayedRequest != request)
                .allowsHitTesting(displayedRequest == request)
                .accessibilityHidden(displayedRequest != request)
            }
        }
        .task(id: request) {
            let matches = await pickerWork { [index, query, date] in
                index.results(for: query, at: date)
            }
            guard !Task.isCancelled else { return }
            results = matches
            displayedDate = date
            displayedRequest = request
        }
    }
}

private struct ZoneLetterIndex: View {
    static let width: CGFloat = 32
    let sections: [ZoneSearchIndex.Section]
    let label: String
    @Binding var current: Int
    let searchFocused: Bool
    let jump: (ZoneSearchIndex.Section) -> Void
    @GestureState private var touching: Int?

    private func sectionIndex(at y: CGFloat, step: CGFloat) -> Int {
        min(max(0, Int(y / max(1, step))), sections.count - 1)
    }

    var body: some View {
        GeometryReader { geometry in
            let step = min(24, geometry.size.height / CGFloat(sections.count))
            let height = step * CGFloat(sections.count)
            let visible = !searchFocused || step >= 14
            VStack(spacing: 0) {
                ForEach(sections.indices, id: \.self) { i in
                    Text(sections[i].id)
                        .font(.system(size: min(12, step * 0.8), weight: .bold))
                        .foregroundStyle(touching == i ? OurDaysTheme.paper : OurDaysIdentity.me.color)
                        .frame(width: min(step, 22), height: min(step, 22))
                        .background(touching == i ? OurDaysIdentity.me.color : Color.clear, in: Circle())
                        .frame(width: geometry.size.width, height: step)
                }
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .updating($touching) { value, state, _ in
                    state = sectionIndex(at: value.location.y, step: step)
                }
                .onEnded { value in
                    // A quick tap can finish before a gesture-state change is rendered.
                    let i = sectionIndex(at: value.location.y, step: step)
                    current = i
                    jump(sections[i])
                }
            )
            .onChange(of: touching) { _, i in
                guard let i, sections.indices.contains(i) else { return }
                current = i
                jump(sections[i])
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(label)
            .accessibilityValue(sections[min(current, sections.count - 1)].id)
            .accessibilityIdentifier("dual-zone-index")
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: current = min(current + 1, sections.count - 1)
                case .decrement: current = max(current - 1, 0)
                @unknown default: return
                }
                jump(sections[current])
            }
            .overlay(alignment: .topTrailing) {
                if let i = touching, sections.indices.contains(i) {
                    bubble(sections[i])
                        .offset(x: -geometry.size.width,
                                y: max(0, min(height - 48, (CGFloat(i) + 0.5) * step - 24)))
                        .allowsHitTesting(false)
                }
            }
            .opacity(visible ? 1 : 0)
            .allowsHitTesting(visible)
            .accessibilityHidden(!visible)
            .frame(height: geometry.size.height)
        }
    }

    private func bubble(_ section: ZoneSearchIndex.Section) -> some View {
        HStack(spacing: 8) {
            Text(section.id).font(.title.bold())
            Text(section.rows.prefix(2).map(\.city).joined(separator: " · "))
                .font(.caption.bold()).lineLimit(1).frame(maxWidth: 132)
        }
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
        .padding(.horizontal, 14)
        .frame(height: 48)
        .fixedSize()
        .foregroundStyle(OurDaysIdentity.me.onTint)
        .background(OurDaysIdentity.me.tint, in: Capsule())
        .shadow(color: .black.opacity(0.15), radius: 5, y: 2)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("dual-zone-bubble")
    }
}
