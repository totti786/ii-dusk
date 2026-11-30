pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Layouts
import qs.services
import qs.modules.common
import qs.modules.common.widgets

/**
 * The sidebar, laid out like the File Manager's: it sits on the window itself, the app's
 * name and the collapse button on top, the destinations as one shaped group, and Settings
 * at the bottom, the only thing here that is not a place.
 *
 * Collapsed it is an icon column; expanded it adds labels and live badges.
 */
Item {
    id: root

    property var tabs: []
    property string currentTab: ""
    property bool expanded: true
    property bool settingsOpen: false
    /// An app with nothing to configure leaves the button out.
    property bool showSettings: true
    property var badges: ({})
    /// Shown on the collapsed Settings button.
    property string settingsTooltip: Translation.tr("Clock settings")

    property string brandTitle: ""
    property string brandSymbol: "apps"
    /// False while the window is too narrow for the labels.
    property bool canToggle: true

    signal selected(string tabId)
    signal settingsRequested()
    signal toggleRequested()

    readonly property int currentIndex: root.settingsOpen ? -1 : root.tabs.findIndex(tab => tab.id === root.currentTab)
    property int pressedIndex: -1

    function isHot(index: int): bool {
        return index >= 0 && (index === root.currentIndex || index === root.pressedIndex);
    }

    clip: true

    ColumnLayout {
        anchors.fill: parent
        spacing: 0

        // ── Brand ───────────────────────────────────────────────────────
        Item {
            Layout.fillWidth: true
            implicitHeight: ClockStyle.topBarHeight

            HoverHandler { id: brandHover }

            RowLayout {
                anchors.fill: parent
                anchors.leftMargin: root.expanded ? 4 : 0
                anchors.rightMargin: root.expanded ? 4 : 0
                spacing: 10

                MaterialShapeWrappedMaterialSymbol {
                    visible: root.expanded
                    shape: brandHover.hovered ? MaterialShape.Shape.Sunny : MaterialShape.Shape.Cookie9Sided
                    text: root.brandSymbol
                    iconSize: 22
                    fill: 1
                    padding: 11
                    color: Appearance.colors.colPrimary
                    colSymbol: Appearance.colors.colOnPrimary
                }

                StyledText {
                    visible: root.expanded
                    Layout.fillWidth: true
                    // A long name shrinks before it is cut short
                    text: root.brandTitle
                    fontSizeMode: Text.HorizontalFit
                    minimumPixelSize: 15
                    elide: Text.ElideRight
                    font.family: Appearance.font.family.title
                    font.pixelSize: 22
                    font.variableAxes: ({ "wght": 740, "wdth": 100, "ROND": 100 })
                    color: Appearance.colors.colOnSurface
                }

                ClockIconButton {
                    Layout.alignment: Qt.AlignVCenter | Qt.AlignHCenter
                    Layout.fillWidth: !root.expanded
                    size: 38
                    iconSize: 20
                    enabled: root.canToggle
                    opacity: root.canToggle ? 1 : 0.4
                    symbol: root.expanded ? "left_panel_close" : "left_panel_open"
                    tooltip: root.expanded ? Translation.tr("Collapse sidebar") : Translation.tr("Expand sidebar")
                    onClicked: root.toggleRequested()
                }
            }
        }

        // ── Destinations ────────────────────────────────────────────────
        Flickable {
            id: flick
            Layout.fillWidth: true
            Layout.fillHeight: true
            Layout.topMargin: 4
            contentWidth: width
            contentHeight: column.implicitHeight
            boundsBehavior: Flickable.StopAtBounds
            clip: true

            WheelScroll {}

            ColumnLayout {
                id: column
                width: flick.width
                spacing: 3

                // The tabs are the model, not rows built around the badges: a badge that
                // ticks every second must not rebuild the buttons under the pointer.
                Repeater {
                    model: root.tabs

                    M3ERailItem {
                        id: row
                        required property var modelData
                        required property int index
                        Layout.fillWidth: root.expanded
                        Layout.preferredWidth: root.expanded ? -1 : 56
                        Layout.alignment: Qt.AlignHCenter
                        collapsed: !root.expanded
                        symbol: row.modelData.icon
                        label: row.modelData.label
                        badgeText: String(root.badges?.[row.modelData.id] ?? "")
                        current: row.index === root.currentIndex
                        isFirst: row.index === 0
                        isLast: row.index === root.tabs.length - 1
                        prevHot: root.isHot(row.index - 1)
                        nextHot: root.isHot(row.index + 1)
                        onDownChanged: {
                            if (down)
                                root.pressedIndex = row.index;
                            else if (root.pressedIndex === row.index)
                                root.pressedIndex = -1;
                        }
                        onTriggered: root.selected(row.modelData.id)
                    }
                }
            }
        }

        // ── Settings ────────────────────────────────────────────────────
        M3ERailItem {
            visible: root.showSettings
            Layout.topMargin: 8
            Layout.fillWidth: root.expanded
            Layout.preferredWidth: root.expanded ? -1 : 56
            Layout.alignment: Qt.AlignHCenter
            collapsed: !root.expanded
            symbol: "settings"
            label: root.expanded ? Translation.tr("Settings") : root.settingsTooltip
            current: root.settingsOpen
            isFirst: true
            isLast: true
            onTriggered: root.settingsRequested()
        }
    }
}
