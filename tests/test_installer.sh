#!/usr/bin/env bash
#
# Automated end-to-end tests for install-antigravity.sh.
# Runs entirely inside an isolated temporary HOME directory without touching
# the host system or requiring sudo.
#

set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SCRIPT="${REPO_ROOT}/install-antigravity.sh"

TMP_ROOT="$(mktemp -d "${TMPDIR:-/tmp}/antigravity-test.XXXXXX")"
trap 'rm -rf "$TMP_ROOT"' EXIT

FAKE_HOME="${TMP_ROOT}/home"
mkdir -p "$FAKE_HOME"

PASS=0
FAIL=0

assert_eq() {
    local actual="$1" expected="$2" msg="$3"
    if [[ "$actual" == "$expected" ]]; then
        printf '  PASS: %s\n' "$msg"
        PASS=$((PASS + 1))
    else
        printf '  FAIL: %s (expected=%q, actual=%q)\n' "$msg" "$expected" "$actual" >&2
        FAIL=$((FAIL + 1))
    fi
}

assert_file_exists() {
    local path="$1" msg="$2"
    if [[ -e "$path" || -L "$path" ]]; then
        printf '  PASS: %s\n' "$msg"
        PASS=$((PASS + 1))
    else
        printf '  FAIL: %s (missing: %s)\n' "$msg" "$path" >&2
        FAIL=$((FAIL + 1))
    fi
}

assert_not_exists() {
    local path="$1" msg="$2"
    if [[ ! -e "$path" && ! -L "$path" ]]; then
        printf '  PASS: %s\n' "$msg"
        PASS=$((PASS + 1))
    else
        printf '  FAIL: %s (unexpectedly exists: %s)\n' "$msg" "$path" >&2
        FAIL=$((FAIL + 1))
    fi
}

assert_contains() {
    local haystack="$1" needle="$2" msg="$3"
    if [[ "$haystack" == *"$needle"* ]]; then
        printf '  PASS: %s\n' "$msg"
        PASS=$((PASS + 1))
    else
        printf '  FAIL: %s (missing %q)\n' "$msg" "$needle" >&2
        FAIL=$((FAIL + 1))
    fi
}

# Build a synthetic Antigravity.tar.gz with a valid Chromium-pickle app.asar
build_mock_tarball() {
    local out_tar="$1"
    local version="$2"
    local build_dir="${TMP_ROOT}/mock-${version}"
    mkdir -p "${build_dir}/Antigravity-x64/resources/bin"

    cat > "${build_dir}/Antigravity-x64/antigravity" <<'EOF'
#!/usr/bin/env bash
echo "mock antigravity"
EOF
    chmod +x "${build_dir}/Antigravity-x64/antigravity"

    cat > "${build_dir}/Antigravity-x64/resources/bin/language_server" <<'EOF'
#!/usr/bin/env bash
echo "mock language_server"
EOF
    chmod +x "${build_dir}/Antigravity-x64/resources/bin/language_server"

    python3 - "${build_dir}/Antigravity-x64/resources/app.asar" "$version" <<'PY'
import json, struct, sys

out_path, ver = sys.argv[1], sys.argv[2]
pkg_bytes = json.dumps({"name": "antigravity", "version": ver}).encode("utf-8")
# Valid 1x1 transparent PNG
png_bytes = (
    b"\x89PNG\r\n\x1a\n"
    b"\x00\x00\x00\rIHDR\x00\x00\x00\x01\x00\x00\x00\x01\x08\x06\x00\x00\x00\x1f\x15\xc4\x89"
    b"\x00\x00\x00\nIDATx\x9cc\x00\x01\x00\x00\x05\x00\x01\r\n-\xb4"
    b"\x00\x00\x00\x00IEND\xaeB`\x82"
)
header = {
    "files": {
        "package.json": {"size": len(pkg_bytes), "offset": "0"},
        "icon.png": {"size": len(png_bytes), "offset": str(len(pkg_bytes))},
    }
}
header_bytes = json.dumps(header).encode("utf-8")
pad = (4 - (len(header_bytes) % 4)) % 4
header_padded = header_bytes + (b"\x00" * pad)

# Chromium Pickle layout used by ASAR:
# [uint32=4][uint32=header_pickle_size][uint32=header_str_pickle_size][uint32=header_len][header_padded]
header_str_pickle_size = 4 + len(header_padded)
header_pickle_size = 4 + header_str_pickle_size

with open(out_path, "wb") as f:
    f.write(struct.pack("<IIII", 4, header_pickle_size, header_str_pickle_size, len(header_bytes)))
    f.write(header_padded)
    f.write(pkg_bytes)
    f.write(png_bytes)
PY

    tar -czf "$out_tar" -C "$build_dir" "Antigravity-x64"
}

run_in_fake_home() {
    HOME="$FAKE_HOME" XDG_DATA_HOME="${FAKE_HOME}/.local/share" NO_COLOR=1 bash "$SCRIPT" "$@"
}

printf '=== Test 1: CLI help & version ===\n'
help_out="$(run_in_fake_home --help)"
assert_contains "$help_out" "Antigravity Linux Installer" "--help prints title"
assert_contains "$help_out" "--with-cli" "--help documents --with-cli"
assert_contains "$help_out" "--user" "--help documents --user"
ver_out="$(run_in_fake_home --version)"
assert_contains "$ver_out" "install-antigravity.sh" "--version prints script name"

printf '=== Test 2: User-local install from synthetic tarball ===\n'
TAR_V1="${TMP_ROOT}/antigravity-2.36.0.tar.gz"
build_mock_tarball "$TAR_V1" "2.36.0"
run_in_fake_home install --user --tarball "$TAR_V1" --no-sandbox-setup -y

APP_DIR="${FAKE_HOME}/.local/share/antigravity"
BIN_LINK="${FAKE_HOME}/.local/bin/antigravity"
DESKTOP_FILE="${FAKE_HOME}/.local/share/applications/antigravity.desktop"
ICON_FILE="${FAKE_HOME}/.local/share/icons/hicolor/512x512/apps/antigravity.png"

assert_file_exists "${APP_DIR}/antigravity" "antigravity executable installed"
assert_file_exists "${APP_DIR}/resources/bin/language_server" "language_server installed"
assert_file_exists "$BIN_LINK" "CLI symlink created"
assert_file_exists "$DESKTOP_FILE" ".desktop entry created"
assert_file_exists "$ICON_FILE" "icon.png extracted from app.asar"

png_magic="$(head -c 8 "$ICON_FILE" | od -An -tx1 | tr -d ' \n')"
assert_eq "$png_magic" "89504e470d0a1a0a" "extracted icon has valid PNG magic header"

if command -v desktop-file-validate >/dev/null 2>&1; then
    if desktop-file-validate "$DESKTOP_FILE"; then
        printf '  PASS: desktop-file-validate passed\n'
        PASS=$((PASS + 1))
    else
        printf '  FAIL: desktop-file-validate reported errors\n' >&2
        FAIL=$((FAIL + 1))
    fi
fi

meta_ver="$(grep '^INSTALLED_VERSION=' "${APP_DIR}/.antigravity-installer.env" | cut -d= -f2)"
assert_eq "$meta_ver" "2.36.0" "version extracted from app.asar package.json"

printf '=== Test 3: Status output ===\n'
status_out="$(run_in_fake_home status --user)"
assert_contains "$status_out" "Installed:        yes (2.36.0)" "status reports installed version"
assert_contains "$status_out" "Desktop entry:    ${DESKTOP_FILE} (present)" "status reports desktop entry"

printf '=== Test 4: Update to newer synthetic tarball ===\n'
TAR_V2="${TMP_ROOT}/antigravity-2.37.0.tar.gz"
build_mock_tarball "$TAR_V2" "2.37.0"
run_in_fake_home update --user --tarball "$TAR_V2" --no-sandbox-setup -y
meta_ver2="$(grep '^INSTALLED_VERSION=' "${APP_DIR}/.antigravity-installer.env" | cut -d= -f2)"
assert_eq "$meta_ver2" "2.37.0" "update replaced version with 2.37.0"

printf '=== Test 5: Dry-run AppArmor profile generation (including agy) ===\n'
mkdir -p "${FAKE_HOME}/.local/bin"
printf '#!/usr/bin/env bash\necho "agy 1.5.16"\n' > "${FAKE_HOME}/.local/bin/agy"
chmod +x "${FAKE_HOME}/.local/bin/agy"
sandbox_dry="$(run_in_fake_home sandbox --user --dry-run 2>&1)"
if [[ -r /proc/sys/kernel/apparmor_restrict_unprivileged_userns && "$(cat /proc/sys/kernel/apparmor_restrict_unprivileged_userns)" == "1" ]]; then
    assert_contains "$sandbox_dry" "profile antigravity-app" "AppArmor profile includes antigravity-app"
    assert_contains "$sandbox_dry" "profile antigravity-language-server" "AppArmor profile includes language_server"
    assert_contains "$sandbox_dry" "profile antigravity-cli" "AppArmor profile includes detected agy CLI"
else
    printf '  PASS: sandbox --dry-run completed cleanly on unrestricted host\n'
    PASS=$((PASS + 1))
fi

printf '=== Test 6: Uninstall preserves user data & agy by default ===\n'
mkdir -p "${FAKE_HOME}/.config/Antigravity"
touch "${FAKE_HOME}/.config/Antigravity/Preferences"
run_in_fake_home uninstall --user -y

assert_not_exists "$APP_DIR" "app dir removed"
assert_not_exists "$BIN_LINK" "CLI symlink removed"
assert_not_exists "$DESKTOP_FILE" ".desktop entry removed"
assert_not_exists "$ICON_FILE" "icon removed"
assert_file_exists "${FAKE_HOME}/.config/Antigravity/Preferences" "user config preserved by default"
assert_file_exists "${FAKE_HOME}/.local/bin/agy" "agy preserved without --with-cli"

printf '=== Test 7: Uninstall --with-cli --purge-data removes agy & user config ===\n'
run_in_fake_home uninstall --user --with-cli --purge-data -y
assert_not_exists "${FAKE_HOME}/.local/bin/agy" "agy removed with --with-cli"
assert_not_exists "${FAKE_HOME}/.config/Antigravity" "user config removed with --purge-data"

if [[ "${RUN_LIVE_TESTS:-0}" == "1" ]]; then
    printf '=== Live Test: Official download URL discovery ===\n'
    live_status="$(run_in_fake_home status --user)"
    assert_contains "$live_status" "Latest official:  2." "live check discovered official release version"
fi

printf '\nSummary: %d passed, %d failed\n' "$PASS" "$FAIL"
[[ "$FAIL" -eq 0 ]]
