import Combine
import Foundation

extension Notification.Name {
    static let selectFund = Notification.Name("selectFund")
    static let selectDashboard = Notification.Name("selectDashboard")
    static let selectBacktest = Notification.Name("selectBacktest")
    static let selectPlatforms = Notification.Name("selectPlatforms")
    static let selectPlatform = Notification.Name("selectPlatform")
    static let showAddEntry = Notification.Name("showAddEntry")
    static let fundCreated = Notification.Name("fundCreated")
}

enum NotificationUserInfoKey {
    static let fundId = "fundId"
}

/// Focuses or reopens the main macOS portfolio window, skipping AppKit window calls under unit tests.
@MainActor
func defaultShowMainWindow() {
    #if os(macOS)
    guard !RuntimeEnvironment.isRunningUnitTests else { return }
    AppDelegate.showOrCreateMainWindow()
    #endif
}

// MARK: - Links From Outside the App

/// A fund opened from a reminder, Spotlight, or deep link. The main view isn't on screen while the
/// app is loading or locked and would miss the notification, so it also checks here when it appears.
@MainActor
enum PendingFundLink {
    private static var fundId: String?

    static func open(
        id: String,
        showMainWindow: @MainActor () -> Void = defaultShowMainWindow,
        postSelectFund: @MainActor (String) -> Void = { NotificationCenter.default.postSelectFund(id: $0) }
    ) {
        fundId = id
        showMainWindow()
        postSelectFund(id)
    }

    /// The waiting fund, if any. Clears it, so a link opens once.
    static func take() -> String? {
        defer { fundId = nil }
        return fundId
    }
}

// MARK: - Typed Post Helpers

/// Typed wrappers around the navigation notifications so call sites don't pass a
/// loosely-typed `object:` (and observers don't have to `object as? String`).
/// The payload remains the notification `object` for source compatibility with
/// existing observers; the helpers just make intent explicit at the post site.
extension NotificationCenter {
    /// Post `.selectFund` carrying the fund id.
    func postSelectFund(id: String) {
        post(name: .selectFund, object: id)
    }

    /// Post `.selectPlatform` carrying the platform name.
    func postSelectPlatform(name: String) {
        post(name: .selectPlatform, object: name)
    }

    /// Post `.showAddEntry` carrying the fund id.
    func postShowAddEntry(id: String) {
        post(name: .showAddEntry, object: id)
    }

    /// Post `.fundCreated` carrying the newly created fund id so the root banner
    /// coordinator can display a confirmation notice without clobbering active errors.
    func postFundCreated(id: String) {
        post(name: .fundCreated, object: id)
    }

    /// Post `.selectDashboard` (no payload).
    func postSelectDashboard() {
        post(name: .selectDashboard, object: nil)
    }

    /// Post `.selectBacktest` (no payload).
    func postSelectBacktest() {
        post(name: .selectBacktest, object: nil)
    }

    /// Post `.selectPlatforms` (no payload).
    func postSelectPlatforms() {
        post(name: .selectPlatforms, object: nil)
    }
}

// MARK: - Typed Observe Helpers

/// Typed publishers that extract the notification payload so observers receive
/// the value they care about (e.g. a fund id `String`) instead of a `Notification`
/// they have to `object as? String`. The string-payload publishers drop posts
/// whose `object` isn't a `String`, eliminating a class of silent navigation
/// drops from mismatched casts.
extension NotificationCenter {
    /// Publisher emitting the fund id for each `.selectFund` post.
    func selectFundPublisher() -> AnyPublisher<String, Never> {
        publisher(for: .selectFund)
            .compactMap { $0.object as? String }
            .eraseToAnyPublisher()
    }

    /// Publisher emitting the platform name for each `.selectPlatform` post.
    func selectPlatformPublisher() -> AnyPublisher<String, Never> {
        publisher(for: .selectPlatform)
            .compactMap { $0.object as? String }
            .eraseToAnyPublisher()
    }

    /// Publisher emitting the fund id for each `.showAddEntry` post.
    func showAddEntryPublisher() -> AnyPublisher<String, Never> {
        publisher(for: .showAddEntry)
            .compactMap { $0.object as? String }
            .eraseToAnyPublisher()
    }

    /// Publisher emitting the fund id for each `.fundCreated` post.
    func fundCreatedPublisher() -> AnyPublisher<String, Never> {
        publisher(for: .fundCreated)
            .compactMap { $0.object as? String }
            .eraseToAnyPublisher()
    }
}

/// Announces fund creation to the root banner host and navigates to the new fund detail view.
@MainActor
func notifyFundCreated(id fundId: String, center: NotificationCenter = .default) {
    center.postFundCreated(id: fundId)
    center.postSelectFund(id: fundId)
}
