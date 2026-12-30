#if os(macOS)
import AppKit
import Observation
import SwiftUI
#endif
import Combine
import XCTest
@testable import EscapeMint

final class FormValidationTests: XCTestCase {

    // MARK: - Fund Identity Validation

    func testFundIdentityValidationErrorCoversEmptyAndUnsafeIdentifiers() {
        XCTAssertNotNil(fundIdentityValidationError(platform: "", ticker: ""))
        XCTAssertNotNil(fundIdentityValidationError(platform: "   ", ticker: "tqqq"))
        XCTAssertNotNil(fundIdentityValidationError(platform: "robinhood", ticker: ""))
        XCTAssertNotNil(fundIdentityValidationError(platform: "robin/hood", ticker: "tqqq"))
        XCTAssertNotNil(fundIdentityValidationError(platform: "robinhood", ticker: "tqqq\\x"))
        XCTAssertNil(fundIdentityValidationError(platform: "robinhood", ticker: "TQQQ"))
    }

    func testFundIdentityPreservesDottedTickers() {
        XCTAssertNil(fundIdentityValidationError(platform: "fidelity", ticker: "BRK.B"))
        XCTAssertNil(fundIdentityValidationError(platform: "fidelity", ticker: "brk.b"))
    }

    func testFundIdentityFieldAccessibilityHintCoversEmptyUnsafeAndValidValues() {
        XCTAssertEqual(
            fundIdentityFieldAccessibilityHint(fieldName: "Platform", value: ""),
            "Platform is required."
        )
        XCTAssertEqual(
            fundIdentityFieldAccessibilityHint(fieldName: "Platform", value: " \n\t "),
            "Platform is required."
        )
        XCTAssertEqual(
            fundIdentityFieldAccessibilityHint(fieldName: "Ticker", value: "   "),
            "Ticker is required."
        )
        XCTAssertEqual(
            fundIdentityFieldAccessibilityHint(fieldName: "Platform", value: "robin/hood"),
            "Platform cannot contain slashes or null characters."
        )
        XCTAssertEqual(
            fundIdentityFieldAccessibilityHint(fieldName: "Ticker", value: "tqqq\\x"),
            "Ticker cannot contain slashes or null characters."
        )
        XCTAssertEqual(
            fundIdentityFieldAccessibilityHint(fieldName: "Ticker", value: "tq\0qq"),
            "Ticker cannot contain slashes or null characters."
        )
        XCTAssertEqual(
            fundIdentityFieldAccessibilityHint(fieldName: "Platform", value: "robinhood"),
            ""
        )
        XCTAssertEqual(
            fundIdentityFieldAccessibilityHint(fieldName: "Ticker", value: "BRK.B"),
            ""
        )
    }

    // MARK: - Bounded Integer Validation

    func testBoundedIntegerValidationRejectsOutOfRangeAndAllowsBlanks() {
        // Dollar decimals: 0...8
        XCTAssertNil(numericInputValidationError("", kind: .dollarDecimals))
        XCTAssertNil(numericInputValidationError("   ", kind: .dollarDecimals))
        XCTAssertNil(numericInputValidationError("0", kind: .dollarDecimals))
        XCTAssertNil(numericInputValidationError("2", kind: .dollarDecimals))
        XCTAssertNil(numericInputValidationError("8", kind: .dollarDecimals))
        XCTAssertEqual(
            numericInputValidationError("-1", kind: .dollarDecimals),
            "Enter a whole number from 0 to 8"
        )
        XCTAssertEqual(
            numericInputValidationError("99", kind: .dollarDecimals),
            "Enter a whole number from 0 to 8"
        )
        XCTAssertEqual(numericInputValidationError("2.5", kind: .dollarDecimals), "Not a number")
        XCTAssertFalse(isValidNumericInput("-1", kind: .dollarDecimals))
        XCTAssertFalse(isValidNumericInput("9", kind: .dollarDecimals))

        // Non-negative days (Interval): >= 0 (0 disables scheduled DCA reminders)
        XCTAssertNil(numericInputValidationError("", kind: .nonNegativeDays))
        XCTAssertNil(numericInputValidationError("0", kind: .nonNegativeDays))
        XCTAssertNil(numericInputValidationError("1", kind: .nonNegativeDays))
        XCTAssertNil(numericInputValidationError("7", kind: .nonNegativeDays))
        XCTAssertEqual(numericInputValidationError("-1", kind: .nonNegativeDays), "Must be at least 0")
        XCTAssertEqual(numericInputValidationError("-5", kind: .nonNegativeDays), "Must be at least 0")
        XCTAssertEqual(numericInputValidationError("7.5", kind: .nonNegativeDays), "Not a number")
        XCTAssertEqual(numericInputValidationError("abc", kind: .nonNegativeDays), "Not a number")
        XCTAssertTrue(isValidNumericInput("0", kind: .nonNegativeDays))
        XCTAssertFalse(isValidNumericInput("-5", kind: .nonNegativeDays))

        // Positive days (Moving average): >= 1
        XCTAssertNil(numericInputValidationError("", kind: .positiveDays))
        XCTAssertNil(numericInputValidationError("1", kind: .positiveDays))
        XCTAssertNil(numericInputValidationError("7", kind: .positiveDays))
        XCTAssertNil(numericInputValidationError("200", kind: .positiveDays))
        XCTAssertEqual(numericInputValidationError("0", kind: .positiveDays), "Must be at least 1")
        XCTAssertEqual(numericInputValidationError("-5", kind: .positiveDays), "Must be at least 1")
        XCTAssertEqual(numericInputValidationError("abc", kind: .positiveDays), "Not a number")
        XCTAssertFalse(isValidNumericInput("0", kind: .positiveDays))
        XCTAssertFalse(isValidNumericInput("-5", kind: .positiveDays))
    }

    @MainActor
    func testEditFundPreservesZeroIntervalRoundTrip() async {
        let store = FundDataStore(store: makeIsolatedFundStore())
        await store.loadIfNeeded()

        let zeroIntervalFund = FundData(
            platform: "coinbase",
            ticker: "zero",
            config: FundConfig(
                fund_type: .crypto,
                status: .active,
                target_apy: 0.20,
                interval_days: 0,
                input_min_usd: 100,
                input_mid_usd: 150,
                input_max_usd: 200,
                max_at_pct: -0.25,
                min_profit_usd: 100
            ),
            entries: []
        )
        let added = await store.addFunds([zeroIntervalFund])
        XCTAssertTrue(added)

        let view = EditFundView(fund: zeroIntervalFund, store: store, onSaved: {})
        XCTAssertTrue(view.canSave, "Existing fund with interval_days == 0 must remain editable/saveable")
        XCTAssertEqual(view.updatedConfig().interval_days, 0, "Zero interval_days must round-trip unchanged through Edit Fund")

        var negativeIntervalConfig = zeroIntervalFund.config
        negativeIntervalConfig.interval_days = -3
        let negativeIntervalFund = FundData(
            platform: "coinbase",
            ticker: "neg",
            config: negativeIntervalConfig,
            entries: []
        )
        let invalidView = EditFundView(fund: negativeIntervalFund, store: store, onSaved: {})
        XCTAssertFalse(invalidView.canSave, "Negative interval_days must remain rejected")

        var conflictingConfig = zeroIntervalFund.config
        conflictingConfig.fund_id = "coinbase-other"
        let conflictingFund = FundData(
            platform: "coinbase",
            ticker: "zero",
            config: conflictingConfig,
            entries: []
        )
        let conflictingView = EditFundView(fund: conflictingFund, store: store, onSaved: {})
        XCTAssertFalse(conflictingView.canSave, "Rename conflicts in the store must still block saving")
    }

    // MARK: - Calc Price/Equity Readiness

    func testCanCalcPriceAndEquityRequiresNonHoldAndPositiveInputs() {
        XCTAssertFalse(canCalcPriceAndEquity(action: .HOLD, amount: "100", shares: "2"))
        XCTAssertFalse(canCalcPriceAndEquity(action: .BUY, amount: "", shares: "2"))
        XCTAssertFalse(canCalcPriceAndEquity(action: .BUY, amount: "0", shares: "2"))
        XCTAssertFalse(canCalcPriceAndEquity(action: .BUY, amount: "-100", shares: "2"))
        XCTAssertFalse(canCalcPriceAndEquity(action: .BUY, amount: "100", shares: ""))
        XCTAssertFalse(canCalcPriceAndEquity(action: .BUY, amount: "100", shares: "0"))
        XCTAssertFalse(canCalcPriceAndEquity(action: .SELL, amount: "100", shares: "-2"))
        XCTAssertTrue(canCalcPriceAndEquity(action: .BUY, amount: "100", shares: "2"))
        XCTAssertTrue(canCalcPriceAndEquity(action: .SELL, amount: "=100+50", shares: "3"))
    }

    // MARK: - CreateFundView Category Resolution

    @MainActor
    func testCreateFundResolvedCategoryPreservesManualSelection() {
        XCTAssertEqual(
            CreateFundView.resolvedCategory(current: .volatility, ticker: "BTC", hasManualSelection: false),
            .sov
        )
        XCTAssertEqual(
            CreateFundView.resolvedCategory(current: .yield, ticker: "BTC", hasManualSelection: true),
            .yield
        )
        XCTAssertEqual(
            CreateFundView.resolvedCategory(current: .liquidity, ticker: "TQQQ", hasManualSelection: true),
            .liquidity
        )
    }

    // MARK: - EditEntryView Failure Messages

    @MainActor
    func testEditEntryFailureKindUsesDistinctCopyForDeleteFailure() {
        XCTAssertNotEqual(
            EditEntryView.FailureKind.saveConflict.message,
            EditEntryView.FailureKind.deleteFailed.message
        )
        XCTAssertEqual(EditEntryView.FailureKind.saveConflict.severity, .warning)
        XCTAssertEqual(EditEntryView.FailureKind.deleteFailed.severity, .error)
        XCTAssertTrue(
            EditEntryView.FailureKind.deleteFailed.message.localizedCaseInsensitiveContains("delete")
        )
    }

    @MainActor
    func testEditEntryFailureBannerPrefersFreshStoreErrorOverGenericConflict() {
        let storeWarning = "Wait for the linked cash fund (fakestore-cash) to finish deleting before saving changes."
        let bannerWithStoreError = EditEntryView.failureBannerMessage(
            for: .saveConflict,
            storeError: storeWarning,
            storeSeverity: .warning
        )
        XCTAssertEqual(bannerWithStoreError.message, storeWarning)
        XCTAssertEqual(bannerWithStoreError.severity, .warning)

        let fallbackSaveBanner = EditEntryView.failureBannerMessage(
            for: .saveConflict,
            storeError: nil,
            storeSeverity: .error
        )
        XCTAssertEqual(fallbackSaveBanner.message, EditEntryView.FailureKind.saveConflict.message)
        XCTAssertEqual(fallbackSaveBanner.severity, .warning)

        let fallbackDeleteBanner = EditEntryView.failureBannerMessage(
            for: .deleteFailed,
            storeError: "",
            storeSeverity: .warning
        )
        XCTAssertEqual(fallbackDeleteBanner.message, EditEntryView.FailureKind.deleteFailed.message)
        XCTAssertEqual(fallbackDeleteBanner.severity, .error)
    }

    // MARK: - Segmented Tab Validation

    func testFormTabValidationMarksInactiveInvalidTabsOnly() {
        let validation = FormTabValidation.validate(
            tabs: [
                0: [("2", .integer)],
                1: [("abc", .decimal), ("7", .integer)],
                2: [("100", .decimal)],
            ],
            locale: Locale(identifier: "en_US")
        )

        XCTAssertTrue(validation.hasErrors)
        XCTAssertFalse(validation.hasError(inTab: 0))
        XCTAssertTrue(validation.hasError(inTab: 1))
        XCTAssertFalse(validation.hasError(inTab: 2))

        // Viewing General (tab 0): inactive DCA (tab 1) shows error indicator.
        XCTAssertEqual(validation.tabTitle("General", tab: 0, selectedTab: 0), "General")
        XCTAssertEqual(validation.tabTitle("DCA", tab: 1, selectedTab: 0), "DCA (!)")
        XCTAssertEqual(validation.tabTitle("Options", tab: 2, selectedTab: 0), "Options")

        // Viewing DCA (tab 1): active tab shows inline error, not tab marker.
        XCTAssertEqual(validation.tabTitle("DCA", tab: 1, selectedTab: 1), "DCA")
    }

    func testFormTabValidationIncludesExtraInvalidTabs() {
        let validation = FormTabValidation.validate(
            tabs: [0: [("2", .integer)], 1: [("25", .decimal)]],
            extraInvalidTabs: [0],
            locale: Locale(identifier: "en_US")
        )
        XCTAssertTrue(validation.hasError(inTab: 0))
        XCTAssertEqual(validation.tabTitle("General", tab: 0, selectedTab: 1), "General (!)")
    }

    // MARK: - Signed Numeric Field Sanitization

    func testSanitizeSignedFieldPreservesSubtractionFormulas() {
        XCTAssertEqual(sanitizeSignedFieldInput("10-2", sign: "-"), "10-2")
        XCTAssertEqual(parseFormulaValue(sanitizeSignedFieldInput("10-2", sign: "-")), 8, accuracy: 0.001)
        XCTAssertEqual(sanitizeSignedFieldInput("=10-2", sign: "-"), "=10-2")
        XCTAssertEqual(sanitizeSignedFieldInput("-10+20", sign: "-"), "-10+20")
        XCTAssertEqual(parseFormulaValue(sanitizeSignedFieldInput("-10+20", sign: "-")), 10, accuracy: 0.001)
    }

    func testSanitizeSignedFieldStripsRedundantLeadingMinusOnPlainNumbers() {
        XCTAssertEqual(sanitizeSignedFieldInput("-25", sign: "-"), "25")
        XCTAssertEqual(sanitizeSignedFieldInput("-", sign: "-"), "")
        XCTAssertEqual(sanitizeSignedFieldInput(" -12.50", sign: "-"), " 12.50")
        XCTAssertEqual(sanitizeSignedFieldInput("-50", sign: nil), "-50")
    }

    // MARK: - Guided Wizard Per-Step Validation

    func testGuidedStepValidationScopesToActiveStep() {
        // Invalid Step 3 field ("bad") must not block Step 1 or Step 2 Next.
        XCTAssertTrue(guidedStepNumbersAreValid(
            step: 1,
            equityInput: .direct,
            enteredEquity: "1000",
            sharesForDca: "",
            actualAmount: "bad-step2",
            actualShares: "",
            equityBeforeOverride: "",
            equityAfterOverride: "",
            dividend: "",
            marginAvailable: "",
            marginBorrowed: "",
            cashInterest: "",
            fee: "bad-step3",
            locale: Locale(identifier: "en_US")
        ))

        XCTAssertTrue(guidedStepNumbersAreValid(
            step: 2,
            equityInput: .direct,
            enteredEquity: "1000",
            sharesForDca: "",
            actualAmount: "150",
            actualShares: "bad-unused-in-direct",
            equityBeforeOverride: "",
            equityAfterOverride: "",
            dividend: "",
            marginAvailable: "",
            marginBorrowed: "",
            cashInterest: "",
            fee: "bad-step3",
            locale: Locale(identifier: "en_US")
        ))

        // Shares-price mode validates actualShares on Step 2.
        XCTAssertFalse(guidedStepNumbersAreValid(
            step: 2,
            equityInput: .shares_price,
            enteredEquity: "",
            sharesForDca: "2.5",
            actualAmount: "150",
            actualShares: "bad",
            equityBeforeOverride: "",
            equityAfterOverride: "",
            dividend: "",
            marginAvailable: "",
            marginBorrowed: "",
            cashInterest: "",
            fee: "",
            locale: Locale(identifier: "en_US")
        ))

        // Step 3 validates all fields before saving.
        XCTAssertFalse(guidedStepNumbersAreValid(
            step: 3,
            equityInput: .direct,
            enteredEquity: "1000",
            sharesForDca: "",
            actualAmount: "150",
            actualShares: "",
            equityBeforeOverride: "1000",
            equityAfterOverride: "1150",
            dividend: "",
            marginAvailable: "",
            marginBorrowed: "",
            cashInterest: "",
            fee: "bad-step3",
            locale: Locale(identifier: "en_US")
        ))
    }

    func testFormulaInputValidationErrorEnforcesNonNegativeValuesAndFormulas() {
        let enUS = Locale(identifier: "en_US")

        // Blank, zero, and positive values are valid.
        XCTAssertNil(formulaInputValidationError("", allowNegative: false, locale: enUS))
        XCTAssertNil(formulaInputValidationError("   ", allowNegative: false, locale: enUS))
        XCTAssertNil(formulaInputValidationError("0", allowNegative: false, locale: enUS))
        XCTAssertNil(formulaInputValidationError("=50-50", allowNegative: false, locale: enUS))
        XCTAssertNil(formulaInputValidationError("=100+25", allowNegative: false, locale: enUS))
        XCTAssertTrue(isValidNonNegativeFormulaInput("125.50", locale: enUS))

        // Negative numbers and negative formulas fail when allowNegative is false.
        XCTAssertEqual(formulaInputValidationError("-50", allowNegative: false, locale: enUS), "Cannot be negative")
        XCTAssertEqual(formulaInputValidationError("=10-50", allowNegative: false, locale: enUS), "Cannot be negative")
        XCTAssertEqual(formulaInputValidationError("100-250", allowNegative: false, locale: enUS), "Cannot be negative")
        XCTAssertFalse(isValidNonNegativeFormulaInput("-1", locale: enUS))
        XCTAssertFalse(isValidNonNegativeFormulaInput("=10-50", locale: enUS))

        // Signed fields still allow negative values and formulas.
        XCTAssertNil(formulaInputValidationError("-50", allowNegative: true, locale: enUS))
        XCTAssertNil(formulaInputValidationError("=10-50", allowNegative: true, locale: enUS))

        // Invalid syntax reports syntax error regardless of allowNegative.
        XCTAssertEqual(formulaInputValidationError("abc", allowNegative: false, locale: enUS), "Check number")
        XCTAssertEqual(formulaInputValidationError("abc", allowNegative: true, locale: enUS), "Check number")
    }

    func testGuidedStepValidationRejectsNegativeTradeAmountsAndEquity() {
        let enUS = Locale(identifier: "en_US")

        // Step 1 rejects negative equity and negative formula equity.
        XCTAssertFalse(guidedStepNumbersAreValid(
            step: 1,
            equityInput: .direct,
            enteredEquity: "-10",
            sharesForDca: "",
            actualAmount: "",
            actualShares: "",
            equityBeforeOverride: "",
            equityAfterOverride: "",
            dividend: "",
            marginAvailable: "",
            marginBorrowed: "",
            cashInterest: "",
            fee: "",
            isCash: false,
            action: .BUY,
            locale: enUS
        ))
        XCTAssertFalse(guidedStepNumbersAreValid(
            step: 1,
            equityInput: .direct,
            enteredEquity: "=10-50",
            sharesForDca: "",
            actualAmount: "",
            actualShares: "",
            equityBeforeOverride: "",
            equityAfterOverride: "",
            dividend: "",
            marginAvailable: "",
            marginBorrowed: "",
            cashInterest: "",
            fee: "",
            isCash: false,
            action: .BUY,
            locale: enUS
        ))

        // Step 2 rejects negative trading amounts on BUY/SELL, ignores disabled amount on HOLD, and allows signed cash amounts.
        XCTAssertFalse(guidedStepNumbersAreValid(
            step: 2,
            equityInput: .direct,
            enteredEquity: "1000",
            sharesForDca: "",
            actualAmount: "=10-50",
            actualShares: "",
            equityBeforeOverride: "",
            equityAfterOverride: "",
            dividend: "",
            marginAvailable: "",
            marginBorrowed: "",
            cashInterest: "",
            fee: "",
            isCash: false,
            action: .BUY,
            locale: enUS
        ))
        XCTAssertTrue(guidedStepNumbersAreValid(
            step: 2,
            equityInput: .direct,
            enteredEquity: "1000",
            sharesForDca: "",
            actualAmount: "-50",
            actualShares: "",
            equityBeforeOverride: "",
            equityAfterOverride: "",
            dividend: "",
            marginAvailable: "",
            marginBorrowed: "",
            cashInterest: "",
            fee: "",
            isCash: false,
            action: .HOLD,
            locale: enUS
        ))
        XCTAssertTrue(guidedStepNumbersAreValid(
            step: 2,
            equityInput: .direct,
            enteredEquity: "500",
            sharesForDca: "",
            actualAmount: "-50",
            actualShares: "",
            equityBeforeOverride: "",
            equityAfterOverride: "",
            dividend: "",
            marginAvailable: "",
            marginBorrowed: "",
            cashInterest: "",
            fee: "",
            isCash: true,
            action: .WITHDRAW,
            locale: enUS
        ))

        // Step 3 rejects negative trading amount, negative equityBefore, and negative equityAfter.
        XCTAssertFalse(guidedStepNumbersAreValid(
            step: 3,
            equityInput: .direct,
            enteredEquity: "1000",
            sharesForDca: "",
            actualAmount: "-150",
            actualShares: "",
            equityBeforeOverride: "1000",
            equityAfterOverride: "1150",
            dividend: "",
            marginAvailable: "",
            marginBorrowed: "",
            cashInterest: "",
            fee: "",
            isCash: false,
            action: .BUY,
            locale: enUS
        ))
        XCTAssertFalse(guidedStepNumbersAreValid(
            step: 3,
            equityInput: .direct,
            enteredEquity: "1000",
            sharesForDca: "",
            actualAmount: "150",
            actualShares: "",
            equityBeforeOverride: "1000",
            equityAfterOverride: "-20",
            dividend: "",
            marginAvailable: "",
            marginBorrowed: "",
            cashInterest: "",
            fee: "",
            isCash: false,
            action: .SELL,
            locale: enUS
        ))
    }

    func testGuidedStepValidationSkipsTradeFieldsOnHold() {
        let locale = Locale(identifier: "en_US")

        // Step 2: HOLD ignores invalid actualAmount and actualShares (even in shares-price mode).
        XCTAssertTrue(guidedStepNumbersAreValid(
            step: 2,
            equityInput: .shares_price,
            enteredEquity: "",
            sharesForDca: "2.5",
            actualAmount: "bad-amount",
            actualShares: "bad-shares",
            equityBeforeOverride: "",
            equityAfterOverride: "",
            dividend: "",
            marginAvailable: "",
            marginBorrowed: "",
            cashInterest: "",
            fee: "",
            action: .HOLD,
            locale: locale
        ))

        // Step 2: Switching back to BUY re-enables validation of actualAmount and actualShares.
        XCTAssertFalse(guidedStepNumbersAreValid(
            step: 2,
            equityInput: .shares_price,
            enteredEquity: "",
            sharesForDca: "2.5",
            actualAmount: "bad-amount",
            actualShares: "bad-shares",
            equityBeforeOverride: "",
            equityAfterOverride: "",
            dividend: "",
            marginAvailable: "",
            marginBorrowed: "",
            cashInterest: "",
            fee: "",
            action: .BUY,
            locale: locale
        ))

        // Step 3: HOLD ignores invalid actualAmount, actualShares, and equityAfterOverride.
        XCTAssertTrue(guidedStepNumbersAreValid(
            step: 3,
            equityInput: .shares_price,
            enteredEquity: "1000",
            sharesForDca: "2.5",
            actualAmount: "bad-amount",
            actualShares: "bad-shares",
            equityBeforeOverride: "1000",
            equityAfterOverride: "bad-after",
            dividend: "",
            marginAvailable: "",
            marginBorrowed: "",
            cashInterest: "",
            fee: "",
            action: .HOLD,
            locale: locale
        ))

        // Step 3: HOLD still validates non-trade fields such as fee.
        XCTAssertFalse(guidedStepNumbersAreValid(
            step: 3,
            equityInput: .direct,
            enteredEquity: "1000",
            sharesForDca: "",
            actualAmount: "bad-amount",
            actualShares: "bad-shares",
            equityBeforeOverride: "1000",
            equityAfterOverride: "bad-after",
            dividend: "",
            marginAvailable: "",
            marginBorrowed: "",
            cashInterest: "",
            fee: "bad-fee",
            action: .HOLD,
            locale: locale
        ))

        // Step 3: BUY rejects invalid equityAfterOverride.
        XCTAssertFalse(guidedStepNumbersAreValid(
            step: 3,
            equityInput: .direct,
            enteredEquity: "1000",
            sharesForDca: "",
            actualAmount: "150",
            actualShares: "",
            equityBeforeOverride: "1000",
            equityAfterOverride: "bad-after",
            dividend: "",
            marginAvailable: "",
            marginBorrowed: "",
            cashInterest: "",
            fee: "",
            action: .BUY,
            locale: locale
        ))
    }

    @MainActor
    func testHoldGatingAllowsSaveAndStepNavigationAcrossTradingAndCashFlows() throws {
        // 1. Guided trading fund (shares_price mode): HOLD ignores invalid amount, shares, equityAfter.
        let cryptoConfig = FundConfig(
            fund_type: .crypto,
            status: .active,
            target_apy: 0.25,
            interval_days: 7,
            input_min_usd: 100,
            input_mid_usd: 150,
            input_max_usd: 200,
            max_at_pct: -0.25,
            min_profit_usd: 100,
            equity_input: .shares_price
        )
        let cryptoFund = FundData(
            platform: "coinbase",
            ticker: "sol",
            config: cryptoConfig,
            entries: [FundEntry(date: "2026-01-01", value: 1000, action: .BUY, amount: 1000, shares: 10, price: 100)]
        )
        let guidedTrading = EntryFormModel.forCreate(fund: cryptoFund, startInQuickLayout: false)
        guidedTrading.sharesForDca = "2"
        guidedTrading.advanceGuidedStep()
        XCTAssertEqual(guidedTrading.step, 2)

        guidedTrading.action = .BUY
        guidedTrading.amount = "bad-amt"
        guidedTrading.shares = "bad-shares"
        XCTAssertFalse(guidedTrading.currentStepNumbersValid)
        XCTAssertFalse(guidedTrading.canSave)

        // Switch to HOLD: Next and Save become enabled while preserving typed text.
        guidedTrading.action = .HOLD
        XCTAssertEqual(guidedTrading.amount, "bad-amt")
        XCTAssertEqual(guidedTrading.shares, "bad-shares")
        XCTAssertTrue(guidedTrading.currentStepNumbersValid)
        guidedTrading.advanceGuidedStep()
        XCTAssertEqual(guidedTrading.step, 3)
        guidedTrading.equityAfter = "bad-after"
        XCTAssertTrue(guidedTrading.currentStepNumbersValid)
        XCTAssertTrue(guidedTrading.canSave)
        let holdGuidedEntry = try XCTUnwrap(guidedTrading.buildNewEntry())
        XCTAssertEqual(holdGuidedEntry.action, .HOLD)
        XCTAssertNil(holdGuidedEntry.amount)
        XCTAssertNil(holdGuidedEntry.shares)
        XCTAssertEqual(holdGuidedEntry.price ?? 0, guidedTrading.roundCurrency(guidedTrading.derivedPrice), accuracy: 0.001)

        // Toggle back to BUY: preserved invalid text blocks Save again.
        guidedTrading.action = .BUY
        XCTAssertFalse(guidedTrading.currentStepNumbersValid)
        XCTAssertFalse(guidedTrading.canSave)

        // 2. Quick trading fund: HOLD ignores disabled Amount ($).
        let stockFund = FundData(
            platform: "robinhood",
            ticker: "tqqq",
            config: FundConfig(fund_type: .stock, status: .active),
            entries: [FundEntry(date: "2026-01-01", value: 1000, action: .BUY, amount: 100)]
        )
        let quickTrading = EntryFormModel.forCreate(fund: stockFund, startInQuickLayout: true)
        quickTrading.equity = "1050"
        quickTrading.action = .BUY
        quickTrading.amount = "bad-amt"
        XCTAssertFalse(quickTrading.canSave)

        quickTrading.action = .HOLD
        XCTAssertTrue(quickTrading.canSave)
        let quickHoldEntry = try XCTUnwrap(quickTrading.buildNewEntry())
        XCTAssertEqual(quickHoldEntry.action, .HOLD)
        XCTAssertNil(quickHoldEntry.amount)

        quickTrading.action = .BUY
        XCTAssertEqual(quickTrading.amount, "bad-amt")
        XCTAssertFalse(quickTrading.canSave)

        // 3. Edit trading fund: HOLD ignores disabled Amount ($), and original HOLD keeps deliberate amount.
        let buyEntry = FundEntry(date: "2026-01-01", value: 1000, action: .BUY, amount: 100)
        let editFromBuy = EntryFormModel.forEdit(
            entry: buyEntry,
            entryIndex: 0,
            fundId: "robinhood-tqqq",
            fundType: .stock,
            fundConfig: FundConfig(fund_type: .stock)
        )
        editFromBuy.amount = "bad-amt"
        XCTAssertFalse(editFromBuy.canSave)
        editFromBuy.action = .HOLD
        XCTAssertTrue(editFromBuy.canSave)
        let editedToHold = try XCTUnwrap(editFromBuy.buildEditedEntry())
        XCTAssertEqual(editedToHold.action, .HOLD)
        XCTAssertNil(editedToHold.amount)
        editFromBuy.action = .BUY
        XCTAssertFalse(editFromBuy.canSave)

        let originalHoldEntry = FundEntry(date: "2026-01-01", value: 1000, action: .HOLD, amount: 250)
        let editOriginalHold = EntryFormModel.forEdit(
            entry: originalHoldEntry,
            entryIndex: 0,
            fundId: "robinhood-tqqq",
            fundType: .stock,
            fundConfig: FundConfig(fund_type: .stock)
        )
        XCTAssertTrue(editOriginalHold.canSave)
        let preservedHold = try XCTUnwrap(editOriginalHold.buildEditedEntry())
        XCTAssertEqual(preservedHold.action, .HOLD)
        XCTAssertEqual(preservedHold.amount ?? 0, 250, accuracy: 0.001)

        // 4. Guided cash fund: HOLD ignores disabled Amount ($) and hidden Equity after ($).
        let cashFund = FundData(
            platform: "robinhood",
            ticker: "cash",
            config: FundConfig(fund_type: .cash, status: .active),
            entries: [FundEntry(date: "2026-01-01", value: 500, cash: 500, action: .DEPOSIT, amount: 500)]
        )
        let guidedCash = EntryFormModel.forCreate(fund: cashFund, startInQuickLayout: false)
        guidedCash.equity = "500"
        guidedCash.advanceGuidedStep()
        XCTAssertEqual(guidedCash.step, 2)
        guidedCash.action = .DEPOSIT
        guidedCash.amount = "bad-cash"
        XCTAssertFalse(guidedCash.currentStepNumbersValid)
        XCTAssertFalse(guidedCash.canSave)

        guidedCash.action = .HOLD
        XCTAssertTrue(guidedCash.currentStepNumbersValid)
        guidedCash.advanceGuidedStep()
        XCTAssertEqual(guidedCash.step, 3)
        guidedCash.equityAfter = "bad-after"
        XCTAssertTrue(guidedCash.currentStepNumbersValid)
        XCTAssertTrue(guidedCash.canSave)

        guidedCash.action = .DEPOSIT
        XCTAssertFalse(guidedCash.currentStepNumbersValid)
        XCTAssertFalse(guidedCash.canSave)
    }

    @MainActor
    func testEditHoldToggleToBuyAndBackPreservesExactOriginalAmount() throws {
        let cases: [(Double, String)] = [
            (-25, "signed negative"),
            (250, "positive"),
            (-25.125, "signed negative with extra precision"),
            (250.3456, "positive with extra precision"),
        ]

        for (originalAmount, label) in cases {
            let entry = FundEntry(
                date: "2026-01-01",
                value: 1000,
                action: .HOLD,
                amount: originalAmount,
                notes: "Original"
            )
            let model = EntryFormModel.forEdit(
                entry: entry,
                entryIndex: 0,
                fundId: "robinhood-tqqq",
                fundType: .stock,
                fundConfig: FundConfig(fund_type: .stock, dollar_decimals: 2)
            )

            // Toggle HOLD -> BUY, type invalid text, return to HOLD: exact original.amount is preserved.
            model.action = .BUY
            model.amount = "bad-amt"
            XCTAssertFalse(model.canSave, "Invalid BUY amount must block Save (\(label))")
            XCTAssertNil(model.buildEditedEntry(), "Invalid BUY edit must not build (\(label))")

            model.action = .HOLD
            model.notes = "Updated after invalid"
            XCTAssertEqual(model.amount, "bad-amt", "Stale text stays preserved for toggle-back (\(label))")
            XCTAssertTrue(model.canSave, "Disabled HOLD amount must not block Save (\(label))")
            let afterInvalid = try XCTUnwrap(model.buildEditedEntry())
            XCTAssertEqual(afterInvalid.action, .HOLD)
            XCTAssertEqual(afterInvalid.amount, originalAmount, "Exact original.amount must survive invalid stale text (\(label))")
            XCTAssertEqual(afterInvalid.notes, "Updated after invalid")

            // Toggle HOLD -> BUY, type valid stale number "999", return to HOLD: exact original.amount is preserved.
            model.action = .BUY
            model.amount = "999"
            XCTAssertTrue(model.canSave)

            model.action = .HOLD
            model.notes = "Updated after 999"
            XCTAssertEqual(model.amount, "999")
            XCTAssertTrue(model.canSave)
            let afterStaleValid = try XCTUnwrap(model.buildEditedEntry())
            XCTAssertEqual(afterStaleValid.action, .HOLD)
            XCTAssertEqual(afterStaleValid.amount, originalAmount, "Exact original.amount must survive stale 999 (\(label))")
            XCTAssertEqual(afterStaleValid.notes, "Updated after 999")
        }

        // Explicit amountOverride on HOLD still applies valid overrides and rejects invalid overrides.
        let overrideEntry = FundEntry(date: "2026-01-01", value: 1000, action: .HOLD, amount: -25)
        let overrideModel = EntryFormModel.forEdit(
            entry: overrideEntry,
            entryIndex: 0,
            fundId: "robinhood-tqqq",
            fundType: .stock,
            fundConfig: FundConfig(fund_type: .stock)
        )
        XCTAssertNil(overrideModel.buildEditedEntry(amountOverride: "bad-amt"))
        let savedOverride = try XCTUnwrap(overrideModel.buildEditedEntry(amountOverride: "-25", notesOverride: "Override"))
        XCTAssertEqual(savedOverride.action, .HOLD)
        XCTAssertEqual(savedOverride.amount, -25)
        XCTAssertEqual(savedOverride.notes, "Override")
    }

    @MainActor
    func testFormValidationBannerAnnouncementMessageFormatsItems() {
        let emptyBanner = FormValidationBanner(message: nil, actionTitle: "Expand Optional") {}
        XCTAssertNil(emptyBanner.announcementMessage)

        let singleBanner = FormValidationBanner(
            message: "Optional section has invalid values: Fee ($).",
            actionTitle: "Expand Optional"
        ) {}
        XCTAssertEqual(
            singleBanner.announcementMessage,
            "Optional section has invalid values: Fee ($)."
        )

        let multiBanner = FormValidationBanner(
            issues: [
                TabValidationIssue(tabIndex: 0, tabName: "DCA", message: "DCA tab has invalid values: Min ($)."),
                TabValidationIssue(tabIndex: 1, tabName: "Options", message: "Options tab has invalid values: Min profit ($)."),
            ]
        ) { _ in }
        XCTAssertEqual(
            multiBanner.announcementMessage,
            "DCA tab has invalid values: Min ($). Options tab has invalid values: Min profit ($)."
        )

        let cardBanner = FormValidationBanner(
            messages: ["  Platform is required.  ", "", "DCA Strategy has invalid values: Min ($)."],
            style: .card
        )
        XCTAssertEqual(cardBanner.style, .card)
        XCTAssertEqual(cardBanner.items.count, 2)
        XCTAssertNil(cardBanner.items[0].actionTitle)
        XCTAssertNil(cardBanner.items[1].actionTitle)
        XCTAssertEqual(
            cardBanner.announcementMessage,
            "Platform is required. DCA Strategy has invalid values: Min ($)."
        )

        let silentCardBanner = FormValidationBanner(
            messages: ["Platform is required.", "DCA Strategy has invalid values: Min ($)."],
            style: .card,
            announceChanges: false
        )
        XCTAssertEqual(silentCardBanner.style, .card)
        XCTAssertFalse(silentCardBanner.announceChanges)
        XCTAssertEqual(silentCardBanner.items.count, 2)
        XCTAssertNil(silentCardBanner.announcementMessage)

        let emptyCardBanner = FormValidationBanner(messages: ["", "   "], style: .card)
        XCTAssertTrue(emptyCardBanner.items.isEmpty)
        XCTAssertNil(emptyCardBanner.announcementMessage)
    }

    func testNumericFieldRowResolvedValidationErrorRespectsFallbackSetting() {
        let enUS = Locale(identifier: "en_US")

        // Default mode falls back to formulaInputValidationError when externalError is nil.
        XCTAssertEqual(
            NumericFieldRow.resolvedValidationError(text: "-10", allowNegative: false, locale: enUS),
            "Cannot be negative"
        )
        XCTAssertEqual(
            NumericFieldRow.resolvedValidationError(
                text: "-10",
                allowNegative: false,
                externalError: "Must be greater than 0",
                locale: enUS
            ),
            "Must be greater than 0"
        )

        // External-only mode (used by derivatives rows) never falls back to raw formula validation.
        XCTAssertNil(
            NumericFieldRow.resolvedValidationError(
                text: "-10",
                allowNegative: false,
                externalError: nil,
                fallbackToFormulaValidation: false,
                locale: enUS
            )
        )
        XCTAssertNil(
            NumericFieldRow.resolvedValidationError(
                text: "-0.001",
                allowNegative: false,
                externalError: nil,
                fallbackToFormulaValidation: false,
                locale: enUS
            )
        )
        XCTAssertEqual(
            NumericFieldRow.resolvedValidationError(
                text: "-10",
                externalError: "Cannot be negative",
                fallbackToFormulaValidation: false,
                locale: enUS
            ),
            "Cannot be negative"
        )
    }

    @MainActor
    func testCreateFundViewBlockingValidationMessagesCoverMissingIdentity() {
        let view = CreateFundView(onCreated: { _ in })
        XCTAssertEqual(view.blockingValidationMessages, ["Enter a platform and ticker."])
    }

    // MARK: - Two-Tier Form Validation Feedback

    func testFormValidationTierResolvesUntouchedBlankAsGuidanceAndEditedOrInvalidAsError() {
        XCTAssertEqual(
            FormValidationTier.resolve(isBlank: true, hasInteracted: false),
            .guidance
        )
        XCTAssertEqual(FormValidationTier.guidance.systemImage, "info.circle")
        XCTAssertEqual(FormValidationTier.guidance.filledSystemImage, "info.circle")

        XCTAssertEqual(
            FormValidationTier.resolve(isBlank: true, hasInteracted: true),
            .error
        )
        XCTAssertEqual(
            FormValidationTier.resolve(isBlank: false, hasInteracted: false),
            .error
        )
        XCTAssertEqual(
            FormValidationTier.resolve(isBlank: true, hasInteracted: false, isConflictOrInvalidFormat: true),
            .error
        )
        XCTAssertEqual(FormValidationTier.error.systemImage, "exclamationmark.triangle")
        XCTAssertEqual(FormValidationTier.error.filledSystemImage, "exclamationmark.triangle.fill")
    }

    @MainActor
    func testCreateFundViewSeparatesUntouchedIdentityGuidanceFromMacBannerErrors() {
        // Blank untouched form: calm inline guidance, no macOS red banner, Create button still disabled with reason.
        let blankView = CreateFundView(onCreated: { _ in })
        XCTAssertEqual(blankView.identityValidationTier, .guidance)
        XCTAssertTrue(blankView.bannerValidationMessages.isEmpty)
        XCTAssertEqual(blankView.createDisabledReason, "Enter a platform and ticker.")

        // Prefilled valid platform with untouched blank ticker also stays in Tier 1 guidance.
        let prefilledPlatformView = CreateFundView(initialPlatform: "robinhood", onCreated: { _ in })
        XCTAssertEqual(prefilledPlatformView.identityValidationTier, .guidance)
        XCTAssertTrue(prefilledPlatformView.bannerValidationMessages.isEmpty)
        XCTAssertEqual(prefilledPlatformView.createDisabledReason, "Ticker is required.")

        // Unsafe characters immediately escalate to Tier 2 error and surface in the banner.
        let unsafePlatformView = CreateFundView(initialPlatform: "robin/hood", onCreated: { _ in })
        XCTAssertEqual(unsafePlatformView.identityValidationTier, .error)
        XCTAssertEqual(unsafePlatformView.bannerValidationMessages, ["Ticker is required."])

        // Post-edit blank identity fields escalate to Tier 2 error.
        XCTAssertEqual(
            CreateFundView.identityValidationTier(platform: "", ticker: "", hasEditedIdentity: false),
            .guidance
        )
        XCTAssertEqual(
            CreateFundView.identityValidationTier(platform: "", ticker: "", hasEditedIdentity: true),
            .error
        )
        XCTAssertEqual(
            CreateFundView.identityValidationTier(platform: "robinhood", ticker: "", hasEditedIdentity: true),
            .error
        )
        XCTAssertEqual(
            CreateFundView.identityValidationTier(platform: "robin/hood", ticker: "TQQQ", hasEditedIdentity: false),
            .error
        )
    }

    @MainActor
    func testBigDollarInputTwoTierValidationHandlesUntouchedBlankBlurredAndInvalidStates() {
        let label = "Shares for $150.00"
        let missingShares = "Enter the number of shares to continue."

        // Initial untouched blank sharesForDca: Tier 1 guidance, no red border, no spoken error announcement.
        let untouched = BigDollarInput.resolveValidation(
            text: "",
            externalError: missingShares,
            hasInteracted: false
        )
        XCTAssertEqual(untouched.message, missingShares)
        XCTAssertEqual(untouched.tier, .guidance)
        XCTAssertFalse(untouched.showsErrorBorder)
        XCTAssertNil(untouched.announcementMessage(accessibilityLabel: label))

        // Focused-and-blurred or cleared after interaction: Tier 2 error with border and announcement.
        let blurredBlank = BigDollarInput.resolveValidation(
            text: "",
            externalError: missingShares,
            hasInteracted: true
        )
        XCTAssertEqual(blurredBlank.message, missingShares)
        XCTAssertEqual(blurredBlank.tier, .error)
        XCTAssertTrue(blurredBlank.showsErrorBorder)
        XCTAssertEqual(
            blurredBlank.announcementMessage(accessibilityLabel: label),
            "\(label): \(missingShares)"
        )

        // Entering 0: Tier 2 error with border even regardless of focus blur.
        let zeroShares = BigDollarInput.resolveValidation(
            text: "0",
            externalError: "Enter a share count greater than 0 to continue.",
            hasInteracted: true
        )
        XCTAssertEqual(zeroShares.tier, .error)
        XCTAssertTrue(zeroShares.showsErrorBorder)

        // Entering non-numeric text: Tier 2 error with border.
        let invalidText = BigDollarInput.resolveValidation(
            text: "abc",
            externalError: "Enter a valid number of shares to continue.",
            hasInteracted: true
        )
        XCTAssertEqual(invalidText.tier, .error)
        XCTAssertTrue(invalidText.showsErrorBorder)

        // Valid share count clears caption and border.
        let valid = BigDollarInput.resolveValidation(
            text: "2.5",
            externalError: nil,
            hasInteracted: true
        )
        XCTAssertNil(valid.message)
        XCTAssertNil(valid.tier)
        XCTAssertFalse(valid.showsErrorBorder)
        XCTAssertNil(valid.announcementMessage(accessibilityLabel: label))
    }

    @MainActor
    func testEditFundViewSaveDisabledReasonPriorityOrder() async {
        let store = FundDataStore(store: makeIsolatedFundStore())
        await store.loadIfNeeded()

        let existingFund = FundData(
            platform: "coinbase",
            ticker: "btc",
            config: FundConfig(
                fund_type: .crypto,
                status: .active,
                target_apy: 0.20,
                interval_days: 7,
                input_min_usd: 100,
                input_mid_usd: 150,
                input_max_usd: 200,
                max_at_pct: -0.25,
                min_profit_usd: 100
            ),
            entries: []
        )
        let added = await store.addFunds([existingFund])
        XCTAssertTrue(added)

        let view = EditFundView(fund: existingFund, store: store, onSaved: {})
        XCTAssertTrue(view.canSave)
        XCTAssertNil(view.saveDisabledReason)

        // 1. Active rename takes highest priority even when numeric fields are invalid.
        var badAllTabs = FundFormFields(from: existingFund)
        badAllTabs.targetApy = "bad"
        badAllTabs.minProfit = "bad"
        XCTAssertEqual(
            view.saveDisabledReason(isRenamingFund: true, fields: badAllTabs, dollarDecimals: "99"),
            "Fund rename in progress."
        )

        // 2. Identity conflict takes priority over numeric tab errors, while active rename still beats identity conflict.
        var conflictingConfig = existingFund.config
        conflictingConfig.fund_id = "coinbase-other"
        let conflictingFund = FundData(
            platform: "coinbase",
            ticker: "btc",
            config: conflictingConfig,
            entries: []
        )
        let conflictingView = EditFundView(fund: conflictingFund, store: store, onSaved: {})
        XCTAssertEqual(
            conflictingView.saveDisabledReason(isRenamingFund: true, fields: badAllTabs, dollarDecimals: "99"),
            "Fund rename in progress."
        )
        let identityReason = conflictingView.saveDisabledReason(
            isRenamingFund: false,
            fields: badAllTabs,
            dollarDecimals: "99"
        )
        XCTAssertNotNil(identityReason)
        XCTAssertNotEqual(identityReason, "Fix invalid or missing fields to save.")
        XCTAssertFalse(identityReason?.hasPrefix("General tab") ?? true)

        // 3. Invalid General tab field takes priority over DCA and Options tabs.
        XCTAssertEqual(
            view.saveDisabledReason(isRenamingFund: false, fields: badAllTabs, dollarDecimals: "99"),
            "General tab has invalid values: Dollar decimals."
        )

        // 4. Invalid DCA tab field takes priority over Options tab.
        XCTAssertEqual(
            view.saveDisabledReason(isRenamingFund: false, fields: badAllTabs, dollarDecimals: "2"),
            "DCA tab has invalid values: Target APY."
        )

        // 5. Invalid Options tab field is reported when General and DCA are valid.
        var badOptionsOnly = FundFormFields(from: existingFund)
        badOptionsOnly.minProfit = "bad"
        XCTAssertEqual(
            view.saveDisabledReason(isRenamingFund: false, fields: badOptionsOnly, dollarDecimals: "2"),
            "Options tab has invalid values: Min profit."
        )

        // 6. Cash fund reports specific invalid General/Cash fields without trading tab labels.
        let cashFund = FundData(
            platform: "robinhood",
            ticker: "cash",
            config: FundConfig(fund_type: .cash, status: .active, cash_apy: 0.04),
            entries: []
        )
        let cashView = EditFundView(fund: cashFund, store: store, onSaved: {})
        var badCashFields = FundFormFields(from: cashFund)
        badCashFields.cashApy = "bad"
        XCTAssertEqual(
            cashView.saveDisabledReason(isRenamingFund: false, fields: badCashFields, dollarDecimals: "99"),
            "Invalid values: Dollar decimals, Cash APY."
        )
    }

    // MARK: - CreateFundView Stock Defaults

    @MainActor
    func testCreateFundViewDefaultsManageCashToStockDefault() {
        let view = CreateFundView(onCreated: { _ in })
        XCTAssertEqual(view.manageCash, fundTypeDefaults[.stock]?.manage_cash ?? true)
        XCTAssertTrue(view.manageCash)
    }

    @MainActor
    func testCreateFundResolvedTickerForFundTypeChange() {
        // Empty ticker auto-fills "cash" when switching to .cash
        let autoFilled = CreateFundView.resolvedTickerForFundTypeChange(
            currentTicker: "",
            newType: .cash,
            wasAutoFilledCash: false
        )
        XCTAssertEqual(autoFilled.ticker, "cash")
        XCTAssertTrue(autoFilled.isAutoFilledCash)

        // Switching away from .cash clears an untouched auto-filled "cash" ticker
        let cleared = CreateFundView.resolvedTickerForFundTypeChange(
            currentTicker: "cash",
            newType: .stock,
            wasAutoFilledCash: true
        )
        XCTAssertEqual(cleared.ticker, "")
        XCTAssertFalse(cleared.isAutoFilledCash)

        // User-typed ticker is never overwritten when switching to .cash
        let preservedOnCash = CreateFundView.resolvedTickerForFundTypeChange(
            currentTicker: "HYSA",
            newType: .cash,
            wasAutoFilledCash: false
        )
        XCTAssertEqual(preservedOnCash.ticker, "HYSA")
        XCTAssertFalse(preservedOnCash.isAutoFilledCash)

        // Manually typed "cash" is also preserved when switching back to .stock
        let preservedManualCash = CreateFundView.resolvedTickerForFundTypeChange(
            currentTicker: "cash",
            newType: .stock,
            wasAutoFilledCash: false
        )
        XCTAssertEqual(preservedManualCash.ticker, "cash")
        XCTAssertFalse(preservedManualCash.isAutoFilledCash)
    }

    @MainActor
    func testCreateFundViewPrefillsInitialPlatformAndExposesSortedPlatforms() async {
        let store = FundDataStore(store: makeIsolatedFundStore())
        await store.loadIfNeeded()
        let added = await store.addFunds([
            FundData(platform: "robinhood", ticker: "tqqq", config: fundTypeDefaults[.stock] ?? FundConfig(fund_type: .stock), entries: []),
            FundData(platform: "coinbase", ticker: "btc", config: fundTypeDefaults[.crypto] ?? FundConfig(fund_type: .crypto), entries: []),
        ])
        XCTAssertTrue(added)

        let view = CreateFundView(initialPlatform: "  Robinhood ", store: store, onCreated: { _ in })
        XCTAssertEqual(view.currentPlatform, "robinhood")
        XCTAssertEqual(view.availablePlatforms, ["coinbase", "robinhood"])
    }

    @MainActor
    func testEditFundViewUpdatedConfigSavesCashApyAndUpdatesCashInterest() {
        let cashFund = FundData(
            platform: "bank",
            ticker: "cash",
            config: FundConfig(fund_type: .cash, status: .active, cash_apy: 0.045),
            entries: []
        )
        let store = FundDataStore(store: makeIsolatedFundStore())
        let editView = EditFundView(fund: cashFund, store: store, onSaved: { _ in })
        let updated = editView.updatedConfig()
        XCTAssertEqual(updated.cash_apy ?? 0, 0.045, accuracy: 0.0001)

        let cashflows = [CashFlow(date: "2026-01-01", amountUsd: 10_000, type: .deposit)]
        let interestAt45 = computeCashInterest(config: updated, trades: [], cashflows: cashflows, asOfDate: "2027-01-01")
        var lowerConfig = updated
        lowerConfig.cash_apy = 0.04
        let interestAt40 = computeCashInterest(config: lowerConfig, trades: [], cashflows: cashflows, asOfDate: "2027-01-01")
        XCTAssertGreaterThan(interestAt45, interestAt40)
        XCTAssertEqual(interestAt45, 450, accuracy: 5)
    }

    @MainActor
    func testEditFundViewPreservesUnchangedCashApyAndEnforcesNegativePolicy() {
        let store = FundDataStore(store: makeIsolatedFundStore())

        // 1. Legacy negative rate (-0.005) on both cash and trading funds:
        //    unchanged allows unrelated edits and preserves exact -0.005; newly entered negative is rejected.
        for (fundType, ticker) in [(FundType.cash, "cash"), (FundType.stock, "tqqq")] {
            let legacyFund = FundData(
                platform: "bank",
                ticker: ticker,
                config: FundConfig(fund_type: fundType, status: .active, category: .liquidity, cash_apy: -0.005),
                entries: []
            )
            let view = EditFundView(fund: legacyFund, store: store, onSaved: { _ in })
            XCTAssertTrue(view.canSave, "Unchanged legacy negative APY must allow unrelated edits for \(fundType)")

            let unrelatedEdit = view.updatedConfig(category: .yield)
            XCTAssertEqual(unrelatedEdit.category, .yield)
            XCTAssertEqual(unrelatedEdit.cash_apy, -0.005)

            var newlyNegativeFields = FundFormFields(from: legacyFund)
            newlyNegativeFields.cashApy = "-0.6"
            XCTAssertFalse(view.canSave(fields: newlyNegativeFields), "Newly entered negative APY must be rejected for \(fundType)")

            var explicitPositiveFields = FundFormFields(from: legacyFund)
            explicitPositiveFields.cashApy = "4.25"
            XCTAssertTrue(view.canSave(fields: explicitPositiveFields))
            let explicitUpdated = view.updatedConfig(fields: explicitPositiveFields)
            XCTAssertEqual(explicitUpdated.cash_apy ?? 0, 0.0425, accuracy: 1e-12)
        }

        // 2. High-precision rate (0.041234567):
        //    unchanged preserves exact Double without 4-digit rounding; explicit update applies new rate.
        let highPrecisionFund = FundData(
            platform: "bank",
            ticker: "hysa",
            config: FundConfig(fund_type: .cash, status: .active, category: .liquidity, cash_apy: 0.041234567),
            entries: []
        )
        let highPrecisionView = EditFundView(fund: highPrecisionFund, store: store, onSaved: { _ in })
        XCTAssertTrue(highPrecisionView.canSave)
        let preservedHighPrecision = highPrecisionView.updatedConfig(category: .yield)
        XCTAssertEqual(preservedHighPrecision.cash_apy, 0.041234567)

        var updatedHighPrecisionFields = FundFormFields(from: highPrecisionFund)
        updatedHighPrecisionFields.cashApy = "4.5"
        XCTAssertTrue(highPrecisionView.canSave(fields: updatedHighPrecisionFields))
        XCTAssertEqual(
            highPrecisionView.updatedConfig(fields: updatedHighPrecisionFields).cash_apy ?? 0,
            0.045,
            accuracy: 1e-12
        )

        // 3. Nil rate:
        //    unchanged remains nil; newly entered negative is rejected; explicit update sets decimal rate.
        let nilFund = FundData(
            platform: "broker",
            ticker: "spy",
            config: FundConfig(fund_type: .stock, status: .active, category: .volatility, cash_apy: nil),
            entries: []
        )
        let nilView = EditFundView(fund: nilFund, store: store, onSaved: { _ in })
        XCTAssertTrue(nilView.canSave)
        XCTAssertNil(nilView.updatedConfig(category: .yield).cash_apy)

        var negativeOnNilFields = FundFormFields(from: nilFund)
        negativeOnNilFields.cashApy = "-0.5"
        XCTAssertFalse(nilView.canSave(fields: negativeOnNilFields))

        var positiveOnNilFields = FundFormFields(from: nilFund)
        positiveOnNilFields.cashApy = "3.75"
        XCTAssertTrue(nilView.canSave(fields: positiveOnNilFields))
        XCTAssertEqual(
            nilView.updatedConfig(fields: positiveOnNilFields).cash_apy ?? 0,
            0.0375,
            accuracy: 1e-12
        )
    }

    @MainActor
    func testFundCreatedBannerPresentsSuccessWithoutClobberingError() {
        let coordinator = BannerCoordinator()
        let fund = FundData(
            platform: "robinhood",
            ticker: "tqqq",
            config: FundConfig(fund_type: .stock),
            entries: []
        )

        let shown = ContentView.presentFundCreatedBanner(
            coordinator: coordinator,
            fundId: fund.id,
            fund: fund
        )
        XCTAssertTrue(shown)
        XCTAssertEqual(coordinator.activeBanner?.severity, .success)
        XCTAssertEqual(coordinator.activeBanner?.message, "Created TQQQ on Robinhood")

        // An active error banner must not be clobbered by a lower-severity creation notice.
        coordinator.present("Disk write failed", severity: .error, sourceID: "diskWrite")
        let clobbered = ContentView.presentFundCreatedBanner(
            coordinator: coordinator,
            fundId: fund.id,
            fund: fund
        )
        XCTAssertFalse(clobbered)
        XCTAssertEqual(coordinator.activeBanner?.severity, .error)
        XCTAssertEqual(coordinator.activeBanner?.message, "Disk write failed")
    }

    @MainActor
    func testNotifyFundCreatedPostsBannerAndSelectFundNotifications() {
        let center = NotificationCenter()
        var createdIds: [String] = []
        var selectedIds: [String] = []

        let createdCancellable = center.fundCreatedPublisher().sink { id in
            createdIds.append(id)
        }
        let selectedCancellable = center.selectFundPublisher().sink { id in
            selectedIds.append(id)
        }
        defer {
            createdCancellable.cancel()
            selectedCancellable.cancel()
        }

        notifyFundCreated(id: "robinhood-tqqq", center: center)
        XCTAssertEqual(createdIds, ["robinhood-tqqq"])
        XCTAssertEqual(selectedIds, ["robinhood-tqqq"])
    }

    // MARK: - FundDataStore Write Return Values

    @MainActor
    func testStoreWriteMethodsReturnDiskSuccessAndFailure() async {
        let store = FundDataStore(store: makeIsolatedFundStore())
        await store.loadIfNeeded()

        let fund = FundData(
            platform: "broker",
            ticker: "tqqq",
            config: fundTypeDefaults[.stock] ?? FundConfig(fund_type: .stock),
            entries: [FundEntry(date: "2026-01-01", value: 1000, action: .BUY, amount: 100)]
        )

        // addFunds succeeds initially, then fails on duplicate conflict.
        let added = await store.addFunds([fund])
        XCTAssertTrue(added)
        let duplicate = await store.addFunds([fund])
        XCTAssertFalse(duplicate)

        // appendEntry / appendEntries succeed for existing fund and fail for missing fund.
        let appended = await store.appendEntry(
            fundId: fund.id,
            entry: FundEntry(date: "2026-01-08", value: 1100, action: .HOLD)
        )
        XCTAssertTrue(appended)
        let missingAppend = await store.appendEntries(writes: [
            (fundId: "broker-nonexistent", entry: FundEntry(date: "2026-01-08", value: 100))
        ])
        XCTAssertFalse(missingAppend)

        // updateConfig succeeds for existing fund and fails for missing fund.
        var updatedConfig = fund.config
        updatedConfig.target_apy = 0.30
        let updated = await store.updateConfig(fundId: fund.id, config: updatedConfig)
        XCTAssertTrue(updated)
        let missingUpdate = await store.updateConfig(fundId: "broker-nonexistent", config: updatedConfig)
        XCTAssertFalse(missingUpdate)

        // renameFund succeeds for existing fund and fails for missing fund.
        let renamed = await store.renameFund(from: fund.id, platform: "broker", ticker: "soxl", config: updatedConfig)
        XCTAssertTrue(renamed)
        let missingRename = await store.renameFund(from: "broker-nonexistent", platform: "broker", ticker: "spxl", config: updatedConfig)
        XCTAssertFalse(missingRename)
    }

    // MARK: - Mode-Aware EntryFormModel Validation & Step 1 / Collapsed Optional Errors

    @MainActor
    func testInvalidQuickModePriceDoesNotBlockGuidedModeSave() throws {
        let config = FundConfig(
            fund_type: .stock,
            status: .active,
            target_apy: 0.10,
            interval_days: 7,
            input_min_usd: 100,
            input_mid_usd: 150,
            input_max_usd: 200,
            max_at_pct: -0.25,
            min_profit_usd: 100,
            manage_cash: true,
            accumulate: true
        )
        let fund = FundData(
            platform: "robinhood",
            ticker: "tqqq",
            config: config,
            entries: [FundEntry(date: "2026-01-01", value: 1000, action: .BUY, amount: 100, shares: 10, price: 100)]
        )

        let model = EntryFormModel.forCreate(fund: fund, startInQuickLayout: true)
        model.equity = "1050"
        model.amount = "150"
        model.price = "not-a-number"

        // Invalid Price ($) blocks Save in Quick mode and surfaces in collapsed optional summary.
        XCTAssertFalse(model.numbersAreValid)
        XCTAssertFalse(model.canSave)
        XCTAssertEqual(model.invalidOptionalFieldNames, ["Price ($)"])
        XCTAssertEqual(model.collapsedOptionalValidationMessage, "Optional section has invalid values: Price ($).")

        // Switching to Guided mode ignores unrendered Quick-mode Price ($).
        model.switchLayout(toQuick: false)
        XCTAssertEqual(model.layout, .guided)
        XCTAssertTrue(model.numbersAreValid)
        XCTAssertTrue(model.canSave)

        // Advance through Steps 1 -> 2 -> 3 and verify Save Entry remains enabled.
        XCTAssertTrue(model.canAdvanceFromStep1)
        model.advanceGuidedStep()
        XCTAssertEqual(model.step, 2)
        model.advanceGuidedStep()
        XCTAssertEqual(model.step, 3)
        XCTAssertTrue(model.numbersAreValid)
        XCTAssertTrue(model.canSave)
        let entry = try XCTUnwrap(model.buildNewEntry())
        XCTAssertNil(entry.price)
    }

    @MainActor
    func testQuickToGuidedStaleValidPriceDoesNotOverrideGuidedPriceAndEquity() throws {
        let config = FundConfig(
            fund_type: .crypto,
            status: .active,
            target_apy: 0.25,
            interval_days: 7,
            input_min_usd: 100,
            input_mid_usd: 150,
            input_max_usd: 200,
            max_at_pct: -0.25,
            min_profit_usd: 100,
            equity_input: .shares_price
        )
        let fund = FundData(
            platform: "coinbase",
            ticker: "sol",
            config: config,
            entries: [FundEntry(date: "2026-01-01", value: 1000, action: .BUY, amount: 1000, shares: 10, price: 100)]
        )

        let model = EntryFormModel.forCreate(fund: fund, startInQuickLayout: true)
        model.date = parseISODate("2026-01-08")
        // Stale valid Quick price that must not override Guided-derived price or equity.
        model.price = "999"

        model.switchLayout(toQuick: false)
        XCTAssertEqual(model.layout, .guided)

        // Step 1: derive price from Guided sharesForDca.
        model.sharesForDca = "2"
        XCTAssertTrue(model.canAdvanceFromStep1)
        model.advanceGuidedStep()
        XCTAssertEqual(model.step, 2)

        // Step 2: execute trade at $50/share (amount $150, 3 shares -> equity 10 * 50 = $500).
        model.action = .BUY
        model.amount = "150"
        model.shares = "3"
        model.advanceGuidedStep()
        XCTAssertEqual(model.step, 3)

        let tradeEntry = try XCTUnwrap(model.buildNewEntry())
        XCTAssertEqual(tradeEntry.price ?? 0, 50, accuracy: 0.001)
        XCTAssertEqual(tradeEntry.value, 500, accuracy: 0.001)

        // Also verify HOLD derives price and equity from sharesForDca rather than stale Quick price.
        model.action = .HOLD
        model.amount = ""
        model.shares = ""
        let expectedDerivedPrice = model.roundCurrency(model.derivedPrice)
        let expectedDerivedEquity = model.roundCurrency(10 * model.derivedPrice)
        XCTAssertGreaterThan(expectedDerivedPrice, 0)
        XCTAssertNotEqual(expectedDerivedPrice, 999)
        let holdEntry = try XCTUnwrap(model.buildNewEntry())
        XCTAssertEqual(holdEntry.price ?? 0, expectedDerivedPrice, accuracy: 0.001)
        XCTAssertEqual(holdEntry.value, expectedDerivedEquity, accuracy: 0.001)
    }

    @MainActor
    func testHiddenUnsupportedFieldsAreIgnoredOnCreateAndPreservedOnEdit() throws {
        // Crypto funds do not support dividends or margin.
        let cryptoFund = FundData(
            platform: "coinbase",
            ticker: "btc",
            config: FundConfig(fund_type: .crypto, status: .active),
            entries: [FundEntry(date: "2026-01-01", value: 1000, action: .BUY, amount: 1000, shares: 0.01, price: 100000)]
        )
        let createCrypto = EntryFormModel.forCreate(fund: cryptoFund, startInQuickLayout: true)
        createCrypto.equity = "1100"
        createCrypto.amount = "100"
        createCrypto.dividend = "25"
        createCrypto.marginAvailable = "500"
        createCrypto.marginBorrowed = "bad-margin"
        XCTAssertTrue(createCrypto.canSave)
        let newCrypto = try XCTUnwrap(createCrypto.buildNewEntry())
        XCTAssertNil(newCrypto.dividend)
        XCTAssertNil(newCrypto.margin_available)
        XCTAssertNil(newCrypto.margin_borrowed)

        // Editing a crypto entry preserves pre-existing hidden dividend/margin values.
        let originalCrypto = FundEntry(
            date: "2026-01-01",
            value: 1000,
            action: .BUY,
            amount: 100,
            shares: 0.01,
            price: 100000,
            dividend: 12.50,
            margin_available: 400,
            margin_borrowed: 50
        )
        let editCrypto = EntryFormModel.forEdit(
            entry: originalCrypto,
            entryIndex: 0,
            fundId: "coinbase-btc",
            fundType: .crypto,
            fundConfig: FundConfig(fund_type: .crypto)
        )
        editCrypto.dividend = "bad-div"
        editCrypto.marginAvailable = ""
        editCrypto.marginBorrowed = "999"
        editCrypto.notes = "Updated note"
        XCTAssertTrue(editCrypto.canSave)
        let updatedCrypto = try XCTUnwrap(editCrypto.buildEditedEntry())
        XCTAssertEqual(updatedCrypto.notes, "Updated note")
        XCTAssertEqual(updatedCrypto.dividend ?? 0, 12.50, accuracy: 0.001)
        XCTAssertEqual(updatedCrypto.margin_available ?? 0, 400, accuracy: 0.001)
        XCTAssertEqual(updatedCrypto.margin_borrowed ?? 0, 50, accuracy: 0.001)

        // Editing a derivatives entry preserves pre-existing hidden shares/dividend values while editing active price.
        let originalDeriv = FundEntry(
            date: "2026-01-01",
            value: 2000,
            action: .BUY,
            amount: 200,
            shares: 5,
            price: 40,
            dividend: 3.50,
            contracts: 5
        )
        let editDeriv = EntryFormModel.forEdit(
            entry: originalDeriv,
            entryIndex: 0,
            fundId: "ibkr-es",
            fundType: .derivatives,
            fundConfig: FundConfig(fund_type: .derivatives)
        )
        editDeriv.shares = "bad-shares"
        editDeriv.price = "999"
        editDeriv.dividend = ""
        editDeriv.notes = "Edited futures"
        XCTAssertTrue(editDeriv.canSave)
        let updatedDeriv = try XCTUnwrap(editDeriv.buildEditedEntry())
        XCTAssertEqual(updatedDeriv.notes, "Edited futures")
        XCTAssertEqual(updatedDeriv.shares ?? 0, 5, accuracy: 0.001)
        XCTAssertEqual(updatedDeriv.price ?? 0, 999, accuracy: 0.001)
        XCTAssertEqual(updatedDeriv.dividend ?? 0, 3.50, accuracy: 0.001)
    }

    @MainActor
    func testInvalidGuidedOnlyFieldsDoNotBlockQuickModeSave() {
        let config = FundConfig(
            fund_type: .crypto,
            status: .active,
            target_apy: 0.25,
            interval_days: 7,
            input_min_usd: 100,
            input_mid_usd: 150,
            input_max_usd: 200,
            max_at_pct: -0.25,
            min_profit_usd: 100,
            equity_input: .shares_price
        )
        let fund = FundData(
            platform: "coinbase",
            ticker: "btc",
            config: config,
            entries: [FundEntry(date: "2026-01-01", value: 1000, action: .BUY, amount: 100, shares: 0.01, price: 100000)]
        )

        let model = EntryFormModel.forCreate(fund: fund, startInQuickLayout: false)
        model.sharesForDca = "bad-shares"
        model.equityAfter = "bad-after"
        XCTAssertFalse(model.numbersAreValid)

        model.switchLayout(toQuick: true)
        model.equity = "1050"
        model.amount = "150"
        XCTAssertTrue(model.numbersAreValid)
        XCTAssertTrue(model.canSave)
    }

    @MainActor
    func testStep1ValidationErrorExplainsDisabledNextInDirectAndSharesPriceModes() {
        let directFund = FundData(
            platform: "robinhood",
            ticker: "tqqq",
            config: FundConfig(fund_type: .stock, equity_input: .direct),
            entries: []
        )
        let directModel = EntryFormModel.forCreate(fund: directFund, startInQuickLayout: false)
        directModel.equity = ""
        XCTAssertFalse(directModel.canAdvanceFromStep1)
        XCTAssertNotNil(directModel.step1ValidationError)

        directModel.equity = "abc"
        XCTAssertFalse(directModel.canAdvanceFromStep1)
        XCTAssertNotNil(directModel.step1ValidationError)

        directModel.equity = "-10"
        XCTAssertFalse(directModel.canAdvanceFromStep1)
        XCTAssertNotNil(directModel.step1ValidationError)

        directModel.equity = "1000"
        XCTAssertTrue(directModel.canAdvanceFromStep1)
        XCTAssertNil(directModel.step1ValidationError)

        let sharesFund = FundData(
            platform: "coinbase",
            ticker: "btc",
            config: FundConfig(fund_type: .crypto, equity_input: .shares_price),
            entries: []
        )
        let sharesModel = EntryFormModel.forCreate(fund: sharesFund, startInQuickLayout: false)
        sharesModel.sharesForDca = ""
        XCTAssertFalse(sharesModel.canAdvanceFromStep1)
        XCTAssertNotNil(sharesModel.step1ValidationError)

        sharesModel.sharesForDca = "0"
        XCTAssertFalse(sharesModel.canAdvanceFromStep1)
        XCTAssertNotNil(sharesModel.step1ValidationError)

        sharesModel.sharesForDca = "0.005"
        XCTAssertTrue(sharesModel.canAdvanceFromStep1)
        XCTAssertNil(sharesModel.step1ValidationError)
    }

    @MainActor
    func testEditModeCollapsedOptionalValidationMessageCoversTradingAndCash() {
        let tradingEntry = FundEntry(date: "2026-01-01", value: 1000, action: .BUY, amount: 100)
        let tradingModel = EntryFormModel.forEdit(
            entry: tradingEntry,
            entryIndex: 0,
            fundId: "robinhood-tqqq",
            fundType: .stock,
            fundConfig: FundConfig(fund_type: .stock)
        )
        tradingModel.fee = "bad"
        tradingModel.fundSizeText = "also-bad"
        XCTAssertEqual(tradingModel.invalidOptionalFieldNames, ["Fee ($)", "Fund Size ($)"])
        XCTAssertEqual(
            tradingModel.collapsedOptionalValidationMessage,
            "Optional section has invalid values: Fee ($), Fund Size ($)."
        )

        let cashEntry = FundEntry(date: "2026-01-01", value: 500, cash: 500, action: .DEPOSIT, amount: 500)
        let cashModel = EntryFormModel.forEdit(
            entry: cashEntry,
            entryIndex: 0,
            fundId: "robinhood-cash",
            fundType: .cash,
            fundConfig: FundConfig(fund_type: .cash)
        )
        cashModel.cashInterest = "nope"
        XCTAssertEqual(cashModel.invalidOptionalFieldNames, ["Interest Earned ($)"])
        XCTAssertEqual(
            cashModel.collapsedOptionalValidationMessage,
            "Optional section has invalid values: Interest Earned ($)."
        )
    }

    // MARK: - Sheet Cancel Guard

    func testDismissIfNotSavingDismissesCleanForm() {
        var showDiscardConfirm = false
        var dismissed = false

        dismissIfNotSaving(
            isDirty: false,
            isSaving: false,
            showDiscardConfirm: &showDiscardConfirm,
            dismiss: { dismissed = true }
        )

        XCTAssertTrue(dismissed)
        XCTAssertFalse(showDiscardConfirm)
    }

    func testDismissIfNotSavingPromptsDiscardWhenDirty() {
        var showDiscardConfirm = false
        var dismissed = false

        dismissIfNotSaving(
            isDirty: true,
            isSaving: false,
            showDiscardConfirm: &showDiscardConfirm,
            dismiss: { dismissed = true }
        )

        XCTAssertFalse(dismissed)
        XCTAssertTrue(showDiscardConfirm)
    }

    func testDismissIfNotSavingIsNoOpWhileSaving() {
        var showDiscardConfirmClean = false
        var dismissedClean = false

        dismissIfNotSaving(
            isDirty: false,
            isSaving: true,
            showDiscardConfirm: &showDiscardConfirmClean,
            dismiss: { dismissedClean = true }
        )

        XCTAssertFalse(dismissedClean)
        XCTAssertFalse(showDiscardConfirmClean)

        var showDiscardConfirmDirty = false
        var dismissedDirty = false

        dismissIfNotSaving(
            isDirty: true,
            isSaving: true,
            showDiscardConfirm: &showDiscardConfirmDirty,
            dismiss: { dismissedDirty = true }
        )

        XCTAssertFalse(dismissedDirty)
        XCTAssertFalse(showDiscardConfirmDirty)
    }

    // MARK: - Backtest FundCreationPreset & Inline Help

    func testFundCreationPresetMapsCryptoAndStockTickers() {
        var config = BacktestConfig()
        config.btcPct = 0.70
        config.tqqqPct = 0.30
        config.vtiPct = 0
        config.gldPct = 0
        config.slvPct = 0
        config.initialCash = 25000
        config.targetAPY = 0.35
        config.minProfitUSD = 750
        config.inputMin = 50
        config.inputMid = 125
        config.inputMax = 250
        config.maxAtPct = -0.30
        config.accumulate = false

        let btcPreset = FundCreationPreset(from: config, ticker: "btc")
        XCTAssertEqual(btcPreset.ticker, "BTC")
        XCTAssertEqual(btcPreset.fundType, .crypto)
        XCTAssertEqual(btcPreset.category, .sov)
        XCTAssertEqual(btcPreset.fields.targetApy, "35")
        XCTAssertEqual(btcPreset.fields.inputMin, "50")
        XCTAssertEqual(btcPreset.fields.inputMid, "125")
        XCTAssertEqual(btcPreset.fields.inputMax, "250")
        XCTAssertEqual(btcPreset.fields.maxAtPct, "30")
        XCTAssertEqual(btcPreset.fields.minProfit, "750")
        XCTAssertEqual(btcPreset.fields.cashApy, "4")
        XCTAssertFalse(btcPreset.fields.accumulate)
        XCTAssertEqual(btcPreset.simulatedInitialCash, 25000)
        XCTAssertEqual(btcPreset.simulatedInitialCashInput, "25000")
        XCTAssertTrue(btcPreset.isFromMultiAssetBlend)
        XCTAssertEqual(btcPreset.sourceAllocations, ["BTC", "TQQQ"])

        let tqqqPreset = FundCreationPreset(from: config, ticker: "TQQQ")
        XCTAssertEqual(tqqqPreset.ticker, "TQQQ")
        XCTAssertEqual(tqqqPreset.fundType, .stock)
        XCTAssertEqual(tqqqPreset.category, .volatility)
        XCTAssertEqual(tqqqPreset.fields.targetApy, "35")
        XCTAssertEqual(tqqqPreset.fields.maxAtPct, "30")
        XCTAssertEqual(tqqqPreset.fields.cashApy, "4")
    }

    @MainActor
    func testFundCreationPresetTransfersCustomAndZeroCashAPYToFundAndPlatformCash() {
        var config = BacktestConfig()
        config.spxlPct = 0; config.vtiPct = 0; config.brgnxPct = 0
        config.tqqqPct = 1.0; config.btcPct = 0; config.gldPct = 0; config.slvPct = 0
        config.qqqPct = 0; config.soxxPct = 0; config.soxlPct = 0
        config.cashAPY = 0.0625

        let preset = FundCreationPreset(from: config, ticker: "TQQQ")
        XCTAssertEqual(preset.fields.cashApy, "6.25")

        let view = CreateFundView(preset: preset, onCreated: { _ in })
        XCTAssertEqual(view.cashApyInput, "6.25")
        XCTAssertEqual(view.platformCashApyInput, "6.25")
        XCTAssertFalse(view.isDirty)

        var sharedCashFields = preset.fields
        sharedCashFields.manageCash = false
        let created = CreateFundView.buildFundsToCreate(
            platform: "fidelity",
            ticker: preset.ticker,
            fundType: preset.fundType,
            category: preset.category,
            fields: sharedCashFields,
            cashBalance: "",
            platformCashApy: view.platformCashApyInput,
            existingFunds: [],
            today: "2026-12-27"
        )
        XCTAssertEqual(created.count, 2)
        XCTAssertEqual(created[0].config.cash_apy ?? 0, 0.0625, accuracy: 1e-9)
        XCTAssertEqual(created[1].config.cash_apy ?? 0, 0.0625, accuracy: 1e-9)

        config.cashAPY = 0
        let zeroPreset = FundCreationPreset(from: config, ticker: "TQQQ")
        let zeroView = CreateFundView(preset: zeroPreset, onCreated: { _ in })
        XCTAssertEqual(zeroPreset.fields.cashApy, "0")
        XCTAssertEqual(zeroView.cashApyInput, "0")
        XCTAssertEqual(zeroView.platformCashApyInput, "0")
        XCTAssertNotEqual(preset.id, zeroPreset.id)
    }

    func testFundTypeSwitchPreservesPresetAndEditedStrategyFields() {
        var config = BacktestConfig()
        config.spxlPct = 0; config.vtiPct = 0; config.brgnxPct = 0
        config.tqqqPct = 1.0; config.btcPct = 0; config.gldPct = 0; config.slvPct = 0
        config.qqqPct = 0; config.soxxPct = 0; config.soxlPct = 0
        config.targetAPY = 0.35
        config.inputMin = 50
        config.inputMid = 125
        config.inputMax = 250
        config.maxAtPct = -0.30
        config.minProfitUSD = 750
        config.accumulate = false
        config.cashAPY = 0.065

        let preset = FundCreationPreset(from: config, ticker: "ETH")
        var presetFields = preset.fields
        presetFields.marginEnabled = true

        // Switching .stock -> .crypto keeps all preset strategy values and disables unsupported margin.
        presetFields.adaptForFundTypeChange(from: .stock, to: .crypto, hasPreset: true)
        XCTAssertEqual(presetFields.targetApy, "35")
        XCTAssertEqual(presetFields.inputMin, "50")
        XCTAssertEqual(presetFields.inputMid, "125")
        XCTAssertEqual(presetFields.inputMax, "250")
        XCTAssertEqual(presetFields.maxAtPct, "30")
        XCTAssertEqual(presetFields.minProfit, "750")
        XCTAssertFalse(presetFields.accumulate)
        XCTAssertEqual(presetFields.cashApy, "6.5")
        XCTAssertFalse(presetFields.marginEnabled)

        // Switching .crypto -> .cash -> .stock keeps trading values intact when returning to trading.
        presetFields.adaptForFundTypeChange(from: .crypto, to: .cash, hasPreset: true)
        let cashFund = CreateFundView.buildFundsToCreate(
            platform: "coinbase",
            ticker: "cash",
            fundType: .cash,
            category: .liquidity,
            fields: presetFields,
            cashBalance: "5000",
            existingFunds: [],
            today: "2026-12-27"
        )
        XCTAssertEqual(cashFund.count, 1)
        XCTAssertEqual(cashFund[0].config.fund_type, .cash)
        XCTAssertEqual(cashFund[0].config.target_apy, 0)
        XCTAssertEqual(cashFund[0].config.input_min_usd, 0)
        XCTAssertEqual(cashFund[0].config.cash_apy ?? 0, 0.065, accuracy: 1e-9)

        presetFields.adaptForFundTypeChange(from: .cash, to: .stock, hasPreset: true)
        XCTAssertEqual(presetFields.targetApy, "35")
        XCTAssertEqual(presetFields.inputMin, "50")
        XCTAssertEqual(presetFields.inputMid, "125")
        XCTAssertEqual(presetFields.inputMax, "250")
        XCTAssertEqual(presetFields.maxAtPct, "30")
        XCTAssertEqual(presetFields.minProfit, "750")
        XCTAssertFalse(presetFields.accumulate)
        XCTAssertEqual(presetFields.cashApy, "6.5")

        // Without a preset, untouched default cashApy adapts to the new fund type while edited fields persist.
        var manualFields = FundFormFields(defaultsFor: .stock)
        manualFields.targetApy = "40"
        manualFields.adaptForFundTypeChange(from: .stock, to: .crypto, hasPreset: false)
        XCTAssertEqual(manualFields.targetApy, "40")
        XCTAssertEqual(manualFields.cashApy, "5")

        manualFields.cashApy = "7.25"
        manualFields.adaptForFundTypeChange(from: .crypto, to: .stock, hasPreset: false)
        XCTAssertEqual(manualFields.cashApy, "7.25")
    }

    func testSimulatedCashHandoffStateVisibilityAndModeTransitions() {
        // Hidden when simulatedInitialCash is nil or non-positive.
        XCTAssertEqual(
            CreateFundView.simulatedCashHandoffState(
                simulatedInitialCash: nil,
                fundType: .stock,
                manageCash: true,
                platform: "fidelity",
                platformCashFundId: nil,
                cashBalance: ""
            ),
            .hidden
        )
        XCTAssertEqual(
            CreateFundView.simulatedCashHandoffState(
                simulatedInitialCash: 0,
                fundType: .stock,
                manageCash: true,
                platform: "fidelity",
                platformCashFundId: nil,
                cashBalance: ""
            ),
            .hidden
        )

        // Default manageCash == true with no existing platform cash fund offers one-tap switch.
        XCTAssertEqual(
            CreateFundView.simulatedCashHandoffState(
                simulatedInitialCash: 25000,
                fundType: .stock,
                manageCash: true,
                platform: "fidelity",
                platformCashFundId: nil,
                cashBalance: ""
            ),
            .fundManagedAvailable(amount: 25000)
        )

        // Shared platform cash mode reflects unapplied and applied states.
        XCTAssertEqual(
            CreateFundView.simulatedCashHandoffState(
                simulatedInitialCash: 25000,
                fundType: .stock,
                manageCash: false,
                platform: "fidelity",
                platformCashFundId: nil,
                cashBalance: ""
            ),
            .sharedPlatformCash(amount: 25000, isApplied: false, platformDisplay: "Fidelity")
        )
        XCTAssertEqual(
            CreateFundView.simulatedCashHandoffState(
                simulatedInitialCash: 25000,
                fundType: .stock,
                manageCash: false,
                platform: "fidelity",
                platformCashFundId: nil,
                cashBalance: "25000",
                appliedSimulatedCash: .sharedPlatformCash(platform: "fidelity")
            ),
            .sharedPlatformCash(amount: 25000, isApplied: true, platformDisplay: "Fidelity")
        )
        // A simulated choice scoped to Fidelity is not treated as applied for Schwab or direct .cash.
        XCTAssertEqual(
            CreateFundView.simulatedCashHandoffState(
                simulatedInitialCash: 25000,
                fundType: .stock,
                manageCash: false,
                platform: "schwab",
                platformCashFundId: nil,
                cashBalance: "25000",
                appliedSimulatedCash: .sharedPlatformCash(platform: "fidelity")
            ),
            .sharedPlatformCash(amount: 25000, isApplied: false, platformDisplay: "Schwab")
        )
        XCTAssertEqual(
            CreateFundView.simulatedCashHandoffState(
                simulatedInitialCash: 25000,
                fundType: .cash,
                manageCash: true,
                platform: "ally",
                platformCashFundId: nil,
                cashBalance: "25000",
                appliedSimulatedCash: .sharedPlatformCash(platform: "fidelity")
            ),
            .directCash(amount: 25000, isApplied: false)
        )

        // Existing (or pending iCloud) platform cash fund is protected in both cash management modes.
        XCTAssertEqual(
            CreateFundView.simulatedCashHandoffState(
                simulatedInitialCash: 25000,
                fundType: .stock,
                manageCash: true,
                platform: "robinhood",
                platformCashFundId: "robinhood-cash",
                cashBalance: ""
            ),
            .existingPlatformCash(amount: 25000, cashFundId: "robinhood-cash", platformDisplay: "Robinhood", manageCash: true)
        )
        XCTAssertEqual(
            CreateFundView.simulatedCashHandoffState(
                simulatedInitialCash: 25000,
                fundType: .crypto,
                manageCash: false,
                platform: "robinhood",
                platformCashFundId: "robinhood-cash",
                cashBalance: "25000",
                appliedSimulatedCash: .sharedPlatformCash(platform: "fidelity")
            ),
            .existingPlatformCash(amount: 25000, cashFundId: "robinhood-cash", platformDisplay: "Robinhood", manageCash: false)
        )

        // Direct .cash fund exposes direct starting-balance application.
        XCTAssertEqual(
            CreateFundView.simulatedCashHandoffState(
                simulatedInitialCash: 15000,
                fundType: .cash,
                manageCash: true,
                platform: "ally",
                platformCashFundId: nil,
                cashBalance: ""
            ),
            .directCash(amount: 15000, isApplied: false)
        )
        XCTAssertEqual(
            CreateFundView.simulatedCashHandoffState(
                simulatedInitialCash: 15000,
                fundType: .cash,
                manageCash: true,
                platform: "ally",
                platformCashFundId: nil,
                cashBalance: "15000",
                appliedSimulatedCash: .directCash
            ),
            .directCash(amount: 15000, isApplied: true)
        )
    }

    func testSimulatedCashHandoffClearsOnlySimulationDerivedInputOnRevertAndDestinationChange() {
        let simulatedCash: Double = 25000
        let existingRobinhoodCash = FundData(
            platform: "robinhood",
            ticker: "cash",
            config: fundTypeDefaults[.cash] ?? FundConfig(),
            entries: [FundEntry(date: "2026-01-01", value: 4200, cash: 4200, action: .DEPOSIT, amount: 4200, fund_size: 4200)]
        )
        let existingFunds = [existingRobinhoodCash]

        var fields = FundFormFields(defaultsFor: .stock)
        var platform = ""
        var fundType: FundType = .stock
        var cashBalance = ""
        var appliedSimulatedCash: SimulatedCashDestination? = nil

        // 1. Explicitly opt in to simulated starting cash for shared platform cash.
        CreateFundView.applySimulatedCashToSharedPlatform(
            simulatedInitialCash: simulatedCash,
            platform: platform,
            platformCashFundId: existingCashFundId(platform: platform, funds: existingFunds),
            manageCash: &fields.manageCash,
            cashBalance: &cashBalance,
            appliedSimulatedCash: &appliedSimulatedCash
        )
        XCTAssertFalse(fields.manageCash)
        XCTAssertEqual(cashBalance, "25000")
        XCTAssertEqual(appliedSimulatedCash, .sharedPlatformCash(platform: nil))

        // 2. Choose a platform with an existing cash fund (robinhood-cash): protected from overwrite and clears simulation-derived balance.
        let oldPlatform = platform
        platform = "robinhood"
        let robinhoodCashId = existingCashFundId(platform: platform, funds: existingFunds)
        XCTAssertEqual(robinhoodCashId, "robinhood-cash")
        CreateFundView.reconcileSimulatedCashAfterPlatformChange(
            simulatedInitialCash: simulatedCash,
            oldPlatform: oldPlatform,
            newPlatform: platform,
            platformCashFundId: robinhoodCashId,
            isExplicitSelection: true,
            cashBalance: &cashBalance,
            appliedSimulatedCash: &appliedSimulatedCash
        )
        XCTAssertEqual(cashBalance, "")
        XCTAssertNil(appliedSimulatedCash)
        XCTAssertEqual(
            CreateFundView.simulatedCashHandoffState(
                simulatedInitialCash: simulatedCash,
                fundType: fundType,
                manageCash: fields.manageCash,
                platform: platform,
                platformCashFundId: robinhoodCashId,
                cashBalance: cashBalance,
                appliedSimulatedCash: appliedSimulatedCash
            ),
            .existingPlatformCash(amount: simulatedCash, cashFundId: "robinhood-cash", platformDisplay: "Robinhood", manageCash: false)
        )

        // 3. Invoke "Manage cash in fund instead" to revert to fund-managed cash.
        fields.manageCash = true
        CreateFundView.reconcileSimulatedCashAfterManageCashChange(
            simulatedInitialCash: simulatedCash,
            fundType: fundType,
            manageCash: fields.manageCash,
            cashBalance: &cashBalance,
            appliedSimulatedCash: &appliedSimulatedCash
        )
        XCTAssertEqual(cashBalance, "")
        XCTAssertNil(appliedSimulatedCash)

        // 4a. Switch to direct .cash: simulated amount is NOT reused and buildFundsToCreate writes no initial DEPOSIT.
        fundType = .cash
        CreateFundView.reconcileSimulatedCashAfterFundTypeChange(
            simulatedInitialCash: simulatedCash,
            newType: fundType,
            cashBalance: &cashBalance,
            appliedSimulatedCash: &appliedSimulatedCash
        )
        XCTAssertEqual(
            CreateFundView.simulatedCashHandoffState(
                simulatedInitialCash: simulatedCash,
                fundType: fundType,
                manageCash: fields.manageCash,
                platform: "ally",
                platformCashFundId: nil,
                cashBalance: cashBalance,
                appliedSimulatedCash: appliedSimulatedCash
            ),
            .directCash(amount: simulatedCash, isApplied: false)
        )
        let directCashCreated = CreateFundView.buildFundsToCreate(
            platform: "ally",
            ticker: "cash",
            fundType: .cash,
            category: .liquidity,
            fields: fields,
            cashBalance: cashBalance,
            existingFunds: existingFunds,
            today: "2026-12-27"
        )
        XCTAssertEqual(directCashCreated.count, 1)
        XCTAssertTrue(directCashCreated[0].entries.isEmpty)

        // 4b. Switch back to trading and choose another platform without a cash fund (schwab): still requires explicit opt-in.
        fundType = .stock
        platform = "schwab"
        fields.manageCash = false
        XCTAssertEqual(
            CreateFundView.simulatedCashHandoffState(
                simulatedInitialCash: simulatedCash,
                fundType: fundType,
                manageCash: fields.manageCash,
                platform: platform,
                platformCashFundId: nil,
                cashBalance: cashBalance,
                appliedSimulatedCash: appliedSimulatedCash
            ),
            .sharedPlatformCash(amount: simulatedCash, isApplied: false, platformDisplay: "Schwab")
        )
        let schwabCreated = CreateFundView.buildFundsToCreate(
            platform: platform,
            ticker: "TQQQ",
            fundType: fundType,
            category: .volatility,
            fields: fields,
            cashBalance: cashBalance,
            existingFunds: existingFunds,
            today: "2026-12-27"
        )
        XCTAssertEqual(schwabCreated.count, 2)
        XCTAssertEqual(schwabCreated[1].id, "schwab-cash")
        XCTAssertTrue(schwabCreated[1].entries.isEmpty)

        // 5. Applying on Fidelity then switching destination platform to Schwab clears the old simulated amount.
        platform = "fidelity"
        CreateFundView.applySimulatedCashToSharedPlatform(
            simulatedInitialCash: simulatedCash,
            platform: platform,
            platformCashFundId: nil,
            manageCash: &fields.manageCash,
            cashBalance: &cashBalance,
            appliedSimulatedCash: &appliedSimulatedCash
        )
        XCTAssertEqual(cashBalance, "25000")
        XCTAssertEqual(appliedSimulatedCash, .sharedPlatformCash(platform: "fidelity"))

        CreateFundView.reconcileSimulatedCashAfterPlatformChange(
            simulatedInitialCash: simulatedCash,
            oldPlatform: "fidelity",
            newPlatform: "schwab",
            platformCashFundId: nil,
            isExplicitSelection: true,
            cashBalance: &cashBalance,
            appliedSimulatedCash: &appliedSimulatedCash
        )
        XCTAssertEqual(cashBalance, "")
        XCTAssertNil(appliedSimulatedCash)

        // 6. Genuinely user-typed balances (even if matching the simulated amount or edited after applying) are preserved.
        cashBalance = "25000"
        appliedSimulatedCash = nil
        CreateFundView.reconcileSimulatedCashAfterPlatformChange(
            simulatedInitialCash: simulatedCash,
            oldPlatform: "fidelity",
            newPlatform: "robinhood",
            platformCashFundId: robinhoodCashId,
            isExplicitSelection: true,
            cashBalance: &cashBalance,
            appliedSimulatedCash: &appliedSimulatedCash
        )
        fields.manageCash = true
        CreateFundView.reconcileSimulatedCashAfterManageCashChange(
            simulatedInitialCash: simulatedCash,
            fundType: .stock,
            manageCash: fields.manageCash,
            cashBalance: &cashBalance,
            appliedSimulatedCash: &appliedSimulatedCash
        )
        CreateFundView.reconcileSimulatedCashAfterFundTypeChange(
            simulatedInitialCash: simulatedCash,
            newType: .cash,
            cashBalance: &cashBalance,
            appliedSimulatedCash: &appliedSimulatedCash
        )
        XCTAssertEqual(cashBalance, "25000")

        // Editing an applied simulated balance converts it into a genuinely typed balance that survives revert.
        CreateFundView.applySimulatedCashToSharedPlatform(
            simulatedInitialCash: simulatedCash,
            platform: "fidelity",
            platformCashFundId: nil,
            manageCash: &fields.manageCash,
            cashBalance: &cashBalance,
            appliedSimulatedCash: &appliedSimulatedCash
        )
        cashBalance = "18500"
        CreateFundView.reconcileSimulatedCashAfterBalanceEdit(
            simulatedInitialCash: simulatedCash,
            cashBalance: cashBalance,
            appliedSimulatedCash: &appliedSimulatedCash
        )
        XCTAssertNil(appliedSimulatedCash)
        fields.manageCash = true
        CreateFundView.reconcileSimulatedCashAfterManageCashChange(
            simulatedInitialCash: simulatedCash,
            fundType: .stock,
            manageCash: fields.manageCash,
            cashBalance: &cashBalance,
            appliedSimulatedCash: &appliedSimulatedCash
        )
        XCTAssertEqual(cashBalance, "18500")
    }

    func testNormalizedAllocationMenuItemsNormalizesUnnormalizedBlendsTo100Percent() {
        var overAllocated = BacktestConfig()
        overAllocated.spxlPct = 0; overAllocated.vtiPct = 0; overAllocated.brgnxPct = 0
        overAllocated.tqqqPct = 0.60; overAllocated.btcPct = 0.60; overAllocated.gldPct = 0; overAllocated.slvPct = 0
        overAllocated.qqqPct = 0; overAllocated.soxxPct = 0; overAllocated.soxlPct = 0
        let overItems = FundCreationPreset.normalizedAllocationMenuItems(for: overAllocated)
        XCTAssertEqual(overItems.map(\.menuLabel), ["TQQQ (50%)", "BTC (50%)"])
        XCTAssertEqual(overItems.map(\.normalizedPercent).reduce(0, +), 100)

        // Raw weights 35% + 35% + 10% = 80% -> 43.75%, 43.75%, 12.5% -> largest remainder gives 44/44/12 = 100%.
        var underAllocated = BacktestConfig()
        underAllocated.spxlPct = 0; underAllocated.vtiPct = 0.10; underAllocated.brgnxPct = 0
        underAllocated.tqqqPct = 0.35; underAllocated.btcPct = 0; underAllocated.gldPct = 0.35; underAllocated.slvPct = 0
        underAllocated.qqqPct = 0; underAllocated.soxxPct = 0; underAllocated.soxlPct = 0
        let underItems = FundCreationPreset.normalizedAllocationMenuItems(for: underAllocated)
        XCTAssertEqual(underItems.map(\.menuLabel), ["TQQQ (44%)", "GLD (44%)", "VTI (12%)"])
        XCTAssertEqual(underItems.map(\.normalizedPercent).reduce(0, +), 100)

        // Equal thirds 40% + 40% + 40% = 120% -> 34/33/33 = 100%.
        var equalThirds = BacktestConfig()
        equalThirds.spxlPct = 0; equalThirds.vtiPct = 0; equalThirds.brgnxPct = 0
        equalThirds.tqqqPct = 0.40; equalThirds.btcPct = 0.40; equalThirds.gldPct = 0.40; equalThirds.slvPct = 0
        equalThirds.qqqPct = 0; equalThirds.soxxPct = 0; equalThirds.soxlPct = 0
        let thirdItems = FundCreationPreset.normalizedAllocationMenuItems(for: equalThirds)
        XCTAssertEqual(thirdItems.map(\.menuLabel), ["TQQQ (34%)", "BTC (33%)", "GLD (33%)"])
        XCTAssertEqual(thirdItems.map(\.normalizedPercent).reduce(0, +), 100)

        // Empty allocations return an empty list.
        var emptyConfig = equalThirds
        emptyConfig.tqqqPct = 0; emptyConfig.btcPct = 0; emptyConfig.gldPct = 0
        XCTAssertTrue(FundCreationPreset.normalizedAllocationMenuItems(for: emptyConfig).isEmpty)
    }

    func testFundCreationPresetPreservesZeroStrategyValuesAndOrdersAllocations() {
        var config = BacktestConfig()
        config.spxlPct = 0; config.vtiPct = 0.20; config.brgnxPct = 0
        config.tqqqPct = 0.50; config.btcPct = 0; config.gldPct = 0.30; config.slvPct = 0
        config.qqqPct = 0; config.soxxPct = 0; config.soxlPct = 0
        config.initialCash = 0
        config.targetAPY = 0
        config.minProfitUSD = 0
        config.inputMin = 0
        config.inputMid = 100
        config.inputMax = 200
        config.maxAtPct = -0.25
        config.accumulate = true

        XCTAssertEqual(FundCreationPreset.defaultTicker(for: config), "TQQQ")
        XCTAssertEqual(FundCreationPreset.orderedAllocations(for: config).map(\.ticker), ["TQQQ", "GLD", "VTI"])

        let preset = FundCreationPreset(from: config)
        XCTAssertEqual(preset.ticker, "TQQQ")
        XCTAssertEqual(preset.fields.targetApy, "0")
        XCTAssertEqual(preset.fields.inputMin, "0")
        XCTAssertEqual(preset.fields.minProfit, "0")
        XCTAssertNil(preset.simulatedInitialCash)
        XCTAssertNil(preset.simulatedInitialCashInput)

        var emptyConfig = config
        emptyConfig.vtiPct = 0; emptyConfig.tqqqPct = 0; emptyConfig.gldPct = 0
        XCTAssertNil(FundCreationPreset.defaultTicker(for: emptyConfig))
        XCTAssertTrue(FundCreationPreset.orderedAllocations(for: emptyConfig).isEmpty)
    }

    @MainActor
    func testCreateFundViewWithPresetStartsCleanNotDirtyAndLeavesRealCashBlank() {
        var config = BacktestConfig()
        config.spxlPct = 0; config.vtiPct = 0; config.brgnxPct = 0
        config.tqqqPct = 1.0; config.btcPct = 0; config.gldPct = 0; config.slvPct = 0
        config.qqqPct = 0; config.soxxPct = 0; config.soxlPct = 0
        config.initialCash = 15000
        config.targetAPY = 0.40
        config.minProfitUSD = 500
        config.accumulate = false

        let preset = FundCreationPreset(from: config, ticker: "TQQQ")
        let view = CreateFundView(preset: preset, onCreated: { _ in })
        XCTAssertFalse(view.isDirty, "Unmodified prefilled CreateFundView must not trigger discard confirmation")
        XCTAssertEqual(view.cashBalanceInput, "", "Simulated Backtest cash must not prefill real platform cash balance")
        XCTAssertEqual(preset.simulatedInitialCash, 15000)
        XCTAssertFalse(preset.isFromMultiAssetBlend)
    }

    func testNewPlatformHandoffDoesNotPersistSimulatedCashWithoutExplicitBalanceOrAffirmation() {
        var config = BacktestConfig()
        config.spxlPct = 0; config.vtiPct = 0; config.brgnxPct = 0
        config.tqqqPct = 1.0; config.btcPct = 0; config.gldPct = 0; config.slvPct = 0
        config.qqqPct = 0; config.soxxPct = 0; config.soxlPct = 0
        config.initialCash = 25000
        config.targetAPY = 0.35

        let preset = FundCreationPreset(from: config, ticker: "TQQQ")
        var fields = preset.fields
        fields.manageCash = false

        // 1. Default blank cash balance on a new platform creates an empty cash fund (no DEPOSIT).
        let defaultFunds = CreateFundView.buildFundsToCreate(
            platform: "fidelity",
            ticker: preset.ticker,
            fundType: preset.fundType,
            category: preset.category,
            fields: fields,
            cashBalance: "",
            existingFunds: [],
            today: "2026-12-27"
        )
        XCTAssertEqual(defaultFunds.map(\.id), ["fidelity-tqqq", "fidelity-cash"])
        XCTAssertTrue(defaultFunds[1].entries.isEmpty, "New-platform handoff with blank cash must not record a DEPOSIT from simulated cash")

        // 2. Explicitly entered actual balance records that exact DEPOSIT.
        let explicitFunds = CreateFundView.buildFundsToCreate(
            platform: "fidelity",
            ticker: preset.ticker,
            fundType: preset.fundType,
            category: preset.category,
            fields: fields,
            cashBalance: "2500",
            existingFunds: [],
            today: "2026-12-27"
        )
        XCTAssertEqual(explicitFunds.count, 2)
        XCTAssertEqual(explicitFunds[1].entries.count, 1)
        XCTAssertEqual(explicitFunds[1].entries[0].action, .DEPOSIT)
        XCTAssertEqual(explicitFunds[1].entries[0].amount, 2500)
        XCTAssertEqual(explicitFunds[1].entries[0].cash, 2500)

        // 3. Separate explicit affirmation using simulatedInitialCashInput records that affirmed balance.
        let affirmedCash = preset.simulatedInitialCashInput ?? ""
        XCTAssertEqual(affirmedCash, "25000")
        let affirmedFunds = CreateFundView.buildFundsToCreate(
            platform: "fidelity",
            ticker: preset.ticker,
            fundType: preset.fundType,
            category: preset.category,
            fields: fields,
            cashBalance: affirmedCash,
            existingFunds: [],
            today: "2026-12-27"
        )
        XCTAssertEqual(affirmedFunds.count, 2)
        XCTAssertEqual(affirmedFunds[1].entries.count, 1)
        XCTAssertEqual(affirmedFunds[1].entries[0].action, .DEPOSIT)
        XCTAssertEqual(affirmedFunds[1].entries[0].amount, 25000)

        // 4. Existing platform with a cash fund leaves the existing cash fund and balance untouched.
        var existingCashConfig = fundTypeDefaults[.cash] ?? FundConfig()
        existingCashConfig.fund_type = .cash
        let existingCashFund = FundData(
            platform: "robinhood",
            ticker: "cash",
            config: existingCashConfig,
            entries: [FundEntry(date: "2026-01-01", value: 1200, cash: 1200, action: .DEPOSIT, amount: 1200, fund_size: 1200)]
        )
        let existingPlatformFunds = CreateFundView.buildFundsToCreate(
            platform: "robinhood",
            ticker: preset.ticker,
            fundType: preset.fundType,
            category: preset.category,
            fields: fields,
            cashBalance: affirmedCash,
            existingFunds: [existingCashFund],
            today: "2026-12-27"
        )
        XCTAssertEqual(existingPlatformFunds.map(\.id), ["robinhood-tqqq"])
        XCTAssertEqual(existingPlatformFunds[0].config.cash_fund, "robinhood-cash")
        XCTAssertEqual(existingCashFund.entries.count, 1)
        XCTAssertEqual(existingCashFund.entries[0].cash, 1200)
    }

    func testBacktestDCAHelpStringsAreNonEmpty() {
        XCTAssertFalse(DCAHelp.initialCash.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        XCTAssertFalse(DCAHelp.cashApy.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }
}
#if os(macOS)
extension FormValidationTests {
    func testEditorSheetSizingAndIdentifiableIds() {
        XCTAssertEqual(FundEditor.sheetMinWidth, 480)
        XCTAssertEqual(FundEditor.sheetIdealWidth, 560)
        XCTAssertEqual(FundEditor.sheetMinHeight, 520)
        XCTAssertEqual(FundEditor.sheetIdealHeight, 620)
        XCTAssertLessThanOrEqual(FundEditor.sheetMinWidth, FundEditor.sheetIdealWidth)
        XCTAssertLessThanOrEqual(FundEditor.sheetMinHeight, FundEditor.sheetIdealHeight)

        let entry = FundEntry(date: "2026-01-01", value: 1000, action: .BUY, amount: 100)
        let fund = FundData(
            platform: "robinhood",
            ticker: "tqqq",
            config: FundConfig(fund_type: .stock, status: .active),
            entries: [entry]
        )

        let fundEditor = FundEditor.fund(fund)
        let entryEditorZero = FundEditor.entry(fund, entry, 0)
        let entryEditorOne = FundEditor.entry(fund, entry, 1)

        XCTAssertEqual(fundEditor.id, "fund:\(fund.id)")
        XCTAssertEqual(entryEditorZero.id, "entry:\(fund.id):0:\(entry.id)")
        XCTAssertNotEqual(fundEditor.id, entryEditorZero.id)
        XCTAssertNotEqual(entryEditorZero.id, entryEditorOne.id)
    }

    func testNewFundCommandBlockedWhileEditorOrSheetIsActive() {
        XCTAssertTrue(NewFundCommand.canRequestNewFund(hasAttachedSheet: false, isEditorActive: false))
        XCTAssertFalse(NewFundCommand.canRequestNewFund(hasAttachedSheet: true, isEditorActive: false))
        XCTAssertFalse(NewFundCommand.canRequestNewFund(hasAttachedSheet: false, isEditorActive: true))
        XCTAssertFalse(NewFundCommand.canRequestNewFund(hasAttachedSheet: true, isEditorActive: true))
    }

    func testContentViewNewFundRequestDropsWhileEditorIsActive() {
        XCTAssertEqual(
            ContentView.resolveNewFundRequest(
                newFundRequested: true,
                appearsActive: true,
                isStoreLoaded: true,
                showIntroGuide: false,
                isEditorActive: true
            ),
            .drop
        )
        XCTAssertEqual(
            ContentView.resolveNewFundRequest(
                newFundRequested: true,
                appearsActive: true,
                isStoreLoaded: true,
                showIntroGuide: false,
                isEditorActive: false
            ),
            .present
        )
        XCTAssertEqual(
            ContentView.resolveNewFundRequest(
                newFundRequested: true,
                appearsActive: false,
                isStoreLoaded: true,
                showIntroGuide: false,
                isEditorActive: true
            ),
            .wait
        )
        XCTAssertEqual(
            ContentView.resolveNewFundRequest(
                newFundRequested: true,
                appearsActive: true,
                isStoreLoaded: false,
                showIntroGuide: false,
                isEditorActive: false
            ),
            .wait
        )
        XCTAssertEqual(
            ContentView.resolveNewFundRequest(
                newFundRequested: true,
                appearsActive: true,
                isStoreLoaded: true,
                showIntroGuide: true,
                isEditorActive: false
            ),
            .wait
        )
        XCTAssertEqual(
            ContentView.resolveNewFundRequest(
                newFundRequested: false,
                appearsActive: true,
                isStoreLoaded: true,
                showIntroGuide: false,
                isEditorActive: false
            ),
            .wait
        )
    }

    func testContentViewNewFundRequestWaitsForLaunchWelcomeDecision() {
        // Store ready, but launch-welcome decision not yet handled -> wait
        XCTAssertEqual(
            ContentView.resolveNewFundRequest(
                newFundRequested: true,
                appearsActive: true,
                isStoreLoaded: true,
                hasHandledLaunchWelcome: false,
                showIntroGuide: false,
                isEditorActive: false
            ),
            .wait
        )
        // Launch-welcome decision handled and welcome sheet is visible -> wait
        XCTAssertEqual(
            ContentView.resolveNewFundRequest(
                newFundRequested: true,
                appearsActive: true,
                isStoreLoaded: true,
                hasHandledLaunchWelcome: true,
                showIntroGuide: true,
                isEditorActive: false
            ),
            .wait
        )
        // Launch-welcome decision handled and welcome sheet dismissed/skipped -> present
        XCTAssertEqual(
            ContentView.resolveNewFundRequest(
                newFundRequested: true,
                appearsActive: true,
                isStoreLoaded: true,
                hasHandledLaunchWelcome: true,
                showIntroGuide: false,
                isEditorActive: false
            ),
            .present
        )
    }

    func testMacContentViewNotificationGateDefersWhileEditorIsActiveAndFlushesOnClose() {
        var gate = MacContentView.NotificationGate()

        // Immediate pass-through when editor is inactive
        XCTAssertEqual(gate.receiveNavigation(.fund("robinhood-tqqq"), isEditorActive: false), .fund("robinhood-tqqq"))
        XCTAssertEqual(gate.receiveShowAddEntry(fundId: "robinhood-tqqq", isEditorActive: false), "robinhood-tqqq")
        XCTAssertNil(gate.deferredNavigation)
        XCTAssertNil(gate.deferredAddEntryFundId)

        // Deferred while editor is active
        XCTAssertNil(gate.receiveNavigation(.fund("robinhood-spy"), isEditorActive: true))
        XCTAssertNil(gate.receiveShowAddEntry(fundId: "robinhood-spy", isEditorActive: true))
        XCTAssertEqual(gate.deferredNavigation, .fund("robinhood-spy"))
        XCTAssertEqual(gate.deferredAddEntryFundId, "robinhood-spy")

        // Flush returns both and resets the queue
        let flushed = gate.takeDeferred()
        XCTAssertEqual(flushed.navigation, .fund("robinhood-spy"))
        XCTAssertEqual(flushed.addEntryFundId, "robinhood-spy")
        XCTAssertNil(gate.deferredNavigation)
        XCTAssertNil(gate.deferredAddEntryFundId)

        // Switching to dashboard while active clears any stale deferred add-entry
        XCTAssertNil(gate.receiveShowAddEntry(fundId: "robinhood-spy", isEditorActive: true))
        XCTAssertNil(gate.receiveNavigation(.dashboard, isEditorActive: true))
        let dashboardFlush = gate.takeDeferred()
        XCTAssertEqual(dashboardFlush.navigation, .dashboard)
        XCTAssertNil(dashboardFlush.addEntryFundId)
    }

    @MainActor
    func testFundEditorNativeSheetDirtyEscapeCancelAndSaveInNormalWindow() async {
        let store = FundDataStore(store: makeIsolatedFundStore())
        await store.loadIfNeeded()

        let fund = FundData(
            platform: "robinhood",
            ticker: "tqqq",
            config: FundConfig(
                fund_type: .stock,
                status: .active,
                target_apy: 0.25,
                interval_days: 7,
                input_min_usd: 100,
                input_mid_usd: 150,
                input_max_usd: 200,
                max_at_pct: -0.25,
                min_profit_usd: 100
            ),
            entries: []
        )
        let added = await store.addFunds([fund])
        XCTAssertTrue(added)

        let controller = EditorSheetHarnessController(fund: fund, store: store)
        let host = NSHostingView(rootView: EditorSheetHarnessView(controller: controller))
        let window = KeyableEditorSheetTestWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1200, height: 800),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.contentView = host
        NSApplication.shared.activate()
        window.makeKeyAndOrderFront(nil)
        window.layoutIfNeeded()

        defer {
            while let nested = window.attachedSheet?.attachedSheet {
                window.attachedSheet?.endSheet(nested)
            }
            if let sheet = window.attachedSheet {
                window.endSheet(sheet)
            }
            window.orderOut(nil)
            window.contentView = nil
        }

        let becameKey = await waitUntil { window.isKeyWindow }
        XCTAssertTrue(becameKey, "Expected normally sized macOS window to become key")

        // 1. Present dirty FundEditorForm in a native sheet and verify Escape/Cancel triggers discard confirmation
        // instead of silently dismissing unsaved edits.
        controller.isDirty = true
        controller.activeFormSheet = EditorSheetItem(id: "dirty-fund")
        let dirtyAttached = await waitUntil { window.attachedSheet != nil }
        XCTAssertTrue(dirtyAttached, "Expected native macOS sheet to attach for FundEditorForm")
        guard let dirtySheet = window.attachedSheet else {
            XCTFail("Expected attachedSheet when FundEditorForm is presented")
            return
        }
        XCTAssertGreaterThanOrEqual(dirtySheet.frame.width, FundEditor.sheetMinWidth - 1)
        XCTAssertGreaterThanOrEqual(dirtySheet.frame.height, FundEditor.sheetMinHeight - 1)
        XCTAssertLessThanOrEqual(dirtySheet.frame.width, window.frame.width)
        XCTAssertLessThanOrEqual(dirtySheet.frame.height, window.frame.height)

        let escapeEvent = NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: dirtySheet.windowNumber,
            context: nil,
            characters: "\u{1b}",
            charactersIgnoringModifiers: "\u{1b}",
            isARepeat: false,
            keyCode: 53
        )
        let handledEscape = escapeEvent.map { dirtySheet.performKeyEquivalent(with: $0) } ?? false
        if !handledEscape {
            _ = pressButton(titled: "Cancel", in: dirtySheet.contentView)
        }

        let confirmAttached = await waitUntil { dirtySheet.attachedSheet != nil }
        XCTAssertTrue(
            confirmAttached,
            "Expected dirty Escape/Cancel to present the unsaved-changes discard confirmation dialog"
        )
        XCTAssertNotNil(window.attachedSheet, "Dirty editor sheet must remain open while discard confirmation is shown")
        XCTAssertNotNil(controller.activeFormSheet, "Dirty editor binding must remain non-nil until discard is confirmed")

        guard let confirmSheet = dirtySheet.attachedSheet,
              pressButton(titled: "Discard Changes", in: confirmSheet.contentView) else {
            XCTFail("Expected Discard Changes button in unsaved-changes confirmation dialog")
            return
        }
        let dirtyDismissed = await waitUntil { window.attachedSheet == nil && controller.activeFormSheet == nil }
        XCTAssertTrue(
            dirtyDismissed,
            "Expected confirming Discard Changes to dismiss the native editor sheet"
        )

        // 2. Present EditFundView in a native macOS sheet backed by the isolated store and verify saving dismisses cleanly.
        controller.showEditFundSheet = true
        let editAttached = await waitUntil { window.attachedSheet != nil }
        XCTAssertTrue(editAttached, "Expected native macOS sheet to attach for EditFundView")
        guard let editSheet = window.attachedSheet else {
            XCTFail("Expected attachedSheet when EditFundView is presented")
            return
        }
        editSheet.layoutIfNeeded()
        try? await Task.sleep(for: .milliseconds(50))
        XCTAssertGreaterThanOrEqual(editSheet.frame.width, FundEditor.sheetMinWidth - 1)
        XCTAssertGreaterThanOrEqual(editSheet.frame.height, FundEditor.sheetMinHeight - 1)

        // Trigger Save via native Command-S shortcut (.keyboardShortcut("s")) or Accessibility/NSButton press.
        let saveShortcutEvent = NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: [.command],
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: editSheet.windowNumber,
            context: nil,
            characters: "s",
            charactersIgnoringModifiers: "s",
            isARepeat: false,
            keyCode: 1
        )
        let handledSaveShortcut = saveShortcutEvent.map { editSheet.performKeyEquivalent(with: $0) } ?? false
        if !handledSaveShortcut {
            XCTAssertTrue(
                pressButton(titled: "Save", in: editSheet.contentView),
                "Expected Save shortcut (Command-S) or Save button in EditFundView native macOS sheet"
            )
        }

        let savedAndDismissed = await waitUntil(timeout: 3.0) {
            window.attachedSheet == nil
                && !controller.showEditFundSheet
                && controller.savedFundIds == [fund.id]
        }
        XCTAssertTrue(
            savedAndDismissed,
            "Expected Save in EditFundView native macOS sheet to persist to the isolated store and dismiss the sheet " +
            "(attachedSheet=\(window.attachedSheet != nil), showEditFundSheet=\(controller.showEditFundSheet), savedFundIds=\(controller.savedFundIds))"
        )
    }

    @MainActor
    private func waitUntil(
        timeout: TimeInterval = 2.0,
        condition: () -> Bool
    ) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() {
                return true
            }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return condition()
    }

    @MainActor
    private func pressButton(titled title: String, in view: NSView?) -> Bool {
        if let button = findNSButton(titled: title, in: view) {
            button.performClick(nil)
            return true
        }
        if let element = findAccessibilityButton(titled: title, in: view) {
            return element.accessibilityPerformPress()
        }
        return false
    }

    @MainActor
    private func findNSButton(titled title: String, in view: NSView?) -> NSButton? {
        guard let view else { return nil }
        if let button = view as? NSButton,
           button.title == title
            || button.attributedTitle.string == title
            || button.accessibilityTitle() == title {
            return button
        }
        for subview in view.subviews {
            if let match = findNSButton(titled: title, in: subview) {
                return match
            }
        }
        return nil
    }

    @MainActor
    private func findAccessibilityButton(titled title: String, in object: Any?) -> (any NSAccessibilityProtocol)? {
        var visited: Set<ObjectIdentifier> = []
        return findAccessibilityButton(titled: title, in: object, visited: &visited)
    }

    @MainActor
    private func findAccessibilityButton(
        titled title: String,
        in object: Any?,
        visited: inout Set<ObjectIdentifier>
    ) -> (any NSAccessibilityProtocol)? {
        guard let element = object as? (any NSAccessibilityProtocol) else { return nil }
        let identifier = ObjectIdentifier(element as AnyObject)
        guard visited.insert(identifier).inserted else { return nil }

        let role = element.accessibilityRole()
        let elementTitle = element.accessibilityTitle()
        let elementLabel = element.accessibilityLabel()
        if role == .button && (elementTitle == title || elementLabel == title) {
            return element
        }
        if let children = element.accessibilityChildren() {
            for child in children {
                if let match = findAccessibilityButton(titled: title, in: child, visited: &visited) {
                    return match
                }
            }
        }
        if let view = element as? NSView {
            for subview in view.subviews {
                if let match = findAccessibilityButton(titled: title, in: subview, visited: &visited) {
                    return match
                }
            }
        }
        return nil
    }
}

private final class KeyableEditorSheetTestWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

private struct EditorSheetItem: Identifiable, Equatable {
    let id: String
}

@MainActor @Observable
private final class EditorSheetHarnessController {
    let fund: FundData
    let store: FundDataStore
    var activeFormSheet: EditorSheetItem? = nil
    var isDirty = false
    var showEditFundSheet = false
    var savedFundIds: [String] = []

    init(fund: FundData, store: FundDataStore) {
        self.fund = fund
        self.store = store
    }
}

private struct EditorSheetHarnessView: View {
    @Bindable var controller: EditorSheetHarnessController

    var body: some View {
        Color.clear
            .frame(minWidth: 1200, minHeight: 800)
            .sheet(item: $controller.activeFormSheet) { _ in
                FundEditorForm(
                    title: "Edit Fund",
                    isSaving: false,
                    canSave: true,
                    isDirty: controller.isDirty,
                    save: {
                        controller.activeFormSheet = nil
                    },
                    content: {
                        Text("Editor body")
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                )
                .frame(
                    minWidth: FundEditor.sheetMinWidth,
                    idealWidth: FundEditor.sheetIdealWidth,
                    minHeight: FundEditor.sheetMinHeight,
                    idealHeight: FundEditor.sheetIdealHeight
                )
            }
            .sheet(isPresented: $controller.showEditFundSheet) {
                EditFundView(
                    fund: controller.fund,
                    store: controller.store,
                    onSaved: { (savedId: String) in
                        controller.savedFundIds.append(savedId)
                    }
                )
                .frame(
                    minWidth: FundEditor.sheetMinWidth,
                    idealWidth: FundEditor.sheetIdealWidth,
                    minHeight: FundEditor.sheetMinHeight,
                    idealHeight: FundEditor.sheetIdealHeight
                )
            }
    }
}
#endif
