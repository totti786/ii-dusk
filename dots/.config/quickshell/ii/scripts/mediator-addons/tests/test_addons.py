"""The bundled add-ons against stand-ins for the sites: python3 -m unittest discover -s tests"""
import base64
import http.server
import importlib.machinery
import json
import os
import subprocess
import sys
import tempfile
import threading
import types
import unittest
import urllib.parse

ADDONS = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
sys.dont_write_bytecode = True


def module(name):
    loader = importlib.machinery.SourceFileLoader(name.replace("-", "_"), os.path.join(ADDONS, name))
    loaded = types.ModuleType(loader.name)
    loader.exec_module(loaded)
    return loaded


def ask(name, verb, request, **env):
    done = subprocess.run([os.path.join(ADDONS, name), verb], input=json.dumps(request), capture_output=True,
                          text=True, timeout=60, env=dict(os.environ, **env))
    return done.returncode, json.loads(done.stdout)


vidy = module("vidy")


def encrypt(body, seed, media_id):
    raw = vidy.MAGIC + json.dumps(body).encode()
    return base64.urlsafe_b64encode(bytes(a ^ b for a, b in zip(raw, vidy.keystream(seed, media_id, len(raw))))).decode().rstrip("=")


def playlist(name):
    """What a link serves, going by its name: `dash…`, `junk…`, `master-720-360`, `p360`
    (one quality, read from its segment) or anything else (quality unreadable)."""
    kind, _, rest = name.partition("-")
    if kind == "junk":
        return "<html>no</html>"
    if kind in ("dash", "locked"):
        return manifest(locked=kind == "locked")
    if kind == "master":
        return "#EXTM3U\n" + "".join(
            f"#EXT-X-STREAM-INF:BANDWIDTH={int(h) * 4000},RESOLUTION={int(h) * 16 // 9}x{h}\n{h}.m3u8\n"
            for h in rest.split("-"))
    if kind[:1] == "p" and kind[1:].isdigit():
        height = int(kind[1:])
        return f"#EXTM3U\n#EXTINF:4,\n/segment/{height * 16 // 9}x{height}\n"
    return "#EXTM3U\n"


def manifest(locked=False):
    def track(name, extra=""):
        return (f'<Representation id="{name}" bandwidth="96000" {extra}><SegmentTemplate timescale="1000" '
                f'initialization="{name}/init.webm?t=1&amp;u=2" media="{name}/$Number%03d$.webm" startNumber="1">'
                '<SegmentTimeline><S t="0" d="6000" r="1"/><S d="2500"/></SegmentTimeline></SegmentTemplate></Representation>')
    video = "".join(track(f"v{h}", f'width="{w}" height="{h}"') for w, h in ((1920, 1080), (1280, 720), (864, 486)))
    sound = "".join(f'<AdaptationSet contentType="audio" lang="{lang}">{track("a-" + lang)}</AdaptationSet>'
                    for lang in ("ru", "en", "fr"))
    lock = '<ContentProtection schemeIdUri="urn:x"/>' if locked else ""
    return ('<?xml version="1.0"?><MPD xmlns="urn:mpeg:dash:schema:mpd:2011" type="static" '
            'mediaPresentationDuration="PT14.5S"><Period>'
            f'<AdaptationSet contentType="video">{lock}{video}</AdaptationSet>{sound}'
            '<AdaptationSet contentType="text"><Representation id="t"/></AdaptationSet></Period></MPD>')


class Site(http.server.BaseHTTPRequestHandler):
    """Cinemeta, the seed and the city mirrors in one."""
    status = 200
    sources = []
    asked = []
    down = ()
    by_city = {}
    base = ""

    def do_GET(self):
        Site.asked.append(self.path)
        path = urllib.parse.urlsplit(self.path).path
        if path.startswith("/meta/"):
            return self.reply(200, json.dumps({"meta": {"moviedb_id": 1396, "name": "A Show: Part 2", "releaseInfo": "2008-2013"}}))
        if Site.status != 200:
            return self.reply(Site.status, "no")
        if path == "/seed":
            return self.reply(200, '{"seed": "s33d"}')
        if path.startswith("/links/"):
            kind = path.rsplit("/", 1)[1]
            if kind == "gone":
                return self.reply(404, "no")
            return self.reply(200, playlist(kind))
        if path.startswith("/segment/"):
            return self.reply(200, path.rsplit("/", 1)[1].replace("x", ",") + "\n")
        city = path.split("/")[1]
        if city in Site.down:
            return self.reply(500, "no")
        if city in Site.by_city:
            listed = [{"url": f"{Site.base}/links/{name}", "quality": "Auto"} for name in Site.by_city[city]]
            return self.reply(200, encrypt({"sources": listed}, "s33d", 1396))
        return self.reply(200, encrypt({"sources": Site.sources}, "s33d", 1396))

    def reply(self, status, body):
        data = body.encode()
        self.send_response(status)
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def log_message(self, *_):
        pass


class Vidy(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Site)
        threading.Thread(target=cls.server.serve_forever, daemon=True).start()
        base = f"http://127.0.0.1:{cls.server.server_port}"
        Site.base = base
        cls.tools = tempfile.TemporaryDirectory()
        probe = os.path.join(cls.tools.name, "ffprobe")
        with open(probe, "w") as f:
            f.write("#!/bin/sh\nhead -n 1\n")     # the fake segment says its own size
        os.chmod(probe, 0o755)
        cls.env = {"MEDIATOR_VIDY_API": base, "MEDIATOR_VIDY_SITE": base, "MEDIATOR_CINEMETA": base,
                   "MEDIATOR_FFPROBE": probe, "no_proxy": "127.0.0.1"}

    @classmethod
    def tearDownClass(cls):
        cls.server.shutdown()
        cls.server.server_close()
        cls.tools.cleanup()

    def setUp(self):
        Site.status, Site.asked, Site.down, Site.by_city = 200, [], (), {}
        Site.sources = [{"url": f"{Site.base}/links/live", "quality": "1080p"}, {"url": "ftp://x/no"},
                        {"url": f"{Site.base}/links/other", "quality": "auto"}]

    def resolve(self, **request):
        with tempfile.TemporaryDirectory() as cache:
            request = {"kind": "series", "imdb": "tt1", "season": 2, "episode": 5, "cache_dir": cache, "deadline": 30, **request}
            return ask("vidy", "resolve", request, **self.env)

    def test_cipher_matches_the_site(self):
        # taken from the earlier Rust port, which was checked against the live client
        self.assertEqual(vidy.keystream("a-rotating-seed", 27205, 32).hex(),
                         "b200f2670518f5877d27261e62eb7817172c8ff557a8a5a711ec305c798506d9")

    def test_streams_and_request(self):
        Site.sources = [{"url": f"{Site.base}/links/p480"}, {"url": "ftp://x/no"}, {"url": f"{Site.base}/links/p1080"}]
        code, reply = self.resolve()
        self.assertEqual(code, 0, reply)
        self.assertEqual([s["quality"] for s in reply["streams"]], ["1080p", "480p"])
        self.assertTrue(reply["streams"][0]["referer"].endswith("/") and reply["streams"][0]["hls"])
        sources = next(p for p in Site.asked if "/sources?" in p)
        query = urllib.parse.parse_qs(urllib.parse.urlsplit(sources).query)
        self.assertEqual((query["seasonId"], query["episodeId"], query["tmdbId"], query["title"]),
                         (["2"], ["5"], ["1396"], ["A Show: Part 2"]))

    def test_specials_stay_in_season_zero(self):
        self.resolve(season=0, episode=1)
        self.assertTrue(any("seasonId=0&episodeId=1&" in p for p in Site.asked), Site.asked)

    def test_rate_limit_stops_at_once(self):
        Site.status = 429
        code, reply = self.resolve()
        self.assertEqual(code, 1)
        self.assertIn("429", reply["error"])
        self.assertEqual(len([p for p in Site.asked if not p.startswith("/meta/")]), 1)

    def mirrors_asked(self):
        return [p.split("/")[1] for p in Site.asked if "/sources?" in p]

    def test_a_failing_backend_is_tried_on_every_mirror(self):
        Site.status = 500
        code, reply = self.resolve()
        self.assertEqual(code, 1)
        self.assertEqual(len([p for p in Site.asked if p.startswith("/seed")]), 18)
        self.assertIn("HTTP 500 x18", reply["error"])

    def test_nothing_listed(self):
        Site.sources = []
        code, reply = self.resolve(kind="movie")
        self.assertIn("no source for this title", reply["error"])
        self.assertEqual(len(self.mirrors_asked()), 18)

    def test_carries_on_until_a_link_plays(self):
        Site.sources = []
        Site.down = ("miami", "boise", "nashville", "chicago", "vegas")
        Site.by_city = {"reno": ["junk", "gone"], "oakland": [], "seattle": ["junk-2", "p1080", "also"]}
        code, reply = self.resolve()
        self.assertEqual(code, 0, reply)
        self.assertEqual([s["server"] for s in reply["streams"]], ["seattle#2"])
        self.assertEqual(self.mirrors_asked()[-1], "seattle")

    def test_skipped_links_are_passed_over(self):
        Site.sources = []
        Site.by_city = {"miami": ["p1080"], "chicago": ["p1080", "p1080"], "reno": ["p1080"]}
        reply = self.resolve(skip=["miami"])[1]
        self.assertEqual([s["server"] for s in reply["streams"]], ["chicago"])
        self.assertNotIn("miami", self.mirrors_asked())
        Site.asked = []
        reply = self.resolve(skip=["miami", "chicago", "chicago#2"])[1]
        self.assertEqual([s["server"] for s in reply["streams"]], ["reno"])
        self.assertEqual(self.mirrors_asked()[0], "vegas")

    def test_the_mirror_that_worked_is_asked_first(self):
        Site.sources = []
        Site.down = ("miami", "boise")
        Site.by_city = {"nashville": ["p1080"]}
        with tempfile.TemporaryDirectory() as cache:
            self.assertEqual(self.resolve(cache_dir=cache)[0], 0)
            Site.asked = []
            self.assertEqual(self.resolve(cache_dir=cache, episode=6)[0], 0)
            self.assertEqual(self.mirrors_asked(), ["nashville"])
            # when it stops working the others are all still there
            Site.asked, Site.by_city, Site.down = [], {"miami": ["p1080"]}, ()
            self.assertEqual(self.resolve(cache_dir=cache, episode=7)[0], 0)
            self.assertEqual(self.mirrors_asked(), ["nashville", "miami"])

    def test_only_unplayable_links(self):
        Site.sources = [{"url": f"{Site.base}/links/junk"}]
        code, reply = self.resolve()
        self.assertEqual(code, 1)
        self.assertIn("link is not a playlist x18", reply["error"])
        Site.sources = [{"url": f"{Site.base}/links/locked"}]
        self.assertIn("link is encrypted x18", self.resolve()[1]["error"])

    def only(self, **by_city):
        Site.sources, Site.by_city = [], {city: [name] for city, name in by_city.items()}

    def test_stops_at_the_wanted_quality(self):
        self.only(miami="p360", nashville="p720", reno="p1080")
        stream = self.resolve(quality="720")[1]["streams"][0]
        self.assertEqual((stream["server"], stream["height"], stream["quality"]), ("nashville", 720, "720p"))
        self.assertEqual(self.mirrors_asked()[-1], "nashville")

    def test_otherwise_takes_the_closest_of_a_few(self):
        self.only(miami="p360", boise="p720", nashville="p480", reno="p1080")
        reply = self.resolve(quality="best")[1]
        # three working mirrors are compared, so reno is never reached
        self.assertEqual([s["height"] for s in reply["streams"]], [720, 480, 360])
        self.assertEqual(self.mirrors_asked(), ["miami", "boise", "nashville"])
        self.only(miami="p1080", boise="p480")
        self.assertEqual(self.resolve(quality="720")[1]["streams"][0]["height"], 480)

    def test_looks_only_so_far_past_a_working_link(self):
        self.only(miami="p360")
        reply = self.resolve()[1]
        self.assertEqual(reply["streams"][0]["height"], 360)
        self.assertEqual(len(self.mirrors_asked()), 1 + vidy.EXTRA_MIRRORS)

    def test_a_playlist_with_several_qualities(self):
        self.only(miami="master-1080-720-360")
        stream = self.resolve(quality="720")[1]["streams"][0]
        self.assertEqual((stream["height"], stream["heights"], stream["bandwidth"]), (720, [1080, 720, 360], 2880000))
        self.assertNotIn("format", stream)

    def test_unreadable_quality_is_still_played(self):
        self.only(miami="good")
        stream = self.resolve()[1]["streams"][0]
        self.assertEqual((stream["height"], stream["quality"]), (0, "hls"))

    def test_a_manifest_becomes_a_list_of_pieces_for_the_player(self):
        self.only(miami="dash")
        with tempfile.TemporaryDirectory() as cache:
            stream = self.resolve(cache_dir=cache, quality="720")[1]["streams"][0]
            self.assertEqual((stream["format"], stream["height"], stream["heights"]), ("edl", 720, [1080, 720, 480]))
            self.assertTrue(stream["url"].startswith(cache) and stream["url"].endswith(".edl"), stream["url"])
            self.assertNotIn("hls", stream)
            with open(stream["url"]) as f:
                lines = f.read().splitlines()

        def part(name):
            link = f"{Site.base}/links/{name}"
            return f"%{len(link)}%{link}"
        self.assertEqual(lines, [
            "# mpv EDL v0",
            "!no_clip", "!mp4_dash,init=" + part("v720/init.webm?t=1&u=2"),
            part("v720/001.webm") + ",length=6.000000", part("v720/002.webm") + ",length=6.000000",
            part("v720/003.webm") + ",length=2.500000",
            "!new_stream", "!no_clip", "!mp4_dash,init=" + part("a-en/init.webm?t=1&u=2"),
            part("a-en/001.webm") + ",length=6.000000", part("a-en/002.webm") + ",length=6.000000",
            part("a-en/003.webm") + ",length=2.500000"])
        # a link another machine has to open cannot be a file here
        self.assertIn("needs a local file", self.resolve(quality="720", remote_only=True)[1]["error"])

    def test_a_downloader_gets_the_manifest_and_which_tracks_to_take(self):
        self.only(miami="dash")
        with tempfile.TemporaryDirectory() as cache:
            self.assertEqual(self.resolve(cache_dir=cache, quality="720")[1]["streams"][0]["format"], "edl")
            Site.asked = []
            stream = self.resolve(cache_dir=cache, quality="480", original=True)[1]["streams"][0]
        self.assertEqual((stream["format"], stream["url"], stream["height"]), ("dash", f"{Site.base}/links/dash", 480))
        # the English sound, although another language is listed first
        self.assertEqual(stream["tracks"], ["v486", "a-en"])
        self.assertFalse([a for a in Site.asked if "sources" in a], "a link found a moment ago is used again")

    def test_a_manifest_cannot_name_files_on_this_machine(self):
        for bad in ('<BaseURL>file:///etc/</BaseURL>', ""):
            text = manifest().replace("<Period>", bad + "<Period>")
            if not bad:
                text = text.replace('media="v1080/', 'media="/dev/null#')
                text = text.replace('media="/dev/null#', 'media="file:///etc/passwd#')
            with self.assertRaises(vidy.Failed):
                vidy.edl_from_manifest(text.encode(), "https://host/a/index.mpd", 1080)

    def test_a_manifest_that_gives_only_a_piece_length(self):
        text = ('<MPD xmlns="urn:mpeg:dash:schema:mpd:2011" mediaPresentationDuration="PT10S"><Period><AdaptationSet contentType="video">'
                '<SegmentTemplate duration="4" initialization="$RepresentationID$.init" media="$RepresentationID$-$Time$.m4s"/>'
                '<Representation id="hd" width="1280" height="720"/></AdaptationSet></Period></MPD>')
        edl = vidy.edl_from_manifest(text.encode(), "https://host/a/index.mpd", 720)
        self.assertEqual([line.split("%", 2)[2] for line in edl.splitlines()[3:]],
                         ["https://host/a/hd-0.m4s,length=4.000000", "https://host/a/hd-4.m4s,length=4.000000",
                          "https://host/a/hd-8.m4s,length=2.000000"])

    def test_changing_quality_reuses_a_found_link(self):
        self.only(miami="dash")
        with tempfile.TemporaryDirectory() as cache:
            self.assertEqual(self.resolve(cache_dir=cache)[1]["streams"][0]["height"], 1080)
            Site.asked = []
            stream = self.resolve(cache_dir=cache, quality="480")[1]["streams"][0]
            self.assertEqual(stream["height"], 480)
            self.assertEqual(Site.asked, ["/links/dash"], "the site's API was not asked again")
            # one that would not play is not reused, and another episode is looked up
            Site.asked = []
            self.resolve(cache_dir=cache, skip=["miami"])
            self.assertTrue(self.mirrors_asked())
            Site.asked = []
            self.resolve(cache_dir=cache, episode=6)
            self.assertTrue(self.mirrors_asked())

    def test_picture_sizes_have_their_usual_names(self):
        self.assertEqual([vidy.rung(*s) for s in ((1920, 800), (1280, 720), (864, 486), (854, 480), (640, 360), (0, 0))],
                         [1080, 720, 480, 480, 360, 0])


# Behaves like ani-cli 5.2 as far as the add-on can see: menus through a program, a forced
# rofi/dmenu without a terminal, links from the debug player, and its history file.
FAKE = r'''#!/bin/sh
[ "$1" = "-V" ] && { echo 5.2.0; exit 0; }
menu="$ANI_CLI_MENU"
[ ! -t 0 ] && command -v rofi >/dev/null && menu=rofi
nth=""; ep=""; query=""
while [ $# -gt 0 ]; do
    case "$1" in -S) nth="$2"; shift ;; -e) ep="$2"; shift ;; *) query="$1" ;; esac
    shift
done
die() { printf '\033[1;31m%s\033[0m\n' "$1" >&2; exit 1; }
case "$query" in
    nothing) die "No results found!" ;;
    Twins) titles="Twins
Twins" ;;
    Only*) titles="Only One" ;;
    *Renamed*) titles="Other
Renamed -The Show-" ;;
    *) titles="Show
Show 2
show" ;;
esac
[ "$ANI_CLI_EXACT" = 1 ] && titles=$(printf '%s\n' "$titles" | grep -ix -- "$query")
[ -n "$titles" ] || die "No exact match found for '$query'!"
count=$(printf '%s\n' "$titles" | wc -l)
if [ -z "$nth" ] && [ "$count" -gt 1 ]; then
    printf '%s\n' "$titles" | awk '{print NR " " $0}' | "$menu" -p "Select anime: "; exit 1
fi
title=$(printf '%s\n' "$titles" | sed -n "${nth:-1}p")
[ -n "$title" ] || die "Invalid anime selection"
eps="1
2"
[ "$title" = "Only One" ] && eps="1"
if [ -z "$ep" ]; then
    if [ "$eps" = 1 ]; then ep=1; else printf '%s\n' "$eps" | "$menu" -p "Select episode: "; exit 1; fi
fi
printf '%s\n' "$eps" | grep -qx "$ep" || die "Invalid episode!"
[ -n "$FAKE_CHANGED" ] && { printf 'All links:\nnew format\nSelected link:\nx\n'; }
id=$((100 + ${nth:-1}))
printf '%s\tal:%s\t%s\n' "$ep" "$id" "$title" > "$ANI_CLI_HIST_DIR/ani-hsts"
[ -n "$FAKE_CHANGED" ] && exit 0
cat <<L
All links:
1080p split >https://a/v.m3u8|https://r/|https://r|1|https://a/a.m3u8|https://a/s.vtt
1080p whole >https://b/v.m3u8|https://r/|https://r|1||https://b/s.vtt
720p whole >https://b/720.m3u8|https://r/|https://r|1||https://b/s.vtt
default other >https://c/v.mp4|||0||
Selected link:
https://a/v.m3u8
L
'''


class AniCli(unittest.TestCase):
    def setUp(self):
        self.dir = tempfile.TemporaryDirectory()
        fake = os.path.join(self.dir.name, "fake-ani-cli")
        with open(fake, "w", encoding="utf-8") as f:
            f.write(FAKE)
        os.chmod(fake, 0o755)
        self.env = {"MEDIATOR_ANI_CLI": fake}

    def tearDown(self):
        self.dir.cleanup()

    def ask(self, verb, env=None, **request):
        return ask("ani-cli", verb, dict(request, deadline=30), **self.env, **(env or {}))[1]

    def test_search_numbers_namesakes(self):
        ids = [r["id"] for r in self.ask("search", query="show")["results"]]
        self.assertEqual(ids, ["Show", "Show 2", "show#2"])
        self.assertEqual(self.ask("search", query="nothing"), {"results": []})

    def test_single_result_is_named_from_history(self):
        self.assertEqual(self.ask("search", query="Only")["results"], [{"id": "Only One", "title": "Only One"}])
        self.assertEqual(self.ask("episodes", id="Only One")["episodes"], [{"id": "1", "number": "1", "title": ""}])

    def test_episodes(self):
        self.assertEqual([e["id"] for e in self.ask("episodes", id="Show 2")["episodes"]], ["1", "2"])

    def test_resolve_prefers_one_file_then_the_last_server(self):
        reply = self.ask("resolve", id="Show", episode="2")
        self.assertEqual([s["server"] for s in reply["streams"]], ["whole", "split", "whole", "other"])
        self.assertEqual(reply["anilist_id"], 101)
        reply = self.ask("resolve", id="Show", episode="2", server="split")
        self.assertEqual((reply["streams"][0]["server"], reply["streams"][0]["audio"]), ("split", "https://a/a.m3u8"))
        reply = self.ask("resolve", id="Show", episode="2", quality="720p")
        self.assertEqual(reply["streams"][0]["quality"], "720p")

    def test_the_expected_show_is_found_among_namesakes(self):
        self.assertEqual(self.ask("resolve", id="Twins", episode="1", anilist_id=102)["anilist_id"], 102)
        self.assertIn("different show", self.ask("resolve", id="Twins", episode="1", anilist_id=999)["error"])

    def test_a_respelled_title_is_still_found(self):
        reply = self.ask("episodes", id="Renamed: The Show")
        self.assertEqual([e["id"] for e in reply["episodes"]], ["1", "2"], reply)
        reply = self.ask("resolve", id="Renamed: The Show", episode="2")
        self.assertEqual(reply["anilist_id"], 102, reply)
        self.assertIn("No exact match", self.ask("episodes", id="Renamed: Another")["error"])

    def test_errors_are_explained(self):
        self.assertIn("Invalid episode", self.ask("resolve", id="Show", episode="9")["error"])
        self.assertIn("changed its output", self.ask("resolve", env={"FAKE_CHANGED": "1"}, id="Show", episode="1")["error"])
        missing = ask("ani-cli", "search", {"query": "x"}, MEDIATOR_ANI_CLI="/nonexistent/ani-cli")[1]
        self.assertIn("not installed", missing["error"])


if __name__ == "__main__":
    unittest.main()
