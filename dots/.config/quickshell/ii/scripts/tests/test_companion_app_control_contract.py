"""Contract tests for the shell-app layer behind the voice orb and the assistant.

The orb's instant verbs and the agent's tools both go through `AiCompanionApps`, so a
spoken "open my books" and a model's `app_open` cannot drift into two different
implementations. These tests pin that down: every app in the catalogue must have a
real IPC target in this shell, the verbs the voice models are told about must exist in
the action table, and every new tool must be both declared and dispatched.
"""
import re
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
APPS = ROOT / "services/ai/AiCompanionApps.qml"
ACTIONS = ROOT / "services/ai/AiCompanionActions.qml"
REGISTRY = ROOT / "services/ai/AiToolRegistry.qml"
AI = ROOT / "services/Ai.qml"
ORB_CONFIG = ROOT / "modules/settings/configs/ai/AiVoiceOrbConfig.qml"
RULES = ROOT / "scripts/ai/voice_rules.py"

REQUESTED_APPS = ["music", "files", "camera", "calendar", "mediator", "books", "notes"]
NEW_VERBS = ["app", "files", "music", "reading", "watch", "stream", "download", "browser", "phone", "calendar", "note", "mode"]
NEW_TOOLS = ["app_state", "app_open", "desktop_app_open", "phone_status", "phone_control", "open_url",
             "mediator_info", "mediator_open", "mediator_play", "mediator_download"]


def catalogue_text():
    text = APPS.read_text(encoding="utf-8")
    return text.split("readonly property var catalogue: [", 1)[1].split("readonly property var ids", 1)[0]


def catalogue_rows():
    block = catalogue_text()
    rows = []
    for line in block.splitlines():
        if "{ id:" not in line:
            continue
        row = {}
        for key in ("id", "target", "openFn", "argFn", "special"):
            found = re.search(key + r': "([^"]+)"', line)
            if found:
                row[key] = found.group(1)
        rows.append(row)
    return rows


class Catalogue(unittest.TestCase):
    def test_the_apps_the_user_named_are_all_there(self):
        ids = {row["id"] for row in catalogue_rows()}
        for app in REQUESTED_APPS:
            with self.subTest(app=app):
                self.assertIn(app, ids)

    def test_every_row_can_actually_open_something(self):
        for row in catalogue_rows():
            with self.subTest(row=row.get("id")):
                self.assertTrue(row.get("special") or (row.get("target") and row.get("openFn")),
                                "a row needs a target/openFn pair or a special handler")

    def test_every_ipc_target_named_by_the_catalogue_exists(self):
        sources = "\n".join(path.read_text(encoding="utf-8", errors="ignore")
                            for path in ROOT.rglob("*.qml"))
        for row in catalogue_rows():
            target = row.get("target")
            if not target:
                continue
            with self.subTest(target=target):
                self.assertRegex(sources, r'target:\s*"' + re.escape(target) + r'"')

    def test_the_layer_takes_no_free_form_ipc(self):
        text = APPS.read_text(encoding="utf-8")
        self.assertIn("function resolve(", text)
        self.assertIn("root.resolve(", text)
        self.assertIn("Quickshell.execDetached(argv)", text)
        self.assertNotIn("bash", text.lower())
        self.assertNotIn("sh -c", text)


class VoiceVerbs(unittest.TestCase):
    def test_the_action_table_has_every_new_verb(self):
        text = ACTIONS.read_text(encoding="utf-8")
        body = text.split("readonly property var table: ({", 1)[1]
        verbs = set(re.findall(r"^        (\w+): args =>", body, re.M))
        for verb in NEW_VERBS:
            with self.subTest(verb=verb):
                self.assertIn(verb, verbs)

    def test_the_new_verbs_delegate_to_the_app_layer(self):
        text = ACTIONS.read_text(encoding="utf-8")
        for fragment in ("AiCompanionApps.open", "AiCompanionApps.music", "AiCompanionApps.books",
                         "AiCompanionApps.mediatorWatch", "AiCompanionApps.mediatorStream",
                         "AiCompanionApps.browser", "AiCompanionApps.phone", "AiCompanionApps.calendar",
                         "AiCompanionApps.note", "AiCompanionApps.mode"):
            with self.subTest(fragment=fragment):
                self.assertIn(fragment, text)

    def test_the_context_carries_the_apps_phone_and_next_event(self):
        text = ACTIONS.read_text(encoding="utf-8")
        self.assertIn("AiCompanionApps.context()", text)
        self.assertIn("AiCompanionApps.recentNote()", text)

    def test_the_orb_settings_offer_the_new_verbs(self):
        text = ORB_CONFIG.read_text(encoding="utf-8")
        verbs = re.search(r"readonly property var actionVerbs: \[(.*?)\]", text, re.S).group(1)
        for verb in NEW_VERBS:
            with self.subTest(verb=verb):
                self.assertIn('"' + verb + '"', verbs)
        for group in ("reading", "phone", "calendar", "modes"):
            with self.subTest(group=group):
                self.assertIn('{id: "' + group + '"', text)

    def test_the_python_rules_know_the_same_verbs(self):
        text = RULES.read_text(encoding="utf-8")
        groups = re.search(r"^GROUPS = \{(.*?)\}", text, re.S | re.M).group(1)
        for verb in NEW_VERBS:
            with self.subTest(verb=verb):
                self.assertIn('"' + verb + '"', groups)


class AgentTools(unittest.TestCase):
    def test_every_new_tool_is_declared(self):
        text = REGISTRY.read_text(encoding="utf-8")
        for tool in NEW_TOOLS:
            with self.subTest(tool=tool):
                self.assertIn('id: "' + tool + '"', text)

    def test_every_new_tool_is_dispatched_and_implemented(self):
        text = AI.read_text(encoding="utf-8")
        for tool in NEW_TOOLS:
            with self.subTest(tool=tool):
                self.assertIn('"' + tool + '": call =>', text)
        for function in ("toolAppState", "toolAppOpen", "toolDesktopOpen", "toolPhoneStatus", "toolPhoneControl", "toolOpenUrl",
                         "toolMediatorInfo", "toolMediatorOpen", "toolMediatorPlay", "toolMediatorDownload"):
            with self.subTest(function=function):
                self.assertIn("function " + function + "(", text)

    def test_the_desktop_launcher_is_shared_by_voice_and_agent(self):
        apps = APPS.read_text(encoding="utf-8")
        actions = ACTIONS.read_text(encoding="utf-8")
        self.assertIn("function launch(", apps)
        self.assertIn("function desktopApp(", apps)
        self.assertIn("AiCompanionApps.launch(", actions)
        self.assertNotIn("function findApp(", actions)

    def test_the_agent_shares_the_orb_catalogue(self):
        text = AI.read_text(encoding="utf-8")
        self.assertIn("AiCompanionApps.open(", text)
        self.assertIn("AiCompanionApps.phone(", text)
        self.assertIn("AiCompanionApps.browser(", text)


class MusicAndPhone(unittest.TestCase):
    def test_music_play_waits_for_the_search_results(self):
        text = APPS.read_text(encoding="utf-8")
        self.assertIn("function onSearchItemsChanged()", text)
        self.assertIn("MusicService.playOne(", text)
        self.assertIn("pendingPlay", text)

    def test_books_wait_for_the_library_scan(self):
        text = APPS.read_text(encoding="utf-8")
        self.assertIn("function onBooksChanged()", text)
        self.assertIn("BooksService.refresh()", text)
        self.assertIn("pendingBook", text)

    def test_mediator_resolves_titles_and_episodes_through_the_cli(self):
        apps = APPS.read_text(encoding="utf-8")
        ai = AI.read_text(encoding="utf-8")
        registry = REGISTRY.read_text(encoding="utf-8")
        self.assertIn("function mediatorWatch(", apps)
        self.assertIn("function mediatorStream(", apps)
        self.assertIn("function mediatorPlay(", apps)
        self.assertIn("function findMediatorTitle(", apps)
        self.assertIn("function parseTitleRequest(", apps)
        self.assertIn("function playLocalEpisode(", apps)
        self.assertIn("function streamOnline(", apps)
        self.assertIn("function handleProviderSearchDone(", apps)
        self.assertIn("function handleProviderEpisodesDone(", apps)
        self.assertIn("function streamInfo(", apps)
        self.assertIn("AiCompanionApps.streamInfo", ai)
        self.assertIn("function stremioPlay(", apps)
        self.assertIn("function stremioInfo(", apps)
        self.assertIn("function stremioOpen(", apps)
        self.assertIn("function mediatorDownload(", apps)
        self.assertIn("function stremioDownload(", apps)
        self.assertIn("StremioService.downloadBest(", apps)
        self.assertIn("StremioService.downloadSeason(", apps)
        self.assertIn("\"anime-season\"", apps)
        self.assertIn("toolMediatorDownload", ai)
        self.assertIn("StremioService.search(", apps)
        self.assertIn("StremioService.playEpisode(", apps)
        info = registry.split('id: "mediator_info"', 1)[1].split('id: "', 1)[0]
        play = registry.split('id: "mediator_play"', 1)[1].split('id: "', 1)[0]
        self.assertIn('provider:', info)
        self.assertIn('provider:', play)
        self.assertIn("MediatorService.continueTitle(", apps)
        self.assertIn("MediatorService.playPath(", apps)
        self.assertIn("MediatorService.playProviderEpisode(", apps)
        self.assertIn("MediatorService.normTitle(", apps)
        self.assertIn("[MediatorService.binary, \"show\"", ai)
        self.assertIn("function finishMediatorTool(", ai)
        self.assertIn("mediatorToolProc", ai)
        self.assertIn("mediatorPlayKey", ai)
        self.assertIn('episode:', play)
        self.assertIn('season:', play)

    def test_phone_actions_are_guarded(self):
        text = APPS.read_text(encoding="utf-8")
        self.assertIn("PhoneCallService.active", text)
        self.assertIn("PhoneCallService.answer()", text)
        self.assertIn("PhoneCallService.decline()", text)

    def test_urls_are_restricted_to_http(self):
        text = APPS.read_text(encoding="utf-8")
        self.assertIn("/^https?:\\/\\//i", text)
        self.assertNotIn("file://", text.split("function browser", 1)[1].split("function mode", 1)[0])


if __name__ == "__main__":
    unittest.main()
