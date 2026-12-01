#!/usr/bin/env bash
#
# Builds Relay for Mac as a Developer ID–signed, notarized DMG that opens with a
# double-click (no Gatekeeper warning).
#
#   scripts/build-dmg.sh                   build, sign, notarize and staple
#   NOTARIZE=0 scripts/build-dmg.sh        build and sign only (a quick check; Gatekeeper still warns)
#   scripts/build-dmg.sh --app <Relay.app> package an app Xcode's Organizer already notarized
#                                          (Product › Archive › Distribute App › Direct Distribution)
#
# One-time setup on the Mac that builds: a "Developer ID Application" certificate for
# $TEAM_ID in the login keychain, and either
#   • an Apple ID of team $TEAM_ID signed in at Xcode › Settings › Accounts: the app is
#     uploaded and notarized with it (as Organizer does) and the DMG is signed; or
#   • notary credentials (asks for an app-specific password), which notarize the DMG too:
#       xcrun notarytool store-credentials relay --apple-id <Apple ID> --team-id M3BZ2W43WM \
#         --keychain ~/Library/Keychains/login.keychain-db
#     (--keychain keeps them in the login keychain file, which tools started outside
#     Terminal can read too; a profile saved without it is found as well.)
# Without the credentials the DMG is only signed: a downloaded copy still mounts and
# the notarized, stapled app inside opens (checked on macOS 27.2 with a quarantined
# copy), though spctl / syspolicy_check flag the DMG itself.
#
# Steps: archive → export for Developer ID → notarize + staple the app → DMG →
# sign the DMG → (notarize + staple the DMG) → check with Gatekeeper (spctl).
#
set -euo pipefail

cd "$(dirname "$0")/.."

SCHEME="RelayMac"
APP_NAME="Relay"
TEAM_ID="${TEAM_ID:-M3BZ2W43WM}"
NOTARY_PROFILE="${NOTARY_PROFILE:-relay}"
NOTARIZE="${NOTARIZE:-1}"

BUILD_DIR="build"
ARCHIVE_PATH="$BUILD_DIR/$APP_NAME.xcarchive"
EXPORT_DIR="$BUILD_DIR/export"
STAGING_DIR="$BUILD_DIR/dmg-staging"
APP_PATH="$EXPORT_DIR/$APP_NAME.app"
DMG_PATH="$BUILD_DIR/$APP_NAME.dmg"
EXPORT_OPTIONS="$BUILD_DIR/ExportOptions.plist"

step() { printf '\n▸ %s\n' "$*"; }
fail() { printf '\n❌ %s\n' "$*" >&2; exit 1; }

APP_FROM=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --app) APP_FROM="${2:-}"; [[ -n "$APP_FROM" ]] || fail "--app needs the path to Relay.app"; shift 2 ;;
    -h|--help) sed -n '2,21p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) fail "Unknown option: $1 (see --help)" ;;
  esac
done

# MARK: Preflight — fail before the long build, not after it.

IDENTITY=$(security find-identity -v -p codesigning |
  awk -v team="($TEAM_ID)" '/Developer ID Application/ && index($0, team) { print $2; exit }')
[[ -n "$IDENTITY" ]] || fail "No \"Developer ID Application\" certificate for team $TEAM_ID in the keychain."

# Where the notary profile is: the login keychain file, or notarytool's default keychain.
HAVE_NOTARY=0
NOTARY_AUTH=()
if [[ "$NOTARIZE" == 1 ]]; then
  for keychain in "$HOME/Library/Keychains/login.keychain-db" ""; do
    auth=(--keychain-profile "$NOTARY_PROFILE")
    [[ -n "$keychain" ]] && auth+=(--keychain "$keychain")
    if xcrun notarytool history "${auth[@]}" >/dev/null 2>&1; then
      HAVE_NOTARY=1
      NOTARY_AUTH=("${auth[@]}")
      break
    fi
  done
fi
# Submits a file for notarization and waits; stops with Apple's log unless accepted.
notarize() {
  local file="$1"
  local result="$BUILD_DIR/notary-$(basename "$file").json"
  step "Notarizing $(basename "$file") (usually a few minutes)"
  xcrun notarytool submit "$file" "${NOTARY_AUTH[@]}" --wait --output-format json >"$result" || true
  local status id
  status=$(plutil -extract status raw -o - "$result" 2>/dev/null) || fail "Notarization didn't return a result: $(cat "$result")"
  id=$(plutil -extract id raw -o - "$result" 2>/dev/null || echo "?")
  if [[ "$status" != "Accepted" ]]; then
    echo "Apple's log for $id:" >&2
    xcrun notarytool log "$id" "${NOTARY_AUTH[@]}" >&2 || true
    fail "Notarization of $(basename "$file"): $status"
  fi
  echo "  accepted ($id)"
}

# Without notary credentials: uploads the archive with the Xcode account (what
# Organizer's Direct Distribution does), waits for Apple, and exports the app with
# its ticket stapled.
notarize_with_xcode() {
  step "Uploading to Apple for notarization (Xcode account)"
  local options="$BUILD_DIR/ExportOptions-upload.plist"
  sed 's#<key>method</key>#<key>destination</key><string>upload</string>\n  <key>method</key>#' "$EXPORT_OPTIONS" >"$options"
  xcodebuild -exportArchive \
    -archivePath "$ARCHIVE_PATH" \
    -exportPath "$BUILD_DIR/upload" \
    -exportOptionsPlist "$options" \
    -allowProvisioningUpdates \
    -quiet ||
    fail "Upload failed. Is an Apple ID of team $TEAM_ID signed in at Xcode › Settings › Accounts?"
  rm -rf "$BUILD_DIR/upload"

  step "Waiting for Apple (usually a few minutes)"
  local out i
  for ((i = 0; i < 120; i++)); do
    rm -rf "$EXPORT_DIR"
    out=$(xcodebuild -exportNotarizedApp -archivePath "$ARCHIVE_PATH" -exportPath "$EXPORT_DIR" 2>&1 || true)
    if grep -q "EXPORT SUCCEEDED" <<<"$out"; then
      echo "  notarized"
      return
    fi
    if ! grep -q "is processing" <<<"$out"; then
      grep -vE '^\s*$' <<<"$out" | tail -8 >&2
      fail "Notarization didn't succeed; Xcode's Organizer shows Apple's log for this archive."
    fi
    sleep 30
  done
  fail "Apple is still processing after an hour. Later: xcodebuild -exportNotarizedApp -archivePath $ARCHIVE_PATH -exportPath $EXPORT_DIR"
}

# Developer ID of our team, valid, with no get-task-allow.
check_signature() {
  local app="$1"
  codesign --verify --deep --strict "$app" || fail "$app: the signature doesn't verify."
  local info
  info=$(codesign -dvv "$app" 2>&1)
  grep -q "^Authority=Developer ID Application" <<<"$info" || fail "$app isn't signed with a Developer ID certificate."
  grep -q "^TeamIdentifier=$TEAM_ID$" <<<"$info" || fail "$app isn't signed by team $TEAM_ID."
  grep -E "^(Authority=Developer ID Application|TeamIdentifier|Timestamp)" <<<"$info" | sed 's/^/  /'
  if codesign -d --entitlements - --xml "$app" 2>/dev/null | grep -q "get-task-allow"; then
    fail "$app carries com.apple.security.get-task-allow; notarization would refuse it."
  fi
}

rm -rf "$STAGING_DIR" "$DMG_PATH" "$BUILD_DIR"/notary-*.json "$BUILD_DIR/$APP_NAME.zip"
mkdir -p "$BUILD_DIR"

if [[ -n "$APP_FROM" ]]; then
  # MARK: Package an app Xcode signed and notarized

  [[ -d "$APP_FROM" ]] || fail "$APP_FROM doesn't exist."
  APP_PATH="${APP_FROM%/}"
  step "Checking $APP_PATH"
  check_signature "$APP_PATH"
  xcrun stapler validate -q "$APP_PATH" ||
    fail "$APP_PATH has no notarization ticket. In Xcode's Organizer pick Distribute App › Direct Distribution, wait for Apple, then export."
  echo "  notarization ticket stapled"
else
  # MARK: Build and sign

  rm -rf "$ARCHIVE_PATH" "$EXPORT_DIR"
  step "Archiving $SCHEME (Release)"
  # The Release configuration already signs this way; spelled out so the script
  # doesn't depend on it. No get-task-allow (notarization refuses it); secure timestamps.
  xcodebuild archive \
    -project Relay.xcodeproj \
    -scheme "$SCHEME" \
    -configuration Release \
    -destination 'generic/platform=macOS' \
    -derivedDataPath "$BUILD_DIR/derived" \
    -archivePath "$ARCHIVE_PATH" \
    -quiet \
    DEVELOPMENT_TEAM="$TEAM_ID" \
    CODE_SIGN_STYLE=Manual \
    CODE_SIGN_IDENTITY="Developer ID Application" \
    CODE_SIGN_INJECT_BASE_ENTITLEMENTS=NO \
    OTHER_CODE_SIGN_FLAGS="--timestamp"

  cat >"$EXPORT_OPTIONS" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>method</key><string>developer-id</string>
  <key>signingStyle</key><string>manual</string>
  <key>signingCertificate</key><string>Developer ID Application</string>
  <key>teamID</key><string>$TEAM_ID</string>
</dict>
</plist>
EOF
  if [[ "$NOTARIZE" == 1 && "$HAVE_NOTARY" == 0 ]]; then
    notarize_with_xcode
  else
    step "Exporting for Developer ID"
    xcodebuild -exportArchive \
      -archivePath "$ARCHIVE_PATH" \
      -exportPath "$EXPORT_DIR" \
      -exportOptionsPlist "$EXPORT_OPTIONS" \
      -quiet
  fi

  step "Checking the app's signature"
  check_signature "$APP_PATH"

  if [[ "$HAVE_NOTARY" == 1 ]]; then
    # The app gets its own ticket, so a copy dragged out of the DMG opens offline too.
    ditto -c -k --keepParent "$APP_PATH" "$BUILD_DIR/$APP_NAME.zip"
    notarize "$BUILD_DIR/$APP_NAME.zip"
    xcrun stapler staple -q "$APP_PATH"
    rm -f "$BUILD_DIR/$APP_NAME.zip"
  fi
fi

# MARK: DMG

step "Building the DMG"
mkdir -p "$STAGING_DIR"
cp -R "$APP_PATH" "$STAGING_DIR/$APP_NAME.app"
ln -s /Applications "$STAGING_DIR/Applications"
hdiutil create -volname "$APP_NAME" -srcfolder "$STAGING_DIR" -ov -format UDZO "$DMG_PATH" >/dev/null
rm -rf "$STAGING_DIR"
codesign --force --sign "$IDENTITY" --timestamp "$DMG_PATH"

DMG_NOTARIZED=0
if [[ "$HAVE_NOTARY" == 1 ]]; then
  notarize "$DMG_PATH"
  xcrun stapler staple -q "$DMG_PATH"
  DMG_NOTARIZED=1
fi

APP_NOTARIZED=0
xcrun stapler validate -q "$APP_PATH" 2>/dev/null && APP_NOTARIZED=1
if [[ "$APP_NOTARIZED" == 1 ]]; then
  step "Gatekeeper"
  spctl --assess --type execute -vv "$APP_PATH" 2>&1 | sed 's/^/  /'
  if [[ "$DMG_NOTARIZED" == 1 ]]; then
    spctl --assess --type open --context context:primary-signature -vv "$DMG_PATH" 2>&1 | sed 's/^/  /'
  fi
fi

VERSION=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$APP_PATH/Contents/Info.plist")
BUILD=$(/usr/libexec/PlistBuddy -c "Print :CFBundleVersion" "$APP_PATH/Contents/Info.plist")
echo ""
if [[ "$APP_NOTARIZED" == 1 && "$DMG_NOTARIZED" == 1 ]]; then
  echo "✅ $DMG_PATH — Relay $VERSION ($BUILD), signed and notarized"
elif [[ "$APP_NOTARIZED" == 1 ]]; then
  echo "✅ $DMG_PATH — Relay $VERSION ($BUILD): the app is notarized and stapled; the DMG is signed only"
  echo "   (no notary credentials \"$NOTARY_PROFILE\"). A downloaded copy still opens (checked on macOS 27.2);"
  echo "   Apple recommends notarizing the DMG too — see the top of this script."
else
  echo "⚠️  $DMG_PATH — Relay $VERSION ($BUILD), signed, NOT notarized: Gatekeeper will warn"
fi
ls -lh "$DMG_PATH"
