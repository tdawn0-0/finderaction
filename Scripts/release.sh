#!/usr/bin/env bash

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
RELEASE_CONFIG="$PROJECT_ROOT/.release.env"
EXPORT_OPTIONS="$PROJECT_ROOT/Config/DeveloperIDExportOptions.plist"
INFO_PLIST="$PROJECT_ROOT/Apps/Host/Resources/Info.plist"
EXTENSION_INFO_PLIST="$PROJECT_ROOT/Extensions/FinderSync/Info.plist"
SETTINGS_INFO_PLIST="$PROJECT_ROOT/Apps/Settings/Resources/Info.plist"

if [[ -f "$RELEASE_CONFIG" ]]; then
  set -a
  # shellcheck disable=SC1090
  source "$RELEASE_CONFIG"
  set +a
fi

DEVELOPMENT_TEAM="${DEVELOPMENT_TEAM:-}"
NOTARY_PROFILE="${NOTARY_PROFILE:-FinderActions-notary}"

SKIP_TESTS=false
for arg in "$@"; do
  case "$arg" in
    --skip-tests) SKIP_TESTS=true ;;
    *)
      echo "Usage: $0 [--skip-tests]" >&2
      exit 1
      ;;
  esac
done

require_tool() {
  if ! command -v "$1" >/dev/null 2>&1; then
    echo "Required tool not found: $1" >&2
    exit 1
  fi
}

json_value() {
  plutil -extract "$1" raw -o - "$2" 2>/dev/null || true
}

assert_hardened_signature() {
  local bundle_path="$1"
  local signature_details
  signature_details="$(codesign -d --verbose=4 "$bundle_path" 2>&1)"

  if ! grep -Eq 'flags=.*runtime' <<<"$signature_details"; then
    echo "Hardened Runtime is missing from: $bundle_path" >&2
    exit 1
  fi

  if ! grep -q '^Timestamp=' <<<"$signature_details"; then
    echo "Secure timestamp is missing from: $bundle_path" >&2
    exit 1
  fi
}

for tool in xcodegen xcodebuild xcrun security codesign ditto otool plutil shasum spctl; do
  require_tool "$tool"
done

if [[ ! "$DEVELOPMENT_TEAM" =~ ^[A-Z0-9]{10}$ ]]; then
  echo "DEVELOPMENT_TEAM must be a 10-character Apple Developer Team ID." >&2
  echo "Run Scripts/setup-signing.sh first." >&2
  exit 1
fi

if [[ ! "$NOTARY_PROFILE" =~ ^[A-Za-z0-9._-]+$ ]]; then
  echo "NOTARY_PROFILE may contain only letters, numbers, dot, underscore, and hyphen." >&2
  exit 1
fi

identities="$(security find-identity -v -p codesigning)"
if ! grep -q 'Developer ID Application' <<< "$identities"; then
  echo "No Developer ID Application certificate was found in the Keychain." >&2
  echo "Run Scripts/setup-signing.sh first." >&2
  exit 1
fi

if ! xcrun notarytool history \
  --keychain-profile "$NOTARY_PROFILE" \
  --output-format json >/dev/null; then
  echo "The notarization Keychain profile '$NOTARY_PROFILE' is unavailable or invalid." >&2
  echo "Run Scripts/setup-signing.sh first." >&2
  exit 1
fi

VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$INFO_PLIST")"
BUILD_NUMBER="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$INFO_PLIST")"
EXTENSION_VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$EXTENSION_INFO_PLIST")"
EXTENSION_BUILD_NUMBER="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$EXTENSION_INFO_PLIST")"
SETTINGS_VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$SETTINGS_INFO_PLIST")"
SETTINGS_BUILD_NUMBER="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$SETTINGS_INFO_PLIST")"
if [[ "$VERSION" != "$EXTENSION_VERSION" || "$BUILD_NUMBER" != "$EXTENSION_BUILD_NUMBER" \
   || "$VERSION" != "$SETTINGS_VERSION" || "$BUILD_NUMBER" != "$SETTINGS_BUILD_NUMBER" ]]; then
  echo "Host, Settings, and FinderSync versions must match before release." >&2
  echo "Host: $VERSION ($BUILD_NUMBER); Settings: $SETTINGS_VERSION ($SETTINGS_BUILD_NUMBER); FinderSync: $EXTENSION_VERSION ($EXTENSION_BUILD_NUMBER)" >&2
  exit 1
fi
RELEASE_STAMP="$(date -u '+%Y%m%dT%H%M%SZ')"
RELEASE_DIR="$PROJECT_ROOT/build/releases/$VERSION-$BUILD_NUMBER-$RELEASE_STAMP"
ARCHIVE_PATH="$RELEASE_DIR/FinderAction.xcarchive"
EXPORT_PATH="$RELEASE_DIR/export"
APP_PATH="$EXPORT_PATH/FinderAction.app"
EXTENSION_PATH="$APP_PATH/Contents/PlugIns/FAFinderSync.appex"
SETTINGS_PATH="$APP_PATH/Contents/Helpers/FinderActionSettings.app"
NOTARY_JSON="$RELEASE_DIR/notarization.json"
NOTARY_LOG="$RELEASE_DIR/notarization-log.json"
FINAL_ZIP="$RELEASE_DIR/FinderAction-$VERSION-$BUILD_NUMBER.zip"
RELEASE_TEMP_DIR="$(mktemp -d /tmp/finderactions-release.XXXXXX)"
SUBMISSION_ZIP="$RELEASE_TEMP_DIR/FinderAction-submission.zip"

trap 'rm -rf "$RELEASE_TEMP_DIR"' EXIT
if [[ -e "$RELEASE_DIR" ]]; then
  echo "Release directory already exists: $RELEASE_DIR" >&2
  exit 1
fi
mkdir -p "$RELEASE_DIR"

echo "[1/8] Running tests"
if [[ "$SKIP_TESTS" == true ]]; then
  echo "Skipping tests (--skip-tests): run them before signing."
else
  "$SCRIPT_DIR/test.sh"
fi

echo "[2/8] Generating the Xcode project"
xcodegen generate \
  --spec "$PROJECT_ROOT/project.yml" \
  --project "$PROJECT_ROOT"

echo "[3/8] Creating the release archive"
xcodebuild \
  -project "$PROJECT_ROOT/FinderActions.xcodeproj" \
  -scheme FinderActions \
  -configuration Release \
  -destination "generic/platform=macOS" \
  -archivePath "$ARCHIVE_PATH" \
  DEVELOPMENT_TEAM="$DEVELOPMENT_TEAM" \
  CODE_SIGN_STYLE=Manual \
  CODE_SIGN_IDENTITY="Developer ID Application" \
  OTHER_CODE_SIGN_FLAGS=--timestamp \
  archive

echo "[4/8] Exporting with Developer ID"
xcodebuild \
  -exportArchive \
  -archivePath "$ARCHIVE_PATH" \
  -exportPath "$EXPORT_PATH" \
  -exportOptionsPlist "$EXPORT_OPTIONS"

if [[ ! -d "$APP_PATH" || ! -d "$EXTENSION_PATH" || ! -d "$SETTINGS_PATH" ]]; then
  echo "The exported app, embedded Settings app, or FinderSync extension is missing." >&2
  exit 1
fi

codesign --verify --deep --strict --verbose=2 "$APP_PATH"
assert_hardened_signature "$APP_PATH"
assert_hardened_signature "$SETTINGS_PATH"
assert_hardened_signature "$EXTENSION_PATH"
bash "$SCRIPT_DIR/check-host-dependencies.sh" "$APP_PATH"
codesign -d --entitlements :- "$APP_PATH" >"$RELEASE_DIR/FinderActions.entitlements.plist" 2>/dev/null
codesign -d --entitlements :- "$SETTINGS_PATH" >"$RELEASE_DIR/FinderActionSettings.entitlements.plist" 2>/dev/null
codesign -d --entitlements :- "$EXTENSION_PATH" >"$RELEASE_DIR/FAFinderSync.entitlements.plist" 2>/dev/null

echo "[5/8] Submitting to Apple's notary service"
ditto -c -k --sequesterRsrc --keepParent "$APP_PATH" "$SUBMISSION_ZIP"

if ! xcrun notarytool submit "$SUBMISSION_ZIP" \
  --keychain-profile "$NOTARY_PROFILE" \
  --wait \
  --timeout 30m \
  --output-format json >"$NOTARY_JSON"; then
  NOTARY_ID="$(json_value id "$NOTARY_JSON")"
  if [[ -n "$NOTARY_ID" ]]; then
    xcrun notarytool log --keychain-profile "$NOTARY_PROFILE" \
      "$NOTARY_ID" "$NOTARY_LOG" || true
  fi
  echo "Notarization failed. See: $NOTARY_JSON" >&2
  exit 1
fi

NOTARY_STATUS="$(json_value status "$NOTARY_JSON")"
NOTARY_ID="$(json_value id "$NOTARY_JSON")"
if [[ "$NOTARY_STATUS" != "Accepted" ]]; then
  if [[ -n "$NOTARY_ID" ]]; then
    xcrun notarytool log --keychain-profile "$NOTARY_PROFILE" \
      "$NOTARY_ID" "$NOTARY_LOG" || true
  fi
  echo "Notarization status is '$NOTARY_STATUS', not 'Accepted'." >&2
  exit 1
fi

echo "[6/8] Stapling and validating the notarization ticket"
xcrun stapler staple -v "$APP_PATH"
xcrun stapler validate -v "$APP_PATH"
codesign --verify --deep --strict --verbose=2 "$APP_PATH"
spctl --assess --type execute --verbose=4 "$APP_PATH"

echo "[7/8] Creating the final distribution ZIP archive"
ditto -c -k --sequesterRsrc --keepParent "$APP_PATH" "$FINAL_ZIP"
(
  cd "$RELEASE_DIR"
  shasum -a 256 "$(basename "$FINAL_ZIP")" >"$(basename "$FINAL_ZIP").sha256"
)

FINAL_DMG="$RELEASE_DIR/FinderAction-$VERSION.dmg"
if command -v create-dmg >/dev/null 2>&1; then
  echo "[8/8] Building, signing, and notarizing the DMG package"
  bash "$SCRIPT_DIR/build-dmg.sh" --release "$APP_PATH" "$FINAL_DMG"
else
  echo "[8/8] create-dmg not found. Skipping DMG creation (install with 'brew install create-dmg')."
fi

echo
echo "=========================================="
echo "          Release Complete!               "
echo "=========================================="
echo "App:      $APP_PATH"
echo "ZIP:      $FINAL_ZIP"
echo "ZIP SHA:  $FINAL_ZIP.sha256"
if [[ -f "$FINAL_DMG" ]]; then
  echo "DMG:      $FINAL_DMG"
  echo "DMG SHA:  $FINAL_DMG.sha256"
fi
echo "Notary:   $NOTARY_ID ($NOTARY_STATUS)"
echo "Output:   $RELEASE_DIR"
echo "=========================================="
