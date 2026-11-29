pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Layouts
import qs.services
import qs.modules.common
import qs.modules.common.widgets
import qs.modules.common.functions

/**
 * The gaming stack: system facts, every tool with Installed/Missing and an install button
 * (repo packages through pkexec, AUR ones in a terminal) and RetroArch cores. Wine/Proton
 * versions and DXVK/VKD3D live on the Runners page.
 */
Item {
    id: root

    property var store
    property var status: null
    property bool loading: true
    property bool installing: false
    property string installText: ""

    function load(): void {
        root.loading = true;
        root.store.backend.request("tools", {}, {
            done: m => {
                root.status = m;
                root.loading = false;
            },
            error: e => {
                root.loading = false;
                root.store.toast(e, "error", "", null);
            }
        });
    }

    Component.onCompleted: root.load()

    /// Installs tools (by id) and extra packages. Repository packages go through pacman behind
    /// the shell's password prompt; AUR ones open a terminal.
    function installTools(tools: var, packages: var): void {
        if (root.installing)
            return;
        root.installing = true;
        root.installText = Translation.tr("Waiting for your password…");
        root.store.toast(Translation.tr("Installing. Enter your password if you are asked."), "download", "", null);
        root.store.backend.request("install_tools", { tools: tools, packages: packages }, {
            progress: m => root.installText = m.text ?? "",
            done: m => {
                root.installing = false;
                root.store.toast(m.terminal ? Translation.tr("Finish in the terminal, then press refresh here.") : Translation.tr("Installed"),
                    m.terminal ? "terminal" : "check_circle", "", null);
                root.load();
            },
            error: e => {
                root.installing = false;
                root.store.toast(e, "error", "", null);
                root.load();
            }
        });
    }

    readonly property var missing: (root.status?.tools ?? []).filter(t => !t.installed)

    Flickable {
        id: flick
        anchors.fill: parent
        contentHeight: col.implicitHeight + 60
        clip: true
        boundsBehavior: Flickable.StopAtBounds
        WheelScroll {}

        ColumnLayout {
            id: col
            x: 28
            y: 24
            width: flick.width - 56
            spacing: 20

            RowLayout {
                Layout.fillWidth: true
                ColumnLayout {
                    Layout.fillWidth: true
                    spacing: 4
                    StyledText {
                        text: Translation.tr("Tools")
                        color: Appearance.colors.colOnLayer1
                        font.family: Appearance.font.family.title
                        font.pixelSize: 30
                        font.variableAxes: ({ "wght": 720, "ROND": 100 })
                    }
                    StyledText {
                        text: Translation.tr("Everything that runs your games, and what is missing.")
                        color: Appearance.colors.colSubtext
                    }
                }
                GcButton {
                    kind: "surface"
                    iconName: "refresh"
                    busy: root.loading
                    onClicked: root.load()
                }
                GcButton {
                    kind: "filled"
                    iconName: "download"
                    visible: root.missing.length > 0
                    busy: root.installing
                    label: Translation.tr("Install %1 missing").arg(root.missing.length)
                    enabled: !root.installing
                    onClicked: root.installTools(root.missing.map(t => t.id), [])
                }
            }

            StyledText {
                Layout.fillWidth: true
                visible: root.installing && root.installText.length > 0
                text: root.installText
                elide: Text.ElideRight
                color: Appearance.colors.colSubtext
                font.family: Appearance.font.family.monospace
                font.pixelSize: Appearance.font.pixelSize.smaller
            }

            // System
            GridLayout {
                Layout.fillWidth: true
                columns: 4
                columnSpacing: 14
                rowSpacing: 14
                visible: root.status !== null
                Repeater {
                    model: {
                        const s = root.status?.system ?? {};
                        return [
                            { icon: "memory", k: Translation.tr("Graphics"), v: s.gpu || "—" },
                            { icon: "deployed_code", k: Translation.tr("Vulkan driver"), v: s.driver || Translation.tr("vulkaninfo missing") },
                            { icon: "speed", k: "GameMode", v: s.gamemode || Translation.tr("Not installed") },
                            { icon: "hard_drive", k: Translation.tr("Free in games directory"), v: root.store.sizeText(s.freeBytes) || "—" }
                        ];
                    }
                    delegate: Rectangle {
                        id: sysTile
                        required property var modelData
                        Layout.fillWidth: true
                        Layout.preferredWidth: 1
                        implicitHeight: 112
                        radius: Appearance.rounding.large
                        color: Appearance.colors.colLayer2
                        ColumnLayout {
                            anchors.fill: parent
                            anchors.margins: 18
                            spacing: 4
                            MaterialSymbol {
                                text: sysTile.modelData.icon
                                iconSize: 24
                                color: Appearance.colors.colPrimary
                            }
                            Item { Layout.fillHeight: true }
                            StyledText {
                                text: sysTile.modelData.k
                                color: Appearance.colors.colSubtext
                                font.pixelSize: Appearance.font.pixelSize.smaller
                            }
                            StyledText {
                                Layout.fillWidth: true
                                text: sysTile.modelData.v
                                elide: Text.ElideRight
                                color: Appearance.colors.colOnLayer2
                                font.variableAxes: ({ "wght": 600 })
                            }
                        }
                    }
                }
            }

            GcCard {
                Layout.fillWidth: true
                visible: root.status && !root.status.system.vulkan32
                title: Translation.tr("32-bit Vulkan driver missing")
                subtitle: Translation.tr("Older Windows games and Steam itself need it. Install lib32-vulkan-intel, lib32-vulkan-radeon or lib32-nvidia-utils for your GPU.")
                icon: "warning"
                color: Appearance.colors.colErrorContainer
            }

            // Tools by group
            Repeater {
                model: [
                    { group: "core", title: Translation.tr("Running games"), icon: "rocket_launch" },
                    { group: "perf", title: Translation.tr("Performance"), icon: "speed" },
                    { group: "stores", title: Translation.tr("Stores"), icon: "storefront" },
                    { group: "emu", title: Translation.tr("Emulation"), icon: "videogame_asset" }
                ]
                delegate: GcCard {
                    id: groupCard
                    required property var modelData
                    Layout.fillWidth: true
                    title: groupCard.modelData.title
                    icon: groupCard.modelData.icon

                    Repeater {
                        model: (root.status?.tools ?? []).filter(t => t.group === groupCard.modelData.group)
                        delegate: Rectangle {
                            id: toolRow
                            required property var modelData
                            Layout.fillWidth: true
                            implicitHeight: 64
                            radius: Appearance.rounding.normal
                            color: Appearance.colors.colLayer3
                            RowLayout {
                                anchors.fill: parent
                                anchors.leftMargin: 18
                                anchors.rightMargin: 12
                                spacing: 14
                                ColumnLayout {
                                    Layout.fillWidth: true
                                    spacing: 1
                                    RowLayout {
                                        spacing: 8
                                        StyledText {
                                            text: toolRow.modelData.bin
                                            color: Appearance.colors.colOnLayer3
                                            font.family: Appearance.font.family.monospace
                                            font.variableAxes: ({ "wght": 600 })
                                        }
                                        StyledText {
                                            visible: toolRow.modelData.version.length > 0
                                            text: toolRow.modelData.version
                                            color: Appearance.colors.colSubtext
                                            font.pixelSize: Appearance.font.pixelSize.smaller
                                        }
                                    }
                                    StyledText {
                                        Layout.fillWidth: true
                                        text: toolRow.modelData.description
                                        elide: Text.ElideRight
                                        color: Appearance.colors.colSubtext
                                        font.pixelSize: Appearance.font.pixelSize.small
                                    }
                                }
                                Rectangle {
                                    visible: toolRow.modelData.installed
                                    implicitHeight: 30
                                    implicitWidth: okRow.implicitWidth + 22
                                    radius: 15
                                    color: Appearance.colors.colSecondaryContainer
                                    RowLayout {
                                        id: okRow
                                        anchors.centerIn: parent
                                        spacing: 4
                                        MaterialSymbol {
                                            text: "check"
                                            iconSize: 16
                                            color: Appearance.colors.colOnSecondaryContainer
                                        }
                                        StyledText {
                                            text: Translation.tr("Installed")
                                            font.pixelSize: Appearance.font.pixelSize.smaller
                                            color: Appearance.colors.colOnSecondaryContainer
                                        }
                                    }
                                }
                                GcButton {
                                    visible: !toolRow.modelData.installed
                                    kind: "tonal"
                                    iconName: toolRow.modelData.origin === "aur" ? "terminal" : "download"
                                    label: toolRow.modelData.origin === "aur" ? Translation.tr("Install (AUR)") : Translation.tr("Install")
                                    enabled: !root.installing
                                    onClicked: root.installTools([toolRow.modelData.id], [])
                                }
                            }
                        }
                    }
                }
            }

            GcCard {
                Layout.fillWidth: true
                title: Translation.tr("Wine, Proton, DXVK and VKD3D")
                subtitle: Translation.tr("Versions of the runners and graphics layers are managed on the Runners page.")
                icon: "layers"
                headerExtra: GcButton {
                    kind: "tonal"
                    iconName: "arrow_forward"
                    label: Translation.tr("Open Runners")
                    onClicked: root.store.page = "runners"
                }
            }

            // Cores
            GcCard {
                Layout.fillWidth: true
                title: Translation.tr("RetroArch cores")
                subtitle: Translation.tr("A core plays one family of consoles. ROMs whose type no installed core takes are left out of the library.")
                icon: "videogame_asset"

                Flow {
                    Layout.fillWidth: true
                    spacing: 8
                    Repeater {
                        model: root.status?.cores ?? []
                        delegate: GcButton {
                            required property var modelData
                            kind: modelData.installed ? "tonal" : "surface"
                            iconName: modelData.installed ? "check" : "add"
                            label: modelData.label
                            enabled: !modelData.installed && !root.installing
                            opacity: 1
                            onClicked: root.installTools([], [modelData.package])
                        }
                    }
                }
            }
        }
    }
}
