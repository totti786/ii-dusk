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
FOLLOW_SECONDS = 120                  # how long "it" still means the setting just talked about
GENERIC = frozenset({"enable", "enabled"})     # a switch labelled only this is named by its page
DIMENSIONS = {"bigger": {"size", "height", "scale"}, "larger": {"size", "height", "scale"},
              "smaller": {"size", "height", "scale"}, "taller": {"height"}, "shorter": {"height"},
              "wider": {"width"}, "narrower": {"width"}}
RAISE = frozenset("higher bigger larger taller wider more".split())
DIRECTION = r"(higher|lower|bigger|smaller|larger|taller|shorter|wider|narrower|more|less)"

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


def shown(value, entry=None):
    if isinstance(value, bool):
        return "on" if value else "off"
    for option in (entry or {}).get("options") or []:
        if isinstance(option, dict) and option.get("value") == value:
            return str(option.get("label"))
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
        self.last = None        # (setting, when): what "it" means until the talk moves on

    def forget(self):
        """Something else was said, so "it" no longer means a setting."""
        self.choice = self.last = None

    def remember(self, entry):
        self.last = (entry, time.monotonic())

    def recalled(self):
        return self.last[0] if self.last and time.monotonic() - self.last[1] <= FOLLOW_SECONDS else None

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
    present = live_value(key)
    if present is not None and type(present) is type(stored) and present == stored:
        name = f"The {place(entry)} switch" if entry.get("_label") and entry["_label"] <= GENERIC else label
        return say(f"{name} is already {shown(value, entry)}.")
    action = [("setting", ["set", key, json.dumps(stored), label, *flip])]
    if certainty == "sure" and entry.get("type") == "bool":
        return {"say": "", "actions": action}
    current = live_value(key)
    if way == "inverted" and isinstance(current, bool):
        current = not current
    now = f" It is {shown(current, entry)} now." if current is not None else ""
    # "Enable" on its own says nothing: such a switch is the page's or section's own.
    what = f"the {place(entry)} switch" if entry.get("_label") and entry["_label"] <= GENERIC else f"{label}, in {place(entry)},"
    return {"say": f"Set {what} to {shown(value, entry)}?{now} Say yes to confirm.",
            "actions": action, "confirm": True, "done": ""}


def nudge(entry, direction):
    """(request, entry) moving a number one visible step, or what to say instead."""
    label = entry["label"]
    if entry.get("type") not in ("int", "real") or not readable(entry):
        return say(f"{label} is not a number I can move.")
    current = live_value(entry["key"])
    # Computed or negative ("use the default") values are not what the page shows.
    if shape(entry) != "plain" or not only_writes_itself(entry) or not isinstance(current, (int, float)) or current < 0:
        return act({"op": "open"}, entry, "sure")
    limits = entry.get("range") or {}
    low, high = limits.get("from"), limits.get("to")
    step = limits.get("step") or (1 if entry["type"] == "int" else 0.1)
    amount = max(1, round(abs(current) * 0.1 / step)) * step
    new = current + amount if direction in RAISE else current - amount
    if isinstance(low, (int, float)):
        new = max(low, new)
    if isinstance(high, (int, float)):
        new = min(high, new)
    new = int(round(new)) if entry["type"] == "int" else round(new, 3)
    if new == current:
        return say(f"{label} is already as {'high' if direction in RAISE else 'low'} as it goes.")
    return act({"op": "set", "value": str(new)}, entry, "maybe")


def follow_up(t):
    """What a sentence about "it" asks, or None."""
    m = re.fullmatch(r"(?:turn|switch) (?:it|that) (?:back )?(on|off)(?: again)?", t) \
        or re.fullmatch(r"(?:turn|switch) (on|off) (?:it|that)", t)
    if m:
        return {"op": "set", "value": m.group(1), "explicit": True}
    m = re.fullmatch(r"(enable|disable) (?:it|that)(?: again)?", t)
    if m:
        return {"op": "set", "value": "on" if m.group(1) == "enable" else "off", "explicit": True}
    m = re.fullmatch(r"(?:(?:make|turn) (?:it|that) )?(?:(?:a )?(?:bit|little|lot) )?" + DIRECTION + r"(?: still| again)?", t)
    if m:
        return {"op": "nudge", "direction": m.group(1)}
    m = re.fullmatch(r"(?:set|change|make) (?:it|that) (?:back )?to (.+)", t)
    if m:
        return {"op": "set", "value": m.group(1)}
    if re.fullmatch(r"what(?:'s| is) (?:it|that)(?: set to| now)?|is (?:it|that) (?:on|off)", t):
        return {"op": "read"}
    return None


def generic_entries(phrase):
    """Switches called only "Enable", reached by what their page or section is called: "hide the dock"."""
    words = set(tokens(phrase))
    found = []
    for entry in entries():
        if entry.get("type") != "bool" or not entry["_label"] or not entry["_label"] <= GENERIC:
            continue
        if words == set(tokens(entry.get("sectionTitle"))) \
                or words == set(tokens(entry.get("pageName"))) and len(entry["key"].split(".")) == 2:
            found.append(entry)
    return found


def offer(request, found, memory):
    """Ask which of a few, or put the one to the user before changing it."""
    if not found or len(found) > 3:
        return None
    if len(found) > 1:
        memory.choice = {"request": request, "options": found, "until": time.monotonic() + CHOICE_SECONDS}
        return say("Which one: " + ", or ".join(f"{e['label']} in {place(e)}" for e in found) + "?")
    return perform(request, found[0], "maybe", memory)


def perform(request, entry, certainty, memory):
    outcome = nudge(entry, request["direction"]) if request["op"] == "nudge" else act(request, entry, certainty)
    if outcome is not None:
        memory.remember(entry)
    return outcome


def sized(noun, direction):
    """The numbers that make `noun` bigger, taller or wider, the plainest names first."""
    words, wanted = set(tokens(noun)), DIMENSIONS[direction]
    found = []
    for entry in entries():
        if entry.get("type") not in ("int", "real") or not readable(entry):
            continue
        label = entry["_label"]
        if words and words <= (label | entry["_place"]) and label & wanted:
            # "the font" is not "the lyrics font": the label may say nothing else, and what was named has to be
            # visible on the page, not only buried in the stored key.
            named = label | set(tokens(entry.get("pageName")))
            if label - words - wanted or not words <= named:
                continue
            found.append((0, 0 if words & set(tokens(entry.get("pageName"))) else 1, entry))
    if not found:
        return []
    best = min(item[:2] for item in found)
    return [item[2] for item in found if item[:2] == best]


def everyday(t, memory):
    """Ways of saying it that name no setting's label. All of these ask before changing anything."""
    m = re.fullmatch(r"(?:make )?(?:the )?corners (less|more) round(?:ed)?", t)
    if m:
        found = [item[2] for item in search("corner radius", ("int",))[:1]]
        return offer({"op": "nudge", "direction": "less" if m.group(1) == "less" else "more"}, found, memory)
    m = re.fullmatch(r"make (?:the )?(.+?) (?:(?:a )?(?:bit|little|lot) )?(bigger|larger|smaller|taller|shorter|wider|narrower)", t)
    if m:
        return offer({"op": "nudge", "direction": m.group(2)}, sized(m.group(1), m.group(2)), memory)
    m = re.fullmatch(r"stop (?:the )?(.+?) (?:from )?(?:auto ?)?hiding(?: itself)?", t) \
        or re.fullmatch(r"stop (?:auto ?)?hiding (?:the )?(.+)", t)
    value = "off"
    if not m:
        m = re.fullmatch(r"(?:make (?:the )?(.+?) (?:auto ?hide|hide (?:itself|automatically))|auto ?hide (?:the )?(.+))", t)
        value = "on"
    if m:
        noun = next(g for g in m.groups() if g)
        found = [item[2] for item in search(f"automatically hide {noun}", ("bool",)) if item[1] >= MAYBE]
        return offer({"op": "set", "value": value, "explicit": True}, found[:1], memory)
    m = re.fullmatch(r"(?:use|switch to) (?:a |the )?(.+)", t)
    if m:
        return choice_by_option(re.sub(r"\b(\d+)[ -]?hours?\b", r"\1h", m.group(1)), memory)
    return None


def choice_by_option(phrase, memory):
    """"Use 24h time": a choice named by one of its options, with the rest saying which setting."""
    words = set(tokens(phrase))
    found = []
    for entry in entries():
        if entry.get("type") != "enum" or not readable(entry):
            continue
        for option in entry.get("options") or []:
            name = set(tokens(option.get("label"))) if isinstance(option, dict) else set()
            rest = words - name
            if not name or not name <= words or not rest:
                continue
            known = entry["_label"] | entry["_place"]
            if "time" in rest and "clock" in known:
                rest = rest - {"time"}
            if rest <= known:
                found.append((entry, str(option.get("label"))))
    if len(found) != 1:
        return None
    return perform({"op": "set", "value": found[0][1]}, found[0][0], "maybe", memory)


def described(phrase, kinds):
    """Settings whose label and description together hold every word, for when no label does."""
    words = set(tokens(phrase))
    if len(words) < 2:
        return []
    found = []
    for entry in entries():
        if kinds and entry.get("type") not in kinds:
            continue
        text = entry["_label"] | set(tokens(entry.get("description")))
        if words <= (text | entry["_place"]) and len(words & text) >= 2 and words - entry["_place"] - entry["_label"]:
            found.append(entry)
    return found


def listing(t):
    """"What can I change about the dock": a few of a page's settings with their values."""
    m = re.fullmatch(r"what (?:can i|could i) (?:change|set|adjust|configure) (?:about|on|in|for) (?:the |my )?(.+)", t) \
        or re.fullmatch(r"what (?:settings|options) (?:are there|do you have|are available|can i change) (?:for|about|on|in) (?:the |my )?(.+)", t) \
        or re.fullmatch(r"(?:list|read)(?: me)? (?:the )?(.+?) (?:settings|options)", t)
    if not m:
        return None
    words = tokens(m.group(1))
    usable = [e for e in entries() if readable(e)]
    found = [e for e in usable if tokens(e.get("pageName")) == words] \
        or [e for e in usable if tokens(e.get("sectionTitle")) == words] \
        or [e for e in usable if words and set(words) <= e["_place"]]
    if not found:
        return None
    found.sort(key=lambda e: (bool(e.get("subPage")), bool(e["_label"] <= GENERIC)))
    named, seen = [], set()
    for entry in found:
        label = entry["label"]
        if label in seen or entry["_label"] <= GENERIC:
            continue
        seen.add(label)
        way, value = shape(entry), live_value(entry["key"])
        if way == "inverted" and isinstance(value, bool):
            value = not value
        named.append(label if way == "computed" or value is None else f"{label}, {shown(value, entry)}")
        if len(named) == 5:
            break
    if not named:
        return None
    name = place(found[0])
    return say(f"There are {len(found)} {m.group(1)} settings. For example: " + "; ".join(named)
               + f". Say open {name} settings to see them all.")


def respond(text, memory):
    """What to do about a sentence that may be about a setting, or None when it is not clearly one."""
    t = voice_rules.normalise(text)
    chosen = memory.answer_choice(text)
    if chosen:
        return perform(chosen[0], chosen[1], "maybe", memory)
    entry = memory.recalled()
    request = follow_up(t) if entry else None
    if request:
        outcome = perform(request, entry, "sure", memory)
        if outcome is not None:
            return outcome
    outcome = fresh(t, memory)
    if outcome is None:
        memory.forget()
    return outcome


def fresh(t, memory):
    """A sentence that names its own setting."""
    listed = listing(t)
    if listed:
        return listed
    request = parse(t)
    if request is None:
        return everyday(t, memory)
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
    elif request["op"] == "read":
        kinds = KINDS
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
        # "hide the dock" names a page's own switch; other words may only be in a description.
        general = generic_entries(phrase) if kinds and "bool" in kinds else []
        if general:
            return offer(request, general, memory)
        if request.get("explicit"):
            return offer(request, described(phrase, kinds), memory)
        return None
    # "hide the window" is not about a setting: a bare show or hide has to name one clearly.
    if request.get("verb") == "show" and certainty != "sure" and not named:
        return None
    if certainty == "several":
        memory.choice = {"request": request, "options": entry, "until": time.monotonic() + CHOICE_SECONDS}
        return say("Which one: " + ", or ".join(f"{e['label']} in {place(e)}" for e in entry) + "?")
    return perform(request, entry, certainty, memory)
