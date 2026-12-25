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
    @State private var showDiscardConfirm = false
    @State private var showOptional = true
    private let baselineSnapshot: FormSnapshot

    private struct FormSnapshot: Equatable {
        var date: String
        var action: FundAction
        var value: String
        var amount: String
        var shares: String
        var price: String
        var dividend: String
        var expense: String
        var marginAvailable: String
        var marginBorrowed: String
        var notes: String
        var fundSizeText: String
        var cashInterest: String
    }

    private var currentSnapshot: FormSnapshot {
        FormSnapshot(
            date: isoDateFormatter.string(from: date),
            action: action,
            value: value,
            amount: amount,
            shares: shares,
            price: price,
            dividend: dividend,
            expense: expense,
            marginAvailable: marginAvailable,
            marginBorrowed: marginBorrowed,
            notes: notes,
            fundSizeText: fundSizeText,
            cashInterest: cashInterest
        )
    }

    private var isDirty: Bool {
        currentSnapshot != baselineSnapshot
    }

    private func handleCancel() {
        guard !isSaving else { return }
        if isDirty {
            showDiscardConfirm = true
        } else {
            dismiss()
        }
    }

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
        let initialDate = parseISODate(entry.date)
        let initialAction = entry.action ?? .HOLD
        let cashDisplay = fundType == .cash ? entry.cashFundBalance : entry.value
        let initialValue = cleanNum(cashDisplay)
        let displayAmount = fundType == .cash && entry.action == .WITHDRAW
            ? entry.amount.map { -abs($0) } : entry.amount
        let initialAmount = cleanNum(displayAmount)
        let initialShares = cleanShares(entry.shares)
        let initialPrice = cleanShares(entry.price)
        let initialDividend = cleanNum(entry.dividend)
        let initialExpense = cleanNum(entry.expense)
        let initialMarginAvailable = cleanNum(entry.margin_available)
        let initialMarginBorrowed = cleanNum(entry.margin_borrowed)
        let initialNotes = entry.notes ?? ""
        let initialFundSizeText = cleanNum(entry.fund_size)
        let initialCashInterest = cleanNum(entry.cash_interest)

        _date = State(initialValue: initialDate)
        _action = State(initialValue: initialAction)
        _value = State(initialValue: initialValue)
        _amount = State(initialValue: initialAmount)
        _shares = State(initialValue: initialShares)
        _price = State(initialValue: initialPrice)
        _dividend = State(initialValue: initialDividend)
        _expense = State(initialValue: initialExpense)
        _marginAvailable = State(initialValue: initialMarginAvailable)
        _marginBorrowed = State(initialValue: initialMarginBorrowed)
        _notes = State(initialValue: initialNotes)
        _fundSizeText = State(initialValue: initialFundSizeText)
        _cashInterest = State(initialValue: initialCashInterest)
        baselineSnapshot = FormSnapshot(
            date: isoDateFormatter.string(from: initialDate),
            action: initialAction,
            value: initialValue,
            amount: initialAmount,
            shares: initialShares,
            price: initialPrice,
            dividend: initialDividend,
            expense: initialExpense,
            marginAvailable: initialMarginAvailable,
            marginBorrowed: initialMarginBorrowed,
            notes: initialNotes,
            fundSizeText: initialFundSizeText,
            cashInterest: initialCashInterest
        )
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
                    Button("Cancel") { handleCancel() }
                        .disabled(isSaving)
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
        .formSheetGuard(isDirty: isDirty, isSaving: isSaving, showDiscardConfirm: $showDiscardConfirm)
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
            cashEntryAmountFooter()
        }

        Section(isExpanded: $showOptional) {
            cashEntryDetailRows(
                feeLabel: "Expense ($)", supportsMargin: features.supportsMargin,
                cashInterest: $cashInterest, feeOrExpense: $expense,
                marginAvailable: $marginAvailable, marginBorrowed: $marginBorrowed, notes: $notes
            )
        } header: {
            Text("Optional")
        }
    }

    // MARK: - Trading Fund Form

    @ViewBuilder
    private var tradingForm: some View {
        tradingEntryFormSections(
            features: features, existingEntries: existingEntries, dollarDecimals: fundConfig.dollarDec,
            date: $date, action: $action, value: $value, amount: $amount,
            shares: $shares, price: $price, dividend: $dividend,
            marginAvailable: $marginAvailable, marginBorrowed: $marginBorrowed,
            notes: $notes, showOptional: $showOptional,
            afterDividend: { NumericFieldRow(label: "Expense ($)", text: $expense, sign: "-") },
            afterMargin: { NumericFieldRow(label: "Fund Size ($)", text: $fundSizeText) }
        )
    }

    func updatedEntry(amount: String, notes: String) -> FundEntry {
        var updated = entry
        updated.date = isoDateFormatter.string(from: date)
        let parsedValue = roundedCurrency(parseFormulaValue(value))

        if isCash {
            // Cash fund: value, cash, and fund_size are all the cash balance
            updated.value = parsedValue
            updated.cash = parsedValue > 0 ? parsedValue : nil
            updated.fund_size = parsedValue > 0 ? parsedValue : nil
            let amt = roundedCurrency(parseFormulaValue(amount)); updated.amount = amt != 0 ? abs(amt) : nil
            updated.action = amt > 0 ? .DEPOSIT : amt < 0 ? .WITHDRAW : entry.action
            let ci = roundedCurrency(parseFormulaValue(cashInterest)); updated.cash_interest = ci != 0 ? ci : nil
        } else {
            updated.value = parsedValue
            // The picker shows an entry without an action as HOLD; don't turn it into one.
            updated.action = entry.action == nil && action == .HOLD ? nil : action
            let amt = roundedCurrency(parseFormulaValue(amount)); updated.amount = amt != 0 ? amt : nil
            let sh = parseFormulaValue(shares); updated.shares = sh != 0 ? sh : nil
            // An entry that was already a HOLD may carry a deliberate cash amount; keep it.
            if entry.action != .HOLD { updated.clearTradeOnHold() }
            let pr = parseFormulaValue(price); updated.price = pr != 0 ? pr : nil
            let div = roundedCurrency(parseFormulaValue(dividend)); updated.dividend = div != 0 ? div : nil
            let fs = roundedCurrency(parseFormulaValue(fundSizeText)); updated.fund_size = fs != 0 ? fs : nil
        }

        let exp = roundedCurrency(parseFormulaValue(expense)); updated.expense = exp != 0 ? exp : nil
        let mav = roundedCurrency(parseFormulaValue(marginAvailable)); updated.margin_available = mav != 0 ? mav : nil
        let mbr = roundedCurrency(parseFormulaValue(marginBorrowed)); updated.margin_borrowed = mbr != 0 ? mbr : nil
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
