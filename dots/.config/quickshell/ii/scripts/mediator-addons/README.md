# Mediator streaming add-ons

Each executable file here is one streaming source. When a site changes, fix its
script; Mediator does not need to be rebuilt.

| File      | Finds          | Needs |
| --------- | -------------- | ----- |
| `miruro`  | anime          | nothing; talks to miruro.tv directly |
| `kisskh`  | series, movies | nothing; Korean/Asian dramas by IMDb id, subtitles included |
| `vidy`    | movies, series | nothing; used when `streaming.hls` is on |

To change one without editing the shell, copy it to `~/.config/mediator/addons/`
and edit the copy. A file there wins over the bundled one of the same name, and
stays in place across shell updates. `mediator sources` shows which copy runs and
whether it works.

## Protocol, version 1

`<add-on> <verb>`, one JSON object on stdin, one JSON object on stdout. On failure
answer `{"error": "a sentence for the user"}` and exit non-zero. File names may
use letters, digits, `-` and `_`.

Every request carries `api`, `deadline` (seconds before the process is killed) and
`cache_dir`.

| Verb       | Request | Answer |
| ---------- | ------- | ------ |
| `info`     | | `{"api": 1, "label": "…", "provides": ["anime"], "needs": ["program"]}` |
| `search`   | `query` | `{"results": [{"id", "title", "poster"?, "description"?}]}` |
| `episodes` | `id` | `{"episodes": [{"id", "number", "title", "thumbnail"?}]}` |
| `resolve`  | anime: `id`, `episode`, `dub`, `quality`, `server`?, `anilist_id`? | `{"streams": [stream], "anilist_id"?}` |
| `resolve`  | movie or series: `kind`, `imdb`, `season`, `episode`, `quality`, `skip`, `remote_only`, `original` | `{"streams": [stream]}` |

`search` and `episodes` are asked of anime add-ons only; movies and series come
from the Cinemeta catalog. An episode's optional `thumbnail` is an HTTP(S) URL for
its still image. A stream is `{"url", "quality", "referer", "origin",
"audio", "subtitles", "hls", "server"}`, only `url` required, best first.
`"english_audio": true` says the stream sounds in English, and the player then prefers
English audio when several tracks are present.

For movies and series `quality` is `best`, `1080`, `720`, `480` or `lowest`:
answer with the closest there is, first. Say what a stream plays as `"height": 720`, which is
how Mediator tells whether a change of quality found something else. Optional:
`"bandwidth"`, the variant to take from a playlist listing several, and
`"format": "edl"`, whose `url` is an mpv EDL file saved under `cache_dir` and
named `*.edl`. With `remote_only` the address goes to another machine, so a saved
file will not do.

With `original` the address goes to a downloader that reads DASH itself: answer
`"format": "dash"`, the manifest's web address as `url`, and `tracks`, the ids of
the video and audio representations to fetch. Never answer that way without
`original`: the player freezes on such an address.

Mediator checks that a playlist answers before playing it. When a stream never
starts, it tries up to two others: movies and series are asked for again with
that stream's `server` listed in `skip`; for anime another server is picked.

## Tests

    python3 -B -m unittest discover -s tests
