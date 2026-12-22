#!/usr/bin/env bash
#
# maintain.sh - keep an Ubuntu LTS server patched without moving it to a new release.
#
# What it does (every step is safe to run again and again):
#   1. Turns off the "New release ... available" upgrade prompt (Prompt=never).
#   2. Moves stray apt backup files out of sources.list.d (stops the "N: Ignoring file" notice).
#   3. Attaches Ubuntu Pro (extra ESM security updates) if it is not attached yet and a
#      token file is available. The token is never written to the log or the command line.
#   4. Installs all package updates (apt), keeping your existing config files.
#   5. If Secure Boot is disabled, turns off fwupd's Secure Boot list updates
#      (KEK / db / dbx), which this BIOS rejects and which do nothing with Secure Boot off.
#      Reports any real firmware updates (BIOS, SSD) - it never installs firmware itself.
#   6. Tells you if a reboot is needed (and reboots only if you pass --reboot).
#
# Usage:
#   sudo ./maintain.sh            apply everything
#   sudo ./maintain.sh --check    only report what is pending, change nothing
#   sudo ./maintain.sh --reboot   apply everything, then reboot in 1 minute if needed
#   ./maintain.sh --help

set -euo pipefail

LOG_FILE=/var/log/server-maintenance.log
LOCK_FILE=/run/lock/server-maintenance.lock
RELEASE_UPGRADES_CONF=/etc/update-manager/release-upgrades
RELEASE_NOTICE_CACHE=/var/lib/ubuntu-release-upgrader/release-upgrade-available
APT_SOURCES_DIR=/etc/apt/sources.list.d
APT_BACKUP_DIR=/root/apt-sources-backup
FWUPD_CONF_FILES=(/etc/fwupd/fwupd.conf /var/etc/fwupd/fwupd.conf)
SECURE_BOOT_PLUGINS=(uefi_kek uefi_db uefi_dbx)
SECURE_BOOT_VAR=/sys/firmware/efi/efivars/SecureBoot-8be4df61-93ca-11d2-aa0d-00e098032b8c
PRO_TOKEN_FILE_DEFAULT=/etc/server-maintenance/pro-token

CHECK_ONLY=0
DO_REBOOT=0
DO_AUTOREMOVE=1
PRO_TOKEN_FILE=""
PRO_CONFIG_TMP=""
ORIG_ARGS=("$@")

usage() {
    sed -n '3,/^$/p' "$0" | sed 's/^# \{0,1\}//'
    cat <<'EOF'
Options:
  --check                Report only. Refreshes the package list but installs and changes nothing.
  --reboot               Reboot (in 1 minute) at the end if an update needs it.
  --no-autoremove        Do not remove packages that are no longer needed (old kernels etc.).
  --pro-token-file FILE  Attach Ubuntu Pro with the token on the first line of FILE, if this
                         machine is not attached yet. A missing FILE is skipped quietly.
                         Without this option, /etc/server-maintenance/pro-token is used if it exists.
  -h, --help             Show this help.

Log file: /var/log/server-maintenance.log
EOF
}

while [ $# -gt 0 ]; do
    case "$1" in
        --check) CHECK_ONLY=1 ;;
        --reboot) DO_REBOOT=1 ;;
        --no-autoremove) DO_AUTOREMOVE=0 ;;
        --pro-token-file)
            if [ $# -lt 2 ]; then
                echo "--pro-token-file needs a file name." >&2
                exit 64
            fi
            PRO_TOKEN_FILE="$2"
            shift
            ;;
        --pro-token-file=*) PRO_TOKEN_FILE="${1#*=}" ;;
        -h | --help) usage; exit 0 ;;
        *) echo "Unknown option: $1 (try --help)" >&2; exit 64 ;;
    esac
    shift
done

if [ "$CHECK_ONLY" -eq 1 ] && [ "$DO_REBOOT" -eq 1 ]; then
    echo "--check and --reboot cannot be used together." >&2
    exit 64
fi

# Re-run with sudo if needed, keeping the same options.
if [ "$(id -u)" -ne 0 ]; then
    exec sudo -- "$0" "${ORIG_ARGS[@]+"${ORIG_ARGS[@]}"}"
fi

# Only one copy at a time.
mkdir -p "$(dirname "$LOCK_FILE")"
exec 9>"$LOCK_FILE"
if ! flock -n 9; then
    echo "Another copy of maintain.sh is already running." >&2
    exit 75
fi

# Everything below also goes to the log file (readable by root only).
touch "$LOG_FILE"
chmod 640 "$LOG_FILE"
exec > >(tee -a "$LOG_FILE") 2>&1
TEE_PID=$!

on_exit() {
    # Never leave a copy of the Ubuntu Pro token behind.
    if [ -n "$PRO_CONFIG_TMP" ]; then rm -f -- "$PRO_CONFIG_TMP"; fi
    # Let tee finish writing before the shell prompt comes back.
    exec 1>&- 2>&-
    wait "$TEE_PID" 2>/dev/null || true
}
trap on_exit EXIT

# ---------------------------------------------------------------- helpers

section() { printf '\n==== %s\n' "$*"; }
info()    { printf '  %s\n' "$*"; }
warn()    { printf '  WARNING: %s\n' "$*"; }

wrap_list() { printf '%s\n' "$*" | fold -s -w 72 | sed 's/^/    /'; }

SUMMARY=()
summary() { SUMMARY+=("$*"); }

export DEBIAN_FRONTEND=noninteractive
export NEEDRESTART_MODE=a
APT_OPTS=(
    -y
    -o DPkg::Lock::Timeout=600
    -o Dpkg::Options::=--force-confdef
    -o Dpkg::Options::=--force-confold
)

apt_update() {
    local try
    for try in 1 2 3; do
        if apt-get -q "${APT_OPTS[@]}" update; then
            return 0
        fi
        warn "apt-get update failed (attempt $try of 3), retrying in 30 seconds..."
        sleep 30
    done
    return 1
}

# Prints: enabled, disabled, legacy (not booted with UEFI) or unknown.
secure_boot_state() {
    if [ ! -d /sys/firmware/efi ]; then
        echo legacy
        return
    fi
    if [ ! -r "$SECURE_BOOT_VAR" ]; then
        echo unknown
        return
    fi
    # efivarfs files start with 4 bytes of attributes, then the 1-byte value.
    case "$(od -An -t u1 -j4 -N1 "$SECURE_BOOT_VAR" | tr -d ' \n')" in
        1) echo enabled ;;
        0) echo disabled ;;
        *) echo unknown ;;
    esac
}

# Prints fwupd's current DisabledPlugins value (later files override earlier ones).
fwupd_disabled_plugins() {
    local f value=""
    for f in "${FWUPD_CONF_FILES[@]}"; do
        [ -r "$f" ] || continue
        if grep -q '^DisabledPlugins=' "$f"; then
            value="$(sed -n 's/^DisabledPlugins=//p' "$f" | tail -n 1)"
        fi
    done
    printf '%s' "$value"
}

# Prints the plugins from SECURE_BOOT_PLUGINS that are not yet disabled.
fwupd_missing_plugins() {
    local current plugin missing=()
    current=";$(fwupd_disabled_plugins);"
    for plugin in "${SECURE_BOOT_PLUGINS[@]}"; do
        case "$current" in
            *";$plugin;"*) ;;
            *) missing+=("$plugin") ;;
        esac
    done
    printf '%s\n' "${missing[@]+"${missing[@]}"}"
}

# Succeeds if this machine is attached to Ubuntu Pro.
pro_is_attached() {
    pro status --format json 2>/dev/null |
        python3 -c 'import json, sys; sys.exit(0 if json.load(sys.stdin).get("attached") else 1)' 2>/dev/null
}

# Attaches Ubuntu Pro with the token on the first line of file $1.
# The token goes to "pro attach" through a temporary root-only config file, never on the
# command line (where other users could see it) and never into the log.
pro_attach_with_token_file() {
    local token_file=$1 token rc=0
    token="$(head -n 1 -- "$token_file" | tr -d ' \t\r\n')"
    if [ -z "$token" ]; then
        warn "$token_file is empty."
        return 1
    fi
    if ! [[ $token =~ ^[A-Za-z0-9_-]+$ ]]; then
        warn "The token in $token_file has unexpected characters, so it was not used."
        return 1
    fi
    if [ -n "$(find "$token_file" -maxdepth 0 -perm /044 2>/dev/null)" ]; then
        warn "$token_file can be read by other users. Fix with: sudo chmod 600 $token_file"
    fi
    PRO_CONFIG_TMP="$(mktemp)" # mode 600, owned by root
    printf 'token: %s\n' "$token" >"$PRO_CONFIG_TMP"
    token=""
    pro attach --attach-config "$PRO_CONFIG_TMP" </dev/null || rc=$?
    rm -f -- "$PRO_CONFIG_TMP"
    PRO_CONFIG_TMP=""
    return "$rc"
}

# ---------------------------------------------------------------- start

# shellcheck source=/dev/null
. /etc/os-release
if [ "${ID:-}" != ubuntu ]; then
    echo "This script is for Ubuntu (found: ${PRETTY_NAME:-unknown})." >&2
    exit 1
fi

if [ "$CHECK_ONLY" -eq 1 ]; then MODE="check only"; else MODE="apply"; fi
section "$(hostname) - $(date '+%Y-%m-%d %H:%M:%S %Z') - mode: $MODE"
info "$PRETTY_NAME, kernel $(uname -r)"

# ---------------------------------------------------------------- 1. release upgrade prompt

section "1. New release prompt"
if [ -f "$RELEASE_UPGRADES_CONF" ]; then
    current_prompt="$(sed -n 's/^Prompt=//p' "$RELEASE_UPGRADES_CONF" | tail -n 1)"
    if [ "$current_prompt" = never ]; then
        info "Already off (Prompt=never)."
        summary "Release prompt: off"
    elif [ "$CHECK_ONLY" -eq 1 ]; then
        info "Currently Prompt=${current_prompt:-<not set>}; would set Prompt=never."
        summary "Release prompt: WOULD TURN OFF"
    else
        if grep -q '^Prompt=' "$RELEASE_UPGRADES_CONF"; then
            sed -i 's/^Prompt=.*/Prompt=never/' "$RELEASE_UPGRADES_CONF"
        else
            printf '\n[DEFAULT]\nPrompt=never\n' >>"$RELEASE_UPGRADES_CONF"
        fi
        rm -f "$RELEASE_NOTICE_CACHE"
        info "Changed Prompt=${current_prompt:-<not set>} to Prompt=never."
        summary "Release prompt: turned off"
    fi
else
    info "$RELEASE_UPGRADES_CONF not found (update-manager-core not installed); nothing to do."
    summary "Release prompt: not applicable"
fi

# ---------------------------------------------------------------- 2. stray apt files

section "2. Stray files in $APT_SOURCES_DIR"
shopt -s nullglob
stray_files=("$APT_SOURCES_DIR"/*.bak-*)
shopt -u nullglob
if [ ${#stray_files[@]} -eq 0 ]; then
    info "None."
elif [ "$CHECK_ONLY" -eq 1 ]; then
    for f in "${stray_files[@]}"; do info "Would move $f to $APT_BACKUP_DIR/"; done
else
    mkdir -p "$APT_BACKUP_DIR"
    for f in "${stray_files[@]}"; do
        mv -- "$f" "$APT_BACKUP_DIR/"
        info "Moved $f to $APT_BACKUP_DIR/"
    done
fi

# ---------------------------------------------------------------- 3. Ubuntu Pro

section "3. Ubuntu Pro"
token_file="$PRO_TOKEN_FILE"
if [ -z "$token_file" ] && [ -f "$PRO_TOKEN_FILE_DEFAULT" ]; then
    token_file="$PRO_TOKEN_FILE_DEFAULT"
fi

if ! command -v pro >/dev/null 2>&1; then
    info "The Ubuntu Pro client is not installed; skipping."
    summary "Ubuntu Pro: client not installed"
elif pro_is_attached; then
    info "Attached (extra ESM security updates are on)."
    summary "Ubuntu Pro: attached"
elif [ -z "$token_file" ] || [ ! -f "$token_file" ]; then
    info "Not attached. To attach, run: sudo pro attach"
    info "(or give this script a token file with --pro-token-file FILE)"
    summary "Ubuntu Pro: not attached"
elif [ "$CHECK_ONLY" -eq 1 ]; then
    info "Not attached; would attach using the token in $token_file."
    summary "Ubuntu Pro: WOULD ATTACH"
elif pro_attach_with_token_file "$token_file"; then
    info "Attached using the token in $token_file."
    summary "Ubuntu Pro: attached now"
else
    warn "Attaching Ubuntu Pro failed (see above). Updates continue without ESM."
    summary "Ubuntu Pro: ATTACH FAILED"
fi

# ---------------------------------------------------------------- 4. package updates

section "4. Package updates"
if ! apt_update; then
    warn "Could not refresh the package list. Check the network and the repositories above."
    summary "Packages: FAILED to refresh package list"
else
    mapfile -t pending < <(apt-get -s --with-new-pkgs upgrade 2>/dev/null | awk '/^Inst /{print $2}')
    if [ ${#pending[@]} -eq 0 ]; then
        info "Everything is up to date."
        summary "Packages: up to date"
    elif [ "$CHECK_ONLY" -eq 1 ]; then
        info "${#pending[@]} package(s) can be upgraded:"
        wrap_list "${pending[@]}"
        summary "Packages: ${#pending[@]} PENDING"
    else
        info "Upgrading ${#pending[@]} package(s)..."
        apt-get -q "${APT_OPTS[@]}" --with-new-pkgs upgrade
        summary "Packages: upgraded ${#pending[@]}"
    fi

    # Anything newer that apt held back (phased updates usually arrive within days).
    mapfile -t held < <(apt list --upgradable 2>/dev/null | awk -F/ '/\//{print $1}')
    if [ ${#held[@]} -gt 0 ] && [ "$CHECK_ONLY" -eq 0 ]; then
        info "Held back for now (phased rollout or kept back by apt), will come in a later run:"
        wrap_list "${held[@]}"
    fi

    if [ "$CHECK_ONLY" -eq 0 ]; then
        if [ "$DO_AUTOREMOVE" -eq 1 ]; then
            apt-get -q "${APT_OPTS[@]}" autoremove
        fi
        apt-get -q "${APT_OPTS[@]}" autoclean
    fi
fi

# ---------------------------------------------------------------- 5. firmware

section "5. Firmware (fwupd)"
sb_state="$(secure_boot_state)"
info "Secure Boot: $sb_state"

if ! command -v fwupdmgr >/dev/null 2>&1; then
    info "fwupd is not installed; skipping."
    summary "Firmware: fwupd not installed"
else
    mapfile -t missing_plugins < <(fwupd_missing_plugins | sed '/^$/d')

    if [ "$sb_state" != disabled ]; then
        info "Secure Boot is not disabled, so the Secure Boot list updates are left alone."
        summary "Secure Boot list updates: left on (Secure Boot is $sb_state)"
    elif [ ${#missing_plugins[@]} -eq 0 ]; then
        info "Secure Boot list updates already turned off (${SECURE_BOOT_PLUGINS[*]})."
        summary "Secure Boot list updates: off"
    elif [ "$CHECK_ONLY" -eq 1 ]; then
        info "Would turn off fwupd plugins: ${missing_plugins[*]}"
        summary "Secure Boot list updates: WOULD TURN OFF"
    else
        current_plugins="$(fwupd_disabled_plugins)"
        new_value="$current_plugins"
        for plugin in "${missing_plugins[@]}"; do
            new_value="${new_value:+$new_value;}$plugin"
        done
        fwupdmgr modify-config fwupd DisabledPlugins "$new_value" --assume-yes </dev/null
        info "Turned off fwupd plugins: ${missing_plugins[*]} (DisabledPlugins=$new_value)"
        summary "Secure Boot list updates: turned off"
        sleep 3 # give the daemon a moment to restart
    fi

    if [ "$CHECK_ONLY" -eq 0 ]; then
        rc=0
        fwupdmgr refresh </dev/null >/dev/null 2>&1 || rc=$?
        if [ "$rc" -ne 0 ] && [ "$rc" -ne 2 ]; then
            warn "fwupdmgr refresh failed (exit $rc); the firmware list may be out of date."
        fi
    fi

    rc=0
    fw_output="$(fwupdmgr get-upgrades --no-unreported-check --no-metadata-check </dev/null 2>&1)" || rc=$?
    if [ "$rc" -eq 2 ]; then
        info "No firmware updates available."
        summary "Firmware: up to date"
    elif [ "$rc" -eq 0 ]; then
        printf '%s\n' "$fw_output" | sed 's/^/    /'
        info "Firmware updates are available (listed above). This script does not install"
        info "firmware. Review them, and install with: sudo fwupdmgr update"
        summary "Firmware: UPDATES AVAILABLE - review with fwupdmgr get-upgrades"
    else
        printf '%s\n' "$fw_output" | sed 's/^/    /'
        warn "fwupdmgr get-upgrades failed (exit $rc)."
        summary "Firmware: check failed"
    fi
fi

# ---------------------------------------------------------------- 6. reboot

section "6. Reboot"
if [ -f /var/run/reboot-required ]; then
    if [ -f /var/run/reboot-required.pkgs ]; then
        info "Reboot required by: $(sort -u /var/run/reboot-required.pkgs | tr '\n' ' ')"
    else
        info "Reboot required."
    fi
    if [ "$DO_REBOOT" -eq 1 ]; then
        shutdown -r +1 "server-maintenance: rebooting in 1 minute to finish updates"
        info "Rebooting in 1 minute (cancel with: sudo shutdown -c)."
        summary "Reboot: REBOOTING in 1 minute"
    else
        info "Reboot when it suits you, or run again with --reboot."
        summary "Reboot: NEEDED"
    fi
else
    info "No reboot needed."
    summary "Reboot: not needed"
fi

# ---------------------------------------------------------------- summary

section "Summary for $(hostname)"
for line in "${SUMMARY[@]}"; do info "$line"; done
echo
