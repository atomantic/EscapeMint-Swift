#if os(macOS)
import AppKit
import Observation
#endif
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
        XCTAssertFalse(cardStyle.isExternallyFocused)
        XCTAssertFalse(cardBody.isExternallyFocused)

        let outerFocused = AccessiblePlainButtonStyle.accessiblePlain(isExternallyFocused: true)
        XCTAssertTrue(outerFocused.isExternallyFocused)
    }

    #if os(macOS)
    @MainActor
    func testAccessiblePlainButtonStyleExternalFocusRendersRingOnlyWhileEnabled() throws {
        // Render the actual production style body, not an approximation of
        // its focus expression. Only the external focus flag changes between
        // each pair; enabled cards must draw something and disabled cards
        // must remain pixel-identical.
        func pixels(focused: Bool, disabled: Bool) throws -> Data {
            let view = AccessiblePlainButtonStyle.BodyView(
                label: Text("Card").foregroundStyle(Color.white).frame(width: 120, height: 60),
                isPressed: false,
                alignment: .center,
                enforceMinTarget: false,
                focusRingCornerRadius: 12,
                isExternallyFocused: focused
            )
            .disabled(disabled)
            .background(Color.black)
            let renderer = ImageRenderer(content: view)
            renderer.scale = 1
            let image = try XCTUnwrap(renderer.cgImage)
            return try XCTUnwrap(image.dataProvider?.data) as Data
        }

        let unfocused = try pixels(focused: false, disabled: false)
        let focused = try pixels(focused: true, disabled: false)
        XCTAssertEqual(focused.count, unfocused.count)
        XCTAssertNotEqual(focused, unfocused, "The actual styled focus ring must change the rendered pixels")
        XCTAssertEqual(
            try pixels(focused: true, disabled: true),
            try pixels(focused: false, disabled: true),
            "Disabled card must not draw a focus ring"
        )
    }
    #endif

    func testAccessiblePlainButtonStyleUsesPropagatedFocusEnvironmentWithoutSuppressingNativeFocus() throws {
        let repoRoot = URL(filePath: #filePath, directoryHint: .notDirectory)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let themeURL = repoRoot.appending(path: "EscapeMint/Theme/Theme.swift", directoryHint: .notDirectory)
        let source = try String(contentsOf: themeURL, encoding: .utf8)

        guard let startRange = source.range(of: "struct AccessiblePlainButtonStyle: ButtonStyle"),
              let endRange = source.range(of: "extension ButtonStyle where Self == AccessiblePlainButtonStyle") else {
            XCTFail("Could not locate AccessiblePlainButtonStyle in Theme.swift")
            return
        }

        let styleSource = String(source[startRange.lowerBound..<endRange.lowerBound])
        XCTAssertTrue(
            styleSource.contains("@Environment(\\.isFocused)"),
            "AccessiblePlainButtonStyle must read the control's propagated @Environment(\\.isFocused) state"
        )
        XCTAssertFalse(
            styleSource.contains("@FocusState"),
            "AccessiblePlainButtonStyle must not attach a nested @FocusState inside BodyView"
        )
        XCTAssertFalse(
            styleSource.contains(".focused("),
            "AccessiblePlainButtonStyle must not attach a nested .focused(...) binding to the inner label"
        )
        XCTAssertFalse(
            styleSource.contains(".focusEffectDisabled("),
            "AccessiblePlainButtonStyle must preserve native focus feedback instead of suppressing it"
        )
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
        let files = try Self.auditedSwiftSourceFiles()
        var violations: [String] = []

        for file in files {
            let unguardedLines = Self.unguardedPlainButtonLines(in: file.source)
            let allowedCount = Self.allowedUnguardedPlainButtonCounts[file.relativePath] ?? 0

            if unguardedLines.count > allowedCount {
                let lineList = unguardedLines.map(String.init).joined(separator: ", ")
                violations.append(
                    "\(file.relativePath): found \(unguardedLines.count) unguarded .buttonStyle(.plain) " +
                    "(allowed \(allowedCount)) at lines [\(lineList)]. " +
                    "Use .buttonStyle(.accessiblePlain) or .minAccessibleTarget()."
                )
            }
        }

        XCTAssertGreaterThan(files.count, 0, "Expected to audit SwiftUI view files")
        XCTAssertTrue(
            violations.isEmpty,
            "Unguarded .buttonStyle(.plain) controls found:\n" + violations.joined(separator: "\n")
        )
    }

    func testSmallControlSizeButtonsUseAccessibleTargets() throws {
        let files = try Self.auditedSwiftSourceFiles()
        var violations: [String] = []

        for file in files {
            let unguardedLines = Self.unguardedSmallControlSizeLines(in: file.source)
            if !unguardedLines.isEmpty {
                let lineList = unguardedLines.map(String.init).joined(separator: ", ")
                violations.append(
                    "\(file.relativePath): found .controlSize(.small) interactive control without " +
                    ".minAccessibleTarget() at lines [\(lineList)]."
                )
            }
        }

        XCTAssertGreaterThan(files.count, 0, "Expected to audit SwiftUI view files")
        XCTAssertTrue(
            violations.isEmpty,
            "Unguarded .controlSize(.small) controls found:\n" + violations.joined(separator: "\n")
        )
    }

    func testBreadcrumbSlashSeparatorsAreHiddenFromVoiceOver() throws {
        let files = try Self.auditedSwiftSourceFiles()
        var violations: [String] = []

        for file in files {
            let unhiddenLines = Self.unhiddenBreadcrumbSlashLines(in: file.source)
            if !unhiddenLines.isEmpty {
                let lineList = unhiddenLines.map(String.init).joined(separator: ", ")
                violations.append(
                    "\(file.relativePath): found unhidden breadcrumb Text(\"/\") separator at lines " +
                    "[\(lineList)]. Add .accessibilityHidden(true)."
                )
            }
        }

        XCTAssertGreaterThan(files.count, 0, "Expected to audit SwiftUI view files")
        XCTAssertTrue(
            violations.isEmpty,
            "Unhidden breadcrumb separators found:\n" + violations.joined(separator: "\n")
        )
    }

    func testSectionHeadingsAreNotNestedInsideButtonLabels() throws {
        let files = try Self.auditedSwiftSourceFiles()
        var violations: [String] = []

        for file in files {
            let nestedLines = Self.nestedSectionHeadingLines(in: file.source)
            if !nestedLines.isEmpty {
                let lineList = nestedLines.map(String.init).joined(separator: ", ")
                violations.append(
                    "\(file.relativePath): found .sectionHeading() nested inside a Button or " +
                    "NavigationLink label at lines [\(lineList)]."
                )
            }
        }

        XCTAssertGreaterThan(files.count, 0, "Expected to audit SwiftUI view files")
        XCTAssertTrue(
            violations.isEmpty,
            "Nested .sectionHeading() inside interactive button/link labels found:\n" +
            violations.joined(separator: "\n")
        )
    }

    func testNoBareFocusableModifierOnButtonsInAppViews() throws {
        let files = try Self.auditedSwiftSourceFiles()
        var violations: [String] = []

        for file in files {
            let bareLines = Self.bareFocusableButtonLines(in: file.source)
            if !bareLines.isEmpty {
                let lineList = bareLines.map(String.init).joined(separator: ", ")
                violations.append(
                    "\(file.relativePath): found bare .focusable() on Button control without paired " +
                    ".focused(...) and .onKeyPress(...) handlers at lines [\(lineList)]."
                )
            }
        }

        XCTAssertGreaterThan(files.count, 0, "Expected to audit SwiftUI view files")
        XCTAssertTrue(
            violations.isEmpty,
            "Bare .focusable() on Button controls hides AccessiblePlainButtonStyle focus rings and creates duplicate tab stops:\n" +
            violations.joined(separator: "\n")
        )
    }

    func testOnboardingAndGuideSheetsDeclareCancelActionShortcut() throws {
        let repoRoot = URL(filePath: #filePath, directoryHint: .notDirectory)
            .deletingLastPathComponent()
            .deletingLastPathComponent()

        let sheetExpectations: [(path: String, minCancelShortcuts: Int)] = [
            ("EscapeMint/Views/IntroGuide/WelcomeFlowView.swift", 2), // Skip and Done
            ("EscapeMint/Views/IntroGuide/IntroGuideView.swift", 1),  // Close
        ]

        for expectation in sheetExpectations {
            let fileURL = repoRoot.appending(path: expectation.path, directoryHint: .notDirectory)
            let source = try String(contentsOf: fileURL, encoding: .utf8)
            let codeLines = source.components(separatedBy: .newlines).map(Self.stripLineComment)
            let cancelShortcutCount = codeLines.filter { $0.contains(".keyboardShortcut(.cancelAction)") }.count

            XCTAssertGreaterThanOrEqual(
                cancelShortcutCount,
                expectation.minCancelShortcuts,
                "\(expectation.path) must declare at least \(expectation.minCancelShortcuts) .keyboardShortcut(.cancelAction) dismiss binding(s)"
            )
            XCTAssertTrue(
                codeLines.contains { $0.contains("StepProgressButton(") },
                "\(expectation.path) must reuse StepProgressButton for step indicators"
            )
            XCTAssertFalse(
                codeLines.contains { $0.contains(".focusable(") },
                "\(expectation.path) must not attach .focusable(...) to step buttons"
            )
        }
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

    func testSmallControlSizeAuditFlagsUnguardedButtonAndIgnoresProgressView() {
        let snippet = """
        ProgressView()
            .controlSize(.small)

        ProgressView().controlSize(.small)

        Button("Use") { apply() }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .minAccessibleTarget()

        Button("Guide") { openGuide() }
            .buttonStyle(.bordered)
            .controlSize(.small)

        Menu { EmptyView() } label: { Text("Create") }
            .controlSize(compact ? .small : .regular)
        """

        XCTAssertEqual(Self.unguardedSmallControlSizeLines(in: snippet), [13, 16])
    }

    func testSmallControlSizeAuditDoesNotInheritGuardFromAdjacentControl() {
        let snippet = """
        VStack {
            Button("First") { first() }
                .minAccessibleTarget()
            Button("Second") { second() }
                .controlSize(.small)
            Button("Third") { third() }
                .minAccessibleTarget()
            Button("Fourth") { fourth() }.controlSize(.small)
            Button("Fifth") { fifth() }
                .minAccessibleTarget()
                .buttonStyle(.bordered)
                .controlSize(.small)
            Button {
                run()
            } label: {
                ProgressView()
                    .controlSize(.small)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
        """

        XCTAssertEqual(Self.unguardedSmallControlSizeLines(in: snippet), [5, 8, 20])
    }

    func testSmallControlSizeAuditExemptsMultilineProgressView() {
        let snippet = """
        ProgressView()
            .tint(.mint)
            .controlSize(.small)

        ProgressView(
            "Loading..."
        )
        .controlSize(.small)

        ProgressView {
            Text("Loading...")
        }
        .progressViewStyle(.circular)
        .controlSize(.small)
        """

        XCTAssertTrue(Self.unguardedSmallControlSizeLines(in: snippet).isEmpty)
    }

    func testBreadcrumbSlashAuditFlagsUnhiddenAndAcceptsHidden() {
        let snippet = """
        Text("/").font(.caption).foregroundStyle(.textMuted)
            .accessibilityHidden(true)
        Text("/").accessibilityHidden(true)
        Text("/").font(.caption).foregroundStyle(.textMuted)
        """

        XCTAssertEqual(Self.unhiddenBreadcrumbSlashLines(in: snippet), [4])
    }

    func testNestedSectionHeadingAuditFlagsDirectAndHelperButtonLabels() {
        let snippet = """
        VStack {
            Text("Top Heading")
                .sectionHeading()

            Button { open() } label: {
                Text("Card Heading")
                    .sectionHeading()
            }

            NavigationLink(value: item) {
                cardContent(item)
            }

            DisclosureGroup(isExpanded: $expanded) {
                EmptyView()
            } label: {
                Text("Stats & Charts")
                    .sectionHeading()
            }
        }

        private func cardContent(_ item: String) -> some View {
            Text(item)
                .sectionHeading()
        }
        """

        XCTAssertEqual(Self.nestedSectionHeadingLines(in: snippet), [7, 24])
    }

    func testBareFocusableButtonAuditFlagsBareAndPartialButtonFocusable() {
        let snippet = """
        Button {
            select(step)
        } label: {
            StepProgressIndicator(state: state)
        }
        .buttonStyle(.accessiblePlain)
        #if os(macOS)
        .focusable()
        #endif

        Button("Jump") { jump() }.focusable()

        Button {
            open()
        } label: {
            Text("Open")
        }
        .buttonStyle(.accessiblePlain)
        .focusable()
        .focused($isFocused)

        Button {
            trigger()
        } label: {
            Text("Trigger")
        }
        .focusable()
        .onKeyPress(.space) { .handled }
        """

        XCTAssertEqual(Self.bareFocusableButtonLines(in: snippet), [8, 11, 19, 27])
    }

    func testBareFocusableButtonAuditPermitsPairedSurfacesAndFocusableFalse() {
        let snippet = """
        Button {
            clear()
        } label: {
            Text("Clear")
        }
        .buttonStyle(.accessiblePlain)
        .focusable(false)

        Button(action: activate, label: label)
            .buttonStyle(.accessiblePlain(enforceMinTarget: false, isExternallyFocused: focus == name))
            .focusable()
            .focused(focus, equals: name)
            .onKeyPress(keys: [.space, .return], phases: [.down, .repeat, .up]) { _ in
                .handled
            }

        interactivePlot(content)
            .focusable()
            .focused($isFocused)
            .focusEffectDisabled()
            .overlay {
                RoundedRectangle(cornerRadius: 6)
                    .stroke(isFocused ? Color.mint : Color.clear, lineWidth: 2)
            }
            .onKeyPress(phases: [.down, .repeat]) { press in
                handleKeyPress(press)
            }

        GeometryReader { _ in
            EmptyView()
        }
        .focusable()
        .focused($isFocused)
        .onKeyPress(keys: [.leftArrow, .rightArrow]) { _ in .handled }
        """

        XCTAssertTrue(Self.bareFocusableButtonLines(in: snippet).isEmpty)
    }

    func testDynamicTypeReflowGuardedViewsAvoidFixedLineLimitsAndNarrowGrids() throws {
        let repoRoot = URL(filePath: #filePath, directoryHint: .notDirectory)
            .deletingLastPathComponent()
            .deletingLastPathComponent()

        let semanticCuesSource = try String(
            contentsOf: repoRoot.appending(path: "EscapeMint/Views/Shared/SemanticCues.swift", directoryHint: .notDirectory),
            encoding: .utf8
        )
        guard let swatchStart = semanticCuesSource.range(of: "struct LegendAreaSwatch: View"),
              let swatchEnd = semanticCuesSource.range(of: "// MARK: - Intro Step Progress State") else {
            XCTFail("Could not locate LegendAreaSwatch in SemanticCues.swift")
            return
        }
        let swatchSection = String(semanticCuesSource[swatchStart.lowerBound..<swatchEnd.lowerBound])
        XCTAssertTrue(
            Self.unguardedFixedLineLimitLines(in: swatchSection).isEmpty,
            "LegendAreaSwatch must use .dynamicTypeLineLimit() instead of unguarded .lineLimit(1)/.lineLimit(2)"
        )
        XCTAssertTrue(
            swatchSection.contains(".dynamicTypeLineLimit(standardLimit: 1)"),
            "LegendAreaSwatch must adopt .dynamicTypeLineLimit(standardLimit: 1)"
        )
        XCTAssertFalse(
            swatchSection.contains(".fixedSize(horizontal:"),
            "LegendAreaSwatch must not apply horizontal fixedSize that can exceed a narrow FlowLayout proposal at .xxxLarge"
        )

        let backtestSource = try String(
            contentsOf: repoRoot.appending(path: "EscapeMint/Views/Backtest/BacktestConfigPanel.swift", directoryHint: .notDirectory),
            encoding: .utf8
        )
        guard let allocStart = backtestSource.range(of: "private var allocationColumn: some View"),
              let allocEnd = backtestSource.range(of: "private var allocationBarSegments:") else {
            XCTFail("Could not locate allocationColumn / allocationBar in BacktestConfigPanel.swift")
            return
        }
        let allocSection = String(backtestSource[allocStart.lowerBound..<allocEnd.lowerBound])
        XCTAssertTrue(
            Self.unguardedFixedLineLimitLines(in: allocSection).isEmpty,
            "BacktestConfigPanel allocation header and legend must not use unguarded .lineLimit(1)/.lineLimit(2)"
        )
        XCTAssertNil(
            allocSection.range(of: #"minimum:\s*74\b"#, options: .regularExpression),
            "BacktestConfigPanel allocationBar must use FlowLayout instead of a fixed 74pt adaptive grid minimum"
        )
        XCTAssertTrue(
            allocSection.contains("AdaptiveStack("),
            "BacktestConfigPanel allocation header must reuse AdaptiveStack"
        )
        XCTAssertTrue(
            allocSection.contains("FlowLayout("),
            "BacktestConfigPanel allocationBar must reuse FlowLayout"
        )
        XCTAssertTrue(
            allocSection.contains(".dynamicTypeLineLimit("),
            "BacktestConfigPanel allocation controls must adopt .dynamicTypeLineLimit()"
        )

        let auditSource = try String(
            contentsOf: repoRoot.appending(path: "EscapeMint/Views/AuditTrail/AuditTrailView.swift", directoryHint: .notDirectory),
            encoding: .utf8
        )
        guard let listStart = auditSource.range(of: "struct AuditTrailEntriesListView: View, Equatable"),
              let listEnd = auditSource.range(of: "#Preview(\"AuditTrail\")") else {
            XCTFail("Could not locate AuditTrailEntriesListView in AuditTrailView.swift")
            return
        }
        let listSection = String(auditSource[listStart.lowerBound..<listEnd.lowerBound])
        XCTAssertTrue(
            Self.unguardedFixedLineLimitLines(in: listSection).isEmpty,
            "AuditTrailEntriesListView must not use unguarded .lineLimit(1)/.lineLimit(2)"
        )
        XCTAssertTrue(
            listSection.contains("isAccessibilitySize"),
            "AuditTrailEntriesListView must track isAccessibilitySize for Equatable invalidation"
        )
        XCTAssertTrue(
            listSection.contains("AdaptiveStack("),
            "AuditTrailEntriesListView header row must reuse AdaptiveStack"
        )
        XCTAssertTrue(
            listSection.contains("FlowLayout("),
            "AuditTrailEntriesListView metric rows must reuse FlowLayout"
        )
        XCTAssertTrue(
            listSection.contains(".dynamicTypeLineLimit(standardLimit: 2)"),
            "AuditTrailEntriesListView notes must use .dynamicTypeLineLimit(standardLimit: 2)"
        )
        XCTAssertFalse(
            listSection.contains(".dynamicTypeLineLimit(standardLimit: 1"),
            "AuditTrailEntriesListView formerly uncapped fields must not cap to 1 line at standard sizes"
        )
    }

    func testFixedLineLimitAuditFlagsUnguardedLiteralCapsAndAllowsAdaptiveHelpers() {
        let snippet = """
        Text("Clipped single")
            .lineLimit(1)
        Text("Clipped double")
            .lineLimit(2)
        Text("Adaptive helper")
            .dynamicTypeLineLimit(standardLimit: 2)
        Text("Guarded ternary")
            .lineLimit(isAccessibility ? nil : 1)
        // .lineLimit(1) inside a comment is ignored
        """

        XCTAssertEqual(Self.unguardedFixedLineLimitLines(in: snippet), [2, 4])
    }

    func testNoBorderlessButtonStyleRemainsInAppViews() throws {
        let files = try Self.auditedSwiftSourceFiles()
        var violations: [String] = []

        for file in files {
            let borderlessLines = Self.borderlessButtonStyleLines(in: file.source)
            if !borderlessLines.isEmpty {
                let lineList = borderlessLines.map(String.init).joined(separator: ", ")
                violations.append("\(file.relativePath): lines [\(lineList)]")
            }
        }

        XCTAssertGreaterThan(files.count, 0, "Expected to audit SwiftUI view files")
        XCTAssertTrue(
            violations.isEmpty,
            "Use .buttonStyle(.accessiblePlain) instead of .buttonStyle(.borderless) so controls enforce minimum target size and keyboard focus rings:\n" +
                violations.joined(separator: "\n")
        )
    }

    func testBorderlessButtonStyleAuditFlagsBorderlessAndAllowsAccessiblePlain() {
        let snippet = """
        Button("Recover") { recover() }
            .buttonStyle(.borderless)
        Button("Fix") { fix() }
            .buttonStyle(.accessiblePlain)
        // .buttonStyle(.borderless) inside a comment is ignored
        Text(".buttonStyle(.borderless)")
        """

        XCTAssertEqual(Self.borderlessButtonStyleLines(in: snippet), [2])
    }

    func testCancellationActionToolbarItemsDoNotTriggerDestructiveOrResetActions() throws {
        let files = try Self.auditedSwiftSourceFiles()
        var violations: [String] = []

        for file in files {
            let flaggedLines = Self.destructiveCancellationActionLines(in: file.source)
            if !flaggedLines.isEmpty {
                let lineList = flaggedLines.map(String.init).joined(separator: ", ")
                violations.append(
                    "\(file.relativePath): destructive or reset action inside .cancellationAction at lines [\(lineList)]"
                )
            }
        }

        XCTAssertGreaterThan(files.count, 0, "Expected to audit SwiftUI view files")
        XCTAssertTrue(
            violations.isEmpty,
            "ToolbarItem(placement: .cancellationAction) must only trigger non-destructive dismissal so Escape never resets or deletes user state:\n" +
                violations.joined(separator: "\n")
        )
    }

    func testDestructiveCancellationActionAuditFlagsResetAndDestructiveAndAllowsCancel() {
        let snippet = """
        ToolbarItem(placement: .cancellationAction) {
            Button("Reset Defaults") {
                resetColumns()
            }
        }
        ToolbarItem(placement: .cancellationAction) {
            Button("Delete", role: .destructive) {
                deleteItem()
            }
        }
        ToolbarItem(placement: .cancellationAction) {
            Button("Cancel") {
                // reset comment is ignored
                dismiss()
            }
        }
        ToolbarItem(placement: .topBarLeading) {
            Button("Reset Defaults") {
                resetColumns()
            }
        }
        """

        XCTAssertEqual(Self.destructiveCancellationActionLines(in: snippet), [1, 6])
    }

    func testStandardizedControlsUseSharedAccessibilityPrimitives() throws {
        let repoRoot = URL(filePath: #filePath, directoryHint: .notDirectory)
            .deletingLastPathComponent()
            .deletingLastPathComponent()

        // CompactSlider must stroke its custom focus ring with guaranteed-contrast Color.mint.
        let backtestSource = try String(
            contentsOf: repoRoot.appending(path: "EscapeMint/Views/Backtest/BacktestConfigPanel.swift", directoryHint: .notDirectory),
            encoding: .utf8
        )
        guard let sliderStart = backtestSource.range(of: "private struct CompactSlider: View") else {
            XCTFail("Could not locate CompactSlider in BacktestConfigPanel.swift")
            return
        }
        let sliderSection = String(backtestSource[sliderStart.lowerBound...])
        XCTAssertTrue(
            sliderSection.contains(".stroke(Color.mint, lineWidth: 2)"),
            "CompactSlider must draw its 2pt focus ring with Color.mint for >= 3:1 contrast regardless of system accent color"
        )
        XCTAssertFalse(
            sliderSection.contains("Color.accentColor"),
            "CompactSlider must not use system-dependent Color.accentColor for its focus ring"
        )

        // WelcomeFlowView Strategy Guide CTA must use Color.controlBorder (>= 3:1).
        let welcomeSource = try String(
            contentsOf: repoRoot.appending(path: "EscapeMint/Views/IntroGuide/WelcomeFlowView.swift", directoryHint: .notDirectory),
            encoding: .utf8
        )
        guard let ctaStart = welcomeSource.range(of: "Want the deep dive? Read the 14-step Strategy Guide"),
              let ctaEnd = welcomeSource.range(of: "// MARK: - Card 3: Direct Actions") else {
            XCTFail("Could not locate Strategy Guide CTA in WelcomeFlowView.swift")
            return
        }
        let ctaSection = String(welcomeSource[ctaStart.lowerBound..<ctaEnd.lowerBound])
        XCTAssertTrue(
            ctaSection.contains(".cardStyle(borderColor: Color.controlBorder)"),
            "WelcomeFlowView Strategy Guide CTA must use Color.controlBorder for >= 3:1 border contrast"
        )
        XCTAssertFalse(
            ctaSection.contains("Color.mint.opacity("),
            "WelcomeFlowView Strategy Guide CTA must not use low-contrast translucent mint borders"
        )

        // FormValidationBanner must use AdaptiveStack and .buttonStyle(.accessiblePlain).
        let formHelpersSource = try String(
            contentsOf: repoRoot.appending(path: "EscapeMint/Views/Shared/EntryFormHelpers.swift", directoryHint: .notDirectory),
            encoding: .utf8
        )
        guard let bannerStart = formHelpersSource.range(of: "private var bannerRows: some View"),
              let bannerEnd = formHelpersSource.range(of: "struct LabeledTextFieldRow: View") else {
            XCTFail("Could not locate FormValidationBanner.bannerRows in EntryFormHelpers.swift")
            return
        }
        let bannerSection = String(formHelpersSource[bannerStart.lowerBound..<bannerEnd.lowerBound])
        XCTAssertTrue(
            bannerSection.contains("AdaptiveStack("),
            "FormValidationBanner.bannerRows must reuse AdaptiveStack for Dynamic Type reflow"
        )
        XCTAssertTrue(
            bannerSection.contains(".buttonStyle(.accessiblePlain"),
            "FormValidationBanner recovery button must use .buttonStyle(.accessiblePlain)"
        )
        XCTAssertFalse(
            bannerSection.contains(".buttonStyle(.borderless)"),
            "FormValidationBanner recovery button must not use .buttonStyle(.borderless)"
        )

        // FundDetailView.columnConfigSheet must bind Done to .cancelAction and keep Reset Defaults out of .cancellationAction.
        let fundDetailSource = try String(
            contentsOf: repoRoot.appending(path: "EscapeMint/Views/FundDetail/FundDetailView.swift", directoryHint: .notDirectory),
            encoding: .utf8
        )
        guard let sheetStart = fundDetailSource.range(of: "private func columnConfigSheet(_ fund: FundData) -> some View"),
              let sheetEnd = fundDetailSource.range(of: "// MARK: - Isolated Entries Table") else {
            XCTFail("Could not locate columnConfigSheet in FundDetailView.swift")
            return
        }
        let sheetSection = String(fundDetailSource[sheetStart.lowerBound..<sheetEnd.lowerBound])
        XCTAssertTrue(
            sheetSection.contains(".keyboardShortcut(.cancelAction)"),
            "FundDetailView.columnConfigSheet must bind Done to .keyboardShortcut(.cancelAction) so Escape dismisses safely"
        )
        XCTAssertTrue(
            Self.destructiveCancellationActionLines(in: sheetSection).isEmpty,
            "FundDetailView.columnConfigSheet must not place Reset Defaults inside .cancellationAction"
        )
    }

    private static func auditedSwiftSourceFiles() throws -> [(relativePath: String, source: String)] {
        let repoRoot = URL(filePath: #filePath, directoryHint: .notDirectory)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let rootPath = repoRoot.standardizedFileURL.path(percentEncoded: false)
        let normalizedRoot = rootPath.hasSuffix("/") ? rootPath : rootPath + "/"
        let auditDirs = ["EscapeMint/App", "EscapeMint/Views", "EscapeMint/Theme"]
        var results: [(relativePath: String, source: String)] = []

        for dir in auditDirs {
            let dirURL = repoRoot.appending(path: dir, directoryHint: .isDirectory)
            guard let enumerator = FileManager.default.enumerator(
                at: dirURL,
                includingPropertiesForKeys: nil
            ) else {
                XCTFail("Could not enumerate \(dirURL.path(percentEncoded: false))")
                return []
            }

            while let fileURL = enumerator.nextObject() as? URL {
                guard fileURL.pathExtension == "swift" else { continue }
                let filePath = fileURL.standardizedFileURL.path(percentEncoded: false)
                let relativePath = filePath.hasPrefix(normalizedRoot)
                    ? String(filePath.dropFirst(normalizedRoot.count))
                    : filePath
                let source = try String(contentsOf: fileURL, encoding: .utf8)
                results.append((relativePath: relativePath, source: source))
            }
        }

        return results
    }

    /// Heuristic line-based source scan (not a Swift syntax parser) returning
    /// 1-based line numbers of `.buttonStyle(.plain)` occurrences whose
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

    /// Heuristic line-based source scan (not a Swift syntax parser) returning
    /// 1-based line numbers of `.controlSize(.small)` (including ternary
    /// expressions containing `.small`) on interactive controls that do not apply
    /// `.minAccessibleTarget(`. Scans only the target control's contiguous
    /// modifier chain up to its control/declaration/brace boundary and exempts
    /// single-line or multiline `ProgressView` roots.
    static func unguardedSmallControlSizeLines(in source: String) -> [Int] {
        let lines = source.components(separatedBy: .newlines)
        var unguarded: [Int] = []

        for (index, line) in lines.enumerated() {
            let code = stripLineComment(line)
            guard code.contains(".controlSize("), code.contains(".small") else { continue }

            let trimmed = code.trimmingCharacters(in: .whitespaces)
            if isProgressViewRoot(trimmed) {
                continue
            }

            var isGuarded = code.contains(".minAccessibleTarget(")

            if !isGuarded {
                // Scan forward across the control's contiguous modifier chain.
                var cursor = index + 1
                var nestingDepth = 0
                while cursor < lines.count {
                    let candidateCode = stripLineComment(lines[cursor])
                    let candidateTrimmed = candidateCode.trimmingCharacters(in: .whitespaces)
                    if candidateTrimmed.isEmpty {
                        if nestingDepth == 0 {
                            break
                        }
                        cursor += 1
                        continue
                    }

                    if nestingDepth == 0 {
                        if candidateTrimmed.hasPrefix(".") {
                            if candidateTrimmed.contains(".minAccessibleTarget(") {
                                isGuarded = true
                                break
                            }
                        } else if isConditionalDirective(candidateTrimmed) {
                            cursor += 1
                            continue
                        } else {
                            break
                        }
                    }

                    let stripped = stripStringLiterals(candidateCode)
                    for char in stripped {
                        if char == "(" || char == "{" {
                            nestingDepth += 1
                        } else if char == ")" || char == "}" {
                            nestingDepth = max(0, nestingDepth - 1)
                        }
                    }
                    cursor += 1
                }
            }

            if !isGuarded && trimmed.hasPrefix(".") {
                let preceding = inspectPrecedingControlChain(before: index, in: lines)
                if preceding.isProgressView {
                    continue
                }
                isGuarded = preceding.isGuarded
            }

            if !isGuarded {
                unguarded.append(index + 1)
            }
        }

        return unguarded
    }

    /// Heuristic line-based source scan (not a Swift syntax parser) returning
    /// 1-based line numbers of breadcrumb `Text("/")` separators that do not
    /// carry `.accessibilityHidden(true)`.
    static func unhiddenBreadcrumbSlashLines(in source: String) -> [Int] {
        let lines = source.components(separatedBy: .newlines)
        var unhidden: [Int] = []

        for (index, line) in lines.enumerated() {
            let code = stripLineComment(line)
            guard code.contains("Text(\"/\")") else { continue }

            var isHidden = code.contains(".accessibilityHidden(true)")
            if !isHidden {
                var cursor = index + 1
                while cursor < lines.count {
                    let trimmed = stripLineComment(lines[cursor]).trimmingCharacters(in: .whitespaces)
                    guard trimmed.hasPrefix(".") else { break }
                    if trimmed.contains(".accessibilityHidden(true)") {
                        isHidden = true
                        break
                    }
                    cursor += 1
                }
            }

            if !isHidden {
                unhidden.append(index + 1)
            }
        }

        return unhidden
    }

    /// Heuristic line-based source scan (not a Swift syntax parser) returning
    /// 1-based line numbers of `.sectionHeading()` modifiers nested inside
    /// `Button` or `NavigationLink` labels, either directly or via a same-file
    /// view helper function called inside the label.
    static func nestedSectionHeadingLines(in source: String) -> [Int] {
        let lines = source.components(separatedBy: .newlines)
        var braceDepth = 0
        var activeInteractiveBaseDepths: [Int] = []
        var directViolations: Set<Int> = []
        var calledHelpersInInteractiveLabels: Set<String> = []

        for (index, line) in lines.enumerated() {
            let code = stripStringLiterals(stripLineComment(line))
            let trimmed = code.trimmingCharacters(in: .whitespaces)
            let opensInteractive = startsInteractiveLabelControl(trimmed)
            let depthBefore = braceDepth

            let openCount = code.filter { $0 == "{" }.count
            let closeCount = code.filter { $0 == "}" }.count

            if opensInteractive && openCount > 0 {
                activeInteractiveBaseDepths.append(depthBefore)
            }

            let isInsideInteractive = !activeInteractiveBaseDepths.isEmpty
            if isInsideInteractive {
                if code.contains(".sectionHeading()") {
                    directViolations.insert(index + 1)
                }
                for helperName in calledHelperIdentifiers(in: trimmed) {
                    calledHelpersInInteractiveLabels.insert(helperName)
                }
            }

            braceDepth = max(0, braceDepth + openCount - closeCount)

            while let topBaseDepth = activeInteractiveBaseDepths.last, braceDepth <= topBaseDepth {
                activeInteractiveBaseDepths.removeLast()
            }
        }

        if !calledHelpersInInteractiveLabels.isEmpty {
            var helperDepth = 0
            var activeHelperBaseDepth: Int?

            for (index, line) in lines.enumerated() {
                let code = stripStringLiterals(stripLineComment(line))
                let trimmed = code.trimmingCharacters(in: .whitespaces)
                let depthBefore = helperDepth

                if activeHelperBaseDepth == nil,
                   let declaredHelper = declaredFunctionName(in: trimmed),
                   calledHelpersInInteractiveLabels.contains(declaredHelper) {
                    activeHelperBaseDepth = depthBefore
                }

                if activeHelperBaseDepth != nil && code.contains(".sectionHeading()") {
                    directViolations.insert(index + 1)
                }

                let openCount = code.filter { $0 == "{" }.count
                let closeCount = code.filter { $0 == "}" }.count
                helperDepth = max(0, helperDepth + openCount - closeCount)

                if let baseDepth = activeHelperBaseDepth, helperDepth <= baseDepth {
                    activeHelperBaseDepth = nil
                }
            }
        }

        return directViolations.sorted()
    }

    /// Heuristic line-based source scan (not a Swift syntax parser) returning
    /// 1-based line numbers of `.focusable(...)` modifiers (excluding
    /// `.focusable(false)`) attached to `Button` controls whose contiguous
    /// modifier chain lacks paired `.focused(...)` and `.onKeyPress(...)`
    /// handlers.
    static func bareFocusableButtonLines(in source: String) -> [Int] {
        let lines = source.components(separatedBy: .newlines)
        var violations: [Int] = []

        for (index, line) in lines.enumerated() {
            let code = stripLineComment(line)
            guard code.contains(".focusable("), !code.contains(".focusable(false)") else { continue }

            let trimmed = code.trimmingCharacters(in: .whitespaces)
            var isButtonControl = isButtonRoot(trimmed) || code.contains(".buttonStyle(")
            var hasFocused = code.contains(".focused(")
            var hasOnKeyPress = code.contains(".onKeyPress(")

            // Scan forward across the control's contiguous modifier chain.
            var forwardCursor = index + 1
            var forwardDepth = 0
            while forwardCursor < lines.count {
                let candidateCode = stripLineComment(lines[forwardCursor])
                let candidateTrimmed = candidateCode.trimmingCharacters(in: .whitespaces)
                if candidateTrimmed.isEmpty {
                    if forwardDepth == 0 {
                        break
                    }
                    forwardCursor += 1
                    continue
                }

                if forwardDepth == 0 {
                    if candidateTrimmed.hasPrefix(".") {
                        if candidateTrimmed.contains(".buttonStyle(") {
                            isButtonControl = true
                        }
                        if candidateTrimmed.contains(".focused(") {
                            hasFocused = true
                        }
                        if candidateTrimmed.contains(".onKeyPress(") {
                            hasOnKeyPress = true
                        }
                    } else if isConditionalDirective(candidateTrimmed) {
                        forwardCursor += 1
                        continue
                    } else {
                        break
                    }
                }

                let stripped = stripStringLiterals(candidateCode)
                for char in stripped {
                    if char == "(" || char == "{" {
                        forwardDepth += 1
                    } else if char == ")" || char == "}" {
                        forwardDepth = max(0, forwardDepth - 1)
                    }
                }
                forwardCursor += 1
            }

            // Scan backward across the target control's contiguous modifier chain
            // up to its control, declaration, or enclosing brace boundary.
            if trimmed.hasPrefix(".") {
                let preceding = inspectPrecedingFocusableChain(before: index, in: lines)
                isButtonControl = isButtonControl || preceding.isButtonControl
                hasFocused = hasFocused || preceding.hasFocused
                hasOnKeyPress = hasOnKeyPress || preceding.hasOnKeyPress
            }

            if isButtonControl && !(hasFocused && hasOnKeyPress) {
                violations.append(index + 1)
            }
        }

        return violations
    }

    /// Walks backward from a leading-dot `.focusable(...)` line to its target
    /// control root, staying bounded by the control, declaration, or enclosing
    /// brace boundary so preceding sibling controls cannot leak into this chain.
    private static func inspectPrecedingFocusableChain(
        before index: Int,
        in lines: [String]
    ) -> (isButtonControl: Bool, hasFocused: Bool, hasOnKeyPress: Bool) {
        var cursor = index - 1
        var nestingDepth = 0
        var isButtonControl = false
        var hasFocused = false
        var hasOnKeyPress = false

        while cursor >= 0 {
            let code = stripLineComment(lines[cursor])
            let trimmed = code.trimmingCharacters(in: .whitespaces)

            if trimmed.isEmpty {
                if nestingDepth == 0 {
                    break
                }
                cursor -= 1
                continue
            }

            if nestingDepth == 0 && isConditionalDirective(trimmed) {
                cursor -= 1
                continue
            }

            let stripped = stripStringLiterals(code)
            var hitEnclosingBoundary = false
            for char in stripped.reversed() {
                switch char {
                case "}", ")":
                    nestingDepth += 1
                case "{", "(":
                    if nestingDepth == 0 {
                        hitEnclosingBoundary = true
                    } else {
                        nestingDepth -= 1
                    }
                default:
                    break
                }
                if hitEnclosingBoundary {
                    break
                }
            }

            if hitEnclosingBoundary {
                break
            }

            if nestingDepth > 0 {
                cursor -= 1
                continue
            }

            if trimmed.hasPrefix(".") {
                if trimmed.contains(".buttonStyle(") {
                    isButtonControl = true
                }
                if trimmed.contains(".focused(") {
                    hasFocused = true
                }
                if trimmed.contains(".onKeyPress(") {
                    hasOnKeyPress = true
                }
                cursor -= 1
                continue
            }

            // Reached the target view/control root expression; inspect it and stop.
            if isButtonRoot(trimmed) || trimmed.contains(".buttonStyle(") {
                isButtonControl = true
            }
            if trimmed.contains(".focused(") {
                hasFocused = true
            }
            if trimmed.contains(".onKeyPress(") {
                hasOnKeyPress = true
            }
            break
        }

        return (
            isButtonControl: isButtonControl,
            hasFocused: hasFocused,
            hasOnKeyPress: hasOnKeyPress
        )
    }

    private static func isButtonRoot(_ trimmed: String) -> Bool {
        trimmed.hasPrefix("Button(")
            || trimmed.hasPrefix("Button ")
            || trimmed.hasPrefix("Button{")
    }

    /// Heuristic line-based source scan returning 1-based line numbers of literal
    /// `.lineLimit(1)` or `.lineLimit(2)` calls outside comments and string literals.
    static func unguardedFixedLineLimitLines(in source: String) -> [Int] {
        let lines = source.components(separatedBy: .newlines)
        var violations: [Int] = []

        for (index, line) in lines.enumerated() {
            let code = stripStringLiterals(stripLineComment(line))
            if code.range(of: #"\.lineLimit\(\s*[12]\s*\)"#, options: .regularExpression) != nil {
                violations.append(index + 1)
            }
        }

        return violations
    }

    /// Heuristic line-based source scan returning 1-based line numbers of
    /// `.buttonStyle(.borderless)` occurrences outside comments and string literals.
    static func borderlessButtonStyleLines(in source: String) -> [Int] {
        let lines = source.components(separatedBy: .newlines)
        var violations: [Int] = []

        for (index, line) in lines.enumerated() {
            let code = stripStringLiterals(stripLineComment(line))
            if code.contains(".buttonStyle(.borderless)") {
                violations.append(index + 1)
            }
        }

        return violations
    }

    /// Heuristic line-based source scan returning 1-based line numbers of
    /// `ToolbarItem(placement: .cancellationAction)` blocks whose body contains
    /// a destructive button role or a reset/delete/remove/clear/erase action.
    static func destructiveCancellationActionLines(in source: String) -> [Int] {
        let lines = source.components(separatedBy: .newlines)
        let destructivePattern = #"(?:role:\s*\.destructive\b|\b(?:reset|delete|remove|clear|erase|destroy)[A-Za-z0-9_]*\b)"#
        var violations: [Int] = []
        var index = 0

        while index < lines.count {
            let code = stripStringLiterals(stripLineComment(lines[index]))
            guard code.contains(".cancellationAction") else {
                index += 1
                continue
            }

            let startLine = index + 1
            var braceDepth = 0
            var sawOpeningBrace = false
            var isDestructive = false
            var cursor = index

            while cursor < lines.count {
                let rawCode = stripLineComment(lines[cursor])
                if rawCode.range(
                    of: destructivePattern,
                    options: [.regularExpression, .caseInsensitive]
                ) != nil {
                    isDestructive = true
                }

                let braceScan = stripStringLiterals(rawCode)
                for char in braceScan {
                    if char == "{" {
                        braceDepth += 1
                        sawOpeningBrace = true
                    } else if char == "}" {
                        braceDepth -= 1
                    }
                }

                if sawOpeningBrace && braceDepth <= 0 {
                    break
                }
                cursor += 1
            }

            if isDestructive {
                violations.append(startLine)
            }
            index = max(index + 1, cursor + 1)
        }

        return violations
    }

    /// Walks backward from a leading-dot modifier line to the target view/control
    /// root expression, staying bounded by the control, declaration, or enclosing
    /// brace boundary so preceding sibling controls cannot mask this control.
    private static func inspectPrecedingControlChain(
        before index: Int,
        in lines: [String]
    ) -> (isProgressView: Bool, isGuarded: Bool) {
        var cursor = index - 1
        var nestingDepth = 0

        while cursor >= 0 {
            let code = stripLineComment(lines[cursor])
            let trimmed = code.trimmingCharacters(in: .whitespaces)

            if trimmed.isEmpty {
                if nestingDepth == 0 {
                    break
                }
                cursor -= 1
                continue
            }

            if nestingDepth == 0 && isConditionalDirective(trimmed) {
                cursor -= 1
                continue
            }

            let wasAtTopLevel = nestingDepth == 0
            if wasAtTopLevel
                && trimmed.hasPrefix("}")
                && !trimmed.contains("{")
                && trimmed.contains(".minAccessibleTarget(") {
                return (isProgressView: false, isGuarded: true)
            }

            let stripped = stripStringLiterals(code)
            var hitEnclosingBoundary = false
            for char in stripped.reversed() {
                switch char {
                case "}", ")":
                    nestingDepth += 1
                case "{", "(":
                    if nestingDepth == 0 {
                        hitEnclosingBoundary = true
                    } else {
                        nestingDepth -= 1
                    }
                default:
                    break
                }
                if hitEnclosingBoundary {
                    break
                }
            }

            if hitEnclosingBoundary {
                break
            }

            if nestingDepth > 0 {
                cursor -= 1
                continue
            }

            if trimmed.hasPrefix(".") {
                if trimmed.contains(".controlSize(") {
                    break
                }
                if trimmed.contains(".minAccessibleTarget(") {
                    return (isProgressView: false, isGuarded: true)
                }
                cursor -= 1
                continue
            }

            // Reached the target view/control root expression; inspect it and stop
            // so preceding sibling controls cannot leak into this modifier chain.
            return (
                isProgressView: isProgressViewRoot(trimmed),
                isGuarded: trimmed.contains(".minAccessibleTarget(")
            )
        }

        return (isProgressView: false, isGuarded: false)
    }

    private static func isProgressViewRoot(_ trimmed: String) -> Bool {
        trimmed.hasPrefix("ProgressView(")
            || trimmed.hasPrefix("ProgressView ")
            || trimmed.hasPrefix("ProgressView{")
            || trimmed == "ProgressView"
    }

    private static func isConditionalDirective(_ trimmed: String) -> Bool {
        trimmed.hasPrefix("#if")
            || trimmed.hasPrefix("#else")
            || trimmed.hasPrefix("#elseif")
            || trimmed.hasPrefix("#endif")
    }

    private static func startsInteractiveLabelControl(_ trimmed: String) -> Bool {
        let prefixes = ["Button ", "Button{", "Button(", "NavigationLink ", "NavigationLink{", "NavigationLink("]
        return prefixes.contains { trimmed.hasPrefix($0) }
    }

    private static func calledHelperIdentifiers(in trimmed: String) -> [String] {
        guard let parenIndex = trimmed.firstIndex(of: "(") else { return [] }
        let prefix = String(trimmed[..<parenIndex]).trimmingCharacters(in: .whitespaces)
        guard !prefix.isEmpty,
              let firstChar = prefix.first,
              firstChar.isLowercase,
              prefix.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" }) else {
            return []
        }
        return [prefix]
    }

    private static func declaredFunctionName(in trimmed: String) -> String? {
        guard let funcRange = trimmed.range(of: "func ") else { return nil }
        let afterFunc = trimmed[funcRange.upperBound...]
        let name = String(afterFunc.prefix { $0.isLetter || $0.isNumber || $0 == "_" })
        return name.isEmpty ? nil : name
    }

    private static func stripStringLiterals(_ line: String) -> String {
        var result = ""
        var inString = false
        var escaped = false
        for char in line {
            if escaped {
                escaped = false
                continue
            }
            if char == "\\" && inString {
                escaped = true
                continue
            }
            if char == "\"" {
                inString.toggle()
                continue
            }
            if !inString {
                result.append(char)
            }
        }
        return result
    }

    private static func stripLineComment(_ line: String) -> String {
        guard let range = line.range(of: "//") else { return line }
        return String(line[..<range.lowerBound])
    }
}

#if os(macOS)
private final class KeyableFocusTestWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

@MainActor @Observable
private final class PlatformFocusHarnessController {
    var editingPlatform: String? = nil
    var focusReturnPlatform: String? = nil
    var robinhoodCardAvailable = true
    var requestedCardFocus: String? = nil
    var mountedCards: Set<String> = []
    var isRenameFieldFocused = false
    var focusedPlatformCard: String? = nil
    var labelIsFocused: [String: Bool] = [:]
    var ringOpacity: [String: Double] = [:]
    var activatedCards: [String] = []
}

private struct FocusEnvironmentProbeView: View {
    @Environment(\.isFocused) private var isFocused
    let id: String
    let controller: PlatformFocusHarnessController

    var body: some View {
        Text(id.capitalized)
            .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
            .padding(.horizontal, 12)
            .onChange(of: isFocused, initial: true) { _, focused in
                controller.labelIsFocused[id] = focused
            }
    }
}

private struct PlatformFocusHarnessView: View {
    @Bindable var controller: PlatformFocusHarnessController
    @FocusState private var isRenameFieldFocused: Bool
    @FocusState private var focusedPlatformCard: String?
    @State private var editName = "Robinhood"

    var body: some View {
        VStack(spacing: 12) {
            if controller.editingPlatform == "robinhood" {
                TextField("Platform name", text: $editName)
                    .textFieldStyle(.roundedBorder)
                    .focused($isRenameFieldFocused)
            } else if controller.robinhoodCardAvailable {
                cardButton("robinhood")
            }
            cardButton("coinbase")
        }
        .padding(24)
        .frame(width: 640, height: 320)
        .onChange(of: isRenameFieldFocused, initial: true) { _, focused in
            controller.isRenameFieldFocused = focused
        }
        .onChange(of: focusedPlatformCard, initial: true) { _, focused in
            controller.focusedPlatformCard = focused
        }
        .onChange(of: controller.requestedCardFocus) { _, requested in
            if let requested {
                focusedPlatformCard = requested
            }
        }
        .onChange(of: controller.editingPlatform) { _, newPlatform in
            if newPlatform != nil {
                Task { @MainActor in
                    guard controller.editingPlatform == newPlatform else { return }
                    isRenameFieldFocused = true
                }
            } else {
                isRenameFieldFocused = false
            }
        }
    }

    private func cardButton(_ name: String) -> some View {
        MacPlatformCardButton(
            name: name,
            focus: $focusedPlatformCard,
            pendingFocusRestoration: $controller.focusReturnPlatform,
            renameFieldFocused: isRenameFieldFocused
        ) {
            controller.activatedCards.append(name)
        } label: {
            FocusEnvironmentProbeView(id: name, controller: controller)
        }
        .onPreferenceChange(AccessiblePlainFocusRingOpacityKey.self) { opacity in
            controller.ringOpacity[name] = opacity
        }
        .onAppear { controller.mountedCards.insert(name) }
        .onDisappear { controller.mountedCards.remove(name) }
    }
}

extension AccessibleTargetTests {
    @MainActor
    private func pumpRunLoopUntil(
        timeout: TimeInterval = 2.0,
        condition: () -> Bool
    ) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() {
                return true
            }
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        }
        return condition()
    }

    @MainActor
    func testAccessiblePlainButtonPropagatesFocusAndPreservesOuterFocusRestoration() {
        let controller = PlatformFocusHarnessController()
        let host = NSHostingView(rootView: PlatformFocusHarnessView(controller: controller))
        let window = KeyableFocusTestWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1024, height: 768),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.contentView = host
        window.autorecalculatesKeyViewLoop = true
        NSApplication.shared.activate()
        window.makeKeyAndOrderFront(nil)
        window.layoutIfNeeded()
        window.recalculateKeyViewLoop()

        defer {
            window.orderOut(nil)
            window.contentView = nil
        }

        guard pumpRunLoopUntil(condition: { window.isKeyWindow }) else {
            XCTFail("Expected macOS test window to become key window")
            return
        }

        // 1. Enter inline rename mode (mirrors PlatformsView rename TextField focus).
        controller.editingPlatform = "robinhood"
        XCTAssertTrue(
            pumpRunLoopUntil { controller.isRenameFieldFocused },
            "Expected inline rename TextField to receive keyboard focus"
        )

        // 2. Exit rename and restore focus to the outer platform card binding.
        // With no full keyboard access, the explicit focus surface is outside
        // the native Button label. SwiftUI reports isFocused=false inside the
        // label even when the outer interaction focus is genuinely active.
        // Observe the actual style's rendered ring target instead of assuming
        // that a nested environment value represents the outer focus state.
        controller.focusReturnPlatform = "robinhood"
        controller.editingPlatform = nil
        XCTAssertTrue(
            pumpRunLoopUntil { controller.focusedPlatformCard == "robinhood" },
            "Expected the actual outer focus binding to restore to Robinhood"
        )
        XCTAssertTrue(
            pumpRunLoopUntil {
                controller.ringOpacity["robinhood"] == 1
                    && controller.ringOpacity["coinbase"] == 0
                    && !controller.isRenameFieldFocused
                    && controller.focusReturnPlatform == nil
            },
            "Expected focus restoration to keep focusedPlatformCard bound and display the actual styled focus ring " +
            "(focusedPlatformCard=\(String(describing: controller.focusedPlatformCard)), " +
            "ringOpacity=\(controller.ringOpacity), labelIsFocused=\(controller.labelIsFocused), " +
            "fullKeyboardAccess=\(NSApplication.shared.isFullKeyboardAccessEnabled))"
        )
        XCTAssertEqual(controller.focusedPlatformCard, "robinhood")
        XCTAssertEqual(controller.ringOpacity["robinhood"], 1)
        XCTAssertEqual(controller.ringOpacity["coinbase"], 0)
        XCTAssertFalse(controller.isRenameFieldFocused)
        XCTAssertNil(controller.focusReturnPlatform, "The mounted card must acknowledge the restoration request")

        // 3. Advance keyboard navigation to the next plain-styled card button via Tab key event.
        window.recalculateKeyViewLoop()
        sendKeyStroke(to: window, characters: "\t", keyCode: 48)
        XCTAssertTrue(
            pumpRunLoopUntil { controller.focusedPlatformCard == "coinbase" },
            "Expected one native Tab to move outer focus to Coinbase"
        )
        XCTAssertTrue(
            pumpRunLoopUntil {
                controller.ringOpacity["coinbase"] == 1
                    && controller.ringOpacity["robinhood"] == 0
            },
            "Expected keyboard navigation to move outer focus binding and the actual styled focus ring to the next card " +
            "(focusedPlatformCard=\(String(describing: controller.focusedPlatformCard)), " +
            "ringOpacity=\(controller.ringOpacity), labelIsFocused=\(controller.labelIsFocused), " +
            "fullKeyboardAccess=\(NSApplication.shared.isFullKeyboardAccessEnabled))"
        )
        XCTAssertEqual(controller.focusedPlatformCard, "coinbase")
        XCTAssertEqual(controller.ringOpacity["coinbase"], 1)
        XCTAssertEqual(controller.ringOpacity["robinhood"], 0)

        // Native keyboard activation must reach the same button action once.
        // The focus surface must not swallow Space or double-activate.
        let nativeFocus = NSApplication.shared.isFullKeyboardAccessEnabled
        if nativeFocus {
            sendKeyStroke(to: window, characters: " ", keyCode: 49)
        } else {
            // The explicit interaction surface consumes all phases and owns
            // activation on release; repeated keyDown must never activate.
            sendKeyStroke(to: window, characters: " ", keyCode: 49, types: [.keyDown])
            sendKeyStroke(to: window, characters: " ", keyCode: 49, types: [.keyDown], isRepeat: true)
            RunLoop.main.run(until: Date().addingTimeInterval(0.1))
            XCTAssertTrue(controller.activatedCards.isEmpty, "Space down/repeat must not activate")
            sendKeyStroke(to: window, characters: " ", keyCode: 49, types: [.keyUp])
        }
        XCTAssertTrue(
            pumpRunLoopUntil { controller.activatedCards == ["coinbase"] },
            "Expected one Space keyboard activation on the focused platform card"
        )
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        XCTAssertEqual(controller.activatedCards, ["coinbase"])

        if !nativeFocus {
            // Return is an explicit shortcut on the fallback surface. Under
            // full keyboard access the native Button keeps AppKit's own semantics.
            sendKeyStroke(to: window, characters: "\r", keyCode: 36, types: [.keyDown])
            sendKeyStroke(to: window, characters: "\r", keyCode: 36, types: [.keyDown], isRepeat: true)
            RunLoop.main.run(until: Date().addingTimeInterval(0.1))
            XCTAssertEqual(controller.activatedCards, ["coinbase"], "Return down/repeat must not activate")
            sendKeyStroke(to: window, characters: "\r", keyCode: 36, types: [.keyUp])
            XCTAssertTrue(
                pumpRunLoopUntil { controller.activatedCards == ["coinbase", "coinbase"] },
                "Expected precisely one Return activation on release"
            )
            RunLoop.main.run(until: Date().addingTimeInterval(0.1))
            XCTAssertEqual(controller.activatedCards, ["coinbase", "coinbase"])
        }

        // A single Shift-Tab must return to the previous card, not to a second
        // focus target attached to the same button.
        sendKeyStroke(to: window, characters: "\u{19}", keyCode: 48, modifiers: [.shift], ignoringModifiers: "\t")
        XCTAssertTrue(
            pumpRunLoopUntil { controller.focusedPlatformCard == "robinhood" },
            "Expected one native Shift-Tab to return outer focus to Robinhood" +
            " (focusedPlatformCard=\(String(describing: controller.focusedPlatformCard)))"
        )
        XCTAssertTrue(
            pumpRunLoopUntil {
                controller.ringOpacity["robinhood"] == 1
                    && controller.ringOpacity["coinbase"] == 0
            },
            "Expected the focus ring to move back with native Shift-Tab " +
            "(focusedPlatformCard=\(String(describing: controller.focusedPlatformCard)), " +
            "ringOpacity=\(controller.ringOpacity), labelIsFocused=\(controller.labelIsFocused))"
        )
        XCTAssertEqual(controller.focusedPlatformCard, "robinhood")
        XCTAssertEqual(controller.ringOpacity["robinhood"], 1)
        XCTAssertEqual(controller.ringOpacity["coinbase"], 0)
    }

    @MainActor
    func testPlatformFocusRestorationWaitsForDelayedCardMount() {
        let controller = PlatformFocusHarnessController()
        let host = NSHostingView(rootView: PlatformFocusHarnessView(controller: controller))
        let window = KeyableFocusTestWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1024, height: 768),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.contentView = host
        window.autorecalculatesKeyViewLoop = true
        window.makeKeyAndOrderFront(nil)
        window.layoutIfNeeded()
        defer {
            window.orderOut(nil)
            window.contentView = nil
        }

        // An async rename can update the card list after the editor exits.
        // Verify the focus state and styled ring through that mount gap,
        // independently of native key-event delivery in the first test.
        controller.robinhoodCardAvailable = false
        controller.editingPlatform = "robinhood"
        XCTAssertTrue(pumpRunLoopUntil { controller.isRenameFieldFocused })
        controller.focusReturnPlatform = "robinhood"
        controller.editingPlatform = nil
        XCTAssertTrue(pumpRunLoopUntil { !controller.isRenameFieldFocused })
        XCTAssertEqual(controller.focusReturnPlatform, "robinhood")
        XCTAssertNotEqual(controller.focusedPlatformCard, "robinhood")
        controller.robinhoodCardAvailable = true
        XCTAssertTrue(
            pumpRunLoopUntil {
                controller.focusedPlatformCard == "robinhood"
                    && controller.ringOpacity["robinhood"] == 1
                    && controller.ringOpacity["coinbase"] == 0
                    && controller.focusReturnPlatform == nil
            },
            "Expected the pending restoration to be consumed by the newly mounted card"
        )
    }

    @MainActor
    func testPlatformFocusRestorationDoesNotStealAlternativeCardFocus() {
        let controller = PlatformFocusHarnessController()
        let host = NSHostingView(rootView: PlatformFocusHarnessView(controller: controller))
        let window = KeyableFocusTestWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1024, height: 768),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.contentView = host
        window.autorecalculatesKeyViewLoop = true
        window.makeKeyAndOrderFront(nil)
        window.layoutIfNeeded()
        defer {
            window.orderOut(nil)
            window.contentView = nil
        }

        controller.robinhoodCardAvailable = false
        controller.editingPlatform = "robinhood"
        XCTAssertTrue(pumpRunLoopUntil { controller.isRenameFieldFocused })
        controller.focusReturnPlatform = "robinhood"
        controller.editingPlatform = nil
        XCTAssertTrue(pumpRunLoopUntil { !controller.isRenameFieldFocused })
        XCTAssertEqual(controller.focusReturnPlatform, "robinhood", "Nil focus during dismissal must retain the request")
        XCTAssertFalse(controller.mountedCards.contains("robinhood"))

        // An actual alternative card focus, without delivering a native key
        // event (the existing keyboard regression covers that path).
        controller.requestedCardFocus = "coinbase"
        XCTAssertTrue(
            pumpRunLoopUntil {
                controller.focusedPlatformCard == "coinbase"
                    && controller.ringOpacity["coinbase"] == 1
                    && controller.focusReturnPlatform == nil
            },
            "Focusing another card must retire the pending return request"
        )
        controller.robinhoodCardAvailable = true
        XCTAssertTrue(
            pumpRunLoopUntil {
                controller.mountedCards.contains("robinhood")
                    && controller.ringOpacity["robinhood"] == 0
            },
            "The originally requested card must actually mount without regaining focus"
        )
        XCTAssertEqual(controller.focusedPlatformCard, "coinbase")
        XCTAssertEqual(controller.ringOpacity["coinbase"], 1)
        XCTAssertNil(controller.focusReturnPlatform)
    }

    @MainActor
    private func sendKeyStroke(
        to window: NSWindow,
        characters: String,
        keyCode: UInt16,
        modifiers: NSEvent.ModifierFlags = [],
        ignoringModifiers: String? = nil,
        types: [NSEvent.EventType] = [.keyDown, .keyUp],
        isRepeat: Bool = false
    ) {
        for type in types {
            guard let event = NSEvent.keyEvent(
                with: type,
                location: .zero,
                modifierFlags: modifiers,
                timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber,
                context: nil,
                characters: characters,
                charactersIgnoringModifiers: ignoringModifiers ?? characters,
                isARepeat: isRepeat,
                keyCode: keyCode
            ) else {
                XCTFail("Could not create native keyboard event")
                return
            }
            window.sendEvent(event)
        }
    }
}
#endif
