import XCTest
import Accessibility
import os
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

        // Validate app-owned descriptor model mapping before native AXChartDescriptor conversion
        let expectedCash: [Double?] = [1000.0, 1200.0, 1150.0]
        let expectedLocked: [Double?] = [250.0, 300.0, 400.0]
        let expectedLeverage = [2.0, 3.5, 4.8]

        XCTAssertEqual(helper.additionalAxes.count, 1)
        XCTAssertEqual(helper.additionalAxes[0].title, "Leverage")
        XCTAssertEqual(helper.additionalAxes[0].format, .leverage)
        XCTAssertEqual(helper.series[0].points.map(\.y), expectedCash)
        XCTAssertTrue(helper.series[0].points.allSatisfy(\.additionalValues.isEmpty))
        XCTAssertEqual(helper.series[1].points.map(\.y), expectedLocked)
        XCTAssertTrue(helper.series[1].points.allSatisfy(\.additionalValues.isEmpty))
        XCTAssertEqual(helper.series[2].points.count, expectedLeverage.count)
        for (point, expected) in zip(helper.series[2].points, expectedLeverage) {
            XCTAssertNil(point.y, "Leverage point must not plot on the primary Capital dollar Y-axis")
            XCTAssertEqual(point.additionalValues, [expected], "Leverage point must bind to additionalAxes[0]")
        }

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
        XCTAssertEqual(levAxis.range, 0...6.0)
        XCTAssertEqual(levAxis.valueDescriptionProvider(4.8), "4.80x")

        // Primary series (Cash & Margin Locked) plot on the Capital dollar Y-axis
        for point in ax.series[0].dataPoints {
            XCTAssertNotNil(point.yValue)
        }
        for point in ax.series[1].dataPoints {
            XCTAssertNotNil(point.yValue)
        }

        // Native AXDataPoint does not expose a public getter for additionalValues; verify via public API
        // that Leverage points omit the primary Y-axis value and carry formatted leverage labels.
        XCTAssertEqual(ax.series[2].dataPoints.count, expectedLeverage.count)
        for (point, expected) in zip(ax.series[2].dataPoints, expectedLeverage) {
            XCTAssertNil(point.yValue, "Leverage point must not plot on the primary Capital dollar Y-axis")
            XCTAssertTrue(point.label?.contains(String(format: "%.2fx", expected)) == true)
        }
    }

    func testExplicitAdditionalAxisIndexBindsAdditionalValuesAndPreservesEquatable() throws {
        let baseDate = parseISODate("2025-02-01")
        let rows = [
            (date: baseDate, label: "2025-02-01", cash: 5000.0, leverage: 1.5),
            (date: baseDate.addingTimeInterval(86_400), label: "2025-02-02", cash: 5500.0, leverage: 2.25),
        ]

        let descriptor = try XCTUnwrap(
            AccessibleChartDescriptor.timeSeries(
                title: "Capital & Leverage",
                summary: "Dual-axis chart.",
                points: rows,
                date: { $0.date },
                dateLabel: { formatTooltipDate($0.label) },
                yAxisTitle: "Capital",
                yFormat: .currency(decimals: 2),
                additionalAxes: [
                    AccessibleChartNumericAxis(title: "Leverage", range: 0...5.0, format: .leverage)
                ],
                series: [
                    AccessibleSeriesSpec(name: "Cash") { $0.cash },
                    AccessibleSeriesSpec(name: "Leverage", format: .leverage, usesPrimaryYAxis: false, additionalAxisIndex: 0) { $0.leverage },
                ]
            )
        )

        XCTAssertEqual(descriptor.series[0].points.map(\.y), [5000.0, 5500.0])
        XCTAssertTrue(descriptor.series[0].points.allSatisfy(\.additionalValues.isEmpty))
        XCTAssertEqual(
            descriptor.series[1].points[0],
            AccessibleChartPoint(
                x: baseDate.timeIntervalSinceReferenceDate,
                y: nil,
                additionalValues: [1.5],
                label: "\(formatTooltipDate("2025-02-01")): 1.50x"
            )
        )
        XCTAssertEqual(
            descriptor.series[1].points[1],
            AccessibleChartPoint(
                x: baseDate.addingTimeInterval(86_400).timeIntervalSinceReferenceDate,
                y: nil,
                additionalValues: [2.25],
                label: "\(formatTooltipDate("2025-02-02")): 2.25x"
            )
        )
        XCTAssertNotEqual(descriptor.series[1].points[0], descriptor.series[1].points[1])

        let ax = descriptor.makeChartDescriptor()
        XCTAssertEqual(ax.additionalAxes.count, 1)
        let levAxis = try XCTUnwrap(ax.additionalAxes.first as? AXNumericDataAxisDescriptor)
        XCTAssertEqual(levAxis.title, "Leverage")
        XCTAssertEqual(levAxis.range, 0...5.0)
        XCTAssertNotNil(ax.series[0].dataPoints.last?.yValue)
        let leveragePoint = try XCTUnwrap(ax.series[1].dataPoints.last)
        XCTAssertNil(leveragePoint.yValue)
        XCTAssertTrue(leveragePoint.label?.contains("2.25x") == true)
    }

    func testInvalidOrAmbiguousAdditionalAxisIndexDoesNotFallBackToIndexZero() throws {
        let baseDate = parseISODate("2025-03-01")
        let rows = [
            (date: baseDate, label: "2025-03-01", cash: 1000.0, leverage: 2.0, fundingRate: 0.05),
            (date: baseDate.addingTimeInterval(86_400), label: "2025-03-02", cash: 1200.0, leverage: 3.0, fundingRate: 0.08),
        ]

        let negativeSpec = AccessibleSeriesSpec<(date: Date, label: String, cash: Double, leverage: Double, fundingRate: Double)>(
            name: "NegativeIdx",
            format: .percent,
            additionalAxisIndex: -1
        ) { $0.fundingRate }
        let outOfBoundsSpec = AccessibleSeriesSpec<(date: Date, label: String, cash: Double, leverage: Double, fundingRate: Double)>(
            name: "OutOfBoundsIdx",
            format: .percent,
            additionalAxisIndex: 2
        ) { $0.fundingRate }

        XCTAssertNil(negativeSpec.resolvedAdditionalAxisIndex(additionalAxesCount: 1))
        XCTAssertNil(outOfBoundsSpec.resolvedAdditionalAxisIndex(additionalAxesCount: 1))

        let singleAxisDescriptor = try XCTUnwrap(
            AccessibleChartDescriptor.timeSeries(
                title: "Capital & Leverage",
                summary: "Invalid index safety.",
                points: rows,
                date: { $0.date },
                dateLabel: { formatTooltipDate($0.label) },
                yAxisTitle: "Capital",
                yFormat: .currency(decimals: 2),
                additionalAxes: [
                    AccessibleChartNumericAxis(title: "Leverage", range: 0...5.0, format: .leverage)
                ],
                series: [
                    AccessibleSeriesSpec(name: "Cash") { $0.cash },
                    AccessibleSeriesSpec(name: "Leverage", format: .leverage, additionalAxisIndex: 0) { $0.leverage },
                    negativeSpec,
                    outOfBoundsSpec,
                ]
            )
        )

        XCTAssertEqual(singleAxisDescriptor.series[1].points.map(\.additionalValues), [[2.0], [3.0]])
        for invalidSeriesIndex in [2, 3] {
            for point in singleAxisDescriptor.series[invalidSeriesIndex].points {
                XCTAssertNil(point.y, "Invalid additionalAxisIndex must not plot on the primary Y-axis")
                XCTAssertTrue(point.additionalValues.isEmpty, "Invalid additionalAxisIndex must not silently fall back to index 0")
                XCTAssertTrue(point.label?.contains("%") == true)
            }
        }

        let singleAX = singleAxisDescriptor.makeChartDescriptor()
        let primaryY = try XCTUnwrap(singleAX.yAxis)
        XCTAssertEqual(primaryY.range.lowerBound, 1000.0, accuracy: 0.01)
        XCTAssertEqual(primaryY.range.upperBound, 1200.0, accuracy: 0.01)
        for invalidSeriesIndex in [2, 3] {
            for point in singleAX.series[invalidSeriesIndex].dataPoints {
                XCTAssertNil(point.yValue)
            }
        }

        // When multiple additional axes exist, omitting additionalAxisIndex must not silently guess index 0
        let ambiguousSpec = AccessibleSeriesSpec<(date: Date, label: String, cash: Double, leverage: Double, fundingRate: Double)>(
            name: "Ambiguous",
            format: .percent,
            usesPrimaryYAxis: false
        ) { $0.fundingRate }
        let explicitSecondSpec = AccessibleSeriesSpec<(date: Date, label: String, cash: Double, leverage: Double, fundingRate: Double)>(
            name: "Funding Rate",
            format: .percent,
            additionalAxisIndex: 1
        ) { $0.fundingRate }

        XCTAssertNil(ambiguousSpec.resolvedAdditionalAxisIndex(additionalAxesCount: 2))
        XCTAssertEqual(explicitSecondSpec.resolvedAdditionalAxisIndex(additionalAxesCount: 2), 1)

        let multiAxisDescriptor = try XCTUnwrap(
            AccessibleChartDescriptor.timeSeries(
                title: "Capital, Leverage & Funding",
                summary: "Multi-additional-axis chart.",
                points: rows,
                date: { $0.date },
                dateLabel: { formatTooltipDate($0.label) },
                yAxisTitle: "Capital",
                yFormat: .currency(decimals: 2),
                additionalAxes: [
                    AccessibleChartNumericAxis(title: "Leverage", range: 0...5.0, format: .leverage),
                    AccessibleChartNumericAxis(title: "Funding", range: 0...0.2, format: .percent),
                ],
                series: [
                    AccessibleSeriesSpec(name: "Cash") { $0.cash },
                    AccessibleSeriesSpec(name: "Leverage", format: .leverage, additionalAxisIndex: 0) { $0.leverage },
                    explicitSecondSpec,
                    ambiguousSpec,
                ]
            )
        )

        XCTAssertEqual(multiAxisDescriptor.series[2].points.map(\.additionalValues), [[0.0, 0.05], [0.0, 0.08]])
        XCTAssertTrue(multiAxisDescriptor.series[2].points.allSatisfy { $0.y == nil })
        XCTAssertTrue(multiAxisDescriptor.series[3].points.allSatisfy { $0.y == nil && $0.additionalValues.isEmpty })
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

    func testChartBoundsButtonFieldLabelsAndHints() {
        XCTAssertEqual(ChartBoundsButton.fieldTitle(isMin: true, isPercent: true), "Min (%)")
        XCTAssertEqual(ChartBoundsButton.fieldTitle(isMin: false, isPercent: true), "Max (%)")
        XCTAssertEqual(ChartBoundsButton.fieldTitle(isMin: true, isPercent: false), "Min ($)")
        XCTAssertEqual(ChartBoundsButton.fieldTitle(isMin: false, isPercent: false), "Max ($)")

        let minPctLabel = ChartBoundsButton.fieldAccessibilityLabel(isMin: true, isPercent: true)
        let maxPctLabel = ChartBoundsButton.fieldAccessibilityLabel(isMin: false, isPercent: true)
        let minUsdLabel = ChartBoundsButton.fieldAccessibilityLabel(isMin: true, isPercent: false)
        let maxUsdLabel = ChartBoundsButton.fieldAccessibilityLabel(isMin: false, isPercent: false)

        XCTAssertNotEqual(minPctLabel, maxPctLabel)
        XCTAssertNotEqual(minUsdLabel, maxUsdLabel)
        XCTAssertTrue(minPctLabel.contains("Minimum") && minPctLabel.contains("%"))
        XCTAssertTrue(maxPctLabel.contains("Maximum") && maxPctLabel.contains("%"))
        XCTAssertTrue(minUsdLabel.contains("Minimum") && minUsdLabel.contains("$"))
        XCTAssertTrue(maxUsdLabel.contains("Maximum") && maxUsdLabel.contains("$"))

        let pctHint = ChartBoundsButton.fieldAccessibilityHint(isPercent: true)
        let usdHint = ChartBoundsButton.fieldAccessibilityHint(isPercent: false)
        XCTAssertTrue(pctHint.contains("percentage") && pctHint.contains("automatic"))
        XCTAssertTrue(usdHint.contains("dollar") && usdHint.contains("automatic"))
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

    // MARK: - LazyAccessibleChartDescriptor

    func testLazyDescriptorDefersBuilderAndMatchesEagerOutput() throws {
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
        let summary = "Realized and Liquid APY."
        let fingerprint = AccessibleChartContentFingerprint.timeSeries(
            points: points,
            date: { $0.date },
            seriesNames: ["Realized APY", "Liquid APY"],
            feedValues: { pt, hasher in
                hasher.combine(pt.realized)
                hasher.combine(pt.liquid)
            }
        )
        let key = AccessibleChartDescriptorKey(
            title: "APY Over Time",
            summary: summary,
            pointCount: points.count,
            firstDate: points.first?.date,
            lastDate: points.last?.date,
            seriesCount: 2,
            contentFingerprint: fingerprint
        )

        let buildCount1 = OSAllocatedUnfairLock(initialState: 0)
        let buildCount2 = OSAllocatedUnfairLock(initialState: 0)

        let makeSpecs: @Sendable () -> [AccessibleSeriesSpec<(date: Date, label: String, realized: Double, liquid: Double)>] = {
            [
                AccessibleSeriesSpec(name: "Realized APY") { $0.realized },
                AccessibleSeriesSpec(name: "Liquid APY") { $0.liquid },
            ]
        }

        let lazy1 = LazyAccessibleChartDescriptor(key: key) {
            buildCount1.withLock { $0 += 1 }
            return AccessibleChartDescriptor.timeSeries(
                title: "APY Over Time",
                summary: summary,
                points: points,
                date: { $0.date },
                dateLabel: { formatTooltipDate($0.label) },
                yAxisTitle: "APY",
                yFormat: .percent,
                series: makeSpecs()
            )
        }
        let lazy2 = LazyAccessibleChartDescriptor(key: key) {
            buildCount2.withLock { $0 += 1 }
            return AccessibleChartDescriptor.timeSeries(
                title: "APY Over Time",
                summary: summary,
                points: points,
                date: { $0.date },
                dateLabel: { formatTooltipDate($0.label) },
                yAxisTitle: "APY",
                yFormat: .percent,
                series: makeSpecs()
            )
        }

        // Construction and Equatable diffing must never invoke the builder closure
        XCTAssertEqual(lazy1, lazy2)
        XCTAssertEqual(lazy1.accessibilityLabel, "APY Over Time. Realized and Liquid APY.")
        XCTAssertEqual(buildCount1.withLock { $0 }, 0, "Builder must not run during init or == comparison")
        XCTAssertEqual(buildCount2.withLock { $0 }, 0, "Builder must not run during init or == comparison")

        let eager = try XCTUnwrap(
            AccessibleChartDescriptor.timeSeries(
                title: "APY Over Time",
                summary: summary,
                points: points,
                date: { $0.date },
                dateLabel: { formatTooltipDate($0.label) },
                yAxisTitle: "APY",
                yFormat: .percent,
                series: makeSpecs()
            )
        )

        let lazyAX = lazy1.makeChartDescriptor()
        let eagerAX = eager.makeChartDescriptor()

        XCTAssertEqual(buildCount1.withLock { $0 }, 1, "Builder must run once when makeChartDescriptor() is called")
        XCTAssertEqual(lazyAX.title, eagerAX.title)
        XCTAssertEqual(lazyAX.summary, eagerAX.summary)
        XCTAssertEqual(lazyAX.series.count, eagerAX.series.count)
        let lazyX = try XCTUnwrap(lazyAX.xAxis as? AXNumericDataAxisDescriptor)
        let eagerX = try XCTUnwrap(eagerAX.xAxis as? AXNumericDataAxisDescriptor)
        XCTAssertEqual(lazyX.range, eagerX.range)
        let lazyY = try XCTUnwrap(lazyAX.yAxis)
        let eagerY = try XCTUnwrap(eagerAX.yAxis)
        XCTAssertEqual(lazyY.range, eagerY.range)

        for (ls, es) in zip(lazyAX.series, eagerAX.series) {
            XCTAssertEqual(ls.name, es.name)
            XCTAssertEqual(ls.isContinuous, es.isContinuous)
            XCTAssertEqual(ls.dataPoints.count, es.dataPoints.count)
            XCTAssertEqual(ls.dataPoints.map(\.label), es.dataPoints.map(\.label))
        }
    }

    func testLazyDescriptorEqualityReflectsDataChangesWithoutInvokingBuilder() {
        let d1 = parseISODate("2025-01-01")
        let d2 = parseISODate("2025-02-01")
        let d3 = parseISODate("2025-03-01")
        let calls = OSAllocatedUnfairLock(initialState: 0)

        let baseKey = AccessibleChartDescriptorKey(
            title: "APY",
            summary: "Summary",
            pointCount: 10,
            firstDate: d1,
            lastDate: d2,
            seriesCount: 2,
            yDomain: 0...1,
            bounds: ChartBounds(yMin: 0, yMax: 1),
            mode: "percent"
        )
        let makeLazy: (AccessibleChartDescriptorKey) -> LazyAccessibleChartDescriptor = { key in
            LazyAccessibleChartDescriptor(key: key) {
                calls.withLock { $0 += 1 }
                return nil
            }
        }

        let base = makeLazy(baseKey)
        XCTAssertNotEqual(base, makeLazy(AccessibleChartDescriptorKey(title: "APY", summary: "Summary", pointCount: 11, firstDate: d1, lastDate: d2, seriesCount: 2, yDomain: 0...1, bounds: ChartBounds(yMin: 0, yMax: 1), mode: "percent")))
        XCTAssertNotEqual(base, makeLazy(AccessibleChartDescriptorKey(title: "APY", summary: "Summary", pointCount: 10, firstDate: d1, lastDate: d3, seriesCount: 2, yDomain: 0...1, bounds: ChartBounds(yMin: 0, yMax: 1), mode: "percent")))
        XCTAssertNotEqual(base, makeLazy(AccessibleChartDescriptorKey(title: "APY", summary: "Summary", pointCount: 10, firstDate: d1, lastDate: d2, seriesCount: 3, yDomain: 0...1, bounds: ChartBounds(yMin: 0, yMax: 1), mode: "percent")))
        XCTAssertNotEqual(base, makeLazy(AccessibleChartDescriptorKey(title: "APY", summary: "Summary", pointCount: 10, firstDate: d1, lastDate: d2, seriesCount: 2, yDomain: 0...2, bounds: ChartBounds(yMin: 0, yMax: 1), mode: "percent")))
        XCTAssertNotEqual(base, makeLazy(AccessibleChartDescriptorKey(title: "APY", summary: "Summary", pointCount: 10, firstDate: d1, lastDate: d2, seriesCount: 2, yDomain: 0...1, bounds: ChartBounds(yMin: -0.5, yMax: 1), mode: "percent")))
        XCTAssertNotEqual(base, makeLazy(AccessibleChartDescriptorKey(title: "APY", summary: "Summary", pointCount: 10, firstDate: d1, lastDate: d2, seriesCount: 2, yDomain: 0...1, bounds: ChartBounds(yMin: 0, yMax: 1), mode: "currency")))
        XCTAssertEqual(calls.withLock { $0 }, 0)
    }

    func testLazyDescriptorDetectsInteriorPointChangeWithoutInvokingBuilder() throws {
        struct HistoricalPoint: Sendable {
            let date: Date
            let label: String
            let value: Double
            let invested: Double
        }

        let baseDate = parseISODate("2025-01-01")
        func makePoints(interiorValue: Double, interiorDateOffset: TimeInterval) -> [HistoricalPoint] {
            (0..<10).map { i in
                let offset = i == 5 ? interiorDateOffset : Double(i) * 86_400
                let d = baseDate.addingTimeInterval(offset)
                let val = i == 5 ? interiorValue : Double(10_000 + i * 500)
                return HistoricalPoint(
                    date: d,
                    label: "2025-01-\(String(format: "%02d", i + 1))",
                    value: val,
                    invested: Double(9_000 + i * 400)
                )
            }
        }

        let originalPoints = makePoints(interiorValue: 12_500, interiorDateOffset: 5 * 86_400)
        // In-place historical correction to interior point index 5: same count, first/last dates, latest values, summary, and series count.
        let correctedValuePoints = makePoints(interiorValue: 18_750, interiorDateOffset: 5 * 86_400)
        // In-place interior timestamp shift with identical first/last dates and identical values.
        let shiftedInteriorDatePoints = makePoints(interiorValue: 12_500, interiorDateOffset: 5 * 86_400 + 3_600)

        let summary = "From Jan 1, 2025 to Jan 10, 2025. Latest Value $14,500.00, Invested $12,600.00."
        let builderCalls = OSAllocatedUnfairLock(initialState: 0)

        let makeLazy: ([HistoricalPoint]) -> LazyAccessibleChartDescriptor = { pts in
            let fingerprint = AccessibleChartContentFingerprint.timeSeries(
                points: pts,
                date: \.date,
                seriesNames: ["Value", "Invested"]
            ) { pt, hasher in
                hasher.combine(pt.value)
                hasher.combine(pt.invested)
            }
            let key = AccessibleChartDescriptorKey(
                title: "Value & Allocation",
                summary: summary,
                pointCount: pts.count,
                firstDate: pts.first?.date,
                lastDate: pts.last?.date,
                seriesCount: 2,
                contentFingerprint: fingerprint
            )
            return LazyAccessibleChartDescriptor(key: key) {
                builderCalls.withLock { $0 += 1 }
                return AccessibleChartDescriptor.timeSeries(
                    title: "Value & Allocation",
                    summary: summary,
                    points: pts,
                    date: \.date,
                    dateLabel: { $0.label },
                    yAxisTitle: "Value",
                    yFormat: .currency(decimals: 2),
                    series: [
                        AccessibleSeriesSpec(name: "Value", value: \.value),
                        AccessibleSeriesSpec(name: "Invested", value: \.invested),
                    ]
                )
            }
        }

        let lazyOriginal = makeLazy(originalPoints)
        let lazyHoverDuplicate = makeLazy(originalPoints)
        let lazyCorrectedValue = makeLazy(correctedValuePoints)
        let lazyShiftedInteriorDate = makeLazy(shiftedInteriorDatePoints)

        // Same underlying data (e.g. hover/animation re-render) stays equal without invoking builder.
        XCTAssertEqual(lazyOriginal, lazyHoverDuplicate)
        // Interior point value correction must invalidate equality even when title/summary/count/boundaries match.
        XCTAssertNotEqual(lazyOriginal, lazyCorrectedValue)
        // Interior point date shift must also invalidate equality.
        XCTAssertNotEqual(lazyOriginal, lazyShiftedInteriorDate)
        XCTAssertEqual(builderCalls.withLock { $0 }, 0, "Equality checks must never invoke the descriptor builder")

        // Verify the updated descriptor reflects the corrected interior financial value when realized.
        let axBefore = lazyOriginal.makeChartDescriptor()
        let axAfter = lazyCorrectedValue.makeChartDescriptor()
        XCTAssertEqual(builderCalls.withLock { $0 }, 2)
        // The SDK imports the NS_REFINED_FOR_SWIFT numeric accessor as __number.
        let yBefore = try XCTUnwrap(axBefore.series[0].dataPoints[5].yValue).__number
        let yAfter = try XCTUnwrap(axAfter.series[0].dataPoints[5].yValue).__number
        XCTAssertEqual(yBefore, 12_500, accuracy: 0.001)
        XCTAssertEqual(yAfter, 18_750, accuracy: 0.001)
        XCTAssertTrue(axBefore.series[0].dataPoints[5].label?.contains("12,500") == true)
        XCTAssertTrue(axAfter.series[0].dataPoints[5].label?.contains("18,750") == true)
        XCTAssertNotEqual(axBefore.series[0].dataPoints[5].label, axAfter.series[0].dataPoints[5].label)
    }

    func testLazyDescriptorDetectsSeriesIdentityChangeWithoutInvokingBuilder() throws {
        struct TwoSeriesPoint: Sendable {
            let date: Date
            let label: String
            let firstValue: Double
            let secondValue: Double
        }

        let baseDate = parseISODate("2025-01-01")
        let points: [TwoSeriesPoint] = (0..<8).map { (i: Int) -> TwoSeriesPoint in
            let dayOffset = Double(i) * 86_400
            let firstVal = 1_000.0 + Double(i) * 100.0
            let secondVal = 2_000.0 + Double(i) * 100.0
            return TwoSeriesPoint(
                date: baseDate.addingTimeInterval(dayOffset),
                label: "Day \(i)",
                firstValue: firstVal,
                secondValue: secondVal
            )
        }
        let summary = "Same summary despite series identity change."
        let builderCalls = OSAllocatedUnfairLock(initialState: 0)

        let makeLazy: ([String]) -> LazyAccessibleChartDescriptor = { names in
            let fingerprint = AccessibleChartContentFingerprint.timeSeries(
                points: points,
                date: \.date,
                seriesNames: names
            ) { pt, hasher in
                hasher.combine(pt.firstValue)
                hasher.combine(pt.secondValue)
            }
            let key = AccessibleChartDescriptorKey(
                title: "Total Fund Size",
                summary: summary,
                pointCount: points.count,
                firstDate: points.first?.date,
                lastDate: points.last?.date,
                seriesCount: names.count,
                contentFingerprint: fingerprint
            )
            return LazyAccessibleChartDescriptor(key: key) {
                builderCalls.withLock { $0 += 1 }
                return AccessibleChartDescriptor.stackedArea(
                    title: "Total Fund Size",
                    summary: summary,
                    points: points,
                    date: \.date,
                    dateLabel: { $0.label },
                    yAxisTitle: "Fund Size",
                    yFormat: .currency(decimals: 2),
                    series: [
                        AccessibleSeriesSpec(name: names[0], value: \.firstValue),
                        AccessibleSeriesSpec(name: names[1], value: \.secondValue),
                    ]
                )
            }
        }

        let lazyOriginal = makeLazy(["VTI", "QQQ"])
        let lazyRenamed = makeLazy(["VTI", "SPY"])
        let lazySwapped = makeLazy(["QQQ", "VTI"])

        XCTAssertNotEqual(lazyOriginal, lazyRenamed)
        XCTAssertNotEqual(lazyOriginal, lazySwapped)
        XCTAssertEqual(builderCalls.withLock { $0 }, 0, "Series identity equality checks must not invoke the builder")

        let axRenamed = lazyRenamed.makeChartDescriptor()
        XCTAssertEqual(axRenamed.series.map(\.name), ["VTI", "SPY"])
    }

    func testCategoricalFingerprintDetectsSliceLabelAndValueChanges() {
        let base = [(label: "VTI", value: 10_000.001), (label: "Cash", value: 2_000.0)]
        let same = [(label: "VTI", value: 10_000.001), (label: "Cash", value: 2_000.0)]
        let valueEdited = [(label: "VTI", value: 10_000.004), (label: "Cash", value: 2_000.0)]
        let labelEdited = [(label: "SPY", value: 10_000.001), (label: "Cash", value: 2_000.0)]
        let reordered = [(label: "Cash", value: 2_000.0), (label: "VTI", value: 10_000.001)]

        XCTAssertEqual(
            AccessibleChartContentFingerprint.categorical(slices: base),
            AccessibleChartContentFingerprint.categorical(slices: same)
        )
        XCTAssertNotEqual(
            AccessibleChartContentFingerprint.categorical(slices: base),
            AccessibleChartContentFingerprint.categorical(slices: valueEdited)
        )
        XCTAssertNotEqual(
            AccessibleChartContentFingerprint.categorical(slices: base),
            AccessibleChartContentFingerprint.categorical(slices: labelEdited)
        )
        XCTAssertNotEqual(
            AccessibleChartContentFingerprint.categorical(slices: base),
            AccessibleChartContentFingerprint.categorical(slices: reordered)
        )
    }

    func testLazyDescriptorNilBuilderFallsBackToValidMinimalDescriptor() throws {
        let key = AccessibleChartDescriptorKey(title: "Empty Chart", summary: "No points.", pointCount: 0)
        let lazy = LazyAccessibleChartDescriptor(key: key) { nil }
        let ax = lazy.makeChartDescriptor()

        XCTAssertEqual(ax.title, "Empty Chart")
        XCTAssertEqual(ax.summary, "No points.")
        XCTAssertTrue(ax.series.isEmpty)
        let xAxis = try XCTUnwrap(ax.xAxis as? AXNumericDataAxisDescriptor)
        let yAxis = try XCTUnwrap(ax.yAxis)
        XCTAssertLessThan(xAxis.range.lowerBound, xAxis.range.upperBound)
        XCTAssertLessThan(yAxis.range.lowerBound, yAxis.range.upperBound)
    }

    // MARK: - Hoisted Label Formatting Regression Tests

    func testTimeSeriesHoistsDateLabelFormattingOncePerSampledPoint() throws {
        let baseDate = parseISODate("2025-01-01")
        let tickers = (1...15).map { "FUND\($0)" }
        let points: [(date: Date, label: String, values: [Double])] = (0..<100).map { i in
            (
                date: baseDate.addingTimeInterval(Double(i) * 86_400),
                label: "Day \(i)",
                values: (0..<15).map { s in Double(i * 10 + s) }
            )
        }
        let specs = tickers.enumerated().map { idx, ticker in
            AccessibleSeriesSpec<(date: Date, label: String, values: [Double])>(name: ticker) { $0.values[idx] }
        }

        let dateLabelCalls = OSAllocatedUnfairLock(initialState: 0)
        let descriptor = try XCTUnwrap(
            AccessibleChartDescriptor.timeSeries(
                title: "Multi-Series",
                summary: "15 series",
                points: points,
                date: { $0.date },
                dateLabel: { pt in
                    dateLabelCalls.withLock { $0 += 1 }
                    return pt.label
                },
                yAxisTitle: "Value",
                yFormat: .wholeDollar,
                maxPoints: 60,
                series: specs
            )
        )

        let sampledCount = descriptor.series[0].points.count
        XCTAssertLessThanOrEqual(sampledCount, 60)
        XCTAssertEqual(
            dateLabelCalls.withLock { $0 },
            sampledCount,
            "dateLabel must be called once per sampled point (M), not once per series (M * S)"
        )
    }

    func testNumericSeriesHoistsXLabelFormattingOncePerSampledPoint() throws {
        let points: [(x: Double, values: [Double])] = (0..<100).map { i in
            (x: Double(i), values: (0..<5).map { s in Double(i + s * 10) })
        }
        let specs = (0..<5).map { idx in
            AccessibleSeriesSpec<(x: Double, values: [Double])>(name: "Series \(idx)") { $0.values[idx] }
        }

        let xLabelCalls = OSAllocatedUnfairLock(initialState: 0)
        let descriptor = try XCTUnwrap(
            AccessibleChartDescriptor.numericSeries(
                title: "Numeric Multi-Series",
                summary: "5 series",
                points: points,
                xAxisTitle: "Period",
                x: { $0.x },
                xLabel: { pt in
                    xLabelCalls.withLock { $0 += 1 }
                    return "P\(Int(pt.x))"
                },
                yAxisTitle: "Value",
                yFormat: .wholeDollar,
                maxPoints: 60,
                series: specs
            )
        )

        let sampledCount = descriptor.series[0].points.count
        XCTAssertLessThanOrEqual(sampledCount, 60)
        XCTAssertEqual(
            xLabelCalls.withLock { $0 },
            sampledCount,
            "xLabel must be called once per sampled point (M), not once per series (M * S)"
        )
    }

    // MARK: - 15-Fund 60-Point Dashboard Fixture Regression & Latency

    func testFifteenFundSixtyPointDashboardLazyVsEagerLatency() throws {
        let baseDate = parseISODate("2025-01-01")
        let tickers = (1...15).map { "FUND\($0)" }
        let isoFormatter = DateFormatter()
        isoFormatter.dateFormat = "yyyy-MM-dd"
        isoFormatter.locale = Locale(identifier: "en_US_POSIX")

        let points: [PortfolioTimeSeriesPoint] = (0..<60).map { i in
            let d = baseDate.addingTimeInterval(Double(i) * 86_400)
            let dateStr = isoFormatter.string(from: d)
            var perFund: [String: Double] = [:]
            var totalFund = 0.0
            for (s, ticker) in tickers.enumerated() {
                let val = Double((s + 1) * 1000 + i * 25)
                perFund[ticker] = val
                totalFund += val
            }
            return PortfolioTimeSeriesPoint(
                id: dateStr,
                date: dateStr,
                parsedDate: d,
                realizedAPY: 0.12 + Double(i) * 0.001,
                liquidAPY: 0.15 + Double(i) * 0.001,
                realized: 500 + Double(i) * 10,
                unrealized: 200 + Double(i) * 5,
                liquid: 700 + Double(i) * 15,
                totalValue: totalFund,
                totalInvested: totalFund * 0.85,
                totalFundSize: totalFund,
                cashBalance: totalFund * 0.2,
                assetValue: totalFund * 0.8,
                marginAccess: 5000 + Double(i) * 10,
                marginBorrowed: 1000 + Double(i) * 5,
                perFundValues: perFund,
                sortedTickers: tickers
            )
        }

        let first = try XCTUnwrap(points.first)
        let last = try XCTUnwrap(points.last)
        let dateFormatterCalls = OSAllocatedUnfairLock(initialState: 0)
        let builderCalls = OSAllocatedUnfairLock(initialState: 0)

        let trackedDateLabel: @Sendable (PortfolioTimeSeriesPoint) -> String = { pt in
            dateFormatterCalls.withLock { $0 += 1 }
            return formatTooltipDate(pt.date)
        }

        func buildLazyDashboardDescriptors() -> [LazyAccessibleChartDescriptor] {
            let fundSpecs: @Sendable () -> [AccessibleSeriesSpec<PortfolioTimeSeriesPoint>] = {
                tickers.map { ticker in
                    AccessibleSeriesSpec<PortfolioTimeSeriesPoint>(name: ticker) { $0.perFundValues[ticker] ?? 0 }
                }
            }
            let summary = "From \(formatTooltipDate(first.date)) to \(formatTooltipDate(last.date))."
            let baseKey: (String, Int, AccessibleChartContentFingerprint) -> AccessibleChartDescriptorKey = { title, seriesCount, fingerprint in
                AccessibleChartDescriptorKey(
                    title: title,
                    summary: summary,
                    pointCount: points.count,
                    firstDate: first.parsedDate,
                    lastDate: last.parsedDate,
                    seriesCount: seriesCount,
                    contentFingerprint: fingerprint
                )
            }
            let apyFingerprint = AccessibleChartContentFingerprint.timeSeries(
                points: points, date: \.parsedDate, seriesNames: ["Realized APY", "Liquid APY"]
            ) { pt, hasher in
                hasher.combine(pt.realizedAPY)
                hasher.combine(pt.liquidAPY)
            }
            let gainFingerprint = AccessibleChartContentFingerprint.timeSeries(
                points: points, date: \.parsedDate, seriesNames: ["Realized", "Unrealized", "Liquid"]
            ) { pt, hasher in
                hasher.combine(pt.realized)
                hasher.combine(pt.unrealized)
                hasher.combine(pt.liquid)
            }
            let valueFingerprint = AccessibleChartContentFingerprint.timeSeries(
                points: points, date: \.parsedDate, seriesNames: ["Value", "Invested"]
            ) { pt, hasher in
                hasher.combine(pt.totalValue)
                hasher.combine(pt.totalInvested)
            }
            let fundSizeFingerprint = AccessibleChartContentFingerprint.timeSeries(
                points: points, date: \.parsedDate, seriesNames: tickers
            ) { pt, hasher in
                for ticker in tickers {
                    hasher.combine(pt.perFundValues[ticker] ?? 0)
                }
            }
            let liquidFingerprint = AccessibleChartContentFingerprint.timeSeries(
                points: points, date: \.parsedDate, seriesNames: ["Cash", "Assets"]
            ) { pt, hasher in
                hasher.combine(pt.cashBalance)
                hasher.combine(pt.assetValue)
            }
            let marginFingerprint = AccessibleChartContentFingerprint.timeSeries(
                points: points, date: \.parsedDate, seriesNames: ["Available", "Borrowed"]
            ) { pt, hasher in
                hasher.combine(pt.marginAccess)
                hasher.combine(pt.marginBorrowed)
            }
            let ratioFingerprint = AccessibleChartContentFingerprint.timeSeries(
                points: points, date: \.parsedDate, seriesNames: ["Cash", "Asset"]
            ) { pt, hasher in
                let total = max(1, pt.cashBalance + pt.assetValue)
                hasher.combine(pt.cashBalance / total)
                hasher.combine(pt.assetValue / total)
            }
            return [
                LazyAccessibleChartDescriptor(key: baseKey("APY", 2, apyFingerprint)) {
                    builderCalls.withLock { $0 += 1 }
                    return AccessibleChartDescriptor.timeSeries(
                        title: "APY", summary: summary, points: points, date: \.parsedDate,
                        dateLabel: trackedDateLabel, yAxisTitle: "APY", yFormat: .percent,
                        series: [
                            AccessibleSeriesSpec(name: "Realized APY", value: \.realizedAPY),
                            AccessibleSeriesSpec(name: "Liquid APY", value: \.liquidAPY),
                        ]
                    )
                },
                LazyAccessibleChartDescriptor(key: baseKey("Gain ($)", 3, gainFingerprint)) {
                    builderCalls.withLock { $0 += 1 }
                    return AccessibleChartDescriptor.timeSeries(
                        title: "Gain ($)", summary: summary, points: points, date: \.parsedDate,
                        dateLabel: trackedDateLabel, yAxisTitle: "Gain", yFormat: .currency(decimals: 2),
                        series: [
                            AccessibleSeriesSpec(name: "Realized", value: \.realized),
                            AccessibleSeriesSpec(name: "Unrealized", value: \.unrealized),
                            AccessibleSeriesSpec(name: "Liquid", value: \.liquid),
                        ]
                    )
                },
                LazyAccessibleChartDescriptor(key: baseKey("Value & Allocation", 2, valueFingerprint)) {
                    builderCalls.withLock { $0 += 1 }
                    return AccessibleChartDescriptor.timeSeries(
                        title: "Value & Allocation", summary: summary, points: points, date: \.parsedDate,
                        dateLabel: trackedDateLabel, yAxisTitle: "Value", yFormat: .currency(decimals: 2),
                        series: [
                            AccessibleSeriesSpec(name: "Value", value: \.totalValue),
                            AccessibleSeriesSpec(name: "Invested", value: \.totalInvested),
                        ]
                    )
                },
                LazyAccessibleChartDescriptor(key: baseKey("Total Fund Size", tickers.count, fundSizeFingerprint)) {
                    builderCalls.withLock { $0 += 1 }
                    return AccessibleChartDescriptor.stackedArea(
                        title: "Total Fund Size", summary: summary, points: points, date: \.parsedDate,
                        dateLabel: trackedDateLabel, yAxisTitle: "Fund Size", yFormat: .currency(decimals: 2),
                        series: fundSpecs()
                    )
                },
                LazyAccessibleChartDescriptor(key: baseKey("Liquid Value", 2, liquidFingerprint)) {
                    builderCalls.withLock { $0 += 1 }
                    return AccessibleChartDescriptor.stackedArea(
                        title: "Liquid Value", summary: summary, points: points, date: \.parsedDate,
                        dateLabel: trackedDateLabel, yAxisTitle: "Liquid Value", yFormat: .currency(decimals: 2),
                        series: [
                            AccessibleSeriesSpec(name: "Cash", value: \.cashBalance),
                            AccessibleSeriesSpec(name: "Assets", value: \.assetValue),
                        ]
                    )
                },
                LazyAccessibleChartDescriptor(key: baseKey("Margin", 2, marginFingerprint)) {
                    builderCalls.withLock { $0 += 1 }
                    return AccessibleChartDescriptor.timeSeries(
                        title: "Margin", summary: summary, points: points, date: \.parsedDate,
                        dateLabel: trackedDateLabel, yAxisTitle: "Margin", yFormat: .currency(decimals: 2),
                        series: [
                            AccessibleSeriesSpec(name: "Available", value: \.marginAccess),
                            AccessibleSeriesSpec(name: "Borrowed", value: \.marginBorrowed),
                        ]
                    )
                },
                LazyAccessibleChartDescriptor(key: baseKey("Cash vs Asset", 2, ratioFingerprint)) {
                    builderCalls.withLock { $0 += 1 }
                    return AccessibleChartDescriptor.stackedArea(
                        title: "Cash vs Asset", summary: summary, points: points, date: \.parsedDate,
                        dateLabel: trackedDateLabel, yAxisTitle: "Allocation", yFormat: .percent,
                        yDomain: 0.0...1.0,
                        series: [
                            AccessibleSeriesSpec(name: "Cash") { $0.cashBalance / max(1, $0.cashBalance + $0.assetValue) },
                            AccessibleSeriesSpec(name: "Asset") { $0.assetValue / max(1, $0.cashBalance + $0.assetValue) },
                        ]
                    )
                },
            ]
        }

        // Verify zero eager builder or point-label date formatter calls during dashboard body evaluation
        let lazyDescriptors = buildLazyDashboardDescriptors()
        XCTAssertEqual(lazyDescriptors.count, 7)
        XCTAssertEqual(builderCalls.withLock { $0 }, 0, "Lazy dashboard render must invoke zero descriptor builders")
        XCTAssertEqual(dateFormatterCalls.withLock { $0 }, 0, "Lazy dashboard render must invoke zero point-label formatTooltipDate calls")

        // Measure before (eager) vs after (lazy) across 20 dashboard renders
        let iterations = 20
        let clock = ContinuousClock()
        let lazyElapsed = clock.measure {
            for _ in 0..<iterations {
                _ = buildLazyDashboardDescriptors()
            }
        }
        XCTAssertEqual(builderCalls.withLock { $0 }, 0)
        XCTAssertEqual(dateFormatterCalls.withLock { $0 }, 0)

        let eagerElapsed = clock.measure {
            for _ in 0..<iterations {
                let descriptors = buildLazyDashboardDescriptors()
                for descriptor in descriptors {
                    _ = descriptor.makeChartDescriptor()
                }
            }
        }
        XCTAssertEqual(builderCalls.withLock { $0 }, 7 * iterations)
        // With dateLabel hoisting, 7 charts x 60 points x 20 iterations = 8,400 (instead of 28 series x 60 x 20 = 33,600)
        XCTAssertEqual(dateFormatterCalls.withLock { $0 }, 7 * 60 * iterations)
        XCTAssertLessThan(lazyElapsed, eagerElapsed, "Lazy dashboard descriptor creation must be faster than eager construction")
        print("Dashboard 15-fund 60-point fixture (\(iterations) renders): eager=\(eagerElapsed), lazy=\(lazyElapsed)")
    }

    // MARK: - LazyAccessibleChartDescriptor Factory Tests

    func testLazyTimeSeriesFactoryGuardsMinPointsAndEmptySeries() {
        struct SamplePoint: Sendable {
            let date: Date
            let label: String
            let value: Double
        }

        let baseDate = parseISODate("2025-01-01")
        let onePoint = [SamplePoint(date: baseDate, label: "Jan 1", value: 100)]
        let twoPoints = [
            SamplePoint(date: baseDate, label: "Jan 1", value: 100),
            SamplePoint(date: baseDate.addingTimeInterval(86_400), label: "Jan 2", value: 150),
        ]
        let dateLabelCalls = OSAllocatedUnfairLock(initialState: 0)
        let trackedDateLabel: @Sendable (SamplePoint) -> String = { pt in
            dateLabelCalls.withLock { $0 += 1 }
            return pt.label
        }
        let specs: [AccessibleSeriesSpec<SamplePoint>] = [
            AccessibleSeriesSpec(name: "Value", value: \.value)
        ]

        XCTAssertNil(
            LazyAccessibleChartDescriptor.timeSeries(
                title: "Empty",
                summary: "Empty",
                points: [SamplePoint](),
                date: \.date,
                dateLabel: trackedDateLabel,
                yAxisTitle: "Value",
                yFormat: .currency(decimals: 2),
                series: specs
            )
        )
        XCTAssertNil(
            LazyAccessibleChartDescriptor.timeSeries(
                title: "Below Min",
                summary: "Single point",
                points: onePoint,
                minPoints: 2,
                date: \.date,
                dateLabel: trackedDateLabel,
                yAxisTitle: "Value",
                yFormat: .currency(decimals: 2),
                series: specs
            )
        )
        XCTAssertNotNil(
            LazyAccessibleChartDescriptor.timeSeries(
                title: "Default Min",
                summary: "Single point allowed",
                points: onePoint,
                date: \.date,
                dateLabel: trackedDateLabel,
                yAxisTitle: "Value",
                yFormat: .currency(decimals: 2),
                series: specs
            )
        )
        XCTAssertNotNil(
            LazyAccessibleChartDescriptor.timeSeries(
                title: "Meets Min",
                summary: "Two points",
                points: twoPoints,
                minPoints: 2,
                date: \.date,
                dateLabel: trackedDateLabel,
                yAxisTitle: "Value",
                yFormat: .currency(decimals: 2),
                series: specs
            )
        )
        XCTAssertNil(
            LazyAccessibleChartDescriptor.timeSeries(
                title: "No Series",
                summary: "Empty series",
                points: twoPoints,
                date: \.date,
                dateLabel: trackedDateLabel,
                yAxisTitle: "Value",
                yFormat: .currency(decimals: 2),
                series: []
            )
        )
        XCTAssertEqual(dateLabelCalls.withLock { $0 }, 0, "Factory creation must never eagerly invoke dateLabel")
    }

    func testLazyTimeSeriesFactoryEqualityInteriorMutationAndZeroEagerFormatting() throws {
        struct SamplePoint: Sendable {
            let date: Date
            let label: String
            let value: Double
            let leverage: Double
        }

        let baseDate = parseISODate("2025-01-01")
        func makePoints(interiorValue: Double, interiorDateOffset: TimeInterval) -> [SamplePoint] {
            (0..<6).map { i in
                let offset = i == 3 ? interiorDateOffset : Double(i) * 86_400
                let val = i == 3 ? interiorValue : 10_000.0 + Double(i) * 500.0
                return SamplePoint(
                    date: baseDate.addingTimeInterval(offset),
                    label: "Day \(i)",
                    value: val,
                    leverage: 1.5 + Double(i) * 0.25
                )
            }
        }

        let originalPoints = makePoints(interiorValue: 11_500, interiorDateOffset: 3 * 86_400)
        let editedValuePoints = makePoints(interiorValue: 14_250, interiorDateOffset: 3 * 86_400)
        let shiftedDatePoints = makePoints(interiorValue: 11_500, interiorDateOffset: 3 * 86_400 + 3_600)
        let dateLabelCalls = OSAllocatedUnfairLock(initialState: 0)
        let trackedDateLabel: @Sendable (SamplePoint) -> String = { pt in
            dateLabelCalls.withLock { $0 += 1 }
            return pt.label
        }

        func makeDescriptor(
            points: [SamplePoint],
            primaryName: String = "Cash",
            bounds: ChartBounds? = nil,
            mode: String? = "d=2",
            leverageMax: Double = 5.0
        ) throws -> LazyAccessibleChartDescriptor {
            let leverageRange = sanitizedChartRange(0, leverageMax)
            return try XCTUnwrap(
                LazyAccessibleChartDescriptor.timeSeries(
                    title: "Capital & Leverage",
                    summary: "Summary",
                    points: points,
                    date: \.date,
                    dateLabel: trackedDateLabel,
                    yAxisTitle: "Capital",
                    yFormat: .currency(decimals: 2),
                    secondaryYDomain: leverageRange,
                    additionalAxes: [
                        AccessibleChartNumericAxis(title: "Leverage", range: leverageRange, format: .leverage)
                    ],
                    bounds: bounds,
                    mode: mode,
                    series: [
                        AccessibleSeriesSpec(name: primaryName, value: \.value),
                        AccessibleSeriesSpec(
                            name: "Leverage",
                            format: .leverage,
                            usesPrimaryYAxis: false,
                            additionalAxisIndex: 0,
                            value: \.leverage
                        ),
                    ]
                )
            )
        }

        let base = try makeDescriptor(points: originalPoints)
        let duplicate = try makeDescriptor(points: originalPoints)
        let editedValue = try makeDescriptor(points: editedValuePoints)
        let shiftedDate = try makeDescriptor(points: shiftedDatePoints)
        let renamedSeries = try makeDescriptor(points: originalPoints, primaryName: "Balance")
        let changedMode = try makeDescriptor(points: originalPoints, mode: "d=0")
        let changedBounds = try makeDescriptor(points: originalPoints, bounds: ChartBounds(yMin: 0, yMax: 20_000))
        let changedSecondary = try makeDescriptor(points: originalPoints, leverageMax: 8.0)

        XCTAssertEqual(base, duplicate)
        XCTAssertNotEqual(base, editedValue)
        XCTAssertNotEqual(base, shiftedDate)
        XCTAssertNotEqual(base, renamedSeries)
        XCTAssertNotEqual(base, changedMode)
        XCTAssertNotEqual(base, changedBounds)
        XCTAssertNotEqual(base, changedSecondary)
        XCTAssertEqual(dateLabelCalls.withLock { $0 }, 0, "Factory creation and equality checks must invoke zero dateLabel calls")

        let ax = editedValue.makeChartDescriptor()
        XCTAssertEqual(dateLabelCalls.withLock { $0 }, editedValuePoints.count, "Realizing descriptor should hoist dateLabel once per point")
        XCTAssertEqual(ax.series.count, 2)
        XCTAssertEqual(ax.additionalAxes.count, 1)
        let interiorY = try XCTUnwrap(ax.series[0].dataPoints[3].yValue).__number
        XCTAssertEqual(interiorY, 14_250, accuracy: 0.001)
    }

    func testLazyStackedAreaFactoryComputesStackedYRangeAndDefersFormatting() throws {
        struct StackedPoint: Sendable {
            let date: Date
            let label: String
            let cash: Double
            let assets: Double
        }

        let baseDate = parseISODate("2025-01-01")
        let points = [
            StackedPoint(date: baseDate, label: "Jan 1", cash: 1_000, assets: 4_000),
            StackedPoint(date: baseDate.addingTimeInterval(86_400), label: "Jan 2", cash: 2_000, assets: 5_000),
            StackedPoint(date: baseDate.addingTimeInterval(2 * 86_400), label: "Jan 3", cash: 3_000, assets: 7_000),
        ]
        let editedPoints = [
            points[0],
            StackedPoint(date: points[1].date, label: points[1].label, cash: 2_500, assets: 5_000),
            points[2],
        ]

        let dateLabelCalls = OSAllocatedUnfairLock(initialState: 0)
        let trackedDateLabel: @Sendable (StackedPoint) -> String = { pt in
            dateLabelCalls.withLock { $0 += 1 }
            return pt.label
        }

        XCTAssertNil(
            LazyAccessibleChartDescriptor.stackedArea(
                title: "Liquid Value",
                summary: "Too few",
                points: Array(points.prefix(1)),
                minPoints: 2,
                date: \.date,
                dateLabel: trackedDateLabel,
                yAxisTitle: "Liquid Value",
                yFormat: .currency(decimals: 2),
                series: [
                    AccessibleSeriesSpec(name: "Cash", value: \.cash),
                    AccessibleSeriesSpec(name: "Assets", value: \.assets),
                ]
            )
        )
        XCTAssertNil(
            LazyAccessibleChartDescriptor.stackedArea(
                title: "Liquid Value",
                summary: "No series",
                points: points,
                minPoints: 2,
                date: \.date,
                dateLabel: trackedDateLabel,
                yAxisTitle: "Liquid Value",
                yFormat: .currency(decimals: 2),
                series: []
            )
        )

        let base = try XCTUnwrap(
            LazyAccessibleChartDescriptor.stackedArea(
                title: "Liquid Value",
                summary: "Stacked summary",
                points: points,
                minPoints: 2,
                date: \.date,
                dateLabel: trackedDateLabel,
                yAxisTitle: "Liquid Value",
                yFormat: .currency(decimals: 2),
                series: [
                    AccessibleSeriesSpec(name: "Cash", value: \.cash),
                    AccessibleSeriesSpec(name: "Assets", value: \.assets),
                ]
            )
        )
        let duplicate = try XCTUnwrap(
            LazyAccessibleChartDescriptor.stackedArea(
                title: "Liquid Value",
                summary: "Stacked summary",
                points: points,
                minPoints: 2,
                date: \.date,
                dateLabel: trackedDateLabel,
                yAxisTitle: "Liquid Value",
                yFormat: .currency(decimals: 2),
                series: [
                    AccessibleSeriesSpec(name: "Cash", value: \.cash),
                    AccessibleSeriesSpec(name: "Assets", value: \.assets),
                ]
            )
        )
        let edited = try XCTUnwrap(
            LazyAccessibleChartDescriptor.stackedArea(
                title: "Liquid Value",
                summary: "Stacked summary",
                points: editedPoints,
                minPoints: 2,
                date: \.date,
                dateLabel: trackedDateLabel,
                yAxisTitle: "Liquid Value",
                yFormat: .currency(decimals: 2),
                series: [
                    AccessibleSeriesSpec(name: "Cash", value: \.cash),
                    AccessibleSeriesSpec(name: "Assets", value: \.assets),
                ]
            )
        )

        XCTAssertEqual(base, duplicate)
        XCTAssertNotEqual(base, edited)
        XCTAssertEqual(dateLabelCalls.withLock { $0 }, 0, "Stacked-area factory creation and equality must invoke zero dateLabel calls")

        let ax = base.makeChartDescriptor()
        XCTAssertEqual(dateLabelCalls.withLock { $0 }, points.count)
        XCTAssertEqual(ax.series.map(\.name), ["Cash", "Assets"])
        let yAxis = try XCTUnwrap(ax.yAxis)
        XCTAssertGreaterThanOrEqual(yAxis.range.upperBound, 10_000, "Stacked Y-axis must cover stacked total (3,000 + 7,000), not just max single series (7,000)")
    }

    // MARK: - Non-Finite Filtering

    func testTimeSeriesFiltersNonFiniteValuesPerSeriesWithoutDroppingValidSeries() throws {
        struct APYRow: Sendable {
            let date: Date
            let label: String
            let liquid: Double
            let realized: Double
        }

        let d1 = parseISODate("2025-01-01")
        let d2 = parseISODate("2025-01-15")
        let d3 = parseISODate("2025-02-01")
        let rows = [
            APYRow(date: d1, label: "2025-01-01", liquid: .infinity, realized: 0.10),
            APYRow(date: d2, label: "2025-01-15", liquid: 0.25, realized: .nan),
            APYRow(date: d3, label: "2025-02-01", liquid: 0.30, realized: 0.20),
        ]

        let descriptor = try XCTUnwrap(
            AccessibleChartDescriptor.timeSeries(
                title: "APY",
                summary: "Asymmetric non-finite APY test",
                points: rows,
                date: \.date,
                dateLabel: { formatTooltipDate($0.label) },
                yAxisTitle: "APY",
                yFormat: .percent,
                series: [
                    AccessibleSeriesSpec(name: "Liquid APY", value: \.liquid),
                    AccessibleSeriesSpec(name: "Realized APY", value: \.realized),
                ]
            )
        )

        XCTAssertEqual(descriptor.series.map(\.name), ["Liquid APY", "Realized APY"])
        // Liquid omits d1 (.infinity) and keeps d2, d3 without fabricating 0%.
        XCTAssertEqual(descriptor.series[0].points.count, 2)
        XCTAssertEqual(descriptor.series[0].points.map(\.y), [0.25, 0.30])
        XCTAssertFalse(descriptor.series[0].points.contains { $0.label?.contains(formatTooltipDate("2025-01-01")) == true })
        // Realized keeps d1 (valid) and d3, omitting only d2 (.nan).
        XCTAssertEqual(descriptor.series[1].points.count, 2)
        XCTAssertEqual(descriptor.series[1].points.map(\.y), [0.10, 0.20])
        XCTAssertTrue(descriptor.series[1].points[0].label?.contains(formatTooltipDate("2025-01-01")) == true)

        // When one entire series is non-finite, drop only that empty series and preserve the valid series.
        let oneEmptyRows = [
            APYRow(date: d1, label: "2025-01-01", liquid: .infinity, realized: 0.10),
            APYRow(date: d2, label: "2025-01-15", liquid: .nan, realized: 0.20),
        ]
        let oneEmptyDescriptor = try XCTUnwrap(
            AccessibleChartDescriptor.timeSeries(
                title: "APY",
                summary: "One empty series test",
                points: oneEmptyRows,
                date: \.date,
                dateLabel: { formatTooltipDate($0.label) },
                yAxisTitle: "APY",
                yFormat: .percent,
                series: [
                    AccessibleSeriesSpec(name: "Liquid APY", value: \.liquid),
                    AccessibleSeriesSpec(name: "Realized APY", value: \.realized),
                ]
            )
        )
        XCTAssertEqual(oneEmptyDescriptor.series.map(\.name), ["Realized APY"])
        XCTAssertEqual(oneEmptyDescriptor.series[0].points.map(\.y), [0.10, 0.20])

        // Lazy descriptor fingerprint must distinguish non-finite (omitted) from finite 0.0 (plotted).
        let zeroRows = [
            APYRow(date: d1, label: "2025-01-01", liquid: 0.0, realized: 0.10),
            APYRow(date: d2, label: "2025-01-15", liquid: 0.25, realized: 0.20),
        ]
        let infRows = [
            APYRow(date: d1, label: "2025-01-01", liquid: .infinity, realized: 0.10),
            APYRow(date: d2, label: "2025-01-15", liquid: 0.25, realized: 0.20),
        ]
        let lazyZero = try XCTUnwrap(
            LazyAccessibleChartDescriptor.timeSeries(
                title: "APY",
                summary: "Summary",
                points: zeroRows,
                date: \.date,
                dateLabel: { formatTooltipDate($0.label) },
                yAxisTitle: "APY",
                yFormat: .percent,
                series: [
                    AccessibleSeriesSpec(name: "Liquid APY", value: \.liquid),
                    AccessibleSeriesSpec(name: "Realized APY", value: \.realized),
                ]
            )
        )
        let lazyInf = try XCTUnwrap(
            LazyAccessibleChartDescriptor.timeSeries(
                title: "APY",
                summary: "Summary",
                points: infRows,
                date: \.date,
                dateLabel: { formatTooltipDate($0.label) },
                yAxisTitle: "APY",
                yFormat: .percent,
                series: [
                    AccessibleSeriesSpec(name: "Liquid APY", value: \.liquid),
                    AccessibleSeriesSpec(name: "Realized APY", value: \.realized),
                ]
            )
        )
        XCTAssertNotEqual(lazyZero, lazyInf, "Non-finite omitted points must not collide with finite 0.0 in lazy fingerprint")
    }

    // MARK: - Version-Keyed Descriptors & Deferred Summaries

    func testVersionedTimeSeriesDescriptorSkipsPerPointFingerprintingAndDefersSummary() throws {
        struct MetricPoint: Sendable {
            let date: Date
            let label: String
            let primary: Double
            let secondary: Double
        }

        let baseDate = parseISODate("2025-01-01")
        let points: [MetricPoint] = (0..<50).map { i in
            let date: Date = baseDate.addingTimeInterval(Double(i) * 86_400)
            let label: String = "2025-01-\(String(format: "%02d", (i % 28) + 1))"
            let primary: Double = Double(10_000 + i * 250)
            let secondary: Double = Double(9_000 + i * 200)
            return MetricPoint(date: date, label: label, primary: primary, secondary: secondary)
        }

        let valueCalls = OSAllocatedUnfairLock(initialState: 0)
        let dateLabelCalls = OSAllocatedUnfairLock(initialState: 0)
        let summaryCalls = OSAllocatedUnfairLock(initialState: 0)

        let trackedPrimary: @Sendable (MetricPoint) -> Double = { pt in
            valueCalls.withLock { $0 += 1 }
            return pt.primary
        }
        let trackedSecondary: @Sendable (MetricPoint) -> Double = { pt in
            valueCalls.withLock { $0 += 1 }
            return pt.secondary
        }
        let trackedDateLabel: @Sendable (MetricPoint) -> String = { pt in
            dateLabelCalls.withLock { $0 += 1 }
            return formatTooltipDate(pt.label)
        }
        let trackedSummary: @Sendable () -> String = {
            summaryCalls.withLock { $0 += 1 }
            return "Deferred summary for 50 points."
        }

        func makeVersioned(dataVersion: String, seriesNames: [String] = ["Value", "Invested"]) throws -> LazyAccessibleChartDescriptor {
            try XCTUnwrap(
                LazyAccessibleChartDescriptor.timeSeries(
                    title: "Portfolio Value",
                    summary: trackedSummary,
                    points: points,
                    date: \.date,
                    dateLabel: trackedDateLabel,
                    yAxisTitle: "Value",
                    yFormat: .currency(decimals: 2),
                    dataVersion: dataVersion,
                    series: [
                        AccessibleSeriesSpec(name: seriesNames[0], value: trackedPrimary),
                        AccessibleSeriesSpec(name: seriesNames[1], value: trackedSecondary),
                    ]
                )
            )
        }

        let v1a = try makeVersioned(dataVersion: "dash:1:all")
        let v1b = try makeVersioned(dataVersion: "dash:1:all")
        let v2 = try makeVersioned(dataVersion: "dash:2:all")
        let renamed = try makeVersioned(dataVersion: "dash:1:all", seriesNames: ["Equity", "Invested"])

        XCTAssertEqual(v1a, v1b)
        XCTAssertNotEqual(v1a, v2)
        XCTAssertNotEqual(v1a, renamed)
        XCTAssertEqual(valueCalls.withLock { $0 }, 0, "Version-keyed descriptor creation and == must not iterate per-point values")
        XCTAssertEqual(dateLabelCalls.withLock { $0 }, 0, "Version-keyed descriptor creation and == must not format date labels")
        XCTAssertEqual(summaryCalls.withLock { $0 }, 0, "Deferred summary must not execute during descriptor creation or == comparison")

        // Reading accessibilityLabel invokes only the deferred summary closure, never the point builder.
        XCTAssertEqual(v1a.accessibilityLabel, "Portfolio Value. Deferred summary for 50 points.")
        XCTAssertEqual(summaryCalls.withLock { $0 }, 1)
        XCTAssertEqual(valueCalls.withLock { $0 }, 0)
        XCTAssertEqual(dateLabelCalls.withLock { $0 }, 0)

        // Realizing the descriptor builds the full Audio Graph with all series and deferred summary.
        let ax = v1a.makeChartDescriptor()
        XCTAssertEqual(ax.title, "Portfolio Value")
        XCTAssertEqual(ax.summary, "Deferred summary for 50 points.")
        XCTAssertEqual(ax.series.map(\.name), ["Value", "Invested"])
        XCTAssertEqual(ax.series[0].dataPoints.count, points.count)
        XCTAssertGreaterThan(valueCalls.withLock { $0 }, 0)
        XCTAssertEqual(dateLabelCalls.withLock { $0 }, points.count)
    }

    func testVersionedStackedAreaDescriptorSkipsPerPointFingerprintingAndDefersSummary() throws {
        struct StackedRow: Sendable {
            let date: Date
            let label: String
            let values: [Double]
        }

        let baseDate = parseISODate("2025-01-01")
        let tickers = ["VOO", "TQQQ", "BTC"]
        let points: [StackedRow] = (0..<20).map { i in
            let date: Date = baseDate.addingTimeInterval(Double(i) * 86_400)
            let label: String = "2025-01-\(String(format: "%02d", i + 1))"
            let values: [Double] = [1_000 + Double(i * 100), 2_000 + Double(i * 50), 500 + Double(i * 25)]
            return StackedRow(date: date, label: label, values: values)
        }

        let valueCalls = OSAllocatedUnfairLock(initialState: 0)
        let summaryCalls = OSAllocatedUnfairLock(initialState: 0)

        let specs: [AccessibleSeriesSpec<StackedRow>] = tickers.enumerated().map { idx, ticker in
            AccessibleSeriesSpec(name: ticker) { pt in
                valueCalls.withLock { $0 += 1 }
                return pt.values[idx]
            }
        }

        let v1a = try XCTUnwrap(
            LazyAccessibleChartDescriptor.stackedArea(
                title: "Total Fund Size",
                summary: {
                    summaryCalls.withLock { $0 += 1 }
                    return "3 funds stacked."
                },
                points: points,
                date: \.date,
                dateLabel: { $0.label },
                yAxisTitle: "Fund Size",
                yFormat: .currency(decimals: 2),
                dataVersion: "dash:7:all",
                series: specs
            )
        )
        let v1b = try XCTUnwrap(
            LazyAccessibleChartDescriptor.stackedArea(
                title: "Total Fund Size",
                summary: {
                    summaryCalls.withLock { $0 += 1 }
                    return "3 funds stacked."
                },
                points: points,
                date: \.date,
                dateLabel: { $0.label },
                yAxisTitle: "Fund Size",
                yFormat: .currency(decimals: 2),
                dataVersion: "dash:7:all",
                series: specs
            )
        )
        let v2 = try XCTUnwrap(
            LazyAccessibleChartDescriptor.stackedArea(
                title: "Total Fund Size",
                summary: {
                    summaryCalls.withLock { $0 += 1 }
                    return "3 funds stacked."
                },
                points: points,
                date: \.date,
                dateLabel: { $0.label },
                yAxisTitle: "Fund Size",
                yFormat: .currency(decimals: 2),
                dataVersion: "dash:8:all",
                series: specs
            )
        )

        XCTAssertEqual(v1a, v1b)
        XCTAssertNotEqual(v1a, v2)
        XCTAssertEqual(valueCalls.withLock { $0 }, 0)
        XCTAssertEqual(summaryCalls.withLock { $0 }, 0)

        let ax = v1a.makeChartDescriptor()
        XCTAssertEqual(ax.series.map(\.name), tickers)
        let yAxis = try XCTUnwrap(ax.yAxis)
        // Last point stacked total = (1000+1900) + (2000+950) + (500+475) = 6825
        XCTAssertGreaterThanOrEqual(yAxis.range.upperBound, 6_825)
    }

    func testDeferredSummaryEvaluatesOnceWhenDataVersionIsNil() throws {
        struct SamplePoint: Sendable {
            let date: Date
            let label: String
            let value: Double
        }

        let baseDate = parseISODate("2025-01-01")
        let points = [
            SamplePoint(date: baseDate, label: "Jan 1", value: 100),
            SamplePoint(date: baseDate.addingTimeInterval(86_400), label: "Jan 2", value: 150),
        ]
        let specs: [AccessibleSeriesSpec<SamplePoint>] = [
            AccessibleSeriesSpec(name: "Value", value: \.value),
        ]

        let timeSeriesSummaryCalls = OSAllocatedUnfairLock(initialState: 0)
        let timeSeriesA = try XCTUnwrap(
            LazyAccessibleChartDescriptor.timeSeries(
                title: "Portfolio Value",
                summary: {
                    timeSeriesSummaryCalls.withLock { $0 += 1 }
                    return "Resolved time-series summary."
                },
                points: points,
                date: \.date,
                dateLabel: { $0.label },
                yAxisTitle: "Value",
                yFormat: .currency(decimals: 2),
                dataVersion: nil,
                series: specs
            )
        )
        let timeSeriesDifferentSummary = try XCTUnwrap(
            LazyAccessibleChartDescriptor.timeSeries(
                title: "Portfolio Value",
                summary: { "Different time-series summary." },
                points: points,
                date: \.date,
                dateLabel: { $0.label },
                yAxisTitle: "Value",
                yFormat: .currency(decimals: 2),
                dataVersion: nil,
                series: specs
            )
        )

        XCTAssertEqual(timeSeriesSummaryCalls.withLock { $0 }, 1, "Deferred timeSeries summary should evaluate once when dataVersion is nil")
        XCTAssertEqual(timeSeriesA.key.summary, "Resolved time-series summary.")
        XCTAssertNotEqual(timeSeriesA, timeSeriesDifferentSummary)
        XCTAssertEqual(timeSeriesA.accessibilityLabel, "Portfolio Value. Resolved time-series summary.")
        XCTAssertEqual(timeSeriesA.makeChartDescriptor().summary, "Resolved time-series summary.")
        XCTAssertEqual(timeSeriesSummaryCalls.withLock { $0 }, 1, "Stored nil-dataVersion summary must be reused without re-invoking closure")

        let stackedSummaryCalls = OSAllocatedUnfairLock(initialState: 0)
        let stackedA = try XCTUnwrap(
            LazyAccessibleChartDescriptor.stackedArea(
                title: "Total Fund Size",
                summary: {
                    stackedSummaryCalls.withLock { $0 += 1 }
                    return "Resolved stacked summary."
                },
                points: points,
                date: \.date,
                dateLabel: { $0.label },
                yAxisTitle: "Fund Size",
                yFormat: .currency(decimals: 2),
                dataVersion: nil,
                series: specs
            )
        )
        let stackedDifferentSummary = try XCTUnwrap(
            LazyAccessibleChartDescriptor.stackedArea(
                title: "Total Fund Size",
                summary: { "Different stacked summary." },
                points: points,
                date: \.date,
                dateLabel: { $0.label },
                yAxisTitle: "Fund Size",
                yFormat: .currency(decimals: 2),
                dataVersion: nil,
                series: specs
            )
        )

        XCTAssertEqual(stackedSummaryCalls.withLock { $0 }, 1, "Deferred stackedArea summary should evaluate once when dataVersion is nil")
        XCTAssertEqual(stackedA.key.summary, "Resolved stacked summary.")
        XCTAssertNotEqual(stackedA, stackedDifferentSummary)
        XCTAssertEqual(stackedA.accessibilityLabel, "Total Fund Size. Resolved stacked summary.")
        XCTAssertEqual(stackedA.makeChartDescriptor().summary, "Resolved stacked summary.")
        XCTAssertEqual(stackedSummaryCalls.withLock { $0 }, 1, "Stored nil-dataVersion summary must be reused without re-invoking closure")
    }

    func testVersionedDescriptorOutperformsContentFingerprintingForMultiFundSeries() throws {
        struct MultiFundRow: Sendable {
            let date: Date
            let label: String
            let values: [Double]
        }

        let pointCount = 119
        let fundCount = 40
        let tickers = (0..<fundCount).map { String(format: "F%02d", $0) }
        let baseDate = parseISODate("2025-01-01")
        let points: [MultiFundRow] = (0..<pointCount).map { p in
            let date: Date = baseDate.addingTimeInterval(Double(p) * 86_400)
            let label: String = "Day \(p)"
            let values: [Double] = (0..<fundCount).map { f in Double((f + 1) * 100 + p * 5) }
            return MultiFundRow(date: date, label: label, values: values)
        }
        let specs: [AccessibleSeriesSpec<MultiFundRow>] = tickers.enumerated().map { idx, ticker in
            AccessibleSeriesSpec(name: ticker) { $0.values[idx] }
        }

        func measureSeconds(iterations: Int, _ body: () -> LazyAccessibleChartDescriptor?) -> (seconds: Double, last: LazyAccessibleChartDescriptor?) {
            var last: LazyAccessibleChartDescriptor?
            let start = DispatchTime.now().uptimeNanoseconds
            for _ in 0..<iterations {
                last = body()
            }
            let elapsed = DispatchTime.now().uptimeNanoseconds - start
            return (Double(elapsed) / 1_000_000_000.0 / Double(iterations), last)
        }

        let iterations = 15
        let fingerprinted = measureSeconds(iterations: iterations) {
            LazyAccessibleChartDescriptor.stackedArea(
                title: "Total Fund Size",
                summary: "40 funds",
                points: points,
                date: \.date,
                dateLabel: { $0.label },
                yAxisTitle: "Fund Size",
                yFormat: .currency(decimals: 2),
                dataVersion: nil,
                series: specs
            )
        }
        let versioned = measureSeconds(iterations: iterations) {
            LazyAccessibleChartDescriptor.stackedArea(
                title: "Total Fund Size",
                summary: { "40 funds" },
                points: points,
                date: \.date,
                dateLabel: { $0.label },
                yAxisTitle: "Fund Size",
                yFormat: .currency(decimals: 2),
                dataVersion: "dash:42:all",
                series: specs
            )
        }

        let fpAX = try XCTUnwrap(fingerprinted.last).makeChartDescriptor()
        let verAX = try XCTUnwrap(versioned.last).makeChartDescriptor()
        XCTAssertEqual(verAX.series.map(\.name), fpAX.series.map(\.name))
        XCTAssertEqual(verAX.yAxis?.range, fpAX.yAxis?.range)
        XCTAssertLessThan(
            versioned.seconds,
            fingerprinted.seconds,
            "Expected version-keyed descriptor creation (\(versioned.seconds)s) to beat full-content fingerprinting (\(fingerprinted.seconds)s) for P=\(pointCount), F=\(fundCount)"
        )
    }

    // MARK: - Cash Fund Single-Series Chart Descriptors & Readouts

    func testValueChartCashModeOmitsTargetSeriesFromDescriptorAndReadout() throws {
        let points = [
            ValuePoint(id: "2026-01-01", date: "2026-01-01", value: 10_000, invested: 10_000, target: 0),
            ValuePoint(id: "2026-02-01", date: "2026-02-01", value: 10_040, invested: 10_000, target: 0),
        ]

        let cashDesc = try XCTUnwrap(
            ValueChartView.makeChartDescriptor(points: points, dollarDecimals: 2, showTarget: false, dataVersion: "cash#1")
        )
        let standardDesc = try XCTUnwrap(
            ValueChartView.makeChartDescriptor(points: points, dollarDecimals: 2, showTarget: true, dataVersion: "cash#1")
        )

        XCTAssertNotEqual(cashDesc, standardDesc, "Cash and standard ValueChartView descriptors must compare distinct")

        let cashAX = cashDesc.makeChartDescriptor()
        XCTAssertEqual(cashAX.series.map(\.name), ["Value", "Invested"])
        XCTAssertFalse(cashDesc.accessibilityLabel.contains("Target"))
        XCTAssertFalse(cashAX.summary?.contains("Target") == true)

        let standardAX = standardDesc.makeChartDescriptor()
        XCTAssertEqual(standardAX.series.map(\.name), ["Value", "Invested", "Target"])
        XCTAssertTrue(standardDesc.accessibilityLabel.contains("Target"))

        let cashReadout = ValueChartView.readoutLines(for: points[1], dollarDecimals: 2, showTarget: false)
        XCTAssertEqual(cashReadout.map(\.label), ["Value", "Invested"])

        let standardReadout = ValueChartView.readoutLines(for: points[1], dollarDecimals: 2, showTarget: true)
        XCTAssertEqual(standardReadout.map(\.label), ["Value", "Invested", "Target"])
    }

    func testPLAndAPYChartsCashModeOmitDuplicateLiquidSeries() throws {
        let plPoints = [
            PLPoint(id: "2026-01-01", date: "2026-01-01", realized: 15, liquid: 15),
            PLPoint(id: "2026-02-01", date: "2026-02-01", realized: 42.5, liquid: 42.5),
        ]

        let cashPL = try XCTUnwrap(PLChartView.makeChartDescriptor(points: plPoints, dollarDecimals: 2, isCash: true, dataVersion: "cash#1"))
        let stockPL = try XCTUnwrap(PLChartView.makeChartDescriptor(points: plPoints, dollarDecimals: 2, isCash: false, dataVersion: "cash#1"))
        XCTAssertNotEqual(cashPL, stockPL)

        let cashPLAX = cashPL.makeChartDescriptor()
        XCTAssertEqual(cashPLAX.series.map(\.name), ["Realized"])
        XCTAssertFalse(cashPL.accessibilityLabel.contains("Liquid"))
        XCTAssertFalse(cashPLAX.summary?.contains("Liquid") == true)

        let stockPLAX = stockPL.makeChartDescriptor()
        XCTAssertEqual(stockPLAX.series.map(\.name), ["Realized", "Liquid"])
        XCTAssertTrue(stockPL.accessibilityLabel.contains("Liquid"))

        let cashPLReadout = DualSeriesChartCard<PLPoint>.readoutLines(
            for: plPoints[1],
            primary: PLChartView.primarySeries(),
            secondary: PLChartView.secondarySeries(isCash: true),
            formatValue: { formatCurrency($0, decimals: 2) }
        )
        XCTAssertEqual(cashPLReadout.map(\.label), ["Realized"])

        let apyPoints = [
            APYPoint(id: "2026-01-01", date: "2026-01-01", realizedAPY: 0.04, liquidAPY: 0.04),
            APYPoint(id: "2026-02-01", date: "2026-02-01", realizedAPY: 0.045, liquidAPY: 0.045),
        ]

        let cashAPY = try XCTUnwrap(APYChartView.makeChartDescriptor(points: apyPoints, isCash: true, dataVersion: "cash#1"))
        let stockAPY = try XCTUnwrap(APYChartView.makeChartDescriptor(points: apyPoints, isCash: false, dataVersion: "cash#1"))
        XCTAssertNotEqual(cashAPY, stockAPY)

        let cashAPYAX = cashAPY.makeChartDescriptor()
        XCTAssertEqual(cashAPYAX.series.map(\.name), ["Realized APY"])
        XCTAssertFalse(cashAPY.accessibilityLabel.contains("Liquid"))
        XCTAssertFalse(cashAPYAX.summary?.contains("Liquid") == true)

        let stockAPYAX = stockAPY.makeChartDescriptor()
        XCTAssertEqual(stockAPYAX.series.map(\.name), ["Realized APY", "Liquid APY"])
        XCTAssertTrue(stockAPY.accessibilityLabel.contains("Liquid"))

        let cashAPYReadout = DualSeriesChartCard<APYPoint>.readoutLines(
            for: apyPoints[1],
            primary: APYChartView.primarySeries(),
            secondary: APYChartView.secondarySeries(isCash: true),
            formatValue: { formatPercent($0) }
        )
        XCTAssertEqual(cashAPYReadout.map(\.label), ["Realized"])
    }
}
