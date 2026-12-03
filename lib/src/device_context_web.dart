/// Device context on web, including WASM, without any plugin.
///
/// `device_info_plus` and `package_info_plus` import `dart:io`
/// unconditionally, so importing them here would make the package fail pana's
/// WASM check. The browser already knows everything needed.
library;

import 'dart:js_interop';

@JS('navigator.userAgent')
external String get _navigatorUserAgent;

/// The browser's own user agent.
///
/// It is not sent as a header (the browser sends its own, and setting one
/// breaks CORS in Firefox); it only fills the payload's `user_agent`, which the
/// server reads for trusted server-side ingestion.
Future<String> deviceUserAgent() async => _navigatorUserAgent;

/// The page's own host, like Rybbit's web tracker sends.
Future<String> deviceHostname() async => Uri.base.host;
