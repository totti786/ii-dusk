pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Layouts

import qs.services
import qs.modules.common
import qs.modules.common.widgets
import "QuranCore.js" as Core

/// Downloads and storage: what is being fetched, what is on disk with its size, and the ways to
/// get more or free the space. Audio has a second page to pick surahs one by one.
Rectangle {
    id: root

    required property var downloads
    /// The surah on screen
    property int surah: 1
    property var translations: []
    property var tafsirs: []
    /// The microphone is in use: its models stay put
    property bool reciting: false
    /// The surah picker is showing
    property bool picking: false

    signal closeRequested()

    /// As tall as the cards; the surah picker is a long list and takes a fixed height
    readonly property real wantedHeight: root.picking ? 560 : 28 + header.implicitHeight + 10 + cards.implicitHeight

    radius: Appearance.rounding.verylarge
    color: Appearance.colors.colLayer1

    readonly property string taskKeys: root.downloads.tasks.map(t => t.key).join("\n")
    readonly property string reciter: Config.options.quran.recitation
    readonly property var inv: root.downloads.inventory
    readonly property var mine: root.inv.audio[root.reciter] ?? null
    function reciterName(code: string): string {
        return Core.RECITATIONS.find(r => r.code === code)?.nameAr ?? code;
    }
    function translationName(id: string): string {
        const t = root.translations.find(r => String(r[0]) === id);
        return t ? t[1] : id;
    }
    function tafsirName(id: string): string {
        const t = root.tafsirs.find(r => String(r[0]) === id);
        return t ? t[1] : id;
    }
    function opened(): void {
        root.picking = false;
        root.downloads.refresh();
        root.downloads.askWholeSize(root.reciter);
    }
    onVisibleChanged: if (visible) root.opened()
    onReciterChanged: if (visible) root.downloads.askWholeSize(root.reciter)
    Component.onCompleted: if (visible) root.opened()

    MouseArea { anchors.fill: parent; acceptedButtons: Qt.AllButtons; onWheel: wheel => wheel.accepted = true }

    /// One rounded group of rows
    component Card: Rectangle {
        id: card
        property string title: ""
        default property alias rows: cardRows.data
        Layout.fillWidth: true
        implicitHeight: cardColumn.implicitHeight + 24
        radius: Appearance.rounding.large
        color: Appearance.colors.colLayer2
        ColumnLayout {
            id: cardColumn
            anchors.fill: parent
            anchors.margins: 12
            spacing: 10
            StyledText {
                visible: card.title !== ""
                text: card.title
                font.pixelSize: Appearance.font.pixelSize.smaller
                font.weight: Font.DemiBold
                color: Appearance.colors.colPrimary
            }
            ColumnLayout {
                id: cardRows
                Layout.fillWidth: true
                spacing: 10
            }
        }
    }

    /// A thing that can be on disk: its name and state, and the one or two actions that apply.
    /// Deleting asks for a second press.
    component ItemRow: ColumnLayout {
        id: itemRow
        property string label: ""
        property string note: ""
        property var task: null
        property bool canGet: false
        property bool canDelete: false
        property bool armed: false
        signal fetch()
        signal erase()
        Layout.fillWidth: true
        spacing: 6

        Timer { interval: 3500; running: itemRow.armed; onTriggered: itemRow.armed = false }

        RowLayout {
            Layout.fillWidth: true
            spacing: 6
            ColumnLayout {
                Layout.fillWidth: true
                spacing: 1
                StyledText {
                    Layout.fillWidth: true
                    text: itemRow.label
                    elide: Text.ElideRight
                    color: Appearance.colors.colOnLayer1
                }
                StyledText {
                    Layout.fillWidth: true
                    visible: text !== ""
                    text: itemRow.armed ? Translation.tr("Press again to delete")
                        : !itemRow.task ? itemRow.note
                        : itemRow.task.state === "error" ? itemRow.task.error
                        : itemRow.task.state === "queued" ? Translation.tr("Waiting")
                        : itemRow.task.detail || Translation.tr("Starting…")
                    wrapMode: Text.Wrap
                    maximumLineCount: 3
                    elide: Text.ElideRight
                    font.pixelSize: Appearance.font.pixelSize.small
                    color: itemRow.armed || itemRow.task?.state === "error" ? Appearance.m3colors.m3error : Appearance.colors.colSubtext
                }
            }
            QuranButton {
                visible: itemRow.task?.state === "error"
                icon: "refresh"
                onClicked: root.downloads.retry(itemRow.task.key)
            }
            QuranButton {
                visible: itemRow.task !== null
                icon: "close"
                onClicked: root.downloads.cancel(itemRow.task.key)
            }
            QuranButton {
                visible: itemRow.task === null && itemRow.canGet
                icon: "download"
                onClicked: itemRow.fetch()
            }
            QuranButton {
                visible: itemRow.task === null && itemRow.canDelete
                icon: itemRow.armed ? "delete_forever" : "delete"
                active: itemRow.armed
                onClicked: {
                    if (itemRow.armed) {
                        itemRow.armed = false;
                        itemRow.erase();
                    } else {
                        itemRow.armed = true;
                    }
                }
            }
        }
        Rectangle {
            visible: itemRow.task?.state === "running"
            Layout.fillWidth: true
            implicitHeight: 6
            radius: 3
            color: Appearance.colors.colLayer1
            Rectangle {
                width: parent.width * Math.max(0, Math.min(1, itemRow.task?.progress ?? 0))
                height: parent.height
                radius: 3
                color: Appearance.colors.colPrimary
            }
        }
    }

    ColumnLayout {
        anchors.fill: parent
        anchors.margins: 14
        spacing: 10

        RowLayout {
            id: header
            Layout.fillWidth: true
            spacing: 6
            QuranButton {
                visible: root.picking
                icon: "arrow_back"
                onClicked: root.picking = false
            }
            ColumnLayout {
                Layout.fillWidth: true
                spacing: 0
                StyledText {
                    text: root.picking ? Translation.tr("Surahs") : Translation.tr("Downloads")
                    font.pixelSize: Appearance.font.pixelSize.larger
                    font.weight: Font.DemiBold
                    color: Appearance.colors.colOnLayer0
                }
                StyledText {
                    Layout.fillWidth: true
                    text: root.picking ? root.reciterName(root.reciter)
                        : Translation.tr("%1 on this computer").arg(root.downloads.sizeText(root.inv.total ?? 0))
                    elide: Text.ElideRight
                    font.pixelSize: Appearance.font.pixelSize.small
                    color: Appearance.colors.colSubtext
                }
            }
            QuranButton { icon: "close"; onClicked: root.closeRequested() }
        }

        StyledFlickable {
            id: flick
            visible: !root.picking
            Layout.fillWidth: true
            Layout.fillHeight: true
            clip: true
            contentHeight: cards.implicitHeight
            boundsBehavior: Flickable.StopAtBounds

            ColumnLayout {
                id: cards
                width: flick.width
                spacing: 10

                // Whatever is in the queue, wherever it was started from
                Card {
                    visible: root.downloads.tasks.length > 0
                    title: Translation.tr("In progress")
                    Repeater {
                        // from a string: progress must not rebuild the rows under the pointer
                        model: root.taskKeys === "" ? [] : root.taskKeys.split("\n")
                        delegate: ItemRow {
                            required property string modelData
                            task: root.downloads.tasks.find(t => t.key === modelData) ?? null
                            label: task?.title ?? ""
                        }
                    }
                }

                Card {
                    title: Translation.tr("Listen offline · %1").arg(root.reciterName(root.reciter))
                    ItemRow {
                        readonly property bool here: root.downloads.surahStored(root.reciter, root.surah)
                        label: Translation.tr("This surah · %1").arg(Core.SURAH_NAMES_AR[root.surah] ?? "")
                        note: here ? Translation.tr("Downloaded") : Translation.tr("Streams from the internet")
                        canGet: !here
                        canDelete: here
                        onFetch: root.downloads.add("audio", root.reciter, root.reciterName(root.reciter) + " · " + Core.SURAH_NAMES_AR[root.surah], [root.surah])
                        onErase: root.downloads.remove("audio", root.reciter, root.surah)
                    }
                    ItemRow {
                        readonly property int count: root.mine?.surahs.length ?? 0
                        readonly property real whole: root.downloads.wholeSizes[root.reciter] ?? 0
                        label: Translation.tr("Whole Quran")
                        note: (count > 0 ? Translation.tr("%1 of 114 surahs · %2").arg(count).arg(root.downloads.sizeText(root.mine.bytes)) : Translation.tr("Nothing downloaded yet"))
                            + (count < 114 && whole > 0 ? " · " + Translation.tr("%1 in full").arg(root.downloads.sizeText(whole)) : "")
                        canGet: count < 114
                        canDelete: count > 0
                        onFetch: root.downloads.add("audio", root.reciter, root.reciterName(root.reciter) + " · " + Translation.tr("Whole Quran"), ["all"])
                        onErase: root.downloads.remove("audio", root.reciter, 0)
                    }
                    QuranPill {
                        Layout.fillWidth: true
                        icon: "checklist"
                        text: Translation.tr("Choose surahs")
                        onClicked: root.picking = true
                    }
                }

                Card {
                    id: others
                    readonly property var codes: Object.keys(root.inv.audio).filter(c => c !== root.reciter)
                    visible: codes.length > 0
                    title: Translation.tr("Other reciters")
                    Repeater {
                        model: others.codes
                        delegate: ItemRow {
                            required property string modelData
                            readonly property var info: root.inv.audio[modelData]
                            label: root.reciterName(modelData)
                            note: info ? Translation.tr("%1 surahs · %2").arg(info.surahs.length).arg(root.downloads.sizeText(info.bytes)) : ""
                            canDelete: true
                            onErase: root.downloads.remove("audio", modelData, 0)
                        }
                    }
                }

                Card {
                    title: Translation.tr("Reading")
                    ItemRow {
                        label: Translation.tr("Madani mushaf font")
                        task: root.downloads.find("fonts", "")
                        note: root.inv.fonts.present ? root.downloads.sizeText(root.inv.fonts.bytes) : Translation.tr("The printed page glyphs, about 110 MB")
                        canGet: !root.inv.fonts.present
                        canDelete: root.inv.fonts.present || root.inv.fonts.bytes > 0
                        onFetch: {
                            Config.options.quran.pageFonts = true;
                            root.downloads.add("fonts", "", label, null);
                        }
                        onErase: {
                            Config.options.quran.pageFonts = false;
                            root.downloads.remove("fonts", "", 0);
                        }
                    }
                    ItemRow {
                        readonly property string tid: String(Config.options.quran.tafsir)
                        readonly property var info: root.inv.tafsir[tid] ?? null
                        label: Translation.tr("Tafsir · %1").arg(root.tafsirName(tid))
                        task: root.downloads.find("tafsir", tid)
                        note: info ? Translation.tr("%1 of 114 surahs · %2").arg(info.surahs).arg(root.downloads.sizeText(info.bytes)) : Translation.tr("Fetched as you read; download all of it to read offline")
                        canGet: (info?.surahs ?? 0) < 114
                        canDelete: info !== null
                        onFetch: root.downloads.add("tafsir", tid, label, null)
                        onErase: root.downloads.remove("tafsir", tid, 0)
                    }
                    Repeater {
                        model: Object.keys(root.inv.tafsir).filter(t => t !== String(Config.options.quran.tafsir))
                        delegate: ItemRow {
                            required property string modelData
                            readonly property var info: root.inv.tafsir[modelData]
                            label: Translation.tr("Tafsir · %1").arg(root.tafsirName(modelData))
                            note: info ? Translation.tr("%1 of 114 surahs · %2").arg(info.surahs).arg(root.downloads.sizeText(info.bytes)) : ""
                            canDelete: true
                            onErase: root.downloads.remove("tafsir", modelData, 0)
                        }
                    }
                    Repeater {
                        model: Object.keys(root.inv.translations)
                        delegate: ItemRow {
                            required property string modelData
                            label: Translation.tr("Translation · %1").arg(root.translationName(modelData))
                            note: root.downloads.sizeText(root.inv.translations[modelData] ?? 0)
                            canDelete: true
                            onErase: root.downloads.remove("translation", modelData, 0)
                        }
                    }
                }

                Card {
                    title: Translation.tr("Reciting")
                    Repeater {
                        model: [
                            { id: "tilawa", name: Translation.tr("Word tracking model (Tilawa)"), what: Translation.tr("Follows your voice and marks wrong or missed words") },
                            { id: "tajweed", name: Translation.tr("Pronunciation model (tajweed)"), what: Translation.tr("Experimental remarks on tajweed and vowels") }
                        ]
                        delegate: ItemRow {
                            required property var modelData
                            readonly property var info: root.inv.models[modelData.id] ?? null
                            label: modelData.name
                            task: root.downloads.find("model", modelData.id)
                            note: modelData.what + " · " + root.downloads.sizeText(info?.present ? info.bytes : info?.size ?? 0)
                            canGet: info !== null && !info.present
                            canDelete: info !== null && info.bytes > 0 && !root.reciting
                            onFetch: root.downloads.add("model", modelData.id, modelData.name, null)
                            onErase: {
                                if (modelData.id === "tajweed")
                                    Config.options.quran.tajweedCheck = false;
                                root.downloads.remove("model", modelData.id, 0);
                            }
                        }
                    }
                }
            }
        }

        StyledListView {
            visible: root.picking
            Layout.fillWidth: true
            Layout.fillHeight: true
            clip: true
            spacing: 2
            popin: false
            animateAppearance: false
            animatePopulate: false
            model: root.picking ? 114 : 0
            delegate: ItemRow {
                required property int index
                readonly property int number: index + 1
                readonly property bool here: root.downloads.surahStored(root.reciter, number)
                width: ListView.view.width
                label: number + " · " + Core.SURAH_NAMES_AR[number]
                note: here ? Translation.tr("Downloaded") : ""
                task: root.downloads.tasks.find(t => t.kind === "audio" && t.arg === root.reciter && t.surahs.indexOf(String(number)) >= 0) ?? null
                canGet: !here
                canDelete: here
                onFetch: root.downloads.add("audio", root.reciter, root.reciterName(root.reciter) + " · " + Core.SURAH_NAMES_AR[number], [number])
                onErase: root.downloads.remove("audio", root.reciter, number)
            }
        }
    }
}
