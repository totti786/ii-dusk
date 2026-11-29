# Game Center

A game library and launcher that runs in its own `qs -p apps/gamecenter.qml` process, so closing it returns its memory to the OS.

It shows Steam games, Windows `.exe` games and installers, Epic, GOG and Amazon games, emulated ROMs and native Linux games in one library. It also has a fullscreen couch mode you can drive with a controller.

## Opening it

- **Launcher, search or the desktop entry:** `ii-game-center` (pass `couch` for couch mode).
- **Shell:**
  - `GlobalStates.openGameCenterApp(page)`.
  - IPC: `qs -c ii ipc call gamecenter open|openPage <page>|couch`.
  - Shortcuts: `gameCenterOpen` and `gameCenterCouch`.
- **App IPC:** `qs -p apps/gamecenter.qml ipc call gamecenter …`, with these functions:
  - `open`, `openPage`, `couch`, `quit`
  - `openGame <id>`, `play <id>`
  - `addGame`, `pickArt <id> <kind>`
- **Pages:** `library`, `stores`, `runners`, `tools`, `settings`. The environment variable `II_GAMECENTER_INITIAL` picks the first page and also accepts `couch`.
- **Config:** `Config.options.gameCenterApp {enable, openFloating}`.

The desktop entry uses `Categories=Utility`, not `Game`. Every `qs -p` window has class `org.quickshell`, so with `Game` the GameDetector would think a game is running whenever this window is open.

## Layout

- `apps/gamecenter.qml`: the window, its shortcuts and its IPC.
- `apps/gamecenter/Gc*.qml`:
  - `GcStore` holds the state.
  - `GcBackend` talks to the helper.
  - The rest are pages, sheets and widgets.
- `scripts/gamecenter/gc_helper.py`: one long-lived JSON-lines helper (`{id, op, …}` in; result/error/progress events out). Payloads name a game `gameId`, never `id`.

| module | does |
|---|---|
| `gc_steam` / `gc_vdf` | Steam libraries, binary `appinfo.vdf`, playtime, artwork from the library cache |
| `gc_local` | Windows/Linux games added by hand, ROM scans with libretro cores, `.desktop` games |
| `gc_stores` | legendary / gogdl / nile sign-in, sync, install |
| `gc_launch` / `gc_run` | builds the command line, and the detached launcher that records sessions and logs |
| `gc_components` | Proton-GE, Wine builds, DXVK, VKD3D-Proton and DXVK-NVAPI from GitHub; puts the DLLs into prefixes |
| `gc_tools` | what is installed; pkexec for repo packages, a terminal for AUR packages |
| `gc_art` | SteamGridDB (key in the keyring) with the Steam CDN as a fallback |
| `gc_pad` | evdev gamepad reader for couch mode |

## Data

| What | Where |
|---|---|
| Settings | `~/.local/state/quickshell/user/apps/gamecenter.json` |
| Library, playtime, prefixes, logs | `~/.local/share/ii-gamecenter/` (`library.json`, `playtime.json`, `prefixes/`, `logs/`, `run/`) |
| Downloaded Wine builds | `~/.local/share/ii-gamecenter/runners/wine/` |
| DXVK, VKD3D and NVAPI | `~/.local/share/ii-gamecenter/components/<kind>/` |
| GE-Proton | Steam's `compatibilitytools.d`, so Steam can use it too |
| Artwork and GitHub release lists | `~/.cache/ii-gamecenter/`; release lists are kept for 1 h and fetched with the `gh` token when one is available |

## How Windows games run

The runner is chosen in this order:

1. `umu-run` with the chosen Proton build.
2. `proton run` directly.
3. Wine.

With Wine, before launch `gc_run` creates the prefix (`wineboot -u`) if needed and copies in the chosen DXVK/VKD3D/NVAPI DLLs. It only copies them when the choice changed; `.gc-components.json` in the prefix records the last choice. It also sets `WINEDLLOVERRIDES=…=n,b`.

Each game can choose its own runner, Proton or Wine build, graphics layers and Proton flags. Options left on Default follow the defaults in Settings and on the Runners page.
