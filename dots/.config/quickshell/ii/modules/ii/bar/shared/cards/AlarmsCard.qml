import QtQuick
import QtQuick.Layouts
import qs.modules.common
import qs.modules.common.widgets
import qs.modules.common.functions
import qs.modules.ii.clock.components
import qs.services

/**
 * The alarms in the clock popup. The list is one row per alarm — the time, what it is
 * and when it rings next, its switch — and adding or editing happens in place of it.
 *
 * A new alarm rings once, today (tomorrow if that time has passed): the weekday it will
 * ring on is marked in the day row, and the line under it says so. Tapping a day turns
 * it into a repeat on that day; taking every day off goes back to a one-off. The same
 * rules as the Clock app's New alarm sheet.
 */
Rectangle {
    id: root

    Layout.fillWidth: true
    Layout.preferredHeight: implicitHeight
    implicitHeight: columnLayout.implicitHeight + 32
    radius: Appearance.rounding.large
    color: Appearance.colors.colSurfaceContainerHighest
    clip: true

    // Internal animation control
    property bool startAnim: false

    onStartAnimChanged: {
        if (startAnim) {
            // Reset header elements
            alarmIcon.scale = 0.8;
            alarmIconRotation.angle = -10;
            alarmsTitle.opacity = 0.0;
            alarmsCount.opacity = 0.0;

            // Reset alarm rows
            for (var i = 0; i < listView.count; i++) {
                var item = listView.itemAtIndex(i);
                if (item) {
                    item.cardOpacity = 0.0;
                    item.cardTranslateX = 40;
                }
            }

            // Start animations
            Qt.callLater(function () {
                alarmIconAnim.start();
                alarmsTitleAnim.start();
                alarmsCountAnim.start();

                for (var j = 0; j < listView.count; j++) {
                    var cardItem = listView.itemAtIndex(j);
                    if (cardItem) {
                        cardItem.cardAnimDelay = 100 + (j * 80);
                        cardItem.startCardAnim();
                    }
                }
            });
        }
    }

    property string mode: "list" // "list", "add", "edit"
    property int editingIndex: -1
    property bool deleteMode: false
    readonly property date now: DateTime.clock.date

    // Edit form states
    property int editHour: 8
    property int editMinute: 0
    property string editLabel: ""
    property var editDays: [false, false, false, false, false, false, false]
    /// The day a one-off rings, "yyyy-MM-dd". Follows the time until it is chosen.
    property string editDate: ""
    readonly property bool editRepeats: root.editDays.includes(true)
    readonly property string editTime: root.editHour.toString().padStart(2, '0') + ":" + root.editMinute.toString().padStart(2, '0')
    readonly property var editAlarm: ({ time: root.editTime, days: root.editDays, date: root.editRepeats ? "" : root.editDate, enabled: true })

    readonly property var nextUp: AlarmService.nextAlarm(root.now)
    readonly property string subtitle: root.nextUp
        ? ClockFormat.relativeDay(root.nextUp.at, root.now) + " · " + ClockFormat.dateTime(root.nextUp.at)
        : Translation.tr("No alarms on")

    function dayKey(day) {
        return Qt.formatDate(day, "yyyy-MM-dd");
    }

    /** The day a one-off at the edited time rings next: today if still ahead, else tomorrow. */
    function nextDay() {
        const at = new Date(root.now.getFullYear(), root.now.getMonth(), root.now.getDate(), root.editHour, root.editMinute);
        if (at.getTime() <= root.now.getTime())
            at.setDate(at.getDate() + 1);
        return at;
    }

    function setTime(hour, minute) {
        root.editHour = hour;
        root.editMinute = minute;
        if (!root.editRepeats)
            root.editDate = root.dayKey(root.nextDay());
    }

    /** From a one-off the first tap starts a repeat on just that day; no days left is a one-off again. */
    function toggleDay(day) {
        const next = root.editRepeats ? [...root.editDays] : [false, false, false, false, false, false, false];
        next[day] = !next[day];
        root.editDays = next;
        root.editDate = next.includes(true) ? "" : root.dayKey(root.nextDay());
    }

    function openEdit(index, alarm) {
        root.editingIndex = index;
        const parts = alarm.time.split(":").map(Number);
        root.editHour = parts[0] || 0;
        root.editMinute = parts[1] || 0;
        root.editLabel = alarm.label || "";
        labelInput.text = root.editLabel;
        root.editDays = [...alarm.days];
        // An older one-off has no date; show the day it will ring.
        root.editDate = root.editRepeats ? "" : (String(alarm.date ?? "") || root.dayKey(root.nextDay()));
        root.deleteMode = false;
        root.mode = "edit";
    }

    function openAdd() {
        const soon = new Date(root.now.getTime() + 60000);
        root.editingIndex = -1;
        root.editHour = soon.getHours();
        root.editMinute = soon.getMinutes();
        root.editLabel = "";
        labelInput.text = "";
        root.editDays = [false, false, false, false, false, false, false];
        root.editDate = root.dayKey(root.nextDay());
        root.deleteMode = false;
        root.mode = "add";
    }

    function save() {
        const labelStr = labelInput.text.trim();
        const date = root.editRepeats ? "" : root.editDate;

        if (root.mode === "add") {
            AlarmService.addAlarm(root.editTime, labelStr, root.editDays, date);
        } else {
            AlarmService.updateAlarm(root.editingIndex, {
                time: root.editTime,
                label: labelStr.length > 0 ? labelStr : Translation.tr("Alarm"),
                days: root.editDays,
                date: date,
                skipDate: "",
                enabled: true
            });
        }
        root.mode = "list";
    }

    ColumnLayout {
        id: columnLayout
        anchors {
            left: parent.left
            right: parent.right
            top: parent.top
            margins: 16
        }
        spacing: 14

        // LIST MODE
        ColumnLayout {
            Layout.fillWidth: true
            spacing: 14
            visible: root.mode === "list"

            // Header Row
            RowLayout {
                Layout.fillWidth: true
                spacing: 12

                MaterialSymbol {
                    id: alarmIcon
                    text: "alarm"
                    iconSize: 24
                    fill: 1
                    color: AlarmService.ringingAlarmIndex !== -1 ? Appearance.colors.colError : Appearance.colors.colPrimary
                    scale: 1.0

                    transform: Rotation {
                        id: alarmIconRotation
                        origin.x: alarmIcon.width / 2
                        origin.y: alarmIcon.height / 2
                        angle: 0
                    }

                    SequentialAnimation {
                        id: alarmIconAnim
                        PauseAnimation { duration: Appearance.dur(80) }
                        ParallelAnimation {
                            NumberAnimation { target: alarmIcon; property: "scale"; from: 0.8; to: 1.0; duration: Appearance.dur(350); easing.type: Easing.OutBack }
                            NumberAnimation { target: alarmIconRotation; property: "angle"; from: -10; to: 0; duration: Appearance.dur(350); easing.type: Easing.OutCubic }
                        }
                    }
                }

                ColumnLayout {
                    Layout.fillWidth: true
                    spacing: 1

                    StyledText {
                        id: alarmsTitle
                        text: Translation.tr("Alarms")
                        font.weight: Font.Bold
                        font.pixelSize: Appearance.font.pixelSize.normal
                        color: Appearance.colors.colOnSurface
                        opacity: 1.0

                        SequentialAnimation {
                            id: alarmsTitleAnim
                            PauseAnimation { duration: Appearance.dur(120) }
                            NumberAnimation { target: alarmsTitle; property: "opacity"; from: 0.0; to: 1.0; duration: Appearance.dur(300) }
                        }
                    }

                    StyledText {
                        id: alarmsCount
                        Layout.fillWidth: true
                        text: root.nextUp ? Translation.tr("Next: %1").arg(root.subtitle) : root.subtitle
                        elide: Text.ElideRight
                        font.pixelSize: Appearance.font.pixelSize.small
                        color: Appearance.colors.colSubtext
                        opacity: 1.0

                        SequentialAnimation {
                            id: alarmsCountAnim
                            PauseAnimation { duration: Appearance.dur(160) }
                            NumberAnimation { target: alarmsCount; property: "opacity"; from: 0.0; to: 1.0; duration: Appearance.dur(300) }
                        }
                    }
                }

                // Delete mode: puts a delete button on every row; only red while it is on.
                RippleButton {
                    id: deleteButton
                    visible: listView.count > 0
                    Layout.preferredWidth: 32
                    Layout.preferredHeight: 32
                    buttonRadius: 16
                    colBackground: root.deleteMode ? Appearance.colors.colError : Appearance.colors.colSurfaceContainerLow
                    colBackgroundHover: root.deleteMode ? Appearance.colors.colErrorHover : Appearance.colors.colSurfaceContainerHigh
                    scale: 1.0
                    opacity: 1.0

                    SequentialAnimation {
                        id: deleteBtnAnim
                        PauseAnimation { duration: Appearance.dur(200) }
                        ParallelAnimation {
                            NumberAnimation { target: deleteButton; property: "scale"; from: 0.8; to: 1.0; duration: Appearance.dur(320); easing.type: Easing.OutBack }
                            NumberAnimation { target: deleteButton; property: "opacity"; from: 0.0; to: 1.0; duration: Appearance.dur(280) }
                        }
                    }

                    MaterialSymbol {
                        anchors.centerIn: parent
                        text: root.deleteMode ? "done" : "delete"
                        iconSize: 16
                        color: root.deleteMode ? Appearance.colors.colOnError : Appearance.colors.colOnSurface
                    }

                    StyledToolTip {
                        text: root.deleteMode ? Translation.tr("Done") : Translation.tr("Delete alarms")
                    }

                    onClicked: root.deleteMode = !root.deleteMode
                }

                RippleButton {
                    id: addButton
                    Layout.preferredWidth: 32
                    Layout.preferredHeight: 32
                    buttonRadius: 16
                    colBackground: Appearance.colors.colPrimary
                    colBackgroundHover: Appearance.colors.colPrimaryHover
                    scale: 1.0
                    opacity: 1.0

                    SequentialAnimation {
                        id: addBtnAnim
                        PauseAnimation { duration: Appearance.dur(240) }
                        ParallelAnimation {
                            NumberAnimation { target: addButton; property: "scale"; from: 0.8; to: 1.0; duration: Appearance.dur(320); easing.type: Easing.OutBack }
                            NumberAnimation { target: addButton; property: "opacity"; from: 0.0; to: 1.0; duration: Appearance.dur(280) }
                        }
                    }

                    MaterialSymbol {
                        anchors.centerIn: parent
                        text: "add"
                        iconSize: 18
                        color: Appearance.colors.colOnPrimary
                    }

                    StyledToolTip {
                        text: Translation.tr("New alarm")
                    }

                    onClicked: root.openAdd()
                }
            }

            // One row per alarm; three show, the rest scroll.
            ListView {
                WheelScroll {}
                id: listView
                Layout.fillWidth: true
                Layout.preferredHeight: Math.min(contentHeight, 3 * 68 + 2 * spacing)
                spacing: 8
                clip: true
                boundsBehavior: Flickable.StopAtBounds
                model: AlarmService.alarms

                add: Transition {
                    NumberAnimation { properties: "scale,opacity"; from: 0; to: 1.0; duration: Appearance.dur(250); easing.type: Easing.OutQuad }
                }
                remove: Transition {
                    NumberAnimation { properties: "scale,opacity"; to: 0; duration: Appearance.dur(200); easing.type: Easing.OutQuad }
                }
                displaced: Transition {
                    NumberAnimation { properties: "x,y"; duration: Appearance.dur(250); easing.type: Easing.OutQuad }
                }

                delegate: Rectangle {
                    id: alarmCard

                    required property var modelData
                    required property int index

                    readonly property bool ringing: AlarmService.ringingAlarmIndex === alarmCard.index
                    readonly property bool on: Boolean(alarmCard.modelData.enabled)
                    readonly property var parts: ClockFormat.alarmParts(alarmCard.modelData.time)
                    readonly property color colText: alarmCard.ringing ? Appearance.colors.colOnErrorContainer : Appearance.colors.colOnSurface
                    readonly property color colDim: alarmCard.ringing ? Appearance.colors.colOnErrorContainer : Appearance.colors.colSubtext

                    width: listView.width
                    height: 68
                    radius: Appearance.rounding.normal
                    color: alarmCard.ringing ? Appearance.colors.colErrorContainer : Appearance.colors.colSurfaceContainerLow
                    clip: true

                    opacity: alarmCard.cardOpacity
                    transform: Translate {
                        x: alarmCard.cardTranslateX
                    }

                    // Animation properties
                    property real cardOpacity: 1.0
                    property real cardTranslateX: 0
                    property int cardAnimDelay: 0

                    function startCardAnim() {
                        cardAnim.start();
                    }

                    SequentialAnimation {
                        id: cardAnim
                        PauseAnimation { duration: alarmCard.cardAnimDelay }
                        ParallelAnimation {
                            NumberAnimation { target: alarmCard; property: "cardOpacity"; from: 0.0; to: 1.0; duration: Appearance.dur(350) }
                            NumberAnimation { target: alarmCard; property: "cardTranslateX"; from: 40; to: 0; duration: Appearance.dur(450); easing.type: Easing.OutCubic }
                        }
                    }

                    Behavior on opacity {
                        enabled: !alarmCard.ringing
                        NumberAnimation { duration: Appearance.dur(200); easing.type: Easing.InOutQuad }
                    }

                    // The whole row opens the editor; the control on the right sits above
                    // this and keeps its own click.
                    MouseArea {
                        anchors.fill: parent
                        cursorShape: Qt.PointingHandCursor
                        onClicked: {
                            if (!root.deleteMode && !alarmCard.ringing)
                                root.openEdit(alarmCard.index, alarmCard.modelData);
                        }
                    }

                    RowLayout {
                        anchors {
                            fill: parent
                            leftMargin: 16
                            rightMargin: 14
                        }
                        spacing: 12

                        // The time; an alarm that is off dims.
                        RowLayout {
                            Layout.alignment: Qt.AlignVCenter
                            Layout.preferredWidth: 112
                            spacing: 4
                            opacity: alarmCard.on || alarmCard.ringing ? 1.0 : 0.5

                            StyledText {
                                text: alarmCard.parts.hours + ":" + alarmCard.parts.minutes
                                font.pixelSize: 28
                                font.family: Appearance.font.family.title
                                font.weight: Font.Bold
                                color: alarmCard.colText
                            }

                            StyledText {
                                Layout.alignment: Qt.AlignBottom
                                Layout.bottomMargin: 6
                                visible: alarmCard.parts.meridiem.length > 0
                                text: alarmCard.parts.meridiem
                                font.pixelSize: Appearance.font.pixelSize.small
                                font.weight: Font.Medium
                                color: alarmCard.colDim
                            }
                        }

                        // What it is, and when it rings.
                        ColumnLayout {
                            Layout.fillWidth: true
                            Layout.alignment: Qt.AlignVCenter
                            spacing: 2

                            StyledText {
                                Layout.fillWidth: true
                                text: String(alarmCard.modelData.label ?? "").length > 0 ? alarmCard.modelData.label : Translation.tr("Alarm")
                                elide: Text.ElideRight
                                font.pixelSize: Appearance.font.pixelSize.small
                                font.weight: Font.DemiBold
                                color: alarmCard.colText
                            }

                            StyledText {
                                Layout.fillWidth: true
                                text: {
                                    const when = ClockFormat.repeatSummary(alarmCard.modelData, root.now);
                                    const until = alarmCard.on ? AlarmService.untilText(alarmCard.modelData, root.now) : "";
                                    return until.length > 0 ? when + " · " + until : when;
                                }
                                elide: Text.ElideRight
                                font.pixelSize: Appearance.font.pixelSize.smaller
                                color: alarmCard.colDim
                            }
                        }

                        // Switch, delete or STOP.
                        Loader {
                            id: controlLoader
                            Layout.alignment: Qt.AlignVCenter
                            Layout.preferredWidth: item ? (item.width > 0 ? item.width : item.implicitWidth) : 0
                            Layout.preferredHeight: item ? (item.height > 0 ? item.height : item.implicitHeight) : 0
                            sourceComponent: {
                                if (alarmCard.ringing)
                                    return stopButtonComponent;
                                if (root.deleteMode)
                                    return deleteItemButtonComponent;
                                return switchComponent;
                            }
                        }
                    }

                    // Pulse animation for ringing card
                    SequentialAnimation {
                        running: alarmCard.ringing && !Appearance.motionOff
                        loops: Animation.Infinite

                        NumberAnimation {
                            target: alarmCard
                            property: "opacity"
                            from: 1.0
                            to: 0.5
                            duration: 500
                            easing.type: Easing.InOutQuad
                        }
                        NumberAnimation {
                            target: alarmCard
                            property: "opacity"
                            from: 0.5
                            to: 1.0
                            duration: 500
                            easing.type: Easing.InOutQuad
                        }
                        onStopped: {
                            alarmCard.opacity = 1.0;
                        }
                    }

                    Component {
                        id: stopButtonComponent
                        RippleButton {
                            width: 64
                            height: 32
                            buttonRadius: 16
                            colBackground: Appearance.colors.colError
                            colBackgroundHover: Appearance.colors.colErrorHover

                            contentItem: StyledText {
                                text: Translation.tr("STOP")
                                horizontalAlignment: Text.AlignHCenter
                                verticalAlignment: Text.AlignVCenter
                                font.weight: Font.Bold
                                font.pixelSize: Appearance.font.pixelSize.small
                                color: Appearance.colors.colOnError
                            }

                            onClicked: AlarmService.stopRinging()
                        }
                    }

                    Component {
                        id: deleteItemButtonComponent
                        RippleButton {
                            width: 32
                            height: 32
                            buttonRadius: 16
                            colBackground: Appearance.colors.colErrorContainer
                            colBackgroundHover: Appearance.colors.colErrorContainerHover

                            MaterialSymbol {
                                anchors.centerIn: parent
                                text: "delete"
                                iconSize: 16
                                color: Appearance.colors.colOnErrorContainer
                            }

                            onClicked: AlarmService.deleteAlarm(alarmCard.index)
                        }
                    }

                    Component {
                        id: switchComponent
                        StyledSwitch {
                            checked: alarmCard.modelData.enabled
                            sizeScale: 0.8
                            onCheckedChanged: {
                                if (alarmCard.modelData.enabled !== checked)
                                    AlarmService.toggleAlarm(alarmCard.index);
                            }
                        }
                    }
                }
            }

            // Nothing set yet.
            ColumnLayout {
                visible: listView.count === 0
                Layout.fillWidth: true
                Layout.topMargin: 4
                Layout.bottomMargin: 4
                spacing: 2

                StyledText {
                    Layout.alignment: Qt.AlignHCenter
                    text: Translation.tr("No alarms set")
                    font.pixelSize: Appearance.font.pixelSize.small
                    font.weight: Font.DemiBold
                    color: Appearance.colors.colOnSurface
                }
                StyledText {
                    Layout.alignment: Qt.AlignHCenter
                    text: Translation.tr("Press + to add one")
                    font.pixelSize: Appearance.font.pixelSize.smaller
                    color: Appearance.colors.colSubtext
                }
            }
        }

        // ADD / EDIT INLINE MODE
        ColumnLayout {
            id: editLayout
            Layout.fillWidth: true
            spacing: 12
            visible: root.mode !== "list"

            StyledText {
                text: root.mode === "add" ? Translation.tr("New alarm") : Translation.tr("Edit alarm")
                font.weight: Font.Bold
                font.pixelSize: Appearance.font.pixelSize.normal
                color: Appearance.colors.colOnSurface
            }

            AlarmTimeInput {
                Layout.alignment: Qt.AlignHCenter
                hour: root.editHour
                minute: root.editMinute
                nextItem: labelInput
                onEdited: (hour, minute) => root.setTime(hour, minute)
                onAccepted: root.save()
                onCancelled: root.mode = "list"
            }

            MaterialTextField {
                id: labelInput
                Layout.fillWidth: true
                placeholderText: Translation.tr("Alarm Label")
                text: root.editLabel
                wrapMode: TextEdit.NoWrap
                onAccepted: root.save()
            }

            // The days: a one-off marks the day it rings, a repeat selects its days.
            ClockDayChips {
                Layout.fillWidth: true
                chipSize: 34
                days: root.editDays
                marked: !root.editRepeats && root.editDate.length > 0 ? ClockFormat.parseDay(root.editDate).getDay() : -1
                colOff: Appearance.colors.colSurfaceContainerLow
                colOffText: Appearance.colors.colOnSurface
                onToggled: day => root.toggleDay(day)
            }

            // What the choice means, and how far off it is.
            StyledText {
                Layout.fillWidth: true
                horizontalAlignment: Text.AlignHCenter
                elide: Text.ElideRight
                font.pixelSize: Appearance.font.pixelSize.small
                color: Appearance.colors.colSubtext
                text: {
                    const when = ClockFormat.repeatSummary(root.editAlarm, root.now);
                    const until = AlarmService.untilText(root.editAlarm, root.now);
                    const kind = root.editRepeats ? when : Translation.tr("%1, once").arg(when);
                    return until.length > 0 ? kind + " · " + until : kind;
                }
            }

            // Save / Cancel / Delete controls
            RowLayout {
                Layout.fillWidth: true
                spacing: 8
                Layout.topMargin: 2

                // Delete button in edit form
                RippleButton {
                    visible: root.mode === "edit"
                    Layout.preferredWidth: 40
                    Layout.preferredHeight: 40
                    buttonRadius: 20
                    colBackground: Appearance.colors.colErrorContainer
                    colBackgroundHover: Appearance.colors.colErrorContainerHover

                    MaterialSymbol {
                        anchors.centerIn: parent
                        text: "delete"
                        iconSize: 18
                        color: Appearance.colors.colOnErrorContainer
                    }

                    StyledToolTip {
                        text: Translation.tr("Delete")
                    }

                    onClicked: {
                        AlarmService.deleteAlarm(root.editingIndex);
                        root.mode = "list";
                    }
                }

                RippleButton {
                    colBackground: Appearance.colors.colSurfaceContainerLow
                    colBackgroundHover: Appearance.colors.colSurfaceContainerHigh
                    Layout.preferredWidth: 104
                    Layout.preferredHeight: 40
                    buttonRadius: 20

                    contentItem: RowLayout {
                        spacing: 6
                        Item { Layout.fillWidth: true }
                        MaterialSymbol {
                            text: "close"
                            iconSize: 18
                            color: Appearance.colors.colOnSurface
                        }
                        StyledText {
                            text: Translation.tr("Cancel")
                            font.weight: Font.Medium
                            color: Appearance.colors.colOnSurface
                        }
                        Item { Layout.fillWidth: true }
                    }

                    onClicked: root.mode = "list"
                }

                RippleButton {
                    colBackground: Appearance.colors.colPrimary
                    colBackgroundHover: Appearance.colors.colPrimaryHover
                    Layout.fillWidth: true
                    Layout.preferredHeight: 40
                    buttonRadius: 20

                    contentItem: RowLayout {
                        spacing: 6
                        Item { Layout.fillWidth: true }
                        MaterialSymbol {
                            text: "check"
                            iconSize: 18
                            color: Appearance.colors.colOnPrimary
                        }
                        StyledText {
                            text: Translation.tr("Save")
                            font.weight: Font.Bold
                            color: Appearance.colors.colOnPrimary
                        }
                        Item { Layout.fillWidth: true }
                    }

                    onClicked: root.save()
                }
            }
        }
    }
}
