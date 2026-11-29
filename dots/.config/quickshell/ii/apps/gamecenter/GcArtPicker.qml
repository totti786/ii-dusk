pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Layouts
import Quickshell.Widgets
import qs.services
import qs.modules.common
import qs.modules.common.widgets

/**
 * Pick a cover, hero, logo or icon: SteamGridDB's images for the game (search by another
 * name when the match is wrong), or an image file.
 */
GcSheet {
    id: root

    required property var store
    property string gameId: ""
    property string kind: "cover"
    property var options: []
    property bool loading: false
    property string error: ""
    property var searchResults: []
    property var sgdbId: null

    readonly property var game: root.store.byId[root.gameId] ?? null

    title: ({ cover: Translation.tr("Choose a cover"), hero: Translation.tr("Choose a background"), logo: Translation.tr("Choose a logo"), icon: Translation.tr("Choose an icon") })[root.kind] ?? ""
    subtitle: root.game?.title ?? ""
    sheetWidth: 960

    function openFor(gid: string, kind: string): void {
        root.gameId = gid;
        root.kind = kind;
        root.sgdbId = null;
        root.searchResults = [];
        root.open();
        root.load();
    }

    function load(): void {
        root.loading = true;
        root.error = "";
        root.options = [];
        const p = { gameId: root.gameId, kind: root.kind };
        if (root.sgdbId)
            p.sgdbId = root.sgdbId;
        root.store.backend.request("art_options", p, {
            done: m => {
                root.loading = false;
                root.options = m.options ?? [];
                if (m.sgdbId)
                    root.sgdbId = m.sgdbId;
            },
            error: e => {
                root.loading = false;
                root.error = e;
            }
        });
    }

    function choose(url: string): void {
        root.store.backend.request("art_set", { gameId: root.gameId, kind: root.kind, url: url, sgdbId: root.sgdbId }, {
            done: m => {
                const art = Object.assign({}, root.game.art ?? {});
                art[root.kind] = m.path;
                root.store.patchGame(root.gameId, { art: art });
                root.close();
            },
            error: e => root.store.toast(e, "error", "", null)
        });
    }

    RowLayout {
        Layout.fillWidth: true
        spacing: 10
        GcField {
            id: term
            Layout.fillWidth: true
            placeholder: Translation.tr("Wrong game? Search SteamGridDB by name")
            onAccepted: root.store.backend.request("art_search", { term: term.text }, {
                done: m => root.searchResults = m.results ?? [],
                error: e => root.error = e
            })
        }
        GcButton {
            kind: "tonal"
            iconName: "image"
            label: Translation.tr("From file")
            implicitHeight: 46
            onClicked: root.store.pickFile(Translation.tr("Choose an image"), false, Directories.pictures, p => {
                if (!p)
                    return;
                root.store.backend.request("art_set", { gameId: root.gameId, kind: root.kind, file: p }, {
                    done: m => {
                        const art = Object.assign({}, root.game.art ?? {});
                        art[root.kind] = m.path;
                        root.store.patchGame(root.gameId, { art: art });
                        root.close();
                    },
                    error: e => root.store.toast(e, "error", "", null)
                });
            })
        }
    }

    Flow {
        Layout.fillWidth: true
        visible: root.searchResults.length > 0
        spacing: 8
        Repeater {
            model: root.searchResults.slice(0, 10)
            delegate: GcButton {
                required property var modelData
                kind: root.sgdbId === modelData.id ? "tonal" : "surface"
                label: modelData.name + (modelData.year ? " (" + new Date(modelData.year * 1000).getFullYear() + ")" : "")
                onClicked: {
                    root.sgdbId = modelData.id;
                    root.searchResults = [];
                    root.load();
                }
            }
        }
    }

    RowLayout {
        Layout.fillWidth: true
        visible: root.error.length > 0
        spacing: 12
        StyledText {
            Layout.fillWidth: true
            text: root.error
            wrapMode: Text.Wrap
            color: Appearance.colors.colError
        }
        // A missing key is the usual reason: go straight to where it is pasted
        GcButton {
            visible: root.error.indexOf("SteamGridDB key") >= 0
            kind: "tonal"
            iconName: "key"
            label: Translation.tr("Open Settings")
            onClicked: {
                root.close();
                root.store.page = "settings";
            }
        }
    }

    MaterialLoadingIndicator {
        Layout.alignment: Qt.AlignHCenter
        visible: root.loading
        implicitSize: 56
    }

    StyledText {
        visible: !root.loading && root.options.length === 0 && root.error.length === 0
        text: Translation.tr("SteamGridDB has nothing of this kind for the game.")
        color: Appearance.colors.colOnSurfaceVariant
    }

    GridLayout {
        Layout.fillWidth: true
        columns: root.kind === "cover" ? 5 : root.kind === "icon" ? 8 : 3
        columnSpacing: 12
        rowSpacing: 12
        Repeater {
            model: root.options
            delegate: RippleButton {
                id: opt
                required property var modelData
                Layout.fillWidth: true
                Layout.preferredHeight: root.kind === "cover" ? width * 1.5 : root.kind === "icon" ? width : width * 0.42
                buttonRadius: Appearance.rounding.normal
                colBackground: root.kind === "logo" ? Appearance.colors.colLayer3 : "transparent"
                colBackgroundHover: Appearance.colors.colLayer3Hover
                onClicked: root.choose(opt.modelData.url)
                contentItem: ClippingRectangle {
                    radius: opt.hovered ? Appearance.rounding.large : Appearance.rounding.normal
                    color: "transparent"
                    Behavior on radius { NumberAnimation { duration: 200 } }
                    Image {
                        anchors.fill: parent
                        anchors.margins: root.kind === "logo" ? 12 : 0
                        source: opt.modelData.thumb
                        fillMode: root.kind === "logo" || root.kind === "icon" ? Image.PreserveAspectFit : Image.PreserveAspectCrop
                        asynchronous: true
                        sourceSize.width: 400
                    }
                }
            }
        }
    }
}
