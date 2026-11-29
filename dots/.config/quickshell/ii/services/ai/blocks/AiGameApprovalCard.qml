import QtQuick
import QtQuick.Layouts
import qs.modules.common
import qs.modules.common.functions
import qs.modules.common.widgets
import qs.services

/**
 * Asks before a game tool runs, showing exactly what it would change. Used by both kinds of
 * chat: a model's own tool call, and a CLI agent waiting on its permission request.
 */
Rectangle {
    id: root

    property var messageData: null
    property var card: null
    readonly property bool fromAgent: root.card?.kind === "opencodeShellApproval"
    readonly property string callId: String(root.card?.callId ?? "")
    readonly property string tool: String(root.card?.data?.tool ?? "")
    readonly property var input: root.card?.data?.input ?? ({})
    readonly property var about: Ai.gamesIntegration.describe(root.tool, root.input, Ai.gamesIntegration.previews[root.callId] ?? null)

    function answer(allow: bool): void {
        if (root.fromAgent) {
            if (allow)
                Ai.approveShellTool(root.messageData, root.callId);
            else
                Ai.rejectShellTool(root.messageData, root.callId);
        } else {
            Ai.answerGameTool(root.messageData, root.callId, allow);
        }
    }

    function load(): void {
        if (root.callId.length > 0 && root.tool.length > 0)
            Ai.gamesIntegration.ensurePreview(root.callId, root.tool, root.input);
    }
    Component.onCompleted: root.load()
    onCallIdChanged: root.load()

    implicitHeight: content.implicitHeight + Appearance.rounding.normal
    radius: Appearance.rounding.normal
    color: Appearance.colors.colSecondaryContainer

    ColumnLayout {
        id: content
        anchors.fill: parent
        anchors.margins: Appearance.rounding.unsharpenmore
        spacing: Appearance.rounding.unsharpenmore

        RowLayout {
            Layout.fillWidth: true
            spacing: Appearance.rounding.unsharpenmore

            MaterialSymbol {
                Layout.alignment: Qt.AlignTop
                text: "sports_esports"
                iconSize: Appearance.font.pixelSize.larger
                color: Appearance.m3colors.m3onSecondaryContainer
            }

            ColumnLayout {
                Layout.fillWidth: true
                spacing: 0

                StyledText {
                    Layout.fillWidth: true
                    text: root.about.title
                    wrapMode: Text.Wrap
                    font.pixelSize: Appearance.font.pixelSize.small
                    font.weight: Font.DemiBold
                    color: Appearance.m3colors.m3onSecondaryContainer
                }

                StyledText {
                    Layout.fillWidth: true
                    visible: root.about.lines.length > 0
                    text: root.about.lines.join("\n")
                    // Values and reasons come from a model or a shared file
                    textFormat: Text.PlainText
                    wrapMode: Text.Wrap
                    font.pixelSize: Appearance.font.pixelSize.smaller
                    color: Appearance.m3colors.m3onSecondaryContainer
                }
            }
        }

        RowLayout {
            Layout.fillWidth: true
            spacing: Appearance.rounding.unsharpenmore

            Item { Layout.fillWidth: true }

            RippleButton {
                leftPadding: Appearance.rounding.small
                rightPadding: Appearance.rounding.small
                topPadding: Appearance.rounding.unsharpenmore / 2
                bottomPadding: Appearance.rounding.unsharpenmore / 2
                buttonRadius: Appearance.rounding.full
                colBackground: ColorUtils.transparentize(Appearance.colors.colLayer2, 1)
                colBackgroundHover: Appearance.colors.colLayer2Hover
                colRipple: Appearance.colors.colLayer2Active
                onClicked: root.answer(false)
                contentItem: StyledText {
                    text: Translation.tr("Deny")
                    font.pixelSize: Appearance.font.pixelSize.smaller
                    color: Appearance.m3colors.m3onSecondaryContainer
                }
            }

            RippleButton {
                // Nothing is allowed before what it does has been shown
                visible: root.about.ready && !root.about.blocked
                leftPadding: Appearance.rounding.small
                rightPadding: Appearance.rounding.small
                topPadding: Appearance.rounding.unsharpenmore / 2
                bottomPadding: Appearance.rounding.unsharpenmore / 2
                buttonRadius: Appearance.rounding.full
                colBackground: Appearance.colors.colPrimary
                colBackgroundHover: Appearance.colors.colPrimaryHover
                colRipple: Appearance.colors.colPrimaryActive
                onClicked: root.answer(true)
                contentItem: StyledText {
                    text: Translation.tr("Allow once")
                    font.pixelSize: Appearance.font.pixelSize.smaller
                    color: Appearance.m3colors.m3onPrimary
                }
            }
        }
    }
}
