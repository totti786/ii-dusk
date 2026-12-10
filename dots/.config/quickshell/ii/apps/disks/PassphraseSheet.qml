import QtQuick
import QtQuick.Layouts
import qs.services
import qs.modules.common
import qs.modules.common.widgets
import qs.modules.ii.clock.components

/** Unlocks an encrypted volume. The passphrase goes to the helper on stdin. */
ClockSheet {
    id: root

    property var volume: null

    title: Translation.tr("Unlock")
    subtitle: DiskFormat.volumeTitle(root.volume)

    function submit(): void {
        if (field.text.length === 0)
            return;
        DisksService.operate(Translation.tr("Unlocking"), ["unlock", root.volume.path], field.text);
        field.text = "";
        root.close();
    }

    Component.onCompleted: {
        field.input.echoMode = TextInput.Password;
        Qt.callLater(field.focusInput);
    }

    ClockFormField {
        id: field
        symbol: "key"
        caption: Translation.tr("Passphrase")
        onAccepted: root.submit()
    }

    actions: [
        ClockSheetAction {
            label: Translation.tr("Cancel")
            symbol: "close"
            onClicked: root.close()
        },
        ClockSheetAction {
            primary: true
            label: Translation.tr("Unlock")
            symbol: "lock_open"
            onClicked: root.submit()
        }
    ]
}
