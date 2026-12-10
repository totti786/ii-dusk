pragma ComponentBehavior: Bound
import QtQuick
import qs
import qs.services
import qs.modules.common
import qs.modules.common.widgets

Item {
    required property var host
    id: playing
    readonly property real discSize: host.diameter - 8
    readonly property real preferredWidth: (host.diameter - playing.discSize) / 2 + playRow.implicitWidth + host.endPadding
    readonly property real balanceWidth: host.diameter
    readonly property var heroItems: [playDisc]

    Row {
        id: playRow
        x: (host.diameter - playing.discSize) / 2
        anchors.verticalCenter: parent.verticalCenter
        spacing: 6

        Rectangle {
            id: playDisc
            anchors.verticalCenter: parent.verticalCenter
            width: playing.discSize
            height: width
            radius: width / 2
            color: Appearance.colors.colPrimaryContainer

            MaterialSymbol {
                anchors.centerIn: parent
                text: "sports_esports"
                fill: 1
                iconSize: Math.round(playing.discSize * 0.56)
                color: Appearance.colors.colOnPrimaryContainer
            }
        }

        StyledText {
            anchors.verticalCenter: parent.verticalCenter
            text: GameCenterSession.elapsedText(GameCenterSession.elapsedSec)
            font.family: Appearance.font.family.title
            font.pixelSize: Appearance.font.pixelSize.small
            font.weight: Font.DemiBold
            font.features: ({ "tnum": 1 })
            color: host.colText
        }
    }
}

