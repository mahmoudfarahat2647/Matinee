import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  group('App name', () {
    test('the launcher shows Nazzel', () {
      final String manifest =
          File('android/app/src/main/AndroidManifest.xml').readAsStringSync();

      expect(manifest, contains('android:label="Nazzel"'));
    });

    test('the app title is Nazzel', () {
      final String main = File('lib/main.dart').readAsStringSync();

      expect(main, contains("title: 'Nazzel',"));
    });

    test('the application ID is the published one', () {
      final String gradle =
          File('android/app/build.gradle.kts').readAsStringSync();

      expect(
        gradle,
        contains('applicationId = "io.github.mahmoudfarahat2647.nazzel"'),
      );
    });
  });
}
