import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

/// One flag as the Rybbit server evaluated it for this visitor.
class FeatureFlagAssignment {
  /// The flag's key, as set in the Rybbit dashboard.
  final String key;

  /// The value: `true`/`false` for a boolean flag, the variant key for a
  /// multivariate flag, `true` for remote config, and `false` for a disabled
  /// flag or a visitor outside the rollout.
  final Object? value;

  /// `boolean`, `multivariate` or `remote_config`.
  final String flagType;

  /// The flag's or variant's payload, if one is configured.
  final Object? payload;

  /// Bumped by the server whenever the flag changes.
  final int version;

  /// Why the visitor got this value, such as `variant`, `rollout` or
  /// `disabled`. Experiment results only count exposures with reason
  /// `variant`.
  final String reason;

  const FeatureFlagAssignment({
    required this.key,
    required this.value,
    required this.flagType,
    required this.version,
    required this.reason,
    this.payload,
  });

  /// A multivariate flag that assigned no variant (disabled, or outside every
  /// variant's rollout). The web tracker treats these as absent.
  bool get isUnassignedVariant =>
      flagType == 'multivariate' && value is! String;

  /// [value] as a string, the way Rybbit stores it in `feature_flags` and in
  /// exposure events.
  String get serializedValue => serializeFlagValue(value);

  static FeatureFlagAssignment? tryParse(String key, Object? json) {
    if (json is! Map) return null;
    final version = json['version'];
    return FeatureFlagAssignment(
      key: key,
      value: json['value'],
      flagType: json['flagType'] is String ? json['flagType'] as String : '',
      payload: json['payload'],
      version: version is num ? version.toInt() : 0,
      reason: json['reason'] is String ? json['reason'] as String : '',
    );
  }

  Map<String, Object?> toJson() => {
    'value': value,
    'flagType': flagType,
    'payload': ?payload,
    'version': version,
    'reason': reason,
  };
}

/// Serializes a flag value the way the web tracker does.
String serializeFlagValue(Object? value) {
  if (value == null) return '';
  if (value is String) return value;
  if (value is num || value is bool) return value.toString();
  try {
    return jsonEncode(value);
  } catch (_) {
    return '';
  }
}

/// Whether a `/api/track` answer is Rybbit before 2.10.0 rejecting
/// `visitor_id` as an unknown field: `400 Invalid payload` with zod's
/// "Unrecognized key(s) in object: 'visitor_id'".
bool isUnknownVisitorIdRejection(int statusCode, String body) =>
    statusCode == 400 &&
    body.contains('Unrecognized key') &&
    body.contains('visitor_id');

/// What the server evaluates targeting rules against.
class FlagEvaluationContext {
  final String anonymousId;
  final String? identifiedUserId;
  final String? hostname;
  final String? pathname;
  final String? language;
  final int? screenWidth;
  final int? screenHeight;

  const FlagEvaluationContext({
    required this.anonymousId,
    this.identifiedUserId,
    this.hostname,
    this.pathname,
    this.language,
    this.screenWidth,
    this.screenHeight,
  });

  Map<String, Object> toJson() => {
    'anonymousId': anonymousId,
    'identifiedUserId': ?identifiedUserId,
    'hostname': ?hostname,
    'pathname': ?pathname,
    'language': ?language,
    'screenWidth': ?screenWidth,
    'screenHeight': ?screenHeight,
  };
}

/// Keeps the last evaluated flags between launches, so [FeatureFlags.flag]
/// has a value at startup before the server has answered.
abstract class FlagCache {
  /// The flags stored for [anonymousId], or null if none are stored for it.
  Future<Map<String, Object?>?> load(String anonymousId);

  Future<void> save(String anonymousId, Map<String, Object?> flags);

  Future<void> clear();
}

/// Fetches, caches and reads feature flags, and reports exposures.
///
/// Mirrors Rybbit's web tracker:
/// - flags come from `POST /api/site/:siteId/feature-flags/evaluate`, bucketed
///   on the anonymous id, so a visitor keeps their variant;
/// - every event carries the assigned flags as `feature_flags`;
/// - reading a flag with [flag] sends one `feature_flag_exposure` event per
///   flag, version and value, which is what experiment results count.
class FeatureFlags {
  FeatureFlags({
    required http.Client client,
    required String analyticsHost,
    required String siteId,
    required Map<String, String> Function() headers,
    required Duration timeout,
    required void Function(Map<String, Object?> properties) onExposure,
    FlagCache? cache,
    void Function(String message)? log,
  }) : _client = client,
       _url = Uri.parse(
         '$analyticsHost/api/site/${Uri.encodeComponent(siteId)}'
         '/feature-flags/evaluate',
       ),
       _headers = headers,
       _timeout = timeout,
       _onExposure = onExposure,
       _cache = cache,
       _log = log ?? ((_) {});

  final http.Client _client;
  final Uri _url;
  final Map<String, String> Function() _headers;
  final Duration _timeout;
  final void Function(Map<String, Object?> properties) _onExposure;
  final FlagCache? _cache;
  final void Function(String message) _log;

  Map<String, FeatureFlagAssignment> _flags = {};
  final Set<String> _exposed = {};
  bool _serverEnabled = true;
  String? _anonymousId;

  /// False once the server reports that the site has no client-side flags.
  /// Events then carry neither `feature_flags` nor `visitor_id`.
  bool get serverEnabled => _serverEnabled;

  /// Loads the flags cached for [anonymousId], if any.
  Future<void> loadCached(String anonymousId) async {
    _anonymousId = anonymousId;
    try {
      final cached = await _cache?.load(anonymousId);
      if (cached != null && _flags.isEmpty) _flags = _parse(cached);
    } catch (e) {
      _log('Failed to load cached feature flags: $e');
    }
  }

  /// Asks the server for this visitor's flags. On failure the previous flags
  /// stay in place; flags never get in the way of tracking.
  ///
  /// Returns whether the server answered.
  Future<bool> refresh(FlagEvaluationContext context) async {
    if (context.anonymousId != _anonymousId) {
      // A new anonymous id lands in a new bucket: drop what belonged to the
      // old one and expose afresh.
      _anonymousId = context.anonymousId;
      _flags = {};
      _exposed.clear();
    }

    try {
      final response = await _client
          .post(_url, headers: _headers(), body: jsonEncode(context.toJson()))
          .timeout(_timeout);

      if (response.statusCode < 200 || response.statusCode >= 300) {
        _log('Feature flags not refreshed: HTTP ${response.statusCode}');
        return false;
      }

      final data = jsonDecode(response.body);
      if (data is! Map) return false;
      // The answer belongs to the id it was asked for; a reset in between
      // makes it stale.
      if (context.anonymousId != _anonymousId) return false;

      final flags = data['flags'];
      _flags = flags is Map ? _parse(flags.cast<String, Object?>()) : {};
      _serverEnabled = data['featureFlagsEnabled'] != false;

      await _cache?.save(
        context.anonymousId,
        _flags.map((key, flag) => MapEntry(key, flag.toJson())),
      );
      return true;
    } catch (e) {
      _log('Failed to refresh feature flags: $e');
      return false;
    }
  }

  /// The value of flag [key] if it is a [T], otherwise [fallback].
  ///
  /// Records an exposure the first time a flag's value is read, which is what
  /// counts a visitor into an experiment. Read it where the tested experience
  /// is shown.
  T? flag<T>(String key, {T? fallback}) {
    final assignment = _flags[key];
    if (assignment == null || assignment.isUnassignedVariant) return fallback;

    final value = assignment.serializedValue;
    if (_exposed.add('$key:${assignment.version}:$value')) {
      _onExposure({
        'key': key,
        'value': value,
        'version': assignment.version,
        'reason': assignment.reason,
      });
    }

    final raw = assignment.value;
    return raw is T ? raw : fallback;
  }

  /// The payload of flag [key], without recording an exposure.
  Object? payload(String key) => _flags[key]?.payload;

  /// Every assigned flag and its value, without recording exposures.
  Map<String, Object?> get all => {
    for (final flag in _flags.values)
      if (!flag.isUnassignedVariant) flag.key: flag.value,
  };

  /// The flags to attach to an event as `feature_flags`, within the server's
  /// limits (key up to 100 characters, value up to 2048).
  Map<String, String> get eventFlags => {
    for (final flag in _flags.values)
      if (!flag.isUnassignedVariant &&
          flag.key.length <= 100 &&
          flag.serializedValue.length <= 2048)
        flag.key: flag.serializedValue,
  };

  /// Forgets which exposures were sent, so the next read of each flag records
  /// one again. Rybbit counts a session toward an experiment only from its
  /// first exposure, so call this when a new session starts.
  void resetExposures() => _exposed.clear();

  static Map<String, FeatureFlagAssignment> _parse(Map<String, Object?> json) {
    final flags = <String, FeatureFlagAssignment>{};
    json.forEach((key, value) {
      final flag = FeatureFlagAssignment.tryParse(key, value);
      if (flag != null) flags[key] = flag;
    });
    return flags;
  }
}
