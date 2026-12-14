#!/usr/bin/env bash
# Archive, sign, export and upload the iOS app to App Store Connect, then
# optionally create the App Store version and submit it for review — no
# Xcode GUI needed.
#
# Signing is MANUAL on purpose: the ASC API key can't cloud-sign, so we use
# the local "Apple Distribution" cert + the "AerialLandscapes iOS AppStore
# 2026" profile (see ExportOptions-iOS-AppStore.plist).
#
# Version comes from the AerialLandscapesIOS target's MARKETING_VERSION /
# CURRENT_PROJECT_VERSION — bump those first. ASC rejects a marketing version
# that's already been approved.
#
# Run (from anywhere):
#   ./apple/packaging/release_ios.sh                        # archive + upload only
#   ./apple/packaging/release_ios.sh --whats-new "..."      # + prepare version (no submit)
#   ./apple/packaging/release_ios.sh --whats-new "..." --submit   # + submit for review
#
# Prereqs: pip install pyjwt cryptography (for asc_release.py)
set -euo pipefail
cd "$(dirname "$0")/.."

WHATS_NEW=""
SUBMIT=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --whats-new) WHATS_NEW="$2"; shift 2 ;;
    --submit)    SUBMIT="--submit"; shift ;;
    -h|--help)   sed -n '2,20p' "$0"; exit 0 ;;
    *) echo "unknown arg: $1" >&2; exit 1 ;;
  esac
done
if [[ -n "$SUBMIT" && -z "$WHATS_NEW" ]]; then
  echo "--submit needs --whats-new" >&2; exit 1
fi

API_KEY=43JTC2KZZS
API_ISSUER=69a6de82-9bc5-47e3-e053-5b8c7c11a4d1
PROFILE="AerialLandscapes iOS AppStore 2026"
OUT=build-ios/release
ARCHIVE="$OUT/AerialLandscapesIOS.xcarchive"

settings=$(xcodebuild -project AerialLandscapes.xcodeproj -target AerialLandscapesIOS -showBuildSettings 2>/dev/null)
VERSION=$(awk -F' = ' '/ MARKETING_VERSION = / {print $2; exit}' <<<"$settings")
BUILD=$(awk -F' = ' '/ CURRENT_PROJECT_VERSION = / {print $2; exit}' <<<"$settings")
echo "==> AerialLandscapes iOS $VERSION ($BUILD)"

rm -rf "$OUT" && mkdir -p "$OUT"

echo "==> Archiving (log: $OUT/archive.log)"
xcodebuild archive -project AerialLandscapes.xcodeproj -scheme AerialLandscapesIOS \
  -configuration Release -destination 'generic/platform=iOS' -archivePath "$ARCHIVE" \
  CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY="Apple Distribution" \
  PROVISIONING_PROFILE_SPECIFIER="$PROFILE" DEVELOPMENT_TEAM=D2GRT69L42 \
  > "$OUT/archive.log" 2>&1 || { grep -E "error:" "$OUT/archive.log" | head; exit 1; }

echo "==> Exporting IPA"
xcodebuild -exportArchive -archivePath "$ARCHIVE" -exportPath "$OUT/export" \
  -exportOptionsPlist packaging/ExportOptions-iOS-AppStore.plist \
  > "$OUT/export.log" 2>&1 || { tail -20 "$OUT/export.log"; exit 1; }

echo "==> Uploading to App Store Connect"
xcrun altool --upload-app --type ios --file "$OUT/export/AerialLandscapesIOS.ipa" \
  --apiKey "$API_KEY" --apiIssuer "$API_ISSUER"

if [[ -n "$WHATS_NEW" ]]; then
  echo "==> Preparing App Store version (waits for processing, ~10–30 min)"
  python3 packaging/asc_release.py --version "$VERSION" --build "$BUILD" \
    --whats-new "$WHATS_NEW" $SUBMIT
fi
echo "==> Done"
