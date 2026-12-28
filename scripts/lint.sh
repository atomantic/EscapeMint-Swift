#!/usr/bin/env bash
# Shared lint and project-sync runner used by local pre-commit hooks and CI.
# Usage: ./scripts/lint.sh <shellcheck|actionlint|swiftlint|xcodegen|all>

set -euo pipefail

readonly SHELLCHECK_VERSION="0.12.0"
readonly ACTIONLINT_VERSION="1.7.12"
readonly SWIFTLINT_VERSION="0.65.1"
readonly XCODEGEN_VERSION="2.46.0"

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$REPO_ROOT"

usage() {
  cat <<'EOF'
Usage: ./scripts/lint.sh <command>

Commands:
  shellcheck  Lint all tracked *.sh scripts with shellcheck -S style
  actionlint  Lint GitHub Actions workflows with actionlint and -shellcheck
  swiftlint   Run SwiftLint (--strict) and check nonisolated(unsafe) justifications
  xcodegen    Verify XcodeGen 2.46.0, run xcodegen generate, and check project drift
  all         Run all of the above checks in order
EOF
}

require_tool() {
  local tool="$1"
  local expected_version="$2"
  local install_cmd="$3"

  if ! command -v "$tool" >/dev/null 2>&1; then
    echo "error: '${tool}' is not installed (expected version ${expected_version})." >&2
    echo "Install with: ${install_cmd}" >&2
    return 1
  fi
}

warn_if_version_mismatch() {
  local tool="$1"
  local actual_version="$2"
  local expected_version="$3"

  if [ -n "$actual_version" ] && [ "$actual_version" != "$expected_version" ]; then
    echo "warning: '${tool}' version is ${actual_version}, CI is pinned to ${expected_version}." >&2
  fi
}

get_shellcheck_version() {
  shellcheck --version | awk '/^version:/ { print $2; exit }'
}

get_actionlint_version() {
  actionlint -version | head -n 1
}

get_swiftlint_version() {
  swiftlint version | head -n 1
}

get_xcodegen_version() {
  xcodegen --version | awk '{ print $NF; exit }'
}

run_shellcheck() {
  require_tool "shellcheck" "$SHELLCHECK_VERSION" "brew install shellcheck"
  warn_if_version_mismatch "shellcheck" "$(get_shellcheck_version)" "$SHELLCHECK_VERSION"

  local scripts=()
  local script
  while IFS= read -r -d '' script; do
    scripts+=("$script")
  done < <(git ls-files -z '*.sh')

  if [ "${#scripts[@]}" -eq 0 ]; then
    echo "No tracked shell scripts found."
    return 0
  fi

  shellcheck -S style "${scripts[@]}"
}

run_actionlint() {
  require_tool "actionlint" "$ACTIONLINT_VERSION" "brew install actionlint"
  require_tool "shellcheck" "$SHELLCHECK_VERSION" "brew install shellcheck"
  warn_if_version_mismatch "actionlint" "$(get_actionlint_version)" "$ACTIONLINT_VERSION"
  warn_if_version_mismatch "shellcheck" "$(get_shellcheck_version)" "$SHELLCHECK_VERSION"

  local shellcheck_bin
  shellcheck_bin="$(command -v shellcheck)"
  actionlint -shellcheck="$shellcheck_bin"
}

run_swiftlint() {
  require_tool "swiftlint" "$SWIFTLINT_VERSION" "brew install swiftlint"
  require_tool "python3" "3.x" "brew install python3"
  warn_if_version_mismatch "swiftlint" "$(get_swiftlint_version)" "$SWIFTLINT_VERSION"

  swiftlint lint --strict
  python3 "${REPO_ROOT}/scripts/check_nonisolated_unsafe.py"
}

run_xcodegen() {
  local xcodegen_install="brew install xcodegen (or install pinned ${XCODEGEN_VERSION} from https://github.com/yonaskolb/XcodeGen/releases/tag/${XCODEGEN_VERSION})"
  require_tool "xcodegen" "$XCODEGEN_VERSION" "$xcodegen_install"

  local actual_version
  actual_version="$(get_xcodegen_version)"
  if [ "$actual_version" != "$XCODEGEN_VERSION" ]; then
    echo "error: 'xcodegen' version mismatch: found '${actual_version}', expected '${XCODEGEN_VERSION}'." >&2
    echo "Install pinned XcodeGen ${XCODEGEN_VERSION}: ${xcodegen_install}" >&2
    return 1
  fi

  xcodegen generate

  local xcodegen_paths=(
    "EscapeMint.xcodeproj"
    "EscapeMint/App/Info.plist"
    "EscapeMintWidget/EscapeMintWidget.entitlements"
  )
  local generated_list="EscapeMint.xcodeproj, EscapeMint/App/Info.plist, and EscapeMintWidget/EscapeMintWidget.entitlements"

  local drift=0
  if ! git diff --exit-code -- "${xcodegen_paths[@]}"; then
    drift=1
  fi

  local untracked
  untracked="$(git ls-files --others --exclude-standard -- "${xcodegen_paths[@]}")"
  if [ -n "$untracked" ]; then
    echo "Untracked generated files in ${generated_list}:"
    printf '%s\n' "$untracked"
    drift=1
  fi

  if [ "$drift" -ne 0 ]; then
    if [ -n "${GITHUB_ACTIONS:-}" ]; then
      echo "::error::XcodeGen-generated files (${generated_list}) are out of sync with project.yml. Run 'xcodegen generate' (using XcodeGen ${XCODEGEN_VERSION}) and commit the updated generated files." >&2
    else
      echo "error: XcodeGen-generated files (${generated_list}) are out of sync with project.yml. Review the diff above, then stage and commit the updated generated files (generated with XcodeGen ${XCODEGEN_VERSION})." >&2
    fi
    return 1
  fi
}

main() {
  if [ "$#" -ne 1 ]; then
    usage >&2
    exit 2
  fi

  case "$1" in
    shellcheck)
      run_shellcheck
      ;;
    actionlint)
      run_actionlint
      ;;
    swiftlint)
      run_swiftlint
      ;;
    xcodegen)
      run_xcodegen
      ;;
    all)
      run_shellcheck
      run_actionlint
      run_swiftlint
      run_xcodegen
      ;;
    -h|--help)
      usage
      ;;
    *)
      echo "error: unknown command '$1'" >&2
      usage >&2
      exit 2
      ;;
  esac
}

main "$@"
