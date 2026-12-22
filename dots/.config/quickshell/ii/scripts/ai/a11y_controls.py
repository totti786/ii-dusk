#!/usr/bin/env python3
"""Named controls of the focused window over AT-SPI, and activating one by id.

Idea taken from Opensky's control map (MIT): list only buttons, links, tabs and
similar, never read text, values or window titles, drop names that look private,
and look the target up again right before acting. No mouse movement and no
screenshot is needed, so the model can click by name.
"""
import hashlib
import json
import os
import re
import subprocess
import threading
import time
from concurrent.futures import ThreadPoolExecutor

ROLES = {7: "checkbox", 35: "menuitem", 37: "tab", 43: "button", 44: "radio",
         62: "toggle", 88: "link", 130: "switch"}
WINDOWS = {16, 23, 69}  # dialog, frame, window
ACTIVE = 1 << 1
ENABLED = 1 << 8
SENSITIVE = 1 << 24
SHOWING = 1 << 25
VISIBLE = 1 << 30
EXCLUDED = (1 << 6) | (1 << 7) | (1 << 15) | (1 << 27)  # defunct, editable, iconified, stale
LIVE = SHOWING | VISIBLE
MAX_NODES = 3000
MAX_CONTROLS = 96
LIFETIME = 30.0
PRIVATE = re.compile(
    r"@|://|www\.|(?:\d[ -]?){6}|[\w+=/-]{24}|\b(?:sk-|gh[pousr]_|xox[baprs]-)|"
    r"\b(?:bearer|otp|password|passcode|secret|token|api[ _-]?key|verification code)\b", re.I)
IFACE = "org.a11y.atspi.Accessible"
ACTION = "org.a11y.atspi.Action"
REGISTRY = (":1.0", "/org/a11y/atspi/accessible/root")

_last = {"at": 0.0, "window": None, "controls": {}, "address": ""}


class A11yError(RuntimeError):
    pass


_local = threading.local()
_address = None
_pool = None
WORKERS = 8
CHUNK = 48


def connect():
    """One bus connection per thread: dbus-python connections are not safe to share."""
    global _address
    bus = getattr(_local, "bus", None)
    if bus is not None:
        return bus
    try:
        import dbus
        import dbus.bus
        if _address is None:
            _address = dbus.Interface(dbus.SessionBus().get_object("org.a11y.Bus", "/org/a11y/bus"),
                                      "org.a11y.Bus").GetAddress()
        _local.bus = dbus.bus.BusConnection(_address)
    except Exception as error:
        raise A11yError(f"The accessibility bus is not available: {error}")
    return _local.bus


def call(obj, method, sig="", *args, iface=IFACE):
    return connect().call_blocking(obj[0], obj[1], iface, method, sig, args, timeout=0.4)


def prop(obj, name, iface=IFACE):
    return connect().call_blocking(obj[0], obj[1], "org.freedesktop.DBus.Properties", "Get", "ss",
                                   (iface, name), timeout=0.4)


def registry():
    return (("org.a11y.atspi.Registry", "/org/a11y/atspi/accessible/root"))


def owner_pid(name):
    return int(connect().call_blocking("org.freedesktop.DBus", "/org/freedesktop/DBus",
                                       "org.freedesktop.DBus", "GetConnectionUnixProcessID", "s",
                                       (name,), timeout=0.4))


def ident(obj):
    return hashlib.sha256(json.dumps([str(obj[0]), str(obj[1])]).encode()).hexdigest()[:10]


def clean(name):
    name = re.sub(r"\s+", " ", str(name or "")).strip()
    if not name or len(name) > 96 or re.search(r"[\x00-\x1f\u200b-\u200f\u202a-\u202e]", name) or PRIVATE.search(name):
        return ""
    return name


def hypr(env, *args):
    """JSON from hyprctl; env comes from the caller so a stale session signature cannot mislead it."""
    try:
        out = subprocess.run(["hyprctl", "-j", *args], capture_output=True, timeout=3, env=env).stdout
        return json.loads(out or b"null")
    except Exception:
        return None


def desktop_state(env=None):
    """What a press can change at window level: focus, workspace and the set of mapped windows."""
    active = hypr(env, "activewindow") or {}
    space = hypr(env, "activeworkspace") or {}
    clients = hypr(env, "clients") or []
    return {"active": str(active.get("address") or ""), "class": str(active.get("class") or ""),
            "workspace": space.get("id"),
            "windows": {str(c.get("address")): str(c.get("class") or "") for c in clients if c.get("mapped")}}


def effect_since(before, env=None, wait=0.9):
    """Wait briefly for Hyprland to show what the press did, then say it in words the model can use."""
    deadline = time.time() + wait
    now = desktop_state(env)
    while now == before and time.time() < deadline:
        time.sleep(0.1)
        now = desktop_state(env)
    if now != before:
        time.sleep(0.15)
        now = desktop_state(env)
    opened = [c for a, c in now["windows"].items() if a not in before["windows"]]
    closed = [c for a, c in before["windows"].items() if a not in now["windows"]]
    out = {}
    if opened:
        out["opened"] = opened
    if closed:
        out["closed"] = closed
    if now["active"] != before["active"]:
        out["focus_now"] = now["class"] or "nothing"
    if now["workspace"] != before["workspace"]:
        out["workspace_now"] = now["workspace"]
    if not out:
        out["note"] = ("No window opened, closed or took focus. Any effect happened inside the window: "
                       "list the controls again to see it.")
    return out


def focused_pid(env=None):
    """(pid, class, address) of the window that has focus, or None."""
    data = hypr(env, "activewindow")
    try:
        return int(data["pid"]), str(data.get("class", "")), str(data.get("address", ""))
    except Exception:
        return None


def active_window(pid):
    found = []
    for app in call(registry(), "GetChildren"):
        if not str(app[0]).startswith(":"):
            continue
        try:
            if owner_pid(app[0]) != pid:
                continue
            for win in call(app, "GetChildren"):
                if win[0] == app[0] and call(win, "GetState")[0] & ACTIVE and call(win, "GetRole") in WINDOWS:
                    found.append(win)
        except Exception:
            continue
    return found[0] if len(found) == 1 else None


LEAF = {7, 43, 44, 62, 88, 130}  # a press target never holds another control worth reading


def probe(obj):
    """One node: (obj, role, state, name or None, children), or None to prune it and what is below."""
    try:
        state = call(obj, "GetState")[0]
        if state & EXCLUDED or state & LIVE != LIVE:
            return None
        role = call(obj, "GetRole")
        name = str(prop(obj, "Name")) if role in ROLES and state & (ENABLED | SENSITIVE) else None
        kids = [] if role in LEAF else call(obj, "GetChildren")
        return obj, role, state, name, (kids if len(kids) <= 512 else [])
    except Exception:
        return None


def walk(win):
    """Yield (obj, role, name, state) for visible, enabled controls, level by level, nodes read in parallel."""
    global _pool
    if _pool is None:
        _pool = ThreadPoolExecutor(max_workers=WORKERS, thread_name_prefix="a11y")
    level = [win]
    seen = 0
    while level and seen < MAX_NODES:
        nxt = []
        for start in range(0, len(level), CHUNK):
            chunk = level[start:start + CHUNK]
            seen += len(chunk)
            for node in _pool.map(probe, chunk):  # map keeps the tree order
                if node is None:
                    continue
                obj, role, state, name, kids = node
                if name is not None:
                    yield obj, role, name, state
                nxt.extend(kids)
            if seen >= MAX_NODES:
                break
        level = nxt


def controls_of(window):
    items = []
    seen = set()
    for obj, role, name, state in walk(window):
        label = clean(name)
        key = (ROLES[role], label)
        if not label or key in seen:
            continue
        seen.add(key)
        items.append((obj, ROLES[role], label, state))
        if len(items) >= MAX_CONTROLS:
            break
    return items


def target_window(pid=None, env=None):
    address = ""
    cls = ""
    if pid is None:
        focus = focused_pid(env)
        if not focus:
            raise A11yError("No focused window.")
        pid, cls, address = focus
    if pid == os.getpid():
        raise A11yError("Refusing to read this tool's own window.")
    window = None
    for _ in range(4):  # the accessibility bus can lag a moment behind a focus change
        window = active_window(pid)
        if window is not None:
            break
        time.sleep(0.15)
    if window is None:
        raise A11yError("The focused app does not expose accessible controls (or its window is not active). "
                        "Fall back to desktop_capture and desktop_input.")
    return pid, window, address, cls


def list_controls(pid=None, env=None):
    pid, window, address, cls = target_window(pid, env)
    items = controls_of(window)
    _last.update(at=time.time(), window=(pid, window), controls={}, address=address)
    out = []
    for n, (obj, role, label, state) in enumerate(items, 1):
        cid = f"{n}:{ident(obj)}"
        _last["controls"][cid] = (obj, role, label)
        row = {"id": cid, "role": role, "name": label}
        if role in ("checkbox", "radio", "switch", "toggle") and state & (1 << 4):  # checked
            row["checked"] = True
        out.append(row)
    result = {"pid": pid, "controls": out}
    if address:
        result["window"] = {"address": address, "class": cls}
    return result


def activate(cid, name=None, env=None):
    if time.time() - _last["at"] > LIFETIME or cid not in _last["controls"]:
        raise A11yError("That control id is stale. List the controls again.")
    obj, role, label = _last["controls"][cid]
    if name is not None and name != label:
        raise A11yError("That id is not the control named %r. List the controls again." % name)
    pid, window = _last["window"]
    # The window the controls came from must still be the focused one: same
    # Hyprland window, same accessible window, same control, role and name.
    if _last["address"]:
        focus = focused_pid(env)
        if not focus or focus[2] != _last["address"]:
            raise A11yError("Focus moved to another window. List the controls again.")
    fresh = active_window(pid)
    if fresh != window:
        raise A11yError("The window changed. List the controls again.")
    for found, frole, flabel, state in walk(window):
        if ident(found) == cid.split(":")[1] and ROLES[frole] == role and clean(flabel) == label:
            try:
                count = prop(found, "NActions", ACTION)
            except Exception:
                count = 0
            if not count:
                raise A11yError("That control has no action.")
            before = desktop_state(env)
            if not call(found, "DoAction", "i", 0, iface=ACTION):
                raise A11yError("The control refused the action.")
            _last["at"] = 0.0
            result = {"activated": label, "role": role, "effect": effect_since(before, env, 0.9 if role in ("button", "link", "menuitem") else 0.25)}
            if role in ("checkbox", "radio", "switch", "toggle"):
                try:  # read the new state back; the control may be gone after a dialog closes
                    result["checked"] = bool(call(found, "GetState")[0] & (1 << 4))
                except Exception:
                    pass
            return result
    raise A11yError("The control is gone. List the controls again.")


def press_named(name, role=None, env=None):
    """Press the one control with this exact name in the focused window; refuse if it is not exactly one."""
    listed = list_controls(env=env)
    hits = [c for c in listed["controls"] if c["name"] == name and (role is None or c["role"] == role)]
    if not hits:
        raise A11yError("No control named %r in the focused window. Names here: %s" % (
            name, ", ".join(c["name"] for c in listed["controls"][:30])))
    if len(hits) > 1:
        raise A11yError("%d controls are named %r (%s). Use desktop_controls and press one by id." % (
            len(hits), name, ", ".join(sorted({c["role"] for c in hits}))))
    return activate(hits[0]["id"], name, env=env)


def controls_after(env=None):
    """The controls to read next, so the model need not ask for them: the new focused window's list."""
    try:
        return list_controls(env=env)
    except A11yError as error:
        return {"controls": [], "note": str(error)}


def main(argv):
    cmd = argv[1] if len(argv) > 1 else "list"
    pid = int(argv[2]) if len(argv) > 2 and argv[2].isdigit() else None
    try:
        print(json.dumps(list_controls(pid), indent=1, ensure_ascii=False))
    except A11yError as error:
        print(json.dumps({"error": str(error)}))
        return 1
    return 0


if __name__ == "__main__":
    import sys
    sys.exit(main(sys.argv))
