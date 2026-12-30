import SwiftUI

/// Multi-screen "guided" Add-Entry wizard — an onboarding-style flow that keeps the
/// user focused on one question at a time.
///
/// Direct-equity funds (default for stock/cash):
///   1. "What's your current equity?" (user enters portfolio value shown on the platform)
///   2. Recommendation + "What did you actually do?" (amount)
///   3. Review + save.
///
/// Shares-price funds (default for crypto, opt-in via FundConfig.equity_input):
///   1. Shows the preliminary DCA recommendation amount, asks
///      "How many shares would $X buy at today's price?"
///      From that we derive the current price and the user's current equity
///      (cumulative shares × price) — no need to look up equity directly on the platform.
///   2. Refined recommendation + actual transaction (dollars AND shares).
///   3. Review + save.
///
/// Users can switch between Guided and Quick layouts in-sheet via `EntrySheetView`
/// (synced to `AppStorageKeys.advancedEntryMode`).
struct GuidedAddEntryContent: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Bindable var model: EntryFormModel
    let fund: FundData
    let isSaving: Bool
    var isStepTitleFocused: AccessibilityFocusState<Bool>.Binding
    let onSave: () -> Void

    var body: some View {
        Group {
            switch model.step {
            case 1:
                GuidedStep1(
                    fund: fund,
                    date: $model.date,
                    enteredEquity: Binding(
                        get: { model.equity },
                        set: {
                            model.equity = $0
                            model.markEquityEdited()
                        }
                    ),
                    sharesForDca: $model.sharesForDca,
                    preliminaryDcaAmount: model.preliminaryDcaAmount,
                    derivedPrice: model.derivedPrice,
                    cumulativeShares: model.cumulativeSharesHeld,
                    derivedEquity: model.currentEquity,
                    validationError: model.step1ValidationError
                )
            case 2:
                GuidedStep2(
                    fund: fund,
                    recommendation: model.liveRecommendation,
                    actualAction: $model.action,
                    actualAmount: $model.amount,
                    actualShares: $model.shares,
                    capturesShares: model.equityInput == .shares_price,
                    exitedPosition: Binding(
                        get: { model.exitedPosition },
                        set: { model.setExitedPosition($0) }
                    ),
                    currentEquity: model.currentEquity,
                    projectedCashBalanceAfter: model.projectedCashBalanceAfter,
                    withdrawalIsTooLarge: model.withdrawalIsTooLarge,
                    amountValidationError: model.step2AmountValidationError
                )
            default:
                GuidedStep3(
                    fund: fund,
                    showShares: model.equityInput == .shares_price,
                    exitedPosition: model.isFullExit,
                    withdrawalIsTooLarge: model.withdrawalIsTooLarge,
                    amountValidationError: model.tradeAmountValidationError,
                    equityBeforeValidationError: model.equityValidationError,
                    equityAfterValidationError: model.equityAfterValidationError,
                    date: $model.date,
                    action: $model.action,
                    actualAmount: $model.amount,
                    equityBefore: Binding(
                        get: { model.equity },
                        set: {
                            model.equity = $0
                            model.markEquityEdited()
                        }
                    ),
                    equityAfter: $model.equityAfter,
                    sharesBinding: $model.shares,
                    deposit: $model.deposit,
                    withdrawal: $model.withdrawal,
                    dividend: $model.dividend,
                    marginAvailable: $model.marginAvailable,
                    marginBorrowed: $model.marginBorrowed,
                    cashInterest: $model.cashInterest,
                    fee: $model.fee,
                    notes: $model.notes,
                    onSyncEquityAfter: { model.syncEquityAfterFromAmountAndBefore() },
                    onSyncAmount: { model.syncAmountFromEquityAfter() }
                )
            }
        }
        #if os(iOS)
        .safeAreaInset(edge: .top) { stepHeader }
        #endif
        .safeAreaInset(edge: .bottom) { bottomBar }
    }

    #if os(iOS)
    @ViewBuilder
    private var stepHeader: some View {
        VStack(spacing: 6) {
            Text(model.stepTitle)
                .font(.headline)
                .foregroundStyle(.textPrimary)
                .sectionHeading()
                .accessibilityFocused(isStepTitleFocused)
            GuidedStepIndicator(step: model.step, total: 3)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
        .background(Color.bg, ignoresSafeAreaEdges: .top)
    }
    #endif

    @ViewBuilder
    private var bottomBar: some View {
        HStack {
            if model.step > 1 {
                Button {
                    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.18)) {
                        model.goBackGuidedStep()
                    }
                } label: {
                    Label("Back", systemImage: "chevron.left")
                        .labelStyle(.titleAndIcon)
                }
                .buttonStyle(.bordered)
            }
            Spacer()
            if model.step < 3 {
                let nextDisabled = isSaving
                    || !model.currentStepNumbersValid
                    || (model.step == 1 && !model.canAdvanceFromStep1)
                    || (model.step == 2 && !model.canAdvanceFromStep2)
                Button {
                    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.18)) {
                        model.advanceGuidedStep()
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text("Next")
                        Image(systemName: "chevron.right")
                            .accessibilityHidden(true)
                    }
                    .fontWeight(.semibold)
                    .padding(.horizontal, 6)
                }
                .prominentMintButton()
                .disabled(nextDisabled)
                .disabledReasonHint(
                    isSaving ? "Saving entry." : model.guidedNextDisabledReason,
                    isDisabled: nextDisabled
                )
            } else {
                let saveDisabled = isSaving || !model.canSave
                Button {
                    onSave()
                } label: {
                    Label("Save Entry", systemImage: "checkmark.circle.fill")
                        .fontWeight(.semibold)
                        .padding(.horizontal, 6)
                }
                .prominentMintButton()
                .disabled(saveDisabled)
                .disabledReasonHint(
                    isSaving ? "Saving entry." : model.saveDisabledReason,
                    isDisabled: saveDisabled
                )
            }
        }
        .padding(.horizontal)
        .padding(.vertical, 10)
        .background(Color.bg, ignoresSafeAreaEdges: .bottom)
    }
}

// MARK: - Step indicator

struct GuidedStepIndicator: View {
    let step: Int
    let total: Int
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 6) {
            ForEach(1...total, id: \.self) { i in
                StepProgressIndicator(
                    state: IntroStepState.state(for: i, currentStep: step),
                    currentWidth: 22
                )
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: step)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Step \(step) of \(total)")
    }
}

// MARK: - Reusable onboarding-style question view

private struct GuidedQuestion<Input: View, Footer: View>: View {
    let eyebrow: String
    let question: String
    let subtitle: String?
    @ViewBuilder var input: () -> Input
    @ViewBuilder var footer: () -> Footer

    init(
        eyebrow: String,
        question: String,
        subtitle: String? = nil,
        @ViewBuilder input: @escaping () -> Input,
        @ViewBuilder footer: @escaping () -> Footer = { EmptyView() }
    ) {
        self.eyebrow = eyebrow
        self.question = question
        self.subtitle = subtitle
        self.input = input
        self.footer = footer
    }

    var body: some View {
        VStack(spacing: 28) {
            Spacer(minLength: 24)

            VStack(spacing: 10) {
                Text(eyebrow)
                    .font(.title3).fontWeight(.bold)
                    .tracking(0.5)
                    .foregroundStyle(.mint)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 6)
                    .background(Color.mintBadgeFill)
                    .clipShape(.rect(cornerRadius: 8))
                Text(question)
                    .font(.title2).fontWeight(.semibold)
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.textPrimary)
                    .padding(.horizontal, 24)
                    .sectionHeading()
                if let subtitle {
                    Text(subtitle)
                        .font(.subheadline)
                        .foregroundStyle(.textSecondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 32)
                }
            }

            input()
                .padding(.horizontal, 24)

            footer()
                .padding(.horizontal, 24)

            Spacer()
        }
        .frame(maxWidth: .infinity)
    }
}

// MARK: - Big dollar-amount input

struct BigDollarInputValidationPresentation: Equatable, Sendable {
    let message: String?
    let tier: FormValidationTier?
    let showsErrorBorder: Bool

    func announcementMessage(accessibilityLabel: String) -> String? {
        guard tier == .error, let message else { return nil }
        return "\(accessibilityLabel): \(message)"
    }
}

struct BigDollarInput: View {
    @Binding var text: String
    var prefix: String = "$"
    var suffix: String? = nil
    var placeholder: String = "0.00"
    let accessibilityLabel: String
    var externalError: String? = nil
    var quantity: Bool = false
    @Environment(\.entryDollarDecimals) private var dollarDecimals
    @FocusState private var focused: Bool
    @State private var hasInteracted = false
    // Scale the hero point sizes with Dynamic Type (anchored to the largeTitle style)
    // so the primary input grows at accessibility text sizes like the rest of the UI.
    @ScaledMetric(relativeTo: .largeTitle) private var prefixSize: CGFloat = 34
    @ScaledMetric(relativeTo: .largeTitle) private var fieldSize: CGFloat = 40

    static func resolveValidation(
        text: String,
        externalError: String?,
        hasInteracted: Bool
    ) -> BigDollarInputValidationPresentation {
        let isValid = isValidFormulaInput(text)
        let message = externalError ?? (isValid ? nil : "Check number")
        guard let message else {
            return BigDollarInputValidationPresentation(message: nil, tier: nil, showsErrorBorder: false)
        }
        let isBlank = text.trimmingCharacters(in: .whitespaces).isEmpty
        let tier = FormValidationTier.resolve(
            isBlank: isBlank,
            hasInteracted: hasInteracted,
            isConflictOrInvalidFormat: !isValid
        )
        return BigDollarInputValidationPresentation(
            message: message,
            tier: tier,
            showsErrorBorder: tier == .error
        )
    }

    private var validationPresentation: BigDollarInputValidationPresentation {
        Self.resolveValidation(
            text: text,
            externalError: externalError,
            hasInteracted: hasInteracted
        )
    }

    private var formulaTotal: String? {
        formattedFormulaTotal(
            text,
            hasError: validationPresentation.message != nil,
            quantity: quantity,
            dollarDecimals: dollarDecimals
        )
    }

    var body: some View {
        let presentation = validationPresentation
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(prefix)
                    .font(.system(size: prefixSize, weight: .regular, design: .rounded))
                    .foregroundStyle(.textMuted)
                    .accessibilityHidden(true)
                TextField("", text: $text, prompt: Text(placeholder).foregroundStyle(.placeholderText))
                    .font(.system(size: fieldSize, weight: .semibold, design: .rounded))
                    .foregroundStyle(.textPrimary)
                    .multilineTextAlignment(.leading)
                    .formulaKeyboard()
                    .focused($focused)
                    .textFieldStyle(.plain)
                    .accessibilityLabel(accessibilityLabel)
                    .accessibilityHint(presentation.message ?? "")
                if let suffix {
                    Text(suffix)
                        .font(.title3)
                        .foregroundStyle(.textMuted)
                        .accessibilityHidden(true)
                }
            }
            .padding(.vertical, 12)
            .padding(.horizontal, 16)
            .background {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(Color.bgCard)
            }
            .overlay {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(presentation.showsErrorBorder ? Color.errorBorder : Color.clear, lineWidth: 1)
            }

            if let message = presentation.message, let tier = presentation.tier {
                Label {
                    Text(message)
                        .fixedSize(horizontal: false, vertical: true)
                } icon: {
                    Image(systemName: tier.systemImage)
                        .accessibilityHidden(true)
                }
                .font(.caption)
                .foregroundStyle(tier.foregroundColor)
                .padding(.horizontal, 4)
            } else if let formulaTotal {
                FormulaSummary(expression: text, total: formulaTotal)
                    .padding(.horizontal, 4)
            }
        }
        .debouncedErrorAnnouncement(presentation.announcementMessage(accessibilityLabel: accessibilityLabel))
        .onChange(of: text) { oldValue, newValue in
            if newValue != oldValue {
                hasInteracted = true
            }
        }
        .onChange(of: focused) { wasFocused, isFocused in
            if wasFocused && !isFocused {
                hasInteracted = true
            }
        }
        .selectPlainNumberOnFocus(focused, text: text)
    }
}

// MARK: - Step 1

private struct GuidedStep1: View {
    let fund: FundData
    @Binding var date: Date
    @Binding var enteredEquity: String
    @Binding var sharesForDca: String
    let preliminaryDcaAmount: Double
    let derivedPrice: Double
    let cumulativeShares: Double
    let derivedEquity: Double
    let validationError: String?

    private var dd: Int { fund.config.dollarDec }

    var body: some View {
        ScrollView {
            switch fund.config.effectiveEquityInput {
            case .direct: directBody
            case .shares_price: sharesPriceBody
            }
        }
        .scrollDismissesKeyboard(.interactively)
        .background(Color.bg, ignoresSafeAreaEdges: .all)
    }

    @ViewBuilder
    private var directBody: some View {
        let isCash = isCashFund(fund.config.fund_type)
        GuidedQuestion(
            eyebrow: fund.ticker.uppercased(),
            question: isCash
                ? "What's the current cash balance?"
                : "What's your current equity?",
            subtitle: isCash
                ? "Enter the cash balance shown on your platform before this deposit or withdrawal."
                : "Enter the total value of this fund as shown on your trading platform right now.",
            input: {
                BigDollarInput(
                    text: $enteredEquity,
                    accessibilityLabel: isCashFund(fund.config.fund_type) ? "Current cash balance" : "Current equity",
                    externalError: validationError
                )
            },
            footer: {
                VStack(spacing: 16) {
                    if let last = fund.entries.last {
                        let lastVal = isCash ? last.cashFundBalance : last.value
                        Text("Last recorded: \(formatCurrency(lastVal, decimals: dd)) on \(last.date)")
                            .font(.caption)
                            .foregroundStyle(.textMuted)
                    }
                    DateFooter(date: $date)
                }
            }
        )
    }

    @ViewBuilder
    private var sharesPriceBody: some View {
        GuidedQuestion(
            eyebrow: fund.ticker.uppercased(),
            question: "If you bought \(formatCurrency(preliminaryDcaAmount, decimals: dd)) of \(fund.ticker.uppercased()) today, how many shares would that be?",
            subtitle: "We'll use that to figure out today's price and your current equity — no need to look it up.",
            input: {
                BigDollarInput(
                    text: $sharesForDca,
                    prefix: "",
                    suffix: "shares",
                    placeholder: "0",
                    accessibilityLabel: "Shares for \(formatCurrency(preliminaryDcaAmount, decimals: dd))",
                    externalError: validationError,
                    quantity: true
                )
            },
            footer: {
                VStack(spacing: 16) {
                    if derivedPrice > 0 {
                        VStack(spacing: 4) {
                            Text("≈ \(formatCurrency(derivedPrice, decimals: dd)) per share")
                                .font(.subheadline)
                                .foregroundStyle(.textSecondary)
                            if cumulativeShares > 0 {
                                Text("Your equity: \(formatCurrency(derivedEquity, decimals: dd))  (\(cleanShares(cumulativeShares)) shares held)")
                                    .font(.caption)
                                    .foregroundStyle(.textMuted)
                            } else {
                                Text("You don't hold any shares yet — we'll set up your starting position on the next step.")
                                    .font(.caption)
                                    .foregroundStyle(.textMuted)
                                    .multilineTextAlignment(.center)
                            }
                        }
                    }
                    DateFooter(date: $date)
                }
            }
        )
    }
}

private struct DateFooter: View {
    @Binding var date: Date
    var body: some View {
        HStack {
            Text("Date").font(.caption).foregroundStyle(.textMuted)
                .accessibilityHidden(true)
            Spacer()
            DatePicker("", selection: $date, displayedComponents: .date)
                .labelsHidden()
                .accessibilityLabel("Date")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.bgCard.opacity(0.6))
        }
    }
}

// MARK: - Step 2

private struct GuidedStep2: View {
    let fund: FundData
    let recommendation: Recommendation?
    @Binding var actualAction: FundAction
    @Binding var actualAmount: String
    @Binding var actualShares: String
    let capturesShares: Bool
    @Binding var exitedPosition: Bool
    let currentEquity: Double
    let projectedCashBalanceAfter: Double?
    let withdrawalIsTooLarge: Bool
    let amountValidationError: String?

    // Scale the recommendation headline with Dynamic Type (anchored to .title).
    @ScaledMetric(relativeTo: .title) private var recAmountSize: CGFloat = 28
    @ScaledMetric(relativeTo: .title2) private var recManualSize: CGFloat = 24

    private var dd: Int { fund.config.dollarDec }

    private var isCash: Bool { isCashFund(fund.config.fund_type) }

    private var allowedActions: [FundAction] {
        isCash
            ? [.DEPOSIT, .WITHDRAW, .HOLD]
            : [.BUY, .SELL, .HOLD]
    }

    private var canExit: Bool {
        !isCash && actualAction == .SELL
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 20) {
                if !isCash {
                    recommendationCard
                        .padding(.horizontal, 20)
                        .padding(.top, 12)
                }

                VStack(spacing: 14) {
                    Text(isCash ? "Record cash movement" : "What did you actually do?")
                        .font(.subheadline).fontWeight(.medium)
                        .foregroundStyle(.textSecondary)
                        .frame(maxWidth: .infinity, alignment: .leading)

                    Picker("Action", selection: $actualAction) {
                        ForEach(allowedActions, id: \.self) { a in
                            Text(a.rawValue).tag(a)
                        }
                    }
                    .pickerStyle(.segmented)

                    BigDollarInput(
                        text: $actualAmount,
                        accessibilityLabel: "Actual amount ($)",
                        externalError: amountValidationError
                    )
                        .opacity(actualAction == .HOLD ? 0.4 : 1)
                        .disabled(actualAction == .HOLD)

                    if capturesShares && !isCash {
                        BigDollarInput(
                            text: $actualShares,
                            prefix: "",
                            suffix: "shares",
                            placeholder: "0",
                            accessibilityLabel: "Actual shares",
                            quantity: true
                        )
                        .opacity(actualAction == .HOLD ? 0.4 : 1)
                        .disabled(actualAction == .HOLD)
                    }

                    if canExit {
                        exitToggle
                    }

                    if isCash {
                        cashBalanceCard
                    }

                    if isCash && withdrawalIsTooLarge {
                        Text(cashWithdrawalTooLargeMessage)
                            .font(.caption)
                            .foregroundStyle(.destructiveText)
                            .multilineTextAlignment(.leading)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 4)
                    } else {
                        Text(isCash
                             ? "Enter the deposit or withdrawal amount, or choose HOLD to record a balance update only."
                             : (capturesShares
                                ? "Enter the real dollars spent and shares received — market slippage means these often differ slightly from the recommendation."
                                : "Enter the real executed amount — market slippage means a $100 buy might settle at $100.01."))
                            .font(.caption)
                            .foregroundStyle(.textMuted)
                            .multilineTextAlignment(.leading)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .padding(.horizontal, 20)
                .padding(.top, isCash ? 16 : 4)

                Spacer(minLength: 8)
            }
        }
        .scrollDismissesKeyboard(.interactively)
        .background(Color.bg, ignoresSafeAreaEdges: .all)
    }

    @ViewBuilder
    private var cashBalanceCard: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Starting balance")
                    .font(.subheadline)
                    .foregroundStyle(.textMuted)
                Spacer()
                Text(formatCurrency(currentEquity, decimals: dd))
                    .font(.subheadline).fontWeight(.medium)
                    .foregroundStyle(.textPrimary)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)

            Divider()

            HStack {
                Text("Balance after")
                    .font(.subheadline)
                    .foregroundStyle(.textMuted)
                Spacer()
                if let after = projectedCashBalanceAfter, !withdrawalIsTooLarge {
                    Text(formatCurrency(after, decimals: dd))
                        .font(.subheadline).fontWeight(.medium)
                        .foregroundStyle(.textPrimary)
                } else {
                    Text("—")
                        .font(.subheadline).fontWeight(.medium)
                        .foregroundStyle(.destructiveText)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
        }
        .background {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color.bgCard)
        }
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(withdrawalIsTooLarge ? Color.errorBorder : Color.clear, lineWidth: 1)
        }
    }

    @ViewBuilder
    private var exitToggle: some View {
        Toggle(isOn: $exitedPosition) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Exited position")
                    .font(.subheadline).fontWeight(.medium)
                    .foregroundStyle(.textPrimary)
                Text("Zero out remaining equity and close the cycle — use this when you sold everything, even if the dollar amount differs from your last recorded equity.")
                    .font(.caption)
                    .foregroundStyle(.textMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .tint(.mint)
        .padding(12)
        .background {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.bgCard)
        }
    }

    @ViewBuilder
    private var recommendationCard: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 6) {
                Text("WE SUGGEST")
                    .font(.caption2).fontWeight(.semibold)
                    .tracking(1.5)
                    .foregroundStyle(.textMuted)
                if let rec = recommendation {
                    Text(recommendationTitle(rec, decimals: dd))
                        .font(.system(size: recAmountSize, weight: .bold, design: .rounded))
                        .foregroundStyle(Color.forAction(rec.action))
                        .fixedSize(horizontal: false, vertical: true)
                    Text(rec.reasoning)
                        .font(.caption)
                        .foregroundStyle(.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    Text("Manual entry")
                        .font(.system(size: recManualSize, weight: .semibold, design: .rounded))
                        .foregroundStyle(.textSecondary)
                    Text("This fund doesn't compute DCA recommendations — record what happened below.")
                        .font(.caption).foregroundStyle(.textMuted)
                }
            }
            Spacer()
        }
        .padding(16)
        .background {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color.bgCard)
        }
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.forAction(recommendation?.action ?? .HOLD).opacity(0.4), lineWidth: 1)
        }
    }
}

// MARK: - Step 3

private struct GuidedStep3: View {
    let fund: FundData
    let showShares: Bool
    let exitedPosition: Bool
    let withdrawalIsTooLarge: Bool
    let amountValidationError: String?
    let equityBeforeValidationError: String?
    let equityAfterValidationError: String?
    @Binding var date: Date
    @Binding var action: FundAction
    @Binding var actualAmount: String
    @Binding var equityBefore: String
    @Binding var equityAfter: String
    @Binding var sharesBinding: String
    @Binding var deposit: String
    @Binding var withdrawal: String
    @Binding var dividend: String
    @Binding var marginAvailable: String
    @Binding var marginBorrowed: String
    @Binding var cashInterest: String
    @Binding var fee: String
    @Binding var notes: String
    let onSyncEquityAfter: () -> Void
    let onSyncAmount: () -> Void

    private enum EntryField: Hashable { case amount, equityBefore, equityAfter }
    @FocusState private var focusedField: EntryField?

    private var dd: Int { fund.config.dollarDec }
    private var features: FundTypeFeatures { getFeatures(fund.config.fund_type) }
    private var isCash: Bool { isCashFund(fund.config.fund_type) }

    private var parsedShares: Double { parseFormulaValue(sharesBinding) }

    private var allowedActions: [FundAction] {
        isCash ? [.DEPOSIT, .WITHDRAW, .HOLD] : [.BUY, .SELL, .HOLD]
    }

    private struct DetailRow: Identifiable {
        let id: String
        let label: String
        let text: Binding<String>
        /// Sign affix shown to the left of the value; when "-" is passed,
        /// NumericFieldRow strips redundant leading minus signs on plain numbers.
        let sign: String?
        let placeholder: String
    }

    private var detailRows: [DetailRow] {
        var rows: [DetailRow] = []
        if features.supportsShares && !showShares && action != .HOLD {
            rows.append(DetailRow(id: "shares", label: "Shares / Units", text: $sharesBinding, sign: nil, placeholder: "0"))
        }
        if features.supportsDividends {
            rows.append(DetailRow(id: "dividend", label: "Dividend ($)", text: $dividend, sign: nil, placeholder: "0.00"))
        }
        if features.supportsMargin {
            rows.append(DetailRow(id: "margin_avail", label: "Margin available ($)", text: $marginAvailable, sign: nil, placeholder: "0.00"))
            rows.append(DetailRow(id: "margin_borrow", label: "Margin borrowed ($)", text: $marginBorrowed, sign: "-", placeholder: "0.00"))
        }
        if isCash {
            rows.append(DetailRow(id: "cash_interest", label: "Interest earned ($)", text: $cashInterest, sign: nil, placeholder: "0.00"))
            rows.append(DetailRow(id: "fee", label: "Fee ($)", text: $fee, sign: "-", placeholder: "0.00"))
        } else {
            rows.append(DetailRow(id: "fee", label: "Fee ($)", text: $fee, sign: "-", placeholder: "0.00"))
            rows.append(DetailRow(id: "deposit", label: "Deposit ($)", text: $deposit, sign: nil, placeholder: "0.00"))
            rows.append(DetailRow(id: "withdrawal", label: "Withdrawal ($)", text: $withdrawal, sign: "-", placeholder: "0.00"))
        }
        return rows
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                VStack(alignment: .leading, spacing: 6) {
                    summaryCard
                    if isCash && withdrawalIsTooLarge {
                        Text(cashWithdrawalTooLargeMessage)
                            .font(.caption)
                            .foregroundStyle(.destructiveText)
                            .padding(.horizontal, 4)
                    }
                }
                .padding(.horizontal, 20)
                .padding(.top, 16)

                if !detailRows.isEmpty {
                    detailsCard
                        .padding(.horizontal, 20)
                }

                notesCard
                    .padding(.horizontal, 20)

                Spacer(minLength: 8)
            }
        }
        .scrollDismissesKeyboard(.interactively)
        .background(Color.bg, ignoresSafeAreaEdges: .all)
    }

    // MARK: Summary card (editable entry)

    @ViewBuilder
    private var summaryCard: some View {
        VStack(spacing: 0) {
            summaryRow("Fund", value: "\(fund.ticker.uppercased()) (\(fund.platform))")
            Divider()
            dateRow
            Divider()
            actionRow
            if action != .HOLD {
                Divider()
                NumericFieldRow(
                    label: "Amount ($)",
                    placeholder: "0.00",
                    text: $actualAmount,
                    allowNegative: isCash,
                    externalError: amountValidationError
                )
                    .focused($focusedField, equals: .amount)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                if showShares && parsedShares > 0 {
                    Divider()
                    summaryRow("Shares", value: cleanShares(parsedShares))
                }
            }
            Divider()
            NumericFieldRow(
                label: isCash ? "Cash Balance Before ($)" : "Equity before ($)",
                placeholder: "0.00",
                text: $equityBefore,
                allowNegative: false,
                externalError: equityBeforeValidationError
            )
                .focused($focusedField, equals: .equityBefore)
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
            if action != .HOLD {
                Divider()
                equityAfterRow
            }
        }
        .background {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color.bgCard)
        }
        .onChange(of: actualAmount) { _, _ in
            if focusedField == .amount { onSyncEquityAfter() }
        }
        .onChange(of: equityBefore) { _, _ in
            if focusedField == .equityBefore { onSyncEquityAfter() }
        }
        .onChange(of: equityAfter) { _, _ in
            if focusedField == .equityAfter { onSyncAmount() }
        }
        .onChange(of: action) { _, _ in onSyncEquityAfter() }
    }

    @ViewBuilder
    private var dateRow: some View {
        HStack {
            Text("Date")
                .font(.subheadline)
                .foregroundStyle(.textMuted)
                .accessibilityHidden(true)
            Spacer()
            DatePicker("", selection: $date, displayedComponents: .date)
                .labelsHidden()
                .accessibilityLabel("Date")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
    }

    @ViewBuilder
    private var actionRow: some View {
        HStack {
            Text("Action")
                .font(.subheadline)
                .foregroundStyle(.textMuted)
                .accessibilityHidden(true)
            Spacer()
            Picker("", selection: $action) {
                ForEach(allowedActions, id: \.self) { a in
                    Text(a.rawValue).tag(a)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .accessibilityLabel("Action")
            .frame(maxWidth: 220)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
    }

    @ViewBuilder
    private var equityAfterRow: some View {
        if exitedPosition {
            summaryRow(
                "Equity after",
                value: "\(formatCurrency(0, decimals: dd)) (exited)",
                color: .mint
            )
        } else if isCash && withdrawalIsTooLarge {
            summaryRow(
                "Cash Balance After ($)",
                value: "—",
                color: .destructiveText
            )
        } else {
            NumericFieldRow(
                label: isCash ? "Cash Balance After ($)" : "Equity after ($)",
                placeholder: "0.00",
                text: $equityAfter,
                allowNegative: false,
                externalError: equityAfterValidationError
            )
                .focused($focusedField, equals: .equityAfter)
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
        }
    }

    // MARK: Details card (editable optional fields)

    @ViewBuilder
    private var detailsCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Details (optional)")
                .font(.caption).fontWeight(.semibold).tracking(1)
                .foregroundStyle(.textMuted)
                .sectionHeading()
                .padding(.horizontal, 14)
                .padding(.top, 12)
                .padding(.bottom, 6)

            ForEach(Array(detailRows.enumerated()), id: \.element.id) { idx, row in
                if idx > 0 {
                    Divider().padding(.leading, 14)
                }
                NumericFieldRow(
                    label: row.label,
                    placeholder: row.placeholder,
                    text: row.text,
                    sign: row.sign,
                    quantity: row.id == "shares"
                )
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
            }
        }
        .background {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color.bgCard)
        }
    }

    // MARK: Notes

    @ViewBuilder
    private var notesCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Notes (optional)")
                .font(.caption).foregroundStyle(.textMuted)
                .accessibilityHidden(true)
            TextField("", text: $notes, prompt: Text("Anything to remember about this entry?").foregroundStyle(.placeholderText))
                .accessibilityLabel("Notes")
                .padding(12)
                .background {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Color.bgCard)
                }
        }
    }

    @ViewBuilder
    private func summaryRow(_ label: String, value: String, color: Color = .textPrimary) -> some View {
        HStack {
            Text(label)
                .font(.subheadline)
                .foregroundStyle(.textMuted)
            Spacer()
            Text(value)
                .font(.subheadline).fontWeight(.medium)
                .foregroundStyle(color)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
    }
}
