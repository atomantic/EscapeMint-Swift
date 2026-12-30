import XCTest
@testable import EscapeMint

final class FormulaParserTests: XCTestCase {

    // MARK: - Plain Numbers

    func testPlainInteger() {
        XCTAssertEqual(parseFormulaValue("100"), 100, accuracy: 0.001)
    }

    func testPlainDecimal() {
        XCTAssertEqual(parseFormulaValue("1000.50"), 1000.50, accuracy: 0.001)
    }

    func testPlainZero() {
        XCTAssertEqual(parseFormulaValue("0"), 0, accuracy: 0.001)
    }

    func testPlainNegative() {
        XCTAssertEqual(parseFormulaValue("-50"), -50, accuracy: 0.001)
    }

    // MARK: - Comma-separated numbers

    func testCommaThousands() {
        XCTAssertEqual(parseFormulaValue("1,000.00"), 1000, accuracy: 0.001)
    }

    func testCommaMillions() {
        XCTAssertEqual(parseFormulaValue("1,234,567.89"), 1234567.89, accuracy: 0.01)
    }

    // MARK: - Formulas with = prefix

    func testFormulaAddition() {
        XCTAssertEqual(parseFormulaValue("=500+459.55"), 959.55, accuracy: 0.001)
    }

    func testFormulaMultiplication() {
        XCTAssertEqual(parseFormulaValue("=1000*2"), 2000, accuracy: 0.001)
    }

    func testFormulaDivision() {
        XCTAssertEqual(parseFormulaValue("=100/4"), 25, accuracy: 0.001)
    }

    func testFormulaSubtraction() {
        XCTAssertEqual(parseFormulaValue("=50-25"), 25, accuracy: 0.001)
    }

    // MARK: - Division by zero

    func testDivisionByZeroReturnsZero() {
        XCTAssertEqual(parseFormulaValue("=100/0"), 0, accuracy: 0.001)
    }

    // MARK: - Negative operands

    func testNegativeFirstOperand() {
        XCTAssertEqual(parseFormulaValue("=-50+10"), -40, accuracy: 0.001)
    }

    func testNegativeResult() {
        XCTAssertEqual(parseFormulaValue("=10-50"), -40, accuracy: 0.001)
    }

    // MARK: - Operator precedence

    func testOperatorPrecedenceMulBeforeAdd() {
        // 2 + 3*4 = 2 + 12 = 14
        XCTAssertEqual(parseFormulaValue("=2+3*4"), 14, accuracy: 0.001)
    }

    func testOperatorPrecedenceDivBeforeSub() {
        // 20 - 10/2 = 20 - 5 = 15
        XCTAssertEqual(parseFormulaValue("=20-10/2"), 15, accuracy: 0.001)
    }

    // MARK: - Empty and invalid input

    func testEmptyStringReturnsZero() {
        XCTAssertEqual(parseFormulaValue(""), 0, accuracy: 0.001)
    }

    func testEqualsOnlyReturnsZero() {
        XCTAssertEqual(parseFormulaValue("="), 0, accuracy: 0.001)
    }

    func testNonNumericStringReturnsZero() {
        XCTAssertEqual(parseFormulaValue("abc"), 0, accuracy: 0.001)
    }

    func testWhitespaceOnlyReturnsZero() {
        XCTAssertEqual(parseFormulaValue("   "), 0, accuracy: 0.001)
    }

    func testLeadingTrailingWhitespaceStripped() {
        XCTAssertEqual(parseFormulaValue("  100  "), 100, accuracy: 0.001)
    }

    // MARK: - isFormula boundary cases

    func testIsFormulaWithEqualsPrefix() {
        XCTAssertTrue(isFormula("=500+100"))
    }

    func testIsFormulaWithEqualsOnly() {
        XCTAssertTrue(isFormula("="))
    }

    func testIsFormulaPlainNumber() {
        XCTAssertFalse(isFormula("100"))
    }

    func testIsFormulaPlainDecimal() {
        XCTAssertFalse(isFormula("1000.50"))
    }

    func testIsFormulaLeadingNegativeIsNotFormula() {
        // "-50" has the minus at position 0; dropFirst() = "50" which has no operator
        XCTAssertFalse(isFormula("-50"))
    }

    func testIsFormulaInlineOperatorIsFormula() {
        // "50+10" has '+' after first char
        XCTAssertTrue(isFormula("50+10"))
    }

    func testIsFormulaEmptyString() {
        XCTAssertFalse(isFormula(""))
    }

    func testIsFormulaWhitespaceOnly() {
        XCTAssertFalse(isFormula("   "))
    }

    // MARK: - Locale and unreadable text

    func testFormulaCommaFollowsLocale() {
        let de = Locale(identifier: "de_DE"), en = Locale(identifier: "en_US")
        XCTAssertEqual(parseFormulaValue("8,5", locale: de), 8.5)
        XCTAssertEqual(parseFormulaValue("1.234,56", locale: de), 1234.56)
        XCTAssertEqual(parseFormulaValue("=10,5+2,25", locale: de), 12.75)
        XCTAssertEqual(parseFormulaValue("8.5", locale: de), 8.5)
        XCTAssertEqual(parseFormulaValue("1,234.56", locale: en), 1234.56)
        XCTAssertEqual(parseFormulaValue("1,000", locale: en), 1000)
        XCTAssertEqual(parseFormulaValue("$1,000", locale: en), 1000)
    }

    func testUnreadableFormulaIsReported() {
        for text in ["", " ", "0", "-50", "1,000.50", "=500+100", "2*-3", "$20"] {
            XCTAssertTrue(isValidFormulaInput(text, locale: Locale(identifier: "en_US")), text)
        }
        for text in ["abc", "12abc", "=", "5+", "5+x", "5/0", "1.2.3"] {
            XCTAssertFalse(isValidFormulaInput(text, locale: Locale(identifier: "en_US")), text)
        }
    }

    // MARK: - Form number input (issue #163)

    func testDecimalInputGroupingCommaInEnglish() {
        XCTAssertEqual(parseDecimalInput("1,000", locale: Locale(identifier: "en_US")), 1000)
    }

    func testDecimalInputStripsLeadingDollar() {
        XCTAssertEqual(parseDecimalInput("$500", locale: Locale(identifier: "en_US")), 500)
    }

    func testDecimalInputCommaAsDecimalInGerman() {
        XCTAssertEqual(parseDecimalInput("8,5", locale: Locale(identifier: "de_DE")), 8.5)
    }

    func testDecimalInputDotDecimalInBothLocales() {
        XCTAssertEqual(parseDecimalInput("8.5", locale: Locale(identifier: "en_US")), 8.5)
        XCTAssertEqual(parseDecimalInput("8.5", locale: Locale(identifier: "de_DE")), 8.5)
    }

    func testGroupedAmountsAndPaddedIntervals() {
        let de = Locale(identifier: "de_DE")
        let en = Locale(identifier: "en_US")
        XCTAssertEqual(parseDecimalInput("1.234,56", locale: de), 1234.56)
        XCTAssertEqual(parseDecimalInput("1,234.56", locale: en), 1234.56)
        XCTAssertNil(parseDecimalInput("1.23,56", locale: de))
        XCTAssertNil(parseDecimalInput("1,23", locale: en))
        XCTAssertNil(parseDecimalInput("1,234.56", locale: de))
        XCTAssertEqual(parseIntegerInput(" 14 "), 14)
    }

    func testDecimalInputRejectsNonNumbers() {
        XCTAssertNil(parseDecimalInput("abc", locale: Locale(identifier: "en_US")))
        XCTAssertNil(parseDecimalInput("", locale: Locale(identifier: "en_US")))
        XCTAssertNil(parseDecimalInput("inf", locale: Locale(identifier: "en_US")))
    }

    func testBlankIsValidButNonNumberIsNot() {
        XCTAssertTrue(isValidNumericInput("", kind: .decimal))
        XCTAssertFalse(isValidNumericInput("abc", kind: .decimal))
        XCTAssertFalse(isValidNumericInput("7.5", kind: .integer))
        XCTAssertTrue(isValidNumericInput("abc", kind: .text))
    }

    func testMaxThresholdEnteredAsLossSizeStoresNegativeFraction() {
        XCTAssertEqual(maxThresholdStored(entered: "25"), -0.25, accuracy: 0.0001)
        XCTAssertEqual(maxThresholdStored(entered: "-25"), -0.25, accuracy: 0.0001)
    }

    func testMaxThresholdStoredNegativeDisplaysAsPositiveLossSize() {
        XCTAssertEqual(maxThresholdDisplay(stored: -0.30), "30")
        XCTAssertEqual(maxThresholdStored(entered: maxThresholdDisplay(stored: -0.30)), -0.30, accuracy: 0.0001)
    }

    // MARK: - Fund identity validation

    func testFundIdentityValidationError() {
        XCTAssertNil(fundIdentityValidationError(platform: "robinhood", ticker: "tqqq"))
        XCTAssertNotNil(fundIdentityValidationError(platform: "", ticker: ""))
        XCTAssertEqual(fundIdentityValidationError(platform: "  ", ticker: "tqqq"), "Platform is required.")
        XCTAssertEqual(fundIdentityValidationError(platform: "robinhood", ticker: " "), "Ticker is required.")
        XCTAssertNotNil(fundIdentityValidationError(platform: "robin/hood", ticker: "tqqq"))
        XCTAssertNotNil(fundIdentityValidationError(platform: "robinhood", ticker: "tq\\qq"))
    }
}

extension FormulaParserTests {
    func testPortableSumsPreserveDuplicateAmountsAndDecimalPrecision() {
        XCTAssertEqual(additiveComponents("=1.26+3.45+1.26"), ["1.26", "3.45", "1.26"])
        XCTAssertEqual(additiveComponents("$1.20 + $2.00"), ["1.20", "2.00"])
        XCTAssertEqual(portableFormula("=1.000,50+2,40", locale: Locale(identifier: "de_DE")), "=1000.50+2.40")
        XCTAssertEqual(portableFormula("1,500+2.40", locale: Locale(identifier: "en_US")), "1500+2.40")
        XCTAssertTrue(additiveComponents("=1+2*3").isEmpty)
        XCTAssertTrue(additiveComponents("1+").isEmpty)
        XCTAssertNil(portableFormula("5.52"))
        XCTAssertNil(portableFormula("=1/0"))
        XCTAssertEqual(signedCashFormula("=1.5*2+9/3-1", negative: true), "=-1.5*2-9/3+1")
    }

    func testAdditiveComponentsSupportsNegatedWithdrawalSums() {
        XCTAssertEqual(additiveComponents("=-100-50"), ["-100", "-50"])
        let negated = signedCashFormula("100+50.20+100", negative: true)
        XCTAssertEqual(negated, "=-100-50.20-100")
        XCTAssertEqual(additiveComponents(negated ?? ""), ["-100", "-50.20", "-100"])
        XCTAssertEqual(additiveComponents("=-$1.20 - $2.00"), ["-1.20", "-2.00"])
    }

    func testAdditiveComponentsSupportsMixedAdditionAndSubtraction() {
        XCTAssertEqual(additiveComponents("=100-25+50"), ["100", "-25", "50"])
        XCTAssertEqual(additiveComponents("=500+200-45"), ["500", "200", "-45"])
        XCTAssertEqual(additiveComponents("=100+-25"), ["100", "-25"])
        XCTAssertEqual(additiveComponents("=100--25"), ["100", "25"])
        XCTAssertEqual(additiveComponents("=+100+50.00"), ["100", "50.00"])
    }

    func testAdditiveComponentsPreservesLocaleDecimals() {
        let de = Locale(identifier: "de_DE")
        let en = Locale(identifier: "en_US")
        XCTAssertEqual(additiveComponents("=1.000,50-2,40+1.000,50", locale: de), ["1000.50", "-2.40", "1000.50"])
        XCTAssertEqual(additiveComponents("=-10,50-2,25", locale: de), ["-10.50", "-2.25"])
        XCTAssertEqual(additiveComponents("$1,500.00 - $25.50", locale: en), ["1500.00", "-25.50"])
    }

    func testAdditiveComponentsRejectsSingleSignedNumbersAndNonAdditiveFormulas() {
        for input in ["-50", "=-50", "+50", "=+50", "100", "=100", "=1+2*3", "=10-4/2", "=2*3", "1+", "=1-", "=1/0", "abc", ""] {
            XCTAssertTrue(additiveComponents(input).isEmpty, "Expected empty components for \(input)")
        }
    }

    func testShouldSelectAllOnFocusGuardsFormulasOnly() {
        XCTAssertTrue(shouldSelectAllOnFocus(isFocused: true, text: ""))
        XCTAssertTrue(shouldSelectAllOnFocus(isFocused: true, text: "100"))
        XCTAssertTrue(shouldSelectAllOnFocus(isFocused: true, text: "-50.25"))
        XCTAssertFalse(shouldSelectAllOnFocus(isFocused: true, text: "100+50"))
        XCTAssertFalse(shouldSelectAllOnFocus(isFocused: true, text: "=-100-50"))
        XCTAssertFalse(shouldSelectAllOnFocus(isFocused: true, text: "=500"))
        XCTAssertFalse(shouldSelectAllOnFocus(isFocused: false, text: "100"))
    }

    func testFormattedFormulaTotalFormatsCurrencyAndQuantity() {
        let en = Locale(identifier: "en_US")
        XCTAssertEqual(
            formattedFormulaTotal("100+50.25", hasError: false, quantity: false, dollarDecimals: 2, locale: en),
            formatCurrency(150.25, decimals: 2)
        )
        XCTAssertEqual(
            formattedFormulaTotal("=-100-50", hasError: false, quantity: false, dollarDecimals: 2, locale: en),
            formatCurrency(-150, decimals: 2)
        )
        XCTAssertEqual(
            formattedFormulaTotal("100+50.6", hasError: false, quantity: false, dollarDecimals: 0, locale: en),
            formatCurrency(151, decimals: 0)
        )
        XCTAssertEqual(formattedFormulaTotal("1.25+0.75", hasError: false, quantity: true, dollarDecimals: 2, locale: en), "2")
        XCTAssertEqual(formattedFormulaTotal("1.5+0.25", hasError: false, quantity: true, dollarDecimals: 2, locale: en), "1.75")
        XCTAssertNil(formattedFormulaTotal("100+50", hasError: true, quantity: false, dollarDecimals: 2, locale: en))
        XCTAssertNil(formattedFormulaTotal("100", hasError: false, quantity: false, dollarDecimals: 2, locale: en))
        XCTAssertNil(formattedFormulaTotal("1+", hasError: false, quantity: false, dollarDecimals: 2, locale: en))
    }
}
