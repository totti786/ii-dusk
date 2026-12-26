import QtQuick
import QtQuick.Layouts
import qs.modules.common
import qs.modules.common.widgets
import qs.services

// Search proxy for the Background page: every option its hero, dial cards, chips, grouped
// list, backend cards and tiles draw, as the original controls. The page shows them in those
// forms; SearchRegistry indexes this file (see SettingsPageRegistry `searchSources`) so
// they stay searchable. The depth effect, video player set-up and colour frame are indexed
// from their own sub-pages.
ColumnLayout {
    ContentSection {
        title: Translation.tr("Celestial Moonphase")
        icon: "nightlight"

        ConfigSwitch {
            buttonIcon: "nightlight"
            text: Translation.tr("Enable celestial wallpaper")
            checked: Config.options.background.celestial.enable
            onCheckedChanged: Config.options.background.celestial.enable = checked
        }

        ConfigSwitch {
            buttonIcon: "animation"
            text: Translation.tr("Animate celestial backdrop")
            checked: Config.options.background.celestial.animate
            onCheckedChanged: Config.options.background.celestial.animate = checked
        }

        ConfigSlider {
            buttonIcon: "speed"
            text: Translation.tr("Celestial animation FPS")
            from: 5
            to: 30
            stepSize: 1
            value: Config.options.background.celestial.fps ?? 10
            onValueChanged: Config.options.background.celestial.fps = value
        }

        ConfigSelectionArray {
            currentValue: Config.options.background.celestial.backgroundStyle ?? 0
            onSelected: value => Config.options.background.celestial.backgroundStyle = value
            options: [
                { displayName: Translation.tr("Planisphere"), icon: "star", value: 0 },
                { displayName: Translation.tr("Seasonal etchings"), icon: "timeline", value: 1 },
                { displayName: Translation.tr("Combined"), icon: "auto_awesome", value: 2 }
            ]
        }
    }

    ContentSection {
        title: Translation.tr("Parallax Engine")
        icon: "sync_alt"

        ConfigSwitch {
            buttonIcon: "counter_1"
            text: Translation.tr("Depends on workspace")
            checked: Config.options.background.parallax.enableWorkspace
            configPage: Qt.resolvedUrl("../widgets/ParallaxConfig.qml")
            onCheckedChanged: {
                Config.options.background.parallax.enableWorkspace = checked;
            }
            StyledToolTip {
                text: Translation.tr("Click button text to configure parallax movement directions, sidebars, and intensity.")
            }
        }

        ConfigSlider {
            buttonIcon: "loupe"
            text: Translation.tr("Preferred wallpaper zoom (%)")
            usePercentTooltip: true
            from: 100
            to: 150
            stepSize: 1
            value: Math.round((Config.options.background.parallax.workspaceZoom ?? 1.07) * 100)
            onValueChanged: {
                Config.options.background.parallax.workspaceZoom = value / 100;
            }
        }
    }

    ContentSection {
        title: Translation.tr("Background Blur")
        icon: "grain"

        ConfigSwitch {
            buttonIcon: "blur_on"
            text: Translation.tr("Blur wallpaper when window open (Experimental)")
            checked: Config.options.background.blurWhenWindowsOpen
            onCheckedChanged: {
                Config.options.background.blurWhenWindowsOpen = checked;
            }
            StyledToolTip {
                text: Translation.tr("Experimental - Blur the wallpaper and widgets when a window is open on the current workspace.")
            }
        }

        ConfigSlider {
            buttonIcon: "lens_blur"
            text: Translation.tr("Blur intensity when a window is open")
            usePercentTooltip: true
            from: 0
            to: 100
            stepSize: 1
            value: Config.options.background.blurWhenWindowsOpenRadius ?? 80
            onValueChanged: {
                Config.options.background.blurWhenWindowsOpenRadius = value;
            }
        }
    }

    ContentSection {
        title: Translation.tr("Wallpaper Transitions")
        icon: "animation"

        ConfigSwitch {
            buttonIcon: "animation"
            text: Translation.tr("Animate wallpaper changes")
            checked: Config.options.background.animateWallpaperChanges ?? true
            onCheckedChanged: {
                Config.options.background.animateWallpaperChanges = checked;
            }
        }

        ContentSubsection {
            title: Translation.tr("Transition shader effect")
            icon: "style"
            Layout.fillWidth: true

            ConfigSelectionArray {
                currentValue: Config.options.background.wallpaperAnimation ?? ""
                onSelected: newValue => {
                    Config.options.background.wallpaperAnimation = newValue;
                }
                options: [
                    { displayName: Translation.tr("Crossfade"), icon: "blur_on", value: "" },
                    { displayName: Translation.tr("Random"), icon: "shuffle", value: "random" },
                    { displayName: Translation.tr("Circle Pit"), icon: "circle", value: "circlePit" },
                    { displayName: Translation.tr("Circle Select"), icon: "radio_button_checked", value: "circleSelect" },
                    { displayName: Translation.tr("Magic"), icon: "auto_awesome", value: "magic" },
                    { displayName: Translation.tr("Peel"), icon: "sticky_note_2", value: "Peel" },
                    { displayName: Translation.tr("Transition"), icon: "swap_horiz", value: "transition" },
                    { displayName: Translation.tr("Pixelate"), icon: "grid_on", value: "pixelate" },
                    { displayName: Translation.tr("Stripes"), icon: "view_column", value: "stripes" },
                    { displayName: Translation.tr("Chromatic Bloom"), icon: "palette", value: "chromatic-bloom" },
                    { displayName: Translation.tr("Colour Distance"), icon: "color_lens", value: "colour-distance" },
                    { displayName: Translation.tr("Crossfade"), icon: "blur_on", value: "crossfade" },
                    { displayName: Translation.tr("Crosshatch"), icon: "grid_4x4", value: "crosshatch" },
                    { displayName: Translation.tr("Crosswarp"), icon: "swap_horiz", value: "crosswarp" },
                    { displayName: Translation.tr("Directional"), icon: "arrow_forward", value: "directional" },
                    { displayName: Translation.tr("Directional Wipe"), icon: "sweep", value: "directional-wipe" },
                    { displayName: Translation.tr("Fade Colour"), icon: "gradient", value: "fade-colour" },
                    { displayName: Translation.tr("Glitch"), icon: "bolt", value: "glitch" },
                    { displayName: Translation.tr("Glitch Displace"), icon: "flash_on", value: "glitch-displace" },
                    { displayName: Translation.tr("Heat Melt"), icon: "local_fire_department", value: "heat-melt" },
                    { displayName: Translation.tr("Ink Splash"), icon: "water_drop", value: "ink-splash" },
                    { displayName: Translation.tr("Inkwell Drop"), icon: "invert_colors", value: "inkwell-drop" },
                    { displayName: Translation.tr("Iris"), icon: "camera", value: "iris" },
                    { displayName: Translation.tr("Morph"), icon: "animation", value: "morph" },
                    { displayName: Translation.tr("Parametric Glitch"), icon: "tune", value: "parametric-glitch" },
                    { displayName: Translation.tr("Perlin"), icon: "grain", value: "perlin" },
                    { displayName: Translation.tr("Pixelfade Wave"), icon: "waves", value: "pixelfade-wave" },
                    { displayName: Translation.tr("Plasma Flow"), icon: "blur_circular", value: "plasma-flow" },
                    { displayName: Translation.tr("Polka Dots Curtain"), icon: "blur_linear", value: "polka-dots-curtain" },
                    { displayName: Translation.tr("Puzzle Right"), icon: "extension", value: "puzzle-right" },
                    { displayName: Translation.tr("Random Squares"), icon: "apps", value: "random-squares" },
                    { displayName: Translation.tr("Smoke"), icon: "cloud", value: "smoke" },
                    { displayName: Translation.tr("Soft Warp Fade"), icon: "blur_on", value: "soft-warp-fade" },
                    { displayName: Translation.tr("Voronoi Shatter"), icon: "broken_image", value: "voronoi-shatter" },
                    { displayName: Translation.tr("Zoom Blur Pull"), icon: "zoom_in", value: "zoom-blur-pull" },
                    { displayName: Translation.tr("Sand Bloom"), icon: "grain", value: "sand-bloom" },
                    { displayName: Translation.tr("Sand Maelstrom"), icon: "cyclone", value: "sand-maelstrom" },
                    { displayName: Translation.tr("Sand Murmuration"), icon: "air", value: "sand-murmuration" },
                    { displayName: Translation.tr("Sand Donut"), icon: "donut_large", value: "sand-donut" },
                    { displayName: Translation.tr("Sand Globe"), icon: "public", value: "sand-globe" },
                    { displayName: Translation.tr("Sand Helix"), icon: "genetics", value: "sand-helix" },
                    { displayName: Translation.tr("Sand Galaxy"), icon: "flare", value: "sand-galaxy" },
                    { displayName: Translation.tr("Sand Möbius"), icon: "all_inclusive", value: "sand-mobius" },
                    { displayName: Translation.tr("Sand Tornado"), icon: "tornado", value: "sand-tornado" }
                ]
            }
        }
    }

    ContentSection {
        title: Translation.tr("Background Overview Design")
        icon: "dashboard_customize"

        ConfigSwitch {
            buttonIcon: "dashboard_customize"
            text: Translation.tr("Keep overview background design always active")
            checked: Config.options.background.useBackgroundOverviewAlways ?? false
            onCheckedChanged: {
                Config.options.background.useBackgroundOverviewAlways = checked;
            }
            StyledToolTip {
                text: Translation.tr("Keep overview designs (Gnome Like, Material Shape, etc.) permanently active and static on the desktop, freezing background blur to minimize resource usage.")
            }
        }

        ContentSubsection {
            title: Translation.tr("Background design style")
            icon: "style"
            Layout.fillWidth: true

            ConfigSelectionArray {
                currentValue: Config.options.background.overviewBackgroundStyle ?? "gnome"
                onSelected: newValue => {
                    Config.options.background.overviewBackgroundStyle = newValue;
                    Config.options.background.zoomOutStyle = (newValue === "gnome" || newValue === "real-gnome") ? 0 : 2;
                }
                options: [
                    { displayName: Translation.tr("Gnome Like"), icon: "blur_on", value: "gnome" },
                    { displayName: Translation.tr("Real Gnome"), icon: "auto_awesome_mosaic", value: "real-gnome" },
                    { displayName: Translation.tr("Material Shape"), icon: "shapes", value: "material-shape" },
                    { displayName: Translation.tr("Card Lift"), icon: "style", value: "card-lift" },
                    { displayName: Translation.tr("Camera Push"), icon: "zoom_in", value: "camera-push" },
                    { displayName: Translation.tr("Desaturate"), icon: "tonality", value: "desaturate" },
                    { displayName: Translation.tr("Directional"), icon: "open_in_new", value: "directional" }
                ]
            }
        }

        ConfigSwitch {
            buttonIcon: "wb_twilight"
            text: Translation.tr("Material Shape drop-shadow")
            checked: Config.options.background.materialShapeShadow === true
            onCheckedChanged: {
                Config.options.background.materialShapeShadow = checked;
            }
            StyledToolTip {
                text: Translation.tr("Renders a subtle outer drop shadow around the material shape mask.")
            }
        }

        ConfigSlider {
            buttonIcon: "aspect_ratio"
            text: Translation.tr("Material Shape scale (%)")
            usePercentTooltip: true
            from: 30
            to: 200
            stepSize: 1
            value: Math.round((Config.options.background.materialShapeScale ?? 1.0) * 100)
            onValueChanged: {
                Config.options.background.materialShapeScale = value / 100;
            }
        }
    }

    ContentSection {
        title: Translation.tr("Video Wallpapers")
        icon: "movie"

        ContentSubsection {
            title: Translation.tr("Video player")
            icon: "play_circle"
            Layout.fillWidth: true

            ConfigSelectionArray {
                currentValue: Config.options.background.videoBackend ?? "mpvpaper"
                onSelected: newValue => {
                    Config.options.background.videoBackend = newValue;
                }
                options: [
                    { displayName: Translation.tr("mpvpaper"), icon: "layers", value: "mpvpaper" },
                    { displayName: Translation.tr("Shell"), icon: "wallpaper", value: "shell" }
                ]
            }
        }
    }

    ContentSection {
        title: Translation.tr("Wallpaper Quality & Performance")
        icon: "high_quality"

        ConfigSwitch {
            buttonIcon: "memory"
            text: Translation.tr("Downscale wallpaper to reduce VRAM usage")
            checked: Config.options.background.scaleLargeWallpapers ?? false
            onCheckedChanged: {
                Config.options.background.scaleLargeWallpapers = checked;
            }
            StyledToolTip {
                text: Translation.tr("When enabled, decodes large wallpapers at screen resolution to save VRAM. When disabled (default, like upstream end-4), loads wallpapers at full native resolution for maximum sharpness.")
            }
        }

        ConfigTextField {
            Layout.fillWidth: true
            icon: "format_color_fill"
            text: Translation.tr("Centered wallpaper backdrop")
            placeholderText: "#000000"
            inputText: Config.options.background.centeredBackground
            tooltip: Translation.tr("The colour around a wallpaper shown Centered at its own size (Edit Mode > Wallpaper). A hex colour such as #101418.")
            textField.onEditingFinished: {
                const value = textField.text.trim();
                if (/^#([0-9a-f]{3}|[0-9a-f]{6}|[0-9a-f]{8})$/i.test(value))
                    Config.options.background.centeredBackground = value;
                else
                    textField.text = Config.options.background.centeredBackground;
            }
        }
    }

    ContentSection {
        title: Translation.tr("Media Mode Background")
        icon: "music_note"

        ConfigSwitch {
            buttonIcon: "music_note"
            text: Translation.tr("Media mode background overlay")
            checked: Config.options.background.mediaMode.showLyrics ?? true
            configPage: Qt.resolvedUrl("../widgets/MediaModeBackgroundConfig.qml")
            onCheckedChanged: {
                Config.options.background.mediaMode.showLyrics = checked;
            }
            StyledToolTip {
                text: Translation.tr("Click button text to configure lyrics, visualizers, album art opacity, and music video settings.")
            }
        }
    }
}
