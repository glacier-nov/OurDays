import SwiftUI
import UIKit
import XCTest

// Compile the extension's generated card, including its non-TimelineView path.
// Freeze the countdown so two renders can be compared within the same run.
final class CardRenderingTests: XCTestCase {
    @MainActor
    func testSmallHeaderStaysInPlaceWhenScheduleIsCancelled() throws {
        let store = WidgetAgendaStore(directory: FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString))
        defer { try? FileManager.default.removeItem(at: store.directory) }
        let now = Date(timeIntervalSince1970: 1_800_000_015)
        @MainActor
        func render(_ scenario: WidgetLab.Scenario, _ type: DynamicTypeSize) throws -> (Data, Data) {
            try WidgetLab.apply(scenario, to: store, at: now)
            let plan = store.read(at: now, viewer: .current, fallback: .english)
            let frame = try XCTUnwrap(AgendaShared.schedule(plan).frames.first)
            let entry = frame.resolve(in: store, renderedAt: now, viewer: .current, fallback: .english).entry
            guard case .ready(let agenda) = entry.state else { throw Failure.unavailable }
            XCTAssertEqual(agenda.current == nil, scenario == .cancel)
            let card = PartnerAgendaCard(entry: entry, size: .small, language: .english, referenceDate: now)
                .frame(width: 158, height: 158)
                .environment(\.dynamicTypeSize, type)
            let renderer = ImageRenderer(content: card)
            renderer.scale = 2
            let image = try XCTUnwrap(renderer.uiImage)
            let top = try XCTUnwrap(image.cgImage?.cropping(to: CGRect(x: 0, y: 0, width: 316, height: 92)))
            return (try XCTUnwrap(UIImage(cgImage: top).pngData()), try XCTUnwrap(image.pngData()))
        }
        for type in [DynamicTypeSize.large, .xxLarge] {
            let active = try render(.start, type)
            let empty = try render(.cancel, type)
            XCTAssertEqual(active.0, empty.0)
            XCTAssertNotEqual(active.1, empty.1)
        }
    }

    private enum Failure: Error { case unavailable }

    @MainActor
    func testReviewCardsAtLongDurationMidnightGapAndLargeType() throws {
        let zone = try XCTUnwrap(TimeZone(identifier: "Asia/Shanghai"))
        let now = try XCTUnwrap(ISO8601DateFormatter().date(from: "2027-01-13T15:50:00Z"))
        func item(_ title: String, _ from: TimeInterval, _ to: TimeInterval) -> WidgetAgendaPolicy.Item {
            .init(title: title, start: now.addingTimeInterval(from), end: now.addingTimeInterval(to))
        }
        let cases: [(String, AppLanguage, [WidgetAgendaPolicy.Item], String)] = [
            ("active", .chinese, [item("城市摄影与建筑设计专题研讨会", -900, 94500)], "还剩 1 天 2 小时"),
            ("gap", .chinese, [item("晚餐", -5400, -3600), item("夜间放映", 1200, 4800)], "还有 20 分钟"),
            ("large", .english, [item("Studio", -300, 3900), item("Gallery", 7200, 9000)], "Left 1 hr 5 min")
        ]
        for (label, language, events, expected) in cases {
            let end = now.addingTimeInterval(8 * 86400)
            let snapshot = WidgetAgendaPolicy.Snapshot(
                partnerName: language == .chinese ? "小禾" : "River",
                coverage: now.addingTimeInterval(-86400)..<end, validUntil: end, items: events
            )
            let plan = WidgetAgendaTimeline.plan(for: .authorized(snapshot), at: now, viewerZone: .current,
                                                 activePartnerZone: zone, partnerCity: language == .chinese ? "上海" : "Shanghai")
            let entry = try XCTUnwrap(plan.entries.first)
            XCTAssertEqual(entry.countdown(at: now, language: language), expected)
            for size in [PartnerAgendaCard.Size.small, .medium] {
                let small = size == .small
                let width: CGFloat = small ? 158 : 338
                let card = PartnerAgendaCard(entry: entry, size: size, language: language, referenceDate: now)
                    .frame(width: width, height: 158)
                    .environment(\.colorScheme, label == "active" ? .dark : .light)
                    .environment(\.dynamicTypeSize, label == "large" ? .xxLarge : .large)
                let renderer = ImageRenderer(content: card)
                renderer.scale = 2
                let image = try XCTUnwrap(renderer.uiImage)
                XCTAssertEqual(image.size, CGSize(width: width, height: 158))
                let attachment = XCTAttachment(data: try XCTUnwrap(image.pngData()), uniformTypeIdentifier: "public.png")
                attachment.name = "review-\(small ? "small" : "medium")-\(label)"
                attachment.lifetime = .keepAlways
                add(attachment)
            }
        }
    }

    @MainActor
    func testBothSizesForTheCalendarExample() throws {
        let viewer = try XCTUnwrap(TimeZone(identifier: "Europe/London"))
        let zone = try XCTUnwrap(TimeZone(identifier: "Asia/Shanghai"))
        let now = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-01-13T14:45:00Z"))
        let end = now.addingTimeInterval(8 * 86400)
        func item(_ title: String, _ minutes: TimeInterval) -> WidgetAgendaPolicy.Item {
            let start = now.addingTimeInterval(minutes * 60)
            return .init(title: title, start: start, end: start.addingTimeInterval(3600))
        }
        let snapshot = WidgetAgendaPolicy.Snapshot(
            partnerName: "小满", coverage: now.addingTimeInterval(-86400)..<end, validUntil: end,
            items: [item("钢琴课", -15), item("一起看电影", 60), item("整理相册", 165)]
        )
        let plan = WidgetAgendaTimeline.plan(for: .authorized(snapshot), at: now, viewerZone: viewer,
                                             activePartnerZone: zone, partnerCity: "上海")
        let entry = try XCTUnwrap(plan.entries.first)
        XCTAssertEqual(entry.countdown(at: now, language: .chinese), "还剩 45 分钟")
        for size in [PartnerAgendaCard.Size.small, .medium] {
            let small = size == .small
            let width: CGFloat = small ? 158 : 338
            let card = PartnerAgendaCard(entry: entry, size: size, language: .chinese, referenceDate: now)
                .frame(width: width, height: 158)
                .environment(\.colorScheme, .light)
                .environment(\.locale, Locale(identifier: "zh_CN"))
                .environment(\.dynamicTypeSize, .large)
            let renderer = ImageRenderer(content: card)
            renderer.scale = 3
            let image = try XCTUnwrap(renderer.uiImage)
            XCTAssertEqual(image.size, CGSize(width: width, height: 158))
            let attachment = XCTAttachment(data: try XCTUnwrap(image.pngData()), uniformTypeIdentifier: "public.png")
            attachment.name = "review-\(small ? "small" : "medium")-example"
            attachment.lifetime = .keepAlways
            add(attachment)
        }
    }

    @MainActor
    func testPreviouslyRenderedFramesLoseTheirContentOnEveryAccessChange() throws {
        let store = WidgetAgendaStore(directory: FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString))
        defer { try? FileManager.default.removeItem(at: store.directory) }
        let start = Date(timeIntervalSince1970: 1_800_000_015)
        let now = start.addingTimeInterval(8)
        for size in [PartnerAgendaCard.Size.small, .medium] {
            @MainActor
            func pixels(_ frame: WidgetAgendaStore.Frame) throws -> Data {
                let content = frame.resolve(in: store, renderedAt: now, viewer: .current, fallback: .english)
                let card = PartnerAgendaCard(entry: content.entry, size: size, language: content.language,
                                             referenceDate: content.entry.date)
                    .frame(width: size == .small ? 158 : 338, height: 158)
                let renderer = ImageRenderer(content: card)
                renderer.scale = 2
                return try XCTUnwrap(renderer.uiImage?.pngData())
            }
            let neutral = try pixels(.placeholder(at: now))
            for action in [WidgetLab.Scenario.cancel, .busy, .hide, .unpair, .replace] {
                try WidgetLab.apply(.start, to: store, at: start)
                let old = store.read(at: start, viewer: .current, fallback: .english)
                let frames = AgendaShared.schedule(old).frames.filter { $0.publication != nil }
                XCTAssertFalse(frames.isEmpty)
                for frame in frames { XCTAssertNotEqual(try pixels(frame), neutral) }
                try WidgetLab.apply(action, to: store, at: now)
                for frame in frames { XCTAssertEqual(try pixels(frame), neutral) }
            }
        }
    }

    @MainActor
    func testSmallAndMediumClockAndWithdrawal() async throws {
        let store = WidgetAgendaStore(directory: FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString))
        defer { try? FileManager.default.removeItem(at: store.directory) }
        let viewer = try XCTUnwrap(TimeZone(identifier: "Europe/London"))
        let start = Date(timeIntervalSince1970: 1_800_000_017)
        func frames() -> [WidgetAgendaStore.Frame] {
            AgendaShared.schedule(store.read(at: start, viewer: viewer, fallback: .english)).frames
        }

        for size in [PartnerAgendaCard.Size.small, .medium] {
            let small = size == .small
            let width: CGFloat = small ? 158 : 338
            @MainActor
            func render(_ frame: WidgetAgendaStore.Frame, _ label: String) throws -> Data {
                let value = frame.resolve(in: store, renderedAt: start, viewer: viewer, fallback: .english)
                let card = PartnerAgendaCard(entry: value.entry, size: size, language: value.language,
                                             referenceDate: value.entry.date)
                    .frame(width: width, height: 158)
                    .environment(\.colorScheme, .light)
                    .environment(\.dynamicTypeSize, .large)
                let renderer = ImageRenderer(content: card)
                renderer.scale = 2
                let image = try XCTUnwrap(renderer.uiImage)
                XCTAssertEqual(image.size, CGSize(width: width, height: 158))
                let png = try XCTUnwrap(image.pngData())
                let attachment = XCTAttachment(data: png, uniformTypeIdentifier: "public.png")
                attachment.name = "card-\(small ? "small" : "medium")-\(label)"
                attachment.lifetime = .keepAlways
                add(attachment)
                return png
            }

            try WidgetLab.apply(.start, to: store, at: start)
            let active = frames()
            let first = try XCTUnwrap(active.first)
            let next = try XCTUnwrap(active.first { $0.date == start.addingTimeInterval(60) })
            let end = try XCTUnwrap(active.last)
            let titles = try render(first, "active")
            let changed = try render(next, "next")
            let expired = try render(end, "expired")
            XCTAssertNotEqual(titles, changed)
            XCTAssertNotEqual(changed, expired)

            try WidgetLab.apply(.local, to: store, at: start)
            let local = try render(XCTUnwrap(frames().first), "local")
            try WidgetLab.apply(.custom, to: store, at: start)
            let custom = try render(XCTUnwrap(frames().first), "custom")
            XCTAssertNotEqual(titles, local)
            XCTAssertNotEqual(local, custom)
            try WidgetLab.apply(.local, to: store, at: start)
            XCTAssertEqual(try render(XCTUnwrap(frames().first), "local-again"), local)

            try WidgetLab.apply(.busy, to: store, at: start)
            let busy = try render(XCTUnwrap(frames().first), "busy")
            XCTAssertNotEqual(local, busy)
            try WidgetLab.apply(.cancel, to: store, at: start)
            let idle = frames()
            // With no events, only the city clock changes across this minute.
            let before = try render(XCTUnwrap(idle.first), "empty")
            let minute = try XCTUnwrap(idle.first { $0.date == start.addingTimeInterval(43) })
            let after = try render(minute, "tick")
            XCTAssertNotEqual(before, after)

            try WidgetLab.apply(.unpair, to: store, at: start)
            let withdrawn = try render(next, "withdrawn")
            let neutral = try render(.placeholder(at: next.date), "placeholder")
            XCTAssertTrue(withdrawn == neutral, "A revoked future frame must render like a placeholder")
            XCTAssertNotEqual(changed, withdrawn)
        }
    }
}
