import QtQuick
import QtQuick.Layouts
import qs.services
import qs.modules.common
import qs.modules.common.widgets
import qs.modules.ii.clock.components

/**
 * The app bar: the page's name in the expressive title face with the
 * device and preset beneath it, the page's actions, and close. Actions are round tonal
 * buttons, so the bar reads as one row of the same kind of thing.
 */
Item {
    id: root

    property string title: ""
    property string subtitle: ""
    property bool showBack: false
    default property alias actions: actionRow.data
    /// Between the title and the actions: whatever should take the room that is left
    /// (the device strip), scrolling or clipping itself.
    property alias center: centerSlot.data
    /// Whether the middle slot is in use; otherwise the title takes the room.
    property bool centerActive: false

    signal backRequested()
    signal closeRequested()

    implicitHeight: ClockStyle.topBarHeight

    Rectangle {
        anchors.fill: parent
        radius: Math.round(26 * Appearance.rounding.scale)
        color: ClockStyle.colPane
    }

    RowLayout {
        anchors {
            fill: parent
            leftMargin: root.width < 560 ? 6 : root.showBack ? 10 : 22
            rightMargin: root.width < 560 ? 6 : 10
        }
        spacing: EasyEffectsStyle.gap

        ClockIconButton {
            visible: root.showBack
            size: EasyEffectsStyle.iconButton
            symbol: "arrow_back"
            tooltip: Translation.tr("Back")
            onClicked: root.backRequested()
        }

        ColumnLayout {
            // The title keeps what it needs (up to a limit); the middle gets the rest.
            Layout.fillWidth: !root.centerActive
            Layout.maximumWidth: Math.max(EasyEffectsStyle.sheetWidth * 0.4, root.width * 0.28)
            Layout.minimumWidth: 0
            spacing: 0

            AnimatedStyledText {
                Layout.fillWidth: true
                text: root.title
                elide: Text.ElideRight
                font.family: EasyEffectsStyle.fontTitle
                font.variableAxes: ({ "wght": 740, "wdth": 112, "ROND": 100 })
                font.pixelSize: 20
                color: EasyEffectsStyle.colOnBackground
                animateChange: !EasyEffectsStyle.reducedMotion
            }

            StyledText {
                Layout.fillWidth: true
                visible: root.subtitle.length > 0
                text: root.subtitle
                elide: Text.ElideRight
                font.pixelSize: 12
                font.variableAxes: ({ "wght": 600, "wdth": 68, "ROND": 60 })
                color: EasyEffectsStyle.colSubtext
            }
        }

        Item {
            id: centerSlot
            Layout.fillWidth: true
            Layout.fillHeight: true
            Layout.minimumWidth: 0
            visible: root.centerActive
            clip: true
        }

        // The title is capped, so without this the spare width spreads between the actions
        // and strands them mid-bar.
        Item {
            Layout.fillWidth: true
            visible: !root.centerActive
        }

        RowLayout {
            id: actionRow
            spacing: EasyEffectsStyle.gapSmall
        }

        EasyEffectsButton {
            iconOnly: true
            symbol: "close"
            label: Translation.tr("Close")
            onClicked: root.closeRequested()
        }
    }
}
