"""Click a named item in the focused window without asking a model.

"Click Network" takes a few seconds or less this way, against about twenty through
the agent. It only acts when exactly one item on screen carries that name. Anything
unclear, or worded like it sends, spends or destroys, is left to the model, which
can read the whole screen first.
"""
import json
import os
import re
from pathlib import Path

import companion_tools as companion

ASK = re.compile(
    r"(?:(?:ok|okay|hey|so|now|and) )?(?:(?:can|could|would|will) you )?(?:please )?"
    r"(?:click|tap|press|hit)(?: on)?(?: the)? (.+?)(?: please| for me| now please)?")
KIND = re.compile(r"(.+?) (?:button|link|tab|icon|option|menu item)")
# "new tab" is the name of a thing; "history tab" is the History one.
PART_OF_NAME = {"new", "next", "previous", "close", "open", "add", "last", "first"}
# Keys, and words that point at something only the model can work out.
NOT_A_NAME = re.compile(
    r"(?:enter|return|escape|esc|space|space bar|tab|backspace|up|down|left|right|page up|page down|home|end"
    r"|it|that|this|there|here|one|them"
    r"|(?:control|ctrl|super|alt|shift|command)\b.*"
    r"|.*\b(?:key|keys|on the|in the|next to|below|above|under|and|then)\b.*)")
RISKY = re.compile(
    r"\b(?:delete|remove|erase|discard|destroy|format|wipe|reset|uninstall|install|send|submit|post|publish|share"
    r"|pay|buy|purchase|order|checkout|check out|subscribe|unsubscribe|transfer|withdraw|donate|confirm|accept|agree"
    r"|allow|approve|authori[sz]e|grant|sign out|log out|logout|shut down|shutdown|restart|reboot|power off"
    r"|empty|clear|block|report|ok|okay|yes|continue|proceed|apply|save)\b"
    r"|حذف|إرسال|ارسال|دفع|شراء|تأكيد|موافق|نعم")


def fold(text):
    return " ".join(re.sub(r"[^\w]+", " ", str(text).casefold()).split())


def wanted(text):
    """The names a plain "click X" may mean, the one as said first; empty otherwise."""
    found = ASK.fullmatch(fold(text))
    if not found:
        return []
    said = found.group(1)
    kind = KIND.fullmatch(said)
    names = [said] + ([kind.group(1)] if kind and kind.group(1) not in PART_OF_NAME else [])
    if len(said.split()) > 6 or RISKY.search(said):
        return []
    return [name for name in names if not NOT_A_NAME.fullmatch(name)]


def allowed():
    """Only where the user has let the orb act without asking."""
    base = Path(os.environ.get("XDG_CONFIG_HOME") or Path.home() / ".config")
    try:
        config = json.loads((base / "illogical-impulse/config.json").read_text())
        return config["ai"]["voice"]["autoApprove"] is True
    except (OSError, ValueError, KeyError, TypeError):
        return False


def pick(marks, names):
    """The one mark with the first name that is on screen. A control wins over plain text saying the same."""
    for name in names:
        same = [m for m in marks if fold(m["text"]) == name]
        if same:
            controls = [m for m in same if m.get("role")]
            chosen = controls if controls else same
            return chosen[0] if len(chosen) == 1 else None
    return None


def respond(text, cancelled=lambda: False):
    """What was clicked, or None so the request goes on to the model."""
    names = wanted(text)
    if not names or not allowed():
        return None
    clicked = None
    try:
        env = companion.desktop_env()
        address = json.loads(companion.run(["hyprctl", "-j", "activewindow"], env=env)).get("address")
        if not address:
            return None
        # The app's own list of controls first: it takes a moment, reading the pixels takes seconds.
        _, info = companion.screen_marks.capture_window(env, address, text=False)
        if not any(fold(m["text"]) in names for m in info["marks"]):
            _, info = companion.screen_marks.capture_window(env, address)
        mark = pick(info["marks"], names)
        if mark is None or RISKY.search(fold(mark["text"])) or cancelled():
            return None
        done = companion.perform_input(env, {"action": "click", "window": address, "capture": info["capture"],
                                             "mark": mark["n"], "label": mark["text"]})
        if done.get("isError"):
            return None
        clicked = mark["text"]
        return clicked
    finally:
        if clicked is None:
            # The model takes over and reads with its own process; two would not fit in memory.
            companion.screen_marks.stop_reader()
