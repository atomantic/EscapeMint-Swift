import SwiftUI

struct EditFundView: View {
    private static let fallbackFooter = "Leave this off for ordinary funds. For TQQQ, SOXL, or SPXL in a long bear, it sends the next buy to the 1x fund after a deep drop or a broken trend, then back when the trend recovers. Shares already held stay put. Do not use margin."

    @Environment(\.dismiss) private var dismiss
    let fund: FundData
    private let store: FundDataStore?
    let onSaved: (String) -> Void
    var onDeleted: (() -> Void)?

    private var activeStore: FundDataStore {
        store ?? .shared
    }

    @State private var platform: String
    @State private var ticker: String
    @State private var fields: FundFormFields
    @State private var category: FundCategory
    @State private var status: FundStatus
    @State private var dividendReinvest: Bool
    @State private var interestReinvest: Bool
    @State private var expenseFromFund: Bool
    @State private var dollarDecimals: String
    @State private var equityInput: EquityInputMethod
    @State private var showDeleteConfirm = false
    @State private var showDiscardConfirm = false
    @State private var saveError: String? = nil
    @State private var showSaveError = false
    @State private var isSaving = false
    @State private var selectedTab = 0
    private let baselineSnapshot: FormSnapshot

    private struct FormSnapshot: Equatable {
        var platform: String
        var ticker: String
        var fields: FundFormFields
        var category: FundCategory
        var status: FundStatus
        var dividendReinvest: Bool
        var interestReinvest: Bool
        var expenseFromFund: Bool
        var dollarDecimals: String
        var equityInput: EquityInputMethod
    }

    private var currentSnapshot: FormSnapshot {
        FormSnapshot(
            platform: platform,
            ticker: ticker,
            fields: fields,
            category: category,
            status: status,
            dividendReinvest: dividendReinvest,
            interestReinvest: interestReinvest,
            expenseFromFund: expenseFromFund,
            dollarDecimals: dollarDecimals,
            equityInput: equityInput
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

    var accumulate: Bool { fields.accumulate }
    var manageCash: Bool { fields.manageCash }

    init(
        fund: FundData,
        store: FundDataStore? = nil,
        onSaved: @escaping (String) -> Void,
        onDeleted: (() -> Void)? = nil
    ) {
        self.fund = fund
        self.store = store
        self.onSaved = onSaved
        self.onDeleted = onDeleted
        let initialPlatform = fund.platform
        let initialTicker = fund.ticker
        let initialFields = FundFormFields(from: fund)
        let initialCategory = fund.config.category ?? .volatility
        let initialStatus = fund.config.status ?? .active
        // Engine treats a missing flag as on (`!= false`), so default to true here too.
        let initialDividendReinvest = fund.config.dividend_reinvest ?? true
        let initialInterestReinvest = fund.config.interest_reinvest ?? true
        let initialExpenseFromFund = fund.config.expense_from_fund ?? true
        let initialDollarDecimals = fund.config.dollar_decimals.map(String.init) ?? "2"
        let initialEquityInput = fund.config.effectiveEquityInput

        _platform = State(initialValue: initialPlatform)
        _ticker = State(initialValue: initialTicker)
        _fields = State(initialValue: initialFields)
        _category = State(initialValue: initialCategory)
        _status = State(initialValue: initialStatus)
        _dividendReinvest = State(initialValue: initialDividendReinvest)
        _interestReinvest = State(initialValue: initialInterestReinvest)
        _expenseFromFund = State(initialValue: initialExpenseFromFund)
        _dollarDecimals = State(initialValue: initialDollarDecimals)
        _equityInput = State(initialValue: initialEquityInput)
        baselineSnapshot = FormSnapshot(
            platform: initialPlatform,
            ticker: initialTicker,
            fields: initialFields,
            category: initialCategory,
            status: initialStatus,
            dividendReinvest: initialDividendReinvest,
            interestReinvest: initialInterestReinvest,
            expenseFromFund: initialExpenseFromFund,
            dollarDecimals: initialDollarDecimals,
            equityInput: initialEquityInput
        )
    }

    init(
        fund: FundData,
        store: FundDataStore? = nil,
        onSaved: @escaping () -> Void,
        onDeleted: (() -> Void)? = nil
    ) {
        self.init(fund: fund, store: store, onSaved: { _ in onSaved() }, onDeleted: onDeleted)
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
                        Text(tabValidation.tabTitle("General", tab: 0, selectedTab: selectedTab)).tag(0)
                        Text(tabValidation.tabTitle("DCA", tab: 1, selectedTab: selectedTab)).tag(1)
                        Text(tabValidation.tabTitle("Options", tab: 2, selectedTab: selectedTab)).tag(2)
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
                case 1: FundDCAFormSection(fields: $fields, style: .grouped)
                case 2: optionsTab
                default: generalTab
                }

                Section {
                    Button("Delete Fund", role: .destructive) {
                        showDeleteConfirm = true
                    }
                    .disabled(isSaving)
                }
            }
            .formStyle(.grouped)
            .navigationTitle("Edit \(fund.ticker.uppercased())")
            #if os(macOS)
            .frame(minWidth: 420)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { handleCancel() }
                        .disabled(isSaving)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save() }
                        .disabled(isSaving || !canSave)
                }
            }
            .confirmationDialog("Delete \(fund.ticker.uppercased())?", isPresented: $showDeleteConfirm, titleVisibility: .visible) {
                Button("Delete", role: .destructive) { deleteFund() }
            } message: {
                Text("This will permanently delete all entries and configuration.")
            }
            .debouncedErrorAnnouncement(identityError)
        }
        .formSheetGuard(isDirty: isDirty, isSaving: isSaving, showDiscardConfirm: $showDiscardConfirm)
        .banner(isPresented: $showSaveError, message: saveError ?? "Couldn't save fund changes. Please try again.", severity: .error)
    }

    // MARK: - Tabs

    @ViewBuilder
    private var generalTab: some View {
        Section("Identity") {
            LabeledTextFieldRow(
                label: "Platform",
                placeholder: "e.g. robinhood",
                text: $platform,
                accessibilityHint: platformAccessibilityHint,
                disableAutocorrection: true,
                disableAutoCapitalization: true
            )
            LabeledTextFieldRow(
                label: "Ticker",
                placeholder: "e.g. tqqq",
                text: $ticker,
                accessibilityHint: tickerAccessibilityHint,
                disableAutocorrection: true,
                disableAutoCapitalization: true
            )
            if let identityError {
                Label(identityError, systemImage: "exclamationmark.triangle")
                    .font(.callout)
                    .foregroundStyle(.destructiveText)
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
            dcaTipField("Dollar decimals", tip: "Number of decimal places for dollar values. Use 5 for low-price crypto like DOGE ($0.09424).", text: $dollarDecimals, placeholder: "2", kind: .dollarDecimals)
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
    private var optionsTab: some View {
        FundSellCashFormSection(
            fields: $fields,
            supportsMargin: features.supportsMargin,
            minProfitPlaceholder: "0",
            style: .grouped
        )

        Section("Cash flows") {
            dcaTipToggle("Reinvest dividends", tip: DCAHelp.dividendReinvest, isOn: $dividendReinvest)
            dcaTipToggle("Reinvest interest", tip: DCAHelp.interestReinvest, isOn: $interestReinvest)
            dcaTipToggle("Pay expenses from fund", tip: DCAHelp.expenseFromFund, isOn: $expenseFromFund)
        }

        FundFallbackFormSection(
            fields: $fields,
            ticker: ticker,
            footer: Self.fallbackFooter,
            style: .grouped
        )
    }

    private var identityError: String? {
        fundIdentityValidationError(platform: platform, ticker: ticker)
            ?? activeStore.renameConflict(oldId: fund.id, platform: platform, ticker: ticker)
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
            return isValidNumericInput(dollarDecimals, kind: .dollarDecimals) ? [] : ["Dollar decimals"]
        case 1:
            let checks: [(String, String, NumericFieldKind)] = [
                ("Target APY", fields.targetApy, .decimal),
                ("Interval", fields.intervalDays, .nonNegativeDays),
                ("Min DCA", fields.inputMin, .decimal),
                ("Mid DCA", fields.inputMid, .decimal),
                ("Max DCA", fields.inputMax, .decimal),
                ("Max threshold", fields.maxAtPct, .decimal),
            ]
            return checks.compactMap { isValidNumericInput($0.1, kind: $0.2) ? nil : $0.0 }
        case 2:
            var checks: [(String, String, NumericFieldKind)] = [
                ("Min profit", fields.minProfit, .decimal),
            ]
            if isTradingFund && fields.fallbackEnabled {
                checks += [
                    ("Drawdown", fields.fallbackDrawdownPct, .decimal),
                    ("Moving average", fields.fallbackMADays, .positiveDays),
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

    private var tabValidation: FormTabValidation {
        var tabs: [Int: [(String, NumericFieldKind)]] = [
            0: [(dollarDecimals, .dollarDecimals)],
        ]
        if isTradingFund {
            tabs[1] = [
                (fields.targetApy, .decimal), (fields.intervalDays, .nonNegativeDays), (fields.inputMin, .decimal),
                (fields.inputMid, .decimal), (fields.inputMax, .decimal), (fields.maxAtPct, .decimal),
            ]
            var optionsChecks: [(String, NumericFieldKind)] = [
                (fields.minProfit, .decimal),
            ]
            if fields.fallbackEnabled {
                optionsChecks += [(fields.fallbackDrawdownPct, .decimal), (fields.fallbackMADays, .positiveDays)]
            }
            tabs[2] = optionsChecks
        }
        return FormTabValidation.validate(
            tabs: tabs,
            extraInvalidTabs: identityError != nil ? [0] : []
        )
    }

    /// Save is blocked while the identity is unsafe or any number field can't be read.
    var canSave: Bool {
        !tabValidation.hasErrors
    }

    func updatedConfig() -> FundConfig {
        var config = fund.config
        config.target_apy = (parseDecimalInput(fields.targetApy) ?? 0) / 100
        config.input_min_usd = parseDecimalInput(fields.inputMin) ?? 0
        config.input_mid_usd = parseDecimalInput(fields.inputMid) ?? 0
        config.input_max_usd = parseDecimalInput(fields.inputMax) ?? 0
        config.interval_days = max(0, parseIntegerInput(fields.intervalDays) ?? 7)
        config.max_at_pct = maxThresholdStored(entered: fields.maxAtPct)
        config.min_profit_usd = parseDecimalInput(fields.minProfit) ?? 0
        config.category = category
        config.status = status
        config.accumulate = fields.accumulate
        config.manage_cash = fields.manageCash
        config.margin_enabled = fields.marginEnabled
        config.dividend_reinvest = dividendReinvest
        config.interest_reinvest = interestReinvest
        config.expense_from_fund = expenseFromFund
        let dd = FundConfig.clampedDollarDecimals(parseIntegerInput(dollarDecimals) ?? 2)
        config.dollar_decimals = dd == 2 ? nil : dd
        config.equity_input = equityInput == .direct ? nil : equityInput
        let cleanTicker = ticker.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        fields.applyFallback(to: &config, ticker: cleanTicker, mode: .edit(existingEnabled: fund.config.fallback_enabled))
        return config
    }

    private func save() {
        guard !isSaving, canSave else { return }
        isSaving = true

        let config = updatedConfig()
        let cleanTicker = ticker.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        let cleanPlatform = platform.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let platformChanged = cleanPlatform != fund.platform
        let tickerChanged = cleanTicker != fund.ticker
        let oldId = fund.id
        let normalizedOldId = "\(fund.platform.lowercased())-\(fund.ticker.lowercased())"
        let normalizedNewId = "\(cleanPlatform)-\(cleanTicker)"
        let identityChanged = (platformChanged || tickerChanged) && normalizedNewId != normalizedOldId

        let store = activeStore
        Task {
            let ok: Bool
            let resultingId: String
            if identityChanged {
                // Metadata only: the store applies it to the live fund's current entries.
                ok = await store.renameFund(from: oldId, platform: cleanPlatform, ticker: cleanTicker, config: config)
                if store.fund(byId: oldId) != nil {
                    resultingId = oldId
                } else if let renamed = store.funds.first(where: { $0.platform == cleanPlatform && $0.ticker == cleanTicker }) {
                    resultingId = renamed.id
                } else {
                    resultingId = normalizedNewId
                }
            } else {
                ok = await store.updateConfig(fundId: oldId, config: config)
                resultingId = oldId
            }
            if ok {
                onSaved(resultingId)
                dismiss()
            } else {
                isSaving = false
                saveError = store.lastDiskWriteError ?? "Couldn't save fund changes. Please try again."
                showSaveError = true
            }
        }
    }

    private func deleteFund() {
        guard !isSaving else { return }
        isSaving = true
        let store = activeStore
        Task {
            await store.deleteFund(id: fund.id)
            dismiss()
            onDeleted?() ?? onSaved(fund.id)
        }
    }
}
