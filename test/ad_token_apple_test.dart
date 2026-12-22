import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:raha_adsense/src/network/ad_token_source.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _appId = '743e8c4b-08e0-4152-877e-e035f7d92d9a';

final _token = 'h.${base64Url.encode(utf8.encode(jsonEncode({
      'iat': 1000,
      'exp': 2800,
    })))}.s';

final class _Server implements HttpClientAdapter {
  final requests = <RequestOptions>[];
  var nonces = 0;
  // Keys the server has registered.
  final known = <String>{};
  int attestStatus = 200;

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
    final data = options.data as Map?;
    final (int status, Object body) = switch (path) {
      _ when path.endsWith('/token/challenge') => (
          200,
          {'nonce': 'n${nonces++}'},
        ),
      _ when path.endsWith('/token/attest-key') => (
          attestStatus,
          attestStatus == 200
              ? () {
                  known.add(data!['keyId'] as String);
                  return {'registered': true};
                }()
              : {'reason': 'development_environment'},
        ),
      _ when path.endsWith('/token') => known.contains(data!['keyId'])
          ? (200, {'token': _token})
          : (403, {'reason': 'unknown_key'}),
      _ => (204, ''),
    };
    return ResponseBody.fromString(jsonEncode(body), status);
  }

  @override
  void close({bool force = false}) {}
}

final class _Attestor implements RahaAppleAttestor {
  var keys = 0;
  var attestations = 0;

  @override
  Future<String> generateKey() async => 'key-${++keys}';

  @override
  Future<String> attestKey(String keyId, String challenge) async {
    attestations++;
    return 'attest-$keyId-$challenge';
  }

  @override
  Future<String> generateAssertion(String keyId, String challenge) async =>
      'assert-$keyId-$challenge';
}

void main() {
  late _Server server;
  late _Attestor attestor;
  late Dio dio;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    server = _Server();
    attestor = _Attestor();
    dio = Dio(BaseOptions(
      baseUrl: 'https://api.test',
      responseType: ResponseType.plain,
      validateStatus: (_) => true,
    ))
      ..httpClientAdapter = server;
  });

  RahaAdTokenSource source() => RahaAdTokenSource(
        dio: dio,
        appId: _appId,
        isApple: true,
        appleAttestor: attestor,
      );

  test('registers the key once, then mints with assertions', () async {
    final tokens = source();
    expect(await tokens.token(), _token);

    final attest = server.to('/token/attest-key').single;
    expect(attest.data, {
      'appId': _appId,
      'keyId': 'key-1',
      'nonce': 'n0',
      'attestationObject': 'attest-key-1-n0',
    });
    expect(server.to('/ad-requests/token').single.data, {
      'appId': _appId,
      'platform': 'ios',
      'nonce': 'n1',
      'keyId': 'key-1',
      'attestation': 'assert-key-1-n1',
    });

    // A new source of the same install reuses the key.
    expect(await source().token(), _token);
    expect(attestor.keys, 1);
    expect(server.to('/token/attest-key'), hasLength(1));
  });

  test('registers again when the server no longer knows the key', () async {
    SharedPreferences.setMockInitialValues(
      {'raha_adsense_app_attest_key_id': 'old-key'},
    );

    expect(await source().token(), _token);

    expect(attestor.keys, 1);
    expect(server.to('/token/attest-key'), hasLength(1));
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString('raha_adsense_app_attest_key_id'), 'key-1');
  });

  test('gives no token and keeps no key when attestation is refused',
      () async {
    server.attestStatus = 403;

    expect(await source().token(), isNull);

    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString('raha_adsense_app_attest_key_id'), isNull);
    expect(server.to('/ad-requests/token'), isEmpty);
  });
}
