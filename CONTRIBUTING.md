# Contributing

Thanks for your interest in EscapeMint. This is a small, personal-finance-focused project — contributions are welcome, especially around open issues labelled `plan` or `good first issue`.

## Before you start

- Check [GitHub Issues](https://github.com/atomantic/EscapeMint-Swift/issues) — open issues labelled `plan` cover current known bugs, missing tests, and planned work. Picking a `good first issue` is the fastest path to a merged PR.
- For a non-trivial change, open an issue first to discuss the approach.

## Setup

```bash
brew install xcodegen
git clone https://github.com/atomantic/EscapeMint-Swift.git
cd EscapeMint-Swift
xcodegen generate
open EscapeMint.xcodeproj
```

`project.yml` is the source of truth for the Xcode project, and `EscapeMint.xcodeproj` is committed to git. Whenever you change `project.yml` or add, remove, or move source files, run `xcodegen generate` using the CI-pinned XcodeGen version (`2.46.0`, see `.github/actions/setup-xcodegen/action.yml`) and commit the updated `EscapeMint.xcodeproj` files. CI runs `xcodegen generate` and fails if `git diff --exit-code EscapeMint.xcodeproj` or `git status --porcelain EscapeMint.xcodeproj` reports any drift (using a different local XcodeGen version can also introduce formatting diffs).

If you're signing for a real device, open `EscapeMint.xcodeproj` in Xcode and change the Team under *Signing & Capabilities* to your own Apple Developer team. The team ID in `project.yml` is the upstream maintainer's and is there to make local builds "just work" for them — automatic signing will override it for you.

## Tests

All tests must pass before a PR is mergeable. Run locally:

```bash
xcodebuild test \
  -project EscapeMint.xcodeproj \
  -scheme EscapeMint_macOS \
  -destination 'platform=macOS' \
  CODE_SIGNING_ALLOWED=NO
```

CI runs the macOS test suite and compiles the iOS app and tests on every PR, then runs the iOS test suite on `main` after merging, with `SWIFT_TREAT_WARNINGS_AS_ERRORS: YES` enabled in `project.yml`.

## Linting & Pre-commit

Install the local lint tools and git hooks (matches the CI `lint` and XcodeGen checks):

```bash
brew install pre-commit swiftlint shellcheck actionlint xcodegen
pre-commit install
```

CI pins SwiftLint `0.65.1`, XcodeGen `2.46.0`, ShellCheck `0.12.0`, and actionlint `1.7.12`. Both local `pre-commit` hooks (`shellcheck`, `actionlint`, `swiftlint`, and `xcodegen`) and GitHub Actions CI invoke the shared `./scripts/lint.sh` runner.

Run all checks via `pre-commit` or directly with `./scripts/lint.sh`:

```bash
pre-commit run --all-files
./scripts/lint.sh all
```

Or run individual checks:

```bash
./scripts/lint.sh shellcheck   # Lint all tracked *.sh files with shellcheck -S style
./scripts/lint.sh actionlint   # Lint .github/workflows with actionlint -shellcheck
./scripts/lint.sh swiftlint    # Run swiftlint lint --strict + nonisolated(unsafe) check
./scripts/lint.sh xcodegen     # Verify XcodeGen 2.46.0, regenerate, and check EscapeMint.xcodeproj drift
```

## Releases

TestFlight builds are cut locally by the maintainer with `./deploy.sh` (see the header of that script for flags; `--skip-tests` skips the test run). It needs a `.env` with App Store Connect API credentials and a Mac whose keychain already holds the team's signing certificate. There is no CI release workflow — pushing a `v*` tag does not deploy anything.

## Code style

- Swift 6.0, strict concurrency on. `nonisolated(unsafe)` should be justified in a comment.
- Functional-style preferred over classes where it makes sense. Engine code is pure.
- Follow existing patterns — e.g. new `@AppStorage` keys go in `AppStorageKeys.swift`, not stringly-typed.
- No new third-party dependencies without discussion. The project deliberately owns its code to reduce supply-chain surface.
- Don't commit `.env`, signing keys, App Store Connect credentials, or real user portfolio data.

## Commits & PRs

- Write clear commit messages — "fix: silent data loss on iCloud sync race" beats "fix bug".
- One logical change per PR. Split out refactors from behavior changes.
- Open or comment on an issue when you discover a finding, and reference it in your PR.

## Reporting bugs

Open an issue with:
- Platform (iOS / iPadOS / macOS) and version
- Steps to reproduce (be specific about which fund type / action)
- What you expected vs. what happened
- Logs if you have them (`Console.app` → filter by `net.shadowpuppet.EscapeMint`)

## Security issues

For anything involving potential data leakage, credential handling, or user-data exposure, please email the maintainer directly rather than opening a public issue.
