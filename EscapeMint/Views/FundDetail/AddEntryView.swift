import SwiftUI
import os

private let addEntryLogger = Logger(subsystem: "net.shadowpuppet.EscapeMint", category: "AddEntry")

extension EnvironmentValues {
    @Entry var entryDollarDecimals = 2
}

struct NumericFieldRow: View {
    let label: String
    var placeholder: String = ""
    @Binding var text: String
    var hint: String? = nil
    var sign: String? = nil
    var allowNegative: Bool = true
    var externalError: String? = nil
    var fallbackToFormulaValidation: Bool = true

    var quantity = false
    @Environment(\.entryDollarDecimals) private var dollarDecimals
    @FocusState private var isFocused: Bool
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    nonisolated static func resolvedValidationError(
        text: String,
        allowNegative: Bool = true,
        externalError: String? = nil,
        fallbackToFormulaValidation: Bool = true,
        locale: Locale = .current
    ) -> String? {
        if let externalError { return externalError }
        guard fallbackToFormulaValidation else { return nil }
        return formulaInputValidationError(text, allowNegative: allowNegative, locale: locale)
    }

    private var validationError: String? {
        Self.resolvedValidationError(
            text: text,
            allowNegative: allowNegative,
            externalError: externalError,
            fallbackToFormulaValidation: fallbackToFormulaValidation
        )
    }

    private var formulaTotal: String? {
        guard isFormula(text), validationError == nil else { return nil }
        let result = parseFormulaValue(text)
        if quantity { return formatTrimmedDecimal(result) }
        return formatCurrency(roundedCurrency(result, decimals: dollarDecimals), decimals: dollarDecimals)
    }

    var body: some View {
        let isAccessibility = dynamicTypeSize.isAccessibilitySize
        VStack(alignment: .leading, spacing: 4) {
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
            if let formulaTotal {
                FormulaSummary(expression: text, total: formulaTotal)
            }
        }
        .debouncedErrorAnnouncement(validationError.map { "\(label): \($0)" })
        #if os(iOS)
        .onChange(of: isFocused) { _, focused in
            if focused && !isFormula(text) {
                UIApplication.shared.sendAction(#selector(UIResponder.selectAll(_:)), to: nil, from: nil, for: nil)
            }
        }
        #endif
    }

    @ViewBuilder
    private func inputField(multilineAlignment: TextAlignment) -> some View {
        TextField("", text: $text, prompt: Text(placeholder).foregroundStyle(.placeholderText))
            .formulaKeyboard()
            .multilineTextAlignment(multilineAlignment)
            .focused($isFocused)
            .accessibilityLabel(label)
            .accessibilityHint(validationError ?? hint ?? "")
            #if os(macOS)
            .frame(maxWidth: dynamicTypeSize.isAccessibilitySize || isFormula(text) ? .infinity : 200)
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
        } else if let hint, !isFormula(text) {
            Text(hint)
                .font(.caption)
                .foregroundStyle(.textMuted)
                .frame(minWidth: isStacked ? nil : 50, alignment: isStacked ? .leading : .trailing)
        }
    }
}

/// Keep the editable calculation in the field. Repeated amounts intentionally
/// get separate rows so they can be checked against individual payments.
private struct FormulaSummary: View {
    let expression: String
    let total: String
    @State private var expanded = false

    var body: some View {
        let amounts = additiveComponents(expression)
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                if amounts.count > 1 {
                    Button {
                        expanded.toggle()
                    } label: {
                        Label("\(amounts.count) amounts", systemImage: expanded ? "chevron.down" : "chevron.right")
                    }
                    .buttonStyle(.accessiblePlain)
                    .accessibilityValue(expanded ? "Expanded" : "Collapsed")
                }
                Spacer()
                Text("Total \(total)").fontWeight(.semibold)
            }
            .foregroundStyle(.mint)
            if expanded && amounts.count > 1 {
                ForEach(amounts.indices, id: \.self) { index in
                    LabeledContent("Amount \(index + 1)", value: amounts[index])
                }
                .foregroundStyle(.textSecondary)
            }
        }
        .font(.callout.monospacedDigit())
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
                CashEntryFormSection(model: model)
            } else {
                tradingForm
            }
        }
        .formStyle(.grouped)
        .onChange(of: showOptional) { _, newValue in
            UserDefaults.standard.set(newValue, forKey: AppStorageKeys.addEntryShowOptional(fundId: model.fundId))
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
            NumericFieldRow(label: "Equity ($)", placeholder: "Portfolio value", text: $model.equity, allowNegative: false)
                .onChange(of: model.equity) { _, _ in
                    model.markEquityEdited()
                }
            NumericFieldRow(label: "Amount ($)", placeholder: model.action == .HOLD ? "N/A" : "Buy/sell amount", text: $model.amount, allowNegative: model.action == .HOLD)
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
                NumericFieldRow(label: "Shares/Units", text: $model.shares, quantity: true)
                NumericFieldRow(label: "Price ($)", placeholder: "Per unit", text: $model.price, quantity: true)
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
