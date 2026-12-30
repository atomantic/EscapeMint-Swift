import XCTest
import os
@testable import EscapeMint

/// Tests for FundStore import/export, TSV/JSON round-trip, and backup functionality.
/// Uses a temp directory to avoid touching real user data.
final class StorageTests: XCTestCase {

    private var tempDir: URL!

    override func setUp() {
        super.setUp()
        tempDir = FileManager.default.temporaryDirectory
            .appending(path: "EscapeMintTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: tempDir)
        super.tearDown()
    }

    // MARK: - TSV Round-Trip

    func testTSVRoundTripAllFields() throws {
        let entry = FundEntry(
            date: "2025-01-15", value: 1500.50, cash: 3000, action: .BUY,
            amount: 500, shares: 10, price: 150.05, dividend: 25.50,
            expense: 5.0, cash_interest: 1.25, fund_size: 5000,
            margin_available: 1000, margin_borrowed: 200, margin_expense: 3.5,
            notes: "test note", contracts: 2.0, entry_price: 100.0,
            liquidation_price: 50.0, unrealized_pnl: 100.0, margin_locked: 500,
            fee: 1.5, margin: 750
        )

        let tsv = buildTSV([entry])
        let parsed = try XCTUnwrap(readableTSV(tsv))

        XCTAssertEqual(parsed.count, 1)
        let p = parsed[0]
        XCTAssertEqual(p.date, "2025-01-15")
        XCTAssertEqual(p.value, 1500.50, accuracy: 0.01)
        XCTAssertEqual(p.cash, 3000)
        XCTAssertEqual(p.action, .BUY)
        XCTAssertEqual(p.amount, 500)
        XCTAssertEqual(p.shares, 10)
        XCTAssertEqual(p.price!, 150.05, accuracy: 0.01)
        XCTAssertEqual(p.dividend!, 25.50, accuracy: 0.01)
        XCTAssertEqual(p.expense, 5.0)
        XCTAssertEqual(p.cash_interest, 1.25)
        XCTAssertEqual(p.fund_size, 5000)
        XCTAssertEqual(p.margin_available, 1000)
        XCTAssertEqual(p.margin_borrowed, 200)
        XCTAssertEqual(p.margin_expense, 3.5)
        XCTAssertEqual(p.notes, "test note")
        XCTAssertEqual(p.contracts, 2.0)
        XCTAssertEqual(p.entry_price, 100.0)
        XCTAssertEqual(p.liquidation_price, 50.0)
        XCTAssertEqual(p.unrealized_pnl, 100.0)
        XCTAssertEqual(p.margin_locked, 500)
        XCTAssertEqual(p.fee, 1.5)
        XCTAssertEqual(p.margin, 750)
    }

    func testTSVRoundTripMinimalEntry() throws {
        let entry = FundEntry(date: "2025-06-01", value: 42.0)
        let tsv = buildTSV([entry])
        let parsed = try XCTUnwrap(readableTSV(tsv))

        XCTAssertEqual(parsed.count, 1)
        XCTAssertEqual(parsed[0].date, "2025-06-01")
        XCTAssertEqual(parsed[0].value, 42.0, accuracy: 0.01)
        XCTAssertNil(parsed[0].cash)
        XCTAssertNil(parsed[0].action)
        XCTAssertNil(parsed[0].amount)
        XCTAssertNil(parsed[0].shares)
    }

    func testTSVRoundTripMultipleEntries() throws {
        let entries = [
            FundEntry(date: "2025-01-01", value: 1000, action: .BUY, amount: 500),
            FundEntry(date: "2025-01-08", value: 1050, action: .HOLD),
            FundEntry(date: "2025-01-15", value: 1100, action: .SELL, amount: 200),
            FundEntry(date: "2025-01-22", value: 900, action: .BUY, amount: 100),
        ]
        let tsv = buildTSV(entries)
        let parsed = try XCTUnwrap(readableTSV(tsv))

        XCTAssertEqual(parsed.count, 4)
        XCTAssertEqual(parsed[0].action, .BUY)
        XCTAssertEqual(parsed[1].action, .HOLD)
        XCTAssertEqual(parsed[2].action, .SELL)
        XCTAssertEqual(parsed[3].action, .BUY)
    }

    func testTSVNotesEscapeRoundTrip() throws {
        let entry = FundEntry(date: "2025-01-01", value: 100, notes: "line1\tcolumn2\nnewline")
        let tsv = buildTSV([entry])
        let parsed = try XCTUnwrap(readableTSV(tsv))

        XCTAssertEqual(parsed.count, 1)
        XCTAssertEqual(parsed[0].notes, "line1\tcolumn2\nnewline")
    }

    func testTSVNotesUnicodeRoundTrip() throws {
        // Emoji, combining marks, RTL. All must survive TSV serialization
        // since notes is the only free-form user-entered field.
        let notes = "✅ café — Ω شكرا 🎉 a\u{0301}"  // emoji + accented + RTL + combining
        let entry = FundEntry(date: "2025-01-01", value: 100, notes: notes)
        let tsv = buildTSV([entry])
        let parsed = try XCTUnwrap(readableTSV(tsv))
        XCTAssertEqual(parsed.count, 1)
        XCTAssertEqual(parsed[0].notes, notes)
    }

    func testTSVWindowsLineEndings() throws {
        let tsv = "date\tvalue\tcash\taction\r\n2025-01-01\t1000\t\tBUY\r\n"
        let parsed = try XCTUnwrap(readableTSV(tsv))
        XCTAssertEqual(parsed.count, 1)
        XCTAssertEqual(parsed[0].date, "2025-01-01")
        XCTAssertEqual(parsed[0].value, 1000)
    }

    func testTSVAllActions() throws {
        var entries: [FundEntry] = []
        for action in FundAction.allCases {
            entries.append(FundEntry(date: "2025-01-01", value: 100, action: action, amount: 10))
        }
        let tsv = buildTSV(entries)
        let parsed = try XCTUnwrap(readableTSV(tsv))

        XCTAssertEqual(parsed.count, FundAction.allCases.count)
        for (i, action) in FundAction.allCases.enumerated() {
            XCTAssertEqual(parsed[i].action, action, "Action mismatch at index \(i)")
        }
    }

    // MARK: - TSV Edge Cases (#40)

    private static let tsvHeader = "date\tvalue\tcash\taction\tamount\tshares\tprice\tdividend\texpense\tcash_interest\tfund_size\tmargin_available\tmargin_borrowed\tmargin_expense\tnotes\tcontracts\tentry_price\tliquidation_price\tunrealized_pnl\tmargin_locked\tfee\tmargin"

    /// A data row with FEWER columns than the header must still parse, with the absent
    /// trailing columns left nil — not crash or shift values.
    func testReadableTSVShortRowFillsMissingColumnsWithNil() throws {
        // Only date, value, cash, action provided (4 of 22 columns).
        let tsv = "\(Self.tsvHeader)\n2025-01-01\t1000\t250\tBUY\n"
        let parsed = try XCTUnwrap(readableTSV(tsv))

        XCTAssertEqual(parsed.count, 1)
        let e = parsed[0]
        XCTAssertEqual(e.date, "2025-01-01")
        XCTAssertEqual(e.value, 1000, accuracy: 0.01)
        XCTAssertEqual(e.cash, 250)
        XCTAssertEqual(e.action, .BUY)
        // Everything past column 4 is absent → nil.
        XCTAssertNil(e.amount)
        XCTAssertNil(e.shares)
        XCTAssertNil(e.fund_size)
        XCTAssertNil(e.notes)
        XCTAssertNil(e.margin)
    }

    /// Strict `readableTSV` rejects a file containing a row with an empty `date` column
    /// (returning `nil` rather than silently dropping the row and risking a rewrite).
    func testReadableTSVRejectsEmptyDateRow() {
        // Row 1: empty date (causes strict rejection). Row 2: valid.
        let tsv = "\(Self.tsvHeader)\n\t1000\t\tBUY\n2025-02-01\t1100\t\tHOLD\n"
        XCTAssertNil(readableTSV(tsv), "Empty-date row must cause readableTSV to return nil")
    }

    /// parseEntryRow is the per-row gate: a missing/empty date returns nil so readableTSV
    /// rejects the file; a good row returns a populated entry.
    func testParseEntryRowReturnsNilForEmptyDate() {
        let headers = Self.tsvHeader.split(separator: "\t").map(String.init)
        let dropped = parseEntryRow("\t999\t\tBUY", headers: headers, rowIndex: 1)
        XCTAssertNil(dropped, "Empty date column → row dropped")

        let kept = parseEntryRow("2025-03-01\t999\t\tSELL", headers: headers, rowIndex: 2)
        XCTAssertEqual(kept?.date, "2025-03-01")
        XCTAssertEqual(kept?.action, .SELL)
    }

    /// Strict `readableTSV` rejects rows with non-numeric `value`, while optional numeric
    /// columns that fail to parse still fall back to `nil` on rows with a valid `value`.
    func testReadableTSVRejectsNonNumericValueAndDropsInvalidOptionalNumbers() throws {
        let badValueTSV = "\(Self.tsvHeader)\n2025-01-01\tNaNsense\tabc\tBUY\n"
        XCTAssertNil(readableTSV(badValueTSV), "Non-numeric value must cause readableTSV to return nil")

        let validValueTSV = "\(Self.tsvHeader)\n2025-01-01\t1000\tabc\tBUY\n"
        let parsed = try XCTUnwrap(readableTSV(validValueTSV))
        XCTAssertEqual(parsed.count, 1)
        XCTAssertEqual(parsed[0].value, 1000, accuracy: 0.01)
        // `cash` is optional → `roundCurrency(Double("abc"))` = nil.
        XCTAssertNil(parsed[0].cash)
        XCTAssertEqual(parsed[0].action, .BUY)
    }

    /// Extra columns BEYOND the header are ignored — the parser only consumes columns
    /// named by the header, so trailing junk doesn't corrupt parsed fields.
    func testReadableTSVIgnoresExtraColumnsBeyondHeader() throws {
        let tsv = "\(Self.tsvHeader)\n2025-01-01\t1000\t250\tBUY\t100\t10\t150\t\t\t\t\t\t\t\tnote\t\t\t\t\t\t\t\tEXTRA1\tEXTRA2\n"
        let parsed = try XCTUnwrap(readableTSV(tsv))

        XCTAssertEqual(parsed.count, 1)
        let e = parsed[0]
        XCTAssertEqual(e.date, "2025-01-01")
        XCTAssertEqual(e.value, 1000, accuracy: 0.01)
        XCTAssertEqual(e.amount, 100)
        XCTAssertEqual(e.shares, 10)
        XCTAssertEqual(e.price!, 150, accuracy: 0.01)
        XCTAssertEqual(e.notes, "note")
        XCTAssertEqual(e.margin, nil, "The 22nd column (margin) was empty; extras ignored")
    }

    /// A file with only a header (no data rows) yields no entries — and crucially does
    /// not trap on the `lines.count > 1` guard boundary.
    func testReadableTSVHeaderOnlyFileReturnsEmpty() throws {
        let parsed = try XCTUnwrap(readableTSV("\(Self.tsvHeader)\n"))
        XCTAssertEqual(parsed.count, 0)
    }

    /// A truly empty string is rejected (`nil`) by `readableTSV` so an empty download
    /// is never mistaken for an empty history.
    func testReadableTSVEmptyFileReturnsNil() {
        XCTAssertNil(readableTSV(""))
        XCTAssertNil(readableTSV("\n"))
        XCTAssertNil(readableTSV("\r\n"))
    }

    func testReadableTSVCRLFAndMixedLineEndingsAndBareCarriageReturn() throws {
        let crlfTSV = "date\tvalue\tcash\taction\tnotes\r\n"
            + "2025-01-01\t1000\t250\tBUY\tfirst\r\n"
            + "2025-01-08\t1050.50\t200\tHOLD\tplain\r\n"
            + "2025-01-15\t1100.05\t\tSELL\tlast\r\n"
        let parsedCRLF = try XCTUnwrap(readableTSV(crlfTSV))
        XCTAssertEqual(parsedCRLF.count, 3)
        XCTAssertEqual(parsedCRLF.map(\.date), ["2025-01-01", "2025-01-08", "2025-01-15"])
        XCTAssertEqual(parsedCRLF.map(\.value), [1000, 1050.50, 1100.05])
        XCTAssertEqual(parsedCRLF.map(\.notes), ["first", "plain", "last"])

        // Mixed LF and CRLF, plus a bare \r inside notes must NOT split a row.
        let mixedTSV = "date\tvalue\tnotes\r\n"
            + "2025-01-01\t100\tkeep\rinside\n"
            + "2025-01-02\t200\tnext\r\n"
        let parsedMixed = try XCTUnwrap(readableTSV(mixedTSV))
        XCTAssertEqual(parsedMixed.count, 2)
        XCTAssertEqual(parsedMixed[0].notes, "keep\rinside")
        XCTAssertEqual(parsedMixed[1].notes, "next")
    }

    func testReadableTSVReorderedLegacyAndMissingRequiredHeaders() throws {
        // Reordered headers with an unknown legacy column in the middle.
        let reordered = "notes\tlegacy_col\taction\tvalue\tdate\tcash\n"
            + "noteA\tignored\tBUY\t1234.56\t2025-02-01\t789.01\n"
        let parsed = try XCTUnwrap(readableTSV(reordered))
        XCTAssertEqual(parsed.count, 1)
        XCTAssertEqual(parsed[0].date, "2025-02-01")
        XCTAssertEqual(parsed[0].value, 1234.56, accuracy: 0.001)
        XCTAssertEqual(parsed[0].cash, 789.01)
        XCTAssertEqual(parsed[0].action, .BUY)
        XCTAssertEqual(parsed[0].notes, "noteA")

        // Missing required date or value header must be rejected under readableTSV.
        XCTAssertNil(readableTSV("value\tcash\n100\t50\n"))
        XCTAssertNil(readableTSV("date\tcash\n2025-01-01\t50\n"))
    }

    func testReadableTSVIntentionallyBlankValueAndWhitespaceDate() throws {
        // Full-width row with blank value and later populated column is accepted with value == 0.
        let header = "date\tvalue\tcash\taction\tamount"
        let blankValueFullWidth = "\(header)\n2025-01-01\t\t\tDEPOSIT\t500\n"
        let parsed = try XCTUnwrap(readableTSV(blankValueFullWidth))
        XCTAssertEqual(parsed.count, 1)
        XCTAssertEqual(parsed[0].value, 0)
        XCTAssertEqual(parsed[0].action, .DEPOSIT)
        XCTAssertEqual(parsed[0].amount, 500)

        // Short row with blank value is rejected as truncated.
        XCTAssertNil(readableTSV("\(header)\n2025-01-01\t\t\tDEPOSIT\n"))

        // Full-width row with blank value and NO populated trailing columns is rejected.
        XCTAssertNil(readableTSV("\(header)\n2025-01-01\t\t\t\t\n"))

        // Whitespace-only and invisible zero-width-space dates are rejected, matching
        // Foundation's CharacterSet.whitespacesAndNewlines trimming behavior.
        XCTAssertNil(readableTSV("\(header)\n   \t100\t50\tHOLD\t\n"))
        XCTAssertNil(readableTSV("\(header)\n\u{200B}\t100\t50\tHOLD\t\n"))
        XCTAssertNil(readableTSV("\(header)\n \u{200B} \t100\t50\tHOLD\t\n"))
        XCTAssertNil(
            parseEntryRow(
                "\u{200B}\t100\t50\tHOLD\t",
                headers: header.components(separatedBy: "\t"),
                rowIndex: 1
            )
        )
    }

    func testTSVFormulaRowsRoundTripPrecisionAndDeterministicJSON() throws {
        var first = FundEntry(date: "2025-01-01", value: 1000.12345678, dividend: 4.71234567, expense: 1.5)
        first.formulas = ["expense": "=3/2", "dividend": "=1.26+3.45234567"]
        var second = FundEntry(date: "2025-01-08", value: 1010.5, cash: 250.25, notes: "plain note")
        second.formulas = ["value": "=1000+10.5", "cash": "=500.5/2"]
        let plain = FundEntry(date: "2025-01-15", value: 1020.00, notes: "line1\tcol2\nline2")

        let tsv = buildTSV([first, second, plain])
        XCTAssertTrue(tsv.contains("\"expense\":\"=3/2\""), "Slashes must not be escaped and keys must be sorted")
        let parsed = try XCTUnwrap(readableTSV(tsv))
        XCTAssertEqual(parsed.count, 3)
        XCTAssertEqual(parsed[0].value, 1000.12345678, accuracy: 1e-8)
        XCTAssertEqual(parsed[0].dividend ?? 0, 4.71234567, accuracy: 1e-8)
        XCTAssertEqual(parsed[0].formulas, first.formulas)
        XCTAssertEqual(parsed[1].formulas, second.formulas)
        XCTAssertNil(parsed[2].formulas)
        XCTAssertEqual(parsed[2].notes, "line1\tcol2\nline2")
    }

    func testTSVNegativeZeroAndExtremeCurrencyFormatting() throws {
        let entries = [
            FundEntry(date: "2025-01-01", value: -0.50, cash: -0.05, unrealized_pnl: -12.00, fee: -12.30),
            FundEntry(date: "2025-01-02", value: -0.0, cash: -0.001, unrealized_pnl: 0.0, fee: 0.05),
            FundEntry(date: "2025-01-03", value: 1_000_000_000_000_000.0, cash: 245.55000000000001),
        ]

        let row0 = serializeEntry(entries[0]).split(separator: "\t", omittingEmptySubsequences: false)
        XCTAssertEqual(row0[1], "-0.50")
        XCTAssertEqual(row0[2], "-0.05")
        XCTAssertEqual(row0[18], "-12")
        XCTAssertEqual(row0[20], "-12.30")

        let row1 = serializeEntry(entries[1]).split(separator: "\t", omittingEmptySubsequences: false)
        XCTAssertEqual(row1[1], "-0")
        XCTAssertEqual(row1[2], "-0")
        XCTAssertEqual(row1[18], "0")
        XCTAssertEqual(row1[20], "0.05")

        let row2 = serializeEntry(entries[2]).split(separator: "\t", omittingEmptySubsequences: false)
        XCTAssertEqual(row2[1], "1000000000000000")
        XCTAssertEqual(row2[2], "245.55")

        // Direct old-vs-new byte assertions for signed zero, tiny negatives, and half-cent boundaries.
        func legacyFmtCurrency(_ val: Double) -> String {
            let rounded = (val * 100.0).rounded() / 100.0
            return rounded == rounded.rounded(.down) ? String(format: "%.0f", rounded) : String(format: "%.2f", rounded)
        }
        let boundaryValues: [Double] = [
            0.0,
            -0.0,
            0.001,
            0.004,
            0.0049,
            -0.001,
            -0.002,
            -0.003,
            -0.004,
            -0.0049,
            -Double.leastNonzeroMagnitude,
            0.005,
            -0.005,
            0.015,
            -0.015,
            0.025,
            -0.025,
            0.995,
            -0.995,
            1.005,
            -1.005,
            2.675,
            -2.675,
            99.995,
            -99.995,
            245.55000000000001,
            -245.55000000000001,
            -0.50,
            -0.05,
            -12.00,
            -12.30,
            1_000_000_000_000_000.0,
            -1_000_000_000_000_000.0,
        ]
        for value in boundaryValues {
            let serialized = serializeEntry(FundEntry(date: "2025-01-01", value: value))
            let fields = serialized.split(separator: "\t", omittingEmptySubsequences: false)
            let actual = String(fields[1])
            let expected = legacyFmtCurrency(value)
            XCTAssertEqual(
                Array(actual.utf8),
                Array(expected.utf8),
                "Byte mismatch for value \(value): got '\(actual)', expected '\(expected)'"
            )
        }

        let tsv = buildTSV(entries)
        let parsed = try XCTUnwrap(readableTSV(tsv))
        XCTAssertEqual(parsed.count, 3)
        XCTAssertEqual(parsed[0].value, -0.50, accuracy: 1e-6)
        XCTAssertEqual(parsed[0].cash ?? 0, -0.05, accuracy: 1e-6)
        XCTAssertEqual(parsed[0].unrealized_pnl ?? 0, -12.0, accuracy: 1e-6)
        XCTAssertEqual(parsed[0].fee ?? 0, -12.30, accuracy: 1e-6)
        XCTAssertEqual(parsed[1].value, 0)
        XCTAssertEqual(parsed[1].cash, 0)
        XCTAssertEqual(parsed[2].value, 1_000_000_000_000_000.0, accuracy: 1.0)
        XCTAssertEqual(parsed[2].cash ?? 0, 245.55, accuracy: 1e-6)
    }

    func testTSVPerformanceBuildAndParseMultiThousandRows() throws {
        let rowCount = 3000
        var entries: [FundEntry] = []
        entries.reserveCapacity(rowCount)
        for i in 0..<rowCount {
            let year = 2018 + (i / 365)
            let dayOfYear = i % 365
            let month = (dayOfYear / 30) + 1
            let day = (dayOfYear % 30) + 1
            let date = String(format: "%04d-%02d-%02d", year, min(month, 12), min(day, 28))
            var entry = FundEntry(
                date: date,
                value: 10_000.0 + Double(i) * 1.37,
                cash: 2_500.25 + Double(i % 100) * 0.15,
                action: i.isMultiple(of: 3) ? .BUY : .HOLD,
                amount: i.isMultiple(of: 3) ? 150.50 : nil,
                shares: i.isMultiple(of: 3) ? 0.00251234 : nil,
                price: i.isMultiple(of: 3) ? 60_123.45 : nil,
                fund_size: 12_500.0 + Double(i) * 1.5,
                notes: i.isMultiple(of: 50) ? "note\twith\nbreaks" : "regular note"
            )
            if i.isMultiple(of: 25) {
                entry.formulas = ["value": "=10000+\(i)*1.37"]
            }
            entries.append(entry)
        }
        let sortedEntries = sortedChronologically(entries)
        let tsv = buildTSV(sortedEntries)
        XCTAssertEqual(try XCTUnwrap(readableTSV(tsv)).count, rowCount)

        measure {
            let built = buildTSV(sortedEntries)
            let parsed = readableTSV(built)
            XCTAssertEqual(parsed?.count, rowCount)
        }
    }

    // MARK: - JSON Config Round-Trip

    func testFundConfigJSONRoundTrip() {
        let config = FundConfig(
            platform: "coinbase", ticker: "BTC",
            fund_type: .crypto, status: .active, category: .sov,
            target_apy: 0.15, interval_days: 7,
            input_min_usd: 100, input_mid_usd: 150, input_max_usd: 200,
            max_at_pct: -0.30, min_profit_usd: 100,
            cash_apy: 0.05, manage_cash: true, cash_fund: "coinbase-cash",
            margin_enabled: false, accumulate: true,
            dividend_reinvest: true, interest_reinvest: true, expense_from_fund: true,
            initial_margin_rate: 0.1, maintenance_margin_rate: 0.05, contract_multiplier: 100
        )

        let data = try! JSONEncoder.pretty.encode(config)
        let decoded = try! JSONDecoder().decode(FundConfig.self, from: data)

        XCTAssertEqual(decoded.platform, "coinbase")
        XCTAssertEqual(decoded.ticker, "BTC")
        XCTAssertEqual(decoded.fund_type, .crypto)
        XCTAssertEqual(decoded.status, .active)
        XCTAssertEqual(decoded.category, .sov)
        XCTAssertEqual(decoded.target_apy, 0.15)
        XCTAssertEqual(decoded.interval_days, 7)
        XCTAssertEqual(decoded.input_min_usd, 100)
        XCTAssertEqual(decoded.input_mid_usd, 150)
        XCTAssertEqual(decoded.input_max_usd, 200)
        XCTAssertEqual(decoded.max_at_pct, -0.30)
        XCTAssertEqual(decoded.min_profit_usd, 100)
        XCTAssertEqual(decoded.cash_apy, 0.05)
        XCTAssertEqual(decoded.manage_cash, true)
        XCTAssertEqual(decoded.cash_fund, "coinbase-cash")
        XCTAssertEqual(decoded.margin_enabled, false)
        XCTAssertEqual(decoded.accumulate, true)
        XCTAssertEqual(decoded.dividend_reinvest, true)
        XCTAssertEqual(decoded.interest_reinvest, true)
        XCTAssertEqual(decoded.expense_from_fund, true)
        XCTAssertEqual(decoded.initial_margin_rate, 0.1)
        XCTAssertEqual(decoded.maintenance_margin_rate, 0.05)
        XCTAssertEqual(decoded.contract_multiplier, 100)
    }

    func testFundConfigDerivativesFields() {
        let config = FundConfig(
            fund_type: .derivatives, status: .active,
            initial_margin_rate: 0.10, maintenance_margin_rate: 0.05, contract_multiplier: 100
        )
        let data = try! JSONEncoder.pretty.encode(config)
        let decoded = try! JSONDecoder().decode(FundConfig.self, from: data)

        XCTAssertEqual(decoded.fund_type, .derivatives)
        XCTAssertEqual(decoded.initial_margin_rate, 0.10)
        XCTAssertEqual(decoded.maintenance_margin_rate, 0.05)
        XCTAssertEqual(decoded.contract_multiplier, 100)
    }

    func testFundConfigChartBoundsRoundTrip() {
        var config = FundConfig()
        config.chart_bounds = [
            "value": ChartBounds(yMin: 0, yMax: 1000),
            "gain": ChartBounds(yMin: -100, yMax: 500)
        ]

        let data = try! JSONEncoder.pretty.encode(config)
        let decoded = try! JSONDecoder().decode(FundConfig.self, from: data)

        XCTAssertEqual(decoded.chart_bounds?["value"], ChartBounds(yMin: 0, yMax: 1000))
        XCTAssertEqual(decoded.chart_bounds?["gain"], ChartBounds(yMin: -100, yMax: 500))
    }

    // MARK: - Backup JSON Format

    func testBackupJSONStructure() {
        let fund = FundData(
            platform: "coinbase", ticker: "BTC",
            config: FundConfig(
                platform: "coinbase", ticker: "BTC",
                fund_type: .crypto, status: .active,
                target_apy: 0.15, interval_days: 7,
                input_min_usd: 100, input_mid_usd: 150, input_max_usd: 200,
                max_at_pct: -0.25, min_profit_usd: 500,
                cash_apy: 0.04, accumulate: true
            ),
            entries: [
                FundEntry(date: "2025-01-01", value: 1000, action: .BUY, amount: 500, shares: 10),
                FundEntry(date: "2025-01-08", value: 1100, action: .HOLD, dividend: 5.0),
            ]
        )

        // Build a backup-style JSON dict from the fund
        var configDict: [String: Any] = [:]
        let configData = try! JSONEncoder.pretty.encode(fund.config)
        if let parsed = try? JSONSerialization.jsonObject(with: configData) as? [String: Any] {
            configDict = parsed
        }

        let entriesArray: [[String: Any]] = fund.entries.map { entry in
            var d: [String: Any] = ["date": entry.date, "value": entry.value]
            if let v = entry.action { d["action"] = v.rawValue }
            if let v = entry.amount { d["amount"] = v }
            if let v = entry.shares { d["shares"] = v }
            if let v = entry.dividend { d["dividend"] = v }
            return d
        }

        let backup: [String: Any] = [
            "version": "1.0.0",
            "backup_date": "2025-01-15T00:00:00Z",
            "funds": [[
                "id": fund.id,
                "platform": fund.platform,
                "ticker": fund.ticker,
                "config": configDict,
                "entries": entriesArray
            ]]
        ]

        let data = try! JSONSerialization.data(withJSONObject: backup, options: [.prettyPrinted, .sortedKeys])
        let reparsed = try! JSONSerialization.jsonObject(with: data) as! [String: Any]

        XCTAssertEqual(reparsed["version"] as? String, "1.0.0")
        let funds = reparsed["funds"] as! [[String: Any]]
        XCTAssertEqual(funds.count, 1)
        XCTAssertEqual(funds[0]["platform"] as? String, "coinbase")
        XCTAssertEqual(funds[0]["ticker"] as? String, "BTC")
        let entries = funds[0]["entries"] as! [[String: Any]]
        XCTAssertEqual(entries.count, 2)
        XCTAssertEqual(entries[0]["action"] as? String, "BUY")
        XCTAssertEqual(entries[1]["dividend"] as? Double, 5.0)
    }

    // MARK: - Directory Import

    func testDirectoryImportReplacesBothFundFiles() async throws {
        let store = makeIsolatedFundStore()
        let platform = "dirio-\(UUID().uuidString.prefix(8).lowercased())"
        let original = FundData(
            platform: platform,
            ticker: "asset",
            config: FundConfig(fund_type: .stock, status: .active, target_apy: 0.10, interval_days: 7),
            entries: [
                FundEntry(date: "2025-01-01", value: 1000, action: .BUY, amount: 500),
                FundEntry(date: "2025-01-08", value: 1050, action: .HOLD),
            ]
        )
        let fundId = original.id
        addTeardownBlock { [store, fundId] in
            try? await store.deleteFund(id: fundId)
        }
        try await store.writeFund(original)

        // Copy the pair persisted by writeFund to build a one-fund import fixture.
        let sourceDir = tempDir.appending(path: "exported", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: sourceDir, withIntermediateDirectories: true)
        for ext in ["json", "tsv"] {
            let name = "\(fundId).\(ext)"
            try FileManager.default.copyItem(
                at: store.fundsDirectory.appending(path: name, directoryHint: .notDirectory),
                to: sourceDir.appending(path: name, directoryHint: .notDirectory)
            )
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: sourceDir.appending(path: "\(fundId).json", directoryHint: .notDirectory).path(percentEncoded: false)))
        XCTAssertTrue(FileManager.default.fileExists(atPath: sourceDir.appending(path: "\(fundId).tsv", directoryHint: .notDirectory).path(percentEncoded: false)))

        // Make both destination halves observably stale. Import must replace both,
        // rather than merely copying a TSV or leaving an existing JSON config behind.
        let replacement = FundData(
            platform: platform,
            ticker: "asset",
            config: FundConfig(fund_type: .stock, status: .closed, target_apy: 0.91, interval_days: 30),
            entries: [FundEntry(date: "2025-02-01", value: 1, action: .SELL, amount: 1)]
        )
        try await store.writeFund(replacement)

        let imported = try await store.importFromDirectory(sourceDir)
        XCTAssertEqual(imported, 1)
        let maybeRestored = await store.readFundById(fundId)
        let restored = try XCTUnwrap(maybeRestored)
        XCTAssertEqual(restored.config.status, .active)
        XCTAssertEqual(restored.config.target_apy, 0.10)
        XCTAssertEqual(restored.entries.count, original.entries.count)
        XCTAssertEqual(restored.entries.map(\.date), original.entries.map(\.date))
        XCTAssertEqual(restored.entries.map(\.value), original.entries.map(\.value))
        XCTAssertEqual(restored.entries.map(\.action), original.entries.map(\.action))
    }

    func testDirectoryImportRejectsConfigWhosePersistedIdDoesNotMatchFilename() async throws {
        let store = makeIsolatedFundStore()
        let platform = "dirmismatch-\(UUID().uuidString.prefix(8).lowercased())"
        let original = FundData(
            platform: platform,
            ticker: "asset",
            config: FundConfig(fund_type: .stock, status: .active),
            entries: [FundEntry(date: "2025-01-01", value: 100)]
        )
        addTeardownBlock { [store, id = original.id] in
            try? await store.deleteFund(id: id)
        }
        try await store.writeFund(original)

        let sourceDir = tempDir.appending(path: "mismatched-export", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: sourceDir, withIntermediateDirectories: true)
        for ext in ["json", "tsv"] {
            let name = "\(original.id).\(ext)"
            try FileManager.default.copyItem(
                at: store.fundsDirectory.appending(path: name, directoryHint: .notDirectory),
                to: sourceDir.appending(path: name, directoryHint: .notDirectory)
            )
        }
        let configURL = sourceDir.appending(path: "\(original.id).json", directoryHint: .notDirectory)
        var mismatchedConfig = try JSONDecoder().decode(FundConfig.self, from: Data(contentsOf: configURL))
        mismatchedConfig.fund_id = "\(original.id)-other"
        try JSONEncoder.pretty.encode(mismatchedConfig).write(to: configURL, options: .atomic)

        do {
            _ = try await store.importFromDirectory(sourceDir)
            XCTFail("directory import must reject a config whose persisted id redirects its filename")
        } catch {
            // expected: no pair was accepted from this source directory
        }
        let maybeLive = await store.readFundById(original.id)
        let live = try XCTUnwrap(maybeLive)
        XCTAssertEqual(live.entries.first?.value, 100,
                       "rejected input must not replace the existing live pair")
    }

    // MARK: - Backup JSON Import Parsing

    func testBackupJSONImportParsingUsesFundStoreBoundary() async throws {
        let store = makeIsolatedFundStore()
        let platform = "backupio-\(UUID().uuidString.prefix(8).lowercased())"
        let fund = BackupFund(
            id: "\(platform)-btc",
            platform: platform,
            ticker: "btc",
            config: FundConfig(fund_type: .crypto, status: .active, target_apy: 0.15, interval_days: 7,
                               input_min_usd: 100, accumulate: true),
            entries: [
                FundEntry(date: "2025-01-01", value: 1000, action: .BUY, amount: 500, shares: 10),
                FundEntry(date: "2025-01-08", value: 1100, action: .HOLD),
                FundEntry(date: "2025-01-15", value: 1200, action: .SELL, amount: 200, shares: 4),
            ]
        )
        let backupURL = tempDir.appending(path: "backup.json", directoryHint: .notDirectory)
        let document = BackupDocument(funds: [fund], backupDate: "2025-01-15T00:00:00Z")
        try JSONEncoder.pretty.encode(document).write(to: backupURL)
        addTeardownBlock { [store, id = fund.id] in
            try? await store.deleteFund(id: id)
        }

        let preflightCount = try await store.backupJSONFundCount(backupURL)
        XCTAssertEqual(preflightCount, 1)
        let imported = try await store.importFromBackupJSON(backupURL)
        XCTAssertEqual(imported, 1)

        let maybeRestored = await store.readFundById(fund.id)
        let restored = try XCTUnwrap(maybeRestored)
        XCTAssertEqual(restored.platform, platform)
        XCTAssertEqual(restored.ticker, "btc")
        XCTAssertEqual(restored.config.target_apy, 0.15)
        XCTAssertEqual(restored.entries.count, fund.entries.count)
        XCTAssertEqual(restored.entries.map(\.date), fund.entries.map(\.date))
        XCTAssertEqual(restored.entries.map(\.action), fund.entries.map(\.action))
        XCTAssertEqual(restored.entries.map(\.amount), fund.entries.map(\.amount))
        XCTAssertEqual(restored.entries.map(\.shares), fund.entries.map(\.shares))
    }

    func testBackupJSONSkipsTestFunds() {
        // Verify test platform detection works for import filtering
        XCTAssertTrue(isTestPlatform("coinbasetest"))
        XCTAssertTrue(isTestPlatform("robinhoodtest"))
        XCTAssertTrue(isTestPlatform("demoAccount"))
        XCTAssertFalse(isTestPlatform("coinbase"))
        XCTAssertFalse(isTestPlatform("robinhood"))
    }

    func testBackupJSONInvalidFormatHandling() async throws {
        // Previously this test only exercised the Swift stdlib `JSONSerialization` — a bug
        // in `FundStore.importFromBackupJSON` would not have failed it. Now we actually call
        // the production method against temp files with malformed content and verify it
        // throws or returns 0-imported.
        let store = makeIsolatedFundStore()
        let tempDir = FileManager.default.temporaryDirectory
            .appending(path: "escapemint-test-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        // Empty JSON — no "funds" key → should throw (invalid backup format)
        let emptyURL = tempDir.appending(path: "empty.json", directoryHint: .notDirectory)
        try "{}".data(using: .utf8)!.write(to: emptyURL)
        do {
            _ = try await store.importFromBackupJSON(emptyURL)
            XCTFail("Expected importFromBackupJSON to throw on missing 'funds' key")
        } catch {
            // expected
        }

        // Present but empty funds array is syntactically valid but has no usable
        // restore set. It must throw so a Replace All caller cannot erase existing
        // data and then report a successful zero-fund import.
        let zeroFundsURL = tempDir.appending(path: "zero.json", directoryHint: .notDirectory)
        try #"{"version":"1.0.0","funds":[]}"#.data(using: .utf8)!.write(to: zeroFundsURL)
        let zeroPreflightCount = try await store.backupJSONFundCount(zeroFundsURL)
        XCTAssertEqual(zeroPreflightCount, 0)
        do {
            _ = try await store.importFromBackupJSON(zeroFundsURL)
            XCTFail("Expected importFromBackupJSON to reject an empty usable set")
        } catch {
            // expected
        }
    }

    // MARK: - TSV Column Building

    func testBuildTSVHasCorrectHeaders() {
        let tsv = buildTSV([])
        let lines = tsv.split(separator: "\n")
        XCTAssertEqual(lines.count, 1) // header only
        let headers = lines[0].split(separator: "\t").map(String.init)
        XCTAssertEqual(headers.count, 22)
        XCTAssertEqual(headers[0], "date")
        XCTAssertEqual(headers[1], "value")
        XCTAssertEqual(headers[2], "cash")
        XCTAssertEqual(headers[3], "action")
        XCTAssertEqual(headers[14], "notes")
        XCTAssertEqual(headers[20], "fee")
        XCTAssertEqual(headers[21], "margin")
    }

    func testSerializeEntryColumnCount() {
        let entry = FundEntry(date: "2025-01-01", value: 100)
        let serialized = serializeEntry(entry)
        let parts = serialized.split(separator: "\t", omittingEmptySubsequences: false)
        XCTAssertEqual(parts.count, 22)
    }

    // MARK: - FundData Identity

    func testFundDataId() {
        let fund = FundData(
            platform: "coinbase", ticker: "BTC",
            config: FundConfig(), entries: []
        )
        XCTAssertEqual(fund.id, "coinbase-BTC")
    }

    func testFundDataIdCaseSensitive() {
        let fund1 = FundData(platform: "Coinbase", ticker: "btc", config: FundConfig(), entries: [])
        let fund2 = FundData(platform: "coinbase", ticker: "BTC", config: FundConfig(), entries: [])
        XCTAssertNotEqual(fund1.id, fund2.id)
    }

    func testFundDataIdUsesPersistedFundId() {
        let fund = FundData(
            platform: "rh", ticker: "tqqq",
            config: FundConfig(fund_id: "robinhood-tqqq"), entries: []
        )
        XCTAssertEqual(fund.id, "robinhood-tqqq")
    }

    func testSafeFundIDBoundaryRejectsPathComponents() {
        for safe in ["coinbase-btc_1.0", "name space", "Crédit-資産"] {
            XCTAssertTrue(FundStore.isSafeFundID(safe))
        }
        for unsafe in ["", ".", "..", "../escape", "a/b", "a\\b", "nul\0id"] {
            XCTAssertFalse(FundStore.isSafeFundID(unsafe), "\(unsafe) must not be usable as a file name")
        }
    }

    // MARK: - Backup JSON Entry Serialization

    func testBackupEntryRoundTripThroughTSV() {
        // Simulate the backup JSON -> TSV -> readableTSV pipeline
        let entryDict: [String: Any] = [
            "date": "2025-03-01",
            "value": 1500.0,
            "cash": 3000.0,
            "action": "BUY",
            "amount": 500.0,
            "shares": 10.0,
            "price": 150.0,
            "dividend": 25.0,
            "notes": "test note with\ttab"
        ]

        // Build TSV line from dict (matching importFromBackupJSON logic)
        let cols: [String] = [
            entryDict["date"] as? String ?? "",
            formatTestNum(entryDict["value"]),
            formatTestNum(entryDict["cash"]),
            entryDict["action"] as? String ?? "",
            formatTestNum(entryDict["amount"]),
            formatTestNum(entryDict["shares"]),
            formatTestNum(entryDict["price"]),
            formatTestNum(entryDict["dividend"]),
            "", "", "", "", "", "",
            (entryDict["notes"] as? String ?? "")
                .replacingOccurrences(of: "\t", with: "\\t")
                .replacingOccurrences(of: "\n", with: "\\n"),
            "", "", "", "", "", "", ""
        ]
        let line = cols.joined(separator: "\t")

        let headers = ["date", "value", "cash", "action", "amount", "shares", "price",
                       "dividend", "expense", "cash_interest", "fund_size",
                       "margin_available", "margin_borrowed", "margin_expense",
                       "notes", "contracts", "entry_price", "liquidation_price",
                       "unrealized_pnl", "margin_locked", "fee", "margin"]

        let entry = parseEntry(line, headers: headers)
        XCTAssertEqual(entry.date, "2025-03-01")
        XCTAssertEqual(entry.value, 1500.0, accuracy: 0.01)
        XCTAssertEqual(entry.cash, 3000.0)
        XCTAssertEqual(entry.action, .BUY)
        XCTAssertEqual(entry.amount, 500.0)
        XCTAssertEqual(entry.shares, 10.0)
        XCTAssertEqual(entry.price, 150.0)
        XCTAssertEqual(entry.dividend, 25.0)
        XCTAssertEqual(entry.notes, "test note with\ttab")
    }

    // MARK: - Backup before replacement / safe backup paths

    func testBackupFundPreservesOriginalPairBeforeReplacement() async throws {
        let store = makeIsolatedFundStore()
        let platform = "backupreplace-\(UUID().uuidString.prefix(8).lowercased())"
        let original = FundData(
            platform: platform,
            ticker: "asset",
            config: FundConfig(fund_type: .stock, status: .active, target_apy: 0.12),
            entries: [FundEntry(date: "2025-01-01", value: 100, action: .BUY, amount: 100)]
        )
        addTeardownBlock { [store, id = original.id] in
            try? await store.deleteFund(id: id)
        }
        try await store.writeFund(original)

        let backupDir = try await store.backupFund(id: original.id)
        defer { try? FileManager.default.removeItem(at: backupDir) }

        let replacement = [FundEntry(date: "2025-02-01", value: 250, action: .HOLD)]
        try await store.replaceEntries(fundId: original.id, entries: replacement)

        let maybeLive = await store.readFundById(original.id)
        let live = try XCTUnwrap(maybeLive)
        XCTAssertEqual(live.entries.count, 1)
        XCTAssertEqual(live.entries.first?.date, replacement[0].date)
        XCTAssertEqual(live.entries.first?.value, replacement[0].value)
        let backedUpEntries = try String(
            contentsOf: backupDir.appending(path: "\(original.id).tsv", directoryHint: .notDirectory), encoding: .utf8
        )
        let parsedBackup = try XCTUnwrap(readableTSV(backedUpEntries))
        XCTAssertEqual(parsedBackup.count, 1)
        XCTAssertEqual(parsedBackup.first?.date, original.entries[0].date)
        XCTAssertEqual(parsedBackup.first?.value, original.entries[0].value)
        XCTAssertEqual(parsedBackup.first?.action, original.entries[0].action)
        let backedUpConfig = try JSONDecoder().decode(
            FundConfig.self,
            from: Data(contentsOf: backupDir.appending(path: "\(original.id).json", directoryHint: .notDirectory))
        )
        XCTAssertEqual(backedUpConfig.target_apy, original.config.target_apy)
    }

    func testBackupImportRejectsUnsafeFundIdWithoutEscapingFundsDirectory() async throws {
        let store = makeIsolatedFundStore()
        let suffix = UUID().uuidString.prefix(8).lowercased()
        let platform = "safeid-\(suffix)"
        let safeId = "\(platform)-btc"
        let unsafeId = "../escaped-backup-\(suffix)"
        let escapedJSON = store.fundsDirectory
            .appending(path: "\(unsafeId).json", directoryHint: .notDirectory).standardizedFileURL
        let escapedTSV = store.fundsDirectory
            .appending(path: "\(unsafeId).tsv", directoryHint: .notDirectory).standardizedFileURL
        // If a future regression writes through `..`, remove only this uniquely-named
        // sentinel after asserting the failure so the test never leaves Documents dirty.
        defer {
            try? FileManager.default.removeItem(at: escapedJSON)
            try? FileManager.default.removeItem(at: escapedTSV)
        }
        addTeardownBlock { [store, safeId] in
            try? await store.deleteFund(id: safeId)
        }

        let config = FundConfig(fund_type: .crypto, status: .active)
        let backup = BackupDocument(
            funds: [
                BackupFund(id: safeId, platform: platform, ticker: "btc", config: config,
                           entries: [FundEntry(date: "2025-01-01", value: 100)]),
                BackupFund(id: unsafeId, platform: platform, ticker: "escape", config: config,
                           entries: [FundEntry(date: "2025-01-01", value: 999)]),
            ],
            backupDate: "2025-01-15T00:00:00Z"
        )
        let backupURL = tempDir.appending(path: "unsafe-id.json", directoryHint: .notDirectory)
        try JSONEncoder.pretty.encode(backup).write(to: backupURL)

        let imported = try await store.importFromBackupJSON(backupURL)
        XCTAssertEqual(imported, 1)
        let safeFund = await store.readFundById(safeId)
        XCTAssertNotNil(safeFund)
        XCTAssertFalse(FileManager.default.fileExists(atPath: escapedJSON.path(percentEncoded: false)))
        XCTAssertFalse(FileManager.default.fileExists(atPath: escapedTSV.path(percentEncoded: false)))
    }

    // MARK: - FundDataStore.applyRenames

    func testApplyRenamesSwapsFundByOldId() {
        let btc = FundData(platform: "coinbase", ticker: "btc",
                           config: FundConfig(fund_type: .crypto), entries: [])
        let eth = FundData(platform: "coinbase", ticker: "eth",
                           config: FundConfig(fund_type: .crypto), entries: [])
        let renamedBTC = FundData(platform: "cb", ticker: "btc",
                                  config: btc.config, entries: btc.entries)

        let result = FundDataStore.applyRenames(
            to: [btc, eth],
            edits: [("coinbase-btc", renamedBTC)]
        )

        XCTAssertEqual(result.count, 2)
        XCTAssertTrue(result.contains(where: { $0.id == "cb-btc" }))
        XCTAssertFalse(result.contains(where: { $0.id == "coinbase-btc" }))
        XCTAssertTrue(result.contains(where: { $0.id == "coinbase-eth" }),
                      "Untouched funds should be preserved")
    }

    func testApplyRenamesBatchHandlesPlatformWideRename() {
        let btc = FundData(platform: "coinbase", ticker: "btc",
                           config: FundConfig(fund_type: .crypto), entries: [])
        let eth = FundData(platform: "coinbase", ticker: "eth",
                           config: FundConfig(fund_type: .crypto), entries: [])
        let tqqq = FundData(platform: "robinhood", ticker: "tqqq",
                            config: FundConfig(fund_type: .stock), entries: [])

        let edits: [(oldId: String, newFund: FundData)] = [
            ("coinbase-btc", FundData(platform: "cb", ticker: "btc", config: btc.config, entries: [])),
            ("coinbase-eth", FundData(platform: "cb", ticker: "eth", config: eth.config, entries: [])),
        ]
        let result = FundDataStore.applyRenames(to: [btc, eth, tqqq], edits: edits)

        let platforms = Set(result.map(\.platform))
        XCTAssertEqual(platforms, ["cb", "robinhood"])
        XCTAssertEqual(result.count, 3)
    }

    func testApplyRenamesIgnoresUnknownOldId() {
        let btc = FundData(platform: "coinbase", ticker: "btc",
                           config: FundConfig(fund_type: .crypto), entries: [])
        let result = FundDataStore.applyRenames(
            to: [btc],
            edits: [("nonexistent-fund", btc)]
        )
        XCTAssertEqual(result.count, 1)
        XCTAssertEqual(result[0].id, "coinbase-btc")
    }

    func testPrepareRenameEditsStampsLegacyFundId() {
        let renamed = FundData(platform: "rh", ticker: "tqqq",
                               config: FundConfig(fund_type: .stock), entries: [])

        let edits = FundDataStore.prepareRenameEdits([
            ("robinhood-tqqq", renamed)
        ])

        XCTAssertEqual(edits.count, 1)
        XCTAssertEqual(edits[0].newFund.id, "robinhood-tqqq")
        XCTAssertEqual(edits[0].newFund.platform, "rh")
    }

    func testPrepareRenameEditsPinsDefaultCashFundForPlatformWideRename() {
        var tradingConfig = FundConfig(fund_type: .stock)
        tradingConfig.manage_cash = false
        let tqqq = FundData(platform: "rh", ticker: "tqqq",
                            config: tradingConfig, entries: [])
        let cash = FundData(platform: "rh", ticker: "cash",
                            config: FundConfig(fund_type: .cash), entries: [])

        let edits = FundDataStore.prepareRenameEdits([
            ("robinhood-tqqq", tqqq),
            ("robinhood-cash", cash),
        ])

        let renamedTQQQ = edits.first { $0.oldId == "robinhood-tqqq" }!.newFund
        XCTAssertEqual(renamedTQQQ.id, "robinhood-tqqq")
        XCTAssertEqual(renamedTQQQ.config.cash_fund, "robinhood-cash")
    }

    func testApplyPlatformDeletionRemovesOnlyMatchingPlatform() {
        let oldDuplicate = FundData(platform: "robinhood", ticker: "tqqq",
                                    config: FundConfig(fund_id: "robinhood-tqqq", fund_type: .stock), entries: [])
        let renamedCurrent = FundData(platform: "rh", ticker: "tqqq",
                                      config: FundConfig(fund_id: "rh-tqqq", fund_type: .stock), entries: [])
        let coinbase = FundData(platform: "coinbase", ticker: "btc",
                                config: FundConfig(fund_type: .crypto), entries: [])

        let result = FundDataStore.applyPlatformDeletion(
            to: [oldDuplicate, renamedCurrent, coinbase],
            platform: " Robinhood "
        )

        XCTAssertEqual(result.map(\.id).sorted(), ["coinbase-btc", "rh-tqqq"])
        XCTAssertFalse(result.contains { $0.platform == "robinhood" })
    }

    // MARK: - updateHistoryCache

    func testUpdateHistoryCachePreservesUnrelatedConfigFields() async throws {
        // Verifies the read-modify-write merge: a fund written with chart_bounds,
        // dollar_decimals, and a populated DCA/cash config must retain all of those after
        // updateHistoryCache patches only the history_cache slot.
        let store = makeIsolatedFundStore()
        let uniqueId = "storage-test-update-history-cache-\(UUID().uuidString.prefix(8).lowercased())"
        var config = FundConfig(
            fund_type: .stock, status: .closed,
            target_apy: 0.12, interval_days: 7,
            input_min_usd: 100, input_mid_usd: 150, input_max_usd: 200,
            max_at_pct: -0.25, min_profit_usd: 50,
            cash_apy: 0.05, manage_cash: true,
            accumulate: true, dividend_reinvest: true
        )
        config.dollar_decimals = 4
        config.chart_bounds = ["value": ChartBounds(yMin: 0, yMax: 1000)]
        let fund = FundData(platform: uniqueId, ticker: "test", config: config, entries: [])

        try await store.writeFund(fund)
        // Register cleanup IMMEDIATELY after the fund lands on disk so the on-disk JSON gets
        // removed even if a later XCTAssert fails or throws. A trailing deleteFund call at the
        // end of the test would leak the file on assertion failure and could make a subsequent
        // run see stale state.
        let fundId = fund.id
        addTeardownBlock {
            try? await store.deleteFund(id: fundId)
        }

        let metrics = ClosedFundMetrics(
            totalInvestedUsd: 1000, totalReturnedUsd: 1200,
            totalDividendsUsd: 0, totalCashInterestUsd: 0, totalExpensesUsd: 0,
            netGainUsd: 200, returnPct: 0.2, apy: 0.4,
            startDate: "2024-01-01", endDate: "2024-06-01", durationDays: 152
        )
        let cache = FundHistoryCache(entryFingerprint: "test-fingerprint", closedMetrics: metrics)
        let wrote = try await store.updateHistoryCache(fundId: fund.id, cache: cache)
        XCTAssertTrue(wrote)

        let maybeReloaded = await store.readFundById(fund.id)
        let reloaded = try XCTUnwrap(maybeReloaded)
        XCTAssertEqual(reloaded.config.history_cache?.entryFingerprint, "test-fingerprint")
        let cachedMetrics = try XCTUnwrap(reloaded.config.history_cache?.closedMetrics)
        XCTAssertEqual(cachedMetrics.netGainUsd, 200, accuracy: 0.01)
        // Critically: unrelated fields must survive the merge.
        XCTAssertEqual(reloaded.config.dollar_decimals, 4)
        XCTAssertEqual(reloaded.config.chart_bounds?["value"], ChartBounds(yMin: 0, yMax: 1000))
        XCTAssertEqual(reloaded.config.target_apy, 0.12)
        XCTAssertEqual(reloaded.config.cash_apy, 0.05)
        XCTAssertEqual(reloaded.config.manage_cash, true)
        XCTAssertEqual(reloaded.config.status, .closed)
    }

    func testUpdateHistoryCacheReturnsFalseWhenFundMissing() async throws {
        // addFund/recompute can race ahead of writeFund; updateHistoryCache must report
        // "no-op" rather than throw so the caller can skip the in-memory cache patch and
        // avoid suppressing iCloud reloads on a no-op write.
        let store = makeIsolatedFundStore()
        let wrote = try await store.updateHistoryCache(
            fundId: "storage-test-missing-fund-\(UUID().uuidString)",
            cache: FundHistoryCache(entryFingerprint: "x", closedMetrics: nil)
        )
        XCTAssertFalse(wrote)
    }

    func testUpdateHistoryCachesBatchPreservesUnrelatedFieldsAndIsolatesFailures() async throws {
        let store = makeIsolatedFundStore()
        let suffix = UUID().uuidString.prefix(8).lowercased()

        func makeClosedFund(ticker: String) -> FundData {
            var config = FundConfig(
                fund_type: .stock, status: .closed,
                target_apy: 0.12, interval_days: 7,
                input_min_usd: 100, input_mid_usd: 150, input_max_usd: 200,
                max_at_pct: -0.25, min_profit_usd: 50,
                cash_apy: 0.05, manage_cash: true,
                accumulate: true, dividend_reinvest: true
            )
            config.dollar_decimals = 4
            config.chart_bounds = ["value": ChartBounds(yMin: 0, yMax: 1000)]
            return FundData(platform: "batch-\(suffix)", ticker: ticker, config: config, entries: [])
        }

        let first = makeClosedFund(ticker: "aaa")
        let second = makeClosedFund(ticker: "bbb")
        try await store.writeFunds([first, second])
        let cleanupIds = [first.id, second.id]
        addTeardownBlock {
            for id in cleanupIds {
                try? await store.deleteFund(id: id)
            }
        }

        let metrics = ClosedFundMetrics(
            totalInvestedUsd: 1000, totalReturnedUsd: 1250,
            totalDividendsUsd: 0, totalCashInterestUsd: 0, totalExpensesUsd: 0,
            netGainUsd: 250, returnPct: 0.25, apy: 0.5,
            startDate: "2024-01-01", endDate: "2024-06-01", durationDays: 152
        )
        let firstCache = FundHistoryCache(entryFingerprint: "fp-first", closedMetrics: metrics)
        let secondCache = FundHistoryCache(entryFingerprint: "fp-second", closedMetrics: metrics)
        let missingId = "storage-test-missing-\(suffix)"
        let invalidId = "../invalid-\(suffix)"

        let proto: any FundStoreProtocol = store
        let result = await proto.updateHistoryCaches([
            (fundId: first.id, cache: firstCache),
            (fundId: missingId, cache: firstCache),
            (fundId: invalidId, cache: firstCache),
            (fundId: second.id, cache: secondCache)
        ])

        XCTAssertEqual(result.writtenFundIds, Set([first.id, second.id]))
        XCTAssertEqual(result.failures.count, 1)
        XCTAssertEqual(result.failures.first?.fundId, invalidId)

        let maybeReloadedFirst = await store.readFundById(first.id)
        let reloadedFirst = try XCTUnwrap(maybeReloadedFirst)
        XCTAssertEqual(reloadedFirst.config.history_cache, firstCache)
        XCTAssertEqual(reloadedFirst.config.dollar_decimals, 4)
        XCTAssertEqual(reloadedFirst.config.chart_bounds?["value"], ChartBounds(yMin: 0, yMax: 1000))
        XCTAssertEqual(reloadedFirst.config.target_apy, 0.12)

        let maybeReloadedSecond = await store.readFundById(second.id)
        let reloadedSecond = try XCTUnwrap(maybeReloadedSecond)
        XCTAssertEqual(reloadedSecond.config.history_cache, secondCache)
        XCTAssertEqual(reloadedSecond.config.dollar_decimals, 4)
        XCTAssertEqual(reloadedSecond.config.chart_bounds?["value"], ChartBounds(yMin: 0, yMax: 1000))
    }

    func testUpdateHistoryCachesStopsWhenTaskCancelled() async throws {
        let store = makeIsolatedFundStore()
        let suffix = UUID().uuidString.prefix(8).lowercased()
        let funds = (0..<3).map { index in
            FundData(
                platform: "cancel-\(suffix)",
                ticker: "f\(index)",
                config: FundConfig(fund_type: .stock, status: .closed),
                entries: []
            )
        }
        try await store.writeFunds(funds)
        let cleanupIds = funds.map(\.id)
        addTeardownBlock {
            for id in cleanupIds {
                try? await store.deleteFund(id: id)
            }
        }

        let cache = FundHistoryCache(entryFingerprint: "fp-cancel", closedMetrics: nil)
        let updates: [(fundId: String, cache: FundHistoryCache?)] = funds.map { ($0.id, cache) }
        let task = Task<HistoryCacheBatchResult, Never> {
            withUnsafeCurrentTask { $0?.cancel() }
            return await store.updateHistoryCaches(updates)
        }
        let result = await task.value

        XCTAssertTrue(result.writtenFundIds.isEmpty)
        XCTAssertTrue(result.failures.isEmpty)
        for fund in funds {
            let maybeReloaded = await store.readFundById(fund.id)
            let reloaded = try XCTUnwrap(maybeReloaded)
            XCTAssertNil(reloaded.config.history_cache)
        }
    }

    func testUpdateHistoryCachesBenchmark50ClosedFunds() async throws {
        let store = makeIsolatedFundStore()
        let suffix = UUID().uuidString.prefix(8).lowercased()
        let fundCount = 50
        let funds = (0..<fundCount).map { index in
            FundData(
                platform: "hcachebench-\(suffix)",
                ticker: "f\(index)",
                config: FundConfig(fund_type: .stock, status: .closed),
                entries: []
            )
        }
        try await store.writeFunds(funds)
        let cleanupIds = funds.map(\.id)
        addTeardownBlock {
            for id in cleanupIds {
                try? await store.deleteFund(id: id)
            }
        }

        let metrics = ClosedFundMetrics(
            totalInvestedUsd: 1000, totalReturnedUsd: 1150,
            totalDividendsUsd: 25, totalCashInterestUsd: 10, totalExpensesUsd: 5,
            netGainUsd: 150, returnPct: 0.15, apy: 0.30,
            startDate: "2024-01-01", endDate: "2024-07-01", durationDays: 182
        )
        let baselineCache = FundHistoryCache(entryFingerprint: "fp-seq", closedMetrics: metrics)
        let batchedCache = FundHistoryCache(entryFingerprint: "fp-batch", closedMetrics: metrics)
        let clock = ContinuousClock()

        // Baseline: K individual actor hops via updateHistoryCache.
        let sequentialDuration = try await clock.measure {
            for fund in funds {
                let wrote = try await store.updateHistoryCache(fundId: fund.id, cache: baselineCache)
                XCTAssertTrue(wrote)
            }
        }

        // Batched: 1 actor hop via updateHistoryCaches.
        let batchUpdates: [(fundId: String, cache: FundHistoryCache?)] = funds.map { ($0.id, batchedCache) }
        var batchResult = HistoryCacheBatchResult()
        let batchedDuration = await clock.measure {
            batchResult = await store.updateHistoryCaches(batchUpdates)
        }

        XCTAssertEqual(batchResult.writtenFundIds.count, fundCount)
        XCTAssertTrue(batchResult.failures.isEmpty)
        let maybeSampleReloaded = await store.readFundById(funds[fundCount - 1].id)
        let sampleReloaded = try XCTUnwrap(maybeSampleReloaded)
        XCTAssertEqual(sampleReloaded.config.history_cache, batchedCache)

        let summary = "50 closed-fund history_cache writes: sequential=\(sequentialDuration) (\(fundCount) actor hops), "
            + "batched=\(batchedDuration) (1 actor hop)"
        await MainActor.run {
            XCTContext.runActivity(named: summary) { _ in }
        }
    }

    // MARK: - updateFundStatus

    func testUpdateFundStatusPreservesNewerDiskFieldsAndHistoryCache() async throws {
        let store = makeIsolatedFundStore()
        let uniqueId = "storage-test-update-fund-status-\(UUID().uuidString.prefix(8).lowercased())"
        var config = FundConfig(
            fund_type: .stock, status: .closed,
            target_apy: 0.12, interval_days: 7,
            input_min_usd: 100, input_mid_usd: 150, input_max_usd: 200,
            max_at_pct: -0.25, min_profit_usd: 50,
            cash_apy: 0.05, manage_cash: true
        )
        config.dollar_decimals = 4
        config.chart_bounds = ["value": ChartBounds(yMin: 0, yMax: 1000)]
        let fund = FundData(platform: uniqueId, ticker: "test", config: config, entries: [])

        try await store.writeFund(fund)
        let fundId = fund.id
        addTeardownBlock {
            try? await store.deleteFund(id: fundId)
        }

        // Simulate a concurrent history_cache write landing on disk before status transition.
        let metrics = ClosedFundMetrics(
            totalInvestedUsd: 1000, totalReturnedUsd: 1200,
            totalDividendsUsd: 0, totalCashInterestUsd: 0, totalExpensesUsd: 0,
            netGainUsd: 200, returnPct: 0.2, apy: 0.4,
            startDate: "2024-01-01", endDate: "2024-06-01", durationDays: 152
        )
        let cache = FundHistoryCache(entryFingerprint: "reopen-fp", closedMetrics: metrics)
        let cacheWrote = try await store.updateHistoryCache(fundId: fund.id, cache: cache)
        XCTAssertTrue(cacheWrote)

        let result = try await store.updateFundStatus(fundId: fund.id, expected: .closed, to: .active)
        guard case .updated(let committed) = result else {
            XCTFail("Expected .updated result, got \(result)")
            return
        }

        XCTAssertEqual(committed.status, .active)
        XCTAssertEqual(committed.history_cache, cache)
        XCTAssertEqual(committed.dollar_decimals, 4)
        XCTAssertEqual(committed.chart_bounds?["value"], ChartBounds(yMin: 0, yMax: 1000))
        XCTAssertEqual(committed.target_apy, 0.12)

        // The status RMW returns the persisted config, including disk identity metadata.
        var expectedPersisted = config
        expectedPersisted.fund_id = fund.id
        expectedPersisted.platform = fund.platform
        expectedPersisted.ticker = fund.ticker
        expectedPersisted.status = .active
        expectedPersisted.history_cache = cache
        XCTAssertEqual(committed, expectedPersisted)
        let configURL = store.fundsDirectory.appending(path: "\(fund.id).json", directoryHint: .notDirectory)
        let persisted = try JSONDecoder().decode(FundConfig.self, from: Data(contentsOf: configURL))
        XCTAssertEqual(persisted, expectedPersisted)

        // readFundConfig deliberately lifts platform/ticker out of the disk config
        // into FundData; every other field must still equal the committed config.
        let maybeReloaded = await store.readFundById(fund.id)
        let reloaded = try XCTUnwrap(maybeReloaded)
        XCTAssertEqual(reloaded.id, fund.id)
        XCTAssertEqual(reloaded.platform, fund.platform)
        XCTAssertEqual(reloaded.ticker, fund.ticker)
        XCTAssertEqual(reloaded.entries, fund.entries)
        expectedPersisted.platform = nil
        expectedPersisted.ticker = nil
        XCTAssertEqual(reloaded.config, expectedPersisted)
    }

    func testUpdateFundStatusReturnsMismatchAndMissingWithoutOverwriting() async throws {
        let store = makeIsolatedFundStore()
        let missingResult = try await store.updateFundStatus(
            fundId: "storage-test-missing-status-\(UUID().uuidString)",
            expected: .closed,
            to: .active
        )
        XCTAssertEqual(missingResult, .missing)

        let uniqueId = "storage-test-status-mismatch-\(UUID().uuidString.prefix(8).lowercased())"
        let config = FundConfig(fund_type: .stock, status: .active, target_apy: 0.18)
        let fund = FundData(platform: uniqueId, ticker: "test", config: config, entries: [])
        try await store.writeFund(fund)
        let fundId = fund.id
        addTeardownBlock {
            try? await store.deleteFund(id: fundId)
        }

        let mismatch = try await store.updateFundStatus(fundId: fund.id, expected: .closed, to: .active)
        guard case .statusMismatch(let current) = mismatch else {
            XCTFail("Expected .statusMismatch, got \(mismatch)")
            return
        }
        XCTAssertEqual(current.status, .active)
        XCTAssertEqual(current.target_apy, 0.18)
    }

    // MARK: - DataStats

    func testDataStatsFormattedSize() {
        let small = FundStore.DataStats(fundCount: 1, totalBytes: 500)
        XCTAssertEqual(small.formattedSize, "500 B")

        let medium = FundStore.DataStats(fundCount: 5, totalBytes: 15360)
        XCTAssertEqual(medium.formattedSize, "15.0 KB")

        let large = FundStore.DataStats(fundCount: 20, totalBytes: 2_621_440)
        XCTAssertEqual(large.formattedSize, "2.5 MB")
    }

    func testOffActorDataStatsAndTestFundCountMatchDiskAndAllowConcurrentActorCalls() async throws {
        let store = makeIsolatedFundStore()
        let fundCount = 12
        var funds: [FundData] = []
        funds.reserveCapacity(fundCount)
        for index in 0..<fundCount {
            let platform = index < 3 ? "coinbasetest" : "broker"
            var config = FundConfig(fund_type: .stock, status: .active, target_apy: 0.10, interval_days: 7)
            config.fund_id = "\(platform)-f\(index)"
            let entries = [FundEntry(date: "2025-01-01", value: Double(1000 + index), action: .BUY, amount: 500)]
            funds.append(FundData(platform: platform, ticker: "f\(index)", config: config, entries: entries))
        }
        try await store.writeFunds(funds)

        let dir = store.fundsDirectory
        let files = try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.fileSizeKey])
        XCTAssertEqual(files.count, fundCount * 2, "each fund should produce one .json and one .tsv file")
        let expectedBytes = files.compactMap { try? $0.resourceValues(forKeys: [.fileSizeKey]).fileSize }.reduce(0, +)

        async let statsTask = store.dataStats()
        async let testCountTask = store.testFundCount()
        async let actorReadTask = store.readFundById(funds[0].id)

        let stats = await statsTask
        let testCount = await testCountTask
        let readFund = await actorReadTask

        XCTAssertEqual(stats.fundCount, fundCount)
        XCTAssertEqual(stats.totalBytes, expectedBytes)
        XCTAssertGreaterThan(stats.totalBytes, 0)
        XCTAssertEqual(testCount, 3)
        XCTAssertEqual(readFund?.id, funds[0].id)
    }

    func testFailedBatchRenameRestoresAlreadyMovedFunds() async throws {
        let store = makeIsolatedFundStore()
        var config = FundConfig(fund_type: .stock, status: .active, target_apy: 0.10, interval_days: 7)
        let entries = [FundEntry(date: "2025-01-01", value: 100, action: .BUY, amount: 100)]
        config.fund_id = "old-aaa"
        let first = FundData(platform: "old", ticker: "aaa", config: config, entries: entries)
        config.fund_id = "old-bbb"
        let second = FundData(platform: "old", ticker: "bbb", config: config, entries: entries)
        try await store.writeFunds([first, second])

        var movedFirst = first
        movedFirst.platform = "new"
        movedFirst.config.fund_id = "new-aaa"
        // An empty history is refused, which fails the batch after the first pair moved.
        var failingSecond = second
        failingSecond.platform = "new"
        failingSecond.entries = []

        // Call through the protocol, as `FundDataStore` does; a concrete call resolves
        // to the protocol's default implementation instead of the actor's batch.
        let batch: any FundStoreProtocol = store
        do {
            try await batch.renameFunds([(first.id, movedFirst), (second.id, failingSecond)])
            XCTFail("the batch must fail")
        } catch {}

        let restored = await store.readFundById(first.id)
        XCTAssertEqual(restored?.platform, "old")
        XCTAssertEqual(restored?.entries.count, 1)
        let destination = await store.readFundById("new-aaa")
        XCTAssertNil(destination, "the renamed copy must be removed")
        let untouched = await store.readFundById(second.id)
        XCTAssertEqual(untouched?.platform, "old")
        XCTAssertEqual(untouched?.entries.count, 1)
    }

    // MARK: - In-Memory Validation & Fast-Path Pair Commits

    func testWriteFundWriteFundsAndRenameFundsSkipStageFilesAndReparsing() async throws {
        let fundsDir = tempDir.appending(path: "fast-path-funds", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: fundsDir, withIntermediateDirectories: true)
        let observation = StagePathObservation()
        let store = FundStore(fundsDirectory: fundsDir, fileManager: StageObservingFileManager(observation: observation))

        let config = FundConfig(fund_type: .stock, status: .active, target_apy: 0.12, interval_days: 7)
        let entries = [FundEntry(date: "2025-01-01", value: 1000, action: .BUY, amount: 1000)]

        // 1. Single writeFund
        let single = FundData(platform: "broker", ticker: "solo", config: config, entries: entries)
        try await store.writeFund(single)
        var stats = await store.pairCommitStats
        XCTAssertEqual(stats.livePairCommits, 1)
        XCTAssertEqual(stats.liveFileWrites, 2)
        XCTAssertEqual(stats.configJSONDecodes, 0)
        XCTAssertEqual(stats.tsvFullParses, 0)
        XCTAssertTrue(observation.stagePathsTouched.isEmpty, "writeFund must never touch .stage paths")

        // 2. Batch writeFunds
        await store.resetPairCommitStats()
        let batch = (0..<3).map { idx in
            FundData(platform: "alpha", ticker: "t\(idx)", config: config, entries: entries)
        }
        try await store.writeFunds(batch)
        stats = await store.pairCommitStats
        XCTAssertEqual(stats.livePairCommits, 3)
        XCTAssertEqual(stats.liveFileWrites, 6)
        XCTAssertEqual(stats.configJSONDecodes, 0)
        XCTAssertEqual(stats.tsvFullParses, 0)
        XCTAssertTrue(observation.stagePathsTouched.isEmpty, "writeFunds must never touch .stage paths")

        // 3. Batch renameFunds
        await store.resetPairCommitStats()
        let edits = batch.map { fund -> (oldId: String, newFund: FundData) in
            var renamed = fund
            renamed.platform = "beta"
            renamed.config.fund_id = "beta-\(fund.ticker)"
            return (fund.id, renamed)
        }
        try await store.renameFunds(edits)
        stats = await store.pairCommitStats
        XCTAssertEqual(stats.livePairCommits, 3)
        XCTAssertEqual(stats.liveFileWrites, 6)
        XCTAssertEqual(stats.configJSONDecodes, 0)
        XCTAssertEqual(stats.tsvFullParses, 0)
        XCTAssertTrue(observation.stagePathsTouched.isEmpty, "renameFunds must never touch .stage paths")

        let filesOnDisk = try FileManager.default.contentsOfDirectory(atPath: fundsDir.path(percentEncoded: false))
        XCTAssertTrue(filesOnDisk.filter { $0.hasSuffix(".stage") }.isEmpty)
        XCTAssertEqual(filesOnDisk.count, 8) // 1 solo + 3 renamed pairs
    }

    func testWriteFundRejectsMalformedDatesAndNonFiniteValuesBeforeTouchingLiveFiles() async throws {
        let fundsDir = tempDir.appending(path: "write-validation-funds", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: fundsDir, withIntermediateDirectories: true)
        let store = FundStore(fundsDirectory: fundsDir)

        let valid = FundData(
            platform: "broker",
            ticker: "safe",
            config: FundConfig(fund_type: .stock, status: .active, target_apy: 0.10),
            entries: [FundEntry(date: "2025-01-01", value: 100)]
        )
        try await store.writeFund(valid)
        let configURL = fundsDir.appending(path: "\(valid.id).json", directoryHint: .notDirectory)
        let tsvURL = fundsDir.appending(path: "\(valid.id).tsv", directoryHint: .notDirectory)
        let originalConfigBytes = try Data(contentsOf: configURL)
        let originalTSVBytes = try Data(contentsOf: tsvURL)

        let badEntries: [(String, FundEntry)] = [
            ("empty date", FundEntry(date: "", value: 200)),
            ("whitespace date", FundEntry(date: "   ", value: 200)),
            ("tab in date", FundEntry(date: "2025-01-02\tbad", value: 200)),
            ("newline in date", FundEntry(date: "2025-01-02\nbad", value: 200)),
            ("crlf in date", FundEntry(date: "2025-01-02\r\nbad", value: 200)),
            ("nan value", FundEntry(date: "2025-01-02", value: .nan)),
            ("pos inf value", FundEntry(date: "2025-01-02", value: .infinity)),
            ("neg inf value", FundEntry(date: "2025-01-02", value: -.infinity)),
            ("overflow value", FundEntry(date: "2025-01-02", value: .greatestFiniteMagnitude)),
        ]

        await store.resetPairCommitStats()
        for (label, badEntry) in badEntries {
            var badFund = valid
            badFund.config.target_apy = 0.99
            badFund.entries = [badEntry]
            do {
                try await store.writeFund(badFund)
                XCTFail("Expected writeFund to reject \(label)")
            } catch let error as NSError {
                XCTAssertEqual(error.domain, "FundStore", label)
                XCTAssertEqual(error.code, 7, label)
            }
        }

        let stats = await store.pairCommitStats
        XCTAssertEqual(stats.livePairCommits, 0)
        XCTAssertEqual(stats.liveFileWrites, 0)
        XCTAssertEqual(try Data(contentsOf: configURL), originalConfigBytes)
        XCTAssertEqual(try Data(contentsOf: tsvURL), originalTSVBytes)
    }

    func testImportFromDirectoryDecodesConfigOnceAndSkipsCorruptTSVWithoutTouchingLiveFiles() async throws {
        let fundsDir = tempDir.appending(path: "import-target-funds", directoryHint: .isDirectory)
        let sourceDir = tempDir.appending(path: "import-source-funds", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: fundsDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: sourceDir, withIntermediateDirectories: true)

        let observation = StagePathObservation()
        let store = FundStore(fundsDirectory: fundsDir, fileManager: StageObservingFileManager(observation: observation))

        let existing = FundData(
            platform: "broker",
            ticker: "existing",
            config: FundConfig(fund_type: .stock, status: .active, target_apy: 0.10),
            entries: [FundEntry(date: "2025-01-01", value: 100)]
        )
        try await store.writeFund(existing)
        let existingConfigURL = fundsDir.appending(path: "\(existing.id).json", directoryHint: .notDirectory)
        let existingTSVURL = fundsDir.appending(path: "\(existing.id).tsv", directoryHint: .notDirectory)
        let originalConfigBytes = try Data(contentsOf: existingConfigURL)
        let originalTSVBytes = try Data(contentsOf: existingTSVURL)

        func writePair(id: String, ticker: String, tsvData: Data) throws {
            let cfg = FundConfig(
                fund_id: id,
                platform: "broker",
                ticker: ticker,
                fund_type: .stock,
                status: .active,
                target_apy: 0.25
            )
            try JSONEncoder.pretty.encode(cfg)
                .write(to: sourceDir.appending(path: "\(id).json", directoryHint: .notDirectory))
            try tsvData.write(to: sourceDir.appending(path: "\(id).tsv", directoryHint: .notDirectory))
        }

        let validTSV = Data(buildTSV([FundEntry(date: "2025-02-01", value: 250)]).utf8)
        try writePair(id: "broker-good1", ticker: "good1", tsvData: validTSV)
        try writePair(id: "broker-good2", ticker: "good2", tsvData: validTSV)
        try writePair(id: existing.id, ticker: existing.ticker, tsvData: Data("date\tvalue\n2025-02-01\tnot-a-number\n".utf8))
        try writePair(id: "broker-badutf8", ticker: "badutf8", tsvData: Data([0xFF, 0xFE, 0x80]))
        try writePair(id: "broker-badheader", ticker: "badheader", tsvData: Data("foo\tbar\n1\t2\n".utf8))

        await store.resetPairCommitStats()
        let imported = try await store.importFromDirectory(sourceDir)
        let stats = await store.pairCommitStats

        XCTAssertEqual(imported, 2)
        XCTAssertEqual(stats.livePairCommits, 2)
        XCTAssertEqual(stats.liveFileWrites, 4)
        XCTAssertEqual(stats.configJSONDecodes, 5, "importFromDirectory must decode FundConfig once per fund")
        XCTAssertEqual(stats.tsvFullParses, 5)
        XCTAssertTrue(observation.stagePathsTouched.isEmpty, "importFromDirectory must not touch .stage paths")
        XCTAssertEqual(try Data(contentsOf: existingConfigURL), originalConfigBytes)
        XCTAssertEqual(try Data(contentsOf: existingTSVURL), originalTSVBytes)

        let filesOnDisk = try FileManager.default.contentsOfDirectory(atPath: fundsDir.path(percentEncoded: false))
        XCTAssertTrue(filesOnDisk.filter { $0.hasSuffix(".stage") }.isEmpty)
    }

    func testSecondWriteFailureRollsBackLiveConfigForWriteFundsRenameAndImport() async throws {
        let baseConfig = FundConfig(fund_type: .stock, status: .active, target_apy: 0.10)
        let updatedConfig = FundConfig(fund_type: .stock, status: .active, target_apy: 0.30)
        let baseEntries = [FundEntry(date: "2025-01-01", value: 100)]
        let updatedEntries = [FundEntry(date: "2025-01-02", value: 200)]

        // 1. writeFund rollback
        do {
            let dir = tempDir.appending(path: "rb-writeFund", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let seed = FundStore(fundsDirectory: dir)
            let fund = FundData(platform: "broker", ticker: "one", config: baseConfig, entries: baseEntries)
            try await seed.writeFund(fund)
            let configURL = dir.appending(path: "\(fund.id).json", directoryHint: .notDirectory)
            let tsvURL = dir.appending(path: "\(fund.id).tsv", directoryHint: .notDirectory)
            let originalConfig = try Data(contentsOf: configURL)
            try FileManager.default.removeItem(at: tsvURL)
            try FileManager.default.createDirectory(at: tsvURL, withIntermediateDirectories: true)

            let observation = StagePathObservation()
            let store = FundStore(
                fundsDirectory: dir,
                fileManager: StageObservingFileManager(observation: observation, blockedSuffix: "\(fund.id).tsv")
            )
            let updated = FundData(platform: "broker", ticker: "one", config: updatedConfig, entries: updatedEntries)
            do {
                try await store.writeFund(updated)
                XCTFail("Expected writeFund to fail when TSV target is blocked")
            } catch {}
            XCTAssertEqual(try Data(contentsOf: configURL), originalConfig)
            XCTAssertTrue(observation.stagePathsTouched.isEmpty)
        }

        // 2. writeFunds rollback (removes newly created config when TSV write fails)
        do {
            let dir = tempDir.appending(path: "rb-writeFunds", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let fund = FundData(platform: "broker", ticker: "newone", config: updatedConfig, entries: updatedEntries)
            let configURL = dir.appending(path: "\(fund.id).json", directoryHint: .notDirectory)
            let tsvURL = dir.appending(path: "\(fund.id).tsv", directoryHint: .notDirectory)
            try FileManager.default.createDirectory(at: tsvURL, withIntermediateDirectories: true)

            let observation = StagePathObservation()
            let store = FundStore(
                fundsDirectory: dir,
                fileManager: StageObservingFileManager(observation: observation, blockedSuffix: "\(fund.id).tsv")
            )
            do {
                try await store.writeFunds([fund])
                XCTFail("Expected writeFunds to fail when TSV target is blocked")
            } catch {}
            XCTAssertFalse(FileManager.default.fileExists(atPath: configURL.path(percentEncoded: false)))
            XCTAssertTrue(observation.stagePathsTouched.isEmpty)
        }

        // 3. renameFunds rollback
        do {
            let dir = tempDir.appending(path: "rb-renameFunds", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let seed = FundStore(fundsDirectory: dir)
            let first = FundData(platform: "old", ticker: "aaa", config: baseConfig, entries: baseEntries)
            let second = FundData(platform: "old", ticker: "bbb", config: baseConfig, entries: baseEntries)
            try await seed.writeFunds([first, second])

            let blockedTSV = dir.appending(path: "new-bbb.tsv", directoryHint: .notDirectory)
            try FileManager.default.createDirectory(at: blockedTSV, withIntermediateDirectories: true)

            var movedFirst = first
            movedFirst.platform = "new"
            movedFirst.config.fund_id = "new-aaa"
            var movedSecond = second
            movedSecond.platform = "new"
            movedSecond.config.fund_id = "new-bbb"

            let observation = StagePathObservation()
            let store = FundStore(
                fundsDirectory: dir,
                fileManager: StageObservingFileManager(observation: observation, blockedSuffix: "new-bbb.tsv")
            )
            do {
                try await store.renameFunds([(first.id, movedFirst), (second.id, movedSecond)])
                XCTFail("Expected renameFunds to fail when second TSV target is blocked")
            } catch {}
            let restoredFirst = await seed.readFundById(first.id)
            XCTAssertEqual(restoredFirst?.platform, "old")
            XCTAssertFalse(FileManager.default.fileExists(
                atPath: dir.appending(path: "new-bbb.json", directoryHint: .notDirectory).path(percentEncoded: false)
            ))
            XCTAssertTrue(observation.stagePathsTouched.isEmpty)
        }

        // 4. importFromDirectory rollback
        do {
            let dir = tempDir.appending(path: "rb-importDir-target", directoryHint: .isDirectory)
            let sourceDir = tempDir.appending(path: "rb-importDir-source", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: sourceDir, withIntermediateDirectories: true)

            let seed = FundStore(fundsDirectory: dir)
            let existing = FundData(platform: "broker", ticker: "imp", config: baseConfig, entries: baseEntries)
            try await seed.writeFund(existing)
            let configURL = dir.appending(path: "\(existing.id).json", directoryHint: .notDirectory)
            let tsvURL = dir.appending(path: "\(existing.id).tsv", directoryHint: .notDirectory)
            let originalConfig = try Data(contentsOf: configURL)
            try FileManager.default.removeItem(at: tsvURL)
            try FileManager.default.createDirectory(at: tsvURL, withIntermediateDirectories: true)

            var srcCfg = updatedConfig
            srcCfg.fund_id = existing.id
            srcCfg.platform = existing.platform
            srcCfg.ticker = existing.ticker
            try JSONEncoder.pretty.encode(srcCfg)
                .write(to: sourceDir.appending(path: "\(existing.id).json", directoryHint: .notDirectory))
            try Data(buildTSV(updatedEntries).utf8)
                .write(to: sourceDir.appending(path: "\(existing.id).tsv", directoryHint: .notDirectory))

            let observation = StagePathObservation()
            let store = FundStore(
                fundsDirectory: dir,
                fileManager: StageObservingFileManager(observation: observation, blockedSuffix: "\(existing.id).tsv")
            )
            do {
                _ = try await store.importFromDirectory(sourceDir)
                XCTFail("Expected importFromDirectory to fail when TSV target is blocked")
            } catch {}
            XCTAssertEqual(try Data(contentsOf: configURL), originalConfig)
            XCTAssertTrue(observation.stagePathsTouched.isEmpty)
        }
    }

    func testBatchWriteRenameAndDirectoryImportBenchmarkRegression() async throws {
        let fundCount = 25
        let entriesPerFund = 20
        let config = FundConfig(fund_type: .stock, status: .active, target_apy: 0.12, interval_days: 7)

        let funds: [FundData] = (0..<fundCount).map { fundIdx in
            let entries = (0..<entriesPerFund).map { entryIdx in
                let date = String(format: "2025-01-%02d", entryIdx + 1)
                return FundEntry(
                    date: date,
                    value: Double((fundIdx + 1) * 100 + entryIdx * 10),
                    action: entryIdx == 0 ? .BUY : .HOLD,
                    amount: entryIdx == 0 ? Double((fundIdx + 1) * 100) : nil
                )
            }
            return FundData(platform: "bench", ticker: "f\(fundIdx)", config: config, entries: entries)
        }

        let fundsDir = tempDir.appending(path: "bench-funds", directoryHint: .isDirectory)
        let importDir = tempDir.appending(path: "bench-import", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: fundsDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: importDir, withIntermediateDirectories: true)

        let observation = StagePathObservation()
        let store = FundStore(fundsDirectory: fundsDir, fileManager: StageObservingFileManager(observation: observation))
        let clock = ContinuousClock()

        // 1. Batch fund creation
        await store.resetPairCommitStats()
        let writeStart = clock.now
        try await store.writeFunds(funds)
        let writeElapsed = writeStart.duration(to: clock.now)
        let writeStats = await store.pairCommitStats
        XCTAssertEqual(writeStats.livePairCommits, fundCount)
        XCTAssertEqual(writeStats.liveFileWrites, fundCount * 2)
        XCTAssertEqual(writeStats.configJSONDecodes, 0)
        XCTAssertEqual(writeStats.tsvFullParses, 0)
        XCTAssertLessThan(writeElapsed, .seconds(10))

        // 2. Batch platform rename
        let renameEdits = funds.map { fund -> (oldId: String, newFund: FundData) in
            var renamed = fund
            renamed.platform = "bench2"
            renamed.config.fund_id = "bench2-\(fund.ticker)"
            return (fund.id, renamed)
        }
        await store.resetPairCommitStats()
        let renameStart = clock.now
        try await store.renameFunds(renameEdits)
        let renameElapsed = renameStart.duration(to: clock.now)
        let renameStats = await store.pairCommitStats
        XCTAssertEqual(renameStats.livePairCommits, fundCount)
        XCTAssertEqual(renameStats.liveFileWrites, fundCount * 2)
        XCTAssertEqual(renameStats.configJSONDecodes, 0)
        XCTAssertEqual(renameStats.tsvFullParses, 0)
        XCTAssertLessThan(renameElapsed, .seconds(10))

        // 3. Directory import
        let importStore = FundStore(
            fundsDirectory: importDir, fileManager: StageObservingFileManager(observation: observation)
        )
        await importStore.resetPairCommitStats()
        let importStart = clock.now
        let imported = try await importStore.importFromDirectory(fundsDir)
        let importElapsed = importStart.duration(to: clock.now)
        let importStats = await importStore.pairCommitStats
        XCTAssertEqual(imported, fundCount)
        XCTAssertEqual(importStats.livePairCommits, fundCount)
        XCTAssertEqual(importStats.liveFileWrites, fundCount * 2)
        XCTAssertEqual(importStats.configJSONDecodes, fundCount)
        XCTAssertEqual(importStats.tsvFullParses, fundCount)
        XCTAssertLessThan(importElapsed, .seconds(10))

        XCTAssertTrue(observation.stagePathsTouched.isEmpty)
        let diskFiles = try FileManager.default.contentsOfDirectory(atPath: importDir.path(percentEncoded: false))
        XCTAssertEqual(diskFiles.count, fundCount * 2)
        XCTAssertTrue(diskFiles.filter { $0.hasSuffix(".stage") }.isEmpty)
    }

    func testPrepareDirectoryImportStagesWithoutMutatingLiveFilesAndReportsSkippedItems() async throws {
        let liveDir = tempDir.appending(path: "dir-preflight-live", directoryHint: .isDirectory)
        let sourceDir = tempDir.appending(path: "dir-preflight-source", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: liveDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: sourceDir, withIntermediateDirectories: true)

        let store = FundStore(fundsDirectory: liveDir)
        let existing = FundData(
            platform: "broker",
            ticker: "existing",
            config: FundConfig(fund_type: .stock, status: .active, target_apy: 0.10),
            entries: [FundEntry(date: "2025-01-01", value: 100)]
        )
        try await store.writeFund(existing)

        // Write a valid update for existing, a valid new fund, an invalid TSV pair, and an orphan JSON.
        let updatedCfg = FundConfig(
            fund_id: existing.id,
            platform: existing.platform,
            ticker: existing.ticker,
            fund_type: .stock,
            status: .active,
            target_apy: 0.25
        )
        try JSONEncoder.pretty.encode(updatedCfg)
            .write(to: sourceDir.appending(path: "\(existing.id).json", directoryHint: .notDirectory))
        try Data(buildTSV([FundEntry(date: "2025-02-01", value: 500)]).utf8)
            .write(to: sourceDir.appending(path: "\(existing.id).tsv", directoryHint: .notDirectory))

        let newCfg = FundConfig(
            fund_id: "broker-new",
            platform: "broker",
            ticker: "new",
            fund_type: .stock,
            status: .active,
            target_apy: 0.15
        )
        try JSONEncoder.pretty.encode(newCfg)
            .write(to: sourceDir.appending(path: "broker-new.json", directoryHint: .notDirectory))
        try Data(buildTSV([FundEntry(date: "2025-02-01", value: 250)]).utf8)
            .write(to: sourceDir.appending(path: "broker-new.tsv", directoryHint: .notDirectory))

        let badCfg = FundConfig(
            fund_id: "broker-bad",
            platform: "broker",
            ticker: "bad",
            fund_type: .stock,
            status: .active
        )
        try JSONEncoder.pretty.encode(badCfg)
            .write(to: sourceDir.appending(path: "broker-bad.json", directoryHint: .notDirectory))
        try Data("date\tvalue\n2025-02-01\tnot-a-number\n".utf8)
            .write(to: sourceDir.appending(path: "broker-bad.tsv", directoryHint: .notDirectory))

        let orphanCfg = FundConfig(
            fund_id: "broker-orphan",
            platform: "broker",
            ticker: "orphan",
            fund_type: .stock,
            status: .active
        )
        try JSONEncoder.pretty.encode(orphanCfg)
            .write(to: sourceDir.appending(path: "broker-orphan.json", directoryHint: .notDirectory))

        // Preflight scan must not modify live files.
        let prepared = try await store.prepareDirectoryImport(from: sourceDir)
        XCTAssertEqual(prepared.sourceKind, .folder)
        XCTAssertEqual(prepared.fundCount, 2)
        XCTAssertEqual(prepared.skippedCount, 2)
        XCTAssertEqual(Set(prepared.skippedItems.map(\.id)), ["broker-bad", "broker-orphan"])

        let liveBeforeConfirm = await store.readFundById(existing.id)
        XCTAssertEqual(liveBeforeConfirm?.entries.first?.value, 100, "Preflight scan must not overwrite live funds")
        let newBeforeConfirm = await store.readFundById("broker-new")
        XCTAssertNil(newBeforeConfirm)

        // Merge commit writes valid pairs and preserves skipped items in result.
        let mergeResult = try await store.importPreparedBackupWithResult(prepared)
        XCTAssertEqual(mergeResult.importedCount, 2)
        XCTAssertTrue(mergeResult.hasPartialFailures)
        XCTAssertEqual(Set(mergeResult.skippedFundIDs), ["broker-bad", "broker-orphan"])

        let liveAfterMerge = await store.readFundById(existing.id)
        XCTAssertEqual(liveAfterMerge?.entries.first?.value, 500)
        let newAfterMerge = await store.readFundById("broker-new")
        XCTAssertEqual(newAfterMerge?.entries.first?.value, 250)

        // Replace All commit removes funds not in the prepared folder and still reports skipped items.
        try await store.writeFund(FundData(
            platform: "broker",
            ticker: "obsolete",
            config: FundConfig(fund_type: .stock, status: .active),
            entries: [FundEntry(date: "2025-01-01", value: 999)]
        ))
        let replaceResult = try await store.replaceAllFundsWithResult(from: prepared)
        XCTAssertEqual(replaceResult.importedCount, 2)
        XCTAssertEqual(Set(replaceResult.skippedFundIDs), ["broker-bad", "broker-orphan"])
        let obsoleteAfterReplace = await store.readFundById("broker-obsolete")
        XCTAssertNil(obsoleteAfterReplace)

        // Direct folder URL helper preserves real skip details on concrete FundStore and protocol dispatch.
        let directFolderResult = try await store.importFromDirectoryWithResult(sourceDir)
        XCTAssertEqual(directFolderResult.importedCount, 2)
        XCTAssertTrue(directFolderResult.hasPartialFailures)
        XCTAssertEqual(directFolderResult.skippedFunds, prepared.skippedItems)

        let protocolStore: any FundStoreProtocol = store
        let protocolFolderResult = try await protocolStore.importFromDirectoryWithResult(sourceDir)
        XCTAssertEqual(protocolFolderResult.importedCount, 2)
        XCTAssertTrue(protocolFolderResult.hasPartialFailures)
        XCTAssertEqual(protocolFolderResult.skippedFunds, prepared.skippedItems)
    }

    func testImportPreparedBackupWithResultReportsPartialWriteFailures() async throws {
        let dir = tempDir.appending(path: "partial-write-target", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        // Block writing the second fund's TSV by creating a directory at that path.
        let blockedTSV = dir.appending(path: "broker-second.tsv", directoryHint: .notDirectory)
        try FileManager.default.createDirectory(at: blockedTSV, withIntermediateDirectories: true)

        let cfg1 = try JSONEncoder.pretty.encode(
            FundConfig(fund_id: "broker-first", platform: "broker", ticker: "first", fund_type: .stock, status: .active)
        )
        let cfg2 = try JSONEncoder.pretty.encode(
            FundConfig(fund_id: "broker-second", platform: "broker", ticker: "second", fund_type: .stock, status: .active)
        )
        let tsv = Data(buildTSV([FundEntry(date: "2025-01-01", value: 100)]).utf8)
        let prepared = PreparedBackupImport(
            sourceURL: tempDir.appending(path: "backup.json", directoryHint: .notDirectory),
            sourceKind: .backupJSON,
            funds: [
                StagedBackupFund(id: "broker-first", configData: cfg1, tsvData: tsv),
                StagedBackupFund(id: "broker-second", configData: cfg2, tsvData: tsv),
            ]
        )

        let store = FundStore(fundsDirectory: dir)
        let result = try await store.importPreparedBackupWithResult(prepared)
        XCTAssertEqual(result.importedCount, 1)
        XCTAssertTrue(result.hasPartialFailures)
        XCTAssertEqual(result.skippedFundIDs, ["broker-second"])
        let firstSkipped = try XCTUnwrap(result.skippedFunds.first)
        XCTAssertFalse(firstSkipped.reason.isEmpty)
    }

    func testExistingFundIDsPropagatesEnumerationErrorInsteadOfReturningZero() async throws {
        // Non-existent directory (fresh install) returns empty set without throwing.
        let missingDir = tempDir.appending(path: "missing-funds-dir-\(UUID().uuidString)", directoryHint: .isDirectory)
        let freshStore = FundStore(fundsDirectory: missingDir)
        let emptyIDs = try await freshStore.existingFundIDs()
        XCTAssertTrue(emptyIDs.isEmpty)

        // Unreadable/non-directory path throws instead of returning an authoritative empty set.
        let regularFile = tempDir.appending(path: "not-a-directory-\(UUID().uuidString)", directoryHint: .notDirectory)
        try Data("blocked".utf8).write(to: regularFile)
        let brokenStore = FundStore(fundsDirectory: regularFile)
        do {
            _ = try await brokenStore.existingFundIDs()
            XCTFail("Expected existingFundIDs() to propagate directory enumeration failure")
        } catch {
            // Expected: enumeration error surfaced rather than mapped to zero.
        }
    }

    func testPrepareDirectoryImportRejectsMissingOrBlankPlatformTickerAndPreservesLiveCounterpart() async throws {
        let liveDir = tempDir.appending(path: "dir-missing-meta-live", directoryHint: .isDirectory)
        let sourceDir = tempDir.appending(path: "dir-missing-meta-source", directoryHint: .isDirectory)
        let invalidOnlyDir = tempDir.appending(path: "dir-missing-meta-only", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: liveDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: sourceDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: invalidOnlyDir, withIntermediateDirectories: true)

        let store = FundStore(fundsDirectory: liveDir)
        let existing = FundData(
            platform: "broker",
            ticker: "existing",
            config: FundConfig(fund_type: .stock, status: .active, target_apy: 0.10),
            entries: [FundEntry(date: "2025-01-01", value: 100)]
        )
        try await store.writeFund(existing)

        let validTSV = Data(buildTSV([FundEntry(date: "2025-02-01", value: 999)]).utf8)
        let validNewTSV = Data(buildTSV([FundEntry(date: "2025-02-01", value: 300)]).utf8)

        // Counterpart for existing live fund with valid TSV but missing __platform and __ticker.
        let missingBothCfg = FundConfig(fund_id: existing.id, fund_type: .stock, status: .active, target_apy: 0.25)
        for dir in [sourceDir, invalidOnlyDir] {
            try JSONEncoder.pretty.encode(missingBothCfg)
                .write(to: dir.appending(path: "\(existing.id).json", directoryHint: .notDirectory))
            try validTSV
                .write(to: dir.appending(path: "\(existing.id).tsv", directoryHint: .notDirectory))
        }

        // Additional blank-platform and blank-ticker pairs with valid TSV.
        let blankPlatformCfg = FundConfig(
            fund_id: "broker-blankplatform",
            platform: "   ",
            ticker: "bp",
            fund_type: .stock,
            status: .active
        )
        try JSONEncoder.pretty.encode(blankPlatformCfg)
            .write(to: sourceDir.appending(path: "broker-blankplatform.json", directoryHint: .notDirectory))
        try validTSV
            .write(to: sourceDir.appending(path: "broker-blankplatform.tsv", directoryHint: .notDirectory))

        let blankTickerCfg = FundConfig(
            fund_id: "broker-blankticker",
            platform: "broker",
            ticker: "",
            fund_type: .stock,
            status: .active
        )
        try JSONEncoder.pretty.encode(blankTickerCfg)
            .write(to: sourceDir.appending(path: "broker-blankticker.json", directoryHint: .notDirectory))
        try validTSV
            .write(to: sourceDir.appending(path: "broker-blankticker.tsv", directoryHint: .notDirectory))

        // One valid fund pair with complete metadata.
        let validNewCfg = FundConfig(
            fund_id: "broker-valid",
            platform: "broker",
            ticker: "valid",
            fund_type: .stock,
            status: .active,
            target_apy: 0.12
        )
        try JSONEncoder.pretty.encode(validNewCfg)
            .write(to: sourceDir.appending(path: "broker-valid.json", directoryHint: .notDirectory))
        try validNewTSV
            .write(to: sourceDir.appending(path: "broker-valid.tsv", directoryHint: .notDirectory))

        // Preflight must reject missing/blank metadata without deriving from filename,
        // while preserving parse-once staging.
        await store.resetPairCommitStats()
        let prepared = try await store.prepareDirectoryImport(from: sourceDir)
        let preflightStats = await store.pairCommitStats
        XCTAssertEqual(prepared.sourceKind, .folder)
        XCTAssertEqual(prepared.fundCount, 1)
        XCTAssertEqual(prepared.funds.map(\.id), ["broker-valid"])
        XCTAssertEqual(prepared.skippedCount, 3)
        XCTAssertEqual(
            Set(prepared.skippedItems.map(\.id)),
            [existing.id, "broker-blankplatform", "broker-blankticker"]
        )
        XCTAssertEqual(preflightStats.configJSONDecodes, 4, "Each pair config should be decoded once")
        XCTAssertEqual(preflightStats.tsvFullParses, 1, "Invalid metadata pairs should fail before TSV parsing")

        let reasonsByID = Dictionary(uniqueKeysWithValues: prepared.skippedItems.map { ($0.id, $0.reason) })
        XCTAssertTrue(reasonsByID[existing.id]?.contains("platform and ticker") == true)
        XCTAssertTrue(reasonsByID["broker-blankplatform"]?.contains("platform") == true)
        XCTAssertTrue(reasonsByID["broker-blankticker"]?.contains("ticker") == true)

        // Merge safety: valid fund is imported, skipped funds are reported, and the live counterpart stays intact.
        let mergeResult = try await store.importPreparedBackupWithResult(prepared)
        XCTAssertEqual(mergeResult.importedCount, 1)
        XCTAssertTrue(mergeResult.hasPartialFailures)
        XCTAssertEqual(
            Set(mergeResult.skippedFundIDs),
            [existing.id, "broker-blankplatform", "broker-blankticker"]
        )
        let liveAfterMerge = await store.readFundById(existing.id)
        XCTAssertEqual(liveAfterMerge?.entries.first?.value, 100, "Missing-metadata counterpart must not overwrite live fund")
        let validAfterMerge = await store.readFundById("broker-valid")
        XCTAssertEqual(validAfterMerge?.entries.first?.value, 300)
        let blankPlatformAfterMerge = await store.readFundById("broker-blankplatform")
        XCTAssertNil(blankPlatformAfterMerge)
        let blankTickerAfterMerge = await store.readFundById("broker-blankticker")
        XCTAssertNil(blankTickerAfterMerge)

        // Export remains valid after Merge.
        let mergedExportURL = try await store.exportToBackupJSON()
        defer { try? FileManager.default.removeItem(at: mergedExportURL) }
        let mergedExportPrepared = try await store.prepareBackupImport(from: mergedExportURL)
        XCTAssertEqual(mergedExportPrepared.fundCount, 2)

        // Replace All safety (invalid-only folder): must fail closed and preserve live funds.
        let invalidOnlyPrepared = try await store.prepareDirectoryImport(from: invalidOnlyDir)
        XCTAssertEqual(invalidOnlyPrepared.fundCount, 0)
        XCTAssertEqual(invalidOnlyPrepared.skippedItems.map(\.id), [existing.id])
        do {
            _ = try await store.replaceAllFundsWithResult(from: invalidOnlyPrepared)
            XCTFail("Expected Replace All to fail when folder contains only missing-metadata pairs")
        } catch let error as NSError {
            XCTAssertEqual(error.code, 7)
        }
        let liveAfterRejectedReplace = await store.readFundById(existing.id)
        XCTAssertEqual(liveAfterRejectedReplace?.entries.first?.value, 100)

        // Replace All safety (mixed folder): writes only the valid staged pair, never an unreadable counterpart,
        // and leaves the portfolio exportable.
        let replaceResult = try await store.replaceAllFundsWithResult(from: prepared)
        XCTAssertEqual(replaceResult.importedCount, 1)
        XCTAssertEqual(
            Set(replaceResult.skippedFundIDs),
            [existing.id, "broker-blankplatform", "broker-blankticker"]
        )
        let existingAfterReplace = await store.readFundById(existing.id)
        XCTAssertNil(existingAfterReplace)
        let validAfterReplace = await store.readFundById("broker-valid")
        XCTAssertEqual(validAfterReplace?.entries.first?.value, 300)

        let replacedExportURL = try await store.exportToBackupJSON()
        defer { try? FileManager.default.removeItem(at: replacedExportURL) }
        let replacedExportPrepared = try await store.prepareBackupImport(from: replacedExportURL)
        XCTAssertEqual(replacedExportPrepared.fundCount, 1)
    }
}

// MARK: - Test Helpers

/// The test observes stage paths through a synchronized Sendable control, not the
/// FileManager that has been transferred to a FundStore actor.
private final class StagePathObservation: Sendable {
    private let touched = OSAllocatedUnfairLock(initialState: [String]())

    var stagePathsTouched: [String] {
        touched.withLock { $0 }
    }

    func recordIfStage(_ path: String) {
        if path.hasSuffix(".stage") {
            touched.withLock { $0.append(path) }
        }
    }
}

private final class StageObservingFileManager: FileManager {
    private let blockedSuffix: String?
    private let observation: StagePathObservation

    init(observation: StagePathObservation, blockedSuffix: String? = nil) {
        self.observation = observation
        self.blockedSuffix = blockedSuffix
        super.init()
    }

    override func fileExists(atPath path: String) -> Bool {
        if let blockedSuffix, path.hasSuffix(blockedSuffix) { return false }
        return super.fileExists(atPath: path)
    }

    override func setAttributes(_ attributes: [FileAttributeKey: Any], ofItemAtPath path: String) throws {
        observation.recordIfStage(path)
        try super.setAttributes(attributes, ofItemAtPath: path)
    }

    override func removeItem(at URL: URL) throws {
        observation.recordIfStage(URL.path(percentEncoded: false))
        try super.removeItem(at: URL)
    }

    override func removeItem(atPath path: String) throws {
        observation.recordIfStage(path)
        try super.removeItem(atPath: path)
    }

    override func createFile(atPath path: String, contents data: Data?, attributes attr: [FileAttributeKey: Any]? = nil) -> Bool {
        observation.recordIfStage(path)
        return super.createFile(atPath: path, contents: data, attributes: attr)
    }
}

private func formatTestNum(_ value: Any?) -> String {
    guard let v = value else { return "" }
    switch v {
    case let n as NSNumber:
        let d = n.doubleValue
        return d == 0 ? "" : String(d)
    case let s as String:
        return s
    default:
        return ""
    }
}
