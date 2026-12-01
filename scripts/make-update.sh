#!/bin/bash
# Build a Sparkle-signed update zip + appcast.xml for GitHub Releases.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DERIVED="${DERIVED_DATA_PATH:-/tmp/IDXRDerivedData}"
APP="$DERIVED/Build/Products/Release/IDXR.app"
OUT="${UPDATE_OUT_DIR:-$ROOT/dist/update}"
SPARKLE_VERSION="${SPARKLE_VERSION:-2.7.1}"
TOOLS="$ROOT/.sparkle/tools"
PRIVATE_KEY="${SPARKLE_PRIVATE_KEY_FILE:-$ROOT/.sparkle/ed25519-private.key}"
GITHUB_REPO="${GITHUB_REPO:-IDX-SOL/IDXR}"

if [[ ! -f "$PRIVATE_KEY" ]]; then
  if [[ -n "${SPARKLE_PRIVATE_KEY:-}" ]]; then
    mkdir -p "$(dirname "$PRIVATE_KEY")"
    printf '%s\n' "$SPARKLE_PRIVATE_KEY" > "$PRIVATE_KEY"
  else
    echo "Missing Sparkle private key at $PRIVATE_KEY (or SPARKLE_PRIVATE_KEY env)." >&2
    exit 1
  fi
fi

mkdir -p "$OUT" "$TOOLS"

echo "Resolving packages..."
xcodebuild \
  -project "$ROOT/IDXR.xcodeproj" \
  -scheme IDXR \
  -configuration Release \
  -derivedDataPath "$DERIVED" \
  -resolvePackageDependencies

echo "Building IDXR (Release)..."
xcodebuild \
  -project "$ROOT/IDXR.xcodeproj" \
  -scheme IDXR \
  -configuration Release \
  -derivedDataPath "$DERIVED" \
  build \
  CODE_SIGN_IDENTITY="${CODE_SIGN_IDENTITY:--}" \
  CODE_SIGN_STYLE=Manual \
  DEVELOPMENT_TEAM= \
  OTHER_CODE_SIGN_FLAGS="--timestamp=none"

if [[ ! -d "$APP" ]]; then
  echo "Build failed: missing $APP" >&2
  exit 1
fi

echo "Re-signing Sparkle with ${CODE_SIGN_IDENTITY:--}..."
CODE_SIGN_IDENTITY="${CODE_SIGN_IDENTITY:--}" \
CODE_SIGN_ENTITLEMENTS="$ROOT/IDXR/IDXR.entitlements" \
  "$ROOT/scripts/resign-sparkle.sh" "$APP"

VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Contents/Info.plist")"
BUILD="$(/usr/bin/plutil -extract CFBundleVersion raw "$APP/Contents/Info.plist")"
ZIP_NAME="IDXR-$VERSION.zip"
ZIP="$OUT/$ZIP_NAME"
TAG="v$VERSION"
DOWNLOAD_URL="https://github.com/$GITHUB_REPO/releases/download/$TAG/$ZIP_NAME"

echo "Packaging $ZIP_NAME..."
rm -f "$ZIP"
ditto -c -k --keepParent "$APP" "$ZIP"

ensure_sparkle_tools() {
  local sign="$TOOLS/bin/sign_update"
  if [[ -x "$sign" ]]; then
    return
  fi
  echo "Downloading Sparkle $SPARKLE_VERSION tools..."
  local archive="$TOOLS/Sparkle-$SPARKLE_VERSION.tar.xz"
  curl -fsSL \
    "https://github.com/sparkle-project/Sparkle/releases/download/$SPARKLE_VERSION/Sparkle-$SPARKLE_VERSION.tar.xz" \
    -o "$archive"
  tar -xJf "$archive" -C "$TOOLS"
  # tarball may unpack bin/ at top or under Sparkle-*/
  if [[ ! -x "$TOOLS/bin/sign_update" ]]; then
    local found
    found="$(find "$TOOLS" -type f -name sign_update | head -1)"
    mkdir -p "$TOOLS/bin"
    cp "$found" "$TOOLS/bin/sign_update"
    chmod +x "$TOOLS/bin/sign_update"
  fi
}

ensure_sparkle_tools

SIGN_OUT="$("$TOOLS/bin/sign_update" -f "$PRIVATE_KEY" "$ZIP")"
# sign_update prints: sparkle:edSignature="..." length="..."
ED_SIG="$(printf '%s\n' "$SIGN_OUT" | sed -n 's/.*sparkle:edSignature="\([^"]*\)".*/\1/p')"
LENGTH="$(printf '%s\n' "$SIGN_OUT" | sed -n 's/.*length="\([^"]*\)".*/\1/p')"
if [[ -z "$ED_SIG" || -z "$LENGTH" ]]; then
  # Newer tools may print signature alone; fall back to file size + raw output
  LENGTH="$(stat -f%z "$ZIP")"
  ED_SIG="$(printf '%s\n' "$SIGN_OUT" | tr -d '\n' | sed 's/.*"\([^"]*\)".*/\1/; t; s/.*edSignature=\([^ ]*\).*/\1/; t; p' | tail -1)"
fi
if [[ -z "$ED_SIG" ]]; then
  echo "Could not parse EdDSA signature from sign_update output:" >&2
  echo "$SIGN_OUT" >&2
  exit 1
fi

PUB_DATE="$(date -u '+%a, %d %b %Y %H:%M:%S +0000')"
APPCAST="$OUT/appcast.xml"
cat > "$APPCAST" <<EOF
<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle" xmlns:dc="http://purl.org/dc/elements/1.1/">
  <channel>
    <title>IDXR</title>
    <link>https://github.com/$GITHUB_REPO</link>
    <description>IDXR updates</description>
    <language>en</language>
    <item>
      <title>IDXR $VERSION</title>
      <pubDate>$PUB_DATE</pubDate>
      <sparkle:version>$BUILD</sparkle:version>
      <sparkle:shortVersionString>$VERSION</sparkle:shortVersionString>
      <sparkle:minimumSystemVersion>14.0</sparkle:minimumSystemVersion>
      <enclosure
        url="$DOWNLOAD_URL"
        length="$LENGTH"
        type="application/octet-stream"
        sparkle:edSignature="$ED_SIG" />
    </item>
  </channel>
</rss>
EOF

echo "Created:"
echo "  $ZIP"
echo "  $APPCAST"
echo "Upload both to GitHub Release $TAG (public repo $GITHUB_REPO)."
