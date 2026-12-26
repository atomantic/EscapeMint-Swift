import XCTest
import Accessibility
@testable import EscapeMint

final class AccessibleChartDescriptorTests: XCTestCase {

    // MARK: - Downsampling

    func testDownsamplePreservesStartEndMinAndMax() {
        struct Sample {
            let index: Int
            let value: Double
        }

        var items = (0..<200).map { Sample(index: $0, value: Double($0)) }
        items[37] = Sample(index: 37, value: -500.0)
        items[143] = Sample(index: 143, value: 9999.0)

        let sampled = downsampleForAudioGraph(items, maxPoints: 30) { [$0.value] }

        XCTAssertLessThanOrEqual(sampled.count, 30)
        XCTAssertEqual(sampled.first?.index, 0, "Must preserve start point")
        XCTAssertEqual(sampled.last?.index, 199, "Must preserve end point")
        XCTAssertTrue(sampled.contains(where: { $0.index == 37 }), "Must preserve global minimum")
        XCTAssertTrue(sampled.contains(where: { $0.index == 143 }), "Must preserve global maximum")

        let indices = sampled.map(\.index)
        XCTAssertEqual(indices, indices.sorted(), "Must preserve chronological order")
    }

    func testDownsampleShortSeriesReturnsUnchanged() {
        let items = [1.0, 2.0, 3.0, 4.0, 5.0]
        let sampled = downsampleForAudioGraph(items, maxPoints: 60) { [$0] }
        XCTAssertEqual(sampled, items)
    }

    // MARK: - Time-Series Descriptor

    func testTimeSeriesDescriptorAxisBoundsSeriesAndFormatting() throws {
        let baseDate = parseISODate("2025-01-01")
        let points: [(date: Date, label: String, realized: Double, liquid: Double)] = (0..<10).map { i in
            let offset = Double(i)
            return (
                date: baseDate.addingTimeInterval(offset * 86_400),
                label: "2025-01-\(String(format: "%02d", i + 1))",
                realized: offset * 0.02,
                liquid: offset * 0.03 - 0.05
            )
        }

        let helper = try XCTUnwrap(
            AccessibleChartDescriptor.timeSeries(
                title: "APY Over Time",
                summary: "Realized and Liquid APY.",
                points: points,
                date: { $0.date },
                dateLabel: { formatTooltipDate($0.label) },
                yAxisTitle: "APY",
                yFormat: .percent,
                series: [
                    AccessibleSeriesSpec(name: "Realized APY") { $0.realized },
                    AccessibleSeriesSpec(name: "Liquid APY") { $0.liquid },
                ]
            )
        )

        let ax = helper.makeChartDescriptor()
        XCTAssertEqual(ax.title, "APY Over Time")
        XCTAssertEqual(ax.summary, "Realized and Liquid APY.")
        XCTAssertEqual(ax.series.count, 2)
        XCTAssertEqual(ax.series[0].name, "Realized APY")
        XCTAssertEqual(ax.series[1].name, "Liquid APY")
        XCTAssertTrue(ax.series[0].isContinuous)
        XCTAssertEqual(ax.series[0].dataPoints.count, 10)

        let xAxis = try XCTUnwrap(ax.xAxis as? AXNumericDataAxisDescriptor)
        XCTAssertEqual(xAxis.title, "Date")
        XCTAssertLessThan(xAxis.range.lowerBound, xAxis.range.upperBound)

        let yAxis = try XCTUnwrap(ax.yAxis)
        XCTAssertEqual(yAxis.title, "APY")
        XCTAssertEqual(yAxis.range.lowerBound, -0.05, accuracy: 0.0001)
        XCTAssertEqual(yAxis.range.upperBound, 0.22, accuracy: 0.0001)
        XCTAssertTrue(yAxis.valueDescriptionProvider(0.1234).contains("%"))
        XCTAssertTrue(ax.series[0].dataPoints.last?.label?.contains("%") == true)
    }

    // MARK: - Dual-Axis Derivatives Margin Descriptor

    func testDerivativesMarginCombinedDescriptorHasThreeAlignedSeries() throws {
        let baseDate = parseISODate("2025-01-01")
        let rows = [
            (date: baseDate, label: "2025-01-01", cash: 1000.0, locked: 250.0, leverage: 2.0),
            (date: baseDate.addingTimeInterval(86_400), label: "2025-01-02", cash: 1200.0, locked: 300.0, leverage: 3.5),
            (date: baseDate.addingTimeInterval(172_800), label: "2025-01-03", cash: 1150.0, locked: 400.0, leverage: 4.8),
        ]

        let helper = try XCTUnwrap(
            AccessibleChartDescriptor.timeSeries(
                title: "Capital & Leverage",
                summary: "Cash, Margin Locked, and Leverage.",
                points: rows,
                date: { $0.date },
                dateLabel: { formatTooltipDate($0.label) },
                yAxisTitle: "Capital",
                yFormat: .currency(decimals: 2),
                additionalAxes: [
                    AccessibleChartNumericAxis(title: "Leverage", range: 0...6.0, format: .leverage)
                ],
                series: [
                    AccessibleSeriesSpec(name: "Cash") { $0.cash },
                    AccessibleSeriesSpec(name: "Margin Locked") { $0.locked },
                    AccessibleSeriesSpec(name: "Leverage", format: .leverage, usesPrimaryYAxis: false) { $0.leverage },
                ]
            )
        )

        let ax = helper.makeChartDescriptor()
        XCTAssertEqual(ax.series.count, 3)
        XCTAssertEqual(ax.series[0].name, "Cash")
        XCTAssertEqual(ax.series[1].name, "Margin Locked")
        XCTAssertEqual(ax.series[2].name, "Leverage")
        XCTAssertEqual(ax.additionalAxes.count, 1)

        // Primary Y-axis reflects currency bounds (Cash & Margin Locked), not Leverage
        let yAxis = try XCTUnwrap(ax.yAxis)
        XCTAssertEqual(yAxis.range.lowerBound, 250.0, accuracy: 0.01)
        XCTAssertEqual(yAxis.range.upperBound, 1200.0, accuracy: 0.01)
        XCTAssertTrue(yAxis.valueDescriptionProvider(1000).contains("$"))

        // Secondary axis formats leverage with "x"
        let levAxis = try XCTUnwrap(ax.additionalAxes.first as? AXNumericDataAxisDescriptor)
        XCTAssertEqual(levAxis.title, "Leverage")
        XCTAssertEqual(levAxis.valueDescriptionProvider(4.8), "4.80x")

        // Leverage data points carry formatted leverage label
        XCTAssertTrue(ax.series[2].dataPoints.last?.label?.contains("4.80x") == true)
    }

    // MARK: - Categorical Sector / Pie Chart (No 6-Slice Truncation)

    func testCategoricalDescriptorIncludesAllTenPlottedSlices() throws {
        let slices = (1...10).map { i in (label: "FUND\(i)", value: Double(11 - i) * 1000.0) }

        let helper = try XCTUnwrap(
            AccessibleChartDescriptor.categorical(
                title: "Fund Allocation",
                slices: slices
            )
        )

        let ax = helper.makeChartDescriptor()
        let xAxis = try XCTUnwrap(ax.xAxis as? AXCategoricalDataAxisDescriptor)
        XCTAssertEqual(xAxis.categoryOrder.count, 10, "Must include all 10 plotted slices without truncating at 6")
        XCTAssertEqual(ax.series.count, 1)
        XCTAssertFalse(ax.series[0].isContinuous)
        XCTAssertEqual(ax.series[0].dataPoints.count, 10)
        XCTAssertTrue(ax.summary?.contains("FUND10") == true)
        XCTAssertTrue(ax.series[0].dataPoints[9].label?.contains("FUND10") == true)
    }

    // MARK: - Stacked Area Fund Size (No 5-Ticker Truncation)

    func testStackedAreaDescriptorIncludesAllPlottedTickersAndStackedYRange() throws {
        let baseDate = parseISODate("2025-01-01")
        let tickers = ["BTC", "ETH", "SOL", "SPY", "QQQ", "GLD", "SLV", "VTI"]
        let points = [
            (date: baseDate, label: "2025-01-01", values: Dictionary(uniqueKeysWithValues: tickers.map { ($0, 100.0) })),
            (date: baseDate.addingTimeInterval(86_400), label: "2025-01-02", values: Dictionary(uniqueKeysWithValues: tickers.map { ($0, 200.0) })),
        ]

        let specs = tickers.map { ticker in
            AccessibleSeriesSpec<(date: Date, label: String, values: [String: Double])>(name: ticker) { pt in
                pt.values[ticker] ?? 0
            }
        }

        let helper = try XCTUnwrap(
            AccessibleChartDescriptor.stackedArea(
                title: "Total Fund Size",
                summary: "8 funds",
                points: points,
                date: { $0.date },
                dateLabel: { formatTooltipDate($0.label) },
                yAxisTitle: "Fund Size",
                yFormat: .currency(decimals: 2),
                series: specs
            )
        )

        let ax = helper.makeChartDescriptor()
        XCTAssertEqual(ax.series.count, 8, "Must include all 8 tickers without truncating at 5")
        for (i, ticker) in tickers.enumerated() {
            XCTAssertEqual(ax.series[i].name, ticker)
        }

        let yAxis = try XCTUnwrap(ax.yAxis)
        XCTAssertEqual(yAxis.range.lowerBound, 0, accuracy: 0.01)
        XCTAssertEqual(yAxis.range.upperBound, 1600, accuracy: 0.01, "Stacked Y upper bound should reflect sum of all 8 funds")
    }

    // MARK: - Price vs Target Zone Analysis

    func testAnalyzePriceTargetZonesFindsBuyAndSellIntervals() {
        let pts: [(x: Double, price: Double, target: Double)] = [
            (0, 90, 100),   // below (buy)
            (10, 90, 100),  // below (buy)
            (20, 110, 100), // crosses at x=15 -> above (sell)
            (30, 110, 100), // above (sell)
            (40, 90, 100),  // crosses at x=35 -> below (buy)
        ]

        let zones = analyzePriceTargetZones(points: pts)
        XCTAssertEqual(zones.buyZones.count, 2)
        XCTAssertEqual(zones.sellZones.count, 1)
        XCTAssertEqual(zones.buyZones[0].lowerBound, 0, accuracy: 0.01)
        XCTAssertEqual(zones.buyZones[0].upperBound, 15, accuracy: 0.01)
        XCTAssertEqual(zones.sellZones[0].lowerBound, 15, accuracy: 0.01)
        XCTAssertEqual(zones.sellZones[0].upperBound, 35, accuracy: 0.01)
        XCTAssertEqual(zones.buyZones[1].lowerBound, 35, accuracy: 0.01)
        XCTAssertEqual(zones.buyZones[1].upperBound, 40, accuracy: 0.01)
    }

    // MARK: - ChartBoundsButton Accessibility Value

    func testChartBoundsButtonAccessibilityValue() {
        XCTAssertEqual(ChartBoundsButton.boundsAccessibilityValue(bounds: nil, isPercent: false), "Automatic")
        XCTAssertEqual(ChartBoundsButton.boundsAccessibilityValue(bounds: ChartBounds(), isPercent: true), "Automatic")

        let customCurrency = ChartBoundsButton.boundsAccessibilityValue(
            bounds: ChartBounds(yMin: -500, yMax: 2500),
            isPercent: false
        )
        XCTAssertTrue(customCurrency.hasPrefix("Custom:"))
        XCTAssertTrue(customCurrency.contains("min"))
        XCTAssertTrue(customCurrency.contains("max"))

        let customPercent = ChartBoundsButton.boundsAccessibilityValue(
            bounds: ChartBounds(yMin: nil, yMax: 0.5),
            isPercent: true
        )
        XCTAssertTrue(customPercent.hasPrefix("Custom:"))
        XCTAssertTrue(customPercent.contains("50.00%"))
    }

    // MARK: - Equatable Stability (Hover Independence)

    func testDescriptorEqualityIsStableAcrossIdenticalData() throws {
        let baseDate = parseISODate("2025-01-01")
        let points = [
            (date: baseDate, label: "2025-01-01", v: 100.0),
            (date: baseDate.addingTimeInterval(86_400), label: "2025-01-02", v: 120.0),
        ]
        let d1 = try XCTUnwrap(
            AccessibleChartDescriptor.timeSeries(
                title: "Test",
                summary: "Summary",
                points: points,
                date: { $0.date },
                dateLabel: { $0.label },
                yAxisTitle: "Value",
                yFormat: .currency(decimals: 2),
                series: [AccessibleSeriesSpec(name: "Value") { $0.v }]
            )
        )
        let d2 = try XCTUnwrap(
            AccessibleChartDescriptor.timeSeries(
                title: "Test",
                summary: "Summary",
                points: points,
                date: { $0.date },
                dateLabel: { $0.label },
                yAxisTitle: "Value",
                yFormat: .currency(decimals: 2),
                series: [AccessibleSeriesSpec(name: "Value") { $0.v }]
            )
        )
        XCTAssertEqual(d1, d2)
    }

    // MARK: - Degenerate / Non-Finite Safety

    func testSanitizedChartRangeHandlesFlatAndNonFiniteValues() {
        let flat = sanitizedChartRange(100, 100)
        XCTAssertLessThan(flat.lowerBound, flat.upperBound)

        let reversed = sanitizedChartRange(50, 10)
        XCTAssertEqual(reversed.lowerBound, 10)
        XCTAssertEqual(reversed.upperBound, 50)

        let nanRange = sanitizedChartRange(.nan, .infinity)
        XCTAssertTrue(nanRange.lowerBound.isFinite)
        XCTAssertTrue(nanRange.upperBound.isFinite)
        XCTAssertLessThan(nanRange.lowerBound, nanRange.upperBound)
    }
}
