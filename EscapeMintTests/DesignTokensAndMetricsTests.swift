import SwiftUI
import XCTest
@testable import EscapeMint

final class DesignTokensAndMetricsTests: XCTestCase {

    // MARK: - Shared Design Tokens

    func testGainColorTokenSemantics() {
        XCTAssertEqual(Color.gain(10), .brandMint)
        XCTAssertEqual(Color.gain(0), .brandMint)
        XCTAssertEqual(Color.gain(0, includingZero: false), .destructiveText)
        XCTAssertEqual(Color.gain(-0.01), .destructiveText)
    }

    func testStringActionColorTokensMatchFundActionTokens() {
        XCTAssertEqual(Color.forAction("BUY"), Color.forAction(FundAction.BUY))
        XCTAssertEqual(Color.forAction("buy"), Color.forAction(FundAction.BUY))
        XCTAssertEqual(Color.forAction("DEPOSIT"), Color.forAction(FundAction.DEPOSIT))
        XCTAssertEqual(Color.forAction("SELL"), Color.forAction(FundAction.SELL))
        XCTAssertEqual(Color.forAction("WITHDRAW"), Color.forAction(FundAction.WITHDRAW))
        XCTAssertEqual(Color.forAction("HOLD"), Color.forAction(FundAction.HOLD))
        XCTAssertEqual(Color.forAction(nil as String?), Color.forAction(nil as FundAction?))

        XCTAssertEqual(Color.backgroundForAction("BUY"), Color.backgroundForAction(FundAction.BUY))
        XCTAssertEqual(Color.backgroundForAction("DEPOSIT"), Color.backgroundForAction(FundAction.DEPOSIT))
        XCTAssertEqual(Color.backgroundForAction("SELL"), Color.backgroundForAction(FundAction.SELL))
        XCTAssertEqual(Color.backgroundForAction("WITHDRAW"), Color.backgroundForAction(FundAction.WITHDRAW))
        XCTAssertEqual(Color.backgroundForAction("HOLD"), Color.backgroundForAction(FundAction.HOLD))
    }

    // MARK: - Metric Accessibility

    func testMetricAccessibilityDirectionSuffix() {
        XCTAssertEqual(MetricAccessibility.directionSuffix(value: "+12.5%", color: .brandMint), ", gain")
        XCTAssertEqual(MetricAccessibility.directionSuffix(value: "-4.2%", color: .destructiveText), ", loss")
        XCTAssertEqual(MetricAccessibility.directionSuffix(value: "-4.2%", color: .red), ", loss")
        XCTAssertEqual(MetricAccessibility.directionSuffix(value: "$1,000", color: .textPrimary), "")
        XCTAssertEqual(MetricAccessibility.directionSuffix(value: "$1,000", color: nil), "")
        XCTAssertEqual(
            MetricAccessibility.directionSuffix(value: "0%", color: .brandMint, explicitDirection: "flat"),
            ", flat"
        )
    }

    func testMetricAccessibilityIdentifier() {
        XCTAssertEqual(MetricAccessibility.identifier(for: "Realized APY"), "metric-realized-apy")
        XCTAssertEqual(MetricAccessibility.identifier(for: "Liquid APY"), "metric-liquid-apy")
        XCTAssertEqual(MetricAccessibility.identifier(for: "Total Fund Size"), "metric-total-fund-size")
    }

    // MARK: - Dashboard Metric Descriptors

    func testDashboardMetricDescriptorsUseFullLabelsSubtitlesAndTooltips() {
        var portfolio = PortfolioMetrics()
        portfolio.totalFundSize = 25_000
        portfolio.totalValue = 28_500
        portfolio.totalStartInput = 20_000
        portfolio.totalTimeWeightedFundSize = 22_000
        portfolio.totalDaysActive = 180
        portfolio.totalRealizedGains = 1_200
        portfolio.totalUnrealizedGains = 2_300
        portfolio.realizedAPY = 0.145
        portfolio.liquidAPY = 0.212
        portfolio.projectedAnnualReturn = 3_625
        portfolio.totalGainUsd = 3_500
        portfolio.activeFunds = 3
        portfolio.cashBalance = 1_500
        portfolio.totalInterest = 45

        let descriptors = dashboardMetricDescriptors(for: portfolio, cashFundCount: 1)
        let labels = descriptors.map(\.label)

        XCTAssertEqual(labels, [
            "Total Fund Size",
            "Current Value",
            "Realized Gain",
            "Realized APY",
            "Unrealized Gain",
            "Liquid Gain",
            "Liquid APY",
            "Projected Annual",
            "Cash Balance",
        ])

        for descriptor in descriptors {
            XCTAssertFalse(descriptor.tooltip.isEmpty, "Missing tooltip for \(descriptor.label)")
            XCTAssertNotNil(descriptor.sub, "Missing subtitle for \(descriptor.label)")
            XCTAssertFalse(descriptor.sub?.isEmpty ?? true, "Empty subtitle for \(descriptor.label)")
        }
    }

    func testDashboardMetricDescriptorsOmitCashWhenBalanceIsZero() {
        let portfolio = PortfolioMetrics()
        let descriptors = dashboardMetricDescriptors(for: portfolio, cashFundCount: 0)
        XCTAssertEqual(descriptors.count, 8)
        XCTAssertFalse(descriptors.contains { $0.label == "Cash Balance" })
    }

    func testDashboardFundsSummaryDescriptorsCarryCanonicalTooltips() {
        var portfolio = PortfolioMetrics()
        portfolio.totalFundSize = 25_000
        portfolio.totalValue = 28_500
        portfolio.totalRealizedGains = 1_200
        portfolio.totalGainUsd = 3_500
        portfolio.activeFunds = 3

        let canonical = Dictionary(
            uniqueKeysWithValues: dashboardMetricDescriptors(for: portfolio, cashFundCount: 0).map { ($0.label, $0.tooltip) }
        )
        let summaryDescriptors = dashboardFundsSummaryDescriptors(for: portfolio)

        XCTAssertEqual(summaryDescriptors.map(\.label), ["Fund Size", "Value", "Realized", "Liquid"])
        XCTAssertEqual(summaryDescriptors[0].tooltip, canonical["Total Fund Size"])
        XCTAssertEqual(summaryDescriptors[1].tooltip, canonical["Current Value"])
        XCTAssertEqual(summaryDescriptors[2].tooltip, canonical["Realized Gain"])
        XCTAssertEqual(summaryDescriptors[3].tooltip, canonical["Liquid Gain"])
        for descriptor in summaryDescriptors {
            XCTAssertFalse(descriptor.tooltip.isEmpty, "Missing tooltip for \(descriptor.label)")
        }
    }

    // MARK: - Help Popover Content

    func testDCAHelpFallbackUsesScannableParagraphs() {
        let paragraphs = DCAHelp.fallback
            .components(separatedBy: "\n\n")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        XCTAssertGreaterThanOrEqual(paragraphs.count, 3, "DCAHelp.fallback should be split into scannable paragraphs")
        XCTAssertTrue(DCAHelp.fallback.contains("1x ticker"))
        XCTAssertTrue(DCAHelp.fallback.contains("do not turn on margin"))
    }

    @MainActor
    func testHelpPopoverContentPreservesTitleAndMessage() {
        let popover = HelpPopoverContent(title: "1x fallback", message: DCAHelp.fallback)
        XCTAssertEqual(popover.title, "1x fallback")
        XCTAssertEqual(popover.message, DCAHelp.fallback)
    }
}
