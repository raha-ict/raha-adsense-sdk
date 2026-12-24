import 'dart:convert';
import 'dart:math';

import 'package:clock/clock.dart';
import 'package:dio/dio.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../core/raha_ads_debug_log.dart';

/// Returns a Play Integrity token for [nonce].
typedef RahaAttestor = Future<String?> Function(
  String nonce,
  int cloudProjectNumber,
);

/// Apple App Attest, as the iOS plugin offers it. Challenges are hashed by the
/// plugin; results are base64.
abstract interface class RahaAppleAttestor {
  Future<String> generateKey();
  Future<String> attestKey(String keyId, String challenge);
  Future<String> generateAssertion(String keyId, String challenge);
}

final class _ChannelAppleAttestor implements RahaAppleAttestor {
  const _ChannelAppleAttestor();

  Future<String> _call(String method, Map<String, Object?> arguments) async {
    final result = await _appAttest
        .invokeMethod<String>(method, arguments)
        .timeout(const Duration(seconds: 15));
    if (result == null) throw const _MintFailure('App Attest returned nothing');
    return result;
  }

  @override
  Future<String> generateKey() => _call('generateKey', const {});

  @override
  Future<String> attestKey(String keyId, String challenge) =>
      _call('attestKey', {'keyId': keyId, 'challenge': challenge});

  @override
  Future<String> generateAssertion(String keyId, String challenge) =>
      _call('generateAssertion', {'keyId': keyId, 'challenge': challenge});
}

const _channel = MethodChannel('raha_adsense/play_integrity');
const _appAttest = MethodChannel('raha_adsense/app_attest');
const _keyIdPreference = 'raha_adsense_app_attest_key_id';
// Longest an ad request waits for a first token; the mint carries on after it.
const _maxWait = Duration(seconds: 2);
// A token this close to expiring is replaced in the background.
const _refreshAhead = Duration(minutes: 5);
const _expiryMargin = Duration(minutes: 2);
const _maxBackoff = Duration(hours: 1);

Future<String?> _playIntegrity(String nonce, int cloudProjectNumber) {
  return _channel.invokeMethod<String>('requestToken', {
    'nonce': nonce,
    'cloudProjectNumber': cloudProjectNumber,
  }).timeout(const Duration(seconds: 10));
}

/// Gets and caches the Ad Token that proves ad requests come from this app.
///
/// Never throws: without a token the ad is requested without one, and the
/// server decides whether that is enough.
final class RahaAdTokenSource {
  RahaAdTokenSource({
    required Dio dio,
    required this.appId,
    RahaAttestor attest = _playIntegrity,
    RahaAppleAttestor appleAttestor = const _ChannelAppleAttestor(),
    this.isApple = false,
    this.debugLogs = false,
  })  : _dio = dio,
        _attest = attest,
        _apple = appleAttestor;

  final Dio _dio;
  final String appId;
  final RahaAttestor _attest;
  final RahaAppleAttestor _apple;

  /// True on iOS, where App Attest replaces Play Integrity.
  final bool isApple;
  final bool debugLogs;

  String? _token;
  DateTime? _expiresAt;
  DateTime? _retryAt;
  Future<void>? _pending;
  bool _slowMint = false;
  int _failures = 0;

  /// A usable token, or null. The token covers every placement of the app.
  Future<String?> token() async {
    final current = _cached;
    final expiring = current != null &&
        !clock.now().isBefore(_expiresAt!.subtract(_refreshAhead));
    if ((current == null || expiring) && !_backingOff) {
      // One mint at a time: each spends a nonce and Play Integrity quota.
      if (_pending == null) {
        _slowMint = false;
        _pending = _mint().whenComplete(() {
          _pending = null;
        });
      }
      // Only a request with no usable token waits, and only until one caller
      // has waited the full time: a hung mint must not delay every later ad.
      if (current == null && !_slowMint) {
        await _pending!.timeout(_maxWait, onTimeout: () => _slowMint = true);
      }
    }
    return _cached;
  }

  /// The token from a mint that a request did not wait for, once it finishes.
  Future<String?> lateToken() async {
    await _pending;
    return _cached;
  }

  /// True while a token is being minted or is already there.
  bool get mayHaveToken => _pending != null || _cached != null;

  /// Forgets the token after the server refused it, for example because it
  /// was revoked. The next call mints a new one, unless it is backing off.
  void invalidate() {
    _token = null;
    _expiresAt = null;
  }

  void dispose() => _dio.close(force: true);

  String? get _cached =>
      _expiresAt != null && clock.now().isBefore(_expiresAt!) ? _token : null;

  bool get _backingOff => _retryAt != null && clock.now().isBefore(_retryAt!);

  Future<void> _mint() async {
    try {
      final body = isApple ? await _mintApple() : await _mintAndroid();
      final token = body['token'] as String;
      _expiresAt = clock.now().add(_lifetime(token) - _expiryMargin);
      _token = token;
      _retryAt = null;
      _failures = 0;
    } on MissingPluginException {
      _fail('the attestation plugin is missing', _maxBackoff);
    } on PlatformException catch (error) {
      _fail('attestation error ${error.message}');
    } on _MintFailure catch (error) {
      // A refusal will not change on its own, and repeating it uses up the
      // limit this device shares with others on the same IP.
      _fail(error.reason, error.status == 403 ? _maxBackoff : null);
    } on Object catch (error) {
      _fail(error.runtimeType.toString());
    }
  }

  Future<String> _newNonce() async {
    final challenge = await _post(
      '/api/v1/ad-requests/token/challenge',
      const <String, Object?>{},
    );
    return challenge['nonce'] as String;
  }

  // The key is made and attested once per install; every mint after that
  // sends an assertion. After a reinstall the server no longer knows the key,
  // so one new registration is tried.
  Future<Map<String, Object?>> _mintApple() async {
    final preferences = await SharedPreferences.getInstance();
    var keyId = preferences.getString(_keyIdPreference);
    for (var attempt = 0; attempt < 2; attempt++) {
      if (keyId == null) {
        keyId = await _apple.generateKey();
        final nonce = await _newNonce();
        await _post('/api/v1/ad-requests/token/attest-key', {
          'appId': appId,
          'keyId': keyId,
          'nonce': nonce,
          'attestationObject': await _apple.attestKey(keyId, nonce),
        });
        await preferences.setString(_keyIdPreference, keyId);
      }
      final nonce = await _newNonce();
      try {
        return await _post('/api/v1/ad-requests/token', {
          'appId': appId,
          'platform': 'ios',
          'nonce': nonce,
          'keyId': keyId,
          'attestation': await _apple.generateAssertion(keyId, nonce),
        });
      } on _MintFailure catch (error) {
        if (attempt == 0 && error.reason.endsWith('unknown_key')) {
          await preferences.remove(_keyIdPreference);
          keyId = null;
          continue;
        }
        rethrow;
      }
    }
    throw const _MintFailure('App Attest registration did not hold');
  }

  Future<Map<String, Object?>> _mintAndroid() async {
    final challenge = await _post(
      '/api/v1/ad-requests/token/challenge',
      // The API rejects a JSON request with no body.
      const <String, Object?>{},
    );
    final project = int.tryParse('${challenge['cloudProjectNumber']}');
    if (project == null) {
      throw const _MintFailure('attestation is not configured on the server');
    }
    final nonce = challenge['nonce'] as String;
    final attestation = await _attest(nonce, project);
    if (attestation == null) {
      throw const _MintFailure('Play Integrity returned no token');
    }
    // Never retried as is: the server has already used the nonce up.
    return _post('/api/v1/ad-requests/token', {
      'appId': appId,
      'platform': 'android',
      'nonce': nonce,
      'attestation': attestation,
    });
  }

  Future<Map<String, Object?>> _post(
    String path, [
    Map<String, Object?>? data,
  ]) async {
    final response = await _dio.post<String>(path, data: data);
    final status = response.statusCode;
    Object? body;
    try {
      body = jsonDecode(response.data ?? '');
    } on FormatException {
      body = null;
    }
    if (status == 200 && body is Map) return body.cast<String, Object?>();
    final reason = body is Map ? body['reason'] : null;
    throw _MintFailure('HTTP $status ${reason ?? ''}'.trim(), status);
  }

  // Taken from the token itself, so a wrong device clock does not matter.
  Duration _lifetime(String token) {
    final payload = token.split('.')[1];
    final claims = jsonDecode(
      utf8.decode(base64Url.decode(base64Url.normalize(payload))),
    ) as Map;
    return Duration(seconds: (claims['exp'] as int) - (claims['iat'] as int));
  }

  void _fail(String reason, [Duration? wait]) {
    final backoff = wait ??
        Duration(
          seconds: min(30 * (1 << min(_failures, 7)), _maxBackoff.inSeconds),
        );
    _failures++;
    _retryAt = clock.now().add(backoff);
    if (debugLogs) {
      rahaAdsDebugLog('event=ad_token_failure reason="$reason"');
    }
  }
}

final class _MintFailure implements Exception {
  const _MintFailure(this.reason, [this.status]);

  final String reason;
  final int? status;
}
