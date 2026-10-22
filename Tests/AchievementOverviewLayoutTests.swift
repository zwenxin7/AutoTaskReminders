import XCTest
import SwiftUI
@testable import TaskReminder

private struct OverviewFrames: PreferenceKey {
    static var defaultValue: [String: CGRect] = [:]
    static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { _, new in new })
    }
}

@MainActor
final class AchievementOverviewLayoutTests: XCTestCase {
    private func frames(width: CGFloat, chartHeight: CGFloat = 310) async -> [String: CGRect] {
        var measured: [String: CGRect] = [:]
        let view = AchievementOverviewLayout {
            Color.clear.frame(height: chartHeight)
                .background(GeometryReader { geometry in
                    Color.clear.preference(key: OverviewFrames.self,
                                           value: ["chart": geometry.frame(in: .named("overview"))])
                })
            Color.clear.frame(height: 268)
                .background(GeometryReader { geometry in
                    Color.clear.preference(key: OverviewFrames.self,
                                           value: ["awards": geometry.frame(in: .named("overview"))])
                })
        }
        .coordinateSpace(name: "overview")
        .onPreferenceChange(OverviewFrames.self) { measured = $0 }
        let hosting = NSHostingView(rootView: view)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: 700),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        hosting.frame = NSRect(x: 0, y: 0, width: width, height: 700)
        hosting.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        for _ in 0..<20 {
            if measured.count == 2 { break }
            try? await Task.sleep(nanoseconds: 10_000_000)
            hosting.layoutSubtreeIfNeeded()
        }
        window.close()
        return measured
    }

    func testDesktopOverviewSharesOneRowSeventyThirtyAndFitsExpandedDetails() async throws {
        for height: CGFloat in [310, 500] {
            let measured = await frames(width: 1000, chartHeight: height)
            let chart = try XCTUnwrap(measured["chart"])
            let awards = try XCTUnwrap(measured["awards"])
            XCTAssertEqual(chart.width / (chart.width + awards.width), 0.7, accuracy: 0.001)
            XCTAssertEqual(chart.minY, awards.minY, accuracy: 1)
            XCTAssertEqual(chart.height, height, accuracy: 1)
            XCTAssertEqual(awards.minX - chart.maxX, 16, accuracy: 1)
            XCTAssertLessThanOrEqual(awards.maxX, 1001)
        }
    }

    func testNarrowOverviewStacksWithoutClippingEitherSection() async throws {
        let measured = await frames(width: 580)
        let chart = try XCTUnwrap(measured["chart"])
        let awards = try XCTUnwrap(measured["awards"])
        XCTAssertEqual(chart.width, 580, accuracy: 1)
        XCTAssertEqual(awards.width, 580, accuracy: 1)
        XCTAssertEqual(awards.minY - chart.maxY, 16, accuracy: 1)
    }
}
