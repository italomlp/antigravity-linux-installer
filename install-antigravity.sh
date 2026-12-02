#!/usr/bin/env bash
#
# Unofficial Linux installer, updater, and uninstaller for Google Antigravity App.
# Downloads official release archives directly from Google, configures desktop
# integration (launcher, icon, CLI symlink), and sets up Linux Terminal Sandbox
# prerequisites (AppArmor userns profile on Ubuntu / userns sysctl on Debian).
#
# Repository: https://github.com/italomlp/antigravity-linux-installer
# License: MIT
#

set -euo pipefail

readonly SCRIPT_NAME="install-antigravity.sh"
readonly SCRIPT_VERSION="1.0.0"
readonly GETTING_STARTED_URL="https://antigravity.google/docs/getting-started.md"
readonly DOWNLOAD_PAGE_URL="https://antigravity.google/download?os=linux"
readonly CLI_INSTALLER_URL="https://antigravity.google/cli/install.sh"
readonly APPARMOR_PROFILE_PATH="/etc/apparmor.d/antigravity"
readonly APPARMOR_MARKER="# Managed by antigravity-linux-installer"
readonly SYSCTL_CONF_PATH="/etc/sysctl.d/99-antigravity-userns.conf"
readonly META_FILENAME=".antigravity-installer.env"

# Defaults
COMMAND=""
SCOPE="system"
SCOPE_EXPLICIT=0
CUSTOM_PREFIX=""
LOCAL_TARBALL=""
CUSTOM_URL=""
WITH_CLI=0
NO_SANDBOX_SETUP=0
FORCE=0
ASSUME_YES=0
PURGE_DATA=0
DRY_RUN=0

# Resolved paths (populated by resolve_paths)
USER_HOME=""
APP_DIR=""
BIN_DIR=""
BIN_LINK=""
DESKTOP_DIR=""
DESKTOP_FILE=""
ICON_DIR=""
ICON_FILE=""
CLI_DIR=""
CLI_BIN=""

# Temp dir cleaned up on exit
TMP_DIR=""

# Colors (disabled when non-TTY or NO_COLOR is set)
if [[ -t 1 && -z "${NO_COLOR:-}" ]]; then
    C_RESET=$'\033[0m'
    C_BOLD=$'\033[1m'
    C_RED=$'\033[0;31m'
    C_GREEN=$'\033[0;32m'
    C_YELLOW=$'\033[0;33m'
    C_BLUE=$'\033[0;34m'
else
    C_RESET=""
    C_BOLD=""
    C_RED=""
    C_GREEN=""
    C_YELLOW=""
    C_BLUE=""
fi

log_info() { printf '%s[info]%s %s\n' "$C_BLUE" "$C_RESET" "$*"; }
log_ok()   { printf '%s[ok]%s   %s\n' "$C_GREEN" "$C_RESET" "$*"; }
log_warn() { printf '%s[warn]%s %s\n' "$C_YELLOW" "$C_RESET" "$*" >&2; }
log_err()  { printf '%s[err]%s  %s\n' "$C_RED" "$C_RESET" "$*" >&2; }
die()      { log_err "$*"; exit 1; }

cleanup() {
    if [[ -n "$TMP_DIR" && -d "$TMP_DIR" ]]; then
        rm -rf "$TMP_DIR"
    fi
}
trap cleanup EXIT

make_tmp_dir() {
    if [[ -z "$TMP_DIR" ]]; then
        TMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/antigravity-installer.XXXXXX")"
    fi
}

usage() {
    cat <<EOF
${C_BOLD}Antigravity Linux Installer${C_RESET} (v${SCRIPT_VERSION})
Unofficial installer, updater, and uninstaller for Google Antigravity App on Linux.

${C_BOLD}Usage:${C_RESET}
  ${SCRIPT_NAME} [command] [options]

${C_BOLD}Commands:${C_RESET}
  install     Install or update Antigravity App (default)
  update      Update Antigravity App if a newer official release is available
  uninstall   Remove Antigravity App, desktop entry, icon, and managed AppArmor profile
  status      Show installed version, latest release, paths, and sandbox readiness
  sandbox     Configure or repair Linux Terminal Sandbox prerequisites only
  help        Show this help message

${C_BOLD}Options:${C_RESET}
  --system              Install system-wide in /opt/antigravity (default)
  --user                Install user-local in ~/.local/share/antigravity
  --prefix <dir>        Override the application installation directory
  --with-cli            Also install (via Google's official installer) or uninstall 'agy' CLI
  --tarball <path>      Install or update from a local Antigravity.tar.gz file
  --url <url>           Download from a specific Antigravity.tar.gz URL
  --no-sandbox-setup    Skip AppArmor / userns sandbox configuration
  -f, --force           Force reinstall/update even if already up to date or running
  -y, --yes             Assume "yes" for interactive prompts
  --purge-data          With 'uninstall', also remove ~/.config/Antigravity & ~/.config/antigravity
  --dry-run             Show planned actions without modifying the system
  -V, --version         Print installer version and exit
  -h, --help            Show this help message and exit

${C_BOLD}Examples:${C_RESET}
  ${SCRIPT_NAME}                        # System-wide install/update + sandbox setup
  ${SCRIPT_NAME} install --with-cli     # Also install the official 'agy' CLI
  ${SCRIPT_NAME} install --user         # User-local install in ~/.local/share/antigravity
  ${SCRIPT_NAME} update                 # Update to the latest official release
  ${SCRIPT_NAME} status                 # Check versions and Terminal Sandbox readiness
  ${SCRIPT_NAME} sandbox                # Only configure Ubuntu AppArmor / userns sandbox
  ${SCRIPT_NAME} uninstall              # Remove Antigravity App (keeps user data)
EOF
}

require_cmd() {
    command -v "$1" >/dev/null 2>&1 || die "Required command '$1' not found. Please install it first."
}

confirm() {
    local prompt="$1"
    local default="${2:-n}"
    if [[ "$ASSUME_YES" -eq 1 ]]; then
        return 0
    fi
    if [[ "$DRY_RUN" -eq 1 ]]; then
        return 0
    fi
    local suffix="[y/N]"
    [[ "$default" == "y" ]] && suffix="[Y/n]"
    local reply=""
    if [[ -t 0 ]]; then
        read -r -p "${prompt} ${suffix} " reply || reply=""
    elif [[ -r /dev/tty ]]; then
        read -r -p "${prompt} ${suffix} " reply </dev/tty || reply=""
    else
        reply="$default"
    fi
    reply="${reply:-$default}"
    case "$reply" in
        [yY]|[yY][eE][sS]) return 0 ;;
        *) return 1 ;;
    esac
}

run_cmd() {
    if [[ "$DRY_RUN" -eq 1 ]]; then
        printf '[dry-run] %s\n' "$*"
        return 0
    fi
    "$@"
}

run_priv() {
    if [[ "$DRY_RUN" -eq 1 ]]; then
        if [[ "$EUID" -eq 0 ]]; then
            printf '[dry-run] %s\n' "$*"
        else
            printf '[dry-run] sudo %s\n' "$*"
        fi
        return 0
    fi
    if [[ "$EUID" -eq 0 ]]; then
        "$@"
    else
        require_cmd sudo
        sudo "$@"
    fi
}

run_scope() {
    if [[ "$SCOPE" == "system" ]]; then
        run_priv "$@"
    else
        run_cmd "$@"
    fi
}

write_file_scope() {
    local target="$1"
    local content="$2"
    if [[ "$DRY_RUN" -eq 1 ]]; then
        printf '[dry-run] write %s:\n%s\n' "$target" "$content"
        return 0
    fi
    if [[ "$SCOPE" == "system" && "$EUID" -ne 0 ]]; then
        require_cmd sudo
        printf '%s\n' "$content" | sudo tee "$target" >/dev/null
    else
        printf '%s\n' "$content" > "$target"
    fi
}

write_file_priv() {
    local target="$1"
    local content="$2"
    if [[ "$DRY_RUN" -eq 1 ]]; then
        printf '[dry-run] write (root) %s:\n%s\n' "$target" "$content"
        return 0
    fi
    if [[ "$EUID" -eq 0 ]]; then
        printf '%s\n' "$content" > "$target"
    else
        require_cmd sudo
        printf '%s\n' "$content" | sudo tee "$target" >/dev/null
    fi
}

resolve_user_home() {
    if [[ "$EUID" -eq 0 && -n "${SUDO_USER:-}" && "${SUDO_USER}" != "root" ]]; then
        local pw_home=""
        if command -v getent >/dev/null 2>&1; then
            pw_home="$(getent passwd "$SUDO_USER" | cut -d: -f6 || true)"
        fi
        if [[ -n "$pw_home" ]]; then
            USER_HOME="$pw_home"
            return
        fi
    fi
    USER_HOME="${HOME}"
}

resolve_paths() {
    resolve_user_home
    local xdg_data="${XDG_DATA_HOME:-${USER_HOME}/.local/share}"

    if [[ "$SCOPE" == "system" ]]; then
        APP_DIR="${CUSTOM_PREFIX:-/opt/antigravity}"
        BIN_DIR="/usr/local/bin"
        DESKTOP_DIR="/usr/share/applications"
        ICON_DIR="/usr/share/icons/hicolor/512x512/apps"
    else
        APP_DIR="${CUSTOM_PREFIX:-${xdg_data}/antigravity}"
        BIN_DIR="${USER_HOME}/.local/bin"
        DESKTOP_DIR="${xdg_data}/applications"
        ICON_DIR="${xdg_data}/icons/hicolor/512x512/apps"
    fi

    # Trim trailing slash (except root)
    APP_DIR="${APP_DIR%/}"
    BIN_LINK="${BIN_DIR}/antigravity"
    DESKTOP_FILE="${DESKTOP_DIR}/antigravity.desktop"
    ICON_FILE="${ICON_DIR}/antigravity.png"

    # Keep 'agy' in user's ~/.local/bin so its built-in background self-updater works
    CLI_DIR="${USER_HOME}/.local/bin"
    CLI_BIN="${CLI_DIR}/agy"
}

detect_arch_slug() {
    local os arch
    os="$(uname -s)"
    [[ "$os" == "Linux" ]] || die "This installer supports Linux only (detected: ${os})."

    arch="$(uname -m)"
    case "$arch" in
        x86_64|amd64)  printf '%s' "linux-x64" ;;
        aarch64|arm64) printf '%s' "linux-arm" ;;
        *) die "Unsupported Linux architecture: ${arch} (supported: x86_64, aarch64)." ;;
    esac
}

fetch_latest_url() {
    local arch_slug="$1"
    require_cmd curl
    local pattern="https://storage\\.googleapis\\.com/antigravity-public/antigravity-hub/[^)\"'<>[:space:]]+/${arch_slug}/Antigravity\\.tar\\.gz"
    local url=""

    url="$(curl -fsSL "$GETTING_STARTED_URL" 2>/dev/null | grep -oE "$pattern" | head -n 1 || true)"
    if [[ -z "$url" ]]; then
        url="$(curl -fsSL "$DOWNLOAD_PAGE_URL" 2>/dev/null | grep -oE "$pattern" | head -n 1 || true)"
    fi
    [[ -n "$url" ]] || return 1
    printf '%s' "$url"
}

version_from_url() {
    local url="$1"
    if [[ "$url" =~ /antigravity-hub/([^/]+)/linux-(x64|arm)/Antigravity\.tar\.gz ]]; then
        printf '%s' "${BASH_REMATCH[1]}"
        return 0
    fi
    return 1
}

read_asar_package_version() {
    local asar_path="$1"
    [[ -f "$asar_path" ]] || return 1
    command -v python3 >/dev/null 2>&1 || return 1
    python3 - "$asar_path" 2>/dev/null <<'PY'
import json, struct, sys
path = sys.argv[1]
with open(path, "rb") as f:
    f.read(4)
    hdr_pickle = struct.unpack("<I", f.read(4))[0]
    f.read(4)
    hdr_len = struct.unpack("<I", f.read(4))[0]
    hdr = json.loads(f.read(hdr_len).decode("utf-8"))
    pj = hdr.get("files", {}).get("package.json")
    if not pj:
        sys.exit(1)
    f.seek(8 + hdr_pickle + int(pj["offset"]))
    pkg = json.loads(f.read(int(pj["size"])).decode("utf-8"))
    ver = pkg.get("version", "")
    if not ver:
        sys.exit(1)
    print(ver)
PY
}

extract_asar_icon() {
    local asar_path="$1"
    local out_path="$2"
    [[ -f "$asar_path" ]] || return 1
    command -v python3 >/dev/null 2>&1 || return 1
    python3 - "$asar_path" "$out_path" 2>/dev/null <<'PY'
import json, struct, sys
asar_path, out_path = sys.argv[1], sys.argv[2]
with open(asar_path, "rb") as f:
    f.read(4)
    hdr_pickle = struct.unpack("<I", f.read(4))[0]
    f.read(4)
    hdr_len = struct.unpack("<I", f.read(4))[0]
    hdr = json.loads(f.read(hdr_len).decode("utf-8"))
    icon = hdr.get("files", {}).get("icon.png")
    if not icon:
        sys.exit(1)
    f.seek(8 + hdr_pickle + int(icon["offset"]))
    data = f.read(int(icon["size"]))
    if not data.startswith(b"\x89PNG\r\n\x1a\n"):
        sys.exit(1)
with open(out_path, "wb") as out:
    out.write(data)
PY
}

read_installed_version() {
    local dir="$1"
    local meta="${dir}/${META_FILENAME}"
    if [[ -f "$meta" ]]; then
        local ver
        ver="$(grep -E '^INSTALLED_VERSION=' "$meta" 2>/dev/null | head -n 1 | cut -d= -f2- || true)"
        if [[ -n "$ver" ]]; then
            printf '%s' "$ver"
            return 0
        fi
    fi
    if [[ -f "${dir}/resources/app.asar" ]]; then
        read_asar_package_version "${dir}/resources/app.asar" || true
        return 0
    fi
    return 1
}

is_antigravity_running() {
    local bin_path="${APP_DIR}/antigravity"
    if command -v pgrep >/dev/null 2>&1; then
        pgrep -f -- "^${bin_path}([[:space:]]|$)" >/dev/null 2>&1
        return $?
    fi
    return 1
}

find_agy_paths() {
    local -a candidates=()
    local -A seen=()
    local p resolved

    [[ -x "$CLI_BIN" ]] && candidates+=("$CLI_BIN")
    [[ -x "${BIN_DIR}/agy" ]] && candidates+=("${BIN_DIR}/agy")
    [[ -x "/usr/local/bin/agy" ]] && candidates+=("/usr/local/bin/agy")
    [[ -x "${USER_HOME}/.local/bin/agy" ]] && candidates+=("${USER_HOME}/.local/bin/agy")
    if command -v agy >/dev/null 2>&1; then
        candidates+=("$(command -v agy)")
    fi

    for p in "${candidates[@]}"; do
        if [[ -x "$p" ]]; then
            resolved="$(readlink -f "$p" 2>/dev/null || printf '%s' "$p")"
            if [[ -z "${seen[$resolved]+x}" ]]; then
                seen["$resolved"]=1
                printf '%s\n' "$resolved"
            fi
        fi
    done
}

install_cli_official() {
    if [[ -x "$CLI_BIN" ]]; then
        log_ok "Antigravity CLI (agy) is already installed at ${CLI_BIN} (self-updates automatically)."
        return 0
    fi
    log_info "Installing Antigravity CLI (agy) into ${CLI_DIR} via official installer..."
    if [[ "$DRY_RUN" -eq 1 ]]; then
        printf '[dry-run] curl -fsSL %s | bash -s -- --dir %s\n' "$CLI_INSTALLER_URL" "$CLI_DIR"
        return 0
    fi
    require_cmd curl
    if [[ "$EUID" -eq 0 && -n "${SUDO_USER:-}" && "${SUDO_USER}" != "root" ]]; then
        sudo -u "$SUDO_USER" bash -c 'curl -fsSL "$1" | bash -s -- --dir "$2"' _ "$CLI_INSTALLER_URL" "$CLI_DIR"
    else
        curl -fsSL "$CLI_INSTALLER_URL" | bash -s -- --dir "$CLI_DIR"
    fi
    log_ok "Antigravity CLI (agy) installed at ${CLI_BIN}."
}

detect_apparmor_abi() {
    if [[ -f /etc/apparmor.d/abi/4.0 ]]; then
        printf '%s' "4.0"
        return 0
    elif [[ -f /etc/apparmor.d/abi/5.0 ]]; then
        printf '%s' "5.0"
        return 0
    fi
    return 1
}

generate_apparmor_profile() {
    local abi="$1"
    local app_bin="${APP_DIR}/antigravity"
    local ls_bin="${APP_DIR}/resources/bin/language_server"
    local agy_paths=()
    local line
    while IFS= read -r line; do
        [[ -n "$line" ]] && agy_paths+=("$line")
    done < <(find_agy_paths)

    cat <<EOF
${APPARMOR_MARKER}
# Grants unprivileged user namespaces (userns) so Antigravity's Linux Terminal
# Sandbox and Auto mode work when kernel.apparmor_restrict_unprivileged_userns=1.

abi <abi/${abi}>,
include <tunables/global>

profile antigravity-app "${app_bin}" flags=(unconfined) {
  userns,
}

profile antigravity-language-server "${ls_bin}" flags=(unconfined) {
  userns,
}
EOF

    local idx=0
    local agy_p suffix
    for agy_p in "${agy_paths[@]}"; do
        suffix=""
        [[ "$idx" -gt 0 ]] && suffix="-${idx}"
        cat <<EOF

profile antigravity-cli${suffix} "${agy_p}" flags=(unconfined) {
  userns,
}
EOF
        idx=$((idx + 1))
    done
}

check_userns_unrestricted() {
    if command -v unshare >/dev/null 2>&1; then
        unshare -Ur true >/dev/null 2>&1
        return $?
    fi
    return 1
}

setup_sandbox() {
    if [[ "$NO_SANDBOX_SETUP" -eq 1 ]]; then
        log_info "Skipping Terminal Sandbox setup (--no-sandbox-setup)."
        return 0
    fi

    if check_userns_unrestricted; then
        log_ok "Unprivileged user namespaces already work on this machine — Terminal Sandbox is ready."
        return 0
    fi

    local apparmor_restrict=""
    if [[ -r /proc/sys/kernel/apparmor_restrict_unprivileged_userns ]]; then
        apparmor_restrict="$(cat /proc/sys/kernel/apparmor_restrict_unprivileged_userns 2>/dev/null || true)"
    fi

    if [[ "$apparmor_restrict" == "1" ]]; then
        log_info "Detected Ubuntu/AppArmor userns restriction (kernel.apparmor_restrict_unprivileged_userns = 1)."
        local abi=""
        if ! abi="$(detect_apparmor_abi)"; then
            log_warn "AppArmor ABI 4.0/5.0 not found under /etc/apparmor.d/abi/."
            log_warn "To enable Terminal Sandbox manually, run:"
            log_warn "  sudo sysctl -w kernel.apparmor_restrict_unprivileged_userns=0"
            return 0
        fi
        if ! command -v apparmor_parser >/dev/null 2>&1; then
            log_warn "'apparmor_parser' not found. Cannot load AppArmor profile automatically."
            return 0
        fi

        local profile_content
        profile_content="$(generate_apparmor_profile "$abi")"
        log_info "Installing scoped AppArmor profile at ${APPARMOR_PROFILE_PATH} (abi/${abi})..."
        write_file_priv "$APPARMOR_PROFILE_PATH" "$profile_content"
        run_priv chmod 644 "$APPARMOR_PROFILE_PATH"
        run_priv apparmor_parser -r "$APPARMOR_PROFILE_PATH"
        log_ok "AppArmor profile loaded. Antigravity Terminal Sandbox & Auto mode are now enabled."
        return 0
    fi

    local userns_clone=""
    if [[ -r /proc/sys/kernel/unprivileged_userns_clone ]]; then
        userns_clone="$(cat /proc/sys/kernel/unprivileged_userns_clone 2>/dev/null || true)"
    fi

    if [[ "$userns_clone" == "0" ]]; then
        log_warn "Unprivileged user namespaces are disabled (kernel.unprivileged_userns_clone = 0)."
        if confirm "Enable kernel.unprivileged_userns_clone=1 via ${SYSCTL_CONF_PATH}?" "y"; then
            write_file_priv "$SYSCTL_CONF_PATH" "${APPARMOR_MARKER}"$'\n'"kernel.unprivileged_userns_clone = 1"
            run_priv sysctl -w kernel.unprivileged_userns_clone=1 >/dev/null
            log_ok "Enabled kernel.unprivileged_userns_clone = 1."
        else
            log_warn "Skipped sysctl change. Terminal Sandbox / Auto mode will remain unavailable."
        fi
        return 0
    fi

    log_warn "Could not create an unprivileged user namespace (e.g., restricted container or custom kernel)."
    log_warn "Antigravity will still run, but Terminal Sandbox and Auto mode may be unavailable."
}

write_desktop_integration() {
    local icon_value="antigravity"
    local asar_path="${APP_DIR}/resources/app.asar"

    run_scope mkdir -p "$BIN_DIR" "$DESKTOP_DIR" "$ICON_DIR"

    # Extract official icon.png directly from resources/app.asar
    make_tmp_dir
    local tmp_icon="${TMP_DIR}/icon.png"
    if [[ "$DRY_RUN" -eq 1 ]]; then
        log_info "[dry-run] Extract icon.png from ${asar_path} -> ${ICON_FILE}"
        icon_value="$ICON_FILE"
    elif extract_asar_icon "$asar_path" "$tmp_icon"; then
        run_scope install -m 644 "$tmp_icon" "$ICON_FILE"
        icon_value="$ICON_FILE"
        log_ok "Installed application icon at ${ICON_FILE}."
    else
        log_warn "Could not extract icon.png from app.asar (python3 missing or format changed); using fallback icon name."
    fi

    # Symlink CLI entrypoint
    run_scope ln -sf "${APP_DIR}/antigravity" "$BIN_LINK"
    log_ok "Linked command '${BIN_LINK}' -> '${APP_DIR}/antigravity'."

    # Write .desktop launcher
    local desktop_content
    desktop_content="$(cat <<EOF
[Desktop Entry]
Version=1.0
Name=Antigravity
GenericName=Agentic Development Platform
Comment=Google Antigravity Agentic Desktop Application
Exec=${APP_DIR}/antigravity %U
Icon=${icon_value}
Terminal=false
Type=Application
Categories=Development;IDE;
StartupNotify=true
StartupWMClass=antigravity
EOF
)"
    write_file_scope "$DESKTOP_FILE" "$desktop_content"
    run_scope chmod 644 "$DESKTOP_FILE"
    log_ok "Created desktop launcher at ${DESKTOP_FILE}."

    # Refresh desktop & icon caches when available
    if [[ "$DRY_RUN" -eq 0 ]]; then
        if command -v update-desktop-database >/dev/null 2>&1; then
            run_scope update-desktop-database "$DESKTOP_DIR" >/dev/null 2>&1 || true
        fi
        local hicolor_root="${ICON_DIR%/512x512/apps}"
        if command -v gtk-update-icon-cache >/dev/null 2>&1 && [[ -d "$hicolor_root" ]]; then
            run_scope gtk-update-icon-cache -f -t "$hicolor_root" >/dev/null 2>&1 || true
        fi
    fi
}

do_install_or_update() {
    local mode="$1" # "install" or "update"
    require_cmd tar

    local arch_slug
    arch_slug="$(detect_arch_slug)"

    local installed_ver=""
    if [[ -d "$APP_DIR" ]]; then
        installed_ver="$(read_installed_version "$APP_DIR" || true)"
    fi

    if [[ "$mode" == "update" && ! -x "${APP_DIR}/antigravity" ]]; then
        die "Antigravity is not installed at ${APP_DIR}. Run '${SCRIPT_NAME} install' instead."
    fi

    local tarball_path=""
    local target_url=""
    local target_ver=""

    if [[ -n "$LOCAL_TARBALL" ]]; then
        [[ -f "$LOCAL_TARBALL" ]] || die "Local tarball not found: ${LOCAL_TARBALL}"
        tarball_path="$LOCAL_TARBALL"
        log_info "Using local archive: ${tarball_path}"
    else
        if [[ -n "$CUSTOM_URL" ]]; then
            target_url="$CUSTOM_URL"
        else
            log_info "Checking latest official Antigravity release (${arch_slug})..."
            target_url="$(fetch_latest_url "$arch_slug")" || die "Failed to discover the latest Antigravity download URL from antigravity.google."
        fi
        target_ver="$(version_from_url "$target_url" || true)"
        log_info "Latest release: ${target_ver:-unknown} (${arch_slug})"

        if [[ -n "$installed_ver" && -n "$target_ver" && "$installed_ver" == "$target_ver" && "$FORCE" -eq 0 ]]; then
            log_ok "Antigravity is already up to date (${installed_ver}) at ${APP_DIR}."
            if [[ "$WITH_CLI" -eq 1 ]]; then
                install_cli_official
            fi
            if [[ "$mode" == "install" ]]; then
                setup_sandbox
            fi
            return 0
        fi
    fi

    if is_antigravity_running; then
        if [[ "$FORCE" -eq 0 ]]; then
            log_warn "Antigravity appears to be currently running from ${APP_DIR}."
            if ! confirm "Close Antigravity before updating, or continue anyway?" "n"; then
                die "Aborted. Please quit Antigravity and re-run '${SCRIPT_NAME} ${mode}'."
            fi
        else
            log_warn "Antigravity is running, proceeding because --force was specified."
        fi
    fi

    make_tmp_dir

    if [[ -z "$tarball_path" ]]; then
        tarball_path="${TMP_DIR}/Antigravity.tar.gz"
        log_info "Downloading ${target_url}..."
        if [[ "$DRY_RUN" -eq 1 ]]; then
            printf '[dry-run] curl -fL --progress-bar %s -o %s\n' "$target_url" "$tarball_path"
        else
            require_cmd curl
            curl -fL --progress-bar "$target_url" -o "$tarball_path"
        fi
    fi

    # Stage extraction and validate payload before swapping
    local staging_dir="${TMP_DIR}/staging"
    if [[ "$DRY_RUN" -eq 1 ]]; then
        printf '[dry-run] tar -xzf %s --strip-components=1 -C %s\n' "$tarball_path" "$staging_dir"
        printf '[dry-run] install staged files into %s\n' "$APP_DIR"
    else
        mkdir -p "$staging_dir"
        log_info "Extracting archive..."
        tar -xzf "$tarball_path" --strip-components=1 -C "$staging_dir"

        [[ -x "${staging_dir}/antigravity" ]] || die "Archive is missing expected 'antigravity' executable."
        [[ -x "${staging_dir}/resources/bin/language_server" ]] || die "Archive is missing expected 'resources/bin/language_server' binary."

        if [[ -z "$target_ver" ]]; then
            target_ver="$(read_asar_package_version "${staging_dir}/resources/app.asar" || printf '%s' "local")"
        fi

        # Write installer metadata inside staged directory
        cat > "${staging_dir}/${META_FILENAME}" <<EOF
INSTALLED_VERSION=${target_ver}
INSTALL_SCOPE=${SCOPE}
INSTALL_ARCH=${arch_slug}
INSTALLED_AT=$(date -u +"%Y-%m-%dT%H:%M:%SZ")
EOF

        # Ensure parent exists and swap atomically
        local parent_dir
        parent_dir="$(dirname "$APP_DIR")"
        local target_new="${APP_DIR}.new.$$"
        local target_old="${APP_DIR}.old.$$"

        run_scope mkdir -p "$parent_dir"
        run_scope rm -rf "$target_new" "$target_old"
        run_scope cp -a "$staging_dir" "$target_new"

        if [[ "$SCOPE" == "system" ]]; then
            run_priv chown -R root:root "$target_new"
            if [[ -f "${target_new}/chrome-sandbox" ]]; then
                run_priv chmod 4755 "${target_new}/chrome-sandbox"
            fi
        fi

        if [[ -e "$APP_DIR" ]]; then
            run_scope mv "$APP_DIR" "$target_old"
        fi
        if ! run_scope mv "$target_new" "$APP_DIR"; then
            # Roll back if swap failed
            if [[ -e "$target_old" ]]; then
                run_scope mv "$target_old" "$APP_DIR" || true
            fi
            die "Failed to move new Antigravity build into ${APP_DIR}."
        fi
        run_scope rm -rf "$target_old"
        log_ok "Installed Antigravity (${target_ver}) to ${APP_DIR}."
    fi

    write_desktop_integration

    if [[ "$WITH_CLI" -eq 1 ]]; then
        install_cli_official
    fi

    setup_sandbox

    printf '\n'
    log_ok "Done! Launch Antigravity from your app menu or run: antigravity"
    if [[ "$SCOPE" == "user" && ":${PATH}:" != *":${BIN_DIR}:"* ]]; then
        log_warn "${BIN_DIR} is not in your PATH. Add 'export PATH=\"\$HOME/.local/bin:\$PATH\"' to your shell profile."
    fi
    if [[ "$NO_SANDBOX_SETUP" -eq 0 ]]; then
        log_info "In Antigravity, select Settings -> General -> Global Permissions -> Permission Preset -> Auto."
    fi
}

do_uninstall() {
    local found_any=0
    [[ -d "$APP_DIR" ]] && found_any=1
    [[ -L "$BIN_LINK" || -f "$BIN_LINK" ]] && found_any=1
    [[ -f "$DESKTOP_FILE" ]] && found_any=1
    [[ -f "$ICON_FILE" ]] && found_any=1

    if [[ "$found_any" -eq 0 && "$WITH_CLI" -eq 0 ]]; then
        log_warn "No Antigravity (${SCOPE}) installation found at ${APP_DIR}."
        if [[ "$SCOPE" == "system" && -d "${USER_HOME}/.local/share/antigravity" ]]; then
            log_info "Hint: a user-local install exists at ${USER_HOME}/.local/share/antigravity — try '--user'."
        elif [[ "$SCOPE" == "user" && -d "/opt/antigravity" ]]; then
            log_info "Hint: a system-wide install exists at /opt/antigravity — try '--system'."
        fi
        return 0
    fi

    if is_antigravity_running; then
        log_warn "Antigravity appears to be running from ${APP_DIR}. Quit it before uninstalling."
        if [[ "$FORCE" -eq 0 ]] && ! confirm "Continue uninstalling anyway?" "n"; then
            die "Uninstall aborted."
        fi
    fi

    log_info "Removing Antigravity (${SCOPE}) from ${APP_DIR}..."
    [[ -d "$APP_DIR" ]] && run_scope rm -rf "$APP_DIR"
    [[ -L "$BIN_LINK" || -f "$BIN_LINK" ]] && run_scope rm -f "$BIN_LINK"
    [[ -f "$DESKTOP_FILE" ]] && run_scope rm -f "$DESKTOP_FILE"
    [[ -f "$ICON_FILE" ]] && run_scope rm -f "$ICON_FILE"

    if [[ "$DRY_RUN" -eq 0 ]]; then
        if command -v update-desktop-database >/dev/null 2>&1 && [[ -d "$DESKTOP_DIR" ]]; then
            run_scope update-desktop-database "$DESKTOP_DIR" >/dev/null 2>&1 || true
        fi
    fi

    if [[ "$WITH_CLI" -eq 1 ]]; then
        if [[ -f "$CLI_BIN" ]]; then
            log_info "Removing Antigravity CLI at ${CLI_BIN}..."
            run_cmd rm -f "$CLI_BIN"
            log_ok "Removed ${CLI_BIN}."
        else
            log_info "Antigravity CLI not found at ${CLI_BIN}."
        fi
    fi

    # Remove AppArmor profile only if managed by this script
    if [[ -f "$APPARMOR_PROFILE_PATH" ]] && grep -qF "$APPARMOR_MARKER" "$APPARMOR_PROFILE_PATH" 2>/dev/null; then
        log_info "Removing managed AppArmor profile at ${APPARMOR_PROFILE_PATH}..."
        if command -v apparmor_parser >/dev/null 2>&1; then
            run_priv apparmor_parser -R "$APPARMOR_PROFILE_PATH" >/dev/null 2>&1 || true
        fi
        run_priv rm -f "$APPARMOR_PROFILE_PATH"
        log_ok "Removed ${APPARMOR_PROFILE_PATH}."
    fi

    if [[ -f "$SYSCTL_CONF_PATH" ]] && grep -qF "$APPARMOR_MARKER" "$SYSCTL_CONF_PATH" 2>/dev/null; then
        log_info "Removing managed sysctl config at ${SYSCTL_CONF_PATH}..."
        run_priv rm -f "$SYSCTL_CONF_PATH"
    fi

    if [[ "$PURGE_DATA" -eq 1 ]]; then
        local cfg_a="${USER_HOME}/.config/Antigravity"
        local cfg_b="${USER_HOME}/.config/antigravity"
        if confirm "Permanently delete user config (${cfg_a} and ${cfg_b})?" "n"; then
            [[ -e "$cfg_a" ]] && run_cmd rm -rf "$cfg_a"
            [[ -e "$cfg_b" ]] && run_cmd rm -rf "$cfg_b"
            log_ok "Purged Antigravity user configuration."
        fi
    fi

    log_ok "Antigravity (${SCOPE}) uninstalled."
}

do_status() {
    local arch_slug
    arch_slug="$(detect_arch_slug)"

    printf '%sAntigravity Linux Status%s\n' "$C_BOLD" "$C_RESET"
    printf '  Scope:            %s\n' "$SCOPE"
    printf '  Architecture:     %s\n' "$arch_slug"
    printf '  Install dir:      %s\n' "$APP_DIR"

    if [[ -x "${APP_DIR}/antigravity" ]]; then
        local cur_ver
        cur_ver="$(read_installed_version "$APP_DIR" || printf '%s' "unknown")"
        printf '  Installed:        %syes%s (%s)\n' "$C_GREEN" "$C_RESET" "$cur_ver"
    else
        printf '  Installed:        %sno%s\n' "$C_YELLOW" "$C_RESET"
        if [[ "$SCOPE" == "system" && -x "${USER_HOME}/.local/share/antigravity/antigravity" ]]; then
            printf '  Note:             user-local install detected at %s/.local/share/antigravity\n' "$USER_HOME"
        elif [[ "$SCOPE" == "user" && -x "/opt/antigravity/antigravity" ]]; then
            printf '  Note:             system-wide install detected at /opt/antigravity\n'
        fi
    fi

    local latest_url="" latest_ver=""
    if latest_url="$(fetch_latest_url "$arch_slug" 2>/dev/null)"; then
        latest_ver="$(version_from_url "$latest_url" || printf '%s' "unknown")"
        printf '  Latest official:  %s\n' "$latest_ver"
    else
        printf '  Latest official:  (unreachable)\n'
    fi

    printf '  Desktop entry:    %s (%s)\n' "$DESKTOP_FILE" "$([[ -f "$DESKTOP_FILE" ]] && echo "present" || echo "missing")"
    printf '  Icon:             %s (%s)\n' "$ICON_FILE" "$([[ -f "$ICON_FILE" ]] && echo "present" || echo "missing")"
    printf '  CLI symlink:      %s (%s)\n' "$BIN_LINK" "$([[ -e "$BIN_LINK" ]] && echo "present" || echo "missing")"

    local agy_found=""
    agy_found="$(find_agy_paths | head -n 1 || true)"
    if [[ -n "$agy_found" ]]; then
        local agy_ver
        agy_ver="$("$agy_found" --version 2>/dev/null | head -n 1 || printf '%s' "installed")"
        printf '  Antigravity CLI:  %s (%s)\n' "$agy_found" "$agy_ver"
    else
        printf '  Antigravity CLI:  not installed\n'
    fi

    printf '\n%sTerminal Sandbox Readiness%s\n' "$C_BOLD" "$C_RESET"
    if check_userns_unrestricted; then
        printf '  User namespaces:  %savailable%s (unrestricted)\n' "$C_GREEN" "$C_RESET"
    else
        local aa_restrict="n/a"
        [[ -r /proc/sys/kernel/apparmor_restrict_unprivileged_userns ]] && \
            aa_restrict="$(cat /proc/sys/kernel/apparmor_restrict_unprivileged_userns 2>/dev/null || echo "n/a")"
        printf '  User namespaces:  %srestricted%s (apparmor_restrict_unprivileged_userns=%s)\n' "$C_YELLOW" "$C_RESET" "$aa_restrict"
        if [[ -f "$APPARMOR_PROFILE_PATH" ]]; then
            if grep -qF "${APP_DIR}/resources/bin/language_server" "$APPARMOR_PROFILE_PATH" 2>/dev/null; then
                printf '  AppArmor profile: %sinstalled%s (%s covers %s)\n' "$C_GREEN" "$C_RESET" "$APPARMOR_PROFILE_PATH" "$APP_DIR"
            else
                printf '  AppArmor profile: %spresent but path mismatch%s (%s does not list %s/resources/bin/language_server)\n' \
                    "$C_YELLOW" "$C_RESET" "$APPARMOR_PROFILE_PATH" "$APP_DIR"
            fi
        else
            printf '  AppArmor profile: %smissing%s (run '\''%s sandbox'\'' to configure)\n' "$C_YELLOW" "$C_RESET" "$SCRIPT_NAME"
        fi
    fi
}

parse_args() {
    while [[ "$#" -gt 0 ]]; do
        case "$1" in
            install|update|uninstall|status|sandbox|help)
                if [[ -n "$COMMAND" ]]; then
                    die "Multiple commands specified: '${COMMAND}' and '$1'."
                fi
                COMMAND="$1"
                ;;
            --system)
                SCOPE="system"
                SCOPE_EXPLICIT=1
                ;;
            --user)
                SCOPE="user"
                SCOPE_EXPLICIT=1
                ;;
            --prefix)
                [[ -n "${2:-}" ]] || die "Option '--prefix' requires a directory path."
                CUSTOM_PREFIX="$2"
                shift
                ;;
            --tarball)
                [[ -n "${2:-}" ]] || die "Option '--tarball' requires a file path."
                LOCAL_TARBALL="$2"
                shift
                ;;
            --url)
                [[ -n "${2:-}" ]] || die "Option '--url' requires a URL."
                CUSTOM_URL="$2"
                shift
                ;;
            --with-cli)
                WITH_CLI=1
                ;;
            --no-sandbox-setup)
                NO_SANDBOX_SETUP=1
                ;;
            -f|--force)
                FORCE=1
                ;;
            -y|--yes)
                ASSUME_YES=1
                ;;
            --purge-data)
                PURGE_DATA=1
                ;;
            --dry-run)
                DRY_RUN=1
                ;;
            -V|--version)
                printf '%s %s\n' "$SCRIPT_NAME" "$SCRIPT_VERSION"
                exit 0
                ;;
            -h|--help)
                usage
                exit 0
                ;;
            *)
                die "Unknown option or command: '$1'. Run '${SCRIPT_NAME} --help' for usage."
                ;;
        esac
        shift
    done

    COMMAND="${COMMAND:-install}"

    # Auto-detect existing user install for update/status/sandbox if user didn't pass --system/--user
    if [[ "$SCOPE_EXPLICIT" -eq 0 && -z "$CUSTOM_PREFIX" ]]; then
        resolve_user_home
        if [[ "$COMMAND" == "update" || "$COMMAND" == "status" || "$COMMAND" == "sandbox" ]]; then
            if [[ ! -x "/opt/antigravity/antigravity" && -x "${XDG_DATA_HOME:-${USER_HOME}/.local/share}/antigravity/antigravity" ]]; then
                SCOPE="user"
            fi
        fi
    fi
}

main() {
    parse_args "$@"
    resolve_paths

    case "$COMMAND" in
        help)      usage ;;
        install)   do_install_or_update "install" ;;
        update)    do_install_or_update "update" ;;
        uninstall) do_uninstall ;;
        status)    do_status ;;
        sandbox)   setup_sandbox ;;
        *)         die "Unhandled command: ${COMMAND}" ;;
    esac
}

main "$@"
