/// Device context on native platforms, from `device_info_plus` and
/// `package_info_plus`.
///
/// Both plugins import `dart:io` unconditionally, so they are only imported
/// here, behind the conditional import in `rybbit_client.dart`. Importing them
/// on web would make the package fail pana's WASM check, even though a WASM
/// build works.
library;

import 'dart:io' show Platform;

import 'package:device_info_plus/device_info_plus.dart';
import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:package_info_plus/package_info_plus.dart';

/// The User-Agent this app reports.
Future<String> deviceUserAgent() async {
  final deviceInfo = DeviceInfoPlugin();
  final packageInfo = await PackageInfo.fromPlatform();
  final app = '${packageInfo.appName}/${packageInfo.version}';

  if (Platform.isAndroid) {
    final androidInfo = await deviceInfo.androidInfo;
    return '$app (Linux; Android ${androidInfo.version.release}; '
        '${androidInfo.manufacturer} ${androidInfo.model}) Flutter';
  }
  if (Platform.isIOS) {
    final iosInfo = await deviceInfo.iosInfo;
    return '$app (${iosInfo.model}; iOS ${iosInfo.systemVersion}) Flutter';
  }
  if (Platform.isMacOS) return '$app (Macintosh; macOS) Flutter';
  if (Platform.isWindows) return '$app (Windows NT 10.0; Win64; x64) Flutter';
  if (Platform.isLinux) return '$app (Linux x86_64) Flutter';

  // A bare `name/version` matches a generic bot pattern on the server, so
  // always include a platform comment.
  return '$app (${defaultTargetPlatform.name}) Flutter';
}

/// The hostname sent with events: the app's package name or bundle id, which
/// is what Rybbit expects as the domain of an app site.
Future<String> deviceHostname() async =>
    (await PackageInfo.fromPlatform()).packageName;
