pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Layouts
import qs.services
import qs.modules.common
import qs.modules.common.widgets
import ".."
import "../git"
import "../FileManagerFormat.js" as Fmt

/**
 * Virtualized ListView row matching Expressive File Manager's FileTile.tsx:ListRow.
 */
Item {
    id: root

    property var item: ({})
    property bool selected: false
    property bool cut: false
    property bool dropOver: false
    property bool renaming: false
    property bool starred: false
    property string gitState: ""      // how Git sees it: modified, staged, untracked, …
    property bool gitRepo: false      // a directory that is a repository itself
    property string subText: ""
    property string customIcon: ""
    property string customHue: ""
    property bool fromPhone: false
    property var tags: []
    property Item dragSurface: null
    property bool dragEnabled: true

    signal clicked(var mouse)
    signal doubleClicked()
    signal middleClicked()
    signal contextMenuRequested(real globalX, real globalY)
    signal renameCommitted(string newName)
    signal renameCancelled()
    signal dragStarted(real winX, real winY, bool copyMode)
    signal dragMoved(real winX, real winY, bool copyMode)
    signal dragDropped(real winX, real winY, bool copyMode)
    signal dragCancelled()

    readonly property bool isDir: !!(root.item?.isDir || root.item?.kind === "folder")
    readonly property bool isHidden: !!(root.item?.hidden || String(root.item?.name ?? "").startsWith("."))
    readonly property int childCount: Number(root.item?.childCount ?? 0)

    readonly property int thumbDim: 36
    readonly property int thumbBucket: 64

    implicitHeight: 50
    opacity: root.cut ? 0.45 : 1.0
    property bool _pooled: false

    ListView.onPooled: root._pooled = true
    ListView.onReused: root._pooled = false

    HoverHandler {
        id: rowHover
    }

    Item {
        anchors.fill: parent
        anchors.topMargin: 1
        anchors.bottomMargin: 1

        // Separate hover & selection layers (zero flicker on click)
        Rectangle {
            anchors.fill: parent
            radius: 24
            color: Qt.alpha(FileManagerStyle.colOnSurface, 0.06)
            opacity: (!root.selected && !root.dropOver && rowHover.hovered) ? 1.0 : 0.0
            Behavior on opacity {
                enabled: !FileManagerStyle.reducedMotion
                NumberAnimation { duration: 120; easing.type: Easing.OutCubic }
            }
        }

        Rectangle {
            anchors.fill: parent
            radius: 24
            color: root.dropOver ? FileManagerStyle.colTertiaryContainer : FileManagerStyle.colSecondaryContainer
            opacity: (root.selected || root.dropOver) ? 1.0 : 0.0
            Behavior on opacity {
                enabled: !FileManagerStyle.reducedMotion
                NumberAnimation { duration: 150; easing.type: Easing.OutCubic }
            }
        }

        MouseArea {
            id: rowMouse
            anchors.fill: parent
            acceptedButtons: Qt.LeftButton | Qt.RightButton | Qt.MiddleButton
            preventStealing: true

            property real pressX: 0
            property real pressY: 0
            property bool dragging: false
            property bool justDragged: false

            onPressed: mouse => {
                justDragged = false;
                dragging = false;
                if (mouse.button === Qt.LeftButton && !root.renaming) {
                    pressX = mouse.x;
                    pressY = mouse.y;
                }
            }
            onPositionChanged: mouse => {
                if (!(mouse.buttons & Qt.LeftButton) || !root.dragEnabled || root.renaming || !root.dragSurface)
                    return;
                const copyMod = (mouse.modifiers & Qt.ControlModifier) !== 0;
                if (!dragging) {
                    if (Math.abs(mouse.x - pressX) > 6 || Math.abs(mouse.y - pressY) > 6) {
                        dragging = true;
                        const pt = mapToItem(root.dragSurface, mouse.x, mouse.y);
                        root.dragStarted(pt.x, pt.y, copyMod);
                    }
                } else {
                    const pt = mapToItem(root.dragSurface, mouse.x, mouse.y);
                    root.dragMoved(pt.x, pt.y, copyMod);
                }
            }
            onReleased: mouse => {
                if (dragging) {
                    dragging = false;
                    justDragged = true;
                    const pt = mapToItem(root.dragSurface, mouse.x, mouse.y);
                    root.dragDropped(pt.x, pt.y, (mouse.modifiers & Qt.ControlModifier) !== 0);
                }
            }
            onCanceled: {
                if (dragging) {
                    dragging = false;
                    justDragged = true;
                    root.dragCancelled();
                }
            }
            onClicked: mouse => {
                if (justDragged) {
                    justDragged = false;
                    return;
                }
                if (mouse.button === Qt.MiddleButton) {
                    root.middleClicked();
                } else if (mouse.button === Qt.RightButton) {
                    const pt = mapToGlobal(mouse.x, mouse.y);
                    root.contextMenuRequested(pt.x, pt.y);
                } else {
                    root.clicked(mouse);
                }
            }
            onDoubleClicked: mouse => {
                if (mouse.button === Qt.LeftButton && !justDragged)
                    root.doubleClicked();
            }
        }

        RowLayout {
            anchors.fill: parent
            anchors.leftMargin: 6
            anchors.rightMargin: 18
            spacing: 12

            // Name column (icon/thumb + label + star)
            RowLayout {
                Layout.fillWidth: true
                spacing: 12

                Item {
                    id: artBox
                    implicitWidth: root.thumbDim
                    implicitHeight: root.thumbDim

                    Loader {
                        id: artLoader
                        anchors.fill: parent
                        active: !root._pooled && !!root.item && String(root.item.path ?? "").length > 0
                        sourceComponent: root.isDir ? folderArtComp : fileThumbComp
                    }

                    Component {
                        id: folderArtComp
                        Item {
                            FolderArt {
                                anchors.centerIn: parent
                                width: parent.width
                                height: FileManagerStyle.simpleIcons ? width : Math.round(width / 1.25)
                                item: root.item
                                customIcon: root.customIcon
                                customHue: root.customHue
                                hovered: rowHover.hovered
                                dropOver: root.dropOver
                                dimmed: root.isHidden || root.cut
                            }
                        }
                    }

                    Component {
                        id: fileThumbComp
                        Item {
                            FileThumb {
                                anchors.fill: parent
                                item: root.item
                                thumbBucket: root.thumbBucket
                                dimmed: root.isHidden || root.cut
                                listMode: true
                                radius: root.selected ? Math.round(root.thumbDim / 2) : 8

                                Behavior on radius {
                                    enabled: !FileManagerStyle.reducedMotion
                                    NumberAnimation { duration: 200; easing.type: Easing.OutCubic }
                                }
                            }
                        }
                    }
                }

                Loader {
                    Layout.fillWidth: true
                    Layout.maximumWidth: 340
                    active: root.renaming
                    visible: active
                    sourceComponent: Rectangle {
                        implicitHeight: 30
                        radius: 10
                        color: FileManagerStyle.colSurface

                        TextInput {
                            anchors.fill: parent
                            anchors.leftMargin: 8
                            anchors.rightMargin: 8
                            verticalAlignment: TextInput.AlignVCenter
                            text: String(root.item?.name ?? "")
                            color: FileManagerStyle.colOnSurface
                            selectionColor: FileManagerStyle.colPrimaryContainer
                            selectedTextColor: FileManagerStyle.colOnPrimaryContainer
                            font.family: FileManagerStyle.fontMain
                            font.pixelSize: 13
                            font.weight: Font.DemiBold
                            clip: true

                            Component.onCompleted: {
                                forceActiveFocus();
                                const dot = text.lastIndexOf(".");
                                if (!root.isDir && dot > 0)
                                    select(0, dot);
                                else
                                    selectAll();
                            }
                            onAccepted: root.renameCommitted(text)
                            Keys.onEscapePressed: root.renameCancelled()
                            onActiveFocusChanged: if (!activeFocus) root.renameCommitted(text)
                        }
                    }
                }

                StyledText {
                    visible: !root.renaming
                    Layout.fillWidth: true
                    elide: Text.ElideRight
                    text: FileOps.displayName(root.item)
                    font.pixelSize: 14
                    font.weight: root.selected ? Font.Bold : Font.Medium
                    color: root.selected
                        ? FileManagerStyle.colOnSecondaryContainer
                        : (root.isHidden ? FileManagerStyle.colSubtext : FileManagerStyle.colOnSurface)
                }

                Loader {
                    active: !root._pooled && root.isDir && root.item?.isSymlink === true
                    visible: active
                    sourceComponent: MaterialSymbol {
                        text: "link"
                        iconSize: 16
                        color: root.selected ? FileManagerStyle.colOnSecondaryContainer : FileManagerStyle.colTertiary

                        HoverHandler { id: linkHover }
                        StyledToolTip {
                            text: Translation.tr("Symbolic link")
                            extraVisibleCondition: linkHover.hovered
                        }
                    }
                }

                Loader {
                    active: root.gitState.length > 0
                    visible: active
                    sourceComponent: GitBadge { state_: root.gitState }
                }

                MaterialSymbol {
                    visible: root.gitRepo
                    text: "account_tree"
                    iconSize: 16
                    color: FileManagerStyle.colPrimary
                }

                MaterialSymbol {
                    visible: root.starred
                    text: "star"
                    iconSize: 16
                    fill: 1
                    color: FileManagerStyle.colAmber
                }

                MaterialSymbol {
                    visible: root.fromPhone
                    text: "smartphone"
                    iconSize: 16
                    fill: 1
                    color: FileManagerStyle.colTertiary
                }

                Row {
                    visible: Array.isArray(root.tags) && root.tags.length > 0
                    spacing: 4
                    Repeater {
                        model: Array.isArray(root.tags) ? root.tags.slice(0, 3) : []
                        delegate: Rectangle {
                            required property var modelData
                            width: 8
                            height: 8
                            radius: 4
                            color: FileManagerStyle.tagColor(String(modelData))
                        }
                    }
                }
            }

            // Modified column (150px)
            StyledText {
                Layout.preferredWidth: 150
                elide: Text.ElideRight
                text: root.subText.length > 0 ? root.subText : Fmt.fmtAgo(root.item?.mtime ?? 0)
                font.family: FileManagerStyle.fontMain
                font.pixelSize: 13
                color: root.selected ? Qt.alpha(FileManagerStyle.colOnSecondaryContainer, 0.8) : FileManagerStyle.colSubtext
            }

            // Type column (140px)
            StyledText {
                Layout.preferredWidth: 140
                renderType: Text.QtRendering
                verticalAlignment: Text.AlignVCenter
                elide: Text.ElideRight
                text: root.isDir ? "Directory" : Fmt.kindInfo(root.item?.kind).label
                font.pixelSize: 13
                color: root.selected ? Qt.alpha(FileManagerStyle.colOnSecondaryContainer, 0.8) : FileManagerStyle.colSubtext
            }

            // Size column (90px, right-aligned)
            Text {
                Layout.preferredWidth: 90
                renderType: Text.QtRendering
                horizontalAlignment: Text.AlignRight
                verticalAlignment: Text.AlignVCenter
                elide: Text.ElideRight
                // Folders show how many items they hold, or their size once it has been counted
                text: !root.isDir ? Fmt.fmtSize(root.item?.size ?? 0)
                    : root.item?.totalSize !== undefined ? Fmt.fmtSize(root.item.totalSize)
                    : root.childCount === 1 ? Translation.tr("1 item") : Translation.tr("%1 items").arg(root.childCount)
                font.pixelSize: 13
                font.weight: Font.DemiBold
                color: root.selected ? FileManagerStyle.colOnSecondaryContainer : FileManagerStyle.colOnSurface
            }
        }
    }
}
