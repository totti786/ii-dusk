pragma ComponentBehavior: Bound
import QtQuick
import qs
import qs.services
import qs.modules.common
import qs.modules.common.widgets
import qs.services.ai
import qs.modules.ii.aiCompanion

Item {
    required property var host
    readonly property real preferredWidth: host.diameter
    readonly property var heroItems: [orb]
    CompanionOrb {
        id: orb
        anchors.centerIn: parent
        width: host.diameter * .92
        height: width
        opacity: AiCompanionUi.dragging ? (AiCompanionUi.nearDock ? 1 : .35) : 1
        scale: AiCompanionUi.dragging && !AiCompanionUi.nearDock ? .9 : 1
        Behavior on opacity { NumberAnimation { duration: 120 } }
        Behavior on scale { enabled: !AiCompanionUi.reducedMotion; NumberAnimation { duration: 150; easing.type: Easing.OutCubic } }
    }
}

