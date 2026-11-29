pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Layouts
import qs.services
import qs.modules.common
import qs.modules.common.widgets
import qs.modules.common.functions

/**
 * Navigation on the window background: library filters with counts, then the stores,
 * tools and settings pages. The active row is a solid pill; hover is a surface shade.
 */
Item {
    id: root

    required property var store

    implicitWidth: 248

    readonly property var libraryRows: [
        { key: "all", icon: "apps", label: Translation.tr("All games") },
        { key: "installed", icon: "download_done", label: Translation.tr("Installed") },
        { key: "favourites", icon: "favorite", label: Translation.tr("Favourites") },
        { key: "recent", icon: "history", label: Translation.tr("Recently played") }
    ]
    readonly property var sourceRows: [
        { key: "steam", icon: "cloud", label: "Steam" },
        { key: "windows", icon: "window", label: Translation.tr("Windows") },
        { key: "epic", icon: "storefront", label: "Epic Games" },
        { key: "gog", icon: "storefront", label: "GOG" },
        { key: "amazon", icon: "storefront", label: "Amazon Games" },
        { key: "emulator", icon: "videogame_asset", label: Translation.tr("Emulators") },
        { key: "native", icon: "terminal", label: Translation.tr("Linux") },
        { key: "hidden", icon: "visibility_off", label: Translation.tr("Hidden") }
    ]
    readonly property var pageRows: [
        { key: "stores", icon: "storefront", label: Translation.tr("Stores") },
        { key: "runners", icon: "layers", label: Translation.tr("Runners") },
        { key: "tools", icon: "build", label: Translation.tr("Tools") },
        { key: "settings", icon: "settings", label: Translation.tr("Settings") }
    ]

    function isActive(key: string, isPage: bool): bool {
        if (isPage)
            return root.store.page === key;
        return (root.store.page === "library" || root.store.page === "game") && root.store.filter === key;
    }

    ColumnLayout {
        anchors.fill: parent
        anchors.margins: 14
        anchors.topMargin: 18
        spacing: 2

        RowLayout {
            Layout.leftMargin: 12
            Layout.bottomMargin: 18
            spacing: 12
            MaterialShapeWrappedMaterialSymbol {
                text: "sports_esports"
                iconSize: 26
                padding: 9
                shape: MaterialShape.Shape.Cookie7Sided
                color: Appearance.colors.colPrimary
                colSymbol: Appearance.colors.colOnPrimary
            }
            StyledText {
                text: Translation.tr("Games")
                color: Appearance.colors.colOnLayer0
                font.family: Appearance.font.family.title
                font.pixelSize: 22
                font.variableAxes: ({ "wght": 720, "wdth": 100, "ROND": 100 })
            }
        }

        Flickable {
            Layout.fillWidth: true
            Layout.fillHeight: true
            contentHeight: rows.implicitHeight
            clip: true
            boundsBehavior: Flickable.StopAtBounds

            ColumnLayout {
                id: rows
                width: parent.width
                spacing: 2

                Repeater {
                    model: root.libraryRows
                    delegate: NavRow {}
                }

                SectionLabel { text: Translation.tr("Sources") }

                Repeater {
                    model: root.sourceRows.filter(r => r.key === "steam" || r.key === "windows" || (root.store.counts[r.key] ?? 0) > 0)
                    delegate: NavRow {}
                }

                SectionLabel { text: Translation.tr("Manage") }

                Repeater {
                    model: root.pageRows
                    delegate: NavRow {
                        isPage: true
                    }
                }
            }
        }

        // Running game shortcut
        Rectangle {
            id: nowPlaying
            readonly property var runningIds: Object.keys(root.store.running)
            readonly property var game: runningIds.length > 0 ? (root.store.byId[runningIds[0]] ?? null) : null
            visible: game !== null
            Layout.fillWidth: true
            Layout.preferredHeight: 64
            radius: Appearance.rounding.large
            color: Appearance.colors.colTertiaryContainer

            RowLayout {
                anchors.fill: parent
                anchors.margins: 10
                spacing: 10
                GcArt {
                    Layout.preferredWidth: 30
                    Layout.preferredHeight: 44
                    game: nowPlaying.game
                    rev: root.store.artRev
                    kind: "cover"
                    radius: 6
                    showFallbackTitle: false
                }
                ColumnLayout {
                    Layout.fillWidth: true
                    spacing: 0
                    StyledText {
                        Layout.fillWidth: true
                        elide: Text.ElideRight
                        text: {
                            // The tile and the banner say what is being waited for; here there is room for less
                            const s = root.store.stages[nowPlaying.game?.id ?? ""];
                            if (!s)
                                return Translation.tr("Playing");
                            return s.percent === null ? Translation.tr("Starting") : Translation.tr("Starting (%1%)").arg(s.percent);
                        }
                        font.pixelSize: Appearance.font.pixelSize.smaller
                        color: Appearance.colors.colOnTertiaryContainer
                        opacity: 0.8
                    }
                    StyledText {
                        Layout.fillWidth: true
                        text: nowPlaying.game?.title ?? ""
                        elide: Text.ElideRight
                        color: Appearance.colors.colOnTertiaryContainer
                        font.variableAxes: ({ "wght": 650 })
                    }
                }
                GcButton {
                    kind: "text"
                    iconName: "stop"
                    implicitWidth: 36
                    implicitHeight: 36
                    onClicked: root.store.stop(nowPlaying.game.id)
                }
            }
        }
    }

    component SectionLabel: StyledText {
        Layout.leftMargin: 16
        Layout.topMargin: 18
        Layout.bottomMargin: 6
        color: Appearance.colors.colSubtext
        font.pixelSize: Appearance.font.pixelSize.smaller
        font.variableAxes: ({ "wght": 600, "wdth": 105 })
    }

    component NavRow: RippleButton {
        id: row
        required property var modelData
        property bool isPage: false
        readonly property bool active: root.isActive(row.modelData.key, row.isPage)
        readonly property int count: row.isPage ? -1 : (root.store.counts[row.modelData.key] ?? 0)

        Layout.fillWidth: true
        implicitHeight: 46
        buttonRadius: Appearance.rounding.full
        colBackground: row.active ? Appearance.colors.colSecondaryContainer : "transparent"
        colBackgroundHover: row.active ? Appearance.colors.colSecondaryContainerHover : Appearance.colors.colLayer0Hover
        colRipple: row.active ? Appearance.colors.colSecondaryContainerActive : Appearance.colors.colLayer0Active

        onClicked: {
            if (row.isPage) {
                root.store.page = row.modelData.key;
            } else {
                root.store.filter = row.modelData.key;
                root.store.page = "library";
            }
        }

        contentItem: RowLayout {
            spacing: 14
            MaterialSymbol {
                Layout.leftMargin: 14
                text: row.modelData.icon
                iconSize: 22
                fill: row.active ? 1 : 0
                color: row.active ? Appearance.colors.colOnSecondaryContainer : Appearance.colors.colOnLayer0
            }
            StyledText {
                Layout.fillWidth: true
                text: row.modelData.label
                elide: Text.ElideRight
                color: row.active ? Appearance.colors.colOnSecondaryContainer : Appearance.colors.colOnLayer0
                font.pixelSize: Appearance.font.pixelSize.normal
                font.variableAxes: row.active ? ({ "wght": 650, "ROND": 100 }) : ({ "wght": 480, "ROND": 100 })
            }
            StyledText {
                Layout.rightMargin: 16
                visible: row.count > 0
                text: String(row.count)
                color: row.active ? Appearance.colors.colOnSecondaryContainer : Appearance.colors.colSubtext
                font.pixelSize: Appearance.font.pixelSize.smaller
                font.family: Appearance.font.family.numbers
            }
        }
    }
}
