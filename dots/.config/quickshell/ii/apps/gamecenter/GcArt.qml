import QtQuick
import Quickshell.Widgets
import qs.modules.common
import qs.modules.common.widgets
import qs.modules.common.functions

/**
 * Game artwork with a typographic stand-in. `kind` picks cover (2:3), hero (wide) or
 * header; when the file is missing the next best one is cropped in, and with nothing at all
 * the title is set in large type on a tone picked from the title.
 */
Item {
    id: root

    property var game: null
    property string kind: "cover"
    property int rev: 0
    property real radius: Appearance.rounding.normal
    property bool showFallbackTitle: true
    property alias status: img.status

    readonly property var art: { const _ = root.rev; return root.game?.art ?? {}; }
    readonly property string path: {
        const a = root.art;
        if (root.kind === "cover")
            return a.cover || a.header || a.hero || "";
        if (root.kind === "hero")
            return a.hero || a.header || a.cover || "";
        if (root.kind === "logo")
            return a.logo || "";
        if (root.kind === "icon")
            return a.icon || "";
        return a[root.kind] || "";
    }
    readonly property bool hasImage: img.status === Image.Ready

    // A stable tone for the stand-in, from the title
    readonly property int _hash: {
        const t = String(root.game?.title ?? "");
        let h = 0;
        for (let i = 0; i < t.length; i++)
            h = (h * 31 + t.charCodeAt(i)) | 0;
        return Math.abs(h);
    }
    readonly property color _tone: [
        Appearance.colors.colPrimaryContainer, Appearance.colors.colSecondaryContainer,
        Appearance.colors.colTertiaryContainer, Appearance.m3colors.m3surfaceContainerHighest
    ][root._hash % 4]
    readonly property color _onTone: [
        Appearance.colors.colOnPrimaryContainer, Appearance.colors.colOnSecondaryContainer,
        Appearance.colors.colOnTertiaryContainer, Appearance.colors.colOnSurface
    ][root._hash % 4]

    ClippingRectangle {
        id: clip
        anchors.fill: parent
        radius: root.kind === "logo" ? 0 : root.radius
        color: root.kind === "logo" || root.hasImage ? "transparent" : root._tone

        StyledText {
            visible: root.showFallbackTitle && !root.hasImage && root.kind !== "logo"
            anchors.fill: parent
            anchors.margins: Math.max(10, parent.width * 0.1)
            text: root.game?.title ?? ""
            color: root._onTone
            wrapMode: Text.Wrap
            maximumLineCount: 5
            elide: Text.ElideRight
            verticalAlignment: root.kind === "cover" ? Text.AlignBottom : Text.AlignVCenter
            horizontalAlignment: Text.AlignLeft
            font.family: Appearance.font.family.title
            font.pixelSize: Math.max(14, Math.min(root.width, root.height * 1.4) * (root.kind === "cover" ? 0.13 : 0.08))
            font.variableAxes: ({ "wght": 760, "wdth": 92, "ROND": 100 })
            lineHeight: 0.92
        }

        MaterialSymbol {
            visible: !root.hasImage && root.kind === "cover" && root.width > 90
            anchors.top: parent.top
            anchors.right: parent.right
            anchors.margins: 12
            text: root.game ? ({ steam: "cloud", windows: "window", emulator: "videogame_asset", native: "terminal" })[root.game.source] ?? "storefront" : ""
            iconSize: 20
            color: ColorUtils.transparentize(root._onTone, 0.4)
        }

        Image {
            id: img
            anchors.fill: parent
            source: root.path ? (root.path.startsWith("/") ? "file://" + root.path : root.path) : ""
            fillMode: root.kind === "logo" ? Image.PreserveAspectFit : Image.PreserveAspectCrop
            horizontalAlignment: root.kind === "logo" ? Image.AlignLeft : Image.AlignHCenter
            verticalAlignment: root.kind === "logo" ? Image.AlignBottom : Image.AlignVCenter
            asynchronous: true
            cache: true
            mipmap: true
            smooth: true
            sourceSize.width: Math.ceil(root.width * 1.5)
            opacity: status === Image.Ready ? 1 : 0
            Behavior on opacity {
                NumberAnimation {
                    duration: 220
                    easing.type: Easing.OutCubic
                }
            }
        }
    }
}
