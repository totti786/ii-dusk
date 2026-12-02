pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Layouts

import qs.services
import qs.modules.common
import qs.modules.common.widgets

/**
 * The Streaming tab's one control row: which source (anime or movies and shows), how to browse
 * it, and the AniList link. It pins to the top once the page scrolls under it. Every control
 * has a key: Ctrl+Up/Down for the source, Ctrl+Left/Right for the browse chips.
 */
Item {
    id: root

    property string onlineKind: "anime"

    signal kindRequested(string kind)
    signal settingsRequested()
    signal refreshRequested()

    readonly property bool stremio: root.onlineKind !== "anime"
    readonly property var animeModes: [
        { mode: "trending", label: Translation.tr("Trending") },
        { mode: "season", label: Translation.tr("This season") },
        { mode: "popular", label: Translation.tr("Popular") },
        { mode: "top", label: Translation.tr("Top rated") }
    ]
    readonly property var stremioKinds: [
        { kind: "movie", label: Translation.tr("Movies"), icon: "movie" },
        { kind: "series", label: Translation.isEnglish ? "Series" : Translation.tr("TV series"), icon: "tv" }
    ]
    /// A search can show both kinds at once; browsing is one catalog at a time
    readonly property var kindChips: StremioService.searching && !StremioService.regionalCatalog
        ? [{ kind: "all", label: Translation.tr("All"), icon: "apps" }].concat(root.stremioKinds) : root.stremioKinds
    readonly property var anilist: MediatorService.anilistStatus ?? ({})
    readonly property bool anilistOk: Boolean(root.anilist?.ok)
    readonly property string anilistUser: String(root.anilist?.username ?? "")
    readonly property int anilistPending: Number(root.anilist?.pending ?? 0)

    implicitHeight: 56

    /// Ctrl+Left / Ctrl+Right: the previous or next browse chip, without wrapping
    function stepBrowse(delta): void {
        if (root.stremio) {
            const cur = StremioService.searching ? StremioService.searchKind : StremioService.kind;
            const i = root.kindChips.findIndex(k => k.kind === cur);
            const k = root.kindChips[Math.max(0, Math.min(root.kindChips.length - 1, i + delta))];
            StremioService.changeKind(k.kind);
            return;
        }
        const i = root.animeModes.findIndex(m => m.mode === AnimeBrowseService.mode);
        // From search results, either direction lands on the first chip
        const j = i < 0 ? 0 : Math.max(0, Math.min(root.animeModes.length - 1, i + delta));
        AnimeBrowseService.load(root.animeModes[j].mode);
    }

    RowLayout {
        anchors.fill: parent
        anchors.topMargin: 4
        anchors.leftMargin: 12
        anchors.rightMargin: 12
        spacing: 8

        // Source
        Repeater {
            model: [
                { kind: "anime", label: Translation.tr("Anime"), icon: "animation" },
                { kind: "stremio", label: Translation.tr("Movies & Shows"), icon: "movie" },
                { kind: "korean", label: Translation.tr("Korean"), icon: "theaters" },
                { kind: "arabic", label: Translation.tr("Arabic"), icon: "language" }
            ].filter(section => (section.kind !== "korean" || StremioService.koreanEnabled)
                && (section.kind !== "arabic" || StremioService.arabicEnabled))
            delegate: Rectangle {
                id: kindPill
                required property var modelData
                readonly property bool on: root.onlineKind === kindPill.modelData.kind
                Layout.preferredWidth: kindRow.implicitWidth + 28
                Layout.preferredHeight: 36
                radius: Appearance.rounding.full
                color: kindPill.on ? Appearance.colors.colSecondaryContainer
                     : kindArea.containsMouse ? Appearance.colors.colLayer2 : Appearance.colors.colLayer1
                RowLayout {
                    id: kindRow
                    anchors.centerIn: parent
                    spacing: 6
                    MaterialSymbol {
                        text: kindPill.modelData.icon
                        iconSize: 18
                        fill: kindPill.on ? 1 : 0
                        color: Appearance.colors.colOnLayer0
                    }
                    StyledText {
                        text: kindPill.modelData.label
                        color: Appearance.colors.colOnLayer0
                        font.weight: kindPill.on ? Font.Medium : Font.Normal
                    }
                }
                MouseArea {
                    id: kindArea
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    onClicked: root.kindRequested(kindPill.modelData.kind)
                }
            }
        }

        Item {
            Layout.preferredWidth: 8
        }

        // How to browse it
        Repeater {
            model: root.stremio ? [] : root.animeModes
            FilterChip {
                required property var modelData
                label: modelData.label
                selected: AnimeBrowseService.mode === modelData.mode
                onClicked: AnimeBrowseService.load(modelData.mode)
            }
        }
        Repeater {
            model: root.stremio ? root.kindChips : []
            FilterChip {
                required property var modelData
                label: modelData.label
                selected: (StremioService.searching ? StremioService.searchKind : StremioService.kind) === modelData.kind
                onClicked: StremioService.changeKind(modelData.kind)
            }
        }

        Item { Layout.fillWidth: true }

        // AniList: connected account or an invitation to connect one
        Rectangle {
            visible: !root.stremio
            Layout.preferredHeight: 34
            Layout.preferredWidth: anilistLabel.implicitWidth + 26
            radius: Appearance.rounding.full
            color: anilistArea.containsMouse ? Appearance.colors.colLayer2 : Appearance.colors.colLayer1
            RowLayout {
                id: anilistLabel
                anchors.centerIn: parent
                spacing: 6
                MaterialSymbol {
                    text: root.anilistOk ? "sync" : "account_circle"
                    iconSize: 17
                    color: root.anilistOk ? Appearance.colors.colPrimary : Appearance.colors.colSubtext
                }
                StyledText {
                    text: root.anilistOk ? `AniList · ${root.anilistUser}` : Translation.tr("Connect AniList")
                    color: Appearance.colors.colOnLayer0
                    font.pixelSize: Appearance.font.pixelSize.smaller
                }
                Rectangle {
                    visible: root.anilistPending > 0
                    Layout.preferredWidth: pendingLabel.implicitWidth + 10
                    Layout.preferredHeight: 17
                    radius: 8.5
                    color: Appearance.colors.colPrimary
                    StyledText {
                        id: pendingLabel
                        anchors.centerIn: parent
                        text: String(root.anilistPending)
                        color: Appearance.colors.colOnPrimary
                        font.pixelSize: Appearance.font.pixelSize.smallest
                        font.weight: Font.Bold
                    }
                }
            }
            MouseArea {
                id: anilistArea
                anchors.fill: parent
                hoverEnabled: true
                cursorShape: Qt.PointingHandCursor
                onClicked: root.settingsRequested()
            }
            StyledToolTip {
                extraVisibleCondition: anilistArea.containsMouse
                text: root.anilistOk ? Translation.tr("AniList is connected; open settings to manage sync")
                                     : Translation.tr("Open settings to log in to AniList")
            }
        }

        Rectangle {
            visible: !root.stremio
            Layout.preferredWidth: 34
            Layout.preferredHeight: 34
            radius: Appearance.rounding.full
            color: refreshArea.containsMouse ? Appearance.colors.colLayer2 : Appearance.colors.colLayer1
            MaterialSymbol {
                anchors.centerIn: parent
                text: "refresh"
                iconSize: 19
                color: Appearance.colors.colOnLayer0
            }
            MouseArea {
                id: refreshArea
                anchors.fill: parent
                hoverEnabled: true
                cursorShape: Qt.PointingHandCursor
                onClicked: root.refreshRequested()
            }
            StyledToolTip {
                extraVisibleCondition: refreshArea.containsMouse
                text: Translation.tr("Refresh")
            }
        }
    }
}
