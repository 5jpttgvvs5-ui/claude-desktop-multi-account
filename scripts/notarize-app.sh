#!/bin/bash
set -euo pipefail

APP_PATH="${APP_PATH:-build/Claude Multi Account.app}"
IDENTITY="${SIGN_IDENTITY:-}"
PROFILE="${NOTARY_PROFILE:-}"
OUTPUT_DIR="${OUTPUT_DIR:-build/release}"

if [[ -z "$IDENTITY" || "$IDENTITY" == "-" ]]; then
  echo "Set SIGN_IDENTITY to a valid Developer ID Application identity." >&2
  exit 2
fi
if [[ -z "$PROFILE" ]]; then
  echo "Set NOTARY_PROFILE to a notarytool keychain profile configured on this Mac." >&2
  exit 2
fi
if [[ ! -d "$APP_PATH" ]]; then
  echo "App not found: $APP_PATH" >&2
  exit 2
fi

mkdir -p "$OUTPUT_DIR"
APP_PATH="$(cd "$(dirname "$APP_PATH")" && pwd)/$(basename "$APP_PATH")"
ARCHIVE="$OUTPUT_DIR/Claude-Multi-Account-notarization.zip"

codesign --verify --deep --strict --verbose=2 "$APP_PATH"
codesign -dv --verbose=4 "$APP_PATH" 2>&1 | grep -F "Authority=Developer ID Application" >/dev/null || {
  echo "The app is not signed with a Developer ID Application certificate." >&2
  exit 3
}
spctl --assess --type execute --verbose=2 "$APP_PATH" || true

rm -f "$ARCHIVE"
ditto -c -k --keepParent "$APP_PATH" "$ARCHIVE"
xcrun notarytool submit "$ARCHIVE" --keychain-profile "$PROFILE" --wait
xcrun stapler staple "$APP_PATH"
xcrun stapler validate "$APP_PATH"
spctl --assess --type execute --verbose=2 "$APP_PATH"

echo "Notarization and stapling validated: $APP_PATH"
echo "Submission archive: $ARCHIVE"
