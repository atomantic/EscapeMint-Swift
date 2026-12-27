#!/usr/bin/env bash
# Disposable-git regression tests for `scripts/lint.sh xcodegen`.
# Verifies that staged generated Xcode project updates pass while unstaged
# drift and untracked generated files fail.

set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/test-lint-xcodegen.XXXXXX")"
trap 'rm -rf "$TMP_DIR"' EXIT

MOCK_BIN="${TMP_DIR}/bin"
mkdir -p "$MOCK_BIN"

cat <<'EOF' > "${MOCK_BIN}/xcodegen"
#!/usr/bin/env bash
set -euo pipefail

if [ "${1:-}" = "--version" ]; then
  echo "Version: 2.46.0"
  exit 0
fi

if [ "${1:-}" = "generate" ]; then
  mkdir -p EscapeMint.xcodeproj
  {
    echo "// Generated from project.yml and Swift sources"
    cat project.yml
    find EscapeMint -name '*.swift' | LC_ALL=C sort
  } > EscapeMint.xcodeproj/project.pbxproj

  if [ -n "${MOCK_XCODEGEN_EXTRA_FILE:-}" ]; then
    mkdir -p "$(dirname "$MOCK_XCODEGEN_EXTRA_FILE")"
    echo "<Scheme name=\"Generated\"/>" > "$MOCK_XCODEGEN_EXTRA_FILE"
  fi
  exit 0
fi

echo "unexpected mock xcodegen args: $*" >&2
exit 2
EOF
chmod +x "${MOCK_BIN}/xcodegen"

TEST_REPO="${TMP_DIR}/repo"
mkdir -p "${TEST_REPO}/scripts" "${TEST_REPO}/EscapeMint" "${TEST_REPO}/EscapeMint.xcodeproj"
cp "${REPO_ROOT}/scripts/lint.sh" "${TEST_REPO}/scripts/lint.sh"
chmod +x "${TEST_REPO}/scripts/lint.sh"

cat <<'EOF' > "${TEST_REPO}/.gitignore"
*.xcodeproj/xcuserdata/
*.xcodeproj/project.xcworkspace/xcuserdata/
EOF

cat <<'EOF' > "${TEST_REPO}/project.yml"
name: EscapeMint
version: 1
EOF

cat <<'EOF' > "${TEST_REPO}/EscapeMint/App.swift"
struct App {}
EOF

git -C "$TEST_REPO" init -q
git -C "$TEST_REPO" config user.name "Test User"
git -C "$TEST_REPO" config user.email "test@example.com"
git -C "$TEST_REPO" config commit.gpgsign false

(
  cd "$TEST_REPO"
  PATH="${MOCK_BIN}:${PATH}" xcodegen generate
)

git -C "$TEST_REPO" add .
git -C "$TEST_REPO" commit -q -m "Initial commit"

run_lint_xcodegen() {
  local extra_file="${1:-}"
  (
    cd "$TEST_REPO"
    PATH="${MOCK_BIN}:${PATH}" MOCK_XCODEGEN_EXTRA_FILE="$extra_file" ./scripts/lint.sh xcodegen
  )
}

assert_pass() {
  local label="$1"
  local extra_file="${2:-}"
  if ! output="$(run_lint_xcodegen "$extra_file" 2>&1)"; then
    echo "FAIL: ${label} (expected pass, got failure)" >&2
    printf '%s\n' "$output" >&2
    exit 1
  fi
  echo "PASS: ${label}"
}

assert_fail() {
  local label="$1"
  local expected_substring="$2"
  local extra_file="${3:-}"
  if output="$(run_lint_xcodegen "$extra_file" 2>&1)"; then
    echo "FAIL: ${label} (expected failure, got pass)" >&2
    printf '%s\n' "$output" >&2
    exit 1
  fi
  case "$output" in
    *"$expected_substring"*)
      echo "PASS: ${label}"
      ;;
    *)
      echo "FAIL: ${label} (output missing '${expected_substring}')" >&2
      printf '%s\n' "$output" >&2
      exit 1
      ;;
  esac
}

# 1. Clean repository passes.
assert_pass "clean repo passes"

# 2. Generated + staged project.pbxproj update alongside staged project.yml and Swift addition passes.
cat <<'EOF' > "${TEST_REPO}/project.yml"
name: EscapeMint
version: 2
EOF
cat <<'EOF' > "${TEST_REPO}/EscapeMint/NewFeature.swift"
struct NewFeature {}
EOF
(
  cd "$TEST_REPO"
  PATH="${MOCK_BIN}:${PATH}" xcodegen generate
)
git -C "$TEST_REPO" add project.yml EscapeMint/NewFeature.swift EscapeMint.xcodeproj/project.pbxproj
assert_pass "generated and staged modified project.pbxproj passes"

# 3. Generated + staged newly added file under EscapeMint.xcodeproj passes.
NEW_SCHEME="EscapeMint.xcodeproj/xcshareddata/xcschemes/NewScheme.xcscheme"
(
  cd "$TEST_REPO"
  PATH="${MOCK_BIN}:${PATH}" MOCK_XCODEGEN_EXTRA_FILE="$NEW_SCHEME" xcodegen generate
)
git -C "$TEST_REPO" add "$NEW_SCHEME"
assert_pass "generated and staged newly added xcodeproj file passes" "$NEW_SCHEME"

# Commit staged state to test clean failure cases next.
git -C "$TEST_REPO" commit -q -m "Add NewFeature and NewScheme"

# 4. Unstaged drift in tracked project.pbxproj fails.
cat <<'EOF' > "${TEST_REPO}/EscapeMint/UnstagedDrift.swift"
struct UnstagedDrift {}
EOF
git -C "$TEST_REPO" add EscapeMint/UnstagedDrift.swift
assert_fail "unstaged drift in project.pbxproj fails" "EscapeMint.xcodeproj is out of sync"

# Reset tracked drift before testing untracked generated file.
git -C "$TEST_REPO" reset -q --hard HEAD

# 5. Untracked generated file under EscapeMint.xcodeproj fails.
UNTRACKED_SCHEME="EscapeMint.xcodeproj/xcshareddata/xcschemes/Untracked.xcscheme"
assert_fail "untracked generated file in EscapeMint.xcodeproj fails" "$UNTRACKED_SCHEME" "$UNTRACKED_SCHEME"
rm -f "${TEST_REPO}/${UNTRACKED_SCHEME}"

# 6. Ignored xcuserdata file under EscapeMint.xcodeproj passes.
mkdir -p "${TEST_REPO}/EscapeMint.xcodeproj/xcuserdata/dev.xcuserdatad"
echo "state" > "${TEST_REPO}/EscapeMint.xcodeproj/xcuserdata/dev.xcuserdatad/UserInterfaceState.xcuserstate"
assert_pass "ignored xcuserdata file under EscapeMint.xcodeproj passes"

echo "All XcodeGen lint regression tests passed."
