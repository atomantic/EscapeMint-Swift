import SwiftUI
import XCTest
@testable import EscapeMint

final class FundCardViewTests: XCTestCase {

    // MARK: - Helpers

    private func makeSummary(
        fundType: FundType = .stock,
        status: FundStatus = .active,
        fundSize: Double = 10_000,
        currentValue: Double = 11_250,
        realizedGains: Double = 0,
        realizedAPY: Double = 0,
        liquidAPY: Double = 0,
        cashInterestUsd: Double = 0,
        entries: [FundEntry] = []
    ) -> FundSummary {
        var config = fundTypeDefaults[fundType]!
        config.platform = "robinhood"
        config.ticker = fundType == .cash ? "CASH" : "VOO"
        config.status = status

        let fund = FundData(
            platform: "robinhood",
            ticker: config.ticker ?? "VOO",
            config: config,
            entries: entries
        )

        let metrics = FundMetrics(
            id: fund.id,
            platform: fund.platform,
            ticker: fund.ticker,
            status: status,
            fundType: fundType,
            category: config.category,
            fundSize: fundSize,
            currentValue: currentValue,
            startInput: fundSize,
            daysActive: 90,
            timeWeightedFundSize: fundSize,
            realizedGains: realizedGains,
            unrealizedGains: currentValue - fundSize,
            realizedAPY: realizedAPY,
            liquidAPY: liquidAPY,
            projectedAnnualReturn: 0,
            gainUsd: currentValue - fundSize,
            gainPct: 0,
            totalDividends: 0,
            totalExpenses: 0,
            totalCashInterest: cashInterestUsd
        )

        var state = FundState()
        state.actualValueUsd = currentValue
        state.realizedGainsUsd = realizedGains
        state.cashInterestUsd = cashInterestUsd

        return FundSummary(fund, metrics: metrics, state: state, asOfDate: "2025-04-01")
    }

    // MARK: - Closed Funds

    func testClosedFundStatsPositive() {
        let summary = makeSummary(
            fundType: .stock,
            status: .closed,
            fundSize: 5_000,
            currentValue: 0,
            realizedGains: 750,
            realizedAPY: 0.185
        )

        let stats = FundCardView.stats(for: summary)
        XCTAssertEqual(stats, [
            FundCardView.CardStat(
                label: "Size",
                value: formatCurrency(5_000),
                color: .textPrimary,
                trend: .neutral
            ),
            FundCardView.CardStat(
                label: "Realized $",
                value: formatCurrencySigned(750),
                color: .brandMint,
                trend: .gain
            ),
            FundCardView.CardStat(
                label: "Realized %",
                value: formatPercentSigned(0.185),
                color: .brandMint,
                trend: .gain
            ),
        ])
    }

    func testClosedFundStatsNegativeAndZero() {
        let negativeSummary = makeSummary(
            fundType: .stock,
            status: .closed,
            fundSize: 4_000,
            currentValue: 0,
            realizedGains: -320,
            realizedAPY: -0.08
        )

        let negativeStats = FundCardView.stats(for: negativeSummary)
        XCTAssertEqual(negativeStats, [
            FundCardView.CardStat(
                label: "Size",
                value: formatCurrency(4_000),
                color: .textPrimary,
                trend: .neutral
            ),
            FundCardView.CardStat(
                label: "Realized $",
                value: formatCurrencySigned(-320),
                color: .destructiveText,
                trend: .loss
            ),
            FundCardView.CardStat(
                label: "Realized %",
                value: formatPercentSigned(-0.08),
                color: .destructiveText,
                trend: .loss
            ),
        ])

        // Closed funds use Color.gain(..., includingZero: true) so zero stays mint with .neutral trend.
        let zeroSummary = makeSummary(
            fundType: .stock,
            status: .closed,
            fundSize: 4_000,
            currentValue: 0,
            realizedGains: 0,
            realizedAPY: 0
        )

        let zeroStats = FundCardView.stats(for: zeroSummary)
        XCTAssertEqual(zeroStats, [
            FundCardView.CardStat(
                label: "Size",
                value: formatCurrency(4_000),
                color: .textPrimary,
                trend: .neutral
            ),
            FundCardView.CardStat(
                label: "Realized $",
                value: formatCurrencySigned(0),
                color: .brandMint,
                trend: .neutral
            ),
            FundCardView.CardStat(
                label: "Realized %",
                value: formatPercentSigned(0),
                color: .brandMint,
                trend: .neutral
            ),
        ])
    }

    // MARK: - Cash Funds

    func testCashFundStatsZeroInterestAndAPY() {
        let summary = makeSummary(
            fundType: .cash,
            status: .active,
            fundSize: 10_000,
            currentValue: 10_000,
            realizedAPY: 0,
            cashInterestUsd: 0
        )

        let stats = FundCardView.stats(for: summary)
        XCTAssertEqual(stats, [
            FundCardView.CardStat(
                label: "Balance",
                value: formatCurrency(10_000),
                color: .textPrimary,
                trend: .neutral
            ),
            FundCardView.CardStat(
                label: "Interest",
                value: "+\(formatCurrency(0))",
                color: .brandMint,
                trend: .neutral
            ),
            FundCardView.CardStat(
                label: "APY",
                value: formatPercent(0),
                color: .textMuted,
                trend: .neutral
            ),
        ])
    }

    func testCashFundStatsPositiveInterestAndAPY() {
        let summary = makeSummary(
            fundType: .cash,
            status: .active,
            fundSize: 10_000,
            currentValue: 10_068,
            realizedAPY: 0.0425,
            cashInterestUsd: 68
        )

        let stats = FundCardView.stats(for: summary)
        XCTAssertEqual(stats, [
            FundCardView.CardStat(
                label: "Balance",
                value: formatCurrency(10_068),
                color: .textPrimary,
                trend: .neutral
            ),
            FundCardView.CardStat(
                label: "Interest",
                value: "+\(formatCurrency(68))",
                color: .brandMint,
                trend: .inflow
            ),
            FundCardView.CardStat(
                label: "APY",
                value: formatPercent(0.0425),
                color: .brandMint,
                trend: .gain
            ),
        ])
    }

    // MARK: - Trading Funds

    func testTradingFundStatsPositiveAndNegative() {
        let summary = makeSummary(
            fundType: .stock,
            status: .active,
            fundSize: 5_000,
            currentValue: 5_420,
            realizedAPY: 0.142,
            liquidAPY: -0.031
        )

        let stats = FundCardView.stats(for: summary)
        XCTAssertEqual(stats, [
            FundCardView.CardStat(
                label: "Size",
                value: formatCurrency(5_000),
                color: .textPrimary,
                trend: .neutral
            ),
            FundCardView.CardStat(
                label: "Value",
                value: formatCurrency(5_420),
                color: .textPrimary,
                trend: .neutral
            ),
            FundCardView.CardStat(
                label: "Realized %",
                value: formatPercentSigned(0.142),
                color: .brandMint,
                trend: .gain
            ),
            FundCardView.CardStat(
                label: "Liquid %",
                value: formatPercentSigned(-0.031),
                color: .destructiveText,
                trend: .loss
            ),
        ])
    }

    func testTradingFundStatsZeroUsesExcludingZeroGainColor() {
        // Trading Realized % and Liquid % use Color.gain(..., includingZero: false),
        // so exactly zero renders .destructiveText while MetricTrend.forValue(0) stays .neutral.
        let summary = makeSummary(
            fundType: .crypto,
            status: .active,
            fundSize: 2_000,
            currentValue: 2_000,
            realizedAPY: 0,
            liquidAPY: 0
        )

        let stats = FundCardView.stats(for: summary)
        XCTAssertEqual(stats, [
            FundCardView.CardStat(
                label: "Size",
                value: formatCurrency(2_000),
                color: .textPrimary,
                trend: .neutral
            ),
            FundCardView.CardStat(
                label: "Value",
                value: formatCurrency(2_000),
                color: .textPrimary,
                trend: .neutral
            ),
            FundCardView.CardStat(
                label: "Realized %",
                value: formatPercentSigned(0),
                color: .destructiveText,
                trend: .neutral
            ),
            FundCardView.CardStat(
                label: "Liquid %",
                value: formatPercentSigned(0),
                color: .destructiveText,
                trend: .neutral
            ),
        ])
    }
}
