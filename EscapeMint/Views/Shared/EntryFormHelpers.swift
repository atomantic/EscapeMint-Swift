import Foundation
import SwiftUI

/// Compute a live DCA recommendation using a user-supplied current equity, so the guided
/// Add-Entry wizard can show what the engine suggests BEFORE the user records the action.
@MainActor
func recommendationForLiveEquity(fund: FundData, currentEquity: Double) -> Recommendation? {
    let cashFundId = resolveCashFundId(config: fund.config, platform: fund.platform)
    return recommendationForLiveEquity(
        fund: fund,
        currentEquity: currentEquity,
        externalCashAvailable: platformCashBalance(FundDataStore.shared.fund(byId: cashFundId))
    )
}

/// Same recommendation as the dashboard's `FundSummary`, evaluated at `currentEquity`.
/// `externalCashAvailable` is only used by funds that don't manage their own cash.
func recommendationForLiveEquity(fund: FundData, currentEquity: Double, externalCashAvailable: Double?) -> Recommendation? {
    let state = fundStateForLiveEquity(fund: fund, currentEquity: currentEquity, externalCashAvailable: externalCashAvailable)
    return FundSummary.recommendation(for: fund, state: state)
}

/// Same recommendation as the dashboard's `FundSummary`, evaluated at `currentEquity`
/// against a precomputed base `FundState`.
func recommendationForLiveEquity(fund: FundData, baseState: FundState, currentEquity: Double) -> Recommendation? {
    let state = fundStateForLiveEquity(baseState: baseState, currentEquity: currentEquity)
    return FundSummary.recommendation(for: fund, state: state)
}

/// Format the recommendation headline for display in fund detail and guided entry cards.
func recommendationTitle(_ rec: Recommendation, decimals: Int = 2) -> String {
    if rec.action == .HOLD { return "HOLD" }
    if rec.action == .BUY,
       let ticker = rec.routeTicker?.trimmingCharacters(in: .whitespacesAndNewlines),
       !ticker.isEmpty {
        return "BUY \(ticker) \(formatCurrency(rec.amount, decimals: decimals))"
    }
    return "\(rec.action.rawValue) \(formatCurrency(rec.amount, decimals: decimals))"
}

/// Round a currency value to `decimals` decimal places (defaults to 2 for cents).
func roundedCurrency(_ value: Double, decimals: Int = 2) -> Double {
    let dd = FundConfig.clampedDollarDecimals(decimals)
    let factor = pow(10.0, Double(dd))
    return (value * factor).rounded() / factor
}

/// Format the live evaluated total for a formula input field, returning `nil` when
/// the input is not a valid formula or currently has a validation error.
func formattedFormulaTotal(
    _ text: String,
    hasError: Bool,
    quantity: Bool = false,
    dollarDecimals: Int = 2,
    locale: Locale = .current
) -> String? {
    guard !hasError, isFormula(text), isValidFormulaInput(text, locale: locale) else { return nil }
    let result = parseFormulaValue(text, locale: locale)
    if quantity { return formatTrimmedDecimal(result) }
    return formatCurrency(roundedCurrency(result, decimals: dollarDecimals), decimals: dollarDecimals)
}

/// Returns true when `Calc Price/Equity` has the inputs needed to compute a unit price:
/// a non-HOLD action and positive amount and shares values.
func canCalcPriceAndEquity(action: FundAction, amount: String, shares: String) -> Bool {
    guard action != .HOLD else { return false }
    return parseFormulaValue(amount) > 0 && parseFormulaValue(shares) > 0
}

let calcPriceAndEquityDisabledHint = "Enter a non-HOLD action with positive Amount and Shares/Units to calculate price and equity."

/// Calculate price from amount/shares and derive equity from prior shares.
/// Returns (price, equity) or nil if inputs are invalid.
func calcPriceAndEquity(amount: String, shares: String, existingEntries: [FundEntry], date: Date, dollarDecimals: Int = 2) -> (price: String, value: String)? {
    let amountVal = parseFormulaValue(amount)
    let sharesVal = parseFormulaValue(shares)
    guard amountVal > 0, sharesVal > 0 else { return nil }

    let selectedDate = isoDateFormatter.string(from: date)
    let calculatedPrice = amountVal / abs(sharesVal)
    let dd = FundConfig.clampedDollarDecimals(dollarDecimals)
    let fmt = "%.\(dd)f"
    let priceStr = String(format: fmt, calculatedPrice)

    let prior = getCumulativeShares(entries: existingEntries, beforeDate: selectedDate)
    if prior > 0 {
        let equity = prior * calculatedPrice
        return (priceStr, String(format: fmt, equity))
    }
    return (priceStr, "")
}

// MARK: - Shared Entry Form Sections

@MainActor @ViewBuilder
func cashEntryAmountFooter(errorMessage: String? = nil) -> some View {
    if let errorMessage { Text(errorMessage).foregroundStyle(.destructiveText) }
    else { Text("Positive amount = deposit, negative = withdraw") }
}

@MainActor @ViewBuilder
func cashEntryDetailRows(
    feeLabel: String, supportsMargin: Bool,
    cashInterest: Binding<String>, feeOrExpense: Binding<String>,
    marginAvailable: Binding<String>, marginBorrowed: Binding<String>, notes: Binding<String>
) -> some View {
    NumericFieldRow(label: "Interest Earned ($)", text: cashInterest)
    NumericFieldRow(label: feeLabel, text: feeOrExpense, sign: "-")
    if supportsMargin {
        NumericFieldRow(label: "Margin Available ($)", text: marginAvailable)
        NumericFieldRow(label: "Margin Borrowed ($)", text: marginBorrowed, sign: "-")
    }
    LabeledTextFieldRow(label: "Notes", placeholder: "Optional", text: notes)
}

/// Shared cash-entry form sections used by Quick Entry (`QuickEntryFormContent`) and `EditEntryView`.
struct CashEntryFormSection: View {
    @Bindable var model: EntryFormModel
    var separateDateSection: Bool = false
    var balancePlaceholder: String = ""
    var entrySectionHeader: String? = nil
    var showOptional: Binding<Bool>? = nil

    var body: some View {
        if separateDateSection {
            Section {
                DatePicker("Date", selection: $model.date, displayedComponents: .date)
            }
        }

        if let entrySectionHeader {
            Section {
                balanceRows
            } header: {
                Text(entrySectionHeader)
                    .foregroundStyle(.mint)
            } footer: {
                balanceFooter
            }
        } else {
            Section {
                balanceRows
            } footer: {
                balanceFooter
            }
        }

        if let showOptional {
            Section(isExpanded: showOptional) {
                detailRows
            } header: {
                CollapsibleSectionHeader(isExpanded: showOptional.wrappedValue) {
                    showOptional.wrappedValue.toggle()
                } label: {
                    HStack {
                        Text("Optional")
                        Spacer()
                        #if os(iOS)
                        Image(systemName: showOptional.wrappedValue ? "chevron.up" : "chevron.down")
                            .font(.caption2).foregroundStyle(.textMuted)
                            .accessibilityHidden(true)
                        #endif
                    }
                }
            }
        } else {
            Section("Details") {
                detailRows
            }
        }
    }

    @ViewBuilder
    private var balanceRows: some View {
        if !separateDateSection {
            DatePicker("Date", selection: $model.date, displayedComponents: .date)
        }
        NumericFieldRow(label: "Cash Balance Before ($)", placeholder: balancePlaceholder, text: $model.equity, allowNegative: false)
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
    }

    @ViewBuilder
    private var balanceFooter: some View {
        cashEntryAmountFooter(errorMessage: model.withdrawalIsTooLarge ? cashWithdrawalTooLargeMessage : nil)
    }

    @ViewBuilder
    private var detailRows: some View {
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

/// Shared derivatives-entry form sections used by `EntrySheetView` and `EditEntryView`.
struct DerivativesEntryFormSection: View {
    @Bindable var model: EntryFormModel
    @Binding var showOptional: Bool
    var showValidationBanner: Bool = true
    var entrySectionHeader: String? = nil

    var body: some View {
        if showValidationBanner {
            FormValidationBanner(
                message: !showOptional ? model.collapsedOptionalValidationMessage : nil,
                actionTitle: "Expand Optional"
            ) {
                showOptional = true
            }
        }

        Section {
            DatePicker("Date", selection: $model.date, displayedComponents: .date)
            Picker("Action", selection: $model.action) {
                ForEach(model.derivativesPickerActions, id: \.self) { action in
                    Text(action.rawValue).tag(action)
                }
            }
        }

        Section {
            actionRows
        } header: {
            if let entrySectionHeader {
                Text(entrySectionHeader)
                    .foregroundStyle(.mint)
            } else {
                Text("Action")
            }
        } footer: {
            actionFooter
        }

        Section(isExpanded: $showOptional) {
            optionalRows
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

    private var amountPlaceholder: String {
        switch model.action {
        case .BUY, .SELL: "Notional / trade amount"
        case .DEPOSIT: "Deposit amount"
        case .WITHDRAW: "Withdrawal amount"
        case .FUNDING, .INTEREST, .REBATE: "+received or -paid"
        case .FEE: "Fee amount"
        case .HOLD: "Optional"
        default: "Amount"
        }
    }

    @ViewBuilder
    private var actionRows: some View {
        if model.isDerivativesTradeAction {
            NumericFieldRow(
                label: "Contracts",
                placeholder: "Number of contracts",
                text: $model.contracts,
                externalError: model.derivativesContractsValidationError,
                fallbackToFormulaValidation: false,
                quantity: true
            )
            NumericFieldRow(
                label: "Price ($)",
                placeholder: "Per contract",
                text: $model.price,
                externalError: model.derivativesPriceValidationError,
                fallbackToFormulaValidation: false,
                quantity: true
            )
            NumericFieldRow(
                label: "Amount ($)",
                placeholder: amountPlaceholder,
                text: $model.amount,
                externalError: model.derivativesAmountValidationError,
                fallbackToFormulaValidation: false
            )
            NumericFieldRow(
                label: "Fee ($)",
                placeholder: "Broker fee",
                text: $model.fee,
                sign: "-",
                externalError: model.derivativesFeeValidationError,
                fallbackToFormulaValidation: false
            )
        } else {
            NumericFieldRow(
                label: "Amount ($)",
                placeholder: amountPlaceholder,
                text: $model.amount,
                externalError: model.derivativesAmountValidationError,
                fallbackToFormulaValidation: false
            )
        }
    }

    @ViewBuilder
    private var actionFooter: some View {
        if let error = model.derivativesValidationError {
            let tier = model.derivativesValidationTier
            Label {
                Text(error)
                    .fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: tier.filledSystemImage)
                    .accessibilityHidden(true)
            }
            .foregroundStyle(tier.foregroundColor)
        } else {
            switch model.action {
            case .FUNDING, .INTEREST, .REBATE:
                Text("Positive = received, negative = paid")
            default:
                EmptyView()
            }
        }
    }

    @ViewBuilder
    private var optionalRows: some View {
        NumericFieldRow(label: "Margin Balance Override ($)", placeholder: "Optional", text: $model.cashOverride)
        NumericFieldRow(label: "Unrealized P&L ($)", placeholder: "Optional", text: $model.unrealizedPnl)
        NumericFieldRow(label: "Margin Locked ($)", placeholder: "Optional", text: $model.marginLocked)
        NumericFieldRow(label: "Liquidation Price ($)", placeholder: "Optional", text: $model.liquidationPrice, quantity: true)
        if model.features.supportsMargin {
            NumericFieldRow(label: "Margin Available ($)", text: $model.marginAvailable)
            NumericFieldRow(label: "Margin Borrowed ($)", text: $model.marginBorrowed, sign: "-")
        }
        LabeledTextFieldRow(label: "Notes", placeholder: "Optional", text: $model.notes)
    }
}

/// Shared trading-entry form sections used by Quick Entry (`QuickEntryFormContent`) and `EditEntryView`.
struct TradingEntryFormSection: View {
    @Bindable var model: EntryFormModel
    @Binding var showOptional: Bool

    var body: some View {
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
                    if !model.isEditing {
                        model.markEquityEdited()
                    }
                }
            NumericFieldRow(label: "Amount ($)", placeholder: model.action == .HOLD ? "N/A" : "Buy/sell amount", text: $model.amount, allowNegative: model.action == .HOLD)
                .disabled(model.action == .HOLD)
                .opacity(model.action == .HOLD ? 0.5 : 1)
            if !model.isEditing && model.action == .SELL {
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
            optionalRows
        } header: {
            CollapsibleSectionHeader(isExpanded: showOptional) {
                showOptional.toggle()
            } label: {
                HStack {
                    Text("Optional")
                    Spacer()
                    #if os(iOS)
                    Image(systemName: showOptional ? "chevron.up" : "chevron.down")
                        .font(.caption2).foregroundStyle(.textMuted)
                        .accessibilityHidden(true)
                    #endif
                }
            }
        }
    }

    @ViewBuilder
    private var optionalRows: some View {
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
        if model.isEditing {
            NumericFieldRow(label: "Fund Size ($)", text: $model.fundSizeText)
        } else {
            NumericFieldRow(label: "Deposit ($)", text: $model.deposit)
            NumericFieldRow(label: "Withdrawal ($)", text: $model.withdrawal, sign: "-")
        }
        LabeledTextFieldRow(label: "Notes", placeholder: "Optional", text: $model.notes)
    }
}

// MARK: - Form Number Input

/// Keyboard and text-input traits derived from `NumericFieldKind` for iOS form fields.
struct FormFieldInputTraits: Equatable, Sendable {
    enum Keyboard: Equatable, Sendable {
        case decimalPad
        case standard
    }

    enum Capitalization: Equatable, Sendable {
        case standard
        case uppercase
    }

    let keyboard: Keyboard
    let capitalization: Capitalization
    let disablesAutocorrection: Bool
}

/// What a form text field must contain to be saved.
enum NumericFieldKind: Equatable, Sendable {
    case decimal            // Double, comma or dot separator, optional leading "$"
    case nonNegativeDecimal // Non-negative Double (>= 0)
    case nonNegativeDecimalOrLegacy(String) // Non-negative Double (>= 0), or exact unchanged legacy text
    case integer            // whole number
    case boundedInteger(min: Int? = nil, max: Int? = nil)
    case text               // free text, never invalid
    case ticker             // ticker symbol text, never invalid; uppercase alphabetic keyboard without autocorrection

    static let dollarDecimals: NumericFieldKind = .boundedInteger(
        min: FundConfig.dollarDecimalsRange.lowerBound,
        max: FundConfig.dollarDecimalsRange.upperBound
    )
    static let nonNegativeDays: NumericFieldKind = .boundedInteger(min: 0, max: nil)
    static let positiveDays: NumericFieldKind = .boundedInteger(min: 1, max: nil)

    /// Keyboard and text-input traits used when presenting this field kind on iOS.
    var inputTraits: FormFieldInputTraits {
        switch self {
        case .decimal, .nonNegativeDecimal, .nonNegativeDecimalOrLegacy, .integer, .boundedInteger:
            FormFieldInputTraits(
                keyboard: .decimalPad,
                capitalization: .standard,
                disablesAutocorrection: false
            )
        case .ticker:
            FormFieldInputTraits(
                keyboard: .standard,
                capitalization: .uppercase,
                disablesAutocorrection: true
            )
        case .text:
            FormFieldInputTraits(
                keyboard: .standard,
                capitalization: .standard,
                disablesAutocorrection: false
            )
        }
    }
}

/// Parse a typed amount or percentage. Accepts a leading "$" and, in locales that use a
/// decimal comma, a single comma as the decimal point ("8,5" -> 8.5). Other commas are
/// grouping separators ("1,000" -> 1000). Returns nil for anything that is not a number,
/// including empty text, so callers never silently save 0.
func parseDecimalInput(_ text: String, locale: Locale = .current) -> Double? {
    var s = text.trimmingCharacters(in: .whitespaces)
    if s.hasPrefix("$") { s = String(s.dropFirst()).trimmingCharacters(in: .whitespaces) }
    guard !s.isEmpty else { return nil }
    if s.contains(",") {
        // Keep dot-only input valid in all locales. When both separators are
        // present, accept only complete groups before the decimal separator.
        let commaDecimal = locale.decimalSeparator == ","
        let decimal: Character = commaDecimal ? "," : "."
        let grouping: Character = commaDecimal ? "." : ","
        let parts = s.split(separator: decimal, omittingEmptySubsequences: false)
        guard parts.count <= 2, parts.count == 1 || !parts[1].contains(grouping) else { return nil }
        let groups = parts[0].split(separator: grouping, omittingEmptySubsequences: false)
        if groups.count > 1 {
            let first = groups[0]
            let digits = first.first == "-" || first.first == "+" ? first.dropFirst() : first
            guard (1...3).contains(digits.count), digits.allSatisfy(\.isNumber),
                  groups.dropFirst().allSatisfy({ $0.count == 3 && $0.allSatisfy(\.isNumber) }) else { return nil }
        }
        s = groups.joined() + (parts.count == 2 ? "." + parts[1] : "")
    }
    guard let value = Double(s), value.isFinite else { return nil }
    return value
}

func parseIntegerInput(_ text: String) -> Int? {
    Int(text.trimmingCharacters(in: .whitespaces))
}

/// Inline validation error for a numeric form field.
/// Returns `nil` when the field is blank (documented defaults apply) or satisfies `kind`.
func numericInputValidationError(_ text: String, kind: NumericFieldKind, locale: Locale = .current) -> String? {
    let trimmed = text.trimmingCharacters(in: .whitespaces)
    if trimmed.isEmpty { return nil }
    switch kind {
    case .decimal:
        return parseDecimalInput(trimmed, locale: locale) != nil ? nil : "Not a number"
    case .nonNegativeDecimal:
        guard let value = parseDecimalInput(trimmed, locale: locale) else { return "Not a number" }
        return value >= 0 ? nil : "Must be 0 or greater"
    case .nonNegativeDecimalOrLegacy(let legacyText):
        if text == legacyText { return nil }
        guard let value = parseDecimalInput(trimmed, locale: locale) else { return "Not a number" }
        return value >= 0 ? nil : "Must be 0 or greater"
    case .integer:
        return parseIntegerInput(trimmed) != nil ? nil : "Not a number"
    case .boundedInteger(let min, let max):
        guard let value = parseIntegerInput(trimmed) else { return "Not a number" }
        if let min, let max, !(min...max).contains(value) {
            return "Enter a whole number from \(min) to \(max)"
        }
        if let min, value < min {
            return "Must be at least \(min)"
        }
        if let max, value > max {
            return "Must be at most \(max)"
        }
        return nil
    case .text, .ticker:
        return nil
    }
}

/// True when the field is blank (the documented default applies) or readable as `kind`.
func isValidNumericInput(_ text: String, kind: NumericFieldKind, locale: Locale = .current) -> Bool {
    numericInputValidationError(text, kind: kind, locale: locale) == nil
}

/// Inline validation reason for fund platform and ticker, shared by create and edit forms.
/// Returns nil when both values are present and form a safe file-backed fund identifier.
func fundIdentityValidationError(platform: String, ticker: String) -> String? {
    let cleanPlatform = platform.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
    let cleanTicker = ticker.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
    if cleanPlatform.isEmpty && cleanTicker.isEmpty {
        return "Enter a platform and ticker."
    }
    if cleanPlatform.isEmpty {
        return "Platform is required."
    }
    if cleanTicker.isEmpty {
        return "Ticker is required."
    }
    if !FundStore.isSafeFundID("\(cleanPlatform)-\(cleanTicker)") {
        return "Platform and ticker cannot contain slashes (/, \\) or null characters."
    }
    return nil
}

/// VoiceOver accessibility hint for a fund identity field (Platform or Ticker), shared by create and edit forms.
func fundIdentityFieldAccessibilityHint(fieldName: String, value: String) -> String {
    let clean = value.trimmingCharacters(in: .whitespacesAndNewlines)
    if clean.isEmpty { return "\(fieldName) is required." }
    if !FundStore.isSafeFundID(clean) {
        return "\(fieldName) cannot contain slashes or null characters."
    }
    return ""
}

/// Represents a validation problem on an inactive form tab so the active tab can summarize it
/// and offer a quick jump action (WCAG 2.2 SC 3.3.1).
struct TabValidationIssue: Identifiable, Equatable {
    let tabIndex: Int
    let tabName: String
    let message: String

    var id: String { "\(tabIndex)-\(message)" }
}

/// Shared two-tier validation presentation tone for form feedback.
/// - `guidance` (Tier 1): calm neutral guidance (`info.circle`, `.textSecondary`) for untouched blank required fields.
/// - `error` (Tier 2): destructive error styling (`exclamationmark.triangle`, `.destructiveText`) for invalid input,
///   conflicts, or required fields left blank after user interaction.
enum FormValidationTier: Equatable, Sendable {
    case guidance
    case error

    static func resolve(
        isBlank: Bool,
        hasInteracted: Bool,
        isConflictOrInvalidFormat: Bool = false
    ) -> FormValidationTier {
        if isConflictOrInvalidFormat || !isBlank || hasInteracted {
            return .error
        }
        return .guidance
    }

    var systemImage: String {
        switch self {
        case .guidance: "info.circle"
        case .error: "exclamationmark.triangle"
        }
    }

    var filledSystemImage: String {
        switch self {
        case .guidance: "info.circle"
        case .error: "exclamationmark.triangle.fill"
        }
    }

    var foregroundColor: Color {
        switch self {
        case .guidance: .textSecondary
        case .error: .destructiveText
        }
    }
}

/// A single item shown inside `FormValidationBanner` with an optional inline recovery action.
struct FormValidationBannerItem: Identifiable, Equatable {
    let id: String
    let message: String
    let actionTitle: String?
    let actionIndex: Int

    init(id: String, message: String, actionTitle: String? = nil, actionIndex: Int = 0) {
        self.id = id
        self.message = message
        self.actionTitle = actionTitle
        self.actionIndex = actionIndex
    }
}

/// Inline validation summary banner rendered when an inactive tab, collapsed section, or form card has errors.
struct FormValidationBanner: View {
    enum Style: Equatable, Sendable {
        case section
        case card
    }

    let items: [FormValidationBannerItem]
    let style: Style
    let announceChanges: Bool
    let onAction: (Int) -> Void

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    init(
        items: [FormValidationBannerItem],
        style: Style = .section,
        announceChanges: Bool = true,
        onAction: @escaping (Int) -> Void = { _ in }
    ) {
        self.items = items
        self.style = style
        self.announceChanges = announceChanges
        self.onAction = onAction
    }

    init(
        issues: [TabValidationIssue],
        style: Style = .section,
        announceChanges: Bool = true,
        onSelectTab: @escaping (Int) -> Void
    ) {
        self.items = issues.map {
            FormValidationBannerItem(
                id: $0.id,
                message: $0.message,
                actionTitle: "Go to \($0.tabName)",
                actionIndex: $0.tabIndex
            )
        }
        self.style = style
        self.announceChanges = announceChanges
        self.onAction = onSelectTab
    }

    init(
        message: String?,
        actionTitle: String,
        style: Style = .section,
        announceChanges: Bool = true,
        onAction: @escaping () -> Void
    ) {
        if let message, !message.isEmpty {
            self.items = [
                FormValidationBannerItem(
                    id: message,
                    message: message,
                    actionTitle: actionTitle,
                    actionIndex: 0
                )
            ]
        } else {
            self.items = []
        }
        self.style = style
        self.announceChanges = announceChanges
        self.onAction = { _ in onAction() }
    }

    init(messages: [String], style: Style = .section, announceChanges: Bool = true) {
        self.items = messages
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .enumerated()
            .map { index, message in
                FormValidationBannerItem(
                    id: "\(index)-\(message)",
                    message: message,
                    actionTitle: nil,
                    actionIndex: index
                )
            }
        self.style = style
        self.announceChanges = announceChanges
        self.onAction = { _ in }
    }

    var announcementMessage: String? {
        guard announceChanges else { return nil }
        let messages = items
            .map { $0.message.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !messages.isEmpty else { return nil }
        return messages.joined(separator: " ")
    }

    private var bannerRows: some View {
        let isAccessibility = dynamicTypeSize.isAccessibilitySize
        VStack(alignment: .leading, spacing: 8) {
            ForEach(items) { item in
                AdaptiveStack(
                    horizontalAlignment: .leading,
                    verticalAlignment: .center,
                    spacing: 8
                ) {
                    Label {
                        Text(item.message)
                            .fixedSize(horizontal: false, vertical: true)
                    } icon: {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .accessibilityHidden(true)
                    }
                    .font(.callout)
                    .foregroundStyle(.destructiveText)
                    if let actionTitle = item.actionTitle, !actionTitle.isEmpty {
                        if !isAccessibility {
                            Spacer(minLength: 8)
                        }
                        Button(actionTitle) {
                            onAction(item.actionIndex)
                        }
                        .font(.callout.weight(.semibold))
                        .buttonStyle(.accessiblePlain)
                        .foregroundStyle(Color.mint)
                    }
                }
            }
        }
    }

    var body: some View {
        if !items.isEmpty {
            switch style {
            case .section:
                Section {
                    bannerRows
                        .padding(.vertical, 2)
                        .debouncedErrorAnnouncement(announcementMessage, announceInitial: announceChanges)
                }
            case .card:
                bannerRows
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.bgCard)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .stroke(Color.destructiveText.opacity(0.45), lineWidth: 1)
                    }
                    .debouncedErrorAnnouncement(announcementMessage, announceInitial: announceChanges)
            }
        }
    }
}

/// A text field row with a persistent visible leading label so field cues remain visible
/// after text entry on iOS and macOS (WCAG 2.2 SC 3.3.2).
struct LabeledTextFieldRow: View {
    let label: String
    var placeholder: String = ""
    @Binding var text: String
    var accessibilityHint: String = ""
    var disableAutocorrection: Bool = false
    var disableAutoCapitalization: Bool = false

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let isAccessibility = dynamicTypeSize.isAccessibilitySize
        AdaptiveStack(
            horizontalAlignment: .leading,
            verticalAlignment: .center,
            horizontalSpacing: nil,
            verticalSpacing: 4
        ) {
            Text(label)
                .foregroundStyle(.textPrimary)
                .lineLimit(isAccessibility ? nil : 1)
                .fixedSize(horizontal: !isAccessibility, vertical: isAccessibility)
                .accessibilityHidden(true)
            if !isAccessibility {
                Spacer()
            }
            textField
                .multilineTextAlignment(isAccessibility ? .leading : .trailing)
                .accessibilityLabel(label)
                .accessibilityHint(accessibilityHint)
                #if os(macOS)
                .frame(maxWidth: isAccessibility ? .infinity : 200)
                .textFieldStyle(.roundedBorder)
                #endif
        }
    }

    @ViewBuilder
    private var textField: some View {
        if disableAutoCapitalization {
            TextField("", text: $text, prompt: Text(placeholder).foregroundStyle(.placeholderText))
                .autocorrectionDisabled(disableAutocorrection)
                .noAutoCapitalization()
        } else {
            TextField("", text: $text, prompt: Text(placeholder).foregroundStyle(.placeholderText))
                .autocorrectionDisabled(disableAutocorrection)
        }
    }
}

/// Shared tab-level validation state for segmented fund forms (`CreateFundView`, `EditFundView`).
/// Surfaces an indicator on inactive tabs that contain invalid fields so disabled primary buttons
/// are always explained.
struct FormTabValidation: Equatable, Sendable {
    let invalidTabs: Set<Int>

    var hasErrors: Bool { !invalidTabs.isEmpty }

    func hasError(inTab tab: Int) -> Bool {
        invalidTabs.contains(tab)
    }

    /// Title for a segmented tab, appending an error marker when an inactive tab has invalid fields.
    func tabTitle(_ title: String, tab: Int, selectedTab: Int) -> String {
        tab != selectedTab && hasError(inTab: tab) ? "\(title) (!)" : title
    }

    static func validate(
        tabs: [Int: [(String, NumericFieldKind)]],
        extraInvalidTabs: Set<Int> = [],
        locale: Locale = .current
    ) -> FormTabValidation {
        var invalid = extraInvalidTabs
        for (tab, checks) in tabs where !checks.allSatisfy({ isValidNumericInput($0.0, kind: $0.1, locale: locale) }) {
            invalid.insert(tab)
        }
        return FormTabValidation(invalidTabs: invalid)
    }
}

/// Strip a redundant leading minus sign on plain numbers when a field already displays
/// a fixed sign prefix (e.g. Fee, Expense, Margin Borrowed, Withdrawal), while preserving
/// subtraction operators and formulas (e.g. "10-2", "=10-2", "-10+20").
func sanitizeSignedFieldInput(_ input: String, sign: String?) -> String {
    guard sign != nil else { return input }
    let trimmed = input.trimmingCharacters(in: .whitespaces)
    guard trimmed.hasPrefix("-"), !isFormula(trimmed) else { return input }
    if let dashIndex = input.firstIndex(of: "-") {
        var result = input
        result.remove(at: dashIndex)
        return result
    }
    return input
}

/// Inline validation error for a formula numeric field.
/// Returns `nil` when blank or valid (and non-negative when `allowNegative` is `false`).
func formulaInputValidationError(
    _ input: String,
    allowNegative: Bool = true,
    negativeMessage: String = "Cannot be negative",
    locale: Locale = .current
) -> String? {
    let trimmed = input.trimmingCharacters(in: .whitespaces)
    if trimmed.isEmpty { return nil }
    guard isValidFormulaInput(trimmed, locale: locale) else { return "Check number" }
    if !allowNegative && parseFormulaValue(trimmed, locale: locale) < 0 {
        return negativeMessage
    }
    return nil
}

/// True when the field is blank or parses as a valid non-negative formula.
func isValidNonNegativeFormulaInput(_ input: String, locale: Locale = .current) -> Bool {
    formulaInputValidationError(input, allowNegative: false, locale: locale) == nil
}

/// Per-step formula validation for `GuidedAddEntryContent`.
/// Steps 1 and 2 validate only the active step's fields; Step 3 validates all fields before saving.
func guidedStepNumbersAreValid(
    step: Int,
    equityInput: EquityInputMethod,
    enteredEquity: String,
    sharesForDca: String,
    actualAmount: String,
    actualShares: String,
    equityBeforeOverride: String,
    equityAfterOverride: String,
    dividend: String,
    marginAvailable: String,
    marginBorrowed: String,
    cashInterest: String,
    fee: String,
    isCash: Bool = false,
    action: FundAction = .BUY,
    locale: Locale = .current
) -> Bool {
    switch step {
    case 1:
        switch equityInput {
        case .direct:
            return isValidNonNegativeFormulaInput(enteredEquity, locale: locale)
        case .shares_price:
            return isValidNonNegativeFormulaInput(sharesForDca, locale: locale)
        }
    case 2:
        guard action != .HOLD else { return true }
        if isCash {
            return isValidFormulaInput(actualAmount, locale: locale)
        }
        if !isValidNonNegativeFormulaInput(actualAmount, locale: locale) {
            return false
        }
        if equityInput == .shares_price && !isValidFormulaInput(actualShares, locale: locale) {
            return false
        }
        return true
    default:
        var syntaxFields = [
            enteredEquity, sharesForDca,
            equityBeforeOverride,
            dividend, marginAvailable, marginBorrowed, cashInterest, fee,
        ]
        if action != .HOLD {
            syntaxFields += [actualAmount, actualShares, equityAfterOverride]
        }
        guard syntaxFields.allSatisfy({ isValidFormulaInput($0, locale: locale) }) else {
            return false
        }
        guard isValidNonNegativeFormulaInput(enteredEquity, locale: locale),
              isValidNonNegativeFormulaInput(equityBeforeOverride, locale: locale) else {
            return false
        }
        if action != .HOLD && !isValidNonNegativeFormulaInput(equityAfterOverride, locale: locale) {
            return false
        }
        if !isCash && action != .HOLD && !isValidNonNegativeFormulaInput(actualAmount, locale: locale) {
            return false
        }
        return true
    }
}

/// Max threshold is stored as a negative fraction (-0.25) but entered as a loss size (25).
func maxThresholdDisplay(stored: Double?) -> String {
    formatTrimmedDecimal(abs(stored ?? 0) * 100)
}

func maxThresholdStored(entered: String) -> Double {
    -abs(parseDecimalInput(entered) ?? 0) / 100
}

/// Format a stored decimal Cash APY rate (e.g. `0.044`) as a percentage string (`"4.4"`).
/// Preserves negative legacy rates without clamping and returns `""` when `stored` is `nil`.
func cashApyDisplay(stored: Double?) -> String {
    guard let stored else { return "" }
    let pct = stored == 0 ? 0 : stored * 100
    return formatTrimmedDecimal(pct)
}

// MARK: - Number Formatting for Text Fields

/// Format a currency Double for display in text fields — clean, no precision artifacts.
/// Returns "" for 0 (treats zero as empty).
func cleanNum(_ val: Double, decimals: Int = 2) -> String {
    guard val.isFinite, val != 0 else { return "" }
    let d = FundConfig.clampedDollarDecimals(decimals)
    let rounded = roundedCurrency(val, decimals: d)
    guard rounded.isFinite, rounded != 0 else { return "" }
    if d == 0 || rounded == rounded.rounded(.down) {
        return String(format: "%.0f", rounded)
    }
    if d == 2 {
        return String(format: "%.2f", rounded)
    }
    return formatTrimmedDecimal(rounded, maxDecimals: d)
}
func cleanNum(_ val: Double?, decimals: Int = 2) -> String {
    val.map { cleanNum($0, decimals: decimals) } ?? ""
}

/// Format a quantity (shares/contracts) — up to 8 decimals, trailing zeros stripped.
func cleanShares(_ val: Double?) -> String {
    guard let v = val, v != 0 else { return "" }
    return formatTrimmedDecimal(v)
}

// MARK: - DCA Form Helpers

/// A labeled text field with an info tip tooltip. Shows an inline validation message under the
/// field when its text doesn't satisfy `kind`; the form's Save stays disabled until fixed.
@MainActor @ViewBuilder
func dcaTipField(_ label: String, tip: String, text: Binding<String>, placeholder: String = "0", kind: NumericFieldKind = .decimal) -> some View {
    fundFormTipField(label, tip: tip, text: text, placeholder: placeholder, kind: kind, style: .grouped)
}

/// A labeled toggle with an info tip tooltip rendered as independent sibling controls.
@MainActor @ViewBuilder
func dcaTipToggle(_ label: String, tip: String, isOn: Binding<Bool>) -> some View {
    HStack {
        InfoTipLabel(label: label, tip: tip)
        Spacer()
        Toggle("", isOn: isOn)
            .labelsHidden()
            .accessibilityLabel(label)
    }
}
