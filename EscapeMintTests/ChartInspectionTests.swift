import XCTest
import SwiftUI
@testable import EscapeMint

final class ChartInspectionTests: XCTestCase {

    // MARK: - Keyboard / VoiceOver Index Stepping

    func testStepIndexFromNilSelectsStartOrEnd() {
        XCTAssertEqual(ChartScrubbing.stepIndex(current: nil, delta: 1, count: 5), 0)
        XCTAssertEqual(ChartScrubbing.stepIndex(current: nil, delta: 10, count: 5), 0)
        XCTAssertEqual(ChartScrubbing.stepIndex(current: nil, delta: -1, count: 5), 4)
        XCTAssertEqual(ChartScrubbing.stepIndex(current: nil, delta: -10, count: 5), 4)
    }

    func testStepIndexByOneAndTenWithClamping() {
        XCTAssertEqual(ChartScrubbing.stepIndex(current: 0, delta: 1, count: 25), 1)
        XCTAssertEqual(ChartScrubbing.stepIndex(current: 0, delta: -1, count: 25), 0)
        XCTAssertEqual(ChartScrubbing.stepIndex(current: 2, delta: 10, count: 25), 12)
        XCTAssertEqual(ChartScrubbing.stepIndex(current: 20, delta: 10, count: 25), 24)
        XCTAssertEqual(ChartScrubbing.stepIndex(current: 5, delta: -10, count: 25), 0)
    }

    func testStepAndBoundaryOnEmptyAndSingleElementSeries() {
        XCTAssertNil(ChartScrubbing.stepIndex(current: nil, delta: 1, count: 0))
        XCTAssertNil(ChartScrubbing.boundaryIndex(isEnd: false, count: 0))
        XCTAssertNil(ChartScrubbing.boundaryIndex(isEnd: true, count: 0))

        XCTAssertEqual(ChartScrubbing.stepIndex(current: nil, delta: 1, count: 1), 0)
        XCTAssertEqual(ChartScrubbing.stepIndex(current: 0, delta: -1, count: 1), 0)
        XCTAssertEqual(ChartScrubbing.boundaryIndex(isEnd: false, count: 1), 0)
        XCTAssertEqual(ChartScrubbing.boundaryIndex(isEnd: true, count: 1), 0)
    }

    func testBoundaryIndexHomeAndEnd() {
        XCTAssertEqual(ChartScrubbing.boundaryIndex(isEnd: false, count: 12), 0)
        XCTAssertEqual(ChartScrubbing.boundaryIndex(isEnd: true, count: 12), 11)
    }

    // MARK: - Date Snapping & Fraction Mapping

    func testNearestIndexForDateHandlesNonUniformSpacing() {
        let points = [
            APYPoint(id: "1", date: "2025-01-01", realizedAPY: 0.10, liquidAPY: 0.12),
            APYPoint(id: "2", date: "2025-01-10", realizedAPY: 0.20, liquidAPY: 0.25),
            APYPoint(id: "3", date: "2025-04-01", realizedAPY: 0.30, liquidAPY: 0.35),
        ]

        XCTAssertEqual(ChartScrubbing.nearestIndex(for: parseISODate("2025-01-01"), in: points), 0)
        XCTAssertEqual(ChartScrubbing.nearestIndex(for: parseISODate("2025-01-08"), in: points), 1)
        XCTAssertEqual(ChartScrubbing.nearestIndex(for: parseISODate("2025-03-20"), in: points), 2)
        XCTAssertEqual(ChartScrubbing.nearestIndex(for: parseISODate("2024-06-01"), in: points), 0)
        XCTAssertEqual(ChartScrubbing.nearestIndex(for: parseISODate("2026-01-01"), in: points), 2)
    }

    func testNearestIndexForFractionAndXFractionRoundTrip() {
        let points = [
            APYPoint(id: "1", date: "2025-01-01", realizedAPY: 0.10, liquidAPY: 0.12),
            APYPoint(id: "2", date: "2025-02-01", realizedAPY: 0.20, liquidAPY: 0.25),
            APYPoint(id: "3", date: "2025-03-01", realizedAPY: 0.30, liquidAPY: 0.35),
        ]

        XCTAssertEqual(ChartScrubbing.nearestIndex(forFraction: -0.5, in: points), 0)
        XCTAssertEqual(ChartScrubbing.nearestIndex(forFraction: 0.0, in: points), 0)
        XCTAssertEqual(ChartScrubbing.nearestIndex(forFraction: 0.5, in: points), 1)
        XCTAssertEqual(ChartScrubbing.nearestIndex(forFraction: 1.0, in: points), 2)
        XCTAssertEqual(ChartScrubbing.nearestIndex(forFraction: 1.5, in: points), 2)

        XCTAssertEqual(ChartScrubbing.xFraction(for: 0, in: points), 0, accuracy: 0.0001)
        XCTAssertEqual(ChartScrubbing.xFraction(for: 2, in: points), 1, accuracy: 0.0001)
        XCTAssertGreaterThan(ChartScrubbing.xFraction(for: 1, in: points), 0.4)
        XCTAssertLessThan(ChartScrubbing.xFraction(for: 1, in: points), 0.6)
    }

    func testNearestIndexForEmptySeriesReturnsNil() {
        let empty: [APYPoint] = []
        XCTAssertNil(ChartScrubbing.nearestIndex(for: Date(), in: empty))
        XCTAssertNil(ChartScrubbing.nearestIndex(forFraction: 0.5, in: empty))
    }

    // MARK: - VoiceOver Formatting (Including Unclamped APY Outliers)

    func testAccessibilityValueReportsUnclampedAPYOutliers() {
        let points = [
            APYPoint(id: "1", date: "2025-01-02", realizedAPY: 3.425, liquidAPY: -1.85),
            APYPoint(id: "2", date: "2025-06-01", realizedAPY: 0.18, liquidAPY: 0.22),
        ]

        let selectedText = ChartScrubbing.accessibilityValue(entries: points, selectedIndex: 0) { pt in
            [
                ChartReadoutLine(label: "Realized", value: formatPercent(pt.realizedAPY), color: .brandMint),
                ChartReadoutLine(label: "Liquid", value: formatPercent(pt.liquidAPY), color: .blue),
            ]
        }

        XCTAssertTrue(selectedText.contains(formatTooltipDate("2025-01-02")))
        XCTAssertTrue(selectedText.contains("Realized \(formatPercent(3.425))"))
        XCTAssertTrue(selectedText.contains("Liquid \(formatPercent(-1.85))"))

        let unselectedText = ChartScrubbing.accessibilityValue(entries: points, selectedIndex: nil) { pt in
            [
                ChartReadoutLine(label: "Realized", value: formatPercent(pt.realizedAPY), color: .brandMint),
                ChartReadoutLine(label: "Liquid", value: formatPercent(pt.liquidAPY), color: .blue),
            ]
        }

        XCTAssertTrue(unselectedText.hasPrefix("Latest "))
        XCTAssertTrue(unselectedText.contains(formatTooltipDate("2025-06-01")))
        XCTAssertTrue(unselectedText.contains("Realized \(formatPercent(0.18))"))
        XCTAssertTrue(unselectedText.contains("Liquid \(formatPercent(0.22))"))
    }

    func testAccessibilityValueOnEmptySeries() {
        let empty: [APYPoint] = []
        let text = ChartScrubbing.accessibilityValue(entries: empty, selectedIndex: nil) { _ in [] }
        XCTAssertEqual(text, "No data")
    }

    // MARK: - Descriptor Overload Disambiguation

    @MainActor
    func testDescriptorOverloadsAcceptUntypedNilUnambiguously() {
        let entries: [APYPoint] = []

        let eagerModifier = AccessibleChartInspectionModifier<APYPoint>(
            title: "APY",
            entries: entries,
            descriptor: nil,
            usesChartXSelection: true,
            readoutLines: { _ in [] }
        )
        XCTAssertNil(eagerModifier.descriptor)
        XCTAssertNil(eagerModifier.lazyDescriptor)

        let lazyModifier = AccessibleChartInspectionModifier<APYPoint>(
            title: "APY",
            entries: entries,
            lazyDescriptor: nil,
            usesChartXSelection: true,
            readoutLines: { _ in [] }
        )
        XCTAssertNil(lazyModifier.descriptor)
        XCTAssertNil(lazyModifier.lazyDescriptor)

        _ = Text("Chart").accessibleChartInspection(title: "APY", entries: entries, readoutLines: { _ in [] })
        _ = Text("Chart").accessibleChartInspection(title: "APY", entries: entries, descriptor: nil, readoutLines: { _ in [] })
        _ = Text("Chart").accessibleChartInspection(title: "APY", entries: entries, lazyDescriptor: nil, readoutLines: { _ in [] })

        _ = Text("Chart").accessibleChart(label: "APY", descriptor: nil)
        _ = Text("Chart").accessibleChart(label: "APY", lazyDescriptor: nil)

        _ = EMChartCard(title: "APY", legend: { EmptyView() }, chart: { Text("Chart") })
        _ = EMChartCard(title: "APY", chartDescriptor: nil, legend: { EmptyView() }, chart: { Text("Chart") })
        _ = EMChartCard(title: "APY", lazyChartDescriptor: nil, legend: { EmptyView() }, chart: { Text("Chart") })
    }
}
