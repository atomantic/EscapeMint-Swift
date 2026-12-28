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
}
