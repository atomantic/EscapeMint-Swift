import SwiftUI

/// Shared titled help-popover content used by both `MetricCard` and `InfoTipLabel`
/// on iOS and macOS so help guidance renders consistently across platforms.
struct HelpPopoverContent: View {
    let title: String
    let message: String

    @ScaledMetric(relativeTo: .body) private var minWidth: CGFloat = 220
    @ScaledMetric(relativeTo: .body) private var idealWidth: CGFloat = 260
    @ScaledMetric(relativeTo: .body) private var maxWidth: CGFloat = 300
    @ScaledMetric(relativeTo: .body) private var minHeight: CGFloat = 80
    @ScaledMetric(relativeTo: .body) private var idealHeight: CGFloat = 180
    @ScaledMetric(relativeTo: .body) private var maxHeight: CGFloat = 360

    var body: some View {
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 6) {
                Text(title)
                    .font(.subheadline)
                    .fontWeight(.semibold)
                    .foregroundStyle(.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                Text(message)
                    .font(.callout)
                    .foregroundStyle(.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(14)
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(
            minWidth: minWidth,
            idealWidth: idealWidth,
            maxWidth: maxWidth,
            alignment: .leading
        )
        #if os(macOS)
        .frame(minHeight: minHeight, idealHeight: idealHeight, maxHeight: maxHeight)
        #else
        .frame(maxHeight: maxHeight)
        #endif
        #if os(iOS)
        .presentationCompactAdaptation(.popover)
        #endif
    }
}

/// A label with a tappable info icon that shows a titled help popover.
/// Uses `.minAccessibleTarget()` (44pt on iOS, 28pt on macOS) for the help button.
struct InfoTipLabel: View {
    let label: String
    let tip: String
    @State private var showTip = false

    var body: some View {
        HStack(spacing: 4) {
            Text(label)
                .foregroundStyle(.textSecondary)
            Button { showTip = true } label: {
                Image(systemName: "info.circle")
                    .font(.caption2)
                    .foregroundStyle(.textMuted)
                    .minAccessibleTarget()
            }
            .buttonStyle(.plain) // .minAccessibleTarget() applied
            .accessibilityLabel("More information about \(label)")
            .accessibilityHint("Shows help for \(label)")
            #if os(macOS)
            .help(tip)
            #endif
            .popover(isPresented: $showTip) {
                HelpPopoverContent(title: label, message: tip)
            }
        }
    }
}

// MARK: - DCA Help Text

enum DCAHelp {
    static let initialCash = "Starting cash available at the beginning of the backtest for DCA purchases and earning cash yield."
    static let targetApy = "The annual percentage yield you're targeting. The system compares current performance against this to determine buy/sell recommendations."
    static let interval = "How many days between each DCA action. 7 = weekly, 14 = biweekly, 30 = monthly."
    static let minDCA = "Amount to invest when the asset is performing at or above your target APY."
    static let midDCA = "Amount to invest when the asset is underperforming your target."
    static let maxDCA = "Amount to invest when the asset has dropped significantly (below the max threshold)."
    static let maxThreshold = "The loss percentage that triggers the max DCA amount. e.g. 25 means a loss worse than 25% uses the max amount."
    static let minProfit = "Minimum dollar profit required before the system recommends selling. Prevents selling for tiny gains."
    static let accumulate = "In accumulate mode, sell recommendations only cover the DCA amount — preserving your core position. When off (harvest mode), the system may recommend selling the full position."
    static let manageCash = "When on, this fund maintains its own cash pile for DCA purchases. When off, cash is tracked at the platform level in a separate cash fund."
    static let cashApy = "Annual percentage yield earned on idle cash balances (for example, 4.5 for 4.5% APY). Used to estimate compounded cash interest."
    static let dividendReinvest = "When on, dividends are reinvested into the fund. When off, they are paid out as cash."
    static let interestReinvest = "When on, cash interest is reinvested into the fund. When off, it is paid out as cash."
    static let expenseFromFund = "When on, expenses are paid from the fund's value. When off, they are paid from outside the fund."
    static let category = "Categories group your funds by investment strategy: Liquidity (cash access), Yield (stable income), Store of Value (inflation hedge), Volatility (market swings)."
    static let fallback = """
    For a daily-reset 3x fund in a long bear. When on, new buys go to the 1x ticker once the 3x fund is down past the threshold or the underlying is below its moving average, and return when the trend recovers.

    Shares you already hold are not sold, so a fund that falls toward a total loss can still be closed or reverse-split with you in it. A one-day 33% index drop would wipe a 3x fund out (treat that as a stress test — these indexes have not had a day that large).

    This never borrows — do not turn on margin.
    """
    static let fallbackTicker = "Where new buys go while the fallback is active. TQQQ uses QQQ, SOXL uses SOXX, SPXL uses SPY."
    static let fallbackDrawdown = "How far the 3x fund must fall before new buys leave it. 60 means down 60% from the peak of the current uptrend, or 60% below what you paid."
    static let fallbackMA = "Length of the underlying moving average, in days. 200 is the default. Bundled sample prices are weekly, so 200 days is read as a 40-week average."
}
