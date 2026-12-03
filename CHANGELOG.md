# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.0.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [0.10.0] - 2026-12-03

### Added
- **Feature flags and A/B experiments.** With `enableFeatureFlags: true`, the SDK evaluates the site's client-side flags through Rybbit's public evaluate endpoint, the same way the web tracker does:
  - `flag<T>(key, fallback: …)` reads a flag and sends a `feature_flag_exposure` event the first time each value is read, which is what Rybbit's experiments count
  - every event carries the assigned flags as `feature_flags` and the anonymous id as `visitor_id`, which experiment results group by
  - flags are fetched at startup, after `identify()`, `clearUserId()` and `resetAnonymousId()`, and with `refreshFeatureFlags()`; `featureFlagsReady` completes when the latest request has finished
  - the last result is kept between launches, so `flag()` has a value before the server answers
  - after 30 minutes in the background, the next read records an exposure again, since Rybbit then starts a new session
  - Rybbit before 2.10.0 rejects `visitor_id`; the SDK then resends the event without it and leaves it out from then on, so no events are lost
  - Off by default, so apps that don't use flags make no extra request

### Fixed
- **The package lost its WASM-ready status in 0.9.2.** `device_info_plus` and `package_info_plus` import `dart:io`, and since 0.9.2 they were imported on web too, so pana marked the package as not WASM-compatible (150 of 160 points). Apps still built for WASM. Both plugins are now only imported on native platforms again, behind a conditional import

### Changed
- **The User-Agent no longer contains the app name.** On Android, iOS, macOS, Windows and Linux the SDK now sends the frame a browser on that platform sends, followed by the SDK and app version, like Rybbit's React Native SDK:
  - iOS: `Mozilla/5.0 (iPhone; CPU iPhone OS 18_1 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) RybbitFlutter/<sdk> <appVersion>`
  - Android: `Mozilla/5.0 (Linux; Android 15; Pixel 9 Pro) AppleWebKit/537.36 (KHTML, like Gecko) RybbitFlutter/<sdk> <appVersion>`
  - Before, it was `<appName>/<appVersion> (<platform>) Flutter`. Rybbit's bot patterns include ordinary words such as "news", "manager" and "download", so on sites typed as websites an app with such a word in its name had every event filed as bot traffic. App names with non-ASCII characters could also produce an invalid header
  - Rybbit now shows the browser as `WebKit` instead of leaving it empty, and macOS gets its version. OS, device type, vendor and model are read as before
  - The device id is unaffected: it comes from `anonymous_id`, not from the user agent
- **On web, `hostname` is the page's own host**, the same as Rybbit's web tracker sends, instead of the app's Dart package name. On web the SDK now reads the browser's user agent and host directly, without either plugin

## [0.9.2] - 2026-12-03

### Fixed
- **Web events were blocked in Firefox.** The SDK set its own `User-Agent` header, which the Rybbit server does not allow in cross-origin requests, so Firefox refused to send the event. On web the header is no longer set and the browser sends its own user agent (thanks @Sudeep10, #10)
- **The web user agent was fake.** On web the SDK reported a hard-coded `Unknown/0.3.2` browser. It now uses the browser's real user agent
- **The web locale was always `en`.** It now comes from the browser, for both the `language` field and the `Accept-Language` header

### Changed
- **The web stubs for `device_info_plus` and `package_info_plus` are gone.** Both plugins support web and WASM themselves. As a result, `hostname` on web is now the app's Dart package name, read from `version.json`, instead of the placeholder `com.example.app`

## [0.9.1] - 2026-11-30

### Fixed
- **Web builds did not compile.** The web stand-in for `device_info_plus` declared its fields as methods, while the SDK reads them as getters, so any Flutter web app that depended on the package failed to build. They are now getters (thanks @Sudeep10, #8)

## [0.9.0] - 2026-10-15

### Added
- **Properties on pageviews.** `trackPageView` takes `properties`, for context that belongs to the view itself, such as the selected tab. Rybbit has always accepted them; the SDK just never sent them
- **Button clicks.** New `trackButtonClick(text, properties: …)` sends Rybbit's `button_click` type. `text` is always set as a property, because Rybbit matches button-click goals and funnel steps against it

## [0.8.1] - 2026-10-09

### Fixed
- **The route observer crashed navigation before `initialize()`.** It read the config before the SDK was set up, so pushing a page threw a `LateInitializationError`. Apps that only initialize analytics in some builds or flavors hit this. It now does nothing until the SDK is initialized
- **Closing a dialog or bottom sheet counted as a screen view.** The observer reported the page underneath again whenever any route was popped. It now only reports the revealed page when a page itself is popped
- **Unnamed routes were tracked as `/unknown`.** They are now skipped, so they no longer pile up under one meaningless path

## [0.8.0] - 2026-10-08

### Added
- **Persistent `anonymous_id`.** On first launch the SDK generates a random v4 UUID, stores it in Hive and sends it as `anonymous_id` on every event and identify call
  - Before, no id was sent, so the server identified visitors by a hash of IP address and user agent. That hash changes whenever a phone switches between Wi-Fi and cellular, which split one visitor into several, and `identify` could not reliably link earlier anonymous events
  - New `RybbitConfig.persistAnonymousId` (default `true`) turns it off
  - New `RybbitFlutter.resetAnonymousId()` replaces the id, for example on logout or when consent is withdrawn
  - New `RybbitFlutter.anonymousId` getter

### Fixed
- **Fallback User-Agents were classified as bots.** When device info could not be read the SDK sent `RybbitFlutter`, and on platforms without a dedicated format it sent a bare `App/1.0`. Both match a generic isbot pattern on the Rybbit server, which files the event under `bot_events` on sites typed as websites. The fallbacks are now `RybbitFlutter/<version> (Flutter)` and `App/1.0 (<platform>) Flutter`

### Notes
- The device-specific User-Agents are unchanged. Checked against the server's `ua-parser-js` 2.0.3 and its bot patterns: Android and iOS strings already resolve to the right OS, version and device model, and are not flagged
- Visitor ids change once for existing installs, because the server now hashes the `anonymous_id` instead of IP + UA

## [0.7.0] - 2026-09-10

### Fixed
- **Events were silently classified as bot traffic.** Requests carried no `Accept` or `Accept-Language` header, which scores 5 on Rybbit's header heuristics, exactly the threshold that files an event under `bot_events` instead of `events`. The server answers `{"success":true}` either way, so the loss was invisible. Both headers are now sent on every request, with `Accept-Language` derived from the device locale
- Removed a real API key that was committed in `example/lib/main.dart`

### Changed
- **BREAKING**: `apiKey` in `RybbitConfig` is now optional (`String?`) and no longer a required constructor parameter
  - The `Authorization: Bearer <key>` header is only sent when a key is configured
  - An empty string is treated the same as null, so no header is sent
  - Verified against the Rybbit server: `/api/track` and `/api/identify` are public ingestion endpoints and accept requests without any credential. A key only marks a request as trusted server-side ingestion, which lets the payload's own `ip_address` and `user_agent` be used instead of the request's

### Added
- Authentication section in the README: why no key is needed, what the `ingest:write` scope actually changes, and how to proxy through your own backend instead
- README guidance to create the site as an app/mobile site in Rybbit, which skips the two browser-shaped bot detection layers
- `test/live_track_test.dart`, an opt-in test against a running Rybbit instance (set `RYBBIT_LIVE_HOST` and `RYBBIT_LIVE_SITE_ID`; skipped otherwise)

### Notes
- Verified against a self-hosted Rybbit server (backend 2.8.0 at this time) by sending pageviews, custom events and identify calls with and without a credential, and checking which ClickHouse table they landed in
- Sites should be created as app/mobile sites in Rybbit. The UA-pattern and header-heuristic layers are skipped for those, and only the layers that apply to native traffic are used

### Migration Notes
- `RybbitConfig(apiKey: ..., siteId: ...)` keeps working unchanged
- Code reading `config.apiKey` now gets a `String?` and needs a null check
- Drop `apiKey` from your config unless you specifically need trusted server-side ingestion, so no credential ships with your app

## [0.6.0] - 2026-04-21

### Added
- **Offline Event Queueing**: Events are now persisted locally when the device is offline and sent automatically when connectivity is restored
  - Uses [Hive](https://pub.dev/packages/hive_ce) for fast, cross-platform local storage (works on Android, iOS, Web, desktop)
  - Connectivity changes detected via `connectivity_plus` — flush is triggered the moment the device comes back online
  - Also flushes on app resume, catching events queued while the app was in the background
  - Queued events from previous sessions are flushed on the next `initialize()` call
  - Network errors after retry exhaustion are also queued; HTTP 4xx/5xx responses are not (server rejections won't succeed on retry)
  - Enabled by default (`enableOfflineQueue: true`) — no code changes required for existing integrations
- **New `RybbitConfig` options**:
  - `enableOfflineQueue` (bool, default `true`) — opt out by setting to `false`
  - `maxQueueSize` (int, default `1000`) — oldest events are dropped when the limit is reached

### Dependencies
- Added `hive_ce: ^2.19.3`
- Added `hive_ce_flutter: ^2.3.4`
- Added `connectivity_plus: ^7.1.1`

## [0.5.4] - 2026-04-19

### Changed
- Bumped minimum SDK constraint to Dart 3.11.0 and Flutter 3.41.0
- Updated `device_info_plus` to ^13.0.0
- Updated `package_info_plus` to ^10.0.0
- Changed license from LGPL-3 to MIT

## [0.5.3] - 2026-04-13

### Fixed
- Compatibility with WASM by changing dart html library to js_interop

### Fixed
- Fixed linting issues with `use_null_aware_elements` rule for compatibility with `lints 6.1.0`
- Updated null-safe map literal syntax to use `?` operator for optional values

## [0.5.2] - 2026-02-03

### Fixed
- Fixed linting issues with `use_null_aware_elements` rule for compatibility with `lints 6.1.0`
- Updated null-safe map literal syntax to use `?` operator for optional values

## [0.5.1] - 2026-02-03

### Fixed
- Updated README with correct API signatures for `identify()` (now async with traits)
- Added `setTraits()` documentation and examples to README
- Fixed Flutter version requirement in README (3.32.0, not 3.22.0)
- Fixed code example with `initState` on wrong class type

## [0.5.0] - 2026-02-03

### Changed
- **BREAKING**: Authentication now uses Bearer token in Authorization header instead of `api_key` in request body
  - The `apiKey` config parameter is still required but is now sent as a Bearer token header
  - This matches the current Rybbit server's strict payload validation which rejects unknown fields
- **BREAKING**: `identify()` is now async and requires SDK initialization
  - Now calls the server's `/api/identify` endpoint to create user aliases and store traits
  - Previously only set the user ID locally
- **BREAKING**: Outbound events no longer set `event_name` to `'outbound_link'`
  - Server schema makes `event_name` optional for outbound events

### Added
- **User Traits**: `identify()` now accepts an optional `traits` parameter for storing custom user properties
- **`setTraits()` method**: Update user traits without creating a new alias
- Server-side user identification via `/api/identify` endpoint

### Updated
- `device_info_plus` dependency from ^12.2.0 to ^12.3.0

### Notes
- Verified compatibility with latest Rybbit server (2.3.1 at this time) (strict Zod validation, Bearer token auth)

### Migration Notes
- `identify('userId')` → `await identify('userId')` (now async, add `await`)
- If you were checking `event.eventName` for outbound events being `'outbound_link'`, update your code
- No changes needed for `apiKey` in `RybbitConfig` - it's still passed the same way in config

## [0.4.2] - 2025-11-27

## Changed
- Forgot to change useragent and example versions
- Fixed broken release links in CHANGELOG

## [0.4.1] - 2025-11-27

## Changed
- Updated direct dependencies

## Notes
- Verified compatibility with rybbit 2.2.x

## [0.4.0] - 2025-10-18

### Changed
- **BREAKING**: Removed `trackOutbound` configuration option from `RybbitConfig`
  - Outbound link tracking in Flutter requires explicit manual calls due to platform differences
  - Use `trackOutboundLink()` method directly when launching URLs
  - This aligns with Flutter's programmatic URL launching pattern (unlike web SDK's automatic DOM-based tracking)

### Added
- Verified compatibility with Rybbit Analytics 2.0.0
- Documentation clarifying that outbound link tracking requires explicit calls in Flutter apps

### Migration Notes
- Remove `trackOutbound: false` from your `RybbitConfig` if present (option no longer exists)
- Outbound tracking still works - just call `trackOutboundLink()` manually before `launchUrl()`

## [0.3.2] - 2025-09-23

### Added
- Updated package info and device info packages to new major versions

## [0.3.1] - 2025-08-21

### Added
- **Error Tracking**: New comprehensive error tracking functionality with full context capture
  - `trackError()` method for tracking application errors with stack traces
  - Support for error metadata: fileName, lineNumber, columnNumber
  - Automatic message and stack trace truncation (500/2000 chars)
  - Error event type with proper server validation compatibility
- **Advanced Configuration Options**: Enhanced configuration system matching web SDK capabilities
  - `trackQuerystring`: Control whether query parameters are included in pageviews (default: true)
  - `trackOutbound`: Enable/disable outbound link tracking (default: true)
  - `autoTrackPageview`: Control initial pageview tracking on SDK init (default: true)
  - `skipPatterns`: Client-side URL filtering with wildcard pattern support
- **Pattern Matching System**: Efficient client-side filtering to reduce unnecessary requests
  - Wildcard support: `*`, `/admin/*`, `*/debug/*`, `*temp*`
  - Multiple pattern matching with first-match priority
  - Graceful handling of invalid patterns
  - Performance-optimized regex conversion

### Enhanced
- **TrackEvent Model**: Extended event model to support new tracking types
  - New `error` event type with specialized constructor
  - Enhanced JSON serialization for all event types
  - Improved type safety and validation
- **RybbitConfig**: Comprehensive configuration validation and testing
  - All new options have sensible defaults
  - Full `copyWith()` support for all new parameters
  - Backwards-compatible configuration
- **Example Application**: Updated with demonstrations of all new features
  - Error tracking examples with real error simulation
  - Skip patterns demonstration (debug page)
  - Query parameter usage examples
  - Comprehensive feature showcase across multiple screens

### Technical Improvements
- **Comprehensive Testing**: 38 tests covering all functionality
  - Unit tests for PatternMatcher with 13 test cases
  - Integration tests for config options
  - Error tracking validation tests
  - JSON serialization tests for all event types
- **Client-Side Performance**: Reduced server load through intelligent filtering
  - Skip patterns prevent unnecessary network requests
  - Efficient wildcard pattern matching
  - Configurable query parameter inclusion
- **Server Compatibility**: Full compatibility with rybbit-src v1.6.0
  - Matches server-side validation schemas exactly
  - Proper error event structure
  - Compatible with latest tracking endpoints

### Developer Experience
- **Enhanced Documentation**: Updated README with all new features and examples
  - Configuration options table with defaults
  - Real-world pattern matching examples
  - Error tracking usage patterns
  - Updated API reference
- **Testing Infrastructure**: Robust test suite ensuring reliability
  - Pattern matching edge cases covered
  - Configuration validation tests
  - Error handling and truncation tests
  - Cross-platform compatibility verification

### Migration Notes
- All new configuration options are backwards-compatible with default values
- Existing tracking methods continue to work unchanged
- New error tracking is opt-in and doesn't affect existing functionality
- Skip patterns are optional and disabled by default

## [0.2.1] - 2025-08-19

### Added
- **Flutter Web WASM Support**: Full compatibility with Flutter's WebAssembly compilation for improved web performance
- **Comprehensive Example Project**: Complete multi-page Flutter app demonstrating all SDK features
- **Enhanced Documentation**: Extensive API documentation comments (80%+ coverage) for better pub.dev score
- **Contributing Guidelines**: Detailed CONTRIBUTING.md with development workflow and coding standards
- **Query Parameters Support**: Enhanced pageview tracking with automatic query string formatting
- **Platform-Specific Features**: Improved user agent generation for better analytics parsing

### Enhanced
- **Documentation Coverage**: Added comprehensive documentation comments to all public APIs
- **Example Applications**: Created full-featured example app with:
  - Multi-page navigation with automatic tracking
  - Form interactions and field-level analytics
  - Custom event tracking with properties
  - User identification workflows
  - Outbound link tracking demonstrations
- **User Agent Generation**: Enhanced platform-specific user agent strings for better ua-parser-js compatibility
- **CI/CD Pipeline**: Improved GitHub Actions workflows with comprehensive testing

### Fixed
- **WASM Compatibility**: Fixed compatibility with Flutter's WebAssembly compilation by:
  - Removing direct `dart:io` imports that aren't WASM-compatible
  - Adding conditional imports for platform-specific code
  - Creating web-compatible stubs for device and package info
- **Flutter Version Compatibility**: Updated minimum requirements to Flutter 3.22.0+ for stable WASM support
- **Package Dependencies**: Resolved flutter_lints version conflicts for better CI stability
- **Documentation Issues**: Fixed pub.dev documentation score from 32.1% to 80%+

### Technical Improvements
- **WASM Configuration**: Added web.wasm: true to pubspec.yaml for WebAssembly support
- **Enhanced Testing**: Improved CI testing against Flutter 3.35.1 (latest stable)
- **Better Error Handling**: Improved network request retry logic and error reporting
- **Performance Optimizations**: Enhanced HTTP client configuration for analytics tracking

### Developer Experience
- **Setup Instructions**: Detailed setup guide in example project README
- **Real-world Examples**: E-commerce, content engagement, and onboarding tracking patterns
- **Troubleshooting Guide**: Common issues and solutions documentation
- **Platform Notes**: Specific guidance for web, mobile, and desktop implementations

## [0.1.0] - 2025-08-18

### Added
- Initial release of the Rybbit Flutter SDK
- Core analytics tracking functionality:
  - Pageview tracking with automatic screen navigation detection
  - Custom event tracking with arbitrary properties
  - Outbound link tracking for external URLs
  - User identification and session management
  - App lifecycle tracking (foreground/background events)
- Platform-specific user agent generation for better analytics
- Configurable settings:
  - API key authentication
  - Custom analytics host support
  - Request timeout and retry configuration
  - Debug logging toggle
- Automatic screen dimension and device information collection
- Route observer for automatic navigation tracking
- Comprehensive documentation with usage examples
- GitHub Actions CI/CD pipeline
- Unit tests with mocking support

### Features
- **Cross-platform support**: iOS, Android, Web, macOS, Windows, Linux
- **Automatic data enrichment**: Screen size, language, platform details
- **Retry mechanism**: Automatic retry for failed network requests
- **Privacy-focused**: No sensitive data collection
- **Lightweight**: Minimal dependencies and efficient implementation

### Technical Details
- Requires Flutter 3.22.0+ and Dart 3.5.0+
- Uses HTTP client for reliable data transmission
- Implements singleton pattern for easy access
- Full type safety with comprehensive null safety

[0.7.0]: https://github.com/stijnie2210/rybbit-flutter/releases/tag/v0.7.0
[0.6.0]: https://github.com/stijnie2210/rybbit-flutter/releases/tag/v0.6.0
[0.5.4]: https://github.com/stijnie2210/rybbit-flutter/releases/tag/v0.5.4
[0.5.3]: https://github.com/stijnie2210/rybbit-flutter/releases/tag/v0.5.3
[0.5.2]: https://github.com/stijnie2210/rybbit-flutter/releases/tag/v0.5.2
[0.5.1]: https://github.com/stijnie2210/rybbit-flutter/releases/tag/v0.5.1
[0.5.0]: https://github.com/stijnie2210/rybbit-flutter/releases/tag/v0.5.0
[0.4.2]: https://github.com/stijnie2210/rybbit-flutter/releases/tag/v0.4.2
[0.4.1]: https://github.com/stijnie2210/rybbit-flutter/releases/tag/v0.4.1
[0.4.0]: https://github.com/stijnie2210/rybbit-flutter/releases/tag/v0.4.0
[0.3.2]: https://github.com/stijnie2210/rybbit-flutter/releases/tag/v0.3.2
[0.3.1]: https://github.com/stijnie2210/rybbit-flutter/releases/tag/v0.3.1
[0.2.1]: https://github.com/stijnie2210/rybbit-flutter/releases/tag/v0.2.1
[0.1.0]: https://github.com/stijnie2210/rybbit-flutter/releases/tag/v0.1.0
