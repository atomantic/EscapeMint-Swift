import SwiftUI
import XCTest
@testable import EscapeMint

final class AccessibleTargetTests: XCTestCase {

    /// Full-row cards, table rows, and pre-existing full-surface controls whose
    /// hit areas already exceed minimum target guidelines and intentionally use
    /// `.buttonStyle(.plain)` without `.minAccessibleTarget()`.
    /// Any new `.buttonStyle(.plain)` call outside this exact count fails the test.
    private static let allowedUnguardedPlainButtonCounts: [String: Int] = [
        "EscapeMint/Views/AuditTrail/AuditTrailView.swift": 2,    // Full-row audit table row & iOS card
        "EscapeMint/Views/Dashboard/DashboardView.swift": 4,      // FundCardView cards (x3) & fundTable row
        "EscapeMint/Views/IntroGuide/WelcomeFlowView.swift": 1,   // Full-surface Strategy Guide card
        "EscapeMint/Views/Platform/PlatformDetailView.swift": 2,  // Full-row fund table row & iOS fund card
        "EscapeMint/Views/Platforms/PlatformsView.swift": 2,      // Platform card buttons (macOS & iOS)
        "EscapeMint/Views/Shared/MetricCard.swift": 1,            // Full MetricCard card surface
        "EscapeMint/Views/Shared/PortfolioEmptyStateView.swift": 2, // Full EmptyStateActionCard & Strategy Guide link
    ]

    func testMinimumAccessibleTargetSizeMeetsPlatformGuidelines() {
        // WCAG 2.2 SC 2.5.8 Target Size (Minimum) requires at least 24pt on all platforms.
        XCTAssertGreaterThanOrEqual(Layout.minAccessibleTargetSize, 24)

        #if os(macOS)
        XCTAssertEqual(Layout.minAccessibleTargetSize, 28)
        #else
        XCTAssertEqual(Layout.minAccessibleTargetSize, 44)
        #endif
    }

    func testAccessiblePlainButtonStyleFeedbackForEnabledPressedAndDisabledStates() {
        let rest = AccessiblePlainButtonStyle.labelOpacity(isEnabled: true, isPressed: false)
        let pressed = AccessiblePlainButtonStyle.labelOpacity(isEnabled: true, isPressed: true)
        let disabled = AccessiblePlainButtonStyle.labelOpacity(isEnabled: false, isPressed: false)
        let disabledPressed = AccessiblePlainButtonStyle.labelOpacity(isEnabled: false, isPressed: true)

        XCTAssertEqual(rest, 1.0, accuracy: 0.0001)
        XCTAssertGreaterThan(pressed, 0)
        XCTAssertLessThan(pressed, rest)
        XCTAssertGreaterThan(disabled, 0)
        XCTAssertLessThan(disabled, pressed)
        XCTAssertEqual(disabledPressed, disabled, accuracy: 0.0001)
    }

    @MainActor
    func testAccessiblePlainButtonStyleAlignmentAndBodyViewStates() async {
        let defaultStyle = AccessiblePlainButtonStyle()
        let leadingStyle = AccessiblePlainButtonStyle.accessiblePlain(alignment: .leading)
        XCTAssertEqual(defaultStyle.alignment, .center)
        XCTAssertEqual(AccessiblePlainButtonStyle.accessiblePlain.alignment, .center)
        XCTAssertEqual(leadingStyle.alignment, .leading)

        let restBody = AccessiblePlainButtonStyle.BodyView(
            label: Text("Retry"),
            isPressed: false,
            alignment: defaultStyle.alignment
        )
        let pressedBody = AccessiblePlainButtonStyle.BodyView(
            label: Text("Retry"),
            isPressed: true,
            alignment: leadingStyle.alignment
        )
        XCTAssertFalse(restBody.isPressed)
        XCTAssertEqual(restBody.alignment, .center)
        XCTAssertTrue(restBody.enforceMinTarget)
        XCTAssertEqual(restBody.focusRingCornerRadius, 6)
        XCTAssertTrue(pressedBody.isPressed)
        XCTAssertEqual(pressedBody.alignment, .leading)
    }

    @MainActor
    func testAccessiblePlainButtonStyleFocusRingConfigurationAndOpacity() {
        XCTAssertEqual(AccessiblePlainButtonStyle.focusRingLineWidth, 2)
        XCTAssertEqual(AccessiblePlainButtonStyle.focusRingOpacity(isFocused: true, isEnabled: true), 1.0, accuracy: 0.0001)
        XCTAssertEqual(AccessiblePlainButtonStyle.focusRingOpacity(isFocused: false, isEnabled: true), 0.0, accuracy: 0.0001)
        XCTAssertEqual(AccessiblePlainButtonStyle.focusRingOpacity(isFocused: true, isEnabled: false), 0.0, accuracy: 0.0001)
        XCTAssertEqual(AccessiblePlainButtonStyle.focusRingOpacity(isFocused: false, isEnabled: false), 0.0, accuracy: 0.0001)

        let cardStyle = AccessiblePlainButtonStyle.accessiblePlain(
            alignment: .leading,
            enforceMinTarget: false,
            focusRingCornerRadius: 12
        )
        XCTAssertEqual(cardStyle.alignment, .leading)
        XCTAssertFalse(cardStyle.enforceMinTarget)
        XCTAssertEqual(cardStyle.focusRingCornerRadius, 12)

        let cardBody = AccessiblePlainButtonStyle.BodyView(
            label: Text("Card"),
            isPressed: false,
            alignment: cardStyle.alignment,
            enforceMinTarget: cardStyle.enforceMinTarget,
            focusRingCornerRadius: cardStyle.focusRingCornerRadius
        )
        XCTAssertFalse(cardBody.enforceMinTarget)
        XCTAssertEqual(cardBody.focusRingCornerRadius, 12)
    }

    func testNoRawPlainButtonStyleRemainsInAppViews() throws {
        let repoRoot = URL(filePath: #filePath, directoryHint: .notDirectory)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let rootPath = repoRoot.standardizedFileURL.path(percentEncoded: false)
        let normalizedRoot = rootPath.hasSuffix("/") ? rootPath : rootPath + "/"
        let auditDirs = ["EscapeMint/App", "EscapeMint/Views", "EscapeMint/Theme"]

        var violations: [String] = []

        for dir in auditDirs {
            let dirURL = repoRoot.appending(path: dir, directoryHint: .isDirectory)
            guard let enumerator = FileManager.default.enumerator(
                at: dirURL,
                includingPropertiesForKeys: nil
            ) else {
                XCTFail("Could not enumerate \(dirURL.path(percentEncoded: false))")
                return
            }

            while let fileURL = enumerator.nextObject() as? URL {
                guard fileURL.pathExtension == "swift" else { continue }
                let filePath = fileURL.standardizedFileURL.path(percentEncoded: false)
                let relativePath = filePath.hasPrefix(normalizedRoot)
                    ? String(filePath.dropFirst(normalizedRoot.count))
                    : filePath
                let source = try String(contentsOf: fileURL, encoding: .utf8)
                for (index, line) in source.components(separatedBy: .newlines).enumerated() {
                    let code = Self.stripLineComment(line)
                    if code.contains(".buttonStyle(.plain)") {
                        violations.append("\(relativePath):\(index + 1)")
                    }
                }
            }
        }

        XCTAssertTrue(
            violations.isEmpty,
            "Use .buttonStyle(.accessiblePlain(...)) instead of .buttonStyle(.plain) so all plain buttons render keyboard focus rings:\n" +
                violations.joined(separator: "\n")
        )
    }

    func testPlainButtonsUseAccessibleTargets() throws {
        let repoRoot = URL(filePath: #filePath, directoryHint: .notDirectory)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let rootPath = repoRoot.standardizedFileURL.path(percentEncoded: false)
        let normalizedRoot = rootPath.hasSuffix("/") ? rootPath : rootPath + "/"
        let auditDirs = ["EscapeMint/App", "EscapeMint/Views", "EscapeMint/Theme"]

        var violations: [String] = []
        var auditedFileCount = 0

        for dir in auditDirs {
            let dirURL = repoRoot.appending(path: dir, directoryHint: .isDirectory)
            guard let enumerator = FileManager.default.enumerator(
                at: dirURL,
                includingPropertiesForKeys: nil
            ) else {
                XCTFail("Could not enumerate \(dirURL.path(percentEncoded: false))")
                return
            }

            while let fileURL = enumerator.nextObject() as? URL {
                guard fileURL.pathExtension == "swift" else { continue }
                auditedFileCount += 1

                let filePath = fileURL.standardizedFileURL.path(percentEncoded: false)
                let relativePath = filePath.hasPrefix(normalizedRoot)
                    ? String(filePath.dropFirst(normalizedRoot.count))
                    : filePath
                let source = try String(contentsOf: fileURL, encoding: .utf8)
                let unguardedLines = Self.unguardedPlainButtonLines(in: source)
                let allowedCount = Self.allowedUnguardedPlainButtonCounts[relativePath] ?? 0

                if unguardedLines.count > allowedCount {
                    let lineList = unguardedLines.map(String.init).joined(separator: ", ")
                    violations.append(
                        "\(relativePath): found \(unguardedLines.count) unguarded .buttonStyle(.plain) " +
                        "(allowed \(allowedCount)) at lines [\(lineList)]. " +
                        "Use .buttonStyle(.accessiblePlain) or .minAccessibleTarget()."
                    )
                }
            }
        }

        XCTAssertGreaterThan(auditedFileCount, 0, "Expected to audit SwiftUI view files")
        XCTAssertTrue(
            violations.isEmpty,
            "Unguarded .buttonStyle(.plain) controls found:\n" + violations.joined(separator: "\n")
        )
    }

    func testPlainButtonAuditFlagsUnguardedPlainButton() {
        let snippet = """
        Button { first() } label: {
            Image(systemName: "gear")
                .minAccessibleTarget()
        }
        .buttonStyle(.plain)

        Button { second() } label: {
            Image(systemName: "xmark")
        }
        .buttonStyle(.plain)
        """

        XCTAssertEqual(Self.unguardedPlainButtonLines(in: snippet), [10])
    }

    func testPlainButtonAuditAcceptsAccessiblePlainAndMinTarget() {
        let snippet = """
        Button { first() } label: {
            Image(systemName: "slider.horizontal.3")
        }
        .buttonStyle(.accessiblePlain)

        Button { second() } label: {
            Text("Retry")
        }
        .buttonStyle(.accessiblePlain(alignment: .leading))

        Button { third() } label: {
            Image(systemName: "arrow.clockwise")
                .minAccessibleTarget()
        }
        .buttonStyle(.plain)

        Button { fourth() } label: {
            Text("Recalculate")
                .actionBadge(background: .secondary, interactive: true)
        }
        .buttonStyle(.plain)
        """

        XCTAssertTrue(Self.unguardedPlainButtonLines(in: snippet).isEmpty)
    }

    /// Returns 1-based line numbers of `.buttonStyle(.plain)` occurrences whose
    /// preceding button block does not apply `.minAccessibleTarget(`,
    /// `.actionBadge(..., interactive: true)`, or an explicit 44x44 frame.
    static func unguardedPlainButtonLines(in source: String) -> [Int] {
        let lines = source.components(separatedBy: .newlines)
        var unguarded: [Int] = []

        for (index, line) in lines.enumerated() {
            let code = stripLineComment(line)
            guard code.contains(".buttonStyle(.plain)") else { continue }

            var isGuarded = false
            var cursor = index - 1
            let lowerBound = max(0, index - 30)
            while cursor >= lowerBound {
                let candidate = stripLineComment(lines[cursor])
                // Stop at the previous button's style modifier so an earlier guarded
                // button cannot mask a subsequent unguarded button.
                if candidate.contains(".buttonStyle(") {
                    break
                }
                if candidate.contains(".minAccessibleTarget(")
                    || candidate.contains("interactive: true")
                    || candidate.contains(".frame(width: 44, height: 44)") {
                    isGuarded = true
                    break
                }
                cursor -= 1
            }

            if !isGuarded {
                unguarded.append(index + 1)
            }
        }

        return unguarded
    }

    private static func stripLineComment(_ line: String) -> String {
        guard let range = line.range(of: "//") else { return line }
        return String(line[..<range.lowerBound])
    }
}
