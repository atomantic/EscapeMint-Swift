import SwiftUI

struct BacktestConfigPanel: View, SizeClassAware {
    @AppStorage(AppStorageKeys.showInstruments) private var showInstruments = true
    struct AllocationAsset: Identifiable {
        let label: String
        let keyPath: WritableKeyPath<BacktestConfig, Double>
        let color: Color
        var id: String { label }
    }

    static let allAllocationAssets: [AllocationAsset] = [
        AllocationAsset(label: "SPXL", keyPath: \.spxlPct, color: .assetSPXL),
        AllocationAsset(label: "VTI", keyPath: \.vtiPct, color: .assetVTI),
        AllocationAsset(label: "BRGNX", keyPath: \.brgnxPct, color: .assetBRGNX),
        AllocationAsset(label: "TQQQ", keyPath: \.tqqqPct, color: .assetTQQQ),
        AllocationAsset(label: "QQQ", keyPath: \.qqqPct, color: .assetQQQ),
        AllocationAsset(label: "SOXL", keyPath: \.soxlPct, color: .assetSOXL),
        AllocationAsset(label: "SOXX", keyPath: \.soxxPct, color: .assetSOXX),
        AllocationAsset(label: "BTC", keyPath: \.btcPct, color: .assetBTC),
        AllocationAsset(label: "GLD", keyPath: \.gldPct, color: .assetGLD),
        AllocationAsset(label: "SLV", keyPath: \.slvPct, color: .assetSLV),
    ]

    /// Returns the asset sliders to display: active (> 0%) and recently zeroed assets
    /// first, followed by remaining zero-weight assets only when `showAll` is enabled.
    static func visibleAllocationAssets(
        for config: BacktestConfig,
        showAll: Bool,
        revealedZeroAssets: Set<String> = []
    ) -> [AllocationAsset] {
        let active = allAllocationAssets.filter { config[keyPath: $0.keyPath] > 0 }
        let revealedZero = allAllocationAssets.filter {
            config[keyPath: $0.keyPath] <= 0 && revealedZeroAssets.contains($0.label)
        }
        if !showAll {
            return active + revealedZero
        }
        let remainingZero = allAllocationAssets.filter {
            config[keyPath: $0.keyPath] <= 0 && !revealedZeroAssets.contains($0.label)
        }
        return active + revealedZero + remainingZero
    }

    /// Computes the updated config when switching between Accumulate and Harvest modes.
    /// When a preset is active, reloads that preset's mode-specific defaults while
    /// preserving `reinvest`; in Custom mode (`selectedPreset == nil`), updates only
    /// `accumulate`.
    static func configAfterModeToggle(
        current: BacktestConfig,
        selectedPreset: BacktestPreset?,
        accumulate: Bool
    ) -> BacktestConfig {
        if let preset = selectedPreset {
            var updated = preset.config(accumulate: accumulate)
            updated.reinvest = current.reinvest
            return updated
        }
        var updated = current
        updated.accumulate = accumulate
        return updated
    }

    @Binding var config: BacktestConfig
    @Binding var selectedPreset: BacktestPreset?
    let onConfigChanged: () -> Void
    @State private var draftConfig: BacktestConfig
    #if !os(macOS)
    @State private var isCompactExpanded = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    #endif
    @State private var showAllAssets = false
    @State private var revealedZeroAssets: Set<String> = []
    @Environment(\.horizontalSizeClass) var horizontalSizeClass
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .caption) private var allocationLabelMinWidth: CGFloat = 42
    @ScaledMetric(relativeTo: .caption) private var allocationPctMinWidth: CGFloat = 34
    #if os(macOS)
    @ScaledMetric(relativeTo: .caption) private var styledSliderLabelMinWidth: CGFloat = 110
    #else
    @ScaledMetric(relativeTo: .caption) private var styledSliderLabelMinWidth: CGFloat = 100
    #endif
    @ScaledMetric(relativeTo: .caption) private var styledSliderValueMinWidth: CGFloat = 72

    init(
        config: Binding<BacktestConfig>,
        selectedPreset: Binding<BacktestPreset?>,
        onConfigChanged: @escaping () -> Void
    ) {
        self._config = config
        self._selectedPreset = selectedPreset
        self.onConfigChanged = onConfigChanged
        self._draftConfig = State(initialValue: config.wrappedValue)
    }

    private func commitDraft() {
        config = draftConfig
        onConfigChanged()
    }

    private func applyPreset(_ preset: BacktestPreset) {
        selectedPreset = preset
        var presetConfig = preset.config(accumulate: draftConfig.accumulate)
        presetConfig.reinvest = draftConfig.reinvest
        draftConfig = presetConfig
        revealedZeroAssets.removeAll()
        commitDraft()
    }

    private func toggleFundMode(accumulate: Bool) {
        guard draftConfig.accumulate != accumulate else { return }
        draftConfig = Self.configAfterModeToggle(
            current: draftConfig,
            selectedPreset: selectedPreset,
            accumulate: accumulate
        )
        if selectedPreset != nil {
            revealedZeroAssets.removeAll()
        }
        commitDraft()
    }

    var body: some View {
        VStack(spacing: 0) {
            #if os(macOS)
            if dynamicTypeSize.isAccessibilitySize {
                VStack(spacing: 12) {
                    allocationColumn
                    Divider()
                    strategyColumn
                    Divider()
                    dcaTiersColumn
                    Divider()
                    fundModeColumn
                }
                .padding(12)
            } else {
                HStack(alignment: .top, spacing: 16) {
                    allocationColumn
                    Divider()
                    strategyColumn
                    Divider()
                    dcaTiersColumn
                    Divider()
                    fundModeColumn
                }
                .fixedSize(horizontal: false, vertical: true)
                .padding(12)
            }
            #else
            if isWide && !dynamicTypeSize.isAccessibilitySize {
                // iPad: 2x2 grid layout
                HStack(alignment: .top, spacing: 16) {
                    VStack(spacing: 12) {
                        allocationColumn
                        Divider()
                        strategyColumn
                    }
                    Divider()
                    VStack(spacing: 12) {
                        dcaTiersColumn
                        Divider()
                        fundModeColumn
                    }
                }
                .padding(12)
            } else {
                compactConfigPanel
                    .padding(12)
            }
            #endif
        }
        .cardStyle()
        .onChange(of: config) { _, newConfig in
            if draftConfig != newConfig {
                draftConfig = newConfig
            }
        }
    }

    // MARK: - Compact Collapsible Panel (iPhone)

    #if !os(macOS)
    @ViewBuilder
    private var compactConfigPanel: some View {
        VStack(alignment: .leading, spacing: 8) {
            compactSummaryHeader

            if isCompactExpanded {
                Divider()
                VStack(spacing: 12) {
                    allocationColumn
                    Divider()
                    strategyColumn
                    Divider()
                    dcaTiersColumn
                    Divider()
                    fundModeColumn
                }
            } else {
                allocationBar
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(allocationBarAccessibilityLabel)
                    .accessibilityIdentifier("allocation-bar")

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(BacktestPreset.allCases) { preset in
                            presetChipButton(preset, fillWidth: false)
                        }
                    }
                }
            }
        }
    }

    private var compactSummaryHeader: some View {
        AdaptiveStack(
            horizontalAlignment: .leading,
            verticalAlignment: .center,
            horizontalSpacing: 6,
            verticalSpacing: 8
        ) {
            if dynamicTypeSize.isAccessibilitySize {
                FlowLayout(spacing: 6, lineSpacing: 6, alignment: .leading) {
                    compactSummaryBadges
                }
                #if DEBUG
                .background(
                    GeometryReader { geo in
                        Color.clear.preference(
                            key: BacktestAccessibilityFramesKey.self,
                            value: ["compact-summary-badges": geo.frame(in: .named(BacktestAccessibilityFramesKey.coordinateSpaceName))]
                        )
                    }
                )
                #endif
            } else {
                compactSummaryBadges
                Spacer(minLength: 4)
            }

            compactToggleButton
        }
    }

    @ViewBuilder
    private var compactSummaryBadges: some View {
        let isAccessibility = dynamicTypeSize.isAccessibilitySize
        if let preset = selectedPreset {
            Text(preset.rawValue)
                .font(.subheadline.weight(.bold))
                .foregroundStyle(.textPrimary)
                .lineLimit(isAccessibility ? nil : 1)
        } else if isCompactExpanded {
            Text("Custom")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.textSecondary)
                .tagBadge(background: Color.bgInput)
                .accessibilityLabel("Custom configuration active")
        } else {
            Text("Custom")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.textSecondary)
                .tagBadge(background: Color.bgInput)
                .accessibilityLabel("Custom configuration active")
                .accessibilityIdentifier("preset-custom-badge")
        }

        Text(draftConfig.accumulate ? "Accumulate" : "Harvest")
            .font(.caption2.weight(.semibold))
            .lineLimit(isAccessibility ? nil : 1)
            .fixedSize(horizontal: !isAccessibility, vertical: isAccessibility)
            .tagBadge(tone: .mint)
            .accessibilityLabel("Fund mode \(draftConfig.accumulate ? "Accumulate" : "Harvest")")

        if !isCompactExpanded {
            Text("\(totalAllocationPercent)%")
                .font(.caption2.weight(.semibold).monospacedDigit())
                .lineLimit(isAccessibility ? nil : 1)
                .fixedSize(horizontal: !isAccessibility, vertical: isAccessibility)
                .tagBadge(tone: allocationTotalTone)
                .accessibilityLabel(allocationTotalAccessibilityLabel)
                .accessibilityIdentifier("allocation-total-badge")
        }
    }

    private var compactToggleButton: some View {
        Button {
            if reduceMotion {
                isCompactExpanded.toggle()
            } else {
                withAnimation(.easeInOut(duration: 0.2)) {
                    isCompactExpanded.toggle()
                }
            }
        } label: {
            HStack(spacing: 4) {
                Text(isCompactExpanded ? "Done" : "Tune")
                    .font(.caption.weight(.semibold))
                Image(systemName: isCompactExpanded ? "chevron.up" : "chevron.down")
                    .font(.caption2.weight(.semibold))
                    .accessibilityHidden(true)
            }
            .foregroundStyle(.textSecondary)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(Color.bgInput)
            .clipShape(.rect(cornerRadius: 6))
            .minAccessibleTarget(alignment: dynamicTypeSize.isAccessibilitySize ? .leading : .trailing)
        }
        .buttonStyle(.accessiblePlain(enforceMinTarget: false, focusRingCornerRadius: 6))
        .accessibilityLabel(isCompactExpanded ? "Collapse configuration" : "Tune configuration")
        .accessibilityValue(isCompactExpanded ? "Expanded" : "Collapsed")
        .accessibilityIdentifier("btn-toggle-config-panel")
        #if DEBUG
        .background(
            GeometryReader { geo in
                Color.clear.preference(
                    key: BacktestAccessibilityFramesKey.self,
                    value: ["btn-toggle-config-panel": geo.frame(in: .named(BacktestAccessibilityFramesKey.coordinateSpaceName))]
                )
            }
        )
        #endif
    }
    #endif

    // MARK: - Allocation Column

    private var totalAllocationPercent: Int {
        Int((draftConfig.totalAllocation * 100).rounded())
    }

    private var allocationTotalTone: BadgeTone {
        if totalAllocationPercent == 100 {
            return .mint
        } else if totalAllocationPercent == 0 {
            return .destructive
        } else {
            return .warning
        }
    }

    private var showNormalizeButton: Bool {
        totalAllocationPercent > 0 && totalAllocationPercent != 100
    }

    private var allocationTotalAccessibilityLabel: String {
        if totalAllocationPercent == 100 {
            return "Total allocation 100 percent"
        } else if totalAllocationPercent == 0 {
            return "Total allocation 0 percent, no assets selected"
        } else {
            return "Total allocation \(totalAllocationPercent) percent, simulation will normalize to 100 percent"
        }
    }

    private var allocationBarAccessibilityLabel: String {
        allocationBarSegments.isEmpty
            ? "Asset allocation bar, empty, 0 percent allocated"
            : "Asset allocation bar showing \(allocationBarSegments.map { "\($0.label) \(Int(($0.pct * 100).rounded()))%" }.joined(separator: ", "))"
    }

    @ViewBuilder
    private var allocationColumn: some View {
        let visibleAssets = Self.visibleAllocationAssets(
            for: draftConfig,
            showAll: showAllAssets,
            revealedZeroAssets: revealedZeroAssets
        )
        let hiddenAssets = Self.allAllocationAssets.filter { asset in
            !visibleAssets.contains(where: { $0.label == asset.label })
        }

        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text("Allocation")
                    .font(.caption)
                    .fontWeight(.medium)
                    .foregroundStyle(.textMuted)
                    .sectionHeading()

                Text("\(totalAllocationPercent)%")
                    .font(.caption2.weight(.semibold).monospacedDigit())
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .tagBadge(tone: allocationTotalTone)
                    .accessibilityLabel(allocationTotalAccessibilityLabel)
                    .accessibilityIdentifier("allocation-total-badge")

                Spacer(minLength: 4)

                if showNormalizeButton {
                    Button {
                        draftConfig.normalizeAllocations()
                        selectedPreset = nil
                        commitDraft()
                    } label: {
                        Text("Normalize to 100%")
                            .font(.caption2.weight(.medium))
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                            .tagBadge(tone: .warning)
                    }
                    .buttonStyle(.accessiblePlain)
                    .accessibilityLabel("Normalize allocation to 100 percent")
                    .accessibilityIdentifier("btn-normalize-allocation")
                }
            }

            if showNormalizeButton {
                Text("Weights are automatically normalized to 100% in simulation.")
                    .font(.caption2)
                    .foregroundStyle(.warningText)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("allocation-normalize-note")
            }

            // Allocation bar
            allocationBar
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(allocationBarAccessibilityLabel)
                .accessibilityIdentifier("allocation-bar")

            // Active (and revealed) asset sliders
            ForEach(visibleAssets) { asset in
                allocationSlider(asset)
            }

            if !hiddenAssets.isEmpty || showAllAssets {
                HStack(spacing: 8) {
                    if !hiddenAssets.isEmpty {
                        Menu {
                            ForEach(hiddenAssets) { asset in
                                Button {
                                    draftConfig[keyPath: asset.keyPath] = 0.05
                                    revealedZeroAssets.insert(asset.label)
                                    selectedPreset = nil
                                    commitDraft()
                                } label: {
                                    Text(asset.label)
                                }
                            }
                        } label: {
                            Label("Add Asset", systemImage: "plus.circle")
                                .font(.caption2.weight(.semibold))
                                .actionBadge(tone: .mint, interactive: true)
                        }
                        #if os(macOS)
                        .menuStyle(.borderlessButton)
                        #endif
                        .accessibilityLabel("Add asset to allocation")
                        .accessibilityIdentifier("btn-add-allocation-asset")
                    }

                    Button {
                        showAllAssets.toggle()
                        if !showAllAssets {
                            revealedZeroAssets.removeAll()
                        }
                    } label: {
                        Text(showAllAssets ? "Active Only" : "Show All (\(Self.allAllocationAssets.count))")
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(.textSecondary)
                            .actionBadge(background: Color.bgInput, interactive: true)
                    }
                    .buttonStyle(.accessiblePlain(enforceMinTarget: false, focusRingCornerRadius: 6))
                    .accessibilityLabel(showAllAssets ? "Show active assets only" : "Show all \(Self.allAllocationAssets.count) assets")
                    .accessibilityIdentifier("btn-toggle-all-assets")

                    Spacer(minLength: 0)
                }
            }

            if draftConfig.tqqqPct > 0 || draftConfig.soxlPct > 0 || draftConfig.spxlPct > 0 {
                Text("In a multi-year bear, a daily-reset 3x fund can fall more than 99% and then be closed or reverse-split. On the fund, you can turn on a 1x fallback (TQQQ to QQQ, SOXL to SOXX, SPXL to SPY). It stays off until you enable it. A one-day 33% wipeout is a stress test: these indexes have not had a day that large. Do not use margin.")
                    .font(.caption2)
                    .foregroundStyle(.textMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("allocation-section")
    }

    @ViewBuilder
    private var allocationBar: some View {
        let segments = allocationBarSegments
        let scale = max(1.0, draftConfig.totalAllocation)

        VStack(alignment: .leading, spacing: 4) {
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Rectangle().fill(Color.bgInput)

                    HStack(spacing: 0) {
                        ForEach(segments, id: \.label) { segment in
                            let fraction = segment.pct / scale
                            let width = geo.size.width * fraction
                            if width > 0 {
                                ZStack {
                                    Rectangle().fill(segment.color)
                                    Rectangle().stroke(Color.bgCard.opacity(0.6), lineWidth: 0.75)
                                }
                                .frame(width: width)
                            }
                        }
                    }
                }
            }
            .frame(height: 12)
            .clipShape(.rect(cornerRadius: 4))

            if showInstruments, !segments.isEmpty { AllocationScale(maximum: scale) }
            if !segments.isEmpty {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 74), spacing: 6)], alignment: .leading, spacing: 3) {
                    ForEach(segments, id: \.label) { segment in
                        HStack(spacing: 4) {
                            RoundedRectangle(cornerRadius: 2)
                                .fill(segment.color)
                                .overlay { RoundedRectangle(cornerRadius: 2).stroke(Color.controlBorder, lineWidth: 0.75) }
                                .frame(width: 8, height: 8)
                            Text("\(segment.label) \(Int((segment.pct * 100).rounded()))%")
                                .font(.caption2)
                                .foregroundStyle(.textSecondary)
                                .lineLimit(1)
                        }
                    }
                }
            }
        }
    }

    private var allocationBarSegments: [(label: String, pct: Double, color: Color)] {
        [
            ("SPXL", draftConfig.spxlPct, .assetSPXL),
            ("VTI", draftConfig.vtiPct, .assetVTI),
            ("BRGNX", draftConfig.brgnxPct, .assetBRGNX),
            ("TQQQ", draftConfig.tqqqPct, .assetTQQQ),
            ("QQQ", draftConfig.qqqPct, .assetQQQ),
            ("SOXL", draftConfig.soxlPct, .assetSOXL),
            ("SOXX", draftConfig.soxxPct, .assetSOXX),
            ("BTC", draftConfig.btcPct, .assetBTC),
            ("GLD", draftConfig.gldPct, .assetGLD),
            ("SLV", draftConfig.slvPct, .assetSLV),
        ].filter { $0.pct > 0 }
    }

    private func manualEditBinding(_ binding: Binding<Double>) -> Binding<Double> {
        Binding(
            get: { binding.wrappedValue },
            set: { newValue in
                if newValue != binding.wrappedValue {
                    binding.wrappedValue = newValue
                    selectedPreset = nil
                }
            }
        )
    }

    @ViewBuilder
    private func allocationSlider(_ asset: AllocationAsset) -> some View {
        let value = Binding<Double>(
            get: { draftConfig[keyPath: asset.keyPath] },
            set: { newValue in
                if newValue != draftConfig[keyPath: asset.keyPath] {
                    draftConfig[keyPath: asset.keyPath] = newValue
                    if newValue <= 0 {
                        revealedZeroAssets.insert(asset.label)
                    }
                    selectedPreset = nil
                }
            }
        )
        let pctValue = Int((value.wrappedValue * 100).rounded())
        if dynamicTypeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Circle().fill(asset.color).frame(width: 8, height: 8)
                        .accessibilityHidden(true)
                    Text(asset.label)
                        .font(.caption).foregroundStyle(.textSecondary)
                    Spacer(minLength: 8)
                    Text("\(pctValue)%")
                        .font(.caption.monospaced()).foregroundStyle(.textMuted)
                        .accessibilityHidden(true)
                }
                CompactSlider(value: value, range: 0...1, step: 0.05, tint: asset.color) {
                    commitDraft()
                }
                .accessibilityLabel("\(asset.label) allocation")
                .accessibilityValue("\(pctValue) percent")
                .accessibilityIdentifier("slider-\(asset.label.lowercased())")
            }
        } else {
            HStack(spacing: 4) {
                Circle().fill(asset.color).frame(width: 6, height: 6)
                    .accessibilityHidden(true)
                Text(asset.label)
                    .font(.caption).foregroundStyle(.textSecondary)
                    .frame(minWidth: allocationLabelMinWidth, alignment: .leading)
                    .lineLimit(1)
                CompactSlider(value: value, range: 0...1, step: 0.05, tint: asset.color) {
                    commitDraft()
                }
                .accessibilityLabel("\(asset.label) allocation")
                .accessibilityValue("\(pctValue) percent")
                .accessibilityIdentifier("slider-\(asset.label.lowercased())")
                Text("\(pctValue)%")
                    .font(.caption.monospaced()).foregroundStyle(.textMuted)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .frame(minWidth: allocationPctMinWidth, alignment: .trailing)
                    .accessibilityHidden(true)
            }
        }
    }

    // MARK: - Strategy Column

    @ViewBuilder
    private var strategyColumn: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Strategy").font(.caption).fontWeight(.medium).foregroundStyle(.textMuted)
                .sectionHeading()

            styledSlider("Initial Cash", value: $draftConfig.initialCash,
                         range: 1000...100000, step: 1000,
                         tip: DCAHelp.initialCash,
                         format: { formatCurrency($0) })
            styledSlider("Target APY", value: $draftConfig.targetAPY,
                         range: 0...1, step: 0.01,
                         tip: DCAHelp.targetApy,
                         format: { "\(Int($0 * 100))%" })
            styledSlider("Min Profit", value: $draftConfig.minProfitUSD,
                         range: 0...5000, step: 50,
                         tip: DCAHelp.minProfit,
                         format: { formatCurrency($0) })
            styledSlider("Cash APY", value: $draftConfig.cashAPY,
                         range: 0...0.10, step: 0.005,
                         tip: DCAHelp.cashApy,
                         format: { String(format: "%.1f%%", $0 * 100) })
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: - DCA Tiers Column

    @ViewBuilder
    private var dcaTiersColumn: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("DCA Tiers").font(.caption).fontWeight(.medium).foregroundStyle(.textMuted)
                .sectionHeading()

            styledSlider("Min (\u{2265} target)", value: $draftConfig.inputMin,
                         range: 0...1000, step: 10,
                         tip: DCAHelp.minDCA,
                         format: { formatCurrency($0) })
            styledSlider("Mid (< target)", value: $draftConfig.inputMid,
                         range: 0...1000, step: 10,
                         tip: DCAHelp.midDCA,
                         format: { formatCurrency($0) })
            styledSlider("Max (\u{2264} \(Int(draftConfig.maxAtPct * 100))%)", value: $draftConfig.inputMax,
                         range: 0...1000, step: 10,
                         tip: DCAHelp.maxDCA,
                         format: { formatCurrency($0) })

            let thresholdBinding = Binding<Double>(
                get: { abs(draftConfig.maxAtPct) * 100 },
                set: { draftConfig.maxAtPct = -($0 / 100) }
            )
            styledSlider("Threshold", value: thresholdBinding,
                         range: 10...50, step: 5,
                         tip: DCAHelp.maxThreshold,
                         format: { "-\(Int($0))%" })
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: - Fund Mode Column

    @ViewBuilder
    private var fundModeColumn: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Fund Mode").font(.caption).fontWeight(.medium).foregroundStyle(.textMuted)
                .sectionHeading()

            // Accumulate / Harvest toggle
            HStack(spacing: 4) {
                Button {
                    toggleFundMode(accumulate: true)
                } label: {
                    HStack(spacing: 4) {
                        if draftConfig.accumulate {
                            Image(systemName: "checkmark")
                                .font(.caption2.weight(.bold))
                                .accessibilityHidden(true)
                        }
                        Text("Accumulate")
                            .font(.caption.weight(draftConfig.accumulate ? .semibold : .medium))
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 5)
                    .background(draftConfig.accumulate ? Color.accentFill : Color.bgInput)
                    .foregroundStyle(draftConfig.accumulate ? .onAccentFill : .textMuted)
                    .clipShape(.rect(cornerRadius: 4))
                    .overlay {
                        RoundedRectangle(cornerRadius: 4)
                            .stroke(draftConfig.accumulate ? Color.textPrimary.opacity(0.6) : .clear, lineWidth: 1.5)
                    }
                }
                .buttonStyle(.accessiblePlain)
                .accessibilityLabel("Accumulate mode")
                .accessibilityAddTraits(draftConfig.accumulate ? .isSelected : [])
                .accessibilityIdentifier("btn-accumulate")

                Button {
                    toggleFundMode(accumulate: false)
                } label: {
                    HStack(spacing: 4) {
                        if !draftConfig.accumulate {
                            Image(systemName: "checkmark")
                                .font(.caption2.weight(.bold))
                                .accessibilityHidden(true)
                        }
                        Text("Harvest")
                            .font(.caption.weight(!draftConfig.accumulate ? .semibold : .medium))
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 5)
                    .background(!draftConfig.accumulate ? Color.accentFill : Color.bgInput)
                    .foregroundStyle(!draftConfig.accumulate ? .onAccentFill : .textMuted)
                    .clipShape(.rect(cornerRadius: 4))
                    .overlay {
                        RoundedRectangle(cornerRadius: 4)
                            .stroke(!draftConfig.accumulate ? Color.textPrimary.opacity(0.6) : .clear, lineWidth: 1.5)
                    }
                }
                .buttonStyle(.accessiblePlain)
                .accessibilityLabel("Harvest mode")
                .accessibilityAddTraits(!draftConfig.accumulate ? .isSelected : [])
                .accessibilityIdentifier("btn-harvest")
            }

            Text(draftConfig.accumulate
                 ? "Sell min DCA amount when over target + min profit."
                 : "Close entire position to cash when over target + min profit.")
                .font(.caption2)
                .foregroundStyle(.textMuted)
                .fixedSize(horizontal: false, vertical: true)

            // Re-invest toggle
            HStack(spacing: 4) {
                Button {
                    draftConfig.reinvest.toggle()
                    commitDraft()
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: draftConfig.reinvest ? "checkmark.square.fill" : "square")
                            .font(.caption)
                            .foregroundStyle(draftConfig.reinvest ? .mint : .textMuted)
                            .accessibilityHidden(true)
                        Text("Re-invest proceeds")
                            .font(.caption2)
                            .foregroundStyle(.textSecondary)
                    }
                    .minAccessibleTarget(alignment: .leading)
                }
                .buttonStyle(.accessiblePlain(enforceMinTarget: false))
                .accessibilityLabel("Re-invest proceeds")
                .accessibilityValue(draftConfig.reinvest ? "On" : "Off")
                .accessibilityAddTraits(draftConfig.reinvest ? [.isSelected] : [])
                .accessibilityIdentifier("btn-reinvest")
            }

            Text(draftConfig.reinvest
                 ? "Re-invest harvested gains, dividends, and interest into future buys."
                 : "Cap buys at initial cash minus invested cost; keep gains, dividends, and interest aside.")
                .font(.caption2)
                .foregroundStyle(.textMuted)
                .fixedSize(horizontal: false, vertical: true)

            // Presets
            HStack(spacing: 6) {
                Text("Presets").font(.caption2).foregroundStyle(.textMuted)
                if selectedPreset == nil {
                    Text("Custom")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.textSecondary)
                        .tagBadge(background: Color.bgInput)
                        .accessibilityLabel("Custom configuration active")
                        .accessibilityIdentifier("preset-custom-badge")
                }
                Spacer()
            }

            if dynamicTypeSize.isAccessibilitySize {
                FlowLayout(spacing: 6, lineSpacing: 6, alignment: .leading) {
                    ForEach(BacktestPreset.allCases) { preset in
                        presetChipButton(preset, fillWidth: false)
                    }
                }
            } else {
                let columns = Array(repeating: GridItem(.flexible(), spacing: 4), count: 5)
                LazyVGrid(columns: columns, spacing: 4) {
                    ForEach(BacktestPreset.allCases) { preset in
                        presetChipButton(preset, fillWidth: true)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("fund-mode-section")
    }

    private func presetChipButton(_ preset: BacktestPreset, fillWidth: Bool) -> some View {
        let isSelected = selectedPreset == preset
        let isAccessibility = dynamicTypeSize.isAccessibilitySize
        let cornerRadius: CGFloat = fillWidth ? 4 : 6
        return Button {
            applyPreset(preset)
        } label: {
            HStack(spacing: 2) {
                if isSelected {
                    Image(systemName: "checkmark")
                        .font(.caption2.weight(.bold))
                        .accessibilityHidden(true)
                }
                Text(preset.rawValue)
                    .font(.caption2.weight(isSelected ? .bold : .medium))
                    .lineLimit(isAccessibility ? nil : 1)
                    .minimumScaleFactor(isAccessibility ? 1.0 : 0.75)
            }
            .frame(maxWidth: fillWidth ? .infinity : nil)
            .padding(.vertical, (isAccessibility || !fillWidth) ? 6 : 4)
            .padding(.horizontal, (isAccessibility || !fillWidth) ? 10 : 2)
            .background(isSelected ? Color.accentFill : Color.bgInput)
            .foregroundStyle(isSelected ? .onAccentFill : .textSecondary)
            .clipShape(.rect(cornerRadius: cornerRadius))
            .overlay {
                RoundedRectangle(cornerRadius: cornerRadius)
                    .stroke(isSelected ? Color.textPrimary.opacity(0.6) : .clear, lineWidth: 1.5)
            }
            .minAccessibleTarget()
        }
        .buttonStyle(.accessiblePlain(enforceMinTarget: false, focusRingCornerRadius: cornerRadius))
        .accessibilityLabel("Preset \(preset.rawValue)")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier("preset-\(preset.rawValue.lowercased())")
    }

    // MARK: - Styled Slider Helper

    @ViewBuilder
    private func styledSlider(_ label: String, value: Binding<Double>,
                              range: ClosedRange<Double>, step: Double,
                              tip: String? = nil,
                              format: @escaping (Double) -> String) -> some View {
        if dynamicTypeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    if let tip {
                        InfoTipLabel(label: label, tip: tip)
                            .font(.caption)
                            .fixedSize(horizontal: false, vertical: true)
                    } else {
                        Text(label)
                            .font(.caption).foregroundStyle(.textMuted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 8)
                    Text(format(value.wrappedValue))
                        .font(.caption.monospaced()).foregroundStyle(.textSecondary)
                        .accessibilityHidden(true)
                }
                CompactSlider(value: manualEditBinding(value), range: range, step: step, tint: .mint) {
                    commitDraft()
                }
                .accessibilityLabel(label)
                .accessibilityValue(format(value.wrappedValue))
                .accessibilityIdentifier("slider-\(label.lowercased().replacingOccurrences(of: " ", with: "-"))")
            }
        } else {
            HStack(spacing: 4) {
                if let tip {
                    InfoTipLabel(label: label, tip: tip)
                        .font(.caption)
                        .frame(minWidth: styledSliderLabelMinWidth, alignment: .leading)
                        .lineLimit(1)
                } else {
                    Text(label)
                        .font(.caption).foregroundStyle(.textMuted)
                        .frame(minWidth: styledSliderLabelMinWidth, alignment: .leading)
                        .lineLimit(1)
                }
                CompactSlider(value: manualEditBinding(value), range: range, step: step, tint: .mint) {
                    commitDraft()
                }
                .accessibilityLabel(label)
                .accessibilityValue(format(value.wrappedValue))
                .accessibilityIdentifier("slider-\(label.lowercased().replacingOccurrences(of: " ", with: "-"))")
                Text(format(value.wrappedValue))
                    .font(.caption.monospaced()).foregroundStyle(.textSecondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                    .frame(minWidth: styledSliderValueMinWidth, alignment: .trailing)
                    .accessibilityHidden(true)
            }
        }
    }
}

// MARK: - Compact Slider (no macOS tick marks)

private struct CompactSlider: View {
    @Binding var value: Double
    let range: ClosedRange<Double>
    let step: Double
    let tint: Color
    let onDragEnd: () -> Void
    @FocusState private var isFocused: Bool

    init(value: Binding<Double>, range: ClosedRange<Double>, step: Double, tint: Color, onDragEnd: @escaping () -> Void) {
        self._value = value
        self.range = range
        self.step = step
        self.tint = tint
        self.onDragEnd = onDragEnd
    }

    private func stepValue(by delta: Double) {
        let raw = value + delta
        let stepped = step > 0 ? (raw / step).rounded() * step : raw
        value = min(range.upperBound, max(range.lowerBound, stepped))
        onDragEnd()
    }

    var body: some View {
        GeometryReader { geo in
            let span = range.upperBound - range.lowerBound
            let frac = span > 0 ? (value - range.lowerBound) / span : 0
            let trackH: CGFloat = 4
            let thumbD: CGFloat = 14

            ZStack(alignment: .leading) {
                // Track background
                Capsule().fill(Color.sliderTrackBackground)
                    .frame(height: trackH)
                // Filled track
                Capsule().fill(tint)
                    .frame(width: max(0, geo.size.width * frac), height: trackH)
                // Thumb
                Circle().fill(.white)
                    .overlay {
                        Circle().strokeBorder(Color.controlBorder, lineWidth: 1)
                    }
                    .shadow(color: .black.opacity(0.2), radius: 1, y: 1)
                    .frame(width: thumbD, height: thumbD)
                    .offset(x: max(0, min(geo.size.width - thumbD, geo.size.width * frac - thumbD / 2)))
            }
            // Keep the compact visual track while reserving a standard control-sized
            // target for touch, pointer, and switch-control interaction.
            .frame(height: 44)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { drag in
                        let pct = max(0, min(1, drag.location.x / geo.size.width))
                        let raw = range.lowerBound + pct * span
                        let stepped = step > 0 ? (raw / step).rounded() * step : raw
                        let clamped = max(range.lowerBound, min(range.upperBound, stepped))
                        if value != clamped {
                            value = clamped
                        }
                    }
                    .onEnded { _ in onDragEnd() }
            )
        }
        .frame(height: 44)
        .contentShape(Rectangle())
        .overlay {
            RoundedRectangle(cornerRadius: 6)
                .stroke(Color.accentColor, lineWidth: 2)
                .padding(.vertical, 10)
                .opacity(isFocused ? 1 : 0)
                .allowsHitTesting(false)
        }
        .focusable()
        .focused($isFocused)
        .focusEffectDisabled()
        .onKeyPress(keys: [.leftArrow, .rightArrow, .upArrow, .downArrow]) { press in
            switch press.key {
            case .rightArrow, .upArrow:
                stepValue(by: step)
                return .handled
            case .leftArrow, .downArrow:
                stepValue(by: -step)
                return .handled
            default:
                return .ignored
            }
        }
        .accessibilityAdjustableAction { direction in
            stepValue(by: direction == .increment ? step : -step)
        }
    }
}
