# EscapeMint Swift

> **For human contributors:** this file is a project brief for the Claude Code AI assistant. See [README.md](README.md) and [CONTRIBUTING.md](CONTRIBUTING.md) for the public-facing docs. The content below is useful background regardless of whether you're using AI tooling.

Native SwiftUI port of the EscapeMint web app (`../EscapeMint/`). Portfolio management and DCA tracking for iOS, iPadOS, and macOS.

## Context

This app started as a feature-parity port of the web app (`../EscapeMint/`), but **the Swift app is now the primary implementation** — the web app is somewhat out of date. The web app remains useful as a behavioral reference for ported engine logic (run `npm run dev` in `../EscapeMint/` and compare at `http://localhost:5551/`), but when its behavior conflicts with what makes sense here, prefer the better design rather than strict parity.

### What We Port

All computation, visualization, and data management features from the web app:
- Fund engine (DCA recommendations, APY calculations, share tracking, liquidation detection)
- Dashboard with aggregate metrics, pie charts, time series
- Fund detail with 4 chart types, entries table, recommendations
- Backtest with allocation sliders, historical simulation, 13-step intro guide
- Audit trail, platforms management
- Import/export (backup JSON and TSV+JSON directory formats)
- Test data loading

### What We Don't Port

The web app uses Playwright browser automation to import data directly from platforms (Coinbase, Robinhood, etc.). **We do not port this.** Native iOS/macOS cannot run headless browsers.

**Import strategy**: Users who want to import from platforms should use the web app to perform the import, then export a backup JSON from the web app and import that backup into this native app. The Settings view should make this workflow clear.

## Tech Stack

- Swift 6.0, SwiftUI, Swift Charts
- iOS 17.0+ / macOS 14.0+
- XcodeGen `2.46.0` (`project.yml` is source of truth; regenerate and commit `EscapeMint.xcodeproj` using the CI-pinned version in `.github/actions/setup-xcodegen/action.yml`)
- File-based storage (TSV + JSON) — same format as web app for portability
- Actor-based `FundStore` for thread-safe file I/O
- iCloud Documents for cross-device sync (with local fallback)
- Bundle ID: `net.shadowpuppet.EscapeMint`

## Build Commands

```bash
xcodegen generate
git diff --exit-code EscapeMint.xcodeproj   # CI fails if generated project differs from git
xcodebuild build -project EscapeMint.xcodeproj -scheme EscapeMint_iOS \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro' \
  -configuration Debug CODE_SIGNING_ALLOWED=NO -quiet
xcodebuild build -project EscapeMint.xcodeproj -scheme EscapeMint_macOS \
  -destination 'platform=macOS' -configuration Debug CODE_SIGNING_ALLOWED=NO -quiet
# Compile all iOS test targets (including EscapeMintUITests), matching CI
xcodebuild build-for-testing -project EscapeMint.xcodeproj -scheme EscapeMint_iOS \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro' \
  -configuration Debug CODE_SIGNING_ALLOWED=NO -quiet
# Run iOS unit tests only (skips screenshot-only EscapeMintUITests)
xcodebuild test -project EscapeMint.xcodeproj -scheme EscapeMint_iOS \
  -only-testing:EscapeMintTests_iOS \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro' \
  -configuration Debug CODE_SIGNING_ALLOWED=NO -quiet
# Run macOS unit tests
xcodebuild test -project EscapeMint.xcodeproj -scheme EscapeMint_macOS \
  -only-testing:EscapeMintTests_macOS \
  -destination 'platform=macOS' -configuration Debug CODE_SIGNING_ALLOWED=NO -quiet
./deploy.sh --help                    # Show all deploy flags and usage
./deploy.sh                           # TestFlight deploy (iOS + macOS; enforces XcodeGen 2.46.0, runs unit tests, tags v<version>-b<build>)
./deploy.sh --macos                   # macOS-only deploy (runs EscapeMintTests_macOS + ~/Documents/funds isolation check)
./deploy.sh --ios                     # iOS-only deploy (runs EscapeMintTests_iOS unit tests)
./deploy.sh --allow-dirty             # Override clean git working tree check (logs dirty entry, skips git tag)
./deploy.sh --allow-xcodegen-mismatch # Downgrade XcodeGen 2.46.0 mismatch to warning (pre-commit hook may still fail commit)
./deploy.sh --skip-tests              # Skip pre-deploy tests
git push --follow-tags    # Push build-bump commit and annotated release tag
```

## Lint & Pre-commit Commands

Install once: `brew install pre-commit swiftlint shellcheck actionlint xcodegen && pre-commit install`

CI-pinned tool versions: SwiftLint `0.65.1`, XcodeGen `2.46.0`, ShellCheck `0.12.0`, actionlint `1.7.12`. Both local `pre-commit` hooks and GitHub Actions CI run through `./scripts/lint.sh`:

```bash
pre-commit run --all-files
# Or run the shared CI/local runner directly:
./scripts/lint.sh all
./scripts/lint.sh shellcheck
./scripts/lint.sh actionlint
./scripts/lint.sh swiftlint
./scripts/lint.sh xcodegen
# Run shell script regression tests (also run in CI lint job):
./scripts/test_lint_xcodegen.sh
./scripts/test_deploy_preflight.sh
```

## Architecture

- **Engine** (`EscapeMint/Engine/`): Pure functions, no side effects. Ported from TypeScript.
- **Models** (`EscapeMint/Models/`): `FundTypes.swift` (all data types), `FundTypeConfig.swift` (defaults per fund type)
- **Storage** (`EscapeMint/Storage/FundStore.swift`): Actor-based TSV/JSON file I/O
- **Views** (`EscapeMint/Views/`): Platform-adaptive — `NavigationSplitView` on macOS, `TabView` on iOS
- **Theme** (`EscapeMint/Theme/Theme.swift`): Adaptive colors for light/dark mode

## Data Format

Funds stored as paired files in `Documents/funds/`:
- `{platform}-{ticker}.json` — fund config (platform, ticker, DCA params, margins, etc.)
- `{platform}-{ticker}.tsv` — entries with 22 standard columns (date, value, cash, action, shares, dividends, margins, etc.) and an optional trailing `formulas` column. Its JSON maps field names to input expressions. Numeric columns remain authoritative.

Backup JSON format: `{ "version", "backup_date", "exported", "funds", "platforms", "totals_snapshot", "scrape_archives" }` — single-file export of all funds. Decoding tolerates the older `{ version, exported }` shape; the importer ignores test platforms (names starting or ending with `test`, or starting with `demo`).

## Key Conventions

- Engine functions are pure — no state mutation, no I/O
- Test/demo funds use platforms prefixed with "test" (coinbasetest, robinhoodtest) and are filtered on import
- Navigation uses `NotificationCenter` posts (selectFund, fundsDidChange, etc.)
- Platform-specific code guarded with `#if os(macOS)` / `#if os(iOS)`
- `FundSummary` pre-computes state + metrics to avoid redundant computation across views

## Git Workflow

After completing a significant feature or enhancement:
1. Run `/simplify` to review changed code for reuse, quality, and efficiency — fix any issues found
2. Commit and push to the default branch

## References

- Web app (reference impl): `../EscapeMint/`
- Archived native attempt: `../EscapeMint-App-Archive/`
- React Native attempt: `../EscapeMint-App/`
- Planned work and known issues: GitHub Issues (label `plan`). `PLAN.md` is a historical record.
