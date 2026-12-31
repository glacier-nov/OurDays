import SwiftUI
import XCTest

// Hostless tests render the production SwiftUI face, without WidgetKit compositing.
final class AgendaRenderingTests: XCTestCase {
    @MainActor
    func testSyntheticCards() throws {
        let now = try XCTUnwrap(ISO8601DateFormatter().date(from: "2027-01-13T15:50:00Z"))
        let viewer = try XCTUnwrap(TimeZone(identifier: "Europe/London"))
        let zone = try XCTUnwrap(TimeZone(identifier: "Asia/Shanghai"))
        let clock = WidgetAgendaClock(zone: zone, today: now, language: .english)
        print("RENDER_CLOCK", Locale.autoupdatingCurrent.identifier, clock.time(now))
        func item(_ title: String?, _ start: TimeInterval, _ end: TimeInterval) -> WidgetAgendaPolicy.Item {
            .init(title: title, start: now.addingTimeInterval(start), end: now.addingTimeInterval(end))
        }
        func authorized(_ name: String, _ events: [WidgetAgendaPolicy.Item]) -> WidgetAgendaPolicy.Input {
            .authorized(.init(partnerName: name, coverage: now.addingTimeInterval(-86400)..<now.addingTimeInterval(691200),
                              items: events))
        }
        let normal = authorized("River Lee", [item("Studio", -900, 2400), item("Gallery", 3600, 7200)])
        let busy = authorized("林夏", [item(nil, -900, 2400), item(nil, 3600, 7200)])
        let samples: [(String, AppLanguage, WidgetAgendaPolicy.Input, ColorScheme)] = [
            ("active-en", .english, normal, .light),
            ("active-zh", .chinese, authorized("林夏", [item("书法课", -900, 2400), item("夜间放映", 3600, 7200)]), .dark),
            ("gap-zh", .chinese, authorized("林夏", [item("晚餐", -5400, -3600), item("夜间放映", 1200, 4800)]), .light),
            ("long-en", .english, authorized("Alexandra River Taylor", [
                item("Landscape and architectural photography", -300, 94500), item("Exhibition", 96000, 99600)
            ]), .dark),
            ("long-zh", .chinese, authorized("云朵与橘子汽水", [
                item("城市摄影与建筑设计专题研讨会", -300, 94500), item("画展", 96000, 99600)
            ]), .light),
            ("system-light", .english, normal, .light),
            ("system-dark", .english, normal, .dark),
            ("busy-zh", .chinese, busy, .light),
            ("empty-en", .english, authorized("River Lee", []), .light),
            ("restricted-zh", .chinese, .unavailable(.restricted), .dark),
            ("waiting-en", .english, .unavailable(.waiting), .light),
            ("unpaired-en", .english, .unavailable(.unpaired), .dark),
            ("gallery-en", .english, .unavailable(.waiting), .light),
            ("gallery-zh", .chinese, .unavailable(.waiting), .dark)
        ]
        for (label, language, input, scheme) in samples {
            let entry: WidgetAgendaTimeline.Entry
            let reference: Date
            if label.hasPrefix("gallery") {
                let sample = AgendaWidgetEntry.snapshot(isPreview: true, at: now)
                    .resolve(in: nil, renderedAt: now, viewer: viewer, fallback: language)
                entry = sample.entry
                reference = try XCTUnwrap(sample.referenceDate)
                XCTAssertNotNil(entry.header)
            } else {
                let plan = WidgetAgendaTimeline.plan(for: input, at: now, viewerZone: viewer,
                    activePartnerZone: zone, partnerCity: language == .chinese ? "上海" : "Shanghai")
                entry = try XCTUnwrap(plan.entries.first)
                reference = now
                if case .authorized = input { XCTAssertNotNil(entry.header) } else { XCTAssertNil(entry.header) }
            }
            let system = label.hasPrefix("system")
            let background: Color = system ? (scheme == .dark ? .black : .white) : OurDaysTheme.paper
            for size in [PartnerAgendaCard.Size.small, .medium] {
                let small = size == .small
                let width: CGFloat = small ? 158 : 338
                let card = PartnerAgendaCard(entry: entry, size: size, language: language,
                                             referenceDate: reference, usesSystemColors: system)
                    .frame(width: width, height: 158)
                    .background(background)
                    .environment(\.colorScheme, scheme)
                    .environment(\.dynamicTypeSize, label.hasPrefix("long") ? .xxLarge : .large)
                let renderer = ImageRenderer(content: card)
                renderer.scale = 3
                let image = try XCTUnwrap(renderer.uiImage)
                XCTAssertEqual(image.size, CGSize(width: width, height: 158))
                let output = XCTAttachment(data: try XCTUnwrap(image.pngData()), uniformTypeIdentifier: "public.png")
                output.name = "card-\(small ? "small" : "medium")-\(label)"
                output.lifetime = .keepAlways
                add(output)
            }
        }
    }
}
