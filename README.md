# Antigravity Linux Installer

Unofficial, single-script installer, updater, and uninstaller for **Google Antigravity App** on Linux (`x86_64` and `arm64`).

> **Disclaimer:** This is an independent community project and is not affiliated with or endorsed by Google. It does **not** redistribute any Antigravity binaries — it fetches official release archives directly from Google's servers (`storage.googleapis.com`) at install time.

## Why this exists

Google currently distributes the Linux Antigravity App as a `.tar.gz` archive. Installing it manually leaves you to:

1. Extract updates by hand and remember the binary path.
2. Create a `.desktop` launcher, extract an icon, and wire up a CLI symlink.
3. Configure Ubuntu's AppArmor `userns` profile (required on Ubuntu 24.04+ / 26.04+ for Antigravity's **Terminal Sandbox** and **Auto** mode).

`install-antigravity.sh` automates all of this in one script — and cleanly removes everything on `uninstall`.

## Quick Start

### One-line install (system-wide default)

```bash
curl -fsSL https://raw.githubusercontent.com/italomlp/antigravity-linux-installer/main/install-antigravity.sh | bash
```

### Install with the official Antigravity CLI (`agy`)

```bash
curl -fsSL https://raw.githubusercontent.com/italomlp/antigravity-linux-installer/main/install-antigravity.sh | bash -s -- install --with-cli
```

### User-local install (`~/.local/share/antigravity`)

```bash
curl -fsSL https://raw.githubusercontent.com/italomlp/antigravity-linux-installer/main/install-antigravity.sh | bash -s -- install --user
```

### Or clone and run locally

```bash
git clone https://github.com/italomlp/antigravity-linux-installer.git
cd antigravity-linux-installer
./install-antigravity.sh install
```

## Commands

| Command | Description |
| --- | --- |
| `./install-antigravity.sh install` | Install (or update) the latest official Antigravity App, create desktop entry + icon + symlink, and configure the Linux Terminal Sandbox *(default command)* |
| `./install-antigravity.sh update` | Check for a newer official release and atomically update the existing installation |
| `./install-antigravity.sh uninstall` | Remove the installed app, `.desktop` file, icon, symlink, and managed AppArmor profile (user data in `~/.config/Antigravity` is kept unless `--purge-data` is passed) |
| `./install-antigravity.sh status` | Show installed version, latest official version, desktop/CLI paths, and Terminal Sandbox readiness |
| `./install-antigravity.sh sandbox` | Configure or repair only the Linux Terminal Sandbox prerequisites |

## Options

| Flag | Description |
| --- | --- |
| `--system` | System-wide install in `/opt/antigravity` *(default)* |
| `--user` | User-local install in `~/.local/share/antigravity` |
| `--prefix <dir>` | Custom application install directory |
| `--with-cli` | Opt-in: install `agy` via Google's official installer (`https://antigravity.google/cli/install.sh`) or remove `agy` on `uninstall` |
| `--tarball <path>` | Install/update from a local `Antigravity.tar.gz` archive |
| `--url <url>` | Download from an explicit `Antigravity.tar.gz` URL |
| `--no-sandbox-setup` | Skip AppArmor / `userns` sandbox setup |
| `-f, --force` | Force reinstall/update even if already at the latest version or running |
| `-y, --yes` | Non-interactive mode (accept prompts automatically) |
| `--purge-data` | With `uninstall`, also delete `~/.config/Antigravity` and `~/.config/antigravity` |
| `--dry-run` | Print planned actions without changing the system |

## How Linux Terminal Sandbox & Auto Mode Setup Works

On Linux, Antigravity's **Terminal Sandbox** (required for **Default** and **Auto** permission presets) uses unprivileged kernel user namespaces. On Ubuntu 24.04+ and 26.04+, `kernel.apparmor_restrict_unprivileged_userns = 1` blocks unprivileged processes from creating user namespaces unless they have an AppArmor profile.

When `install` or `sandbox` runs:

1. It first tests `unshare -Ur true`. If user namespaces already work on your distro, no system changes are made.
2. If Ubuntu's AppArmor restriction is active, it installs a scoped profile at `/etc/apparmor.d/antigravity` granting `userns` only to:
   - `<app_dir>/antigravity`
   - `<app_dir>/resources/bin/language_server`
   - `~/.local/bin/agy` *(automatically included if Antigravity CLI is detected, since the official CLI installer does not add an AppArmor profile)*
3. It reloads the profile with `apparmor_parser -r /etc/apparmor.d/antigravity`.
4. After restarting Antigravity, select **Auto** under **Settings → General → Global Permissions → Permission Preset** (or from the chat composer permissions picker).

On Debian kernels with `kernel.unprivileged_userns_clone = 0`, the script offers to enable it via `/etc/sysctl.d/99-antigravity-userns.conf`.

## Installed Paths

| Component | System-wide (default) | User-local (`--user`) |
| --- | --- | --- |
| App directory | `/opt/antigravity` | `~/.local/share/antigravity` |
| CLI symlink | `/usr/local/bin/antigravity` | `~/.local/bin/antigravity` |
| Desktop entry | `/usr/share/applications/antigravity.desktop` | `~/.local/share/applications/antigravity.desktop` |
| Icon | `/usr/share/icons/hicolor/512x512/apps/antigravity.png` | `~/.local/share/icons/hicolor/512x512/apps/antigravity.png` |
| AppArmor profile | `/etc/apparmor.d/antigravity` *(only when needed)* | `/etc/apparmor.d/antigravity` *(only when needed)* |

## Requirements

- Linux (`x86_64` or `arm64`) with `bash`, `curl`, `tar`
- `python3` *(optional, used to extract the official `icon.png` directly from `resources/app.asar`)*
- `sudo` *(only for system-wide installs or loading `/etc/apparmor.d/antigravity`)*

## License

[MIT](LICENSE)
