import SwiftUI

/// Layout adapter for shared fund form sections (`.grouped` for iOS/`EditFundView`, `.macCard` for macOS `CreateFundView`).
enum FundFormStyle: Sendable {
    case grouped
    case macCard
}

/// Controls how fallback settings are normalized onto `FundConfig` during save.
enum FundFallbackSaveMode: Equatable, Sendable {
    case create(isTradingFund: Bool)
    case edit(existingEnabled: Bool?)
}

/// Shared form state for DCA, sell/cash, and leveraged-fund fallback inputs.
struct FundFormFields: Equatable, Sendable {
    var targetApy: String = "25"
    var inputMin: String = "100"
    var inputMid: String = "150"
    var inputMax: String = "200"
    var intervalDays: String = "7"
    var minProfit: String = "100"
    var maxAtPct: String = "25"
    var cashApy: String = "4.4"
    var originalCashApy: Double?
    var accumulate: Bool = true
    var manageCash: Bool = false
    var marginEnabled: Bool = false
    var fallbackEnabled: Bool = false
    var fallbackTicker: String = ""
    var fallbackDrawdownPct: String = "60"
    var fallbackMADays: String = "200"
}

extension FundFormFields {
    init(from fund: FundData) {
        targetApy = cleanNum((fund.config.target_apy ?? 0) * 100)
        inputMin = cleanNum(fund.config.input_min_usd)
        inputMid = cleanNum(fund.config.input_mid_usd)
        inputMax = cleanNum(fund.config.input_max_usd)
        intervalDays = String(fund.config.interval_days ?? 7)
        minProfit = cleanNum(fund.config.min_profit_usd)
        maxAtPct = maxThresholdDisplay(stored: fund.config.max_at_pct)
        originalCashApy = fund.config.cash_apy
        cashApy = cashApyDisplay(stored: fund.config.cash_apy)
        // Start from what the engine assumes for a missing flag, so saving can't change it.
        accumulate = fund.config.accumulates
        manageCash = fund.config.managesOwnCash
        marginEnabled = fund.config.margin_enabled ?? false
        fallbackEnabled = fund.config.fallbackEnabled
        fallbackTicker = fund.config.fallback_ticker ?? LeveragedPairs.suggestedUnderlying(for: fund.ticker) ?? ""
        fallbackDrawdownPct = cleanNum((fund.config.fallback_drawdown ?? 0.60) * 100)
        fallbackMADays = String(fund.config.fallback_ma_days ?? 200)
    }

    init(defaultsFor fundType: FundType) {
        applyDefaults(for: fundType)
    }

    mutating func applyDefaults(for fundType: FundType) {
        guard let defaults = fundTypeDefaults[fundType] else { return }
        targetApy = String(Int((defaults.target_apy ?? 0) * 100))
        inputMin = String(Int(defaults.input_min_usd ?? 0))
        inputMid = String(Int(defaults.input_mid_usd ?? 0))
        inputMax = String(Int(defaults.input_max_usd ?? 0))
        intervalDays = String(defaults.interval_days ?? 7)
        minProfit = String(Int(defaults.min_profit_usd ?? 0))
        maxAtPct = maxThresholdDisplay(stored: defaults.max_at_pct)
        originalCashApy = nil
        cashApy = cashApyDisplay(stored: defaults.cash_apy)
        accumulate = defaults.accumulate ?? true
        manageCash = defaults.manage_cash ?? true
        marginEnabled = defaults.margin_enabled ?? false
    }

    /// Adapts form fields when switching `fundType` without wiping strategy parameters.
    /// Updates type-specific capabilities (such as disabling margin on types that do not support it)
    /// and updates `cashApy` only when it still matches the previous type's default and is not preset-backed.
    mutating func adaptForFundTypeChange(
        from oldType: FundType,
        to newType: FundType,
        hasPreset: Bool
    ) {
        if !getFeatures(newType).supportsMargin {
            marginEnabled = false
        }
        if !hasPreset {
            let previousDefaultCashApy = cashApyDisplay(stored: fundTypeDefaults[oldType]?.cash_apy)
            if cashApy == previousDefaultCashApy {
                cashApy = cashApyDisplay(stored: fundTypeDefaults[newType]?.cash_apy)
            }
        }
    }

    struct NumericCheck: Equatable, Sendable {
        let label: String
        let value: String
        let kind: NumericFieldKind
    }

    /// Labeled numeric checks for the DCA strategy and amount fields.
    var dcaChecks: [NumericCheck] {
        [
            NumericCheck(label: "Target APY", value: targetApy, kind: .decimal),
            NumericCheck(label: "Interval", value: intervalDays, kind: .nonNegativeDays),
            NumericCheck(label: "Min DCA", value: inputMin, kind: .decimal),
            NumericCheck(label: "Mid DCA", value: inputMid, kind: .decimal),
            NumericCheck(label: "Max DCA", value: inputMax, kind: .decimal),
            NumericCheck(label: "Max threshold", value: maxAtPct, kind: .decimal),
        ]
    }

    /// Validation kind for `cashApy`: enforces non-negative decimals while allowing an
    /// unchanged legacy negative rate loaded from an existing fund to pass validation.
    var cashApyValidationKind: NumericFieldKind {
        if let originalCashApy, originalCashApy < 0 {
            return .nonNegativeDecimalOrLegacy(cashApyDisplay(stored: originalCashApy))
        }
        return .nonNegativeDecimal
    }

    /// Resolves the stored `cash_apy` decimal rate for edit-mode saves.
    /// Preserves the exact optional original value when the text field is unchanged.
    func resolvedCashApy(original: Double?, locale: Locale = .current) -> Double? {
        if cashApy == cashApyDisplay(stored: original) {
            return original
        }
        if let parsed = parseDecimalInput(cashApy, locale: locale) {
            return parsed / 100
        }
        return original != nil ? 0 : nil
    }

    /// Labeled numeric checks for the options tab (Min profit, optional caller checks, and fallback fields when visible).
    func optionsChecks(
        isTradingFund: Bool,
        extraChecks: [NumericCheck] = []
    ) -> [NumericCheck] {
        var checks: [NumericCheck] = [
            NumericCheck(label: "Min profit", value: minProfit, kind: .decimal),
            NumericCheck(label: "Cash APY", value: cashApy, kind: cashApyValidationKind),
        ]
        checks.append(contentsOf: extraChecks)
        if isTradingFund && fallbackEnabled {
            checks += [
                NumericCheck(label: "Drawdown", value: fallbackDrawdownPct, kind: .decimal),
                NumericCheck(label: "Moving average", value: fallbackMADays, kind: .positiveDays),
            ]
        }
        return checks
    }

    static func validationPairs(for checks: [NumericCheck]) -> [(String, NumericFieldKind)] {
        checks.map { ($0.value, $0.kind) }
    }

    static func invalidFieldNames(in checks: [NumericCheck], locale: Locale = .current) -> [String] {
        checks.compactMap { isValidNumericInput($0.value, kind: $0.kind, locale: locale) ? nil : $0.label }
    }

    var dcaValidationChecks: [(String, NumericFieldKind)] {
        Self.validationPairs(for: dcaChecks)
    }

    func optionsValidationChecks(
        isTradingFund: Bool,
        extraChecks: [NumericCheck] = []
    ) -> [(String, NumericFieldKind)] {
        Self.validationPairs(for: optionsChecks(isTradingFund: isTradingFund, extraChecks: extraChecks))
    }

    func invalidDCAFieldNames(locale: Locale = .current) -> [String] {
        Self.invalidFieldNames(in: dcaChecks, locale: locale)
    }

    func invalidOptionsFieldNames(
        isTradingFund: Bool,
        extraChecks: [NumericCheck] = [],
        locale: Locale = .current
    ) -> [String] {
        Self.invalidFieldNames(in: optionsChecks(isTradingFund: isTradingFund, extraChecks: extraChecks), locale: locale)
    }

    /// Validates the 7 common DCA/sell fields, caller-specific `extraChecks`, and fallback fields when visible.
    func numericFieldsValid(
        isTradingFund: Bool,
        extraChecks: [(String, NumericFieldKind)] = [],
        locale: Locale = .current
    ) -> Bool {
        let checks = dcaValidationChecks + optionsValidationChecks(isTradingFund: isTradingFund) + extraChecks
        return checks.allSatisfy { isValidNumericInput($0.0, kind: $0.1, locale: locale) }
    }

    /// Normalizes fallback fields onto `config` for create mode (`"qqq"` default) or edit mode (`nil` preservation).
    func applyFallback(to config: inout FundConfig, ticker: String, mode: FundFallbackSaveMode) {
        let cleanTicker = ticker.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        switch mode {
        case .create(let isTradingFund):
            guard isTradingFund && fallbackEnabled else { return }
            applyEnabledFallback(to: &config, cleanTicker: cleanTicker, defaultTicker: "qqq")
        case .edit(let existingEnabled):
            if fallbackEnabled {
                applyEnabledFallback(to: &config, cleanTicker: cleanTicker, defaultTicker: nil)
            } else {
                config.fallback_enabled = existingEnabled != nil ? false : nil
            }
        }
    }

    private func applyEnabledFallback(to config: inout FundConfig, cleanTicker: String, defaultTicker: String?) {
        config.fallback_enabled = true
        let typed = fallbackTicker.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        config.fallback_ticker = typed.isEmpty ? (LeveragedPairs.suggestedUnderlying(for: cleanTicker) ?? defaultTicker) : typed
        let drawdown = (parseDecimalInput(fallbackDrawdownPct) ?? 60) / 100
        config.fallback_drawdown = drawdown > 0 ? drawdown : 0.60
        let days = parseIntegerInput(fallbackMADays) ?? 200
        config.fallback_ma_days = days > 0 ? days : 200
    }
}

// MARK: - Style-Adapted Form Rows

@MainActor
var fundFormDivider: some View {
    Divider().overlay(Color.bgInput)
}

private struct FundFormTipFieldView: View {
    let label: String
    let tip: String
    @Binding var text: String
    let placeholder: String
    let kind: NumericFieldKind
    let style: FundFormStyle

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .body) private var groupedFieldMinWidth: CGFloat = 100
    @ScaledMetric(relativeTo: .callout) private var macCardFieldMinWidth: CGFloat = 92
    @ScaledMetric(relativeTo: .callout) private var macCardRowMinHeight: CGFloat = 44

    private var fieldMinWidth: CGFloat {
        switch style {
        case .grouped: groupedFieldMinWidth
        case .macCard: macCardFieldMinWidth
        }
    }

    var body: some View {
        let errorText = numericInputValidationError(text, kind: kind)
        let isAccessibility = dynamicTypeSize.isAccessibilitySize
        let stackAlignment: HorizontalAlignment = switch style {
        case .grouped: .leading
        case .macCard: isAccessibility ? .leading : .trailing
        }

        applyRowFrame {
            VStack(alignment: stackAlignment, spacing: 2) {
                AdaptiveStack(
                    horizontalAlignment: .leading,
                    verticalAlignment: .center,
                    horizontalSpacing: style == .macCard ? 12 : 8,
                    verticalSpacing: 4
                ) {
                    applyLabelStyle {
                        InfoTipLabel(label: label, tip: tip)
                    }
                    if !isAccessibility {
                        Spacer(minLength: style == .macCard ? 12 : nil)
                    }
                    applyFieldStyle {
                        TextField("", text: $text, prompt: Text(placeholder))
                            .multilineTextAlignment(isAccessibility ? .leading : .trailing)
                            .frame(minWidth: fieldMinWidth, minHeight: Layout.minAccessibleTargetSize)
                    }
                    .accessibilityLabel(label)
                    .accessibilityHint(errorText ?? "")
                }
                if let errorText {
                    Text(errorText).font(.caption).foregroundStyle(.destructiveText)
                }
            }
        }
        .debouncedErrorAnnouncement(errorText.map { "\(label): \($0)" })
    }

    @ViewBuilder
    private func applyLabelStyle<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        switch style {
        case .grouped:
            content()
        case .macCard:
            content()
                .font(.callout)
                .foregroundStyle(.textSecondary)
        }
    }

    @ViewBuilder
    private func applyFieldStyle<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        switch style {
        case .grouped:
            applyInputTraits(to: content())
        case .macCard:
            content()
                .textFieldStyle(.plain)
                .foregroundStyle(.textPrimary)
        }
    }

    @ViewBuilder
    private func applyInputTraits<Content: View>(to content: Content) -> some View {
        let traits = kind.inputTraits
        switch (traits.keyboard, traits.capitalization) {
        case (.decimalPad, .standard):
            content
                .numericKeyboard()
                .autocorrectionDisabled(traits.disablesAutocorrection)
        case (.decimalPad, .uppercase):
            content
                .numericKeyboard()
                .uppercaseCapitalization()
                .autocorrectionDisabled(traits.disablesAutocorrection)
        case (.standard, .uppercase):
            content
                .uppercaseCapitalization()
                .autocorrectionDisabled(traits.disablesAutocorrection)
        case (.standard, .standard):
            content
                .autocorrectionDisabled(traits.disablesAutocorrection)
        }
    }

    @ViewBuilder
    private func applyRowFrame<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        switch style {
        case .grouped:
            content()
        case .macCard:
            content()
                .frame(maxWidth: .infinity)
                .frame(minHeight: max(macCardRowMinHeight, Layout.minAccessibleTargetSize))
        }
    }
}

@MainActor @ViewBuilder
func fundFormTipField(_ label: String, tip: String, text: Binding<String>, placeholder: String = "0", kind: NumericFieldKind = .decimal, style: FundFormStyle) -> some View {
    FundFormTipFieldView(label: label, tip: tip, text: text, placeholder: placeholder, kind: kind, style: style)
}

@MainActor @ViewBuilder
func fundFormTipToggle(_ label: String, tip: String, isOn: Binding<Bool>, style: FundFormStyle) -> some View {
    switch style {
    case .grouped:
        dcaTipToggle(label, tip: tip, isOn: isOn)
    case .macCard:
        HStack(spacing: 12) {
            InfoTipLabel(label: label, tip: tip)
                .font(.callout)
                .foregroundStyle(.textSecondary)
            Spacer(minLength: 12)
            Toggle("", isOn: isOn)
                .labelsHidden()
                .accessibilityLabel(label)
        }
        .frame(maxWidth: .infinity)
        .frame(minHeight: 44)
    }
}

// MARK: - Shared Form Sections

struct FundDCAFormSection: View {
    @Binding var fields: FundFormFields
    var useCreatePlaceholders: Bool = false
    var style: FundFormStyle = .grouped

    var body: some View {
        switch style {
        case .grouped:
            Section("DCA Strategy") { strategyRows }
            Section("DCA Amounts") { amountRows }
        case .macCard:
            strategyRows
            fundFormDivider
            amountRows
        }
    }

    @ViewBuilder
    private var strategyRows: some View {
        fundFormTipField("Target APY (%)", tip: DCAHelp.targetApy, text: $fields.targetApy, placeholder: useCreatePlaceholders ? "25" : "0", style: style)
        if style == .macCard { fundFormDivider }
        fundFormTipField("Interval (days)", tip: DCAHelp.interval, text: $fields.intervalDays, placeholder: useCreatePlaceholders ? "7" : "0", kind: .nonNegativeDays, style: style)
    }

    @ViewBuilder
    private var amountRows: some View {
        fundFormTipField("Min ($) — at/above target", tip: DCAHelp.minDCA, text: $fields.inputMin, placeholder: useCreatePlaceholders ? "100" : "0", style: style)
        if style == .macCard { fundFormDivider }
        fundFormTipField("Mid ($) — below target", tip: DCAHelp.midDCA, text: $fields.inputMid, placeholder: useCreatePlaceholders ? "150" : "0", style: style)
        if style == .macCard { fundFormDivider }
        fundFormTipField("Max ($) — significant loss", tip: DCAHelp.maxDCA, text: $fields.inputMax, placeholder: useCreatePlaceholders ? "200" : "0", style: style)
        if style == .macCard { fundFormDivider }
        fundFormTipField("Max threshold (% loss)", tip: DCAHelp.maxThreshold, text: $fields.maxAtPct, placeholder: useCreatePlaceholders ? "25" : "0", style: style)
    }
}

struct FundSellCashFormSection: View {
    @Binding var fields: FundFormFields
    let supportsMargin: Bool
    var minProfitPlaceholder: String = "0"
    var cashApyPlaceholder: String = "0"
    var style: FundFormStyle = .grouped

    var body: some View {
        switch style {
        case .grouped: Section("Sell & Cash") { rows }
        case .macCard: rows
        }
    }

    @ViewBuilder
    private var rows: some View {
        fundFormTipField("Min profit ($) to sell", tip: DCAHelp.minProfit, text: $fields.minProfit, placeholder: minProfitPlaceholder, style: style)
        if style == .macCard { fundFormDivider }
        fundFormTipField("Cash APY (%)", tip: DCAHelp.cashApy, text: $fields.cashApy, placeholder: cashApyPlaceholder, kind: fields.cashApyValidationKind, style: style)
        if style == .macCard { fundFormDivider }
        fundFormTipToggle("Accumulate mode", tip: DCAHelp.accumulate, isOn: $fields.accumulate, style: style)
        if style == .macCard { fundFormDivider }
        fundFormTipToggle("Manage cash in fund", tip: DCAHelp.manageCash, isOn: $fields.manageCash, style: style)
        if supportsMargin {
            if style == .macCard { fundFormDivider }
            fundFormTipToggle("Margin enabled", tip: "Enable margin tracking for this fund", isOn: $fields.marginEnabled, style: style)
        }
    }
}

struct FundFallbackFormSection: View {
    @Binding var fields: FundFormFields
    let ticker: String
    let footer: String
    var style: FundFormStyle = .grouped

    var body: some View {
        switch style {
        case .grouped:
            Section { rows } header: { Text("Leveraged-fund fallback") } footer: { Text(footer) }
        case .macCard:
            VStack(alignment: .leading, spacing: 8) {
                Text("Leveraged-fund fallback")
                    .font(.caption)
                    .fontWeight(.semibold)
                    .foregroundStyle(.textSecondary)
                VStack(spacing: 0) {
                    rows
                }
                Text(footer)
                    .font(.caption)
                    .foregroundStyle(.textMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.top, 8)
        }
    }

    @ViewBuilder
    private var rows: some View {
        fundFormTipToggle("1x fallback", tip: DCAHelp.fallback, isOn: $fields.fallbackEnabled, style: style)
            .onChange(of: fields.fallbackEnabled) { _, isOn in
                if isOn && fields.fallbackTicker.isEmpty {
                    fields.fallbackTicker = LeveragedPairs.suggestedUnderlying(for: ticker) ?? ""
                }
            }
        if fields.fallbackEnabled {
            if style == .macCard { fundFormDivider }
            fundFormTipField("1x ticker", tip: DCAHelp.fallbackTicker, text: $fields.fallbackTicker, placeholder: "QQQ", kind: .ticker, style: style)
            if style == .macCard { fundFormDivider }
            fundFormTipField("Drawdown (%)", tip: DCAHelp.fallbackDrawdown, text: $fields.fallbackDrawdownPct, placeholder: "60", style: style)
            if style == .macCard { fundFormDivider }
            fundFormTipField("Moving average (days)", tip: DCAHelp.fallbackMA, text: $fields.fallbackMADays, placeholder: "200", kind: .positiveDays, style: style)
        }
    }
}
