pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import Quickshell
import Quickshell.Io
import qs.modules.common
import qs.modules.common.widgets
import qs.services

/**
 * Settings → Interface & Fonts → System fonts.
 *
 * One profile, five stores. The shell keeps its own typography (Custom fonts), but the
 * families here are what Qt apps, GTK apps and Firefox use, and the Arabic family is what
 * every one of them falls back to for Arabic text.
 *
 * Nothing is written while the fields change: fontconfig rules, GTK inis, qt6ct and the
 * Firefox user.js files are only rewritten on Apply, because half of them only take effect
 * at the next app start anyway. The writer is scripts/fonts/apply_system_fonts.py and its
 * last line is the JSON this page reports.
 */
ContentPage {
    id: root

    forceWidth: false
    signal goBack()

    readonly property var fonts: Config.options.appearance.fonts
    readonly property var system: root.fonts.system
    readonly property string script: Quickshell.shellPath("scripts/fonts/apply_system_fonts.py")
    readonly property string guard: Quickshell.shellPath("scripts/quickshell-guard/qs-guard.sh")
    readonly property string pendingRestartText: Translation.tr("Restart the apps that were already open: Firefox, Qt apps and GTK apps read their font at startup.")

    property var installedFamilies: []
    property var arabicFamilies: []
    property bool busy: false
    property bool messageIsError: false
    property string message: ""
    property bool needsRestart: false

    function familyInstalled(name) {
        const key = String(name ?? "").trim().toLocaleLowerCase();
        if (key.length === 0)
            return true;
        return root.installedFamilies.some(entry => entry.toLocaleLowerCase() === key);
    }

    function collectFamilies(raw) {
        const seen = new Set();
        for (const line of String(raw ?? "").split("\n"))
            for (const part of line.split(",")) {
                const name = part.trim();
                if (name.length > 0)
                    seen.add(name);
            }
        root.installedFamilies = Array.from(seen).sort((a, b) => a.localeCompare(b));
    }

    function collectArabicFamilies(raw) {
        const seen = new Set();
        for (const line of String(raw ?? "").split("\n"))
            for (const part of line.split(",")) {
                const name = part.trim();
                if (name.length > 0)
                    seen.add(name);
            }
        root.arabicFamilies = Array.from(seen).sort((a, b) => a.localeCompare(b));
    }

    /** Point the shell's own typography at this profile. Only when asked: the shell's
     *  editorial look (Google Sans Flex, Readex Pro) is a different choice from the
     *  desktop's UI font, and overwriting it silently would be the wrong default. */
    function adoptInShell() {
        const fonts = root.fonts;
        fonts.main = root.system.ui;
        fonts.title = root.system.ui;
        fonts.numbers = root.system.ui;
        fonts.reading = root.system.document;
        fonts.monospace = root.system.monospace;
        fonts.enableCustom = true;
        const saved = Persistent.states.settings.fonts;
        saved.main = fonts.main;
        saved.title = fonts.title;
        saved.numbers = fonts.numbers;
        saved.reading = fonts.reading;
        saved.monospace = fonts.monospace;
    }

    function apply() {
        if (root.busy)
            return;
        if (root.system.toShell)
            root.adoptInShell();
        const args = [
            "python3", root.script,
            "--ui", root.system.ui,
            "--arabic", root.system.arabic,
            "--document", root.system.document,
            "--monospace", root.system.monospace,
            "--ui-size", String(root.system.uiSize),
            "--document-size", String(root.system.documentSize),
            "--monospace-size", String(root.system.monospaceSize),
            "--firefox-size", String(root.system.firefoxSize),
            "--firefox-mono-size", String(root.system.firefoxMonospaceSize),
            "--shell-families", [root.fonts.main, root.fonts.title, root.fonts.numbers,
                                 root.fonts.reading, root.fonts.expressive].join(",")
        ];
        if (!root.system.toFirefox)
            args.push("--no-firefox");
        root.busy = true;
        root.message = "";
        root.messageIsError = false;
        root.needsRestart = false;
        applyProc.lastResult = "";
        applyProc.command = args;
        applyProc.running = true;
    }

    function restartShell() {
        // Detached, so it outlives the shell it is about to stop.
        Quickshell.execDetached(["sh", "-c",
            `setsid -f sh -c 'sleep 0.5; qs -c ii kill; sleep 2; exec "${root.guard}" -c ii' >/dev/null 2>&1`]);
    }

    Process {
        id: familyProc
        command: ["fc-list", ":", "family"]
        stdout: StdioCollector {
            onStreamFinished: root.collectFamilies(text)
        }
    }

    Process {
        id: arabicProc
        command: ["fc-list", ":lang=ar", "family"]
        stdout: StdioCollector {
            onStreamFinished: root.collectArabicFamilies(text)
        }
    }

    Process {
        id: applyProc
        property string lastResult: ""
        stdout: SplitParser {
            onRead: line => {
                if (line.startsWith("RESULT "))
                    applyProc.lastResult = line.substring(7);
            }
        }
        onExited: code => {
            root.busy = false;
            let data = null;
            try {
                data = JSON.parse(applyProc.lastResult);
            } catch (error) {
                data = null;
            }
            if (data && data.ok) {
                root.messageIsError = false;
                const written = (data.written || []).length;
                const notes = (data.notes || []).join("; ");
                root.message = Translation.tr("Applied to %1 location(s).").arg(written)
                    + (notes.length > 0 ? " " + notes : "")
                    + " " + root.pendingRestartText;
                root.needsRestart = true;
            } else {
                root.messageIsError = true;
                root.message = data && data.error
                    ? data.error
                    : Translation.tr("Could not write the font settings (exit %1).").arg(code);
            }
        }
    }

    // ── Header ────────────────────────────────────────────────────────────────
    RowLayout {
        spacing: 12

        RippleButton {
            implicitWidth: implicitHeight
            implicitHeight: 40
            topLeftRadius: Appearance.rounding.full
            topRightRadius: Appearance.rounding.full
            bottomLeftRadius: Appearance.rounding.full
            bottomRightRadius: Appearance.rounding.full
            colBackground: Appearance.colors.colSecondaryContainer
            colBackgroundHover: Appearance.colors.colSecondaryContainerHover
            colRipple: Appearance.colors.colSecondaryContainerActive

            MaterialSymbol {
                anchors.centerIn: parent
                text: "arrow_back"
                iconSize: Appearance.font.pixelSize.large
                color: Appearance.colors.colOnSecondaryContainer
            }

            onClicked: root.goBack()
        }

        StyledText {
            text: Translation.tr("System fonts")
            font.pixelSize: Appearance.font.pixelSize.large
            font.family: Appearance.font.family.title
            color: Appearance.colors.colOnLayer0
        }
    }

    NoticeBox {
        Layout.fillWidth: true
        materialIcon: "info"
        text: Translation.tr("Values are saved as you type, but nothing reaches the desktop until you press Apply. Firefox and apps that are already running keep the old font until they restart.")
    }

    // ── Families ──────────────────────────────────────────────────────────────
    ContentSection {
        title: Translation.tr("Families")
        icon: "font_download"

        ContentSubsection {
            title: Translation.tr("Interface font (Latin and UI text)")
            icon: "desktop_windows"
            Layout.fillWidth: true

            MaterialTextArea {
                Layout.fillWidth: true
                placeholderText: Translation.tr("Font family name (e.g., Noto Sans)")
                text: root.system.ui
                wrapMode: TextEdit.NoWrap
                onTextChanged: {
                    if (text !== root.system.ui)
                        root.system.ui = text;
                }
            }

            StyledText {
                Layout.fillWidth: true
                visible: root.installedFamilies.length > 0 && !root.familyInstalled(root.system.ui)
                text: Translation.tr("Not installed — fontconfig will substitute the closest match.")
                color: Appearance.colors.colError
                font.pixelSize: Appearance.font.pixelSize.smaller
            }
        }

        ContentSubsection {
            title: Translation.tr("Arabic font")
            icon: "translate"
            tooltip: Translation.tr("Used for Arabic text in every app, including the shell's own Arabic glyphs.")
            Layout.fillWidth: true

            ConfigSelectionArray {
                visible: root.arabicFamilies.length > 0
                currentValue: root.system.arabic
                onSelected: value => root.system.arabic = value
                options: root.arabicFamilies.map(family => ({
                    value: family,
                    displayName: family,
                    icon: "font_download"
                }))
            }

            MaterialTextArea {
                Layout.fillWidth: true
                placeholderText: Translation.tr("Font family name (e.g., Tajawal)")
                text: root.system.arabic
                wrapMode: TextEdit.NoWrap
                onTextChanged: {
                    if (text !== root.system.arabic)
                        root.system.arabic = text;
                }
            }

            StyledText {
                Layout.fillWidth: true
                text: "أبجد هوز حطي كلمن — ١٢٣"
                wrapMode: Text.WordWrap
                font.family: root.system.arabic
                font.pixelSize: 22
                color: Appearance.colors.colOnLayer1
            }
        }

        ContentSubsection {
            title: Translation.tr("Document font (serif)")
            icon: "menu_book"
            Layout.fillWidth: true

            MaterialTextArea {
                Layout.fillWidth: true
                placeholderText: Translation.tr("Font family name (e.g., Noto Serif)")
                text: root.system.document
                wrapMode: TextEdit.NoWrap
                onTextChanged: {
                    if (text !== root.system.document)
                        root.system.document = text;
                }
            }

            StyledText {
                Layout.fillWidth: true
                visible: root.installedFamilies.length > 0 && !root.familyInstalled(root.system.document)
                text: Translation.tr("Not installed — fontconfig will substitute the closest match.")
                color: Appearance.colors.colError
                font.pixelSize: Appearance.font.pixelSize.smaller
            }
        }

        ContentSubsection {
            title: Translation.tr("Monospace font")
            icon: "space_bar"
            Layout.fillWidth: true

            MaterialTextArea {
                Layout.fillWidth: true
                placeholderText: Translation.tr("Font family name (e.g., JetBrainsMono Nerd Font)")
                text: root.system.monospace
                wrapMode: TextEdit.NoWrap
                onTextChanged: {
                    if (text !== root.system.monospace)
                        root.system.monospace = text;
                }
            }

            StyledText {
                Layout.fillWidth: true
                visible: root.installedFamilies.length > 0 && !root.familyInstalled(root.system.monospace)
                text: Translation.tr("Not installed — fontconfig will substitute the closest match.")
                color: Appearance.colors.colError
                font.pixelSize: Appearance.font.pixelSize.smaller
            }
        }

        ContentSubsection {
            title: Translation.tr("Preview")
            icon: "visibility"
            Layout.fillWidth: true

            StyledText {
                Layout.fillWidth: true
                text: "The quick brown fox jumps over the lazy dog. 0123456789"
                wrapMode: Text.WordWrap
                font.family: root.system.ui
                font.pixelSize: 20
                color: Appearance.colors.colOnLayer1
            }

            StyledText {
                Layout.fillWidth: true
                text: "المتصفح يستخدم نفس خط الواجهة في كل التطبيقات. ١٢٣٤٥"
                wrapMode: Text.WordWrap
                font.family: root.system.arabic
                font.pixelSize: 20
                color: Appearance.colors.colOnLayer1
            }
        }
    }

    // ── Sizes ─────────────────────────────────────────────────────────────────
    ContentSection {
        title: Translation.tr("Sizes")
        icon: "format_size"

        ConfigSpinBox {
            icon: "desktop_windows"
            text: Translation.tr("Interface size (pt)")
            value: root.system.uiSize
            from: 7
            to: 20
            stepSize: 1
            onValueChanged: root.system.uiSize = value
        }

        ConfigSpinBox {
            icon: "menu_book"
            text: Translation.tr("Document size (pt)")
            value: root.system.documentSize
            from: 7
            to: 24
            stepSize: 1
            onValueChanged: root.system.documentSize = value
        }

        ConfigSpinBox {
            icon: "space_bar"
            text: Translation.tr("Monospace size (pt)")
            value: root.system.monospaceSize
            from: 7
            to: 20
            stepSize: 1
            onValueChanged: root.system.monospaceSize = value
        }

        ConfigSpinBox {
            icon: "public"
            text: Translation.tr("Firefox content size (px)")
            value: root.system.firefoxSize
            from: 10
            to: 28
            stepSize: 1
            onValueChanged: root.system.firefoxSize = value
        }

        ConfigSpinBox {
            icon: "code"
            text: Translation.tr("Firefox monospace size (px)")
            value: root.system.firefoxMonospaceSize
            from: 8
            to: 24
            stepSize: 1
            onValueChanged: root.system.firefoxMonospaceSize = value
        }
    }

    // ── Where it applies ──────────────────────────────────────────────────────
    ContentSection {
        title: Translation.tr("Where it applies")
        icon: "checklist"

        ConfigSwitch {
            buttonIcon: "public"
            text: Translation.tr("Firefox")
            description: Translation.tr("Writes the families and sizes into every Firefox profile's user.js")
            checked: root.system.toFirefox
            onCheckedChanged: root.system.toFirefox = checked
        }

        ConfigSwitch {
            buttonIcon: "widgets"
            text: Translation.tr("Use these families in the shell")
            description: Translation.tr("The bar, panels and Settings follow the interface, document and monospace fonts above. Turns on Custom fonts.")
            checked: root.system.toShell
            onCheckedChanged: root.system.toShell = checked
        }
    }

    // ── Apply ─────────────────────────────────────────────────────────────────
    ContentSection {
        title: Translation.tr("Apply")
        icon: "save"

        RowLayout {
            spacing: 10

            RippleButtonWithIcon {
                enabled: !root.busy
                materialIcon: root.busy ? "hourglass_top" : "check"
                mainText: root.busy ? Translation.tr("Writing…") : Translation.tr("Apply to the system")
                onClicked: root.apply()
            }

            RippleButtonWithIcon {
                visible: root.needsRestart
                materialIcon: "restart_alt"
                mainText: Translation.tr("Restart shell")
                colBackground: Appearance.colors.colLayer3
                colText: Appearance.colors.colOnLayer2
                onClicked: root.restartShell()
            }
        }

        StyledText {
            Layout.fillWidth: true
            visible: root.message.length > 0
            text: root.message
            wrapMode: Text.WordWrap
            color: root.messageIsError ? Appearance.colors.colError : Appearance.colors.colSubtext
            font.pixelSize: Appearance.font.pixelSize.smaller
        }
    }
}
