#!/usr/bin/env python3
"""Switch matching filter graphs without replacing their PipeWire device."""
import importlib.util
import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

SCRIPT = Path(__file__).resolve().parents[1] / "easyeffects" / "light_engine.py"
spec = importlib.util.spec_from_file_location("light_engine", SCRIPT)
engine = importlib.util.module_from_spec(spec)
spec.loader.exec_module(engine)


def graph(gain=1, label="linear"):
    return {"nodes": [{"name": "fx0", "type": "builtin", "label": label,
                       "control": {"Mult": gain}}], "links": [],
            "inputs": ["fx0:In"], "outputs": ["fx0:Out"]}


class SwitchTests(unittest.TestCase):
    def test_matching_graph_updates_without_rebuild(self):
        old, new = graph(1), graph(0.5)
        module = {"name": "libpipewire-module-filter-chain", "args": {
            "capture.props": {"node.link-group": "ii-fx-stage"}, "filter.graph": old}}
        with tempfile.TemporaryDirectory() as tmp:
            conf = Path(tmp) / "ii-fx.conf"
            conf.write_text('"context.modules": ' + json.dumps([module]))
            with patch.object(engine, "CONF", conf), patch.object(engine, "engines", return_value=[42]), \
                 patch.object(engine, "running", return_value=True), patch.object(engine, "build_graph", return_value=new), \
                 patch.object(engine, "missing_packages", return_value=[]), patch.object(engine.subprocess, "run") as run:
                run.return_value.returncode = 0
                run.return_value.stdout = run.return_value.stderr = ""
                self.assertTrue(engine.update_matching_graph("input", "new", {"enabled": True}))
                self.assertEqual(run.call_args.args[0][:3], ["pw-cli", "set-param", "ii_fx_stage_in"])
                self.assertEqual(json.loads(run.call_args.args[0][-1])["params"], ["fx0:Mult", 0.5])

    def test_endpoint_waits_for_effects_without_raw_fallback(self):
        endpoint = engine.microphone_endpoint()["args"]
        capture = endpoint["capture.props"]
        self.assertEqual(capture["target.object"], "ii_fx_stage")
        self.assertTrue(capture["node.dont-fallback"])
        self.assertTrue(capture["node.linger"])
        self.assertEqual(endpoint["playback.props"]["node.name"], "ii_fx_source")

    def test_readiness_ignores_old_process_nodes(self):
        objects = [
            {"id": 1, "type": "PipeWire:Interface:Client", "info": {"props": {"application.process.id": 100}}},
            {"id": 2, "type": "PipeWire:Interface:Client", "info": {"props": {"application.process.id": 200}}},
            {"id": 3, "type": "PipeWire:Interface:Node", "info": {"props": {"client.id": 1, "node.name": "ii_fx_stage"}}},
            {"id": 4, "type": "PipeWire:Interface:Node", "info": {"props": {"client.id": 2, "node.name": "ii_fx_sink"}}},
        ]
        self.assertEqual(engine.nodes_owned_by(json.dumps(objects), 100), {"ii_fx_stage"})
        self.assertEqual(engine.nodes_owned_by(json.dumps(objects), 200), {"ii_fx_sink"})
        self.assertEqual(engine.nodes_owned_by("not json", 100), set())

    def test_different_graph_does_not_touch_running_filter(self):
        module = {"name": "libpipewire-module-filter-chain", "args": {
            "capture.props": {"node.link-group": "ii-fx-stage"}, "filter.graph": graph()}}
        with tempfile.TemporaryDirectory() as tmp:
            conf = Path(tmp) / "ii-fx.conf"
            conf.write_text('"context.modules": ' + json.dumps([module]))
            with patch.object(engine, "CONF", conf), patch.object(engine, "engines", return_value=[42]), \
                 patch.object(engine, "running", return_value=True), patch.object(engine, "build_graph", return_value=graph(label="other")), \
                 patch.object(engine.subprocess, "run") as run:
                self.assertFalse(engine.update_matching_graph("input", "new", {"enabled": True}))
                run.assert_not_called()


if __name__ == "__main__":
    unittest.main()
