pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Layouts
import qs.services
import qs.modules.common
import qs.modules.common.widgets

/**
 * Runners and components: Proton and Wine builds, DXVK, VKD3D-Proton and DXVK-NVAPI.
 * What is installed (make it the default, delete it) and what can be downloaded from each
 * project's GitHub releases. A game's own page can pick a different version.
 */
Item {
    id: root

    property var store
    property string kind: "proton"
    property var kinds: ({})
    property var releases: ({})
    property var relError: ({})
    property var relLoading: ({})
    /// release name -> percent (-1 while unpacking)
    property var jobs: ({})
    property string wineFilter: "all"

    readonly property var tabs: [
        { value: "proton", label: "Proton", icon: "layers" },
        { value: "wine", label: "Wine", icon: "wine_bar" },
        { value: "dxvk", label: "DXVK", icon: "deployed_code" },
        { value: "vkd3d", label: "VKD3D-Proton", icon: "deployed_code" },
        { value: "nvapi", label: "DXVK-NVAPI", icon: "memory" }
    ]
    readonly property var defaultKey: ({ proton: "defaultProton", wine: "defaultWine", dxvk: "dxvk", vkd3d: "vkd3d", nvapi: "nvapiDll" })
    readonly property var cur: root.kinds[root.kind] ?? { label: "", about: "", installed: [] }

    function load(): void {
        root.store.backend.request("components", {}, { done: m => root.kinds = m.kinds ?? {} });
    }

    function loadReleases(k: string, force: bool): void {
        root.setMap("relLoading", k, true);
        root.store.backend.request("component_releases", { kind: k, force: force }, {
            done: m => {
                root.setMap("relLoading", k, undefined);
                root.setMap("releases", k, m.releases ?? []);
                root.setMap("relError", k, undefined);
            },
            error: e => {
                root.setMap("relLoading", k, undefined);
                root.setMap("relError", k, e);
            }
        });
    }

    function setMap(prop: string, key: string, value: var): void {
        const m = Object.assign({}, root[prop]);
        if (value === undefined)
            delete m[key];
        else
            m[key] = value;
        root[prop] = m;
    }

    function install(rel: var): void {
        const k = root.kind;
        root.setMap("jobs", rel.name, 0);
        root.store.backend.request("component_install", { kind: k, url: rel.url, name: rel.name }, {
            progress: m => root.setMap("jobs", rel.name, m.percent === null || m.percent === undefined ? -1 : m.percent),
            done: () => {
                root.setMap("jobs", rel.name, undefined);
                root.store.toast(Translation.tr("%1 is installed").arg(rel.name), "check_circle", "", null);
                root.load();
                root.loadReleases(k, false);
            },
            error: e => {
                root.setMap("jobs", rel.name, undefined);
                root.store.toast(e, "error", "", null);
            }
        });
    }

    function remove(item: var): void {
        const k = root.kind;
        root.store.backend.request("component_remove", { kind: k, path: item.path }, {
            done: () => {
                if (root.store.setting(root.defaultKey[k]) === item.path)
                    root.store.setSetting(root.defaultKey[k], k === "nvapi" ? "none" : "");
                root.load();
                root.loadReleases(k, false);
            },
            error: e => root.store.toast(e, "error", "", null)
        });
    }

    function isDefault(item: var): bool {
        const v = root.store.setting(root.defaultKey[root.kind]) ?? "";
        if (root.kind === "wine")
            return (v || "") === (item.path || "");
        if (root.kind === "nvapi")
            return v === item.path;
        // "" means the newest installed one (the first in the list); for Proton, the first
        // build with game fixes, as the launch picks it
        let auto = root.cur.installed[0];
        if (root.kind === "proton")
            auto = root.cur.installed.find(i => /^(GE|UMU)-Proton/.test(i.name)) ?? auto;
        return v === item.path || (v === "" && auto?.path === item.path);
    }

    Component.onCompleted: {
        root.load();
        root.loadReleases(root.kind, false);
    }
    onKindChanged: if (!root.releases[root.kind]) root.loadReleases(root.kind, false)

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

            ColumnLayout {
                spacing: 4
                StyledText {
                    text: Translation.tr("Runners")
                    color: Appearance.colors.colOnLayer1
                    font.family: Appearance.font.family.title
                    font.pixelSize: 30
                    font.variableAxes: ({ "wght": 720, "ROND": 100 })
                }
                StyledText {
                    Layout.fillWidth: true
                    wrapMode: Text.Wrap
                    text: Translation.tr("The Wine and Proton versions that run Windows games, and the graphics layers they use. Set a default here; a game's page can pick another.")
                    color: Appearance.colors.colSubtext
                }
            }

            GcChoice {
                Layout.fillWidth: true
                value: root.kind
                options: root.tabs.map(t => ({ value: t.value, label: t.label + ((root.kinds[t.value]?.installed?.length ?? 0) > 0 ? "  " + root.kinds[t.value].installed.length : ""), icon: t.icon }))
                onPicked: v => root.kind = v
            }

            StyledText {
                Layout.fillWidth: true
                wrapMode: Text.Wrap
                text: root.cur.about ?? ""
                color: Appearance.colors.colOnLayer1
                font.pixelSize: Appearance.font.pixelSize.normal
            }

            // Installed
            GcCard {
                Layout.fillWidth: true
                title: Translation.tr("Installed")
                icon: "inventory_2"

                StyledText {
                    visible: root.cur.installed.length === 0
                    Layout.fillWidth: true
                    wrapMode: Text.Wrap
                    text: root.kind === "nvapi" ? Translation.tr("None. Only needed on NVIDIA GPUs.") : Translation.tr("None yet. Get one below.")
                    color: Appearance.colors.colSubtext
                }

                // "Off" choice for the graphics layers
                GcToggleRow {
                    visible: root.kind === "dxvk" || root.kind === "vkd3d" || root.kind === "nvapi"
                    iconName: "block"
                    label: Translation.tr("Off by default")
                    description: root.kind === "nvapi" ? Translation.tr("Games run with Wine don't get NVAPI unless their page turns it on")
                        : Translation.tr("Games run with Wine use Wine's own OpenGL translation (slower) unless their page picks a version")
                    isOn: root.store.setting(root.defaultKey[root.kind]) === "none"
                    onFlipped: v => root.store.setSetting(root.defaultKey[root.kind], v ? "none" : (root.kind === "nvapi" ? (root.cur.installed[0]?.path ?? "none") : ""))
                }

                Repeater {
                    model: root.cur.installed
                    delegate: Rectangle {
                        id: instRow
                        required property var modelData
                        readonly property bool isDef: root.store.setting(root.defaultKey[root.kind]) !== "none" && root.isDefault(instRow.modelData)
                        Layout.fillWidth: true
                        implicitHeight: 62
                        radius: Appearance.rounding.normal
                        color: instRow.isDef ? Appearance.colors.colSecondaryContainer : Appearance.colors.colLayer3
                        RowLayout {
                            anchors.fill: parent
                            anchors.leftMargin: 18
                            anchors.rightMargin: 10
                            spacing: 12
                            MaterialSymbol {
                                text: instRow.isDef ? "star" : "check_circle"
                                fill: 1
                                iconSize: 22
                                color: instRow.isDef ? Appearance.colors.colOnSecondaryContainer : Appearance.colors.colPrimary
                            }
                            ColumnLayout {
                                Layout.fillWidth: true
                                spacing: 0
                                StyledText {
                                    Layout.fillWidth: true
                                    text: instRow.modelData.name
                                    elide: Text.ElideRight
                                    color: instRow.isDef ? Appearance.colors.colOnSecondaryContainer : Appearance.colors.colOnLayer3
                                    font.variableAxes: ({ "wght": 620 })
                                }
                                StyledText {
                                    text: (instRow.isDef ? Translation.tr("Default") + " · " : "") + (({ steam: Translation.tr("Comes with Steam"), system: Translation.tr("System package"),
                                        custom: Translation.tr("Steam compatibility tool"), umu: "umu", download: Translation.tr("Downloaded") })[instRow.modelData.source] ?? "")
                                    color: instRow.isDef ? Appearance.colors.colOnSecondaryContainer : Appearance.colors.colSubtext
                                    font.pixelSize: Appearance.font.pixelSize.smaller
                                }
                            }
                            GcButton {
                                visible: !instRow.isDef
                                kind: "text"
                                label: Translation.tr("Make default")
                                onClicked: root.store.setSetting(root.defaultKey[root.kind], instRow.modelData.path)
                            }
                            GcButton {
                                visible: instRow.modelData.removable
                                kind: "text"
                                iconName: "delete"
                                onClicked: root.remove(instRow.modelData)
                            }
                        }
                    }
                }
            }

            // Available
            GcCard {
                Layout.fillWidth: true
                title: Translation.tr("Available")
                subtitle: Translation.tr("Latest releases on GitHub")
                icon: "cloud_download"
                headerExtra: GcButton {
                    kind: "text"
                    iconName: "refresh"
                    busy: root.relLoading[root.kind] === true
                    onClicked: root.loadReleases(root.kind, true)
                }

                GcChoice {
                    visible: root.kind === "wine"
                    small: true
                    value: root.wineFilter
                    options: [
                        { value: "all", label: Translation.tr("All") },
                        { value: "vanilla", label: "Wine" },
                        { value: "staging", label: "Staging" },
                        { value: "tkg", label: "Staging-TkG" },
                        { value: "proton", label: "Wine-Proton", hint: Translation.tr("Valve's Wine without the Proton wrapper") }
                    ]
                    onPicked: v => root.wineFilter = v
                }

                StyledText {
                    visible: (root.relError[root.kind] ?? "").length > 0
                    Layout.fillWidth: true
                    wrapMode: Text.Wrap
                    text: Translation.tr("Couldn't reach GitHub: %1").arg(root.relError[root.kind] ?? "")
                    color: Appearance.colors.colError
                }
                MaterialLoadingIndicator {
                    visible: root.relLoading[root.kind] === true && !root.releases[root.kind]
                    Layout.alignment: Qt.AlignHCenter
                    implicitSize: 44
                }

                Repeater {
                    model: {
                        let list = root.releases[root.kind] ?? [];
                        if (root.kind === "wine") {
                            const f = root.wineFilter;
                            list = list.filter(r => {
                                const n = r.name;
                                if (f === "proton") return n.indexOf("wine-proton") === 0;
                                if (f === "tkg") return n.indexOf("staging-tkg") > 0;
                                if (f === "staging") return n.indexOf("-staging-") > 0 && n.indexOf("tkg") < 0;
                                if (f === "vanilla") return n.indexOf("staging") < 0 && n.indexOf("wine-proton") !== 0;
                                return true;
                            });
                        }
                        return list.slice(0, root.kind === "wine" ? 10 : 6);
                    }
                    delegate: Rectangle {
                        id: relRow
                        required property var modelData
                        readonly property var pct: root.jobs[relRow.modelData.name]
                        Layout.fillWidth: true
                        implicitHeight: 62
                        radius: Appearance.rounding.normal
                        color: Appearance.colors.colLayer3
                        RowLayout {
                            anchors.fill: parent
                            anchors.leftMargin: 18
                            anchors.rightMargin: 10
                            spacing: 12
                            ColumnLayout {
                                Layout.fillWidth: true
                                spacing: 0
                                StyledText {
                                    Layout.fillWidth: true
                                    text: relRow.modelData.name
                                    elide: Text.ElideRight
                                    color: Appearance.colors.colOnLayer3
                                    font.variableAxes: ({ "wght": 600 })
                                }
                                StyledText {
                                    text: [relRow.modelData.date, root.store.sizeText(relRow.modelData.size),
                                        relRow.modelData.name.indexOf("wow64") > 0 ? Translation.tr("WoW64: no 32-bit libraries needed") : ""].filter(x => x).join(" · ")
                                    color: Appearance.colors.colSubtext
                                    font.pixelSize: Appearance.font.pixelSize.smaller
                                }
                            }
                            StyledProgressBar {
                                visible: relRow.pct !== undefined && relRow.pct >= 0
                                Layout.preferredWidth: 160
                                value: Math.max(0, relRow.pct ?? 0) / 100
                            }
                            Rectangle {
                                visible: relRow.modelData.installed
                                implicitHeight: 30
                                implicitWidth: haveLabel.implicitWidth + 24
                                radius: 15
                                color: Appearance.colors.colSecondaryContainer
                                StyledText {
                                    id: haveLabel
                                    anchors.centerIn: parent
                                    text: Translation.tr("Installed")
                                    font.pixelSize: Appearance.font.pixelSize.smaller
                                    color: Appearance.colors.colOnSecondaryContainer
                                }
                            }
                            GcButton {
                                visible: !relRow.modelData.installed
                                kind: "tonal"
                                iconName: "download"
                                busy: relRow.pct !== undefined && relRow.pct < 0
                                label: relRow.pct === undefined ? Translation.tr("Get") : relRow.pct < 0 ? Translation.tr("Unpacking") : Math.round(relRow.pct) + " %"
                                enabled: relRow.pct === undefined
                                onClicked: root.install(relRow.modelData)
                            }
                        }
                    }
                }
            }
        }
    }
}
