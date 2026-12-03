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

import 'user_agent.dart';

/// The User-Agent this app reports. See `user_agent.dart` for the format.
Future<String> deviceUserAgent() async {
  final deviceInfo = DeviceInfoPlugin();
  final appVersion = (await PackageInfo.fromPlatform()).version;

  if (Platform.isAndroid) {
    final androidInfo = await deviceInfo.androidInfo;
    return androidUserAgent(
      osVersion: androidInfo.version.release,
      model: androidInfo.model,
      appVersion: appVersion,
    );
  }
  if (Platform.isIOS) {
    final iosInfo = await deviceInfo.iosInfo;
    return iosUserAgent(
      systemVersion: iosInfo.systemVersion,
      model: iosInfo.model,
      appVersion: appVersion,
    );
  }
  if (Platform.isMacOS) {
    final macInfo = await deviceInfo.macOsInfo;
    return macOsUserAgent(
      majorVersion: macInfo.majorVersion,
      minorVersion: macInfo.minorVersion,
      patchVersion: macInfo.patchVersion,
      appVersion: appVersion,
    );
  }
  if (Platform.isWindows) return windowsUserAgent(appVersion: appVersion);
  if (Platform.isLinux) return linuxUserAgent(appVersion: appVersion);

  return fallbackUserAgent(
    platform: defaultTargetPlatform.name,
    appVersion: appVersion,
  );
}

/// The hostname sent with events: the app's package name or bundle id, which
/// is what Rybbit expects as the domain of an app site.
Future<String> deviceHostname() async =>
    (await PackageInfo.fromPlatform()).packageName;
