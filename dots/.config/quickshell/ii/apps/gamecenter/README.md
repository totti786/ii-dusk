# Games

A game library and launcher that runs in its own `qs -p apps/gamecenter.qml` process, so closing it returns its memory to the OS.

It shows Steam games, Windows `.exe` games and installers, Epic, GOG and Amazon games, emulated ROMs and native Linux games in one library. It also has a fullscreen couch mode you can drive with a controller.

## Opening it

- **Launcher, search or the desktop entry:** `ii-games` (pass `couch` for couch mode).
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

## Profiles and troubleshooting

`ii-games profile …` reads, changes, tries, undoes and shares a game's compatibility settings, with or without Games open. The orb and the chat assistant use it. See [PROFILES.md](PROFILES.md).

## Closing when a game starts

With "Close Games when a game starts" (on by default) the window closes 3 seconds after a game it started is up, so a first launch keeps showing its downloads and a game that dies at once is reported in the window. It stays open in couch mode and while it is downloading or installing something. A game that fails after the window has gone is reported by a notification.

## Couch mode

`GcCouchMode`: four shelves (Recent, Installed, Favourites, All) as a row of titled covers. Stopping a running game takes two presses. Controllers are read from the device, so couch mode ignores them while another window, such as the game, has focus. Sizes scale with the screen, from 0.8 to the full size at 1920 × 1080 and up.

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
| `gc_umudb` | which game fixes umu applies, from the umu database (downloaded whole, weekly) |
| `gc_components` | Proton-GE, Wine builds, DXVK, VKD3D-Proton and DXVK-NVAPI from GitHub; puts the DLLs into prefixes |
| `gc_tools` | what is installed; pkexec for repo packages, a terminal for AUR packages |
| `gc_art` | SteamGridDB (key in the keyring) with the Steam CDN as a fallback |
| `gc_pad` | evdev gamepad reader for couch mode |
| `gc_profile` | game profiles: its own command, not part of the helper |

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

1. `umu-run` with the chosen Proton build. With none chosen: the newest installed GE-Proton or UMU-Proton, since Valve's own Proton has no per-game fixes. If neither is installed, `gc_run` downloads GE-Proton first and falls back to whatever is installed when that fails.
2. `proton run` directly.
3. Wine.

A first launch downloads Proton (about 600 MB) and umu's Linux runtime, and makes the prefix. While it does, `run/<id>.json` carries a `stage` that the app shows, and Stop cancels it. The game counts as playing once a Windows process with its file name appears. A run that never got there, or ended within 20 seconds of it, is reported with a link to its log. gamescope hides the game's exit code, so the report doesn't depend on it.

umu's game fixes are matched by the store's game id (Epic, GOG, Amazon), or for a game added by hand by its exact title. The game page shows the match and can turn it off.

Downloads from the Runners page and for first launches resume after a dropped or stalled connection (`gc_components.download`).

### Opening a Windows file

The desktop entry takes `.exe` and `.msi` files: a game already in the library is played, anything else opens "Add a game" filled in. To make it the default for them:

```sh
xdg-mime default ii-games.desktop application/vnd.microsoft.portable-executable application/x-msdownload application/x-ms-dos-executable application/x-msi application/vnd.ms-msi
```

With Wine, before launch `gc_run` creates the prefix (`wineboot -u`) if needed and copies in the chosen DXVK/VKD3D/NVAPI DLLs. It only copies them when the choice changed; `.gc-components.json` in the prefix records the last choice. It also sets `WINEDLLOVERRIDES=…=n,b`.

Each game can choose its own runner, Proton or Wine build, graphics layers and Proton flags. Options left on Default follow the defaults in Settings and on the Runners page.

`GcGamescopeOptions` offers window mode, resolutions, upscaling, sharpness, scaling, frame limit and a few switches, all editing one argument line (`GcGamescope.js`) that can also be typed by hand; arguments it does not know are kept.

gamescope options left unset are `-W <width> -H <height> -f` for the focused display, read at launch. The line written into Steam's launch options is fixed at the moment you save it.

### Graphics card

On a computer with two cards, games run on the dedicated one unless Settings or the game says otherwise (`gc_gpu`, detection shared with the performance overlay). NVIDIA's own driver gets `__NV_PRIME_RENDER_OFFLOAD`, `__VK_LAYER_NV_optimus` and `__GLX_VENDOR_LIBRARY_NAME`; Mesa drivers get `DRI_PRIME`. A game's own environment variables win. Steam games get these in the launch line, so they apply once it is saved in Steam. With gamescope on, gamescope gets the same variables. None of this has been tried on a real two-card computer yet.

### ProtonDB launch lines

**Use** on a community report keeps what is about the game and replaces what is about the reporter's computer: graphics card variables and `prime-run` become the Graphics card setting, variables naming the reporter's exact card are dropped, and gamescope gets this screen's resolution, with the frame limit capped at its refresh rate.

## Linux compatibility

- `gc_compat`: ProtonDB summaries (Steam games, cached a week), AreWeAntiCheatYet's `games.json` (cached a day), and Steam's own native-Linux and Steam Deck flags from `appinfo.vdf`. Only Steam app ids are sent.
- `gc_protondb`: community reports from ProtonDB's monthly ODbL export, downloaded only when you ask ("Get reports" on a game page). It is parsed in its own process and indexed for your games in `~/.cache/ii-gamecenter/protondb-reports.json`. A report's launch options become game settings only when they are plain variables, known wrappers (gamemoderun, mangohud, gamescope) and game arguments; anything else is shown and never run.
- Steam launch options can be saved straight into `userdata/<id>/config/localconfig.vdf`. This only happens while Steam is closed (or after it quits on request): only that value is changed, the file is re-parsed to check nothing else moved, and a backup is kept as `localconfig.vdf.ii-gamecenter.bak`.

## MangoHud

Settings > MangoHud writes Games' own `~/.local/share/ii-gamecenter/mangohud/MangoHud.conf` (layout, corner, start hidden). Every launch, and the Steam launch line, points MangoHud at it with `MANGOHUD_CONFIGFILE`. If `~/.config/MangoHud/MangoHud.conf` exists, yours is used instead and these settings are off. The hero's MangoHud button turns it on for one game; Shift_R+F12 shows or hides it while you play. There is no live toggle from the shell: `mangohudctl` only reaches gamescope's mangoapp.

## Shell tie-ins (`gc_shell`)

- Store installs, Runner downloads and the ProtonDB build show in the island's progress activity (`org.kde.JobViewServer` at `/ProgressServer`).
- A game run from Games tells you how long you played when it closes (a minute or more; Settings > Library).
- Now playing: `services/GameCenterSession.qml` and the island activity `gameCenter`. gc_run writes `run/<id>.json`, which counts while its pid lives. A Steam launch writes `run/<id>.steam`, which counts while a `steam_app_<appid>` window is open, with two minutes' grace to appear. Native Linux Steam games keep their own window class, so they only show for that grace period. Both paths ping the shell with `qs -c ii ipc call gamecenter runningChanged`; there is no polling.
