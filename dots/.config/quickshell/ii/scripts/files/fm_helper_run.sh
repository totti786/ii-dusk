#!/bin/sh
# Starts the compiled ii-fm when it has been built: it lists and watches directories itself and
# runs fm_helper.py only for the other requests. Without it, fm_helper.py does everything.
dir="$(dirname "$0")"
# A download built against newer libraries than this system has must not leave the window empty
[ -x "$dir/ii-fm" ] && "$dir/ii-fm" --check 2>/dev/null && exec "$dir/ii-fm" "$dir/fm_helper.py"
exec /usr/bin/python3 "$dir/fm_helper.py"
