pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Layouts
import qs.services
import qs.modules.common
import qs.modules.common.widgets

/** Which graphics card a game runs on. With one card there is nothing to pick, so it only says which. */
ColumnLayout {
    id: root

    /// From the helper, strongest first: [{id, name, discrete}]
    property var gpus: []
    /// "auto" | "integrated" | a card's id, plus "default" when `perGame`
    property string value: "auto"
    property bool perGame: false
    /// Shown under the choices when there are some
    property string note: ""
    signal picked(string value)

    readonly property var dedicated: root.gpus.filter(g => g.discrete)
    readonly property var integrated: root.gpus.find(g => !g.discrete) ?? null

    visible: root.gpus.length > 0
    spacing: 8

    StyledText {
        Layout.topMargin: 6
        text: Translation.tr("Graphics card")
        color: Appearance.colors.colOnLayer2
        font.pixelSize: Appearance.font.pixelSize.small
        font.variableAxes: ({ "wght": 600 })
    }
    GcChoice {
        Layout.fillWidth: true
        visible: root.gpus.length > 1
        small: true
        value: root.value
        options: (root.perGame ? [{ value: "default", label: Translation.tr("Default") }] : []).concat(
            [{
                    value: "auto",
                    label: root.dedicated.length ? Translation.tr("Dedicated (%1)").arg(root.dedicated[0].name) : Translation.tr("Automatic")
                }],
            // A second dedicated card is picked by name
            root.dedicated.slice(1).map(g => ({ value: g.id, label: g.name })),
            root.integrated ? [{
                    value: "integrated",
                    label: Translation.tr("Integrated (%1)").arg(root.integrated.name),
                    hint: Translation.tr("Slower, and easier on the battery")
                }] : [])
        onPicked: v => root.picked(v)
    }
    StyledText {
        Layout.fillWidth: true
        visible: text.length > 0
        text: root.gpus.length === 1 ? Translation.tr("This computer has one graphics card, %1, so games use it.").arg(root.gpus[0].name) : root.note
        wrapMode: Text.Wrap
        color: Appearance.colors.colSubtext
        font.pixelSize: Appearance.font.pixelSize.smaller
    }
}
