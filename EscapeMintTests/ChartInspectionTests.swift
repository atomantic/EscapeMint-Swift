import XCTest
import SwiftUI
import Charts
import Observation
#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif
@testable import EscapeMint

/// Canonical fixture dates use UTC so a fixed 86,400-second stride remains one calendar day.
private func fixtureISODateFormatter() -> DateFormatter {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.calendar = Calendar(identifier: .gregorian)
    formatter.timeZone = TimeZone(secondsFromGMT: 0)
    formatter.dateFormat = "yyyy-MM-dd"
    return formatter
}

private final class ScrubReadCounter {
    var dateValueReads = 0
}

private struct CountingScrubPoint: DateIdentifiable {
    let id: Int
    let date: String
    private let rawDateValue: Date
    let counter: ScrubReadCounter

    init(id: Int, date: String, dateValue: Date, counter: ScrubReadCounter) {
        self.id = id
        self.date = date
        self.rawDateValue = dateValue
        self.counter = counter
    }

    var dateValue: Date {
        counter.dateValueReads += 1
        return rawDateValue
    }
}

@MainActor
private final class InspectionEvalCounter {
    var count = 0
}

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
                ChartReadoutLine(label: "Realized", value: formatPercent(pt.realizedAPY), color: .brandMint, style: .solid),
                ChartReadoutLine(label: "Liquid", value: formatPercent(pt.liquidAPY), color: .blue, style: .dashed),
            ]
        }

        XCTAssertTrue(selectedText.contains(formatTooltipDate("2025-01-02")))
        XCTAssertTrue(selectedText.contains("Realized \(formatPercent(3.425))"))
        XCTAssertTrue(selectedText.contains("Liquid \(formatPercent(-1.85))"))

        let unselectedText = ChartScrubbing.accessibilityValue(entries: points, selectedIndex: nil) { pt in
            [
                ChartReadoutLine(label: "Realized", value: formatPercent(pt.realizedAPY), color: .brandMint, style: .solid),
                ChartReadoutLine(label: "Liquid", value: formatPercent(pt.liquidAPY), color: .blue, style: .dashed),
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

    // MARK: - Readout Line, Overflow Chip & Pie Slice Badge Helpers

    func testChartReadoutLineEquatableAndStyle() {
        let a = ChartReadoutLine(label: "Cash", value: "$1,000", color: .chartBlue, style: .solid)
        let b = ChartReadoutLine(label: "Cash", value: "$1,000", color: .chartBlue, style: .solid)
        let c = ChartReadoutLine(label: "Cash", value: "$1,000", color: .chartBlue, style: .dashed)

        XCTAssertEqual(a, b)
        XCTAssertNotEqual(a, c)
        XCTAssertEqual(a.style, .solid)
        XCTAssertEqual(c.style, .dashed)
    }

    func testDashboardFundSizeChartOverflowChipAndOtherReadout() {
        let tickersFive = ["VTI", "VXUS", "QQQ", "BND", "SCHD"]
        XCTAssertEqual(DashboardFundSizeChart.overflowTickerCount(for: tickersFive), 0)
        XCTAssertNil(DashboardFundSizeChart.overflowLegendLabel(for: tickersFive))

        let tickersEight = ["VTI", "VXUS", "QQQ", "BND", "SCHD", "GLD", "SLV", "BTC"]
        XCTAssertEqual(DashboardFundSizeChart.overflowTickerCount(for: tickersEight), 3)
        XCTAssertEqual(DashboardFundSizeChart.overflowLegendLabel(for: tickersEight), "+ 3 more")

        let point = PortfolioTimeSeriesPoint(
            id: "2026-03-14",
            date: "2026-03-14",
            parsedDate: parseISODate("2026-03-14"),
            realizedAPY: 0.10,
            liquidAPY: 0.12,
            realized: 1000,
            unrealized: 500,
            liquid: 1500,
            totalValue: 148_920,
            totalInvested: 130_000,
            totalFundSize: 148_920,
            cashBalance: 10_000,
            assetValue: 138_920,
            marginAccess: 0,
            marginBorrowed: 0,
            perFundValues: [
                "VTI": 58_400,
                "VXUS": 34_200,
                "QQQ": 26_100,
                "BND": 15_800,
                "SCHD": 9_600,
                "GLD": 2_000,
                "SLV": 1_820,
                "BTC": 1_000,
            ],
            sortedTickers: tickersEight
        )

        let fiveLines = DashboardFundSizeChart.readoutLines(for: point, tickers: tickersFive)
        XCTAssertEqual(fiveLines.count, 5)
        XCTAssertFalse(fiveLines.contains(where: { $0.label.hasPrefix("Other") }))

        let eightLines = DashboardFundSizeChart.readoutLines(for: point, tickers: tickersEight)
        XCTAssertEqual(eightLines.count, 6)
        XCTAssertEqual(eightLines[0].style, .solid)
        XCTAssertEqual(eightLines[1].style, .dashed)
        XCTAssertEqual(eightLines[5].label, "Other (3 funds)")
        XCTAssertEqual(eightLines[5].value, formatCurrency(4_820))
        XCTAssertEqual(eightLines[5].style, DashboardFundSizeChart.otherReadoutStyle)

        let sixTickers = Array(tickersEight.prefix(6))
        XCTAssertEqual(DashboardFundSizeChart.overflowLegendLabel(for: sixTickers), "+ 1 more")
        let sixLines = DashboardFundSizeChart.readoutLines(for: point, tickers: sixTickers)
        XCTAssertEqual(sixLines.last?.label, "Other (1 fund)")
        XCTAssertEqual(sixLines.last?.value, formatCurrency(2_000))
        XCTAssertEqual(sixLines.last?.style, DashboardFundSizeChart.otherReadoutStyle)
    }

    func testAllocationPieSliceInlineBadgeThreshold() {
        let large = AllocationPieSlice(rank: 1, label: "VTI", value: 40, color: .chartBlue, category: .liquidity)
        let exact = AllocationPieSlice(rank: 2, label: "BND", value: 8, color: .chartGreen, category: .yield)
        let small = AllocationPieSlice(rank: 3, label: "GLD", value: 7.9, color: .chartAmber, category: .sov)

        XCTAssertTrue(large.showsInlineBadge(total: 100))
        XCTAssertTrue(exact.showsInlineBadge(total: 100))
        XCTAssertFalse(small.showsInlineBadge(total: 100))
        XCTAssertFalse(large.showsInlineBadge(total: 0))
    }

    // MARK: - CapturedProfitChartView Readout Lines

    func testCapturedProfitReadoutLinesAlwaysIncludeTotal() {
        let zeroSubSeries = ProfitPoint(
            id: "1",
            date: "2026-03-01",
            cumDividend: 0,
            cumInterest: 0,
            cumExtracted: 0
        )
        XCTAssertEqual(zeroSubSeries.total, 0)
        let totalOnly = CapturedProfitChartView.readoutLines(
            for: zeroSubSeries,
            dollarDecimals: 2,
            hasExtracted: false,
            hasDividends: false,
            hasInterest: false
        )
        XCTAssertEqual(totalOnly.count, 1)
        XCTAssertEqual(totalOnly[0].label, "Total")
        XCTAssertEqual(totalOnly[0].value, formatCurrency(0, decimals: 2))
        XCTAssertEqual(totalOnly[0].style, .solid)

        let voiceOverValue = ChartScrubbing.accessibilityValue(entries: [zeroSubSeries], selectedIndex: 0) { pt in
            CapturedProfitChartView.readoutLines(
                for: pt,
                dollarDecimals: 2,
                hasExtracted: false,
                hasDividends: false,
                hasInterest: false
            )
        }
        XCTAssertTrue(voiceOverValue.contains("Total \(formatCurrency(0, decimals: 2))"))

        let fullPoint = ProfitPoint(
            id: "2",
            date: "2026-03-15",
            cumDividend: 120,
            cumInterest: 30,
            cumExtracted: 500
        )
        XCTAssertEqual(fullPoint.total, 650)
        let allLines = CapturedProfitChartView.readoutLines(
            for: fullPoint,
            dollarDecimals: 0,
            hasExtracted: true,
            hasDividends: true,
            hasInterest: true
        )
        XCTAssertEqual(allLines.map(\.label), ["Total", "Extracted", "Dividends", "Interest"])
        XCTAssertEqual(allLines.map(\.style), [.solid, .solid, .dashed, .dotted])
        XCTAssertEqual(allLines[0].value, formatCurrency(650, decimals: 0))
    }

    // MARK: - PortfolioAllocationChart & AllocationPieChart Accessibility

    func testPortfolioAllocationChartDescriptorAndRowLabels() throws {
        XCTAssertNil(PortfolioAllocationChart.makeChartDescriptor(categories: []))

        let categories: [(label: String, value: Double)] = [
            (label: "Liquidity", value: 25_000),
            (label: "Yield", value: 75_000),
        ]
        let lazyDescriptor = try XCTUnwrap(PortfolioAllocationChart.makeChartDescriptor(categories: categories))
        XCTAssertTrue(lazyDescriptor.accessibilityLabel.contains("Portfolio Allocation"))
        XCTAssertTrue(lazyDescriptor.accessibilityLabel.contains("Liquidity"))
        XCTAssertTrue(lazyDescriptor.accessibilityLabel.contains("Yield"))

        let axDescriptor = lazyDescriptor.makeChartDescriptor()
        XCTAssertEqual(axDescriptor.title, "Portfolio Allocation")
        XCTAssertEqual(axDescriptor.series.count, 1)
        XCTAssertEqual(axDescriptor.series[0].dataPoints.count, 2)

        let categoryLabel = PortfolioAllocationChart.categoryRowAccessibilityLabel(
            label: "Liquidity",
            value: 25_000,
            percentage: 0.25
        )
        XCTAssertEqual(categoryLabel, "Liquidity: \(formatCurrency(25_000)), \(formatPercent(0.25))")

        let marginAvailableOnly = PortfolioAllocationChart.marginRowAccessibilityLabel(
            available: 10_000,
            borrowed: 0
        )
        XCTAssertEqual(
            marginAvailableOnly,
            "Margin Capacity: \(formatCurrency(10_000)) available, Borrowing capacity from holdings (not an allocation)"
        )

        let marginWithBorrowed = PortfolioAllocationChart.marginRowAccessibilityLabel(
            available: 8_000,
            borrowed: 2_000
        )
        XCTAssertEqual(
            marginWithBorrowed,
            "Margin Capacity: \(formatCurrency(8_000)) available, \(formatCurrency(2_000)) used, Borrowing capacity from holdings (not an allocation)"
        )
    }

    func testAllocationPieChartLegendRowAccessibilityLabel() {
        let categorized = AllocationPieSlice(rank: 1, label: "VTI", value: 4_000, color: .chartBlue, category: .liquidity)
        XCTAssertEqual(
            AllocationPieChart.legendRowAccessibilityLabel(for: categorized, total: 10_000),
            "Rank 1, \(FundCategory.liquidity.displayName) category, VTI: \(formatCurrency(4_000)), \(formatPercent(0.4))"
        )

        let uncategorized = AllocationPieSlice(rank: 2, label: "Coinbase", value: 6_000, color: .chartGreen, category: nil)
        XCTAssertEqual(
            AllocationPieChart.legendRowAccessibilityLabel(for: uncategorized, total: 10_000),
            "Rank 2, Coinbase: \(formatCurrency(6_000)), \(formatPercent(0.6))"
        )

        XCTAssertEqual(
            AllocationPieChart.legendRowAccessibilityLabel(for: uncategorized, total: 0),
            "Rank 2, Coinbase: \(formatCurrency(6_000)), \(formatPercent(0))"
        )
    }

    // MARK: - Binary Search Nearest Index Parity, Tie-Breaking & Regression Guards

    private func referenceLinearNearestIndex<T: DateIdentifiable>(for targetDate: Date, in entries: [T]) -> Int? {
        guard !entries.isEmpty else { return nil }
        var bestIndex = 0
        var bestDistance = abs(entries[0].dateValue.timeIntervalSince(targetDate))
        for idx in 1..<entries.count {
            let distance = abs(entries[idx].dateValue.timeIntervalSince(targetDate))
            if distance < bestDistance {
                bestDistance = distance
                bestIndex = idx
            }
        }
        return bestIndex
    }

    func testNearestIndexMatchesLinearScanAcrossEdgeCases() {
        // Exact midpoint tie-breaking must prefer the earlier index
        let tiePoints = [
            APYPoint(id: "0", date: "2025-01-01", realizedAPY: 0.1, liquidAPY: 0.1),
            APYPoint(id: "1", date: "2025-01-03", realizedAPY: 0.2, liquidAPY: 0.2),
            APYPoint(id: "2", date: "2025-01-05", realizedAPY: 0.3, liquidAPY: 0.3),
        ]
        let tieIndex = ChartDateSearchIndex(entries: tiePoints)
        XCTAssertEqual(ChartScrubbing.nearestIndex(for: parseISODate("2025-01-02"), in: tiePoints, searchIndex: tieIndex), 0)
        XCTAssertEqual(ChartScrubbing.nearestIndex(for: parseISODate("2025-01-04"), in: tiePoints, searchIndex: tieIndex), 1)

        // Duplicate dates: must return the first index of the winning duplicate run
        let duplicatePoints = [
            APYPoint(id: "0", date: "2025-01-01", realizedAPY: 0.1, liquidAPY: 0.1),
            APYPoint(id: "1", date: "2025-01-10", realizedAPY: 0.2, liquidAPY: 0.2),
            APYPoint(id: "2", date: "2025-01-10", realizedAPY: 0.25, liquidAPY: 0.25),
            APYPoint(id: "3", date: "2025-01-10", realizedAPY: 0.3, liquidAPY: 0.3),
            APYPoint(id: "4", date: "2025-01-20", realizedAPY: 0.4, liquidAPY: 0.4),
            APYPoint(id: "5", date: "2025-01-20", realizedAPY: 0.45, liquidAPY: 0.45),
        ]
        let dupIndex = ChartDateSearchIndex(entries: duplicatePoints)
        let probeDates = [
            "2024-12-20", "2025-01-01", "2025-01-05", "2025-01-06",
            "2025-01-10", "2025-01-12", "2025-01-15", "2025-01-18",
            "2025-01-20", "2025-02-01",
        ]
        for dateStr in probeDates {
            let target = parseISODate(dateStr)
            let expected = referenceLinearNearestIndex(for: target, in: duplicatePoints)
            XCTAssertEqual(
                ChartScrubbing.nearestIndex(for: target, in: duplicatePoints),
                expected,
                "Unindexed duplicate-series mismatch for \(dateStr)"
            )
            XCTAssertEqual(
                ChartScrubbing.nearestIndex(for: target, in: duplicatePoints, searchIndex: dupIndex),
                expected,
                "Indexed duplicate-series mismatch for \(dateStr)"
            )
        }

        // All-identical dates
        let sameDatePoints = (0..<5).map {
            APYPoint(id: "\($0)", date: "2025-03-01", realizedAPY: 0.1, liquidAPY: 0.1)
        }
        let sameIndex = ChartDateSearchIndex(entries: sameDatePoints)
        XCTAssertEqual(ChartScrubbing.nearestIndex(for: parseISODate("2025-02-01"), in: sameDatePoints, searchIndex: sameIndex), 0)
        XCTAssertEqual(ChartScrubbing.nearestIndex(for: parseISODate("2025-03-01"), in: sameDatePoints, searchIndex: sameIndex), 0)
        XCTAssertEqual(ChartScrubbing.nearestIndex(for: parseISODate("2025-04-01"), in: sameDatePoints, searchIndex: sameIndex), 0)

        // Single-element series
        let single = [APYPoint(id: "0", date: "2025-01-10", realizedAPY: 0.1, liquidAPY: 0.1)]
        let singleIndex = ChartDateSearchIndex(entries: single)
        XCTAssertEqual(ChartScrubbing.nearestIndex(for: parseISODate("2024-01-01"), in: single, searchIndex: singleIndex), 0)
        XCTAssertEqual(ChartScrubbing.nearestIndex(for: parseISODate("2026-01-01"), in: single, searchIndex: singleIndex), 0)

        // Unsorted series fallback
        let unsorted = [
            APYPoint(id: "0", date: "2025-04-01", realizedAPY: 0.3, liquidAPY: 0.3),
            APYPoint(id: "1", date: "2025-01-01", realizedAPY: 0.1, liquidAPY: 0.1),
            APYPoint(id: "2", date: "2025-02-15", realizedAPY: 0.2, liquidAPY: 0.2),
        ]
        let unsortedIndex = ChartDateSearchIndex(entries: unsorted)
        XCTAssertFalse(unsortedIndex.isParsedDateSorted)
        for dateStr in ["2025-01-05", "2025-02-10", "2025-03-25"] {
            let target = parseISODate(dateStr)
            let expected = referenceLinearNearestIndex(for: target, in: unsorted)
            XCTAssertEqual(ChartScrubbing.nearestIndex(for: target, in: unsorted), expected)
            XCTAssertEqual(
                ChartScrubbing.nearestIndex(for: target, in: unsorted, searchIndex: unsortedIndex),
                expected,
                "Unsorted fallback mismatch for \(dateStr)"
            )
        }

        // Partially unsorted series with ascending endpoints: [Jan1, Jan4, Jan2, Jan3, Jan5]
        let partiallyUnsorted = [
            APYPoint(id: "0", date: "2025-01-01", realizedAPY: 0.1, liquidAPY: 0.1),
            APYPoint(id: "1", date: "2025-01-04", realizedAPY: 0.4, liquidAPY: 0.4),
            APYPoint(id: "2", date: "2025-01-02", realizedAPY: 0.2, liquidAPY: 0.2),
            APYPoint(id: "3", date: "2025-01-03", realizedAPY: 0.3, liquidAPY: 0.3),
            APYPoint(id: "4", date: "2025-01-05", realizedAPY: 0.5, liquidAPY: 0.5),
        ]
        let partialIndex = ChartDateSearchIndex(entries: partiallyUnsorted)
        XCTAssertFalse(partialIndex.isRawDateSorted)
        XCTAssertFalse(partialIndex.isParsedDateSorted)
        XCTAssertEqual(ChartScrubbing.nearestIndex(for: parseISODate("2025-01-04"), in: partiallyUnsorted), 1)
        XCTAssertEqual(
            ChartScrubbing.nearestIndex(for: parseISODate("2025-01-04"), in: partiallyUnsorted, searchIndex: partialIndex),
            1
        )
        for dateStr in ["2024-12-31", "2025-01-01", "2025-01-02", "2025-01-03", "2025-01-04", "2025-01-05", "2025-01-06"] {
            let target = parseISODate(dateStr)
            let expected = referenceLinearNearestIndex(for: target, in: partiallyUnsorted)
            XCTAssertEqual(ChartScrubbing.nearestIndex(for: target, in: partiallyUnsorted), expected)
            XCTAssertEqual(
                ChartScrubbing.nearestIndex(for: target, in: partiallyUnsorted, searchIndex: partialIndex),
                expected,
                "Partially unsorted mismatch for \(dateStr)"
            )
        }

        // Partially unsorted with ascending endpoints and duplicate target must preserve first index
        let partialDuplicates = [
            APYPoint(id: "0", date: "2025-01-01", realizedAPY: 0.1, liquidAPY: 0.1),
            APYPoint(id: "1", date: "2025-01-04", realizedAPY: 0.4, liquidAPY: 0.4),
            APYPoint(id: "2", date: "2025-01-02", realizedAPY: 0.2, liquidAPY: 0.2),
            APYPoint(id: "3", date: "2025-01-04", realizedAPY: 0.45, liquidAPY: 0.45),
            APYPoint(id: "4", date: "2025-01-05", realizedAPY: 0.5, liquidAPY: 0.5),
        ]
        let partialDupIndex = ChartDateSearchIndex(entries: partialDuplicates)
        XCTAssertFalse(partialDupIndex.isParsedDateSorted)
        XCTAssertEqual(ChartScrubbing.nearestIndex(for: parseISODate("2025-01-04"), in: partialDuplicates), 1)
        XCTAssertEqual(
            ChartScrubbing.nearestIndex(for: parseISODate("2025-01-04"), in: partialDuplicates, searchIndex: partialDupIndex),
            1
        )

        // Lexically sorted series with malformed legacy date fallback: raw is sorted, parsed is not
        let legacyMalformed = [
            APYPoint(id: "0", date: "2025-01-01", realizedAPY: 0.1, liquidAPY: 0.1),
            APYPoint(id: "1", date: "2025-01-02", realizedAPY: 0.2, liquidAPY: 0.2),
            APYPoint(id: "2", date: "legacy-bad-date", realizedAPY: 0.3, liquidAPY: 0.3),
        ]
        let legacyIndex = ChartDateSearchIndex(entries: legacyMalformed)
        XCTAssertTrue(legacyIndex.isRawDateSorted)
        XCTAssertFalse(legacyIndex.isParsedDateSorted)
        for target in [Date.distantPast, parseISODate("2025-01-01"), parseISODate("2025-01-02"), parseISODate("2025-01-05")] {
            let expected = referenceLinearNearestIndex(for: target, in: legacyMalformed)
            XCTAssertEqual(
                ChartScrubbing.nearestIndex(for: target, in: legacyMalformed, searchIndex: legacyIndex),
                expected
            )
        }
    }

    @MainActor
    func testChartDateIndexCacheReusesValidationAndInvalidatesOnSeriesChange() throws {
        let counter = ScrubReadCounter()
        let formatter = fixtureISODateFormatter()
        let start = try XCTUnwrap(formatter.date(from: "2025-01-01"))
        var entries: [CountingScrubPoint] = (0..<5).map { idx in
            let date = start.addingTimeInterval(Double(idx) * 86_400)
            return CountingScrubPoint(id: idx, date: formatter.string(from: date), dateValue: date, counter: counter)
        }
        let cache = ChartDateIndexCache<CountingScrubPoint>()

        // First lookup validates once
        let first = cache.index(for: entries)
        XCTAssertTrue(first.isRawDateSorted)
        XCTAssertTrue(first.isParsedDateSorted)
        XCTAssertGreaterThan(counter.dateValueReads, 0)

        // Repeated lookups on the same array perform zero additional element reads
        counter.dateValueReads = 0
        let second = cache.index(for: entries)
        let third = cache.index(for: entries)
        XCTAssertEqual(second, first)
        XCTAssertEqual(third, first)
        XCTAssertEqual(counter.dateValueReads, 0)

        // Mutating an element (CoW copy, same count) into [Jan1, Jan4, Jan2, Jan3, Jan5] invalidates the cache
        entries = [entries[0], entries[3], entries[1], entries[2], entries[4]]
        counter.dateValueReads = 0
        let mutated = cache.index(for: entries)
        XCTAssertFalse(mutated.isRawDateSorted)
        XCTAssertFalse(mutated.isParsedDateSorted)
        XCTAssertGreaterThan(counter.dateValueReads, 0)
    }

    func testNearestIndexUsesLogarithmicLookups() throws {
        let counter = ScrubReadCounter()
        let formatter = fixtureISODateFormatter()
        let start = try XCTUnwrap(formatter.date(from: "2020-01-01"))
        let count = 2_048
        let entries: [CountingScrubPoint] = (0..<count).map { idx in
            let date = start.addingTimeInterval(Double(idx) * 86_400)
            return CountingScrubPoint(id: idx, date: formatter.string(from: date), dateValue: date, counter: counter)
        }
        let searchIndex = ChartDateSearchIndex(entries: entries)
        XCTAssertTrue(searchIndex.isRawDateSorted)
        XCTAssertTrue(searchIndex.isParsedDateSorted)

        let probeOffsets = [0.0, 0.5, 512.25, 1024.0, 1024.5, Double(count - 2) + 0.75, Double(count - 1)]
        for offsetDays in probeOffsets {
            let target = start.addingTimeInterval(offsetDays * 86_400)
            counter.dateValueReads = 0
            let result = ChartScrubbing.nearestIndex(for: target, in: entries, searchIndex: searchIndex)
            let reads = counter.dateValueReads
            let expected = referenceLinearNearestIndex(for: target, in: entries)
            XCTAssertEqual(result, expected, "Parity mismatch at offset \(offsetDays)")
            XCTAssertLessThan(
                reads,
                50,
                "Expected O(log N) lookup at offset \(offsetDays) in \(count) entries, got \(reads) reads"
            )
        }
    }

    func testNearestIndexScrubBenchmark() throws {
        let formatter = fixtureISODateFormatter()
        let start = try XCTUnwrap(formatter.date(from: "2015-01-01"))
        let count = 4_096
        let entries: [APYPoint] = (0..<count).map { idx in
            let date = start.addingTimeInterval(Double(idx) * 86_400)
            return APYPoint(id: "\(idx)", date: formatter.string(from: date), parsedDate: date, realizedAPY: 0.1, liquidAPY: 0.12)
        }
        let searchIndex = ChartDateSearchIndex(entries: entries)
        let queries: [Date] = stride(from: 0, to: count, by: 2).map { idx in
            start.addingTimeInterval((Double(idx) + 0.4) * 86_400)
        }
        let clock = ContinuousClock()

        var linearSum = 0
        let linearDuration = clock.measure {
            for query in queries {
                if let idx = referenceLinearNearestIndex(for: query, in: entries) {
                    linearSum += idx
                }
            }
        }

        var binarySum = 0
        let binaryDuration = clock.measure {
            for query in queries {
                if let idx = ChartScrubbing.nearestIndex(for: query, in: entries, searchIndex: searchIndex) {
                    binarySum += idx
                }
            }
        }

        XCTAssertEqual(binarySum, linearSum)
        XCTAssertLessThan(binaryDuration, linearDuration)
    }

    // MARK: - Linked Cursor Isolation

    @MainActor
    func testLinkedRuleOverlayIsolatesCursorObservation() {
        let points = [
            APYPoint(id: "0", date: "2025-01-01", realizedAPY: 0.10, liquidAPY: 0.12),
            APYPoint(id: "1", date: "2025-01-02", realizedAPY: 0.15, liquidAPY: 0.18),
            APYPoint(id: "2", date: "2025-01-03", realizedAPY: 0.20, liquidAPY: 0.22),
        ]
        let cursor = ChartCursor()
        let otherChart = UUID()

        // Sibling overlay (activeIndex == nil) must observe cursor.date so its rule line moves
        let siblingOverlay = ChartLinkedRuleOverlay(
            entries: points,
            activeIndex: nil,
            cursor: cursor,
            frame: CGRect(x: 0, y: 0, width: 200, height: 100),
            xPosition: { _, idx in CGFloat(idx) * 100 },
            clampToFrame: true
        )
        let siblingNotifications = InspectionEvalCounter()
        withObservationTracking {
            XCTAssertNil(siblingOverlay.ruleIndex)
        } onChange: {
            MainActor.assumeIsolated {
                siblingNotifications.count += 1
            }
        }
        cursor.update("2025-01-02", from: otherChart)
        XCTAssertEqual(siblingNotifications.count, 1)
        XCTAssertEqual(siblingOverlay.ruleIndex, 1)

        // Actively hovered overlay (activeIndex != nil) short-circuits without observing cursor.date
        let activeOverlay = ChartLinkedRuleOverlay(
            entries: points,
            activeIndex: 0,
            cursor: cursor,
            frame: CGRect(x: 0, y: 0, width: 200, height: 100),
            xPosition: { _, idx in CGFloat(idx) * 100 },
            clampToFrame: true
        )
        let activeNotifications = InspectionEvalCounter()
        withObservationTracking {
            XCTAssertEqual(activeOverlay.ruleIndex, 0)
        } onChange: {
            MainActor.assumeIsolated {
                activeNotifications.count += 1
            }
        }
        cursor.update("2025-01-03", from: otherChart)
        XCTAssertEqual(activeNotifications.count, 0)
        XCTAssertEqual(activeOverlay.ruleIndex, 0)
    }

    @MainActor
    func testCursorUpdatesDoNotInvalidateSiblingInspectionBodyOrAccessibilityValue() throws {
        let formatter = fixtureISODateFormatter()
        let start = try XCTUnwrap(formatter.date(from: "2025-01-01"))
        let points: [APYPoint] = (0..<30).map { idx in
            let date = start.addingTimeInterval(Double(idx) * 86_400)
            return APYPoint(
                id: "\(idx)",
                date: formatter.string(from: date),
                parsedDate: date,
                realizedAPY: 0.10 + Double(idx) * 0.005,
                liquidAPY: 0.12 + Double(idx) * 0.005
            )
        }

        for usesChartXSelection in [true, false] {
            let cursor = ChartCursor()
            let readoutCounter = InspectionEvalCounter()
            let otherChart = UUID()

            let siblingChart = Group {
                if usesChartXSelection {
                    Chart(points) { pt in
                        LineMark(
                            x: .value("Date", pt.dateValue),
                            y: .value("APY", pt.realizedAPY)
                        )
                    }
                } else {
                    Color.clear
                }
            }
            .frame(width: 240, height: 120)
            .accessibleChartInspection(
                title: "Sibling APY",
                entries: points,
                usesChartXSelection: usesChartXSelection
            ) { pt in
                readoutCounter.count += 1
                return [
                    ChartReadoutLine(
                        label: "Realized",
                        value: formatPercent(pt.realizedAPY),
                        color: .brandMint,
                        style: .solid
                    )
                ]
            }
            .environment(\.chartCursor, cursor)

            #if os(iOS)
            guard let windowScene = UIApplication.shared.connectedScenes
                .compactMap({ $0 as? UIWindowScene })
                .first else {
                XCTFail("Expected an active UIWindowScene in iOS Simulator")
                return
            }
            let host = UIHostingController(rootView: siblingChart)
            let window = UIWindow(windowScene: windowScene)
            window.rootViewController = host
            window.makeKeyAndVisible()
            host.view.layoutIfNeeded()
            for _ in 0..<5 {
                RunLoop.main.run(until: Date().addingTimeInterval(0.02))
                host.view.layoutIfNeeded()
            }
            defer {
                window.isHidden = true
                window.rootViewController = nil
            }
            #elseif os(macOS)
            let host = NSHostingView(rootView: siblingChart)
            host.frame = NSRect(x: 0, y: 0, width: 260, height: 160)
            let window = NSWindow(
                contentRect: host.frame,
                styleMask: [.titled],
                backing: .buffered,
                defer: false
            )
            // The Swift test owns this window; close() must not release it again.
            window.isReleasedWhenClosed = false
            window.contentView = host
            host.layoutSubtreeIfNeeded()
            for _ in 0..<5 {
                RunLoop.main.run(until: Date().addingTimeInterval(0.02))
                host.layoutSubtreeIfNeeded()
            }
            defer {
                window.contentView = nil
                window.close()
            }
            #endif

            let baselineReadoutCalls = readoutCounter.count
            XCTAssertGreaterThan(
                baselineReadoutCalls,
                0,
                "Expected initial accessibilityValue evaluation (usesChartXSelection: \(usesChartXSelection))"
            )

            // Simulate continuous linked hover across 20 dates from a sibling chart
            for idx in 0..<20 {
                cursor.update(points[idx].date, from: otherChart)
                RunLoop.main.run(until: Date().addingTimeInterval(0.01))
                #if os(iOS)
                host.view.layoutIfNeeded()
                #elseif os(macOS)
                host.layoutSubtreeIfNeeded()
                #endif
            }
            cursor.update(nil, from: otherChart)
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))

            XCTAssertEqual(
                readoutCounter.count,
                baselineReadoutCalls,
                "Linked ChartCursor updates must not re-evaluate sibling AccessibleChartInspectionModifier.body or ChartScrubbing.accessibilityValue (usesChartXSelection: \(usesChartXSelection))"
            )
        }
    }
}
