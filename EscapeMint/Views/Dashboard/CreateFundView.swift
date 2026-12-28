import SwiftUI

struct CreateFundView: View {
    private static let fallbackFooter = "Off by default. For a 3x fund in a long bear, new buys can go to the 1x ticker after a deep drop or a broken trend, then back when it recovers. Shares already held stay put. Do not use margin."

    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .callout) private var macRowMinHeight: CGFloat = 34
    private let store: FundDataStore?
    let onCreated: (String) -> Void

    private var activeStore: FundDataStore {
        store ?? .shared
    }

    @State private var platform: String
    @State private var ticker = ""
    @State private var fundType: FundType = .stock
    @State private var category: FundCategory = .volatility
    @State private var hasManuallySelectedCategory = false
    @State private var didAutoFillCashTicker = false
    @State private var fields: FundFormFields
    @State private var cashBalance = ""
    @State private var platformCashApy: String
    @State private var selectedTab = 0
    @State private var isSaving = false
    @State private var hasEditedIdentity = false
    @State private var showDiscardConfirm = false
    @State private var saveError: String? = nil
    @State private var showSaveError = false
    private let baselineSnapshot: FormSnapshot

    var manageCash: Bool { fields.manageCash }
    var currentPlatform: String { platform }
    var availablePlatforms: [String] { activeStore.platforms }

    private struct FormSnapshot: Equatable {
        var platform: String
        var ticker: String
        var fundType: FundType
        var category: FundCategory
        var fields: FundFormFields
        var cashBalance: String
        var platformCashApy: String
    }

    private var currentSnapshot: FormSnapshot {
        FormSnapshot(
            platform: platform,
            ticker: ticker,
            fundType: fundType,
            category: category,
            fields: fields,
            cashBalance: cashBalance,
            platformCashApy: platformCashApy
        )
    }

    private var isDirty: Bool {
        currentSnapshot != baselineSnapshot
    }

    private func handleCancel() {
        dismissIfNotSaving(isDirty: isDirty, isSaving: isSaving, showDiscardConfirm: &showDiscardConfirm) {
            dismiss()
        }
    }

    init(
        initialPlatform: String = "",
        store: FundDataStore? = nil,
        onCreated: @escaping (String) -> Void
    ) {
        self.store = store
        self.onCreated = onCreated
        let cleanPlatform = initialPlatform.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        let initialFields = FundFormFields(defaultsFor: .stock)
        let initialPlatformCashApy = cashApyDisplay(stored: fundTypeDefaults[.cash]?.cash_apy)
        _platform = State(initialValue: cleanPlatform)
        _fields = State(initialValue: initialFields)
        _platformCashApy = State(initialValue: initialPlatformCashApy)
        baselineSnapshot = FormSnapshot(
            platform: cleanPlatform,
            ticker: "",
            fundType: .stock,
            category: .volatility,
            fields: initialFields,
            cashBalance: "",
            platformCashApy: initialPlatformCashApy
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
        return activeStore.creationConflict(for: ids)
    }

    private var platformAccessibilityHint: String {
        fundIdentityFieldAccessibilityHint(fieldName: "Platform", value: platform)
    }

    private var tickerAccessibilityHint: String {
        fundIdentityFieldAccessibilityHint(fieldName: "Ticker", value: ticker)
    }

    @ViewBuilder
    private var identityErrorMessage: some View {
        if let identityError {
            let showAsError = hasEditedIdentity || !platform.isEmpty || !ticker.isEmpty
            Label(identityError, systemImage: showAsError ? "exclamationmark.triangle" : "info.circle")
                .font(.callout)
                .foregroundStyle(showAsError ? Color.destructiveText : Color.textSecondary)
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
                .foregroundStyle(Color.destructiveText)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var extraOptionsChecks: [FundFormFields.NumericCheck] {
        guard showPlatformCashField else { return [] }
        return [
            .init(label: "Cash balance", value: cashBalance, kind: .nonNegativeDecimal),
            .init(label: "Platform cash APY", value: platformCashApy, kind: .nonNegativeDecimal),
        ]
    }

    private var directCashChecks: [FundFormFields.NumericCheck] {
        [
            .init(label: "Starting balance", value: cashBalance, kind: .nonNegativeDecimal),
            .init(label: "Cash APY", value: fields.cashApy, kind: .nonNegativeDecimal),
        ]
    }

    /// Invalid numeric field names grouped by tab (0 = DCA, 1 = Options).
    private func invalidFieldNames(in tab: Int) -> [String] {
        switch tab {
        case 0:
            return fields.invalidDCAFieldNames()
        case 1:
            return fields.invalidOptionsFieldNames(isTradingFund: isTradingFund, extraChecks: extraOptionsChecks)
        default:
            return []
        }
    }

    private var tabValidation: FormTabValidation {
        guard isTradingFund else { return FormTabValidation(invalidTabs: []) }
        return FormTabValidation.validate(tabs: [
            0: fields.dcaValidationChecks,
            1: fields.optionsValidationChecks(isTradingFund: isTradingFund, extraChecks: extraOptionsChecks),
        ])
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
        if isTradingFund {
            let extra = FundFormFields.validationPairs(for: extraOptionsChecks)
            return fields.numericFieldsValid(isTradingFund: true, extraChecks: extra)
        }
        return directCashChecks.allSatisfy { isValidNumericInput($0.value, kind: $0.kind) }
    }

    private var isTradingFund: Bool { fundType.isTradingType }
    private var needsPlatformCash: Bool { fundType != .cash && !fields.manageCash }
    private var platformCashExists: Bool { platformCashFundId != nil }
    private var showPlatformCashField: Bool { needsPlatformCash && !platformCashExists && !platform.isEmpty }

    private var platformCashFundId: String? {
        let store = activeStore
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

    static func resolvedTickerForFundTypeChange(
        currentTicker: String,
        newType: FundType,
        wasAutoFilledCash: Bool
    ) -> (ticker: String, isAutoFilledCash: Bool) {
        let trimmed = currentTicker.trimmingCharacters(in: .whitespacesAndNewlines)
        if newType == .cash {
            if trimmed.isEmpty {
                return ("cash", true)
            }
            return (currentTicker, wasAutoFilledCash && trimmed.lowercased() == "cash")
        }
        if wasAutoFilledCash && trimmed.lowercased() == "cash" {
            return ("", false)
        }
        return (currentTicker, false)
    }

    // MARK: - Shared Form Content

    @ViewBuilder
    private func styledTextField(
        _ label: String,
        iosPlaceholder: String,
        macPlaceholder: String,
        text: Binding<String>,
        accessibilityHint: String = "",
        disableAutocorrection: Bool = false,
        disableAutoCapitalization: Bool = false,
        style: FundFormStyle
    ) -> some View {
        switch style {
        case .grouped:
            LabeledTextFieldRow(
                label: label,
                placeholder: iosPlaceholder,
                text: text,
                accessibilityHint: accessibilityHint,
                disableAutocorrection: disableAutocorrection,
                disableAutoCapitalization: disableAutoCapitalization
            )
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
            iosPlaceholder: "e.g. robinhood",
            macPlaceholder: "robinhood",
            text: $platform,
            accessibilityHint: platformAccessibilityHint,
            disableAutocorrection: true,
            disableAutoCapitalization: true,
            style: style
        )
        .noAutoCapitalization()
        .autocorrectionDisabled()
        .onChange(of: platform) { _, _ in
            hasEditedIdentity = true
        }
        platformSuggestionChips(style: style)
        if style == .macCard { fundFormDivider }
        styledTextField(
            "Ticker",
            iosPlaceholder: "e.g. TQQQ",
            macPlaceholder: "TQQQ",
            text: $ticker,
            accessibilityHint: tickerAccessibilityHint,
            disableAutocorrection: true,
            style: style
        )
        .uppercaseCapitalization()
        .autocorrectionDisabled()
        .onChange(of: ticker) { _, newTicker in
            hasEditedIdentity = true
            if didAutoFillCashTicker && newTicker.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() != "cash" {
                didAutoFillCashTicker = false
            }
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
            let resolved = Self.resolvedTickerForFundTypeChange(
                currentTicker: ticker,
                newType: newType,
                wasAutoFilledCash: didAutoFillCashTicker
            )
            didAutoFillCashTicker = resolved.isAutoFilledCash
            if resolved.ticker != ticker {
                ticker = resolved.ticker
            }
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
    private func platformSuggestionChips(style: FundFormStyle) -> some View {
        let platforms = availablePlatforms
        if !platforms.isEmpty {
            let normalizedCurrent = platform.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            VStack(alignment: .leading, spacing: 6) {
                Text("Existing platforms")
                    .font(.caption)
                    .foregroundStyle(.textSecondary)
                FlowLayout(spacing: 6, lineSpacing: 6, alignment: .leading) {
                    ForEach(platforms, id: \.self) { existingPlatform in
                        let isSelected = normalizedCurrent == existingPlatform.lowercased()
                        Button {
                            platform = existingPlatform
                            hasEditedIdentity = true
                        } label: {
                            HStack(spacing: 4) {
                                if isSelected {
                                    Image(systemName: "checkmark")
                                        .font(.caption2.weight(.bold))
                                        .accessibilityHidden(true)
                                }
                                Text(existingPlatform.capitalized)
                                    .font(.caption.weight(isSelected ? .semibold : .medium))
                                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                            }
                            .padding(.vertical, 5)
                            .padding(.horizontal, 10)
                            .background(isSelected ? Color.accentFill : Color.bgInput)
                            .foregroundStyle(isSelected ? .onAccentFill : .textSecondary)
                            .clipShape(.rect(cornerRadius: 6))
                            .overlay {
                                RoundedRectangle(cornerRadius: 6)
                                    .stroke(isSelected ? Color.textPrimary.opacity(0.6) : .clear, lineWidth: 1.5)
                            }
                            .minAccessibleTarget()
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(existingPlatform.capitalized)
                        .accessibilityAddTraits(isSelected ? .isSelected : [])
                        .accessibilityHint("Selects \(existingPlatform.capitalized) as the platform")
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, style == .macCard ? 6 : 2)
        }
    }

    @ViewBuilder
    private func directCashSection(style: FundFormStyle) -> some View {
        let defaultCashApyPlaceholder = cashApyDisplay(stored: fundTypeDefaults[.cash]?.cash_apy)
        switch style {
        case .grouped:
            Section {
                fundFormTipField(
                    "Starting balance ($)",
                    tip: "Initial cash balance for this fund. A positive amount records an initial deposit entry.",
                    text: $cashBalance,
                    placeholder: "0",
                    kind: .nonNegativeDecimal,
                    style: .grouped
                )
                fundFormTipField(
                    "Cash APY (%)",
                    tip: DCAHelp.cashApy,
                    text: $fields.cashApy,
                    placeholder: defaultCashApyPlaceholder,
                    kind: .nonNegativeDecimal,
                    style: .grouped
                )
            } header: {
                Text("Cash Settings")
            } footer: {
                Text("A positive starting balance records an initial deposit entry.")
            }
        case .macCard:
            fundFormTipField(
                "Starting balance ($)",
                tip: "Initial cash balance for this fund. A positive amount records an initial deposit entry.",
                text: $cashBalance,
                placeholder: "0",
                kind: .nonNegativeDecimal,
                style: .macCard
            )
            fundFormDivider
            fundFormTipField(
                "Cash APY (%)",
                tip: DCAHelp.cashApy,
                text: $fields.cashApy,
                placeholder: defaultCashApyPlaceholder,
                kind: .nonNegativeDecimal,
                style: .macCard
            )
            Text("A positive starting balance records an initial deposit entry.")
                .font(.caption)
                .foregroundStyle(.textMuted)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 6)
        }
    }

    @ViewBuilder
    private func platformCashSection(style: FundFormStyle) -> some View {
        if showPlatformCashField {
            let defaultCashApyPlaceholder = cashApyDisplay(stored: fundTypeDefaults[.cash]?.cash_apy)
            switch style {
            case .grouped:
                Section {
                    fundFormTipField("Cash balance ($)", tip: "Starting cash available for DCA purchases on this platform.", text: $cashBalance, placeholder: "0", kind: .nonNegativeDecimal, style: .grouped)
                    fundFormTipField("Platform cash APY (%)", tip: DCAHelp.cashApy, text: $platformCashApy, placeholder: defaultCashApyPlaceholder, kind: .nonNegativeDecimal, style: .grouped)
                } header: {
                    Text("Platform Cash")
                } footer: {
                    Text("A cash fund will be created for \(platform) to track available cash.")
                }
            case .macCard:
                fundFormDivider
                VStack(alignment: .leading, spacing: 8) {
                    Text("Platform Cash").font(.caption).fontWeight(.semibold).foregroundStyle(.textSecondary)
                    fundFormTipField("Cash balance ($)", tip: "Starting cash available for DCA purchases on this platform.", text: $cashBalance, placeholder: "0", kind: .nonNegativeDecimal, style: .macCard)
                    fundFormDivider
                    fundFormTipField("Platform cash APY (%)", tip: DCAHelp.cashApy, text: $platformCashApy, placeholder: defaultCashApyPlaceholder, kind: .nonNegativeDecimal, style: .macCard)
                    Text("A cash fund will be created for \(platform) to track available cash.").font(.caption).foregroundStyle(.textMuted)
                }
            }
        }
    }

    @ViewBuilder
    private func optionsContent(style: FundFormStyle) -> some View {
        FundSellCashFormSection(
            fields: $fields,
            supportsMargin: getFeatures(fundType).supportsMargin,
            minProfitPlaceholder: "100",
            cashApyPlaceholder: cashApyDisplay(stored: fundTypeDefaults[fundType]?.cash_apy),
            style: style
        )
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
                .buttonStyle(.accessiblePlain)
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
                    } else {
                        macPanel("Cash Settings") { directCashSection(style: .macCard) }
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
                    .prominentMintButton()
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
            if isTradingFund {
                tabbedDCAOptions
            } else {
                directCashSection(style: .grouped)
            }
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
        if let v = parseDecimalInput(fields.cashApy) { config.cash_apy = v / 100 }
        config.accumulate = fields.accumulate
        config.manage_cash = fields.manageCash
        if needsPlatformCash, let cashFundId = platformCashFundId {
            config.cash_fund = cashFundId
        }
        config.margin_enabled = fields.marginEnabled
        fields.applyFallback(to: &config, ticker: ticker, mode: .create(isTradingFund: isTradingFund))

        var initialEntries: [FundEntry] = []
        if fundType == .cash {
            let startingBalance = parseDecimalInput(cashBalance) ?? 0
            if startingBalance > 0 {
                initialEntries = [FundEntry(date: todayString(), value: startingBalance, cash: startingBalance, action: .DEPOSIT, amount: startingBalance, fund_size: startingBalance)]
            }
        }

        let fund = FundData(
            platform: platform.lowercased().trimmingCharacters(in: .whitespacesAndNewlines),
            ticker: ticker.lowercased().trimmingCharacters(in: .whitespacesAndNewlines),
            config: config,
            entries: initialEntries
        )

        var fundsToCreate = [fund]
        if needsPlatformCash && !platformCashExists {
            let cashPlatform = fund.platform
            var cashConfig = fundTypeDefaults[.cash] ?? FundConfig()
            cashConfig.fund_type = .cash
            cashConfig.status = .active
            cashConfig.category = .liquidity
            if let v = parseDecimalInput(platformCashApy) { cashConfig.cash_apy = v / 100 }
            let balance = parseDecimalInput(cashBalance) ?? 0
            var cashFund = FundData(platform: cashPlatform, ticker: "cash", config: cashConfig, entries: [])
            if balance > 0 {
                cashFund.entries = [FundEntry(date: todayString(), value: balance, cash: balance, action: .DEPOSIT, amount: balance, fund_size: balance)]
            }
            fundsToCreate.append(cashFund)
        }

        let store = activeStore
        Task {
            let ok = await store.addFunds(fundsToCreate)
            if ok {
                onCreated(fund.id)
                dismiss()
            } else {
                isSaving = false
                saveError = store.lastDiskWriteError ?? "Couldn't create fund. Please try again."
                showSaveError = true
            }
        }
    }
}

#if DEBUG
#Preview("CreateFund") {
    CreateFundView(onCreated: { _ in })
}

#Preview("CreateFund — Dark") {
    CreateFundView(onCreated: { _ in })
        .preferredColorScheme(.dark)
}
#endif
