pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Layouts
import qs.services
import qs.modules.common
import qs.modules.common.widgets
import qs.modules.ii.clock.components
import qs.modules.ii.easyEffects.components

/** Find a headphone in the AutoEq database and add its correction as an output preset. */
EasyEffectsSheet {
    id: root

    property var results: []
    property string status: Translation.tr("Type the model of your headphones, then press Enter.")
    property bool busy: false

    signal added(string name)

    title: Translation.tr("Headphone correction")
    subtitle: Translation.tr("Measurements from the AutoEq project")
    badge: "headphones"

    Component.onCompleted: Qt.callLater(field.focusInput)

    function search(): void {
        const words = field.text.trim();
        if (words.length < 2 || root.busy)
            return;
        root.busy = true;
        root.status = Translation.tr("Searching…");
        EasyEffects.searchAutoEq(words, (entries, error) => {
            root.busy = false;
            root.results = entries;
            root.status = error.length > 0 ? error
                : entries.length === 0 ? Translation.tr("No headphone by that name") : "";
        });
    }

    function add(entry: var): void {
        if (root.busy)
            return;
        root.busy = true;
        root.status = Translation.tr("Downloading…");
        EasyEffects.addAutoEq(entry.path, `AutoEq · ${entry.name}`, (ok, text) => {
            root.busy = false;
            if (!ok) {
                root.status = text;
                return;
            }
            root.added(text);
            root.close();
        });
    }

    ClockFormField {
        id: field
        symbol: "search"
        caption: Translation.tr("Headphones")
        placeholder: "WH-1000XM4"
        onAccepted: root.search()
    }

    StyledText {
        Layout.fillWidth: true
        visible: root.status.length > 0
        text: root.status
        wrapMode: Text.Wrap
        font.pixelSize: EasyEffectsStyle.textSmall
        color: EasyEffectsStyle.colSubtext
    }

    Repeater {
        model: root.results

        RippleButton {
            id: row
            required property var modelData
            Layout.fillWidth: true
            implicitHeight: rowColumn.implicitHeight + EasyEffectsStyle.gap
            buttonRadius: EasyEffectsStyle.radiusRow
            colBackground: EasyEffectsStyle.colField
            colBackgroundHover: EasyEffectsStyle.colFieldHover
            colRipple: EasyEffectsStyle.colFieldHover
            onClicked: root.add(row.modelData)

            contentItem: Item {
                ColumnLayout {
                    id: rowColumn
                    anchors {
                        left: parent.left
                        right: parent.right
                        verticalCenter: parent.verticalCenter
                        leftMargin: EasyEffectsStyle.gapSmall
                        rightMargin: EasyEffectsStyle.gapSmall
                    }
                    spacing: 0

                    StyledText {
                        Layout.fillWidth: true
                        text: row.modelData.name
                        elide: Text.ElideRight
                        font.pixelSize: EasyEffectsStyle.textNormal
                        color: EasyEffectsStyle.colOnSurface
                    }

                    StyledText {
                        Layout.fillWidth: true
                        text: Translation.tr("Measured by %1").arg(row.modelData.by)
                        elide: Text.ElideRight
                        font.pixelSize: EasyEffectsStyle.textSmall
                        color: EasyEffectsStyle.colSubtext
                    }
                }
            }
        }
    }
}
