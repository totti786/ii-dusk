import QtQuick
import QtQuick.Layouts
import Quickshell
import Quickshell.Io
import qs.services
import qs.modules.common
import qs.modules.common.widgets

/**
 * Text to Speech — the voices the whole shell talks with: read-aloud in the AI chat, the voice orb,
 * session alerts, `ipc call speech say`. Which engine speaks follows the script of the text, so the
 * settings are per language rather than per feature. Dictation (speech to text) is its own page.
 */
ContentPage {
    id: page
    forceWidth: false

    readonly property var tts: TextToSpeech
    readonly property var setup: TextToSpeech.setup
    readonly property var speech: Config.options.speech
    readonly property bool policyAllowsCloud: Number(Config.options?.policies?.ai ?? 1) === 1

    readonly property var englishVoices: [
        {value: "af_heart", name: Translation.tr("Heart · American, female")},
        {value: "af_bella", name: Translation.tr("Bella · American, female")},
        {value: "af_nicole", name: Translation.tr("Nicole · American, female")},
        {value: "af_sarah", name: Translation.tr("Sarah · American, female")},
        {value: "af_sky", name: Translation.tr("Sky · American, female")},
        {value: "am_adam", name: Translation.tr("Adam · American, male")},
        {value: "am_michael", name: Translation.tr("Michael · American, male")},
        {value: "bf_emma", name: Translation.tr("Emma · British, female")},
        {value: "bf_isabella", name: Translation.tr("Isabella · British, female")},
        {value: "bm_george", name: Translation.tr("George · British, male")},
        {value: "bm_lewis", name: Translation.tr("Lewis · British, male")}
    ]
    readonly property string englishSample: Translation.tr("This is how I sound. Sentences run together, with a short pause between them.")
    readonly property string arabicSample: "مرحبًا، هذا هو صوتي. أتمنى أن يعجبك."

    function hear(text, id, extra) {
        if (TextToSpeech.speaking && TextToSpeech.messageId === id) TextToSpeech.stop();
        else if (!TextToSpeech.speaking) TextToSpeech.speak(text, id, extra);
    }
    function playing(id) { return TextToSpeech.speaking && TextToSpeech.messageId === id; }

    Component.onCompleted: { TextToSpeech.recheck(); page.readerRefresh(); }

    // One engine's installed state: an icon, a sentence and, when something is missing, the way to get it.
    component EngineRow: RowLayout {
        id: row
        property bool ready: false
        property int percent: -1
        property string readyText
        property string missingText
        property string failedText: ""
        property string buttonText
        signal download()
        Layout.fillWidth: true
        spacing: 10
        MaterialSymbol {
            Layout.alignment: Qt.AlignTop
            text: row.ready ? "check_circle" : "warning"
            iconSize: 20
            color: row.ready ? Appearance.colors.colPrimary : Appearance.colors.colError
        }
        StyledText {
            Layout.fillWidth: true
            wrapMode: Text.WordWrap
            text: row.percent >= 0 ? Translation.tr("Downloading… %1%").arg(row.percent)
                : row.failedText.length > 0 && !row.ready ? row.failedText
                : row.ready ? row.readyText : row.missingText
        }
        RippleButton {
            visible: !row.ready && row.percent < 0
            buttonText: row.buttonText
            onClicked: row.download()
        }
    }

    // ── Main switch ─────────────────────────────────────────────────────────────
    ContentSection {
        icon: "record_voice_over"
        title: Translation.tr("Text to Speech")

        ConfigSwitch {
            buttonIcon: "volume_up"
            text: Translation.tr("Let the shell speak")
            description: Translation.tr("Read-aloud, the voice orb and alerts. Off keeps every voice unloaded and silent.")
            checked: page.speech.enabled
            onCheckedChanged: Config.options.speech.enabled = checked
        }
        StyledText {
            Layout.fillWidth: true
            wrapMode: Text.WordWrap
            color: Appearance.colors.colSubtext
            font.pixelSize: Appearance.font.pixelSize.smaller
            text: Translation.tr("The voice is chosen by the language of what is said: English is spoken by Kokoro and Arabic by Phonon, both on this machine. Only text that neither can say goes to the cloud voice, and only if you allow it below. Dictation, the other direction, has its own page.")
        }
    }

    // ── English ─────────────────────────────────────────────────────────────────
    ContentSection {
        icon: "language"
        title: Translation.tr("English")
        enabled: page.speech.enabled

        EngineRow {
            ready: TextToSpeech.englishReady
            percent: TextToSpeech.percent("kokoro")
            readyText: Translation.tr("Kokoro is installed: English is spoken on this machine.")
            missingText: page.setup.edge && page.tts.cloudAllowed
                ? Translation.tr("Kokoro is not installed. The Edge cloud voice speaks English meanwhile, which sends the text to Microsoft.")
                : Translation.tr("Kokoro is not installed, so English is not spoken.")
            failedText: String((page.setup.failed ?? {}).kokoro ?? "")
            buttonText: Translation.tr("Download (354 MB)")
            onDownload: TextToSpeech.download("kokoro")
        }
        StyledComboBox {
            buttonIcon: "face"
            textRole: "name"
            model: page.englishVoices
            currentIndex: Math.max(0, page.englishVoices.findIndex(item => item.value === String(page.speech.englishVoice)))
            onActivated: index => Config.options.speech.englishVoice = page.englishVoices[index].value
        }
        ConfigSlider {
            buttonIcon: "speed"
            text: Translation.tr("Speaking speed")
            from: 0.6
            to: 2.0
            stepSize: 0.05
            usePercentTooltip: false
            tooltipContent: Number(value).toFixed(2) + "×"
            value: page.speech.speed
            onValueChanged: Config.options.speech.speed = Math.round(value * 100) / 100
        }
        ConfigSlider {
            buttonIcon: "more_horiz"
            text: Translation.tr("Pause between sentences (ms)")
            from: 0
            to: 400
            stepSize: 10
            usePercentTooltip: false
            value: page.speech.gapMs
            onValueChanged: Config.options.speech.gapMs = Math.round(value)
        }
        RippleButton {
            Layout.alignment: Qt.AlignRight
            buttonText: page.playing("settings-en") ? Translation.tr("Stop") : Translation.tr("Hear it")
            onClicked: page.hear(page.englishSample, "settings-en", {})
        }
        StyledText {
            Layout.fillWidth: true
            wrapMode: Text.WordWrap
            color: Appearance.colors.colSubtext
            font.pixelSize: Appearance.font.pixelSize.smaller
            text: Translation.tr("1.0 is Kokoro's natural pace; the default is 1.25. The pause is what is left after the voice's own padding is trimmed, so lowering it makes a reply flow and raising it makes it more deliberate. Phonon, the Arabic voice, speaks at one pace, so for Arabic only the pause applies.")
        }
    }

    // ── Arabic ──────────────────────────────────────────────────────────────────
    ContentSection {
        icon: "translate"
        title: Translation.tr("Arabic")
        enabled: page.speech.enabled

        EngineRow {
            ready: TextToSpeech.arabicReady
            percent: TextToSpeech.percent("phonon")
            readyText: Translation.tr("Phonon is installed: Arabic is spoken on this machine.")
            missingText: page.setup.phononRuntime === false
                ? Translation.tr("The Phonon runtime is missing. Download installs it with the model.")
                : page.setup.hfToken === false
                    ? Translation.tr("The Arabic model needs a Hugging Face sign-in and accepting its terms (gradium/phonon-40m-ar). Run “hf auth login”, accept the terms on its page, then download.")
                    : Translation.tr("Phonon is not installed, so Arabic is spoken by the cloud voice if you allow it, and otherwise not at all.")
            failedText: String((page.setup.failed ?? {}).phonon ?? "")
            buttonText: Translation.tr("Download (75 MB)")
            onDownload: TextToSpeech.download("phonon")
        }
        StyledComboBox {
            buttonIcon: "memory"
            textRole: "name"
            readonly property var options: [
                {value: "phonon", name: Translation.tr("Phonon · on this machine")},
                {value: "edge", name: Translation.tr("Edge · cloud voice (sends text to Microsoft)")},
                {value: "off", name: Translation.tr("Do not speak Arabic")}
            ]
            model: options
            currentIndex: Math.max(0, options.findIndex(item => item.value === String(page.speech.arabicEngine)))
            onActivated: index => Config.options.speech.arabicEngine = options[index].value
        }

        StyledText {
            visible: page.speech.arabicEngine === "phonon"
            text: Translation.tr("Voice")
            color: Appearance.colors.colSubtext
            font.pixelSize: Appearance.font.pixelSize.smaller
        }
        Repeater {
            model: page.speech.arabicEngine === "phonon"
                ? [{name: "default", description: Translation.tr("The model's own voice."), cached: true}].concat(TextToSpeech.arabicVoices)
                : []
            delegate: RowLayout {
                id: voiceRow
                required property var modelData
                readonly property bool chosen: String(page.speech.arabicVoice) === modelData.name
                Layout.fillWidth: true
                spacing: 6
                RippleButton {
                    Layout.fillWidth: true
                    enabled: voiceRow.modelData.cached
                    implicitHeight: voiceText.implicitHeight + 16
                    onClicked: Config.options.speech.arabicVoice = voiceRow.modelData.name
                    contentItem: RowLayout {
                        spacing: 10
                        MaterialSymbol {
                            text: voiceRow.chosen ? "radio_button_checked" : "radio_button_unchecked"
                            iconSize: 20
                            color: voiceRow.chosen ? Appearance.colors.colPrimary : Appearance.colors.colSubtext
                        }
                        ColumnLayout {
                            id: voiceText
                            Layout.fillWidth: true
                            spacing: 0
                            StyledText {
                                text: voiceRow.modelData.name === "default" ? Translation.tr("Default") : voiceRow.modelData.name
                                color: Appearance.colors.colOnLayer1
                            }
                            StyledText {
                                Layout.fillWidth: true
                                text: voiceRow.modelData.cached ? voiceRow.modelData.description : Translation.tr("Not downloaded yet")
                                wrapMode: Text.WordWrap
                                color: Appearance.colors.colSubtext
                                font.pixelSize: Appearance.font.pixelSize.smaller
                            }
                        }
                    }
                }
                RippleButton {
                    enabled: voiceRow.modelData.cached && TextToSpeech.arabicReady
                    buttonText: page.playing("settings-ar-" + voiceRow.modelData.name) ? Translation.tr("Stop") : Translation.tr("Hear")
                    onClicked: page.hear(page.arabicSample, "settings-ar-" + voiceRow.modelData.name,
                                         {arabicEngine: "phonon", arabicVoice: voiceRow.modelData.name})
                }
            }
        }
        RippleButton {
            visible: page.speech.arabicEngine !== "phonon"
            Layout.alignment: Qt.AlignRight
            buttonText: page.playing("settings-ar") ? Translation.tr("Stop") : Translation.tr("Hear it")
            onClicked: page.hear(page.arabicSample, "settings-ar", {})
        }
        StyledText {
            Layout.fillWidth: true
            wrapMode: Text.WordWrap
            color: Appearance.colors.colSubtext
            font.pixelSize: Appearance.font.pixelSize.smaller
            text: Translation.tr("Phonon is licensed for non-commercial use. It reads standard Arabic; numbers, dates and times are read as written digits. Mixed text is spoken by whichever script dominates.")
        }
    }

    // ── Cloud voice ─────────────────────────────────────────────────────────────
    ContentSection {
        icon: "cloud"
        title: Translation.tr("Cloud voice")
        enabled: page.speech.enabled

        ConfigSwitch {
            buttonIcon: "cloud_upload"
            text: Translation.tr("Allow the cloud voice (Edge) when nothing local can speak")
            description: Translation.tr("Text in other scripts (Chinese, Russian, Hindi…) and the stand-in when a local voice is not installed. Sends the text to Microsoft.")
            checked: page.speech.cloud
            enabled: page.policyAllowsCloud
            onCheckedChanged: Config.options.speech.cloud = checked
        }
        StyledText {
            visible: !page.policyAllowsCloud
            Layout.fillWidth: true
            wrapMode: Text.WordWrap
            color: Appearance.colors.colSubtext
            font.pixelSize: Appearance.font.pixelSize.smaller
            text: Translation.tr("Remote AI is switched off or local-only in Settings > AI, so nothing is sent to the cloud voice.")
        }
    }

    // ── Memory ──────────────────────────────────────────────────────────────────
    ContentSection {
        icon: "memory"
        title: Translation.tr("Memory")
        enabled: page.speech.enabled

        ConfigSwitch {
            buttonIcon: "bolt"
            text: Translation.tr("Keep the English voice loaded")
            description: Translation.tr("About 440 MiB. Off loads it while the voice orb is showing or something is being read, and lets it go a minute and a half later; the first words then take a moment longer.")
            checked: page.speech.keepEnglishLoaded
            onCheckedChanged: Config.options.speech.keepEnglishLoaded = checked
        }
        ConfigSlider {
            buttonIcon: "timer"
            text: Translation.tr("Let the Arabic voice go after (seconds)")
            from: 30
            to: 900
            stepSize: 30
            usePercentTooltip: false
            value: page.speech.phononIdleSecs
            onValueChanged: Config.options.speech.phononIdleSecs = Math.round(value)
        }
        StyledText {
            Layout.fillWidth: true
            wrapMode: Text.WordWrap
            color: Appearance.colors.colSubtext
            font.pixelSize: Appearance.font.pixelSize.smaller
            text: Translation.tr("Phonon takes about 300 MiB and loads in a few seconds the first time it is needed. It is not loaded at all until something Arabic is spoken. A change here applies to the next time it loads.")
        }
    }

    // ── Screen reader ───────────────────────────────────────────────────────────
    // Orca reads what apps expose over AT-SPI and speaks through speech-dispatcher; the bridge points
    // speech-dispatcher at the same voices as everything above. The commands below cover what Orca cannot.
    property bool readerPackages: false
    property bool readerBridge: false
    property bool orcaRunning: false
    readonly property string readerDir: Quickshell.env("HOME") + "/.config/quickshell/ii/scripts/speech/reader"

    function readerRefresh() { readerProbe.running = true; }

    Process {
        id: readerProbe
        command: ["bash", "-c", "pacman -Q orca speech-dispatcher >/dev/null 2>&1 && echo pkg; grep -qs 'AddModule \"ii\"' \"$HOME/.config/speech-dispatcher/speechd.conf\" && echo bridge; pgrep -x orca >/dev/null && echo orca"]
        stdout: StdioCollector {
            onStreamFinished: {
                const lines = text.split("\n");
                page.readerPackages = lines.includes("pkg");
                page.readerBridge = lines.includes("bridge");
                page.orcaRunning = lines.includes("orca");
            }
        }
    }

    ContentSection {
        icon: "hearing"
        title: Translation.tr("Screen reader")
        enabled: page.speech.enabled

        RowLayout {
            Layout.fillWidth: true
            spacing: 10
            MaterialSymbol {
                Layout.alignment: Qt.AlignTop
                text: page.readerPackages && page.readerBridge ? "check_circle" : "warning"
                iconSize: 20
                color: page.readerPackages && page.readerBridge ? Appearance.colors.colPrimary : Appearance.colors.colError
            }
            StyledText {
                Layout.fillWidth: true
                wrapMode: Text.WordWrap
                text: !page.readerPackages ? Translation.tr("Orca and speech-dispatcher are not installed. Install the orca and speech-dispatcher packages, then come back.")
                    : !page.readerBridge ? Translation.tr("Orca is installed, but it does not use these voices yet.")
                    : Translation.tr("Orca and other apps that speak through speech-dispatcher use the voices above.")
            }
        }
        RowLayout {
            Layout.fillWidth: true
            spacing: 8
            RippleButton {
                visible: page.readerPackages && !page.readerBridge
                buttonText: Translation.tr("Use these voices")
                onClicked: { Quickshell.execDetached([page.readerDir + "/install.sh"]); readerRecheck.restart(); }
            }
            RippleButton {
                visible: page.readerPackages && page.readerBridge
                buttonText: page.orcaRunning ? Translation.tr("Stop Orca") : Translation.tr("Start Orca")
                onClicked: {
                    if (page.orcaRunning) Quickshell.execDetached(["pkill", "-x", "orca"]);
                    else Quickshell.execDetached(["orca"]);
                    readerRecheck.restart();
                }
            }
        }
        Timer { id: readerRecheck; interval: 1500; onTriggered: page.readerRefresh() }

        StyledText {
            Layout.fillWidth: true
            wrapMode: Text.WordWrap
            color: Appearance.colors.colSubtext
            font.pixelSize: Appearance.font.pixelSize.smaller
            text: Translation.tr("For text Orca cannot see, bind these to keys: qs -c ii ipc call speech readSelection (what is highlighted), readClipboard, readWindow (reads the focused window by OCR), readRegion (OCR of an area you drag) and stop. Pressing a read key again while it speaks stops it.")
        }
        StyledText {
            Layout.fillWidth: true
            wrapMode: Text.WordWrap
            color: Appearance.colors.colSubtext
            font.pixelSize: Appearance.font.pixelSize.smaller
            text: Translation.tr("Reading speed follows the speed setting above, up to 2x. Arabic has no speed control. Apps need accessibility turned on to be readable: Firefox and GTK and Qt apps are, Chromium and Electron apps need --force-renderer-accessibility.")
        }
    }
}
