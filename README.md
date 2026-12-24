# Raha Adsense

Flutter SDK for Raha banner, video, interstitial, and native advertising on Raha.

This package handles ad setup, request flow, tracking, and impression/click
reporting while exposing a simple integration surface for Flutter apps.

## Features

- Initialize Raha advertising with a single `RahaAdsense.setup(...)` call
- Display banner ads using `RahaBannerAd`
- Display video ads using `RahaVideoAd`
- Show interstitial ads with `RahaInterstitialPresenter`
- Render native ads with `RahaNativeAd`
- Support contextual signals for targeting
- Custom click handling via `clickOpener`
- Built-in retry, URL validation, and viewability policy

## Requirements

- Flutter `>=3.24.0`
- Android `minSdk` 23 or higher
- Dart `>=3.5.0 <4.0.0`

## Installation

Add the package to your `pubspec.yaml`:

```yaml
dependencies:
  raha_adsense: ^2.0.0
```

Then run:

```bash
flutter pub get
```

## Quick Start

Initialize the SDK before loading ads. Production endpoints are used by default:

```dart
await RahaAdsense.setup(
  appId: '743e8c4b-08e0-4152-877e-e035f7d92d9a',
  visitorId: 'your-stable-visitor-id',
  deviceType: 'phone',
  os: 'android',
);
```

Use the development environment only when testing against the dev backend:

```dart
await RahaAdsense.setup(
  appId: '743e8c4b-08e0-4152-877e-e035f7d92d9a',
  visitorId: 'your-stable-visitor-id',
  deviceType: 'phone',
  os: 'android',
  environment: RahaAdsenseEnvironment.development,
);
```

### Banner Ad

```dart
const RahaBannerAd(
  size: RahaBannerSize.mobile320x50,
  signals: {'genre': 'news', 'language': 'fa'},
)
```

If your app has several banner placements of the same size, the banner uses
the first one in your inventory. Pass `placementId` to show a specific one:

```dart
const RahaBannerAd(
  size: RahaBannerSize.leaderboard728x90,
  placementId: 'your-placement-id',
)
```

### Video Ad

```dart
RahaVideoAd(
  signals: const {'genre': 'sports', 'playback_position': 'pre_roll'},
  skippable: true, // show a Skip button after 5 seconds of playback
  onSkipped: (info) => debugPrint('Skipped ${info.adId}'),
)
```

`RahaVideoAd` reports watch time automatically: playback start, the 25/50/75%
milestones, completion, skips, and interrupted playback (pause, background,
dispose). These reports are statistics only and are never billed.

If you play a video ad from `RahaAdsense.adRequest(type: RahaAdFormat.video)`
in your own `VideoPlayerController`, attach a `RahaVideoProgressReporter`:

```dart
final reporter = RahaVideoProgressReporter(ad, controller);
// When the viewer presses your skip button:   reporter.skip();
// When the app goes to the background:        reporter.flush();
// When the player is disposed or replaced:    reporter.dispose();
```

For any other player (for example better_player), use
`RahaVideoProgressTracker` and pass it the player's state on every player
event:

```dart
final tracker = RahaVideoProgressTracker(ad);
// On every player event:
tracker.update(
  isPlaying: value.isPlaying,
  isBuffering: value.isBuffering,
  position: value.position,
  duration: value.duration,
);
// When the viewer presses skip:          tracker.skip();
// When the ad is stopped or replaced:    tracker.dispose();
```

Watch time is attached to the ad's impression, so also call
`ad.recordImpression()` once the ad is playing.

### Native Ad

```dart
const RahaNativeAd(
  signals: {'genre': 'business', 'language': 'fa'},
)
```

### Interstitial Ad

```dart
final ad = await RahaAdsense.adRequest(
  type: RahaAdFormat.interstitial,
  signals: const {'screen': 'article_complete'},
);

if (ad is RahaInterstitialAdResponse && context.mounted) {
  await RahaInterstitialPresenter.show(context: context, ad: ad);
}
```

### Placement ID Request

```dart
final ad = await RahaAdsense.requestByPlacementId(
  placementId: 'your-placement-id',
  signals: const {'screen': 'home'},
);

if (ad is RahaBannerAdResponse) {
  // Render or handle banner response.
}
```

## Custom Click Handling

For embedded systems, STBs, or custom shells, you can provide a custom click
opener during setup. The SDK tracks clicks first and then passes the destination
URL to your opener.

```dart
await RahaAdsense.setup(
  appId: '743e8c4b-08e0-4152-877e-e035f7d92d9a',
  visitorId: 'your-stable-visitor-id',
  deviceType: 'phone',
  os: 'android',
  clickOpener: (destinationUrl, adInfo) async {
    await StbNativeBridge.openAdUrl(destinationUrl.toString());
  },
);
```

The publisher provides a stable `visitorId` during setup. The SDK sends it
with each ad request; the backend manages frequency capping. The integrating
app should retain this identifier across launches.

## API Overview

- `RahaAdsense.setup(...)` — Initialize the SDK with your Raha app ID.
- `RahaAdsense.adRequest(...)` — Request an ad response for interstitials or
  other manual ad flows.
- `RahaAdsense.requestByPlacementId(...)` — Request an ad response for a
  specific Raha placement ID.
- `RahaBannerAd` — Widget for responsive banner ad placements.
- `RahaVideoAd` — Widget for video ad placements, with watch-time reporting
  and an optional skip button.
- `RahaVideoProgressReporter` — Watch-time reporting for video ads played in
  your own `VideoPlayerController`.
- `RahaVideoProgressTracker` — Watch-time reporting for video ads played in
  any other player.
- `RahaNativeAd` — Widget for native ad rendering.
- `RahaInterstitialPresenter.show(...)` — Display an interstitial ad response.

## Notes

The package expects the Raha backend response format to include top-level
fields like `id`, `format`, tracking URLs, and a
format-specific `asset` object.

## Example

For a complete example integration, see the `example/` directory included with
this package.

## License

This package is distributed under the terms of the LICENSE file in this
repository.
