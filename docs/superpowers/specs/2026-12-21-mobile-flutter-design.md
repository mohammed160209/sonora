# Sonora for iPhone and Android — design

## Intent

Sonora on phones with the desktop app's look, motion and features, adapted to a phone screen.
It does not copy Apple Music or any other app. It must work properly before it looks clever.
The owner develops on Linux with no Mac, sideloads unsigned IPAs, and later wants internal
TestFlight. Android follows from the same codebase.

## Why the previous iOS attempt is being replaced

- The goal was pixel-copying Apple Music; motion was rebuilt from screenshots with measured
  geometry and a custom UIKit presenter, which stayed fragile across 20+ builds.
- It was tuned without ever being looked at: every change was a blind CI round trip from Linux.
- Its Rust core reimplemented the YouTube client instead of using `crates/music`, so desktop
  fixes (notably the proof-of-origin token) never reached it.

## Approaches considered

1. Native SwiftUI, Kotlin later — two UI codebases, and no visual loop without a Mac. Rejected.
2. **Flutter UI over the desktop's Rust `music` crate (chosen).** One UI for iOS and Android,
   a visual loop on Linux (headless golden-image tests), custom-drawn like the GPUI desktop,
   loads the desktop's theme JSON, icon packs, fonts and Fluent strings directly.
3. Compose Multiplatform — younger on iOS, weaker audio plugins and Rust bridge. Rejected.

## Architecture

- `mobile/` — Flutter app (iOS, Android, Linux for development).
- `mobile/rust/` — the bridge crate, a member of the root workspace so it shares the desktop's
  lockfile and `[patch]` pins. It depends on `music` and exposes a small async API through
  flutter_rust_bridge. No provider logic is copied into it.
- Playback uses the desktop engine (`music::engine`, rodio over cpal → CoreAudio / AAudio), so
  normalisation, gapless, equaliser and trim behave as on desktop. `audio_session` sets the
  iOS playback category; `audio_service` drives the lock screen and Control Center.
- YouTube's proof-of-origin token is minted by a hidden web view running the desktop's
  `crates/state/src/potoken.js`, answering `music::potoken::wanted()`.
- `.github/workflows/mobile.yml` builds the unsigned IPA on macOS and the APK on Ubuntu.

## Phases

0. **Proof (throwaway spike):** the crate compiles for iOS and Android; a bare app searches and
   plays YouTube Music on the owner's iPhone, in the background with the screen locked, with
   lock-screen controls. Learn whether token minting is needed on a residential network.
   If this fails, stop and rethink before building screens.
1. Foundation: desktop themes, fonts, icons and strings; navigation shell; mini player; Now
   Playing; desktop animation timings.
2. Screens: Home, Search, album, artist, playlist, Library.
3. Playback depth: queue, synced lyrics, downloads and offline, lock screen polish.
4. Accounts: sign-in, playlist editing, scrobbling, equaliser. Then Subsonic/Navidrome.
5. Android release build and internal TestFlight.

The old `ios/` folder stays until phase 3, then is removed.

## Constraints and non-goals

- No Widevine CDM ships in any artefact (repo rule). Apple Music and Spotify are out of scope
  for mobile v1; Apple Music on iOS would need MusicKit.
- An unofficial YouTube Music client is unlikely to pass App Store or external TestFlight
  review. Internal TestFlight skips review. A public release would lead with Subsonic/Navidrome.
- Physical-phone checks (audio, lock screen, AirPlay, interruptions) are the owner's, per phase.
