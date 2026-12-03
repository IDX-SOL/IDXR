# IDXR

IDXR is a lightweight, offline Mac app for **passwords**, **notes**, **tasks**, and **locked notes**. Everything stays on your Mac — there is no account and no cloud sync of your vault.

## Download

1. Open the latest release: [Releases](https://github.com/IDX-SOL/IDXR/releases/latest)
2. Download `IDXR-x.y.dmg`
3. Open the disk image and drag **IDXR** into **Applications**, then open it from Applications

### First open on macOS (security warning)

macOS may show a security warning the first time — that is normal for this build.

1. If macOS blocks it, click **Done** (not Move to Trash).
2. Open **System Settings → Privacy & Security**.
3. Scroll down, click **Open Anyway** next to IDXR, then confirm **Open**.

You can also right‑click the app in Finder → **Open** → **Open**.

Your vault starts empty. Data already on another Mac never ships inside the download.

## How to use

### Passwords
- Unlock with Touch ID or your Mac login password
- Add, edit, search, and reorder entries
- Lock when you leave the Passwords section

### Notes
- Create rich-text notes (similar to Apple Notes)
- Open (⌘O) RTF, text, CSV, or **PEM** files (server keys/certs); PEM notes show a PEM badge
- Right‑click a note to **Export PEM** (saves the file and reveals it in Finder), Export RTF/CSV, highlight, lock, and more
- Undo / redo with ⌘Z / ⌘Y (or Ctrl)
- Use **Locked Notes** for sensitive PEM files

### Tasks
- Checklist-style tasks with expand/edit
- Multi-select with Shift / Command
- Drag to reorder

### Locked Notes
- Extra AES-GCM locked notes section
- Requires unlock before viewing

### Updates
When a newer version is published, an **Update** button appears at the **bottom of the left sidebar**. Press it to download, replace the app, and relaunch. Notes, passwords, and tasks stay on your Mac.

## Privacy

- Vault files live under `~/Library/Application Support` on **your** Mac
- Unlock secrets use the Mac Keychain
- Builds and GitHub Releases contain **only** the app — never personal notes or passwords
- Updates are verified with Sparkle EdDSA signatures over HTTPS

## Requirements

- macOS 14 or later

## For maintainers

See [docs/RELEASING.md](docs/RELEASING.md) for version bumps, Sparkle keys, and publishing a release.
