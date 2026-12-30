import Foundation

/// Owns the post-recompute side effects that used to live inside `FundDataStore`:
/// background chart precompute (ChartCache) and the debounced services fan-out
/// (DCA notifications, Spotlight, widget snapshot). Keeping these here means the
/// Storage layer no longer imports Services or the presentation cache, and tests
/// that drive recompute directly never fire notification/Spotlight/widget effects.
@MainActor
final class StoreSideEffects {
    static let shared = StoreSideEffects()

    private var sideEffectTask: Task<Void, Never>?
    private let debounceDuration: Duration
    private let precomputeCharts: @MainActor ([FundData], [String: Int]) -> Void
    private let isLockedProvider: @MainActor () -> Bool
    private let reconcileNotifications: @MainActor (Bool) async -> Void
    private let reconcileSpotlight: @Sendable ([FundData], Bool) async -> Void
    private let updateWidgetSnapshot: (@MainActor (Bool) -> Void)?

    #if os(iOS)
    private static let defaultWidgetSnapshotUpdater: (@MainActor (Bool) -> Void)? = { isLocked in
        WidgetDataProvider.shared.updateSnapshot(externalAccessIsLocked: isLocked)
    }
    #else
    // Widget extension is iOS-only. On macOS, touching the iOS-style
    // (`group.*`) App Group container triggers the macOS 15 Sequoia
    // "would like to access data from other apps" TCC prompt for no
    // benefit, since nothing on macOS reads the snapshot.
    private static let defaultWidgetSnapshotUpdater: (@MainActor (Bool) -> Void)? = nil
    #endif

    init(
        debounceDuration: Duration = .seconds(2),
        precomputeCharts: @escaping @MainActor ([FundData], [String: Int]) -> Void = { funds, versions in
            ChartCache.shared.precomputeFundCharts(funds, versions: versions)
        },
        isLockedProvider: @escaping @MainActor () -> Bool = { AuthManager.shared.isEnabled },
        reconcileNotifications: @escaping @MainActor (Bool) async -> Void = { isLocked in
            await DCANotificationManager.shared.reconcile(locked: isLocked)
        },
        reconcileSpotlight: @escaping @Sendable ([FundData], Bool) async -> Void = { funds, isLocked in
            await SpotlightIndexer.shared.reconcileAsync(funds: funds, locked: isLocked)
        },
        updateWidgetSnapshot: (@MainActor (Bool) -> Void)? = StoreSideEffects.defaultWidgetSnapshotUpdater
    ) {
        self.debounceDuration = debounceDuration
        self.precomputeCharts = precomputeCharts
        self.isLockedProvider = isLockedProvider
        self.reconcileNotifications = reconcileNotifications
        self.reconcileSpotlight = reconcileSpotlight
        self.updateWidgetSnapshot = updateWidgetSnapshot
    }

    /// React to a recompute: kick off chart precompute immediately and (re)arm the
    /// 2s-debounced services fan-out, cancelling any in-flight debounce. Mirrors the
    /// behavior that previously lived at the tail of `FundDataStore.recomputeWith`.
    func onRecompute(_ context: FundDataStore.RecomputeContext) {
        let funds = context.funds

        // Pre-compute chart data in background so fund detail pages load instantly.
        precomputeCharts(funds, context.fundVersions)

        // Debounce expensive side effects (notifications, Spotlight, widget) so rapid
        // recomputes during progressive load don't trigger them repeatedly.
        sideEffectTask?.cancel()
        sideEffectTask = Task {
            try? await Task.sleep(for: debounceDuration)
            guard !Task.isCancelled else { return }
            // Read the lock from the in-process AuthManager (not the App Group flag) to
            // avoid the macOS App Group TCC prompt. Launch notification reconciliation,
            // Spotlight indexing, and iOS widget snapshots concurrently so a slow
            // notification IPC batch never blocks downstream side effects.
            let isLocked = isLockedProvider()
            async let notifications: Void = reconcileNotifications(isLocked)
            async let spotlight: Void = reconcileSpotlight(funds, isLocked)
            updateWidgetSnapshot?(isLocked)
            _ = await (notifications, spotlight)
        }
    }

    /// Awaits completion of any currently scheduled post-recompute side-effect task.
    func waitForPendingSideEffects() async {
        await sideEffectTask?.value
    }

    /// React to dismissed (snoozed) alert changes: update the macOS Dock badge and
    /// immediately refresh the shared widget snapshot on iOS (or on macOS when a
    /// test container URL is explicitly supplied, avoiding the App Group TCC prompt).
    func onDismissedAlertsChange(
        store: FundDataStore,
        dismissedAlerts: DismissedAlertsStore = .shared,
        isLocked: Bool? = nil,
        widgetProvider: WidgetDataProvider = .shared,
        containerURL: URL? = nil
    ) {
        guard store.isLoaded else { return }
        let locked = isLocked ?? AuthManager.shared.isEnabled
        #if os(macOS)
        StoreDockBadge.update(
            actionableFunds: store.actionableFunds,
            dismissedAlerts: dismissedAlerts,
            locked: locked
        )
        #endif
        #if os(iOS)
        widgetProvider.updateSnapshot(
            store: store,
            dismissedAlerts: dismissedAlerts,
            containerURL: containerURL,
            externalAccessIsLocked: locked
        )
        #else
        if let containerURL {
            widgetProvider.updateSnapshot(
                store: store,
                dismissedAlerts: dismissedAlerts,
                containerURL: containerURL,
                externalAccessIsLocked: locked
            )
        }
        #endif
    }
}

extension FundDataStore {
    /// Wire up the app's standard post-recompute side effects. Called once from
    /// `loadIfNeeded` (via `bootstrapRecomputeObserversIfNeeded`).
    func registerDefaultRecomputeObservers() {
        addRecomputeObserver { context in
            StoreSideEffects.shared.onRecompute(context)
        }
        addFundInvalidationObserver { fundId in
            ChartCache.shared.invalidateFundCache(fundId: fundId)
        }
        #if os(macOS)
        addRecomputeObserver { context in
            StoreDockBadge.update(
                actionableFunds: context.actionableFunds,
                locked: AuthManager.shared.isEnabled
            )
        }
        #endif
        DismissedAlertsStore.shared.onChange = { [weak self] _ in
            guard let self else { return }
            StoreSideEffects.shared.onDismissedAlertsChange(store: self)
        }
    }
}
