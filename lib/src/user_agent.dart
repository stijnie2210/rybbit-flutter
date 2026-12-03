/// Builds the User-Agent the SDK sends from a native app.
///
/// Rybbit derives browser, OS and device type only from the user agent, using
/// ua-parser, and on sites typed as websites it also runs the user agent
/// through its bot patterns. The format below follows Rybbit's own React
/// Native SDK: the frame a mobile browser sends, then this SDK and the app
/// version.
///
/// The app name is deliberately left out. Rybbit's bot patterns include
/// ordinary words such as "news", "manager" or "download", so an app called
/// "Order Manager" had every event filed as bot traffic. Leaving it out also
/// keeps non-ASCII app names out of an HTTP header.
library;

import 'version.dart';

const _sdkToken = 'RybbitFlutter/$rybbitFlutterVersion';

/// `Mozilla/5.0 (Linux; Android 14; SM-S918B) AppleWebKit/537.36 (KHTML, like Gecko) RybbitFlutter/<sdk> <app>`
///
/// The model is what Chrome on Android sends too; ua-parser uses it for the
/// device vendor and to tell tablets from phones.
String androidUserAgent({
  required String osVersion,
  String? model,
  String? appVersion,
}) {
  final cleanModel = _commentPart(model);
  final platform = [
    'Linux',
    'Android ${_commentPart(osVersion)}'.trim(),
    if (cleanModel.isNotEmpty) cleanModel,
  ].join('; ');
  return 'Mozilla/5.0 ($platform) AppleWebKit/537.36 (KHTML, like Gecko) '
      '${_productTokens(appVersion)}';
}

/// `Mozilla/5.0 (iPhone; CPU iPhone OS 17_5 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) RybbitFlutter/<sdk> <app>`
///
/// [model] is `UIDevice.model`: `iPhone`, `iPad` or `iPod touch`.
String iosUserAgent({
  required String systemVersion,
  String? model,
  String? appVersion,
}) {
  final version = _commentPart(systemVersion).replaceAll('.', '_');
  final device = (model ?? '').toLowerCase();
  final platform = device.startsWith('ipad')
      ? 'iPad; CPU OS $version like Mac OS X'
      : device.startsWith('ipod')
      ? 'iPod touch; CPU iPhone OS $version like Mac OS X'
      : 'iPhone; CPU iPhone OS $version like Mac OS X';
  return 'Mozilla/5.0 ($platform) AppleWebKit/605.1.15 (KHTML, like Gecko) '
      '${_productTokens(appVersion)}';
}

/// `Mozilla/5.0 (Macintosh; Intel Mac OS X 14_5) AppleWebKit/605.1.15 (KHTML, like Gecko) RybbitFlutter/<sdk> <app>`
///
/// Safari freezes this version at 10_15_7; the SDK sends the real one, which
/// ua-parser reads as the macOS version.
String macOsUserAgent({
  required int majorVersion,
  required int minorVersion,
  int patchVersion = 0,
  String? appVersion,
}) {
  final version = [
    majorVersion,
    minorVersion,
    if (patchVersion > 0) patchVersion,
  ].join('_');
  return 'Mozilla/5.0 (Macintosh; Intel Mac OS X $version) '
      'AppleWebKit/605.1.15 (KHTML, like Gecko) ${_productTokens(appVersion)}';
}

/// `Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) RybbitFlutter/<sdk> <app>`
String windowsUserAgent({String? appVersion}) =>
    'Mozilla/5.0 (Windows NT 10.0; Win64; x64) '
    'AppleWebKit/537.36 (KHTML, like Gecko) ${_productTokens(appVersion)}';

/// `Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 (KHTML, like Gecko) RybbitFlutter/<sdk> <app>`
String linuxUserAgent({String? appVersion}) =>
    'Mozilla/5.0 (X11; Linux x86_64) '
    'AppleWebKit/537.36 (KHTML, like Gecko) ${_productTokens(appVersion)}';

/// `RybbitFlutter/<sdk> (<platform>) <app>` for platforms without a browser
/// frame. The comment matters: a bare product token matches a generic bot
/// pattern on the server.
String fallbackUserAgent({required String platform, String? appVersion}) {
  final cleanPlatform = _commentPart(platform);
  return [
    _sdkToken,
    '(${cleanPlatform.isEmpty ? 'Flutter' : cleanPlatform})',
    _versionToken(appVersion),
  ].where((part) => part.isNotEmpty).join(' ');
}

String _productTokens(String? appVersion) =>
    [_sdkToken, _versionToken(appVersion)].where((p) => p.isNotEmpty).join(' ');

/// A value placed inside the `( … )` comment: printable ASCII only, without
/// the characters that would end the comment or split it.
String _commentPart(String? value) => (value ?? '')
    .replaceAll(RegExp(r'[^\x20-\x7E]|[;()]'), '')
    .replaceAll(RegExp(r'\s+'), ' ')
    .trim();

/// The app version as a single token: no spaces, nothing a header can't hold.
String _versionToken(String? value) =>
    (value ?? '').replaceAll(RegExp(r'[^A-Za-z0-9._+\-]'), '');
