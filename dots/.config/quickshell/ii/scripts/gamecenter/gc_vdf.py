"""Steam's KeyValues formats: the text VDF/ACF files and the binary appinfo.vdf.

Only the standard library is used, so the helper runs under any python3.
"""

import struct


def parse_text(text):
    """Parses Steam's text KeyValues (libraryfolders.vdf, appmanifest_*.acf, localconfig.vdf).

    Keys are case-sensitive here; callers that need case-insensitive access use `get_ci`.
    """
    pos = 0
    n = len(text)
    root = {}
    stack = [root]
    pending_key = None

    def read_string(i):
        # i points just past the opening quote
        out = []
        while i < n:
            c = text[i]
            if c == "\\" and i + 1 < n:
                nxt = text[i + 1]
                out.append({"n": "\n", "t": "\t", "\\": "\\", '"': '"'}.get(nxt, nxt))
                i += 2
                continue
            if c == '"':
                return "".join(out), i + 1
            out.append(c)
            i += 1
        return "".join(out), i

    while pos < n:
        c = text[pos]
        if c in " \t\r\n":
            pos += 1
        elif c == "/" and text.startswith("//", pos):
            nl = text.find("\n", pos)
            pos = n if nl < 0 else nl + 1
        elif c == '"':
            s, pos = read_string(pos + 1)
            if pending_key is None:
                pending_key = s
            else:
                stack[-1][pending_key] = s
                pending_key = None
        elif c == "{":
            child = {}
            if pending_key is not None:
                stack[-1][pending_key] = child
            stack.append(child)
            pending_key = None
            pos += 1
        elif c == "}":
            if len(stack) > 1:
                stack.pop()
            pending_key = None
            pos += 1
        elif c == "[":
            # Conditionals like [$WIN32] are ignored
            end = text.find("]", pos)
            pos = n if end < 0 else end + 1
        else:
            # Unquoted token
            start = pos
            while pos < n and text[pos] not in ' \t\r\n{}"':
                pos += 1
            s = text[start:pos]
            if pending_key is None:
                pending_key = s
            else:
                stack[-1][pending_key] = s
                pending_key = None
    return root


def get_ci(d, *keys):
    """Walks nested dicts with case-insensitive keys. Returns None when a step is missing."""
    cur = d
    for k in keys:
        if not isinstance(cur, dict):
            return None
        if k in cur:
            cur = cur[k]
            continue
        lk = k.lower()
        for kk, vv in cur.items():
            if kk.lower() == lk:
                cur = vv
                break
        else:
            return None
    return cur


def load_text(path):
    try:
        with open(path, encoding="utf-8", errors="replace") as f:
            return parse_text(f.read())
    except OSError:
        return {}


# ───────────────────────────── binary appinfo.vdf ─────────────────────────────

_MAGIC_V28 = 0x07564428
_MAGIC_V29 = 0x07564429


def _read_cstr(buf, i):
    end = buf.index(b"\x00", i)
    return buf[i:end].decode("utf-8", "replace"), end + 1


def _parse_binary_kv(buf, i, end, strings):
    """Parses one binary KeyValues map starting at i. Returns (dict, next index)."""
    out = {}
    while i < end:
        t = buf[i]
        i += 1
        if t == 0x08:
            return out, i
        if strings is not None:
            (idx,) = struct.unpack_from("<I", buf, i)
            i += 4
            key = strings[idx] if idx < len(strings) else str(idx)
        else:
            key, i = _read_cstr(buf, i)
        if t == 0x00:
            val, i = _parse_binary_kv(buf, i, end, strings)
        elif t == 0x01:
            val, i = _read_cstr(buf, i)
        elif t == 0x02:
            (val,) = struct.unpack_from("<i", buf, i)
            i += 4
        elif t == 0x03:
            (val,) = struct.unpack_from("<f", buf, i)
            i += 4
        elif t == 0x07:
            (val,) = struct.unpack_from("<Q", buf, i)
            i += 8
        elif t == 0x0A:
            (val,) = struct.unpack_from("<q", buf, i)
            i += 8
        else:
            # Unknown type: stop this map rather than misread the rest
            return out, end
        out[key] = val
    return out, i


def iter_appinfo(path, wanted=None):
    """Yields (appid, common_dict) from appinfo.vdf (v28 and v29).

    `wanted` (a set of ints) limits parsing to those apps; the others are skipped by size.
    """
    with open(path, "rb") as f:
        buf = f.read()
    magic, _universe = struct.unpack_from("<II", buf, 0)
    if magic not in (_MAGIC_V28, _MAGIC_V29):
        raise ValueError("unsupported appinfo.vdf version %#x" % magic)
    i = 8
    strings = None
    if magic == _MAGIC_V29:
        (table_off,) = struct.unpack_from("<q", buf, i)
        i += 8
        (count,) = struct.unpack_from("<I", buf, table_off)
        j = table_off + 4
        strings = []
        for _ in range(count):
            s, j = _read_cstr(buf, j)
            strings.append(s)
    limit = len(buf)
    while i + 8 <= limit:
        (appid,) = struct.unpack_from("<I", buf, i)
        if appid == 0:
            break
        (size,) = struct.unpack_from("<I", buf, i + 4)
        start = i + 8
        nxt = start + size
        if wanted is None or appid in wanted:
            # info_state u32, last_updated u32, pics_token u64, sha1[20], change u32, bin_sha1[20]
            kv_start = start + 4 + 4 + 8 + 20 + 4 + 20
            try:
                data, _ = _parse_binary_kv(buf, kv_start, nxt, strings)
                appinfo = data.get("appinfo", data)
                common = appinfo.get("common", {}) if isinstance(appinfo, dict) else {}
                yield appid, common
            except (struct.error, ValueError, IndexError):
                pass
        i = nxt
