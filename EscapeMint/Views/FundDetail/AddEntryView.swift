import SwiftUI
import os

private let addEntryLogger = Logger(subsystem: "net.shadowpuppet.EscapeMint", category: "AddEntry")

struct NumericFieldRow: View {
    let label: String
    var placeholder: String = ""
    @Binding var text: String
    var hint: String? = nil
    var sign: String? = nil

    @FocusState private var isFocused: Bool
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private var validationError: String? {
        isValidFormulaInput(text) ? nil : "Check number"
    }

    private var formulaHint: String? {
        guard isFormula(text) else { return nil }
        let result = parseFormulaValue(text)
        if result == 0 && !text.contains("0") { return nil }
        let formatted = result.truncatingRemainder(dividingBy: 1) == 0
            ? String(format: "%.0f", result)
            : String(format: "%.2f", result)
        return "= \(formatted)"
    }

    var body: some View {
        let isAccessibility = dynamicTypeSize.isAccessibilitySize
        Group {
            if isAccessibility {
                VStack(alignment: .leading, spacing: 4) {
                    Text(label)
                        .foregroundStyle(.textPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityHidden(true)
                    HStack(spacing: 6) {
                        if let sign {
                            Text(sign)
                                .foregroundStyle(.textMuted)
                                .font(.callout)
                        }
                        inputField(multilineAlignment: .leading)
                    }
                    .frame(minHeight: Layout.minAccessibleTargetSize)
                    statusTrailingText(isStacked: true)
                }
            } else {
                HStack {
                    Text(label)
                        .foregroundStyle(.textPrimary)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .accessibilityHidden(true)
                    Spacer()
                    if let sign {
                        Text(sign)
                            .foregroundStyle(.textMuted)
                            .font(.callout)
                    }
                    inputField(multilineAlignment: .trailing)
                    statusTrailingText(isStacked: false)
                }
            }
        }
        .debouncedErrorAnnouncement(validationError.map { "\(label): \($0)" })
        #if os(iOS)
        .onChange(of: isFocused) { _, focused in
            if focused {
                UIApplication.shared.sendAction(#selector(UIResponder.selectAll(_:)), to: nil, from: nil, for: nil)
            }
        }
        #endif
    }

    @ViewBuilder
    private func inputField(multilineAlignment: TextAlignment) -> some View {
        TextField("", text: $text, prompt: Text(placeholder).foregroundStyle(.textMuted.opacity(0.5)))
            .formulaKeyboard()
            .multilineTextAlignment(multilineAlignment)
            .focused($isFocused)
            .accessibilityLabel(label)
            .accessibilityHint(validationError ?? hint ?? "")
            #if os(macOS)
            .frame(maxWidth: dynamicTypeSize.isAccessibilitySize ? .infinity : 200)
            .textFieldStyle(.roundedBorder)
            #endif
            .onChange(of: text) { _, newValue in
                let sanitized = sanitizeSignedFieldInput(newValue, sign: sign)
                if sanitized != newValue {
                    text = sanitized
                }
            }
    }

    @ViewBuilder
    private func statusTrailingText(isStacked: Bool) -> some View {
        if let validationError {
            Text(validationError)
                .font(.caption)
                .foregroundStyle(.destructiveText)
                .fixedSize(horizontal: false, vertical: isStacked)
        } else if let formulaHint {
            Text(formulaHint)
                .font(.caption)
                .foregroundStyle(.mint)
                .frame(minWidth: isStacked ? nil : 60, alignment: isStacked ? .leading : .trailing)
        } else if let hint {
            Text(hint)
                .font(.caption)
                .foregroundStyle(.textMuted)
                .frame(minWidth: isStacked ? nil : 50, alignment: isStacked ? .leading : .trailing)
        }
    }
}

/// Build the auto-sync cash-fund entry for a trade when the trading fund doesn't
/// manage its own cash. Thin @MainActor wrapper that resolves the platform's cash
/// fund from the store and delegates to the pure `buildCashSyncEntry` engine helper,
/// logging any skip reason. Returns the pending write so the caller can batch it with
/// the trade entry into a single `appendEntries` call (one recompute instead of two).
@MainActor
func buildCashSyncWrite(fundId: String, entry: FundEntry) -> (fundId: String, entry: FundEntry)? {
    guard let source = FundDataStore.shared.fund(byId: fundId) else { return nil }
    let platform = source.platform
    let config = source.config
    let cashFundId = resolveCashFundId(config: config, platform: platform)
    let cashFund = FundDataStore.shared.fund(byId: cashFundId)

    switch buildCashSyncEntry(source: source, entry: entry, cashFund: cashFund) {
    case .success(let write):
        return write
    case .failure(let reason):
        switch reason {
        case .managesOwnCash, .notATrade:
            addEntryLogger.debug("cash sync skipped for \(fundId, privacy: .private): manageCash=\(config.manage_cash != false), amount=\(entry.amount ?? 0, privacy: .private), action=\(entry.action?.rawValue ?? "nil")")
        case .noCashFund(let expectedId):
            addEntryLogger.debug("cash sync no cash fund found for platform '\(platform, privacy: .private)' (expected \(expectedId, privacy: .private))")
        }
        return nil
    }
}

struct QuickEntryFormContent: View {
    @Bindable var model: EntryFormModel
    var showInlineTitle: Bool = false
    @State private var showOptional: Bool

    init(model: EntryFormModel, showInlineTitle: Bool = false) {
        self.model = model
        self.showInlineTitle = showInlineTitle
        let key = AppStorageKeys.addEntryShowOptional(fundId: model.fundId)
        _showOptional = State(initialValue: UserDefaults.standard.object(forKey: key) == nil ? true : UserDefaults.standard.bool(forKey: key))
    }

    var body: some View {
        Form {
            #if os(iOS)
            if showInlineTitle {
                Section {
                    Text(model.isCash ? "Cash Balance Entry" : "Add Entry")
                        .font(.title2.bold())
                        .foregroundStyle(.textPrimary)
                        .sectionHeading()
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                        .listRowInsets(EdgeInsets(top: 4, leading: 4, bottom: 0, trailing: 4))
                }
            }
            #endif
            if model.isCash {
                cashForm
            } else {
                tradingForm
            }
        }
        .formStyle(.grouped)
        .onChange(of: showOptional) { _, newValue in
            UserDefaults.standard.set(newValue, forKey: AppStorageKeys.addEntryShowOptional(fundId: model.fundId))
        }
    }

    // MARK: - Cash Fund Form

    @ViewBuilder
    private var cashForm: some View {
        Section {
            DatePicker("Date", selection: $model.date, displayedComponents: .date)
            NumericFieldRow(label: "Cash Balance Before ($)", text: $model.equity)
            NumericFieldRow(label: "Amount ($)", placeholder: "+100 or -50", text: $model.amount)
            HStack {
                Text("Cash Balance After ($)")
                    .foregroundStyle(.textSecondary)
                Spacer()
                if let after = model.projectedCashBalanceAfter {
                    Text(formatCurrency(after, decimals: model.dd))
                        .fontWeight(.medium)
                        .foregroundStyle(.textPrimary)
                } else {
                    Text("—")
                        .foregroundStyle(.destructiveText)
                }
            }
        } footer: {
            cashEntryAmountFooter(errorMessage: model.withdrawalIsTooLarge ? cashWithdrawalTooLargeMessage : nil)
        }

        Section("Details") {
            cashEntryDetailRows(
                feeLabel: "Fee ($)",
                supportsMargin: model.features.supportsMargin,
                cashInterest: $model.cashInterest,
                feeOrExpense: $model.fee,
                marginAvailable: $model.marginAvailable,
                marginBorrowed: $model.marginBorrowed,
                notes: $model.notes
            )
        }
    }

    // MARK: - Trading Fund Form

    @ViewBuilder
    private var tradingForm: some View {
        FormValidationBanner(
            message: !showOptional ? model.collapsedOptionalValidationMessage : nil,
            actionTitle: "Expand Optional"
        ) {
            showOptional = true
        }

        if let rec = model.liveRecommendation {
            Section {
                HStack(alignment: .center, spacing: 12) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("LIVE RECOMMENDATION")
                            .font(.caption2).fontWeight(.semibold)
                            .tracking(1)
                            .foregroundStyle(.textMuted)
                        Text(recommendationTitle(rec, decimals: model.dd))
                            .font(.headline).fontWeight(.bold)
                            .foregroundStyle(Color.forAction(rec.action))
                        Text(rec.reasoning)
                            .font(.caption)
                            .foregroundStyle(.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer()
                    if recommendationDiffers(rec) {
                        Button("Use") {
                            model.applyLiveRecommendation()
                        }
                        .buttonStyle(.bordered)
                        .tint(.mint)
                        .controlSize(.small)
                    }
                }
                .padding(.vertical, 2)
            }
        }

        Section {
            DatePicker("Date", selection: $model.date, displayedComponents: .date)
            Picker("Action", selection: $model.action) {
                Text("BUY").tag(FundAction.BUY)
                Text("SELL").tag(FundAction.SELL)
                Text("HOLD").tag(FundAction.HOLD)
            }
        }

        Section {
            NumericFieldRow(label: "Equity ($)", placeholder: "Portfolio value", text: $model.equity)
                .onChange(of: model.equity) { _, _ in
                    model.markEquityEdited()
                }
            NumericFieldRow(label: "Amount ($)", placeholder: model.action == .HOLD ? "N/A" : "Buy/sell amount", text: $model.amount)
                .disabled(model.action == .HOLD)
                .opacity(model.action == .HOLD ? 0.5 : 1)
            if model.action == .SELL {
                Toggle(isOn: Binding(
                    get: { model.exitedPosition },
                    set: { model.setExitedPosition($0) }
                )) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Exited position")
                            .font(.subheadline).fontWeight(.medium)
                        Text("Zero out remaining equity and close the cycle.")
                            .font(.caption)
                            .foregroundStyle(.textMuted)
                    }
                }
                .tint(.mint)
            }
        } header: {
            Text("Action")
        }

        Section(isExpanded: $showOptional) {
            if model.features.supportsShares {
                NumericFieldRow(label: "Shares/Units", text: $model.shares)
                NumericFieldRow(label: "Price ($)", placeholder: "Per unit", text: $model.price)
                Button("Calc Price/Equity") { model.calcPriceEquity() }
                    .font(.callout)
                    .foregroundStyle(model.canCalcPriceEquity ? .mint : .textMuted)
                    .disabled(!model.canCalcPriceEquity)
                    .accessibilityHint(model.canCalcPriceEquity ? "" : calcPriceAndEquityDisabledHint)
            }
            if model.features.supportsDividends {
                NumericFieldRow(label: "Dividend ($)", text: $model.dividend)
            }
            NumericFieldRow(label: "Fee ($)", text: $model.fee, sign: "-")
            if model.features.supportsMargin {
                NumericFieldRow(label: "Margin Available ($)", text: $model.marginAvailable)
                NumericFieldRow(label: "Margin Borrowed ($)", text: $model.marginBorrowed, sign: "-")
            }
            NumericFieldRow(label: "Deposit ($)", text: $model.deposit)
            NumericFieldRow(label: "Withdrawal ($)", text: $model.withdrawal, sign: "-")
            LabeledTextFieldRow(label: "Notes", placeholder: "Optional", text: $model.notes)
        } header: {
            CollapsibleSectionHeader(isExpanded: showOptional) {
                showOptional.toggle()
            } label: {
                HStack {
                    Text("Optional")
                    Spacer()
                    Image(systemName: showOptional ? "chevron.up" : "chevron.down")
                        .font(.caption2).foregroundStyle(.textMuted)
                        .accessibilityHidden(true)
                }
            }
        }
    }

    private func recommendationDiffers(_ rec: Recommendation) -> Bool {
        if model.action != rec.action { return true }
        if rec.action == .HOLD { return false }
        return abs(parseFormulaValue(model.amount) - rec.amount) >= 0.01
    }
}

struct AddEntryView: View {
    @Environment(\.dismiss) private var dismiss
    let fundId: String
    let onSaved: () -> Void

    @State private var model: EntryFormModel
    @State private var isSaving = false
    @State private var showDiscardConfirm = false
    @State private var saveError: String? = nil
    @State private var showSaveError = false

    private func handleCancel() {
        guard !isSaving else { return }
        if model.isDirty {
            showDiscardConfirm = true
        } else {
            dismiss()
        }
    }

    init(fundId: String, fundType: FundType, fundConfig: FundConfig, existingEntries: [FundEntry] = [], platform: String = "", ticker: String = "", externalCashAvailable: Double? = nil, onSaved: @escaping () -> Void) {
        self.fundId = fundId
        self.onSaved = onSaved
        let fund = FundData(platform: platform, ticker: ticker, config: fundConfig, entries: existingEntries)
        _model = State(initialValue: EntryFormModel.forCreate(
            fund: fund,
            externalCashAvailable: externalCashAvailable,
            startInQuickLayout: true
        ))
    }

    var body: some View {
        NavigationStack {
            QuickEntryFormContent(model: model)
                .navigationTitle(model.isCash ? "Cash Balance Entry" : "Add Entry")
                #if os(macOS)
                .frame(minWidth: 420, minHeight: model.isCash ? 400 : 540)
                #endif
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") { handleCancel() }
                            .disabled(isSaving)
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Save") { save() }
                            .disabled(isSaving || !model.canSave)
                    }
                }
                .debouncedErrorAnnouncement(model.withdrawalIsTooLarge ? cashWithdrawalTooLargeMessage : nil)
        }
        .formSheetGuard(isDirty: model.isDirty, isSaving: isSaving, showDiscardConfirm: $showDiscardConfirm)
        .banner(isPresented: $showSaveError, message: saveError ?? "Couldn't save entry. Please try again.", severity: .error)
    }

    private func save() {
        guard !isSaving, let entry = model.buildNewEntry() else { return }
        isSaving = true
        var writes: [(fundId: String, entry: FundEntry)] = [(fundId, entry)]
        if !model.isCash, let cashWrite = buildCashSyncWrite(fundId: fundId, entry: entry) {
            writes.append(cashWrite)
        }
        Task {
            let ok = await FundDataStore.shared.appendEntries(writes: writes)
            if ok {
                onSaved()
                dismiss()
            } else {
                isSaving = false
                saveError = FundDataStore.shared.lastDiskWriteError ?? "Couldn't save entry. Please try again."
                showSaveError = true
            }
        }
    }
}
