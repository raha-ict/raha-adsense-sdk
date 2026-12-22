import 'package:flutter/foundation.dart';

import '../core/click_opener.dart';
import 'raha_adsense_endpoints.dart';

enum RahaAdsenseEnvironment { production, development }

/// SDK configuration used to build the Raha network client.
final class RahaAdsenseConfig {
  RahaAdsenseConfig.production({
    required this.appId,
    required this.deviceType,
    required this.os,
    this.clickOpener,
    bool? enableDebugLogs,
    this.useTestAds = false,
    RahaAdsenseEnvironment environment = RahaAdsenseEnvironment.production,
  })  : endpoints = _endpointsFor(environment, useTestAds),
        enableDebugLogs = enableDebugLogs ?? kDebugMode,
        requestTimeout = const Duration(seconds: 9);

  @visibleForTesting
  const RahaAdsenseConfig.forTesting({
    required this.appId,
    required this.endpoints,
    this.deviceType = 'unknown',
    this.os = 'unknown',
    this.clickOpener,
    this.enableDebugLogs = false,
    this.useTestAds = false,
    this.requestTimeout = const Duration(seconds: 9),
  });

  final String appId;
  final String deviceType;
  final String os;
  final RahaClickOpener? clickOpener;
  final RahaAdsenseEndpoints endpoints;
  final bool enableDebugLogs;

  /// Serve sample ads from the test routes: no token, nothing billable.
  final bool useTestAds;
  final Duration requestTimeout;

  static RahaAdsenseEndpoints _endpointsFor(
    RahaAdsenseEnvironment environment,
    bool useTestAds,
  ) {
    final endpoints = switch (environment) {
      RahaAdsenseEnvironment.production => RahaAdsenseEndpoints.production,
      RahaAdsenseEnvironment.development => RahaAdsenseEndpoints.development,
    };
    return useTestAds ? endpoints.forTestAds : endpoints;
  }
}
