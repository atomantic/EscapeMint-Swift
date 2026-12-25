import XCTest
@testable import EscapeMint

extension XCTestCase {
    /// A `FundStore` rooted in a unique temp directory that is removed when the test
    /// finishes. Tests must use this instead of `FundStore.shared`, which resolves to
    /// the developer's real (possibly iCloud-synced) portfolio.
    func makeIsolatedFundStore() -> FundStore {
        let dir = FileManager.default.temporaryDirectory
            .appending(path: "escapemint-test-\(UUID().uuidString)", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return FundStore(fundsDirectory: dir)
    }

    /// A throwaway `UserDefaults` suite so a test never changes the user's real settings.
    func makeScratchDefaults() -> UserDefaults {
        let name = "EscapeMintTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        addTeardownBlock { UserDefaults().removePersistentDomain(forName: name) }
        return defaults
    }
}
