# Release to TestFlight

Build, archive, and upload to TestFlight locally.

## Instructions

1. **Pre-flight checks**:
   - `deploy.sh` enforces a clean git working tree (pass `--allow-dirty` to override), validates required `.env` credentials (non-empty and non-placeholder), verifies `xcodegen`, `xcodebuild`, `xcrun`, and `shasum` are on `PATH`, and requires pinned `xcodegen` `2.46.0` (pass `--allow-xcodegen-mismatch` to downgrade to a warning; note that the `.pre-commit-config.yaml` `xcodegen` hook may still fail `git commit`) before bumping `CURRENT_PROJECT_VERSION`
   - If there are uncommitted changes, ask the user to commit first (or explicitly confirm using `--allow-dirty`)

2. **Run the deploy script**:
   - Execute `./deploy.sh` from the project root (run `./deploy.sh --help` for all supported flags)
   - By default this builds BOTH iOS and macOS so their build numbers stay in sync. Pass `--ios`, `--macos`, or `--all` to control target platforms
   - Supported flags: `--ios`, `--macos`, `--all`, `--skip-tests`, `--no-bump`, `--allow-dirty`, `--allow-xcodegen-mismatch`, `-h`/`--help` (unknown flags fail immediately)
   - Per-platform unit tests run automatically before archiving: `EscapeMintTests_iOS` (skipping `EscapeMintUITests`) on an iPhone simulator when deploying iOS, and `EscapeMintTests_macOS` (with a `~/Documents/funds` isolation check) when deploying macOS
   - If tests already passed in this session, the user may want `./deploy.sh --skip-tests`

3. **Monitor the upload**:
   - Watch for "UPLOAD SUCCEEDED" in the output
   - If you see "Checksums do not match" errors, the upload is retrying due to network issues — wait or suggest the user retry later
   - If you see "UPLOAD FAILED", check the error message for validation issues (missing Info.plist keys, etc.)

4. **Post-upload**:
   - The deploy script records SHA-256 checksums for uploaded `.ipa`/`.pkg` binaries in `.release-checksums.log` (gitignored), auto-commits the build number bump, and creates an annotated git tag `v<MARKETING_VERSION>-b<NEW_BUILD>`
   - Push the build number bump and release tag: `git push --follow-tags`
   - Inform the user the build should appear in TestFlight within 5-10 minutes

5. **If deploy.sh doesn't exist or .env is missing**:
   - Create `.env` from `.env.example` and fill in your own values
   - Point `APPSTORE_API_PRIVATE_KEY_PATH` at your own `AuthKey_<KEY_ID>.p8` file
   - See the `ios-app-store-connect-setup` skill for full setup details
