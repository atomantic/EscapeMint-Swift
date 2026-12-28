#if os(macOS)
import AppKit

/// macOS dock-tile badge showing the count of actionable funds. Lives in the app/service
/// layer and is driven by a `FundDataStore` recompute observer, so the data store no
/// longer touches `NSApp` / AppKit directly.
@MainActor
enum StoreDockBadge {
    /// Computes the Dock tile badge label for the given actionable count and lock state.
    /// Returns `nil` whenever biometric lock is enabled so portfolio alert counts are not
    /// exposed on the Dock icon.
    static func badgeLabel(actionableCount: Int, locked: Bool) -> String? {
        guard !locked, actionableCount > 0 else { return nil }
        return "\(actionableCount)"
    }

    @discardableResult
    static func update(
        actionableFunds: [ActionableFund],
        dismissedAlerts: DismissedAlertsStore = .shared,
        locked: Bool = false,
        applyBadge: ((String?) -> Void)? = nil
    ) -> String? {
        update(
            actionableCount: dismissedAlerts.unsnoozedCount(for: actionableFunds),
            locked: locked,
            applyBadge: applyBadge
        )
    }

    @discardableResult
    static func update(
        actionableCount: Int,
        locked: Bool = false,
        applyBadge: ((String?) -> Void)? = nil
    ) -> String? {
        let label = badgeLabel(actionableCount: actionableCount, locked: locked)
        if let applyBadge {
            applyBadge(label)
        } else if !RuntimeEnvironment.isRunningUnitTests {
            NSApp?.dockTile.badgeLabel = label
        }
        return label
    }
}
#endif
