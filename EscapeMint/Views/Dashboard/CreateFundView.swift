import SwiftUI

struct CreateFundView: View {
    private static let fallbackFooter = "Off by default. For a 3x fund in a long bear, new buys can go to the 1x ticker after a deep drop or a broken trend, then back when it recovers. Shares already held stay put. Do not use margin."

    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .callout) private var macRowMinHeight: CGFloat = 34
    let onCreated: () -> Void

    @State private var platform: String
    @State private var ticker = ""
    @State private var fundType: FundType = .stock
    @State private var category: FundCategory = .volatility
    @State private var hasManuallySelectedCategory = false
    @State private var fields: FundFormFields
    @State private var cashBalance = ""
    @State private var selectedTab = 0
    @State private var isSaving = false
    @State private var hasEditedIdentity = false
    @State private var showDiscardConfirm = false
    @State private var saveError: String? = nil
    @State private var showSaveError = false
    private let baselineSnapshot: FormSnapshot

    var manageCash: Bool { fields.manageCash }

    private struct FormSnapshot: Equatable {
        var platform: String
        var ticker: String
        var fundType: FundType
        var category: FundCategory
        var fields: FundFormFields
        var cashBalance: String
    }

    private var currentSnapshot: FormSnapshot {
        FormSnapshot(
            platform: platform,
            ticker: ticker,
            fundType: fundType,
            category: category,
            fields: fields,
            cashBalance: cashBalance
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

    init(initialPlatform: String = "", onCreated: @escaping () -> Void) {
        self.onCreated = onCreated
        let cleanPlatform = initialPlatform.lowercased().trimmingCharacters(in: .whitespaces)
        let initialFields = FundFormFields(defaultsFor: .stock)
        _platform = State(initialValue: cleanPlatform)
        _fields = State(initialValue: initialFields)
        baselineSnapshot = FormSnapshot(
            platform: cleanPlatform,
            ticker: "",
            fundType: .stock,
            category: .volatility,
            fields: initialFields,
            cashBalance: ""
        )
    }

    private var identityError: String? {
        fundIdentityValidationError(platform: platform, ticker: ticker)
    }

    private var creationConflict: String? {
        guard identityError == nil else { return nil }
        let name = platform.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let symbol = ticker.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        var ids = ["\(name)-\(symbol)"]
        if needsPlatformCash && !platformCashExists { ids.append("\(name)-cash") }
        return FundDataStore.shared.creationConflict(for: ids)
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

    @ViewBuilder
    private var identityErrorMessage: some View {
        if let identityError {
            let showAsError = hasEditedIdentity || !platform.isEmpty || !ticker.isEmpty
            Label(identityError, systemImage: showAsError ? "exclamationmark.triangle" : "info.circle")
                .font(.callout)
                .foregroundStyle(showAsError ? Color.red : Color.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var canCreate: Bool {
        identityError == nil && creationConflict == nil && numericFieldsValid
    }

    @ViewBuilder
    private var conflictMessage: some View {
        if let creationConflict {
            Label(creationConflict, systemImage: "exclamationmark.triangle")
                .font(.callout)
                .foregroundStyle(Color.red)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// Invalid numeric field names grouped by tab (0 = DCA, 1 = Options).
    private func invalidFieldNames(in tab: Int) -> [String] {
        switch tab {
        case 0:
            let checks: [(String, String, NumericFieldKind)] = [
                ("Target APY", fields.targetApy, .decimal),
                ("Interval", fields.intervalDays, .nonNegativeDays),
                ("Min DCA", fields.inputMin, .decimal),
                ("Mid DCA", fields.inputMid, .decimal),
                ("Max DCA", fields.inputMax, .decimal),
                ("Max threshold", fields.maxAtPct, .decimal),
            ]
            return checks.compactMap { isValidNumericInput($0.1, kind: $0.2) ? nil : $0.0 }
        case 1:
            var checks: [(String, String, NumericFieldKind)] = [
                ("Min profit", fields.minProfit, .decimal),
            ]
            if showPlatformCashField {
                checks.append(("Cash balance", cashBalance, .decimal))
            }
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

    private var tabValidation: FormTabValidation {
        guard isTradingFund else { return FormTabValidation(invalidTabs: []) }
        let dcaChecks: [(String, NumericFieldKind)] = [
            (fields.targetApy, .decimal), (fields.intervalDays, .nonNegativeDays), (fields.inputMin, .decimal),
            (fields.inputMid, .decimal), (fields.inputMax, .decimal), (fields.maxAtPct, .decimal),
        ]
        var optionsChecks: [(String, NumericFieldKind)] = [
            (fields.minProfit, .decimal),
        ]
        if showPlatformCashField {
            optionsChecks.append((cashBalance, .decimal))
        }
        if fields.fallbackEnabled {
            optionsChecks += [(fields.fallbackDrawdownPct, .decimal), (fields.fallbackMADays, .positiveDays)]
        }
        return FormTabValidation.validate(tabs: [0: dcaChecks, 1: optionsChecks])
    }

    private var offTabIssues: [TabValidationIssue] {
        guard isTradingFund else { return [] }
        let tabs: [(index: Int, name: String)] = [(0, "DCA"), (1, "Options")]
        return tabs.compactMap { tab in
            guard tab.index != selectedTab else { return nil }
            let invalid = invalidFieldNames(in: tab.index)
            guard !invalid.isEmpty else { return nil }
            return TabValidationIssue(
                tabIndex: tab.index,
                tabName: tab.name,
                message: "\(tab.name) tab has invalid values: \(invalid.joined(separator: ", "))."
            )
        }
    }

    /// Save is blocked while any visible number field can't be read. Blank fields keep their defaults.
    private var numericFieldsValid: Bool {
        let extra: [(String, NumericFieldKind)] = showPlatformCashField ? [(cashBalance, .decimal)] : []
        return fields.numericFieldsValid(isTradingFund: isTradingFund, extraChecks: extra)
    }

    private var isTradingFund: Bool { fundType.isTradingType }
    private var needsPlatformCash: Bool { fundType != .cash && !fields.manageCash }
    private var platformCashExists: Bool { platformCashFundId != nil }
    private var showPlatformCashField: Bool { needsPlatformCash && !platformCashExists && !platform.isEmpty }

    private var platformCashFundId: String? {
        let store = FundDataStore.shared
        // A cash fund still downloading from iCloud exists too; never recreate it empty.
        return existingCashFundId(
            platform: platform.lowercased().trimmingCharacters(in: .whitespacesAndNewlines),
            funds: store.funds + store.pendingFunds.values
        )
    }

    var body: some View {
        Group {
            #if os(macOS)
            macForm
            #else
            NavigationStack { iosForm }
            #endif
        }
        .debouncedErrorAnnouncement(creationConflict)
        .debouncedErrorAnnouncement(hasEditedIdentity ? identityError : nil)
        .formSheetGuard(isDirty: isDirty, isSaving: isSaving, showDiscardConfirm: $showDiscardConfirm)
        .banner(isPresented: $showSaveError, message: saveError ?? "Couldn't create fund. Please try again.", severity: .error)
    }

    // MARK: - Auto-category

    static func autoCategory(for t: String) -> FundCategory {
        let lower = t.lowercased()
        if lower == "btc" || lower == "bitcoin" { return .sov }
        if lower == "strc" { return .yield }
        if lower == "cash" || lower == "savings" { return .liquidity }
        return .volatility
    }

    static func resolvedCategory(current: FundCategory, ticker: String, hasManualSelection: Bool) -> FundCategory {
        hasManualSelection ? current : autoCategory(for: ticker)
    }

    // MARK: - Shared Form Content

    @ViewBuilder
    private func styledTextField(
        _ label: String,
        iosPrompt: String,
        macPlaceholder: String,
        text: Binding<String>,
        accessibilityHint: String = "",
        style: FundFormStyle
    ) -> some View {
        switch style {
        case .grouped:
            TextField(iosPrompt, text: text)
                .accessibilityLabel(label)
                .accessibilityHint(accessibilityHint)
        case .macCard:
            let isAccessibility = dynamicTypeSize.isAccessibilitySize
            AdaptiveStack(horizontalAlignment: .leading, verticalAlignment: .center, horizontalSpacing: 12, verticalSpacing: 4) {
                Text(label)
                    .font(.callout)
                    .foregroundStyle(.textSecondary)
                    .accessibilityHidden(true)
                if !isAccessibility {
                    Spacer(minLength: 12)
                }
                TextField("", text: text, prompt: Text(macPlaceholder))
                    .textFieldStyle(.plain)
                    .multilineTextAlignment(isAccessibility ? .leading : .trailing)
                    .foregroundStyle(.textPrimary)
                    .frame(minHeight: Layout.minAccessibleTargetSize)
                    .accessibilityLabel(label)
                    .accessibilityHint(accessibilityHint)
            }
            .frame(maxWidth: .infinity)
            .frame(minHeight: max(macRowMinHeight, Layout.minAccessibleTargetSize))
        }
    }

    @ViewBuilder
    private func styledPicker<SelectionValue: Hashable, Content: View>(
        _ label: String,
        selection: Binding<SelectionValue>,
        style: FundFormStyle,
        @ViewBuilder content: () -> Content
    ) -> some View {
        switch style {
        case .grouped:
            Picker(label, selection: selection) { content() }
        case .macCard:
            let isAccessibility = dynamicTypeSize.isAccessibilitySize
            AdaptiveStack(horizontalAlignment: .leading, verticalAlignment: .center, horizontalSpacing: 12, verticalSpacing: 4) {
                Text(label)
                    .font(.callout)
                    .foregroundStyle(.textSecondary)
                    .accessibilityHidden(true)
                if !isAccessibility {
                    Spacer(minLength: 12)
                }
                Picker("", selection: selection) { content() }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .frame(minHeight: Layout.minAccessibleTargetSize)
                    .accessibilityLabel(label)
            }
            .frame(maxWidth: .infinity)
            .frame(minHeight: max(macRowMinHeight, Layout.minAccessibleTargetSize))
        }
    }

    @ViewBuilder
    private func fundIdentityFields(style: FundFormStyle) -> some View {
        styledTextField(
            "Platform",
            iosPrompt: "Platform (e.g. robinhood)",
            macPlaceholder: "robinhood",
            text: $platform,
            accessibilityHint: platformAccessibilityHint,
            style: style
        )
        .noAutoCapitalization()
        .autocorrectionDisabled()
        .onChange(of: platform) { _, _ in
            hasEditedIdentity = true
        }
        if style == .macCard { fundFormDivider }
        styledTextField(
            "Ticker",
            iosPrompt: "Ticker (e.g. TQQQ)",
            macPlaceholder: "TQQQ",
            text: $ticker,
            accessibilityHint: tickerAccessibilityHint,
            style: style
        )
        .uppercaseCapitalization()
        .autocorrectionDisabled()
        .onChange(of: ticker) { _, newTicker in
            hasEditedIdentity = true
            category = Self.resolvedCategory(
                current: category,
                ticker: newTicker,
                hasManualSelection: hasManuallySelectedCategory
            )
        }
        if style == .macCard {
            if identityError != nil {
                identityErrorMessage
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, 6)
            }
            if creationConflict != nil {
                conflictMessage
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, 6)
            }
        } else {
            identityErrorMessage
            conflictMessage
        }
    }

    @ViewBuilder
    private func typeCategoryFields(style: FundFormStyle) -> some View {
        styledPicker("Fund Type", selection: $fundType, style: style) {
            ForEach(FundType.creatableCases, id: \.self) { type in
                Text(getFeatures(type).label).tag(type)
            }
        }
        .onChange(of: fundType) { _, newType in
            fields.applyDefaults(for: newType)
            selectedTab = 0
        }

        if fundType != .cash {
            let categorySelection = Binding<FundCategory>(
                get: { category },
                set: { newCategory in
                    hasManuallySelectedCategory = true
                    category = newCategory
                }
            )
            if style == .macCard { fundFormDivider }
            styledPicker("Category", selection: categorySelection, style: style) {
                ForEach(FundCategory.allCases, id: \.self) { cat in
                    Text(categoryConfig[cat]?.label ?? cat.rawValue).tag(cat)
                }
            }
        }
    }

    @ViewBuilder
    private func platformCashSection(style: FundFormStyle) -> some View {
        if showPlatformCashField {
            switch style {
            case .grouped:
                Section {
                    fundFormTipField("Cash balance ($)", tip: "Starting cash available for DCA purchases on this platform.", text: $cashBalance, placeholder: "0", style: .grouped)
                } header: {
                    Text("Platform Cash")
                } footer: {
                    Text("A cash fund will be created for \(platform) to track available cash.")
                }
            case .macCard:
                fundFormDivider
                VStack(alignment: .leading, spacing: 8) {
                    Text("Platform Cash").font(.caption).fontWeight(.semibold).foregroundStyle(.textSecondary)
                    fundFormTipField("Cash balance ($)", tip: "Starting cash available for DCA purchases on this platform.", text: $cashBalance, placeholder: "0", style: .macCard)
                    Text("A cash fund will be created for \(platform) to track available cash.").font(.caption).foregroundStyle(.textMuted)
                }
            }
        }
    }

    @ViewBuilder
    private func optionsContent(style: FundFormStyle) -> some View {
        FundSellCashFormSection(fields: $fields, supportsMargin: getFeatures(fundType).supportsMargin, minProfitPlaceholder: "100", style: style)
        if style == .macCard { fundFormDivider }
        FundFallbackFormSection(fields: $fields, ticker: ticker, footer: Self.fallbackFooter, style: style)
        platformCashSection(style: style)
    }

    @ViewBuilder
    private var tabbedDCAOptions: some View {
        Picker("", selection: $selectedTab) {
            Text(tabValidation.tabTitle("DCA", tab: 0, selectedTab: selectedTab)).tag(0)
            Text(tabValidation.tabTitle("Options", tab: 1, selectedTab: selectedTab)).tag(1)
        }
        .pickerStyle(.segmented)
        .accessibilityLabel("Fund Configuration Section")
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)

        FormValidationBanner(issues: offTabIssues) { tab in
            selectedTab = tab
        }

        if selectedTab == 1 {
            optionsContent(style: .grouped)
        } else {
            FundDCAFormSection(fields: $fields, useCreatePlaceholders: true, style: .grouped)
        }
    }

    // MARK: - macOS

    @ViewBuilder
    private var macForm: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Create Fund")
                    .font(.title3).fontWeight(.bold).foregroundStyle(.textPrimary)
                Spacer()
                Button { handleCancel() } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.title3).foregroundStyle(.textMuted)
                }
                .buttonStyle(.plain)
                .disabled(isSaving)
                .accessibilityLabel("Close")
            }
            .padding(20)

            Divider().background(Color.bgInput)

            ScrollView {
                VStack(spacing: 16) {
                    HStack(alignment: .top, spacing: 16) {
                        macPanel("Fund Identity") { fundIdentityFields(style: .macCard) }
                        macPanel("Type & Category") { typeCategoryFields(style: .macCard) }
                    }

                    if isTradingFund {
                        HStack(alignment: .top, spacing: 16) {
                            macPanel("DCA Strategy") { FundDCAFormSection(fields: $fields, useCreatePlaceholders: true, style: .macCard) }
                            macPanel("Options") { optionsContent(style: .macCard) }
                        }
                    }
                }
                .padding(20)
            }

            Divider().background(Color.bgInput)

            HStack {
                Spacer()
                Button("Cancel") { handleCancel() }
                    .keyboardShortcut(.cancelAction)
                    .disabled(isSaving)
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

    private func macPanel<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title)
                .font(.headline)
                .foregroundStyle(.textPrimary)
            VStack(spacing: 0) {
                content()
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .background(Color.bgCard)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .stroke(Color.controlBorder, lineWidth: 1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }

    // MARK: - iOS

    @ViewBuilder
    private var iosForm: some View {
        Form {
            Section("Fund Identity") { fundIdentityFields(style: .grouped) }
            Section("Type & Category") { typeCategoryFields(style: .grouped) }
            if isTradingFund { tabbedDCAOptions }
        }
        .formStyle(.grouped)
        .navigationTitle("Create Fund")
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel") { handleCancel() }
                    .disabled(isSaving)
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("Create") { save() }
                    .disabled(!canCreate || isSaving)
            }
        }
    }

    // MARK: - Save

    private func save() {
        guard canCreate, !isSaving else { return }
        isSaving = true

        var config = fundTypeDefaults[fundType] ?? FundConfig()
        config.fund_type = fundType
        config.status = .active
        config.category = fundType == .cash ? .liquidity : category
        // A blank field shows the fund type's default as its placeholder, so save that.
        if let v = parseDecimalInput(fields.targetApy) { config.target_apy = v / 100 }
        if let v = parseDecimalInput(fields.inputMin) { config.input_min_usd = v }
        if let v = parseDecimalInput(fields.inputMid) { config.input_mid_usd = v }
        if let v = parseDecimalInput(fields.inputMax) { config.input_max_usd = v }
        if let v = parseIntegerInput(fields.intervalDays) { config.interval_days = max(0, v) }
        if let v = parseDecimalInput(fields.minProfit) { config.min_profit_usd = v }
        if parseDecimalInput(fields.maxAtPct) != nil { config.max_at_pct = maxThresholdStored(entered: fields.maxAtPct) }
        config.accumulate = fields.accumulate
        config.manage_cash = fields.manageCash
        if needsPlatformCash, let cashFundId = platformCashFundId {
            config.cash_fund = cashFundId
        }
        config.margin_enabled = fields.marginEnabled
        fields.applyFallback(to: &config, ticker: ticker, mode: .create(isTradingFund: isTradingFund))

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
            var cashFund = FundData(platform: cashPlatform, ticker: "cash", config: cashConfig, entries: [])
            if balance > 0 {
                cashFund.entries = [FundEntry(date: todayString(), value: balance, cash: balance, action: .DEPOSIT, amount: balance, fund_size: balance)]
            }
            fundsToCreate.append(cashFund)
        }

        Task {
            let ok = await FundDataStore.shared.addFunds(fundsToCreate)
            if ok {
                onCreated()
                dismiss()
            } else {
                isSaving = false
                saveError = FundDataStore.shared.lastDiskWriteError ?? "Couldn't create fund. Please try again."
                showSaveError = true
            }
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
