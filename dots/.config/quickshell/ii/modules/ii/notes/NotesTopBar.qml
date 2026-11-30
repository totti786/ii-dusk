pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Layouts

import qs.services
import qs.modules.common
import qs.modules.common.widgets
import qs.modules.ii.notes

/**
 * The bar across the top: where you are, and the way out.
 *
 * It also holds the one action that is about the whole store rather than about any note —
 * the statistics — because the rail's bottom is full at two, and a third full-width button
 * there would read as a third place to go rather than as a thing to look at.
 */
Item {
    id: root

    property string title: ""
    property string subtitle: ""
    property bool showBack: false
    /// Drawn as held down while the statistics page is the one open.
    property bool statsActive: false

    signal backRequested()
    signal statsRequested()
    signal closeRequested()

    implicitHeight: 64

    Rectangle {
        anchors.fill: parent
        radius: Math.round(26 * Appearance.rounding.scale)
        color: Appearance.colors.colLayer1
    }

    RowLayout {
        anchors.fill: parent
        anchors.leftMargin: root.showBack ? 10 : 22
        anchors.rightMargin: 10
        spacing: 8

        NotesIconButton {
            symbol: "arrow_back"
            tooltipText: Translation.tr("Back to the list")
            visible: root.showBack
            colBackground: "transparent"
            colBackgroundHover: Appearance.colors.colLayer1Hover
            colBackgroundActive: Appearance.colors.colLayer1Active
            colIcon: Appearance.colors.colOnSurface
            onTriggered: root.backRequested()
        }

        ColumnLayout {
            // Its natural width, not a share of the bar. Given `fillWidth` it claimed
            // room it had no text for, and the search box ended up marooned in the middle
            // of a gap.
            Layout.maximumWidth: 280
            Layout.leftMargin: root.showBack ? 4 : 0
            spacing: 0

            StyledText {
                Layout.fillWidth: true
                text: root.title.length > 0 ? root.title : Translation.tr("Untitled note")
                // Expressive typography leans on contrast between the title and everything
                // around it, so this is deliberately large for a bar.
                font.family: Appearance.font.family.title
                font.pixelSize: 20
                font.variableAxes: ({ "wght": 740, "wdth": 112, "ROND": 100 })
                color: Appearance.colors.colOnLayer0
                elide: Text.ElideRight
            }

            StyledText {
                Layout.fillWidth: true
                text: root.subtitle
                font.pixelSize: 12
                font.variableAxes: ({ "wght": 600, "wdth": 68, "ROND": 60 })
                color: Appearance.colors.colSubtext
                elide: Text.ElideRight
            }
        }

        Item {
            Layout.fillWidth: true
            Layout.fillHeight: true
        }

        NotesIconButton {
            symbol: "analytics"
            tooltipText: Translation.tr("Statistics")
            toggled: root.statsActive
            colBackground: "transparent"
            colBackgroundHover: Appearance.colors.colLayer1Hover
            colBackgroundActive: Appearance.colors.colLayer1Active
            colBackgroundToggled: Appearance.colors.colSecondaryContainer
            colBackgroundToggledHover: Appearance.colors.colSecondaryContainerHover
            colBackgroundToggledActive: Appearance.colors.colSecondaryContainerActive
            colIcon: root.statsActive
                ? Appearance.m3colors.m3onSecondaryContainer
                : Appearance.colors.colOnSurface
            onTriggered: root.statsRequested()
        }

        NotesIconButton {
            symbol: "close"
            tooltipText: Translation.tr("Close notes")
            colBackground: "transparent"
            colBackgroundHover: Appearance.colors.colLayer1Hover
            colBackgroundActive: Appearance.colors.colLayer1Active
            colIcon: Appearance.colors.colOnSurface
            onTriggered: root.closeRequested()
        }
    }

}
