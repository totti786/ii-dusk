pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Layouts

import qs.modules.common
import qs.modules.common.widgets
import qs.services

/** The rail: what is playing, the library, and the directories it is read from */
Item {
    id: root

    required property var controller
    property bool forceCollapsed: false
    property bool userCollapsed: false
    readonly property bool collapsed: root.forceCollapsed || root.userCollapsed
    readonly property string page: root.controller.page
    /// The page, or the grid an opened album or artist was picked from
    readonly property string section: {
        if (root.page !== "songs")
            return root.page;
        const kind = root.controller.scopeKind;
        return kind === "album" ? "albums" : (kind === "artist" ? "artists" : (kind === "dir" ? "dir" : "songs"));
    }

    implicitWidth: root.collapsed ? AudioPlayerStyle.railWidthCollapsed : AudioPlayerStyle.railWidth
    Behavior on implicitWidth {
        enabled: !Appearance.reducedMotion
        animation: Appearance.animation.elementMove.numberAnimation.createObject(this)
    }

    function trigger(row: var): void {
        if (row.directory)
            root.controller.scope("dir", row.directory);
        else if (row.rescan)
            root.controller.rescan();
        else
            root.controller.go(row.key);
    }

    ColumnLayout {
        anchors.fill: parent
        spacing: 0

        Item {
            Layout.fillWidth: true
            implicitHeight: 56

            HoverHandler { id: brandHover }

            RowLayout {
                anchors.fill: parent
                anchors.leftMargin: root.collapsed ? 0 : 4
                anchors.rightMargin: root.collapsed ? 0 : 4
                spacing: 12

                MaterialShapeWrappedMaterialSymbol {
                    visible: !root.collapsed
                    shape: brandHover.hovered ? MaterialShape.Shape.Sunny : MaterialShape.Shape.Cookie9Sided
                    text: "headphones"
                    iconSize: 22
                    fill: 1
                    padding: 11
                    color: Appearance.colors.colPrimary
                    colSymbol: Appearance.colors.colOnPrimary
                }

                ColumnLayout {
                    visible: !root.collapsed
                    Layout.fillWidth: true
                    spacing: 2
                    StyledText {
                        text: Translation.tr("Music")
                        font.family: Appearance.font.family.title
                        font.pixelSize: 23
                        font.variableAxes: AudioPlayerStyle.axesDisplay
                        color: Appearance.colors.colOnSurface
                    }
                    StyledText {
                        Layout.fillWidth: true
                        text: root.controller.scanning
                            ? Translation.tr("Indexing… %1 songs").arg(root.controller.scanCount)
                            : root.controller.songCount(root.controller.tracks.length) + " · " + root.controller.albumCount(root.controller.albums.length)
                        elide: Text.ElideRight
                        font.pixelSize: 11
                        font.variableAxes: AudioPlayerStyle.axesCondensed
                        color: Appearance.colors.colSubtext
                    }
                }

                AudioIconButton {
                    Layout.alignment: root.collapsed ? Qt.AlignHCenter : Qt.AlignVCenter
                    Layout.fillWidth: root.collapsed
                    size: 38
                    iconSize: 20
                    enabled: !root.forceCollapsed
                    symbol: root.collapsed ? "left_panel_open" : "left_panel_close"
                    tip: root.collapsed ? Translation.tr("Expand sidebar") : Translation.tr("Collapse sidebar")
                    onClicked: root.userCollapsed = !root.userCollapsed
                }
            }
        }

        Flickable {
            id: flick
            Layout.fillWidth: true
            Layout.fillHeight: true
            Layout.topMargin: 4
            contentWidth: width
            contentHeight: column.implicitHeight + 8
            boundsBehavior: Flickable.StopAtBounds
            clip: true

            WheelScroll {}

            ColumnLayout {
                id: column
                width: flick.width
                spacing: 0

                M3ERailGroup {
                    Layout.fillWidth: true
                    collapsed: root.collapsed
                    currentLoc: root.page
                    rows: [
                        { key: "now", loc: "now", label: Translation.tr("Now playing"), icon: "graphic_eq" },
                        { key: "queue", loc: "queue", label: Translation.tr("Queue"), icon: "queue_music",
                            badge: !root.collapsed && root.controller.queueEntries.length > 0 ? root.controller.queueEntries.length : null }
                    ]
                    onRowTriggered: row => root.trigger(row)
                }

                M3ECollapsibleSection {
                    Layout.fillWidth: true
                    title: Translation.tr("Library")
                    collapsed: root.collapsed

                    M3ERailGroup {
                        Layout.fillWidth: true
                        collapsed: root.collapsed
                        rows: [
                            { key: "songs", label: Translation.tr("Songs"), icon: "music_note",
                                badge: root.collapsed ? null : root.controller.tracks.length, active: root.section === "songs" },
                            { key: "albums", label: Translation.tr("Albums"), icon: "album",
                                badge: root.collapsed ? null : root.controller.albums.length, active: root.section === "albums" },
                            { key: "artists", label: Translation.tr("Artists"), icon: "artist",
                                badge: root.collapsed ? null : root.controller.artists.length, active: root.section === "artists" }
                        ]
                        onRowTriggered: row => root.trigger(row)
                    }
                }

                M3ECollapsibleSection {
                    Layout.fillWidth: true
                    title: Translation.tr("Directories")
                    collapsed: root.collapsed

                    M3ERailGroup {
                        Layout.fillWidth: true
                        collapsed: root.collapsed
                        rows: root.controller.libraryDirs.map(d => ({
                            key: "dir:" + d,
                            directory: d,
                            label: d.slice(d.lastIndexOf("/") + 1) || d,
                            icon: "folder",
                            trailingText: String(root.controller.songsIn(d)),
                            active: root.section === "dir" && root.controller.scopeName === d
                        })).concat([{ key: "folders", label: Translation.tr("Manage directories"), icon: "folder_managed",
                            active: root.page === "folders" }])
                        onRowTriggered: row => root.trigger(row)
                    }
                }
            }
        }

        M3ERailGroup {
            Layout.fillWidth: true
            Layout.topMargin: 8
            collapsed: root.collapsed
            rows: [{ key: "rescan", rescan: true, active: false,
                icon: root.controller.scanning ? "hourglass_top" : "refresh",
                label: root.controller.scanning ? Translation.tr("Indexing…") : Translation.tr("Rescan library") }]
            onRowTriggered: row => root.trigger(row)
        }
    }
}
