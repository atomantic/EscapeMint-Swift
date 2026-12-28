#!/usr/bin/env bash
# Disposable-git regression tests for `deploy.sh` pre-flight and iOS test scoping.
# Verifies that:
#   - `--help` documents `--allow-xcodegen-mismatch` and `EscapeMintTests_iOS`
#   - mismatched `xcodegen` exits 1 before bumping `project.yml` or running `xcodegen generate`
#   - `--allow-xcodegen-mismatch` warns (including pre-commit hook caveat) and continues past pre-flight
#   - pinned `xcodegen` runs iOS tests with `-only-testing:EscapeMintTests_iOS`
#   - `--skip-tests` skips `xcodebuild test`

set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/test-deploy-preflight.XXXXXX")"
trap 'rm -rf "$TMP_DIR"' EXIT

MOCK_BIN="${TMP_DIR}/bin"
MOCK_HOME="${TMP_DIR}/home"
CALL_LOG="${TMP_DIR}/calls.log"
mkdir -p "$MOCK_BIN" "$MOCK_HOME"

cat <<'EOF' > "${MOCK_BIN}/xcodegen"
#!/usr/bin/env bash
set -euo pipefail

if [ "${1:-}" = "--version" ]; then
  echo "Version: ${MOCK_XCODEGEN_VERSION:-2.46.0}"
  exit 0
fi

if [ "${1:-}" = "generate" ]; then
  echo "xcodegen generate" >> "${MOCK_CALL_LOG}"
  exit 0
fi

echo "unexpected mock xcodegen args: $*" >&2
exit 2
EOF
chmod +x "${MOCK_BIN}/xcodegen"

cat <<'EOF' > "${MOCK_BIN}/xcodebuild"
#!/usr/bin/env bash
set -euo pipefail

if [ "${1:-}" = "-project" ] && [ "${3:-}" = "-list" ]; then
  cat <<'SCHEMES'
Information about project "EscapeMint":
    Schemes:
        EscapeMint_iOS
        EscapeMint_macOS
SCHEMES
  exit 0
fi

echo "xcodebuild $*" >> "${MOCK_CALL_LOG}"

if [ "${1:-}" = "test" ]; then
  exit 0
fi

if [ "${1:-}" = "archive" ]; then
  # Stop cleanly once archiving starts — pre-flight, xcodegen, and tests are done.
  exit 42
fi

echo "unexpected mock xcodebuild args: $*" >&2
exit 2
EOF
chmod +x "${MOCK_BIN}/xcodebuild"

cat <<'EOF' > "${MOCK_BIN}/xcrun"
#!/usr/bin/env bash
set -euo pipefail

if [ "${1:-}" = "simctl" ] && [ "${2:-}" = "list" ]; then
  cat <<'JSON'
{
  "devices": {
    "com.apple.CoreSimulator.SimRuntime.iOS-18-0": [
      {
        "name": "iPhone 17 Pro",
        "udid": "11111111-2222-3333-4444-555555555555",
        "isAvailable": true
      }
    ]
  }
}
JSON
  exit 0
fi

echo "xcrun $*" >> "${MOCK_CALL_LOG}"
exit 0
EOF
chmod +x "${MOCK_BIN}/xcrun"

cat <<'EOF' > "${MOCK_BIN}/shasum"
#!/usr/bin/env bash
set -euo pipefail
echo "0000000000000000000000000000000000000000000000000000000000000000  ${*: -1}"
EOF
chmod +x "${MOCK_BIN}/shasum"

TEST_REPO="${TMP_DIR}/repo"
mkdir -p "${TEST_REPO}"
cp "${REPO_ROOT}/deploy.sh" "${TEST_REPO}/deploy.sh"
chmod +x "${TEST_REPO}/deploy.sh"

cat <<'EOF' > "${TEST_REPO}/.gitignore"
.env
*.p8
build/
EOF

cat <<'EOF' > "${TEST_REPO}/project.yml"
name: EscapeMint
settings:
  base:
    MARKETING_VERSION: "1.2.3"
    CURRENT_PROJECT_VERSION: 100
EOF

KEY_FILE="${TEST_REPO}/AuthKey_TESTKEY123.p8"
echo "MOCK KEY" > "$KEY_FILE"

cat <<EOF > "${TEST_REPO}/.env"
TEAM_ID=TEAM123456
APPSTORE_API_KEY_ID=TESTKEY123
APPSTORE_ISSUER_ID=00000000-0000-0000-0000-000000000000
APPSTORE_API_PRIVATE_KEY_PATH=${KEY_FILE}
EOF

git -C "$TEST_REPO" init -q
git -C "$TEST_REPO" config user.name "Test User"
git -C "$TEST_REPO" config user.email "test@example.com"
git -C "$TEST_REPO" config commit.gpgsign false
git -C "$TEST_REPO" add deploy.sh .gitignore project.yml
git -C "$TEST_REPO" commit -q -m "Initial commit"

run_deploy() {
  local xcodegen_version="$1"
  shift
  : > "$CALL_LOG"
  (
    cd "$TEST_REPO"
    HOME="$MOCK_HOME" \
      PATH="${MOCK_BIN}:${PATH}" \
      MOCK_XCODEGEN_VERSION="$xcodegen_version" \
      MOCK_CALL_LOG="$CALL_LOG" \
      ./deploy.sh "$@"
  )
}

assert_contains() {
  local label="$1"
  local haystack="$2"
  local needle="$3"
  case "$haystack" in
    *"$needle"*) ;;
    *)
      echo "FAIL: ${label} (missing '${needle}')" >&2
      printf '%s\n' "$haystack" >&2
      exit 1
      ;;
  esac
}

assert_not_contains() {
  local label="$1"
  local haystack="$2"
  local needle="$3"
  case "$haystack" in
    *"$needle"*)
      echo "FAIL: ${label} (unexpectedly contained '${needle}')" >&2
      printf '%s\n' "$haystack" >&2
      exit 1
      ;;
    *) ;;
  esac
}

# 1. --help exits 0 and documents --allow-xcodegen-mismatch and EscapeMintTests_iOS.
help_output="$(run_deploy "2.46.0" --help 2>&1)"
assert_contains "--help documents override flag" "$help_output" "--allow-xcodegen-mismatch"
assert_contains "--help documents EscapeMintTests_iOS" "$help_output" "EscapeMintTests_iOS"
echo "PASS: --help documents --allow-xcodegen-mismatch and EscapeMintTests_iOS"

# 2. Mismatched xcodegen exits 1 before bumping project.yml or running xcodegen generate.
set +e
mismatch_output="$(run_deploy "2.45.0" --ios 2>&1)"
mismatch_status=$?
set -e
if [ "$mismatch_status" -ne 1 ]; then
  echo "FAIL: mismatched xcodegen expected exit 1, got ${mismatch_status}" >&2
  printf '%s\n' "$mismatch_output" >&2
  exit 1
fi
assert_contains "mismatch error message" "$mismatch_output" "XcodeGen version mismatch"
assert_contains "mismatch suggests override flag" "$mismatch_output" "--allow-xcodegen-mismatch"
if ! grep -q "CURRENT_PROJECT_VERSION: 100" "${TEST_REPO}/project.yml"; then
  echo "FAIL: project.yml was modified despite pre-flight XcodeGen mismatch" >&2
  cat "${TEST_REPO}/project.yml" >&2
  exit 1
fi
if [ -s "$CALL_LOG" ]; then
  echo "FAIL: tools were invoked after pre-flight XcodeGen mismatch" >&2
  cat "$CALL_LOG" >&2
  exit 1
fi
echo "PASS: mismatched xcodegen exits 1 before bumping project.yml"

# 3. --allow-xcodegen-mismatch downgrades to warning (noting pre-commit hook) and continues past pre-flight.
set +e
override_output="$(run_deploy "2.45.0" --allow-xcodegen-mismatch --no-bump --ios --skip-tests 2>&1)"
override_status=$?
set -e
if [ "$override_status" -ne 42 ]; then
  echo "FAIL: --allow-xcodegen-mismatch expected sentinel archive exit 42, got ${override_status}" >&2
  printf '%s\n' "$override_output" >&2
  exit 1
fi
assert_contains "override warns on mismatch" "$override_output" "XcodeGen version mismatch"
assert_contains "override warns about pre-commit hook" "$override_output" "pre-commit"
override_calls="$(cat "$CALL_LOG")"
assert_contains "override runs xcodegen generate" "$override_calls" "xcodegen generate"
assert_not_contains "override with --skip-tests skips xcodebuild test" "$override_calls" "xcodebuild test"
assert_contains "override reaches archive step" "$override_calls" "xcodebuild archive"
echo "PASS: --allow-xcodegen-mismatch warns and continues past pre-flight"

# 4. Pinned xcodegen 2.46.0 passes pre-flight and runs iOS unit tests with -only-testing:EscapeMintTests_iOS.
set +e
pinned_output="$(run_deploy "2.46.0" --no-bump --ios 2>&1)"
pinned_status=$?
set -e
if [ "$pinned_status" -ne 42 ]; then
  echo "FAIL: pinned xcodegen expected sentinel archive exit 42, got ${pinned_status}" >&2
  printf '%s\n' "$pinned_output" >&2
  exit 1
fi
assert_not_contains "pinned xcodegen has no mismatch warning" "$pinned_output" "XcodeGen version mismatch"
pinned_calls="$(cat "$CALL_LOG")"
assert_contains "pinned runs xcodegen generate" "$pinned_calls" "xcodegen generate"
assert_contains "iOS tests scope to EscapeMintTests_iOS" "$pinned_calls" "xcodebuild test -project EscapeMint.xcodeproj -scheme EscapeMint_iOS -only-testing:EscapeMintTests_iOS"
assert_contains "pinned reaches archive step" "$pinned_calls" "xcodebuild archive"
echo "PASS: pinned xcodegen runs iOS tests with -only-testing:EscapeMintTests_iOS"

# 5. --skip-tests skips xcodebuild test (including -only-testing:EscapeMintTests_iOS).
set +e
skip_output="$(run_deploy "2.46.0" --no-bump --ios --skip-tests 2>&1)"
skip_status=$?
set -e
if [ "$skip_status" -ne 42 ]; then
  echo "FAIL: --skip-tests expected sentinel archive exit 42, got ${skip_status}" >&2
  printf '%s\n' "$skip_output" >&2
  exit 1
fi
skip_calls="$(cat "$CALL_LOG")"
assert_not_contains "--skip-tests omits xcodebuild test" "$skip_calls" "xcodebuild test"
assert_contains "--skip-tests reaches archive step" "$skip_calls" "xcodebuild archive"
echo "PASS: --skip-tests skips EscapeMintTests_iOS test execution"

echo "All deploy.sh pre-flight regression tests passed."
