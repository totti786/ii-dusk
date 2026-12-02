import QtQuick
import QtQuick.Layouts
import Quickshell
import Quickshell.Io
import Quickshell.Wayland
import qs.modules.common
import qs.modules.common.utils
import qs.modules.common.widgets
import qs.services

PanelWindow {
    id: root
    required property string geometry
    signal finished(string path)
    signal cancelled

    readonly property string workDir: ScreenshotAction.tempPng("scroll") + "-frames"
    property int frameCount: 0
    property bool capturing: false
    property string message: ""

    visible: !root.capturing
    color: "transparent"
    anchors { right: true; bottom: true }
    margins { right: 16; bottom: 16 }
    implicitWidth: 340
    implicitHeight: card.implicitHeight
    exclusionMode: ExclusionMode.Ignore
    WlrLayershell.layer: WlrLayer.Overlay
    WlrLayershell.namespace: "quickshell:scrollingScreenshot"

    Component.onCompleted: root.takeFrame()
    Component.onDestruction: Quickshell.execDetached(["bash", "-c",
        'rm -f -- "$1"/frame.png "$1"/previous.png "$1"/preview.png "$1"/pending.png "$1"/count; rmdir -- "$1"', "scrolling-screenshot", root.workDir])

    function takeFrame() {
        if (root.capturing)
            return;
        root.message = "";
        root.capturing = true;
        unmapDelay.restart();
    }

    Timer {
        id: unmapDelay
        interval: 160
        onTriggered: frameProc.running = true
    }

    Process {
        id: frameProc
        command: ["bash", "-c",
            'umask 077; mkdir -p -- "$1" && grim -g "$2" "$1/frame.png" && python3 "$3" "$1" "$1/frame.png"',
            "scrolling-screenshot", root.workDir, root.geometry, Directories.scriptPath + "/screenshots/stitch.py"]
        stderr: StdioCollector { id: frameError }
        onExited: code => {
            root.capturing = false;
            if (code === 0)
                ++root.frameCount;
            else
                root.message = frameError.text.trim() || Translation.tr("Could not add this frame");
        }
    }

    Process {
        id: finishProc
        property string destination: ""
        command: ["mv", "--", root.workDir + "/preview.png", destination]
        onExited: code => {
            if (code === 0)
                root.finished(destination);
            else
                root.message = Translation.tr("Could not finish the scrolling screenshot");
        }
    }

    Rectangle {
        id: card
        anchors.fill: parent
        radius: Appearance.rounding.verylarge
        color: Appearance.colors.colSurfaceContainerHigh
        implicitHeight: controls.implicitHeight + 28

        ColumnLayout {
            id: controls
            anchors.fill: parent
            anchors.margins: 14
            spacing: 10

            StyledText {
                text: Translation.tr("Scrolling screenshot")
                font.weight: Font.DemiBold
                color: Appearance.colors.colOnSurface
            }
            StyledText {
                Layout.fillWidth: true
                text: root.message || Translation.tr("Scroll down a little, then add a frame.")
                wrapMode: Text.WordWrap
                color: Appearance.colors.colOnSurfaceVariant
            }
            Image {
                Layout.fillWidth: true
                Layout.preferredHeight: root.frameCount ? 152 : 0
                visible: root.frameCount > 0
                source: root.frameCount ? "file://" + root.workDir + "/preview.png?" + root.frameCount : ""
                sourceSize.height: 304
                cache: false
                asynchronous: true
                fillMode: Image.PreserveAspectFit
            }
            RowLayout {
                Layout.fillWidth: true
                RippleButtonWithIcon {
                    centerContent: true
                    materialIcon: "add"
                    mainText: Translation.tr("Add frame")
                    colBackground: Appearance.colors.colSecondaryContainer
                    colBackgroundHover: Appearance.colors.colSecondaryContainerHover
                    buttonRadius: Appearance.rounding.full
                    enabled: !finishProc.running
                    onClicked: root.takeFrame()
                }
                Item { Layout.fillWidth: true }
                RippleButtonWithIcon {
                    centerContent: true
                    materialIcon: "check"
                    mainText: Translation.tr("Finish")
                    colText: Appearance.colors.colOnPrimary
                    colBackground: Appearance.colors.colPrimary
                    colBackgroundHover: Appearance.colors.colPrimaryHover
                    buttonRadius: Appearance.rounding.full
                    enabled: root.frameCount > 0 && !finishProc.running
                    onClicked: {
                        finishProc.destination = ScreenshotAction.tempPng("scroll");
                        finishProc.running = true;
                    }
                }
                RippleButtonWithIcon {
                    centerContent: true
                    materialIcon: "close"
                    mainText: ""
                    Accessible.name: Translation.tr("Cancel")
                    onClicked: root.cancelled()
                }
            }
        }
    }
}
