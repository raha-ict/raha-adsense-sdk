import 'package:clock/clock.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:raha_adsense/raha_adsense.dart';
import 'package:raha_adsense/src/models/ad_response.dart';

void main() {
  late DateTime now;
  late List<(String, int)> sent;

  RahaVideoAdResponse buildAd({bool hasProgressTracking = true}) {
    return buildRahaVideoAdResponse(
      info: const RahaAdInfo(
        adId: 'video-ad',
        format: RahaAdFormat.video,
        placementId: 'video-placement',
      ),
      isClickable: false,
      videoUrl: Uri.parse('https://cdn.example.test/ad.mp4'),
      posterUrl: null,
      duration: const Duration(seconds: 20),
      hasProgressTracking: hasProgressTracking,
      reportProgress: (event, watched) async =>
          sent.add((event.wireValue, watched.inMilliseconds)),
      recordImpression: () async {},
      openClick: () async {},
    );
  }

  void advance(int ms) => now = now.add(Duration(milliseconds: ms));

  Future<void> run(Future<void> Function() body) =>
      withClock(Clock(() => now), body);

  setUp(() {
    now = DateTime.utc(2026);
    sent = [];
  });

  test('reports milestones and completion from player state', () async {
    await run(() async {
      final tracker = RahaVideoProgressTracker(buildAd());
      void play(int positionMs, {Duration? duration}) => tracker.update(
            isPlaying: true,
            position: Duration(milliseconds: positionMs),
            duration: duration,
          );

      play(0);
      advance(5000);
      play(5000, duration: Duration.zero);
      advance(5000);
      play(10000);
      play(10500);
      advance(5000);
      play(15000);
      advance(5000);
      tracker.update(
        isPlaying: false,
        position: const Duration(seconds: 20),
        duration: const Duration(seconds: 20),
      );
      await Future<void>.delayed(Duration.zero);
      tracker.dispose();

      expect(sent, [
        ('start', 0),
        ('q25', 5000),
        ('q50', 10000),
        ('q75', 15000),
        ('complete', 20000),
      ]);
    });
  });

  test('excludes pauses and buffering and dedupes progress', () async {
    await run(() async {
      final tracker = RahaVideoProgressTracker(buildAd());
      tracker.update(isPlaying: true, position: Duration.zero);
      advance(2000);
      tracker.update(
        isPlaying: true,
        isBuffering: true,
        position: const Duration(seconds: 2),
      );
      advance(3000);
      tracker.update(isPlaying: true, position: const Duration(seconds: 2));
      advance(1000);
      tracker.update(isPlaying: false, position: const Duration(seconds: 3));
      await Future<void>.delayed(Duration.zero);
      advance(4000);
      tracker.update(isPlaying: false, position: const Duration(seconds: 3));
      await Future<void>.delayed(Duration.zero);
      tracker.dispose();

      expect(sent, [('start', 0), ('progress', 3000)]);
    });
  });

  test('skip stops reporting', () async {
    await run(() async {
      final tracker = RahaVideoProgressTracker(buildAd());
      tracker.update(isPlaying: true, position: Duration.zero);
      advance(6000);
      tracker.skip();
      advance(1000);
      tracker.update(isPlaying: false, position: const Duration(seconds: 6));
      await Future<void>.delayed(Duration.zero);
      tracker.dispose();

      expect(sent, [('start', 0), ('skip', 6000)]);
    });
  });

  test('does nothing without progress tracking', () async {
    await run(() async {
      final tracker =
          RahaVideoProgressTracker(buildAd(hasProgressTracking: false));
      tracker.update(isPlaying: true, position: Duration.zero);
      advance(6000);
      tracker.skip();
      tracker.dispose();

      expect(sent, isEmpty);
    });
  });
}
