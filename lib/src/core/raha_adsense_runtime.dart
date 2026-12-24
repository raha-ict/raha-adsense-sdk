import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:crypto/crypto.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:uuid/uuid.dart';

import 'raha_ads_debug_log.dart';
import 'ad_request_log_context.dart';
import '../config/raha_adsense_config.dart';
import '../errors/raha_adsense_exception.dart';
import '../models/ad_response.dart';
import '../models/models.dart';
import '../network/ad_token_source.dart';
import '../network/raha_adsense_api.dart';
import '../network/url_resolver.dart';
import 'placement_registry.dart';

/// Internal runtime for Raha Adsense.
///
/// This class is responsible for loading inventory, resolving placements,
/// requesting ad decisions, and tracking impressions and clicks.
final class RahaAdsenseRuntime {
  RahaAdsenseRuntime({
    required this.config,
    required this.visitorId,
    RahaAdsenseApi? api,
    RahaUrlResolver? resolver,
    RahaAdTokenSource? tokenSource,
  })  : _tokenSource = tokenSource,
        _api = api ??
            RahaAdsenseApi(
              dio: buildRahaDio(config),
              testMode: config.useTestAds,
            ),
        _resolver = resolver ?? RahaUrlResolver(config.endpoints);

  final RahaAdsenseConfig config;
  final String visitorId;
  final RahaAdsenseApi _api;
  final RahaAdTokenSource? _tokenSource;
  final RahaUrlResolver _resolver;
  final Uuid _uuid = const Uuid();

  PlacementRegistry? _registry;
  Future<PlacementRegistry>? _inventoryRefresh;
  bool _disposed = false;

  /// Validate the configured app ID and load the placement registry.
  ///
  /// This method is called once during initial SDK setup.
  Future<void> initialize({CancelToken? cancelToken}) async {
    _validateAppId(config.appId);
    try {
      await _getRegistry(cancelToken: cancelToken, setup: true);
    } on RahaAdsException catch (error) {
      // The first token can take longer than a request waits for it. Setup
      // must not fail then: every ad request loads the inventory again.
      final late =
          error.statusCode == 401 && (_tokenSource?.mayHaveToken ?? false);
      if (!late) rethrow;
    }
  }

  Future<String?> _adToken() async => _tokenSource?.token();

  /// Sends a request with the Ad Token. A 401 means the server no longer
  /// accepts our token (revoked, or its key was rotated out): forget it so the
  /// next call mints a new one. A request sent before the first token arrived
  /// is sent once more with it, unless this is [setup], which must not wait.
  Future<T> _withAdToken<T>(
    Future<T> Function(String? adToken) send, {
    bool setup = false,
  }) async {
    final adToken = await _adToken();
    try {
      return await send(adToken);
    } on RahaAdsException catch (error) {
      if (error.statusCode != 401) rethrow;
      if (adToken != null) {
        _tokenSource?.invalidate();
        rethrow;
      }
      final late = setup ? null : await _tokenSource?.lateToken();
      if (late == null) rethrow;
      return send(late);
    }
  }

  String get visitorIdLogFingerprint =>
      sha256.convert(utf8.encode(visitorId)).toString().substring(0, 12);

  String automaticBannerPlacementId(RahaBannerSize size) =>
      _registry?.resolveBanner(size).id ?? 'banner:${size.wireValue}';

  String automaticNativePlacementId() =>
      _registry?.resolveNative().id ?? 'native';

  String automaticVideoPlacementId() => _registry?.resolveVideo().id ?? 'video';

  /// Request a banner ad decision and convert it into a response object.
  Future<RahaBannerAdResponse?> requestBannerAd({
    required RahaBannerSize size,
    required Map<String, Object?> signals,
    String? language,
    String? dayOfWeek,
    String? timeOfDay,
    Duration? differenceTime,
    CancelToken? cancelToken,
    RahaAdRequestLogContext? requestContext,
  }) async {
    final logContext =
        requestContext ?? RahaAdRequestLogContext.manual('manual_adRequest');
    final registry = await _getRegistry(cancelToken: cancelToken);
    final placement = registry.resolveBanner(size);
    final decision = await _requestDecision(
      placement: placement,
      signals: mergeRequestSignals(
        signals: signals,
        deviceType: config.deviceType,
        os: config.os,
        language: language,
        dayOfWeek: dayOfWeek,
        timeOfDay: timeOfDay,
        differenceTime: differenceTime,
      ),
      cancelToken: cancelToken,
      requestContext: logContext,
    );
    final ad = _buildAdResponse(placement, decision, logContext);
    if (ad == null) return null;
    if (ad is! RahaBannerAdResponse) {
      throw const RahaAdsException(
        RahaAdsErrorCode.invalidResponse,
        'Expected a banner ad response.',
      );
    }
    return ad;
  }

  Future<RahaVideoAdResponse?> requestVideoAd({
    required Map<String, Object?> signals,
    String? language,
    String? dayOfWeek,
    String? timeOfDay,
    Duration? differenceTime,
    CancelToken? cancelToken,
    RahaAdRequestLogContext? requestContext,
  }) async {
    final logContext =
        requestContext ?? RahaAdRequestLogContext.manual('manual_adRequest');
    final registry = await _getRegistry(cancelToken: cancelToken);
    final placement = registry.resolveVideo();
    final decision = await _requestDecision(
      placement: placement,
      signals: mergeRequestSignals(
        signals: signals,
        deviceType: config.deviceType,
        os: config.os,
        language: language,
        dayOfWeek: dayOfWeek,
        timeOfDay: timeOfDay,
        differenceTime: differenceTime,
      ),
      cancelToken: cancelToken,
      requestContext: logContext,
    );
    final ad = _buildAdResponse(placement, decision, logContext);
    if (ad == null) return null;
    if (ad is! RahaVideoAdResponse) {
      throw const RahaAdsException(
        RahaAdsErrorCode.invalidResponse,
        'Expected a video ad response.',
      );
    }
    return ad;
  }

  Future<RahaInterstitialAdResponse?> requestInterstitialAd({
    required Map<String, Object?> signals,
    String? language,
    String? dayOfWeek,
    String? timeOfDay,
    Duration? differenceTime,
    CancelToken? cancelToken,
    RahaAdRequestLogContext? requestContext,
  }) async {
    final logContext =
        requestContext ?? RahaAdRequestLogContext.manual('manual_adRequest');
    final registry = await _getRegistry(cancelToken: cancelToken);
    final placement = registry.resolveInterstitial();
    final decision = await _requestDecision(
      placement: placement,
      signals: mergeRequestSignals(
        signals: signals,
        deviceType: config.deviceType,
        os: config.os,
        language: language,
        dayOfWeek: dayOfWeek,
        timeOfDay: timeOfDay,
        differenceTime: differenceTime,
      ),
      cancelToken: cancelToken,
      requestContext: logContext,
    );
    final ad = _buildAdResponse(placement, decision, logContext);
    if (ad == null) return null;
    if (ad is! RahaInterstitialAdResponse) {
      throw const RahaAdsException(
        RahaAdsErrorCode.invalidResponse,
        'Expected an interstitial ad response.',
      );
    }
    return ad;
  }

  Future<RahaNativeAdResponse?> requestNativeAd({
    required Map<String, Object?> signals,
    String? language,
    String? dayOfWeek,
    String? timeOfDay,
    Duration? differenceTime,
    CancelToken? cancelToken,
    RahaAdRequestLogContext? requestContext,
  }) async {
    final logContext =
        requestContext ?? RahaAdRequestLogContext.manual('manual_adRequest');
    final registry = await _getRegistry(cancelToken: cancelToken);
    final placement = registry.resolveNative();
    final decision = await _requestDecision(
      placement: placement,
      signals: mergeRequestSignals(
        signals: signals,
        deviceType: config.deviceType,
        os: config.os,
        language: language,
        dayOfWeek: dayOfWeek,
        timeOfDay: timeOfDay,
        differenceTime: differenceTime,
      ),
      cancelToken: cancelToken,
      requestContext: logContext,
    );
    final ad = _buildAdResponse(placement, decision, logContext);
    if (ad == null) return null;
    if (ad is! RahaNativeAdResponse) {
      throw const RahaAdsException(
        RahaAdsErrorCode.invalidResponse,
        'Expected a native ad response.',
      );
    }
    return ad;
  }

  Future<RahaAdResponse?> requestAdByPlacementId({
    required String placementId,
    required Map<String, Object?> signals,
    String? language,
    String? dayOfWeek,
    String? timeOfDay,
    Duration? differenceTime,
    CancelToken? cancelToken,
    RahaAdRequestLogContext? requestContext,
  }) async {
    final logContext = requestContext ??
        RahaAdRequestLogContext.manual('manual_requestByPlacementId');
    final registry = await _getRegistry(cancelToken: cancelToken);
    final placement = registry.resolveById(placementId);
    final decision = await _requestDecision(
      placement: placement,
      signals: mergeRequestSignals(
        signals: signals,
        deviceType: config.deviceType,
        os: config.os,
        language: language,
        dayOfWeek: dayOfWeek,
        timeOfDay: timeOfDay,
        differenceTime: differenceTime,
      ),
      cancelToken: cancelToken,
      requestContext: logContext,
    );
    return _buildAdResponse(placement, decision, logContext);
  }

  void dispose() {
    _disposed = true;
    _api.dispose();
    _tokenSource?.dispose();
  }

  Future<RahaAdDecisionDto?> _requestDecision({
    required RahaPlacement placement,
    required Map<String, Object?> signals,
    required RahaAdRequestLogContext requestContext,
    CancelToken? cancelToken,
  }) async {
    final contextFields = requestContext.fields(
      placementId: placement.id,
      format: placement.format.name,
      visitorIdHash: visitorIdLogFingerprint,
    );
    if (config.enableDebugLogs) {
      rahaAdsDebugLog('event=request_start $contextFields');
    }
    try {
      return await _withAdToken(
        (adToken) => _api.requestAd(
          adToken: adToken,
          placementId: placement.id,
          signals: signals,
          visitorId: visitorId,
          visitorIdLogFingerprint: visitorIdLogFingerprint,
          format: placement.format.name,
          requestContext: requestContext,
          debugLogs: config.enableDebugLogs,
          cancelToken: cancelToken,
        ),
      );
    } on Object catch (error) {
      _debugLog(
        'event=request_failure $contextFields '
        'status/error=${_safeErrorSummary(error)}',
      );
      rethrow;
    }
  }

  Map<String, Object?> defaultSignalsForRequest({
    required String deviceType,
    required String os,
    String? language,
    String? dayOfWeek,
    String? timeOfDay,
    Duration? differenceTime,
  }) {
    return mergeRequestSignals(
      signals: const <String, Object?>{},
      deviceType: deviceType,
      os: os,
      language: language,
      dayOfWeek: dayOfWeek,
      timeOfDay: timeOfDay,
      differenceTime: differenceTime,
    );
  }

  /// Fetch the latest placement registry from the backend.
  ///
  /// Concurrent callers share the same in-flight inventory request.
  Future<PlacementRegistry> _getRegistry({
    CancelToken? cancelToken,
    bool setup = false,
  }) async {
    _ensureAlive();
    return _inventoryRefresh ??=
        _refreshRegistry(cancelToken, setup).whenComplete(
      () => _inventoryRefresh = null,
    );
  }

  /// Refresh the placement registry by fetching inventory from the backend.
  ///
  /// If the app ID cannot be found or is configured multiple times, this
  /// method throws a descriptive [RahaAdsException].
  Future<PlacementRegistry> _refreshRegistry(
    CancelToken? cancelToken,
    bool setup,
  ) async {
    // The token goes first: the server shows inventory only with one.
    final inventory = await _withAdToken(
      (adToken) => _api.fetchInventory(
        adToken: adToken,
        cancelToken: cancelToken,
      ),
      setup: setup,
    );
    // Sample inventory has its own app, whatever app ID the developer set.
    final matches = inventory.apps
        .where(
          (app) =>
              config.useTestAds ||
              app.id.toLowerCase() == config.appId.toLowerCase(),
        )
        .toList(growable: false);
    if (matches.isEmpty) {
      throw RahaAdsException(
        RahaAdsErrorCode.inventory,
        'No approved Raha app inventory was found for app ${config.appId}.',
      );
    }
    if (matches.length > 1) {
      throw RahaAdsException(
        RahaAdsErrorCode.inventory,
        'Duplicate Raha app inventory was found for app ${config.appId}.',
      );
    }
    final registry = PlacementRegistry(app: matches.single);
    _registry = registry;
    return registry;
  }

  RahaResolvedAd _resolveCommon(
    RahaPlacement placement,
    RahaAdDecisionDto decision,
    RahaAdRequestLogContext requestContext,
  ) {
    final expected = _expectedDecisionFormat(placement.format);
    if (decision.format != expected) {
      throw const RahaAdsException(
        RahaAdsErrorCode.invalidResponse,
        'Ad decision format does not match the resolved placement.',
      );
    }
    final clickTrackingUrl = decision.clickTrackingUrl?.trim();
    final impressionUrl = decision.impressionUrl?.trim();
    final videoProgressUri = _resolveVideoProgressUri(
      decision,
      placement,
      requestContext,
    );
    return RahaResolvedAd(
      info: RahaAdInfo(
        adId: decision.id,
        format: decision.format.publicFormat,
        placementId: placement.id,
      ),
      decision: decision,
      impressionUri: impressionUrl == null || impressionUrl.isEmpty
          ? null
          : _resolver.resolveTracking(impressionUrl),
      clickTrackingUri: clickTrackingUrl == null || clickTrackingUrl.isEmpty
          ? null
          : _resolver.resolveTracking(clickTrackingUrl),
      impressionEventId: _uuid.v4(),
      isClickable: clickTrackingUrl != null && clickTrackingUrl.isNotEmpty,
      requestContext: requestContext,
      videoProgressUri: videoProgressUri,
    );
  }

  /// Watch time is statistics only, so an unusable progress URL drops
  /// progress reporting instead of the whole ad.
  Uri? _resolveVideoProgressUri(
    RahaAdDecisionDto decision,
    RahaPlacement placement,
    RahaAdRequestLogContext requestContext,
  ) {
    final videoProgressUrl = decision.videoProgressUrl?.trim();
    if (videoProgressUrl == null || videoProgressUrl.isEmpty) return null;
    try {
      return _resolver.resolveTracking(videoProgressUrl);
    } on RahaAdsException catch (error) {
      _debugLog(
        'event=video_progress_url_invalid ${requestContext.fields(
          placementId: placement.id,
          format: decision.format.publicFormat.name,
          visitorIdHash: visitorIdLogFingerprint,
        )} error=${_safeErrorSummary(error)}',
      );
      return null;
    }
  }

  RahaAdResponse? _buildAdResponse(
    RahaPlacement placement,
    RahaAdDecisionDto? decision,
    RahaAdRequestLogContext requestContext,
  ) {
    final contextFields = requestContext.fields(
      placementId: placement.id,
      format: placement.format.name,
      visitorIdHash: visitorIdLogFingerprint,
    );
    if (decision == null) {
      _debugLog('event=request_no_fill $contextFields hasAd=false');
      return null;
    }
    final impressionUrlPresent =
        decision.impressionUrl?.trim().isNotEmpty ?? false;
    _debugLog(
      'event=request_success $contextFields hasAd=true '
      'impressionUrlPresent=$impressionUrlPresent',
    );
    final resolved = _resolveCommon(placement, decision, requestContext);
    return switch (placement.format) {
      RahaInventoryPlacementFormat.banner => _buildBannerAdResponse(
          placement,
          decision,
          resolved,
        ),
      RahaInventoryPlacementFormat.video => _buildVideoAdResponse(
          decision,
          resolved,
        ),
      RahaInventoryPlacementFormat.interstitial =>
        _buildInterstitialAdResponse(decision, resolved),
      RahaInventoryPlacementFormat.native => _buildNativeAdResponse(
          decision,
          resolved,
        ),
      RahaInventoryPlacementFormat.unknown => throw const RahaAdsException(
          RahaAdsErrorCode.invalidResponse,
          'Unsupported placement format.',
        ),
    };
  }

  RahaBannerAdResponse _buildBannerAdResponse(
    RahaPlacement placement,
    RahaAdDecisionDto decision,
    RahaResolvedAd resolved,
  ) {
    final asset = _requireImageAsset(decision, RahaAdDecisionFormat.banner);
    _validateBannerCreativeSize(placement, asset);
    return buildRahaBannerAdResponse(
      info: resolved.info,
      isClickable: resolved.isClickable,
      imageUrl: _resolver.resolveAsset(asset.url),
      width: asset.width,
      height: asset.height,
      recordImpression: resolved.impressionUri == null
          ? () async {}
          : () => _recordImpression(resolved),
      openClick: () => _openClick(resolved),
    );
  }

  RahaVideoAdResponse _buildVideoAdResponse(
    RahaAdDecisionDto decision,
    RahaResolvedAd resolved,
  ) {
    final asset = _requireVideoAsset(decision);
    return buildRahaVideoAdResponse(
      info: resolved.info,
      isClickable: resolved.isClickable,
      videoUrl: _resolver.resolveAsset(asset.url),
      posterUrl: _optionalAssetUrl(asset.posterUrl),
      duration: Duration(seconds: asset.duration),
      hasProgressTracking: resolved.videoProgressUri != null,
      reportProgress: resolved.videoProgressUri == null
          ? (_, __) async {}
          : (event, watched) => _reportVideoProgress(resolved, event, watched),
      recordImpression: resolved.impressionUri == null
          ? () async {}
          : () => _recordImpression(resolved),
      openClick: () => _openClick(resolved),
    );
  }

  RahaInterstitialAdResponse _buildInterstitialAdResponse(
    RahaAdDecisionDto decision,
    RahaResolvedAd resolved,
  ) {
    final asset = _requireImageAsset(
      decision,
      RahaAdDecisionFormat.interstitial,
    );
    return buildRahaInterstitialAdResponse(
      info: resolved.info,
      isClickable: resolved.isClickable,
      imageUrl: _resolver.resolveAsset(asset.url),
      width: asset.width,
      height: asset.height,
      recordImpression: resolved.impressionUri == null
          ? () async {}
          : () => _recordImpression(resolved),
      openClick: () => _openClick(resolved),
    );
  }

  RahaNativeAdResponse _buildNativeAdResponse(
    RahaAdDecisionDto decision,
    RahaResolvedAd resolved,
  ) {
    final asset = _requireNativeAsset(decision);
    return buildRahaNativeAdResponse(
      info: resolved.info,
      isClickable: resolved.isClickable,
      title: asset.title.trim(),
      description: _optionalText(asset.description),
      imageUrl: _optionalAssetUrl(asset.imageUrl),
      iconUrl: _optionalAssetUrl(asset.iconUrl),
      cta: _optionalText(asset.cta),
      recordImpression: resolved.impressionUri == null
          ? () async {}
          : () => _recordImpression(resolved),
      openClick: () => _openClick(resolved),
    );
  }

  void _validateBannerCreativeSize(
    RahaPlacement placement,
    RahaImageAdAssetDto asset,
  ) {
    final size = placement.size?.trim().toLowerCase();
    if (size == null || size.isEmpty) return;
    RahaBannerSize? expected;
    for (final value in RahaBannerSize.values) {
      if (value.wireValue == size) {
        expected = value;
        break;
      }
    }
    if (expected == null) return;
    if (asset.width != expected.width || asset.height != expected.height) {
      throw const RahaAdsException(
        RahaAdsErrorCode.unsupportedCreative,
        'Banner creative dimensions do not match the requested size.',
      );
    }
  }

  /// Ensure the decision contains an image asset for the expected ad format.
  RahaImageAdAssetDto _requireImageAsset(
    RahaAdDecisionDto decision,
    RahaAdDecisionFormat format,
  ) {
    if (decision.format != format || decision.asset is! RahaImageAdAssetDto) {
      throw const RahaAdsException(
        RahaAdsErrorCode.invalidResponse,
        'Expected an image ad asset.',
      );
    }
    return decision.asset as RahaImageAdAssetDto;
  }

  /// Ensure the decision contains a video asset.
  RahaVideoAdAssetDto _requireVideoAsset(RahaAdDecisionDto decision) {
    if (decision.format != RahaAdDecisionFormat.video ||
        decision.asset is! RahaVideoAdAssetDto) {
      throw const RahaAdsException(
        RahaAdsErrorCode.invalidResponse,
        'Expected a video ad asset.',
      );
    }
    return decision.asset as RahaVideoAdAssetDto;
  }

  /// Ensure the decision contains a native ad asset.
  RahaNativeAdAssetDto _requireNativeAsset(RahaAdDecisionDto decision) {
    if (decision.format != RahaAdDecisionFormat.native ||
        decision.asset is! RahaNativeAdAssetDto) {
      throw const RahaAdsException(
        RahaAdsErrorCode.invalidResponse,
        'Expected a native ad asset.',
      );
    }
    return decision.asset as RahaNativeAdAssetDto;
  }

  /// Resolve an optional asset URL, returning `null` when the value is empty.
  Uri? _optionalAssetUrl(String value) {
    final normalized = value.trim();
    if (normalized.isEmpty) return null;
    return _resolver.resolveAsset(normalized);
  }

  /// Trim optional text values and return `null` when the result is empty.
  String? _optionalText(String value) {
    final normalized = value.trim();
    return normalized.isEmpty ? null : normalized;
  }

  RahaAdDecisionFormat _expectedDecisionFormat(
    RahaInventoryPlacementFormat format,
  ) {
    return switch (format) {
      RahaInventoryPlacementFormat.banner => RahaAdDecisionFormat.banner,
      RahaInventoryPlacementFormat.video => RahaAdDecisionFormat.video,
      RahaInventoryPlacementFormat.interstitial =>
        RahaAdDecisionFormat.interstitial,
      RahaInventoryPlacementFormat.native => RahaAdDecisionFormat.native,
      RahaInventoryPlacementFormat.unknown => throw const RahaAdsException(
          RahaAdsErrorCode.invalidResponse,
          'Unsupported placement format.',
        ),
    };
  }

  Future<void> _recordImpression(RahaResolvedAd ad) async {
    final impressionUri = ad.impressionUri;
    if (impressionUri == null) return;
    _debugLog(
      'event=impression_attempt ${ad.requestContext.fields(
        placementId: ad.info.placementId,
        format: ad.info.format.name,
        visitorIdHash: visitorIdLogFingerprint,
      )} eventId=${ad.impressionEventId}',
    );
    try {
      final result = await _api.trackImpression(
        impressionUri,
        eventId: ad.impressionEventId,
      );
      if (!result.isValid) {
        throw RahaAdsException(
          RahaAdsErrorCode.trackingRejected,
          'Raha rejected the impression event.',
        );
      }
      _debugLog(
        'event=impression_success ${ad.requestContext.fields(
          placementId: ad.info.placementId,
          format: ad.info.format.name,
          visitorIdHash: visitorIdLogFingerprint,
        )} '
        'eventId=${ad.impressionEventId}',
      );
    } on Object catch (error) {
      final status = error is RahaAdsException ? error.statusCode : null;
      _debugLog(
        'event=impression_failure ${ad.requestContext.fields(
          placementId: ad.info.placementId,
          format: ad.info.format.name,
          visitorIdHash: visitorIdLogFingerprint,
        )} '
        'eventId=${ad.impressionEventId} '
        'status/error=${status ?? _safeErrorSummary(error)}',
      );
      rethrow;
    }
  }

  Future<void> _reportVideoProgress(
    RahaResolvedAd ad,
    RahaVideoProgressEvent event,
    Duration watched,
  ) async {
    final videoProgressUri = ad.videoProgressUri;
    if (videoProgressUri == null) return;
    final fields = ad.requestContext.fields(
      placementId: ad.info.placementId,
      format: ad.info.format.name,
      visitorIdHash: visitorIdLogFingerprint,
    );
    final watchedMs = watched.inMilliseconds;
    _debugLog(
      'event=video_progress_attempt $fields '
      'progressEvent=${event.wireValue} watchedMs=$watchedMs',
    );
    try {
      await _api.trackVideoProgress(
        videoProgressUri,
        event: event.wireValue,
        watchedMs: watchedMs,
      );
      _debugLog(
        'event=video_progress_success $fields '
        'progressEvent=${event.wireValue} watchedMs=$watchedMs',
      );
    } on Object catch (error) {
      // Watch time is statistics only; a lost ping is recovered by the next.
      final status = error is RahaAdsException ? error.statusCode : null;
      _debugLog(
        'event=video_progress_failure $fields '
        'progressEvent=${event.wireValue} watchedMs=$watchedMs '
        'status/error=${status ?? _safeErrorSummary(error)}',
      );
    }
  }

  void _debugLog(String message) {
    if (config.enableDebugLogs) rahaAdsDebugLog(message);
  }

  Future<void> _openClick(RahaResolvedAd ad) async {
    final clickTrackingUri = ad.clickTrackingUri;
    if (clickTrackingUri == null) {
      final eventId = _uuid.v4();
      _debugLog(
        'event=click_failure ${ad.requestContext.fields(
          placementId: ad.info.placementId,
          format: ad.info.format.name,
          visitorIdHash: visitorIdLogFingerprint,
        )} eventId=$eventId status/error=not_clickable',
      );
      throw const RahaAdsException(
        RahaAdsErrorCode.clickLaunch,
        'This ad has no click destination.',
      );
    }
    final eventId = _uuid.v4();
    _debugLog(
      'event=click_attempt ${ad.requestContext.fields(
        placementId: ad.info.placementId,
        format: ad.info.format.name,
        visitorIdHash: visitorIdLogFingerprint,
      )} eventId=$eventId',
    );
    try {
      final result = await _api.trackClick(
        clickTrackingUri,
        eventId: eventId,
      );
      if (!result.isValid) {
        throw RahaAdsException(
          RahaAdsErrorCode.trackingRejected,
          'Raha rejected the click event.',
        );
      }
      _debugLog(
        'event=click_success ${ad.requestContext.fields(
          placementId: ad.info.placementId,
          format: ad.info.format.name,
          visitorIdHash: visitorIdLogFingerprint,
        )} eventId=$eventId',
      );
      final redirect = result.redirectUrl;
      final uri = _parseTrackedRedirect(redirect);
      final opener = config.clickOpener ?? _launchWithUrlLauncher;
      await Future<void>.sync(() => opener(uri, ad.info));
    } on RahaAdsException catch (error) {
      final status = error.statusCode;
      _debugLog(
        'event=click_failure ${ad.requestContext.fields(
          placementId: ad.info.placementId,
          format: ad.info.format.name,
          visitorIdHash: visitorIdLogFingerprint,
        )} eventId=$eventId '
        'status/error=${status ?? _safeErrorSummary(error)}',
      );
      rethrow;
    } on Object catch (error) {
      final wrapped = RahaAdsException(
        RahaAdsErrorCode.clickLaunch,
        'Custom Raha click opener failed.',
        cause: error,
      );
      _debugLog(
        'event=click_failure ${ad.requestContext.fields(
          placementId: ad.info.placementId,
          format: ad.info.format.name,
          visitorIdHash: visitorIdLogFingerprint,
        )} eventId=$eventId status/error=${_safeErrorSummary(wrapped)}',
      );
      throw wrapped;
    }
  }

  Uri _parseTrackedRedirect(String? value) {
    if (value == null || value.trim().isEmpty) {
      throw const RahaAdsException(
        RahaAdsErrorCode.clickLaunch,
        'Raha click tracking did not return a destination URL.',
      );
    }
    final Uri uri;
    try {
      uri = Uri.parse(value.trim());
    } on FormatException catch (error) {
      throw RahaAdsException(
        RahaAdsErrorCode.clickLaunch,
        'Malformed Raha click destination URL.',
        cause: error,
      );
    }
    if (!uri.isAbsolute ||
        uri.scheme.toLowerCase() != 'https' ||
        uri.host.isEmpty ||
        uri.userInfo.isNotEmpty) {
      throw const RahaAdsException(
        RahaAdsErrorCode.clickLaunch,
        'Invalid Raha click destination URL.',
      );
    }
    return uri;
  }

  Future<void> _launchWithUrlLauncher(Uri destinationUrl, RahaAdInfo _) async {
    final launched = await launchUrl(
      destinationUrl,
      mode: LaunchMode.externalApplication,
    );
    if (!launched) {
      throw const RahaAdsException(
        RahaAdsErrorCode.clickLaunch,
        'Unable to open Raha click destination.',
      );
    }
  }

  void _validateAppId(String value) {
    final pattern = RegExp(
      r'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[1-5][0-9a-fA-F]{3}-'
      r'[89abAB][0-9a-fA-F]{3}-[0-9a-fA-F]{12}$',
    );
    if (!pattern.hasMatch(value)) {
      throw const RahaAdsException(
        RahaAdsErrorCode.invalidConfiguration,
        'Raha appId must be a valid UUID.',
      );
    }
  }

  void _ensureAlive() {
    if (_disposed) {
      throw const RahaAdsException(
        RahaAdsErrorCode.notInitialized,
        'This RahaAdsense runtime has been disposed.',
      );
    }
  }
}

String _safeErrorSummary(Object error) {
  if (error is RahaAdsException) {
    final status = error.statusCode;
    return status == null
        ? error.code.name
        : '${error.code.name} status=$status';
  }
  return error.runtimeType.toString();
}
