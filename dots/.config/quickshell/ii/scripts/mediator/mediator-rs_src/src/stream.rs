//! Stream an episode through the anime add-ons (miruro by default), then push it to AniList.
//! The episode number comes from AniList (or local progress); the add-on owns search, the
//! episode list and the stream. The playback is the same native flow as `stream-play`, so
//! resume, the pill and AniList sync all work.
use crate::anilist::{self, SeasonRow};
use crate::anime;
use crate::catalog::Title;
use crate::config::Config;
use crate::notify::{warn, which};
use crate::state::State;
use serde_json::Value;

fn local_next(title: &Title, state: &State, season: i64) -> i64 {
    let progress = state.for_title(&title.id).unwrap_or_default();
    let seasons = title.seasons();
    let best = seasons.get(&(season as i32)).into_iter().flatten().filter_map(|e| {
        let n = e.episode?;
        progress.get(&e.path).filter(|p| p.watched)?;
        Some(e.episode_end.filter(|&x| x != 0).map(|x| x as i64).unwrap_or(n as i64))
    }).max();
    best.map(|n| n + 1).unwrap_or(1)
}

/// (season, AniList id, label, total) from the info cache, or a bare season.
pub fn choose_season(title: &Title, state: &State, rec: Option<&Value>, season: Option<i64>) -> Result<SeasonRow, String> {
    let seasons = rec.map(|r| anilist::media_seasons(title, r)).unwrap_or_default();
    if let Some(s) = season {
        let hit = seasons.iter().find(|x| x.0 == s).cloned();
        if !seasons.is_empty() && hit.is_none() {
            let labels: Vec<_> = seasons.iter().map(|x| x.2.clone()).collect();
            return Err(format!("season {s} is not in the AniList info ({})", labels.join(", ")));
        }
        return Ok(hit.unwrap_or((s, 0, format!("S{s:02}"), None)));
    }
    if seasons.len() == 1 {
        return Ok(seasons[0].clone());
    }
    if !seasons.is_empty() {
        return Ok(anilist::latest_season(title, state, &seasons).unwrap_or_else(|| seasons[0].clone()));
    }
    Ok((1, 0, "S01".into(), None))
}

/// The add-ons' answer to a season title: an explicit pick wins, else a title that matches
/// ignoring punctuation, else the first result.
fn best_match(query: &str, results: &[Value], select: Option<i64>) -> Result<Value, String> {
    if results.is_empty() {
        return Err(format!("the anime add-ons listed nothing for '{query}'"));
    }
    if let Some(n) = select.filter(|&s| s != 0) {
        return results.get((n - 1).max(0) as usize).cloned()
            .ok_or_else(|| format!("there are only {} results", results.len()));
    }
    let key = |t: &str| t.to_lowercase().chars().filter(|c| c.is_alphanumeric()).collect::<String>();
    let wanted = key(query);
    if !wanted.is_empty() {
        if let Some(hit) = results.iter().find(|r| key(r["title"].as_str().unwrap_or("")) == wanted) {
            return Ok(hit.clone());
        }
    }
    Ok(results[0].clone())
}

fn mpv_ready() -> Result<(), String> {
    if which("mpv").is_none() {
        return Err("mpv is required for stream tracking".into());
    }
    Ok(())
}

#[derive(Default)]
pub struct Options {
    pub season: Option<i64>,
    pub episode: Option<i64>,
    pub dub: bool,
    pub quality: String,
    pub select: Option<i64>,
    pub no_sync: bool,
    pub dry_run: bool,
    pub terminal: Option<bool>,
}

pub fn run(title: &Title, state: &State, cfg: &Config, o: &Options) -> Result<i32, String> {
    mpv_ready()?;
    let mut rec = crate::info::find(title);
    if rec.is_none() {
        // streaming is already online; one lookup is worth it for the episode map and AniList ids
        eprintln!("Looking up AniList info…");
        let http = crate::posters::RealHttp::new(15.0);
        let (status, got) = crate::info::fetch(title, &http, &crate::info::Opts::default());
        if status == "error" {
            warn("mediator: could not fetch info; streaming without AniList sync");
        } else {
            rec = got;
        }
    }
    if rec.as_ref().map(|r| r["schema"].as_i64() != Some(crate::info::SCHEMA)).unwrap_or(false) {
        rec = None;
    }

    let (season, media_id, label, mut total) = choose_season(title, state, rec.as_ref(), o.season)?;
    let episode = match o.episode {
        Some(e) => e,
        None => {
            let mut next: Option<i64> = None;
            if media_id != 0 && !cfg.anilist.token.is_empty() && !o.no_sync {
                let (n, _status, api_total, problem) = anilist::next_episode(media_id, cfg, None);
                next = n;
                if next.is_none() && !problem.is_empty() {
                    if problem.contains("already completed") {
                        return Err(problem);
                    }
                    warn(&format!("mediator: {problem}"));
                }
                total = total.filter(|&t| t != 0).or(api_total);
            }
            next.unwrap_or_else(|| local_next(title, state, season))
        }
    };
    if episode < 1 {
        return Err("the episode must be positive".into());
    }
    if let Some(t) = total.filter(|&t| t != 0) {
        if episode > t {
            return Err(format!("{label} has only {t} episodes"));
        }
    }

    let query = anilist::season_title(title, rec.as_ref(), season);
    let results = anime::search(&query).map_err(|e| e.to_string())?;
    let show = best_match(&query, &results, o.select)?;
    let show_id = show["id"].as_str().unwrap_or("").to_string();
    let where_ = if season != 0 { format!("{label}E{episode:02}") } else { "movie".to_string() };
    let source_label = show_id.split(':').next().unwrap_or("the add-on").to_string();

    if o.dry_run {
        let listed = anime::episodes(&show_id).map(|e| e.len()).unwrap_or(0);
        println!("{show_id} {episode}");
        eprintln!("{}: {where_} via {source_label} ({listed} episodes listed)", title.display());
        return Ok(0);
    }

    // the add-on's episode ids are the numbers themselves: the player re-checks the list anyway
    let listed = anime::episodes(&show_id).map_err(|e| e.to_string())?;
    if !listed.iter().any(|e| e["id"] == episode.to_string()) {
        let last = listed.last().and_then(|e| e["id"].as_str().unwrap_or("").to_string().parse::<i64>().ok());
        return Err(match last {
            Some(n) => format!("{label} episode {episode} is not listed (the add-on lists 1–{n})"),
            None => format!("{label} episode {episode} is not listed"),
        });
    }

    eprintln!("Streaming {} {where_} via {source_label}", title.display());
    let poster = show["poster"].as_str().unwrap_or("").to_string();
    Ok(crate::native_play::native_play(cfg, &show_id, &episode.to_string(), crate::native_play::Options {
        title: query, poster, dub: o.dub, quality: o.quality.clone(),
        anilist_id: media_id, season, total: total.unwrap_or(0), no_sync: o.no_sync, queue_next: true,
        ..Default::default()
    }))
}

/// Stream an arbitrary add-on search without pretending it is a library title (no AniList sync).
pub fn run_search(query: &str, episode: Option<i64>, dub: bool, quality: &str, select: Option<i64>, dry_run: bool, _terminal: Option<bool>) -> Result<i32, String> {
    let q = query.trim();
    if q.is_empty() {
        return Err("`stream --search` needs an anime query".into());
    }
    mpv_ready()?;
    if episode.map(|e| e < 1).unwrap_or(false) {
        return Err("the episode must be positive".into());
    }
    let results = anime::search(q).map_err(|e| e.to_string())?;
    let show = best_match(q, &results, select)?;
    let show_id = show["id"].as_str().unwrap_or("").to_string();
    let episode_id = episode.unwrap_or(1).to_string();
    let listed = anime::episodes(&show_id).map_err(|e| e.to_string())?;
    if !listed.iter().any(|e| e["id"] == episode_id) {
        return Err(format!("'{}' lists {} episodes; episode {episode_id} is not one of them",
            show["title"].as_str().unwrap_or(q), listed.len()));
    }
    let source_label = show_id.split(':').next().unwrap_or("the add-on").to_string();
    if dry_run {
        println!("{show_id} {episode_id}");
        eprintln!("{q}: online search via {source_label} (AniList sync disabled)");
        return Ok(0);
    }
    eprintln!("Streaming search {q} via {source_label} (AniList sync disabled)");
    Ok(crate::native_play::native_play(&crate::config::load(), &show_id, &episode_id, crate::native_play::Options {
        title: show["title"].as_str().unwrap_or(q).to_string(),
        poster: show["poster"].as_str().unwrap_or("").to_string(),
        dub, quality: quality.to_string(), no_sync: true, queue_next: true,
        ..Default::default()
    }))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn picks_exact_then_first_then_the_choice() {
        let results = vec![
            serde_json::json!({"id": "miruro:a", "title": "Frieren: Beyond Journey’s End"}),
            serde_json::json!({"id": "miruro:b", "title": "Frieren: Season 2"}),
        ];
        assert_eq!(best_match("Frieren Beyond Journeys End", &results, None).unwrap()["id"], "miruro:a");
        assert_eq!(best_match("Nothing Matches", &results, None).unwrap()["id"], "miruro:a");
        assert_eq!(best_match("x", &results, Some(2)).unwrap()["id"], "miruro:b");
        assert!(best_match("x", &results, Some(9)).is_err());
        assert!(best_match("x", &[], None).is_err());
    }

    #[test]
    fn bare_season_without_info() {
        let t = Title::new("anime/x".into(), "anime", "X".into(), None);
        let d = tempfile::tempdir().unwrap();
        let st = State::open(&d.path().join("p.db")).unwrap();
        assert_eq!(choose_season(&t, &st, None, None).unwrap(), (1, 0, "S01".into(), None));
        assert_eq!(choose_season(&t, &st, None, Some(3)).unwrap().2, "S03");
    }
}
