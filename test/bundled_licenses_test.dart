import 'dart:io';

import 'package:downloader/presentation/settings/bundled_licenses.dart';
import 'package:downloader/presentation/settings/licenses_page.dart';
import 'package:downloader/presentation/theme/matinee_theme.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  // For every part, words of its own text up to the closing ones, so that a
  // missing, swapped or cut text fails.
  const Map<String, List<String>> expectedPhrases = <String, List<String>>{
    'Barlow and Barlow Condensed': <String>[
      'Copyright 2017 The Barlow Project Authors',
      'SIL OPEN FONT LICENSE Version 1.1',
      'OTHER DEALINGS IN THE FONT SOFTWARE.',
    ],
    'yt-dlp 2026.12.12': <String>[
      'unencumbered software released into the public domain',
      'please refer to <http://unlicense.org/>',
    ],
    'yt-dlp-ejs 0.9.0': <String>[
      'unencumbered software released into the public domain',
      'please refer to <https://unlicense.org/>',
    ],
    'Meriyah (via yt-dlp-ejs)': <String>[
      'ISC License',
      'Copyright (c) 2019 and later, KFlash and others.',
      'USE OR PERFORMANCE OF THIS SOFTWARE.',
    ],
    'Astring (via yt-dlp-ejs)': <String>[
      'Copyright (c) 2015, David Bonnet',
      'OTHER DEALINGS IN THE SOFTWARE.',
    ],
    'youtubedl-android 0.18.1': <String>[
      'GNU GENERAL PUBLIC LICENSE',
      'Version 3, 29 June 2007',
      '<https://www.gnu.org/licenses/why-not-lgpl.html>',
    ],
    'Python 3.12.11': <String>[
      'PYTHON SOFTWARE FOUNDATION LICENSE VERSION 2',
      'PERFORMANCE OF THIS SOFTWARE.',
    ],
    // The closing address differs from the one in youtubedl-android's copy.
    'FFmpeg 7.1.1': <String>[
      'GNU GENERAL PUBLIC LICENSE',
      'Version 3, 29 June 2007',
      '<http://www.gnu.org/philosophy/why-not-lgpl.html>',
    ],
    'QuickJS 2025-04-26': <String>[
      'Copyright (c) 2017-2021 Fabrice Bellard',
      'Copyright (c) 2017-2021 Charlie Gordon',
      'OTHER DEALINGS IN THE SOFTWARE.',
    ],
  };
  final Iterable<String> requiredPackages = expectedPhrases.keys;

  group('bundledLicenses', () {
    test('lists every required part with a distinct name', () {
      final List<String> declared = bundledLicenses
          .expand((BundledLicense spec) => spec.packages)
          .toList();
      for (final String name in requiredPackages) {
        expect(declared, contains(name));
      }
      expect(declared.toSet().length, equals(declared.length));
    });

    test('loads the whole license text of every required part', () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      final List<LicenseEntry> entries = await loadBundledLicenses(
        rootBundle,
      ).toList();
      final Map<String, String> loaded = <String, String>{
        for (final LicenseEntry entry in entries)
          for (final String package in entry.packages)
            package: entry.paragraphs
                .map((LicenseParagraph p) => p.text)
                .join('\n'),
      };

      for (final String name in requiredPackages) {
        expect(loaded.containsKey(name), isTrue, reason: 'Missing $name');
        for (final String phrase in expectedPhrases[name]!) {
          expect(
            loaded[name],
            contains(phrase),
            reason: 'Unexpected license text for $name',
          );
        }
      }
    });

    test('names the versions the app ships', () {
      final Set<String> declared = bundledLicenses
          .expand((BundledLicense spec) => spec.packages)
          .toSet();
      String shipped(String path, RegExp version) =>
          version.firstMatch(File(path).readAsStringSync())!.group(1)!;

      final String ytDlp = shipped(
        'android/app/src/main/kotlin/com/example/downloader/YtDlpBridge.kt',
        RegExp(r'BUNDLED = "([^"]+)"'),
      );
      expect(declared, contains('yt-dlp $ytDlp'));

      for (final String module in <String>['library', 'ffmpeg']) {
        final String version = shipped(
          'android/app/build.gradle.kts',
          RegExp('youtubedl-android:$module:([^"]+)"'),
        );
        expect(declared, contains('youtubedl-android $version'));
      }
    });
  });

  testWidgets(
    'tapping Third-party licenses registers every required part',
    (WidgetTester tester) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: MatineeTheme.dark(),
          home: const LicensesPage(),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('Third-party licenses'));
      await tester.pump();

      final List<LicenseEntry> allEntries =
          await tester.runAsync(() => LicenseRegistry.licenses.toList()) ??
          const <LicenseEntry>[];
      final Set<String> registeredPackages = allEntries
          .expand((LicenseEntry entry) => entry.packages)
          .toSet();
      for (final String name in requiredPackages) {
        expect(
          registeredPackages,
          contains(name),
          reason: '$name is not registered in LicenseRegistry',
        );
      }
    },
  );
}
