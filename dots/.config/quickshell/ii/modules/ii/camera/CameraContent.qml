pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Layouts
import QtMultimedia
import Quickshell
import Quickshell.Io
import Quickshell.Widgets

import qs
import qs.services
import qs.modules.common
import qs.modules.common.widgets

/**
 * A webcam viewfinder with photo and video capture. The picture fills the window and the
 * controls float on it. The camera is only active while this view exists, so closing the
 * window releases the device. Photos go to ~/Pictures/Camera, videos to ~/Videos/Camera.
 */
FocusScope {
    id: root

    signal closeRequested()

    readonly property string home: String(Quickshell.env("HOME") || "")
    readonly property string photoDir: root.home + "/Pictures/Camera"
    readonly property string videoDir: root.home + "/Videos/Camera"

    // Choices that are kept between openings
    readonly property var prefs: Persistent.states.camera
    readonly property bool videoMode: root.prefs.videoMode
    /// Flipped left to right, like a mirror
    readonly property bool mirror: root.prefs.mirror
    /// Flipped top to bottom, for a camera mounted the other way up
    readonly property bool upsideDown: root.prefs.upsideDown
    readonly property int timerSeconds: root.prefs.timer       // 0, 3, 5 or 10
    readonly property bool micOn: root.prefs.microphone
    /// 1080p, or 720p for roughly half the processor time
    readonly property bool fullHd: root.prefs.fullHd
    onFullHdChanged: root.pickFormat()
    property int countdown: 0
    property string lastPath: ""
    property string notice: ""
    /// The ffmpeg filter that makes the current photo or video match what was on screen
    property string shotFilter: ""
    /// The newest photo or video, for the thumbnail beside the shutter
    property string latest: ""
    readonly property bool latestIsVideo: root.latest.endsWith(".mp4")

    readonly property var devices: mediaDevices.videoInputs
    readonly property bool hasCamera: root.devices.length > 0
    readonly property int deviceIndex: {
        for (let i = 0; i < root.devices.length; i++)
            if (root.devices[i].description === root.prefs.device)
                return i;
        return 0;
    }
    readonly property var device: root.hasCamera ? root.devices[root.deviceIndex] : mediaDevices.defaultVideoInput
    /// "ACER FHD: ACER FHD" is one name said twice
    readonly property string deviceName: root.hasCamera ? String(root.device.description).split(":")[0].replace(/ (User|World|Front|Back) Facing$/i, "").trim() : ""
    /// The phone as a webcam is the one source with two lenses to turn between
    readonly property bool onPhone: PhoneCameraService.running && /ii tools|droidcam/i.test(root.deviceName)
    property string cameraProblem: ""
    readonly property bool recording: recorder.recorderState === MediaRecorder.RecordingState
    property int recordSeconds: 0

    focus: true

    function setMode(video: bool): void {
        if (root.recording)
            return;
        root.cancelCountdown();
        root.prefs.videoMode = video;
    }

    function toggleMirror(): void {
        if (!root.recording)
            root.prefs.mirror = !root.mirror;
    }

    function toggleUpsideDown(): void {
        if (!root.recording)
            root.prefs.upsideDown = !root.upsideDown;
    }

    function nextCamera(): void {
        if (root.recording || root.devices.length < 2)
            return;
        root.cancelCountdown();
        root.prefs.device = root.devices[(root.deviceIndex + 1) % root.devices.length].description;
    }

    function cycleTimer(): void {
        const steps = [0, 3, 5, 10];
        root.prefs.timer = steps[(steps.indexOf(root.timerSeconds) + 1) % steps.length];
    }

    function cancelCountdown(): void {
        tick.stop();
        root.countdown = 0;
    }

    function flipFilter(): string {
        return [root.mirror ? "hflip" : "", root.upsideDown ? "vflip" : ""].filter(f => f !== "").join(",");
    }

    /// Qt opens many webcams in a small default format: take the largest one that is still smooth,
    /// up to the chosen quality.
    function pickFormat(): void {
        let best = null;
        const score = f => f.resolution.width * f.resolution.height * 1000 + f.maxFrameRate;
        for (const f of camera.cameraDevice.videoFormats ?? []) {
            if (f.maxFrameRate < 24 || f.resolution.width > (root.fullHd ? 1920 : 1280))
                continue;
            if (!best || score(f) > score(best))
                best = f;
        }
        if (best)
            camera.cameraFormat = best;
    }

    function stamp(): string {
        return Qt.formatDateTime(new Date(), "yyyy-MM-dd_HH-mm-ss");
    }

    function say(text: string): void {
        root.notice = text;
        noticeTimer.restart();
    }

    function shoot(): void {
        if (root.videoMode) {
            root.toggleRecording();
            return;
        }
        if (!root.hasCamera)
            return;
        if (root.countdown > 0) {
            root.cancelCountdown();
            return;
        }
        if (root.timerSeconds > 0) {
            root.countdown = root.timerSeconds;
            tick.restart();
        } else {
            root.capturePhoto();
        }
    }

    function capturePhoto(): void {
        mkdir.command = ["mkdir", "-p", root.photoDir];
        mkdir.next = () => {
            const path = root.photoDir + "/IMG_" + root.stamp() + ".jpg";
            root.lastPath = path;
            root.shotFilter = root.flipFilter();
            capture.captureToFile(path);
        };
        mkdir.running = true;
    }

    function toggleRecording(): void {
        if (root.recording) {
            recorder.stop();
            return;
        }
        mkdir.command = ["mkdir", "-p", root.videoDir];
        mkdir.next = () => {
            root.lastPath = root.videoDir + "/VID_" + root.stamp() + ".mp4";
            root.shotFilter = root.flipFilter();
            recorder.outputLocation = "file://" + root.lastPath;
            recorder.record();
        };
        mkdir.running = true;
    }

    /// The viewfinder is flipped in the scene graph, so the file comes out unflipped: flip
    /// the saved file too, so that it matches what was on screen.
    property var flipQueue: []

    function noteSaved(path: string): void {
        // Drop and re-set the source: a mirrored file is rewritten under the same name
        root.latest = "";
        Qt.callLater(() => root.latest = path);
    }

    function saved(path: string, filter: string): void {
        if (filter !== "") {
            root.flipQueue = root.flipQueue.concat([{ path: path, filter: filter }]);
            root.flipNext();
        } else {
            root.noteSaved(path);
            root.say(Translation.tr("Saved ") + path.split("/").pop());
        }
    }

    function openLatest(): void {
        if (root.latest === "")
            return;
        if (root.latestIsVideo)
            Quickshell.execDetached(["xdg-open", root.latest]);
        else
            GlobalStates.openGalleryApp("", root.latest);
    }

    function flipNext(): void {
        if (flip.running || root.flipQueue.length === 0)
            return;
        const path = root.flipQueue[0].path;
        const filter = root.flipQueue[0].filter;
        root.flipQueue = root.flipQueue.slice(1);
        const ext = path.slice(path.lastIndexOf("."));
        const tmp = path + ".flip" + ext;
        flip.path = path;
        flip.command = ["sh", "-c", 'ffmpeg -y -loglevel error -i "$1" -vf "$3" -q:v 2 -c:a copy "$2" && mv "$2" "$1"', "sh", path, tmp, filter];
        root.say(Translation.tr("Flipping…"));
        flip.running = true;
    }

    Process {
        id: flip
        property string path: ""
        onExited: code => {
            if (code === 0)
                root.noteSaved(flip.path);
            root.say(code === 0 ? Translation.tr("Saved ") + flip.path.split("/").pop() : Translation.tr("Could not flip the file"));
            root.flipNext();
        }
    }

    // Whatever was taken last time, so the thumbnail is there from the start
    Process {
        id: newest
        command: ["sh", "-c", 'ls -t "$1"/*.jpg "$2"/*.mp4 2>/dev/null | head -1', "sh", root.photoDir, root.videoDir]
        running: true
        stdout: StdioCollector {
            waitForEnd: true
            onStreamFinished: if (root.latest === "" && text.trim() !== "") root.latest = text.trim()
        }
    }

    Process {
        id: mkdir
        property var next: null
        onExited: if (mkdir.next) mkdir.next()
    }

    MediaDevices {
        id: mediaDevices
    }

    AudioInput {
        id: microphone
    }

    CaptureSession {
        // The microphone is only taken while videos are being made with sound
        audioInput: root.videoMode && root.micOn ? microphone : null
        camera: Camera {
            id: camera
            active: true
            cameraDevice: root.device
            onCameraDeviceChanged: {
                root.cameraProblem = "";
                root.pickFormat();
            }
            Component.onCompleted: root.pickFormat()
            onErrorOccurred: (error, msg) => root.cameraProblem = msg
        }
        imageCapture: ImageCapture {
            id: capture
            quality: ImageCapture.VeryHighQuality
            onImageSaved: (id, path) => {
                shutterFlash.restart();
                root.saved(path, root.shotFilter);
            }
            onErrorOccurred: (id, error, msg) => root.say(msg)
        }
        recorder: MediaRecorder {
            id: recorder
            quality: MediaRecorder.HighQuality
            onRecorderStateChanged: {
                if (recorderState === MediaRecorder.RecordingState) {
                    root.recordSeconds = 0;
                    recClock.start();
                } else {
                    recClock.stop();
                    if (root.lastPath !== "")
                        root.saved(root.lastPath, root.shotFilter);
                }
            }
            onErrorOccurred: (error, msg) => root.say(msg)
        }
        videoOutput: viewfinder
    }

    Timer {
        id: tick
        interval: 1000
        repeat: true
        onTriggered: {
            root.countdown -= 1;
            if (root.countdown <= 0) {
                tick.stop();
                root.capturePhoto();
            }
        }
    }

    Timer {
        id: recClock
        interval: 1000
        repeat: true
        onTriggered: root.recordSeconds += 1
    }

    Timer {
        id: noticeTimer
        interval: 3500
        onTriggered: root.notice = ""
    }

    Component.onDestruction: if (root.recording) recorder.stop()

    Keys.onPressed: event => {
        if (event.key === Qt.Key_Escape && root.countdown > 0) {
            root.cancelCountdown();
            event.accepted = true;
        } else if (event.key === Qt.Key_Escape || ((event.modifiers & Qt.ControlModifier) && (event.key === Qt.Key_W || event.key === Qt.Key_Q))) {
            root.closeRequested();
            event.accepted = true;
        } else if (event.key === Qt.Key_Space || event.key === Qt.Key_Return) {
            root.shoot();
            event.accepted = true;
        } else if (event.key === Qt.Key_M) {
            root.toggleMirror();
            event.accepted = true;
        } else if (event.key === Qt.Key_F) {
            root.toggleUpsideDown();
            event.accepted = true;
        } else if (event.key === Qt.Key_C) {
            root.nextCamera();
            event.accepted = true;
        } else if (event.key === Qt.Key_V) {
            root.setMode(!root.videoMode);
            event.accepted = true;
        }
    }

    // ── the picture ──
    Rectangle {
        anchors.fill: parent
        color: "black"
    }

    VideoOutput {
        id: viewfinder
        anchors.fill: parent
        fillMode: VideoOutput.PreserveAspectFit
        transform: Scale {
            origin.x: viewfinder.width / 2
            origin.y: viewfinder.height / 2
            xScale: root.mirror ? -1 : 1
            yScale: root.upsideDown ? -1 : 1
        }
    }

    // shade behind the controls, so white stays readable over a bright picture
    Rectangle {
        anchors { top: parent.top; left: parent.left; right: parent.right }
        height: 96
        gradient: Gradient {
            GradientStop { position: 0; color: Qt.rgba(0, 0, 0, 0.45) }
            GradientStop { position: 1; color: "transparent" }
        }
    }
    Rectangle {
        anchors { bottom: parent.bottom; left: parent.left; right: parent.right }
        height: 200
        gradient: Gradient {
            GradientStop { position: 0; color: "transparent" }
            GradientStop { position: 1; color: Qt.rgba(0, 0, 0, 0.65) }
        }
    }

    Column {
        anchors.centerIn: parent
        visible: !root.hasCamera || root.cameraProblem !== ""
        spacing: 10
        MaterialSymbol {
            anchors.horizontalCenter: parent.horizontalCenter
            text: "videocam_off"
            iconSize: 56
            color: "white"
        }
        StyledText {
            anchors.horizontalCenter: parent.horizontalCenter
            text: root.hasCamera ? Translation.tr("The camera could not be started") : Translation.tr("No camera found")
            color: "white"
            font.pixelSize: 18
            font.weight: Font.DemiBold
        }
        StyledText {
            width: Math.min(implicitWidth, root.width - 64)
            anchors.horizontalCenter: parent.horizontalCenter
            horizontalAlignment: Text.AlignHCenter
            wrapMode: Text.Wrap
            text: root.hasCamera ? root.cameraProblem : Translation.tr("Plug in a webcam")
            color: "white"
            opacity: 0.75
        }
    }

    // ── top: which camera, and the settings ──
    RowLayout {
        anchors { top: parent.top; left: parent.left; right: parent.right; margins: 14 }
        spacing: 8

        CameraOverlayButton {
            visible: root.hasCamera && !root.recording
            symbol: "videocam"
            label: root.deviceName.length > 22 ? root.deviceName.slice(0, 21) + "…" : root.deviceName
            tooltip: root.devices.length > 1 ? Translation.tr("Switch camera") : ""
            size: 40
            iconSize: 20
            clickable: root.devices.length > 1
            onClicked: root.nextCamera()
        }

        // recording time
        Rectangle {
            visible: root.recording
            radius: height / 2
            color: "#d93a3f"
            implicitHeight: 40
            implicitWidth: badgeRow.implicitWidth + 28
            Row {
                id: badgeRow
                anchors.centerIn: parent
                spacing: 8
                Rectangle { width: 9; height: 9; radius: 4.5; color: "white"; anchors.verticalCenter: parent.verticalCenter }
                StyledText {
                    anchors.verticalCenter: parent.verticalCenter
                    color: "white"
                    font.weight: Font.DemiBold
                    font.features: ({ "tnum": 1 })
                    text: String(Math.floor(root.recordSeconds / 60)).padStart(2, "0") + ":" + String(root.recordSeconds % 60).padStart(2, "0")
                }
            }
        }

        Item { Layout.fillWidth: true }

        CameraOverlayButton {
            visible: root.hasCamera && !root.recording
            label: root.fullHd ? "1080p" : "720p"
            tooltip: root.fullHd ? Translation.tr("Use 720p, which is lighter on the processor") : Translation.tr("Use 1080p")
            size: 40
            onClicked: root.prefs.fullHd = !root.fullHd
        }
        CameraOverlayButton {
            visible: !root.videoMode
            symbol: root.timerSeconds > 0 ? "timer" : "timer_off"
            label: root.timerSeconds > 0 ? Translation.tr("%1 s").arg(root.timerSeconds) : ""
            toggled: root.timerSeconds > 0
            tooltip: Translation.tr("Timer")
            size: 40
            iconSize: 20
            onClicked: root.cycleTimer()
        }
        CameraOverlayButton {
            visible: root.videoMode
            enabled: !root.recording
            symbol: root.micOn ? "mic" : "mic_off"
            tooltip: root.micOn ? Translation.tr("Record without sound") : Translation.tr("Record with sound")
            size: 40
            iconSize: 20
            onClicked: root.prefs.microphone = !root.micOn
        }
        CameraOverlayButton {
            symbol: "folder_open"
            tooltip: Translation.tr("Open folder")
            size: 40
            iconSize: 20
            onClicked: Quickshell.execDetached(["xdg-open", root.videoMode ? root.videoDir : root.photoDir])
        }
        CameraOverlayButton {
            symbol: "close"
            tooltip: Translation.tr("Close")
            size: 40
            iconSize: 20
            onClicked: root.closeRequested()
        }
    }

    // countdown
    Rectangle {
        visible: root.countdown > 0
        anchors.centerIn: parent
        width: 150
        height: 150
        radius: 75
        color: Qt.rgba(0, 0, 0, 0.5)
        StyledText {
            anchors.centerIn: parent
            text: root.countdown
            color: "white"
            font.pixelSize: 76
            font.weight: Font.Bold
        }
    }

    // notice
    Rectangle {
        visible: root.notice !== ""
        anchors { bottom: modeSwitch.top; horizontalCenter: parent.horizontalCenter; bottomMargin: 12 }
        radius: height / 2
        color: Qt.rgba(0, 0, 0, 0.7)
        implicitHeight: 32
        implicitWidth: Math.min(noticeText.implicitWidth + 28, root.width - 28)
        StyledText {
            id: noticeText
            anchors.centerIn: parent
            width: parent.width - 28
            horizontalAlignment: Text.AlignHCenter
            elide: Text.ElideMiddle
            text: root.notice
            color: "white"
        }
    }

    // ── photo or video ──
    Rectangle {
        id: modeSwitch
        anchors { bottom: shutter.top; horizontalCenter: parent.horizontalCenter; bottomMargin: 14 }
        visible: !root.recording
        radius: height / 2
        color: Qt.rgba(0, 0, 0, 0.5)
        implicitHeight: 44
        implicitWidth: modes.implicitWidth + 8
        Row {
            id: modes
            anchors.centerIn: parent
            spacing: 2
            CameraOverlayButton {
                label: Translation.tr("Photo")
                toggled: !root.videoMode
                colFill: "transparent"
                size: 36
                onClicked: root.setMode(false)
            }
            CameraOverlayButton {
                label: Translation.tr("Video")
                toggled: root.videoMode
                colFill: "transparent"
                size: 36
                onClicked: root.setMode(true)
            }
        }
    }

    // ── shutter ──
    Rectangle {
        id: shutter
        anchors { bottom: parent.bottom; horizontalCenter: parent.horizontalCenter; bottomMargin: 18 }
        width: 78
        height: 78
        radius: 39
        color: Qt.rgba(1, 1, 1, shutterArea.containsMouse ? 0.42 : 0.28)
        opacity: root.hasCamera ? 1 : 0.4
        scale: shutterArea.pressed ? 0.93 : 1
        Behavior on scale { NumberAnimation { duration: Appearance.dur(90) } }

        Rectangle {
            anchors.centerIn: parent
            width: root.recording ? 30 : 62
            height: width
            radius: root.recording ? 8 : width / 2
            color: root.videoMode ? "#e5484d" : "white"
            Behavior on width { NumberAnimation { duration: Appearance.dur(140); easing.type: Easing.OutCubic } }
            Behavior on radius { NumberAnimation { duration: Appearance.dur(140) } }
        }
        MouseArea {
            id: shutterArea
            anchors.fill: parent
            enabled: root.hasCamera
            hoverEnabled: true
            cursorShape: Qt.PointingHandCursor
            onClicked: root.shoot()
        }
    }

    // the last shot: opens in the viewer (a video in the player)
    ClippingRectangle {
        id: thumb
        anchors { left: parent.left; leftMargin: 22; verticalCenter: shutter.verticalCenter }
        width: 56
        height: 56
        radius: 18
        color: Qt.rgba(0, 0, 0, 0.5)
        visible: root.latest !== ""

        Image {
            anchors.fill: parent
            visible: !root.latestIsVideo
            source: root.latest !== "" && !root.latestIsVideo ? "file://" + root.latest : ""
            sourceSize: Qt.size(112, 112)
            fillMode: Image.PreserveAspectCrop
            autoTransform: true
            asynchronous: true
            cache: false
        }
        MaterialSymbol {
            anchors.centerIn: parent
            visible: root.latestIsVideo
            text: "play_circle"
            fill: 1
            iconSize: 30
            color: "white"
        }
        Rectangle {
            anchors.fill: parent
            color: "white"
            opacity: thumbArea.containsMouse ? 0.18 : 0
        }
        MouseArea {
            id: thumbArea
            anchors.fill: parent
            hoverEnabled: true
            cursorShape: Qt.PointingHandCursor
            onClicked: root.openLatest()
        }
        StyledToolTip {
            text: root.latestIsVideo ? Translation.tr("Play the last video") : Translation.tr("Open the last photo")
            extraVisibleCondition: thumbArea.containsMouse
            requireOverlay: false
        }
    }

    // ── flipping the picture, and turning to another camera ──
    Row {
        anchors { right: parent.right; rightMargin: 18; verticalCenter: shutter.verticalCenter }
        spacing: 10

        CameraOverlayButton {
            symbol: "flip"
            caption: Translation.tr("Mirror")
            toggled: root.mirror
            enabled: !root.recording
            tooltip: Translation.tr("Flip left to right (M)")
            onClicked: root.toggleMirror()
        }
        CameraOverlayButton {
            symbol: "swap_vert"
            caption: Translation.tr("Flip")
            toggled: root.upsideDown
            enabled: !root.recording
            tooltip: Translation.tr("Flip upside down (F)")
            onClicked: root.toggleUpsideDown()
        }
        CameraOverlayButton {
            visible: root.devices.length > 1
            symbol: "cameraswitch"
            caption: Translation.tr("Camera")
            enabled: !root.recording
            tooltip: Translation.tr("Switch camera (C)")
            onClicked: root.nextCamera()
        }
        CameraOverlayButton {
            visible: root.onPhone
            symbol: "flip_camera_android"
            caption: Translation.tr("Lens")
            enabled: !root.recording
            tooltip: Translation.tr("Front or back camera of the phone")
            onClicked: PhoneCameraService.flipCamera()
        }
    }

    Rectangle {
        anchors.fill: parent
        color: "white"
        opacity: 0
        SequentialAnimation on opacity {
            id: shutterFlash
            running: false
            NumberAnimation { to: 0.85; duration: Appearance.dur(40) }
            NumberAnimation { to: 0; duration: Appearance.dur(260) }
        }
    }
}
