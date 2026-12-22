# Sonora mobile

Flutter app for iPhone and Android over the desktop `music` crate. See
`docs/superpowers/specs/2026-12-21-mobile-flutter-design.md`.

Phase 0 is a throwaway spike: search YouTube Music and play a track through the desktop engine.

```sh
flutter_rust_bridge_codegen generate   # after changing rust/src/api
flutter build linux --debug
```

CI (`.github/workflows/mobile.yml`) builds the unsigned IPA and the Android APK.

Install the IPA from the `Sonora-iPhone-unsigned` artifact with a sideloading tool such as iLoader.
