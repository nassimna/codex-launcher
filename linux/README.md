# Linux Launcher (Unofficial)

This folder contains the Linux-specific implementation that adapts the official `Codex.dmg` package to run on Linux.
It is for Linux users who want a repeatable launcher script instead of manually unpacking and rebuilding the app bundle.

## Files

- `codex-linux-manager.sh` - stable install/update manager for Linux
- `codex-linux-bridge.sh` - primary Linux launcher/setup script
- `codex-macos-to-linux.sh` - compatibility wrapper to the main Linux script
- `install-codex-linux.sh` - Linux installer bootstrap script

## Recommended install and update flow

From repository root:

```bash
git clone https://github.com/nassimna/codex-launcher.git codex-launcher
cd codex-launcher
chmod +x linux/install-codex-linux.sh
./linux/install-codex-linux.sh
```

Or with curl:

```bash
curl -fsSL https://raw.githubusercontent.com/nassimna/codex-launcher/main/linux/install-codex-linux.sh | bash
```

The installer now writes a stable update command to:

- `~/.local/bin/codex-linux-manager`
- `~/.local/bin/codex-linux-update`

Routine maintenance becomes:

```bash
codex-linux-update
```

Use the bridge directly only when you are debugging or iterating on launcher patches inside this repo:

```bash
./linux/codex-linux-bridge.sh
```

## What this script does

1. Downloads (or reuses) `Codex.dmg`.
2. Extracts `app.asar` and unpacks it into a writable workspace.
3. Selects a compatible Electron runtime.
4. Installs/updates required dependencies.
5. Builds Linux native modules (`better-sqlite3`, `node-pty`) for your Electron ABI.
6. Patches the app bundle so external editor detection includes:
   - `code`
   - `codium`
   - `code-insiders`
   - `codium-insiders`
7. Generates a runnable launcher script and a desktop file for application menus.

## Output paths

The first run creates:

- `~/.local/share/openai-codex-linux/run-codex.sh`
- `~/.local/share/applications/openai-codex-linux.desktop`
- `~/.local/share/openai-codex-linux-manager/source`

Run it with:

```bash
~/.local/share/openai-codex-linux/run-codex.sh
```

## Update flow

```bash
codex-linux-update
```

This manager refreshes a clean launcher source tree, compares the installed Codex build with the official appcast, and only reruns the bridge when one of these changed:

- upstream Codex desktop build
- local launcher-management logic
- explicit user `--force`

Force a full rebuild when needed:

```bash
codex-linux-update --force
```

The generated launcher now checks the official appcast on startup and shows a desktop notification when a newer Codex build is available.

If `zenity` or `kdialog` is available, the launcher will now check before app startup and show an `Update` / `Later` dialog when a newer Codex build exists. Choosing `Update` runs the Linux manager update flow and relaunches Codex.

- Notification library requirement: `notify-send` must be available.
  - Arch: `sudo pacman -S libnotify`
  - Debian/Ubuntu: `sudo apt install libnotify-bin`
  - Fedora: `sudo dnf install libnotify`
  - openSUSE: `sudo zypper install libnotify-tools`

- Optional dialog button support:
  - GNOME and many GTK desktops: `sudo apt install zenity` / `sudo pacman -S zenity`
  - KDE: `sudo apt install kdialog` / `sudo pacman -S kdialog`

- Disable startup update checks: `CODEX_UPDATE_CHECK=0 ~/.local/share/openai-codex-linux/run-codex.sh`
- Disable "up to date" notifications: `CODEX_UPDATE_NOTIFY_NO_UPDATES=0 ~/.local/share/openai-codex-linux/run-codex.sh`
- Disable the pre-launch update dialog button: `CODEX_UPDATE_PROMPT=0 ~/.local/share/openai-codex-linux/run-codex.sh`
- Desktop notifications use `notify-send` (install `libnotify` if notifications are missing)

## Frequently used options

```bash
codex-linux-manager [install|update|status|run] [options]

--force                   re-run extraction and native rebuild
--run                     launch Codex after a successful install/update
--no-self-install         do not rewrite ~/.local/bin/codex-linux-manager or codex-linux-update
--root-dir PATH           workspace path (default ~/.local/share/openai-codex-linux)
--help                    show manager usage
```

Bridge-specific options are still available and can be forwarded through the manager:

```bash
codex-linux-manager update -- --skip-system-deps
codex-linux-manager update -- --download-dir /tmp/codex-downloads
```

Direct bridge options:

```bash
./linux/codex-linux-bridge.sh [options]

--force                   re-run extraction and native rebuild
--skip-system-deps         do not attempt package installation
--root-dir PATH           workspace path (default ~/.local/share/openai-codex-linux)
--download-dir PATH       where to store Codex.dmg
--dmg-path PATH           use a specific downloaded DMG
--force-electron-version   override detected Electron version
--install-desktop          write/overwrite desktop entry (default: on)
--no-desktop              skip desktop entry creation
--help                    show usage
```

## Notes

- This is an unofficial helper and DMG internals can change.
- Native module ABI must match Electron version.
- Run as a non-root user. Elevated rights are only needed for package installation.
- The manager keeps a clean launcher source copy outside your dev checkout so routine updates do not depend on `git pull` in a working repo.
