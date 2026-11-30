import QtQuick
import QtQuick.Layouts
import Qt5Compat.GraphicalEffects
import qs.modules.common
import qs.modules.common.widgets
import qs.services

Item {
    id: root
    Layout.fillHeight: true
    Layout.preferredWidth: 252

    property string activeTab
    property real spacing: 8
    // Which row of a group is held down, so its neighbours can round toward it
    property string pressedTab: ""

    function isHot(entry): bool {
        return !!entry && (root.activeTab === entry.tab || root.pressedTab === entry.tab);
    }

    // Build the nav button list dynamically
    property var _navButtons: {
        var list = EmailService.navOrder;
        var visibilityMap = {
            "all_inboxes": EmailService.enableAllInboxes,
            "inbox": true,
            "spam": EmailService.enableSpam,
            "sent": EmailService.enableSent,
            "trash": EmailService.enableTrash,
            "starred": EmailService.enableStarred,
            "important": EmailService.enableImportant,
            "purchases": EmailService.enablePurchases
        };
        return list.filter(item => visibilityMap[item.tab] !== false);
    }

    // Build the labels list
    property var _labelButtons: {
        var arr = EmailService.enabledLabels;
        var list = [];
        for (var i = 0; i < EmailService.labels.count; i++) {
            var lbl = EmailService.labels.get(i);
            if (lbl && arr.includes(lbl.id)) {
                list.push({
                    id: lbl.id,
                    name: lbl.name,
                    unread: lbl.messagesUnread
                });
            }
        }
        return list;
    }

    ColumnLayout {
        anchors.fill: parent
        spacing: 0

        Item {
            Layout.fillWidth: true
            implicitHeight: 64

            HoverHandler { id: brandHover }

            RowLayout {
                anchors.fill: parent
                anchors.leftMargin: 4
                anchors.rightMargin: 4
                spacing: 10

                MaterialShapeWrappedMaterialSymbol {
                    shape: brandHover.hovered ? MaterialShape.Shape.Sunny : MaterialShape.Shape.Cookie9Sided
                    text: "mail"
                    iconSize: 22
                    fill: 1
                    padding: 11
                    color: Appearance.colors.colPrimary
                    colSymbol: Appearance.colors.colOnPrimary
                }

                StyledText {
                    Layout.fillWidth: true
                    text: Translation.tr("Email")
                    elide: Text.ElideRight
                    font.family: Appearance.font.family.title
                    font.pixelSize: 22
                    font.variableAxes: ({ "wght": 740, "wdth": 100, "ROND": 100 })
                    color: Appearance.colors.colOnSurface
                }
            }
        }

        RippleButtonWithIcon {
            id: composeBtn
            Layout.fillWidth: true
            implicitHeight: 52
            Layout.topMargin: 4
            buttonRadius: Appearance.rounding.full
            toggled: root.activeTab === "compose"
            colBackground: Appearance.colors.colSecondaryContainer
            colBackgroundHover: Appearance.colors.colSecondaryContainerHover
            colRipple: Appearance.colors.colPrimaryActive
            colBackgroundToggled: Appearance.colors.colPrimary
            colBackgroundToggledHover: Appearance.colors.colPrimaryHover
            colRippleToggled: Appearance.colors.colPrimaryActive

            contentItem: Item {
                anchors.fill: parent
                RowLayout {
                    anchors.centerIn: parent
                    spacing: 12
                    MaterialSymbol {
                        Layout.alignment: Qt.AlignVCenter
                        text: "edit"
                        iconSize: 20
                        fill: root.activeTab === "compose" ? 1 : 0
                        color: root.activeTab === "compose" ? Appearance.colors.colOnPrimary : Appearance.colors.colOnSurfaceVariant
                    }
                    StyledText {
                        Layout.alignment: Qt.AlignVCenter
                        text: Translation.tr("Compose")
                        font.pixelSize: 15
                        font.weight: Font.DemiBold
                        color: root.activeTab === "compose" ? Appearance.colors.colOnPrimary : Appearance.colors.colOnSurfaceVariant
                    }
                }
            }

            enabled: EmailService.authenticated
            opacity: enabled ? 1.0 : 0.5
            Behavior on opacity {
                animation: Appearance.animation.elementMoveFast.numberAnimation.createObject(this)
            }

            onClicked: {
                root.activeTab = "compose";
            }
        }

        StyledFlickable {
            id: navFlickable
            Layout.fillWidth: true
            Layout.fillHeight: true
            clip: true
            contentHeight: scrollContent.implicitHeight
            Layout.topMargin: 16

            ColumnLayout {
                id: scrollContent
                width: navFlickable.width
                spacing: 16

                // Navigation Button Group
                ColumnLayout {
                    id: navGroup
                    Layout.fillWidth: true
                    spacing: 3

                    Repeater {
                        model: root._navButtons
                        delegate: M3ERailItem {
                            required property var modelData
                            required property int index
                            Layout.fillWidth: true
                            enabled: EmailService.authenticated
                            opacity: enabled ? 1.0 : 0.5
                            current: root.activeTab === modelData.tab
                            onTriggered: {
                                if (root.activeTab === modelData.tab) {
                                    EmailService.syncLabel(modelData.tab, 0, false);
                                } else {
                                    root.activeTab = modelData.tab;
                                }
                            }
                            onDownChanged: root.pressedTab = down ? modelData.tab : ""

                            symbol: modelData.icon
                            label: modelData.label

                            badgeText: {
                                if (!EmailService.enableUnreadBadges)
                                    return "";
                                var count = 0;
                                if (modelData.tab === "all_inboxes") {
                                    for (let i = 0; i < EmailService.allInboxesMessages.count; i++) {
                                        if (EmailService.allInboxesMessages.get(i).unread)
                                            count++;
                                    }
                                } else if (modelData.tab === "inbox")
                                    count = EmailService.inboxUnreadCount;
                                else if (modelData.tab === "spam")
                                    count = EmailService.spamUnreadCount;
                                else if (modelData.tab === "sent")
                                    count = EmailService.sentUnreadCount;
                                else if (modelData.tab === "trash")
                                    count = EmailService.trashUnreadCount;
                                else if (modelData.tab === "starred")
                                    count = EmailService.starredUnreadCount;
                                else if (modelData.tab === "important")
                                    count = EmailService.importantUnreadCount;
                                else if (modelData.tab === "purchases")
                                    count = EmailService.purchasesUnreadCount;
                                return count > 0 ? count.toString() : "";
                            }

                            isFirst: index === 0
                            isLast: index === root._navButtons.length - 1
                            prevHot: root.isHot(root._navButtons[index - 1])
                            nextHot: root.isHot(root._navButtons[index + 1])
                        }
                    }
                }

                // Labels Group
                ColumnLayout {
                    id: labelsGroup
                    Layout.fillWidth: true
                    spacing: 3
                    visible: root._labelButtons.length > 0

                    Repeater {
                        model: root._labelButtons
                        delegate: M3ERailItem {
                            required property var modelData
                            required property int index
                            Layout.fillWidth: true
                            enabled: EmailService.authenticated
                            opacity: enabled ? 1.0 : 0.5
                            current: root.activeTab === "label_" + modelData.id
                            onTriggered: {
                                if (root.activeTab !== "label_" + modelData.id) {
                                    root.activeTab = "label_" + modelData.id;
                                }
                            }

                            symbol: "label"
                            label: modelData.name
                            badgeText: (EmailService.enableUnreadBadges && modelData.unread > 0) ? modelData.unread.toString() : ""

                            isFirst: index === 0
                            isLast: index === root._labelButtons.length - 1
                        }
                    }
                }
            }
        }

        ColumnLayout {
            Layout.fillWidth: true
            spacing: 8

            Rectangle {
                id: searchBox
                Layout.fillWidth: true
                Layout.preferredHeight: 52
                color: searchInput.activeFocus ? Appearance.m3colors.m3surfaceContainerHighest : Appearance.colors.colLayer1
                radius: Appearance.rounding.full

                Behavior on color {
                    animation: Appearance.animation.elementMoveFast.colorAnimation.createObject(searchBox)
                }

                Rectangle {
                    anchors.fill: parent
                    radius: parent.radius
                    color: Appearance.colors.colOnSurface
                    opacity: mouseAreaSearchInput.containsMouse ? 0.05 : 0
                    Behavior on opacity {
                        animation: Appearance.animation.elementMoveFast.numberAnimation.createObject(this)
                    }
                }

                MouseArea {
                    id: mouseAreaSearchInput
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: Qt.IBeamCursor
                    onClicked: searchInput.forceActiveFocus()
                }

                RowLayout {
                    anchors.fill: parent
                    anchors.leftMargin: 24
                    anchors.rightMargin: 8
                    spacing: 4

                    MaterialSymbol {
                        text: "search"
                        iconSize: Appearance.font.pixelSize.huge
                        color: Appearance.colors.colOnSurfaceVariant
                    }

                    TextInput {
                        id: searchInput
                        horizontalAlignment: LayoutMirroring.enabled ? TextInput.AlignLeft : undefined
                        Layout.fillWidth: true
                        font.family: Appearance.font.family.main
                        font.pixelSize: Appearance.font.pixelSize.normal
                        color: Appearance.colors.colOnSurface
                        clip: true
                        verticalAlignment: TextInput.AlignVCenter

                        StyledText {
                            width: parent.width
                            anchors.verticalCenter: parent.verticalCenter
                            text: Translation.tr("Search emails...")
                            font.pixelSize: Appearance.font.pixelSize.normal
                            color: Appearance.colors.colOnSurfaceVariant
                            visible: searchInput.text.length === 0 && !searchInput.activeFocus
                        }

                        Keys.onReturnPressed: {
                            if (searchInput.text.trim().length > 0) {
                                EmailService.searchMessages(searchInput.text);
                                root.activeTab = "search";
                            }
                        }
                    }

                    Rectangle {
                        id: searchActionBtn
                        Layout.preferredWidth: 40
                        Layout.preferredHeight: 40
                        radius: Appearance.rounding.full
                        color: Appearance.colors.colPrimary
                        visible: searchInput.text.length > 0

                        scale: {
                            if (searchInput.text.length === 0)
                                return 0;
                            return mouseAreaSearch.pressed ? 0.9 : mouseAreaSearch.containsMouse ? 1.05 : 1.0;
                        }

                        Behavior on scale {
                            animation: Appearance.animation.clickBounce.numberAnimation.createObject(searchActionBtn)
                        }
                        Behavior on color {
                            animation: Appearance.animation.elementMoveFast.colorAnimation.createObject(searchActionBtn)
                        }

                        MaterialSymbol {
                            anchors.centerIn: parent
                            text: "arrow_forward"
                            iconSize: Appearance.font.pixelSize.large
                            color: Appearance.colors.colOnPrimary
                        }

                        MouseArea {
                            id: mouseAreaSearch
                            anchors.fill: parent
                            hoverEnabled: true
                            cursorShape: parent.enabled ? Qt.PointingHandCursor : Qt.ArrowCursor
                            onClicked: {
                                if (searchInput.text.trim().length > 0) {
                                    EmailService.searchMessages(searchInput.text);
                                    root.activeTab = "search";
                                }
                            }
                        }
                    }
                }
            }

            M3ERailItem {
                Layout.fillWidth: true
                symbol: "settings"
                label: Translation.tr("Settings")
                current: root.activeTab === "settings"
                isFirst: true
                isLast: true
                enabled: EmailService.authenticated
                opacity: enabled ? 1.0 : 0.5
                onTriggered: root.activeTab = "settings"
            }
        }
    }
}
