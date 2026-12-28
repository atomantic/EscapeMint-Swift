enum AppStorageKeys {
    static let introCompleted = "escapemint-intro-completed"
    static let showIntroOnLaunch = "escapemint-show-intro-on-launch"
    static let advancedTools = "escapemint-advanced-tools"
    static let biometricAuth = "escapemint-biometric-auth"
    /// Stored in the App Group defaults so widgets and App Intents can safely
    /// decide whether the shared portfolio snapshot may be read. This is
    /// deliberately separate from `biometricAuth`, which lives in Keychain and
    /// is not an extension-safe cross-process signal.
    static let externalPortfolioLocked = WidgetSnapshotTransport.externalPortfolioLockedKey
    static let dcaNotifications = "escapemint-dca-notifications"
    static let appearanceMode = "appearanceMode"
    static let sidebarCollapsed = "escapemint-sidebar-collapsed"
    static let dashboardCollapsed = "escapemint-dashboard-collapsed"
    static let dashboardSegment = "escapemint-dashboard-segment"
    static let showInstruments = "escapemint-show-instruments"
    static let dashboardShowCharts = "escapemint-dashboard-show-charts"
    static let dashboardPlatformFilter = "escapemint-dashboard-platform-filter"
    static let dashboardViewMode = "escapemint-dashboard-view-mode"
    static let dismissedAlerts = "escapemint-dismissed-alerts"
    static let advancedEntryMode = "escapemint-advanced-entry-mode"
    static let sampleDataBannerDismissed = "escapemint-sample-data-banner-dismissed"

    /// Per-fund toggle for showing the optional fields section in Add Entry.
    static func addEntryShowOptional(fundId: String) -> String {
        "addEntry_showOptional_\(fundId)"
    }
}
