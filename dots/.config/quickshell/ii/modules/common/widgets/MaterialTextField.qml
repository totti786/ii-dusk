import qs.modules.common
import qs.modules.common.functions
import QtQuick
import QtQuick.Controls.Material
import QtQuick.Controls.Basic

/**
 * Material 3 styled TextField (filled style)
 * https://m3.material.io/components/text-fields/overview
 * Note: We don't use NativeRendering because it makes the small placeholder text look weird
 */
TextField {
    id: root
    horizontalAlignment: LayoutMirroring.enabled ? TextInput.AlignLeft : undefined

    // Set to show the M3 error state (red outline + red caret/selection accent)
    property bool error: false

    Material.theme: Material.System
    Material.accent: root.error ? Appearance.m3colors.m3error : Appearance.m3colors.m3primary
    Material.primary: Appearance.m3colors.m3primary
    Material.background: Appearance.m3colors.m3surface
    Material.foreground: Appearance.m3colors.m3onSurface
    Material.containerStyle: Material.Filled
    renderType: Text.QtRendering
    leftPadding: 16
    rightPadding: 16
    verticalAlignment: TextInput.AlignVCenter

    color: Appearance.m3colors.m3onSurface
    selectedTextColor: Appearance.m3colors.m3onSecondaryContainer
    selectionColor: Appearance.colors.colSecondaryContainer
    placeholderTextColor: Appearance.m3colors.m3outline
    clip: true

    font {
        family: Appearance.font.family.main
        pixelSize: Appearance.font.pixelSize.small
        hintingPreference: Font.PreferFullHinting
        variableAxes: Appearance.font.variableAxes.main
    }
    wrapMode: TextEdit.Wrap

    // A tonal surface with no border: hover, focus and errors are told apart by
    // the fill alone.
    background: Rectangle {
        implicitHeight: 56
        radius: Appearance.rounding.normal
        color: root.error ? ColorUtils.mix(Appearance.colors.colLayer2, Appearance.m3colors.m3error, 0.92)
            : root.activeFocus ? Appearance.colors.colLayer2Active
            : root.hovered ? Appearance.colors.colLayer2Hover : Appearance.colors.colLayer2

        Behavior on color {
            animation: Appearance.animation.elementMoveFast.colorAnimation.createObject(this)
        }
    }

    StyledTextContextMenuLoader {
        id: contextMenu
        targetField: root
    }

    MouseArea {
        anchors.fill: parent
        acceptedButtons: Qt.RightButton
        hoverEnabled: true
        cursorShape: Qt.IBeamCursor
        onPressed: mouse => {
            if (mouse.button === Qt.RightButton) {
                root.forceActiveFocus();
                contextMenu.popup(mouse.x, mouse.y);
            }
        }
    }
}
