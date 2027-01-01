import SwiftUI
import XCTest
@testable import EscapeMint

final class AccessibilityPrimitivesTests: XCTestCase {
    func testPlaceholderValuesNormalizeToNone() {
        XCTAssertEqual(AccessibleTableColumn("Action", value: nil).value, "none")
        XCTAssertEqual(AccessibleTableColumn("Amount", value: "").value, "none")
        XCTAssertEqual(AccessibleTableColumn("Amount", value: "   ").value, "none")
        XCTAssertEqual(AccessibleTableColumn("Dividend", value: "-").value, "none")
        XCTAssertEqual(AccessibleTableColumn("Dividend", value: " - ").value, "none")
    }

    func testNonEmptyValuePreservesTrimmedText() {
        XCTAssertEqual(AccessibleTableColumn("Fund", value: " AAPL ").value, "AAPL")
        XCTAssertEqual(AccessibleTableColumn("Value", value: "$1,510").value, "$1,510")
    }

    func testSignedColumnAppendsGainOrLossDirection() {
        let positive = AccessibleTableColumn.signed("Realized", formattedValue: "+$250", numericValue: 250)
        XCTAssertEqual(positive.value, "+$250, gain")

        let zeroPercent = AccessibleTableColumn.signed("Realized APY", formattedValue: "0.0%", numericValue: 0)
        XCTAssertEqual(zeroPercent.value, "0.0%")

        let zeroDollars = AccessibleTableColumn.signed("Unrealized", formattedValue: "$0.00", numericValue: 0)
        XCTAssertEqual(zeroDollars.value, "$0.00")

        let negativeZero = AccessibleTableColumn.signed("Liquid", formattedValue: "$0.00", numericValue: -0.0)
        XCTAssertEqual(negativeZero.value, "$0.00")

        let nanValue = AccessibleTableColumn.signed("APY", formattedValue: "0.0%", numericValue: .nan)
        XCTAssertEqual(nanValue.value, "0.0%")

        let infValue = AccessibleTableColumn.signed("APY", formattedValue: "+∞", numericValue: .infinity)
        XCTAssertEqual(infValue.value, "+∞")

        let negInfValue = AccessibleTableColumn.signed("APY", formattedValue: "-∞", numericValue: -.infinity)
        XCTAssertEqual(negInfValue.value, "-∞")

        let negative = AccessibleTableColumn.signed("Liquid", formattedValue: "-$42", numericValue: -42)
        XCTAssertEqual(negative.value, "-$42, loss")
    }

    func testRowSummaryJoinsColumnPairsInOrder() {
        let columns: [AccessibleTableColumn] = [
            AccessibleTableColumn("Date", value: "2026-01-15"),
            AccessibleTableColumn("Fund", value: "BTC"),
            AccessibleTableColumn("Action", value: nil),
            AccessibleTableColumn("Amount", value: "-"),
            .signed("Realized", formattedValue: "+$120", numericValue: 120)
        ]

        XCTAssertEqual(
            AccessibleTableRowSummary.label(columns: columns),
            "Date: 2026-01-15, Fund: BTC, Action: none, Amount: none, Realized: +$120, gain"
        )
    }

    // MARK: - FundEntriesTableView Row Builder

    func testEntryTableColumnsPairLabelsNormalizePlaceholdersAndSignGains() {
        let entry = FundEntry(
            date: "2026-03-10",
            value: 10_500,
            cash: nil,
            action: .BUY,
            amount: 500,
            shares: nil,
            price: nil,
            dividend: nil,
            expense: nil,
            cash_interest: nil,
            fund_size: 12_000,
            margin_available: nil,
            margin_borrowed: nil,
            notes: "   "
        )
        let computed = ComputedEntryRow(
            extracted: 0,
            realized: 250,
            liquidPnl: -120,
            realizedApy: 0.125,
            liquidApy: -0.042,
            isClosingEntry: false,
            invested: 10_620,
            unrealized: -370,
            sumShares: 0,
            sumExtracted: 0,
            sumExpenses: 0,
            sumCashInterest: 15,
            sumDividends: 40
        )
        let visibleColumns: [EntryTableColumn] = [
            EntryTableColumn(id: "date", label: "Date"),
            EntryTableColumn(id: "action", label: "Action"),
            EntryTableColumn(id: "amount", label: "Amount"),
            EntryTableColumn(id: "dividend", label: "Dividend"),
            EntryTableColumn(id: "realized", label: "Realized"),
            EntryTableColumn(id: "liquid_pnl", label: "Liquid P&L"),
            EntryTableColumn(id: "realized_apy", label: "Realized APY"),
            EntryTableColumn(id: "liquid_apy", label: "Liq APY"),
            EntryTableColumn(id: "unrealized", label: "Unrealized"),
            EntryTableColumn(id: "sum_cash_int", label: "\u{03A3} Int"),
            EntryTableColumn(id: "sum_dividends", label: "\u{03A3} Div"),
            EntryTableColumn(id: "notes", label: "Notes")
        ]

        let accessible = EntryTableAccessibility.columns(
            for: entry,
            computed: computed,
            columns: visibleColumns,
            dollarDecimals: 0
        )

        XCTAssertEqual(accessible.map(\.name), [
            "Date",
            "Action",
            "Amount",
            "Dividend",
            "Realized",
            "Liquid P&L",
            "Realized APY",
            "Liquid APY",
            "Unrealized",
            "Total Interest",
            "Total Dividends",
            "Notes"
        ])
        XCTAssertEqual(accessible[0].value, "2026-03-10")
        XCTAssertEqual(accessible[1].value, "BUY")
        XCTAssertEqual(accessible[2].value, formatCurrency(500, decimals: 0))
        XCTAssertEqual(accessible[3].value, "none")
        XCTAssertEqual(accessible[4].value, "\(formatCurrencySigned(250, decimals: 0)), gain")
        XCTAssertEqual(accessible[5].value, "\(formatCurrencySigned(-120, decimals: 0)), loss")
        XCTAssertEqual(accessible[6].value, "+12.5%, gain")
        XCTAssertEqual(accessible[7].value, "-4.2%, loss")
        XCTAssertEqual(accessible[8].value, "\(formatCurrencySigned(-370, decimals: 0)), loss")
        XCTAssertEqual(accessible[9].value, formatCurrency(15, decimals: 0))
        XCTAssertEqual(accessible[10].value, formatCurrency(40, decimals: 0))
        XCTAssertEqual(accessible[11].value, "none")
    }

    func testEntryTableColumnsHandleMissingComputedRowAndClosingEntry() {
        var entry = FundEntry(date: "2026-04-01", value: 0)
        entry.unrealized_pnl = 85

        let missingComputed = EntryTableAccessibility.columns(
            for: entry,
            computed: nil,
            columns: [
                EntryTableColumn(id: "action", label: "Action"),
                EntryTableColumn(id: "realized", label: "Realized"),
                EntryTableColumn(id: "unrealized_pnl", label: "Unrealized")
            ],
            dollarDecimals: 2
        )
        XCTAssertEqual(missingComputed[0].value, "HOLD")
        XCTAssertEqual(missingComputed[1].value, "none")
        XCTAssertEqual(missingComputed[2].value, "\(formatCurrencySigned(85, decimals: 2)), gain")

        let closingRow = ComputedEntryRow(
            extracted: 0,
            realized: 0,
            liquidPnl: 0,
            realizedApy: 0,
            liquidApy: 0,
            isClosingEntry: true,
            invested: 0,
            unrealized: 0,
            sumShares: 0,
            sumExtracted: 0,
            sumExpenses: 0,
            sumCashInterest: 0,
            sumDividends: 0
        )
        let closingCols = EntryTableAccessibility.columns(
            for: entry,
            computed: closingRow,
            columns: [
                EntryTableColumn(id: "action", label: "Action"),
                EntryTableColumn(id: "fund_size", label: "Fund Size")
            ],
            dollarDecimals: 2
        )
        XCTAssertEqual(closingCols[0].value, "Close")
        XCTAssertEqual(closingCols[1].value, "closed")
    }

    func testEntryTableColumnsDerivativesUnrealizedPnLFallbackAndOverride() {
        let computed = ComputedEntryRow(
            extracted: 0,
            realized: 0,
            liquidPnl: 0,
            realizedApy: 0,
            liquidApy: 0,
            isClosingEntry: false,
            invested: 0,
            unrealized: -145.5,
            sumShares: 2,
            sumExtracted: 0,
            sumExpenses: 0,
            sumCashInterest: 0,
            sumDividends: 0
        )
        let column = [EntryTableColumn(id: "unrealized_pnl", label: "Unrealized")]

        // Falls back to computed mark-to-market when broker unrealized_pnl is absent.
        let fallbackEntry = FundEntry(date: "2026-04-02", value: 0)
        let fallbackCols = EntryTableAccessibility.columns(
            for: fallbackEntry,
            computed: computed,
            columns: column,
            dollarDecimals: 2
        )
        XCTAssertEqual(fallbackCols[0].name, "Unrealized")
        XCTAssertEqual(fallbackCols[0].value, "\(formatCurrencySigned(-145.5, decimals: 2)), loss")

        // Broker-supplied unrealized_pnl takes precedence over computed mark-to-market.
        var overrideEntry = FundEntry(date: "2026-04-02", value: 0)
        overrideEntry.unrealized_pnl = 85
        let overrideCols = EntryTableAccessibility.columns(
            for: overrideEntry,
            computed: computed,
            columns: column,
            dollarDecimals: 2
        )
        XCTAssertEqual(overrideCols[0].value, "\(formatCurrencySigned(85, decimals: 2)), gain")

        // Normalizes to "none" when both broker unrealized_pnl and computed row are nil.
        let emptyCols = EntryTableAccessibility.columns(
            for: fallbackEntry,
            computed: nil,
            columns: column,
            dollarDecimals: 2
        )
        XCTAssertEqual(emptyCols[0].value, "none")
    }

    // MARK: - BacktestTransactions Row Builder

    func testBacktestRowColumnsExpandNamesNormalizePlaceholdersAndSignMetrics() {
        let entry = BacktestResult.BacktestEntry(
            date: "2025-06-15",
            equity: 12_500,
            cash: 2_500,
            fundSize: 15_000,
            invested: 13_000,
            totalInvested: 13_000,
            totalExtracted: 200,
            expectedTarget: 12_800,
            action: .BUY,
            amount: 300,
            cashInterest: 0.005,
            sumCashInterest: 45,
            dividend: 12.5,
            sumDividends: 75
        )

        let columns = BacktestTransactionsAccessibility.columns(for: entry)
        XCTAssertEqual(columns.count, 15)
        XCTAssertEqual(columns.map(\.name), [
            "Date",
            "Fund Size",
            "Equity",
            "Cash",
            "Interest",
            "Total Interest",
            "Dividend",
            "Total Dividends",
            "Action",
            "Amount",
            "Invested",
            "Unrealized",
            "Realized",
            "Liquid P&L",
            "Target"
        ])
        XCTAssertEqual(columns[0].value, "2025-06-15")
        XCTAssertEqual(columns[4].value, "none")
        XCTAssertEqual(columns[5].value, formatCurrency(45))
        XCTAssertEqual(columns[6].value, formatCurrency(12.5))
        XCTAssertEqual(columns[7].value, formatCurrency(75))
        XCTAssertEqual(columns[8].value, "BUY")
        XCTAssertEqual(columns[9].value, "+\(formatCurrency(300)), inflow")
        // unrealized = 12_500 - 13_000 = -500 (loss)
        XCTAssertEqual(columns[11].value, "\(formatCurrencySigned(-500)), loss")
        // realized = 45 + 75 + 200 = +320 (gain)
        XCTAssertEqual(columns[12].value, "\(formatCurrencySigned(320)), gain")
        // liquidPnL = 320 + (-500) = -180 (loss)
        XCTAssertEqual(columns[13].value, "\(formatCurrencySigned(-180)), loss")
    }

    func testBacktestRowColumnsHandleHoldAndSellOutflow() {
        let holdEntry = BacktestResult.BacktestEntry(
            date: "2025-06-16",
            equity: 10_000,
            cash: 5_000,
            fundSize: 15_000,
            invested: 9_000,
            totalInvested: 9_000,
            totalExtracted: 0,
            expectedTarget: 10_000,
            action: nil,
            amount: 0,
            cashInterest: 0,
            sumCashInterest: 0,
            dividend: 0,
            sumDividends: 0
        )
        let holdCols = BacktestTransactionsAccessibility.columns(for: holdEntry)
        XCTAssertEqual(holdCols[8].value, "HOLD")
        XCTAssertEqual(holdCols[9].value, "none")
        XCTAssertEqual(holdCols[11].value, "\(formatCurrencySigned(1_000)), gain")

        let sellEntry = BacktestResult.BacktestEntry(
            date: "2025-06-17",
            equity: 10_000,
            cash: 5_500,
            fundSize: 15_000,
            invested: 8_500,
            totalInvested: 9_000,
            totalExtracted: 500,
            expectedTarget: 10_000,
            action: .SELL,
            amount: 500,
            cashInterest: 0,
            sumCashInterest: 0,
            dividend: 0,
            sumDividends: 0
        )
        let sellCols = BacktestTransactionsAccessibility.columns(for: sellEntry)
        XCTAssertEqual(sellCols[8].value, "SELL")
        XCTAssertEqual(sellCols[9].value, "-\(formatCurrency(500)), outflow")
    }

    // MARK: - Step Progress State Labels

    func testStepProgressStateDerivationAndLabels() {
        XCTAssertEqual(IntroStepState.state(for: 1, currentStep: 2), .completed)
        XCTAssertEqual(IntroStepState.state(for: 2, currentStep: 2), .current)
        XCTAssertEqual(IntroStepState.state(for: 3, currentStep: 2), .upcoming)

        XCTAssertEqual(IntroStepState.completed.accessibilityValue, "Completed")
        XCTAssertEqual(IntroStepState.current.accessibilityValue, "Current step")
        XCTAssertEqual(IntroStepState.upcoming.accessibilityValue, "Upcoming")
    }

    // MARK: - Status Announcement Formatters

    func testFilteredCountAnnouncementFormatting() {
        XCTAssertEqual(
            StatusAnnouncementFormatter.filteredCount(
                matching: 0,
                total: 24,
                singular: "entry",
                plural: "entries",
                hasActiveFilters: true
            ),
            "No entries match current filters"
        )

        XCTAssertEqual(
            StatusAnnouncementFormatter.filteredCount(
                matching: 1,
                total: 24,
                singular: "entry",
                plural: "entries",
                hasActiveFilters: true
            ),
            "Showing 1 of 24 entries"
        )

        XCTAssertEqual(
            StatusAnnouncementFormatter.filteredCount(
                matching: 8,
                total: 24,
                singular: "entry",
                plural: "entries",
                hasActiveFilters: true
            ),
            "Showing 8 of 24 entries"
        )

        XCTAssertEqual(
            StatusAnnouncementFormatter.filteredCount(
                matching: 24,
                total: 24,
                singular: "entry",
                plural: "entries",
                hasActiveFilters: false
            ),
            "Showing all 24 entries"
        )

        XCTAssertEqual(
            StatusAnnouncementFormatter.filteredCount(
                matching: 1,
                total: 1,
                singular: "entry",
                plural: "entries",
                hasActiveFilters: false
            ),
            "Showing all 1 entry"
        )
    }

    func testAlertToggleAnnouncementFormatting() {
        XCTAssertEqual(
            StatusAnnouncementFormatter.alertToggled(ticker: " btc ", snoozed: true, remainingVisible: 2),
            "BTC reminder snoozed. 2 alerts remaining."
        )
        XCTAssertEqual(
            StatusAnnouncementFormatter.alertToggled(ticker: "vti", snoozed: true, remainingVisible: 1),
            "VTI reminder snoozed. 1 alert remaining."
        )
        XCTAssertEqual(
            StatusAnnouncementFormatter.alertToggled(ticker: "tqqq", snoozed: true, remainingVisible: 0),
            "TQQQ reminder snoozed. All alerts snoozed."
        )
        XCTAssertEqual(
            StatusAnnouncementFormatter.alertToggled(ticker: "btc", snoozed: false, remainingVisible: 3),
            "BTC reminder restored."
        )
    }

    func testDismissedVisibilityAndBulkRestoreAnnouncementFormatting() {
        XCTAssertEqual(
            StatusAnnouncementFormatter.dismissedVisibilityChanged(showingDismissed: true, dismissedCount: 1),
            "Showing 1 snoozed alert."
        )
        XCTAssertEqual(
            StatusAnnouncementFormatter.dismissedVisibilityChanged(showingDismissed: false, dismissedCount: 3),
            "Hid 3 snoozed alerts."
        )
        XCTAssertEqual(
            StatusAnnouncementFormatter.alertsRestored(count: 1),
            "Restored 1 snoozed alert."
        )
        XCTAssertEqual(
            StatusAnnouncementFormatter.alertsRestored(count: 4),
            "Restored 4 snoozed alerts."
        )
    }

    // MARK: - Motion Pause Button Labels

    func testMotionPauseButtonLabels() {
        XCTAssertEqual(MotionPauseButton.accessibilityLabel(isPaused: false), "Pause loading animation")
        XCTAssertEqual(MotionPauseButton.accessibilityLabel(isPaused: true), "Resume loading animation")
        XCTAssertEqual(MotionPauseButton.buttonTitle(isPaused: false), "Pause animation")
        XCTAssertEqual(MotionPauseButton.buttonTitle(isPaused: true), "Resume animation")
    }

    // MARK: - Sort & Refresh Status Formatters

    func testSortChangedAnnouncementFormatting() {
        XCTAssertEqual(
            StatusAnnouncementFormatter.sortChanged(column: "Date", direction: "Ascending"),
            "Sorted by Date, ascending."
        )
        XCTAssertEqual(
            StatusAnnouncementFormatter.sortChanged(column: " Amount ", direction: " DESCENDING "),
            "Sorted by Amount, descending."
        )
    }

    func testRefreshStatusAnnouncementFormatting() {
        XCTAssertEqual(
            StatusAnnouncementFormatter.refreshStatus(isUpdating: true, context: "audit trail"),
            "Updating audit trail."
        )
        XCTAssertEqual(
            StatusAnnouncementFormatter.refreshStatus(isUpdating: false, context: "audit trail"),
            "Audit trail updated."
        )
        XCTAssertEqual(
            StatusAnnouncementFormatter.refreshStatus(isUpdating: true, context: "   "),
            "Updating."
        )
        XCTAssertEqual(
            StatusAnnouncementFormatter.refreshStatus(isUpdating: false, context: ""),
            "Updated."
        )
    }

    // MARK: - Disabled Reason Hint

    func testDisabledReasonHintResolvesOnlyWhenDisabled() {
        XCTAssertEqual(
            DisabledReasonHintModifier.resolvedHint(reason: "Enter a platform name to save.", isDisabled: true),
            "Enter a platform name to save."
        )
        XCTAssertEqual(
            DisabledReasonHintModifier.resolvedHint(reason: "  Enter a platform name to save.  ", isDisabled: true),
            "Enter a platform name to save."
        )
        XCTAssertEqual(
            DisabledReasonHintModifier.resolvedHint(reason: "Enter a platform name to save.", isDisabled: false),
            ""
        )
        XCTAssertEqual(
            DisabledReasonHintModifier.resolvedHint(reason: nil, isDisabled: true),
            ""
        )
    }

    // MARK: - AuditTrailView Filter & Sort Change Announcements

    func testAuditTrailReportChangeAnnouncementDetectsSortAndFilterChanges() {
        let base = AuditTrailView.FilterKey(
            revision: 1,
            platform: nil,
            action: nil,
            ticker: "",
            dateFrom: nil,
            dateTo: nil,
            sortColumn: .date,
            sortDirection: .descending
        )

        // Revision-only change emits no filter/sort announcement.
        let revisionOnly = AuditTrailView.FilterKey(
            revision: 2,
            platform: nil,
            action: nil,
            ticker: "",
            dateFrom: nil,
            dateTo: nil,
            sortColumn: .date,
            sortDirection: .descending
        )
        XCTAssertTrue(base.hasSameSort(as: revisionOnly))
        XCTAssertNil(AuditTrailView.reportChangeAnnouncement(
            previousKey: base,
            newKey: revisionOnly,
            matchingCount: 10,
            totalCount: 10,
            hasActiveFilters: false
        ))

        // Sort-only change announces the new sort column and direction.
        let sortOnly = AuditTrailView.FilterKey(
            revision: 1,
            platform: nil,
            action: nil,
            ticker: "",
            dateFrom: nil,
            dateTo: nil,
            sortColumn: .amount,
            sortDirection: .ascending
        )
        XCTAssertFalse(base.hasSameSort(as: sortOnly))
        XCTAssertEqual(
            AuditTrailView.reportChangeAnnouncement(
                previousKey: base,
                newKey: sortOnly,
                matchingCount: 10,
                totalCount: 10,
                hasActiveFilters: false
            ),
            "Sorted by Amount, ascending."
        )

        // Filter + sort change announces both concisely.
        let filterAndSort = AuditTrailView.FilterKey(
            revision: 1,
            platform: "robinhood",
            action: nil,
            ticker: "",
            dateFrom: nil,
            dateTo: nil,
            sortColumn: .date,
            sortDirection: .ascending
        )
        XCTAssertEqual(
            AuditTrailView.reportChangeAnnouncement(
                previousKey: base,
                newKey: filterAndSort,
                matchingCount: 4,
                totalCount: 10,
                hasActiveFilters: true
            ),
            "Showing 4 of 10 entries. Sorted by Date, ascending."
        )
    }

    // MARK: - Lazy AccessibleTableRowModifier & 1,000-Row Formatting Counts

    @MainActor
    func testLazyAccessibleTableRowModifierGatesOnAssistiveTechnologyState() {
        var buildCount = 0
        let columns: [AccessibleTableColumn] = [
            AccessibleTableColumn("Date", value: "2026-03-10"),
            AccessibleTableColumn("Fund", value: "BTC"),
            .signed("Realized", formattedValue: "+$250", numericValue: 250)
        ]
        let expectedLabel = AccessibleTableRowSummary.label(columns: columns)

        let lazyModifier = AccessibleTableRowModifier(isButton: true) {
            buildCount += 1
            return columns
        }

        // All assistive technologies off -> lazy builder must not execute.
        XCTAssertNil(
            lazyModifier.resolvedLabel(
                accessibilityEnabled: false,
                voiceOverEnabled: false,
                switchControlEnabled: false
            )
        )
        XCTAssertEqual(buildCount, 0, "Lazy builder must not execute when no assistive technology is active")

        // VoiceOver active -> builds semantic row label.
        let voiceOverLabel = lazyModifier.resolvedLabel(voiceOverEnabled: true)
        XCTAssertEqual(buildCount, 1, "Lazy builder must execute when VoiceOver is active")
        XCTAssertEqual(voiceOverLabel, expectedLabel)

        // Switch Control active with VoiceOver off -> still builds semantic row label.
        let switchControlLabel = lazyModifier.resolvedLabel(
            accessibilityEnabled: false,
            voiceOverEnabled: false,
            switchControlEnabled: true
        )
        XCTAssertEqual(buildCount, 2, "Lazy builder must execute when Switch Control is active")
        XCTAssertEqual(switchControlLabel, expectedLabel)

        // Other assistive technology (e.g. Voice Control / Full Keyboard Access via accessibilityEnabled)
        // with VoiceOver and Switch Control off -> still builds semantic row label.
        let assistiveLabel = lazyModifier.resolvedLabel(
            accessibilityEnabled: true,
            voiceOverEnabled: false,
            switchControlEnabled: false
        )
        XCTAssertEqual(buildCount, 3, "Lazy builder must execute when accessibilityEnabled is true")
        XCTAssertEqual(assistiveLabel, expectedLabel)

        let eagerModifier = AccessibleTableRowModifier(label: expectedLabel, isButton: true)
        XCTAssertEqual(eagerModifier.resolvedLabel(accessibilityEnabled: false, voiceOverEnabled: false, switchControlEnabled: false), expectedLabel)
        XCTAssertEqual(eagerModifier.resolvedLabel(voiceOverEnabled: true), expectedLabel)
    }

    @MainActor
    func testThousandRowAuditTrailFormattingCountsBeforeAndAfterLazyModifier() {
        let rowCount = 1_000
        let entries: [AuditEntry] = (0..<rowCount).map { idx in
            AuditEntry(
                id: "audit-\(idx)",
                date: "2026-01-\(String(format: "%02d", (idx % 28) + 1))",
                ticker: "BTC",
                platform: "coinbase",
                fundId: "coinbase-btc",
                value: 10_000 + Double(idx),
                action: idx.isMultiple(of: 2) ? .BUY : .HOLD,
                amount: idx.isMultiple(of: 2) ? 250 : nil,
                dividend: idx.isMultiple(of: 10) ? 12.5 : nil,
                expense: idx.isMultiple(of: 20) ? 1.5 : nil,
                notes: idx.isMultiple(of: 5) ? "Row \(idx)" : nil,
                cashInterest: idx.isMultiple(of: 15) ? 3.25 : nil,
                fee: idx.isMultiple(of: 25) ? 0.99 : nil
            )
        }

        // Before: eager accessibility column construction ran once per row even with VoiceOver off.
        var eagerAccessibilityBuilds = 0
        var expectedLabels: [String] = []
        expectedLabels.reserveCapacity(rowCount)
        for entry in entries {
            eagerAccessibilityBuilds += 1
            expectedLabels.append(
                AccessibleTableRowSummary.label(columns: AuditTrailView.auditRowColumns(for: entry))
            )
        }
        XCTAssertEqual(eagerAccessibilityBuilds, rowCount)

        // After: lazy modifier skips accessibility formatting completely when VoiceOver is off.
        var lazyBuildsVoiceOverOff = 0
        for entry in entries {
            let modifier = AccessibleTableRowModifier(isButton: true) {
                lazyBuildsVoiceOverOff += 1
                return AuditTrailView.auditRowColumns(for: entry)
            }
            XCTAssertNil(modifier.resolvedLabel(voiceOverEnabled: false))
        }
        XCTAssertEqual(lazyBuildsVoiceOverOff, 0)

        // When VoiceOver is enabled, every row produces the exact same spoken summary.
        var lazyBuildsVoiceOverOn = 0
        for (idx, entry) in entries.enumerated() {
            let modifier = AccessibleTableRowModifier(isButton: true) {
                lazyBuildsVoiceOverOn += 1
                return AuditTrailView.auditRowColumns(for: entry)
            }
            XCTAssertEqual(modifier.resolvedLabel(voiceOverEnabled: true), expectedLabels[idx])
        }
        XCTAssertEqual(lazyBuildsVoiceOverOn, rowCount)
    }

    @MainActor
    func testThousandRowFundEntryFormattingCountsBeforeAndAfterLazyModifier() {
        let rowCount = 1_000
        let visibleColumns: [EntryTableColumn] = [
            EntryTableColumn(id: "date", label: "Date"),
            EntryTableColumn(id: "action", label: "Action"),
            EntryTableColumn(id: "value", label: "Value"),
            EntryTableColumn(id: "amount", label: "Amount"),
            EntryTableColumn(id: "realized", label: "Realized"),
            EntryTableColumn(id: "liquid_pnl", label: "Liquid P&L"),
            EntryTableColumn(id: "realized_apy", label: "Realized APY"),
            EntryTableColumn(id: "liquid_apy", label: "Liq APY")
        ]

        let entries: [FundEntry] = (0..<rowCount).map { idx in
            FundEntry(
                date: "2026-02-\(String(format: "%02d", (idx % 28) + 1))",
                value: 5_000 + Double(idx * 10),
                cash: 1_000,
                action: idx.isMultiple(of: 3) ? .BUY : .HOLD,
                amount: idx.isMultiple(of: 3) ? 100 : nil
            )
        }
        let computedRows: [ComputedEntryRow] = (0..<rowCount).map { idx in
            ComputedEntryRow(
                extracted: 0,
                realized: Double(idx) - 500,
                liquidPnl: Double(idx) - 250,
                realizedApy: 0.12,
                liquidApy: -0.03,
                isClosingEntry: false,
                invested: 4_500,
                unrealized: 250,
                sumShares: 10,
                sumExtracted: 0,
                sumExpenses: 0,
                sumCashInterest: 0,
                sumDividends: 0
            )
        }

        // Before: eager column builder ran for every row even with VoiceOver off.
        var eagerBuilds = 0
        var expectedLabels: [String] = []
        expectedLabels.reserveCapacity(rowCount)
        for idx in 0..<rowCount {
            eagerBuilds += 1
            let cols = EntryTableAccessibility.columns(
                for: entries[idx],
                computed: computedRows[idx],
                columns: visibleColumns,
                dollarDecimals: 2
            )
            expectedLabels.append(AccessibleTableRowSummary.label(columns: cols))
        }
        XCTAssertEqual(eagerBuilds, rowCount)

        // After: lazy modifier performs zero duplicate accessibility formatting when VoiceOver is off.
        var lazyBuildsVoiceOverOff = 0
        for idx in 0..<rowCount {
            let modifier = AccessibleTableRowModifier(isButton: true) {
                lazyBuildsVoiceOverOff += 1
                return EntryTableAccessibility.columns(
                    for: entries[idx],
                    computed: computedRows[idx],
                    columns: visibleColumns,
                    dollarDecimals: 2
                )
            }
            XCTAssertNil(modifier.resolvedLabel(voiceOverEnabled: false))
        }
        XCTAssertEqual(lazyBuildsVoiceOverOff, 0)

        // When VoiceOver is active, spoken summaries match 1:1.
        var lazyBuildsVoiceOverOn = 0
        for idx in 0..<rowCount {
            let modifier = AccessibleTableRowModifier(isButton: true) {
                lazyBuildsVoiceOverOn += 1
                return EntryTableAccessibility.columns(
                    for: entries[idx],
                    computed: computedRows[idx],
                    columns: visibleColumns,
                    dollarDecimals: 2
                )
            }
            XCTAssertEqual(modifier.resolvedLabel(voiceOverEnabled: true), expectedLabels[idx])
        }
        XCTAssertEqual(lazyBuildsVoiceOverOn, rowCount)
    }

    // MARK: - Loading Placeholder

    @MainActor
    func testLoadingPlaceholderNormalizesLabelAndFallsBackWhenBlank() {
        XCTAssertEqual(
            AccessibleLoadingPlaceholder.normalizedLabel("  Loading backtest transactions  "),
            "Loading backtest transactions"
        )
        XCTAssertEqual(
            AccessibleLoadingPlaceholder.normalizedLabel(""),
            AccessibleLoadingPlaceholder.defaultLabel
        )
        XCTAssertEqual(
            AccessibleLoadingPlaceholder.normalizedLabel("   \n\t  "),
            AccessibleLoadingPlaceholder.defaultLabel
        )
    }

    @MainActor
    func testLoadingPlaceholderModifierStoresNormalizedLabel() {
        let modifier = AccessibleLoadingPlaceholder(label: " Loading backtest transactions ")
        XCTAssertEqual(modifier.label, "Loading backtest transactions")

        let metricsModifier = AccessibleLoadingPlaceholder(label: "  Loading backtest metrics  ")
        XCTAssertEqual(metricsModifier.label, "Loading backtest metrics")

        let chartsModifier = AccessibleLoadingPlaceholder(label: "  Loading backtest charts  ")
        XCTAssertEqual(chartsModifier.label, "Loading backtest charts")

        let fallback = AccessibleLoadingPlaceholder(label: "   ")
        XCTAssertEqual(fallback.label, "Loading")
    }

    func testLoadingPlaceholderNormalizesBacktestMetricsAndChartsLabels() {
        XCTAssertEqual(
            AccessibleLoadingPlaceholder.normalizedLabel("Loading backtest metrics"),
            "Loading backtest metrics"
        )
        XCTAssertEqual(
            AccessibleLoadingPlaceholder.normalizedLabel("  Loading backtest metrics\n"),
            "Loading backtest metrics"
        )
        XCTAssertEqual(
            AccessibleLoadingPlaceholder.normalizedLabel("Loading backtest charts"),
            "Loading backtest charts"
        )
        XCTAssertEqual(
            AccessibleLoadingPlaceholder.normalizedLabel("\tLoading backtest charts  "),
            "Loading backtest charts"
        )
    }

    // MARK: - Backtest Error Announcements

    func testBacktestErrorAnnouncementFormatsAllErrorCases() {
        XCTAssertEqual(
            BacktestView.errorAnnouncement(for: .noAllocation, isRunning: false, hasResult: false),
            "No Assets Allocated. All asset weights are currently at 0%. Increase at least one slider or restore the default Blend preset to run a simulation."
        )
        XCTAssertEqual(
            BacktestView.errorAnnouncement(for: .invalidDateRange, isRunning: false, hasResult: false),
            "Invalid Date Range. The start date must be on or before the end date. Reset to the full available historical range to run the simulation."
        )
        XCTAssertEqual(
            BacktestView.errorAnnouncement(for: .insufficientDateOverlap, isRunning: false, hasResult: false),
            "Not Enough Overlapping History. Fewer than two weekly data points exist for the selected assets and date window. Widen the date range or reset to the full available overlap."
        )
        XCTAssertEqual(
            BacktestView.errorAnnouncement(for: .missingHistoricalData, isRunning: false, hasResult: false),
            "Historical Data Unavailable. Historical price data could not be loaded for one or more selected assets. Restore the default Blend preset to continue."
        )
    }

    func testBacktestErrorAnnouncementReturnsNilWhenRunningHasResultOrNoError() {
        XCTAssertNil(
            BacktestView.errorAnnouncement(for: nil, isRunning: false, hasResult: false)
        )
        XCTAssertNil(
            BacktestView.errorAnnouncement(for: .noAllocation, isRunning: true, hasResult: false)
        )
        XCTAssertNil(
            BacktestView.errorAnnouncement(for: .invalidDateRange, isRunning: false, hasResult: true)
        )
        XCTAssertNil(
            BacktestView.errorAnnouncement(for: .missingHistoricalData, isRunning: true, hasResult: true)
        )
    }

    // MARK: - CardGridLayout Dynamic Type Reflow

    func testCardGridLayoutEffectiveMaxColumnsCollapsesAtAccessibilitySizes() {
        let standardSizes: [DynamicTypeSize] = [
            .xSmall, .small, .medium, .large, .xLarge, .xxLarge, .xxxLarge
        ]
        for size in standardSizes {
            XCTAssertEqual(CardGridLayout.effectiveMaxColumns(4, for: size), 4)
            XCTAssertEqual(CardGridLayout.effectiveMaxColumns(.max, for: size), .max)
        }

        let accessibilitySizes: [DynamicTypeSize] = [
            .accessibility1, .accessibility2, .accessibility3, .accessibility4, .accessibility5
        ]
        for size in accessibilitySizes {
            XCTAssertEqual(CardGridLayout.effectiveMaxColumns(4, for: size), 1)
            XCTAssertEqual(CardGridLayout.effectiveMaxColumns(.max, for: size), 1)
        }
    }

    func testCardGridLayoutColumnCapacityAndRowCountsAtStandardAndAccessibilitySizes() {
        let standardLayout = CardGridLayout(
            minimumWidth: 290,
            spacing: 10,
            maxColumns: CardGridLayout.effectiveMaxColumns(4, for: .large)
        )
        XCTAssertEqual(standardLayout.columnCapacity(width: 1238), 4)
        XCTAssertEqual(standardLayout.rowCounts(for: 7, width: 1238), [4, 3])

        let accessibilityLayout = CardGridLayout(
            minimumWidth: 290,
            spacing: 10,
            maxColumns: CardGridLayout.effectiveMaxColumns(4, for: .accessibility3)
        )
        XCTAssertEqual(accessibilityLayout.columnCapacity(width: 1238), 1)
        XCTAssertEqual(accessibilityLayout.rowCounts(for: 4, width: 1238), [1, 1, 1, 1])

        // CardGrid wrapper retains columnCapacity and balancedColumns helpers for DashboardView.
        let wrapper = CardGrid(minimumWidth: 355, spacing: 10, maxColumns: 3)
        XCTAssertEqual(wrapper.columnCapacity(width: 1200), 3)
        XCTAssertEqual(CardGrid.balancedColumns(count: 4, capacity: 3), 2)
    }

    // MARK: - PlatformDetailView Scaled Table Widths

    func testPlatformDetailScaledTableWidthPreservesBaseAndScalesUp() {
        // Default and smaller text sizes never shrink below base widths.
        XCTAssertEqual(PlatformDetailView.scaledTableWidth(PlatformDetailView.fundTableMinWidth, scaleMetric: 100), 1020)
        XCTAssertEqual(PlatformDetailView.scaledTableWidth(PlatformDetailView.fundTableMinWidth, scaleMetric: 80), 1020)
        XCTAssertEqual(PlatformDetailView.scaledTableWidth(PlatformDetailView.realizedAPYColumnMinWidth, scaleMetric: 100), 90)
        XCTAssertEqual(PlatformDetailView.scaledTableWidth(PlatformDetailView.liquidAPYColumnMinWidth, scaleMetric: 100), 85)

        // Enlarged Dynamic Type scales widths proportionally.
        XCTAssertEqual(PlatformDetailView.scaledTableWidth(PlatformDetailView.fundTableMinWidth, scaleMetric: 150), 1530)
        XCTAssertEqual(PlatformDetailView.scaledTableWidth(PlatformDetailView.fundTableMinWidth, scaleMetric: 200), 2040)
        XCTAssertEqual(PlatformDetailView.scaledTableWidth(PlatformDetailView.realizedAPYColumnMinWidth, scaleMetric: 200), 180)
        XCTAssertEqual(PlatformDetailView.scaledTableWidth(PlatformDetailView.liquidAPYColumnMinWidth, scaleMetric: 200), 170)

        // Non-finite scale metrics fall back safely to base width.
        XCTAssertEqual(PlatformDetailView.scaledTableWidth(PlatformDetailView.fundTableMinWidth, scaleMetric: .nan), 1020)
        XCTAssertEqual(PlatformDetailView.scaledTableWidth(PlatformDetailView.fundTableMinWidth, scaleMetric: .infinity), 1020)
    }

    // MARK: - HelpPopoverContent Compact Accessibility Reflow

    func testHelpPopoverLayoutConstrainsWidthAndUsesCompactSheetAtAccessibilitySizes() {
        let accessibilitySizes: [DynamicTypeSize] = [
            .accessibility1, .accessibility2, .accessibility3, .accessibility4, .accessibility5
        ]
        // Simulate AX5 (~3.1x) body scaling where scaled widths would exceed a 320-375pt iPhone.
        for size in accessibilitySizes {
            let compact = HelpPopoverLayout.resolve(
                dynamicTypeSize: size,
                isCompactWidth: true,
                scaledIdealWidth: 811,
                scaledMaxWidth: 935
            )
            XCTAssertNil(compact.minWidth, "Compact accessibility popover must not enforce a minimum width that can exceed iPhone width")
            XCTAssertNil(compact.idealWidth)
            XCTAssertEqual(compact.maxWidth, .infinity)
            XCTAssertTrue(compact.usesCompactSheet, "Compact accessibility presentation should adapt to a sheet")

            let regular = HelpPopoverLayout.resolve(
                dynamicTypeSize: size,
                isCompactWidth: false,
                scaledIdealWidth: 811,
                scaledMaxWidth: 935
            )
            XCTAssertEqual(regular.minWidth, HelpPopoverLayout.baseMinWidth)
            XCTAssertEqual(regular.maxWidth, HelpPopoverLayout.regularAccessibilityMaxWidthCap)
            XCTAssertEqual(regular.idealWidth, HelpPopoverLayout.regularAccessibilityMaxWidthCap)
            XCTAssertTrue(regular.usesCompactSheet)
        }

        let standardSizes: [DynamicTypeSize] = [
            .xSmall, .small, .medium, .large, .xLarge, .xxLarge, .xxxLarge
        ]
        for size in standardSizes {
            let compact = HelpPopoverLayout.resolve(
                dynamicTypeSize: size,
                isCompactWidth: true,
                scaledIdealWidth: 350,
                scaledMaxWidth: 405
            )
            XCTAssertEqual(compact.minWidth, HelpPopoverLayout.baseMinWidth)
            XCTAssertEqual(compact.idealWidth, HelpPopoverLayout.baseIdealWidth)
            XCTAssertEqual(compact.maxWidth, HelpPopoverLayout.baseMaxWidth)
            XCTAssertFalse(compact.usesCompactSheet, "Standard compact sizes should retain .popover adaptation")
        }

        // Non-finite scaled metrics fall back safely on regular widths.
        let nonFiniteRegular = HelpPopoverLayout.resolve(
            dynamicTypeSize: .accessibility3,
            isCompactWidth: false,
            scaledIdealWidth: .nan,
            scaledMaxWidth: .infinity
        )
        XCTAssertEqual(nonFiniteRegular.minWidth, HelpPopoverLayout.baseMinWidth)
        XCTAssertEqual(nonFiniteRegular.idealWidth, HelpPopoverLayout.baseIdealWidth)
        XCTAssertEqual(nonFiniteRegular.maxWidth, HelpPopoverLayout.baseMaxWidth)
    }

    @MainActor
    func testHelpPopoverContentFitsCompactWidthAndWrapsAtAccessibility5() {
        let compactWidth: CGFloat = 320
        let shortPopover = HelpPopoverContent(title: "APY", message: "Annual yield.")
        let longPopover = HelpPopoverContent(title: "1x fallback", message: DCAHelp.fallback)

        let popoverView = longPopover
            .environment(\.horizontalSizeClass, .compact)
            .environment(\.dynamicTypeSize, .accessibility5)
        let shortTextView = shortPopover.textContent
            .environment(\.horizontalSizeClass, .compact)
            .environment(\.dynamicTypeSize, .accessibility5)
        let longTextView = longPopover.textContent
            .environment(\.horizontalSizeClass, .compact)
            .environment(\.dynamicTypeSize, .accessibility5)

        let popoverProposal = CGSize(width: compactWidth, height: 800)
        let textProposal = CGSize(width: compactWidth, height: 4000)

        #if os(macOS)
        let popoverSize = NSHostingController(rootView: popoverView).sizeThatFits(in: popoverProposal)
        let shortTextSize = NSHostingController(rootView: shortTextView).sizeThatFits(in: textProposal)
        let longTextSize = NSHostingController(rootView: longTextView).sizeThatFits(in: textProposal)
        #elseif os(iOS)
        let popoverSize = UIHostingController(rootView: popoverView).sizeThatFits(in: popoverProposal)
        let shortTextSize = UIHostingController(rootView: shortTextView).sizeThatFits(in: textProposal)
        let longTextSize = UIHostingController(rootView: longTextView).sizeThatFits(in: textProposal)
        #endif

        XCTAssertLessThanOrEqual(
            popoverSize.width,
            compactWidth + 0.5,
            "HelpPopoverContent must stay within compact presentation width at .accessibility5"
        )
        XCTAssertLessThanOrEqual(shortTextSize.width, compactWidth + 0.5)
        XCTAssertLessThanOrEqual(longTextSize.width, compactWidth + 0.5)
        XCTAssertGreaterThan(
            longTextSize.height,
            shortTextSize.height,
            "Long multi-paragraph help text should wrap vertically within compact width at .accessibility5"
        )
    }

    // MARK: - DynamicTypeLineLimitModifier & AuditTrailEntriesListView Equality

    func testDynamicTypeLineLimitResolvesLineLimitAcrossStandardAndAccessibilitySizes() {
        let standardSizes: [DynamicTypeSize] = [
            .xSmall, .small, .medium, .large, .xLarge, .xxLarge, .xxxLarge
        ]
        for size in standardSizes {
            XCTAssertNil(
                DynamicTypeLineLimitModifier.resolvedLineLimit(standardLimit: nil, dynamicTypeSize: size),
                "Default nil standardLimit must preserve uncapped wrapping at standard sizes"
            )
            XCTAssertEqual(
                DynamicTypeLineLimitModifier.resolvedLineLimit(standardLimit: 1, dynamicTypeSize: size),
                1
            )
            XCTAssertEqual(
                DynamicTypeLineLimitModifier.resolvedLineLimit(standardLimit: 2, dynamicTypeSize: size),
                2
            )
            XCTAssertEqual(
                DynamicTypeLineLimitModifier.resolvedLineLimit(standardLimit: 0, dynamicTypeSize: size),
                1,
                "Non-positive standard limits should clamp to 1"
            )
        }

        let accessibilitySizes: [DynamicTypeSize] = [
            .accessibility1, .accessibility2, .accessibility3, .accessibility4, .accessibility5
        ]
        for size in accessibilitySizes {
            XCTAssertNil(
                DynamicTypeLineLimitModifier.resolvedLineLimit(standardLimit: nil, dynamicTypeSize: size),
                "Accessibility text sizes must remain uncapped when standardLimit is nil"
            )
            XCTAssertNil(
                DynamicTypeLineLimitModifier.resolvedLineLimit(standardLimit: 1, dynamicTypeSize: size),
                "Accessibility text sizes must remove single-line limits"
            )
            XCTAssertNil(
                DynamicTypeLineLimitModifier.resolvedLineLimit(standardLimit: 2, dynamicTypeSize: size),
                "Accessibility text sizes must remove multi-line limits"
            )
        }
    }

    func testDynamicTypeLineLimitResolvesFixedSizeAcrossStandardAndAccessibilitySizes() {
        let standardDefault = DynamicTypeLineLimitModifier.resolvedFixedSize(
            dynamicTypeSize: .large,
            fixedHorizontalAtStandardSize: false
        )
        XCTAssertFalse(standardDefault.horizontal)
        XCTAssertFalse(standardDefault.vertical)

        let standardBadge = DynamicTypeLineLimitModifier.resolvedFixedSize(
            dynamicTypeSize: .large,
            fixedHorizontalAtStandardSize: true
        )
        XCTAssertTrue(standardBadge.horizontal)
        XCTAssertFalse(standardBadge.vertical)

        let accessibilitySizes: [DynamicTypeSize] = [
            .accessibility1, .accessibility2, .accessibility3, .accessibility4, .accessibility5
        ]
        for size in accessibilitySizes {
            let defaultFixed = DynamicTypeLineLimitModifier.resolvedFixedSize(
                dynamicTypeSize: size,
                fixedHorizontalAtStandardSize: false
            )
            XCTAssertFalse(defaultFixed.horizontal)
            XCTAssertTrue(defaultFixed.vertical)

            let badgeFixed = DynamicTypeLineLimitModifier.resolvedFixedSize(
                dynamicTypeSize: size,
                fixedHorizontalAtStandardSize: true
            )
            XCTAssertFalse(badgeFixed.horizontal, "Badges must release horizontal fixed sizing at accessibility sizes")
            XCTAssertTrue(badgeFixed.vertical, "Badges must allow vertical expansion at accessibility sizes")
        }
    }

    @MainActor
    func testAuditTrailEntriesListViewEqualityIncludesIsAccessibilitySize() {
        let key = AuditTrailView.FilterKey(
            revision: 1,
            platform: nil,
            action: nil,
            ticker: "",
            dateFrom: nil,
            dateTo: nil,
            sortColumn: .date,
            sortDirection: .descending
        )
        let entry = AuditEntry(
            id: "audit-1",
            date: "2026-03-10",
            ticker: "BTC",
            platform: "coinbase",
            fundId: "coinbase-btc",
            value: 10_500,
            action: .BUY,
            amount: 250,
            dividend: nil,
            expense: nil,
            notes: "Rebalanced after dip"
        )

        let standardA = AuditTrailEntriesListView(completedKey: key, entries: [entry], isAccessibilitySize: false)
        let standardB = AuditTrailEntriesListView(completedKey: key, entries: [entry], isAccessibilitySize: false)
        let accessibility = AuditTrailEntriesListView(completedKey: key, entries: [entry], isAccessibilitySize: true)

        XCTAssertEqual(standardA, standardB)
        XCTAssertNotEqual(
            standardA,
            accessibility,
            "Changing Dynamic Type accessibility state must invalidate AuditTrailEntriesListView.equatable() cache"
        )
    }

    @MainActor
    func testAuditTrailEntriesListViewWrapsLongPlatformAndMonetaryLabelsAtStandardAndAXSizes() {
        let narrowWidth: CGFloat = 220
        let proposal = CGSize(width: narrowWidth, height: 1000)

        let shortEntry = AuditEntry(
            id: "audit-short",
            date: "2026-03-10",
            ticker: "BTC",
            platform: "coinbase",
            fundId: "coinbase-btc",
            value: 100,
            action: .BUY,
            amount: 10,
            dividend: nil,
            expense: nil,
            notes: nil
        )
        let longEntry = AuditEntry(
            id: "audit-long",
            date: "2026-03-10",
            ticker: "BTC",
            platform: "interactive brokers institutional wealth management",
            fundId: "ibkr-btc",
            value: 1_234_567.89,
            action: .BUY,
            amount: 987_654_321.99,
            dividend: nil,
            expense: nil,
            notes: nil
        )

        let standardShort = AuditTrailEntriesListView(
            completedKey: nil,
            entries: [shortEntry],
            isAccessibilitySize: false
        )
        .environment(\.dynamicTypeSize, .xxxLarge)
        let standardLong = AuditTrailEntriesListView(
            completedKey: nil,
            entries: [longEntry],
            isAccessibilitySize: false
        )
        .environment(\.dynamicTypeSize, .xxxLarge)

        let axShort = AuditTrailEntriesListView(
            completedKey: nil,
            entries: [shortEntry],
            isAccessibilitySize: true
        )
        .environment(\.dynamicTypeSize, .accessibility5)
        let axLong = AuditTrailEntriesListView(
            completedKey: nil,
            entries: [longEntry],
            isAccessibilitySize: true
        )
        .environment(\.dynamicTypeSize, .accessibility5)

        #if os(macOS)
        let standardShortSize = NSHostingController(rootView: standardShort).sizeThatFits(in: proposal)
        let standardLongSize = NSHostingController(rootView: standardLong).sizeThatFits(in: proposal)
        let axShortSize = NSHostingController(rootView: axShort).sizeThatFits(in: proposal)
        let axLongSize = NSHostingController(rootView: axLong).sizeThatFits(in: proposal)
        #elseif os(iOS)
        let standardShortSize = UIHostingController(rootView: standardShort).sizeThatFits(in: proposal)
        let standardLongSize = UIHostingController(rootView: standardLong).sizeThatFits(in: proposal)
        let axShortSize = UIHostingController(rootView: axShort).sizeThatFits(in: proposal)
        let axLongSize = UIHostingController(rootView: axLong).sizeThatFits(in: proposal)
        #endif

        XCTAssertLessThanOrEqual(
            standardLongSize.width,
            narrowWidth + 0.5,
            "Audit card must stay within narrow width at standard .xxxLarge"
        )
        XCTAssertGreaterThan(
            standardLongSize.height,
            standardShortSize.height,
            "Long platform and monetary labels must wrap rather than ellipsize at standard .xxxLarge"
        )
        XCTAssertLessThanOrEqual(
            axLongSize.width,
            narrowWidth + 0.5,
            "Audit card must stay within narrow width at .accessibility5"
        )
        XCTAssertGreaterThan(
            axLongSize.height,
            axShortSize.height,
            "Long platform and monetary labels must wrap onto multiple lines at .accessibility5"
        )
    }

    // MARK: - Virtualized Tables: Lazy Accessibility, Equatable Isolation & Viewport Bounds

    private static func makeSampleFundSummary(
        platform: String = "coinbase",
        ticker: String = "btc",
        status: FundStatus = .active,
        value: Double = 12_500,
        entriesCount: Int = 2
    ) -> FundSummary {
        var entries: [FundEntry] = []
        entries.reserveCapacity(max(entriesCount, 1))
        for idx in 0..<max(entriesCount, 1) {
            let day = String(format: "%02d", (idx % 28) + 1)
            entries.append(
                FundEntry(
                    date: "2026-01-\(day)",
                    value: idx == max(entriesCount, 1) - 1 ? value : 10_000,
                    cash: 1_000,
                    action: idx == 0 ? .BUY : .HOLD,
                    amount: idx == 0 ? 10_000 : nil
                )
            )
        }
        let fund = FundData(
            platform: platform,
            ticker: ticker,
            config: FundConfig(fund_type: .crypto, status: status, category: .volatility),
            entries: entries
        )
        return FundSummary(fund, asOfDate: "2026-03-10")
    }

    private static func makeSampleBacktestEntries(count: Int) -> [BacktestResult.BacktestEntry] {
        (0..<count).map { idx in
            let day = String(format: "%02d", (idx % 28) + 1)
            let month = String(format: "%02d", ((idx / 28) % 12) + 1)
            return BacktestResult.BacktestEntry(
                date: "2025-\(month)-\(day)",
                equity: 10_000 + Double(idx * 15),
                cash: 2_500,
                fundSize: 12_500 + Double(idx * 15),
                invested: 10_000,
                totalInvested: 10_000,
                totalExtracted: idx.isMultiple(of: 10) ? 100 : 0,
                expectedTarget: 10_500 + Double(idx * 12),
                action: idx.isMultiple(of: 4) ? .BUY : (idx.isMultiple(of: 10) ? .SELL : nil),
                amount: idx.isMultiple(of: 4) ? 250 : (idx.isMultiple(of: 10) ? 100 : 0),
                cashInterest: idx.isMultiple(of: 5) ? 3.5 : 0,
                sumCashInterest: Double(idx) * 0.7,
                dividend: idx.isMultiple(of: 12) ? 14.0 : 0,
                sumDividends: Double(idx) * 1.1
            )
        }
    }

    @MainActor
    func testThousandRowDashboardFundTableLazyAccessibilityCounts() {
        let rowCount = 1_000
        let templateActive = Self.makeSampleFundSummary(platform: "coinbase", ticker: "btc", status: .active, value: 12_500)
        let templateClosed = Self.makeSampleFundSummary(platform: "robinhood", ticker: "qqq", status: .closed, value: 8_200)
        let summaries = (0..<rowCount).map { $0.isMultiple(of: 5) ? templateClosed : templateActive }

        let expectedActive = AccessibleTableRowSummary.label(columns: DashboardView.fundTableRowColumns(templateActive))
        let expectedClosed = AccessibleTableRowSummary.label(columns: DashboardView.fundTableRowColumns(templateClosed))

        var lazyBuildsOff = 0
        for summary in summaries {
            let modifier = AccessibleTableRowModifier(isButton: true) {
                lazyBuildsOff += 1
                return DashboardView.fundTableRowColumns(summary)
            }
            XCTAssertNil(
                modifier.resolvedLabel(
                    accessibilityEnabled: false,
                    voiceOverEnabled: false,
                    switchControlEnabled: false
                )
            )
        }
        XCTAssertEqual(lazyBuildsOff, 0, "DashboardView.fundTableRowColumns must not run when assistive technologies are off")

        var lazyBuildsVoiceOver = 0
        var lazyBuildsSwitchControl = 0
        for (idx, summary) in summaries.enumerated() {
            let expected = idx.isMultiple(of: 5) ? expectedClosed : expectedActive
            let voModifier = AccessibleTableRowModifier(isButton: true) {
                lazyBuildsVoiceOver += 1
                return DashboardView.fundTableRowColumns(summary)
            }
            XCTAssertEqual(voModifier.resolvedLabel(voiceOverEnabled: true), expected)

            let scModifier = AccessibleTableRowModifier(isButton: true) {
                lazyBuildsSwitchControl += 1
                return DashboardView.fundTableRowColumns(summary)
            }
            XCTAssertEqual(scModifier.resolvedLabel(switchControlEnabled: true), expected)
        }
        XCTAssertEqual(lazyBuildsVoiceOver, rowCount)
        XCTAssertEqual(lazyBuildsSwitchControl, rowCount)
    }

    @MainActor
    func testThousandRowPlatformFundTableLazyAccessibilityCounts() {
        let rowCount = 1_000
        let templateActive = Self.makeSampleFundSummary(platform: "fidelity", ticker: "voo", status: .active, value: 14_000)
        let templateClosed = Self.makeSampleFundSummary(platform: "fidelity", ticker: "arkk", status: .closed, value: 7_500)
        let summaries = (0..<rowCount).map { $0.isMultiple(of: 4) ? templateClosed : templateActive }

        let expectedActive = AccessibleTableRowSummary.label(columns: PlatformDetailView.platformFundRowColumns(templateActive))
        let expectedClosed = AccessibleTableRowSummary.label(columns: PlatformDetailView.platformFundRowColumns(templateClosed))

        var lazyBuildsOff = 0
        for summary in summaries {
            let modifier = AccessibleTableRowModifier(isButton: true) {
                lazyBuildsOff += 1
                return PlatformDetailView.platformFundRowColumns(summary)
            }
            XCTAssertNil(
                modifier.resolvedLabel(
                    accessibilityEnabled: false,
                    voiceOverEnabled: false,
                    switchControlEnabled: false
                )
            )
        }
        XCTAssertEqual(lazyBuildsOff, 0, "PlatformDetailView.platformFundRowColumns must not run when assistive technologies are off")

        var lazyBuildsVoiceOver = 0
        var lazyBuildsSwitchControl = 0
        for (idx, summary) in summaries.enumerated() {
            let expected = idx.isMultiple(of: 4) ? expectedClosed : expectedActive
            let voModifier = AccessibleTableRowModifier(isButton: true) {
                lazyBuildsVoiceOver += 1
                return PlatformDetailView.platformFundRowColumns(summary)
            }
            XCTAssertEqual(voModifier.resolvedLabel(voiceOverEnabled: true), expected)

            let scModifier = AccessibleTableRowModifier(isButton: true) {
                lazyBuildsSwitchControl += 1
                return PlatformDetailView.platformFundRowColumns(summary)
            }
            XCTAssertEqual(scModifier.resolvedLabel(switchControlEnabled: true), expected)
        }
        XCTAssertEqual(lazyBuildsVoiceOver, rowCount)
        XCTAssertEqual(lazyBuildsSwitchControl, rowCount)
    }

    @MainActor
    func testThousandRowBacktestTransactionsLazyAccessibilityCounts() {
        let rowCount = 1_000
        let entries = Self.makeSampleBacktestEntries(count: rowCount)

        var expectedLabels: [String] = []
        expectedLabels.reserveCapacity(rowCount)
        for entry in entries {
            expectedLabels.append(
                AccessibleTableRowSummary.label(columns: BacktestTransactionsAccessibility.columns(for: entry))
            )
        }

        var lazyBuildsOff = 0
        for entry in entries {
            let modifier = AccessibleTableRowModifier(isButton: false) {
                lazyBuildsOff += 1
                return BacktestTransactionsAccessibility.columns(for: entry)
            }
            XCTAssertNil(
                modifier.resolvedLabel(
                    accessibilityEnabled: false,
                    voiceOverEnabled: false,
                    switchControlEnabled: false
                )
            )
        }
        XCTAssertEqual(lazyBuildsOff, 0, "BacktestTransactionsAccessibility.columns must not run when assistive technologies are off")

        var lazyBuildsVoiceOver = 0
        var lazyBuildsSwitchControl = 0
        for (idx, entry) in entries.enumerated() {
            let voModifier = AccessibleTableRowModifier(isButton: false) {
                lazyBuildsVoiceOver += 1
                return BacktestTransactionsAccessibility.columns(for: entry)
            }
            XCTAssertEqual(voModifier.resolvedLabel(voiceOverEnabled: true), expectedLabels[idx])

            let scModifier = AccessibleTableRowModifier(isButton: false) {
                lazyBuildsSwitchControl += 1
                return BacktestTransactionsAccessibility.columns(for: entry)
            }
            XCTAssertEqual(scModifier.resolvedLabel(switchControlEnabled: true), expectedLabels[idx])
        }
        XCTAssertEqual(lazyBuildsVoiceOver, rowCount)
        XCTAssertEqual(lazyBuildsSwitchControl, rowCount)
    }

    @MainActor
    func testDashboardFundTableAndRowEquatableAndViewportBounds() {
        let summaryA = Self.makeSampleFundSummary(platform: "coinbase", ticker: "btc", value: 12_500)
        let summaryB = Self.makeSampleFundSummary(platform: "robinhood", ticker: "qqq", value: 18_000)

        let tableA = DashboardFundTableView(
            revision: 3,
            platformFilter: nil,
            summaries: [summaryA, summaryB],
            columnScale: 1.0,
            onSelectFund: { _ in }
        )
        let tableSameKeyDifferentElements = DashboardFundTableView(
            revision: 3,
            platformFilter: nil,
            summaries: [summaryB, summaryA],
            columnScale: 1.0,
            onSelectFund: { _ in }
        )
        XCTAssertEqual(tableA, tableSameKeyDifferentElements, "DashboardFundTableView equality must be O(1) on revision/filter/count/scale")

        let tableDifferentRevision = DashboardFundTableView(
            revision: 4,
            platformFilter: nil,
            summaries: [summaryA, summaryB],
            columnScale: 1.0,
            onSelectFund: { _ in }
        )
        XCTAssertNotEqual(tableA, tableDifferentRevision)

        let tableDifferentFilter = DashboardFundTableView(
            revision: 3,
            platformFilter: "coinbase",
            summaries: [summaryA, summaryB],
            columnScale: 1.0,
            onSelectFund: { _ in }
        )
        XCTAssertNotEqual(tableA, tableDifferentFilter)

        let tableDifferentCount = DashboardFundTableView(
            revision: 3,
            platformFilter: nil,
            summaries: [summaryA],
            columnScale: 1.0,
            onSelectFund: { _ in }
        )
        XCTAssertNotEqual(tableA, tableDifferentCount)

        let tableDifferentScale = DashboardFundTableView(
            revision: 3,
            platformFilter: nil,
            summaries: [summaryA, summaryB],
            columnScale: 1.25,
            onSelectFund: { _ in }
        )
        XCTAssertNotEqual(tableA, tableDifferentScale)

        let widthsA: [CGFloat] = [90, 100, 85, 85, 85, 100, 95, 100, 95, 55]
        let widthsB: [CGFloat] = [110, 100, 85, 85, 85, 100, 95, 100, 95, 55]
        let rowA = DashboardFundRowView(summary: summaryA, scaledWidths: widthsA, onSelectFund: { _ in })
        let rowSame = DashboardFundRowView(summary: summaryA, scaledWidths: widthsA, onSelectFund: { _ in })
        let rowDifferentSummary = DashboardFundRowView(summary: summaryB, scaledWidths: widthsA, onSelectFund: { _ in })
        let rowDifferentWidths = DashboardFundRowView(summary: summaryA, scaledWidths: widthsB, onSelectFund: { _ in })
        XCTAssertEqual(rowA, rowSame)
        XCTAssertNotEqual(rowA, rowDifferentSummary)
        XCTAssertNotEqual(rowA, rowDifferentWidths)

        let oneRow = DashboardFundTableView.viewportHeight(rowCount: 1, scale: 1)
        let threeRows = DashboardFundTableView.viewportHeight(rowCount: 3, scale: 1)
        let thousandRows = DashboardFundTableView.viewportHeight(rowCount: 1_000, scale: 1)
        XCTAssertGreaterThan(oneRow, 0)
        XCTAssertGreaterThan(threeRows, oneRow)
        XCTAssertLessThan(threeRows, DashboardFundTableView.maxViewportHeight)
        XCTAssertEqual(thousandRows, DashboardFundTableView.maxViewportHeight)
    }

    @MainActor
    func testPlatformFundsTableAndRowEquatableAndViewportBounds() {
        let summaryA = Self.makeSampleFundSummary(platform: "fidelity", ticker: "voo", value: 14_000)
        let summaryB = Self.makeSampleFundSummary(platform: "fidelity", ticker: "qqq", value: 21_000)

        let tableA = PlatformFundsTableView(
            revision: 5,
            platform: "fidelity",
            summaries: [summaryA, summaryB],
            tableScaleMetric: 100,
            isAccessibilitySize: false,
            onSelectFund: { _ in }
        )
        let tableSameKeyDifferentElements = PlatformFundsTableView(
            revision: 5,
            platform: "fidelity",
            summaries: [summaryB, summaryA],
            tableScaleMetric: 100,
            isAccessibilitySize: false,
            onSelectFund: { _ in }
        )
        XCTAssertEqual(tableA, tableSameKeyDifferentElements, "PlatformFundsTableView equality must be O(1) on revision/platform/count/metrics")

        let tableDifferentRevision = PlatformFundsTableView(
            revision: 6,
            platform: "fidelity",
            summaries: [summaryA, summaryB],
            tableScaleMetric: 100,
            isAccessibilitySize: false,
            onSelectFund: { _ in }
        )
        XCTAssertNotEqual(tableA, tableDifferentRevision)

        let tableDifferentPlatform = PlatformFundsTableView(
            revision: 5,
            platform: "robinhood",
            summaries: [summaryA, summaryB],
            tableScaleMetric: 100,
            isAccessibilitySize: false,
            onSelectFund: { _ in }
        )
        XCTAssertNotEqual(tableA, tableDifferentPlatform)

        let tableDifferentScale = PlatformFundsTableView(
            revision: 5,
            platform: "fidelity",
            summaries: [summaryA, summaryB],
            tableScaleMetric: 130,
            isAccessibilitySize: false,
            onSelectFund: { _ in }
        )
        XCTAssertNotEqual(tableA, tableDifferentScale)

        let tableDifferentAccessibility = PlatformFundsTableView(
            revision: 5,
            platform: "fidelity",
            summaries: [summaryA, summaryB],
            tableScaleMetric: 100,
            isAccessibilitySize: true,
            onSelectFund: { _ in }
        )
        XCTAssertNotEqual(tableA, tableDifferentAccessibility)

        let rowA = PlatformFundsRowView(
            summary: summaryA,
            realizedAPYMinWidth: 90,
            liquidAPYMinWidth: 85,
            onSelectFund: { _ in }
        )
        let rowSame = PlatformFundsRowView(
            summary: summaryA,
            realizedAPYMinWidth: 90,
            liquidAPYMinWidth: 85,
            onSelectFund: { _ in }
        )
        let rowDifferentSummary = PlatformFundsRowView(
            summary: summaryB,
            realizedAPYMinWidth: 90,
            liquidAPYMinWidth: 85,
            onSelectFund: { _ in }
        )
        let rowDifferentWidth = PlatformFundsRowView(
            summary: summaryA,
            realizedAPYMinWidth: 110,
            liquidAPYMinWidth: 85,
            onSelectFund: { _ in }
        )
        XCTAssertEqual(rowA, rowSame)
        XCTAssertNotEqual(rowA, rowDifferentSummary)
        XCTAssertNotEqual(rowA, rowDifferentWidth)

        let oneRow = PlatformFundsTableView.viewportHeight(rowCount: 1, scale: 1)
        let threeRows = PlatformFundsTableView.viewportHeight(rowCount: 3, scale: 1)
        let thousandRows = PlatformFundsTableView.viewportHeight(rowCount: 1_000, scale: 1)
        XCTAssertGreaterThan(oneRow, 0)
        XCTAssertGreaterThan(threeRows, oneRow)
        XCTAssertLessThan(threeRows, PlatformFundsTableView.maxViewportHeight)
        XCTAssertEqual(thousandRows, PlatformFundsTableView.maxViewportHeight)
    }

    @MainActor
    func testBacktestTransactionsAndChartsGridEquatableAndViewportBounds() {
        let entries = Self.makeSampleBacktestEntries(count: 10)
        let preparedA = BacktestPreparedData(entries: entries, initialCash: 10_000)
        let preparedB = BacktestPreparedData(entries: entries, initialCash: 10_000)

        // Freshly constructed BacktestPreparedData carries a distinct UUID versionToken.
        XCTAssertEqual(preparedA, preparedA)
        XCTAssertNotEqual(preparedA, preparedB)

        let chartsA = BacktestChartsGrid(prepared: preparedA)
        let chartsSame = BacktestChartsGrid(prepared: preparedA)
        let chartsDifferent = BacktestChartsGrid(prepared: preparedB)
        XCTAssertEqual(chartsA, chartsSame)
        XCTAssertNotEqual(chartsA, chartsDifferent)

        let tableA = BacktestTransactions(
            dataVersion: preparedA.versionToken,
            entries: entries,
            reversedEntries: preparedA.reversedEntries,
            sortOrder: .desc,
            columnScale: 1.0,
            isAccessibilitySize: false,
            onToggleSort: {}
        )
        let tableSame = BacktestTransactions(
            dataVersion: preparedA.versionToken,
            entries: entries,
            reversedEntries: preparedA.reversedEntries,
            sortOrder: .desc,
            columnScale: 1.0,
            isAccessibilitySize: false,
            onToggleSort: {}
        )
        XCTAssertEqual(tableA, tableSame)

        let tableDifferentVersion = BacktestTransactions(
            dataVersion: preparedB.versionToken,
            entries: entries,
            reversedEntries: preparedB.reversedEntries,
            sortOrder: .desc,
            columnScale: 1.0,
            isAccessibilitySize: false,
            onToggleSort: {}
        )
        XCTAssertNotEqual(tableA, tableDifferentVersion)

        let tableDifferentSort = BacktestTransactions(
            dataVersion: preparedA.versionToken,
            entries: entries,
            reversedEntries: preparedA.reversedEntries,
            sortOrder: .asc,
            columnScale: 1.0,
            isAccessibilitySize: false,
            onToggleSort: {}
        )
        XCTAssertNotEqual(tableA, tableDifferentSort)

        let tableDifferentScale = BacktestTransactions(
            dataVersion: preparedA.versionToken,
            entries: entries,
            reversedEntries: preparedA.reversedEntries,
            sortOrder: .desc,
            columnScale: 1.3,
            isAccessibilitySize: false,
            onToggleSort: {}
        )
        XCTAssertNotEqual(tableA, tableDifferentScale)

        let tableDifferentAccessibility = BacktestTransactions(
            dataVersion: preparedA.versionToken,
            entries: entries,
            reversedEntries: preparedA.reversedEntries,
            sortOrder: .desc,
            columnScale: 1.0,
            isAccessibilitySize: true,
            onToggleSort: {}
        )
        XCTAssertNotEqual(tableA, tableDifferentAccessibility)

        let rowA = BacktestTransactionRowView(entry: entries[0], columnScale: 1.0, isAccessibilitySize: false)
        let rowSame = BacktestTransactionRowView(entry: entries[0], columnScale: 1.0, isAccessibilitySize: false)
        let rowDifferentEntry = BacktestTransactionRowView(entry: entries[1], columnScale: 1.0, isAccessibilitySize: false)
        let rowDifferentScale = BacktestTransactionRowView(entry: entries[0], columnScale: 1.2, isAccessibilitySize: false)
        XCTAssertEqual(rowA, rowSame)
        XCTAssertNotEqual(rowA, rowDifferentEntry)
        XCTAssertNotEqual(rowA, rowDifferentScale)

        let oneRow = BacktestTransactions.viewportHeight(rowCount: 1, scale: 1)
        let fiveRows = BacktestTransactions.viewportHeight(rowCount: 5, scale: 1)
        let thousandRows = BacktestTransactions.viewportHeight(rowCount: 1_000, scale: 1)
        XCTAssertGreaterThan(oneRow, 0)
        XCTAssertGreaterThan(fiveRows, oneRow)
        XCTAssertLessThan(fiveRows, BacktestTransactions.maxViewportHeight)
        XCTAssertEqual(thousandRows, BacktestTransactions.maxViewportHeight)
        XCTAssertEqual(BacktestTransactions.maxViewportHeight, 500)
    }

    // MARK: - Storage Recovery Announcement & Conflict Label Helpers

    func testStorageRecoverySeverityMessageFormatting() {
        XCTAssertEqual(
            StorageRecoveryAnnouncementFormatter.severityMessage(
                "Couldn’t read your iCloud portfolio.",
                severity: .error
            ),
            "Error: Couldn’t read your iCloud portfolio."
        )
        XCTAssertEqual(
            StorageRecoveryAnnouncementFormatter.severityMessage(
                "  iCloud automatic sync couldn’t start.  ",
                severity: .warning
            ),
            "Warning: iCloud automatic sync couldn’t start."
        )
        XCTAssertNil(StorageRecoveryAnnouncementFormatter.severityMessage(nil, severity: .error))
        XCTAssertNil(StorageRecoveryAnnouncementFormatter.severityMessage("   ", severity: .warning))
    }

    func testStorageRecoveryUnreadableFundsFormatting() {
        XCTAssertNil(StorageRecoveryAnnouncementFormatter.unreadableFundsMessage(labels: []))
        XCTAssertNil(StorageRecoveryAnnouncementFormatter.unreadableFundsAnnouncement(labels: ["  "]))

        XCTAssertEqual(
            StorageRecoveryAnnouncementFormatter.unreadableFundsMessage(labels: ["AAPL (Robinhood)"]),
            "Couldn’t read 1 fund: AAPL (Robinhood)."
        )
        XCTAssertEqual(
            StorageRecoveryAnnouncementFormatter.unreadableFundsAnnouncement(labels: ["AAPL", "BTC"]),
            "Error: Couldn’t read 2 funds: AAPL, BTC."
        )
    }

    func testStorageRecoveryClipboardAndLoadingAnnouncements() {
        XCTAssertNil(StorageRecoveryAnnouncementFormatter.copiedToClipboardAnnouncement(didCopy: false))
        XCTAssertEqual(
            StorageRecoveryAnnouncementFormatter.copiedToClipboardAnnouncement(didCopy: true),
            "Copied to clipboard"
        )
        XCTAssertEqual(
            StorageRecoveryAnnouncementFormatter.copyButtonAccessibilityLabel(didCopy: false),
            "Copy Details"
        )
        XCTAssertEqual(
            StorageRecoveryAnnouncementFormatter.copyButtonAccessibilityLabel(didCopy: true),
            "Copied to clipboard"
        )

        XCTAssertNil(
            StorageRecoveryAnnouncementFormatter.loadingStatusAnnouncement(detail: nil, hasRecoveryAction: false)
        )
        XCTAssertEqual(
            StorageRecoveryAnnouncementFormatter.loadingStatusAnnouncement(
                detail: "Preparing your portfolio files from iCloud",
                hasRecoveryAction: false
            ),
            "Preparing your portfolio files from iCloud"
        )
        XCTAssertEqual(
            StorageRecoveryAnnouncementFormatter.loadingStatusAnnouncement(
                detail: "This is taking longer than usual.",
                hasRecoveryAction: true
            ),
            "This is taking longer than usual. Retry iCloud downloads available."
        )
        XCTAssertEqual(
            StorageRecoveryAnnouncementFormatter.loadingStatusAnnouncement(
                detail: "This is taking longer than usual",
                hasRecoveryAction: true
            ),
            "This is taking longer than usual. Retry iCloud downloads available."
        )
        XCTAssertEqual(
            StorageRecoveryAnnouncementFormatter.loadingStatusAnnouncement(detail: nil, hasRecoveryAction: true),
            "Retry iCloud downloads available."
        )
    }

    func testStorageRecoverySyncConflictsAnnouncementFormatting() {
        XCTAssertEqual(
            StorageRecoveryAnnouncementFormatter.syncConflictsAnnouncement(count: 0),
            "All sync conflict backups cleared."
        )
        XCTAssertEqual(
            StorageRecoveryAnnouncementFormatter.syncConflictsAnnouncement(count: 1),
            "Warning: 1 sync conflict backup saved."
        )
        XCTAssertEqual(
            StorageRecoveryAnnouncementFormatter.syncConflictsAnnouncement(count: 3),
            "Warning: 3 sync conflict backups saved."
        )
        XCTAssertNil(StorageRecoveryAnnouncementFormatter.syncConflictsAnnouncement(count: -1))
    }

    func testStorageRecoveryConflictButtonAccessibilityLabels() {
        XCTAssertEqual(
            StorageRecoveryAnnouncementFormatter.conflictButtonLabel(
                action: .revealInFinder,
                displayLabel: "AAPL"
            ),
            "Reveal in Finder for AAPL conflict backup"
        )
        XCTAssertEqual(
            StorageRecoveryAnnouncementFormatter.conflictButtonLabel(
                action: .copyFolderPath,
                displayLabel: "AAPL (Robinhood)"
            ),
            "Copy Folder Path for AAPL (Robinhood) conflict backup"
        )
        XCTAssertEqual(
            StorageRecoveryAnnouncementFormatter.conflictButtonLabel(
                action: .clear,
                displayLabel: " AAPL "
            ),
            "Clear AAPL conflict backup"
        )
        XCTAssertEqual(
            StorageRecoveryAnnouncementFormatter.conflictButtonLabel(
                action: .revealInFinder,
                displayLabel: "   "
            ),
            "Reveal conflict backup in Finder"
        )
        XCTAssertEqual(
            StorageRecoveryAnnouncementFormatter.conflictButtonLabel(
                action: .copyFolderPath,
                displayLabel: ""
            ),
            "Copy conflict backup folder path"
        )
        XCTAssertEqual(
            StorageRecoveryAnnouncementFormatter.conflictButtonLabel(
                action: .clear,
                displayLabel: ""
            ),
            "Clear conflict backup"
        )
        XCTAssertEqual(
            StorageRecoveryAnnouncementFormatter.conflictButtonLabel(
                action: .revealInFinder,
                displayLabel: "AAPL (Robinhood)",
                timestampText: "Apr 12, 2:30 PM",
                backupFolderName: "conflict-2026-04-12-143022-A1B2C3D4"
            ),
            "Reveal in Finder for AAPL (Robinhood) conflict backup from Apr 12, 2:30 PM, folder conflict-2026-04-12-143022-A1B2C3D4"
        )
        XCTAssertEqual(
            StorageRecoveryAnnouncementFormatter.conflictButtonLabel(
                action: .copyFolderPath,
                displayLabel: "AAPL (Robinhood)",
                timestampText: "Apr 12, 2:30 PM",
                backupFolderName: nil
            ),
            "Copy Folder Path for AAPL (Robinhood) conflict backup from Apr 12, 2:30 PM"
        )
        XCTAssertEqual(
            StorageRecoveryAnnouncementFormatter.conflictButtonLabel(
                action: .clear,
                displayLabel: "AAPL (Robinhood)",
                timestampText: nil,
                backupFolderName: "conflict-2026-04-12-143022-A1B2C3D4"
            ),
            "Clear AAPL (Robinhood) conflict backup, folder conflict-2026-04-12-143022-A1B2C3D4"
        )
    }

    func testStorageRecoveryConflictButtonLabelsDisambiguateRepeatedFundBackups() {
        let sharedTimestamp = Date(timeIntervalSince1970: 1_775_999_400)
        let expectedTimestamp = sharedTimestamp.formatted(
            .dateTime.month(.abbreviated).day().hour().minute()
        )
        let firstConflict = SyncConflictRecord(
            fundId: "robinhood-aapl",
            displayLabel: "AAPL (Robinhood)",
            backupFolderURL: URL(filePath: "/tmp/backups/conflict-2026-04-12-143001-AAAAAAAA"),
            timestamp: sharedTimestamp
        )
        let secondConflict = SyncConflictRecord(
            fundId: "robinhood-aapl",
            displayLabel: "AAPL (Robinhood)",
            backupFolderURL: URL(filePath: "/tmp/backups/conflict-2026-04-12-143045-BBBBBBBB"),
            timestamp: sharedTimestamp
        )

        for action in [
            StorageRecoveryConflictAction.revealInFinder,
            .copyFolderPath,
            .clear
        ] {
            let firstLabel = StorageRecoveryAnnouncementFormatter.conflictButtonLabel(
                action: action,
                for: firstConflict
            )
            let secondLabel = StorageRecoveryAnnouncementFormatter.conflictButtonLabel(
                action: action,
                for: secondConflict
            )

            XCTAssertNotEqual(firstLabel, secondLabel)
            XCTAssertTrue(firstLabel.contains("AAPL (Robinhood)"))
            XCTAssertTrue(firstLabel.contains(expectedTimestamp))
            XCTAssertTrue(firstLabel.contains("conflict-2026-04-12-143001-AAAAAAAA"))
            XCTAssertTrue(secondLabel.contains("AAPL (Robinhood)"))
            XCTAssertTrue(secondLabel.contains(expectedTimestamp))
            XCTAssertTrue(secondLabel.contains("conflict-2026-04-12-143045-BBBBBBBB"))
        }
    }

    func testAccessibilityAnnouncementDeduplicatorSuppressesRapidDuplicates() {
        var deduplicator = AccessibilityAnnouncementDeduplicator(window: 1.0)

        XCTAssertFalse(deduplicator.shouldAnnounce("   ", at: 10.0))
        XCTAssertTrue(deduplicator.shouldAnnounce("Error: Disk read failed", at: 10.0))
        XCTAssertFalse(deduplicator.shouldAnnounce("Error: Disk read failed", at: 10.4))
        XCTAssertFalse(deduplicator.shouldAnnounce("  Error: Disk read failed  ", at: 10.99))

        // Different message announces immediately.
        XCTAssertTrue(deduplicator.shouldAnnounce("Warning: Live sync failed", at: 10.5))

        // Same message announces again once the dedup window elapses.
        XCTAssertTrue(deduplicator.shouldAnnounce("Error: Disk read failed", at: 11.0))

        // Reset clears prior history.
        deduplicator.reset()
        XCTAssertTrue(deduplicator.shouldAnnounce("Error: Disk read failed", at: 11.1))
    }

    // MARK: - StateCardContainer, Fund State Cards, Table Wrapping & macOS Grids

    @MainActor
    func testStateCardContainerHeadingAndFundStateCardsCollapseAtAccessibilitySizes() {
        XCTAssertEqual(StateCardContainer<EmptyView>.headingTitle, "Current State")

        let standardSizes: [DynamicTypeSize] = [
            .xSmall, .small, .medium, .large, .xLarge, .xxLarge, .xxxLarge
        ]
        for size in standardSizes {
            XCTAssertEqual(CardGridLayout.effectiveMaxColumns(2, for: size), 2)
        }
        let accessibilitySizes: [DynamicTypeSize] = [
            .accessibility1, .accessibility2, .accessibility3, .accessibility4, .accessibility5
        ]
        for size in accessibilitySizes {
            XCTAssertEqual(CardGridLayout.effectiveMaxColumns(2, for: size), 1)
        }

        let cardWidth: CGFloat = 340
        let proposal = CGSize(width: cardWidth, height: 2_000)

        let closedMetrics = ClosedFundMetrics(
            totalInvestedUsd: 10_000,
            totalReturnedUsd: 12_500,
            totalDividendsUsd: 320,
            totalCashInterestUsd: 180,
            totalExpensesUsd: 45,
            netGainUsd: 2_500,
            returnPct: 0.25,
            apy: 0.18,
            startDate: "2025-01-01",
            endDate: "2026-01-01",
            durationDays: 365
        )
        let activeSummary = Self.makeSampleFundSummary(platform: "coinbase", ticker: "btc", value: 12_500)
        let cashFund = FundData(
            platform: "fidelity",
            ticker: "spaxx",
            config: FundConfig(fund_type: .cash, status: .active, category: .liquidity),
            entries: [
                FundEntry(date: "2026-01-01", value: 10_000, cash: 10_000, action: .DEPOSIT, amount: 10_000),
                FundEntry(date: "2026-03-01", value: 10_080, cash: 10_080, action: .HOLD, amount: nil, cash_interest: 80)
            ]
        )
        let cashSummary = FundSummary(cashFund, asOfDate: "2026-03-10")

        let closedStandard = ClosedFundStateCard(closedMetrics: closedMetrics)
            .fixedSize(horizontal: false, vertical: true)
            .environment(\.dynamicTypeSize, .large)
        let closedAX = ClosedFundStateCard(closedMetrics: closedMetrics)
            .fixedSize(horizontal: false, vertical: true)
            .environment(\.dynamicTypeSize, .accessibility5)

        let activeStandard = ActiveFundStateCard(state: activeSummary.state, summary: activeSummary)
            .fixedSize(horizontal: false, vertical: true)
            .environment(\.dynamicTypeSize, .large)
        let activeAX = ActiveFundStateCard(state: activeSummary.state, summary: activeSummary)
            .fixedSize(horizontal: false, vertical: true)
            .environment(\.dynamicTypeSize, .accessibility5)

        let cashStandard = CashFundStateCard(summary: cashSummary)
            .fixedSize(horizontal: false, vertical: true)
            .environment(\.dynamicTypeSize, .large)
        let cashAX = CashFundStateCard(summary: cashSummary)
            .fixedSize(horizontal: false, vertical: true)
            .environment(\.dynamicTypeSize, .accessibility5)

        #if os(macOS)
        let closedStandardSize = NSHostingController(rootView: closedStandard).sizeThatFits(in: proposal)
        let closedAXSize = NSHostingController(rootView: closedAX).sizeThatFits(in: proposal)
        let activeStandardSize = NSHostingController(rootView: activeStandard).sizeThatFits(in: proposal)
        let activeAXSize = NSHostingController(rootView: activeAX).sizeThatFits(in: proposal)
        let cashStandardSize = NSHostingController(rootView: cashStandard).sizeThatFits(in: proposal)
        let cashAXSize = NSHostingController(rootView: cashAX).sizeThatFits(in: proposal)
        #elseif os(iOS)
        let closedStandardSize = UIHostingController(rootView: closedStandard).sizeThatFits(in: proposal)
        let closedAXSize = UIHostingController(rootView: closedAX).sizeThatFits(in: proposal)
        let activeStandardSize = UIHostingController(rootView: activeStandard).sizeThatFits(in: proposal)
        let activeAXSize = UIHostingController(rootView: activeAX).sizeThatFits(in: proposal)
        let cashStandardSize = UIHostingController(rootView: cashStandard).sizeThatFits(in: proposal)
        let cashAXSize = UIHostingController(rootView: cashAX).sizeThatFits(in: proposal)
        #endif

        XCTAssertLessThanOrEqual(closedAXSize.width, cardWidth + 0.5)
        XCTAssertGreaterThan(closedAXSize.height, closedStandardSize.height)
        XCTAssertLessThanOrEqual(activeAXSize.width, cardWidth + 0.5)
        XCTAssertGreaterThan(activeAXSize.height, activeStandardSize.height)
        XCTAssertLessThanOrEqual(cashAXSize.width, cardWidth + 0.5)
        XCTAssertGreaterThan(cashAXSize.height, cashStandardSize.height)
    }

    @MainActor
    func testDashboardFundTableViewportHeightAndRowWrappingAtAccessibilitySizes() {
        let standardThreeRows = DashboardFundTableView.viewportHeight(
            rowCount: 3,
            scale: 1.5,
            isAccessibilitySize: false
        )
        let axThreeRows = DashboardFundTableView.viewportHeight(
            rowCount: 3,
            scale: 1.5,
            isAccessibilitySize: true
        )
        XCTAssertGreaterThan(
            axThreeRows,
            standardThreeRows,
            "DashboardFundTableView viewport height should expand for multi-line accessibility rows"
        )
        XCTAssertEqual(
            DashboardFundTableView.viewportHeight(rowCount: 1_000, scale: 2.0, isAccessibilitySize: true),
            DashboardFundTableView.maxViewportHeight
        )

        let shortSummary = Self.makeSampleFundSummary(platform: "ibkr", ticker: "btc", value: 100)
        let longSummary = Self.makeSampleFundSummary(
            platform: "interactive brokers institutional wealth management",
            ticker: "btc",
            value: 1_234_567
        )
        let widths: [CGFloat] = [90, 100, 85, 85, 85, 100, 95, 100, 95, 55]
        let proposal = CGSize(width: 1_000, height: 600)

        let shortRow = DashboardFundRowView(summary: shortSummary, scaledWidths: widths, onSelectFund: { _ in })
            .environment(\.dynamicTypeSize, .accessibility5)
        let longRow = DashboardFundRowView(summary: longSummary, scaledWidths: widths, onSelectFund: { _ in })
            .environment(\.dynamicTypeSize, .accessibility5)

        #if os(macOS)
        let shortSize = NSHostingController(rootView: shortRow).sizeThatFits(in: proposal)
        let longSize = NSHostingController(rootView: longRow).sizeThatFits(in: proposal)
        #elseif os(iOS)
        let shortSize = UIHostingController(rootView: shortRow).sizeThatFits(in: proposal)
        let longSize = UIHostingController(rootView: longRow).sizeThatFits(in: proposal)
        #endif

        XCTAssertGreaterThan(
            longSize.height,
            shortSize.height,
            "DashboardFundRowView should wrap long platform labels onto multiple lines at .accessibility5"
        )
    }

    @MainActor
    func testBacktestTransactionRowWrapsLongValuesAtAccessibilitySizes() {
        let smallEntry = BacktestResult.BacktestEntry(
            date: "2025-01-01",
            equity: 10,
            cash: 5,
            fundSize: 15,
            invested: 10,
            totalInvested: 10,
            totalExtracted: 0,
            expectedTarget: 10,
            action: nil,
            amount: 0,
            cashInterest: 0,
            sumCashInterest: 0,
            dividend: 0,
            sumDividends: 0
        )
        let largeEntry = BacktestResult.BacktestEntry(
            date: "2025-01-01",
            equity: 12_345_678,
            cash: 2_345_678,
            fundSize: 14_691_356,
            invested: 10_000_000,
            totalInvested: 10_000_000,
            totalExtracted: 500_000,
            expectedTarget: 11_500_000,
            action: .BUY,
            amount: 1_250_000,
            cashInterest: 12_345,
            sumCashInterest: 234_567,
            dividend: 54_321,
            sumDividends: 987_654
        )
        let proposal = CGSize(width: 1_200, height: 600)

        let smallRow = BacktestTransactionRowView(entry: smallEntry, columnScale: 1.0, isAccessibilitySize: true)
            .environment(\.dynamicTypeSize, .accessibility5)
        let largeRow = BacktestTransactionRowView(entry: largeEntry, columnScale: 1.0, isAccessibilitySize: true)
            .environment(\.dynamicTypeSize, .accessibility5)

        #if os(macOS)
        let smallSize = NSHostingController(rootView: smallRow).sizeThatFits(in: proposal)
        let largeSize = NSHostingController(rootView: largeRow).sizeThatFits(in: proposal)
        #elseif os(iOS)
        let smallSize = UIHostingController(rootView: smallRow).sizeThatFits(in: proposal)
        let largeSize = UIHostingController(rootView: largeRow).sizeThatFits(in: proposal)
        #endif

        XCTAssertGreaterThan(
            largeSize.height,
            smallSize.height,
            "BacktestTransactionRowView should wrap large monetary values instead of truncating at .accessibility5"
        )
    }

    func testMacOSBacktestAndAuditTrailColumnCountsCollapseAtAccessibilitySizes() {
        let standardSizes: [DynamicTypeSize] = [
            .xSmall, .small, .medium, .large, .xLarge, .xxLarge, .xxxLarge
        ]
        for size in standardSizes {
            XCTAssertEqual(BacktestView.macOSMetricsColumnCount(width: 950, dynamicTypeSize: size), 8)
            XCTAssertEqual(BacktestView.macOSMetricsColumnCount(width: 700, dynamicTypeSize: size), 4)
            XCTAssertEqual(BacktestView.macOSMetricsColumnCount(width: 500, dynamicTypeSize: size), 2)
            XCTAssertEqual(AuditTrailView.macOSStatsColumnCount(for: size), 6)
        }

        let accessibilitySizes: [DynamicTypeSize] = [
            .accessibility1, .accessibility2, .accessibility3, .accessibility4, .accessibility5
        ]
        for size in accessibilitySizes {
            XCTAssertEqual(BacktestView.macOSMetricsColumnCount(width: 950, dynamicTypeSize: size), 1)
            XCTAssertEqual(BacktestView.macOSMetricsColumnCount(width: 700, dynamicTypeSize: size), 1)
            XCTAssertEqual(BacktestView.macOSMetricsColumnCount(width: 500, dynamicTypeSize: size), 1)
            XCTAssertEqual(AuditTrailView.macOSStatsColumnCount(for: size), 1)
        }
    }
}
