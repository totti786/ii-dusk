import QtQuick
import Quickshell
import Quickshell.Wayland
import Quickshell.Widgets
import qs.modules.common
import qs.modules.common.widgets
import qs.services

PanelWindow {
    id: root
    required property string imagePath
    signal pinClosed

    property real zoom: 1
    property real left: 30
    property real top: 72
    readonly property real fit: Math.min(1, (screen?.width ?? 800) * 0.48 / Math.max(1, picture.implicitWidth),
        (screen?.height ?? 600) * 0.48 / Math.max(1, picture.implicitHeight))

    visible: picture.status === Image.Ready
    color: "transparent"
    anchors { top: true; left: true }
    margins { top: Math.round(root.top); left: Math.round(root.left) }
    exclusionMode: ExclusionMode.Ignore
    WlrLayershell.layer: WlrLayer.Overlay
    WlrLayershell.namespace: "quickshell:screenshotPin"
    WlrLayershell.keyboardFocus: WlrKeyboardFocus.OnDemand
    implicitWidth: Math.min((screen?.width ?? 800) - 12, Math.max(96, picture.implicitWidth * fit * zoom))
    implicitHeight: Math.min((screen?.height ?? 600) - 12, Math.max(64, picture.implicitHeight * fit * zoom))

    Item {
        anchors.fill: parent
        focus: true
        Keys.onEscapePressed: root.pinClosed()

        ClippingRectangle {
            anchors.fill: parent
            radius: Appearance.rounding.normal
            color: Appearance.colors.colLayer0

            Image {
                id: picture
                anchors.fill: parent
                source: "file://" + root.imagePath.split("/").map(encodeURIComponent).join("/")
                fillMode: Image.PreserveAspectFit
                asynchronous: true
                onStatusChanged: if (status === Image.Error) root.pinClosed()
            }
        }

        MouseArea {
            anchors.fill: parent
            cursorShape: pressed ? Qt.ClosedHandCursor : Qt.OpenHandCursor
            property point pressPosition
            onPressed: mouse => {
                forceActiveFocus();
                pressPosition = Qt.point(mouse.x, mouse.y);
            }
            onPositionChanged: mouse => {
                if (!pressed)
                    return;
                root.left = Math.max(0, Math.min(root.screen.width - root.width, root.left + mouse.x - pressPosition.x));
                root.top = Math.max(0, Math.min(root.screen.height - root.height, root.top + mouse.y - pressPosition.y));
            }
            onWheel: wheel => {
                root.zoom = Math.max(0.35, Math.min(3, root.zoom * Math.pow(1.15, wheel.angleDelta.y / 120)));
                root.left = Math.max(0, Math.min(root.left, root.screen.width - root.width));
                root.top = Math.max(0, Math.min(root.top, root.screen.height - root.height));
            }
        }

        RippleButton {
            anchors.top: parent.top
            anchors.right: parent.right
            anchors.margins: 6
            width: 32
            height: 32
            buttonRadius: Appearance.rounding.full
            colBackground: Appearance.colors.colLayer0
            Accessible.name: Translation.tr("Close pin")
            onClicked: root.pinClosed()

            contentItem: MaterialSymbol {
                text: "close"
                iconSize: 18
                color: Appearance.colors.colOnLayer0
                horizontalAlignment: Text.AlignHCenter
                verticalAlignment: Text.AlignVCenter
            }
        }
    }
}
