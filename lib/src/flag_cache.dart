import 'dart:convert';

import 'package:hive_ce_flutter/hive_flutter.dart';

import 'feature_flags.dart';

/// [FlagCache] in a Hive box, next to the identity and the event queue.
///
/// Flags are stored together with the anonymous id they were evaluated for:
/// after [RybbitFlutter.resetAnonymousId] the visitor lands in a new bucket,
/// and the old flags no longer apply.
class HiveFlagCache implements FlagCache {
  static const _boxName = 'rybbit_feature_flags';
  static const _key = 'flags';

  Box? _box;

  /// Opens the Hive box. [hivePath] overrides the storage directory; used in
  /// tests to avoid the `path_provider` plugin.
  Future<void> init({String? hivePath}) async {
    if (hivePath != null) {
      Hive.init(hivePath);
    } else {
      await Hive.initFlutter();
    }
    _box = await Hive.openBox(_boxName);
  }

  @override
  Future<Map<String, Object?>?> load(String anonymousId) async {
    final stored = _box?.get(_key);
    if (stored is! String) return null;
    final json = jsonDecode(stored);
    if (json is! Map || json['anonymousId'] != anonymousId) return null;
    final flags = json['flags'];
    return flags is Map ? flags.cast<String, Object?>() : null;
  }

  @override
  Future<void> save(String anonymousId, Map<String, Object?> flags) async {
    await _box?.put(
      _key,
      jsonEncode({'anonymousId': anonymousId, 'flags': flags}),
    );
  }

  @override
  Future<void> clear() async => _box?.delete(_key);

  Future<void> dispose() async {
    await _box?.close();
    _box = null;
  }
}
