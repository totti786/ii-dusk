pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Layouts

import qs.modules.common
import qs.modules.common.widgets
import qs.services

/** Where you are, the search, and what can be done with the songs shown */
Rectangle {
    id: root

    required property var controller
    readonly property string page: root.controller.page
    readonly property bool songs: root.page === "songs"
    readonly property bool scoped: root.songs && root.controller.scopeKind !== ""
    readonly property bool searchFocused: input.activeFocus

    function focusSearch(): void {
        input.forceActiveFocus();
        input.selectAll();
    }

    implicitHeight: 64
    radius: AudioPlayerStyle.radiusToolbar
    color: AudioPlayerStyle.colPane

    RowLayout {
        anchors.fill: parent
        anchors.leftMargin: root.scoped ? 10 : 22
        anchors.rightMargin: 10
        spacing: 8

        AudioIconButton {
            visible: root.scoped
            size: 44
            symbol: "arrow_back"
            tip: Translation.tr("Back")
            onClicked: root.controller.leaveScope()
        }

        ColumnLayout {
            Layout.fillWidth: true
            Layout.leftMargin: root.scoped ? 4 : 0
            spacing: 0
            StyledText {
                Layout.fillWidth: true
                text: {
                    if (root.page === "albums")
                        return Translation.tr("Albums");
                    if (root.page === "artists")
                        return Translation.tr("Artists");
                    if (root.page === "queue")
                        return Translation.tr("Queue");
                    if (root.page === "folders")
                        return Translation.tr("Directories");
                    if (root.controller.scopeKind === "album")
                        return Translation.tr("Album");
                    if (root.controller.scopeKind === "artist")
                        return Translation.tr("Artist");
                    if (root.controller.scopeKind === "dir")
                        return Translation.tr("Directory");
                    return Translation.tr("Songs");
                }
                font.family: Appearance.font.family.title
                font.pixelSize: 20
                font.variableAxes: AudioPlayerStyle.axesDisplay
                color: Appearance.colors.colOnSurface
                elide: Text.ElideRight
            }
            StyledText {
                Layout.fillWidth: true
                // The banner under an opened album or artist already counts its songs
                visible: !root.scoped
                text: {
                    if (root.page === "albums")
                        return root.controller.albumCount(root.controller.albums.length);
                    if (root.page === "artists")
                        return root.controller.artistCount(root.controller.artists.length);
                    if (root.page === "folders")
                        return Translation.tr("Where your library is read from");
                    const list = root.page === "queue" ? root.controller.queueEntries : root.controller.shown;
                    return root.controller.songCount(list.length) + " · " + root.controller.totalTime(list);
                }
                font.pixelSize: 12
                font.variableAxes: AudioPlayerStyle.axesCondensed
                color: Appearance.colors.colSubtext
                elide: Text.ElideRight
            }
        }

        Rectangle {
            visible: root.songs
            Layout.preferredWidth: Math.max(220, Math.min(380, root.width * 0.42))
            implicitHeight: 44
            radius: 22
            color: input.activeFocus ? AudioPlayerStyle.colFieldFocus : AudioPlayerStyle.colField
            Behavior on color {
                enabled: !Appearance.reducedMotion
                ColorAnimation { duration: 150 }
            }

            RowLayout {
                anchors.fill: parent
                anchors.leftMargin: 16
                anchors.rightMargin: 6
                spacing: 10
                MaterialSymbol {
                    text: "search"
                    iconSize: 20
                    color: input.activeFocus ? Appearance.colors.colPrimary : Appearance.colors.colSubtext
                }
                TextInput {
                    id: input
                    horizontalAlignment: LayoutMirroring.enabled ? TextInput.AlignLeft : undefined
                    Layout.fillWidth: true
                    Layout.alignment: Qt.AlignVCenter
                    onTextChanged: root.controller.query = text
                    color: Appearance.colors.colOnSurface
                    selectionColor: Appearance.colors.colPrimary
                    selectedTextColor: Appearance.colors.colOnPrimary
                    font.pixelSize: 14
                    font.family: Appearance.font.family.main
                    selectByMouse: true
                    clip: true
                    Keys.onReturnPressed: root.controller.playList(root.controller.shown, 0)
                    Component.onCompleted: text = root.controller.query
                    StyledText {
                        width: parent.width
                        anchors.verticalCenter: parent.verticalCenter
                        visible: input.text.length === 0
                        text: Translation.tr("Search songs, artists, albums")
                        color: Appearance.colors.colSubtext
                        font.pixelSize: 14
                        elide: Text.ElideRight
                    }
                    Connections {
                        target: root.controller
                        function onQueryChanged(): void {
                            if (input.text !== root.controller.query)
                                input.text = root.controller.query;
                        }
                    }
                }
                AudioIconButton {
                    size: 32
                    iconSize: 18
                    visible: root.controller.query.length > 0
                    symbol: "close"
                    tip: Translation.tr("Clear search")
                    onClicked: { root.controller.query = ""; root.controller.releaseKeys(); }
                }
            }
        }

        AudioIconButton {
            visible: root.songs && !root.scoped
            size: 44
            symbol: "shuffle"
            tone: "tonal"
            tip: Translation.tr("Shuffle these songs")
            enabled: root.controller.shown.length > 0
            onClicked: root.controller.shuffleList(root.controller.shown)
        }
        AudioPillButton {
            visible: root.songs && !root.scoped
            primary: true
            symbol: "play_arrow"
            label: Translation.tr("Play")
            enabled: root.controller.shown.length > 0
            onClicked: root.controller.playList(root.controller.shown, 0)
        }
    }
}
