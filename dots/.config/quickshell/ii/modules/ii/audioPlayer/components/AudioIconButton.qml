pragma ComponentBehavior: Bound

import QtQuick

import qs.modules.common
import qs.modules.common.widgets

/** An icon-only button, named by its tooltip */
RippleButton {
    id: root

    property string symbol: ""
    property string tip: ""
    property real size: 40
    property real iconSize: 22
    property bool filled: false
    /// "plain", "tonal" or "primary"
    property string tone: "plain"
    property bool active: false

    readonly property bool primary: root.tone === "primary"
    readonly property bool tonal: root.tone === "tonal" || root.active
    property color foreground: root.primary ? Appearance.colors.colOnPrimary
        : (root.tonal ? Appearance.colors.colOnSecondaryContainer : Appearance.colors.colOnSurface)

    implicitWidth: root.size
    implicitHeight: root.size
    buttonRadius: root.size / 2
    padding: 0
    colBackground: root.primary ? Appearance.colors.colPrimary
        : (root.tonal ? Appearance.colors.colSecondaryContainer : Qt.alpha(Appearance.colors.colOnSurface, 0))
    colBackgroundHover: root.primary ? Appearance.colors.colPrimaryHover
        : (root.tonal ? Appearance.colors.colSecondaryContainerHover : Qt.alpha(Appearance.colors.colOnSurface, 0.08))
    colBackgroundActive: root.primary ? Appearance.colors.colPrimaryActive
        : (root.tonal ? Appearance.colors.colSecondaryContainerActive : Qt.alpha(Appearance.colors.colOnSurface, 0.14))
    colRipple: root.colBackgroundActive

    contentItem: Item {
        MaterialSymbol {
            anchors.centerIn: parent
            text: root.symbol
            iconSize: root.iconSize
            fill: root.filled || root.primary ? 1 : 0
            color: root.foreground
        }
    }

    StyledToolTip {
        text: root.tip
        extraVisibleCondition: root.tip.length > 0
        requireOverlay: false
    }
}
