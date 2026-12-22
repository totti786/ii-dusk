#!/usr/bin/env bash
# How the shell drives the Music app.
#   control.sh FUNCTION [ARG]     call it, starting the app first if it is not running
#   control.sh --running FUNCTION call it only if it is running
#   control.sh --toggle           show or hide its window, starting it if needed
base=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)
entry=$(realpath "$base/../../apps/music.qml")
call() { qs -p "$entry" ipc call music "$@" >/dev/null 2>&1; }
case ${1:-} in
    --running) shift; call "$@"; exit ;;
    --toggle) call toggleWindow || exec "$base/launch.sh"; exit ;;
esac
call "$@" && exit 0
# In the background: without Hyprland, launch.sh becomes the app and never returns.
setsid -f "$base/launch.sh" >/dev/null 2>&1
for _ in $(seq 80); do
    sleep 0.25
    call "$@" && exit 0
done
exit 1
