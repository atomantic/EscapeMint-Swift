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
