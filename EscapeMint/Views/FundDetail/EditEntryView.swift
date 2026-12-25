import SwiftUI

struct EditEntryView: View {
    @Environment(\.dismiss) private var dismiss
    private var store: FundDataStore { .shared }
    let entry: FundEntry
    let entryIndex: Int
    let fundId: String
    let fundType: FundType
    let fundConfig: FundConfig
    var existingEntries: [FundEntry] = []
    let onSaved: () -> Void

    @State private var date: Date
    @State private var action: FundAction
    @State private var value: String
    @State private(set) var amount: String
    @State private var shares: String
    @State private var price: String
    @State private var dividend: String
    @State private var expense: String
    @State private var marginAvailable: String
    @State private var marginBorrowed: String
    @State private var notes: String
    @State private var fundSizeText: String
    @State private var cashInterest: String
    @State private var isSaving = false
    @State private var showConflict = false
    @State private var showDeleteConfirm = false
    @State private var showOptional = true

    private var isCash: Bool { fundType == .cash }

    private var numbersAreValid: Bool {
        [value, amount, shares, price, dividend, expense, marginAvailable, marginBorrowed,
         fundSizeText, cashInterest].allSatisfy { isValidFormulaInput($0) }
    }

    init(entry: FundEntry, entryIndex: Int, fundId: String, fundType: FundType, fundConfig: FundConfig, existingEntries: [FundEntry] = [], onSaved: @escaping () -> Void) {
        self.entry = entry
        self.entryIndex = entryIndex
        self.fundId = fundId
        self.fundType = fundType
        self.fundConfig = fundConfig
        self.existingEntries = existingEntries
        self.onSaved = onSaved
        _date = State(initialValue: parseISODate(entry.date))
        _action = State(initialValue: entry.action ?? .HOLD)
        let cashDisplay = fundType == .cash ? entry.cashFundBalance : entry.value
        _value = State(initialValue: cleanNum(cashDisplay))
        let displayAmount = fundType == .cash && entry.action == .WITHDRAW
            ? entry.amount.map { -abs($0) } : entry.amount
        _amount = State(initialValue: cleanNum(displayAmount))
        _shares = State(initialValue: cleanShares(entry.shares))
        _price = State(initialValue: cleanShares(entry.price))
        _dividend = State(initialValue: cleanNum(entry.dividend))
        _expense = State(initialValue: cleanNum(entry.expense))
        _marginAvailable = State(initialValue: cleanNum(entry.margin_available))
        _marginBorrowed = State(initialValue: cleanNum(entry.margin_borrowed))
        _notes = State(initialValue: entry.notes ?? "")
        _fundSizeText = State(initialValue: cleanNum(entry.fund_size))
        _cashInterest = State(initialValue: cleanNum(entry.cash_interest))
    }

    private var features: FundTypeFeatures { getFeatures(fundType) }

    var body: some View {
        NavigationStack {
            Form {
                if isCash {
                    cashForm
                } else {
                    tradingForm
                }

                // MARK: - Delete
                Section {
                    Button(role: .destructive) {
                        showDeleteConfirm = true
                    } label: {
                        Label("Delete Entry", systemImage: "trash")
                    }
                }
            }
            .formStyle(.grouped)
            .navigationTitle("Edit Entry")
            #if os(macOS)
            .frame(minWidth: 420, minHeight: 400)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save() }
                        .disabled(isSaving || !numbersAreValid)
                }
            }
            .confirmationDialog("Delete this entry?", isPresented: $showDeleteConfirm) {
                Button("Delete", role: .destructive) { deleteEntry() }
                Button("Cancel", role: .cancel) {}
            }
            .banner(
                isPresented: $showConflict,
                message: "This entry changed on another device. Reopen it to edit.",
                severity: .warning
            )
        }
    }

    // MARK: - Cash Fund Form

    @ViewBuilder
    private var cashForm: some View {
        Section {
            DatePicker("Date", selection: $date, displayedComponents: .date)
        }

        Section {
            NumericFieldRow(label: "Cash Balance ($)", placeholder: "Current balance", text: $value)
            NumericFieldRow(label: "Amount ($)", placeholder: "Deposit/withdrawal", text: $amount)
        } header: {
            Text("Cash Balance Entry")
                .foregroundColor(.mint)
        } footer: {
            Text("Positive amount = deposit, negative = withdraw")
        }

        Section(isExpanded: $showOptional) {
            NumericFieldRow(label: "Interest Earned ($)", text: $cashInterest)
            NumericFieldRow(label: "Expense ($)", text: $expense, sign: "-")
            if features.supportsMargin {
                NumericFieldRow(label: "Margin Available ($)", text: $marginAvailable)
                NumericFieldRow(label: "Margin Borrowed ($)", text: $marginBorrowed, sign: "-")
            }
            TextField("Notes", text: $notes)
                .accessibilityLabel("Notes")
        } header: {
            Text("Optional")
        }
    }

    // MARK: - Trading Fund Form

    @ViewBuilder
    private var tradingForm: some View {
        Section {
            DatePicker("Date", selection: $date, displayedComponents: .date)
            Picker("Action", selection: $action) {
                Text("BUY").tag(FundAction.BUY)
                Text("SELL").tag(FundAction.SELL)
                Text("HOLD").tag(FundAction.HOLD)
            }
        }

        Section {
            NumericFieldRow(label: "Equity ($)", placeholder: "Portfolio value", text: $value)
            NumericFieldRow(label: "Amount ($)", placeholder: action == .HOLD ? "N/A" : "Buy/sell amount", text: $amount)
                .disabled(action == .HOLD)
                .opacity(action == .HOLD ? 0.5 : 1)
        } header: {
            Text("Action")
        }

        Section(isExpanded: $showOptional) {
            if features.supportsShares {
                NumericFieldRow(label: "Shares/Units", text: $shares)
                NumericFieldRow(label: "Price ($)", placeholder: "Per unit", text: $price)
                Button("Calc Price/Equity") { calcPriceEquity() }
                    .font(.callout)
                    .foregroundColor(.mint)
            }
            if features.supportsDividends {
                NumericFieldRow(label: "Dividend ($)", text: $dividend)
            }
            NumericFieldRow(label: "Expense ($)", text: $expense, sign: "-")
            if features.supportsMargin {
                NumericFieldRow(label: "Margin Available ($)", text: $marginAvailable)
                NumericFieldRow(label: "Margin Borrowed ($)", text: $marginBorrowed, sign: "-")
            }
            NumericFieldRow(label: "Fund Size ($)", text: $fundSizeText)
            TextField("Notes", text: $notes)
                .accessibilityLabel("Notes")
        } header: {
            Text("Optional")
        }
    }

    private func calcPriceEquity() {
        guard let result = calcPriceAndEquity(amount: amount, shares: shares, existingEntries: existingEntries, date: date, dollarDecimals: fundConfig.dollarDec) else { return }
        price = result.price
        if !result.value.isEmpty { value = result.value }
    }

    func updatedEntry(amount: String, notes: String) -> FundEntry {
        var updated = entry
        updated.date = isoDateFormatter.string(from: date)
        func r(_ v: Double) -> Double { (v * 100).rounded() / 100 }
        let parsedValue = r(parseFormulaValue(value))

        if isCash {
            // Cash fund: value, cash, and fund_size are all the cash balance
            updated.value = parsedValue
            updated.cash = parsedValue > 0 ? parsedValue : nil
            updated.fund_size = parsedValue > 0 ? parsedValue : nil
            let amt = r(parseFormulaValue(amount)); updated.amount = amt != 0 ? abs(amt) : nil
            updated.action = amt > 0 ? .DEPOSIT : amt < 0 ? .WITHDRAW : entry.action
            let ci = r(parseFormulaValue(cashInterest)); updated.cash_interest = ci != 0 ? ci : nil
        } else {
            updated.value = parsedValue
            // The picker shows an entry without an action as HOLD; don't turn it into one.
            updated.action = entry.action == nil && action == .HOLD ? nil : action
            let amt = r(parseFormulaValue(amount)); updated.amount = amt != 0 ? amt : nil
            let sh = parseFormulaValue(shares); updated.shares = sh != 0 ? sh : nil
            // An entry that was already a HOLD may carry a deliberate cash amount; keep it.
            if entry.action != .HOLD { updated.clearTradeOnHold() }
            let pr = parseFormulaValue(price); updated.price = pr != 0 ? pr : nil
            let div = r(parseFormulaValue(dividend)); updated.dividend = div != 0 ? div : nil
            let fs = r(parseFormulaValue(fundSizeText)); updated.fund_size = fs != 0 ? fs : nil
        }

        let exp = r(parseFormulaValue(expense)); updated.expense = exp != 0 ? exp : nil
        let mav = r(parseFormulaValue(marginAvailable)); updated.margin_available = mav != 0 ? mav : nil
        let mbr = r(parseFormulaValue(marginBorrowed)); updated.margin_borrowed = mbr != 0 ? mbr : nil
        updated.notes = notes.isEmpty ? nil : notes
        return updated
    }

    private func save() {
        guard !isSaving else { return }
        isSaving = true
        let updated = updatedEntry(amount: amount, notes: notes)

        Task {
            let ok = await store.replaceEntry(fundId: fundId, original: entry, index: entryIndex, with: updated)
            finish(ok)
        }
    }

    private func finish(_ ok: Bool) {
        if ok {
            dismiss()
            onSaved()
        } else {
            isSaving = false
            showConflict = true
        }
    }

    private func deleteEntry() {
        guard !isSaving else { return }
        isSaving = true
        Task {
            let ok = await store.deleteEntry(fundId: fundId, original: entry, index: entryIndex)
            finish(ok)
        }
    }
}
