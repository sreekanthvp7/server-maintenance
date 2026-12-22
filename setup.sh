#!/usr/bin/env bash
#
# setup.sh - one command to set up and run server maintenance on this server.
#
# Run it as the normal user (not with sudo), after you SSH in:
#
#   curl -fsSL https://raw.githubusercontent.com/sreekanthvp7/server-maintenance/main/setup.sh | bash
#
# It works the same the first time and every time after:
#   1. Installs git if it is missing.
#   2. Clones the repository to ~/server-maintenance, or updates it with git pull.
#   3. If Ubuntu Pro is not attached yet, asks for your token once (typing is hidden).
#      The token is kept only in a temporary file for this run, then deleted.
#   4. Runs maintain.sh with sudo.
#
# Options are passed on to maintain.sh, for example:
#   curl -fsSL https://raw.githubusercontent.com/sreekanthvp7/server-maintenance/main/setup.sh | bash -s -- --check
#   curl -fsSL https://raw.githubusercontent.com/sreekanthvp7/server-maintenance/main/setup.sh | bash -s -- --reboot

# Everything is inside main(), so nothing runs until the whole file has been downloaded.
main() {
    set -euo pipefail

    local repo_url="${SM_REPO_URL:-https://github.com/sreekanthvp7/server-maintenance.git}"
    local dir="${SM_DIR:-$HOME/server-maintenance}"
    local sudo_cmd=sudo
    [ "$(id -u)" -eq 0 ] && sudo_cmd=""

    echo "==== Server maintenance setup on $(hostname)"

    # 1. git
    if ! command -v git >/dev/null 2>&1; then
        echo "Installing git..."
        $sudo_cmd apt-get update -qq </dev/null
        $sudo_cmd apt-get install -y -qq git </dev/null
    fi

    # 2. get or update the repository
    if [ -d "$dir/.git" ]; then
        echo "Updating $dir..."
        git -C "$dir" pull --ff-only </dev/null
    else
        echo "Downloading to $dir..."
        git clone "$repo_url" "$dir" </dev/null
    fi

    # 3. Ubuntu Pro token, only when needed
    local token_args=()
    if wants_pro_token "$sudo_cmd" "$@"; then
        local token=""
        printf 'Ubuntu Pro is not attached. Paste your token (typing is hidden), or press Enter to skip: ' >/dev/tty
        IFS= read -rs token </dev/tty || token=""
        printf '\n' >/dev/tty
        if [ -n "$token" ]; then
            SM_TOKEN_FILE="$(mktemp)" # mode 600, readable only by you (and root)
            printf '%s\n' "$token" >"$SM_TOKEN_FILE"
            token_args=(--pro-token-file "$SM_TOKEN_FILE")
        else
            echo "Skipping Ubuntu Pro."
        fi
        token=""
    fi

    # 4. run the maintenance
    local rc=0
    $sudo_cmd "$dir/maintain.sh" "${token_args[@]+"${token_args[@]}"}" "$@" </dev/null || rc=$?

    echo "Next time, run the same command again, or: cd ~/server-maintenance && git pull && sudo ./maintain.sh"
    return "$rc"
}

# Succeeds when we should ask for a token: Ubuntu Pro is installed and clearly not attached,
# no token is kept in /etc/server-maintenance/pro-token, this is not a --check run, and
# there is a terminal to ask on.
wants_pro_token() {
    local sudo_cmd=$1
    shift
    local arg
    for arg in "$@"; do
        [ "$arg" = --check ] && return 1
    done
    command -v pro >/dev/null 2>&1 || return 1
    { : >/dev/tty; } 2>/dev/null || return 1
    local attached
    attached="$(pro status --format json 2>/dev/null |
        python3 -c 'import json, sys; print("yes" if json.load(sys.stdin).get("attached") else "no")' 2>/dev/null)" || return 1
    [ "$attached" = no ] || return 1
    if $sudo_cmd test -f /etc/server-maintenance/pro-token </dev/null; then
        return 1
    fi
    return 0
}

SM_TOKEN_FILE=""
cleanup() {
    if [ -n "$SM_TOKEN_FILE" ]; then rm -f -- "$SM_TOKEN_FILE"; fi
}
trap cleanup EXIT

main "$@"
