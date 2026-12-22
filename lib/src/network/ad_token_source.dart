import 'dart:convert';
import 'dart:math';

import 'package:clock/clock.dart';
import 'package:dio/dio.dart';
import 'package:flutter/services.dart';

import '../core/raha_ads_debug_log.dart';

/// Returns a Play Integrity token for [nonce].
typedef RahaAttestor = Future<String?> Function(
  String nonce,
  int cloudProjectNumber,
);

const _channel = MethodChannel('raha_adsense/play_integrity');
// The server covers at most this many placements with one token.
const _maxPlacements = 20;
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
    this.debugLogs = false,
  })  : _dio = dio,
        _attest = attest;

  final Dio _dio;
  final String appId;
  final RahaAttestor _attest;
  final bool debugLogs;

  String? _token;
  List<String> _covered = const [];
  DateTime? _expiresAt;
  DateTime? _retryAt;
  Future<void>? _pending;
  int _failures = 0;

  Future<String?> tokenFor(
    String placementId,
    List<String> appPlacementIds,
  ) async {
    // shortcut: one token for the first 20 placements; mint per group once an
    // app has more.
    // Sorted so the same 20 are picked however inventory orders them.
    final covered =
        (List.of(appPlacementIds)..sort()).take(_maxPlacements).toList();
    if (!covered.contains(placementId)) return null;

    final current = _cachedFor(placementId);
    final expiring = current != null &&
        !clock.now().isBefore(_expiresAt!.subtract(_refreshAhead));
    if ((current == null || expiring) && !_backingOff) {
      // One mint at a time: each spends a nonce and Play Integrity quota.
      _pending ??= _mint(covered).whenComplete(() {
        _pending = null;
      });
      // Only a request with no usable token waits.
      if (current == null) {
        await _pending!.timeout(_maxWait, onTimeout: () {});
      }
    }
    return _cachedFor(placementId);
  }

  void dispose() => _dio.close(force: true);

  String? _cachedFor(String placementId) => _expiresAt != null &&
          clock.now().isBefore(_expiresAt!) &&
          _covered.contains(placementId)
      ? _token
      : null;

  bool get _backingOff => _retryAt != null && clock.now().isBefore(_retryAt!);

  Future<void> _mint(List<String> placementIds) async {
    try {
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
      final body = await _post('/api/v1/ad-requests/token', {
        'appId': appId,
        'placementIds': placementIds,
        'platform': 'android',
        'nonce': nonce,
        'attestation': attestation,
      });
      final token = body['token'] as String;
      _expiresAt = clock.now().add(_lifetime(token) - _expiryMargin);
      _token = token;
      _covered = placementIds;
      _retryAt = null;
      _failures = 0;
    } on MissingPluginException {
      _fail('the Play Integrity plugin is missing', _maxBackoff);
    } on PlatformException catch (error) {
      _fail('Play Integrity error ${error.message}');
    } on _MintFailure catch (error) {
      // A refusal will not change on its own, and repeating it uses up the
      // limit this device shares with others on the same IP.
      _fail(error.reason, error.status == 403 ? _maxBackoff : null);
    } on Object catch (error) {
      _fail(error.runtimeType.toString());
    }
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
