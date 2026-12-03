import 'dart:async';
import 'dart:convert';
import 'dart:developer' as developer;

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/widgets.dart';
import 'package:http/http.dart' as http;

// Conditional imports for WASM compatibility
import 'platform_stub.dart'
    if (dart.library.io) 'platform_io.dart'
    if (dart.library.js_interop) 'platform_web.dart';

// device_info_plus and package_info_plus import dart:io, so they stay out of
// web and WASM builds; see device_context_io.dart.
import 'device_context_stub.dart'
    if (dart.library.io) 'device_context_io.dart'
    if (dart.library.js_interop) 'device_context_web.dart';
import 'event_queue.dart';
import 'feature_flags.dart';
import 'flag_cache.dart';
import 'identity_store.dart';
import 'models/screen_info.dart';
import 'models/track_event.dart';
import 'pattern_matcher.dart';
import 'request_headers.dart';
import 'route_observer.dart';
import 'rybbit_config.dart';
import 'version.dart';

/// The main entry point for the Rybbit Flutter SDK.
///
/// This class provides a singleton interface for tracking analytics events,
/// pageviews, and user interactions in your Flutter application.
///
/// Example usage:
/// ```dart
/// // Initialize the SDK
/// await RybbitFlutter.instance.initialize(RybbitConfig(
///   siteId: 'your-site-id',
///   // Only if your server requires one, and only a key scoped to
///   // writing tracking data:
///   // apiKey: 'your-api-key',
/// ));
///
/// // Track a pageview
/// await RybbitFlutter.instance.trackPageView(pathname: '/home');
///
/// // Track a custom event
/// await RybbitFlutter.instance.trackEvent('button_clicked',
///   properties: {'button_id': 'header_cta'});
///
/// // Track an error
/// await RybbitFlutter.instance.trackError('NetworkError', 'Failed to load data',
///   stackTrace: stackTrace.toString(), fileName: 'api_service.dart');
///
/// // Identify a user with traits
/// await RybbitFlutter.instance.identify('user-123',
///   traits: {'name': 'John', 'plan': 'pro'});
/// ```
class RybbitFlutter with WidgetsBindingObserver {
  static RybbitFlutter? _instance;
  late final RybbitConfig _config;
  late final http.Client _httpClient;
  String? _userId;
  String? _userAgent;
  String? _hostname;
  RouteObserver<PageRoute<dynamic>>? _routeObserver;
  bool _initialized = false;
  EventQueue? _eventQueue;
  IdentityStore? _identityStore;
  StreamSubscription<List<ConnectivityResult>>? _connectivitySub;
  bool _isOnline = true;
  FeatureFlags? _featureFlags;
  HiveFlagCache? _flagCache;
  Future<void> _featureFlagsReady = Future.value();
  String? _currentPathname;
  DateTime? _pausedAt;

  /// Set once the server rejects `visitor_id`, which Rybbit only accepts
  /// from 2.10.0; events are then sent without it.
  bool _visitorIdUnsupported = false;

  /// How long the app has to be away before it starts a new session on the
  /// server, matching Rybbit's 30-minute session timeout.
  static const _sessionTimeout = Duration(minutes: 30);

  RybbitFlutter._internal();

  /// Gets the singleton instance of RybbitFlutter.
  static RybbitFlutter get instance {
    _instance ??= RybbitFlutter._internal();
    return _instance!;
  }

  /// Returns true if the SDK has been initialized.
  bool get isInitialized => _initialized;

  /// Initializes the Rybbit SDK with the provided configuration.
  ///
  /// This must be called before using any tracking methods.
  ///
  /// [config] - The configuration object containing API key, site ID, and other settings.
  ///
  /// Throws an exception if initialization fails.
  Future<void> initialize(RybbitConfig config) async {
    if (_initialized) {
      _log('RybbitFlutter already initialized');
      return;
    }

    _config = config;
    _httpClient = http.Client();

    try {
      await _setupUserAgent();
      await _setupHostname();

      if (_config.persistAnonymousId) {
        try {
          final store = IdentityStore();
          await store.init();
          _identityStore = store;
        } catch (e) {
          // Tracking still works without it; the server then falls back to
          // an IP and user agent hash.
          _log('Failed to load anonymous ID: $e');
        }
      }

      if (_config.enableFeatureFlags) {
        await _setupFeatureFlags();
      }

      if (_observesLifecycle) {
        WidgetsBinding.instance.addObserver(this);
      }

      if (_config.enableOfflineQueue) {
        _eventQueue = EventQueue();
        await _eventQueue!.init();
        _isOnline = await _checkConnectivity();
        _connectivitySub = Connectivity().onConnectivityChanged.listen((
          results,
        ) {
          final wasOnline = _isOnline;
          _isOnline = results.any((r) => r != ConnectivityResult.none);
          if (!wasOnline && _isOnline) {
            unawaited(_flushQueue());
          }
        });
        if (_isOnline) {
          await _flushQueue();
        }
      }

      _initialized = true;
      if (_featureFlags != null) {
        _featureFlagsReady = _refreshFeatureFlags();
      }
      _log('RybbitFlutter initialized successfully');
    } catch (e) {
      _log('Failed to initialize RybbitFlutter: $e');
      rethrow;
    }
  }

  bool get _observesLifecycle =>
      _config.trackAppLifecycle || _featureFlags != null;

  Future<void> _setupFeatureFlags() async {
    final id = anonymousId;
    if (id == null) {
      // The server buckets flags on the anonymous id, and requires one.
      _log('Feature flags need persistAnonymousId; flags stay off');
      return;
    }

    HiveFlagCache? cache;
    try {
      cache = HiveFlagCache();
      await cache.init();
      _flagCache = cache;
    } catch (e) {
      _log('Failed to open feature flag cache: $e');
      cache = null;
    }

    final flags = FeatureFlags(
      client: _httpClient,
      analyticsHost: _config.analyticsHost,
      siteId: _config.siteId,
      headers: _buildHeaders,
      timeout: _config.requestTimeout,
      cache: cache,
      log: _log,
      onExposure: (properties) {
        unawaited(
          trackEvent(
            'feature_flag_exposure',
            properties: properties,
          ).catchError((Object e) => _log('Failed to track exposure: $e')),
        );
      },
    );
    await flags.loadCached(id);
    _featureFlags = flags;
  }

  Future<void> _refreshFeatureFlags() async {
    final flags = _featureFlags;
    final id = anonymousId;
    if (flags == null || id == null) return;

    final screenInfo = _getScreenInfo();
    await flags.refresh(
      FlagEvaluationContext(
        anonymousId: id,
        identifiedUserId: _userId,
        hostname: _hostname,
        pathname: _currentPathname,
        language: normalizeAcceptLanguage(PlatformInfo.localeName),
        screenWidth: screenInfo.width.round(),
        screenHeight: screenInfo.height.round(),
      ),
    );
  }

  /// Attaches the assigned flags and the experiment unit to [event].
  TrackEvent _withFeatureFlags(TrackEvent event) {
    final flags = _featureFlags;
    if (flags == null || !flags.serverEnabled) return event;
    final assigned = flags.eventFlags;
    return event.copyWith(
      featureFlags: assigned.isEmpty ? null : assigned,
      visitorId: _visitorIdUnsupported ? null : anonymousId,
    );
  }

  Future<bool> _checkConnectivity() async {
    final results = await Connectivity().checkConnectivity();
    return results.any((r) => r != ConnectivityResult.none);
  }

  Future<void> _setupUserAgent() async {
    try {
      _userAgent = await deviceUserAgent();
    } catch (e) {
      _log('Failed to setup user agent: $e');
      _userAgent = defaultUserAgent;
    }
  }

  Future<void> _setupHostname() async {
    try {
      final hostname = await deviceHostname();
      _hostname = hostname.isEmpty ? 'flutter-app' : hostname;
    } catch (e) {
      _log('Failed to setup hostname: $e');
      _hostname = 'flutter-app';
    }
  }

  ScreenInfo _getScreenInfo() {
    final window = WidgetsBinding.instance.platformDispatcher.views.first;
    return ScreenInfo(
      width: window.physicalSize.width / window.devicePixelRatio,
      height: window.physicalSize.height / window.devicePixelRatio,
      devicePixelRatio: window.devicePixelRatio,
    );
  }

  /// Tracks a pageview event.
  ///
  /// [pathname] - The page path (e.g., '/home', '/products/123')
  /// [pageTitle] - Optional page title
  /// [referrer] - Optional referrer URL
  /// [queryParams] - Optional query parameters as key-value pairs
  /// [properties] - Optional context for the view, such as the selected tab
  Future<void> trackPageView({
    required String pathname,
    String? pageTitle,
    String? referrer,
    Map<String, String>? queryParams,
    Map<String, dynamic>? properties,
  }) async {
    _ensureInitialized();

    // Check if this path should be skipped
    if (PatternMatcher.shouldSkipPath(pathname, _config.skipPatterns)) {
      _log('Skipping pageview for path: $pathname (matches skip pattern)');
      return;
    }

    _currentPathname = pathname;
    final screenInfo = _getScreenInfo();

    final event = TrackEvent.pageview(
      siteId: _config.siteId,
      properties: properties,
      pathname: pathname,
      hostname: _hostname,
      pageTitle: pageTitle,
      referrer: referrer,
      queryParams: _config.trackQuerystring ? queryParams : null,
      screenWidth: screenInfo.width.round(),
      screenHeight: screenInfo.height.round(),
      userAgent: _userAgent,
      userId: _userId,
      anonymousId: anonymousId,
      language: PlatformInfo.localeName,
    );

    await _sendTrackingEvent(event);
  }

  /// Tracks a custom event.
  ///
  /// [eventName] - The name of the event (e.g., 'button_clicked', 'purchase_completed')
  /// [properties] - Optional additional data as key-value pairs
  /// [pathname] - Optional page path where the event occurred
  /// [pageTitle] - Optional page title where the event occurred
  Future<void> trackEvent(
    String eventName, {
    Map<String, dynamic>? properties,
    String? pathname,
    String? pageTitle,
  }) async {
    _ensureInitialized();

    // Check if this path should be skipped (if pathname is provided)
    if (pathname != null &&
        PatternMatcher.shouldSkipPath(pathname, _config.skipPatterns)) {
      _log('Skipping custom event for path: $pathname (matches skip pattern)');
      return;
    }

    final screenInfo = _getScreenInfo();

    final event = TrackEvent.customEvent(
      siteId: _config.siteId,
      eventName: eventName,
      properties: properties,
      pathname: pathname,
      hostname: _hostname,
      pageTitle: pageTitle,
      screenWidth: screenInfo.width.round(),
      screenHeight: screenInfo.height.round(),
      userAgent: _userAgent,
      userId: _userId,
      anonymousId: anonymousId,
      language: PlatformInfo.localeName,
    );

    await _sendTrackingEvent(event);
  }

  /// Tracks a button press as Rybbit's `button_click` type.
  ///
  /// [text] - Identifies the button. Rybbit matches button-click goals and
  /// funnel steps against it, so keep it stable (e.g. 'add_to_cart')
  /// [properties] - Optional extra data for the click
  /// [pathname] - Optional page path where the button was pressed
  /// [pageTitle] - Optional page title where the button was pressed
  Future<void> trackButtonClick(
    String text, {
    Map<String, dynamic>? properties,
    String? pathname,
    String? pageTitle,
  }) async {
    _ensureInitialized();

    if (pathname != null &&
        PatternMatcher.shouldSkipPath(pathname, _config.skipPatterns)) {
      _log('Skipping button click for path: $pathname (matches skip pattern)');
      return;
    }

    final screenInfo = _getScreenInfo();

    final event = TrackEvent.buttonClick(
      siteId: _config.siteId,
      text: text,
      properties: properties,
      pathname: pathname,
      hostname: _hostname,
      pageTitle: pageTitle,
      screenWidth: screenInfo.width.round(),
      screenHeight: screenInfo.height.round(),
      userAgent: _userAgent,
      userId: _userId,
      anonymousId: anonymousId,
      language: PlatformInfo.localeName,
    );

    await _sendTrackingEvent(event);
  }

  /// Tracks an outbound link click.
  ///
  /// [url] - The destination URL
  /// [text] - Optional link text
  /// [pathname] - Optional page path where the link was clicked
  Future<void> trackOutboundLink(
    String url, {
    String? text,
    String? pathname,
  }) async {
    _ensureInitialized();

    final screenInfo = _getScreenInfo();
    final properties = {'url': url, 'text': ?text, 'target': '_blank'};

    final event = TrackEvent.outbound(
      siteId: _config.siteId,
      outboundProperties: properties,
      pathname: pathname,
      hostname: _hostname,
      screenWidth: screenInfo.width.round(),
      screenHeight: screenInfo.height.round(),
      userAgent: _userAgent,
      userId: _userId,
      anonymousId: anonymousId,
      language: PlatformInfo.localeName,
    );

    await _sendTrackingEvent(event);
  }

  /// Tracks an error event with context and stack trace.
  ///
  /// [errorName] - The type of error (e.g., 'TypeError', 'NetworkError', 'CustomError')
  /// [message] - The error message
  /// [stackTrace] - Optional stack trace string
  /// [fileName] - Optional file name where the error occurred
  /// [lineNumber] - Optional line number where the error occurred
  /// [columnNumber] - Optional column number where the error occurred
  /// [pathname] - Optional page path where the error occurred
  /// [pageTitle] - Optional page title where the error occurred
  Future<void> trackError(
    String errorName,
    String message, {
    String? stackTrace,
    String? fileName,
    int? lineNumber,
    int? columnNumber,
    String? pathname,
    String? pageTitle,
  }) async {
    _ensureInitialized();

    final screenInfo = _getScreenInfo();

    // Truncate message and stack trace as per server validation
    final truncatedMessage = message.length > 500
        ? message.substring(0, 500)
        : message;
    final truncatedStack = stackTrace != null && stackTrace.length > 2000
        ? stackTrace.substring(0, 2000)
        : stackTrace;

    final errorProperties = {
      'message': truncatedMessage,
      'stack': ?truncatedStack,
      'fileName': ?fileName,
      'lineNumber': ?lineNumber,
      'columnNumber': ?columnNumber,
    };

    final event = TrackEvent.error(
      siteId: _config.siteId,
      eventName: errorName,
      errorProperties: errorProperties,
      pathname: pathname,
      hostname: _hostname,
      pageTitle: pageTitle,
      screenWidth: screenInfo.width.round(),
      screenHeight: screenInfo.height.round(),
      userAgent: _userAgent,
      userId: _userId,
      anonymousId: anonymousId,
      language: PlatformInfo.localeName,
    );

    await _sendTrackingEvent(event);
  }

  /// Associates a user ID with future tracking events and sends an identify
  /// call to the Rybbit server.
  ///
  /// This creates an alias linking the anonymous device fingerprint to the
  /// provided [userId], and optionally stores user [traits] (custom properties)
  /// on the server.
  ///
  /// [userId] - A unique identifier for the user
  /// [traits] - Optional custom properties for the user (e.g., name, email, plan)
  Future<void> identify(String userId, {Map<String, dynamic>? traits}) async {
    _ensureInitialized();

    _userId = userId;
    _log('User identified: $userId');

    await _sendIdentify(userId, traits: traits, isNewIdentify: true);

    // Flags can target the user id and the traits just sent.
    if (_featureFlags != null) {
      _featureFlagsReady = _refreshFeatureFlags();
    }
  }

  /// Updates the traits (custom properties) for the current identified user
  /// without creating a new alias.
  ///
  /// The user must be identified first via [identify].
  ///
  /// [traits] - Custom properties to set/update for the user. Setting a value
  /// to null will remove that trait on the server.
  Future<void> setTraits(Map<String, dynamic> traits) async {
    _ensureInitialized();

    if (_userId == null) {
      _log('Cannot set traits: no user identified. Call identify() first.');
      return;
    }

    await _sendIdentify(_userId!, traits: traits, isNewIdentify: false);
  }

  /// Clears the current user ID association.
  void clearUserId() {
    _userId = null;
    if (_initialized) {
      _log('User ID cleared');
      if (_featureFlags != null) {
        _featureFlagsReady = _refreshFeatureFlags();
      }
    }
  }

  /// Gets the currently associated user ID, if any.
  String? get userId => _userId;

  /// The random id that identifies this installation, sent as `anonymous_id`
  /// on every event and identify call.
  ///
  /// Null when [RybbitConfig.persistAnonymousId] is off or before
  /// [initialize] has completed.
  String? get anonymousId => _identityStore?.anonymousId;

  /// Replaces the anonymous id with a new random one, so later events can no
  /// longer be linked to earlier ones on the server.
  ///
  /// Call this together with [clearUserId] when a user logs out or withdraws
  /// consent. Does nothing when [RybbitConfig.persistAnonymousId] is off.
  Future<void> resetAnonymousId() async {
    final store = _identityStore;
    if (store == null) return;
    await store.reset();
    _log('Anonymous ID reset');

    // A new id lands in a new bucket, so flags and exposures start over.
    // The old id's flags are dropped before the request goes out, so there
    // is no need to wait for it.
    if (_featureFlags != null) {
      _featureFlagsReady = _refreshFeatureFlags();
    }
  }

  /// The value of feature flag [key] if it is a [T], otherwise [fallback].
  ///
  /// A boolean flag returns a `bool`, a multivariate flag the variant key as a
  /// `String`. A disabled flag, a visitor outside the rollout, or flags that
  /// haven't loaded yet all give [fallback], so make the fallback the control
  /// experience:
  ///
  /// ```dart
  /// final variant = RybbitFlutter.instance.flag<String>(
  ///   'checkout_cta',
  ///   fallback: 'control',
  /// );
  /// ```
  ///
  /// The first read of each flag value sends a `feature_flag_exposure` event,
  /// which is what counts a visitor into an experiment, so read the flag where
  /// the tested experience is shown. Needs
  /// [RybbitConfig.enableFeatureFlags].
  T? flag<T>(String key, {T? fallback}) {
    final flags = _featureFlags;
    if (!_initialized || flags == null) return fallback;
    return flags.flag<T>(key, fallback: fallback);
  }

  /// Every feature flag assigned to this visitor, without recording
  /// exposures. Empty until flags have loaded.
  Map<String, Object?> get featureFlags => _featureFlags?.all ?? const {};

  /// The payload configured for feature flag [key] or its variant, if any.
  /// Does not record an exposure.
  Object? featureFlagPayload(String key) => _featureFlags?.payload(key);

  /// Completes when the latest feature flag request has finished, whether or
  /// not the server answered. Await it to avoid showing the fallback first:
  ///
  /// ```dart
  /// await RybbitFlutter.instance.featureFlagsReady;
  /// ```
  ///
  /// Flags from the previous launch are available before that, from the
  /// local cache.
  Future<void> get featureFlagsReady => _featureFlagsReady;

  /// Fetches this visitor's feature flags again. The SDK already does this at
  /// startup, after [identify] and [clearUserId], and after
  /// [resetAnonymousId]; call it to pick up changes made in the dashboard
  /// while the app is running.
  Future<void> refreshFeatureFlags() {
    _ensureInitialized();
    if (_featureFlags == null) return Future.value();
    return _featureFlagsReady = _refreshFeatureFlags();
  }

  /// Gets a route observer for automatic screen tracking.
  ///
  /// Add this to your MaterialApp's navigatorObservers to track every pushed,
  /// replaced or revealed page as a screen view. Give your routes a
  /// [RouteSettings.name]; unnamed routes, dialogs and bottom sheets are not
  /// tracked. Does nothing until the SDK is initialized, or when
  /// [RybbitConfig.trackScreenViews] is false.
  RouteObserver<PageRoute<dynamic>> get routeObserver {
    return _routeObserver ??= RybbitRouteObserver(
      isEnabled: () => _initialized && _config.trackScreenViews,
      onScreenView: (name) {
        unawaited(
          trackPageView(pathname: name, pageTitle: name).catchError((Object e) {
            _log('Failed to track screen view: $e');
          }),
        );
      },
    );
  }

  Map<String, String> _buildHeaders() => buildRequestHeaders(
    apiKey: _config.apiKey,
    userAgent: _userAgent,
    language: PlatformInfo.localeName,
  );

  Future<void> _sendTrackingEvent(TrackEvent event) async {
    if (!_initialized) {
      _log('RybbitFlutter not initialized, skipping event');
      return;
    }

    event = _withFeatureFlags(event);

    if (_config.enableOfflineQueue && !_isOnline) {
      await _eventQueue!.enqueue(event.toJson(), maxSize: _config.maxQueueSize);
      _log(
        'Device offline, event queued: ${event.eventName ?? event.type.toString()}',
      );
      return;
    }

    final json = event.toJson();

    int attempts = 0;
    while (attempts < _config.maxRetries) {
      try {
        final response = await _postEvent(json);

        if (response.statusCode >= 200 && response.statusCode < 300) {
          _log(
            'Event tracked successfully: ${event.eventName ?? event.type.toString()}',
          );
          return;
        } else {
          throw HttpException('HTTP ${response.statusCode}: ${response.body}');
        }
      } catch (e) {
        attempts++;
        _log(
          'Failed to track event (attempt $attempts/${_config.maxRetries}): $e',
        );

        if (attempts >= _config.maxRetries) {
          _log(
            'Max retries reached for event: ${event.eventName ?? event.type.toString()}',
          );
          // Only queue on network errors, not server rejections (HttpException).
          if (_config.enableOfflineQueue && e is! HttpException) {
            await _eventQueue!.enqueue(
              event.toJson(),
              maxSize: _config.maxQueueSize,
            );
            _log(
              'Event queued for retry: ${event.eventName ?? event.type.toString()}',
            );
          }
          break;
        }

        await Future.delayed(Duration(milliseconds: 1000 * attempts));
      }
    }
  }

  /// Posts one event to `/api/track`.
  ///
  /// Rybbit before 2.10.0 rejects any field it doesn't know, `visitor_id`
  /// included, with a 400 that would otherwise drop the event. On that answer
  /// the event is sent again without it, and later events leave it out.
  /// Feature flags keep working there; only experiment results need 2.10.
  Future<http.Response> _postEvent(Map<String, dynamic> json) async {
    if (_visitorIdUnsupported) json.remove('visitor_id');

    final url = Uri.parse('${_config.analyticsHost}/api/track');
    Future<http.Response> post() => _httpClient
        .post(url, headers: _buildHeaders(), body: jsonEncode(json))
        .timeout(_config.requestTimeout);

    final response = await post();
    if (json.containsKey('visitor_id') &&
        isUnknownVisitorIdRejection(response.statusCode, response.body)) {
      _visitorIdUnsupported = true;
      _log('Server does not accept visitor_id (Rybbit before 2.10.0)');
      json.remove('visitor_id');
      return post();
    }
    return response;
  }

  Future<void> _flushQueue() async {
    final queue = _eventQueue;
    if (queue == null || queue.isEmpty) return;

    _log('Flushing offline event queue (${queue.length} events)');
    final eventJsonList = await queue.dequeueAll();
    final failed = <Map<String, dynamic>>[];

    for (final eventJson in eventJsonList) {
      try {
        final response = await _postEvent(eventJson);

        if (response.statusCode >= 200 && response.statusCode < 300) {
          _log('Queued event flushed successfully');
        } else {
          _log('Server rejected queued event: HTTP ${response.statusCode}');
        }
      } catch (e) {
        _log('Network error flushing queued event: $e');
        failed.add(eventJson);
      }
    }

    for (final eventJson in failed) {
      await queue.enqueue(eventJson, maxSize: _config.maxQueueSize);
    }
  }

  Future<void> _sendIdentify(
    String userId, {
    Map<String, dynamic>? traits,
    bool isNewIdentify = true,
  }) async {
    final url = Uri.parse('${_config.analyticsHost}/api/identify');
    final body = jsonEncode({
      'site_id': _config.siteId,
      'user_id': userId,
      'anonymous_id': ?anonymousId,
      'traits': ?traits,
      'is_new_identify': isNewIdentify,
    });

    int attempts = 0;
    while (attempts < _config.maxRetries) {
      try {
        final response = await _httpClient
            .post(url, headers: _buildHeaders(), body: body)
            .timeout(_config.requestTimeout);

        if (response.statusCode >= 200 && response.statusCode < 300) {
          _log('Identify sent successfully for user: $userId');
          return;
        } else {
          throw HttpException('HTTP ${response.statusCode}: ${response.body}');
        }
      } catch (e) {
        attempts++;
        _log(
          'Failed to send identify (attempt $attempts/${_config.maxRetries}): $e',
        );

        if (attempts >= _config.maxRetries) {
          _log('Max retries reached for identify: $userId');
          break;
        }

        await Future.delayed(Duration(milliseconds: 1000 * attempts));
      }
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused) {
      _pausedAt = DateTime.now();
    } else if (state == AppLifecycleState.resumed) {
      final pausedAt = _pausedAt;
      _pausedAt = null;
      // Back after the session timed out: Rybbit starts a new session, and
      // only counts it toward an experiment once it has its own exposure.
      if (pausedAt != null &&
          DateTime.now().difference(pausedAt) >= _sessionTimeout) {
        _featureFlags?.resetExposures();
      }
    }

    if (!_config.trackAppLifecycle) return;

    switch (state) {
      case AppLifecycleState.resumed:
        if (_config.enableOfflineQueue) unawaited(_flushQueue());
        trackEvent('app_resumed');
        break;
      case AppLifecycleState.paused:
        trackEvent('app_paused');
        break;
      case AppLifecycleState.detached:
        trackEvent('app_detached');
        break;
      case AppLifecycleState.inactive:
      case AppLifecycleState.hidden:
        break;
    }
  }

  void _ensureInitialized() {
    if (!_initialized) {
      throw StateError(
        'RybbitFlutter not initialized. Call initialize() first.',
      );
    }
  }

  void _log(String message) {
    if (_config.enableLogging) {
      developer.log(message, name: 'RybbitFlutter');
    }
  }

  /// Disposes of the SDK and cleans up resources.
  ///
  /// Call this when you no longer need the SDK to free up resources.
  void dispose() {
    if (_observesLifecycle) {
      WidgetsBinding.instance.removeObserver(this);
    }
    if (_flagCache != null) unawaited(_flagCache!.dispose());
    if (_connectivitySub != null) unawaited(_connectivitySub!.cancel());
    if (_eventQueue != null) unawaited(_eventQueue!.dispose());
    if (_identityStore != null) unawaited(_identityStore!.dispose());
    _httpClient.close();
    _initialized = false;
  }
}
