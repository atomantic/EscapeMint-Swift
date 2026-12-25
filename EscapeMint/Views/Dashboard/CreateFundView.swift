import SwiftUI

struct CreateFundView: View {
    @Environment(\.dismiss) private var dismiss
    let onCreated: () -> Void

    @State private var platform = ""
    @State private var ticker = ""
    @State private var fundType: FundType = .stock
    @State private var category: FundCategory = .volatility
    @State private var targetApy = "25"
    @State private var inputMin = "100"
    @State private var inputMid = "150"
    @State private var inputMax = "200"
    @State private var intervalDays = "7"
    @State private var minProfit = "100"
    @State private var maxAtPct = "25"
    @State private var accumulate = true
    @State private var manageCash = false
    @State private var marginEnabled = false
    @State private var fallbackEnabled = false
    @State private var fallbackTicker = ""
    @State private var fallbackDrawdownPct = "60"
    @State private var fallbackMADays = "200"
    @State private var cashBalance = ""
    @State private var selectedTab = 0
    @State private var isSaving = false

    init(initialPlatform: String = "", onCreated: @escaping () -> Void) {
        self.onCreated = onCreated
        _platform = State(initialValue: initialPlatform.lowercased().trimmingCharacters(in: .whitespaces))
    }

    private var creationConflict: String? {
        guard isValidFundIdentity(platform: platform, ticker: ticker) else { return nil }
        let name = platform.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let symbol = ticker.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        var ids = ["\(name)-\(symbol)"]
        if needsPlatformCash && !platformCashExists { ids.append("\(name)-cash") }
        return FundDataStore.shared.creationConflict(for: ids)
    }

    private var canCreate: Bool {
        isValidFundIdentity(platform: platform, ticker: ticker) && creationConflict == nil && numericFieldsValid
    }

    @ViewBuilder
    private var conflictMessage: some View {
        if let creationConflict {
            Label(creationConflict, systemImage: "exclamationmark.triangle")
                .font(.callout)
                .foregroundStyle(.red)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// Save is blocked while any visible number field can't be read. Blank fields keep their defaults.
    private var numericFieldsValid: Bool {
        var checks: [(String, NumericFieldKind)] = [
            (targetApy, .decimal), (intervalDays, .integer), (inputMin, .decimal),
            (inputMid, .decimal), (inputMax, .decimal), (minProfit, .decimal), (maxAtPct, .decimal),
        ]
        if needsPlatformCash && !platformCashExists && !platform.isEmpty {
            checks.append((cashBalance, .decimal))
        }
        if isTradingFund && fallbackEnabled {
            checks += [(fallbackDrawdownPct, .decimal), (fallbackMADays, .integer)]
        }
        return checks.allSatisfy { isValidNumericInput($0.0, kind: $0.1) }
    }

    private var isTradingFund: Bool {
        fundType.isTradingType
    }

    /// Whether this fund needs a platform cash fund created alongside it
    private var needsPlatformCash: Bool {
        fundType != .cash && !manageCash
    }

    /// Whether a cash fund already exists for the entered platform
    private var platformCashExists: Bool { platformCashFundId != nil }

    private var platformCashFundId: String? {
        let store = FundDataStore.shared
        // A cash fund still downloading from iCloud exists too; never recreate it empty.
        return existingCashFundId(
            platform: platform.lowercased().trimmingCharacters(in: .whitespacesAndNewlines),
            funds: store.funds + store.pendingFunds.values
        )
    }

    var body: some View {
        #if os(macOS)
        macForm
        #else
        NavigationStack { iosForm }
        #endif
    }

    // MARK: - Auto-category

    private func autoCategory(for t: String) -> FundCategory {
        let lower = t.lowercased()
        if lower == "btc" || lower == "bitcoin" { return .sov }
        if lower == "strc" { return .yield }
        if lower == "cash" || lower == "savings" { return .liquidity }
        return .volatility
    }

    // MARK: - Shared Form Content

    @ViewBuilder
    private var identitySection: some View {
        Section("Fund Identity") {
            TextField("Platform (e.g. robinhood)", text: $platform)
                .noAutoCapitalization()
                .autocorrectionDisabled()
                .accessibilityLabel("Platform")
            TextField("Ticker (e.g. TQQQ)", text: $ticker)
                .uppercaseCapitalization()
                .autocorrectionDisabled()
                .accessibilityLabel("Ticker")
                .onChange(of: ticker) { _, newTicker in
                    category = autoCategory(for: newTicker)
                }
            conflictMessage
        }

        Section("Type & Category") {
            Picker("Fund Type", selection: $fundType) {
                ForEach(FundType.creatableCases, id: \.self) { type in
                    Text(getFeatures(type).label).tag(type)
                }
            }
            .onChange(of: fundType) { _, newType in
                applyDefaults(for: newType)
                selectedTab = 0
            }

            if fundType != .cash {
                Picker("Category", selection: $category) {
                    ForEach(FundCategory.allCases, id: \.self) { cat in
                        Text(categoryConfig[cat]?.label ?? cat.rawValue).tag(cat)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var dcaSection: some View {
        Section("DCA Strategy") {
            dcaTipField("Target APY (%)", tip: DCAHelp.targetApy, text: $targetApy, placeholder: "25")
            dcaTipField("Interval (days)", tip: DCAHelp.interval, text: $intervalDays, placeholder: "7", kind: .integer)
        }

        Section("DCA Amounts") {
            dcaTipField("Min ($) — at/above target", tip: DCAHelp.minDCA, text: $inputMin, placeholder: "100")
            dcaTipField("Mid ($) — below target", tip: DCAHelp.midDCA, text: $inputMid, placeholder: "150")
            dcaTipField("Max ($) — significant loss", tip: DCAHelp.maxDCA, text: $inputMax, placeholder: "200")
            dcaTipField("Max threshold (% loss)", tip: DCAHelp.maxThreshold, text: $maxAtPct, placeholder: "25")
        }
    }

    @ViewBuilder
    private var optionsSection: some View {
        Section("Sell & Cash") {
            dcaTipField("Min profit ($) to sell", tip: DCAHelp.minProfit, text: $minProfit, placeholder: "100")
            dcaTipToggle("Accumulate mode", tip: DCAHelp.accumulate, isOn: $accumulate)
            dcaTipToggle("Manage cash in fund", tip: DCAHelp.manageCash, isOn: $manageCash)
            if getFeatures(fundType).supportsMargin {
                dcaTipToggle("Margin enabled", tip: "Enable margin tracking for this fund", isOn: $marginEnabled)
            }
        }

        fallbackSection

        if needsPlatformCash && !platformCashExists && !platform.isEmpty {
            Section {
                dcaTipField("Cash balance ($)", tip: "Starting cash available for DCA purchases on this platform.", text: $cashBalance, placeholder: "0")
            } header: {
                Text("Platform Cash")
            } footer: {
                Text("A cash fund will be created for \(platform) to track available cash.")
            }
        }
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
            Text("Off by default. For a 3x fund in a long bear, new buys can go to the 1x ticker after a deep drop or a broken trend, then back when it recovers. Shares already held stay put. Do not use margin.")
        }
    }

    @ViewBuilder
    private var tabbedDCAOptions: some View {
        Picker("", selection: $selectedTab) {
            Text("DCA").tag(0)
            Text("Options").tag(1)
        }
        .pickerStyle(.segmented)
        .accessibilityLabel("Fund Configuration Section")
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)

        switch selectedTab {
        case 0: dcaSection
        case 1: optionsSection
        default: dcaSection
        }
    }

    // MARK: - macOS

    @ViewBuilder
    private var macForm: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Create Fund")
                    .font(.title3).fontWeight(.bold).foregroundColor(.textPrimary)
                Spacer()
                Button { dismiss() } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.title3).foregroundColor(.textMuted)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Close")
            }
            .padding(20)

            Divider().background(Color.bgInput)

            ScrollView {
                VStack(spacing: 16) {
                    HStack(alignment: .top, spacing: 16) {
                    macPanel("Fund Identity") {
                        macTextField("Platform", placeholder: "robinhood", text: $platform)
                            .noAutoCapitalization()
                            .autocorrectionDisabled()
                        macDivider
                        macTextField("Ticker", placeholder: "TQQQ", text: $ticker)
                            .uppercaseCapitalization()
                            .autocorrectionDisabled()
                            .onChange(of: ticker) { _, newTicker in
                                category = autoCategory(for: newTicker)
                            }
                        conflictMessage
                    }

                    macPanel("Type & Category") {
                        macPicker("Fund Type", selection: $fundType) {
                            ForEach(FundType.creatableCases, id: \.self) { type in
                                Text(getFeatures(type).label).tag(type)
                            }
                        }
                        .onChange(of: fundType) { _, newType in
                            applyDefaults(for: newType)
                            selectedTab = 0
                        }

                        if fundType != .cash {
                            macDivider
                            macPicker("Category", selection: $category) {
                                ForEach(FundCategory.allCases, id: \.self) { cat in
                                    Text(categoryConfig[cat]?.label ?? cat.rawValue).tag(cat)
                                }
                            }
                        }
                    }
                }

                if isTradingFund {
                    HStack(alignment: .top, spacing: 16) {
                        macPanel("DCA Strategy") {
                            macTipField("Target APY (%)", tip: DCAHelp.targetApy, text: $targetApy, placeholder: "25")
                            macDivider
                            macTipField("Interval (days)", tip: DCAHelp.interval, text: $intervalDays, placeholder: "7", kind: .integer)
                            macDivider
                            macTipField("Min ($) - at/above target", tip: DCAHelp.minDCA, text: $inputMin, placeholder: "100")
                            macDivider
                            macTipField("Mid ($) - below target", tip: DCAHelp.midDCA, text: $inputMid, placeholder: "150")
                            macDivider
                            macTipField("Max ($) - significant loss", tip: DCAHelp.maxDCA, text: $inputMax, placeholder: "200")
                            macDivider
                            macTipField("Max threshold (% loss)", tip: DCAHelp.maxThreshold, text: $maxAtPct, placeholder: "25")
                        }

                        macPanel("Options") {
                            macTipField("Min profit ($) to sell", tip: DCAHelp.minProfit, text: $minProfit, placeholder: "100")
                            macDivider
                            macTipToggle("Accumulate mode", tip: DCAHelp.accumulate, isOn: $accumulate)
                            macDivider
                            macTipToggle("Manage cash in fund", tip: DCAHelp.manageCash, isOn: $manageCash)
                            if getFeatures(fundType).supportsMargin {
                                macDivider
                                macTipToggle("Margin enabled", tip: "Enable margin tracking for this fund", isOn: $marginEnabled)
                            }
                            macDivider
                            macTipToggle("1x fallback", tip: DCAHelp.fallback, isOn: $fallbackEnabled)
                                .onChange(of: fallbackEnabled) { _, isOn in
                                    if isOn && fallbackTicker.isEmpty {
                                        fallbackTicker = LeveragedPairs.suggestedUnderlying(for: ticker) ?? ""
                                    }
                                }
                            if fallbackEnabled {
                                macDivider
                                macTipField("1x ticker", tip: DCAHelp.fallbackTicker, text: $fallbackTicker, placeholder: "QQQ", kind: .text)
                                macDivider
                                macTipField("Drawdown (%)", tip: DCAHelp.fallbackDrawdown, text: $fallbackDrawdownPct, placeholder: "60")
                                macDivider
                                macTipField("Moving average (days)", tip: DCAHelp.fallbackMA, text: $fallbackMADays, placeholder: "200", kind: .integer)
                            }

                            if needsPlatformCash && !platformCashExists && !platform.isEmpty {
                                macDivider
                                VStack(alignment: .leading, spacing: 8) {
                                    Text("Platform Cash")
                                        .font(.caption)
                                        .fontWeight(.semibold)
                                        .foregroundColor(.textSecondary)
                                    macTipField("Cash balance ($)", tip: "Starting cash available for DCA purchases on this platform.", text: $cashBalance, placeholder: "0")
                                    Text("A cash fund will be created for \(platform) to track available cash.")
                                        .font(.caption)
                                        .foregroundColor(.textMuted)
                                }
                            }
                        }
                    }
                }
                }
                .padding(20)
            }

            Divider().background(Color.bgInput)

            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Create Fund") { save() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!canCreate || isSaving)
                    .buttonStyle(.borderedProminent)
                    .tint(.mint)
            }
            .padding(16)
        }
        // Content scrolls internally, so the sheet no longer needs to grow/shrink on a
        // cash<->trading type switch. A fixed ideal keeps the initial presentation sensible
        // while minHeight lets the user shrink the window without clipping fields.
        .frame(minWidth: 760, idealWidth: 840, minHeight: 420, idealHeight: 560, alignment: .top)
        .background(Color.bg)
    }

    private var macDivider: some View {
        Divider().overlay(Color.bgInput)
    }

    private func macPanel<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title)
                .font(.headline)
                .foregroundColor(.textPrimary)
            VStack(spacing: 0) {
                content()
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .background(Color.bgCard)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .stroke(Color.controlBorder, lineWidth: 1)
            )
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }

    private func macTextField(_ label: String, placeholder: String, text: Binding<String>) -> some View {
        HStack(spacing: 12) {
            Text(label)
                .font(.callout)
                .foregroundColor(.textSecondary)
                .accessibilityHidden(true)
            Spacer(minLength: 12)
            TextField("", text: text, prompt: Text(placeholder))
                .textFieldStyle(.plain)
                .multilineTextAlignment(.trailing)
                .foregroundColor(.textPrimary)
                .accessibilityLabel(label)
        }
        .frame(maxWidth: .infinity)
        .frame(height: 34)
    }

    private func macTipField(_ label: String, tip: String, text: Binding<String>, placeholder: String, kind: NumericFieldKind = .decimal) -> some View {
        VStack(alignment: .trailing, spacing: 2) {
            HStack(spacing: 12) {
                InfoTipLabel(label: label, tip: tip)
                    .font(.callout)
                    .foregroundColor(.textSecondary)
                Spacer(minLength: 12)
                TextField("", text: text, prompt: Text(placeholder))
                    .textFieldStyle(.plain)
                    .multilineTextAlignment(.trailing)
                    .frame(width: 92)
                    .foregroundColor(.textPrimary)
                    .accessibilityLabel(label)
            }
            if !isValidNumericInput(text.wrappedValue, kind: kind) {
                Text("Not a number").font(.caption).foregroundStyle(.red)
            }
        }
        .frame(maxWidth: .infinity)
        .frame(minHeight: 44)
    }

    private func macTipToggle(_ label: String, tip: String, isOn: Binding<Bool>) -> some View {
        Toggle(isOn: isOn) {
            InfoTipLabel(label: label, tip: tip)
                .font(.callout)
                .foregroundColor(.textSecondary)
        }
        .frame(maxWidth: .infinity)
        .frame(minHeight: 44)
    }

    private func macPicker<SelectionValue: Hashable, Content: View>(_ label: String, selection: Binding<SelectionValue>, @ViewBuilder content: () -> Content) -> some View {
        HStack(spacing: 12) {
            Text(label)
                .font(.callout)
                .foregroundColor(.textSecondary)
                .accessibilityHidden(true)
            Spacer(minLength: 12)
            Picker("", selection: selection) {
                content()
            }
            .labelsHidden()
            .pickerStyle(.menu)
            .accessibilityLabel(label)
        }
        .frame(maxWidth: .infinity)
        .frame(height: 34)
    }

    // MARK: - iOS

    @ViewBuilder
    private var iosForm: some View {
        Form {
            identitySection
            if isTradingFund { tabbedDCAOptions }
        }
        .formStyle(.grouped)
        .navigationTitle("Create Fund")
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel") { dismiss() }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("Create") { save() }
                    .disabled(!canCreate || isSaving)
            }
        }
    }

    // MARK: - Helpers

    private func applyDefaults(for newType: FundType) {
        guard let defaults = fundTypeDefaults[newType] else { return }
        targetApy = String(Int((defaults.target_apy ?? 0) * 100))
        inputMin = String(Int(defaults.input_min_usd ?? 0))
        inputMid = String(Int(defaults.input_mid_usd ?? 0))
        inputMax = String(Int(defaults.input_max_usd ?? 0))
        intervalDays = String(defaults.interval_days ?? 7)
        minProfit = String(Int(defaults.min_profit_usd ?? 0))
        maxAtPct = maxThresholdDisplay(stored: defaults.max_at_pct)
        accumulate = defaults.accumulate ?? true
        manageCash = defaults.manage_cash ?? true
    }

    private func save() {
        guard canCreate, !isSaving else { return }
        isSaving = true

        var config = fundTypeDefaults[fundType] ?? FundConfig()
        config.fund_type = fundType
        config.status = .active
        config.category = fundType == .cash ? .liquidity : category
        // A blank field shows the fund type's default as its placeholder, so save that.
        if let v = parseDecimalInput(targetApy) { config.target_apy = v / 100 }
        if let v = parseDecimalInput(inputMin) { config.input_min_usd = v }
        if let v = parseDecimalInput(inputMid) { config.input_mid_usd = v }
        if let v = parseDecimalInput(inputMax) { config.input_max_usd = v }
        if let v = parseIntegerInput(intervalDays) { config.interval_days = v }
        if let v = parseDecimalInput(minProfit) { config.min_profit_usd = v }
        if parseDecimalInput(maxAtPct) != nil { config.max_at_pct = maxThresholdStored(entered: maxAtPct) }
        config.accumulate = accumulate
        config.manage_cash = manageCash
        if needsPlatformCash, let cashFundId = platformCashFundId {
            config.cash_fund = cashFundId
        }
        config.margin_enabled = marginEnabled
        if isTradingFund && fallbackEnabled {
            config.fallback_enabled = true
            let typed = fallbackTicker.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let symbol = ticker.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
            config.fallback_ticker = typed.isEmpty ? (LeveragedPairs.suggestedUnderlying(for: symbol) ?? "qqq") : typed
            let drawdown = (parseDecimalInput(fallbackDrawdownPct) ?? 60) / 100
            config.fallback_drawdown = drawdown > 0 ? drawdown : 0.60
            let days = parseIntegerInput(fallbackMADays) ?? 200
            config.fallback_ma_days = days > 0 ? days : 200
        }

        let fund = FundData(
            platform: platform.lowercased().trimmingCharacters(in: .whitespacesAndNewlines),
            ticker: ticker.lowercased().trimmingCharacters(in: .whitespacesAndNewlines),
            config: config,
            entries: []
        )

        var fundsToCreate = [fund]
        if needsPlatformCash && !platformCashExists {
            let cashPlatform = fund.platform
            var cashConfig = fundTypeDefaults[.cash] ?? FundConfig()
            cashConfig.fund_type = .cash
            cashConfig.status = .active
            cashConfig.category = .liquidity
            let balance = parseDecimalInput(cashBalance) ?? 0
            var cashFund = FundData(
                platform: cashPlatform,
                ticker: "cash",
                config: cashConfig,
                entries: []
            )
            if balance > 0 {
                cashFund.entries = [FundEntry(date: todayString(), value: balance, cash: balance, action: .DEPOSIT, amount: balance, fund_size: balance)]
            }
            fundsToCreate.append(cashFund)
        }

        dismiss()
        Task {
            await FundDataStore.shared.addFunds(fundsToCreate)
            onCreated()
        }
    }
}

#if DEBUG
#Preview("CreateFund") {
    CreateFundView(onCreated: {})
}

#Preview("CreateFund — Dark") {
    CreateFundView(onCreated: {})
        .preferredColorScheme(.dark)
}
#endif
