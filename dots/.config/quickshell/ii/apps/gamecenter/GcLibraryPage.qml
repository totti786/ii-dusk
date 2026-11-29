pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Layouts
import qs.services
import qs.modules.common
import qs.modules.common.widgets
import qs.modules.common.functions

/**
 * The library: toolbar (search, sort, add, couch mode), the hero for the last game played,
 * then every game that passes the filter as a cover grid. Arrow keys move through the grid,
 * Enter opens a game and Space plays it.
 */
Item {
    id: root

    required property var store
    signal addRequested()
    signal couchRequested()

    readonly property bool showHero: root.store.filter === "all" && root.store.search.length === 0 && root.store.spotlight !== null
    readonly property real minCell: [150, 180, 220][root.store.setting("gridSize") ?? 1] ?? 180
    readonly property int columns: Math.max(2, Math.floor((grid.width + 22) / (root.minCell + 22)))
    readonly property real cellW: Math.floor(grid.width / root.columns)

    function focusSearch(): void {
        search.input.forceActiveFocus();
    }

    function tileMenu(g: var, x: real, y: real): void {
        const items = [];
        const running = root.store.isRunning(g.id);
        if (running)
            items.push({ icon: "stop", label: Translation.tr("Stop"), action: () => root.store.stop(g.id) });
        else if (g.installed)
            items.push({ icon: "play_arrow", label: Translation.tr("Play"), action: () => root.store.play(g.id) });
        else
            items.push({ icon: "download", label: Translation.tr("Install"), action: () => root.store.install(g.id) });
        items.push({ icon: "tune", label: Translation.tr("Details and settings"), action: () => root.store.openGame(g.id, "") });
        items.push({ icon: "favorite", label: g.favourite ? Translation.tr("Remove from favourites") : Translation.tr("Add to favourites"), action: () => root.store.toggleFavourite(g.id) });
        items.push({ icon: "image", label: Translation.tr("Change artwork"), action: () => root.store.openGame(g.id, "art") });
        if (g.installed && (g.installDir || g.prefix || g.source === "windows"))
            items.push({ icon: "folder_open", label: Translation.tr("Open directory"), action: () => root.store.backend.request("prefix_tool", { gameId: g.id, tool: "folder" }, {}) });
        items.push({ icon: g.hidden ? "visibility" : "visibility_off", label: g.hidden ? Translation.tr("Show in library") : Translation.tr("Hide"), action: () => root.store.setHidden(g.id, !g.hidden) });
        menu.openAt(items, x, y);
    }

    ColumnLayout {
        anchors.fill: parent
        spacing: 0

        // Toolbar
        RowLayout {
            Layout.fillWidth: true
            Layout.leftMargin: 28
            Layout.rightMargin: 22
            Layout.topMargin: 20
            Layout.bottomMargin: 14
            spacing: 12

            GcSearchField {
                id: search
                Layout.preferredWidth: 260
                onTextChanged: root.store.search = text
                input.Keys.onDownPressed: grid.forceActiveFocus()
            }

            GcChoice {
                Layout.fillWidth: true
                small: true
                value: root.store.sort
                options: [
                    { value: "recent", label: Translation.tr("Recent") },
                    { value: "az", label: Translation.tr("A–Z") },
                    { value: "playtime", label: Translation.tr("Most played") },
                    { value: "added", label: Translation.tr("Newest") },
                    { value: "rating", label: Translation.tr("Rating"), hint: Translation.tr("Native Linux games first, then by ProtonDB rating") }
                ]
                onPicked: v => root.store.sort = v
            }

            GcButton {
                kind: root.store.installedOnly ? "tonal" : "surface"
                iconName: root.store.installedOnly ? "download_done" : "cloud"
                label: root.store.installedOnly ? Translation.tr("Installed") : Translation.tr("Everything")
                visible: root.store.filter !== "installed"
                onClicked: root.store.installedOnly = !root.store.installedOnly
            }

            GcButton {
                kind: "surface"
                iconName: "refresh"
                busy: root.store.loading
                onClicked: root.store.reload()
                StyledToolTip {
                    text: Translation.tr("Rescan the library")
                }
            }

            GcButton {
                kind: "surface"
                iconName: "weekend"
                onClicked: root.couchRequested()
                StyledToolTip {
                    text: Translation.tr("Couch mode (F11)")
                }
            }

            GcButton {
                kind: "filled"
                iconName: "add"
                label: Translation.tr("Add game")
                onClicked: root.addRequested()
            }
        }

        GridView {
            id: grid
            Layout.fillWidth: true
            Layout.fillHeight: true
            Layout.leftMargin: 18
            Layout.rightMargin: 18
            clip: true
            focus: true
            keyNavigationEnabled: true
            boundsBehavior: Flickable.StopAtBounds
            cellWidth: root.cellW
            cellHeight: Math.round((root.cellW - 22) * 1.5) + 76
            model: root.store.visibleGames
            cacheBuffer: 600
            reuseItems: false
            currentIndex: -1
            highlightFollowsCurrentItem: false

            Keys.onReturnPressed: if (grid.currentItem) root.store.openGame(root.store.visibleGames[grid.currentIndex].id, "")
            Keys.onSpacePressed: if (grid.currentItem) root.store.play(root.store.visibleGames[grid.currentIndex].id)
            Keys.onPressed: ev => {
                if (ev.text.length === 1 && /\S/.test(ev.text) && !(ev.modifiers & Qt.ControlModifier)) {
                    search.input.forceActiveFocus();
                    search.text += ev.text;
                    ev.accepted = true;
                }
            }
            onActiveFocusChanged: if (activeFocus && currentIndex < 0 && count > 0) currentIndex = 0

            WheelScroll {}

            header: Item {
                width: grid.width
                height: (root.showHero ? hero.height + 34 : 6) + sectionTitle.height + 14

                GcHero {
                    id: hero
                    visible: root.showHero
                    x: 10
                    width: parent.width - 20
                    store: root.store
                    game: root.store.spotlight
                    caption: Translation.tr("Continue playing")
                    onDetailsRequested: root.store.openGame(root.store.spotlight.id, "")
                }

                RowLayout {
                    id: sectionTitle
                    anchors.left: parent.left
                    anchors.right: parent.right
                    anchors.leftMargin: 14
                    anchors.rightMargin: 14
                    anchors.bottom: parent.bottom
                    anchors.bottomMargin: 14
                    StyledText {
                        text: {
                            const f = root.store.filter;
                            const names = { all: Translation.tr("Library"), installed: Translation.tr("Installed"), favourites: Translation.tr("Favourites"),
                                recent: Translation.tr("Recently played"), hidden: Translation.tr("Hidden games") };
                            return root.store.search.length > 0 ? Translation.tr("Results for “%1”").arg(root.store.search) : (names[f] ?? root.store.sourceLabel(f));
                        }
                        color: Appearance.colors.colOnLayer1
                        font.family: Appearance.font.family.title
                        font.pixelSize: 26
                        font.variableAxes: ({ "wght": 700, "ROND": 100 })
                    }
                    StyledText {
                        Layout.leftMargin: 6
                        Layout.alignment: Qt.AlignBaseline
                        text: Translation.tr("%1 games").arg(grid.count)
                        color: Appearance.colors.colSubtext
                        font.pixelSize: Appearance.font.pixelSize.normal
                    }
                    Item { Layout.fillWidth: true }
                }
            }

            delegate: Item {
                id: cell
                required property var modelData
                required property int index
                width: grid.cellWidth
                height: grid.cellHeight

                GcTile {
                    x: 11
                    y: 0
                    width: cell.width - 22
                    game: cell.modelData
                    store: root.store
                    focusedByKeys: grid.activeFocus && grid.currentIndex === cell.index
                    onActivated: root.store.openGame(cell.modelData.id, "")
                    onContextRequested: (mx, my) => {
                        const p = mapToItem(root, mx, my);
                        root.tileMenu(cell.modelData, p.x, p.y);
                    }
                }
            }

            footer: Item {
                width: grid.width
                height: 40
            }

            // Empty states
            ColumnLayout {
                anchors.centerIn: parent
                anchors.verticalCenterOffset: 60
                visible: grid.count === 0 && root.store.loadedOnce
                spacing: 14
                width: Math.min(440, parent.width - 40)

                MaterialShapeWrappedMaterialSymbol {
                    Layout.alignment: Qt.AlignHCenter
                    text: root.store.search.length > 0 ? "search_off" : "sports_esports"
                    iconSize: 40
                    padding: 22
                    shape: MaterialShape.Shape.Cookie9Sided
                    color: Appearance.colors.colSecondaryContainer
                    colSymbol: Appearance.colors.colOnSecondaryContainer
                }
                StyledText {
                    Layout.fillWidth: true
                    horizontalAlignment: Text.AlignHCenter
                    wrapMode: Text.Wrap
                    text: root.store.search.length > 0 ? Translation.tr("No game matches “%1”").arg(root.store.search)
                        : root.store.filter === "emulator" ? Translation.tr("Add a ROM directory to see your games here")
                        : ["epic", "gog", "amazon"].indexOf(root.store.filter) >= 0 ? Translation.tr("Sign in on the Stores page to see your games")
                        : Translation.tr("Nothing here yet")
                    color: Appearance.colors.colOnLayer1
                    font.pixelSize: Appearance.font.pixelSize.larger
                    font.variableAxes: ({ "wght": 600 })
                }
                GcButton {
                    Layout.alignment: Qt.AlignHCenter
                    visible: root.store.search.length === 0
                    kind: "tonal"
                    iconName: ["epic", "gog", "amazon"].indexOf(root.store.filter) >= 0 ? "storefront" : "add"
                    label: ["epic", "gog", "amazon"].indexOf(root.store.filter) >= 0 ? Translation.tr("Open Stores") : Translation.tr("Add game")
                    onClicked: ["epic", "gog", "amazon"].indexOf(root.store.filter) >= 0 ? root.store.page = "stores" : root.addRequested()
                }
            }
        }
    }

    // First load
    MaterialLoadingIndicator {
        anchors.centerIn: parent
        visible: !root.store.loadedOnce
        implicitSize: 64
    }

    GcMenu {
        id: menu
    }
}
