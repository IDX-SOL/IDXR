# Releasing IDXR

Public GitHub repo: `IDX-SOL/IDXR`  
Update feed: `https://github.com/IDX-SOL/IDXR/releases/latest/download/appcast.xml`

## One-time setup

1. Create a **public** repository named `IDXR` under `IDX-SOL` (or update `SUFeedURL` / `GITHUB_REPO` if the owner differs).
2. Keep the Sparkle **private** key out of git (`.sparkle/` is gitignored).
3. Add a GitHub Actions secret on the repo:
   - Name: `SPARKLE_PRIVATE_KEY`
   - Value: contents of `.sparkle/ed25519-private.key` (single base64 line)
4. Confirm the public key in [`IDXR/Info.plist`](../IDXR/Info.plist) (`SUPublicEDKey`) matches `.sparkle/ed25519-public.key`.

If you rotate keys, you must ship a new build that embeds the new public key before users can verify later updates.

## Ship a new version

1. Bump `MARKETING_VERSION` and `CURRENT_PROJECT_VERSION` in `IDXR.xcodeproj/project.pbxproj`.
2. Commit and push to `main`.
3. Tag and push:

```bash
git tag v1.2
git push origin v1.2
```

4. GitHub Actions builds a clean Release zip, Sparkle-signs it, writes `appcast.xml`, **deletes every previous GitHub release**, and publishes only this one.
5. Optionally build a first-install DMG locally (keeps your usual signing identity):

```bash
./scripts/make-dmg.sh
gh release upload "v1.2" "IDXR-1.2.dmg"
```

Users who already have an update-capable build will see **Update** in the sidebar once the release assets are live.

## Local publish (without CI)

Builds, signs, deletes previous releases, and uploads the new one:

```bash
export SPARKLE_PRIVATE_KEY_FILE="$PWD/.sparkle/ed25519-private.key"
./scripts/make-dmg.sh          # optional first-install DMG
./scripts/publish-release.sh
```

## Security checklist

- Never commit `.sparkle/ed25519-private.key`
- Never put vault / Application Support data into the repo or release assets
- Repo must stay **public** so Sparkle can download updates without GitHub login
