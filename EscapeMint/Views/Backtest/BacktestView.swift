import SwiftUI
import Charts

private struct BacktestMetricsGridWidthKey: PreferenceKey {
    static let defaultValue: CGFloat = 900
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = nextValue()
    }
}

struct BacktestView: View, SizeClassAware {
    private var cache: BacktestCache { .shared }
    @State private var config: BacktestConfig
    @State private var selectedPreset: BacktestPreset
    @State private var showIntroGuide = false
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
    private var historicalData: [String: HistoricalData] { cache.historicalData }
    private var isRunning: Bool { cache.isRunningBacktest }
    private var availableRange: BacktestDateRange? { cache.backtestAvailableRange }

    enum SortOrder {
        case asc, desc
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
                    metricsGrid
                    chartsGrid
                    entriesTable
                }
                .padding()
                .frame(maxWidth: geo.size.width)
            }
        }
        .background(Color.bg.ignoresSafeArea())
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
    }

    // MARK: - Header

    @ViewBuilder
    private var header: some View {
        #if os(macOS)
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text("Backtest")
                    .font(.largeTitle).fontWeight(.bold).foregroundColor(.textPrimary)
                Text("Bet long on the future to build a money tree")
                    .font(.subheadline).foregroundColor(.textSecondary)
            }
            Spacer()
            dateRangePicker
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
            HStack {
                Text("Bet long on the future to build a money tree")
                    .font(.caption).foregroundColor(.textSecondary)
                    .lineLimit(1)
                Spacer()
                Button {
                    showIntroGuide = true
                } label: {
                    Label("Guide", systemImage: "book.fill")
                        .font(.caption)
                }
                .buttonStyle(.bordered).tint(.mint)
                .controlSize(.small)
            }
            ScrollView(.horizontal, showsIndicators: false) {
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
            let upperBound = parseISODate(avail.end, fallback: .distantFuture)

            HStack(spacing: 8) {
                let startBinding = Binding<Date>(
                    get: { parseISODate(dateRange?.start ?? avail.start, fallback: lowerBound) },
                    set: { newDate in
                        dateRange = BacktestDateRange(
                            start: isoDateFormatter.string(from: newDate),
                            end: dateRange?.end ?? avail.end
                        )
                        runBacktestAsync()
                    }
                )
                let endBinding = Binding<Date>(
                    get: { parseISODate(dateRange?.end ?? avail.end, fallback: upperBound) },
                    set: { newDate in
                        dateRange = BacktestDateRange(
                            start: dateRange?.start ?? avail.start,
                            end: isoDateFormatter.string(from: newDate)
                        )
                        runBacktestAsync()
                    }
                )

                dateInput(label: "Start Date", selection: startBinding, in: lowerBound...upperBound)
                Text("to").font(.caption).foregroundColor(.textMuted)
                dateInput(label: "End Date", selection: endBinding, in: lowerBound...upperBound)

                if let dr = dateRange ?? availableRange {
                    Text("\(dr.daysElapsed)d (\(String(format: "%.1f", dr.yearsElapsed))y)")
                        .font(.caption2).foregroundColor(.textMuted)
                }

                HStack(spacing: 4) {
                    ForEach(["YTD", "1Y", "2Y", "3Y", "4Y", "ALL"], id: \.self) { preset in
                        Button {
                            applyDatePreset(preset, available: avail)
                        } label: {
                            Text(preset)
                                .font(.caption2.weight(.medium))
                                .padding(.horizontal, 4).padding(.vertical, 2)
                                .background(Color.bgInput)
                                .cornerRadius(3)
                                .minAccessibleTarget()
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    private func dateInput(label: String, selection: Binding<Date>, in range: ClosedRange<Date>) -> some View {
        DatePicker("", selection: selection, in: range, displayedComponents: .date)
            .labelsHidden()
            .accessibilityLabel(label)
            .font(.caption)
            .foregroundColor(.textPrimary)
            #if os(macOS)
            .datePickerStyle(.field)
            #else
            .datePickerStyle(.compact)
            #endif
    }

    private func applyDatePreset(_ preset: String, available: BacktestDateRange) {
        let end = available.end
        let cal = Calendar.current
        let df = isoDateFormatter

        guard let endDate = df.date(from: end) else { return }

        var startDate: Date?
        switch preset {
        case "YTD":
            startDate = cal.date(from: cal.dateComponents([.year], from: endDate))
        case "1Y":
            startDate = cal.date(byAdding: .year, value: -1, to: endDate)
        case "2Y":
            startDate = cal.date(byAdding: .year, value: -2, to: endDate)
        case "3Y":
            startDate = cal.date(byAdding: .year, value: -3, to: endDate)
        case "4Y":
            startDate = cal.date(byAdding: .year, value: -4, to: endDate)
        case "ALL":
            dateRange = available
            runBacktestAsync()
            return
        default:
            return
        }

        guard let sd = startDate else { return }
        let startStr = max(df.string(from: sd), available.start)
        dateRange = BacktestDateRange(start: startStr, end: end)
        runBacktestAsync()
    }

    // MARK: - Intro Card

    @ViewBuilder
    private var introCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Image(systemName: "sparkles")
                    .font(.title2).foregroundColor(.mint)
                Text("Welcome to EscapeMint")
                    .font(.title2).fontWeight(.bold).foregroundColor(.textPrimary)
            }

            Text("EscapeMint helps you build a Dollar Cost Averaging (DCA) strategy for long-term wealth building. Before you start tracking real funds, try backtesting a strategy against historical data to see how it would have performed.")
                .font(.subheadline).foregroundColor(.textSecondary)

            VStack(alignment: .leading, spacing: 8) {
                introStep(1, "Choose a preset or customize your asset allocation below")
                introStep(2, "Set your initial cash, weekly DCA amount, and target APY")
                introStep(3, "Run the backtest to see simulated historical returns")
                introStep(4, "When ready, go to Dashboard and create your first real fund")
            }

            HStack {
                Button {
                    showIntroGuide = true
                } label: {
                    Label("Read Full Guide", systemImage: "book.fill")
                        .font(.callout).fontWeight(.medium)
                }
                .buttonStyle(.borderedProminent).tint(.mint)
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
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .stroke(Color.mint.opacity(0.3), lineWidth: 1)
        )
        .cornerRadius(12)
    }

    private func introStep(_ number: Int, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Text("\(number)")
                .font(.caption).fontWeight(.bold).foregroundColor(.onAccentFill)
                .frame(width: 20, height: 20)
                .background(Color.accentFill).cornerRadius(10)
            Text(text)
                .font(.caption).foregroundColor(.textSecondary)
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
                           trend: MetricTrend.forValue(result.liquidGain))
                MetricCard(label: "Liquid APY",
                           value: formatPercentSigned(result.liquidAPY),
                           sub: "annualized",
                           color: Color.gain(result.liquidAPY),
                           trend: MetricTrend.forValue(result.liquidAPY))
                MetricCard(label: "Realized APY",
                           value: formatPercentSigned(result.realizedAPY),
                           sub: "from extractions",
                           color: Color.gain(result.realizedAPY),
                           trend: MetricTrend.forValue(result.realizedAPY))
                MetricCard(label: "Unrealized Gain",
                           value: formatCurrencySigned(result.unrealizedGain),
                           sub: "paper gains",
                           color: Color.gain(result.unrealizedGain),
                           trend: MetricTrend.forValue(result.unrealizedGain))
                MetricCard(label: "Realized Gain",
                           value: formatCurrencySigned(result.realizedGain),
                           sub: "extracted profits",
                           color: Color.gain(result.realizedGain),
                           trend: MetricTrend.forValue(result.realizedGain))
                MetricCard(label: "Liquid P&L",
                           value: formatCurrencySigned(result.liquidGain),
                           sub: "total gain/loss",
                           color: Color.gain(result.liquidGain),
                           trend: MetricTrend.forValue(result.liquidGain))
                MetricCard(label: "Total Invested",
                           value: formatCurrency(result.totalInvested),
                           sub: "\(result.totalBuys) buys",
                           color: .blue)
                MetricCard(label: "Total Extracted",
                           value: formatCurrency(result.totalExtracted),
                           sub: "\(result.totalSells) sells",
                           color: .mint,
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

    // MARK: - Actions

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
