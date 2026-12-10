pragma ComponentBehavior: Bound
import QtQuick
import qs
import qs.services
import qs.modules.common
import qs.modules.common.widgets

Item {
    required property var host
    id: prayer

    readonly property var current: PrayerTimes.glancePrayer
    readonly property bool begun: PrayerTimes.glanceBegan
    readonly property string prayerId: prayer.current?.id ?? ""
    readonly property real fraction: prayer.begun ? 1 : PrayerTimes.progress
    readonly property real discSize: host.diameter - 8
    readonly property real preferredWidth: host.diameter
    readonly property real balanceWidth: host.diameter
    readonly property var heroItems: [prayerDisc]

    function glyphFor(id: string): string {
        switch (id) {
        case "Fajr": return "wb_twilight";
        case "Dhuhr": return "light_mode";
        case "Asr": return "wb_sunny";
        case "Maghrib": return "wb_twilight";
        case "Isha": return "bedtime";
        }
        return "mosque";
    }
    // Dawn and dusk lean on the warm tertiary, noon on primary, night on the cool secondary.
    readonly property bool nightish: prayer.prayerId === "Isha" || prayer.prayerId === "Fajr"
    readonly property color rim: prayer.nightish ? Appearance.colors.colSecondary
        : (prayer.prayerId === "Maghrib" ? Appearance.colors.colTertiary : Appearance.colors.colPrimary)
    readonly property color discColor: prayer.nightish ? Appearance.colors.colSecondaryContainer
        : (prayer.prayerId === "Maghrib" ? Appearance.colors.colTertiaryContainer : Appearance.colors.colPrimaryContainer)
    readonly property color onDisc: prayer.nightish ? Appearance.colors.colOnSecondaryContainer
        : (prayer.prayerId === "Maghrib" ? Appearance.colors.colOnTertiaryContainer : Appearance.colors.colOnPrimaryContainer)

    Item {
        x: (host.diameter - prayer.discSize) / 2
        anchors.verticalCenter: parent.verticalCenter
        width: prayer.discSize
        height: prayer.discSize

        Rectangle {
            id: prayerDisc
            anchors.centerIn: parent
            width: prayer.discSize
            height: width
            radius: width / 2
            color: prayer.discColor
            Behavior on color {
                animation: Appearance.animation.elementMoveFast.colorAnimation.createObject(this)
            }

            MaterialSymbol {
                anchors.centerIn: parent
                text: prayer.glyphFor(prayer.prayerId)
                fill: prayer.begun ? 1 : 0
                iconSize: Math.round(prayer.discSize * 0.56)
                color: prayer.onDisc
            }
        }

        Canvas {
            anchors.fill: parent
            anchors.margins: -3
            property real f: prayer.fraction
            property color stroke: prayer.rim
            onFChanged: requestPaint()
            onStrokeChanged: requestPaint()
            onPaint: {
                const ctx = getContext("2d");
                ctx.clearRect(0, 0, width, height);
                const r = width / 2 - 4.5;
                const a0 = -Math.PI / 2;
                const a1 = a0 + Math.PI * 2 * Math.max(0.03, Math.min(1, f));
                ctx.lineWidth = 2.5;
                ctx.lineCap = "round";
                ctx.strokeStyle = stroke;
                ctx.beginPath();
                ctx.arc(width / 2, height / 2, r, a0, a1);
                ctx.stroke();
                // The bead: the sun on its way round.
                if (f < 1) {
                    ctx.fillStyle = stroke;
                    ctx.beginPath();
                    ctx.arc(width / 2 + r * Math.cos(a1), height / 2 + r * Math.sin(a1), 3.2, 0, Math.PI * 2);
                    ctx.fill();
                }
            }
        }
    }

    CountBadge {
        diameter: host.diameter
        visible: !host.glanceOnly && !prayer.begun && prayer.current !== null
        label: String(PrayerTimes.minutesToNext)
    }
}

