#!/bin/bash
set -euo pipefail

# EscapeMint Swift - TestFlight Deploy (run locally on the maintainer's Mac)
#
# Usage: ./deploy.sh [--skip-tests] [--no-bump] [--allow-dirty] [--allow-xcodegen-mismatch] [--ios] [--macos] [--all] [-h|--help]
#
#   Default (no platform flag): every platform the project has a scheme for
#     (keeps build numbers in lockstep so App Store Connect shows the same
#     build number on every deliverable).
#   --ios                     : iOS only (runs EscapeMintTests_iOS unit tests)
#   --macos                   : macOS only (runs EscapeMintTests_macOS + ~/Documents/funds guard)
#   --all                     : iOS + macOS (equivalent to no flag)
#   --skip-tests              : skip pre-deploy unit test suites
#   --no-bump                 : do NOT auto-increment CURRENT_PROJECT_VERSION, and do NOT
#                               create the final "build: bump to build N" commit. Use when
#                               the checked-out ref already carries the final build number
#                               (e.g. re-uploading a build that failed after the bump).
#   --allow-dirty             : allow deploying with uncommitted git changes (logs dirty entry, skips git tag)
#   --allow-xcodegen-mismatch : downgrade XcodeGen 2.46.0 version mismatch from error to warning
#                               (note: pre-commit xcodegen hook may still fail on git commit)
#   -h, --help                : print this usage message and exit
#
# Uploads are serial with a 60s gap between each to avoid Apple's CDN
# rejecting concurrent uploads from the same API key ("another build is
# being processed" / 409 errors). Do not parallelize the altool calls.

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
cd "$SCRIPT_DIR"

print_usage() {
    cat <<'EOF'
Usage: ./deploy.sh [OPTIONS]

Build, test, archive, and upload EscapeMint to TestFlight locally.

Options:
  --ios                       Deploy iOS only (runs EscapeMintTests_iOS unit tests)
  --macos                     Deploy macOS only (runs EscapeMintTests_macOS + ~/Documents/funds guard)
  --all                       Deploy iOS and macOS (default when no platform flag is given)
  --skip-tests                Skip pre-deploy test execution
  --no-bump                   Do not increment CURRENT_PROJECT_VERSION or commit a bump
  --allow-dirty               Allow deploying with uncommitted changes (logs dirty entry, skips git tag)
  --allow-xcodegen-mismatch   Downgrade XcodeGen 2.46.0 version mismatch from error to warning
                              (pre-commit xcodegen hook may still fail git commit)
  -h, --help                  Show this help message and exit
EOF
}

# Parse flags first so --help and unknown flags fail/exit immediately without
# touching .env, git, or Xcode.
SKIP_TESTS=false
NO_BUMP=false
ALLOW_DIRTY=false
ALLOW_XCODEGEN_MISMATCH=false
BUILD_IOS=false
BUILD_MACOS=false
EXPLICIT_IOS=false
EXPLICIT_MACOS=false
FAN_OUT=false
for arg in "$@"; do
    case "$arg" in
        -h|--help)
            print_usage
            exit 0
            ;;
        --skip-tests)              SKIP_TESTS=true ;;
        --no-bump)                 NO_BUMP=true ;;
        --allow-dirty)             ALLOW_DIRTY=true ;;
        --allow-xcodegen-mismatch) ALLOW_XCODEGEN_MISMATCH=true ;;
        --ios)                     EXPLICIT_IOS=true ;;
        --macos)                   EXPLICIT_MACOS=true ;;
        --all)                     FAN_OUT=true ;;
        *)
            echo "❌ Unknown argument: $arg" >&2
            echo "Run ./deploy.sh --help for usage." >&2
            exit 1
            ;;
    esac
done

# Pre-flight check 1: Require a clean git working tree unless --allow-dirty is set.
WORKING_TREE_DIRTY=false
if [ -n "$(git status --porcelain)" ]; then
    if $ALLOW_DIRTY; then
        WORKING_TREE_DIRTY=true
    else
        echo "❌ Working tree has uncommitted changes. Commit/stash them first or pass --allow-dirty to override." >&2
        git status --short >&2
        exit 1
    fi
fi

# Pre-flight check 2: Load .env and validate required credentials are set and non-placeholder.
if [ -f .env ]; then
    set -a
    # shellcheck disable=SC1091
    source .env
    set +a
else
    echo "❌ .env file not found. Copy .env.example to .env and fill in values." >&2
    exit 1
fi

require_env_var() {
    local var_name="$1"
    local val="${!var_name:-}"
    if [ -z "$val" ]; then
        echo "❌ Required .env variable '$var_name' is missing or empty." >&2
        exit 1
    fi
    case "$val" in
        YOUR_*|REPLACE_*|*XXXXXXXXXX*|changeme|CHANGEME|placeholder|PLACEHOLDER)
            echo "❌ Required .env variable '$var_name' still contains a placeholder value: $val" >&2
            exit 1
            ;;
    esac
}

require_env_var TEAM_ID
require_env_var APPSTORE_API_KEY_ID
require_env_var APPSTORE_ISSUER_ID
require_env_var APPSTORE_API_PRIVATE_KEY_PATH

KEY_PATH="${APPSTORE_API_PRIVATE_KEY_PATH/#\~/$HOME}"
if [ ! -f "$KEY_PATH" ]; then
    echo "❌ API key not found at: $KEY_PATH" >&2
    exit 1
fi

# Pre-flight check 3: Verify required CLI tools are on PATH.
for required_tool in xcodegen xcodebuild xcrun shasum; do
    if ! command -v "$required_tool" >/dev/null 2>&1; then
        echo "❌ Required tool '$required_tool' not found on PATH." >&2
        exit 1
    fi
done

EXPECTED_XCODEGEN_VERSION="2.46.0"
XCODEGEN_VERSION_RAW=$(xcodegen --version 2>&1 || true)
XCODEGEN_VERSION=$(printf '%s\n' "$XCODEGEN_VERSION_RAW" | grep -Eo '[0-9]+\.[0-9]+\.[0-9]+' | head -1 || true)
if [ "$XCODEGEN_VERSION" != "$EXPECTED_XCODEGEN_VERSION" ]; then
    if $ALLOW_XCODEGEN_MISMATCH; then
        echo "⚠️  XcodeGen version mismatch: found '${XCODEGEN_VERSION:-unknown}', expected '$EXPECTED_XCODEGEN_VERSION' (.github/actions/setup-xcodegen/action.yml)." >&2
        echo "    Continuing due to --allow-xcodegen-mismatch. Generated project files may drift from CI," >&2
        echo "    and git commit may still fail if the pre-commit xcodegen hook (.pre-commit-config.yaml) is installed." >&2
    else
        echo "❌ XcodeGen version mismatch: found '${XCODEGEN_VERSION:-unknown}', expected '$EXPECTED_XCODEGEN_VERSION' (.github/actions/setup-xcodegen/action.yml)." >&2
        echo "   Install pinned XcodeGen $EXPECTED_XCODEGEN_VERSION or pass --allow-xcodegen-mismatch to override." >&2
        exit 1
    fi
fi

# altool only looks in a short list of directories for the API key (it ignores
# --authenticationKeyPath style args). Symlink into ~/.private_keys/ so it can
# find the key by its AuthKey_<id>.p8 filename.
mkdir -p ~/.private_keys
KEY_FILENAME="AuthKey_${APPSTORE_API_KEY_ID}.p8"
if [ ! -f ~/.private_keys/"$KEY_FILENAME" ]; then
    ln -sf "$KEY_PATH" ~/.private_keys/"$KEY_FILENAME"
    echo "🔑 Symlinked API key to ~/.private_keys/"
fi

PROJECT="EscapeMint.xcodeproj"
BUILD_DIR="$SCRIPT_DIR/build"
CHECKSUM_LOG="$SCRIPT_DIR/.release-checksums.log"

# Scheme names (kept at the top so cross-porting this script is a 2-line edit)
SCHEME_IOS="EscapeMint_iOS"
SCHEME_MACOS="EscapeMint_macOS"
APP_NAME="EscapeMint"                     # IPA / binary name

# Read MARKETING_VERSION from project.yml for release tagging and provenance logs.
MARKETING_VERSION=$(grep -E '^[[:space:]]*MARKETING_VERSION:' project.yml | head -1 | awk '{print $2}' | tr -d '"' | tr -d "'")
if [ -z "$MARKETING_VERSION" ]; then
    echo "❌ Could not read MARKETING_VERSION from project.yml" >&2
    exit 1
fi

# Detect which schemes actually exist in the project. This lets us:
#   - silently skip missing platforms when --all or the default is used
#   - hard-error when an explicit per-platform flag (--ios/--macos)
#     requests a scheme that doesn't exist
AVAILABLE_SCHEMES=$(xcodebuild -project "$PROJECT" -list 2>/dev/null || true)
has_scheme() { grep -qxE "[[:space:]]*$1" <<< "$AVAILABLE_SCHEMES"; }

HAS_IOS=false;   has_scheme "$SCHEME_IOS"   && HAS_IOS=true
HAS_MACOS=false; has_scheme "$SCHEME_MACOS" && HAS_MACOS=true

# No per-platform flag and no --all: fan out to every available platform.
if ! $EXPLICIT_IOS && ! $EXPLICIT_MACOS && ! $FAN_OUT; then
    FAN_OUT=true
fi

if $FAN_OUT; then
    $HAS_IOS   && BUILD_IOS=true
    $HAS_MACOS && BUILD_MACOS=true
fi

# Explicit flags: honor them, and hard-error if the scheme is missing.
if $EXPLICIT_IOS; then
    $HAS_IOS   || { echo "❌ iOS scheme '$SCHEME_IOS' not found in project";       exit 1; }
    BUILD_IOS=true
fi
if $EXPLICIT_MACOS; then
    $HAS_MACOS || { echo "❌ macOS scheme '$SCHEME_MACOS' not found in project";   exit 1; }
    BUILD_MACOS=true
fi

if ! $BUILD_IOS && ! $BUILD_MACOS; then
    echo "❌ No platforms to build — project has no recognized schemes ($SCHEME_IOS, $SCHEME_MACOS)."
    exit 1
fi

MSG="🎯 Deploying to:"
if $BUILD_IOS;   then MSG="$MSG iOS";     fi
if $BUILD_MACOS; then MSG="$MSG macOS";   fi
echo "$MSG"

# Tracked files managed by `xcodegen generate` (per project.yml) plus project.yml
# itself. Snapshotted before bumping, restored on pre-upload rollback, and staged
# together when committing the build bump.
XCODEGEN_FILES=(
    "project.yml"
    "$PROJECT/project.pbxproj"
    "$PROJECT/xcshareddata/xcschemes/${SCHEME_IOS}.xcscheme"
    "$PROJECT/xcshareddata/xcschemes/${SCHEME_MACOS}.xcscheme"
    "EscapeMint/App/Info.plist"
    "EscapeMintWidget/EscapeMintWidget.entitlements"
)

# Tracks whether we already uploaded at least one platform — used both to guard
# rollback (never revert a build number already consumed on App Store Connect)
# and to insert the 60s delay BETWEEN successful uploads.
UPLOADED_ONE=false

# Auto-increment build number. If anything fails before any platform uploads to
# TestFlight, roll back project.yml and all XcodeGen outputs to their BYTE-EXACT
# pre-bump state so we don't permanently consume an unused build number. Once any
# platform upload succeeds, rollback is skipped and recovery instructions are printed.
#
# We snapshot the files to a temp directory instead of `git checkout --`, because
# git-checkout would also discard any pre-existing uncommitted changes the operator
# may have in these files (e.g. in-progress edits to project.yml or the pbxproj).
#
# --no-bump skips both the increment and the snapshot/rollback machinery — the
# checked-out ref is then the authoritative build number.
if ! $NO_BUMP; then
    ORIG_SNAPSHOT_DIR=$(mktemp -d)
    for f in "${XCODEGEN_FILES[@]}"; do
        if [ -f "$f" ]; then
            mkdir -p "$ORIG_SNAPSHOT_DIR/$(dirname "$f")"
            cp "$f" "$ORIG_SNAPSHOT_DIR/$f"
        fi
    done

    CURRENT_BUILD=$(grep CURRENT_PROJECT_VERSION project.yml | head -1 | awk '{print $2}')
    NEW_BUILD=$((CURRENT_BUILD + 1))
    echo "📦 Build number: $CURRENT_BUILD → $NEW_BUILD"
    /usr/bin/sed -i '' "s/CURRENT_PROJECT_VERSION: ${CURRENT_BUILD}/CURRENT_PROJECT_VERSION: ${NEW_BUILD}/" project.yml

    DEPLOY_SUCCESS=false
    rollback_build_bump() {
        local f
        if [ "$DEPLOY_SUCCESS" = "false" ]; then
            if [ "$UPLOADED_ONE" = "true" ]; then
                echo "⚠️  Skipping build number rollback: at least one platform already uploaded build $NEW_BUILD to TestFlight." >&2
                echo "    To recover without consuming another build number:" >&2
                echo "      1. Commit the bumped build files:" >&2
                echo "         git add ${XCODEGEN_FILES[*]} && git commit -m \"build: bump to build $NEW_BUILD\"" >&2
                echo "      2. Re-run any failed platform with --no-bump (e.g. ./deploy.sh --macos --no-bump)" >&2
            else
                echo "↩️  Rolling back build number bump (deploy did not complete)..."
                for f in "${XCODEGEN_FILES[@]}"; do
                    if [ -f "$ORIG_SNAPSHOT_DIR/$f" ]; then
                        mkdir -p "$(dirname "$f")"
                        cp "$ORIG_SNAPSHOT_DIR/$f" "$f" 2>/dev/null || true
                    fi
                done
            fi
        fi
        if [ -n "${ORIG_SNAPSHOT_DIR:-}" ]; then
            rm -rf "$ORIG_SNAPSHOT_DIR"
        fi
    }
    trap rollback_build_bump EXIT
else
    NEW_BUILD=$(grep CURRENT_PROJECT_VERSION project.yml | head -1 | awk '{print $2}')
    echo "📦 Build number: $NEW_BUILD (--no-bump, using committed value)"
fi

echo "⚙️  Regenerating Xcode project..."
xcodegen generate

snapshot_funds_dir() {
    local funds_dir="$HOME/Documents/funds"
    if [ ! -e "$funds_dir" ]; then
        echo "ABSENT"
        return 0
    fi
    python3 - "$funds_dir" <<'PY'
import os, sys

root = sys.argv[1]
if not os.path.isdir(root):
    st = os.lstat(root)
    print(f"OTHER\t{st.st_size}\t{st.st_mtime_ns}")
    sys.exit(0)

entries = []
for dirpath, dirnames, filenames in os.walk(root):
    dirnames.sort()
    filenames.sort()
    rel_dir = os.path.relpath(dirpath, root)
    st = os.lstat(dirpath)
    entries.append(f"D\t{rel_dir}\t{st.st_mtime_ns}")
    for name in filenames:
        full = os.path.join(dirpath, name)
        rel = os.path.relpath(full, root)
        st = os.lstat(full)
        entries.append(f"F\t{rel}\t{st.st_size}\t{st.st_mtime_ns}")
print("\n".join(entries))
PY
}

if ! $SKIP_TESTS; then
    if $BUILD_IOS; then
        echo "🧪 Running iOS tests..."
        # Find a suitable iPhone simulator by UDID. Using an explicit UDID avoids the
        # "platform=iOS Simulator,name=iPhone 16,OS=latest" mismatch where xcodebuild
        # resolves 'latest' to a runtime the device isn't registered against.
        DEVICE_ID=$(xcrun simctl list devices available -j | python3 -c "
import json, sys
data = json.load(sys.stdin)
preferred = ['iPhone 17 Pro', 'iPhone 17', 'iPhone 16 Pro', 'iPhone 16', 'iPhone 15']
for name in preferred:
    for runtime, devices in data.get('devices', {}).items():
        for d in devices:
            if d['name'] == name and d.get('isAvailable', False):
                print(d['udid']); sys.exit(0)
# fallback: any available iPhone
for runtime, devices in data.get('devices', {}).items():
    for d in devices:
        if 'iPhone' in d['name'] and d.get('isAvailable', False):
            print(d['udid']); sys.exit(0)
" 2>/dev/null)
        if [ -z "$DEVICE_ID" ]; then
            echo "❌ No available iPhone simulator found for tests" >&2
            exit 1
        fi
        DESTINATION="platform=iOS Simulator,id=$DEVICE_ID"
        echo "📱 Test destination: $DESTINATION"
        xcodebuild test \
            -project "$PROJECT" \
            -scheme "$SCHEME_IOS" \
            -only-testing:EscapeMintTests_iOS \
            -destination "$DESTINATION" \
            -configuration Debug \
            CODE_SIGNING_ALLOWED=NO \
            -quiet
        echo "✅ iOS tests passed"
    fi

    if $BUILD_MACOS; then
        echo "🧪 Running macOS tests..."
        # Unsigned macOS runs fall back to ~/Documents/funds. Snapshot its state
        # before and after EscapeMintTests_macOS so a test touching production
        # storage aborts the deploy immediately.
        FUNDS_BEFORE=$(snapshot_funds_dir)
        xcodebuild test \
            -project "$PROJECT" \
            -scheme "$SCHEME_MACOS" \
            -only-testing:EscapeMintTests_macOS \
            -destination 'platform=macOS' \
            -configuration Debug \
            CODE_SIGNING_ALLOWED=NO \
            CODE_SIGNING_REQUIRED=NO \
            -quiet
        FUNDS_AFTER=$(snapshot_funds_dir)
        if [ "$FUNDS_BEFORE" != "$FUNDS_AFTER" ]; then
            echo "❌ macOS tests created or modified files in ~/Documents/funds — aborting deploy!" >&2
            exit 1
        fi
        echo "✅ macOS tests passed (~/Documents/funds untouched)"
    fi
fi

rm -rf "$BUILD_DIR"

# Write a shared export options plist. All three platforms use identical
# options (automatic signing, app-store-connect method), so one file is enough.
EXPORT_PLIST="$BUILD_DIR/exportOptions.plist"
mkdir -p "$BUILD_DIR"
cat > "$EXPORT_PLIST" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN"
  "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>method</key><string>app-store-connect</string>
  <key>teamID</key><string>$TEAM_ID</string>
  <key>signingStyle</key><string>automatic</string>
</dict>
</plist>
EOF

# altool upload verification.
#
# altool exits 0 even when an upload actually failed — the failure is buried in
# its XML-ish stdout. Must tee the output and grep for definitive failure
# banners.
#
# Do NOT grep for plain "ERROR: " — altool logs transient multipart upload
# retries as "ERROR: [ContentDelivery.Uploader...] WILL RETRY PART N" and
# "ERROR: The network connection was lost.", which are recoverable events that
# Apple's uploader retries internally. Grepping for those killed the script
# mid-recovery on good uploads. Use only Apple's terminal-failure banners:
#   - "UPLOAD FAILED"       : Apple's summary banner when all retries exhausted
#   - "Validation failed (" : server-side 4xx from App Store Connect
#   - "ERROR ITMS-"         : legacy Apple error code format
#   - "product-errors"      : Apple's structured error output
FAIL_MARKERS="UPLOAD FAILED|Validation failed \(|ERROR ITMS-|product-errors"

# Insert a 60s delay BETWEEN successful uploads (never before the first one).
inter_upload_delay() {
    if $UPLOADED_ONE; then
        echo "⏳ Waiting 60s before next upload to avoid Apple CDN contention..."
        sleep 60
    fi
}

# --- iOS Build & Upload ---
if $BUILD_IOS; then
    ARCHIVE_IOS="$BUILD_DIR/${APP_NAME}_iOS.xcarchive"
    EXPORT_IOS="$BUILD_DIR/export_ios"

    echo "📦 Archiving iOS..."
    xcodebuild archive \
        -project "$PROJECT" \
        -scheme "$SCHEME_IOS" \
        -configuration Release \
        -destination 'generic/platform=iOS' \
        -archivePath "$ARCHIVE_IOS" \
        -allowProvisioningUpdates \
        -authenticationKeyPath "$KEY_PATH" \
        -authenticationKeyID "$APPSTORE_API_KEY_ID" \
        -authenticationKeyIssuerID "$APPSTORE_ISSUER_ID" \
        -quiet
    echo "✅ iOS archive complete"

    echo "📤 Exporting iOS IPA..."
    xcodebuild -exportArchive \
        -archivePath "$ARCHIVE_IOS" \
        -exportOptionsPlist "$EXPORT_PLIST" \
        -exportPath "$EXPORT_IOS" \
        -allowProvisioningUpdates \
        -authenticationKeyPath "$KEY_PATH" \
        -authenticationKeyID "$APPSTORE_API_KEY_ID" \
        -authenticationKeyIssuerID "$APPSTORE_ISSUER_ID" \
        -quiet
    echo "✅ iOS IPA exported"

    IPA_PATH="$EXPORT_IOS/${APP_NAME}.ipa"
    if [ ! -f "$IPA_PATH" ]; then
        echo "❌ iOS IPA not found at $IPA_PATH"
        ls -la "$EXPORT_IOS/"
        exit 1
    fi

    inter_upload_delay

    # Xcode 26's supported uploader is --upload-package. The older
    # --upload-app command can fail to resolve an otherwise valid Apple ID.
    echo "🚀 Uploading iOS to TestFlight..."
    IOS_UPLOAD_LOG="$BUILD_DIR/ios_upload.log"
    set +e
    xcrun altool --upload-package \
        --file "$IPA_PATH" \
        --apiKey "$APPSTORE_API_KEY_ID" \
        --apiIssuer "$APPSTORE_ISSUER_ID" 2>&1 | tee "$IOS_UPLOAD_LOG"
    IOS_UPLOAD_STATUS=${PIPESTATUS[0]}
    set -e
    if [ "$IOS_UPLOAD_STATUS" -ne 0 ] || grep -qE "$FAIL_MARKERS" "$IOS_UPLOAD_LOG"; then
        echo "❌ iOS upload failed — see errors above"
        exit 1
    fi
    echo "✅ iOS upload complete!"
    UPLOADED_ONE=true
fi

# --- macOS Build & Upload ---
if $BUILD_MACOS; then
    ARCHIVE_MACOS="$BUILD_DIR/${APP_NAME}_macOS.xcarchive"
    EXPORT_MACOS="$BUILD_DIR/export_macos"

    echo "📦 Archiving macOS..."
    xcodebuild archive \
        -project "$PROJECT" \
        -scheme "$SCHEME_MACOS" \
        -configuration Release \
        -destination 'generic/platform=macOS' \
        -archivePath "$ARCHIVE_MACOS" \
        -allowProvisioningUpdates \
        -authenticationKeyPath "$KEY_PATH" \
        -authenticationKeyID "$APPSTORE_API_KEY_ID" \
        -authenticationKeyIssuerID "$APPSTORE_ISSUER_ID" \
        -quiet
    echo "✅ macOS archive complete"

    echo "📤 Exporting macOS pkg..."
    xcodebuild -exportArchive \
        -archivePath "$ARCHIVE_MACOS" \
        -exportOptionsPlist "$EXPORT_PLIST" \
        -exportPath "$EXPORT_MACOS" \
        -allowProvisioningUpdates \
        -authenticationKeyPath "$KEY_PATH" \
        -authenticationKeyID "$APPSTORE_API_KEY_ID" \
        -authenticationKeyIssuerID "$APPSTORE_ISSUER_ID" \
        -quiet
    echo "✅ macOS pkg exported"

    # macOS export produces a .pkg file (name varies with app name/platform)
    PKG_PATH=$(find "$EXPORT_MACOS" -name "*.pkg" | head -1)
    if [ -z "$PKG_PATH" ]; then
        echo "❌ macOS package not found in $EXPORT_MACOS"
        ls -la "$EXPORT_MACOS/"
        exit 1
    fi

    inter_upload_delay

    echo "🚀 Uploading macOS to TestFlight..."
    MACOS_UPLOAD_LOG="$BUILD_DIR/macos_upload.log"
    set +e
    xcrun altool --upload-package \
        --file "$PKG_PATH" \
        --apiKey "$APPSTORE_API_KEY_ID" \
        --apiIssuer "$APPSTORE_ISSUER_ID" 2>&1 | tee "$MACOS_UPLOAD_LOG"
    MACOS_UPLOAD_STATUS=${PIPESTATUS[0]}
    set -e
    if [ "$MACOS_UPLOAD_STATUS" -ne 0 ] || grep -qE "$FAIL_MARKERS" "$MACOS_UPLOAD_LOG"; then
        echo "❌ macOS upload failed — see errors above"
        exit 1
    fi
    echo "✅ macOS upload complete!"
    UPLOADED_ONE=true
fi

echo "✅ Build $NEW_BUILD submitted to TestFlight."

# Compute SHA-256 digests of exported artifacts before cleaning $BUILD_DIR.
CHECKSUMS_TEXT=""
PLATFORMS_DEPLOYED=""
if $BUILD_IOS && [ -n "${IPA_PATH:-}" ] && [ -f "$IPA_PATH" ]; then
    IOS_SHA256=$(shasum -a 256 "$IPA_PATH" | awk '{print $1}')
    CHECKSUMS_TEXT="${CHECKSUMS_TEXT}iOS:   ${IOS_SHA256}  $(basename "$IPA_PATH")"$'\n'
    PLATFORMS_DEPLOYED="iOS"
fi
if $BUILD_MACOS && [ -n "${PKG_PATH:-}" ] && [ -f "$PKG_PATH" ]; then
    MACOS_SHA256=$(shasum -a 256 "$PKG_PATH" | awk '{print $1}')
    CHECKSUMS_TEXT="${CHECKSUMS_TEXT}macOS: ${MACOS_SHA256}  $(basename "$PKG_PATH")"$'\n'
    if [ -n "$PLATFORMS_DEPLOYED" ]; then
        PLATFORMS_DEPLOYED="${PLATFORMS_DEPLOYED}, macOS"
    else
        PLATFORMS_DEPLOYED="macOS"
    fi
fi

# Commit the build number bump only after all uploads succeed. DEPLOY_SUCCESS
# is flipped AFTER `git commit` succeeds — if the commit itself fails (hooks,
# config issues, etc.) after an upload already succeeded, UPLOADED_ONE=true
# keeps the EXIT trap from rolling back the consumed build number and prints
# manual commit instructions instead.
#
# --no-bump skips the commit: nothing was bumped.
if ! $NO_BUMP; then
    git add "${XCODEGEN_FILES[@]}"
    git commit -m "build: bump to build $NEW_BUILD"
    DEPLOY_SUCCESS=true
    echo "📝 Committed build number bump"
fi

# Record release provenance (date, commit SHA, build number, SHA-256 checksums)
# in the gitignored local log file before removing $BUILD_DIR.
RELEASE_TAG="v${MARKETING_VERSION}-b${NEW_BUILD}"
RELEASE_COMMIT=$(git rev-parse HEAD)
RELEASE_DATE=$(date -u +"%Y-%m-%dT%H:%M:%SZ")
CHECKSUM_HEADER="=== $RELEASE_TAG | $RELEASE_DATE | $RELEASE_COMMIT | build $NEW_BUILD | $PLATFORMS_DEPLOYED"
if $WORKING_TREE_DIRTY; then
    CHECKSUM_HEADER="${CHECKSUM_HEADER} | dirty"
fi
CHECKSUM_HEADER="${CHECKSUM_HEADER} ==="
{
    echo "$CHECKSUM_HEADER"
    printf "%s" "$CHECKSUMS_TEXT"
    echo ""
} >> "$CHECKSUM_LOG"
echo "🔐 Recorded SHA-256 checksums in $(basename "$CHECKSUM_LOG")"

# Create an annotated git tag on the release commit (or on HEAD when --no-bump
# is used) unless the working tree was dirty or the tag already exists.
if $WORKING_TREE_DIRTY; then
    echo "🏷️  Working tree had uncommitted changes (--allow-dirty); skipping annotated tag $RELEASE_TAG"
elif git rev-parse -q --verify "refs/tags/$RELEASE_TAG" >/dev/null; then
    echo "🏷️  Tag $RELEASE_TAG already exists; skipping tag creation"
else
    TAG_MESSAGE=$(printf "Release %s (build %s)\n\nPlatforms: %s\n\nSHA-256 Checksums:\n%s" \
        "$RELEASE_TAG" "$NEW_BUILD" "$PLATFORMS_DEPLOYED" "$CHECKSUMS_TEXT")
    git tag -a "$RELEASE_TAG" -m "$TAG_MESSAGE"
    echo "🏷️  Created annotated tag $RELEASE_TAG"
fi

rm -rf "$BUILD_DIR"
echo "🧹 Cleaned build artifacts"
echo "📌 Push commit and tag with: git push --follow-tags"
