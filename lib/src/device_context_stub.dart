/// Device context for platforms with neither `dart:io` nor `dart:js_interop`.
/// Not used in practice; it keeps the conditional import complete.
library;

import 'version.dart';

Future<String> deviceUserAgent() async => defaultUserAgent;

Future<String> deviceHostname() async => 'flutter-app';
