pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Layouts

import qs.modules.common
import qs.modules.common.widgets
import qs.services

/** The directories the library is read from */
Flickable {
    id: root

    required property var controller
    readonly property bool fieldFocused: path.activeFocus

    contentWidth: width
    contentHeight: column.implicitHeight + 40
    boundsBehavior: Flickable.StopAtBounds
    clip: true

    WheelScroll {}

    ColumnLayout {
        id: column
        x: Math.round((root.width - width) / 2)
        y: 20
        width: Math.min(760, root.width - 40)
        spacing: 3

        StyledText {
            Layout.fillWidth: true
            Layout.bottomMargin: 12
            text: Translation.tr("Music in these directories and their subdirectories is indexed into your library.")
            wrapMode: Text.WordWrap
            font.pixelSize: 14
            color: Appearance.colors.colSubtext
        }

        Repeater {
            model: root.controller.libraryDirs
            delegate: Rectangle {
                id: entry
                required property string modelData
                required property int index
                readonly property bool first: entry.index === 0
                readonly property bool last: entry.index === root.controller.libraryDirs.length - 1
                Layout.fillWidth: true
                implicitHeight: 68
                color: AudioPlayerStyle.colField
                topLeftRadius: entry.first ? AudioPlayerStyle.radiusBlock : AudioPlayerStyle.radiusJoin
                topRightRadius: topLeftRadius
                bottomLeftRadius: entry.last ? AudioPlayerStyle.radiusBlock : AudioPlayerStyle.radiusJoin
                bottomRightRadius: bottomLeftRadius

                RowLayout {
                    anchors.fill: parent
                    anchors.leftMargin: 14
                    anchors.rightMargin: 12
                    spacing: 14
                    MaterialShapeWrappedMaterialSymbol {
                        shape: MaterialShape.Shape.Cookie6Sided
                        text: "folder"
                        iconSize: 22
                        fill: 1
                        padding: 10
                    }
                    ColumnLayout {
                        Layout.fillWidth: true
                        spacing: 0
                        StyledText {
                            Layout.fillWidth: true
                            text: entry.modelData
                            font.pixelSize: 14
                            font.weight: Font.Medium
                            color: Appearance.colors.colOnSurface
                            elide: Text.ElideMiddle
                        }
                        StyledText {
                            text: root.controller.songCount(root.controller.songsIn(entry.modelData))
                            font.pixelSize: 12
                            color: Appearance.colors.colSubtext
                        }
                    }
                    AudioIconButton {
                        symbol: "delete"
                        iconSize: 20
                        tip: Translation.tr("Remove from library")
                        enabled: root.controller.libraryDirs.length > 1 || root.controller.savedDirCount > 0
                        onClicked: root.controller.removeDir(entry.modelData)
                    }
                }
            }
        }

        RowLayout {
            Layout.fillWidth: true
            Layout.topMargin: 16
            spacing: 8

            Rectangle {
                Layout.fillWidth: true
                implicitHeight: 44
                radius: 22
                color: path.activeFocus ? AudioPlayerStyle.colFieldFocus : AudioPlayerStyle.colField
                Behavior on color {
                    enabled: !Appearance.reducedMotion
                    ColorAnimation { duration: 150 }
                }
                TextInput {
                    id: path
                    horizontalAlignment: LayoutMirroring.enabled && length === 0 ? TextInput.AlignLeft : undefined
                    anchors.fill: parent
                    anchors.leftMargin: 18
                    anchors.rightMargin: 18
                    verticalAlignment: TextInput.AlignVCenter
                    color: Appearance.colors.colOnSurface
                    selectionColor: Appearance.colors.colPrimary
                    selectedTextColor: Appearance.colors.colOnPrimary
                    font.pixelSize: 14
                    font.family: Appearance.font.family.main
                    selectByMouse: true
                    clip: true
                    Keys.onReturnPressed: { root.controller.addDir(text); text = ""; }
                    StyledText {
                        width: parent.width
                        anchors.verticalCenter: parent.verticalCenter
                        visible: path.text.length === 0
                        text: Translation.tr("Type or paste a directory path")
                        color: Appearance.colors.colSubtext
                        font.pixelSize: 14
                    }
                }
            }
            AudioIconButton {
                size: 44
                symbol: "add"
                tone: "tonal"
                tip: Translation.tr("Add directory")
                enabled: path.text.trim().length > 0
                onClicked: { root.controller.addDir(path.text); path.text = ""; }
            }
            AudioPillButton {
                primary: true
                symbol: "folder_open"
                label: Translation.tr("Browse…")
                onClicked: root.controller.pickDir()
            }
        }
    }
}
