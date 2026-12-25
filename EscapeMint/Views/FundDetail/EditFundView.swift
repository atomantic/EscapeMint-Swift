import SwiftUI

struct EditFundView: View {
    @Environment(\.dismiss) private var dismiss
    let fund: FundData
    let onSaved: (String) -> Void
    var onDeleted: (() -> Void)?

    @State private var platform: String
    @State private var ticker: String
    @State private var targetApy: String
    @State private var inputMin: String
    @State private var inputMid: String
    @State private var inputMax: String
    @State private var intervalDays: String
    @State private var maxAtPct: String
    @State private var minProfitUsd: String
    @State private var category: FundCategory
    @State private var status: FundStatus
    @State private(set) var accumulate: Bool
    @State private(set) var manageCash: Bool
    @State private var marginEnabled: Bool
    @State private var dividendReinvest: Bool
    @State private var interestReinvest: Bool
    @State private var expenseFromFund: Bool
    @State private var dollarDecimals: String
    @State private var equityInput: EquityInputMethod
    @State private var fallbackEnabled: Bool
    @State private var fallbackTicker: String
    @State private var fallbackDrawdownPct: String
    @State private var fallbackMADays: String
    @State private var showDeleteConfirm = false
    @State private var isSaving = false
    @State private var selectedTab = 0

    init(fund: FundData, onSaved: @escaping (String) -> Void, onDeleted: (() -> Void)? = nil) {
        self.fund = fund
        self.onSaved = onSaved
        self.onDeleted = onDeleted
        _platform = State(initialValue: fund.platform)
        _ticker = State(initialValue: fund.ticker)
        _targetApy = State(initialValue: cleanNum((fund.config.target_apy ?? 0) * 100))
        _inputMin = State(initialValue: cleanNum(fund.config.input_min_usd))
        _inputMid = State(initialValue: cleanNum(fund.config.input_mid_usd))
        _inputMax = State(initialValue: cleanNum(fund.config.input_max_usd))
        _intervalDays = State(initialValue: String(fund.config.interval_days ?? 7))
        _maxAtPct = State(initialValue: maxThresholdDisplay(stored: fund.config.max_at_pct))
        _minProfitUsd = State(initialValue: cleanNum(fund.config.min_profit_usd))
        _category = State(initialValue: fund.config.category ?? .volatility)
        _status = State(initialValue: fund.config.status ?? .active)
        // Start from what the engine assumes for a missing flag, so saving can't change it.
        _accumulate = State(initialValue: fund.config.accumulates)
        _manageCash = State(initialValue: fund.config.managesOwnCash)
        _marginEnabled = State(initialValue: fund.config.margin_enabled ?? false)
        // Engine treats a missing flag as on (`!= false`), so default to true here too.
        _dividendReinvest = State(initialValue: fund.config.dividend_reinvest ?? true)
        _interestReinvest = State(initialValue: fund.config.interest_reinvest ?? true)
        _expenseFromFund = State(initialValue: fund.config.expense_from_fund ?? true)
        _dollarDecimals = State(initialValue: fund.config.dollar_decimals.map(String.init) ?? "2")
        _equityInput = State(initialValue: fund.config.effectiveEquityInput)
        _fallbackEnabled = State(initialValue: fund.config.fallbackEnabled)
        _fallbackTicker = State(initialValue: fund.config.fallback_ticker ?? LeveragedPairs.suggestedUnderlying(for: fund.ticker) ?? "")
        _fallbackDrawdownPct = State(initialValue: cleanNum((fund.config.fallback_drawdown ?? 0.60) * 100))
        _fallbackMADays = State(initialValue: String(fund.config.fallback_ma_days ?? 200))
    }

    init(fund: FundData, onSaved: @escaping () -> Void, onDeleted: (() -> Void)? = nil) {
        self.init(fund: fund, onSaved: { _ in onSaved() }, onDeleted: onDeleted)
    }

    private var isTradingFund: Bool {
        fund.config.fund_type?.isTradingType ?? false
    }

    private var features: FundTypeFeatures {
        getFeatures(fund.config.fund_type)
    }

    var body: some View {
        NavigationStack {
            Form {
                if isTradingFund {
                    Picker("", selection: $selectedTab) {
                        Text("General").tag(0)
                        Text("DCA").tag(1)
                        Text("Options").tag(2)
                    }
                    .pickerStyle(.segmented)
                    .accessibilityLabel("Edit Fund Section")
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)

                    FormValidationBanner(issues: offTabIssues) { tab in
                        selectedTab = tab
                    }
                }

                switch selectedTab {
                case 0: generalTab
                case 1: dcaTab
                case 2: optionsTab
                default: generalTab
                }

                Section {
                    Button("Delete Fund", role: .destructive) {
                        showDeleteConfirm = true
                    }
                }
            }
            .formStyle(.grouped)
            .navigationTitle("Edit \(fund.ticker.uppercased())")
            #if os(macOS)
            .frame(minWidth: 420)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save() }
                        .disabled(isSaving || !canSave)
                }
            }
            .confirmationDialog("Delete \(fund.id)?", isPresented: $showDeleteConfirm, titleVisibility: .visible) {
                Button("Delete", role: .destructive) { deleteFund() }
            } message: {
                Text("This will permanently delete all entries and configuration.")
            }
            .debouncedErrorAnnouncement(identityError)
        }
    }

    // MARK: - Tabs

    @ViewBuilder
    private var generalTab: some View {
        Section("Identity") {
            TextField("Platform", text: $platform)
                .autocorrectionDisabled()
                .noAutoCapitalization()
                .accessibilityLabel("Platform")
                .accessibilityHint(platformAccessibilityHint)
            TextField("Ticker", text: $ticker)
                .autocorrectionDisabled()
                .noAutoCapitalization()
                .accessibilityLabel("Ticker")
                .accessibilityHint(tickerAccessibilityHint)
                .onChange(of: ticker) { _, newValue in
                    ticker = newValue.lowercased().filter { $0.isLetter || $0.isNumber || $0 == "-" }
                }
            if let identityError {
                Label(identityError, systemImage: "exclamationmark.triangle")
                    .font(.callout)
                    .foregroundStyle(Color.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }

        Section("Status") {
            Picker("Status", selection: $status) {
                Text("Active").tag(FundStatus.active)
                Text("Closed").tag(FundStatus.closed)
            }
            Picker("Category", selection: $category) {
                ForEach(FundCategory.allCases, id: \.self) { cat in
                    Text(categoryConfig[cat]?.label ?? cat.rawValue).tag(cat)
                }
            }
        }

        Section("Display") {
            dcaTipField("Dollar decimals", tip: "Number of decimal places for dollar values. Use 5 for low-price crypto like DOGE ($0.09424).", text: $dollarDecimals, placeholder: "2", kind: .integer)
        }

        if !isCashFund(fund.config.fund_type) {
            Section {
                Picker("Equity input", selection: $equityInput) {
                    Text("Direct (enter portfolio value)").tag(EquityInputMethod.direct)
                    Text("Shares × price").tag(EquityInputMethod.shares_price)
                }
            } header: {
                Text("Guided Entry")
            } footer: {
                Text("Shares × price is useful for platforms like Crypto.com where you observe holdings and price separately rather than a portfolio value.")
            }
        }
    }

    @ViewBuilder
    private var dcaTab: some View {
        Section("DCA Strategy") {
            dcaTipField("Target APY (%)", tip: DCAHelp.targetApy, text: $targetApy)
            dcaTipField("Interval (days)", tip: DCAHelp.interval, text: $intervalDays, kind: .integer)
        }

        Section("DCA Amounts") {
            dcaTipField("Min ($) — at/above target", tip: DCAHelp.minDCA, text: $inputMin)
            dcaTipField("Mid ($) — below target", tip: DCAHelp.midDCA, text: $inputMid)
            dcaTipField("Max ($) — significant loss", tip: DCAHelp.maxDCA, text: $inputMax)
            dcaTipField("Max threshold (% loss)", tip: DCAHelp.maxThreshold, text: $maxAtPct)
        }
    }

    @ViewBuilder
    private var optionsTab: some View {
        Section("Sell & Cash") {
            dcaTipField("Min profit ($) to sell", tip: DCAHelp.minProfit, text: $minProfitUsd)
            dcaTipToggle("Accumulate mode", tip: DCAHelp.accumulate, isOn: $accumulate)
            dcaTipToggle("Manage cash in fund", tip: DCAHelp.manageCash, isOn: $manageCash)
            if features.supportsMargin {
                dcaTipToggle("Margin enabled", tip: "Enable margin tracking for this fund", isOn: $marginEnabled)
            }
        }

        Section("Cash flows") {
            dcaTipToggle("Reinvest dividends", tip: DCAHelp.dividendReinvest, isOn: $dividendReinvest)
            dcaTipToggle("Reinvest interest", tip: DCAHelp.interestReinvest, isOn: $interestReinvest)
            dcaTipToggle("Pay expenses from fund", tip: DCAHelp.expenseFromFund, isOn: $expenseFromFund)
        }

        fallbackSection
    }

    @ViewBuilder
    private var fallbackSection: some View {
        Section {
            dcaTipToggle("1x fallback", tip: DCAHelp.fallback, isOn: $fallbackEnabled)
                .onChange(of: fallbackEnabled) { _, isOn in
                    if isOn && fallbackTicker.isEmpty {
                        fallbackTicker = LeveragedPairs.suggestedUnderlying(for: ticker) ?? ""
                    }
                }
            if fallbackEnabled {
                dcaTipField("1x ticker", tip: DCAHelp.fallbackTicker, text: $fallbackTicker, placeholder: "QQQ", kind: .text)
                dcaTipField("Drawdown (%)", tip: DCAHelp.fallbackDrawdown, text: $fallbackDrawdownPct, placeholder: "60")
                dcaTipField("Moving average (days)", tip: DCAHelp.fallbackMA, text: $fallbackMADays, placeholder: "200", kind: .integer)
            }
        } header: {
            Text("Leveraged-fund fallback")
        } footer: {
            Text("Leave this off for ordinary funds. For TQQQ, SOXL, or SPXL in a long bear, it sends the next buy to the 1x fund after a deep drop or a broken trend, then back when the trend recovers. Shares already held stay put. Do not use margin.")
        }
    }

    private var identityError: String? {
        fundIdentityValidationError(platform: platform, ticker: ticker)
    }

    private var platformAccessibilityHint: String {
        let clean = platform.trimmingCharacters(in: .whitespacesAndNewlines)
        if clean.isEmpty { return "Platform is required." }
        if !FundStore.isSafeFundID(clean) {
            return "Platform cannot contain slashes or null characters."
        }
        return ""
    }

    private var tickerAccessibilityHint: String {
        let clean = ticker.trimmingCharacters(in: .whitespacesAndNewlines)
        if clean.isEmpty { return "Ticker is required." }
        if !FundStore.isSafeFundID(clean) {
            return "Ticker cannot contain slashes or null characters."
        }
        return ""
    }

    private func invalidNumericFieldNames(in tab: Int) -> [String] {
        switch tab {
        case 0:
            return isValidNumericInput(dollarDecimals, kind: .integer) ? [] : ["Dollar decimals"]
        case 1:
            let checks: [(String, String, NumericFieldKind)] = [
                ("Target APY", targetApy, .decimal),
                ("Interval", intervalDays, .integer),
                ("Min DCA", inputMin, .decimal),
                ("Mid DCA", inputMid, .decimal),
                ("Max DCA", inputMax, .decimal),
                ("Max threshold", maxAtPct, .decimal),
            ]
            return checks.compactMap { isValidNumericInput($0.1, kind: $0.2) ? nil : $0.0 }
        case 2:
            var checks: [(String, String, NumericFieldKind)] = [
                ("Min profit", minProfitUsd, .decimal),
            ]
            if isTradingFund && fallbackEnabled {
                checks += [
                    ("Drawdown", fallbackDrawdownPct, .decimal),
                    ("Moving average", fallbackMADays, .integer),
                ]
            }
            return checks.compactMap { isValidNumericInput($0.1, kind: $0.2) ? nil : $0.0 }
        default:
            return []
        }
    }

    private var offTabIssues: [TabValidationIssue] {
        guard isTradingFund else { return [] }
        var issues: [TabValidationIssue] = []
        if selectedTab != 0 {
            var generalProblems: [String] = []
            if let identityError {
                generalProblems.append(identityError)
            }
            let invalidGeneral = invalidNumericFieldNames(in: 0)
            if !invalidGeneral.isEmpty {
                generalProblems.append("Invalid values: \(invalidGeneral.joined(separator: ", ")).")
            }
            if !generalProblems.isEmpty {
                issues.append(TabValidationIssue(
                    tabIndex: 0,
                    tabName: "General",
                    message: "General tab: \(generalProblems.joined(separator: " "))"
                ))
            }
        }
        if selectedTab != 1 {
            let invalidDCA = invalidNumericFieldNames(in: 1)
            if !invalidDCA.isEmpty {
                issues.append(TabValidationIssue(
                    tabIndex: 1,
                    tabName: "DCA",
                    message: "DCA tab has invalid values: \(invalidDCA.joined(separator: ", "))."
                ))
            }
        }
        if selectedTab != 2 {
            let invalidOptions = invalidNumericFieldNames(in: 2)
            if !invalidOptions.isEmpty {
                issues.append(TabValidationIssue(
                    tabIndex: 2,
                    tabName: "Options",
                    message: "Options tab has invalid values: \(invalidOptions.joined(separator: ", "))."
                ))
            }
        }
        return issues
    }

    /// Save is blocked while the identity is unsafe or any number field can't be read.
    private var canSave: Bool {
        identityError == nil && numericFieldsValid
    }

    private var numericFieldsValid: Bool {
        invalidNumericFieldNames(in: 0).isEmpty
            && invalidNumericFieldNames(in: 1).isEmpty
            && invalidNumericFieldNames(in: 2).isEmpty
    }

    private func save() {
        guard !isSaving, canSave else { return }
        isSaving = true

        var config = fund.config
        config.target_apy = (parseDecimalInput(targetApy) ?? 0) / 100
        config.input_min_usd = parseDecimalInput(inputMin) ?? 0
        config.input_mid_usd = parseDecimalInput(inputMid) ?? 0
        config.input_max_usd = parseDecimalInput(inputMax) ?? 0
        config.interval_days = parseIntegerInput(intervalDays) ?? 7
        config.max_at_pct = maxThresholdStored(entered: maxAtPct)
        config.min_profit_usd = parseDecimalInput(minProfitUsd) ?? 0
        config.category = category
        config.status = status
        config.accumulate = accumulate
        config.manage_cash = manageCash
        config.margin_enabled = marginEnabled
        config.dividend_reinvest = dividendReinvest
        config.interest_reinvest = interestReinvest
        config.expense_from_fund = expenseFromFund
        let dd = parseIntegerInput(dollarDecimals) ?? 2
        config.dollar_decimals = dd == 2 ? nil : dd
        config.equity_input = equityInput == .direct ? nil : equityInput
        let cleanTicker = ticker.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if fallbackEnabled {
            config.fallback_enabled = true
            let typed = fallbackTicker.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            config.fallback_ticker = typed.isEmpty ? LeveragedPairs.suggestedUnderlying(for: cleanTicker) : typed
            let drawdown = (parseDecimalInput(fallbackDrawdownPct) ?? 60) / 100
            config.fallback_drawdown = drawdown > 0 ? drawdown : 0.60
            let days = parseIntegerInput(fallbackMADays) ?? 200
            config.fallback_ma_days = days > 0 ? days : 200
        } else if fund.config.fallback_enabled != nil {
            config.fallback_enabled = false
        } else {
            config.fallback_enabled = nil
        }

        let cleanPlatform = platform.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let platformChanged = cleanPlatform != fund.platform
        let tickerChanged = cleanTicker != fund.ticker
        let oldId = fund.id
        let normalizedOldId = "\(fund.platform.lowercased())-\(fund.ticker.lowercased())"
        let normalizedNewId = "\(cleanPlatform)-\(cleanTicker)"
        let identityChanged = (platformChanged || tickerChanged) && normalizedNewId != normalizedOldId

        dismiss()

        let store = FundDataStore.shared
        Task {
            let resultingId: String
            if identityChanged {
                // Metadata only: the store applies it to the live fund's current entries.
                await store.renameFund(from: oldId, platform: cleanPlatform, ticker: cleanTicker, config: config)
                if store.fund(byId: oldId) != nil {
                    resultingId = oldId
                } else if let renamed = store.funds.first(where: { $0.platform == cleanPlatform && $0.ticker == cleanTicker }) {
                    resultingId = renamed.id
                } else {
                    resultingId = normalizedNewId
                }
            } else {
                await store.updateConfig(fundId: oldId, config: config)
                resultingId = oldId
            }
            onSaved(resultingId)
        }
    }

    private func deleteFund() {
        Task {
            await FundDataStore.shared.deleteFund(id: fund.id)
            dismiss()
            onDeleted?() ?? onSaved(fund.id)
        }
    }

}
