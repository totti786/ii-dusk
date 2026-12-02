# Mediator Korean and Arabic streaming handoff

## Goal and state

The user asked to bring AKO and ArabCity into Mediator and add separate **Korean** and **Arabic** sections beside Anime and Movies & Shows. The implementation is in the working tree on `dev` in `/home/tarek/Projects/ii-dusk`. It has not been committed or installed in the live Quickshell config. There are many pre-existing changes in this working tree, including in Mediator. Preserve them.

Quickshell source lives under `dots/.config/quickshell/ii/`. The live copy is `/home/tarek/.config/quickshell/ii/`. `~/Projects/mediator` points to the Rust crate in the source tree, and `mediator` on PATH runs the installed Quickshell wrapper and binary.

## Implemented in the working tree

- Streaming has Korean and Arabic tabs. Both reuse the Stremio grid, detail page, episode rows, picker, and keyboard navigation. The browser preserves colon-delimited provider IDs when opening history.
- KissKH now accepts `catalog`, `regional-meta`, and `regional-resolve`. Korea's catalog passes `country=2` and uses separate movie and TV categories. Search checks country in title details. Playback uses the provider's exact title and episode IDs, while the existing IMDb resolver remains available.
- `mediator stremio regional {korean|arabic} {movie|series} [QUERY] [SKIP]` serves the catalog. Namespaced Arabic IDs retain their provider type and ID. AKO supplies the primary catalog, and ArabCity's Akwam catalog is a fallback when AKO returns no items.
- Stremio stream parsing, saved picks, mpv, episode options, playlist checks, and the HLS cache now carry the source's Referer, Origin, and User-Agent. Cache keys keep their old format for sources without a custom User-Agent. Direct picks and direct Stremio fallback can run with torrents disabled. The download resolver returns the user agent and the Downloads helper passes it to yt-dlp.
- Config accepts a public AKO URL under `arabicAddon` in `~/.config/ii/stremio.json`. That also contributes AKO to direct Stremio fallback. The optional `directStreamAddons` list is separate from `streamAddons`, whose existing default is Torrentio. Both configured manifest and base URLs are accepted.

## Verified so far

- The previously installed binary passed live `mediator sources` for KissKH, Miruro, and Vidy. The Stremio service package is installed, stopped, and torrents are off in Mediator.
- KissKH returned 10 titles per Korean series and movie page. Perfect Crown metadata identified South Korea, showed 12 episode IDs, and provided details. Colony (2026) appeared in the Korean movie catalog.
- The public AKO manifest URL is saved in `/tmp/mediator-ako-public-manifest.url` during this session. It is the public installation URL from the [AKO listing](https://stremio-addons.net/addons/ako-arabic-addon), not a user credential. If the temporary file expires, retrieve the listing with a normal Chrome User-Agent and extract the `https://akotv.sweenyxq.me/c_…/manifest.json` URL from its HTML.
- The configured AKO manifest exposes both Stremio IMDb streams and provider-native catalogs. ShoofLive Arabic series, ShoofVod Arabic series, VidiPlay Arabic series, and TXCima Arabic movies each returned 24 titles in observed requests. The first ShoofVod title was **المهرج**, id `shoofvod:series~al_1106059`, first episode `shoofvod:ep~vid_1274885`. The add-on returned a direct stream for that episode, and the media URL answered HTTP 200 with the supplied headers. Interstellar and Squid Game S01E01 returned HLS playlists that answered HTTP 200 with those headers.
- [ArabCity](https://arabcity.fly.dev/manifest.json) responded, including its custom types, but its Akwam and AlooyTV Arabic catalogs returned empty lists in every tested live request. No ArabCity playback was confirmed.
- The Python add-on suite passed all 33 tests. The edited QML passed qmlformat parsing. A Rust check and a first release build passed. Rebuild after the last source edits and run the integration checks below before installation.

## Finish and install

1. Build the final Rust tree. Run `cargo check --locked`, `cargo test --locked`, and `cargo build --release --locked` in `~/Projects/mediator`. Add a focused regression test for reading and preserving case-insensitive request headers through the picker and Source. Run `git diff --check`. The first release build recompiled dependencies and took about two minutes. Reusing the target directory avoids rebuilding all dependencies.
2. Test the release binary before changing the live config. Point `MEDIATOR_ADDON_DIR` at the repo's `scripts/mediator-addons` and export `MEDIATOR_AKO_URL` from the temporary public URL file. Run `stremio regional korean series`, `stremio regional arabic series`, then `stremio meta` for a returned title from each. Resolve their actual first video IDs with `stream-resolve stremio:series:<title-id> <episode-id>`. Keep signed media URLs and header values out of logs. A probe should report success and verify HLS/CDN response or play a short sample without overwriting the user's history.
3. Verify the actual QML app with fixtures, including quickly switching tabs, switching Movies/Series, scoped search, pagination, and opening the selected episode. Check that a direct Arabic stream appears and plays with torrents off. Recheck Watch Later and history because Arabic IDs contain colons and may be long. The generic "Direct stream" action should still choose the current title's provider. Use the same window spacing as the existing Streaming toolbar.
4. Check remaining edge cases before calling this complete. The shared QML list process may need stronger request cancellation when changing regional tabs during fetches. AKO search support is not confirmed across all selected catalogs. The Arabic page uses a fixed 24-entry provider offset, while Korean uses 10. Try a real second page. Test valid HLS, progressive MP4, episode switching, and cache resume with custom headers. ArabCity playback requires a nonempty catalog response or a local protocol fixture for validation.
5. Merge the public URL into the user's `~/.config/ii/stremio.json` with an atomic write that preserves existing keys. At this checkpoint the file did not exist. Leave the torrent preference as it is. Install the updated KissKH executable, affected QML, the Downloads helper, and Rust sources in the live tree. Replace the project and live binaries by rename using the final release binary, update the existing helper stamps, and verify checksums and live logs. Check `pgrep -ax mpv` before triggering a Quickshell reload because an active player may be using Mediator's stream proxy. No systemd changes are required.

## Files touched for this task

- `modules/ii/mediator/`: `MediatorBrowser.qml`, `StreamToolbar.qml`, `StremioSection.qml`, `StremioStreamRow.qml`
- `services/StremioService.qml`
- `scripts/mediator-addons/kisskh` and `scripts/ytdl/ytdl.py`
- `scripts/mediatorRs/mediator-rs_src/src/`: `addon.rs`, `browse.rs`, `cli/mod.rs`, `cli/online.rs`, `download.rs`, `episode_switch.rs`, `native_player.rs`, `source.rs`, `stremio.rs`, `stream_cache.rs`

[Stremio stream object and request headers](https://github.com/Stremio/stremio-addon-sdk/blob/master/docs/api/responses/stream.md)
