import 'package:downloader/domain/app_update.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const String validSha =
      '78e91617a0e65e27f545c9fd3a9fca67ccb9afeb253d769d4ed48e8874cb57ec';

  group('compareAppVersions', () {
    test('compares versions numerically so 1.10.0 is newer than 1.9.0', () {
      expect(compareAppVersions('1.10.0', '1.9.0'), greaterThan(0));
      expect(compareAppVersions('1.9.0', '1.10.0'), lessThan(0));
      expect(compareAppVersions('v1.10.0', '1.9.0+3'), greaterThan(0));
    });

    test('treats missing trailing segments as zero', () {
      expect(compareAppVersions('1.2', '1.2.0'), equals(0));
      expect(compareAppVersions('v2.0', '2.0.0+10'), equals(0));
      expect(compareAppVersions('1.2.1', '1.2'), greaterThan(0));
    });

    test('throws on non-numeric versions', () {
      expect(() => compareAppVersions('1.2.0-beta', '1.2.0'), throwsFormatException);
      expect(() => compareAppVersions('latest', '1.0.0'), throwsFormatException);
    });
  });

  group('parseReleaseSha256', () {
    test('strips sha256 prefix and lowercases hex', () {
      expect(
        parseReleaseSha256('sha256:${validSha.toUpperCase()}'),
        equals(validSha),
      );
      expect(parseReleaseSha256(validSha), equals(validSha));
    });

    test('rejects missing or malformed digests', () {
      expect(parseReleaseSha256(null), isNull);
      expect(parseReleaseSha256(''), isNull);
      expect(parseReleaseSha256('sha256:abc123'), isNull);
      expect(parseReleaseSha256('md5:$validSha'), isNull);
    });
  });

  group('pickAppReleaseAsset', () {
    const List<AppReleaseAsset> assets = <AppReleaseAsset>[
      AppReleaseAsset(
        name: 'app-armeabi-v7a-release.apk',
        downloadUrl: 'https://example.com/arm32.apk',
        sizeBytes: 100,
        sha256: 'sha256:$validSha',
      ),
      AppReleaseAsset(
        name: 'app-arm64-v8a-release.apk',
        downloadUrl: 'https://example.com/arm64.apk',
        sizeBytes: 200,
        sha256: 'sha256:$validSha',
      ),
      AppReleaseAsset(
        name: 'app-x86_64-release.apk',
        downloadUrl: 'https://example.com/x64.apk',
        sizeBytes: 300,
        sha256: 'sha256:$validSha',
      ),
    ];

    test('picks the first ABI supported by the phone', () {
      final AppUpdateInfo? info = pickAppReleaseAsset(
        version: 'v1.3.0',
        assets: assets,
        supportedAbis: const <String>['arm64-v8a', 'armeabi-v7a'],
      );
      expect(info, isNotNull);
      expect(info!.version, equals('1.3.0'));
      expect(info.downloadUrl, equals('https://example.com/arm64.apk'));
      expect(info.sizeBytes, equals(200));
      expect(info.sha256, equals(validSha));
    });

    test('falls back to a later ABI when the first has no asset', () {
      final AppUpdateInfo? info = pickAppReleaseAsset(
        version: '1.3.0',
        assets: assets,
        supportedAbis: const <String>['riscv64', 'x86_64'],
      );
      expect(info?.downloadUrl, equals('https://example.com/x64.apk'));
    });

    test('rejects an asset without size or valid SHA-256', () {
      expect(
        pickAppReleaseAsset(
          version: '1.3.0',
          assets: const <AppReleaseAsset>[
            AppReleaseAsset(
              name: 'app-x86_64-release.apk',
              downloadUrl: 'https://example.com/x64.apk',
              sizeBytes: 0,
              sha256: 'sha256:$validSha',
            ),
          ],
          supportedAbis: const <String>['x86_64'],
        ),
        isNull,
      );
      expect(
        pickAppReleaseAsset(
          version: '1.3.0',
          assets: const <AppReleaseAsset>[
            AppReleaseAsset(
              name: 'app-x86_64-release.apk',
              downloadUrl: 'https://example.com/x64.apk',
              sizeBytes: 300,
              sha256: null,
            ),
          ],
          supportedAbis: const <String>['x86_64'],
        ),
        isNull,
      );
    });
  });

  group('AppUpdateInfo.fromJson', () {
    const AppUpdateInfo info = AppUpdateInfo(
      version: '1.3.0',
      downloadUrl: 'https://example.com/x64.apk',
      sizeBytes: 300,
      sha256: validSha,
    );

    test('restores what toJson wrote', () {
      expect(AppUpdateInfo.fromJson(info.toJson()), equals(info));
    });

    test('is null for anything damaged', () {
      expect(AppUpdateInfo.fromJson(null), isNull);
      expect(AppUpdateInfo.fromJson('1.3.0'), isNull);
      for (final String key in info.toJson().keys) {
        expect(
          AppUpdateInfo.fromJson(info.toJson()..remove(key)),
          isNull,
          reason: 'without $key',
        );
      }
      expect(
        AppUpdateInfo.fromJson(info.toJson()..['version'] = 'latest'),
        isNull,
      );
    });
  });

  group('isAppUpdateCheckDue', () {
    const int dayMs = 24 * 60 * 60 * 1000;

    test('is due when never checked or after 24 hours', () {
      expect(isAppUpdateCheckDue(null, nowMs: 1000), isTrue);
      expect(isAppUpdateCheckDue(1000, nowMs: 1000 + dayMs - 1), isFalse);
      expect(isAppUpdateCheckDue(1000, nowMs: 1000 + dayMs), isTrue);
      expect(isAppUpdateCheckDue(5000, nowMs: 1000), isTrue);
    });
  });

  group('isAppVersionHidden', () {
    test('hides dismissed version until a strictly newer one arrives', () {
      expect(isAppVersionHidden('1.3.0', null), isFalse);
      expect(isAppVersionHidden('1.3.0', '1.3.0'), isTrue);
      expect(isAppVersionHidden('1.2.0', '1.3.0'), isTrue);
      expect(isAppVersionHidden('1.10.0', '1.9.0'), isFalse);
      expect(isAppVersionHidden('1.9.0', '1.10.0'), isTrue);
    });
  });
}
