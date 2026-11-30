pragma Singleton
pragma ComponentBehavior: Bound

import QtQuick
import Quickshell

import qs.modules.common
import qs.modules.common.widgets

/**
 * Tokens of the audio player, laid out like the File Manager: the sidebar sits on the
 * window, everything else floats on it as rounded panes.
 */
Singleton {
    id: root

    // ── Surfaces ──
    readonly property color colWindow: Config.options?.appearance?.transparency?.enable
        ? Appearance.colors.colLayer0
        : Appearance.m3colors.m3background
    readonly property color colPane: Appearance.colors.colLayer1
    readonly property color colField: Appearance.m3colors.m3surfaceContainerHigh
    readonly property color colFieldFocus: Appearance.m3colors.m3surfaceContainerHighest
    readonly property color colHover: Qt.alpha(Appearance.colors.colOnSurface, 0.06)

    // ── Shape and spacing ──
    readonly property real radiusPane: Math.round(28 * Appearance.rounding.scale)
    readonly property real radiusToolbar: Math.round(26 * Appearance.rounding.scale)
    readonly property real radiusBlock: Math.round(22 * Appearance.rounding.scale)
    readonly property real radiusArt: Math.round(14 * Appearance.rounding.scale)
    readonly property real radiusJoin: Math.round(6 * Appearance.rounding.scale)
    readonly property int gap: 12
    readonly property int railWidth: 252
    readonly property int railWidthCollapsed: 76
    /// Below this window width the sidebar stays collapsed
    readonly property int railExpandMin: 1000

    // ── Type ──
    readonly property var axesDisplay: ({ "wght": 740, "wdth": 112, "ROND": 100 })
    readonly property var axesRound: ({ "wght": 620, "wdth": 100, "ROND": 100 })
    readonly property var axesCondensed: ({ "wght": 600, "wdth": 68, "ROND": 60 })

    // ── Covers that are missing ──
    /// A steady colour and shape for `seed`, so music without artwork is still told apart
    function placeholder(seed: string): var {
        let h = 0;
        for (let i = 0; i < seed.length; i++)
            h = (h * 31 + seed.charCodeAt(i)) % 9973;
        const hues = [
            { container: Appearance.colors.colPrimaryContainer, onContainer: Appearance.colors.colOnPrimaryContainer },
            { container: Appearance.colors.colSecondaryContainer, onContainer: Appearance.colors.colOnSecondaryContainer },
            { container: Appearance.colors.colTertiaryContainer, onContainer: Appearance.colors.colOnTertiaryContainer }
        ];
        const shapes = [MaterialShape.Shape.Cookie9Sided, MaterialShape.Shape.Clover4Leaf, MaterialShape.Shape.Sunny,
            MaterialShape.Shape.Cookie12Sided, MaterialShape.Shape.Flower, MaterialShape.Shape.SoftBurst];
        const hue = hues[h % hues.length];
        return { container: hue.container, onContainer: hue.onContainer, shape: shapes[h % shapes.length] };
    }

    function formatTime(sec: real): string {
        const s = Math.max(0, Math.floor(sec));
        const m = Math.floor(s / 60);
        const r = s % 60;
        if (m >= 60)
            return `${Math.floor(m / 60)}:${String(m % 60).padStart(2, "0")}:${String(r).padStart(2, "0")}`;
        return `${m}:${String(r).padStart(2, "0")}`;
    }
}
