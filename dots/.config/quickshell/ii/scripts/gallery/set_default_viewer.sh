#!/usr/bin/env bash
# set_default_viewer.sh {status|enable|disable|toggle} [image|video]
# Keep image as the default for existing callers and their saved associations.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
APPS_DIR="${XDG_DATA_HOME:-$HOME/.local/share}/applications"
DESKTOP_ID="ii-gallery.desktop"
STATE_DIR="${XDG_STATE_HOME:-$HOME/.local/state}/quickshell/user/generated/apps"
IMAGE_BACKUP="$STATE_DIR/gallery-prev-mime.json"
# The viewer the shell had before Gallery. It is gone, so nothing may point at it.
RETIRED_ID="ii-image-viewer.desktop"
DEFAULT_PLAYER="$(realpath "$SCRIPT_DIR/../video/default_player.py")"

IMAGE_MIMES=(
    "image/jpeg"
    "image/png"
    "image/apng"
    "image/webp"
    "image/gif"
    "image/bmp"
    "image/avif"
    "image/heic"
    "image/heif"
    "image/jxl"
    "image/svg+xml"
    "image/svg+xml-compressed"
    "image/tiff"
    "image/jp2"
    "image/qoi"
    "image/x-tga"
    "image/vnd.microsoft.icon"
    "image/x-icon"
    "image/x-icns"
    "image/x-exr"
    "image/vnd.radiance"
    "image/x-hdr"
    "image/vnd.adobe.photoshop"
    "image/vnd.wap.wbmp"
    "image/x-xbitmap"
    "image/x-xpixmap"
    "image/x-portable-anymap"
    "image/x-portable-bitmap"
    "image/x-portable-graymap"
    "image/x-portable-pixmap"
    "image/x-adobe-dng"
    "image/x-canon-cr2"
    "image/x-canon-cr3"
    "image/x-nikon-nef"
    "image/x-sony-arw"
    "image/x-olympus-orf"
    "image/x-panasonic-rw"
    "image/x-panasonic-rw2"
    "image/x-fuji-raf"
    "image/avci"
    "image/hej2k"
    "image/jpx"
    "image/x-jp2-codestream"
    "image/openraster"
    "image/vnd.ms-dds"
    "image/vnd.zbrush.pcx"
    "image/x-eps"
    "image/x-farbfeld"
    "image/x-ilbm"
    "image/x-pfm"
    "image/x-phm"
    "image/x-pic"
    "image/x-pxr"
    "image/x-rgb"
    "image/x-sct"
    "image/x-sun-raster"
    "image/x-tim"
    "image/x-xcf"
)

IMAGE_CHECK=(image/png image/jpeg)

case "${2:-image}" in
    image) KIND=image; BACKUP_FILE="$IMAGE_BACKUP"; MIMES=("${IMAGE_MIMES[@]}"); CHECK=("${IMAGE_CHECK[@]}") ;;
    video) KIND=video ;;
    *) echo "Expected image or video" >&2; exit 1 ;;
esac

is_default() {
    local mime
    for mime in "$@"; do
        [[ "$(xdg-mime query default "$mime" 2>/dev/null)" == "$DESKTOP_ID" ]] || return 1
    done
}

gallery_video_enabled() {
    python3 "$DEFAULT_PLAYER" status 2>/dev/null | jq -e '.gallery.isDefault == true' >/dev/null 2>&1
}

cmd_status() {
    local image=false video=false current
    current="$(xdg-mime query default image/png 2>/dev/null || true)"
    [[ "$current" == "$DESKTOP_ID" ]] && is_default image/jpeg && image=true
    if gallery_video_enabled; then
        video=true
    fi
    printf '{"ok":true,"isDefault":%s,"isDefaultVideo":%s,"current":"%s"}\n' "$image" "$video" "${current//\"/}"
}

# Delegate ii-gallery.desktop generation to default_player.py so MIME lists stay in one place.
sync_desktop() {
    python3 "$DEFAULT_PLAYER" refresh >/dev/null
}

# Takes one desktop id out of every line of mimeapps.list
forget_handler() {
    python3 - "$1" <<'PY'
import os, sys
gone = sys.argv[1]
path = os.path.join(os.environ.get("XDG_CONFIG_HOME") or os.path.expanduser("~/.config"), "mimeapps.list")
if not os.path.isfile(path):
    sys.exit(0)
lines = open(path, "r", encoding="utf-8", errors="surrogateescape").read().splitlines()
out = []
for line in lines:
    key, sep, value = line.partition("=")
    parts = [p for p in value.split(";") if p]
    if not sep or gone not in parts:
        out.append(line)
        continue
    parts = [p for p in parts if p != gone]
    # An empty line is dropped, so the system default applies
    if parts:
        out.append(f"{key}={';'.join(parts)};")
if out != lines:
    with open(path, "w", encoding="utf-8", errors="surrogateescape") as f:
        f.write("\n".join(out) + "\n")
PY
}

cmd_enable() {
    mkdir -p "$APPS_DIR" "$STATE_DIR"
    forget_handler "$RETIRED_ID"
    rm -f "$APPS_DIR/$RETIRED_ID" "$HOME/.local/bin/ii-image-viewer"
    # The cache still lists it, and the previous defaults are read from there next
    if command -v update-desktop-database >/dev/null 2>&1; then
        update-desktop-database "$APPS_DIR" >/dev/null 2>&1 || true
    fi

    # Save previous default handlers once (so 1-click remove restores them cleanly)
    if [ ! -f "$BACKUP_FILE" ]; then
        python3 - "$BACKUP_FILE" "$DESKTOP_ID" "${MIMES[@]}" <<'PY'
import json, subprocess, sys
out_file, self_id = sys.argv[1], sys.argv[2]
mimes = sys.argv[3:]
prev = {}
for m in mimes:
    try:
        r = subprocess.run(["xdg-mime", "query", "default", m], capture_output=True, text=True, timeout=3)
        val = r.stdout.strip()
        if val and val != self_id:
            prev[m] = val
    except Exception:
        pass
with open(out_file, "w", encoding="utf-8") as f:
    json.dump(prev, f, indent=2)
PY
    fi

    sync_desktop
    xdg-mime default "$DESKTOP_ID" "${MIMES[@]}"
    cmd_status
}

cmd_disable() {
    # Restore previous defaults if we saved them, and strip ii-gallery.desktop from mimeapps.list
    python3 - "$BACKUP_FILE" "$DESKTOP_ID" "${MIMES[@]}" <<'PY'
import json, os, subprocess, sys
backup_file, self_id = sys.argv[1], sys.argv[2]
mimes = sys.argv[3:]

prev = {}
if os.path.isfile(backup_file):
    try:
        with open(backup_file, "r", encoding="utf-8") as f:
            prev = json.load(f)
    except Exception:
        prev = {}

for m in mimes:
    handler = prev.get(m)
    if handler and handler != self_id:
        try:
            current = subprocess.check_output(["xdg-mime", "query", "default", m], text=True, timeout=3).strip()
            if current == self_id:
                subprocess.run(["xdg-mime", "default", handler, m], capture_output=True, timeout=3)
        except Exception:
            pass
PY
    forget_handler "$DESKTOP_ID"

    rm -f "$BACKUP_FILE"
    sync_desktop
    cmd_status
}

ACTION="${1:-status}"
if [[ "$KIND" == video ]]; then
    case "$ACTION" in
        status) cmd_status ;;
        enable)
            python3 "$DEFAULT_PLAYER" enable gallery >/dev/null
            cmd_status
            ;;
        disable)
            python3 "$DEFAULT_PLAYER" disable gallery >/dev/null
            cmd_status
            ;;
        toggle)
            if gallery_video_enabled; then
                python3 "$DEFAULT_PLAYER" disable gallery >/dev/null
            else
                python3 "$DEFAULT_PLAYER" enable gallery >/dev/null
            fi
            cmd_status
            ;;
        *)
            echo "Usage: $0 {status|enable|disable|toggle} [image|video]" >&2
            exit 1
            ;;
    esac
    exit 0
fi

case "$ACTION" in
    status)  cmd_status ;;
    enable)  cmd_enable ;;
    disable) cmd_disable ;;
    toggle)
        if is_default "${CHECK[@]}"; then
            cmd_disable
        else
            cmd_enable
        fi
        ;;
    *)
        echo "Usage: $0 {status|enable|disable|toggle} [image|video]" >&2
        exit 1
        ;;
esac
