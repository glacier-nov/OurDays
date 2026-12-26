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
            let entry = try XCTUnwrap(store.read(at: now, viewer: .current, fallback: .english).timeline.entries.first)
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
                let frames = WidgetLab.frames(for: old).filter { $0.publication != nil }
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
            WidgetLab.frames(for: store.read(at: start, viewer: viewer, fallback: .english))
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

            try WidgetLab.apply(.busy, to: store, at: start)
            let busy = try render(XCTUnwrap(frames().first), "busy")
            XCTAssertNotEqual(titles, busy)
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
