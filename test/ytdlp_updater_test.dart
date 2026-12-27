import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:downloader/domain/i_engine_updater.dart';
import 'package:downloader/infrastructure/ytdlp_process.dart';
import 'package:downloader/infrastructure/ytdlp_updater.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

const String _latest =
    'https://api.github.com/repos/yt-dlp/yt-dlp/releases/latest';
const String _release =
    'https://github.com/yt-dlp/yt-dlp/releases/download/2027.01.02';

/// Answers text by URL and records what was asked for.
class _FakeSite implements HttpClientAdapter {
  _FakeSite(this.routes);

  final Map<String, String> routes;
  final List<String> asked = <String>[];

  @override
  void close({bool force = false}) {}

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    final String url = options.uri.toString();
    asked.add(url);
    final String? body = routes[url];
    return ResponseBody.fromBytes(
      utf8.encode(body ?? 'missing'),
      body == null ? 404 : 200,
      headers: <String, List<String>>{
        Headers.contentTypeHeader: <String>[
          url == _latest ? 'application/json' : 'application/octet-stream',
        ],
      },
    );
  }
}

class _FakeProcess implements YtDlpProcess {
  String installed = '2026.12.12';
  bool broken = false;
  PlatformException? installError;
  String? installedPath;
  String? installedContent;
  String? installedSha;
  String? installedVersion;

  @override
  Future<String> version() async =>
      broken ? throw StateError('broken') : installed;

  @override
  Future<void> install(
    String path, {
    required String sha256,
    required String version,
  }) async {
    installedPath = path;
    installedContent = File(path).readAsStringSync();
    installedSha = sha256;
    installedVersion = version;
    final PlatformException? error = installError;
    if (error != null) throw error;
  }

  @override
  Future<void> cancel() async {}

  @override
  Future<YtDlpResult> run(
    List<String> args, {
    void Function(String line)? onLine,
  }) => throw UnimplementedError();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const MethodChannel paths = MethodChannel('plugins.flutter.io/path_provider');
  final String sha = 'a' * 64;
  late Directory temp;
  late _FakeProcess process;
  late _FakeSite site;

  YtDlpUpdater updater() =>
      YtDlpUpdater(process, dio: Dio()..httpClientAdapter = site);

  setUp(() {
    temp = Directory.systemTemp.createTempSync('updater');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(paths, (_) async => temp.path);
    process = _FakeProcess();
    site = _FakeSite(<String, String>{
      _latest: '{"tag_name": "2027.01.02"}',
      '$_release/yt-dlp': 'new engine',
      '$_release/SHA2-256SUMS':
          '${'b' * 64}  yt-dlp.exe\n$sha  yt-dlp\n${'c' * 64}  yt-dlp_linux\n',
    });
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(paths, null);
    temp.deleteSync(recursive: true);
  });

  test('installs the asset with the checksum listed for it', () async {
    expect(await updater().update(), EngineUpdate.updated);
    expect(process.installedContent, 'new engine');
    expect(process.installedSha, sha);
    expect(process.installedVersion, '2027.01.02');
  });

  test('the installed version is not downloaded again', () async {
    process.installed = '2027.01.02';
    expect(await updater().update(), EngineUpdate.alreadyLatest);
    expect(site.asked, <String>[_latest]);
  });

  test('a newer installed version is never replaced by an older one', () async {
    process.installed = '2027.01.02.1';
    expect(await updater().update(), EngineUpdate.alreadyLatest);
  });

  test('an engine that does not start can still be replaced', () async {
    process.broken = true;
    expect(await updater().update(), EngineUpdate.updated);
  });

  test('a tag that is not a version is refused', () async {
    site.routes[_latest] = '{"tag_name": "../../evil"}';
    await expectLater(updater().update(), throwsFormatException);
    expect(site.asked, <String>[_latest]);
  });

  test('a missing checksum installs nothing', () async {
    site.routes['$_release/SHA2-256SUMS'] = '$sha  yt-dlp.exe\n';
    await expectLater(updater().update(), throwsFormatException);
    expect(process.installedPath, isNull);
  });

  test('the temp file is deleted after success and after failure', () async {
    await updater().update();
    expect(File(process.installedPath!).existsSync(), isFalse);

    process
      ..installedPath = null
      ..installError = PlatformException(code: 'CHECKSUM_MISMATCH');
    await expectLater(updater().update(), throwsA(isA<PlatformException>()));
    expect(File(process.installedPath!).existsSync(), isFalse);
  });

  test('an engine in use is reported as busy', () async {
    process.installError = PlatformException(code: 'BUSY');
    await expectLater(updater().update(), throwsA(isA<EngineBusyException>()));
  });
}
