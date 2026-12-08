#!/bin/sh
# Starts the compiled ii-fm when it has been built: it lists and watches directories itself and
# runs fm_helper.py only for the other requests. Without it, fm_helper.py does everything.
dir="$(dirname "$0")"
[ -x "$dir/ii-fm" ] && exec "$dir/ii-fm" "$dir/fm_helper.py"
exec /usr/bin/python3 "$dir/fm_helper.py"
