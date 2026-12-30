import Foundation

private let formulaOperators: Set<Character> = ["+", "-", "*", "/"]

/// Check if the input string contains a formula (has operators, not just a plain number).
func isFormula(_ input: String) -> Bool {
    let trimmed = input.trimmingCharacters(in: .whitespaces)
    guard !trimmed.isEmpty else { return false }
    if trimmed.hasPrefix("=") { return true }
    return trimmed.dropFirst().contains(where: { formulaOperators.contains($0) })
}

/// Parse a formula string (e.g., "=500.97+459.55" -> 960.52) or plain number.
/// Supports +, -, *, / with proper operator precedence.
/// Works with or without "=" prefix for mobile-friendly input.
/// Commas and dots are read as in the user's locale; see `normalizedNumber`.
func parseFormulaValue(_ input: String, locale: Locale = .current) -> Double {
    evaluateFormula(input, locale: locale).value
}

/// True when the field is blank or every part of it could be read. The forms check this
/// before saving, because `parseFormulaValue` returns 0 for text it can't read.
func isValidFormulaInput(_ input: String, locale: Locale = .current) -> Bool {
    evaluateFormula(input, locale: locale).isValid
}

/// Rewrites one typed number with a dot as its decimal separator. Dot-only numbers are
/// accepted in every locale, because the forms fill fields in that way.
private func normalizedNumber(_ text: Substring, decimalComma: Bool) -> String {
    guard let lastComma = text.lastIndex(of: ",") else { return String(text) }
    let dotIsDecimal = text.lastIndex(of: ".").map { $0 > lastComma } ?? false
    let singleComma = text.firstIndex(of: ",") == lastComma
    guard decimalComma, !dotIsDecimal, singleComma else {
        return text.replacingOccurrences(of: ",", with: "")
    }
    return text.replacingOccurrences(of: ".", with: "").replacingOccurrences(of: ",", with: ".")
}

private func evaluateFormula(_ input: String, locale: Locale) -> (value: Double, isValid: Bool) {
    let trimmed = input.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "$", with: "")
    guard !trimmed.isEmpty else { return (0, true) }
    let decimalComma = locale.decimalSeparator == ","

    let expr: String
    if trimmed.hasPrefix("=") {
        expr = String(trimmed.dropFirst()).replacingOccurrences(of: " ", with: "")
    } else {
        let hasOperators = trimmed.dropFirst().contains(where: { formulaOperators.contains($0) })
        if !hasOperators {
            let number = Double(normalizedNumber(trimmed[...], decimalComma: decimalComma))
            guard let number, number.isFinite else { return (0, false) }
            return (number, true)
        }
        expr = trimmed.replacingOccurrences(of: " ", with: "")
    }

    guard !expr.isEmpty else { return (0, false) }

    var isValid = true
    var pos = expr.startIndex

    func parseNumber() -> Double {
        if pos < expr.endIndex && expr[pos] == "+" { pos = expr.index(after: pos) }
        let start = pos
        if pos < expr.endIndex && expr[pos] == "-" { pos = expr.index(after: pos) }
        while pos < expr.endIndex && (expr[pos].isNumber || expr[pos] == "." || expr[pos] == ",") {
            pos = expr.index(after: pos)
        }
        guard let number = Double(normalizedNumber(expr[start..<pos], decimalComma: decimalComma)) else {
            isValid = false
            return 0
        }
        return number
    }

    func parseTerm() -> Double {
        var result = parseNumber()
        while pos < expr.endIndex && (expr[pos] == "*" || expr[pos] == "/") {
            let op = expr[pos]
            pos = expr.index(after: pos)
            let right = parseNumber()
            if op == "/" && right == 0 { isValid = false }
            result = op == "*" ? result * right : (right != 0 ? result / right : 0)
        }
        return result
    }

    func parseExpr() -> Double {
        var result = parseTerm()
        while pos < expr.endIndex && (expr[pos] == "+" || expr[pos] == "-") {
            let op = expr[pos]
            pos = expr.index(after: pos)
            let right = parseTerm()
            result = op == "+" ? result + right : result - right
        }
        return result
    }

    let result = parseExpr()
    guard result.isFinite else { return (0, false) }
    return (result, isValid && pos == expr.endIndex)
}

/// Store a numeric expression that will parse the same way on another device.
/// Keep the typed operators and precision, including repeated amounts and trailing zeros.
func portableFormula(_ input: String, locale: Locale = .current) -> String? {
    let text = input.trimmingCharacters(in: .whitespaces)
    guard isFormula(text), isValidFormulaInput(text, locale: locale) else { return nil }
    guard text.contains(",") else { return text }
    let decimalComma = locale.decimalSeparator == ","
    var result = ""
    var token = ""
    for char in text {
        if char.isNumber || char == "." || char == "," {
            token.append(char)
        } else {
            result += normalizedNumber(token[...], decimalComma: decimalComma)
            token = ""
            result.append(char)
        }
    }
    result += normalizedNumber(token[...], decimalComma: decimalComma)
    guard isValidFormulaInput(result), parseFormulaValue(result) == parseFormulaValue(text, locale: locale) else { return nil }
    return result
}

/// Guided cash amounts have a separate direction. Quick and Edit use signed
/// amounts, so negate each additive term, leaving products and quotients intact.
func signedCashFormula(_ text: String, negative: Bool) -> String? {
    guard let formula = portableFormula(text) else { return nil }
    let value = parseFormulaValue(formula)
    guard (value < 0) != negative, value != 0 else { return formula }
    var expression = formula.filter { $0 != "=" && $0 != "$" && $0 != " " }
    // Quick accepts "0 - amount" as shorthand for a single withdrawal. Let
    // Guided seed that one amount with the fund's normal currency rounding.
    if !negative, expression.hasPrefix("0-"), Double(expression.dropFirst(2)) != nil { return nil }
    if expression.first == "+" { expression.removeFirst() }
    var result = "="
    if expression.first == "-" { expression.removeFirst() } else { result += "-" }
    var afterNumber = false
    for char in expression {
        if afterNumber && (char == "+" || char == "-") {
            result.append(char == "+" ? "-" : "+")
        } else {
            result.append(char)
        }
        afterNumber = !formulaOperators.contains(char)
    }
    guard isValidFormulaInput(result), parseFormulaValue(result) == -value else { return nil }
    return result
}

/// Pure helper deciding whether focusing a numeric/formula field on iOS should select all text.
/// Plain numbers select all for quick tap-to-replace; formulas keep the cursor intact so edits don't overwrite them.
func shouldSelectAllOnFocus(isFocused: Bool, text: String) -> Bool {
    isFocused && !isFormula(text)
}

/// Only pure additive expressions (+ and -) get an itemized breakdown.
/// Mixed operations (* or /) still show the expression and live total.
func additiveComponents(_ input: String, locale: Locale = .current) -> [String] {
    guard let formula = portableFormula(input, locale: locale) else { return [] }
    let body = formula.hasPrefix("=") ? formula.dropFirst() : formula[...]
    let expr = body.filter { $0 != "$" && !$0.isWhitespace }
    guard !expr.isEmpty else { return [] }

    var parts: [String] = []
    var pos = expr.startIndex

    while pos < expr.endIndex {
        var isNegative = false
        if !parts.isEmpty {
            let op = expr[pos]
            guard op == "+" || op == "-" else { return [] }
            isNegative = (op == "-")
            pos = expr.index(after: pos)
        }
        if pos < expr.endIndex && expr[pos] == "+" {
            pos = expr.index(after: pos)
        }
        if pos < expr.endIndex && expr[pos] == "-" {
            isNegative.toggle()
            pos = expr.index(after: pos)
        }
        let numStart = pos
        while pos < expr.endIndex && (expr[pos].isNumber || expr[pos] == ".") {
            pos = expr.index(after: pos)
        }
        let magnitude = expr[numStart..<pos]
        guard !magnitude.isEmpty, Double(magnitude)?.isFinite == true else { return [] }
        parts.append(isNegative ? "-\(magnitude)" : String(magnitude))
    }

    guard parts.count > 1 else { return [] }
    return parts
}
