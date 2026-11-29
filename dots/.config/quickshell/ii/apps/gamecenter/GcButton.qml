import QtQuick
import QtQuick.Layouts
import qs.modules.common
import qs.modules.common.widgets
import qs.modules.common.functions

/**
 * Pill button in four weights: filled (primary), tonal (secondary container), surface
 * (a layer fill) and text. Hover and press are a shade change of the fill, never a ring.
 */
RippleButton {
    id: root

    property string iconName: ""
    property string label: ""
    /// filled | tonal | surface | text | danger
    property string kind: "tonal"
    property bool big: false
    property bool busy: false
    property real iconSize: root.big ? 24 : 20

    readonly property color _fg: {
        switch (root.kind) {
        case "filled": return Appearance.colors.colOnPrimary;
        case "tonal": return Appearance.colors.colOnSecondaryContainer;
        case "danger": return Appearance.colors.colOnErrorContainer;
        case "text": return Appearance.colors.colPrimary;
        default: return Appearance.colors.colOnLayer2;
        }
    }

    implicitHeight: root.big ? 56 : 40
    implicitWidth: row.implicitWidth + (root.label.length > 0 ? (root.big ? 56 : 36) : 0) + (root.label.length === 0 ? root.implicitHeight - row.implicitWidth : 0)
    buttonRadius: Appearance.rounding.full
    opacity: root.enabled ? 1 : 0.45

    colBackground: {
        switch (root.kind) {
        case "filled": return Appearance.colors.colPrimary;
        case "tonal": return Appearance.colors.colSecondaryContainer;
        case "danger": return Appearance.colors.colErrorContainer;
        case "text": return "transparent";
        default: return Appearance.colors.colLayer2;
        }
    }
    colBackgroundHover: {
        switch (root.kind) {
        case "filled": return Appearance.colors.colPrimaryHover;
        case "tonal": return Appearance.colors.colSecondaryContainerHover;
        case "danger": return Appearance.colors.colErrorContainerHover;
        case "text": return ColorUtils.transparentize(Appearance.colors.colPrimary, 0.9);
        default: return Appearance.colors.colLayer2Hover;
        }
    }
    colBackgroundActive: {
        switch (root.kind) {
        case "filled": return Appearance.colors.colPrimaryActive;
        case "tonal": return Appearance.colors.colSecondaryContainerActive;
        case "danger": return Appearance.colors.colErrorContainerActive;
        case "text": return ColorUtils.transparentize(Appearance.colors.colPrimary, 0.8);
        default: return Appearance.colors.colLayer2Active;
        }
    }
    colRipple: colBackgroundActive

    contentItem: Item {
        RowLayout {
            id: row
            anchors.centerIn: parent
            spacing: root.big ? 10 : 8

            MaterialLoadingIndicator {
                visible: root.busy
                implicitSize: root.iconSize
                shapeColor: root._fg
            }
            MaterialSymbol {
                visible: root.iconName.length > 0 && !root.busy
                text: root.iconName
                iconSize: root.iconSize
                fill: root.kind === "filled" ? 1 : 0
                color: root._fg
            }
            StyledText {
                visible: root.label.length > 0
                text: root.label
                color: root._fg
                font.pixelSize: root.big ? 18 : Appearance.font.pixelSize.normal
                font.variableAxes: root.big ? ({ "wght": 680, "wdth": 105, "ROND": 100 }) : ({ "wght": 560, "ROND": 100 })
            }
        }
    }
}
