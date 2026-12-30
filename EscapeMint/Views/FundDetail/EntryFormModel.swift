import Foundation
import Observation

/// Presentation layout for creating a new entry inside the unified entry sheet.
enum EntryFormLayout: Equatable {
    case guided
    case quick
}

/// Shared state, validation, live recommendation, and entry-building logic used by
/// Guided create, Quick create, and Edit entry forms.
@MainActor @Observable
final class EntryFormModel {
    enum Mode: Equatable {
        case create
        case edit(original: FundEntry, index: Int)

        var isEditing: Bool {
            if case .edit = self { return true }
            return false
        }
    }

    // MARK: - Immutable Fund Context

    let fundId: String
    let platform: String
    let ticker: String
    let fundType: FundType
    let fundConfig: FundConfig
    let existingEntries: [FundEntry]
    let externalCashAvailable: Double?
    let mode: Mode

    // MARK: - Shared Form Fields

    var layout: EntryFormLayout
    var step: Int = 1
    var date: Date = Date()
    var action: FundAction = .BUY

    /// Actions supported by `DerivativesAccumulator.apply` in canonical order.
    static let derivativesActions: [FundAction] = [
        .BUY, .SELL, .DEPOSIT, .WITHDRAW, .FUNDING, .INTEREST, .REBATE, .FEE,
    ]

    /// Actions offered in the derivatives action picker.
    /// Create mode exposes the 8 canonical `DerivativesAccumulator` actions; edit mode also
    /// includes `.HOLD` (or any legacy non-derivatives action) when editing an existing
    /// balance-only snapshot so the picker has a valid tag and note-only edits preserve it.
    var derivativesPickerActions: [FundAction] {
        guard case .edit(let original, _) = mode else { return Self.derivativesActions }
        let seededAction = original.action ?? .HOLD
        if Self.derivativesActions.contains(seededAction) {
            return Self.derivativesActions
        }
        return [seededAction] + Self.derivativesActions
    }

    /// Required Futures input fields tracked for two-tier validation presentation.
    enum DerivativesRequiredField: Hashable, Sendable {
        case contracts
        case price
        case amount
        case fee
    }

    /// Pre-action equity (trading funds) or pre-action cash balance (cash funds).
    var equity: String = ""
    /// Unsigned trade/cash amount in trading & Guided cash layouts; signed (`+` deposit, `-` withdraw)
    /// in Quick & Edit cash layouts; signed for derivatives `FUNDING`/`INTEREST`/`REBATE`.
    var amount: String = "" {
        didSet {
            if amount != oldValue {
                recordDerivativesFieldInteraction(.amount)
            }
        }
    }
    var shares: String = ""
    var contracts: String = "" {
        didSet {
            if contracts != oldValue {
                recordDerivativesFieldInteraction(.contracts)
            }
        }
    }
    var price: String = "" {
        didSet {
            if price != oldValue {
                recordDerivativesFieldInteraction(.price)
            }
        }
    }

    /// Guided Step 1 shares-price input.
    var sharesForDca: String = ""
    var preliminaryDcaAmount: Double = 0

    /// Marks a trading SELL as a full position exit.
    var exitedPosition: Bool = false
    var userTouchedExit: Bool = false

    /// Guided Step 3 editable post-action equity/balance.
    var equityAfter: String = ""

    /// Trading cash movement fields (appended to notes via `cashMovementNote` on save).
    var deposit: String = ""
    var withdrawal: String = ""

    /// Optional fields shared across Guided, Quick, and Edit flows.
    var dividend: String = ""
    var cashInterest: String = ""
    var fee: String = "" {
        didSet {
            if fee != oldValue {
                recordDerivativesFieldInteraction(.fee)
            }
        }
    }
    var marginAvailable: String = ""
    var marginBorrowed: String = ""
    /// Optional derivatives override fields.
    var cashOverride: String = ""
    var unrealizedPnl: String = ""
    var marginLocked: String = ""
    var liquidationPrice: String = ""
    /// Only used in Edit mode for trading funds (never rendered or read during create).
    var fundSizeText: String = ""
    var notes: String = ""

    // MARK: - Recommendation & Seeding Bookkeeping

    private(set) var liveRecommendation: Recommendation? = nil
    private var seededEquity: Double? = nil
    private var seededShares: String = ""
    private var didSeedStep2: Bool = false
    private var userEditedEquity: Bool = false
    private(set) var touchedDerivativesFields: Set<DerivativesRequiredField> = []

    private func recordDerivativesFieldInteraction(_ field: DerivativesRequiredField) {
        guard isDerivatives, baselineSnapshot != nil, !touchedDerivativesFields.contains(field) else { return }
        touchedDerivativesFields.insert(field)
    }
    @ObservationIgnored private var cachedBaseFundState: (asOfDate: String, state: FundState)? = nil
    @ObservationIgnored var todayDateProvider: () -> String = todayString

    var cachedBaseFundStateDate: String? {
        cachedBaseFundState?.asOfDate
    }

    struct FormSnapshot: Equatable {
        var date: String
        var action: FundAction
        var equity: String
        var amount: String
        var shares: String
        var contracts: String
        var price: String
        var sharesForDca: String
        var exitedPosition: Bool
        var deposit: String
        var withdrawal: String
        var dividend: String
        var cashInterest: String
        var fee: String
        var marginAvailable: String
        var marginBorrowed: String
        var cashOverride: String
        var unrealizedPnl: String
        var marginLocked: String
        var liquidationPrice: String
        var fundSizeText: String
        var notes: String
    }

    private var baselineSnapshot: FormSnapshot? = nil

    var currentSnapshot: FormSnapshot {
        FormSnapshot(
            date: isoDateFormatter.string(from: date),
            action: action,
            equity: equity,
            amount: amount,
            shares: shares,
            contracts: contracts,
            price: price,
            sharesForDca: sharesForDca,
            exitedPosition: exitedPosition,
            deposit: deposit,
            withdrawal: withdrawal,
            dividend: dividend,
            cashInterest: cashInterest,
            fee: fee,
            marginAvailable: marginAvailable,
            marginBorrowed: marginBorrowed,
            cashOverride: cashOverride,
            unrealizedPnl: unrealizedPnl,
            marginLocked: marginLocked,
            liquidationPrice: liquidationPrice,
            fundSizeText: fundSizeText,
            notes: notes
        )
    }

    var isDirty: Bool {
        guard let baselineSnapshot else { return false }
        return currentSnapshot != baselineSnapshot
    }

    // MARK: - Initializers

    init(
        fundId: String,
        platform: String,
        ticker: String,
        fundType: FundType,
        fundConfig: FundConfig,
        existingEntries: [FundEntry],
        externalCashAvailable: Double? = nil,
        mode: Mode,
        layout: EntryFormLayout = .guided
    ) {
        self.fundId = fundId
        self.platform = platform
        self.ticker = ticker
        self.fundType = fundType
        self.fundConfig = fundConfig
        self.existingEntries = existingEntries
        self.externalCashAvailable = externalCashAvailable
        self.mode = mode
        self.layout = layout

        switch mode {
        case .create:
            seedForCreate()
        case .edit(let original, _):
            seedForEdit(original)
            restoreFormulas(from: original)
        }
        baselineSnapshot = currentSnapshot
    }

    static func forCreate(
        fund: FundData,
        externalCashAvailable: Double? = nil,
        startInQuickLayout: Bool = false
    ) -> EntryFormModel {
        let fundType = fund.config.fund_type ?? .stock
        return EntryFormModel(
            fundId: fund.id,
            platform: fund.platform,
            ticker: fund.ticker,
            fundType: fundType,
            fundConfig: fund.config,
            existingEntries: fund.entries,
            externalCashAvailable: externalCashAvailable,
            mode: .create,
            layout: (startInQuickLayout || fundType == .derivatives) ? .quick : .guided
        )
    }

    static func forEdit(
        entry: FundEntry,
        entryIndex: Int,
        fundId: String,
        fundType: FundType,
        fundConfig: FundConfig,
        existingEntries: [FundEntry] = [],
        platform: String = "",
        ticker: String = ""
    ) -> EntryFormModel {
        EntryFormModel(
            fundId: fundId,
            platform: platform,
            ticker: ticker,
            fundType: fundType,
            fundConfig: fundConfig,
            existingEntries: existingEntries,
            externalCashAvailable: nil,
            mode: .edit(original: entry, index: entryIndex),
            layout: .quick
        )
    }

    // MARK: - Derived Properties

    var isCash: Bool { isCashFund(fundType) }
    var isDerivatives: Bool { fundType == .derivatives }
    var isDerivativesTradeAction: Bool { isDerivatives && (action == .BUY || action == .SELL) }
    var features: FundTypeFeatures { getFeatures(fundType) }
    var dd: Int { fundConfig.dollarDec }
    var equityInput: EquityInputMethod { fundConfig.effectiveEquityInput }
    var isEditing: Bool { mode.isEditing }

    var fundSnapshot: FundData {
        FundData(platform: platform, ticker: ticker, config: fundConfig, entries: existingEntries)
    }

    /// Derived current price in shares-price mode: preliminary DCA / sharesForDca.
    var derivedPrice: Double {
        let s = parseFormulaValue(sharesForDca)
        guard s > 0, preliminaryDcaAmount > 0 else { return 0 }
        return preliminaryDcaAmount / s
    }

    /// Cumulative shares held before a new entry on `date`.
    var cumulativeSharesHeld: Double {
        cumulativeSharesForNewEntry(
            entries: existingEntries,
            on: isoDateFormatter.string(from: date)
        )
    }

    /// Single source of truth for "this entry fully closes the position."
    var isFullExit: Bool {
        exitedPosition && action == .SELL && !isCash && !isDerivatives
    }

    // MARK: - Field Activation

    /// Shared field-activation rules used by both validation and entry builders so hidden
    /// or unsupported fields never silently block Save, override active inputs, or clobber
    /// existing values on edit.
    private var isAmountActive: Bool {
        if isCash {
            return isEditing || layout == .quick || action != .HOLD
        }
        if isDerivatives {
            return true
        }
        return action != .HOLD
    }
    private var isMarginActive: Bool { features.supportsMargin }
    private var isContractsActive: Bool { isDerivativesTradeAction }
    private var isSharesActive: Bool { !isCash && !isDerivatives && features.supportsShares }
    private var isActualSharesActive: Bool {
        guard isSharesActive else { return false }
        if !isEditing && layout == .guided {
            return action != .HOLD
        }
        return true
    }
    private var isPriceActive: Bool {
        if isDerivatives { return isDerivativesTradeAction }
        return isSharesActive && (isEditing || layout == .quick)
    }
    private var isFeeActive: Bool {
        if isDerivatives { return isDerivativesTradeAction }
        return true
    }
    private var isDividendActive: Bool { !isCash && !isDerivatives && features.supportsDividends }
    private var isCashInterestActive: Bool { isCash }
    private var isFundSizeActive: Bool { !isCash && !isDerivatives && isEditing }
    private var isCashMovementActive: Bool { !isCash && !isDerivatives && !isEditing }
    private var isEquityAfterActive: Bool { !isDerivatives && !isEditing && layout == .guided && action != .HOLD }
    private var isSharesForDcaActive: Bool { !isCash && !isDerivatives && !isEditing && layout == .guided && equityInput == .shares_price }

    /// Pre-action equity (or cash balance) derived from the active inputs.
    var currentEquity: Double {
        if isSharesForDcaActive && !userEditedEquity {
            return max(0, cumulativeSharesHeld * derivedPrice)
        }
        return max(0, parseFormulaValue(equity))
    }

    /// Signed cash movement for cash funds: positive = deposit, negative = withdrawal.
    var cashChange: Double {
        cashChange(forAmountText: amount)
    }

    private func cashChange(forAmountText amountText: String) -> Double {
        let raw = parseFormulaValue(amountText)
        if !isEditing && layout == .guided {
            let mag = abs(raw)
            switch action {
            case .DEPOSIT: return mag
            case .WITHDRAW: return -mag
            default: return 0
            }
        }
        return raw
    }

    /// Validated cash balance entry using the shared `cashBalanceEntry` engine rule.
    /// Returns `nil` when a withdrawal exceeds the pre-action cash balance.
    var validatedCashEntry: FundEntry? {
        validatedCashEntry(amountOverride: nil)
    }

    func validatedCashEntry(amountOverride: String?) -> FundEntry? {
        guard isCash else { return nil }
        let amtText = amountOverride ?? amount
        return cashBalanceEntry(
            date: isoDateFormatter.string(from: date),
            startingBalance: max(0, parseFormulaValue(equity)),
            change: cashChange(forAmountText: amtText),
            decimals: dd
        )
    }

    /// Post-action cash balance if the current cash inputs are valid, or `nil` if overdrawn or negative balance.
    var projectedCashBalanceAfter: Double? {
        guard equityValidationError == nil else { return nil }
        return validatedCashEntry?.cashFundBalance
    }

    var withdrawalIsTooLarge: Bool {
        isCash && validatedCashEntry == nil
    }

    /// Inline validation error for pre-action equity (trading) or starting balance (cash).
    var equityValidationError: String? {
        guard !isDerivatives else { return nil }
        return formulaInputValidationError(equity, allowNegative: false)
    }

    /// Inline validation error for trading `amount` when `action != .HOLD`.
    /// Cash and derivatives funds have their own signed-amount rules; trading `HOLD` disables `Amount ($)` so stale text never blocks Save.
    var tradeAmountValidationError: String? {
        guard !isCash, !isDerivatives, action != .HOLD else { return nil }
        return formulaInputValidationError(amount, allowNegative: false)
    }

    /// Inline validation error for Guided Step 3 `equityAfter` when `action != .HOLD`.
    var equityAfterValidationError: String? {
        guard isEquityAfterActive, action != .HOLD else { return nil }
        return formulaInputValidationError(equityAfter, allowNegative: false)
    }

    /// Step 2 inline error message for `BigDollarInput` in Guided mode.
    var step2AmountValidationError: String? {
        guard !isCash, !isDerivatives, action != .HOLD else { return nil }
        let trimmed = amount.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty { return nil }
        if !isValidFormulaInput(trimmed) {
            return "Enter a valid amount to continue."
        }
        if parseFormulaValue(trimmed) < 0 {
            return "Trade amount cannot be negative."
        }
        return nil
    }

    var numbersAreValid: Bool {
        activeNumericFields.allSatisfy { isValidFormulaInput($0) }
            && equityValidationError == nil
            && tradeAmountValidationError == nil
            && equityAfterValidationError == nil
    }

    /// Only validates fields currently active for the form's `mode`, `layout`, `action`, `isCash`,
    /// `isDerivatives`, `equityInput`, and `features` so hidden or disabled fields never silently disable Save.
    private var activeNumericFields: [String] {
        if isDerivatives {
            var fields = [amount, cashOverride, unrealizedPnl, marginLocked, liquidationPrice]
            if isContractsActive {
                fields.append(contracts)
            }
            if isPriceActive {
                fields.append(price)
            }
            if isFeeActive {
                fields.append(fee)
            }
            if isMarginActive {
                fields += [marginAvailable, marginBorrowed]
            }
            return fields
        }

        var fields = [equity, fee]
        if isAmountActive {
            fields.append(amount)
        }
        if isMarginActive {
            fields += [marginAvailable, marginBorrowed]
        }
        if isCashInterestActive {
            fields.append(cashInterest)
        }
        if isActualSharesActive {
            fields.append(shares)
        }
        if isPriceActive {
            fields.append(price)
        }
        if isDividendActive {
            fields.append(dividend)
        }
        if isFundSizeActive {
            fields.append(fundSizeText)
        }
        if isCashMovementActive {
            fields += [deposit, withdrawal]
        }
        if isEquityAfterActive {
            fields.append(equityAfter)
        }
        if isSharesForDcaActive {
            fields.append(sharesForDca)
        }
        return fields
    }

    /// Field labels inside the collapsible `Optional` section that currently contain invalid input.
    var invalidOptionalFieldNames: [String] {
        var checks: [(String, String)] = []
        if isCash {
            guard isEditing else { return [] }
            if isCashInterestActive {
                checks.append(("Interest Earned ($)", cashInterest))
            }
            checks.append(("Fee ($)", fee))
            if isMarginActive {
                checks.append(("Margin Available ($)", marginAvailable))
                checks.append(("Margin Borrowed ($)", marginBorrowed))
            }
        } else if isDerivatives {
            checks.append(("Margin Balance Override ($)", cashOverride))
            checks.append(("Unrealized P&L ($)", unrealizedPnl))
            checks.append(("Margin Locked ($)", marginLocked))
            checks.append(("Liquidation Price ($)", liquidationPrice))
            if isMarginActive {
                checks.append(("Margin Available ($)", marginAvailable))
                checks.append(("Margin Borrowed ($)", marginBorrowed))
            }
        } else {
            if isSharesActive {
                checks.append(("Shares/Units", shares))
            }
            if isPriceActive {
                checks.append(("Price ($)", price))
            }
            if isDividendActive {
                checks.append(("Dividend ($)", dividend))
            }
            checks.append(("Fee ($)", fee))
            if isMarginActive {
                checks.append(("Margin Available ($)", marginAvailable))
                checks.append(("Margin Borrowed ($)", marginBorrowed))
            }
            if isFundSizeActive {
                checks.append(("Fund Size ($)", fundSizeText))
            }
            if isCashMovementActive {
                checks.append(("Deposit ($)", deposit))
                checks.append(("Withdrawal ($)", withdrawal))
            }
        }
        return checks.compactMap { isValidFormulaInput($0.1) ? nil : $0.0 }
    }

    /// Validation summary message surfaced when the `Optional` section is collapsed with errors.
    var collapsedOptionalValidationMessage: String? {
        let invalid = invalidOptionalFieldNames
        guard !invalid.isEmpty else { return nil }
        return "Optional section has invalid values: \(invalid.joined(separator: ", "))."
    }

    var currentStepNumbersValid: Bool {
        guidedStepNumbersAreValid(
            step: step,
            equityInput: equityInput,
            enteredEquity: equity,
            sharesForDca: sharesForDca,
            actualAmount: amount,
            actualShares: shares,
            equityBeforeOverride: equity,
            equityAfterOverride: equityAfter,
            dividend: dividend,
            marginAvailable: marginAvailable,
            marginBorrowed: marginBorrowed,
            cashInterest: cashInterest,
            fee: fee,
            isCash: isCash,
            action: action
        )
    }

    private struct DerivativesValidationContext {
        let enforceAll: Bool
        let amountChanged: Bool
        let contractsChanged: Bool
        let priceChanged: Bool
        let feeChanged: Bool
    }

    private func derivativesValidationContext(amountOverride: String?) -> DerivativesValidationContext {
        let rawAmtText = amountOverride ?? amount
        if case .edit = mode, let baseline = baselineSnapshot {
            let actionChanged = action != baseline.action
            return DerivativesValidationContext(
                enforceAll: actionChanged,
                amountChanged: actionChanged || rawAmtText != baseline.amount,
                contractsChanged: actionChanged || contracts != baseline.contracts,
                priceChanged: actionChanged || price != baseline.price,
                feeChanged: actionChanged || fee != baseline.fee
            )
        }
        return DerivativesValidationContext(
            enforceAll: true,
            amountChanged: true,
            contractsChanged: true,
            priceChanged: true,
            feeChanged: true
        )
    }

    /// Per-field inline validation error for derivatives `Contracts` (`nil` when blank or valid).
    var derivativesContractsValidationError: String? {
        guard isDerivatives, isDerivativesTradeAction else { return nil }
        let context = derivativesValidationContext(amountOverride: nil)
        guard context.enforceAll || context.contractsChanged else { return nil }
        let trimmed = contracts.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return nil }
        guard isValidFormulaInput(trimmed) else { return "Check number" }
        return parseFormulaValue(trimmed) > 0 ? nil : "Must be greater than 0"
    }

    /// Per-field inline validation error for derivatives `Price ($)` (`nil` when blank or valid).
    var derivativesPriceValidationError: String? {
        guard isDerivatives, isDerivativesTradeAction else { return nil }
        let context = derivativesValidationContext(amountOverride: nil)
        guard context.enforceAll || context.priceChanged else { return nil }
        let trimmed = price.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return nil }
        guard isValidFormulaInput(trimmed) else { return "Check number" }
        return parseFormulaValue(trimmed) > 0 ? nil : "Must be greater than 0"
    }

    /// Per-field inline validation error for derivatives `Amount ($)` (`nil` when blank or valid).
    var derivativesAmountValidationError: String? {
        guard isDerivatives else { return nil }
        let context = derivativesValidationContext(amountOverride: nil)
        guard context.enforceAll || context.amountChanged else { return nil }
        let trimmed = amount.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return nil }
        guard isValidFormulaInput(trimmed) else { return "Check number" }
        switch action {
        case .BUY, .SELL, .DEPOSIT, .WITHDRAW, .FEE:
            return roundCurrency(parseFormulaValue(trimmed)) > 0 ? nil : "Must be greater than 0"
        case .FUNDING, .INTEREST, .REBATE:
            return roundCurrency(parseFormulaValue(trimmed)) != 0 ? nil : "Must be non-zero"
        default:
            return nil
        }
    }

    /// Per-field inline validation error for derivatives `Fee ($)` (`nil` when blank or valid).
    var derivativesFeeValidationError: String? {
        guard isDerivatives, isDerivativesTradeAction else { return nil }
        let context = derivativesValidationContext(amountOverride: nil)
        guard context.enforceAll || context.feeChanged else { return nil }
        let trimmed = fee.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return nil }
        guard isValidFormulaInput(trimmed) else { return "Check number" }
        return roundCurrency(parseFormulaValue(trimmed)) >= 0 ? nil : "Cannot be negative"
    }

    /// True when any derivatives `NumericFieldRow` is already surfacing a per-field error.
    var hasDerivativesFieldValidationError: Bool {
        derivativesContractsValidationError != nil
            || derivativesPriceValidationError != nil
            || derivativesAmountValidationError != nil
            || derivativesFeeValidationError != nil
    }

    /// Sheet-level derivatives validation announcement. Returns `nil` when a per-field
    /// `NumericFieldRow` is already announcing its specific error so VoiceOver never speaks twice.
    var derivativesSheetValidationError: String? {
        guard !hasDerivativesFieldValidationError else { return nil }
        return derivativesValidationError
    }

    /// Action-specific validation error for derivatives entries (`nil` when required fields are valid).
    var derivativesValidationError: String? {
        derivativesValidationError(amountOverride: nil)
    }

    /// Two-tier presentation tone for `DerivativesEntryFormSection.actionFooter`.
    /// Untouched blank required fields on create render as calm `.guidance` (Tier 1);
    /// invalid input, incomplete edits, cleared fields, and edit mode render as `.error` (Tier 2).
    var derivativesValidationTier: FormValidationTier {
        guard isDerivatives, derivativesValidationError != nil else { return .guidance }
        if mode.isEditing {
            return .error
        }
        let activeFields: Set<DerivativesRequiredField> = isDerivativesTradeAction
            ? [.contracts, .price, .amount, .fee]
            : [.amount]
        let hasInteracted = !touchedDerivativesFields.isDisjoint(with: activeFields)
        let activeValues: [String] = isDerivativesTradeAction
            ? [contracts, price, amount, fee]
            : [amount]
        let allBlank = activeValues.allSatisfy { $0.trimmingCharacters(in: .whitespaces).isEmpty }
        return FormValidationTier.resolve(
            isBlank: allBlank,
            hasInteracted: hasInteracted,
            isConflictOrInvalidFormat: hasDerivativesFieldValidationError
        )
    }

    private func derivativesValidationError(amountOverride: String?) -> String? {
        guard isDerivatives else { return nil }
        let rawAmtText = amountOverride ?? amount
        let amtText = rawAmtText.trimmingCharacters(in: .whitespaces)
        let context = derivativesValidationContext(amountOverride: amountOverride)

        switch action {
        case .BUY, .SELL:
            if context.enforceAll || context.contractsChanged {
                let contractsTrimmed = contracts.trimmingCharacters(in: .whitespaces)
                if contractsTrimmed.isEmpty || !isValidFormulaInput(contractsTrimmed) || parseFormulaValue(contractsTrimmed) <= 0 {
                    return "Enter positive contracts, price, and amount to save."
                }
            }
            if context.enforceAll || context.priceChanged {
                let priceTrimmed = price.trimmingCharacters(in: .whitespaces)
                if priceTrimmed.isEmpty || !isValidFormulaInput(priceTrimmed) || parseFormulaValue(priceTrimmed) <= 0 {
                    return "Enter positive contracts, price, and amount to save."
                }
            }
            if context.enforceAll || context.amountChanged {
                if amtText.isEmpty || !isValidFormulaInput(amtText) || roundCurrency(parseFormulaValue(amtText)) <= 0 {
                    return "Enter positive contracts, price, and amount to save."
                }
            }
            if context.enforceAll || context.feeChanged {
                let feeTrimmed = fee.trimmingCharacters(in: .whitespaces)
                if !feeTrimmed.isEmpty && (!isValidFormulaInput(feeTrimmed) || roundCurrency(parseFormulaValue(feeTrimmed)) < 0) {
                    return "Fee cannot be negative."
                }
            }
            return nil
        case .DEPOSIT, .WITHDRAW, .FEE:
            if context.enforceAll || context.amountChanged {
                if amtText.isEmpty || !isValidFormulaInput(amtText) || roundCurrency(parseFormulaValue(amtText)) <= 0 {
                    return "Enter a positive amount to save."
                }
            }
            return nil
        case .FUNDING, .INTEREST, .REBATE:
            if context.enforceAll || context.amountChanged {
                if amtText.isEmpty || !isValidFormulaInput(amtText) || roundCurrency(parseFormulaValue(amtText)) == 0 {
                    return "Enter a non-zero amount (positive = received, negative = paid)."
                }
            }
            return nil
        default:
            return nil
        }
    }

    var canSave: Bool {
        numbersAreValid && !withdrawalIsTooLarge && derivativesValidationError == nil
    }

    /// Explains why the Save action is currently disabled (`nil` when `canSave` is `true`).
    var saveDisabledReason: String? {
        if withdrawalIsTooLarge {
            return cashWithdrawalTooLargeMessage
        }
        if let derivativesValidationError {
            return derivativesValidationError
        }
        if let equityValidationError {
            let label = isCash ? "Cash balance" : "Equity"
            return "\(label): \(equityValidationError)."
        }
        if let tradeAmountValidationError {
            return "Amount: \(tradeAmountValidationError)."
        }
        if let equityAfterValidationError {
            return "Equity after: \(equityAfterValidationError)."
        }
        if let collapsedOptionalValidationMessage {
            return collapsedOptionalValidationMessage
        }
        if !numbersAreValid {
            return "Fix invalid numeric fields to save."
        }
        return nil
    }

    /// Explains why the Guided wizard's Next button is disabled on Steps 1 and 2.
    var guidedNextDisabledReason: String? {
        switch step {
        case 1:
            if let step1ValidationError { return step1ValidationError }
            if !currentStepNumbersValid { return "Enter a valid number to continue." }
            return nil
        case 2:
            if withdrawalIsTooLarge { return cashWithdrawalTooLargeMessage }
            if let step2AmountValidationError { return step2AmountValidationError }
            if let tradeAmountValidationError { return "Amount: \(tradeAmountValidationError)." }
            if !currentStepNumbersValid { return "Enter valid numeric values to continue." }
            return nil
        default:
            return nil
        }
    }

    var step1ValidationError: String? {
        switch equityInput {
        case .direct:
            if equity.trimmingCharacters(in: .whitespaces).isEmpty {
                return isCash
                    ? "Enter your current cash balance to continue."
                    : "Enter your current equity to continue."
            }
            if !isValidFormulaInput(equity) {
                return isCash
                    ? "Enter a valid cash balance to continue."
                    : "Enter a valid equity value to continue."
            }
            if parseFormulaValue(equity) < 0 {
                return isCash
                    ? "Current cash balance cannot be negative."
                    : "Current equity cannot be negative."
            }
            return nil
        case .shares_price:
            if sharesForDca.trimmingCharacters(in: .whitespaces).isEmpty {
                return "Enter the number of shares to continue."
            }
            if !isValidFormulaInput(sharesForDca) {
                return "Enter a valid number of shares to continue."
            }
            if parseFormulaValue(sharesForDca) <= 0 {
                return "Enter a share count greater than 0 to continue."
            }
            return nil
        }
    }

    var canAdvanceFromStep1: Bool {
        step1ValidationError == nil
    }

    var canAdvanceFromStep2: Bool {
        !withdrawalIsTooLarge && tradeAmountValidationError == nil
    }

    var stepTitle: String {
        switch step {
        case 1:
            if isCash { return "Cash Balance" }
            return equityInput == .shares_price ? "Price Check" : "Current Equity"
        case 2:
            return isCash ? "Cash Movement" : "Recommended Action"
        default:
            return "Review & Save"
        }
    }

    // MARK: - Seeding

    private func seedForCreate() {
        if isCash {
            let lastBalance = platformCashBalance(fundSnapshot)
            equity = formatDecimal(lastBalance)
            action = .DEPOSIT
            liveRecommendation = nil
        } else if isDerivatives {
            action = .BUY
            liveRecommendation = nil
        } else {
            let prefilled = prefilledEquityValue(for: existingEntries)
            equity = formatDecimal(prefilled)
            if equityInput == .shares_price {
                preliminaryDcaAmount = preliminaryDcaReference()
            }
            refreshLiveRecommendation(applyToFields: layout == .quick)
            if layout == .quick && liveRecommendation == nil {
                action = .BUY
            }
        }

        // Carry forward margin values from last entry so the user can nudge rather than retype.
        if isMarginActive, let last = existingEntries.last {
            if let ma = last.margin_available, ma > 0 {
                marginAvailable = formatDecimal(ma)
            }
            if let mb = last.margin_borrowed, mb > 0 {
                marginBorrowed = formatDecimal(mb)
            }
        }
    }

    private func seedForEdit(_ entry: FundEntry) {
        date = parseISODate(entry.date)
        if isDerivatives {
            action = entry.action ?? .HOLD
            amount = formatOptionalDerivativeCurrency(entry.amount)
            contracts = formatOptionalDerivativeDecimal(entry.contracts)
            price = formatOptionalDerivativeDecimal(entry.price)
            fee = formatOptionalDerivativeCurrency(entry.fee)
            cashOverride = formatOptionalDerivativeCurrency(entry.cash)
            unrealizedPnl = formatOptionalDerivativeCurrency(entry.unrealized_pnl)
            marginLocked = formatOptionalDerivativeCurrency(entry.margin_locked)
            liquidationPrice = formatOptionalDerivativeDecimal(entry.liquidation_price)
            marginAvailable = formatOptionalDerivativeCurrency(entry.margin_available)
            marginBorrowed = formatOptionalDerivativeCurrency(entry.margin_borrowed)
            notes = entry.notes ?? ""
            return
        }

        action = entry.action ?? .HOLD
        if isCash {
            let postBalance = entry.cashFundBalance
            let amt = abs(entry.amount ?? 0)
            let preBalance: Double
            switch entry.action {
            case .DEPOSIT:
                preBalance = max(0, postBalance - amt)
            case .WITHDRAW:
                preBalance = postBalance + amt
            default:
                preBalance = postBalance
            }
            equity = cleanNum(preBalance, decimals: dd)
            let signedAmount: Double? = entry.action == .WITHDRAW
                ? entry.amount.map { -abs($0) }
                : entry.amount
            amount = cleanNum(signedAmount, decimals: dd)
        } else {
            equity = cleanNum(entry.value, decimals: dd)
            amount = cleanNum(entry.amount, decimals: dd)
        }
        shares = cleanShares(entry.shares)
        price = cleanShares(entry.price)
        dividend = cleanNum(entry.dividend, decimals: dd)
        fee = cleanNum(entry.expense, decimals: dd)
        marginAvailable = cleanNum(entry.margin_available, decimals: dd)
        marginBorrowed = cleanNum(entry.margin_borrowed, decimals: dd)
        notes = entry.notes ?? ""
        fundSizeText = cleanNum(entry.fund_size, decimals: dd)
        cashInterest = cleanNum(entry.cash_interest, decimals: dd)
    }

    private func baseFundState() -> FundState {
        let asOfDate = todayDateProvider()
        if let cached = cachedBaseFundState, cached.asOfDate == asOfDate {
            return cached.state
        }
        let state = baseFundStateForLiveEquity(
            fund: fundSnapshot,
            externalCashAvailable: externalCashAvailable,
            asOfDate: asOfDate
        )
        cachedBaseFundState = (asOfDate: asOfDate, state: state)
        return state
    }

    private func preliminaryDcaReference() -> Double {
        let last = prefilledEquityValue(for: existingEntries)
        if let rec = recommendationForLiveEquity(
            fund: fundSnapshot,
            baseState: baseFundState(),
            currentEquity: last
        ), rec.amount > 0 {
            return rec.amount
        }
        return fundConfig.input_mid_usd ?? fundConfig.input_min_usd ?? 100
    }

    // MARK: - Layout Switching & Live Updates

    /// Switch between Guided and Quick layouts while preserving all user-entered fields.
    func switchLayout(toQuick: Bool) {
        guard !isDerivatives else { return }
        let target: EntryFormLayout = toQuick ? .quick : .guided
        guard layout != target else { return }

        if isCash {
            if target == .quick {
                // Convert Guided (action + unsigned amount) -> Quick (signed amount)
                let trimmed = amount.trimmingCharacters(in: .whitespaces)
                if action == .HOLD {
                    amount = ""
                } else if let expression = signedCashFormula(trimmed, negative: action == .WITHDRAW) {
                    amount = expression
                } else if !trimmed.isEmpty {
                    let unsigned = trimmed.hasPrefix("-") || trimmed.hasPrefix("+")
                        ? String(trimmed.dropFirst())
                        : trimmed
                    amount = action == .WITHDRAW ? "-\(unsigned)" : unsigned
                }
            } else {
                // Convert Quick (signed amount) -> Guided (action + unsigned amount)
                let trimmed = amount.trimmingCharacters(in: .whitespaces)
                if trimmed.isEmpty {
                    if action != .DEPOSIT && action != .WITHDRAW && action != .HOLD {
                        action = .DEPOSIT
                    }
                } else {
                    let val = parseFormulaValue(trimmed)
                    if val < 0 {
                        action = .WITHDRAW
                        amount = signedCashFormula(trimmed, negative: false)
                            ?? (trimmed.hasPrefix("-") ? String(trimmed.dropFirst()) : cleanNum(abs(val), decimals: dd))
                    } else if val > 0 {
                        action = .DEPOSIT
                        amount = trimmed.hasPrefix("+") ? String(trimmed.dropFirst()) : trimmed
                    } else {
                        action = .HOLD
                        amount = ""
                    }
                }
            }
        } else {
            if target == .quick {
                if equityInput == .shares_price && !userEditedEquity && derivedPrice > 0 {
                    equity = formatDecimal(max(0, cumulativeSharesHeld * derivedPrice))
                    if price.trimmingCharacters(in: .whitespaces).isEmpty {
                        price = formatDecimal(derivedPrice)
                    }
                }
            } else {
                if step == 3 {
                    syncEquityAfterFromAmountAndBefore()
                }
            }
        }

        layout = target
        refreshLiveRecommendation(applyToFields: false)
    }

    func markEquityEdited() {
        userEditedEquity = true
        refreshLiveRecommendation(applyToFields: false)
    }

    func setExitedPosition(_ newValue: Bool) {
        exitedPosition = newValue
        userTouchedExit = true
        if layout == .guided && step == 3 {
            syncEquityAfterFromAmountAndBefore()
        }
    }

    /// Recomputes `liveRecommendation` via `recommendationForLiveEquity` for trading funds,
    /// regardless of `isDueForAction`. Always `nil` for cash and derivatives funds.
    func refreshLiveRecommendation(applyToFields: Bool = false) {
        guard !isCash && !isDerivatives else {
            liveRecommendation = nil
            return
        }
        guard isValidFormulaInput(equity) else { return }

        let eq = currentEquity
        let rec = recommendationForLiveEquity(
            fund: fundSnapshot,
            baseState: baseFundState(),
            currentEquity: eq
        )
        let recChanged = !didSeedStep2
            || rec?.action != liveRecommendation?.action
            || rec?.amount != liveRecommendation?.amount
        liveRecommendation = rec

        if applyToFields {
            didSeedStep2 = true
            if let rec {
                if recChanged {
                    action = rec.action
                    amount = rec.amount > 0 ? formatDecimal(rec.amount) : ""
                }
                if equityInput == .shares_price && (shares.isEmpty || shares == seededShares) {
                    shares = sharesForDca
                    seededShares = sharesForDca
                }
                updateAutoExitFlag(for: rec, equity: eq)
            } else {
                if recChanged { action = .HOLD }
                if !userTouchedExit { exitedPosition = false }
            }
        } else if let rec {
            updateAutoExitFlag(for: rec, equity: eq)
        }
    }

    /// Applies the current `liveRecommendation` to `action` and `amount` (used by Quick mode banner).
    func applyLiveRecommendation() {
        guard let rec = liveRecommendation else { return }
        action = rec.action
        amount = rec.amount > 0 ? formatDecimal(rec.amount) : ""
        updateAutoExitFlag(for: rec, equity: currentEquity)
    }

    private func updateAutoExitFlag(for rec: Recommendation, equity: Double) {
        guard !userTouchedExit else { return }
        if !isCash
            && rec.action == .SELL
            && fundConfig.accumulate != true
            && equity > 0
            && rec.amount >= equity - 0.01 {
            exitedPosition = true
        } else {
            exitedPosition = false
        }
    }

    // MARK: - Guided Wizard Navigation

    func advanceGuidedStep() {
        if step == 1 {
            if isCash {
                if !didSeedStep2 {
                    didSeedStep2 = true
                    if action != .DEPOSIT && action != .WITHDRAW && action != .HOLD {
                        action = .DEPOSIT
                    }
                }
            } else {
                refreshLiveRecommendation(applyToFields: true)
            }
        } else if step == 2 {
            let eq = currentEquity
            if seededEquity != eq {
                seededEquity = eq
                if !userEditedEquity || equity.trimmingCharacters(in: .whitespaces).isEmpty {
                    equity = formatDecimal(eq)
                }
            }
            syncEquityAfterFromAmountAndBefore()
        }
        step = min(3, step + 1)
    }

    func goBackGuidedStep() {
        step = max(1, step - 1)
    }

    /// Recomputes `equityAfter` from pre-action `equity`, `action`, `amount`, and `isFullExit`.
    func syncEquityAfterFromAmountAndBefore() {
        if isCash {
            if let after = projectedCashBalanceAfter {
                equityAfter = formatDecimal(after)
            } else {
                equityAfter = ""
            }
            return
        }
        guard isValidFormulaInput(equity) else {
            equityAfter = ""
            return
        }
        let before = parseFormulaValue(equity)
        guard before >= 0 else {
            equityAfter = ""
            return
        }
        let amt: Double
        if action == .HOLD {
            amt = 0
        } else {
            guard isValidFormulaInput(amount) else {
                equityAfter = ""
                return
            }
            let parsedAmt = parseFormulaValue(amount)
            guard parsedAmt >= 0 else {
                equityAfter = ""
                return
            }
            amt = parsedAmt
        }
        let after: Double
        switch action {
        case .BUY, .DEPOSIT: after = before + amt
        case .SELL, .WITHDRAW: after = isFullExit ? 0 : max(0, before - amt)
        default: after = before
        }
        equityAfter = formatDecimal(max(0, after))
    }

    /// Back-calculates `amount` when the user edits `equityAfter` directly in Guided Step 3.
    func syncAmountFromEquityAfter() {
        guard isValidNonNegativeFormulaInput(equity),
              isValidNonNegativeFormulaInput(equityAfter) else { return }
        let before = parseFormulaValue(equity)
        let after = parseFormulaValue(equityAfter)
        let amt: Double
        switch action {
        case .BUY, .DEPOSIT: amt = max(0, after - before)
        case .SELL, .WITHDRAW: amt = max(0, before - after)
        default: amt = 0
        }
        amount = formatDecimal(amt)
    }

    var canCalcPriceEquity: Bool {
        canCalcPriceAndEquity(action: action, amount: amount, shares: shares)
    }

    func calcPriceEquity() {
        guard canCalcPriceEquity,
              let result = calcPriceAndEquity(
                  amount: amount,
                  shares: shares,
                  existingEntries: existingEntries,
                  date: date,
                  dollarDecimals: dd
              ) else { return }
        price = result.price
        if !result.value.isEmpty {
            equity = result.value
            if !isEditing {
                markEquityEdited()
            }
        }
    }

    // MARK: - Entry Construction

    /// Builds a new `FundEntry` for create mode. Returns `nil` when a cash withdrawal overdraws the balance.
    func buildNewEntry() -> FundEntry? {
        guard canSave else { return nil }
        let dateStr = isoDateFormatter.string(from: date)

        if isCash {
            guard var entry = validatedCashEntry else { return nil }
            if isCashInterestActive {
                let ci = roundCurrency(parseFormulaValue(cashInterest)); if ci != 0 { entry.cash_interest = ci }
            }
            let f = roundCurrency(parseFormulaValue(fee)); if f != 0 { entry.expense = f }
            if isMarginActive {
                let ma = roundCurrency(parseFormulaValue(marginAvailable)); if ma != 0 { entry.margin_available = ma }
                let mb = roundCurrency(parseFormulaValue(marginBorrowed)); if mb != 0 { entry.margin_borrowed = mb }
            }
            if !notes.isEmpty { entry.notes = notes }
            entry.fund_size = computeFundSizeForEntry(entry, existingEntries: existingEntries, config: fundConfig)
            return recordingFormulas(in: entry)
        }

        if isDerivatives {
            var entry = FundEntry(date: dateStr, value: 0, action: action)
            entry.amount = parseOptionalDerivativeValue(amount, roundToCurrency: true)
            if isContractsActive {
                entry.contracts = parseOptionalDerivativeValue(contracts, roundToCurrency: false)
            }
            if isPriceActive {
                entry.price = parseOptionalDerivativeValue(price, roundToCurrency: false)
            }
            if isFeeActive {
                entry.fee = parseOptionalDerivativeValue(fee, roundToCurrency: true)
            }
            entry.cash = parseOptionalDerivativeValue(cashOverride, roundToCurrency: true)
            entry.unrealized_pnl = parseOptionalDerivativeValue(unrealizedPnl, roundToCurrency: true)
            entry.margin_locked = parseOptionalDerivativeValue(marginLocked, roundToCurrency: true)
            entry.liquidation_price = parseOptionalDerivativeValue(liquidationPrice, roundToCurrency: false)
            if isMarginActive {
                entry.margin_available = parseOptionalDerivativeValue(marginAvailable, roundToCurrency: true)
                entry.margin_borrowed = parseOptionalDerivativeValue(marginBorrowed, roundToCurrency: true)
            }
            if !notes.isEmpty { entry.notes = notes }
            return recordingFormulas(in: entry)
        }

        let amt = isAmountActive ? roundCurrency(parseFormulaValue(amount)) : 0
        var parsedShares = isActualSharesActive ? parseFormulaValue(shares) : 0
        let fullExit = isFullExit && amt > 0

        // Execution price: prefer active explicit price field, else derive in shares-price mode.
        let typedPrice = isPriceActive ? parseFormulaValue(price) : 0
        var execPrice = typedPrice
        if execPrice == 0 && equityInput == .shares_price {
            if amt > 0 && parsedShares > 0 { execPrice = amt / abs(parsedShares) }
            else if isSharesForDcaActive { execPrice = derivedPrice }
        }

        var equityForEntry = currentEquity
        if !userEditedEquity && equityInput == .shares_price && execPrice > 0 {
            equityForEntry = cumulativeSharesHeld * execPrice
        }

        // Full exit: force the engine's liquidation detection to fire.
        if fullExit {
            equityForEntry = amt
            if isSharesActive && cumulativeSharesHeld > 0 && (equityInput == .shares_price || parsedShares == 0) {
                parsedShares = cumulativeSharesHeld
            }
        }

        var entry = FundEntry(
            date: dateStr,
            value: roundCurrency(max(0, equityForEntry)),
            action: action
        )
        if amt > 0 { entry.amount = amt }
        if isSharesActive && parsedShares != 0 { entry.shares = parsedShares }
        if isPriceActive && typedPrice != 0 { entry.price = typedPrice }
        else if isSharesActive && execPrice > 0 { entry.price = roundCurrency(execPrice) }
        entry.clearTradeOnHold()

        if isDividendActive {
            let dv = roundCurrency(parseFormulaValue(dividend)); if dv != 0 { entry.dividend = dv }
        }
        let f = roundCurrency(parseFormulaValue(fee)); if f != 0 { entry.expense = f }
        if isMarginActive {
            let ma = roundCurrency(parseFormulaValue(marginAvailable)); if ma != 0 { entry.margin_available = ma }
            let mb = roundCurrency(parseFormulaValue(marginBorrowed)); if mb != 0 { entry.margin_borrowed = mb }
        }

        var finalNotes = notes
        if fullExit && !finalNotes.contains("Exited position") {
            let marker = "Exited position"
            finalNotes = finalNotes.isEmpty ? marker : "\(marker) | \(finalNotes)"
        }
        if isCashMovementActive {
            let d = roundCurrency(parseFormulaValue(deposit))
            if d != 0 {
                let depNote = cashMovementNote("Deposit", amount: d)
                finalNotes = finalNotes.isEmpty ? depNote : "\(finalNotes) | \(depNote)"
            }
            let w = roundCurrency(parseFormulaValue(withdrawal))
            if w != 0 {
                let wNote = cashMovementNote("Withdrawal", amount: w)
                finalNotes = finalNotes.isEmpty ? wNote : "\(finalNotes) | \(wNote)"
            }
        }
        if !finalNotes.isEmpty { entry.notes = finalNotes }

        entry.fund_size = computeFundSizeForEntry(entry, existingEntries: existingEntries, config: fundConfig)
        return recordingFormulas(in: entry)
    }

    /// Builds an updated `FundEntry` for edit mode. Returns `nil` when inputs are invalid or a cash withdrawal overdraws the balance.
    func buildEditedEntry(amountOverride: String? = nil, notesOverride: String? = nil) -> FundEntry? {
        guard case .edit(let original, _) = mode else { return nil }
        guard canSave else { return nil }
        let amtText = amountOverride ?? amount
        if amountOverride != nil {
            guard isValidFormulaInput(amtText) else { return nil }
            if !isCash && !isDerivatives && action != .HOLD && parseFormulaValue(amtText) < 0 { return nil }
        }
        let noteText = notesOverride ?? notes
        var updated = original
        updated.date = isoDateFormatter.string(from: date)

        if isDerivatives {
            guard numbersAreValid, derivativesValidationError(amountOverride: amtText) == nil else { return nil }
            let actionChanged = baselineSnapshot.map { action != $0.action } ?? true
            updated.action = original.action == nil && action == .HOLD ? nil : action

            if baselineSnapshot.map({ amtText != $0.amount }) ?? true {
                updated.amount = parseOptionalDerivativeValue(amtText, roundToCurrency: true)
            }
            if isContractsActive {
                if baselineSnapshot.map({ contracts != $0.contracts }) ?? true {
                    updated.contracts = parseOptionalDerivativeValue(contracts, roundToCurrency: false)
                }
            } else if actionChanged {
                updated.contracts = nil
            }
            if isPriceActive {
                if baselineSnapshot.map({ price != $0.price }) ?? true {
                    updated.price = parseOptionalDerivativeValue(price, roundToCurrency: false)
                }
            } else if actionChanged {
                updated.price = nil
            }
            if isFeeActive {
                if baselineSnapshot.map({ fee != $0.fee }) ?? true {
                    updated.fee = parseOptionalDerivativeValue(fee, roundToCurrency: true)
                }
            } else if actionChanged {
                updated.fee = nil
            }
            if baselineSnapshot.map({ cashOverride != $0.cashOverride }) ?? true {
                updated.cash = parseOptionalDerivativeValue(cashOverride, roundToCurrency: true)
            }
            if baselineSnapshot.map({ unrealizedPnl != $0.unrealizedPnl }) ?? true {
                updated.unrealized_pnl = parseOptionalDerivativeValue(unrealizedPnl, roundToCurrency: true)
            }
            if baselineSnapshot.map({ marginLocked != $0.marginLocked }) ?? true {
                updated.margin_locked = parseOptionalDerivativeValue(marginLocked, roundToCurrency: true)
            }
            if baselineSnapshot.map({ liquidationPrice != $0.liquidationPrice }) ?? true {
                updated.liquidation_price = parseOptionalDerivativeValue(liquidationPrice, roundToCurrency: false)
            }
            if isMarginActive {
                if baselineSnapshot.map({ marginAvailable != $0.marginAvailable }) ?? true {
                    updated.margin_available = parseOptionalDerivativeValue(marginAvailable, roundToCurrency: true)
                }
                if baselineSnapshot.map({ marginBorrowed != $0.marginBorrowed }) ?? true {
                    updated.margin_borrowed = parseOptionalDerivativeValue(marginBorrowed, roundToCurrency: true)
                }
            }
            updated.notes = noteText.isEmpty ? nil : noteText
            return recordingFormulas(in: updated, amountOverride: amountOverride)
        }

        if isCash {
            guard let cashEntry = validatedCashEntry(amountOverride: amtText) else { return nil }
            updated.value = cashEntry.value
            updated.cash = cashEntry.cash
            updated.amount = cashEntry.amount
            if let cashAction = cashEntry.action {
                updated.action = cashAction
            } else if let origAction = original.action, origAction != .DEPOSIT && origAction != .WITHDRAW {
                updated.action = origAction
            } else {
                updated.action = nil
            }
            // A receipt or notes-only edit must not replace the stored fund size
            // (which can include reinvested interest) with the current balance.
            if original.fund_size == nil || cashEntry.cashFundBalance != original.cashFundBalance {
                updated.fund_size = cashEntry.value > 0 ? cashEntry.value : nil
            }
            if isCashInterestActive {
                let ci = roundCurrency(parseFormulaValue(cashInterest)); updated.cash_interest = ci != 0 ? ci : nil
            }
        } else {
            updated.value = roundCurrency(max(0, parseFormulaValue(equity)))
            // The picker shows an entry without an action as HOLD; don't turn it into one.
            updated.action = original.action == nil && action == .HOLD ? nil : action
            if action == .HOLD {
                if let amountOverride {
                    let amt = roundCurrency(parseFormulaValue(amountOverride))
                    updated.amount = amt != 0 ? amt : nil
                } else {
                    updated.amount = original.amount
                }
            } else {
                let amt = roundCurrency(parseFormulaValue(amtText))
                updated.amount = amt > 0 ? amt : nil
            }
            if isSharesActive {
                let sh = parseFormulaValue(shares); updated.shares = sh != 0 ? sh : nil
            }
            // An entry that was already a HOLD may carry a deliberate cash amount; keep it.
            if original.action != .HOLD { updated.clearTradeOnHold() }
            if isPriceActive {
                let pr = parseFormulaValue(price); updated.price = pr != 0 ? pr : nil
            }
            if isDividendActive {
                let div = roundCurrency(parseFormulaValue(dividend)); updated.dividend = div != 0 ? div : nil
            }
            if isFundSizeActive {
                let fs = roundCurrency(parseFormulaValue(fundSizeText)); updated.fund_size = fs != 0 ? fs : nil
            }
        }

        let exp = roundCurrency(parseFormulaValue(fee)); updated.expense = exp != 0 ? exp : nil
        if isMarginActive {
            let mav = roundCurrency(parseFormulaValue(marginAvailable)); updated.margin_available = mav != 0 ? mav : nil
            let mbr = roundCurrency(parseFormulaValue(marginBorrowed)); updated.margin_borrowed = mbr != 0 ? mbr : nil
        }
        updated.notes = noteText.isEmpty ? nil : noteText
        return recordingFormulas(in: updated, amountOverride: amountOverride)
    }

    // MARK: - Formatting Helpers

    /// Parses a derivatives text field while distinguishing blank (absent -> `nil`) from an
    /// explicit numeric value including `0` (present -> `0.0`).
    private func parseOptionalDerivativeValue(_ text: String, roundToCurrency: Bool) -> Double? {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, isValidFormulaInput(trimmed) else { return nil }
        let raw = parseFormulaValue(trimmed)
        let value = roundToCurrency ? roundCurrency(raw) : raw
        return value == 0 ? 0 : value
    }

    /// Formats an optional currency value for derivatives edit seeding, preserving explicit `0`
    /// as `"0"`, rendering `nil` as `""`, and retaining fractional precision when the persisted
    /// value has more decimal places than `dd` (e.g., `$0.49` or `-$0.49` at `dollar_decimals == 0`).
    private func formatOptionalDerivativeCurrency(_ value: Double?) -> String {
        guard let value else { return "" }
        let normalized = value == 0 ? 0 : value
        if normalized.truncatingRemainder(dividingBy: 1) == 0 {
            return String(format: "%.0f", normalized)
        }
        if abs(roundCurrency(normalized) - normalized) > 1e-9 {
            return formatTrimmedDecimal(normalized)
        }
        return String(format: "%.\(dd)f", normalized)
    }

    /// Formats an optional quantity/price value for derivatives edit seeding, preserving explicit
    /// `0` as `"0"` while rendering `nil` as `""`.
    private func formatOptionalDerivativeDecimal(_ value: Double?) -> String {
        guard let value else { return "" }
        let normalized = value == 0 ? 0 : value
        return formatTrimmedDecimal(normalized)
    }

    func roundCurrency(_ value: Double) -> Double {
        roundedCurrency(value, decimals: dd)
    }

    func formatDecimal(_ value: Double) -> String {
        String(format: "%.\(dd)f", value)
    }
}

// MARK: - Recorded calculations

extension EntryFormModel {
    /// Match only the inputs actually saved on this kind of entry. Derived prices,
    /// recommendations and fields cleared on HOLD must not inherit stale drafts.
    private struct FormulaField {
        let key: String
        let input: ReferenceWritableKeyPath<EntryFormModel, String>
        let total: Double?
        let decimals: Int

        func matching(_ text: String) -> String? {
            guard let expression = portableFormula(text) else { return nil }
            let result = roundedCurrency(parseFormulaValue(expression), decimals: decimals)
            guard result.isFinite, result == roundedCurrency(total ?? 0, decimals: decimals) else { return nil }
            return expression
        }
    }

    private func formulaFields(for entry: FundEntry) -> [FormulaField] {
        var fields: [FormulaField] = []
        func field(_ name: String, _ path: ReferenceWritableKeyPath<EntryFormModel, String>,
                   _ total: Double?, decimals: Int? = nil) {
            fields.append(FormulaField(key: name, input: path, total: total, decimals: decimals ?? dd))
        }
        if isAmountActive {
            let signed = isCash && entry.action == .WITHDRAW ? entry.amount.map { -abs($0) } : entry.amount
            field("amount", \.amount, signed)
        }
        if isMarginActive {
            field("margin_available", \.marginAvailable, entry.margin_available)
            field("margin_borrowed", \.marginBorrowed, entry.margin_borrowed)
        }
        if isPriceActive { field("price", \.price, entry.price, decimals: 8) }
        if isDerivatives {
            if isContractsActive { field("contracts", \.contracts, entry.contracts, decimals: 8) }
            if isFeeActive { field("fee", \.fee, entry.fee) }
            field("cash", \.cashOverride, entry.cash)
            field("margin_locked", \.marginLocked, entry.margin_locked)
            field("unrealized_pnl", \.unrealizedPnl, entry.unrealized_pnl)
            field("liquidation_price", \.liquidationPrice, entry.liquidation_price, decimals: 8)
        } else {
            field("expense", \.fee, entry.expense)
            if isCash {
                let change = entry.action == .WITHDRAW ? -abs(entry.amount ?? 0)
                    : entry.action == .DEPOSIT ? abs(entry.amount ?? 0) : 0
                field("balance_before", \.equity, entry.cashFundBalance - change)
                field("cash_interest", \.cashInterest, entry.cash_interest)
            } else {
                field("value", \.equity, entry.value)
                if isActualSharesActive { field("shares", \.shares, entry.shares, decimals: 8) }
                if isDividendActive { field("dividend", \.dividend, entry.dividend) }
                if isFundSizeActive { field("fund_size", \.fundSizeText, entry.fund_size) }
                if !deposit.isEmpty || !withdrawal.isEmpty || entry.formulas?["deposit"] != nil || entry.formulas?["withdrawal"] != nil {
                    let movement = parseDepositWithdrawal(from: entry.notes)
                    field("deposit", \.deposit, movement.deposit, decimals: 2)
                    field("withdrawal", \.withdrawal, movement.withdrawal, decimals: 2)
                }
            }
        }
        return fields
    }

    private func restoreFormulas(from entry: FundEntry) {
        guard let formulas = entry.formulas else { return }
        for field in formulaFields(for: entry) {
            if let text = formulas[field.key], let matching = field.matching(text) {
                self[keyPath: field.input] = matching
            }
        }
    }

    private func recordingFormulas(in entry: FundEntry, amountOverride: String? = nil) -> FundEntry {
        var result = entry
        var formulas: [String: String] = [:]
        for field in formulaFields(for: entry) {
            var text = self[keyPath: field.input]
            if field.key == "amount" {
                text = amountOverride ?? text
                if isCash && layout == .guided {
                    text = signedCashFormula(text, negative: action == .WITHDRAW) ?? text
                }
            }
            formulas[field.key] = field.matching(text)
        }
        result.formulas = formulas.isEmpty ? nil : formulas
        return result
    }
}
