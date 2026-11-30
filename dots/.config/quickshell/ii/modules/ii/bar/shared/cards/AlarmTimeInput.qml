pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Layouts
import qs.modules.common
import qs.modules.common.widgets
import qs.modules.common.functions
import qs.services

/**
 * Inline time entry for the bar's alarm card: hour and minute with step buttons,
 * mouse wheel, arrow keys and typing, plus AM / PM when the clock format is 12-hour.
 *
 * `hour` is always 0–23. The owner holds the value: bind `hour` and `minute`, and
 * write them back from `edited`.
 */
RowLayout {
    id: root

    property int hour: 8
    property int minute: 0
    /** Where Tab goes after the minute field. */
    property Item nextItem: null

    readonly property bool use12Hour: DateUtils.is12HourTimeFormat(Config.options?.time?.format ?? "hh:mm")
    readonly property bool afternoon: root.hour >= 12

    signal edited(int hour, int minute)
    signal accepted
    signal cancelled

    function setShownHour(value: int): void {
        root.edited(root.use12Hour ? value % 12 + (root.afternoon ? 12 : 0) : value, root.minute);
    }

    function setAfternoon(pm: bool): void {
        root.edited(root.hour % 12 + (pm ? 12 : 0), root.minute);
    }

    function meridiemText(pm: bool): string {
        const upper = String(Config.options?.time?.format ?? "").includes("AP");
        return Translation.formatDate(new Date(2000, 0, 1, pm ? 13 : 1), upper ? "AP" : "ap");
    }

    // Hours stay left of minutes in right-to-left languages too
    LayoutMirroring.enabled: false
    LayoutMirroring.childrenInherit: true
    layoutDirection: Qt.LeftToRight
    // Nested layouts stretch by default, which pushes the columns apart
    Layout.fillWidth: false
    spacing: 8

    NumberColumn {
        id: hourColumn
        from: root.use12Hour ? 1 : 0
        to: root.use12Hour ? 12 : 23
        value: root.use12Hour ? (root.hour % 12 || 12) : root.hour
        accessibleName: Translation.tr("Hour")
        tabTarget: minuteColumn.field
        onPicked: value => root.setShownHour(value)
        onCompleted: minuteColumn.focusField()
    }

    StyledText {
        Layout.alignment: Qt.AlignVCenter
        text: ":"
        font.pixelSize: 32
        font.weight: Font.Bold
        color: Appearance.colors.colOnSurfaceVariant
    }

    NumberColumn {
        id: minuteColumn
        from: 0
        to: 59
        value: root.minute
        accessibleName: Translation.tr("Minute")
        tabTarget: root.nextItem
        backtabTarget: hourColumn.field
        onPicked: value => root.edited(root.hour, value)
    }

    ColumnLayout {
        visible: root.use12Hour
        Layout.alignment: Qt.AlignVCenter
        Layout.leftMargin: 4
        Layout.fillWidth: false
        spacing: 2

        MeridiemButton {
            pm: false
            topLeftRadius: Appearance.rounding.small
            topRightRadius: Appearance.rounding.small
        }

        MeridiemButton {
            pm: true
            bottomLeftRadius: Appearance.rounding.small
            bottomRightRadius: Appearance.rounding.small
        }
    }

    component MeridiemButton: RippleButton {
        id: meridiem
        required property bool pm

        implicitWidth: 56
        implicitHeight: 32
        buttonRadius: Appearance.rounding.verysmall
        toggled: root.afternoon === meridiem.pm
        colBackground: Appearance.m3colors.m3surfaceContainer
        colBackgroundHover: Appearance.colors.colLayer1Hover
        onClicked: root.setAfternoon(meridiem.pm)

        contentItem: StyledText {
            text: root.meridiemText(meridiem.pm)
            horizontalAlignment: Text.AlignHCenter
            verticalAlignment: Text.AlignVCenter
            font.pixelSize: Appearance.font.pixelSize.small
            font.weight: Font.Bold
            color: meridiem.toggled ? Appearance.colors.colOnPrimary : Appearance.colors.colOnSurfaceVariant
        }
    }

    component StepButton: RippleButton {
        id: stepButton
        required property string symbol
        signal stepped

        Layout.fillWidth: true
        implicitHeight: 24
        buttonRadius: Appearance.rounding.full
        focusPolicy: Qt.NoFocus
        colBackground: "transparent"
        colBackgroundHover: Appearance.colors.colSurfaceContainerHighestHover

        // One step per press, repeating while held
        onDownChanged: {
            if (stepButton.down) {
                stepButton.stepped();
                holdTimer.interval = 400;
                holdTimer.restart();
            } else {
                holdTimer.stop();
            }
        }

        Timer {
            id: holdTimer
            repeat: true
            onTriggered: {
                holdTimer.interval = 90;
                stepButton.stepped();
            }
        }

        contentItem: Item {
            MaterialSymbol {
                anchors.centerIn: parent
                text: stepButton.symbol
                iconSize: 20
                color: Appearance.colors.colOnSurfaceVariant
            }
        }
    }

    component NumberColumn: ColumnLayout {
        id: column
        property int value: 0
        property int from: 0
        property int to: 59
        property string accessibleName: ""
        property Item tabTarget: null
        property Item backtabTarget: null
        property alias field: input
        property bool typing: false
        property real wheelTravel: 0

        Layout.fillWidth: false

        signal picked(int value)
        /** No further digit could belong to what was typed. */
        signal completed

        function pad(number: int): string {
            return String(number).padStart(2, "0");
        }

        function sync(): void {
            input.text = column.pad(column.value);
        }

        function step(delta: int): void {
            const count = column.to - column.from + 1;
            column.picked(column.from + (column.value - column.from + delta + count) % count);
            if (input.activeFocus)
                input.selectAll();
        }

        function focusField(): void {
            input.forceActiveFocus(Qt.TabFocusReason);
            input.selectAll();
        }

        function type(text: string): void {
            let digits = Translation.westernDigits(text).replace(/[^0-9]/g, "").slice(-2);
            // A pair that can't be a time starts over from the newest digit
            if (digits.length === 2 && (Number(digits) > column.to || Number(digits) < column.from))
                digits = digits.slice(-1);
            input.text = digits;
            if (digits.length === 0)
                return;
            const number = Number(digits);
            const valid = number >= column.from && number <= column.to;
            if (valid) {
                column.typing = true;
                column.picked(number);
                column.typing = false;
            }
            if (valid && (digits.length === 2 || number * 10 > column.to)) {
                column.sync();
                input.selectAll();
                column.completed();
            }
        }

        onValueChanged: if (!column.typing) column.sync()
        Component.onCompleted: column.sync()

        spacing: 2

        StepButton {
            symbol: "keyboard_arrow_up"
            onStepped: column.step(1)
        }

        Rectangle {
            implicitWidth: 88
            implicitHeight: 64
            radius: Appearance.rounding.small
            color: input.activeFocus ? Appearance.colors.colPrimaryContainer : Appearance.m3colors.m3surfaceContainer

            Behavior on color {
                animation: Appearance.animation.elementMoveFast.colorAnimation.createObject(this)
            }

            StyledTextInput {
                id: input
                anchors.fill: parent
                horizontalAlignment: TextInput.AlignHCenter
                verticalAlignment: TextInput.AlignVCenter
                font.family: Appearance.font.family.numbers
                font.pixelSize: 34
                font.weight: Font.Bold
                color: input.activeFocus ? Appearance.colors.colOnPrimaryContainer : Appearance.colors.colOnSurface
                inputMethodHints: Qt.ImhDigitsOnly
                activeFocusOnTab: true
                Accessible.name: column.accessibleName
                KeyNavigation.tab: column.tabTarget
                KeyNavigation.backtab: column.backtabTarget

                onTextEdited: column.type(input.text)
                onActiveFocusChanged: {
                    if (input.activeFocus)
                        Qt.callLater(input.selectAll);
                    else
                        column.sync();
                }
                Keys.onUpPressed: column.step(1)
                Keys.onDownPressed: column.step(-1)
                Keys.onReturnPressed: root.accepted()
                Keys.onEnterPressed: root.accepted()
                Keys.onEscapePressed: root.cancelled()
                Keys.onPressed: event => {
                    if (!root.use12Hour || (event.key !== Qt.Key_A && event.key !== Qt.Key_P))
                        return;
                    root.setAfternoon(event.key === Qt.Key_P);
                    event.accepted = true;
                }
            }

            MouseArea {
                anchors.fill: parent
                cursorShape: Qt.IBeamCursor
                onClicked: column.focusField()
            }

            WheelHandler {
                acceptedDevices: PointerDevice.Mouse | PointerDevice.TouchPad
                onWheel: event => {
                    column.wheelTravel += event.angleDelta.y;
                    while (Math.abs(column.wheelTravel) >= 120) {
                        const direction = Math.sign(column.wheelTravel);
                        column.wheelTravel -= direction * 120;
                        column.step(direction);
                    }
                }
            }
        }

        StepButton {
            symbol: "keyboard_arrow_down"
            onStepped: column.step(-1)
        }
    }
}
