import XCTest
@testable import EscapeMint

final class AccessibleTargetTests: XCTestCase {

    func testMinimumAccessibleTargetSizeMeetsPlatformGuidelines() {
        // WCAG 2.2 SC 2.5.8 Target Size (Minimum) requires at least 24pt on all platforms.
        XCTAssertGreaterThanOrEqual(Layout.minAccessibleTargetSize, 24)

        #if os(macOS)
        XCTAssertEqual(Layout.minAccessibleTargetSize, 28)
        #else
        XCTAssertEqual(Layout.minAccessibleTargetSize, 44)
        #endif
    }
}
