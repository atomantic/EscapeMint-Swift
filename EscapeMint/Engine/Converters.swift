import Foundation
import os

/// Read and JSON-decode a file at `url`, returning `nil` if the file is missing,
/// unreadable, or fails to decode as `T`. Collapses the repeated
/// `try? Data(contentsOf:)` + `try? JSONDecoder().decode(...)` guard pattern.
func decodeJSONFile<T: Decodable>(
    _ url: URL,
    as type: T.Type = T.self,
    decoder: JSONDecoder = JSONDecoder()
) -> T? {
    guard let data = try? Data(contentsOf: url),
          let decoded = try? decoder.decode(T.self, from: data) else {
        return nil
    }
    return decoded
}

func entryToTrade(_ entry: FundEntry) -> Trade? {
    guard let amount = entry.amount, amount != 0, entry.action == .BUY || entry.action == .SELL else { return nil }
    var trade = Trade(date: entry.date, amountUsd: amount, type: entry.action == .BUY ? .buy : .sell)
    trade.shares = entry.shares
    if entry.action == .BUY || entry.value > 0 { trade.value = entry.value }
    return trade
}

func entriesToTrades(_ entries: [FundEntry]) -> [Trade] {
    entries.compactMap(entryToTrade)
}

func entriesToCashFlows(_ entries: [FundEntry]) -> [CashFlow] {
    entries
        .compactMap { e -> CashFlow? in
            guard let amount = e.amount else { return nil }
            if e.action == .HOLD {
                if amount == 0 { return nil }
                return CashFlow(
                    date: e.date,
                    amountUsd: abs(amount),
                    type: amount > 0 ? .deposit : .withdrawal
                )
            }
            guard e.action == .DEPOSIT || e.action == .WITHDRAW, amount != 0 else { return nil }
            return CashFlow(
                date: e.date,
                amountUsd: amount,
                type: e.action == .DEPOSIT ? .deposit : .withdrawal
            )
        }
}

func entriesToDividends(_ entries: [FundEntry]) -> [Dividend] {
    entries.compactMap { e in
        guard let d = e.dividend, d > 0 else { return nil }
        return Dividend(date: e.date, amountUsd: d)
    }
}

func entriesToExpenses(_ entries: [FundEntry]) -> [Expense] {
    entries.compactMap { e in
        guard let exp = e.expense, exp > 0 else { return nil }
        return Expense(date: e.date, amountUsd: exp)
    }
}

func getFundStartDate(_ entries: [FundEntry]) -> String {
    guard let first = entries.min(by: { $0.date < $1.date }) else {
        return todayString()
    }
    return first.date
}

let isoDateFormatter: DateFormatter = {
    let f = DateFormatter()
    f.dateFormat = "yyyy-MM-dd"
    f.locale = Locale(identifier: "en_US_POSIX")
    return f
}()

/// Lock-free Gregorian calendar matching `isoDateFormatter.timeZone` for canonical `yyyy-MM-dd` parsing.
private let isoGregorianCalendar: Calendar = {
    var cal = Calendar(identifier: .gregorian)
    cal.timeZone = isoDateFormatter.timeZone
    return cal
}()

/// Thread-safe lock guarding `isoDateFormatter` (and paired display formatters)
/// across `@MainActor` chart/UI reads and `Task.detached` background engine jobs.
private let isoDateFormatterLock = OSAllocatedUnfairLock()

/// Parse a canonical `yyyy-MM-dd` string using an injected Gregorian calendar without acquiring
/// `isoDateFormatterLock`. Returns `nil` for noncanonical or invalid calendar dates.
func parseCanonicalISODate(_ dateStr: String, calendar: Calendar) -> Date? {
    guard let (year, month, day) = parseISODateComponents(dateStr) else { return nil }
    return calendar.date(from: DateComponents(year: year, month: month, day: day))
}

private func parseISODateOptional(_ dateStr: String) -> Date? {
    if let parsed = parseCanonicalISODate(dateStr, calendar: isoGregorianCalendar) {
        return parsed
    }
    return isoDateFormatterLock.withLock {
        isoDateFormatter.date(from: dateStr)
    }
}

private func formatISODate(_ date: Date) -> String {
    isoDateFormatterLock.withLock {
        isoDateFormatter.string(from: date)
    }
}

private func isLeapGregorianYear(_ year: Int) -> Bool {
    year % 4 == 0 && (year % 100 != 0 || year % 400 == 0)
}

private func isValidGregorianDate(year: Int, month: Int, day: Int) -> Bool {
    guard year >= 1, (1...12).contains(month), day >= 1 else { return false }
    let maxDay: Int
    switch month {
    case 1, 3, 5, 7, 8, 10, 12: maxDay = 31
    case 4, 6, 9, 11: maxDay = 30
    case 2: maxDay = isLeapGregorianYear(year) ? 29 : 28
    default: return false
    }
    return day <= maxDay
}

/// Parse a strict `yyyy-MM-dd` ISO date string into validated proleptic Gregorian components.
/// Returns `nil` if the string is not exactly 10 ASCII characters (`YYYY-MM-DD`) or represents
/// an invalid calendar date (such as `0000-01-01`, `2025-02-29`, or `2025-13-01`).
func parseISODateComponents(_ dateStr: String) -> (year: Int, month: Int, day: Int)? {
    let utf8 = dateStr.utf8
    guard utf8.count == 10 else { return nil }
    var index = utf8.startIndex

    @inline(__always)
    func readDigit() -> Int? {
        let byte = utf8[index]
        utf8.formIndex(after: &index)
        guard byte >= 48 && byte <= 57 else { return nil }
        return Int(byte - 48)
    }

    @inline(__always)
    func readDash() -> Bool {
        let byte = utf8[index]
        utf8.formIndex(after: &index)
        return byte == 45
    }

    guard let y1 = readDigit(), let y2 = readDigit(), let y3 = readDigit(), let y4 = readDigit(),
          readDash(),
          let m1 = readDigit(), let m2 = readDigit(),
          readDash(),
          let d1 = readDigit(), let d2 = readDigit() else {
        return nil
    }

    let year = y1 * 1000 + y2 * 100 + y3 * 10 + y4
    let month = m1 * 10 + m2
    let day = d1 * 10 + d2
    guard isValidGregorianDate(year: year, month: month, day: day) else { return nil }
    return (year, month, day)
}

/// Proleptic Gregorian day ordinal where `0001-01-01` == 1 (equal to Python's
/// `datetime.date.toordinal()`). Returns `nil` for invalid Gregorian dates.
func gregorianDayOrdinal(year: Int, month: Int, day: Int) -> Int? {
    guard isValidGregorianDate(year: year, month: month, day: day) else { return nil }
    let priorYear = year - 1
    let daysBeforeYear = priorYear * 365 + priorYear / 4 - priorYear / 100 + priorYear / 400
    let daysBeforeMonth: Int
    switch month {
    case 1: daysBeforeMonth = 0
    case 2: daysBeforeMonth = 31
    case 3: daysBeforeMonth = 59
    case 4: daysBeforeMonth = 90
    case 5: daysBeforeMonth = 120
    case 6: daysBeforeMonth = 151
    case 7: daysBeforeMonth = 181
    case 8: daysBeforeMonth = 212
    case 9: daysBeforeMonth = 243
    case 10: daysBeforeMonth = 273
    case 11: daysBeforeMonth = 304
    case 12: daysBeforeMonth = 334
    default: return nil
    }
    let leapOffset = (month > 2 && isLeapGregorianYear(year)) ? 1 : 0
    return daysBeforeYear + daysBeforeMonth + leapOffset + day
}

/// Parse a strict `yyyy-MM-dd` ISO date string into its proleptic Gregorian day ordinal,
/// or `nil` if malformed or out of range.
func gregorianDayOrdinal(_ isoDate: String) -> Int? {
    guard let (year, month, day) = parseISODateComponents(isoDate) else { return nil }
    return gregorianDayOrdinal(year: year, month: month, day: day)
}

/// Parse an ISO-like date string into its proleptic Gregorian day ordinal while preserving
/// compatibility with noncanonical imported dates (such as trailing whitespace preserved by
/// `parseEntry` or single-digit month/day accepted by `isoDateFormatter`).
///
/// Uses the lock-free strict `yyyy-MM-dd` fast path first, retries after trimming surrounding
/// whitespace, and falls back to lock-protected `isoDateFormatter` only for noncanonical inputs.
/// Returns `nil` for truly unparseable or invalid calendar dates.
func flexibleGregorianDayOrdinal(_ dateStr: String) -> Int? {
    if let ordinal = gregorianDayOrdinal(dateStr) {
        return ordinal
    }
    let trimmed = dateStr.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return nil }
    if trimmed.utf8.count == 10, let ordinal = gregorianDayOrdinal(trimmed) {
        return ordinal
    }
    let components: DateComponents? = isoDateFormatterLock.withLock {
        guard let date = isoDateFormatter.date(from: trimmed) else { return nil }
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = isoDateFormatter.timeZone
        return gregorian.dateComponents([.year, .month, .day], from: date)
    }
    guard let year = components?.year,
          let month = components?.month,
          let day = components?.day else {
        return nil
    }
    return gregorianDayOrdinal(year: year, month: month, day: day)
}

/// Parse an ISO `yyyy-MM-dd` date string, returning `fallback` when the string is
/// missing or malformed. Centralizes the `isoDateFormatter.date(from:) ?? fallback`
/// pattern used across views, charts, and the backtest range pickers.
func parseISODate(_ dateStr: String, fallback: Date = Date()) -> Date {
    parseISODateOptional(dateStr) ?? fallback
}

/// Find the earliest valid ISO date in `dateStrings` in a single pass without
/// allocating intermediate arrays. Tracks canonical `yyyy-MM-dd` strings lexicographically
/// via `parseISODateComponents` and falls back to `parseISODateOptional` only for
/// non-canonical strings, returning `nil` when no valid date is present.
func earliestISODate<S: Sequence>(in dateStrings: S) -> Date? where S.Element == String {
    var earliestCanonical: String?
    var earliestNonCanonical: Date?

    for dateStr in dateStrings {
        if parseISODateComponents(dateStr) != nil {
            if let current = earliestCanonical {
                if dateStr < current {
                    earliestCanonical = dateStr
                }
            } else {
                earliestCanonical = dateStr
            }
        } else if let parsed = parseISODateOptional(dateStr) {
            if let current = earliestNonCanonical {
                if parsed < current {
                    earliestNonCanonical = parsed
                }
            } else {
                earliestNonCanonical = parsed
            }
        }
    }

    if let earliestCanonical, let canonicalDate = parseISODateOptional(earliestCanonical) {
        if let earliestNonCanonical {
            return min(canonicalDate, earliestNonCanonical)
        }
        return canonicalDate
    }
    return earliestNonCanonical
}

/// Format a Double with up to `maxDecimals` fractional digits, stripping trailing
/// zeros and any dangling decimal point. Whole numbers render with no decimals.
/// e.g. 245.5500 → "245.55", 3.0 → "3", 0.09424000 → "0.09424". Shared by the
/// entry-form quantity field (`cleanShares`) and TSV serialization (`fmtQuantity`).
func formatTrimmedDecimal(_ val: Double, maxDecimals: Int = 8) -> String {
    if val == val.rounded(.down) { return String(format: "%.0f", val) }
    let s = String(format: "%.\(maxDecimals)f", val)
    var end = s.endIndex
    while end > s.startIndex && s[s.index(before: end)] == "0" { end = s.index(before: end) }
    if end > s.startIndex && s[s.index(before: end)] == "." { end = s.index(before: end) }
    return String(s[s.startIndex..<end])
}

let shortDateFormatter: DateFormatter = {
    let f = DateFormatter()
    f.dateFormat = "MMM ''yy"
    f.locale = Locale(identifier: "en_US_POSIX")
    return f
}()

/// Day-granularity axis labels ("May 18") for charts spanning weeks rather than years.
let monthDayFormatter: DateFormatter = {
    let f = DateFormatter()
    f.dateFormat = "MMM d"
    f.locale = Locale(identifier: "en_US_POSIX")
    return f
}()

private let tooltipDateFormatter: DateFormatter = {
    let f = DateFormatter()
    f.dateFormat = "MMM d, yyyy"
    f.locale = Locale(identifier: "en_US_POSIX")
    return f
}()

func formatTooltipDate(_ dateStr: String) -> String {
    isoDateFormatterLock.withLock {
        guard let date = isoDateFormatter.date(from: dateStr) else { return dateStr }
        return tooltipDateFormatter.string(from: date)
    }
}

func daysBetween(_ start: String, _ end: String) -> Int {
    guard let startOrdinal = gregorianDayOrdinal(start),
          let endOrdinal = gregorianDayOrdinal(end) else {
        return 0
    }
    return endOrdinal - startOrdinal
}

func todayString() -> String {
    formatISODate(Date())
}

// MARK: - Stock Trading Day Detection

/// Thread-safe year→holidays cache. `usMarketHolidays` is called from both main thread
/// (DCANotificationManager) and detached background tasks (BacktestEngine, chart computation).
/// A plain `nonisolated(unsafe) var` raced on concurrent first-use calls for different years.
private let holidayCacheLock = OSAllocatedUnfairLock(initialState: [Int: Set<String>]())

/// US stock market holidays (observed dates). Returns holidays for a given year.
func usMarketHolidays(year: Int) -> Set<String> {
    if let cached = holidayCacheLock.withLock({ $0[year] }) {
        return cached
    }
    let holidays = computeUSMarketHolidays(year: year)
    holidayCacheLock.withLock { $0[year] = holidays }
    return holidays
}

private func computeUSMarketHolidays(year: Int) -> Set<String> {
    var holidays = Set<String>()
    let cal = Calendar(identifier: .gregorian)

    func fmt(_ m: Int, _ d: Int) -> String {
        String(format: "%04d-%02d-%02d", year, m, d)
    }

    // Fixed-date holidays (with Sat→Fri, Sun→Mon observation rules)
    func observed(_ month: Int, _ day: Int) {
        guard let date = cal.date(from: DateComponents(year: year, month: month, day: day)) else { return }
        let wd = cal.component(.weekday, from: date)
        if wd == 7 { // Saturday → observe Friday
            holidays.insert(fmt(month, day - 1 > 0 ? day - 1 : day))
        } else if wd == 1 { // Sunday → observe Monday
            holidays.insert(fmt(month, day + 1))
        } else {
            holidays.insert(fmt(month, day))
        }
    }

    // Nth weekday of month
    func nthWeekday(_ n: Int, weekday: Int, month: Int) -> String? {
        var comps = DateComponents(year: year, month: month)
        comps.weekday = weekday
        comps.weekdayOrdinal = n
        guard let date = cal.date(from: comps) else { return nil }
        return formatISODate(date)
    }

    // New Year's Day — Jan 1
    observed(1, 1)

    // MLK Day — 3rd Monday of January
    if let d = nthWeekday(3, weekday: 2, month: 1) { holidays.insert(d) }

    // Presidents' Day — 3rd Monday of February
    if let d = nthWeekday(3, weekday: 2, month: 2) { holidays.insert(d) }

    // Good Friday — 2 days before Easter
    if let easter = computeEaster(year: year) {
        if let gf = cal.date(byAdding: .day, value: -2, to: easter) {
            holidays.insert(formatISODate(gf))
        }
    }

    // Memorial Day — last Monday of May
    for day in stride(from: 31, through: 25, by: -1) {
        if let date = cal.date(from: DateComponents(year: year, month: 5, day: day)),
           cal.component(.weekday, from: date) == 2 {
            holidays.insert(fmt(5, day))
            break
        }
    }

    // Juneteenth — June 19
    observed(6, 19)

    // Independence Day — July 4
    observed(7, 4)

    // Labor Day — 1st Monday of September
    if let d = nthWeekday(1, weekday: 2, month: 9) { holidays.insert(d) }

    // Thanksgiving — 4th Thursday of November
    if let d = nthWeekday(4, weekday: 5, month: 11) { holidays.insert(d) }

    // Christmas — Dec 25
    observed(12, 25)

    return holidays
}

/// Compute Easter Sunday via the Anonymous Gregorian algorithm
private func computeEaster(year: Int) -> Date? {
    let a = year % 19
    let b = year / 100
    let c = year % 100
    let d = b / 4
    let e = b % 4
    let f = (b + 8) / 25
    let g = (b - f + 1) / 3
    let h = (19 * a + b - d - g + 15) % 30
    let i = c / 4
    let k = c % 4
    let l = (32 + 2 * e + 2 * i - h - k) % 7
    let m = (a + 11 * h + 22 * l) / 451
    let month = (h + l - 7 * m + 114) / 31
    let day = ((h + l - 7 * m + 114) % 31) + 1
    return Calendar(identifier: .gregorian).date(from: DateComponents(year: year, month: month, day: day))
}

/// Whether the given ISO date string (yyyy-MM-dd) is a US stock market trading day
func isStockTradingDay(_ dateStr: String) -> Bool {
    guard let date = parseISODateOptional(dateStr) else { return false }
    let weekday = Calendar.current.component(.weekday, from: date)
    // 1 = Sunday, 7 = Saturday
    if weekday == 1 || weekday == 7 { return false }
    let year = Calendar.current.component(.year, from: date)
    return !usMarketHolidays(year: year).contains(dateStr)
}

/// Whether the given Date is a US stock market trading day
func isStockTradingDay(_ date: Date) -> Bool {
    isStockTradingDay(formatISODate(date))
}

/// Returns the next trading day on or after the given date. For stock funds,
/// skips weekends and US market holidays. For non-stock funds, returns the input.
func nextTradingDay(from date: Date, fundType: FundType?) -> Date {
    guard fundType == .stock else { return date }
    let cal = Calendar.current
    var candidate = date
    // Safety limit to avoid infinite loops
    for _ in 0..<10 {
        if isStockTradingDay(candidate) { return candidate }
        candidate = cal.date(byAdding: .day, value: 1, to: candidate) ?? candidate
    }
    return candidate
}
