#!/usr/bin/env bash
# Starts and stops the shell's local voices. They are started on demand by the shell and by speak.py,
# not by systemd, and survive shell reloads (a loaded model is slow to start).
#
# Usage: daemons.sh start-kokoro | stop-kokoro | start-phonon | stop-phonon
#   kokoro   English voice, ~440 MiB while loaded; kept warm only while something can need it.
#   phonon   Arabic voice, ~300 MiB; exits by itself after `--idle` seconds without a request.
run="${XDG_RUNTIME_DIR:-/run/user/$(id -u)}"
here="$(cd "$(dirname "$0")" && pwd)"
python="${ILLOGICAL_IMPULSE_VIRTUAL_ENV:-$HOME/.local/state/quickshell/.venv}/bin/python"
config="$HOME/.config/illogical-impulse/config.json"

start() {
    local pattern="$1"; shift
    pgrep -u "$(id -u)" -f -- "$pattern" >/dev/null && return 0
    setsid nohup "$@" >/dev/null 2>&1 < /dev/null &
}

stop() {
    pkill -u "$(id -u)" -f -- "$1" 2>/dev/null
    rm -f "$run/$2"
    return 0
}

case "${1:-}" in
    start-kokoro)
        [ -x "$python" ] && start "[l]ocal_voice.py" env OMP_NUM_THREADS=2 nice -n 5 "$python" "$here/local_voice.py" ;;
    stop-kokoro)  stop "[l]ocal_voice.py" ii-companion-voice.sock ;;
    start-phonon)
        idle=120
        [ -r "$config" ] && idle="$("$python" -I -c 'import json,sys; print(int(json.load(open(sys.argv[1])).get("speech",{}).get("phononIdleSecs",120)))' "$config" 2>/dev/null || echo 120)"
        [ -x "$python" ] && start "[p]honon_voice.py" env OMP_NUM_THREADS=4 nice -n 5 "$python" "$here/phonon_voice.py" --idle "$idle" ;;
    stop-phonon)  stop "[p]honon_voice.py" ii-phonon-voice.sock ;;
    *) echo "usage: $0 start-kokoro|stop-kokoro|start-phonon|stop-phonon" >&2; exit 2 ;;
esac
exit 0
