//! Phase 0 spike: the smallest bridge that proves the desktop's YouTube provider and playback
//! engine run on a phone. Guest session only, one engine, no queue.

use std::sync::{Arc, Mutex, OnceLock};
use std::time::Duration;

use anyhow::{Context as _, Result, anyhow};
use flutter_rust_bridge::frb;
use music::equalizer::{Curve, EqualizerWriter, Preamp};
use music::{
    Analyzer, Meter, MusicProvider as _, PlaybackConfig, PlaybackEvent, Player, ProviderSession,
    Quality, Transcode,
};

use crate::frb_generated::StreamSink;

/// One search hit, flattened for Dart.
pub struct TrackItem {
    pub id: String,
    pub title: String,
    pub artist: String,
    pub album: String,
    pub duration_ms: u64,
    pub cover: Option<String>,
}

/// What the engine reports, flattened for Dart. `kind` names the `PlaybackEvent` variant.
pub struct EngineEvent {
    pub kind: String,
    pub track_id: Option<String>,
    pub position_ms: u64,
}

struct Core {
    session: ProviderSession,
    player: Box<dyn Player>,
    _equalizer: EqualizerWriter,
}

#[frb(init)]
pub fn init_app() {
    flutter_rust_bridge::setup_default_user_utils();
}

/// Points the desktop crates' data and cache folders inside the app sandbox, then opens a guest
/// YouTube Music session and its playback engine. Must run once before anything else.
pub async fn start(
    data_dir: String,
    cache_dir: String,
    events: StreamSink<EngineEvent>,
) -> Result<()> {
    // `dirs` resolves through XDG on iOS and Android; the defaults point outside the sandbox.
    // SAFETY: called once at launch before any other thread reads the environment.
    unsafe {
        std::env::set_var("HOME", &data_dir);
        std::env::set_var("XDG_DATA_HOME", &data_dir);
        std::env::set_var("XDG_CACHE_HOME", &cache_dir);
        std::env::set_var("XDG_CONFIG_HOME", &data_dir);
    }
    runtime()
        .spawn(async move {
            let provider = music::youtube::YouTubeProvider::new();
            let session = match provider.restore().await? {
                Some(session) => session,
                None => {
                    let (_tx, rx) = tokio::sync::mpsc::unbounded_channel();
                    provider
                        .sign_in(music::SignIn::Anonymous, Arc::new(|_| {}), rx)
                        .await?
                }
            };
            let curve = Curve::new(Preamp::Auto, Vec::new()).map_err(|_| anyhow!("flat curve"))?;
            let equalizer = EqualizerWriter::new(false, curve);
            let config = PlaybackConfig {
                normalisation: true,
                gapless: true,
                position_interval: Duration::from_millis(250),
                gain: 1.0,
                equalizer: equalizer.reader(),
                transcode: Transcode::default(),
                quality: Quality::High,
                meter: Meter::default(),
                analyzer: Analyzer::default(),
                vault: None,
            };
            let (player, mut stream) = session.playback.start(config);
            tokio::spawn(async move {
                while let Some(event) = stream.next().await {
                    if events.add(flatten(&event)).is_err() {
                        break;
                    }
                }
            });
            *core().lock().map_err(|_| anyhow!("core poisoned"))? = Some(Core {
                session,
                player,
                _equalizer: equalizer,
            });
            anyhow::Ok(())
        })
        .await
        .context("cannot start the engine task")?
}

/// Searches YouTube Music for songs.
pub async fn search(query: String) -> Result<Vec<TrackItem>> {
    let api = {
        let core = core().lock().map_err(|_| anyhow!("core poisoned"))?;
        core.as_ref()
            .context("engine not started")?
            .session
            .api
            .clone()
    };
    let tracks = runtime()
        .spawn(async move { api.search(&query).await })
        .await??;
    Ok(tracks
        .into_iter()
        .filter_map(|track| {
            Some(TrackItem {
                id: track.id?,
                title: track.name,
                artist: track.artists,
                album: track.album,
                duration_ms: track.duration.as_millis() as u64,
                cover: track.cover,
            })
        })
        .collect())
}

pub fn play_track(id: String) -> Result<()> {
    with_player(|player| player.load(&id, Duration::ZERO, false))
}

pub fn pause() -> Result<()> {
    with_player(|player| {
        player.pause();
        Ok(())
    })
}

pub fn resume() -> Result<()> {
    with_player(|player| {
        player.play();
        Ok(())
    })
}

pub fn seek(position_ms: u64) -> Result<()> {
    with_player(|player| {
        player.seek(Duration::from_millis(position_ms));
        Ok(())
    })
}

/// The identifier YouTube wants a proof-of-origin token for, if it asked. The app answers with
/// `supply_po_token` once a web view has minted one.
#[frb(sync)]
pub fn po_token_wanted() -> Option<String> {
    music::potoken::wanted()
}

/// Hands a minted token to the provider, or reports that minting failed when `token` is `None`.
#[frb(sync)]
pub fn supply_po_token(binding: String, token: Option<String>) {
    match token {
        Some(token) => {
            music::potoken::give(&binding, token);
            music::potoken::set_warm(true);
        }
        None => music::potoken::failed(),
    }
}

fn with_player(act: impl FnOnce(&dyn Player) -> Result<()>) -> Result<()> {
    let core = core().lock().map_err(|_| anyhow!("core poisoned"))?;
    let core = core.as_ref().context("engine not started")?;
    let _guard = runtime().enter();
    act(core.player.as_ref())
}

fn flatten(event: &PlaybackEvent) -> EngineEvent {
    let (kind, at) = match event {
        PlaybackEvent::Loading { at, .. } => ("loading", *at),
        PlaybackEvent::Playing { at, .. } => ("playing", *at),
        PlaybackEvent::Paused { at, .. } => ("paused", *at),
        PlaybackEvent::Position { at, .. } => ("position", *at),
        PlaybackEvent::Seeked { at, .. } => ("seeked", *at),
        PlaybackEvent::Length { duration, .. } => ("length", *duration),
        PlaybackEvent::Downloaded { .. } => ("downloaded", Duration::ZERO),
        PlaybackEvent::Ended { .. } => ("ended", Duration::ZERO),
        PlaybackEvent::Unavailable { .. } => ("unavailable", Duration::ZERO),
        PlaybackEvent::Throttled { .. } => ("throttled", Duration::ZERO),
        PlaybackEvent::Refused => ("refused", Duration::ZERO),
        PlaybackEvent::Gated => ("gated", Duration::ZERO),
        PlaybackEvent::OutputChanged => ("output-changed", Duration::ZERO),
        PlaybackEvent::Signal { .. } => ("signal", Duration::ZERO),
    };
    EngineEvent {
        kind: kind.to_string(),
        track_id: event.id().map(str::to_string),
        position_ms: at.as_millis() as u64,
    }
}

fn core() -> &'static Mutex<Option<Core>> {
    static CORE: OnceLock<Mutex<Option<Core>>> = OnceLock::new();
    CORE.get_or_init(|| Mutex::new(None))
}

fn runtime() -> &'static tokio::runtime::Runtime {
    static RUNTIME: OnceLock<tokio::runtime::Runtime> = OnceLock::new();
    RUNTIME.get_or_init(|| {
        tokio::runtime::Builder::new_multi_thread()
            .enable_all()
            .build()
            .expect("tokio runtime")
    })
}
