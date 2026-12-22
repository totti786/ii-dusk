#!/usr/bin/env bash
# open_files.py inside the shell's Python environment, where the tag reader is declared.
base=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
venv=$(eval echo "${ILLOGICAL_IMPULSE_VIRTUAL_ENV:-}")/bin/activate
[ -f "$venv" ] && source "$venv"
exec python3 "$base/open_files.py" "$@"
