import SwiftUI

private struct BacktestMetricsGridWidthKey: PreferenceKey {
    static let defaultValue: CGFloat = 900
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = nextValue()
    }
}

#if DEBUG
struct BacktestAccessibilityFramesKey: PreferenceKey {
    static let coordinateSpaceName = "backtest-accessibility-layout"
    static let defaultValue: [String: CGRect] = [:]
    static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { _, new in new })
    }
}
#endif

struct BacktestView: View, SizeClassAware {
    private var cache: BacktestCache { .shared }
    @State private var config: BacktestConfig
    @State private var selectedPreset: BacktestPreset?
    @State private var showIntroGuide = false
    @State private var fundCreationPreset: FundCreationPreset?
    @State private var dateRange: BacktestDateRange?
    @State private var sortOrder: SortOrder
    @State private var metricsGridWidth: CGFloat = 900
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.horizontalSizeClass) var horizontalSizeClass

    // First-run detection
    @AppStorage(AppStorageKeys.introCompleted) private var introCompleted = false

    // Read expensive results from persistent cache
    private var result: BacktestResult? { cache.backtestResult }
    private var preparedData: BacktestPreparedData? { cache.backtestPreparedData }
    private var backtestError: BacktestError? { cache.backtestError }
    private var historicalData: [String: HistoricalData] { cache.historicalData }
    private var isRunning: Bool { cache.isRunningBacktest }
    private var availableRange: BacktestDateRange? { cache.backtestAvailableRange }

    enum SortOrder {
        case asc, desc
    }

    enum DatePreset: String, CaseIterable, Identifiable {
        case ytd = "YTD"
        case oneYear = "1Y"
        case twoYears = "2Y"
        case threeYears = "3Y"
        case fourYears = "4Y"
        case all = "ALL"

        var id: String { rawValue }

        func dateRange(available: BacktestDateRange, calendar: Calendar = .current) -> BacktestDateRange? {
            if self == .all { return available }
            guard let endDate = isoDateFormatter.date(from: available.end) else { return nil }

            let startDate: Date?
            switch self {
            case .ytd:
                startDate = calendar.date(from: calendar.dateComponents([.year], from: endDate))
            case .oneYear:
                startDate = calendar.date(byAdding: .year, value: -1, to: endDate)
            case .twoYears:
                startDate = calendar.date(byAdding: .year, value: -2, to: endDate)
            case .threeYears:
                startDate = calendar.date(byAdding: .year, value: -3, to: endDate)
            case .fourYears:
                startDate = calendar.date(byAdding: .year, value: -4, to: endDate)
            case .all:
                return available
            }

            guard let startDate else { return nil }
            let startStr = max(isoDateFormatter.string(from: startDate), available.start)
            return BacktestDateRange(start: startStr, end: available.end)
        }

        /// Returns the single active preset matching `current`, or `nil` for custom ranges.
        /// Checks `.all` first so shorter histories where e.g. `4Y` clamps to `available`
        /// highlight only `ALL` rather than multiple presets.
        static func activePreset(
            for current: BacktestDateRange?,
            available: BacktestDateRange,
            calendar: Calendar = .current
        ) -> DatePreset? {
            let effective = current ?? available
            if effective == available {
                return .all
            }
            for preset in Self.allCases where preset != .all {
                if preset.dateRange(available: available, calendar: calendar) == effective {
                    return preset
                }
            }
            return nil
        }
    }

    private var metricsColumnCount: Int {
        #if os(macOS)
        metricsGridWidth >= 900 ? 8 : (metricsGridWidth >= 600 ? 4 : 2)
        #else
        typeSize.isAccessibilitySize ? 1 : (isWide ? 4 : 2)
        #endif
    }

    init() {
        let c = BacktestCache.shared
        _config = State(initialValue: c.backtestConfig)
        _selectedPreset = State(initialValue: c.backtestPreset)
        _dateRange = State(initialValue: c.backtestDateRange)
        _sortOrder = State(initialValue: c.backtestSortOrder == .asc ? .asc : .desc)
    }

    var body: some View {
        GeometryReader { geo in
            ScrollView {
                VStack(spacing: 8) {
                    header
                    if !introCompleted {
                        introCard
                    }
                    BacktestConfigPanel(
                        config: $config,
                        selectedPreset: $selectedPreset,
                        onConfigChanged: runBacktestAsync
                    )
                    if result == nil, !isRunning, let error = backtestError {
                        backtestEmptyStateCard(for: error)
                    } else {
                        metricsGrid
                        chartsGrid
                        entriesTable
                    }
                }
                .padding()
                .frame(maxWidth: geo.size.width)
            }
        }
        .background(Color.bg, ignoresSafeAreaEdges: .all)
        #if os(iOS)
        .navigationTitle("Backtest")
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .task {
            cache.updateBacktestConfig(config)
            if cache.isHistoricalDataLoaded {
                initAndRun()
            }
        }
        .onChange(of: cache.isHistoricalDataLoaded) { _, loaded in
            if loaded { initAndRun() }
        }
        .sheet(isPresented: $showIntroGuide) {
            IntroGuideView(isPresented: $showIntroGuide)
        }
        .sheet(item: $fundCreationPreset) { preset in
            CreateFundView(preset: preset) { fundId in
                notifyFundCreated(id: fundId)
            }
        }
    }

    // MARK: - Header

    private var activeAllocations: [(ticker: String, pct: Double)] {
        FundCreationPreset.orderedAllocations(for: config)
    }

    @ViewBuilder
    private func createFundHeaderAction(compact: Bool) -> some View {
        let allocations = activeAllocations
        if allocations.count > 1 {
            Menu {
                Section("Each real fund tracks one ticker") {
                    ForEach(allocations, id: \.ticker) { allocation in
                        Button {
                            fundCreationPreset = FundCreationPreset(from: config, ticker: allocation.ticker)
                        } label: {
                            Text("\(allocation.ticker) (\(Int((allocation.pct * 100).rounded()))%)")
                        }
                    }
                }
            } label: {
                Label("Create Fund", systemImage: "plus.circle.fill")
                    .font(compact ? .caption : .callout)
            }
            .prominentMintButton()
            .controlSize(compact ? .small : .regular)
            .accessibilityLabel("Create Fund from Backtest")
            .accessibilityIdentifier("btn-backtest-create-fund")
        } else {
            Button {
                fundCreationPreset = FundCreationPreset(from: config, ticker: allocations.first?.ticker)
            } label: {
                Label("Create Fund", systemImage: "plus.circle.fill")
                    .font(compact ? .caption : .callout)
            }
            .prominentMintButton()
            .controlSize(compact ? .small : .regular)
            .disabled(config.allocations.isEmpty)
            .accessibilityLabel("Create Fund from Backtest")
            .accessibilityIdentifier("btn-backtest-create-fund")
        }
    }

    @ViewBuilder
    private var header: some View {
        #if os(macOS)
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text("Backtest")
                    .font(.largeTitle).fontWeight(.bold).foregroundStyle(.textPrimary)
                Text("Bet long on the future to build a money tree")
                    .font(.subheadline).foregroundStyle(.textSecondary)
            }
            Spacer()
            dateRangePicker
            createFundHeaderAction(compact: false)
            Button {
                showIntroGuide = true
            } label: {
                Label("Guide", systemImage: "book.fill")
                    .font(.callout)
            }
            .buttonStyle(.bordered).tint(.mint)
        }
        #else
        VStack(alignment: .leading, spacing: 6) {
            if typeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Bet long on the future to build a money tree")
                        .font(.caption).foregroundStyle(.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 8) {
                        createFundHeaderAction(compact: true)
                        Button {
                            showIntroGuide = true
                        } label: {
                            Label("Guide", systemImage: "book.fill")
                                .font(.caption)
                        }
                        .buttonStyle(.bordered).tint(.mint)
                        .controlSize(.small)
                    }
                }
            } else {
                HStack(spacing: 6) {
                    Text("Bet long on the future to build a money tree")
                        .font(.caption).foregroundStyle(.textSecondary)
                        .lineLimit(1)
                    Spacer()
                    createFundHeaderAction(compact: true)
                    Button {
                        showIntroGuide = true
                    } label: {
                        Label("Guide", systemImage: "book.fill")
                            .font(.caption)
                    }
                    .buttonStyle(.bordered).tint(.mint)
                    .controlSize(.small)
                }
            }
            if isWide && !typeSize.isAccessibilitySize {
                ScrollView(.horizontal, showsIndicators: false) {
                    dateRangePicker
                }
            } else {
                dateRangePicker
            }
        }
        #endif
    }

    // MARK: - Date Range Picker

    @ViewBuilder
    private var dateRangePicker: some View {
        if let avail = availableRange {
            // Bounds of the selectable range, derived from the available data.
            let lowerBound = parseISODate(avail.start, fallback: .distantPast)
            let upperBound = max(lowerBound, parseISODate(avail.end, fallback: .distantFuture))
            let rawStart = parseISODate(dateRange?.start ?? avail.start, fallback: lowerBound)
            let rawEnd = parseISODate(dateRange?.end ?? avail.end, fallback: upperBound)
            let currentStart = min(max(rawStart, lowerBound), upperBound)
            let currentEnd = max(min(rawEnd, upperBound), currentStart)

            let activePreset = DatePreset.activePreset(for: dateRange, available: avail)
            let startBinding = Binding<Date>(
                get: { currentStart },
                set: { newDate in
                    let clamped = min(max(newDate, lowerBound), currentEnd)
                    dateRange = BacktestDateRange(
                        start: isoDateFormatter.string(from: clamped),
                        end: isoDateFormatter.string(from: currentEnd)
                    )
                    runBacktestAsync()
                }
            )
            let endBinding = Binding<Date>(
                get: { currentEnd },
                set: { newDate in
                    let clamped = max(min(newDate, upperBound), currentStart)
                    dateRange = BacktestDateRange(
                        start: isoDateFormatter.string(from: currentStart),
                        end: isoDateFormatter.string(from: clamped)
                    )
                    runBacktestAsync()
                }
            )

            #if os(macOS)
            HStack(spacing: 8) {
                dateRangePickersRow(
                    startBinding: startBinding,
                    endBinding: endBinding,
                    lowerBound: lowerBound,
                    upperBound: upperBound,
                    currentStart: currentStart,
                    currentEnd: currentEnd,
                    spacerBeforeDuration: false
                )
                HStack(spacing: 4) {
                    ForEach(DatePreset.allCases) { preset in
                        datePresetButton(
                            preset,
                            isSelected: activePreset == preset,
                            available: avail,
                            isCompactPill: false
                        )
                    }
                }
            }
            #else
            if isWide && !typeSize.isAccessibilitySize {
                HStack(spacing: 8) {
                    dateRangePickersRow(
                        startBinding: startBinding,
                        endBinding: endBinding,
                        lowerBound: lowerBound,
                        upperBound: upperBound,
                        currentStart: currentStart,
                        currentEnd: currentEnd,
                        spacerBeforeDuration: false
                    )
                    HStack(spacing: 4) {
                        ForEach(DatePreset.allCases) { preset in
                            datePresetButton(
                                preset,
                                isSelected: activePreset == preset,
                                available: avail,
                                isCompactPill: false
                            )
                        }
                    }
                }
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    dateRangePickersRow(
                        startBinding: startBinding,
                        endBinding: endBinding,
                        lowerBound: lowerBound,
                        upperBound: upperBound,
                        currentStart: currentStart,
                        currentEnd: currentEnd,
                        spacerBeforeDuration: !typeSize.isAccessibilitySize
                    )
                    if typeSize.isAccessibilitySize {
                        FlowLayout(spacing: 6, lineSpacing: 6, alignment: .leading) {
                            ForEach(DatePreset.allCases) { preset in
                                datePresetButton(
                                    preset,
                                    isSelected: activePreset == preset,
                                    available: avail,
                                    isCompactPill: true,
                                    fillWidth: false
                                )
                            }
                        }
                    } else {
                        HStack(spacing: 6) {
                            ForEach(DatePreset.allCases) { preset in
                                datePresetButton(
                                    preset,
                                    isSelected: activePreset == preset,
                                    available: avail,
                                    isCompactPill: true,
                                    fillWidth: true
                                )
                            }
                        }
                    }
                }
            }
            #endif
        }
    }

    @ViewBuilder
    private func dateRangePickersRow(
        startBinding: Binding<Date>,
        endBinding: Binding<Date>,
        lowerBound: Date,
        upperBound: Date,
        currentStart: Date,
        currentEnd: Date,
        spacerBeforeDuration: Bool
    ) -> some View {
        if typeSize.isAccessibilitySize {
            FlowLayout(spacing: 6, lineSpacing: 6, alignment: .leading) {
                dateInput(label: "Backtest start date", selection: startBinding, in: lowerBound...currentEnd)
                    .accessibilityIdentifier("picker-backtest-start-date")
                Text("to").font(.caption).foregroundStyle(.textMuted)
                dateInput(label: "Backtest end date", selection: endBinding, in: currentStart...upperBound)
                    .accessibilityIdentifier("picker-backtest-end-date")
                elapsedDurationLabel
            }
        } else {
            HStack(spacing: 6) {
                dateInput(label: "Backtest start date", selection: startBinding, in: lowerBound...currentEnd)
                    .accessibilityIdentifier("picker-backtest-start-date")
                Text("to").font(.caption).foregroundStyle(.textMuted)
                dateInput(label: "Backtest end date", selection: endBinding, in: currentStart...upperBound)
                    .accessibilityIdentifier("picker-backtest-end-date")
                if spacerBeforeDuration {
                    Spacer(minLength: 4)
                }
                elapsedDurationLabel
            }
        }
    }

    @ViewBuilder
    private var elapsedDurationLabel: some View {
        if let dr = dateRange ?? availableRange {
            let safeDays = max(0, dr.daysElapsed)
            let safeYears = max(0.0, dr.yearsElapsed)
            Text("\(safeDays)d (\(String(format: "%.1f", safeYears))y)")
                .font(.caption2).foregroundStyle(.textMuted)
                .lineLimit(typeSize.isAccessibilitySize ? nil : 1)
                .minimumScaleFactor(typeSize.isAccessibilitySize ? 1.0 : 0.8)
                .accessibilityLabel("\(safeDays) days, \(String(format: "%.1f", safeYears)) years")
                .accessibilityIdentifier("backtest-elapsed-duration")
        }
    }

    private func datePresetButton(
        _ preset: DatePreset,
        isSelected: Bool,
        available: BacktestDateRange,
        isCompactPill: Bool,
        fillWidth: Bool = false
    ) -> some View {
        let isAccessibility = typeSize.isAccessibilitySize
        let cornerRadius: CGFloat = isCompactPill ? 12 : 4
        let horizontalPadding: CGFloat = isAccessibility ? 10 : (isCompactPill ? 4 : 6)
        let identifier = "date-preset-\(preset.rawValue.lowercased())"
        return Button {
            applyDatePreset(preset, available: available)
        } label: {
            Text(preset.rawValue)
                .font(.caption2.weight(isSelected ? .semibold : .medium))
                .lineLimit(isAccessibility ? nil : 1)
                .minimumScaleFactor(isAccessibility ? 1.0 : 0.8)
                .frame(maxWidth: fillWidth ? .infinity : nil)
                .padding(.horizontal, horizontalPadding)
                .padding(.vertical, isCompactPill ? 5 : 3)
                .background(isSelected ? Color.accentFill : (isCompactPill ? Color.bgCard : Color.bgInput))
                .foregroundStyle(isSelected ? .onAccentFill : .textSecondary)
                .clipShape(.rect(cornerRadius: cornerRadius))
                .overlay {
                    RoundedRectangle(cornerRadius: cornerRadius)
                        .stroke(
                            isSelected
                                ? Color.textPrimary.opacity(0.6)
                                : (isCompactPill ? Color.cardBorder : .clear),
                            lineWidth: isSelected ? 1.5 : 1
                        )
                }
                .minAccessibleTarget()
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(preset.rawValue) date range")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier(identifier)
        #if DEBUG
        .background(
            GeometryReader { geo in
                Color.clear.preference(
                    key: BacktestAccessibilityFramesKey.self,
                    value: [identifier: geo.frame(in: .named(BacktestAccessibilityFramesKey.coordinateSpaceName))]
                )
            }
        )
        #endif
    }

    private func dateInput(label: String, selection: Binding<Date>, in range: ClosedRange<Date>) -> some View {
        DatePicker("", selection: selection, in: range, displayedComponents: .date)
            .labelsHidden()
            .accessibilityLabel(label)
            .font(.caption)
            .foregroundStyle(.textPrimary)
            #if os(macOS)
            .datePickerStyle(.field)
            #else
            .datePickerStyle(.compact)
            #endif
    }

    private func applyDatePreset(_ preset: DatePreset, available: BacktestDateRange) {
        guard let nextRange = preset.dateRange(available: available) else { return }
        dateRange = nextRange
        runBacktestAsync()
    }

    // MARK: - Intro Card

    @ViewBuilder
    private var introCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Image(systemName: "sparkles")
                    .font(.title2).foregroundStyle(.mint)
                Text("Welcome to EscapeMint")
                    .font(.title2).fontWeight(.bold).foregroundStyle(.textPrimary)
            }

            Text("EscapeMint helps you build a Dollar Cost Averaging (DCA) strategy for long-term wealth building. Before you start tracking real funds, try backtesting a strategy against historical data to see how it would have performed.")
                .font(.subheadline).foregroundStyle(.textSecondary)

            VStack(alignment: .leading, spacing: 8) {
                introStep(1, "Choose a preset or customize your asset allocation below")
                introStep(2, "Set your initial cash, weekly DCA amount, and target APY")
                introStep(3, "Run the backtest to see simulated historical returns")
                introStep(4, "When ready, tap Create Fund above to launch a real fund with this strategy")
            }

            HStack {
                Button {
                    showIntroGuide = true
                } label: {
                    Label("Read Full Guide", systemImage: "book.fill")
                        .font(.callout).fontWeight(.medium)
                }
                .prominentMintButton()
                .accessibilityIdentifier("btn-read-guide")

                Button {
                    introCompleted = true
                    runBacktestAsync()
                } label: {
                    Label("Get Started", systemImage: "arrow.right.circle.fill")
                        .font(.callout).fontWeight(.medium)
                }
                .buttonStyle(.bordered).tint(.mint)
                .accessibilityIdentifier("btn-get-started")
                .accessibilityLabel("Get Started")

            }
        }
        .padding(16)
        .background(Color.bgCard)
        .overlay {
            RoundedRectangle(cornerRadius: 12)
                .stroke(Color.mint.opacity(0.3), lineWidth: 1)
        }
        .clipShape(.rect(cornerRadius: 12))
    }

    private func introStep(_ number: Int, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Text("\(number)")
                .font(.caption).fontWeight(.bold).foregroundStyle(.onAccentFill)
                .frame(width: 20, height: 20)
                .background(Color.accentFill, in: .rect(cornerRadius: 10))
            Text(text)
                .font(.caption).foregroundStyle(.textSecondary)
        }
    }

    // MARK: - Metrics Grid (8 cards)

    @ViewBuilder
    private var metricsGrid: some View {
        if let result {
            let columns = Array(repeating: GridItem(.flexible(), spacing: 8), count: metricsColumnCount)
            LazyVGrid(columns: columns, spacing: 8) {
                MetricCard(label: "Final Value",
                           value: formatCurrency(result.finalValue),
                           sub: formatPercentSigned(result.liquidGain / max(1, config.initialCash)),
                           color: Color.gain(result.liquidGain),
                           tooltip: "Ending portfolio value, including remaining asset equity and cash balance",
                           trend: MetricTrend.forValue(result.liquidGain))
                MetricCard(label: "Liquid APY",
                           value: formatPercentSigned(result.liquidAPY),
                           sub: "annualized",
                           color: Color.gain(result.liquidAPY),
                           tooltip: "Annualized return based on total liquid gain if liquidated at the end of the backtest",
                           trend: MetricTrend.forValue(result.liquidAPY))
                MetricCard(label: "Realized APY",
                           value: formatPercentSigned(result.realizedAPY),
                           sub: "from extractions",
                           color: Color.gain(result.realizedAPY),
                           tooltip: "Annualized return from profits actually extracted via sells, dividends, and cash interest",
                           trend: MetricTrend.forValue(result.realizedAPY))
                MetricCard(label: "Unrealized Gain",
                           value: formatCurrencySigned(result.unrealizedGain),
                           sub: "paper gains",
                           color: Color.gain(result.unrealizedGain),
                           tooltip: "Paper gains: ending position value minus cost basis (not yet realized)",
                           trend: MetricTrend.forValue(result.unrealizedGain))
                MetricCard(label: "Realized Gain",
                           value: formatCurrencySigned(result.realizedGain),
                           sub: "extracted profits",
                           color: Color.gain(result.realizedGain),
                           tooltip: "Profits already extracted from sells, dividends, and cash interest",
                           trend: MetricTrend.forValue(result.realizedGain))
                MetricCard(label: "Liquid P&L",
                           value: formatCurrencySigned(result.liquidGain),
                           sub: "total gain/loss",
                           color: Color.gain(result.liquidGain),
                           tooltip: "Total lifetime gain or loss: Unrealized + Realized (if liquidated at the end)",
                           trend: MetricTrend.forValue(result.liquidGain))
                MetricCard(label: "Total Invested",
                           value: formatCurrency(result.totalInvested),
                           sub: "\(result.totalBuys) buys",
                           color: .infoText,
                           tooltip: "Total dollar amount deployed into asset purchases across all simulated buys")
                MetricCard(label: "Total Extracted",
                           value: formatCurrency(result.totalExtracted),
                           sub: "\(result.totalSells) sells",
                           color: .mint,
                           tooltip: "Total dollar proceeds taken out of positions across all simulated sells",
                           trend: result.totalExtracted > 0 ? .inflow : .neutral)
            }
            .background(metricsGridWidthReader)
        } else if isRunning {
            metricsPlaceholder
        }
    }

    @ViewBuilder
    private var metricsPlaceholder: some View {
        let columns = Array(repeating: GridItem(.flexible(), spacing: 8), count: metricsColumnCount)
        LazyVGrid(columns: columns, spacing: 8) {
            ForEach(["Final Value", "Liquid APY", "Realized APY", "Unrealized Gain",
                     "Realized Gain", "Liquid P&L", "Total Invested", "Total Extracted"], id: \.self) { label in
                MetricCard(label: label, value: "---", sub: "loading...", color: .textMuted)
                    .redacted(reason: .placeholder)
                    .shimmer()
            }
        }
        .background(metricsGridWidthReader)
    }

    private var metricsGridWidthReader: some View {
        GeometryReader { geo in
            Color.clear.preference(key: BacktestMetricsGridWidthKey.self, value: geo.size.width)
        }
        .onPreferenceChange(BacktestMetricsGridWidthKey.self) { metricsGridWidth = $0 }
    }

    // MARK: - Charts Grid

    @ViewBuilder
    private var chartsGrid: some View {
        if let result, let prepared = preparedData, result.entries.count > 1 {
            BacktestChartsGrid(prepared: prepared)
        } else if isRunning {
            BacktestChartsPlaceholder()
        }
    }

    // MARK: - Entries Table

    @ViewBuilder
    private var entriesTable: some View {
        if result == nil, isRunning {
            BacktestTablePlaceholder()
        } else if let result, let prepared = preparedData, !result.entries.isEmpty {
            BacktestTransactions(
                entries: result.entries,
                reversedEntries: prepared.reversedEntries,
                sortOrder: $sortOrder
            )
        }
    }

    // MARK: - Empty / Error State Card

    @ViewBuilder
    private func backtestEmptyStateCard(for error: BacktestError) -> some View {
        let presentation = emptyStatePresentation(for: error)

        VStack(spacing: 12) {
            Image(systemName: presentation.icon)
                .font(.title2)
                .foregroundStyle(presentation.tint)
                .accessibilityHidden(true)

            Text(presentation.title)
                .font(.headline)
                .foregroundStyle(.textPrimary)
                .multilineTextAlignment(.center)

            Text(presentation.message)
                .font(.subheadline)
                .foregroundStyle(.textSecondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 460)

            HStack(spacing: 10) {
                if presentation.showUseFullDateRange, availableRange != nil {
                    Button {
                        useFullDateRange()
                    } label: {
                        Label("Use Full Date Range", systemImage: "calendar")
                            .font(.callout.weight(.medium))
                    }
                    .prominentMintButton()
                    .accessibilityLabel("Use Full Date Range")
                    .accessibilityIdentifier("btn-use-full-date-range")
                }

                if presentation.showResetToBlend || availableRange == nil {
                    Button {
                        resetToBlend()
                    } label: {
                        Label("Reset to Blend", systemImage: "arrow.counterclockwise")
                            .font(.callout.weight(.medium))
                    }
                    .prominentMintButton()
                    .accessibilityLabel("Reset to Blend preset")
                    .accessibilityIdentifier("btn-reset-to-blend")
                }
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity)
        .cardStyle(cornerRadius: 12, borderColor: presentation.tint.opacity(0.35))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("backtest-empty-state-card")
    }

    private func emptyStatePresentation(for error: BacktestError) -> (
        icon: String,
        tint: Color,
        title: String,
        message: String,
        showResetToBlend: Bool,
        showUseFullDateRange: Bool
    ) {
        switch error {
        case .noAllocation:
            return (
                icon: "slider.horizontal.3",
                tint: .destructiveText,
                title: "No Assets Allocated",
                message: "All asset weights are currently at 0%. Increase at least one slider or restore the default Blend preset to run a simulation.",
                showResetToBlend: true,
                showUseFullDateRange: false
            )
        case .invalidDateRange:
            return (
                icon: "calendar.badge.exclamationmark",
                tint: .warningText,
                title: "Invalid Date Range",
                message: "The start date must be on or before the end date. Reset to the full available historical range to run the simulation.",
                showResetToBlend: false,
                showUseFullDateRange: true
            )
        case .insufficientDateOverlap:
            return (
                icon: "calendar.badge.minus",
                tint: .warningText,
                title: "Not Enough Overlapping History",
                message: "Fewer than two weekly data points exist for the selected assets and date window. Widen the date range or reset to the full available overlap.",
                showResetToBlend: availableRange == nil || dateRange == availableRange,
                showUseFullDateRange: availableRange != nil && dateRange != availableRange
            )
        case .missingHistoricalData:
            return (
                icon: "exclamationmark.triangle.fill",
                tint: .destructiveText,
                title: "Historical Data Unavailable",
                message: "Historical price data could not be loaded for one or more selected assets. Restore the default Blend preset to continue.",
                showResetToBlend: true,
                showUseFullDateRange: false
            )
        }
    }

    // MARK: - Actions

    private func resetToBlend() {
        let preset: BacktestPreset = .blend
        selectedPreset = preset
        var presetConfig = preset.config(accumulate: config.accumulate)
        presetConfig.reinvest = config.reinvest
        config = presetConfig
        runBacktestAsync()
    }

    private func useFullDateRange() {
        dateRange = availableRange
        runBacktestAsync()
    }

    private func initAndRun() {
        cache.updateAvailableRange()
        if dateRange == nil {
            dateRange = cache.backtestAvailableRange
        }
        if introCompleted {
            runBacktestAsync()
        }
    }

    private func runBacktestAsync() {
        cache.updateBacktestConfig(config)
        cache.updateBacktestDateRange(dateRange)
        cache.updateBacktestPreset(selectedPreset)
        cache.updateBacktestSortOrder(sortOrder == .asc ? .asc : .desc)
        cache.runBacktestIfNeeded()
        dateRange = cache.backtestDateRange
    }
}

// MARK: - Asset Colors

extension Color {
    static let assetSPXL = Color(
        light: Color(red: 59/255, green: 130/255, blue: 246/255),    // blue
        dark: Color(red: 96/255, green: 165/255, blue: 250/255)      // blue-400
    )
    static let assetVTI = Color(
        light: Color(red: 139/255, green: 92/255, blue: 246/255),    // purple
        dark: Color(red: 167/255, green: 139/255, blue: 250/255)     // purple-400
    )
    static let assetBRGNX = Color(
        light: Color(red: 6/255, green: 182/255, blue: 212/255),     // cyan
        dark: Color(red: 34/255, green: 211/255, blue: 238/255)      // cyan-400
    )
    static let assetTQQQ = Color(
        light: Color(red: 34/255, green: 197/255, blue: 94/255),     // green
        dark: Color(red: 74/255, green: 222/255, blue: 128/255)      // green-400
    )
    static let assetBTC = Color(
        light: Color(red: 249/255, green: 115/255, blue: 22/255),    // orange
        dark: Color(red: 251/255, green: 146/255, blue: 60/255)      // orange-400
    )
    static let assetGLD = Color(
        light: Color(red: 234/255, green: 179/255, blue: 8/255),     // yellow
        dark: Color(red: 250/255, green: 204/255, blue: 21/255)      // yellow-400
    )
    static let assetSLV = Color(
        light: Color(red: 148/255, green: 163/255, blue: 184/255),   // gray
        dark: Color(red: 203/255, green: 213/255, blue: 225/255)     // slate-300
    )
    static let assetQQQ = Color(
        light: Color(red: 14/255, green: 116/255, blue: 144/255),    // teal
        dark: Color(red: 56/255, green: 189/255, blue: 248/255)      // sky
    )
    static let assetSOXX = Color(
        light: Color(red: 190/255, green: 24/255, blue: 93/255),     // pink
        dark: Color(red: 244/255, green: 114/255, blue: 182/255)
    )
    static let assetSOXL = Color(
        light: Color(red: 185/255, green: 28/255, blue: 28/255),     // red
        dark: Color(red: 248/255, green: 113/255, blue: 113/255)
    )
}

#if DEBUG
#Preview("Backtest") {
    PreviewData.seedStore()
    return NavigationStack { BacktestView() }
}

#Preview("Backtest — Dark") {
    PreviewData.seedStore()
    return NavigationStack { BacktestView() }
        .preferredColorScheme(.dark)
}
#endif
