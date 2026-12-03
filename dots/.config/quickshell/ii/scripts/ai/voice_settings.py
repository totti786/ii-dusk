"""Shell settings by voice: "hide the dock icons' badges", "set dock height to 60", "is night mode
automatic on", "open the bar settings".

The words are matched against the same index Settings search uses. Only a switch that the words name
clearly is flipped at once; anything less certain, and every number or choice, waits for a spoken yes.
The shell applies the change itself, with its own type and range checks and its list of settings that only
the user may touch, and "undo that" reverses it. None of this is offered to a model as a marker.
"""
import json
import os
import re
import time
from pathlib import Path

import voice_rules

INDEX = Path(os.environ.get("XDG_STATE_HOME", Path.home() / ".local/state")) / "quickshell/user/ai/settings_index.json"
CONFIG = Path(os.environ.get("XDG_CONFIG_HOME", Path.home() / ".config")) / "illogical-impulse/config.json"
SHELL = Path(__file__).resolve().parents[2]
SURE = 0.75          # this much of a setting's label said, and no rival: act
MAYBE = 0.5          # less than SURE: ask first
CHOICE_SECONDS = 25

NOISE = frozenset("the a an my of in on for to setting settings option options feature mode please is are".split())
_cache = {"stamp": None, "entries": []}


def stem(word):
    for ending in ("ing", "ies", "es", "s"):
        if len(word) > len(ending) + 2 and word.endswith(ending):
            return word[:-len(ending)] + ("y" if ending == "ies" else "")
    return word


def tokens(text):
    text = re.sub(r"[’']s?\b", "", str(text or "").lower())
    return [stem(w) for w in re.split(r"[^a-z0-9]+", text) if w and w not in NOISE]


def entries():
    try:
        stamp = INDEX.stat().st_mtime_ns
    except OSError:
        return []
    if stamp != _cache["stamp"]:
        try:
            raw = json.loads(INDEX.read_text())
            found = [e for e in raw.get("entries", []) if e.get("key") and e.get("label")]
        except (OSError, ValueError, AttributeError):
            return []
        for entry in found:
            entry["_label"] = set(tokens(entry["label"]))
            entry["_place"] = set(tokens(f"{entry.get('pageName', '')} {entry.get('sectionTitle', '')}")) \
                | set(tokens(re.sub(r"([a-z])([A-Z])", r"\1 \2", entry["key"])))
        _cache.update(stamp=stamp, entries=found)
    return _cache["entries"]


def search(phrase, kinds=None, pool=None, implied=()):
    """[(score, entry)] best first. Every word said must be found in the label or where the setting lives;
    the score is how much of the label was said, with words that only place it counting for a little.
    `implied` are label words the verb already said ("enable lock blur" for a label "Enable blur")."""
    words = set(tokens(phrase))
    if not words:
        return []
    found = []
    for entry in entries() if pool is None else pool:
        if kinds and entry.get("type") not in kinds:
            continue
        label, place = entry["_label"], entry["_place"]
        if not label or not words <= (label | place):
            continue
        said = len(words & label)
        if not said:
            continue
        needed = label - set(implied) or label
        coverage = len(words & needed) / len(needed)
        # Where it lives only counts for words the label does not already explain, so equal labels tie.
        score = coverage + 0.05 * len((words - label) & place)
        if words == label:
            score += 0.5
        found.append((score, coverage, entry, words))
    found.sort(key=lambda item: -item[0])
    return found


def pick(found):
    """("sure" | "maybe", entry), ("several", [entries]) or (None, None)."""
    if not found:
        return None, None
    best = found[0][0]
    close = [item for item in found if item[0] >= best - 0.04]
    coverage, entry = found[0][1], found[0][2]
    if coverage < MAYBE and best < 1:
        return None, None
    # One word out of a longer label is a coincidence: "turn off the lights" is not "Night light".
    if coverage < SURE and len(entry["_label"] & found[0][3]) < 2:
        return None, None
    if len(close) > 1:
        return ("several", [item[2] for item in close[:3]]) if len(close) <= 3 else (None, None)
    words = found[0][3]
    clear = len(words) >= 2 or words == entry["_label"]
    return ("sure" if coverage >= SURE and clear else "maybe"), entry


def place(entry):
    return entry.get("pageName") or entry.get("sectionTitle") or "Settings"


def live_value(key):
    """The value in the shell's config file now; the index's copy dates from when it was built."""
    try:
        value = json.loads(CONFIG.read_text())
        for part in key.split("."):
            value = value[part]
        return value
    except (OSError, ValueError, KeyError, TypeError):
        return None


def shown(value):
    if isinstance(value, bool):
        return "on" if value else "off"
    return str(value)


# The same refusals as Ai.qml's settings writer: what only the user may touch is not read out either.
PROTECTED_PREFIX = re.compile(r"^(ai|policies|apps|lock\.security|dnsOverTls)(\.|$)")
PROTECTED_WORDS = frozenset("command commands cmd exec execute executable script scripts hook hooks url urls endpoint "
                            "token tokens secret secrets password passwords credential credentials proxy ssh askpass remote".split())
KINDS = ("bool", "int", "real", "enum")
FOLLOWED_UP = frozenset({"time.format"})    # the shell repeats the page's extra step itself (settleSetting)
SHOWN_BY = {"bool": ("checked", "onCheckedChanged"), "enum": ("currentValue", "onSelected"),
            "int": ("value", "onValueChanged|onMoved"), "real": ("value", "onValueChanged|onMoved")}


def readable(entry):
    """Switches, numbers and choices the user has not been given sole charge of. Text and lists can hold anything."""
    key = str(entry.get("key", ""))
    words = re.sub(r"([a-z0-9])([A-Z])", r"\1 \2", key).replace(".", " ").replace("_", " ").replace("-", " ").lower().split()
    return entry.get("type") in KINDS and not PROTECTED_PREFIX.search(key) and not PROTECTED_WORDS.intersection(words)


def block(entry):
    try:
        source = Path(entry["source"])
        text = (source if source.is_absolute() else SHELL / source).read_text(encoding="utf-8")
        return text[entry["blockStart"]:entry["blockEnd"]]
    except (OSError, KeyError, TypeError, ValueError):
        return ""


def shape(entry):
    """How the Settings page shows the stored value: "plain", "inverted" (a switch drawn as `!value`, as the ones
    stored as disableSomething are), or "computed" (scaled, combined with other keys, or anything else)."""
    if entry.get("type") not in SHOWN_BY:
        return "computed"
    found = re.search(r"^\s*%s\s*:\s*([^;\n]+)" % SHOWN_BY[entry["type"]][0], block(entry), re.M)
    if not found:
        return "computed"
    expression = found.group(1).strip()
    path = r"[\w.?]*\b" + re.escape(entry["key"].rsplit(".", 1)[-1])
    default = r"(?:\s*(?:\?\?|\|\|)\s*(?:true|false|-?[\d.]+|\"[^\"]*\"))?"
    if re.fullmatch(path + default, expression):
        return "plain"
    if entry["type"] != "bool":
        return "computed"
    if re.fullmatch(path + r"\s*(?:!==\s*false|===\s*true)", expression):
        return "plain"
    if re.fullmatch(r"!\s*" + path, expression) or re.fullmatch(r"!\s*\(\s*" + path + default + r"\s*\)", expression) \
            or re.fullmatch(path + r"\s*(?:!==\s*true|===\s*false)", expression):
        return "inverted"
    return "computed"


def balanced(text, start, opening, closing):
    """The index just past the bracket that closes the one at `start`, or -1."""
    depth = 0
    for index in range(start, len(text)):
        depth += (text[index] == opening) - (text[index] == closing)
        if depth == 0:
            return index + 1
    return -1


def only_writes_itself(entry):
    """True when changing the control does nothing but store this key. A page that also changes other settings,
    warns, or calls something would be skipped by a direct write, so those are only opened."""
    if entry.get("key") in FOLLOWED_UP:
        return True
    if entry.get("type") not in SHOWN_BY:
        return False
    text = re.sub(r"//[^\n]*", "", block(entry))
    found = re.search(r"\b(?:%s)\s*:\s*(?:(?:\(\s*\w*\s*\)|\w+)\s*=>\s*)?" % SHOWN_BY[entry["type"]][1], text)
    if not found:
        return False
    rest = text[found.end():]
    if rest.startswith("{"):
        end = balanced(rest, 0, "{", "}")
        body = rest[1:end - 1] if end > 0 else rest
    else:
        body = re.split(r"[;\n}]", rest, maxsplit=1)[0]
    while True:                       # guards such as `if (a !== checked)` change nothing
        guard = re.search(r"\bif\s*\(", body)
        if not guard:
            break
        end = balanced(body, guard.end() - 1, "(", ")")
        if end < 0:
            return False
        body = body[:guard.start()] + " " + body[end:]
    leaf = re.escape(entry["key"].rsplit(".", 1)[-1])
    statements = [s.strip() for s in re.split(r"[;\n{}]", body) if s.strip() and s.strip() not in ("return", "else")]
    return bool(statements) and all(re.fullmatch(r"(?:return\s+)?[\w.?]*\b%s\s*=(?!=)\s*[^=].*" % leaf, s) for s in statements)


def value_for(entry, spoken):
    """The setting's own value for the words, or (None, why not)."""
    kind = entry.get("type")
    text = spoken.strip().lower()
    if kind == "bool":
        if text in ("on", "true", "yes", "enabled"):
            return True, ""
        if text in ("off", "false", "no", "disabled"):
            return False, ""
        return None, f"{entry['label']} is either on or off."
    if kind in ("int", "real"):
        number = re.fullmatch(r"(-?\d+(?:\.\d+)?)(?: ?(?:percent|pixels?|px|seconds?|s|ms))?", text)
        if not number:
            return None, f"{entry['label']} needs a number."
        value = float(number.group(1))
        limits = entry.get("range") or {}
        low, high = limits.get("from"), limits.get("to")
        if isinstance(low, (int, float)) and isinstance(high, (int, float)) and not low <= value <= high:
            return None, f"{entry['label']} goes from {low:g} to {high:g}."
        return (int(round(value)) if kind == "int" else value), ""
    if kind == "enum":
        options = [o for o in entry.get("options") or [] if isinstance(o, dict)]
        wanted = tokens(text)
        for option in options:
            names = (tokens(option.get("label")), tokens(option.get("value")))
            if wanted and wanted in names:
                return option.get("value"), ""
        labels = ", ".join(str(o.get("label")) for o in options[:8])
        return None, f"{entry['label']} can be: {labels}." if labels else f"I can't set {entry['label']} by voice."
    return None, f"{entry['label']} is not something I set by voice. Say open {place(entry)} settings."


def parse(t):
    """{"op", "phrase", "value"} for a sentence that could be about a setting, or None."""
    m = re.fullmatch(r"(?:undo|revert|reset) (?:the |that )?setting(?: change)?", t)
    if m:
        return {"op": "undo"}
    m = re.fullmatch(r"(?:open|show(?: me)?|go to|take me to|where(?:'s| is| are| do i find)) (?:the )?(.+?) (?:settings?|options?)(?: page)?", t) \
        or re.fullmatch(r"(?:open )?settings? (?:for|about) (?:the )?(.+)", t)
    if m:
        return {"op": "open", "phrase": m.group(1)}
    m = re.fullmatch(r"(?:turn|switch) (on|off) (?:the )?(.+)", t)
    if m:
        return {"op": "set", "phrase": m.group(2), "value": m.group(1), "explicit": True}
    m = re.fullmatch(r"(?:turn|switch) (?:the )?(.+?) (on|off)", t)
    if m:
        return {"op": "set", "phrase": m.group(1), "value": m.group(2), "explicit": True}
    m = re.fullmatch(r"(enable|disable|activate|deactivate) (?:the )?(.+)", t)
    if m:
        return {"op": "set", "phrase": m.group(2), "value": "on" if m.group(1) in ("enable", "activate") else "off", "explicit": True}
    m = re.fullmatch(r"(show|hide|display) (?:me )?(?:the )?(.+)", t)
    if m:
        return {"op": "set", "phrase": m.group(2), "verb": "show", "value": "off" if m.group(1) == "hide" else "on"}
    m = re.fullmatch(r"(?:set|change|put|make) (?:the )?(.+?) (?:to|as) (?:the )?(.+)", t)
    if m:
        return {"op": "set", "phrase": m.group(1), "value": m.group(2)}
    m = re.fullmatch(r"(?:what(?:'s| is)) (?:the )?(.+?) (?:set to|setting)", t) \
        or re.fullmatch(r"(?:is|are) (?:the )?(.+?) (?:turned |switched )?(?:on|off|enabled|disabled)", t)
    if m:
        return {"op": "read", "phrase": m.group(1)}
    return None


class Memory:
    def __init__(self):
        self.choice = None      # {request, options, until}

    def answer_choice(self, raw):
        choice, self.choice = self.choice, None
        if not choice or time.monotonic() > choice["until"]:
            return None
        t = voice_rules.normalise(raw)
        options = choice["options"]
        order = re.fullmatch(r"(?:the )?(first|second|third|last|1|2|3)(?: 1| one)?", t)
        if order:
            index = {"first": 0, "1": 0, "second": 1, "2": 1, "third": 2, "3": 2, "last": len(options) - 1}[order.group(1)]
            picked = options[index:index + 1]
        else:
            words = set(tokens(t)) - {"one", "1"}
            scored = [(len(words & (e["_label"] | e["_place"])), e) for e in options]
            best = max(score for score, _ in scored)
            picked = [e for score, e in scored if score == best and best > 0 and len(t.split()) <= 6]
        return (choice["request"], picked[0]) if len(picked) == 1 else None


def say(text):
    return {"say": text, "actions": []}


def act(request, entry, certainty):
    label, key = entry["label"], entry["key"]
    if request["op"] == "open":
        return {"say": f"Opening {place(entry)} settings.",
                "actions": [("setting", ["open", entry.get("pageId", ""), entry.get("subPage", ""), entry.get("sectionTitle", "")])]}
    if not readable(entry):
        return say(f"I don't read or change {label} by voice. Say open {place(entry)} settings.")
    way = shape(entry)
    flip = ["inverted"] if way == "inverted" else []
    if request["op"] == "read":
        if way == "computed":
            return say(f"I can't tell what {label} shows. Say open {place(entry)} settings.")
        return {"say": "", "actions": [("setting", ["read", key, label, *flip])]}
    value, problem = value_for(entry, request["value"])
    if problem:
        # "set an alarm to wake me" is not about a switch that happens to be called Alarms.
        return None if entry.get("type") == "bool" and not request.get("explicit") else say(problem)
    if way == "computed" or not only_writes_itself(entry):
        return {"say": f"{label} does more than store one value, so I'm opening {place(entry)} settings.",
                "actions": [("setting", ["open", entry.get("pageId", ""), entry.get("subPage", ""), entry.get("sectionTitle", "")])]}
    stored = (not value) if way == "inverted" else value
    action = [("setting", ["set", key, json.dumps(stored), label, *flip])]
    if certainty == "sure" and entry.get("type") == "bool":
        return {"say": "", "actions": action}
    current = live_value(key)
    if way == "inverted" and isinstance(current, bool):
        current = not current
    now = f" It is {shown(current)} now." if current is not None else ""
    return {"say": f"Set {label}, in {place(entry)}, to {shown(value)}?{now} Say yes to confirm.",
            "actions": action, "confirm": True, "done": ""}


def respond(text, memory):
    """What to do about a sentence that may be about a setting, or None when it is not clearly one."""
    t = voice_rules.normalise(text)
    chosen = memory.answer_choice(text)
    if chosen:
        return act(chosen[0], chosen[1], "maybe")
    request = parse(t)
    if request is None:
        return None
    if request["op"] == "undo":
        return {"say": "", "actions": [("setting", ["undo"])]}
    phrase = request["phrase"]
    named = bool(re.search(r"\b(?:setting|option)s?\b", t))
    kinds, implied = None, ()
    if request.get("verb") == "show":
        # "show seconds on the clock" names a switch that starts with Show; "hide" turns it off.
        kinds, implied = ("bool",), ("show",)
    elif request.get("explicit") or re.search(r"\b(?:on|off|enabled|disabled)$", t) and request["op"] == "read":
        kinds, implied = ("bool",), ("enable",)
    elif request["op"] == "set":
        kinds = ("bool", "int", "real", "enum")
    found = search(phrase, kinds, implied=implied)
    if request["op"] == "open":
        pages = {}
        for entry in entries():
            if tokens(entry.get("pageName")) == tokens(phrase):
                pages.setdefault(entry["pageName"], entry)
        if len(pages) == 1:
            entry = next(iter(pages.values()))
            return {"say": f"Opening {entry['pageName']} settings.", "actions": [("setting", ["open", entry.get("pageId", ""), "", ""])]}
        if not found:
            return None
        return act(request, found[0][2], "sure")
    certainty, entry = pick(found)
    if certainty is None:
        return None
    # "hide the window" is not about a setting: a bare show or hide has to name one clearly.
    if request.get("verb") == "show" and certainty != "sure" and not named:
        return None
    if certainty == "several":
        memory.choice = {"request": request, "options": entry, "until": time.monotonic() + CHOICE_SECONDS}
        return say("Which one: " + ", or ".join(f"{e['label']} in {place(e)}" for e in entry) + "?")
    return act(request, entry, certainty)
