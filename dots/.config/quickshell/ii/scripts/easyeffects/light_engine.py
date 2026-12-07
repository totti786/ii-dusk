#!/usr/bin/env python3
"""Lightweight stand-in for the EasyEffects engine, on PipeWire's filter-chain.

Reads the same preset files and loads the same plugins. PipeWire does the processing,
in a `pipewire -c` process of its own that outlives the shell; this script only writes
its configuration, starts or stops that process, and exits.

  light_engine.py status                 JSON: running, inputPreset, outputPreset
  light_engine.py start | stop | resume  resume starts only if it was left on
  light_engine.py load input|output NAME

II_FX_TEST_SINK=<sink> sends output effects into that sink, for testing.
"""

import fcntl
import html
import json
import os
import signal
import subprocess
import sys
import time
from pathlib import Path

HOME = Path.home()
PRESETS = Path(os.environ.get("XDG_DATA_HOME") or HOME / ".local/share") / "easyeffects"
STATE = Path(os.environ.get("XDG_STATE_HOME") or HOME / ".local/state") / "ii-fx/state.json"
CONF = Path(os.environ.get("XDG_RUNTIME_DIR", "/tmp")) / "ii-fx.conf"
PLUGIN = "/usr/lib/ladspa/librnnoise_ladspa.so"
LOG = CONF.with_suffix(".log")
# plugin family -> (package, LV2 bundle)
BUNDLES = {"lsp-plug.in": ("lsp-plugins-lv2", "lsp-plugins.lv2"), "calf.sourceforge.net": ("calf", "calf.lv2")}


class Refused(Exception):
    pass


def read_state():
    try:
        return json.loads(STATE.read_text())
    except (OSError, ValueError):
        return {}


def write_state(**changes):
    STATE.parent.mkdir(parents=True, exist_ok=True)
    STATE.write_text(json.dumps(read_state() | changes))


def tables():
    here = Path(__file__).resolve().parent
    text = (here.parent.parent / "services/easyEffects/EasyEffectsPlugins.js").read_text()
    # the table keeps XML entities from the sources ("&gt;"); preset files do not
    controls = json.loads(html.unescape(text[text.index("var plugins = ") + 14:].rstrip().rstrip(";")))
    return controls, json.loads((here / "engine_map.json").read_text())


def preset_effects(pipeline, name):
    try:
        body = json.loads((PRESETS / pipeline / f"{name}.json").read_text())[pipeline]
        return [(key, body.get(key, {})) for key in body.get("plugins_order", [])]
    except (OSError, ValueError, KeyError, AttributeError):
        raise Refused(f"Can't read the preset “{name}”.")


def convert(value, control, how):
    if control["type"] == "enum":
        value = control["options"].index(value)
    if how == "invert":
        return float(not value)
    if how in ("db", "db_floor"):
        return 0.0 if how == "db_floor" and value <= -100 else 10 ** (value / 20)
    return float(value)


def rnnoise(settings):
    # anything that would change the sound and has no equivalent here is refused, not dropped
    changed = [k for k in ("wet",) if settings.get(k, 0) != 0]
    if not settings.get("use-standard-model", True):
        changed.append("custom model")
    if changed:
        raise Refused(f"Noise reduction settings not supported yet: {', '.join(changed)}.")
    control = {"VAD Threshold (%)": 0.0}
    if settings.get("enable-vad", False):
        control = {"VAD Threshold (%)": float(settings.get("vad-thres", 50)),
                   "VAD Grace Period (ms)": float(settings.get("release", 20))}
    node = {"type": "ladspa", "plugin": PLUGIN, "label": "noise_suppressor_stereo", "control": control}
    return node, ["Input (L)", "Input (R)"], ["Output (L)", "Output (R)"]


def lv2(kind, settings):
    table, mapping = tables()
    if kind not in mapping:
        raise Refused(f"The lightweight engine can't run “{table.get(kind, {}).get('name', kind)}” yet.")
    name, entry = table[kind]["name"], mapping[kind]
    controls = {c["prop"]: c for c in table[kind]["controls"]}
    bound = {prop for _, prop, _ in entry["ports"]}

    def value(control):
        holder = settings.get(control["section"], {}) if "section" in control else settings
        return holder.get(control["key"], control["default"])

    for prop, control in controls.items():
        handled = control["key"] in ("bypass", "input-gain", "output-gain", "num-bands") and "section" not in control
        if prop not in bound and not handled and value(control) != control["default"]:
            raise Refused(f"{name}: “{control['key']}” is not supported yet.")
        if control.get("section") == "sidechain" and control["key"] == "type" and value(control) in ("External", "Link"):
            raise Refused(f"{name}: an external sidechain is not supported yet.")
    try:
        ports = {port: convert(value(controls[prop]), controls[prop], how)
                 for port, prop, how in entry["ports"] if prop in controls}
        if "bandPorts" in entry:
            bands = {c["key"]: c for c in table[kind]["bands"]["controls"]}
            used = settings.get("num-bands", 32)
            split = settings.get("split-channels", False)
            for channel, prefix, key, how in entry["bandPorts"]:
                source = settings.get(channel if split else "left", {})
                for n in range(table[kind]["bands"]["count"]):
                    control = dict(bands[key], default=bands[key]["defaults"][n])
                    wanted = source.get(f"band{n}", {}).get(key, control["default"])
                    if key == "type" and n >= used:
                        wanted = "Off"
                    ports[f"{prefix}_{n}"] = convert(wanted, control, how)
    except (ValueError, TypeError):
        raise Refused(f"{name}: the preset holds a value this engine does not know.")
    node = {"type": "lv2", "plugin": entry["uri"], "control": ports}
    return node, ["in_l", "in_r"], ["out_l", "out_r"]


def build_graph(pipeline, name):
    """The preset's chain, each effect between its own input and output gain."""
    effects = preset_effects(pipeline, name) if name else [("rnnoise#0", {})]
    nodes, links, first, last = [], [], None, None
    for index, (key, settings) in enumerate(effects):
        if settings.get("bypass", False):
            continue
        kind = key.split("#")[0]
        node, inputs, outputs = rnnoise(settings) if kind == "rnnoise" else lv2(kind, settings)
        node["name"] = f"fx{index}"
        gains = {}
        for side, db in (("in", settings.get("input-gain", 0)), ("out", settings.get("output-gain", 0))):
            gains[side] = [f"{side}{index}_{c}" for c in "lr"]
            nodes += [{"type": "builtin", "name": g, "label": "linear", "control": {"Mult": 10 ** (db / 20)}}
                      for g in gains[side]]
        nodes.append(node)
        for c in range(2):
            links.append({"output": f"{gains['in'][c]}:Out", "input": f"fx{index}:{inputs[c]}"})
            links.append({"output": f"fx{index}:{outputs[c]}", "input": f"{gains['out'][c]}:In"})
            if last:
                links.append({"output": f"{last[c]}:Out", "input": f"{gains['in'][c]}:In"})
        first = first or gains["in"]
        last = gains["out"]
    if not nodes:
        return None
    return {"nodes": nodes, "links": links,
            "inputs": [f"{n}:In" for n in first], "outputs": [f"{n}:Out" for n in last]}


def chain(pipeline, graph):
    # a WirePlumber "smart filter" sits in front of whichever device is the default, so no
    # default changes and it can never capture its own output
    shared = {"node.link-group": f"ii-fx-{pipeline}", "filter.smart": True,
              "filter.smart.name": f"ii-fx-{pipeline}", "audio.position": ["FL", "FR"]}
    if pipeline == "input":
        capture = {"node.name": "ii_fx_source_in", "node.passive": True}
        playback = {"node.name": "ii_fx_source", "media.class": "Audio/Source"}
    else:
        capture = {"node.name": "ii_fx_sink", "media.class": "Audio/Sink"}
        playback = {"node.name": "ii_fx_sink_out", "node.passive": True}
        test = os.environ.get("II_FX_TEST_SINK")
        if test:
            shared = {"node.link-group": f"ii-fx-{pipeline}", "audio.position": ["FL", "FR"]}
            capture["priority.session"] = 1
            playback.update({"target.object": test, "node.dont-fallback": True,
                             "node.dont-reconnect": True, "node.dont-move": True})
    return {"name": "libpipewire-module-filter-chain", "args": {
        "node.description": "Microphone effects" if pipeline == "input" else "Output effects",
        "audio.rate": 48000, "filter.graph": graph,
        "capture.props": shared | capture, "playback.props": shared | playback}}


def config(graphs):
    modules = [{"name": "libpipewire-module-rt", "args": {"nice.level": -11}, "flags": ["ifexists", "nofail"]},
               {"name": "libpipewire-module-protocol-native"},
               {"name": "libpipewire-module-client-node"},
               {"name": "libpipewire-module-adapter"}]
    modules += [chain(pipeline, graph) for pipeline, graph in graphs.items()]
    sections = {"context.spa-libs": {"audio.convert.*": "audioconvert/libspa-audioconvert",
                                     "support.*": "support/libspa-support"},
                "context.modules": modules}
    # indented: PipeWire rejects the module array when it is all on one line
    return "\n".join(f"{json.dumps(k)}: {json.dumps(v, indent=2)}" for k, v in sections.items())


NODES = {"input": "ii_fx_source", "output": "ii_fx_sink"}


def running(*pipelines):
    """Whether these pipelines' devices exist (any of them when none is named).
    The process can be alive with nothing loaded, so ask PipeWire itself."""
    dump = subprocess.run(["pw-dump"], capture_output=True, text=True).stdout
    found = [f'"{NODES[p]}"' in dump for p in pipelines or NODES]
    return all(found) if pipelines else any(found)


def engines():
    """PIDs of our filter process, matched by its exact command line."""
    wanted = f"pipewire\0-c\0{CONF}\0".encode()
    found = []
    for entry in Path("/proc").iterdir():
        try:
            if entry.name.isdigit() and (entry / "cmdline").read_bytes().endswith(wanted):
                found.append(int(entry.name))
        except OSError:
            pass
    return found


def stop():
    for sig in (signal.SIGTERM, signal.SIGKILL):
        for pid in engines():
            try:
                os.kill(pid, sig)
            except ProcessLookupError:
                pass
        for _ in range(20):
            if not engines():
                return
            time.sleep(0.05)


def missing_packages(graphs):
    paths = os.environ.get("LV2_PATH", f"{HOME}/.lv2:/usr/local/lib/lv2:/usr/lib/lv2:/usr/lib64/lv2").split(":")
    missing = set()
    for graph in graphs.values():
        for node in graph["nodes"]:
            if node["type"] == "ladspa" and not Path(node["plugin"]).exists():
                missing.add("noise-suppression-for-voice")
            elif node["type"] == "lv2":
                for family, (package, bundle) in BUNDLES.items():
                    if family in node["plugin"] and not any((Path(p) / bundle).is_dir() for p in paths):
                        missing.add(package)
    return sorted(missing)


def start(presets):
    # build (and so refuse) before touching a running engine
    graphs = {}
    if presets.get("input") is not None:
        graphs["input"] = build_graph("input", presets["input"])
    if presets.get("output"):
        graphs["output"] = build_graph("output", presets["output"])
    graphs = {pipeline: graph for pipeline, graph in graphs.items() if graph}
    missing = missing_packages(graphs)
    if missing:
        raise Refused(f"Install {' and '.join(missing)} to use this preset.")
    stop()
    if not graphs:
        return
    CONF.write_text(config(graphs))
    with LOG.open("w") as log:
        # its own session, so reloading or restarting the shell leaves it running
        subprocess.Popen(["pipewire", "-c", str(CONF)], stdin=subprocess.DEVNULL, stdout=log, stderr=log,
                         start_new_session=True)
    for _ in range(30):
        if running(*graphs):
            return
        time.sleep(0.1)
    stop()
    raise Refused("The engine started but created no device. A plugin may be missing.")


def saved_presets():
    """What to run on start: the saved presets that still exist. An input of "" means
    plain noise reduction, used when there is nothing else to run."""
    state = read_state()
    found = {}
    for pipeline in NODES:
        name = state.get(f"{pipeline}Preset", "")
        if name and (PRESETS / pipeline / f"{name}.json").exists():
            found[pipeline] = name
    if not found:
        paths = sorted((PRESETS / "input").glob("*.json"))
        found["input"] = ""
        for path in paths:
            try:
                build_graph("input", path.stem)
                found["input"] = path.stem
                break
            except Refused:
                pass
    return found


def main(argv):
    command = argv[0] if argv else ""
    # one change at a time, so two quick requests can't leave two filters running
    lock = CONF.with_suffix(".lock").open("w")
    fcntl.flock(lock, fcntl.LOCK_EX)
    state = read_state()
    if command == "status":
        print(json.dumps({"running": running(), "inputPreset": state.get("inputPreset", ""),
                          "outputPreset": state.get("outputPreset", "")}))
    elif command == "start" or (command == "resume" and state.get("enabled")):
        presets = saved_presets()
        start(presets)
        write_state(enabled=True, **{f"{p}Preset": n for p, n in presets.items()})
    elif command == "stop":
        stop()
        write_state(enabled=False)
    elif command == "load" and len(argv) == 3 and argv[1] in NODES:
        presets = saved_presets() | {argv[1]: argv[2]}
        start(presets)
        write_state(enabled=True, **{f"{p}Preset": n for p, n in presets.items()})
    elif command != "resume":
        print(__doc__)
        return 2
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main(sys.argv[1:]))
    except Refused as why:
        print(why)  # the shell shows stdout
        sys.exit(1)
