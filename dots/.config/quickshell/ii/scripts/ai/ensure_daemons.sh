#!/usr/bin/env bash
# Keeps the orb's input helper running, without a systemd unit. The shell calls this while the orb is
# visible and once a minute; it is started only when it is not already running, so it also revives
# one that crashed, and it survives shell reloads.
#   - ydotoold: private pointer/keyboard input behind $XDG_RUNTIME_DIR/ii-companion-input.sock
#
# The voices are not the orb's: they belong to the shell's speech service (scripts/speech/daemons.sh).
#
# Usage: ensure_daemons.sh [start]
run="${XDG_RUNTIME_DIR:-/run/user/$(id -u)}"
here="$(cd "$(dirname "$0")" && pwd)"
python="${ILLOGICAL_IMPULSE_VIRTUAL_ENV:-$HOME/.local/state/quickshell/.venv}/bin/python"

start() {
    local pattern="$1"; shift
    pgrep -u "$(id -u)" -f -- "$pattern" >/dev/null && return 0
    setsid nohup "$@" >/dev/null 2>&1 < /dev/null &
}

stop() {
    local pattern="$1"
    pkill -u "$(id -u)" -f -- "$pattern" 2>/dev/null
    return 0
}

case "${1:-start}" in
    start|"") ;;
    *)
        echo "usage: $0 [start]" >&2
        exit 2
        ;;
esac

command -v ydotoold >/dev/null && start "[y]dotoold --socket-path=$run/ii-companion-input.sock" \
    ydotoold --socket-path="$run/ii-companion-input.sock" --socket-perm=0600
exit 0
