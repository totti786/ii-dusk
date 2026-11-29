"""Epic (legendary), GOG (gogdl + GOG's API) and Amazon (nile): sign in, owned games, installs.

Owned lists are cached in stores/<store>.json so the library opens offline; "sync" refreshes them.
"""

import json
import os
import re
import subprocess
import urllib.parse
import urllib.request

import gc_common as C

GOG_CLIENT = "46899977096215655"
GOG_LOGIN = ("https://auth.gog.com/auth?client_id=%s&redirect_uri=https%%3A%%2F%%2Fembed.gog.com%%2Fon_login_success"
             "%%3Forigin%%3Dclient&response_type=code&layout=client2" % GOG_CLIENT)
EPIC_LOGIN = "https://legendary.gl/epiclogin"
GOG_AUTH = os.path.join(C.STORE_DIR, "gog-auth.json")
LEGENDARY_CFG = os.path.join(C.XDG_CONFIG, "legendary")
NILE_CFG = os.path.join(C.XDG_CONFIG, "nile")

TOOLS = {"epic": "legendary", "gog": "gogdl", "amazon": "nile"}
UA = {"User-Agent": "ii-gamecenter/1.0"}


def _run(argv, timeout=120, input_text=None):
    r = subprocess.run(argv, capture_output=True, text=True, timeout=timeout, input=input_text)
    return r.returncode, r.stdout, r.stderr


def _json_tail(text):
    """The JSON value printed last on stdout (tools print log lines before it)."""
    for opener in ("[", "{"):
        i = text.find(opener)
        if i >= 0:
            try:
                return json.loads(text[i:])
            except ValueError:
                continue
    return None


def _cache_path(store):
    return os.path.join(C.STORE_DIR, store + ".json")


def _installed_path(store):
    return os.path.join(C.STORE_DIR, store + "-installed.json")


# ───────────────────────────── status / sign in ─────────────────────────────

def status():
    out = {}
    for store, tool in TOOLS.items():
        has = bool(C.which(tool))
        logged = False
        user = ""
        if store == "epic":
            u = C.read_json(os.path.join(LEGENDARY_CFG, "user.json"), None)
            logged = bool(u)
            user = (u or {}).get("displayName", "")
        elif store == "gog":
            a = C.read_json(GOG_AUTH, None)
            logged = bool(a and a.get(GOG_CLIENT))
            user = (a or {}).get("_username", "")
        elif store == "amazon":
            u = C.read_json(os.path.join(NILE_CFG, "user.json"), None)
            logged = bool(u)
            user = ((u or {}).get("extensions", {}).get("customer_info", {}) or {}).get("name", "")
        cache = C.read_json(_cache_path(store), {})
        out[store] = {"tool": tool, "toolInstalled": has, "loggedIn": logged, "user": user,
                      "owned": len(cache.get("games", [])), "syncedAt": cache.get("syncedAt", 0)}
    return out


def login_start(store):
    if store == "epic":
        return {"url": EPIC_LOGIN, "hint": "Sign in, then copy the value of \"authorizationCode\" from the page."}
    if store == "gog":
        return {"url": GOG_LOGIN, "hint": "Sign in, then paste the address of the page you land on (it holds code=…)."}
    if store == "amazon":
        code, out, err = _run(["nile", "auth", "--login", "--non-interactive"], timeout=60)
        data = _json_tail(out) or {}
        if not data.get("url"):
            raise RuntimeError((err or out or "nile did not return a login address").strip()[-400:])
        C.write_json_atomic(os.path.join(C.STORE_DIR, "amazon-pending.json"), data)
        return {"url": data["url"], "hint": "Sign in, then paste the address of the page you land on."}
    raise RuntimeError("Unknown store")


def _extract_code(text, names):
    text = text.strip()
    if "://" in text or "?" in text:
        q = urllib.parse.urlparse(text).query
        params = urllib.parse.parse_qs(q)
        for n in names:
            if params.get(n):
                return params[n][0]
    m = re.search(r'"authorizationCode"\s*:\s*"([^"]+)"', text)
    if m:
        return m.group(1)
    return text


def login_finish(store, pasted):
    if store == "epic":
        code = _extract_code(pasted, ["code", "authorizationCode"])
        rc, out, err = _run(["legendary", "auth", "--code", code], timeout=90)
        if rc != 0:
            raise RuntimeError((err or out).strip()[-400:])
    elif store == "gog":
        code = _extract_code(pasted, ["code"])
        rc, out, err = _run(["gogdl", "--auth-config-path", GOG_AUTH, "auth", "--code", code], timeout=90)
        if rc != 0 or not C.read_json(GOG_AUTH, None):
            raise RuntimeError((err or out or "GOG sign-in failed").strip()[-400:])
    elif store == "amazon":
        pend = C.read_json(os.path.join(C.STORE_DIR, "amazon-pending.json"), {})
        code = _extract_code(pasted, ["openid.oa2.authorization_code"])
        rc, out, err = _run(["nile", "register", "--code", code, "--client-id", pend.get("client_id", ""),
                             "--code-verifier", pend.get("code_verifier", ""), "--serial", pend.get("serial", "")], timeout=90)
        if rc != 0:
            raise RuntimeError((err or out).strip()[-400:])
    return status()


def logout(store):
    if store == "epic":
        _run(["legendary", "auth", "--delete"], timeout=60)
    elif store == "gog":
        try:
            os.unlink(GOG_AUTH)
        except OSError:
            pass
    elif store == "amazon":
        _run(["nile", "auth", "--logout"], timeout=60)
    try:
        os.unlink(_cache_path(store))
    except OSError:
        pass
    return status()


# ───────────────────────────── owned games ─────────────────────────────

def _epic_img(images, *types):
    for t in types:
        for i in images or []:
            if i.get("type") == t and i.get("url"):
                return i["url"]
    return ""


def sync(store):
    games = []
    if store == "epic":
        rc, out, err = _run(["legendary", "list", "--json"], timeout=300)
        data = _json_tail(out)
        if rc != 0 or data is None:
            raise RuntimeError((err or out or "legendary list failed").strip()[-400:])
        for g in data:
            meta = g.get("metadata") or {}
            imgs = meta.get("keyImages") or []
            if (meta.get("categories") and any(c.get("path") == "addons" for c in meta.get("categories"))) or g.get("is_dlc"):
                continue
            games.append({"key": g.get("app_name"), "title": g.get("app_title") or meta.get("title"),
                          "namespace": meta.get("namespace") or "",
                          "art": {"cover": _epic_img(imgs, "DieselGameBoxTall", "OfferImageTall"),
                                  "hero": _epic_img(imgs, "DieselGameBox", "OfferImageWide"),
                                  "logo": _epic_img(imgs, "DieselGameBoxLogo")}})
    elif store == "gog":
        token = _gog_token()
        owned = json.loads(_http("https://embed.gog.com/user/data/games", token)).get("owned", [])
        for i in range(0, len(owned), 50):
            chunk = owned[i:i + 50]
            prods = json.loads(_http("https://api.gog.com/products?ids=%s&expand=" % ",".join(str(x) for x in chunk)))
            for p in prods:
                if p.get("game_type", "game") != "game":
                    continue
                imgs = p.get("images") or {}
                plats = [k for k, v in (p.get("content_system_compatibility") or {}).items() if v]
                games.append({"key": str(p.get("id")), "title": p.get("title"), "platforms": plats,
                              "art": {"cover": "", "hero": _https(imgs.get("background")), "logo": _https(imgs.get("logo2x")),
                                      "icon": _https(imgs.get("icon"))}})
    elif store == "amazon":
        rc, out, err = _run(["nile", "library", "sync"], timeout=300)
        if rc != 0:
            raise RuntimeError((err or out).strip()[-400:])
        lib = C.read_json(os.path.join(NILE_CFG, "library.json"), [])
        for g in lib:
            prod = g.get("product") or {}
            det = ((prod.get("productDetail") or {}).get("details") or {})
            games.append({"key": prod.get("id"), "title": prod.get("title"),
                          "art": {"cover": det.get("boxart") or "", "hero": det.get("backgroundUrl1") or "",
                                  "logo": det.get("logoUrl") or ""}})
    else:
        raise RuntimeError("Unknown store")
    C.write_json_atomic(_cache_path(store), {"syncedAt": C.now(), "games": games})
    return len(games)


def _https(u):
    if not u:
        return ""
    return "https:" + u if u.startswith("//") else u


def _http(url, token=None):
    h = dict(UA)
    if token:
        h["Authorization"] = "Bearer " + token
    with urllib.request.urlopen(urllib.request.Request(url, headers=h), timeout=30) as r:
        return r.read().decode("utf-8", "replace")


def _gog_token():
    # gogdl refreshes the token in the auth file when it is old
    rc, out, err = _run(["gogdl", "--auth-config-path", GOG_AUTH, "auth"], timeout=60)
    data = _json_tail(out) or {}
    tok = data.get("access_token")
    if not tok:
        a = C.read_json(GOG_AUTH, {}).get(GOG_CLIENT, {})
        tok = a.get("access_token")
    if not tok:
        raise RuntimeError("Not signed in to GOG")
    return tok


def installed(store):
    if store == "epic":
        if not C.which("legendary"):
            return {}
        data = C.read_json(os.path.join(LEGENDARY_CFG, "installed.json"), {})
        return {k: {"installDir": v.get("install_path", ""), "size": v.get("install_size", 0),
                    "platform": (v.get("platform") or "Windows").lower()} for k, v in data.items()}
    if store == "amazon":
        data = C.read_json(os.path.join(NILE_CFG, "installed.json"), [])
        return {g.get("id"): {"installDir": g.get("path", ""), "size": 0, "platform": "windows"} for g in data}
    return C.read_json(_installed_path(store), {})


def games():
    """Every owned store game as library records."""
    out = []
    for store in TOOLS:
        cache = C.read_json(_cache_path(store), {})
        inst = installed(store)
        for g in cache.get("games", []):
            key = g.get("key")
            if not key:
                continue
            i = inst.get(key)
            rec = {"id": "%s:%s" % (store, key), "source": store, "title": g.get("title") or key,
                   "installed": bool(i), "installDir": (i or {}).get("installDir", ""), "size": (i or {}).get("size", 0),
                   "platform": (i or {}).get("platform", "windows"), "remoteArt": g.get("art") or {}, "art": {},
                   "platforms": g.get("platforms") or []}
            if store == "epic":
                rec["appName"] = key
                rec["namespace"] = g.get("namespace") or ""
            out.append(rec)
    return out


# ───────────────────────────── install / uninstall ─────────────────────────────

PROGRESS = re.compile(r"Progress:\s*([\d.]+)\s*%")
ETA = re.compile(r"ETA:\s*([\d:]+)")


def install_argv(store, key, base, platform="windows"):
    os.makedirs(base, exist_ok=True)
    if store == "epic":
        return ["legendary", "install", key, "--base-path", base, "-y", "--skip-sdl", "--platform", "Windows"]
    if store == "gog":
        dest = os.path.join(base)
        return ["gogdl", "--auth-config-path", GOG_AUTH, "download", key, "--platform", platform, "--path", dest,
                "--support", os.path.join(dest, ".gog-support", key), "--skip-dlcs", "--lang", "en-US"]
    if store == "amazon":
        return ["nile", "install", key, "--base-path", base]
    raise RuntimeError("Unknown store")


def after_install(store, key, base, platform="windows"):
    """Records where a GOG game landed (the other tools keep their own list)."""
    if store != "gog":
        return
    found = ""
    for d in os.listdir(base) if os.path.isdir(base) else []:
        p = os.path.join(base, d)
        if os.path.isfile(os.path.join(p, "goggame-%s.info" % key)):
            found = p
            break
    if found:
        inst = C.read_json(_installed_path("gog"), {})
        inst[key] = {"installDir": found, "size": C.dir_size(found, 5.0), "platform": platform}
        C.write_json_atomic(_installed_path("gog"), inst)


def uninstall(store, key):
    if store == "epic":
        rc, out, err = _run(["legendary", "uninstall", key, "-y"], timeout=600)
        if rc != 0:
            raise RuntimeError((err or out).strip()[-400:])
    elif store == "amazon":
        rc, out, err = _run(["nile", "uninstall", key], timeout=600)
        if rc != 0:
            raise RuntimeError((err or out).strip()[-400:])
    elif store == "gog":
        inst = C.read_json(_installed_path("gog"), {})
        rec = inst.pop(key, None)
        if rec and rec.get("installDir") and os.path.isdir(rec["installDir"]):
            import shutil
            shutil.rmtree(rec["installDir"], ignore_errors=True)
        C.write_json_atomic(_installed_path("gog"), inst)
