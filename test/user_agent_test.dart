import 'package:flutter_test/flutter_test.dart';
import 'package:rybbit_flutter/src/user_agent.dart';
import 'package:rybbit_flutter/src/version.dart';

const sdk = 'RybbitFlutter/$rybbitFlutterVersion';

void main() {
  group('androidUserAgent', () {
    test('uses the Chrome-on-Android frame with the model', () {
      expect(
        androidUserAgent(
          osVersion: '14',
          model: 'SM-S918B',
          appVersion: '2.4.1',
        ),
        'Mozilla/5.0 (Linux; Android 14; SM-S918B) AppleWebKit/537.36 '
        '(KHTML, like Gecko) $sdk 2.4.1',
      );
    });

    test('leaves out an empty model and app version', () {
      expect(
        androidUserAgent(osVersion: '14', model: ''),
        'Mozilla/5.0 (Linux; Android 14) AppleWebKit/537.36 '
        '(KHTML, like Gecko) $sdk',
      );
    });

    test('strips characters that would break the comment or header', () {
      expect(
        androidUserAgent(
          osVersion: '14',
          model: 'Weird; Model (X) é',
          appVersion: '1.0 beta',
        ),
        'Mozilla/5.0 (Linux; Android 14; Weird Model X) AppleWebKit/537.36 '
        '(KHTML, like Gecko) $sdk 1.0beta',
      );
    });
  });

  group('iosUserAgent', () {
    test('uses the iPhone frame with an underscored version', () {
      expect(
        iosUserAgent(
          systemVersion: '17.5.1',
          model: 'iPhone',
          appVersion: '2.4.1',
        ),
        'Mozilla/5.0 (iPhone; CPU iPhone OS 17_5_1 like Mac OS X) '
        'AppleWebKit/605.1.15 (KHTML, like Gecko) $sdk 2.4.1',
      );
    });

    test('uses the iPad frame on an iPad', () {
      expect(
        iosUserAgent(systemVersion: '17.5', model: 'iPad', appVersion: '1.0'),
        'Mozilla/5.0 (iPad; CPU OS 17_5 like Mac OS X) '
        'AppleWebKit/605.1.15 (KHTML, like Gecko) $sdk 1.0',
      );
    });

    test('uses the iPod frame on an iPod touch', () {
      expect(
        iosUserAgent(systemVersion: '15.8', model: 'iPod touch'),
        startsWith(
          'Mozilla/5.0 (iPod touch; CPU iPhone OS 15_8 like Mac OS X)',
        ),
      );
    });
  });

  group('desktop user agents', () {
    test('macOS sends its real version', () {
      expect(
        macOsUserAgent(majorVersion: 14, minorVersion: 5, appVersion: '1.0'),
        'Mozilla/5.0 (Macintosh; Intel Mac OS X 14_5) '
        'AppleWebKit/605.1.15 (KHTML, like Gecko) $sdk 1.0',
      );
      expect(
        macOsUserAgent(majorVersion: 15, minorVersion: 1, patchVersion: 2),
        contains('Intel Mac OS X 15_1_2)'),
      );
    });

    test('Windows and Linux use the Chrome frames', () {
      expect(
        windowsUserAgent(appVersion: '1.0'),
        'Mozilla/5.0 (Windows NT 10.0; Win64; x64) '
        'AppleWebKit/537.36 (KHTML, like Gecko) $sdk 1.0',
      );
      expect(
        linuxUserAgent(appVersion: '1.0'),
        'Mozilla/5.0 (X11; Linux x86_64) '
        'AppleWebKit/537.36 (KHTML, like Gecko) $sdk 1.0',
      );
    });
  });

  group('fallbackUserAgent', () {
    test('keeps a platform comment after the SDK token', () {
      expect(
        fallbackUserAgent(platform: 'fuchsia', appVersion: '1.0'),
        '$sdk (fuchsia) 1.0',
      );
    });

    test('falls back to Flutter when the platform is empty', () {
      expect(fallbackUserAgent(platform: ''), '$sdk (Flutter)');
    });
  });

  test('no user agent carries a Chrome version', () {
    // Rybbit scores a Chrome token without browser fetch headers as a bot,
    // and convicts old Chrome majors as fabricated.
    final all = [
      androidUserAgent(osVersion: '14', model: 'Pixel 8', appVersion: '1.0'),
      iosUserAgent(systemVersion: '17.5', model: 'iPhone', appVersion: '1.0'),
      macOsUserAgent(majorVersion: 14, minorVersion: 5, appVersion: '1.0'),
      windowsUserAgent(appVersion: '1.0'),
      linuxUserAgent(appVersion: '1.0'),
    ];
    for (final ua in all) {
      expect(ua, isNot(contains('Chrome/')));
    }
  });
}
