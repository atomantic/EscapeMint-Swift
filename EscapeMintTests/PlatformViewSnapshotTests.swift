import XCTest
@testable import EscapeMint

final class PlatformViewSnapshotTests: XCTestCase {

    // MARK: - PlatformDetailSnapshot

    func testPlatformDetailSnapshotAggregatesActiveOnlyAndAllFundMetrics() {
        let summaries = [
            makeSummary(
                platform: "robinhood",
                ticker: "tqqq",
                status: .active,
                fundSize: 10_000,
                currentValue: 8_500,
                startInput: 7_000,
                cash: 1_500,
                unrealizedGains: 1_500,
                realizedGains: 400,
                totalDividends: 120,
                totalExpenses: 35,
                totalCashInterest: 60
            ),
            makeSummary(
                platform: "robinhood",
                ticker: "spxl",
                status: nil, // nil status defaults to active
                fundSize: 20_000,
                currentValue: 18_000,
                startInput: 15_000,
                cash: 2_000,
                unrealizedGains: 3_000,
                realizedGains: 600,
                totalDividends: 200,
                totalExpenses: 50,
                totalCashInterest: 90
            ),
            makeSummary(
                platform: "robinhood",
                ticker: "soxl",
                status: .closed,
                fundSize: 5_000,
                currentValue: 1_200,
                startInput: 4_000,
                cash: 800,
                unrealizedGains: -250,
                realizedGains: 900,
                totalDividends: 80,
                totalExpenses: 15,
                totalCashInterest: 40
            ),
            // Different platform — must be excluded from robinhood snapshot
            makeSummary(
                platform: "coinbase",
                ticker: "btc",
                status: .active,
                fundSize: 50_000,
                currentValue: 45_000,
                startInput: 30_000,
                cash: 5_000,
                unrealizedGains: 15_000,
                realizedGains: 2_000,
                totalDividends: 0,
                totalExpenses: 100,
                totalCashInterest: 200
            )
        ]

        let snapshot = PlatformDetailSnapshot.build(from: summaries, platform: "robinhood")

        XCTAssertFalse(snapshot.isEmpty)
        XCTAssertEqual(snapshot.activeSummaries.map(\.fund.ticker), ["spxl", "tqqq"])
        XCTAssertEqual(snapshot.closedSummaries.map(\.fund.ticker), ["soxl"])
        XCTAssertEqual(snapshot.orderedSummaries.map(\.fund.ticker), ["spxl", "tqqq", "soxl"])

        // Active-only totals (closed fund excluded)
        XCTAssertEqual(snapshot.totalFundSize, 30_000, accuracy: 0.001)
        XCTAssertEqual(snapshot.totalValue, 26_500, accuracy: 0.001)
        XCTAssertEqual(snapshot.totalInvested, 22_000, accuracy: 0.001)
        XCTAssertEqual(snapshot.totalCash, 3_500, accuracy: 0.001)

        // All-fund totals (active + closed included)
        XCTAssertEqual(snapshot.totalUnrealized, 4_250, accuracy: 0.001)
        XCTAssertEqual(snapshot.totalRealized, 1_900, accuracy: 0.001)
        XCTAssertEqual(snapshot.totalDividends, 400, accuracy: 0.001)
        XCTAssertEqual(snapshot.totalExpenses, 100, accuracy: 0.001)
        XCTAssertEqual(snapshot.totalInterest, 190, accuracy: 0.001)

        // Derived P&L
        XCTAssertEqual(snapshot.liquidPL, 6_150, accuracy: 0.001)
        XCTAssertEqual(snapshot.liquidPct, 6_150.0 / 22_000.0, accuracy: 0.000_001)
    }

    func testPlatformDetailSnapshotSortsActiveAndClosedByCurrentValueDescending() {
        let summaries = [
            makeSummary(platform: "fidelity", ticker: "a", status: .active, currentValue: 1_000),
            makeSummary(platform: "fidelity", ticker: "b", status: .closed, currentValue: 200),
            makeSummary(platform: "fidelity", ticker: "c", status: .active, currentValue: 9_000),
            makeSummary(platform: "fidelity", ticker: "d", status: .closed, currentValue: 5_000),
            makeSummary(platform: "fidelity", ticker: "e", status: .active, currentValue: 4_500),
            makeSummary(platform: "fidelity", ticker: "f", status: .closed, currentValue: 1_500)
        ]

        let snapshot = PlatformDetailSnapshot.build(from: summaries, platform: "fidelity")

        XCTAssertEqual(snapshot.activeSummaries.map(\.fund.ticker), ["c", "e", "a"])
        XCTAssertEqual(snapshot.closedSummaries.map(\.fund.ticker), ["d", "f", "b"])
        XCTAssertEqual(snapshot.orderedSummaries.map(\.fund.ticker), ["c", "e", "a", "d", "f", "b"])
    }

    func testPlatformDetailSnapshotEmptyAndClosedOnlyPlatforms() {
        let summaries = [
            makeSummary(
                platform: "archive",
                ticker: "old",
                status: .closed,
                fundSize: 10_000,
                currentValue: 0,
                startInput: 8_000,
                cash: 500,
                unrealizedGains: 0,
                realizedGains: 1_250,
                totalDividends: 75,
                totalExpenses: 25,
                totalCashInterest: 10
            )
        ]

        let missing = PlatformDetailSnapshot.build(from: summaries, platform: "nonexistent")
        XCTAssertTrue(missing.isEmpty)
        XCTAssertTrue(missing.activeSummaries.isEmpty)
        XCTAssertTrue(missing.closedSummaries.isEmpty)
        XCTAssertTrue(missing.orderedSummaries.isEmpty)
        XCTAssertEqual(missing.totalFundSize, 0)
        XCTAssertEqual(missing.totalValue, 0)
        XCTAssertEqual(missing.totalInvested, 0)
        XCTAssertEqual(missing.totalCash, 0)
        XCTAssertEqual(missing.totalUnrealized, 0)
        XCTAssertEqual(missing.totalRealized, 0)
        XCTAssertEqual(missing.liquidPL, 0)
        XCTAssertEqual(missing.liquidPct, 0)

        let emptyInput = PlatformDetailSnapshot.build(from: [], platform: "archive")
        XCTAssertTrue(emptyInput.isEmpty)

        let closedOnly = PlatformDetailSnapshot.build(from: summaries, platform: "archive")
        XCTAssertFalse(closedOnly.isEmpty)
        XCTAssertTrue(closedOnly.activeSummaries.isEmpty)
        XCTAssertEqual(closedOnly.closedSummaries.count, 1)
        XCTAssertEqual(closedOnly.totalFundSize, 0)
        XCTAssertEqual(closedOnly.totalValue, 0)
        XCTAssertEqual(closedOnly.totalInvested, 0)
        XCTAssertEqual(closedOnly.totalCash, 0)
        XCTAssertEqual(closedOnly.totalRealized, 1_250, accuracy: 0.001)
        XCTAssertEqual(closedOnly.totalDividends, 75, accuracy: 0.001)
        XCTAssertEqual(closedOnly.totalExpenses, 25, accuracy: 0.001)
        XCTAssertEqual(closedOnly.totalInterest, 10, accuracy: 0.001)
        XCTAssertEqual(closedOnly.liquidPL, 1_250, accuracy: 0.001)
        XCTAssertEqual(closedOnly.liquidPct, 0)
        XCTAssertEqual(closedOnly.activeFundCount, 0)
        XCTAssertEqual(closedOnly.totalFundCount, 1)
        XCTAssertEqual(closedOnly.fundsSummaryText, "0 active / 1 total")
    }

    func testPlatformDetailSnapshotFundsSummaryTextMatchesActiveAndTotalCounts() {
        let summaries = [
            makeSummary(platform: "robinhood", ticker: "tqqq", status: .active, currentValue: 1_000),
            makeSummary(platform: "robinhood", ticker: "spxl", status: nil, currentValue: 2_000),
            makeSummary(platform: "robinhood", ticker: "soxl", status: .closed, currentValue: 0),
        ]

        let snapshot = PlatformDetailSnapshot.build(from: summaries, platform: "robinhood")
        XCTAssertEqual(snapshot.activeFundCount, 2)
        XCTAssertEqual(snapshot.totalFundCount, 3)
        XCTAssertEqual(snapshot.fundsSummaryText, "2 active / 3 total")
    }

    func testPlatformDetailTableHeadersSpellOutRealizedAndLiquidAPY() {
        XCTAssertTrue(PlatformDetailView.fundTableHeaders.contains("Realized APY"))
        XCTAssertTrue(PlatformDetailView.fundTableHeaders.contains("Liquid APY"))
        XCTAssertFalse(PlatformDetailView.fundTableHeaders.contains("R.APY"))
        XCTAssertFalse(PlatformDetailView.fundTableHeaders.contains("L.APY"))
        XCTAssertGreaterThanOrEqual(PlatformDetailView.fundTableMinWidth, 1000)
    }

    // MARK: - PlatformsView.buildPlatformInfos

    func testBuildPlatformInfosAggregatesAndSortsByTotalValueDescending() {
        let summaries = [
            makeSummary(
                platform: "coinbase",
                ticker: "btc",
                status: .active,
                fundSize: 12_000,
                currentValue: 15_000,
                cash: 1_000,
                unrealizedGains: 3_000,
                realizedGains: 500
            ),
            makeSummary(
                platform: "coinbase",
                ticker: "eth",
                status: .closed,
                fundSize: 8_000,
                currentValue: 9_999, // closed — must not contribute to active totalValue/fundSize/cash
                cash: 400,
                unrealizedGains: -200,
                realizedGains: 1_100
            ),
            makeSummary(
                platform: "robinhood",
                ticker: "spxl",
                status: .active,
                fundSize: 25_000,
                currentValue: 22_000,
                cash: 3_000,
                unrealizedGains: 2_000,
                realizedGains: 800
            ),
            makeSummary(
                platform: "robinhood",
                ticker: "tqqq",
                status: .active,
                fundSize: 15_000,
                currentValue: 14_000,
                cash: 1_000,
                unrealizedGains: -500,
                realizedGains: 200
            ),
            makeSummary(
                platform: "archive",
                ticker: "old",
                status: .closed,
                fundSize: 5_000,
                currentValue: 5_000,
                cash: 250,
                unrealizedGains: 0,
                realizedGains: 750
            )
        ]

        let infos = PlatformsView.buildPlatformInfos(from: summaries)

        XCTAssertEqual(infos.map(\.name), ["robinhood", "coinbase", "archive"])

        let robinhood = infos[0]
        XCTAssertEqual(robinhood.fundCount, 2)
        XCTAssertEqual(robinhood.activeFundCount, 2)
        XCTAssertEqual(robinhood.totalValue, 36_000, accuracy: 0.001)
        XCTAssertEqual(robinhood.totalFundSize, 40_000, accuracy: 0.001)
        XCTAssertEqual(robinhood.totalRealized, 1_000, accuracy: 0.001)
        XCTAssertEqual(robinhood.totalUnrealized, 1_500, accuracy: 0.001)
        XCTAssertEqual(robinhood.cashBalance, 4_000, accuracy: 0.001)

        let coinbase = infos[1]
        XCTAssertEqual(coinbase.fundCount, 2)
        XCTAssertEqual(coinbase.activeFundCount, 1)
        XCTAssertEqual(coinbase.totalValue, 15_000, accuracy: 0.001)
        XCTAssertEqual(coinbase.totalFundSize, 12_000, accuracy: 0.001)
        XCTAssertEqual(coinbase.totalRealized, 1_600, accuracy: 0.001)
        XCTAssertEqual(coinbase.totalUnrealized, 2_800, accuracy: 0.001)
        XCTAssertEqual(coinbase.cashBalance, 1_000, accuracy: 0.001)

        let archive = infos[2]
        XCTAssertEqual(archive.fundCount, 1)
        XCTAssertEqual(archive.activeFundCount, 0)
        XCTAssertEqual(archive.totalValue, 0, accuracy: 0.001)
        XCTAssertEqual(archive.totalFundSize, 0, accuracy: 0.001)
        XCTAssertEqual(archive.totalRealized, 750, accuracy: 0.001)
        XCTAssertEqual(archive.totalUnrealized, 0, accuracy: 0.001)
        XCTAssertEqual(archive.cashBalance, 0, accuracy: 0.001)
    }

    func testBuildPlatformInfosEmptyInput() {
        XCTAssertTrue(PlatformsView.buildPlatformInfos(from: []).isEmpty)
    }

    // MARK: - PlatformsView.shouldShowEmptyState

    func testShouldShowEmptyStateHidesDuringInitialAndProgressiveLoad() {
        XCTAssertFalse(
            PlatformsView.shouldShowEmptyState(
                isEmpty: true,
                isLoaded: false,
                pendingFundCount: 0,
                readError: nil
            )
        )
        XCTAssertFalse(
            PlatformsView.shouldShowEmptyState(
                isEmpty: false,
                isLoaded: false,
                pendingFundCount: 0,
                readError: nil
            )
        )
    }

    func testShouldShowEmptyStateHidesWhenPendingICloudFundsExist() {
        XCTAssertFalse(
            PlatformsView.shouldShowEmptyState(
                isEmpty: true,
                isLoaded: true,
                pendingFundCount: 2,
                readError: nil
            )
        )
        XCTAssertFalse(
            PlatformsView.shouldShowEmptyState(
                isEmpty: false,
                isLoaded: true,
                pendingFundCount: 1,
                readError: nil
            )
        )
    }

    func testShouldShowEmptyStateHidesOnReadError() {
        XCTAssertFalse(
            PlatformsView.shouldShowEmptyState(
                isEmpty: true,
                isLoaded: true,
                pendingFundCount: 0,
                readError: "Failed to read funds directory"
            )
        )
        XCTAssertFalse(
            PlatformsView.shouldShowEmptyState(
                isEmpty: true,
                isLoaded: false,
                pendingFundCount: 0,
                readError: "Failed to read funds directory"
            )
        )
    }

    func testShouldShowEmptyStateHidesWhenPlatformsExistAndShowsWhenTrulyEmpty() {
        XCTAssertFalse(
            PlatformsView.shouldShowEmptyState(
                isEmpty: false,
                isLoaded: true,
                pendingFundCount: 0,
                readError: nil
            )
        )
        XCTAssertTrue(
            PlatformsView.shouldShowEmptyState(
                isEmpty: true,
                isLoaded: true,
                pendingFundCount: 0,
                readError: nil
            )
        )
    }

    #if os(macOS)
    @MainActor
    func testMacSidebarPlatformNavItemDisambiguatesActiveAndClosedSections() {
        let activeItem = MacContentView.NavItem.platform("robinhood", section: .active)
        let closedItem = MacContentView.NavItem.platform("robinhood", section: .closed)

        XCTAssertNotEqual(activeItem, closedItem)
        XCTAssertNotEqual(activeItem.id, closedItem.id)
        XCTAssertEqual(activeItem.id, "platform-active-robinhood")
        XCTAssertEqual(closedItem.id, "platform-closed-robinhood")
    }

    func testMacSidebarDefaultPlatformSectionPrefersActiveWhenPresent() {
        let activePlatforms: Set<String> = ["robinhood", "coinbase"]

        XCTAssertEqual(
            MacContentView.defaultPlatformSection(for: "robinhood", activePlatforms: activePlatforms),
            .active
        )
        XCTAssertEqual(
            MacContentView.defaultPlatformSection(for: "archive", activePlatforms: activePlatforms),
            .closed
        )
    }

    func testMacSidebarGroupingEmptyInput() {
        let snapshot = MacContentView.buildSidebarGrouping(from: [])

        XCTAssertTrue(snapshot.groupedActive.isEmpty)
        XCTAssertTrue(snapshot.groupedClosed.isEmpty)
        XCTAssertTrue(snapshot.activePlatforms.isEmpty)
    }

    func testMacSidebarGroupingPartitionsAndSortsPlatformsAndTickers() {
        let summaries = [
            makeSummary(platform: "robinhood", ticker: "tqqq", status: .active),
            makeSummary(platform: "robinhood", ticker: "AAPL", status: nil), // nil status defaults to active
            makeSummary(platform: "robinhood", ticker: "spxl", status: .active),
            makeSummary(platform: "coinbase", ticker: "eth", status: .active),
            makeSummary(platform: "coinbase", ticker: "BTC", status: .active),
            makeSummary(platform: "robinhood", ticker: "soxl", status: .closed),
            makeSummary(platform: "robinhood", ticker: "ARKK", status: .closed),
            makeSummary(platform: "archive", ticker: "oldB", status: .closed),
            makeSummary(platform: "archive", ticker: "olda", status: .closed)
        ]

        let snapshot = MacContentView.buildSidebarGrouping(from: summaries)

        XCTAssertEqual(snapshot.groupedActive.map(\.0), ["coinbase", "robinhood"])
        XCTAssertEqual(snapshot.groupedActive[0].1.map(\.ticker), ["BTC", "eth"])
        XCTAssertEqual(snapshot.groupedActive[1].1.map(\.ticker), ["AAPL", "spxl", "tqqq"])

        XCTAssertEqual(snapshot.groupedClosed.map(\.0), ["archive", "robinhood"])
        XCTAssertEqual(snapshot.groupedClosed[0].1.map(\.ticker), ["olda", "oldB"])
        XCTAssertEqual(snapshot.groupedClosed[1].1.map(\.ticker), ["ARKK", "soxl"])

        XCTAssertEqual(snapshot.activePlatforms, Set(["coinbase", "robinhood"]))
    }

    func testMacSidebarGroupingMixedStatusPlatforms() {
        let summaries = [
            makeSummary(platform: "fidelity", ticker: "vti", status: .active),
            makeSummary(platform: "fidelity", ticker: "vxus", status: .closed),
            makeSummary(platform: "legacy", ticker: "qqq", status: .closed)
        ]

        let snapshot = MacContentView.buildSidebarGrouping(from: summaries)

        XCTAssertEqual(snapshot.groupedActive.map(\.0), ["fidelity"])
        XCTAssertEqual(snapshot.groupedActive[0].1.map(\.ticker), ["vti"])

        XCTAssertEqual(snapshot.groupedClosed.map(\.0), ["fidelity", "legacy"])
        XCTAssertEqual(snapshot.groupedClosed[0].1.map(\.ticker), ["vxus"])
        XCTAssertEqual(snapshot.groupedClosed[1].1.map(\.ticker), ["qqq"])

        XCTAssertEqual(snapshot.activePlatforms, Set(["fidelity"]))
        XCTAssertEqual(
            MacContentView.defaultPlatformSection(for: "fidelity", activePlatforms: snapshot.activePlatforms),
            .active
        )
        XCTAssertEqual(
            MacContentView.defaultPlatformSection(for: "legacy", activePlatforms: snapshot.activePlatforms),
            .closed
        )
    }
    #endif

    // MARK: - Benchmarks

    func testPlatformDetailSnapshotFasterThanRepeatedUncachedPasses() {
        let summaries = makeSyntheticPortfolio(platformCount: 10, fundsPerPlatform: 50)
        let targetPlatform = "platform-3"
        let iterations = 100
        let clock = ContinuousClock()

        var legacyActiveCount = 0
        var legacyClosedCount = 0
        var legacyTotalFundSize = 0.0
        var legacyTotalValue = 0.0
        var legacyTotalInvested = 0.0
        var legacyTotalCash = 0.0
        var legacyTotalUnrealized = 0.0
        var legacyTotalRealized = 0.0
        var legacyTotalDividends = 0.0
        var legacyTotalExpenses = 0.0
        var legacyTotalInterest = 0.0
        var legacyRowCount = 0
        let repeatedElapsed = clock.measure {
            for _ in 0..<iterations {
                // Baseline macOS render pass: 16 filter-and-sort evaluations of platformSummaries
                func platformSummaries() -> [FundSummary] {
                    summaries
                        .filter { $0.fund.platform == targetPlatform }
                        .sorted { $0.currentValue > $1.currentValue }
                }
                func activeSummaries() -> [FundSummary] {
                    platformSummaries().filter { $0.fund.config.status != .closed }
                }
                func closedSummaries() -> [FundSummary] {
                    platformSummaries().filter { $0.fund.config.status == .closed }
                }

                let nonEmpty = !platformSummaries().isEmpty
                let headerActive = activeSummaries().count
                let headerClosed = closedSummaries().count
                let totalFundSize = activeSummaries().reduce(0.0) { $0 + $1.metrics.fundSize }
                let totalValue = activeSummaries().reduce(0.0) { $0 + $1.currentValue }
                let totalInvested = activeSummaries().reduce(0.0) { $0 + $1.metrics.startInput }
                let totalUnrealized = platformSummaries().reduce(0.0) { $0 + $1.unrealizedGains }
                let totalRealized = platformSummaries().reduce(0.0) { $0 + $1.effectiveRealized }
                let totalCash = activeSummaries().reduce(0.0) { $0 + $1.metrics.cash }
                let totalDividends = platformSummaries().reduce(0.0) { $0 + $1.metrics.totalDividends }
                let totalExpenses = platformSummaries().reduce(0.0) { $0 + $1.metrics.totalExpenses }
                let totalInterest = platformSummaries().reduce(0.0) { $0 + $1.metrics.totalCashInterest }
                let breakdownActive = activeSummaries().count
                let breakdownClosed = closedSummaries().count
                let rows = activeSummaries() + closedSummaries()
                if nonEmpty && breakdownActive == headerActive && breakdownClosed == headerClosed {
                    legacyActiveCount = headerActive
                    legacyClosedCount = headerClosed
                    legacyTotalFundSize = totalFundSize
                    legacyTotalValue = totalValue
                    legacyTotalInvested = totalInvested
                    legacyTotalCash = totalCash
                    legacyTotalUnrealized = totalUnrealized
                    legacyTotalRealized = totalRealized
                    legacyTotalDividends = totalDividends
                    legacyTotalExpenses = totalExpenses
                    legacyTotalInterest = totalInterest
                    legacyRowCount = rows.count
                }
            }
        }

        var snapshot: PlatformDetailSnapshot?
        let snapshotElapsed = clock.measure {
            for _ in 0..<iterations {
                snapshot = PlatformDetailSnapshot.build(from: summaries, platform: targetPlatform)
            }
        }

        XCTAssertEqual(snapshot?.activeSummaries.count, legacyActiveCount)
        XCTAssertEqual(snapshot?.closedSummaries.count, legacyClosedCount)
        XCTAssertEqual(snapshot?.orderedSummaries.count, legacyRowCount)
        XCTAssertEqual(snapshot?.totalFundSize ?? -1, legacyTotalFundSize, accuracy: 0.001)
        XCTAssertEqual(snapshot?.totalValue ?? -1, legacyTotalValue, accuracy: 0.001)
        XCTAssertEqual(snapshot?.totalInvested ?? -1, legacyTotalInvested, accuracy: 0.001)
        XCTAssertEqual(snapshot?.totalCash ?? -1, legacyTotalCash, accuracy: 0.001)
        XCTAssertEqual(snapshot?.totalUnrealized ?? -1, legacyTotalUnrealized, accuracy: 0.001)
        XCTAssertEqual(snapshot?.totalRealized ?? -1, legacyTotalRealized, accuracy: 0.001)
        XCTAssertEqual(snapshot?.totalDividends ?? -1, legacyTotalDividends, accuracy: 0.001)
        XCTAssertEqual(snapshot?.totalExpenses ?? -1, legacyTotalExpenses, accuracy: 0.001)
        XCTAssertEqual(snapshot?.totalInterest ?? -1, legacyTotalInterest, accuracy: 0.001)
        XCTAssertLessThan(
            snapshotElapsed,
            repeatedElapsed,
            "Single-pass PlatformDetailSnapshot (\(snapshotElapsed)) should be faster than 16 repeated passes (\(repeatedElapsed))"
        )
    }

    func testBuildPlatformInfosSinglePassFasterThanMultiPassGrouping() {
        let summaries = makeSyntheticPortfolio(platformCount: 10, fundsPerPlatform: 50)
        let iterations = 200
        let clock = ContinuousClock()

        var legacyInfos: [PlatformsView.PlatformInfo] = []
        let legacyElapsed = clock.measure {
            for _ in 0..<iterations {
                let grouped = Dictionary(grouping: summaries, by: { $0.fund.platform })
                legacyInfos = grouped.map { platform, group in
                    let active = group.filter { $0.fund.config.status != .closed }
                    return PlatformsView.PlatformInfo(
                        name: platform,
                        fundCount: group.count,
                        activeFundCount: active.count,
                        totalValue: active.reduce(0) { $0 + $1.currentValue },
                        totalFundSize: active.reduce(0) { $0 + $1.metrics.fundSize },
                        totalRealized: group.reduce(0) { $0 + $1.effectiveRealized },
                        totalUnrealized: group.reduce(0) { $0 + $1.unrealizedGains },
                        cashBalance: active.reduce(0) { $0 + $1.metrics.cash }
                    )
                }.sorted {
                    if $0.totalValue == $1.totalValue {
                        return $0.name < $1.name
                    }
                    return $0.totalValue > $1.totalValue
                }
            }
        }

        var singlePassInfos: [PlatformsView.PlatformInfo] = []
        let singlePassElapsed = clock.measure {
            for _ in 0..<iterations {
                singlePassInfos = PlatformsView.buildPlatformInfos(from: summaries)
            }
        }

        XCTAssertEqual(singlePassInfos.count, legacyInfos.count)
        for (single, legacy) in zip(singlePassInfos, legacyInfos) {
            XCTAssertEqual(single.name, legacy.name)
            XCTAssertEqual(single.fundCount, legacy.fundCount)
            XCTAssertEqual(single.activeFundCount, legacy.activeFundCount)
            XCTAssertEqual(single.totalValue, legacy.totalValue, accuracy: 0.001)
            XCTAssertEqual(single.totalFundSize, legacy.totalFundSize, accuracy: 0.001)
            XCTAssertEqual(single.totalRealized, legacy.totalRealized, accuracy: 0.001)
            XCTAssertEqual(single.totalUnrealized, legacy.totalUnrealized, accuracy: 0.001)
            XCTAssertEqual(single.cashBalance, legacy.cashBalance, accuracy: 0.001)
        }
        XCTAssertLessThan(
            singlePassElapsed,
            legacyElapsed,
            "Single-pass buildPlatformInfos (\(singlePassElapsed)) should be faster than multi-pass grouping (\(legacyElapsed))"
        )
    }

    #if os(macOS)
    func testMacSidebarGroupingCacheFasterThanRepeatedUncachedPasses() {
        let summaries = makeSyntheticPortfolio(platformCount: 10, fundsPerPlatform: 50)
        let iterations = 100
        let clock = ContinuousClock()

        func legacyGroupByPlatform(_ funds: [FundData]) -> [(String, [FundData])] {
            let grouped = Dictionary(grouping: funds, by: { $0.platform })
            return grouped.keys.sorted().compactMap { key in
                guard let funds = grouped[key] else { return nil }
                return (key, funds.sorted { $0.ticker.lowercased() < $1.ticker.lowercased() })
            }
        }

        var legacyActiveGroups: [(String, [FundData])] = []
        var legacyClosedGroups: [(String, [FundData])] = []
        var legacyHasClosed = false
        let uncachedElapsed = clock.measure {
            for _ in 0..<iterations {
                // Baseline sidebar render pass: evaluates groupedActive, !closedFunds.isEmpty, and groupedClosed
                let activeFunds = summaries.filter { $0.fund.config.status != .closed }.map(\.fund)
                legacyActiveGroups = legacyGroupByPlatform(activeFunds)

                let closedCheck = summaries.filter { $0.fund.config.status == .closed }.map(\.fund)
                legacyHasClosed = !closedCheck.isEmpty

                if legacyHasClosed {
                    let closedFunds = summaries.filter { $0.fund.config.status == .closed }.map(\.fund)
                    legacyClosedGroups = legacyGroupByPlatform(closedFunds)
                }
            }
        }

        var cachedSnapshot = MacContentView.SidebarGroupingSnapshot(
            groupedActive: [],
            groupedClosed: [],
            activePlatforms: []
        )
        var cachedActivePlatformCount = 0
        var cachedClosedPlatformCount = 0
        var cachedHasClosed = false
        let cachedElapsed = clock.measure {
            // One cache build on revision change, followed by O(1) reads across renders
            cachedSnapshot = MacContentView.buildSidebarGrouping(from: summaries)
            for _ in 0..<iterations {
                cachedActivePlatformCount = cachedSnapshot.groupedActive.count
                cachedHasClosed = !cachedSnapshot.groupedClosed.isEmpty
                if cachedHasClosed {
                    cachedClosedPlatformCount = cachedSnapshot.groupedClosed.count
                }
            }
        }

        XCTAssertEqual(cachedActivePlatformCount, legacyActiveGroups.count)
        XCTAssertEqual(cachedHasClosed, legacyHasClosed)
        XCTAssertEqual(cachedClosedPlatformCount, legacyClosedGroups.count)
        XCTAssertEqual(cachedSnapshot.groupedActive.map(\.0), legacyActiveGroups.map(\.0))
        XCTAssertEqual(cachedSnapshot.groupedClosed.map(\.0), legacyClosedGroups.map(\.0))
        for (cached, legacy) in zip(cachedSnapshot.groupedActive, legacyActiveGroups) {
            XCTAssertEqual(cached.1.map(\.id), legacy.1.map(\.id))
        }
        for (cached, legacy) in zip(cachedSnapshot.groupedClosed, legacyClosedGroups) {
            XCTAssertEqual(cached.1.map(\.id), legacy.1.map(\.id))
        }
        XCTAssertLessThan(
            cachedElapsed,
            uncachedElapsed,
            "Cached SidebarGroupingSnapshot (\(cachedElapsed)) should be faster than repeated uncached passes (\(uncachedElapsed))"
        )
    }
    #endif

    // MARK: - Helpers

    private func makeSyntheticPortfolio(platformCount: Int, fundsPerPlatform: Int) -> [FundSummary] {
        var summaries: [FundSummary] = []
        summaries.reserveCapacity(platformCount * fundsPerPlatform)
        for p in 0..<platformCount {
            let platform = "platform-\(p)"
            for f in 0..<fundsPerPlatform {
                let isClosed = f.isMultiple(of: 5)
                let baseValue = Double((p + 1) * 1_000 + ((f * 37) % 997) * 10)
                summaries.append(
                    makeSummary(
                        platform: platform,
                        ticker: "fund\(f)",
                        status: isClosed ? .closed : .active,
                        fundSize: baseValue * 1.2,
                        currentValue: baseValue,
                        startInput: baseValue * 0.85,
                        cash: baseValue * 0.15,
                        unrealizedGains: baseValue * 0.12,
                        realizedGains: Double(f * 25),
                        totalDividends: Double(f * 3),
                        totalExpenses: Double(f),
                        totalCashInterest: Double(f * 2)
                    )
                )
            }
        }
        return summaries
    }

    private func makeSummary(
        platform: String,
        ticker: String,
        status: FundStatus? = .active,
        fundSize: Double = 0,
        currentValue: Double = 0,
        startInput: Double = 0,
        cash: Double = 0,
        unrealizedGains: Double = 0,
        realizedGains: Double = 0,
        totalDividends: Double = 0,
        totalExpenses: Double = 0,
        totalCashInterest: Double = 0
    ) -> FundSummary {
        let fund = FundData(
            platform: platform,
            ticker: ticker,
            config: FundConfig(fund_type: .stock, status: status),
            entries: []
        )
        let metrics = FundMetrics(
            id: fund.id,
            platform: platform,
            ticker: ticker,
            status: status ?? .active,
            fundType: .stock,
            category: nil,
            fundSize: fundSize,
            currentValue: currentValue,
            startInput: startInput,
            daysActive: 30,
            timeWeightedFundSize: fundSize,
            realizedGains: realizedGains,
            unrealizedGains: unrealizedGains,
            realizedAPY: 0,
            liquidAPY: 0,
            projectedAnnualReturn: 0,
            gainUsd: unrealizedGains,
            gainPct: 0,
            totalDividends: totalDividends,
            totalExpenses: totalExpenses,
            totalCashInterest: totalCashInterest,
            cash: cash
        )
        var state = FundState()
        state.actualValueUsd = currentValue
        state.startInputUsd = startInput
        state.realizedGainsUsd = realizedGains
        state.cashAvailableUsd = cash
        return FundSummary(fund, metrics: metrics, state: state)
    }
}
