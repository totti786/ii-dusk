#!/usr/bin/env bash
# insert_text.sh <text> — pastes the text into the focused window, then puts the clipboard back.
#
# Pasting rather than typing, as with the other engines: several apps lose letters when text is
# typed at them. Both copies are marked sensitive, so the clipboard history records neither the
# dictation nor a second entry for what was already there.
#
# Exit 4: the keys could not be sent, and the text was left on the clipboard.
set -u
text="${1-}"
[ -n "$text" ] || exit 0

saved="$(mktemp -d "${XDG_RUNTIME_DIR:-/tmp}/ii-dictate.XXXXXX")" || exit 1
trap 'rm -rf "$saved"' EXIT

# One type is kept, the one that says most: copied files also offer themselves as plain text.
offered="$(timeout 1 wl-paste --list-types 2>/dev/null)"
keep=""
for type in text/uri-list image/png 'text/plain;charset=utf-8' text/plain UTF8_STRING; do
    if grep -qxF -- "$type" <<<"$offered"; then
        timeout 2 wl-paste --no-newline --type "$type" >"$saved/clipboard" 2>/dev/null && keep="$type"
        break
    fi
done

# wl-copy stays behind to serve the text: it must not hold the caller's output open.
printf %s "$text" | wl-copy --sensitive --type text/plain >/dev/null 2>&1 || exit 1
sleep 0.05

class="$(hyprctl activewindow -j 2>/dev/null | jq -r '.class // ""' 2>/dev/null)"
case "${class,,}" in
*kitty* | *foot* | *alacritty* | *wezterm* | *konsole* | *ghostty* | *terminal* | *xterm*)
    wtype -M ctrl -M shift -k v -m shift -m ctrl || exit 4 ;;
*)
    wtype -M ctrl -k v -m ctrl || exit 4 ;;
esac

# The app asks for the clipboard after it sees the keys.
sleep 0.4
if [ -n "$keep" ]; then
    wl-copy --sensitive --type "$keep" <"$saved/clipboard" >/dev/null 2>&1
elif [ -z "$offered" ]; then
    wl-copy --clear >/dev/null 2>&1
fi
exit 0
