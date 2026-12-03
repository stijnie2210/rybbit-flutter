import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:rybbit_flutter/rybbit_flutter.dart';
import 'package:rybbit_flutter/src/feature_flags.dart';
import 'package:rybbit_flutter/src/flag_cache.dart';

/// A server answer in the shape of Rybbit 2.10's evaluate endpoint.
Map<String, Object?> evaluateResponse(
  Map<String, Object?> flags, {
  bool enabled = true,
}) => {
  'flags': flags,
  'featureFlagsEnabled': enabled,
  'generatedAt': '2026-12-03T10:00:00.000Z',
};

const checkoutVariant = {
  'key': 'checkout_cta',
  'value': 'variant_a',
  'flagType': 'multivariate',
  'variant': 'variant_a',
  'version': 3,
  'reason': 'variant',
  'matched': true,
  'rolloutPercentage': 50,
};

const newNavOn = {
  'key': 'new_nav',
  'value': true,
  'flagType': 'boolean',
  'payload': {'color': 'blue'},
  'version': 1,
  'reason': 'rollout',
  'matched': true,
  'rolloutPercentage': 100,
};

const unassignedVariant = {
  'key': 'pricing_test',
  'value': false,
  'flagType': 'multivariate',
  'version': 2,
  'reason': 'fallthrough',
  'matched': false,
  'rolloutPercentage': 80,
};

const context = FlagEvaluationContext(
  anonymousId: 'anon-1',
  identifiedUserId: 'user-1',
  hostname: 'com.example.app',
  pathname: '/checkout',
  language: 'nl-NL',
  screenWidth: 390,
  screenHeight: 844,
);

class MemoryFlagCache implements FlagCache {
  final Map<String, Map<String, Object?>> stored = {};

  @override
  Future<Map<String, Object?>?> load(String anonymousId) async =>
      stored[anonymousId];

  @override
  Future<void> save(String anonymousId, Map<String, Object?> flags) async =>
      stored[anonymousId] = flags;

  @override
  Future<void> clear() async => stored.clear();
}

void main() {
  late List<http.Request> requests;
  late List<Map<String, Object?>> exposures;
  late http.Response Function(http.Request request) respond;

  FeatureFlags build({FlagCache? cache, http.Client? client}) => FeatureFlags(
    client:
        client ??
        MockClient((request) async {
          requests.add(request);
          return respond(request);
        }),
    analyticsHost: 'https://rybbit.example',
    siteId: 'abc123',
    headers: () => {'Content-Type': 'application/json'},
    timeout: const Duration(seconds: 1),
    cache: cache,
    onExposure: exposures.add,
  );

  setUp(() {
    requests = [];
    exposures = [];
    respond = (_) => http.Response(
      jsonEncode(
        evaluateResponse({
          'checkout_cta': checkoutVariant,
          'new_nav': newNavOn,
          'pricing_test': unassignedVariant,
        }),
      ),
      200,
    );
  });

  group('refresh', () {
    test('posts the visitor context to the public evaluate endpoint', () async {
      final flags = build();
      expect(await flags.refresh(context), isTrue);

      final request = requests.single;
      expect(
        request.url.toString(),
        'https://rybbit.example/api/site/abc123/feature-flags/evaluate',
      );
      expect(request.method, 'POST');
      expect(jsonDecode(request.body), {
        'anonymousId': 'anon-1',
        'identifiedUserId': 'user-1',
        'hostname': 'com.example.app',
        'pathname': '/checkout',
        'language': 'nl-NL',
        'screenWidth': 390,
        'screenHeight': 844,
      });
    });

    test('leaves out context it does not have', () async {
      final flags = build();
      await flags.refresh(const FlagEvaluationContext(anonymousId: 'anon-1'));

      expect(jsonDecode(requests.single.body), {'anonymousId': 'anon-1'});
    });

    test('keeps the previous flags when the server fails', () async {
      final flags = build();
      await flags.refresh(context);

      respond = (_) => http.Response('oops', 500);
      expect(await flags.refresh(context), isFalse);
      expect(flags.all['checkout_cta'], 'variant_a');

      respond = (_) => throw const SocketException('offline');
      expect(await flags.refresh(context), isFalse);
      expect(flags.all['checkout_cta'], 'variant_a');
    });

    test('gives up after the timeout', () async {
      final never = Completer<http.Response>();
      final flags = build(client: MockClient((_) => never.future));

      expect(await flags.refresh(context), isFalse);
    });

    test('follows featureFlagsEnabled from the server', () async {
      final flags = build();
      respond = (_) =>
          http.Response(jsonEncode(evaluateResponse({}, enabled: false)), 200);

      await flags.refresh(context);
      expect(flags.serverEnabled, isFalse);
      expect(flags.all, isEmpty);
    });

    test('drops flags and exposures when the anonymous id changes', () async {
      final flags = build();
      await flags.refresh(context);
      flags.flag<String>('checkout_cta');
      expect(exposures, hasLength(1));

      respond = (_) => http.Response('down', 503);
      await flags.refresh(const FlagEvaluationContext(anonymousId: 'anon-2'));

      // The old id's flags no longer apply, even though the server failed.
      expect(flags.all, isEmpty);

      respond = (_) => http.Response(
        jsonEncode(evaluateResponse({'checkout_cta': checkoutVariant})),
        200,
      );
      await flags.refresh(const FlagEvaluationContext(anonymousId: 'anon-2'));
      flags.flag<String>('checkout_cta');
      expect(exposures, hasLength(2));
    });

    test('ignores an answer for an id that was reset meanwhile', () async {
      final slow = Completer<http.Response>();
      final flags = build(
        client: MockClient((request) {
          final body = jsonDecode(request.body) as Map;
          if (body['anonymousId'] == 'anon-1') return slow.future;
          return Future.value(
            http.Response(jsonEncode(evaluateResponse({})), 200),
          );
        }),
      );

      final first = flags.refresh(context);
      await flags.refresh(const FlagEvaluationContext(anonymousId: 'anon-2'));
      slow.complete(
        http.Response(
          jsonEncode(evaluateResponse({'checkout_cta': checkoutVariant})),
          200,
        ),
      );

      expect(await first, isFalse);
      expect(flags.all, isEmpty);
    });
  });

  group('flag', () {
    test('returns the value when it has the requested type', () async {
      final flags = build();
      await flags.refresh(context);

      expect(
        flags.flag<String>('checkout_cta', fallback: 'control'),
        'variant_a',
      );
      expect(flags.flag<bool>('new_nav', fallback: false), isTrue);
    });

    test(
      'returns the fallback for missing, unassigned or other types',
      () async {
        final flags = build();
        await flags.refresh(context);

        expect(flags.flag<String>('missing', fallback: 'control'), 'control');
        expect(
          flags.flag<String>('pricing_test', fallback: 'control'),
          'control',
        );
        expect(flags.flag<bool>('checkout_cta', fallback: false), isFalse);
      },
    );

    test('records one exposure per flag, version and value', () async {
      final flags = build();
      await flags.refresh(context);

      flags.flag<String>('checkout_cta');
      flags.flag<String>('checkout_cta');
      flags.flag<bool>('new_nav');

      expect(exposures, [
        {
          'key': 'checkout_cta',
          'value': 'variant_a',
          'version': 3,
          'reason': 'variant',
        },
        {'key': 'new_nav', 'value': 'true', 'version': 1, 'reason': 'rollout'},
      ]);
    });

    test(
      'records no exposure for an unassigned variant or a missing flag',
      () async {
        final flags = build();
        await flags.refresh(context);

        flags.flag<String>('pricing_test');
        flags.flag<String>('missing');

        expect(exposures, isEmpty);
      },
    );

    test('records a new exposure when the flag version changes', () async {
      final flags = build();
      await flags.refresh(context);
      flags.flag<String>('checkout_cta');

      respond = (_) => http.Response(
        jsonEncode(
          evaluateResponse({
            'checkout_cta': {...checkoutVariant, 'version': 4},
          }),
        ),
        200,
      );
      await flags.refresh(context);
      flags.flag<String>('checkout_cta');

      expect(exposures.map((e) => e['version']), [3, 4]);
    });

    test('records exposures again after resetExposures', () async {
      final flags = build();
      await flags.refresh(context);

      flags.flag<String>('checkout_cta');
      flags.resetExposures();
      flags.flag<String>('checkout_cta');

      expect(exposures, hasLength(2));
    });
  });

  group('reading without exposure', () {
    test('all and payload record nothing', () async {
      final flags = build();
      await flags.refresh(context);

      expect(flags.all, {'checkout_cta': 'variant_a', 'new_nav': true});
      expect(flags.payload('new_nav'), {'color': 'blue'});
      expect(exposures, isEmpty);
    });

    test(
      'eventFlags serializes values and skips what the server rejects',
      () async {
        final flags = build();
        respond = (_) => http.Response(
          jsonEncode(
            evaluateResponse({
              'checkout_cta': checkoutVariant,
              'new_nav': newNavOn,
              'pricing_test': unassignedVariant,
              'k' * 101: {...newNavOn, 'key': 'k' * 101},
            }),
          ),
          200,
        );
        await flags.refresh(context);

        expect(flags.eventFlags, {
          'checkout_cta': 'variant_a',
          'new_nav': 'true',
        });
      },
    );
  });

  group('cache', () {
    test('serves cached flags before the server answers', () async {
      final cache = MemoryFlagCache();
      await build(cache: cache).refresh(context);

      final next = build(cache: cache);
      await next.loadCached('anon-1');
      expect(next.flag<String>('checkout_cta'), 'variant_a');
      expect(requests, hasLength(1));
    });

    test('ignores flags cached for another anonymous id', () async {
      final cache = MemoryFlagCache();
      await build(cache: cache).refresh(context);

      final next = build(cache: cache);
      await next.loadCached('anon-2');
      expect(next.all, isEmpty);
    });

    group('HiveFlagCache', () {
      late Directory dir;

      setUp(() async {
        dir = await Directory.systemTemp.createTemp('rybbit_flags_test_');
      });

      tearDown(() async {
        await Hive.deleteFromDisk();
        await dir.delete(recursive: true);
      });

      test('round-trips flags for the same anonymous id only', () async {
        final cache = HiveFlagCache();
        await cache.init(hivePath: dir.path);
        await cache.save('anon-1', {'checkout_cta': checkoutVariant});

        expect(await cache.load('anon-1'), {'checkout_cta': checkoutVariant});
        expect(await cache.load('anon-2'), isNull);

        await cache.clear();
        expect(await cache.load('anon-1'), isNull);
        await cache.dispose();
      });
    });
  });

  group('isUnknownVisitorIdRejection', () {
    // The exact answer of a Rybbit 2.9.x server, reproduced with its zod.
    const before210 =
        '{"success":false,"error":"Invalid payload","details":{"formErrors":'
        '["Unrecognized key(s) in object: \'visitor_id\'"],"fieldErrors":{}}}';

    test('recognises a server before 2.10 rejecting visitor_id', () {
      expect(isUnknownVisitorIdRejection(400, before210), isTrue);
    });

    test('ignores other rejections', () {
      expect(isUnknownVisitorIdRejection(200, before210), isFalse);
      expect(
        isUnknownVisitorIdRejection(
          400,
          '{"error":"Invalid payload","details":{"formErrors":'
          '["Unrecognized key(s) in object: \'foo\'"]}}',
        ),
        isFalse,
      );
      expect(
        isUnknownVisitorIdRejection(
          400,
          '{"error":"Invalid payload","details":{"fieldErrors":'
          '{"visitor_id":["String must contain at most 64 character(s)"]}}}',
        ),
        isFalse,
      );
    });
  });

  group('TrackEvent', () {
    test('sends feature_flags and visitor_id', () {
      final json = TrackEvent.customEvent(
        siteId: 'abc123',
        eventName: 'signup_completed',
        featureFlags: const {'checkout_cta': 'variant_a'},
        visitorId: 'anon-1',
      ).toJson();

      expect(json['feature_flags'], {'checkout_cta': 'variant_a'});
      expect(json['visitor_id'], 'anon-1');
    });

    test('leaves both out when there are none', () {
      final json = TrackEvent.pageview(
        siteId: 'abc123',
        pathname: '/home',
        featureFlags: const {},
      ).toJson();

      expect(json.containsKey('feature_flags'), isFalse);
      expect(json.containsKey('visitor_id'), isFalse);
    });

    test('copyWith carries them over', () {
      final event = TrackEvent.pageview(
        siteId: 'abc123',
        pathname: '/home',
      ).copyWith(featureFlags: {'new_nav': 'true'}, visitorId: 'anon-1');

      expect(event.toJson()['feature_flags'], {'new_nav': 'true'});
      expect(event.copyWith(pathname: '/x').visitorId, 'anon-1');
    });
  });
}
