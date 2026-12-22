import 'dart:async';
import 'dart:convert';

import 'package:clock/clock.dart';
import 'package:dio/dio.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:raha_adsense/src/config/raha_adsense_config.dart';
import 'package:raha_adsense/src/config/raha_adsense_endpoints.dart';
import 'package:raha_adsense/src/core/raha_adsense_runtime.dart';
import 'package:raha_adsense/src/models/models.dart';
import 'package:raha_adsense/src/network/ad_token_source.dart';
import 'package:raha_adsense/src/network/raha_adsense_api.dart';

const _appId = '743e8c4b-08e0-4152-877e-e035f7d92d9a';

final _token = 'h.${base64Url.encode(utf8.encode(jsonEncode({
      'iat': 1000,
      'exp': 2800,
    })))}.s';

/// Records every request and answers the four routes the SDK uses here.
final class _Server implements HttpClientAdapter {
  final requests = <RequestOptions>[];
  int mintStatus = 200;
  String? cloudProjectNumber = '123456789012';

  Iterable<RequestOptions> to(String suffix) =>
      requests.where((request) => request.path.endsWith(suffix));

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requests.add(options);
    final path = options.path;
    final (int status, Object body) = switch (path) {
      _ when path.endsWith('/token/challenge') => (
          200,
          {
            'nonce': 'n',
            if (cloudProjectNumber != null)
              'cloudProjectNumber': cloudProjectNumber,
          },
        ),
      _ when path.endsWith('/token') => (
          mintStatus,
          mintStatus == 200 ? {'token': _token} : {'reason': 'unlicensed'},
        ),
      _ when path.endsWith('/inventory') => (
          200,
          {
            'apps': [
              {
                'id': _appId,
                'name': 'App',
                'type': 'mobile_app',
                'placements': [
                  {
                    'id': 'banner-placement',
                    'name': 'Banner',
                    'format': 'banner',
                    'size': '320x50',
                    'currency': 'AFN',
                  },
                ],
              },
            ],
          },
        ),
      _ => (204, ''),
    };
    return ResponseBody.fromString(jsonEncode(body), status);
  }

  @override
  void close({bool force = false}) {}
}

void main() {
  late _Server server;
  late Dio dio;
  late int attestations;

  setUp(() {
    server = _Server();
    attestations = 0;
    dio = Dio(BaseOptions(
      baseUrl: 'https://api.test',
      responseType: ResponseType.plain,
      validateStatus: (_) => true,
    ))
      ..httpClientAdapter = server;
  });

  RahaAdTokenSource source({RahaAttestor? attest}) => RahaAdTokenSource(
        dio: dio,
        appId: _appId,
        attest: attest ??
            (nonce, project) async {
              attestations++;
              return 'proof-$nonce-$project';
            },
      );

  Future<String?> ask(RahaAdTokenSource tokens) =>
      tokens.tokenFor('banner-placement', const ['banner-placement']);

  Future<void> requestAd(RahaAdTokenSource tokens) async {
    final runtime = RahaAdsenseRuntime(
      config: RahaAdsenseConfig.forTesting(
        appId: _appId,
        endpoints: RahaAdsenseEndpoints.forTesting(
          apiOrigin: Uri.parse('https://api.test'),
          cdnBaseUrl: Uri.parse('https://cdn.test/'),
        ),
      ),
      visitorId: 'visitor',
      api: RahaAdsenseApi(dio: dio),
      tokenSource: tokens,
    );
    await runtime.requestBannerAd(
      size: RahaBannerSize.mobile320x50,
      signals: const {},
    );
  }

  test('sends the token on the ad request and nowhere else', () async {
    await requestAd(source());

    final mint = server.to('/ad-requests/token').single;
    expect(mint.data, {
      'appId': _appId,
      'placementIds': ['banner-placement'],
      'platform': 'android',
      'nonce': 'n',
      'attestation': 'proof-n-123456789012',
    });
    for (final request in server.requests) {
      expect(
        request.headers['Authorization'],
        request.path.endsWith('/request/banner-placement')
            ? 'Bearer $_token'
            : isNull,
      );
    }
  });

  for (final (name, arrange) in <(String, void Function(_Server))>[
    ('the mint refuses', (s) => s.mintStatus = 403),
    ('Google is unavailable', (s) => s.mintStatus = 503),
    ('the server has no project', (s) => s.cloudProjectNumber = null),
  ]) {
    test('still requests the ad when $name', () async {
      arrange(server);
      await requestAd(source());

      final request = server.to('/request/banner-placement').single;
      expect(request.headers['Authorization'], isNull);
    });
  }

  test('still requests the ad without the native plugin', () async {
    await requestAd(
      source(attest: (_, __) async => throw MissingPluginException()),
    );

    expect(server.to('/request/banner-placement'), hasLength(1));
  });

  test('does not hold the ad while Play Integrity hangs', () {
    fakeAsync((async) {
      var done = false;
      requestAd(source(attest: (_, __) => Completer<String?>().future))
          .then((_) => done = true);
      async.elapse(const Duration(seconds: 3));

      expect(done, isTrue);
      expect(server.to('/request/banner-placement'), hasLength(1));
    });
  });

  test('refreshes an expiring token without making the caller wait', () async {
    var now = DateTime(2020);
    await withClock(Clock(() => now), () async {
      var calls = 0;
      final tokens = source(
        attest: (_, __) =>
            ++calls == 1 ? Future.value('proof') : Completer<String?>().future,
      );
      await ask(tokens);
      now = now.add(const Duration(minutes: 24));

      expect(await ask(tokens), _token);
      await pumpEventQueue();
      expect(calls, 2);
    });
  });

  test('mints again for a placement the token does not cover', () async {
    final tokens = source();
    await ask(tokens);
    await tokens.tokenFor('new-placement', const ['new-placement']);

    expect(attestations, 2);
  });

  test('sends the challenge with a JSON body', () async {
    await ask(source());

    expect(server.to('/token/challenge').single.data, <String, Object?>{});
  });

  test('parallel callers share one mint', () async {
    final tokens = source();
    final results = await Future.wait([ask(tokens), ask(tokens)]);

    expect(results, [_token, _token]);
    expect(attestations, 1);
  });

  test('mints again only once the token is about to expire', () async {
    var now = DateTime(2020);
    await withClock(Clock(() => now), () async {
      final tokens = source();
      await ask(tokens);
      now = now.add(const Duration(minutes: 22));
      await ask(tokens);
      expect(attestations, 1);

      now = now.add(const Duration(minutes: 7));
      await ask(tokens);
      expect(attestations, 2);
    });
  });

  test('waits an hour after a refusal', () async {
    server.mintStatus = 403;
    var now = DateTime(2020);
    await withClock(Clock(() => now), () async {
      final tokens = source();
      await ask(tokens);
      now = now.add(const Duration(minutes: 59));
      expect(await ask(tokens), isNull);
      expect(attestations, 1);

      now = now.add(const Duration(minutes: 2));
      await ask(tokens);
      expect(attestations, 2);
    });
  });

  test('backs off for longer each time Google is unavailable', () async {
    server.mintStatus = 503;
    var now = DateTime(2020);
    await withClock(Clock(() => now), () async {
      final tokens = source();
      await ask(tokens);
      now = now.add(const Duration(seconds: 31));
      await ask(tokens);
      now = now.add(const Duration(seconds: 31));
      await ask(tokens);

      expect(attestations, 2);
    });
  });
}
