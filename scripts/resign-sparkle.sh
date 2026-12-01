#!/bin/bash
# Re-sign Sparkle.framework nesteds + the app with the same identity.
set -euo pipefail

APP="${1:?Usage: resign-sparkle.sh /path/to/IDXR.app}"
ID="${CODE_SIGN_IDENTITY:-IDXR Local}"
ENTITLEMENTS="${CODE_SIGN_ENTITLEMENTS:-}"
SP="$APP/Contents/Frameworks/Sparkle.framework"
B="$SP/Versions/B"

if [[ ! -d "$B" ]]; then
  echo "Sparkle.framework missing in $APP" >&2
  exit 1
fi

codesign --force --sign "$ID" --timestamp=none -o runtime "$B/XPCServices/Downloader.xpc"
codesign --force --sign "$ID" --timestamp=none -o runtime "$B/XPCServices/Installer.xpc"
codesign --force --sign "$ID" --timestamp=none -o runtime "$B/Updater.app"
codesign --force --sign "$ID" --timestamp=none -o runtime "$B/Autoupdate"
codesign --force --sign "$ID" --timestamp=none -o runtime "$B/Sparkle"
codesign --force --sign "$ID" --timestamp=none -o runtime "$SP"

if [[ -n "$ENTITLEMENTS" && -f "$ENTITLEMENTS" ]]; then
  codesign --force --sign "$ID" --timestamp=none -o runtime --entitlements "$ENTITLEMENTS" "$APP"
else
  codesign --force --sign "$ID" --timestamp=none -o runtime "$APP"
fi

codesign --verify --deep --strict --verbose=2 "$APP"
