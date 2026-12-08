pragma ComponentBehavior: Bound
pragma Singleton
import qs
import qs.modules.common
import qs.modules.common.utils
import qs.modules.common.functions
import qs.modules.common.widgets
import qs.services
import QtQuick
import QtQuick.Controls
import Qt.labs.synchronizer
import Quickshell

Singleton {
    id: root

    enum Action {
        Copy,
        Edit,
        Search,
        CharRecognition,
        Record,
        RecordWithSound,
        AskAI
    }

    property string imageSearchEngineBaseUrl: Config.options.search.imageSearch.imageSearchEngineBaseUrl
    property string fileUploadApiEndpoint: "https://litterbox.catbox.moe/resources/internals/api.php"
    readonly property string lensSearchScriptPath: FileUtils.trimFileProtocol(`${Directories.scriptPath}/images/lens-search.sh`)

    function tempPng(label: string): string {
        return Directories.screenshotTemp + "/snip-" + label + "-" + Date.now() + "-" + Math.random().toString(36).slice(2) + ".png";
    }

    function pngCommand(source: string, target: string, x: real, y: real, w: real, h: real): var {
        if (w <= 0 && h <= 0 && source.toLowerCase().endsWith(".png")) {
            return ["bash", "-c", 'umask 077; mkdir -p -- "$(dirname -- "$2")" && cp -- "$1" "$2"',
                "screenshot", source, target];
        }
        const crop = [Math.round(w), Math.round(h), Math.round(x), Math.round(y)];
        return ["bash", "-c", 'umask 077; mkdir -p -- "$(dirname -- "$2")" && if [ "$3" -gt 0 ] && [ "$4" -gt 0 ]; then magick "$1" -crop "${3}x${4}+${5}+${6}" +repage "png:$2"; else magick "$1" "png:$2"; fi',
            "screenshot", source, target, ...crop.map(String)];
    }

    function playShutterSound(action) {
        if (action === ScreenshotAction.Action.Record || action === ScreenshotAction.Action.RecordWithSound)
            return;
        SoundService.playEvent("screenshot", ["camera-shutter", "screen-capture"]);
    }

    /**
     * `aiPath`, when given, is where the AskAI crop is written. The chat used
     * to fish the shot back out of the clipboard, which meant waiting a guessed
     * number of milliseconds for cliphist to have noticed it; a file it was
     * told the name of needs no guessing.
     */
    function getCommand(x, y, width, height, screenshotPath, action, saveDir = "", aiPath = "", recordGeometry = null) {
        // Set command for action
        const rx = Math.round(x);
        const ry = Math.round(y);
        const rw = Math.round(width);
        const rh = Math.round(height);
        const cropBase = `magick ${StringUtils.shellSingleQuoteEscape(screenshotPath)} ` + `-crop ${rw}x${rh}+${rx}+${ry} +repage`;
        // Force PNG so clipboard/tesseract stay PNG even when grim writes ppm.
        const cropToStdout = `${cropBase} png:-`;
        const cropInPlace = `${cropBase} 'png:${StringUtils.shellSingleQuoteEscape(screenshotPath)}'`;
        const cleanup = (Config.options.regionSelector.enableOverlay ?? true) ? ":" : `rm '${StringUtils.shellSingleQuoteEscape(screenshotPath)}'`;
        // Screenshot crops use native pixels, while wf-recorder expects the
        // compositor's logical, global geometry. Callers provide that second
        // coordinate space explicitly for recording actions.
        const recordX = Math.round(recordGeometry ? recordGeometry.x : x);
        const recordY = Math.round(recordGeometry ? recordGeometry.y : y);
        const recordWidth = Math.round(recordGeometry ? recordGeometry.width : width);
        const recordHeight = Math.round(recordGeometry ? recordGeometry.height : height);
        // The toolbar's microphone toggle applies to a region recording too.
        const micArg = (Config.options.screenRecord.recordMic ?? false) ? " --mic" : "";
        const slurpRegion = `${recordX},${recordY} ${recordWidth}x${recordHeight}`;
        const uploadAndGetUrl = filePath => {
            return `curl -sS -F reqtype=fileupload -F time=1h -F 'fileToUpload=@${StringUtils.shellSingleQuoteEscape(filePath)};filename=image.png;type=image/png' '${root.fileUploadApiEndpoint}'`;
        };
        switch (action) {
        case ScreenshotAction.Action.Copy:
            const copyNotify = (!(Config.options.regionSelector.enableOverlay ?? true) && (Config.options.regionSelector.copyNotification ?? false))
                ? " && notify-send -i camera-photo -t 4000 'Screenshot copied' 'Copied to clipboard'"
                : "";
            // The preview card that follows a capture already shows it was saved.
            const savedNotify = (Config.options.regionSelector.enableOverlay ?? true)
                ? ""
                : `notify-send -i camera-photo -t 4000 'Screenshot saved' "Saved to: $savePath" && `;
            if (saveDir === "") {
                return ["bash", "-c", `${cropToStdout} | wl-copy${copyNotify} && ${cleanup}`];
            } else {
                const targetSaveDir = saveDir.replace(/^file:\/\//, "");
                return ["bash", "-c", `mkdir -p '${StringUtils.shellSingleQuoteEscape(targetSaveDir)}' && \
                        saveFileName="Screenshot_$(date '+%Y-%m-%d-%H-%M-%S').png" && \
                        savePath="${targetSaveDir}/$saveFileName" && \
                        ${cropToStdout} | tee >(wl-copy) > "$savePath" && \
                        ${savedNotify} \
                        ${cleanup}`];
            }
            break;
        case ScreenshotAction.Action.Edit: {
            const editPath = root.tempPng("edit");
            const escapedPath = StringUtils.shellSingleQuoteEscape(editPath);
            return ["bash", "-c", `umask 077; ${cropToStdout} > '${escapedPath}' && qs -c ii ipc call region editImage '${escapedPath}' true && ${cleanup}`];
        }
        case ScreenshotAction.Action.Search:
            if (root.imageSearchEngineBaseUrl.includes("lens.google.com")) {
                // uguu.se, the upload host for uploadbyurl, is gone (NXDOMAIN, 2026-12), so
                // Lens opened with no image. lens-search.sh has the browser post the crop to
                // Lens itself (a curl upload opens without the picture); no third-party host
                // sees the image. The crop is passed by path and deleted right after.
                const lensScript = StringUtils.shellSingleQuoteEscape(root.lensSearchScriptPath);
                return ["bash", "-c", `${cropInPlace} && bash '${lensScript}' '${StringUtils.shellSingleQuoteEscape(screenshotPath)}' `
                    + `|| notify-send -a 'Google Lens' 'Image search failed' 'Could not prepare the screenshot for Google Lens'; `
                    + `${cleanup}`];
            }
            return ["bash", "-c", `${cropInPlace} && xdg-open "${root.imageSearchEngineBaseUrl}$(${uploadAndGetUrl(screenshotPath)})" && ${cleanup}`];
            break;
        case ScreenshotAction.Action.AskAI:
            if (aiPath === "") {
                return ["bash", "-c", `${cropToStdout} | wl-copy && ${cleanup}`];
            }
            // The selected image goes to the draft as a private attachment.
            const quotedAiPath = `'${StringUtils.shellSingleQuoteEscape(aiPath)}'`;
            return ["bash", "-c", `umask 077; mkdir -p "$(dirname ${quotedAiPath})" && ${cropBase} ${quotedAiPath} && ${cleanup}`];
            break;
        case ScreenshotAction.Action.CharRecognition:
            return ["bash", "-c", `${cropInPlace} && tesseract '${StringUtils.shellSingleQuoteEscape(screenshotPath)}' stdout -l $(tesseract --list-langs | awk 'NR>1{print $1}' | tr '\\n' '+' | sed 's/\\+$/\\n/') | wl-copy && ${cleanup}`];
            break;
        case ScreenshotAction.Action.Record:
            return ["bash", "-c", `${Directories.recordScriptPath} --force-record --region '${slurpRegion}'${micArg}`];
            break;
        case ScreenshotAction.Action.RecordWithSound:
            return ["bash", "-c", `${Directories.recordScriptPath} --force-record --region '${slurpRegion}' --sound${micArg}`];
            break;
        default:
            console.warn("[Region Selector] Unknown snip action, skipping snip.");
            return;
        }
    }
}
