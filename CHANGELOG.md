# Changelog

All notable changes to this package are documented in this file.

## [Unreleased]

- Android release builds installed from Google Play prove the app is genuine
  (Play Integrity) and send a short-lived token with ad requests. The package
  now contains Android code and needs `minSdk` 23. One token covers the
  whole app, is sent with the inventory request too, and is dropped after a
  401 so a new one is minted.
- `RahaAdsense.setup(useTestAds: ...)`: sample ads that need no verification
  and earn nothing. On by default in debug builds, off in release builds; a
  failed real request never turns into a sample ad.
- Report video ad watch time to the backend's `videoProgressUrl` (`start`,
  `q25`, `q50`, `q75`, `complete`, `skip`, `progress`).
- `RahaVideoAd.skippable` and `onSkipped`: optional skip button shown after
  5 seconds of playback.
- `RahaVideoProgressReporter` (video_player) and `RahaVideoProgressTracker`
  (any player) for video ads played in a custom player.
- Fix `RahaBannerAd` without `placementId` failing with `ambiguousPlacement`
  when several banner placements share its size; the first one is used.
- Prepare documentation and package metadata for pub.dev publication.
- Clarify README usage examples and changelog release history.

## [2.0.0] - 2026-08-04

### Added

- `RahaNativeAd` support for native ad rendering.
- `RahaInterstitialPresenter` to display interstitial ad responses.

### Changed

- Migrated ad decision parsing to a format-specific backend response.
- Removed assumptions about creative IDs, media URLs, and MIME types in public
  response handling.
- Maintained compatibility with Flutter SDK `3.24.0` and higher.

## [1.0.0] - Initial release

### Added

- Initial Raha Adsense Flutter SDK with setup, manual ad requests, banner ads,
  video ads, placement resolution, signal validation, URL validation, retry,
  and controlled impression/click tracking.
