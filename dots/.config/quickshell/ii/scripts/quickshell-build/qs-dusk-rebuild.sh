#!/usr/bin/env bash
# qs-dusk-rebuild.sh — rebuild the fork's Quickshell, the AUR's quickshell-dusk-git,
# against the installed Qt. The shell runs it in the background after a Qt update
# (services/QuickshellRebuild.qml); qs-build.sh does the same for quickshell-ii-git.
#
# Nothing here can answer a prompt, so there is no AUR helper: the recipe is cloned
# from the AUR, built with makepkg as the user, and installed with pacman through
# pkexec (sudo when there is a terminal). A missing build dependency stops it before
# anything is built: installing those is for qs-rebuild.sh in a terminal.
#
# Usage: qs-dusk-rebuild.sh [rebuild --yes]   (what the caller passes; ignored)
# With QS_BUILD_RECORDS=1 the output is the tab-separated records qs-build.sh prints.

set -euo pipefail

PKG="quickshell-dusk-git"
AUR_URL="${QS_DUSK_AUR_URL:-https://aur.archlinux.org/$PKG.git}"
CACHE="${XDG_CACHE_HOME:-$HOME/.cache}/quickshell-dusk-build"

RECORDS="${QS_BUILD_RECORDS:-}"
say() { if [[ -n "$RECORDS" ]]; then printf 'note\t%s\n' "$*"; else printf '  %s\n' "$*"; fi; }
step() { if [[ -n "$RECORDS" ]]; then printf 'step\t%s\n' "$*"; else printf '\n:: %s\n' "$*"; fi; }
warn() { if [[ -n "$RECORDS" ]]; then printf 'warn\t%s\n' "$*"; else printf '  ! %s\n' "$*" >&2; fi; }
die() {
    warn "$*"
    exit 1
}
have() { command -v "$1" >/dev/null 2>&1; }

ROOT=(sudo)
{ : </dev/tty; } 2>/dev/null || ROOT=(pkexec)

((EUID != 0)) || die "Run this as your user, not root: makepkg refuses to build as root."
for tool in pacman makepkg git; do
    have "$tool" || die "$tool is not installed: rebuild in a terminal."
done
owner="$(pacman -Qqo /usr/bin/quickshell 2>/dev/null || true)"
[[ "$owner" == "$PKG" ]] || die "/usr/bin/quickshell belongs to ${owner:-no package}, not $PKG."

mkdir -p "$CACHE"
if have flock; then
    exec {lock}>>"$CACHE/lock"
    if ! flock -n "$lock"; then
        say "Another $PKG build is running; waiting for it to finish..."
        flock "$lock"
    fi
fi

step "Fetching the $PKG recipe from the AUR"
recipe="$CACHE/recipe"
if [[ -d "$recipe/.git" ]]; then
    # makepkg writes the built version into PKGBUILD, which would stop the pull.
    git -C "$recipe" checkout -q -- PKGBUILD || die "Could not reset the cached recipe in $recipe."
    git -C "$recipe" pull -q --ff-only || die "Could not update the recipe in $recipe."
else
    git clone -q "$AUR_URL" "$recipe" || die "Could not clone $AUR_URL."
fi
[[ -f "$recipe/PKGBUILD" ]] || die "The AUR repository has no PKGBUILD."
cd "$recipe"

# Where makepkg puts things, whatever makepkg.conf says.
export BUILDDIR="$CACHE/work" PKGDEST="$CACHE/packages" SRCDEST="$CACHE/sources"
mkdir -p "$BUILDDIR" "$PKGDEST" "$SRCDEST"

srcinfo="$(makepkg --printsrcinfo)" || die "makepkg could not read the recipe."
mapfile -t wanted < <(awk -F' = ' '$1 ~ /^[[:space:]]*(depends|makedepends)(_'"$(uname -m)"')?$/ {print $2}' <<<"$srcinfo")
need=()
pacman -Qq base-devel >/dev/null 2>&1 || need+=(base-devel)
if ((${#wanted[@]} > 0)); then
    # pacman -T prints what is not satisfied, and fails when there is any.
    mapfile -t -O "${#need[@]}" need < <(pacman -T "${wanted[@]}" || true)
fi
((${#need[@]} == 0)) ||
    die "Building needs packages that are not installed yet (${need[*]}): rebuild in a terminal."

step "Building $PKG (a few minutes)"
# -C: from a clean tree, so nothing configured for the old Qt is reused.
makepkg -f -C --noconfirm || die "makepkg failed."
pkgfile="$(makepkg --packagelist | grep -v -- '-debug-' | head -n1)"
[[ -f "$pkgfile" ]] || die "makepkg did not produce a package."

# Checked before installing: a package that does not start against the installed Qt
# would leave the next login without a shell.
built="$BUILDDIR/$PKG/pkg/$PKG/usr/bin/quickshell"
[[ -x "$built" ]] || die "The built quickshell binary is not where it was expected: $built"
"$built" --private-check-compat >/dev/null 2>&1 ||
    die "The build does not start against the installed Qt. Nothing was installed."

step "Installing ${pkgfile##*/}"
for ((i = 0; i < 300; i++)); do
    [[ -e "${QS_DUSK_PACMAN_LOCK:-/var/lib/pacman/db.lck}" ]] || break
    ((i == 0)) && say "Waiting for another package transaction to finish..."
    sleep 1
done
"${ROOT[@]}" pacman -U --noconfirm "$pkgfile" || die "pacman -U failed."

step "Installed ${pkgfile##*/}"
say "Restart Quickshell (or log out and back in) to run it."
