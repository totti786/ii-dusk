"""The speech router and the shared voice worker: engine choice by script, streaming IPC, cancellation, short first chunks."""
import importlib.util
import json
import os
from pathlib import Path
import socket
import sys
import tempfile
import threading
import unittest
from unittest import mock

SPEECH = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(SPEECH))
sys.path.insert(0, str(SPEECH.parent / "ai"))


def load(name):
    spec = importlib.util.spec_from_file_location(name, SPEECH / (name + ".py"))
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


worker = load("local_voice")
client = load("speak")


class Segments(unittest.TestCase):
    def test_sentences_can_start_playing_independently(self):
        self.assertEqual(worker.segments("Hello there. Here is another sentence!"), ["Hello there.", "Here is another sentence!"])

    def test_a_long_paragraph_has_a_short_first_chunk_without_losing_words(self):
        text = " ".join(["companion"] * 150)
        parts = worker.segments(text)
        self.assertLessEqual(len(parts[0]), 150)
        self.assertEqual(" ".join(parts), text)

    def test_a_long_unbroken_string_is_bounded(self):
        parts = worker.segments("x" * 1000)
        self.assertTrue(all(len(part) <= 150 for part in parts))


class Pauses(unittest.TestCase):
    def setUp(self):
        import numpy as np
        self.np = np

    def test_kokoro_padding_is_trimmed_to_a_sliver(self):
        np = self.np
        rate = 24000
        speech = np.full(rate // 2, .3, dtype="float32")
        padded = np.concatenate([np.zeros(rate // 20, dtype="float32"), speech, np.zeros(int(rate * .29), dtype="float32")])
        trimmed = worker.trim_edges(np, padded, rate)
        extra = (len(trimmed) - len(speech)) / rate * 1000
        self.assertLess(extra, 30)

    def test_pure_silence_trims_to_nothing(self):
        self.assertEqual(len(worker.trim_edges(self.np, self.np.zeros(2400, dtype="float32"), 24000)), 0)

    def test_the_pause_after_a_piece_depends_on_how_it_ended(self):
        self.assertEqual(worker.gap_for("It is done.", 120), 120)
        self.assertEqual(worker.gap_for("Is it done?", 120), 120)
        self.assertEqual(worker.gap_for("Well, then,", 120), 60)
        self.assertEqual(worker.gap_for("and then", 120), 30)
        self.assertEqual(worker.gap_for('He said "stop."', 120), 120)


class Selection(unittest.TestCase):
    def settings(self, **over):
        return mock.patch.object(client, "speech_settings", return_value={**client.DEFAULTS, **over})

    def test_text_is_routed_by_its_script(self):
        self.assertEqual(client.script_of("Hello there"), "latin")
        self.assertEqual(client.script_of("مرحبا بك في الصدفة"), "ar")
        self.assertEqual(client.script_of("你好，世界"), "other")
        self.assertEqual(client.script_of("Please open مرحبا"), "latin")      # the larger script wins
        self.assertEqual(client.script_of("مرحبا بك في Chrome"), "ar")
        self.assertEqual(client.script_of("123"), "latin")

    def test_arabic_goes_to_phonon_by_default_and_english_to_kokoro(self):
        settings = client.merged({})
        self.assertEqual(client.choose("مرحبا بك", settings), "phonon")
        self.assertEqual(client.choose("Hello", settings), "kokoro")
        self.assertEqual(client.choose("你好", settings), "edge")

    def test_arabic_can_be_sent_to_edge_or_switched_off(self):
        with self.settings(arabicEngine="edge"):
            self.assertEqual(client.choose("مرحبا", client.merged({})), "edge")
        with self.settings(arabicEngine="off"), self.assertRaises(RuntimeError):
            client.choose("مرحبا", client.merged({}))

    def test_a_missing_phonon_falls_back_to_edge_only_when_the_cloud_is_allowed(self):
        with self.settings(cloud=True), mock.patch.object(client, "edge_binary", return_value="/bin/edge-tts"), \
                mock.patch.object(client, "connect_voice", side_effect=OSError), mock.patch.object(client, "speak_edge", return_value={"isError": False}) as edge:
            client.speak({"text": "مرحبا"})
            self.assertEqual(edge.call_args.args[0]["voice"], "en-US-EmmaMultilingualNeural")
        with self.settings(cloud=False), mock.patch.object(client, "connect_voice", side_effect=OSError), \
                mock.patch.object(client, "speak_edge") as edge:
            with self.assertRaisesRegex(RuntimeError, "Arabic voice"): client.speak({"text": "مرحبا"})
            edge.assert_not_called()

    def test_with_the_cloud_off_text_no_local_voice_can_say_is_never_sent_anywhere(self):
        with self.settings(cloud=False), mock.patch.object(client, "run") as run:
            with self.assertRaisesRegex(RuntimeError, "Remote speech is off"): client.speak({"text": "你好，世界"})
            run.assert_not_called()

    def test_local_only_environment_forces_the_cloud_off(self):
        with self.settings(cloud=True), mock.patch.dict(os.environ, {"II_LOCAL_ONLY": "1"}):
            self.assertFalse(client.merged({})["cloud"])

    def test_a_caller_cannot_widen_the_cloud_beyond_the_setting_by_omission(self):
        with self.settings(cloud=False):
            self.assertFalse(client.merged({"cloud": None})["cloud"])

    def test_an_explicit_edge_voice_still_works(self):
        with self.settings(), mock.patch.object(client, "speak_edge", return_value={}) as edge:
            client.speak({"text": "Hello", "voice": "en-US-AriaNeural"})
            edge.assert_called_once()

    def test_unsupported_backend_never_opens_a_socket(self):
        with mock.patch.object(client.socket, "socket") as connect:
            with self.assertRaises(ValueError): client.speak({"text": "Hi", "backend": "unknown"})
            connect.assert_not_called()


class Validation(unittest.TestCase):
    def test_speech_passes_literal_text_on_stdin_and_cleans_audio(self):
        with mock.patch.object(client, "run", return_value=b"") as run, mock.patch.object(client, "edge_binary", return_value="/x/edge-tts"):
            client.speak_edge({"text": "$(touch /tmp/no) `bad`"}, {**client.DEFAULTS, "cloud": True})
        self.assertEqual(run.call_args_list[0].kwargs["data"], b"$(touch /tmp/no) `bad`")
        self.assertTrue(run.call_args_list[0].args[0][0].endswith("edge-tts"))
        self.assertFalse(Path(run.call_args_list[1].args[0][-1]).exists())

    def test_invalid_speech_never_starts_processes(self):
        with mock.patch.object(client, "run") as run, mock.patch.object(client, "connect_voice") as connect:
            for args in ({"text": ""}, {"text": "a" * 4001}, {"text": "hi", "voice": "../../x"}, {"text": "hi", "rate": 999}):
                with self.assertRaises(ValueError):
                    client.speak(args)
            run.assert_not_called()
            connect.assert_not_called()


class Transport(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.path = Path(self.tmp.name) / "ii-companion-voice.sock"

    def serve(self, engine):
        server = worker.Server(engine, self.path)
        threading.Thread(target=server.serve_forever, daemon=True).start()
        self.addCleanup(server.server_close)
        self.addCleanup(server.shutdown)
        return server

    def test_client_forwards_phase_and_level_events_and_waits_for_done(self):
        requests = []
        class Engine:
            def speak(self, request, send, cancelled):
                requests.append(request)
                send({"event": "phase", "phase": "speaking", "firstAudioMs": 125})
                send({"event": "level", "level": .6})
                send({"event": "done", "isError": False})
        self.serve(Engine())
        events = []
        with mock.patch.dict(os.environ, {"XDG_RUNTIME_DIR": self.tmp.name}), mock.patch.object(client, "speech_settings", return_value={**client.DEFAULTS}):
            result = client.speak({"text": "Hello."}, events.append)
        self.assertFalse(result["isError"])
        self.assertEqual([e["event"] for e in events], ["phase", "level", "done"])
        self.assertEqual(requests[0]["voice"], "af_heart")
        self.assertEqual(self.path.stat().st_mode & 0o777, 0o600)

    def test_closing_client_cancels_playback_in_worker(self):
        stopped = threading.Event()
        class Engine:
            def speak(self, request, send, cancelled):
                send({"event": "phase", "phase": "speaking"})
                if cancelled.wait(2): stopped.set()
        self.serve(Engine())
        with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as connection:
            connection.connect(str(self.path))
            connection.sendall(b'{"text":"Hi"}\n')
            self.assertIn(b'speaking', connection.recv(2048))
        self.assertTrue(stopped.wait(2))

    def test_worker_errors_are_reported_without_network_fallback(self):
        class Engine:
            def speak(self, request, send, cancelled): raise ValueError("Unknown voice")
        self.serve(Engine())
        with mock.patch.dict(os.environ, {"XDG_RUNTIME_DIR": self.tmp.name}), mock.patch.object(client, "speech_settings", return_value={**client.DEFAULTS}), mock.patch.object(client, "speak_edge") as edge:
            with self.assertRaisesRegex(RuntimeError, "Unknown voice"): client.speak({"text": "Hi"})
            edge.assert_not_called()


if __name__ == "__main__": unittest.main()
