import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:downloader/domain/app_update.dart';
import 'package:downloader/infrastructure/github_app_updater.dart';
import 'package:flutter_test/flutter_test.dart';

class _FakeBridge implements AppUpdaterBridge {
  _FakeBridge({
    this.versionName = '1.9.0',
    this.supportedAbis = const <String>['arm64-v8a', 'armeabi-v7a'],
    this.verifyResult = true,
    this.installResult = AppInstallResult.launched,
  });

  String versionName;
  List<String> supportedAbis;
  bool verifyResult;
  bool canInstall = true;
  AppInstallResult installResult;

  final List<String> verifiedPaths = <String>[];
  String? installedPath;

  @override
  Future<InstalledAppInfo> getAppInfo() async => InstalledAppInfo(
    versionName: versionName,
    supportedAbis: supportedAbis,
  );

  @override
  Future<bool> verifyApk(
    String path, {
    required int expectedSize,
    required String expectedSha256,
  }) async {
    verifiedPaths.add(path);
    return verifyResult;
  }

  @override
  Future<bool> canInstallPackages() async => canInstall;

  @override
  Future<AppInstallResult> installApk(
    String path, {
    required int expectedSize,
    required String expectedSha256,
  }) async {
    installedPath = path;
    return installResult;
  }
}

class _FakeAdapter implements HttpClientAdapter {
  _FakeAdapter(this._handler);

  final Future<ResponseBody> Function(RequestOptions options) _handler;
  final List<RequestOptions> requests = <RequestOptions>[];

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) {
    requests.add(options);
    return _handler(options);
  }

  @override
  void close({bool force = false}) {}
}

void main() {
  const String validSha =
      '78e91617a0e65e27f545c9fd3a9fca67ccb9afeb253d769d4ed48e8874cb57ec';
  final Uint8List apkBytes = Uint8List.fromList(
    List<int>.generate(16, (int i) => i),
  );

  late Directory tempDir;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('matinee_app_update_test_');
  });

  tearDown(() async {
    if (await tempDir.exists()) await tempDir.delete(recursive: true);
  });

  Dio makeDio(Future<ResponseBody> Function(RequestOptions options) handler) {
    final Dio dio = Dio();
    dio.httpClientAdapter = _FakeAdapter(handler);
    return dio;
  }

  ResponseBody jsonBody(Map<String, Object?> payload) =>
      ResponseBody.fromString(
        jsonEncode(payload),
        200,
        headers: <String, List<String>>{
          Headers.contentTypeHeader: <String>['application/json'],
        },
      );

  group('GitHubAppUpdater.checkLatest', () {
    test('returns null when installed version is already latest', () async {
      final _FakeBridge bridge = _FakeBridge(versionName: '1.10.0');
      final Dio dio = makeDio(
        (_) async => jsonBody(<String, Object?>{
          'tag_name': 'v1.9.0',
          'assets': const <Object?>[],
        }),
      );
      final GitHubAppUpdater updater = GitHubAppUpdater(
        bridge: bridge,
        dio: dio,
        filesDir: () async => tempDir,
      );

      expect(await updater.checkLatest(), isNull);
    });

    test('selects matching ABI asset and sends no user data', () async {
      final _FakeBridge bridge = _FakeBridge(
        versionName: '1.9.0',
        supportedAbis: const <String>['arm64-v8a', 'armeabi-v7a'],
      );
      final _FakeAdapter adapter = _FakeAdapter(
        (_) async => jsonBody(<String, Object?>{
          'tag_name': 'v1.10.0',
          'assets': <Object?>[
            <String, Object?>{
              'name': 'app-armeabi-v7a-release.apk',
              'browser_download_url': 'https://example.com/arm32.apk',
              'size': 10,
              'digest': 'sha256:$validSha',
            },
            <String, Object?>{
              'name': 'app-arm64-v8a-release.apk',
              'browser_download_url': 'https://example.com/arm64.apk',
              'size': apkBytes.length,
              'digest': 'sha256:$validSha',
            },
          ],
        }),
      );
      final Dio dio = Dio()..httpClientAdapter = adapter;
      final GitHubAppUpdater updater = GitHubAppUpdater(
        bridge: bridge,
        dio: dio,
        filesDir: () async => tempDir,
      );

      final AppUpdateInfo? info = await updater.checkLatest();
      expect(info, isNotNull);
      expect(info!.version, equals('1.10.0'));
      expect(info.downloadUrl, equals('https://example.com/arm64.apk'));
      expect(info.sizeBytes, equals(apkBytes.length));
      expect(info.sha256, equals(validSha));
      expect(
        adapter.requests.single.uri.toString(),
        equals(
          'https://api.github.com/repos/mahmoudfarahat2647/Matinee/releases/latest',
        ),
      );
      expect(adapter.requests.single.queryParameters, isEmpty);
      expect(adapter.requests.single.headers.containsKey('cookie'), isFalse);
      expect(
        adapter.requests.single.headers.containsKey('authorization'),
        isFalse,
      );
    });
  });

  group('GitHubAppUpdater.download', () {
    test('saves verified APK inside app_updates and deletes old files', () async {
      final Directory updatesDir = Directory(
        '${tempDir.path}/${GitHubAppUpdater.updatesDirName}',
      );
      await updatesDir.create(recursive: true);
      final File oldApk = File('${updatesDir.path}/matinee-1.1.0.apk');
      final File stalePart = File('${updatesDir.path}/matinee-1.9.0.apk.part');
      await oldApk.writeAsBytes(const <int>[1, 2, 3]);
      await stalePart.writeAsBytes(const <int>[4, 5, 6]);

      final _FakeBridge bridge = _FakeBridge(verifyResult: true);
      final Dio dio = makeDio((_) async => ResponseBody.fromBytes(apkBytes, 200));
      final GitHubAppUpdater updater = GitHubAppUpdater(
        bridge: bridge,
        dio: dio,
        filesDir: () async => tempDir,
      );
      const AppUpdateInfo release = AppUpdateInfo(
        version: '1.10.0',
        downloadUrl: 'https://example.com/arm64.apk',
        sizeBytes: 16,
        sha256: validSha,
      );

      final String path = await updater.download(release);
      expect(path, endsWith('app_updates${Platform.pathSeparator}matinee-1.10.0.apk'));
      expect(await File(path).exists(), isTrue);
      expect(await oldApk.exists(), isFalse);
      expect(await stalePart.exists(), isFalse);
      expect(bridge.verifiedPaths, hasLength(1));
    });

    test('deletes partial file when size does not match', () async {
      final _FakeBridge bridge = _FakeBridge(verifyResult: true);
      final Dio dio = makeDio(
        (_) async => ResponseBody.fromBytes(const <int>[1, 2, 3], 200),
      );
      final GitHubAppUpdater updater = GitHubAppUpdater(
        bridge: bridge,
        dio: dio,
        filesDir: () async => tempDir,
      );
      const AppUpdateInfo release = AppUpdateInfo(
        version: '1.10.0',
        downloadUrl: 'https://example.com/arm64.apk',
        sizeBytes: 16,
        sha256: validSha,
      );

      await expectLater(updater.download(release), throwsFormatException);
      final Directory updatesDir = Directory(
        '${tempDir.path}/${GitHubAppUpdater.updatesDirName}',
      );
      expect(await updatesDir.list().toList(), isEmpty);
      expect(bridge.verifiedPaths, isEmpty);
    });

    test('deletes partial file when SHA-256 verification fails', () async {
      final _FakeBridge bridge = _FakeBridge(verifyResult: false);
      final Dio dio = makeDio((_) async => ResponseBody.fromBytes(apkBytes, 200));
      final GitHubAppUpdater updater = GitHubAppUpdater(
        bridge: bridge,
        dio: dio,
        filesDir: () async => tempDir,
      );
      const AppUpdateInfo release = AppUpdateInfo(
        version: '1.10.0',
        downloadUrl: 'https://example.com/arm64.apk',
        sizeBytes: 16,
        sha256: validSha,
      );

      await expectLater(updater.download(release), throwsFormatException);
      final Directory updatesDir = Directory(
        '${tempDir.path}/${GitHubAppUpdater.updatesDirName}',
      );
      expect(await updatesDir.list().toList(), isEmpty);
    });
  });

  group('GitHubAppUpdater.hasDownloadedApk and install', () {
    test('deletes invalid existing APK when checking or installing', () async {
      final Directory updatesDir = Directory(
        '${tempDir.path}/${GitHubAppUpdater.updatesDirName}',
      );
      await updatesDir.create(recursive: true);
      final File apk = File('${updatesDir.path}/matinee-1.10.0.apk');
      await apk.writeAsBytes(apkBytes);

      final _FakeBridge bridge = _FakeBridge(
        verifyResult: false,
        installResult: AppInstallResult.invalidApk,
      );
      final GitHubAppUpdater updater = GitHubAppUpdater(
        bridge: bridge,
        dio: makeDio((_) async => ResponseBody.fromBytes(apkBytes, 200)),
        filesDir: () async => tempDir,
      );
      const AppUpdateInfo release = AppUpdateInfo(
        version: '1.10.0',
        downloadUrl: 'https://example.com/arm64.apk',
        sizeBytes: 16,
        sha256: validSha,
      );

      expect(await updater.hasDownloadedApk(release), isFalse);
      expect(await apk.exists(), isFalse);
    });
  });
}
