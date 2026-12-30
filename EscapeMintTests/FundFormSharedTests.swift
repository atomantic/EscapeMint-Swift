import XCTest
@testable import EscapeMint

final class FundFormSharedTests: XCTestCase {

    private let usLocale = Locale(identifier: "en_US_POSIX")

    // MARK: - Numeric validation

    func testNumericFieldsValidWithDefaultsAndBlanks() {
        let defaults = FundFormFields()
        XCTAssertTrue(defaults.numericFieldsValid(isTradingFund: true, locale: usLocale))

        var blanks = FundFormFields()
        blanks.targetApy = ""
        blanks.intervalDays = ""
        blanks.inputMin = ""
        blanks.inputMid = ""
        blanks.inputMax = ""
        blanks.minProfit = ""
        blanks.maxAtPct = ""
        blanks.fallbackEnabled = true
        blanks.fallbackDrawdownPct = ""
        blanks.fallbackMADays = ""
        XCTAssertTrue(blanks.numericFieldsValid(isTradingFund: true, extraChecks: [("", .decimal)], locale: usLocale))
    }

    func testNumericFieldsRejectsEachCommonField() {
        let mutations: [(String, (inout FundFormFields) -> Void)] = [
            ("targetApy", { $0.targetApy = "abc" }),
            ("intervalDays non-int", { $0.intervalDays = "7.5" }),
            ("inputMin", { $0.inputMin = "nope" }),
            ("inputMid", { $0.inputMid = "12..3" }),
            ("inputMax", { $0.inputMax = "$bad" }),
            ("minProfit", { $0.minProfit = "nan" }),
            ("maxAtPct", { $0.maxAtPct = "25%" }),
        ]

        for (label, mutate) in mutations {
            var fields = FundFormFields()
            mutate(&fields)
            XCTAssertFalse(fields.numericFieldsValid(isTradingFund: true, locale: usLocale), "Expected invalid for \(label)")
        }
    }

    func testNumericFieldsValidatesCallerExtraChecks() {
        let fields = FundFormFields()
        // Create-mode cashBalance check
        XCTAssertTrue(fields.numericFieldsValid(isTradingFund: true, extraChecks: [("$1,250.50", .decimal)], locale: usLocale))
        XCTAssertFalse(fields.numericFieldsValid(isTradingFund: true, extraChecks: [("bad", .decimal)], locale: usLocale))

        // Edit-mode dollarDecimals check
        XCTAssertTrue(fields.numericFieldsValid(isTradingFund: false, extraChecks: [("5", .integer)], locale: usLocale))
        XCTAssertFalse(fields.numericFieldsValid(isTradingFund: false, extraChecks: [("2.5", .integer)], locale: usLocale))
    }

    func testNumericFieldsValidatesFallbackOnlyWhenTradingAndEnabled() {
        var fields = FundFormFields()
        fields.fallbackDrawdownPct = "bad"
        fields.fallbackMADays = "200.5"

        // Ignored when fallback is disabled
        fields.fallbackEnabled = false
        XCTAssertTrue(fields.numericFieldsValid(isTradingFund: true, locale: usLocale))

        // Ignored for non-trading funds even if fallbackEnabled is true
        fields.fallbackEnabled = true
        XCTAssertFalse(fields.numericFieldsValid(isTradingFund: true, locale: usLocale))
        XCTAssertTrue(fields.numericFieldsValid(isTradingFund: false, locale: usLocale))

        // Fails individually for drawdown or MA days
        var badDrawdown = FundFormFields()
        badDrawdown.fallbackEnabled = true
        badDrawdown.fallbackDrawdownPct = "sixty"
        XCTAssertFalse(badDrawdown.numericFieldsValid(isTradingFund: true, locale: usLocale))

        var badMA = FundFormFields()
        badMA.fallbackEnabled = true
        badMA.fallbackMADays = "200.5"
        XCTAssertFalse(badMA.numericFieldsValid(isTradingFund: true, locale: usLocale))
    }

    func testNumericFieldsRejectsOutOfRangeIntervalMovingAverageAndDollarDecimals() {
        var zeroInterval = FundFormFields()
        zeroInterval.intervalDays = "0"
        XCTAssertTrue(zeroInterval.numericFieldsValid(isTradingFund: true, locale: usLocale), "Expected 0 to be valid as disabled interval")

        var negativeInterval = FundFormFields()
        negativeInterval.intervalDays = "-5"
        XCTAssertFalse(negativeInterval.numericFieldsValid(isTradingFund: true, locale: usLocale), "Expected negative interval to be invalid")

        for badMA in ["0", "-10"] {
            var fields = FundFormFields()
            fields.fallbackEnabled = true
            fields.fallbackMADays = badMA
            XCTAssertFalse(fields.numericFieldsValid(isTradingFund: true, locale: usLocale), "Expected invalid MA \(badMA)")
        }

        let validFields = FundFormFields()
        XCTAssertTrue(validFields.numericFieldsValid(isTradingFund: false, extraChecks: [("0", .dollarDecimals)], locale: usLocale))
        XCTAssertTrue(validFields.numericFieldsValid(isTradingFund: false, extraChecks: [("8", .dollarDecimals)], locale: usLocale))
        XCTAssertTrue(validFields.numericFieldsValid(isTradingFund: false, extraChecks: [("", .dollarDecimals)], locale: usLocale))
        XCTAssertFalse(validFields.numericFieldsValid(isTradingFund: false, extraChecks: [("-1", .dollarDecimals)], locale: usLocale))
        XCTAssertFalse(validFields.numericFieldsValid(isTradingFund: false, extraChecks: [("99", .dollarDecimals)], locale: usLocale))
    }

    func testInvalidDCAFieldNamesReportsInvalidFieldsInOrder() {
        let defaults = FundFormFields()
        XCTAssertEqual(defaults.invalidDCAFieldNames(locale: usLocale), [])

        var invalid = FundFormFields()
        invalid.targetApy = "bad"
        invalid.intervalDays = "-1"
        invalid.inputMin = ""
        invalid.inputMid = "12..3"
        invalid.inputMax = "200"
        invalid.maxAtPct = "25%"
        XCTAssertEqual(
            invalid.invalidDCAFieldNames(locale: usLocale),
            ["Target APY", "Interval", "Mid DCA", "Max threshold"]
        )
    }

    func testInvalidOptionsFieldNamesHandlesExtraAndConditionalFallbackChecks() {
        var fields = FundFormFields()
        fields.minProfit = "bad"
        fields.fallbackEnabled = true
        fields.fallbackDrawdownPct = "sixty"
        fields.fallbackMADays = "0"

        let cashCheck: [FundFormFields.NumericCheck] = [
            .init(label: "Cash balance", value: "nope", kind: .decimal),
        ]

        // Trading fund with fallback enabled includes Min profit, extra Cash balance, and fallback checks in order.
        XCTAssertEqual(
            fields.invalidOptionsFieldNames(isTradingFund: true, extraChecks: cashCheck, locale: usLocale),
            ["Min profit", "Cash balance", "Drawdown", "Moving average"]
        )

        // Non-trading fund skips fallback checks even when fallbackEnabled is true.
        XCTAssertEqual(
            fields.invalidOptionsFieldNames(isTradingFund: false, extraChecks: cashCheck, locale: usLocale),
            ["Min profit", "Cash balance"]
        )

        // Fallback disabled skips fallback checks for trading funds too.
        fields.fallbackEnabled = false
        XCTAssertEqual(
            fields.invalidOptionsFieldNames(isTradingFund: true, locale: usLocale),
            ["Min profit"]
        )

        // Valid extra cash check and blank fields produce no invalid names.
        let validFields = FundFormFields()
        XCTAssertEqual(
            validFields.invalidOptionsFieldNames(
                isTradingFund: true,
                extraChecks: [.init(label: "Cash balance", value: "$1,250.50", kind: .decimal)],
                locale: usLocale
            ),
            []
        )
    }

    func testGroupedValidationChecksWorkWithFormTabValidation() {
        var fields = FundFormFields()
        fields.targetApy = "bad"
        fields.fallbackEnabled = true
        fields.fallbackMADays = "0"

        let createTabs = FormTabValidation.validate(
            tabs: [
                0: fields.dcaValidationChecks,
                1: fields.optionsValidationChecks(
                    isTradingFund: true,
                    extraChecks: [.init(label: "Cash balance", value: "100", kind: .decimal)]
                ),
            ],
            locale: usLocale
        )
        XCTAssertTrue(createTabs.hasError(inTab: 0))
        XCTAssertTrue(createTabs.hasError(inTab: 1))

        fields.targetApy = "25"
        let editTabs = FormTabValidation.validate(
            tabs: [
                0: [("2", .dollarDecimals)],
                1: fields.dcaValidationChecks,
                2: fields.optionsValidationChecks(isTradingFund: true),
            ],
            locale: usLocale
        )
        XCTAssertFalse(editTabs.hasError(inTab: 0))
        XCTAssertFalse(editTabs.hasError(inTab: 1))
        XCTAssertTrue(editTabs.hasError(inTab: 2))
    }

    // MARK: - Fallback save normalization (Create mode)

    func testApplyFallbackCreateModeSkippedWhenDisabledOrNonTrading() {
        var fields = FundFormFields()
        fields.fallbackEnabled = false
        var config = FundConfig()
        fields.applyFallback(to: &config, ticker: "TQQQ", mode: .create(isTradingFund: true))
        XCTAssertNil(config.fallback_enabled)
        XCTAssertNil(config.fallback_ticker)
        XCTAssertNil(config.fallback_drawdown)
        XCTAssertNil(config.fallback_ma_days)

        fields.fallbackEnabled = true
        var cashConfig = FundConfig()
        fields.applyFallback(to: &cashConfig, ticker: "cash", mode: .create(isTradingFund: false))
        XCTAssertNil(cashConfig.fallback_enabled)
        XCTAssertNil(cashConfig.fallback_ticker)
    }

    func testApplyFallbackCreateModeDefaultsUnknownTickerToQQQ() {
        var fields = FundFormFields()
        fields.fallbackEnabled = true
        fields.fallbackTicker = "   "
        fields.fallbackDrawdownPct = "50"
        fields.fallbackMADays = "150"

        var config = FundConfig()
        fields.applyFallback(to: &config, ticker: "NVDA", mode: .create(isTradingFund: true))
        XCTAssertEqual(config.fallback_enabled, true)
        XCTAssertEqual(config.fallback_ticker, "qqq")
        XCTAssertEqual(config.fallback_drawdown ?? 0, 0.50, accuracy: 0.0001)
        XCTAssertEqual(config.fallback_ma_days, 150)
    }

    func testApplyFallbackCreateModeUsesSuggestedOrTypedTickerAndClampsDefaults() {
        var suggested = FundFormFields()
        suggested.fallbackEnabled = true
        suggested.fallbackTicker = ""
        suggested.fallbackDrawdownPct = "0"
        suggested.fallbackMADays = "-10"

        var config1 = FundConfig()
        suggested.applyFallback(to: &config1, ticker: "  SOXL ", mode: .create(isTradingFund: true))
        XCTAssertEqual(config1.fallback_enabled, true)
        XCTAssertEqual(config1.fallback_ticker, "soxx")
        XCTAssertEqual(config1.fallback_drawdown ?? 0, 0.60, accuracy: 0.0001)
        XCTAssertEqual(config1.fallback_ma_days, 200)

        var typed = FundFormFields()
        typed.fallbackEnabled = true
        typed.fallbackTicker = "  VOO "
        typed.fallbackDrawdownPct = "45"
        typed.fallbackMADays = "180"

        var config2 = FundConfig()
        typed.applyFallback(to: &config2, ticker: "TQQQ", mode: .create(isTradingFund: true))
        XCTAssertEqual(config2.fallback_enabled, true)
        XCTAssertEqual(config2.fallback_ticker, "voo")
        XCTAssertEqual(config2.fallback_drawdown ?? 0, 0.45, accuracy: 0.0001)
        XCTAssertEqual(config2.fallback_ma_days, 180)
    }

    // MARK: - Fallback save normalization (Edit mode)

    func testApplyFallbackEditModePreservesNilVsFalse() {
        var fields = FundFormFields()
        fields.fallbackEnabled = false

        var neverEnabled = FundConfig()
        fields.applyFallback(to: &neverEnabled, ticker: "tqqq", mode: .edit(existingEnabled: nil))
        XCTAssertNil(neverEnabled.fallback_enabled)

        var previouslyEnabled = FundConfig()
        previouslyEnabled.fallback_enabled = true
        fields.applyFallback(to: &previouslyEnabled, ticker: "tqqq", mode: .edit(existingEnabled: true))
        XCTAssertEqual(previouslyEnabled.fallback_enabled, false)

        var previouslyDisabled = FundConfig()
        previouslyDisabled.fallback_enabled = false
        fields.applyFallback(to: &previouslyDisabled, ticker: "tqqq", mode: .edit(existingEnabled: false))
        XCTAssertEqual(previouslyDisabled.fallback_enabled, false)
    }

    func testApplyFallbackEditModeEnabledDoesNotForceQQQForUnknownTicker() {
        var fields = FundFormFields()
        fields.fallbackEnabled = true
        fields.fallbackTicker = ""
        fields.fallbackDrawdownPct = "55"
        fields.fallbackMADays = "100"

        var unknownConfig = FundConfig()
        fields.applyFallback(to: &unknownConfig, ticker: "nvda", mode: .edit(existingEnabled: nil))
        XCTAssertEqual(unknownConfig.fallback_enabled, true)
        XCTAssertNil(unknownConfig.fallback_ticker)
        XCTAssertEqual(unknownConfig.fallback_drawdown ?? 0, 0.55, accuracy: 0.0001)
        XCTAssertEqual(unknownConfig.fallback_ma_days, 100)

        var knownConfig = FundConfig()
        fields.applyFallback(to: &knownConfig, ticker: "spxl", mode: .edit(existingEnabled: nil))
        XCTAssertEqual(knownConfig.fallback_enabled, true)
        XCTAssertEqual(knownConfig.fallback_ticker, "spy")
    }

    // MARK: - Init from existing fund

    func testInitFromFundUsesEngineDefaultsAndSuggestedFallback() {
        let fund = FundData(
            platform: "broker",
            ticker: "tqqq",
            config: FundConfig(fund_type: .stock, target_apy: 0.25, max_at_pct: -0.30),
            entries: []
        )
        let fields = FundFormFields(from: fund)
        XCTAssertEqual(fields.targetApy, "25")
        XCTAssertEqual(fields.maxAtPct, "30")
        XCTAssertEqual(fields.intervalDays, "7")
        XCTAssertTrue(fields.manageCash)
        XCTAssertFalse(fields.accumulate)
        XCTAssertFalse(fields.fallbackEnabled)
        XCTAssertEqual(fields.fallbackTicker, "qqq")
        XCTAssertEqual(fields.fallbackDrawdownPct, "60")
        XCTAssertEqual(fields.fallbackMADays, "200")
        XCTAssertEqual(fields.cashApy, "")
    }

    // MARK: - Cash APY & Non-Negative Decimal Validation

    func testNonNegativeDecimalValidation() {
        XCTAssertTrue(isValidNumericInput("", kind: .nonNegativeDecimal, locale: usLocale))
        XCTAssertTrue(isValidNumericInput("0", kind: .nonNegativeDecimal, locale: usLocale))
        XCTAssertTrue(isValidNumericInput("4.5", kind: .nonNegativeDecimal, locale: usLocale))
        XCTAssertTrue(isValidNumericInput("$1,250.50", kind: .nonNegativeDecimal, locale: usLocale))
        XCTAssertNil(numericInputValidationError("4.5", kind: .nonNegativeDecimal, locale: usLocale))

        XCTAssertFalse(isValidNumericInput("-0.01", kind: .nonNegativeDecimal, locale: usLocale))
        XCTAssertEqual(numericInputValidationError("-100", kind: .nonNegativeDecimal, locale: usLocale), "Must be 0 or greater")
        XCTAssertEqual(numericInputValidationError("abc", kind: .nonNegativeDecimal, locale: usLocale), "Not a number")
    }

    func testCashApyDisplayFormatting() {
        XCTAssertEqual(cashApyDisplay(stored: 0.04), "4")
        XCTAssertEqual(cashApyDisplay(stored: 0.044), "4.4")
        XCTAssertEqual(cashApyDisplay(stored: 0.05), "5")
        XCTAssertEqual(cashApyDisplay(stored: 0.045), "4.5")
        XCTAssertEqual(cashApyDisplay(stored: 0.0), "0")
        XCTAssertEqual(cashApyDisplay(stored: -0.0), "0")
        XCTAssertEqual(cashApyDisplay(stored: -0.005), "-0.5")
        XCTAssertEqual(cashApyDisplay(stored: -0.01), "-1")
        XCTAssertEqual(cashApyDisplay(stored: 0.041234567), "4.1234567")
        XCTAssertEqual(cashApyDisplay(stored: nil), "")
    }

    func testApplyDefaultsPopulatesCashApyForEveryFundType() {
        XCTAssertEqual(FundFormFields(defaultsFor: .cash).cashApy, "4")
        XCTAssertEqual(FundFormFields(defaultsFor: .stock).cashApy, "4.4")
        XCTAssertEqual(FundFormFields(defaultsFor: .crypto).cashApy, "5")
        XCTAssertEqual(FundFormFields(defaultsFor: .derivatives).cashApy, "5")
    }

    func testInitFromFundAndValidationForCashApy() {
        let fund = FundData(
            platform: "broker",
            ticker: "cash",
            config: FundConfig(fund_type: .cash, cash_apy: 0.045),
            entries: []
        )
        var fields = FundFormFields(from: fund)
        XCTAssertEqual(fields.cashApy, "4.5")
        XCTAssertTrue(fields.numericFieldsValid(isTradingFund: true, locale: usLocale))

        fields.cashApy = "-1.5"
        XCTAssertFalse(fields.numericFieldsValid(isTradingFund: true, locale: usLocale))
        XCTAssertEqual(fields.invalidOptionsFieldNames(isTradingFund: true, locale: usLocale), ["Cash APY"])

        fields.cashApy = "bad"
        XCTAssertFalse(fields.numericFieldsValid(isTradingFund: true, locale: usLocale))
        XCTAssertEqual(fields.invalidOptionsFieldNames(isTradingFund: true, locale: usLocale), ["Cash APY"])

        fields.cashApy = ""
        XCTAssertTrue(fields.numericFieldsValid(isTradingFund: true, locale: usLocale))
    }

    func testCashApyPreservesUnchangedLegacyNegativeHighPrecisionAndNil() {
        // Legacy negative rate is displayed without clamping, allowed while unchanged, and preserved exactly.
        let legacyFund = FundData(
            platform: "broker",
            ticker: "cash",
            config: FundConfig(fund_type: .cash, cash_apy: -0.005),
            entries: []
        )
        var legacyFields = FundFormFields(from: legacyFund)
        XCTAssertEqual(legacyFields.cashApy, "-0.5")
        XCTAssertTrue(isValidNumericInput(legacyFields.cashApy, kind: legacyFields.cashApyValidationKind, locale: usLocale))
        XCTAssertTrue(legacyFields.numericFieldsValid(isTradingFund: true, locale: usLocale))
        XCTAssertEqual(legacyFields.resolvedCashApy(original: -0.005, locale: usLocale), -0.005)

        // Newly entered negative value is rejected per policy even when the fund had a legacy negative rate.
        legacyFields.cashApy = "-0.6"
        XCTAssertEqual(
            numericInputValidationError(legacyFields.cashApy, kind: legacyFields.cashApyValidationKind, locale: usLocale),
            "Must be 0 or greater"
        )
        XCTAssertFalse(legacyFields.numericFieldsValid(isTradingFund: true, locale: usLocale))
        XCTAssertEqual(legacyFields.invalidOptionsFieldNames(isTradingFund: true, locale: usLocale), ["Cash APY"])

        // Explicit positive update and explicit blank clear work as expected.
        legacyFields.cashApy = "3.25"
        XCTAssertTrue(legacyFields.numericFieldsValid(isTradingFund: true, locale: usLocale))
        XCTAssertEqual(legacyFields.resolvedCashApy(original: -0.005, locale: usLocale) ?? 0, 0.0325, accuracy: 1e-12)

        legacyFields.cashApy = ""
        XCTAssertTrue(legacyFields.numericFieldsValid(isTradingFund: true, locale: usLocale))
        XCTAssertEqual(legacyFields.resolvedCashApy(original: -0.005, locale: usLocale), 0)

        // High-precision rate (including > 8 fractional digits) is preserved bit-for-bit when unchanged.
        let highPrecision = 0.041234567
        let highPrecisionFund = FundData(
            platform: "broker",
            ticker: "cash",
            config: FundConfig(fund_type: .cash, cash_apy: highPrecision),
            entries: []
        )
        var highPrecisionFields = FundFormFields(from: highPrecisionFund)
        XCTAssertEqual(highPrecisionFields.cashApy, "4.1234567")
        XCTAssertEqual(highPrecisionFields.resolvedCashApy(original: highPrecision, locale: usLocale), highPrecision)

        let ultraPrecision = 0.041234567891234
        let ultraFund = FundData(
            platform: "broker",
            ticker: "cash",
            config: FundConfig(fund_type: .cash, cash_apy: ultraPrecision),
            entries: []
        )
        let ultraFields = FundFormFields(from: ultraFund)
        XCTAssertEqual(ultraFields.resolvedCashApy(original: ultraPrecision, locale: usLocale), ultraPrecision)

        highPrecisionFields.cashApy = "4.5"
        XCTAssertEqual(highPrecisionFields.resolvedCashApy(original: highPrecision, locale: usLocale) ?? 0, 0.045, accuracy: 1e-12)

        // Nil rate remains nil when unchanged, rejects newly entered negatives, and updates explicitly.
        let nilFund = FundData(
            platform: "broker",
            ticker: "tqqq",
            config: FundConfig(fund_type: .stock, cash_apy: nil),
            entries: []
        )
        var nilFields = FundFormFields(from: nilFund)
        XCTAssertEqual(nilFields.cashApy, "")
        XCTAssertNil(nilFields.resolvedCashApy(original: nil, locale: usLocale))

        nilFields.cashApy = "-0.5"
        XCTAssertFalse(nilFields.numericFieldsValid(isTradingFund: true, locale: usLocale))

        nilFields.cashApy = "4.25"
        XCTAssertTrue(nilFields.numericFieldsValid(isTradingFund: true, locale: usLocale))
        XCTAssertEqual(nilFields.resolvedCashApy(original: nil, locale: usLocale) ?? 0, 0.0425, accuracy: 1e-12)
    }

    // MARK: - Field Input Traits

    func testNumericFieldKindsRequestDecimalPadKeyboard() {
        let numericKinds: [NumericFieldKind] = [
            .decimal,
            .nonNegativeDecimal,
            .nonNegativeDecimalOrLegacy("-0.5"),
            .integer,
            .boundedInteger(),
            .dollarDecimals,
            .nonNegativeDays,
            .positiveDays,
        ]
        let expected = FormFieldInputTraits(
            keyboard: .decimalPad,
            capitalization: .standard,
            disablesAutocorrection: false
        )

        for kind in numericKinds {
            XCTAssertEqual(kind.inputTraits, expected, "Expected decimalPad traits for \(kind)")
        }
    }

    func testTickerFieldKindRequestsUppercaseStandardKeyboardWithoutAutocorrection() {
        XCTAssertEqual(
            NumericFieldKind.ticker.inputTraits,
            FormFieldInputTraits(
                keyboard: .standard,
                capitalization: .uppercase,
                disablesAutocorrection: true
            )
        )
    }

    func testGenericTextFieldKindRequestsStandardKeyboardWithoutForcedUppercase() {
        XCTAssertEqual(
            NumericFieldKind.text.inputTraits,
            FormFieldInputTraits(
                keyboard: .standard,
                capitalization: .standard,
                disablesAutocorrection: false
            )
        )
    }

    func testTickerAndTextFieldKindsAllowAlphabeticAndBlankInput() {
        for sample in ["", "   ", "QQQ", "SPY", "BRK.B", "custom ticker"] {
            XCTAssertNil(numericInputValidationError(sample, kind: .ticker, locale: usLocale))
            XCTAssertTrue(isValidNumericInput(sample, kind: .ticker, locale: usLocale))
            XCTAssertNil(numericInputValidationError(sample, kind: .text, locale: usLocale))
            XCTAssertTrue(isValidNumericInput(sample, kind: .text, locale: usLocale))
        }
    }
}
