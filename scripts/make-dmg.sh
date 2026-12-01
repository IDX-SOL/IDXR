#!/bin/bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DERIVED="${DERIVED_DATA_PATH:-/tmp/IDXRDerivedData}"
APP="$DERIVED/Build/Products/Release/IDXR.app"

echo "Building IDXR..."
xcodebuild \
  -project "$ROOT/IDXR.xcodeproj" \
  -scheme IDXR \
  -configuration Release \
  -derivedDataPath "$DERIVED" \
  build \
  -quiet

CODE_SIGN_IDENTITY="${CODE_SIGN_IDENTITY:-IDXR Local}" \
CODE_SIGN_ENTITLEMENTS="$ROOT/IDXR/IDXR.entitlements" \
  "$ROOT/scripts/resign-sparkle.sh" "$APP"

VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Contents/Info.plist")"
DMG="$ROOT/IDXR-$VERSION.dmg"
STAGE="$(mktemp -d)"
RW_DMG="$STAGE/idxr-rw.dmg"
MOUNT=""

cleanup() {
  if [ -n "$MOUNT" ] && mount | grep -q " on $MOUNT "; then
    hdiutil detach "$MOUNT" -quiet || hdiutil detach "$MOUNT" -force -quiet || true
  fi
  rm -rf "$STAGE"
}
trap cleanup EXIT

if [ -d /Volumes/IDXR ]; then
  hdiutil detach /Volumes/IDXR -quiet || hdiutil detach /Volumes/IDXR -force -quiet || true
fi

echo "Packaging IDXR $VERSION..."
hdiutil create -size 64m -fs HFS+ -volname "IDXR" "$RW_DMG" >/dev/null
ATTACHED="$(hdiutil attach "$RW_DMG" -noautoopen)"
MOUNT="$(printf '%s\n' "$ATTACHED" | sed -n 's/.*\(\/Volumes\/.*\)/\1/p' | tail -1)"

ditto "$APP" "$MOUNT/IDXR.app"
ln -s /Applications "$MOUNT/Applications"
codesign --verify --verbose=2 "$MOUNT/IDXR.app"

mkdir -p "$MOUNT/.background"
xcrun swift "$ROOT/scripts/dmg-background.swift" "$MOUNT/.background/background.png"
SetFile -a V "$MOUNT/.background"
SetFile -a V "$MOUNT/.background/background.png"
rm -rf "$MOUNT/.fseventsd"

osascript <<'EOF'
on hideExtras()
  tell application "Finder"
    tell disk "IDXR"
      repeat with extraName in {".background", ".fseventsd", ".DS_Store"}
        try
          set position of item (extraName as text) of container window to {2000, 2000}
        end try
      end repeat
    end tell
  end tell
end hideExtras

tell application "Finder"
  tell disk "IDXR"
    open
    delay 1
    set current view of container window to icon view
    set toolbar visible of container window to false
    set statusbar visible of container window to false
    set the bounds of container window to {160, 60, 800, 580}
    set viewOptions to the icon view options of container window
    set arrangement of viewOptions to not arranged
    set icon size of viewOptions to 128
    set text size of viewOptions to 12
    set shows item info of viewOptions to false
    set background picture of viewOptions to file ".background:background.png"
    -- Icons stay high so labels clear the help panel at the bottom.
    set position of item "IDXR.app" of container window to {160, 120}
    set position of item "Applications" of container window to {480, 120}
    my hideExtras()
    close
    delay 1
    open
    delay 1
    set viewOptions to the icon view options of container window
    set arrangement of viewOptions to not arranged
    set icon size of viewOptions to 128
    set text size of viewOptions to 12
    set shows item info of viewOptions to false
    set background picture of viewOptions to file ".background:background.png"
    set position of item "IDXR.app" of container window to {160, 120}
    set position of item "Applications" of container window to {480, 120}
    my hideExtras()
    update without registering applications
    delay 2
    close
  end tell
end tell
EOF

cp "$ROOT/IDXR/AppIcon.icns" "$MOUNT/.VolumeIcon.icns"
SetFile -a C "$MOUNT"
SetFile -a V "$MOUNT/.VolumeIcon.icns"
osascript <<'EOF'
tell application "Finder"
  tell disk "IDXR"
    open
    delay 1
    set position of item ".VolumeIcon.icns" of container window to {2000, 2000}
    close
  end tell
end tell
EOF
rm -rf "$MOUNT/.fseventsd"
if [ ! -f "$MOUNT/.VolumeIcon.icns" ]; then
  echo "Volume icon was not saved into the disk image." >&2
  exit 1
fi
sync
hdiutil detach "$MOUNT" -quiet
MOUNT=""
rm -f "$DMG"
hdiutil convert "$RW_DMG" -format UDZO -imagekey zlib-level=9 -o "$DMG" >/dev/null

osascript -l JavaScript - "$ROOT/IDXR/AppIcon.icns" "$DMG" <<'EOF'
function run(argv) {
  ObjC.import("AppKit");
  var image = $.NSImage.alloc.initWithContentsOfFile(argv[0]);
  if (!image) throw new Error("Could not read icon");
  if (!$.NSWorkspace.sharedWorkspace.setIconForFileOptions(image, argv[1], 0)) {
    throw new Error("Could not set disk image icon");
  }
}
EOF

echo "Created $DMG"
