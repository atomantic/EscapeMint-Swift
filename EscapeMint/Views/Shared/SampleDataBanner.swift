import SwiftUI

/// Dismissible banner displayed when sample/test funds are active, offering a one-tap
/// button to remove test data via `FundDataStore.shared.deleteTestFunds()`.
struct SampleDataBanner: View {
    let sampleFundCount: Int
    @Binding var isDismissed: Bool
    var horizontalPadding: Bool = false
    var onRemoved: (@MainActor (Int) -> Void)? = nil
    var onError: (@MainActor (Error, @escaping @MainActor () -> Void) -> Void)? = nil
    @State private var activity = DataActivityTracker.shared
    @State private var isRemoving = false
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private var isRemovingSampleData: Bool {
        isRemoving || activity.activeOperation == .removeTestData
    }

    private var isBusy: Bool {
        isRemoving || activity.isBusy || activity.isCheckingBackup
    }

    var body: some View {
        if sampleFundCount > 0 && !isDismissed {
            let isAccessibility = dynamicTypeSize.isAccessibilitySize
            AdaptiveStack(
                horizontalAlignment: .leading,
                verticalAlignment: .center,
                horizontalSpacing: 12,
                verticalSpacing: 10
            ) {
                HStack(alignment: isAccessibility ? .top : .center, spacing: 12) {
                    Image(systemName: "flask.fill")
                        .font(.title3)
                        .foregroundStyle(.mint)
                        .accessibilityHidden(true)

                    VStack(alignment: .leading, spacing: 2) {
                        Text("Sample data active")
                            .font(.subheadline).fontWeight(.semibold)
                            .foregroundStyle(.textPrimary)
                            .fixedSize(horizontal: false, vertical: true)
                        Text("Exploring \(sampleFundCount) demo \(sampleFundCount == 1 ? "fund" : "funds"). Remove anytime without affecting real funds.")
                            .font(.caption)
                            .foregroundStyle(.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }

                if !isAccessibility {
                    Spacer(minLength: 8)
                }

                HStack(spacing: 8) {
                    Button(role: .destructive) {
                        removeSampleData()
                    } label: {
                        if isRemovingSampleData {
                            HStack(spacing: 6) {
                                ProgressView()
                                    .controlSize(.small)
                                Text("Removing…")
                                    .font(.caption).fontWeight(.semibold)
                            }
                        } else {
                            Text("Remove")
                                .font(.caption).fontWeight(.semibold)
                        }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .minAccessibleTarget()
                    .tint(.destructiveText)
                    .disabled(isBusy)
                    .accessibilityLabel(isRemovingSampleData ? "Removing sample data" : "Remove sample data")

                    if isAccessibility {
                        Spacer(minLength: 8)
                    }

                    Button {
                        isDismissed = true
                    } label: {
                        Image(systemName: "xmark")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.textSecondary)
                    }
                    .buttonStyle(.accessiblePlain)
                    .disabled(isRemovingSampleData)
                    .accessibilityLabel("Dismiss sample data banner")
                }
            }
            .padding(12)
            .cardStyle(borderColor: Color.mint.opacity(0.35))
            .padding(horizontalPadding ? .horizontal : [])
        }
    }

    private func removeSampleData() {
        guard !isBusy else { return }
        isRemoving = true
        Task {
            defer { isRemoving = false }
            await Self.performRemoval(
                activity: activity,
                onRemoved: onRemoved,
                onError: onError
            )
        }
    }

    /// Executes sample fund deletion through `DataActivityTracker` and forwards caught errors
    /// with a working retry callback instead of discarding failures.
    @MainActor
    static func performRemoval(
        activity: DataActivityTracker = .shared,
        deleteTestFunds: @escaping @Sendable () async throws -> Int = {
            try await FundDataStore.shared.deleteTestFunds()
        },
        onRemoved: (@MainActor (Int) -> Void)? = nil,
        onError: (@MainActor (Error, @escaping @MainActor () -> Void) -> Void)? = nil
    ) async {
        guard !activity.isCheckingBackup, activity.begin(.removeTestData) else { return }
        defer { activity.end() }
        do {
            let deleted = try await deleteTestFunds()
            onRemoved?(deleted)
        } catch {
            onError?(error) {
                Task { @MainActor in
                    await performRemoval(
                        activity: activity,
                        deleteTestFunds: deleteTestFunds,
                        onRemoved: onRemoved,
                        onError: onError
                    )
                }
            }
        }
    }

    /// Executes sample fund loading through `DataActivityTracker`, resets the banner
    /// dismissal flag on success, runs an optional pre-banner hook, and forwards the
    /// resulting success or retryable error `BannerMessage` to `onBanner`.
    @MainActor
    static func performLoad(
        activity: DataActivityTracker = .shared,
        loadTestData: @escaping @Sendable () async throws -> Int = {
            try await FundDataStore.shared.loadTestData()
        },
        sourceID: String? = nil,
        beforePresentSuccess: (@MainActor () -> Void)? = nil,
        onBanner: @escaping @MainActor (BannerMessage) -> Void
    ) async {
        guard !activity.isCheckingBackup, activity.begin(.loadTestData) else { return }
        defer { activity.end() }
        do {
            let count = try await loadTestData()
            UserDefaults.standard.set(false, forKey: AppStorageKeys.sampleDataBannerDismissed)
            beforePresentSuccess?()
            onBanner(BannerMessage(
                sourceID: sourceID,
                message: "Loaded \(count) sample \(count == 1 ? "fund" : "funds")",
                severity: .success
            ))
        } catch {
            let message = "Failed to load sample data. \(error.localizedDescription)"
            onBanner(BannerMessage(
                sourceID: sourceID,
                message: message,
                severity: .error,
                copyText: message,
                copyLabel: "Copy Error",
                retryLabel: "Retry",
                onRetry: {
                    Task { @MainActor in
                        await performLoad(
                            activity: activity,
                            loadTestData: loadTestData,
                            sourceID: sourceID,
                            beforePresentSuccess: beforePresentSuccess,
                            onBanner: onBanner
                        )
                    }
                }
            ))
        }
    }
}

extension SampleDataBanner {
    nonisolated static let loadConfirmationTitle = "Load Test Data"
    nonisolated static let loadConfirmationActionTitle = "Load Test Data"

    nonisolated static func hasExistingTestFunds(
        refresherTestFundCount: Int = 0,
        funds: [FundData],
        pendingFunds: [FundData]
    ) -> Bool {
        refresherTestFundCount > 0
            || funds.contains { isTestPlatform($0.platform) }
            || pendingFunds.contains { isTestPlatform($0.platform) }
    }

    nonisolated static func loadConfirmationMessage(hasExistingTestFunds: Bool) -> String {
        let base = """
        This will create 5 demo funds simulating DCA investing over 5 years:

        \u{2022} coinbasetest-btc (Bitcoin)
        \u{2022} robinhoodtest-tqqq (3x Nasdaq ETF)
        \u{2022} robinhoodtest-spxl (3x S&P 500 ETF)
        \u{2022} Plus cash funds for each platform
        """
        if hasExistingTestFunds {
            return "\(base)\n\nExisting test funds will be replaced."
        }
        return base
    }

    /// Convenience initializer that maps sample-data removal outcomes to standard
    /// success and retryable error `BannerMessage` values.
    init(
        sampleFundCount: Int,
        isDismissed: Binding<Bool>,
        horizontalPadding: Bool = false,
        onBanner: @escaping @MainActor (BannerMessage) -> Void
    ) {
        self.init(
            sampleFundCount: sampleFundCount,
            isDismissed: isDismissed,
            horizontalPadding: horizontalPadding,
            onRemoved: { deleted in
                onBanner(BannerMessage(
                    message: "Removed \(deleted) sample \(deleted == 1 ? "fund" : "funds")",
                    severity: .success
                ))
            },
            onError: { error, retry in
                let message = "Failed to remove sample data. \(error.localizedDescription)"
                onBanner(BannerMessage(
                    message: message,
                    severity: .error,
                    copyText: message,
                    copyLabel: "Copy Error",
                    retryLabel: "Retry",
                    onRetry: retry
                ))
            }
        )
    }
}

#if DEBUG
#Preview("Sample Data Banner") {
    SampleDataBanner(sampleFundCount: 5, isDismissed: .constant(false))
        .padding()
        .background(Color.bg)
}
#endif
