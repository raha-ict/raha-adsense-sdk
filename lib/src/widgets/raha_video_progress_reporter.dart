import 'dart:async';
import 'dart:math' as math;

import 'package:clock/clock.dart';
import 'package:video_player/video_player.dart';

import '../models/ad_response.dart';
import '../models/models.dart';

/// Reports how long a Raha video ad actually played, for any video player.
///
/// Use this when the ad plays in a player other than `video_player` (for
/// example better_player). Call [update] with the player's state whenever it
/// changes (play, pause, buffering, position updates, end):
///
/// ```dart
/// final tracker = RahaVideoProgressTracker(ad);
/// // On every player event:
/// tracker.update(
///   isPlaying: value.isPlaying,
///   isBuffering: value.isBuffering,
///   position: value.position,
///   duration: value.duration,
/// );
/// // When the viewer presses skip:          tracker.skip();
/// // When the ad is stopped or replaced:    tracker.dispose();
/// ```
///
/// Watch time counts only real playback, excluding pauses and buffering.
/// `start`, `q25`, `q50`, `q75` and `complete` are sent from the reported
/// position, and `progress` when playback stops before the end. Everything is
/// a no-op when the ad has no progress tracking.
class RahaVideoProgressTracker {
  RahaVideoProgressTracker(this.ad);

  final RahaVideoAdResponse ad;

  static const _milestones = <RahaVideoProgressEvent>[
    RahaVideoProgressEvent.start,
    RahaVideoProgressEvent.q25,
    RahaVideoProgressEvent.q50,
    RahaVideoProgressEvent.q75,
  ];

  final Stopwatch _watched = clock.stopwatch();
  int _nextMilestone = 0;
  int _sentWatchedMs = -1;
  bool _finished = false;
  bool _disposed = false;

  /// How long the ad has actually been playing.
  Duration get watched => _watched.elapsed;

  /// Report the player's current state.
  ///
  /// [duration] falls back to the ad's creative duration when the player does
  /// not know it yet. Pass [isCompleted] when the player reports the end.
  void update({
    required bool isPlaying,
    bool isBuffering = false,
    required Duration position,
    Duration? duration,
    bool isCompleted = false,
  }) {
    if (_disposed || !ad.hasProgressTracking) return;
    final effectiveDuration =
        duration == null || duration <= Duration.zero ? ad.duration : duration;
    final durationMs = effectiveDuration.inMilliseconds;
    final positionMs = position.inMilliseconds;
    final playing = isPlaying && !isBuffering;

    // Only real playback counts toward watch time.
    if (playing && !_watched.isRunning) _watched.start();
    if (!playing && _watched.isRunning) _watched.stop();
    if (_finished) return;

    if (isCompleted || (durationMs > 0 && positionMs >= durationMs)) {
      _finished = true;
      _send(RahaVideoProgressEvent.complete);
      return;
    }
    if (!isPlaying) {
      // Some players pause before they report the end, so wait a microtask to
      // avoid a `progress` ping right before `complete`.
      scheduleMicrotask(flush);
      return;
    }
    if (isBuffering) return;

    final reached =
        durationMs > 0 ? math.min(3, (positionMs * 4) ~/ durationMs) : 0;
    if (reached >= _nextMilestone) {
      _nextMilestone = reached + 1;
      _send(_milestones[reached]);
    }
  }

  /// Report the viewer pressing the skip button.
  ///
  /// The backend counts a skip only after 5 seconds of playback.
  void skip() {
    if (_disposed || _finished || _nextMilestone == 0) return;
    if (!ad.hasProgressTracking) return;
    _finished = true;
    _watched.stop();
    _send(RahaVideoProgressEvent.skip);
  }

  /// Report watch time when playback is interrupted before completing.
  ///
  /// It sends nothing if nothing has played since the last report.
  void flush() {
    if (_disposed || _finished || _nextMilestone == 0) return;
    if (!ad.hasProgressTracking) return;
    if (_watched.elapsedMilliseconds == _sentWatchedMs) return;
    _send(RahaVideoProgressEvent.progress);
  }

  /// Flush any unreported watch time and stop tracking.
  void dispose() {
    if (_disposed) return;
    flush();
    _disposed = true;
    _watched.stop();
  }

  void _send(RahaVideoProgressEvent event) {
    _sentWatchedMs = _watched.elapsedMilliseconds;
    reportRahaVideoProgress(
      ad,
      event,
      Duration(milliseconds: _sentWatchedMs),
    ).ignore();
  }
}

/// Reports how long a Raha video ad played in a `video_player`
/// [VideoPlayerController].
///
/// [RahaVideoAd] uses this automatically. Attach it yourself only when you
/// play a [RahaVideoAdResponse] from `RahaAdsense.adRequest` in your own
/// [VideoPlayerController]:
///
/// ```dart
/// final reporter = RahaVideoProgressReporter(ad, controller);
/// // On skip:            reporter.skip();
/// // On app background:  reporter.flush();
/// // When done:          reporter.dispose();
/// ```
///
/// For other players, use [RahaVideoProgressTracker]. The reporter does not
/// observe the app lifecycle, so call [flush] when the app goes to the
/// background.
class RahaVideoProgressReporter {
  RahaVideoProgressReporter(this.ad, this.controller)
      : _tracker = RahaVideoProgressTracker(ad) {
    if (!ad.hasProgressTracking) return;
    controller.addListener(_onPlayerChanged);
    _onPlayerChanged();
  }

  final RahaVideoAdResponse ad;
  final VideoPlayerController controller;
  final RahaVideoProgressTracker _tracker;

  /// How long the ad has actually been playing.
  Duration get watched => _tracker.watched;

  void _onPlayerChanged() {
    final value = controller.value;
    _tracker.update(
      isPlaying: value.isPlaying,
      isBuffering: value.isBuffering,
      position: value.position,
      duration: value.duration,
      isCompleted: value.isCompleted,
    );
  }

  /// Report the viewer pressing the skip button.
  ///
  /// The backend counts a skip only after 5 seconds of playback.
  void skip() => _tracker.skip();

  /// Report watch time when playback is interrupted before completing.
  ///
  /// Call this when the app goes to the background. It sends nothing if
  /// nothing has played since the last report.
  void flush() => _tracker.flush();

  /// Flush any unreported watch time and stop listening to the controller.
  void dispose() {
    _tracker.dispose();
    controller.removeListener(_onPlayerChanged);
  }
}
