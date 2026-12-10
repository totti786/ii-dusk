pragma ComponentBehavior: Bound
import QtQuick
import qs
import qs.services
import qs.modules.common
import qs.modules.common.widgets

Item {
    required property var host
    id: focus

    readonly property bool running: PanadoroService.timerRunning
    readonly property bool onBreak: PanadoroService.timerPhase !== "focus"
    readonly property int secondsLeft: PanadoroService.timerSecondsLeft
    readonly property real markerSize: host.diameter - 10
    readonly property real preferredWidth: focus.running
        ? (host.diameter - focus.markerSize) / 2 + focusRow.implicitWidth + host.endPadding
        : host.diameter
    readonly property var heroItems: [focusMarker, focusText]

    Row {
        id: focusRow
        x: (host.diameter - focus.markerSize) / 2
        anchors.verticalCenter: parent.verticalCenter
        spacing: 6

        MaterialShapeWrappedMaterialSymbol {
            id: focusMarker
            anchors.verticalCenter: parent.verticalCenter
            shape: focus.onBreak ? "SoftBurst" : String(PanadoroService.activeTag?.shape ?? "Cookie7Sided")
            implicitSize: focus.markerSize
            iconSize: Appearance.font.pixelSize.normal
            padding: 3
            text: !focus.running ? "pause" : (focus.onBreak ? "coffee" : "psychiatry")
            color: focus.onBreak ? Appearance.colors.colTertiaryContainer : Appearance.colors.colPrimary
            colSymbol: focus.onBreak ? Appearance.colors.colOnTertiaryContainer : Appearance.colors.colOnPrimary
        }

        StyledText {
            id: focusText
            anchors.verticalCenter: parent.verticalCenter
            opacity: focus.running ? 1 : 0
            Behavior on opacity {
                animation: Appearance.animation.elementMoveFast.numberAnimation.createObject(focusText)
            }
            text: String(Math.floor(focus.secondsLeft / 60)).padStart(2, "0") + ":" + String(focus.secondsLeft % 60).padStart(2, "0")
            font.family: Appearance.font.family.title
            font.pixelSize: Appearance.font.pixelSize.small
            font.weight: Font.DemiBold
            font.features: ({ "tnum": 1 })
            color: host.colText
        }
    }
}

