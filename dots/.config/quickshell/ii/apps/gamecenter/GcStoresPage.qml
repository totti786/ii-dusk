pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Layouts
import qs.services
import qs.modules.common
import qs.modules.common.widgets

/**
 * Epic, GOG and Amazon through legendary, gogdl and nile: install the tool, sign in in the
 * browser and paste the code back, sync the owned games. Steam needs nothing here.
 */
Item {
    id: root

    property var store
    property var status: root.store?.stores ?? ({})
    /// store -> {url, hint} while signing in
    property var pendingLogin: ({})
    property var busy: ({})

    function setBusy(s: string, on: bool): void {
        const b = Object.assign({}, root.busy);
        if (on)
            b[s] = true;
        else
            delete b[s];
        root.busy = b;
    }

    function refresh(): void {
        root.store.backend.request("stores", {}, { done: m => root.status = m.stores ?? {} });
    }

    function startLogin(s: string): void {
        root.setBusy(s, true);
        root.store.backend.request("store_login_start", { store: s }, {
            done: m => {
                root.setBusy(s, false);
                const p = Object.assign({}, root.pendingLogin);
                p[s] = m;
                root.pendingLogin = p;
            },
            error: e => {
                root.setBusy(s, false);
                root.store.toast(e, "error", "", null);
            }
        });
    }

    function finishLogin(s: string, code: string): void {
        root.setBusy(s, true);
        root.store.backend.request("store_login_finish", { store: s, code: code }, {
            done: m => {
                root.setBusy(s, false);
                const p = Object.assign({}, root.pendingLogin);
                delete p[s];
                root.pendingLogin = p;
                root.status = m.stores ?? root.status;
                if (m.warning)
                    root.store.toast(m.warning, "warning", "", null);
                else
                    root.store.toast(Translation.tr("Signed in. Your games are in the library."), "check_circle", Translation.tr("Show"), () => {
                        root.store.filter = s;
                        root.store.page = "library";
                    });
                root.store.reload();
            },
            error: e => {
                root.setBusy(s, false);
                root.store.toast(e, "error", "", null);
            }
        });
    }

    function sync(s: string): void {
        root.setBusy(s, true);
        root.store.backend.request("store_sync", { store: s }, {
            done: m => {
                root.setBusy(s, false);
                root.status = m.stores ?? root.status;
                root.store.toast(Translation.tr("%1 games").arg(m.count), "sync", "", null);
                root.store.reload();
            },
            error: e => {
                root.setBusy(s, false);
                root.store.toast(e, "error", "", null);
            }
        });
    }

    Component.onCompleted: root.refresh()

    Flickable {
        id: flick
        anchors.fill: parent
        contentHeight: col.implicitHeight + 60
        clip: true
        boundsBehavior: Flickable.StopAtBounds
        WheelScroll {}

        ColumnLayout {
            id: col
            x: 28
            y: 24
            width: flick.width - 56
            spacing: 20

            ColumnLayout {
                spacing: 4
                StyledText {
                    text: Translation.tr("Stores")
                    color: Appearance.colors.colOnLayer1
                    font.family: Appearance.font.family.title
                    font.pixelSize: 30
                    font.variableAxes: ({ "wght": 720, "ROND": 100 })
                }
                StyledText {
                    Layout.fillWidth: true
                    wrapMode: Text.Wrap
                    text: Translation.tr("Sign in once and the games you own show up in the library, ready to install. Steam games come from the Steam client.")
                    color: Appearance.colors.colSubtext
                }
            }

            // Steam
            GcCard {
                Layout.fillWidth: true
                title: "Steam"
                subtitle: root.store.steamInfo.root ? Translation.tr("Signed in as %1 · %2 games in your library").arg(root.store.steamInfo.user || "?").arg(root.store.counts.steam)
                    : Translation.tr("Steam is not set up on this computer")
                icon: "cloud"
                Flow {
                    Layout.fillWidth: true
                    spacing: 8
                    GcButton { kind: "surface"; iconName: "open_in_new"; label: Translation.tr("Open Steam"); onClicked: root.store.backend.request("steam_open", { what: "library" }, {}) }
                    GcButton { kind: "surface"; iconName: "tv"; label: "Big Picture"; onClicked: root.store.backend.request("steam_open", { what: "bigpicture" }, {}) }
                    GcButton { kind: "surface"; iconName: "download"; label: Translation.tr("Downloads"); onClicked: root.store.backend.request("steam_open", { what: "downloads" }, {}) }
                    GcButton { kind: "surface"; iconName: "storefront"; label: Translation.tr("Store"); onClicked: root.store.backend.request("steam_open", { what: "store" }, {}) }
                }
            }

            Repeater {
                model: [
                    { key: "epic", name: "Epic Games", icon: "storefront", tool: "legendary", toolId: "legendary" },
                    { key: "gog", name: "GOG", icon: "storefront", tool: "gogdl", toolId: "gogdl" },
                    { key: "amazon", name: "Amazon Games", icon: "storefront", tool: "nile", toolId: "nile" }
                ]
                delegate: GcCard {
                    id: storeCard
                    required property var modelData
                    readonly property var st: root.status[storeCard.modelData.key] ?? {}
                    readonly property var pending: root.pendingLogin[storeCard.modelData.key] ?? null
                    readonly property bool isBusy: root.busy[storeCard.modelData.key] === true

                    Layout.fillWidth: true
                    title: storeCard.modelData.name
                    icon: storeCard.modelData.icon
                    subtitle: !storeCard.st.toolInstalled ? Translation.tr("Needs %1 (from the AUR)").arg(storeCard.modelData.tool)
                        : storeCard.st.loggedIn ? Translation.tr("Signed in%1 · %2 games").arg(storeCard.st.user ? " " + Translation.tr("as %1").arg(storeCard.st.user) : "").arg(storeCard.st.owned)
                        : Translation.tr("Not signed in")

                    // No tool yet
                    GcButton {
                        visible: !storeCard.st.toolInstalled
                        kind: "filled"
                        iconName: "terminal"
                        label: Translation.tr("Install %1").arg(storeCard.modelData.tool)
                        onClicked: root.store.backend.request("install_tools", { tools: [storeCard.modelData.toolId] }, {
                            done: () => root.store.toast(Translation.tr("Finish the install in the terminal, then come back"), "terminal", Translation.tr("Refresh"), () => root.refresh()),
                            error: e => root.store.toast(e, "error", "", null)
                        })
                    }

                    // Signed out
                    RowLayout {
                        visible: storeCard.st.toolInstalled && !storeCard.st.loggedIn && storeCard.pending === null
                        spacing: 10
                        GcButton {
                            kind: "filled"
                            iconName: "login"
                            label: Translation.tr("Sign in")
                            busy: storeCard.isBusy
                            onClicked: root.startLogin(storeCard.modelData.key)
                        }
                    }

                    // Waiting for the code from the browser
                    ColumnLayout {
                        Layout.fillWidth: true
                        visible: storeCard.pending !== null
                        spacing: 10
                        StyledText {
                            Layout.fillWidth: true
                            wrapMode: Text.Wrap
                            text: storeCard.pending?.hint ?? ""
                            color: Appearance.colors.colOnLayer2
                        }
                        RowLayout {
                            Layout.fillWidth: true
                            spacing: 10
                            GcField {
                                id: codeField
                                Layout.fillWidth: true
                                placeholder: Translation.tr("Paste the code or the address here")
                                mono: true
                                onAccepted: root.finishLogin(storeCard.modelData.key, codeField.text)
                            }
                            GcButton {
                                kind: "filled"
                                iconName: "check"
                                label: Translation.tr("Finish")
                                implicitHeight: 46
                                busy: storeCard.isBusy
                                enabled: codeField.text.length > 0
                                onClicked: root.finishLogin(storeCard.modelData.key, codeField.text)
                            }
                        }
                        RowLayout {
                            spacing: 8
                            GcButton {
                                kind: "text"
                                iconName: "open_in_new"
                                label: Translation.tr("Open the sign-in page again")
                                onClicked: root.store.backend.request("open", { url: storeCard.pending.url }, {})
                            }
                            GcButton {
                                kind: "text"
                                label: Translation.tr("Cancel")
                                onClicked: {
                                    const p = Object.assign({}, root.pendingLogin);
                                    delete p[storeCard.modelData.key];
                                    root.pendingLogin = p;
                                }
                            }
                        }
                    }

                    // Signed in
                    RowLayout {
                        visible: storeCard.st.toolInstalled && storeCard.st.loggedIn
                        spacing: 10
                        GcButton {
                            kind: "tonal"
                            iconName: "sync"
                            label: Translation.tr("Sync games")
                            busy: storeCard.isBusy
                            onClicked: root.sync(storeCard.modelData.key)
                        }
                        GcButton {
                            kind: "surface"
                            iconName: "apps"
                            label: Translation.tr("Show games")
                            onClicked: {
                                root.store.filter = storeCard.modelData.key;
                                root.store.page = "library";
                            }
                        }
                        Item { Layout.fillWidth: true }
                        GcButton {
                            kind: "text"
                            iconName: "logout"
                            label: Translation.tr("Sign out")
                            onClicked: root.store.backend.request("store_logout", { store: storeCard.modelData.key }, {
                                done: m => {
                                    root.status = m.stores ?? root.status;
                                    root.store.reload();
                                }
                            })
                        }
                    }
                }
            }

            StyledText {
                Layout.fillWidth: true
                wrapMode: Text.Wrap
                text: Translation.tr("Store games install to %1 and run with Proton like any Windows game. Change the directory in Settings.").arg(root.store.setting("gamesDir"))
                color: Appearance.colors.colSubtext
                font.pixelSize: Appearance.font.pixelSize.small
            }
        }
    }
}
