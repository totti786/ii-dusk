pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Layouts
import Quickshell.Io

import qs.services
import qs.modules.common
import qs.modules.common.widgets
import qs.modules.ii.clock.components
import "DownloadsFormat.js" as Fmt

/** Where a link goes in, and what it points to, before it is downloaded. */
ColumnLayout {
    id: root

    property bool compact: false

    readonly property var info: DownloadsService.info
    readonly property bool hasInfo: (info.title ?? "") !== ""
    readonly property var presets: DownloadsService.settings.presets ?? []
    property string preset: DownloadsService.settings.preset ?? "best"
    property bool playlist: false
    property bool subs: DownloadsService.settings.subs ?? false
    readonly property bool audioOnly: presets.find(p => p.id === preset)?.audio ?? false

    spacing: ClockStyle.paneGap

    function submit(): void {
        if (link.text.trim().length > 0)
            DownloadsService.probe(link.text);
    }

    function focusLink(): void {
        link.focusInput();
    }

    function pasteFromClipboard(): void {
        if (!clipProc.running)
            clipProc.running = true;
    }

    function dismiss(): void {
        DownloadsService.clearProbe();
        link.text = "";
        link.focusInput();
    }

    Component.onCompleted: {
        if (!root.hasInfo)
            link.focusInput();
    }

    // A fresh playlist link asks about the whole list; a single video never does
    onInfoChanged: root.playlist = Boolean(root.info.playlist)

    Process {
        id: clipProc
        command: ["wl-paste", "--no-newline"]
        stdout: StdioCollector {
            onStreamFinished: {
                const t = text.trim();
                if (/^(https?|s?ftp):\/\//.test(t)) {
                    link.text = t;
                    root.submit();
                } else {
                    link.focusInput();
                }
            }
        }
    }

    RowLayout {
        Layout.fillWidth: true
        spacing: ClockStyle.gapSmall

        ClockFormField {
            id: link
            symbol: "link"
            placeholder: Translation.tr("Paste a link to a video, a song or any file")
            onAccepted: root.submit()
        }
        ClockIconButton {
            size: 48
            symbol: "content_paste"
            tooltip: Translation.tr("Paste from clipboard")
            onClicked: root.pasteFromClipboard()
        }
        ClockButton {
            variant: "filled"
            symbol: "search"
            label: DownloadsService.probing ? Translation.tr("Looking…") : Translation.tr("Look up")
            iconOnly: root.compact
            enabled: !DownloadsService.probing && link.text.trim().length > 0
            onClicked: root.submit()
        }
    }

    StyledIndeterminateProgressBar {
        visible: DownloadsService.probing
        Layout.fillWidth: true
    }

    StyledText {
        visible: DownloadsService.probeError !== "" || DownloadsService.startError !== ""
        Layout.fillWidth: true
        Layout.leftMargin: ClockStyle.gapSmall
        wrapMode: Text.Wrap
        text: DownloadsService.probeError || DownloadsService.startError
        color: ClockStyle.colError
    }

    Rectangle {
        visible: root.hasInfo
        Layout.fillWidth: true
        implicitHeight: preview.implicitHeight + ClockStyle.gapLarge * 2
        radius: ClockStyle.radiusCard
        color: ClockStyle.colPane

        RowLayout {
            id: preview
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.top: parent.top
            anchors.margins: ClockStyle.gapLarge
            spacing: ClockStyle.gapLarge

            PosterArt {
                Layout.preferredWidth: root.compact ? 120 : 256
                Layout.preferredHeight: Math.round(Layout.preferredWidth * 9 / 16)
                Layout.alignment: Qt.AlignTop
                job: ({ thumbnail: root.info.thumbnail ?? "", preset: root.preset, kind: root.info.kind ?? "" })
            }

            ColumnLayout {
                Layout.fillWidth: true
                Layout.alignment: Qt.AlignTop
                spacing: ClockStyle.gapSmall

                RowLayout {
                    Layout.fillWidth: true
                    StyledText {
                        Layout.fillWidth: true
                        text: root.info.title ?? ""
                        color: ClockStyle.colOnBackground
                        font.pixelSize: ClockStyle.textLarge
                        font.weight: Font.Medium
                        wrapMode: Text.Wrap
                        maximumLineCount: 2
                        elide: Text.ElideRight
                    }
                    ClockIconButton {
                        Layout.alignment: Qt.AlignTop
                        symbol: "close"
                        tooltip: Translation.tr("Clear")
                        onClicked: root.dismiss()
                    }
                }
                StyledText {
                    Layout.fillWidth: true
                    text: [root.info.uploader, root.info.site, Fmt.duration(root.info.duration),
                        root.info.playlist ? Translation.tr("Playlist · %1 videos").arg(root.info.count ?? 0) : "",
                        root.info.kind === "gallery" ? Translation.tr("Picture post · %1 files").arg(root.info.count ?? 0) : ""
                    ].filter(s => s).join(" · ")
                    color: ClockStyle.colSubtext
                    elide: Text.ElideRight
                }

                Flow {
                    Layout.fillWidth: true
                    spacing: ClockStyle.gapSmall

                    Repeater {
                        model: root.info.kind ? [] : root.presets
                        delegate: ClockChip {
                            required property var modelData
                            symbol: modelData.audio ? "music_note" : "videocam"
                            label: modelData.label
                            selected: root.preset === modelData.id
                            onClicked: root.preset = modelData.id
                        }
                    }
                    ClockChip {
                        visible: Boolean(root.info.playlist)
                        symbol: "playlist_play"
                        label: Translation.tr("Download the whole playlist")
                        selected: root.playlist
                        onClicked: root.playlist = !root.playlist
                    }
                    ClockChip {
                        visible: !root.audioOnly && !root.info.kind
                        symbol: "subtitles"
                        label: Translation.tr("Embed English subtitles")
                        selected: root.subs
                        onClicked: root.subs = !root.subs
                    }
                }

                RowLayout {
                    Layout.fillWidth: true
                    Layout.topMargin: ClockStyle.gapTiny
                    spacing: ClockStyle.gap
                    ClockButton {
                        variant: "filled"
                        symbol: "download"
                        label: Translation.tr("Download")
                        onClicked: {
                            DownloadsService.start({ preset: root.preset, playlist: root.playlist, subs: root.subs && !root.audioOnly });
                            link.text = "";
                        }
                    }
                    StyledText {
                        Layout.fillWidth: true
                        text: Translation.tr("Saves to %1").arg(DownloadsService.settings.dir ?? "")
                        color: ClockStyle.colSubtext
                        font.pixelSize: ClockStyle.textSmall
                        elide: Text.ElideMiddle
                    }
                }
            }
        }
    }
}
