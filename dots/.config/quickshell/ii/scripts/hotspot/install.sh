#!/usr/bin/env bash
# One-time root setup for the concurrent hotspot: installs the helper, a
# systemd unit, and a polkit rule that lets the desktop user start and stop it.
# Run: sudo ./install.sh [user]   (user defaults to the one that ran sudo)
set -eu
U=${1:-${SUDO_USER:?run with sudo}}
HOMEDIR=$(getent passwd "$U" | cut -d: -f6)
HERE=$(dirname "$(readlink -f "$0")")
install -d -m 755 /usr/local/lib/ii-hotspot
install -m 755 "$HERE/ii-hotspot-ap" /usr/local/lib/ii-hotspot/ii-hotspot-ap
cat >/etc/systemd/system/ii-hotspot.service <<UNIT
[Unit]
Description=Wi-Fi hotspot beside the client connection (ii)
After=network.target iwd.service

[Service]
ExecStart=/usr/local/lib/ii-hotspot/ii-hotspot-ap $HOMEDIR/.config/ii-hotspot/ap.conf
Restart=no
UNIT
cat >/etc/polkit-1/rules.d/50-ii-hotspot.rules <<RULE
polkit.addRule(function(action, subject) {
    if (action.id == "org.freedesktop.systemd1.manage-units"
        && action.lookup("unit") == "ii-hotspot.service"
        && subject.user == "$U") {
        return polkit.Result.YES;
    }
});
RULE
systemctl daemon-reload
echo "installed for $U"
