import QtQuick
import QtQuick.Layouts
import qs.services
import qs.modules.common
import qs.modules.common.widgets
import qs.modules.ii.clock.components

/** Attaches an image file (.img, .iso) as a drive, to look inside it or change it. */
ClockSheet {
    id: root

    property bool readOnly: true

    title: Translation.tr("Attach a disk image")
    subtitle: Translation.tr("It shows up in the list like a drive")

    function submit(): void {
        let path = field.text.trim();
        if (path.startsWith("~/"))
            path = Directories.home + path.slice(1);
        if (path.length === 0)
            return;
        DisksService.operate(Translation.tr("Attaching the image"), ["loop-attach", path, root.readOnly ? "ro" : "rw"], "",
            (ok, data) => { if (ok && data.path) DisksService.selectDrive(data.path.split("/").pop()); });
        root.close();
    }

    Component.onCompleted: Qt.callLater(field.focusInput)

    ClockFormField {
        id: field
        symbol: "draft"
        caption: Translation.tr("Path to the file")
        placeholder: "~/Downloads/disk.img"
        onAccepted: root.submit()
    }

    ClockFormToggle {
        symbol: "edit_off"
        label: Translation.tr("Read only")
        description: Translation.tr("Keeps the file from being changed.")
        checked: root.readOnly
        onToggled: value => root.readOnly = value
    }

    actions: [
        ClockSheetAction {
            label: Translation.tr("Cancel")
            symbol: "close"
            onClicked: root.close()
        },
        ClockSheetAction {
            primary: true
            label: Translation.tr("Attach")
            symbol: "attach_file"
            onClicked: root.submit()
        }
    ]
}
