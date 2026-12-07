import QtQuick
import QtQuick.Layouts
import Quickshell
import qs.services
import qs.modules.common
import qs.modules.common.functions
import qs.modules.common.widgets

/**
 * VPN tab of the Network page: the saved VPN and WireGuard profiles with a
 * switch for each, and a way to bring a new configuration in.
 *
 * Profiles live in NetworkManager like every other connection here, so this
 * tab only reads the shared profile list and flips connections on and off.
 */
ContentPage {
    id: root
    forceWidth: false

    property string errorText: ""
    property string busyUuid: ""
    property string importPath: ""

    readonly property var activeProfiles: NetworkProfiles.vpnProfiles.filter(entry => entry.active)
    readonly property var inactiveProfiles: NetworkProfiles.vpnProfiles.filter(entry => !entry.active)

    function errorOf(text: string): string {
        const first = (text ?? "").trim().split("\n")[0] ?? "";
        return first.replace(/^Error:\s*/, "");
    }

    function toggle(profile: var): void {
        root.errorText = "";
        root.busyUuid = profile.uuid;
        const done = (code, out, err) => {
            root.busyUuid = "";
            if (code !== 0)
                root.errorText = root.errorOf(err);
        };
        if (profile.active)
            NetworkProfiles.deactivate(profile.uuid, done);
        else
            NetworkProfiles.activate(profile.uuid, done);
    }

    function importConfig(): void {
        const path = root.importPath.trim();
        if (path.length === 0)
            return;
        root.errorText = "";
        const kind = path.toLowerCase().endsWith(".ovpn") ? "openvpn" : "wireguard";
        NetworkCommands.run(["nmcli", "connection", "import", "type", kind, "file", path], "vpnimport", (code, out, err) => {
            if (code === 0)
                root.importPath = "";
            else
                root.errorText = root.errorOf(err);
            NetworkProfiles.refresh();
        });
    }

    Component.onCompleted: NetworkProfiles.refresh()

    component VpnRow: Rectangle {
        id: row

        required property var profile
        property bool isFirst: false
        property bool isLast: false

        readonly property bool isActive: row.profile?.active ?? false
        readonly property bool busy: root.busyUuid === row.profile?.uuid
        readonly property real outerRadius: Appearance.rounding.normal
        readonly property real innerRadius: Appearance.rounding.verysmall

        Layout.fillWidth: true
        implicitHeight: 58
        topLeftRadius: row.isFirst ? row.outerRadius : row.innerRadius
        topRightRadius: row.isFirst ? row.outerRadius : row.innerRadius
        bottomLeftRadius: row.isLast ? row.outerRadius : row.innerRadius
        bottomRightRadius: row.isLast ? row.outerRadius : row.innerRadius
        color: row.isActive ? Appearance.colors.colSecondaryContainer : Appearance.colors.colLayer2

        RowLayout {
            anchors.fill: parent
            anchors.leftMargin: 16
            anchors.rightMargin: 12
            spacing: 12

            MaterialSymbol {
                text: row.isActive ? "vpn_lock" : "vpn_key"
                fill: 1
                iconSize: 24
                color: row.isActive ? Appearance.colors.colOnSecondaryContainer : Appearance.colors.colOnLayer1
            }

            ColumnLayout {
                Layout.fillWidth: true
                spacing: 1

                StyledText {
                    Layout.fillWidth: true
                    elide: Text.ElideRight
                    textFormat: Text.PlainText
                    text: row.profile?.name ?? ""
                    font.pixelSize: Appearance.font.pixelSize.small
                    font.weight: Font.DemiBold
                    color: row.isActive ? Appearance.colors.colOnSecondaryContainer : Appearance.colors.colOnLayer1
                }

                StyledText {
                    Layout.fillWidth: true
                    elide: Text.ElideRight
                    text: {
                        const parts = [row.profile?.type === "wireguard" ? Translation.tr("WireGuard") : Translation.tr("VPN")];
                        if (row.isActive)
                            parts.unshift(Translation.tr("Connected"));
                        else if (row.profile?.lastUsed)
                            parts.push(Translation.tr("Used %1").arg(row.profile.lastUsed));
                        if (row.profile?.autoconnect)
                            parts.push(Translation.tr("Automatic"));
                        return parts.join("  •  ");
                    }
                    font.pixelSize: Appearance.font.pixelSize.smaller
                    color: Appearance.colors.colSubtext
                }
            }

            MaterialLoadingIndicator {
                visible: row.busy
                loading: row.busy
                implicitSize: 20
            }

            RippleButtonWithIcon {
                enabled: root.busyUuid.length === 0
                materialIcon: row.isActive ? "link_off" : "link"
                mainText: row.isActive ? Translation.tr("Disconnect") : Translation.tr("Connect")
                colBackground: row.isActive ? Appearance.colors.colLayer2 : Appearance.colors.colPrimary
                colText: row.isActive ? Appearance.colors.colOnLayer2 : Appearance.colors.colOnPrimary
                onClicked: root.toggle(row.profile)
            }

            RippleButtonWithIcon {
                enabled: root.busyUuid.length === 0 && !row.isActive
                materialIcon: "delete"
                mainText: ""
                onClicked: NetworkProfiles.forget(row.profile.uuid)
            }
        }
    }

    ContentSection {
        icon: "vpn_key"
        title: Translation.tr("VPN")

        NoticeBox {
            Layout.fillWidth: true
            visible: !NetworkState.managerAvailable
            materialIcon: "error"
            text: Translation.tr("NetworkManager is not running, so no VPN can be switched on.")
        }

        NoticeBox {
            Layout.fillWidth: true
            visible: root.errorText.length > 0
            materialIcon: "error"
            text: root.errorText
        }

        StyledText {
            Layout.fillWidth: true
            text: root.activeProfiles.length > 0
                ? Translation.tr("%1 on").arg(root.activeProfiles.map(entry => entry.name).join(", "))
                : NetworkProfiles.vpnProfiles.length === 0 ? Translation.tr("Nothing saved yet")
                : Translation.tr("Off")
            elide: Text.ElideRight
            font.pixelSize: Appearance.font.pixelSize.smaller
            color: Appearance.colors.colSubtext
        }

        ColumnLayout {
            Layout.fillWidth: true
            spacing: 4

            Repeater {
                id: vpnRepeater
                model: ScriptModel {
                    values: [...root.activeProfiles, ...root.inactiveProfiles]
                    objectProp: "uuid"
                }

                delegate: VpnRow {
                    required property var modelData
                    required property int index

                    profile: modelData
                    isFirst: index === 0
                    isLast: index === vpnRepeater.count - 1
                }
            }
        }

        StyledText {
            Layout.fillWidth: true
            Layout.topMargin: 8
            horizontalAlignment: Text.AlignHCenter
            wrapMode: Text.Wrap
            visible: NetworkProfiles.loadedOnce && NetworkProfiles.vpnProfiles.length === 0
            text: Translation.tr("Import a WireGuard or OpenVPN file below to add one.")
            font.pixelSize: Appearance.font.pixelSize.smaller
            color: Appearance.colors.colSubtext
        }
    }

    ContentSection {
        icon: "upload_file"
        title: Translation.tr("Import a configuration")

        StyledText {
            Layout.fillWidth: true
            wrapMode: Text.Wrap
            text: Translation.tr("Give the path of a WireGuard .conf or an OpenVPN .ovpn file. It becomes a saved connection named after the file.")
            font.pixelSize: Appearance.font.pixelSize.smaller
            color: Appearance.colors.colSubtext
        }

        MaterialTextField {
            Layout.fillWidth: true
            placeholderText: Translation.tr("Path to the file")
            text: root.importPath
            onTextChanged: root.importPath = text
            onAccepted: root.importConfig()
        }

        RowLayout {
            Layout.fillWidth: true

            Item {
                Layout.fillWidth: true
            }

            RippleButtonWithIcon {
                enabled: root.importPath.trim().length > 0 && NetworkState.managerAvailable
                materialIcon: "add"
                mainText: Translation.tr("Import")
                colBackground: Appearance.colors.colPrimary
                colText: Appearance.colors.colOnPrimary
                onClicked: root.importConfig()
            }
        }
    }
}
