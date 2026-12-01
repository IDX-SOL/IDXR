#!/bin/bash
# Publish a GitHub Release for the current MARKETING_VERSION.
# Deletes every previous release (and its tag) so only the newest stays public.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
GITHUB_REPO="${GITHUB_REPO:-IDX-SOL/IDXR}"
export GITHUB_REPO
export SPARKLE_PRIVATE_KEY_FILE="${SPARKLE_PRIVATE_KEY_FILE:-$ROOT/.sparkle/ed25519-private.key}"
export UPDATE_OUT_DIR="${UPDATE_OUT_DIR:-$ROOT/dist/update}"

"$ROOT/scripts/make-update.sh"

VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' \
  "${DERIVED_DATA_PATH:-/tmp/IDXRDerivedData}/Build/Products/Release/IDXR.app/Contents/Info.plist")"
TAG="v$VERSION"
ZIP="$UPDATE_OUT_DIR/IDXR-$VERSION.zip"
APPCAST="$UPDATE_OUT_DIR/appcast.xml"

echo "Deleting previous releases on $GITHUB_REPO..."
while read -r old_tag; do
  [[ -z "$old_tag" || "$old_tag" == "$TAG" ]] && continue
  echo "  delete $old_tag"
  gh release delete "$old_tag" --repo "$GITHUB_REPO" --yes --cleanup-tag || true
done < <(gh release list --repo "$GITHUB_REPO" --limit 100 --json tagName --jq '.[].tagName')

ASSETS=("$ZIP" "$APPCAST")
DMG="$ROOT/IDXR-$VERSION.dmg"
if [[ -f "$DMG" ]]; then
  ASSETS+=("$DMG")
fi

if gh release view "$TAG" --repo "$GITHUB_REPO" >/dev/null 2>&1; then
  gh release upload "$TAG" --repo "$GITHUB_REPO" --clobber "${ASSETS[@]}"
else
  gh release create "$TAG" --repo "$GITHUB_REPO" \
    --title "IDXR $VERSION" \
    --notes "IDXR $VERSION. Install from the DMG for first-time setup, or press Update in the app sidebar." \
    "${ASSETS[@]}"
fi

echo "Published https://github.com/$GITHUB_REPO/releases/tag/$TAG"
