import SwiftUI

struct IntroGuideView: View {
    @Binding var isPresented: Bool
    @State private var currentStep = 1
    @AccessibilityFocusState private var isStepTitleFocused: Bool
    @AppStorage(AppStorageKeys.introCompleted) private var introCompleted = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var modePreloader: ModeComparisonPreloader { .shared }

    private let totalSteps = introSteps.count

    private var stepData: IntroStepData {
        introSteps[currentStep - 1]
    }

    var body: some View {
        VStack(spacing: 0) {
            // Header
            header

            // Progress dots
            progressIndicator

            Divider().overlay(Color.textMuted.opacity(0.2))

            // Scrollable content
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if stepData.showDisclaimer {
                        disclaimerBanner
                    }

                    Text(stepData.title)
                        .font(.title2).fontWeight(.bold).foregroundStyle(.textPrimary)
                        .sectionHeading()
                        .accessibilityFocused($isStepTitleFocused)

                    VStack(alignment: .leading, spacing: 12) {
                        ForEach(Array(stepData.content.enumerated()), id: \.offset) { _, item in
                            contentItem(item)
                        }
                    }

                    chartView
                }
                .padding(20)
                .id(currentStep) // force re-render on step change for animations
            }

            Divider().overlay(Color.textMuted.opacity(0.2))

            // Footer navigation
            footer
        }
        .background(Color.bg)
        #if os(macOS)
        .frame(minWidth: 700, idealWidth: 900, minHeight: 500, idealHeight: 700)
        #endif
        .task {
            ModeComparisonPreloader.shared.preload()
            PathRiskChartPreloader.shared.preload()
        }
        .onChange(of: currentStep) { _, _ in
            Task { @MainActor in
                isStepTitleFocused = true
            }
        }
    }

    // MARK: - Header

    @ViewBuilder
    private var header: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Image(systemName: "leaf.fill").foregroundStyle(.mint)
                    Text("EscapeMint").font(.headline).fontWeight(.bold).foregroundStyle(.textPrimary)
                }
                Text("Strategy Guide")
                    .font(.caption).foregroundStyle(.textMuted)
            }
            Spacer()
            Text("Step \(currentStep) of \(totalSteps)")
                .font(.caption).foregroundStyle(.textSecondary)
        }
        .padding(.horizontal, 20).padding(.vertical, 12)
        .background(Color.bgCard.opacity(0.5))
    }

    // MARK: - Progress Indicator

    @ViewBuilder
    private var progressIndicator: some View {
        ViewThatFits(in: .horizontal) {
            progressButtons
                .fixedSize(horizontal: true, vertical: false)

            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    progressButtons
                        .padding(.horizontal, 8)
                }
                .onAppear { proxy.scrollTo(currentStep, anchor: .center) }
                .onChange(of: currentStep) { _, step in
                    if reduceMotion {
                        proxy.scrollTo(step, anchor: .center)
                    } else {
                        withAnimation(.easeInOut(duration: 0.3)) {
                            proxy.scrollTo(step, anchor: .center)
                        }
                    }
                }
            }
            .frame(height: 44)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 10)
        .background(Color.bgCard.opacity(0.3))
    }

    @ViewBuilder
    private var progressButtons: some View {
        HStack(spacing: 4) {
            ForEach(1...totalSteps, id: \.self) { step in
                let state = IntroStepState.state(for: step, currentStep: currentStep)
                Button {
                    if reduceMotion {
                        currentStep = step
                    } else {
                        withAnimation(.easeInOut(duration: 0.3)) {
                            currentStep = step
                        }
                    }
                } label: {
                    Group {
                        switch state {
                        case .current:
                            Capsule()
                                .fill(Color.mint)
                                .overlay { Capsule().stroke(Color.textPrimary.opacity(0.45), lineWidth: 1) }
                                .frame(width: 20, height: 8)
                        case .completed:
                            Image(systemName: "checkmark.circle.fill")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(.mint)
                        case .upcoming:
                            Circle()
                                .stroke(Color.textMuted, lineWidth: 1.5)
                                .frame(width: 8, height: 8)
                        }
                    }
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Step \(step) of \(totalSteps)")
                .accessibilityValue(state.accessibilityValue)
                .accessibilityAddTraits(state == .current ? .isSelected : [])
                .id(step)
                #if os(macOS)
                .focusable()
                #endif
            }
        }
    }

    // MARK: - Content Rendering

    @ViewBuilder
    private func contentItem(_ item: IntroContentItem) -> some View {
        switch item {
        case .text(let str):
            Text(str)
                .font(.body).foregroundStyle(.textSecondary)
                .fixedSize(horizontal: false, vertical: true)

        case .quote(let str):
            HStack(spacing: 0) {
                Rectangle()
                    .fill(Color.blue)
                    .frame(width: 3)
                Text(str)
                    .font(.callout).italic().foregroundStyle(.textMuted)
                    .padding(.leading, 12)
                    .fixedSize(horizontal: false, vertical: true)
            }

        case .bullet(let str):
            HStack(alignment: .top, spacing: 8) {
                Text("\u{2022}")
                    .font(.body).foregroundStyle(.mint)
                Text(str)
                    .font(.body).foregroundStyle(.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.leading, 16)

        case .crossBullet(let str):
            HStack(alignment: .top, spacing: 8) {
                Text("\u{2717}")
                    .font(.body).foregroundStyle(.destructiveText)
                Text(str)
                    .font(.body).foregroundStyle(.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.leading, 16)

        case .boldLabel(let label, let color, let text):
            (Text(label)
                .font(.body).fontWeight(.bold)
                .foregroundStyle(labelColor(color))
            + Text(" " + text)
                .font(.body).foregroundStyle(.textSecondary))
            .fixedSize(horizontal: false, vertical: true)

        case .warning(let str):
            HStack(alignment: .top, spacing: 8) {
                Text("!")
                    .font(.callout).fontWeight(.bold).foregroundStyle(.warningText)
                    .frame(width: 20, height: 20)
                    .background(Color.warningText.opacity(0.15))
                    .clipShape(.rect(cornerRadius: 4))
                Text(str)
                    .font(.callout).foregroundStyle(.warningText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(12)
            .background(Color.warningText.opacity(0.1))
            .overlay { RoundedRectangle(cornerRadius: 8).stroke(Color.warningText.opacity(0.35), lineWidth: 1) }
            .clipShape(.rect(cornerRadius: 8))

        case .link(let text, let label):
            HStack(spacing: 4) {
                Text(text).font(.body).foregroundStyle(.textSecondary)
                Text(label).font(.body).foregroundStyle(.infoText)
            }
        }
    }

    private func labelColor(_ c: IntroLabelColor) -> Color {
        switch c {
        case .green: return .mint
        case .blue: return .infoText
        case .amber: return .warningText
        }
    }

    // MARK: - Chart View

    @ViewBuilder
    private var chartView: some View {
        switch stepData.chartType {
        case .growth:
            MarketGrowthChart()
        case .volatility:
            VolatilityComparisonChart()
        case .traditionalDca:
            TraditionalDCAChart()
        case .buySell:
            BuySellZonesChart()
        case .leverage:
            LeverageComparisonChart()
        case .pathRisk:
            PathRiskChart()
        case .modes:
            ModeComparisonChart(preloader: modePreloader)
        case .none:
            EmptyView()
        }
    }

    // MARK: - Disclaimer Banner

    @ViewBuilder
    private var disclaimerBanner: some View {
        HStack(alignment: .top, spacing: 10) {
            Text("!")
                .font(.title3).fontWeight(.bold).foregroundStyle(.warningText)
            VStack(alignment: .leading, spacing: 4) {
                Text("Financial Disclaimer")
                    .font(.callout).fontWeight(.semibold).foregroundStyle(.warningText)
                Text("EscapeMint provides tools for tracking and simulating investment strategies. It does not provide financial advice. All investment decisions — including fund selection, strategy configuration, and verification of results — are your responsibility.")
                    .font(.caption).foregroundStyle(.textSecondary)
                Text("By using this app, you accept full responsibility for your investment decisions. The developers and distributors of EscapeMint accept no liability for any financial losses.")
                    .font(.caption).fontWeight(.medium).foregroundStyle(.warningText)
            }
        }
        .padding(12)
        .background(Color.warningText.opacity(0.1))
        .overlay { RoundedRectangle(cornerRadius: 8).stroke(Color.warningText.opacity(0.35), lineWidth: 1) }
        .clipShape(.rect(cornerRadius: 8))
    }

    // MARK: - Footer Navigation

    @ViewBuilder
    private var footer: some View {
        VStack(spacing: 0) {
            HStack {
                // Previous
                if currentStep > 1 {
                    Button {
                        if reduceMotion {
                            currentStep -= 1
                        } else {
                            withAnimation(.easeInOut(duration: 0.3)) {
                                currentStep -= 1
                            }
                        }
                    } label: {
                        Text("\u{2190} Previous")
                            .font(.callout).foregroundStyle(.textSecondary)
                            .minAccessibleTarget()
                    }
                    .buttonStyle(.plain)
                }

                Spacer()

                // Skip
                Button {
                    introCompleted = true
                    isPresented = false
                } label: {
                    Text("Close")
                        .font(.callout).foregroundStyle(.textMuted)
                        .minAccessibleTarget()
                }
                .buttonStyle(.plain)
                .padding(.trailing, 12)

                // Next / Launch
                if currentStep < totalSteps {
                    Button {
                        if reduceMotion {
                            currentStep += 1
                        } else {
                            withAnimation(.easeInOut(duration: 0.3)) {
                                currentStep += 1
                            }
                        }
                    } label: {
                        Text("Next \u{2192}")
                            .font(.callout).fontWeight(.medium)
                    }
                    .prominentMintButton()
                } else {
                    Button {
                        introCompleted = true
                        isPresented = false
                        NotificationCenter.default.postSelectBacktest()
                    } label: {
                        Text("Open Backtest")
                            .font(.callout).fontWeight(.medium)
                    }
                    .buttonStyle(.bordered)
                    .tint(.mint)
                    .padding(.trailing, 4)

                    Button {
                        introCompleted = true
                        isPresented = false
                        NotificationCenter.default.postSelectDashboard()
                    } label: {
                        Text("Go to Dashboard \u{2192}")
                            .font(.callout).fontWeight(.medium)
                    }
                    .prominentMintButton()
                }
            }
            .padding(.horizontal, 20).padding(.vertical, 10)

            // Footer disclaimer
            Text("Not financial advice. Use at your own risk.")
                .font(.caption2).foregroundStyle(.textMuted)
                .padding(.bottom, 8)
        }
        .background(Color.bgCard.opacity(0.5))
    }
}

#if DEBUG
#Preview("IntroGuide") {
    IntroGuideView(isPresented: .constant(true))
}

#Preview("IntroGuide — Dark") {
    IntroGuideView(isPresented: .constant(true))
        .preferredColorScheme(.dark)
}
#endif
