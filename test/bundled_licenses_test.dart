import 'package:downloader/presentation/settings/bundled_licenses.dart';
import 'package:downloader/presentation/settings/licenses_page.dart';
import 'package:downloader/presentation/theme/matinee_theme.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const List<String> requiredPackages = <String>[
    'Barlow and Barlow Condensed',
    'yt-dlp 2026.12.12',
    'yt-dlp-ejs 0.9.0',
    'Meriyah (via yt-dlp-ejs)',
    'Astring (via yt-dlp-ejs)',
    'youtubedl-android 0.18.1',
    'Python 3.12.11',
    'FFmpeg 7.1.1',
    'QuickJS 2025-04-26',
  ];

  const Map<String, String> expectedSnippets = <String, String>{
    'Barlow and Barlow Condensed': 'SIL OPEN FONT LICENSE Version 1.1',
    'yt-dlp 2026.12.12': 'unencumbered software released into the public domain',
    'yt-dlp-ejs 0.9.0': 'unencumbered software released into the public domain',
    'Meriyah (via yt-dlp-ejs)': 'ISC License',
    'Astring (via yt-dlp-ejs)': 'David Bonnet',
    'youtubedl-android 0.18.1': 'GNU GENERAL PUBLIC LICENSE',
    'Python 3.12.11': 'PYTHON SOFTWARE FOUNDATION LICENSE VERSION 2',
    'FFmpeg 7.1.1': 'GNU GENERAL PUBLIC LICENSE',
    'QuickJS 2025-04-26': 'Fabrice Bellard',
  };

  group('bundledLicenses', () {
    test('lists every required bundled component with a distinct name', () {
      final List<String> declared = bundledLicenses
          .expand((BundledLicense spec) => spec.packages)
          .toList();
      for (final String name in requiredPackages) {
        expect(declared, contains(name));
      }
      expect(declared.toSet().length, equals(declared.length));
    });

    test('loads verbatim license text for every bundled component', () async {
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
        expect(
          loaded[name],
          contains(expectedSnippets[name]!),
          reason: 'Unexpected license text for $name',
        );
      }
    });
  });

  testWidgets(
    'tapping Third-party licenses registers every bundled component',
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
