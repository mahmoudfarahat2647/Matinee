import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:downloader/domain/download_request.dart';
import 'package:downloader/infrastructure/dio_download_service.dart';
import 'package:downloader/infrastructure/download_dio.dart';
import 'package:downloader/infrastructure/hls_download_service.dart';
import 'package:downloader/infrastructure/webview_video_sniffer.dart';
import 'package:flutter/services.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:flutter_test/flutter_test.dart';

/// Serves canned bodies by URL and records the headers of every request.
class _FakeServer implements HttpClientAdapter {
  _FakeServer(this.routes);

  final Map<String, _Reply> routes;
  final Map<String, Map<String, dynamic>> seenHeaders =
      <String, Map<String, dynamic>>{};

  @override
  void close({bool force = false}) {}

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    final String url = options.uri.toString();
    seenHeaders[url] = Map<String, dynamic>.of(options.headers);
    final _Reply? reply = routes[url];
    if (reply == null) return ResponseBody.fromString('missing', 404);
    final ResponseBody body = ResponseBody.fromBytes(
      reply.body,
      200,
      headers: <String, List<String>>{
        Headers.contentTypeHeader: <String>[reply.type],
      },
    );
    if (reply.redirectedTo != null) {
      body.redirects = <RedirectRecord>[
        RedirectRecord(302, 'GET', Uri.parse(reply.redirectedTo!)),
      ];
    }
    return body;
  }
}

/// Fails every request the way Dio does without a connection.
class _OfflineServer implements HttpClientAdapter {
  DioExceptionType type = DioExceptionType.connectionError;

  @override
  void close({bool force = false}) {}

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async => throw DioException(requestOptions: options, type: type);
}

class _Reply {
  _Reply(this.body, this.type) : redirectedTo = null;
  _Reply.text(String text, this.type, {this.redirectedTo})
    : body = utf8.encode(text);

  final List<int> body;
  final String type;
  final String? redirectedTo;
}

/// Cookie store double: returns the cookies set for a URL's host.
class _FakeCookiePlatform extends InAppWebViewPlatform {
  _FakeCookiePlatform(this.byHost);

  final Map<String, Map<String, String>> byHost;

  @override
  PlatformCookieManager createPlatformCookieManager(
    PlatformCookieManagerCreationParams params,
  ) => _FakeCookieManager(params, byHost);
}

class _FakeCookieManager extends PlatformCookieManager {
  _FakeCookieManager(super.params, this._byHost) : super.implementation();

  final Map<String, Map<String, String>> _byHost;

  @override
  Future<List<Cookie>> getCookies({
    required WebUri url,
    PlatformInAppWebViewController? iosBelow11WebViewController,
    PlatformInAppWebViewController? webViewController,
  }) async => <Cookie>[
    for (final MapEntry<String, String> c
        in (_byHost[url.host] ?? const <String, String>{}).entries)
      Cookie(name: c.key, value: c.value),
  ];
}

const String _playlistType = 'application/vnd.apple.mpegurl';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory temp;
  late Directory files;

  /// The app's cookie manager is a singleton, so the tests share one store.
  final Map<String, Map<String, String>> cookies =
      <String, Map<String, String>>{};
  InAppWebViewPlatform.instance = _FakeCookiePlatform(cookies);
  setUp(cookies.clear);

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('downloader_cache');
    files = await Directory.systemTemp.createTemp('downloader_files');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          (MethodCall call) async => switch (call.method) {
            'getApplicationSupportDirectory' => files.path,
            _ => temp.path,
          },
        );
  });

  tearDown(() {
    temp.delete(recursive: true);
    files.delete(recursive: true);
  });

  group('DioDownloadService', () {
    Future<({String? path, String? error})> run(
      _FakeServer server,
      DownloadRequest request,
    ) async {
      String? path;
      String? error;
      await DioDownloadService(dio: Dio()..httpClientAdapter = server).download(
        request,
        onProgress: (_) {},
        onComplete: (String p) => path = p,
        onError: (String e) => error = e,
      );
      return (path: path, error: error);
    }

    DownloadRequest request({Map<String, String>? headers}) => DownloadRequest(
      url: 'https://cdn.example.com/a.mp4',
      suggestedFileName: 'a.mp4',
      detectedAt: DateTime(2026),
      headers: headers,
    );

    test('keeps the page referer and sends a browser user agent', () async {
      final _FakeServer server = _FakeServer(<String, _Reply>{
        'https://cdn.example.com/a.mp4': _Reply(
          Uint8List(200 * 1024),
          'video/mp4',
        ),
      });
      final ({String? path, String? error}) result = await run(
        server,
        request(headers: <String, String>{'Referer': 'https://site.example/'}),
      );

      expect(result.error, isNull);
      expect(result.path, startsWith('${files.path}/downloads/'));
      expect(temp.listSync(), isEmpty);
      final Map<String, dynamic> sent =
          server.seenHeaders['https://cdn.example.com/a.mp4']!;
      expect(sent['Referer'], 'https://site.example/');
      expect(sent['User-Agent'], contains('Chrome/'));
    });

    test('rejects a web page even when it is large', () async {
      final ({String? path, String? error}) result = await run(
        _FakeServer(<String, _Reply>{
          'https://cdn.example.com/a.mp4': _Reply(
            Uint8List(200 * 1024),
            'text/html; charset=utf-8',
          ),
        }),
        request(),
      );

      expect(result.path, isNull);
      expect(result.error, contains('web page'));
      expect(temp.listSync(), isEmpty);
      expect(Directory('${files.path}/downloads').listSync(), isEmpty);
    });
  });

  test('a server that goes silent does not block the queue forever', () async {
    // The test binding replaces the HTTP client with one that never connects.
    HttpOverrides.global = null;
    final HttpServer server =
        await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    server.listen((HttpRequest request) {
      request.response.contentLength = 1000000;
      request.response.add(Uint8List(1000));
      unawaited(request.response.flush());
    });
    String? error;
    await DioDownloadService(
      dio: createDownloadDio(silence: const Duration(milliseconds: 300)),
    ).download(
      DownloadRequest(
        url: 'http://127.0.0.1:${server.port}/a.mp4',
        suggestedFileName: 'a.mp4',
        detectedAt: DateTime(2026),
      ),
      onProgress: (_) {},
      onComplete: (_) {},
      onError: (String e) => error = e,
    ).timeout(const Duration(seconds: 5));
    expect(error, 'Download failed — the connection was lost');
    expect(temp.listSync(), isEmpty);
    expect(Directory('${files.path}/downloads').listSync(), isEmpty);
  });

  test('a lost connection is told apart from other failures', () async {
    final _OfflineServer offline = _OfflineServer();
    for (final DioExceptionType type in <DioExceptionType>[
      DioExceptionType.connectionError,
      DioExceptionType.connectionTimeout,
      DioExceptionType.receiveTimeout,
    ]) {
      offline.type = type;
      final List<String> errors = <String>[];
      await DioDownloadService(dio: Dio()..httpClientAdapter = offline)
          .download(
            DownloadRequest(
              url: 'https://cdn.example.com/a.mp4',
              suggestedFileName: 'a.mp4',
              detectedAt: DateTime(2026),
            ),
            onProgress: (_) {},
            onComplete: (_) {},
            onError: errors.add,
          );
      await HlsDownloadService(dio: Dio()..httpClientAdapter = offline)
          .download(
            playlistUrl: 'https://cdn.example.com/a.m3u8',
            headers: <String, String>{},
            onProgress: (_) {},
            onComplete: (_) {},
            onError: errors.add,
          );
      expect(errors, <String>[
        'Download failed — the connection was lost',
        'Download failed — the connection was lost',
      ], reason: type.name);
    }
  });

  group('HlsDownloadService', () {
    Future<({String? path, String? error, List<double> progress})> run(
      _FakeServer server,
    ) async {
      String? path;
      String? error;
      final List<double> progress = <double>[];
      await HlsDownloadService(dio: Dio()..httpClientAdapter = server).download(
        playlistUrl: 'https://cdn.example.com/p.m3u8',
        headers: <String, String>{},
        onProgress: progress.add,
        onComplete: (String p) => path = p,
        onError: (String e) => error = e,
      );
      return (path: path, error: error, progress: progress);
    }

    String media(String extra, List<String> segments) => <String>[
      '#EXTM3U',
      '#EXT-X-TARGETDURATION:6',
      if (extra.isNotEmpty) extra,
      for (final String s in segments) ...<String>['#EXTINF:6.0,', s],
      '#EXT-X-ENDLIST',
    ].join('\n');

    test('resolves segments against the redirected playlist URL', () async {
      final result = await run(
        _FakeServer(<String, _Reply>{
          'https://cdn.example.com/p.m3u8': _Reply.text(
            media('', <String>['0.ts', '1.ts']),
            _playlistType,
            redirectedTo: 'https://edge.example.com/x/p.m3u8',
          ),
          'https://edge.example.com/x/0.ts': _Reply(<int>[1, 2], 'video/mp2t'),
          'https://edge.example.com/x/1.ts': _Reply(<int>[3, 4], 'video/mp2t'),
        }),
      );

      expect(result.error, isNull);
      expect(result.path, startsWith('${files.path}/downloads/'));
      expect(temp.listSync(), isEmpty);
      expect(await File(result.path!).readAsBytes(), <int>[1, 2, 3, 4]);
    });

    test('accepts METHOD=NONE as unencrypted', () async {
      final result = await run(
        _FakeServer(<String, _Reply>{
          'https://cdn.example.com/p.m3u8': _Reply.text(
            media('#EXT-X-KEY:METHOD=NONE', <String>['0.ts']),
            _playlistType,
          ),
          'https://cdn.example.com/0.ts': _Reply(<int>[9], 'video/mp2t'),
        }),
      );

      expect(result.error, isNull);
      expect(await File(result.path!).readAsBytes(), <int>[9]);
    });

    test('rejects byte-range playlists instead of corrupting them', () async {
      final result = await run(
        _FakeServer(<String, _Reply>{
          'https://cdn.example.com/p.m3u8': _Reply.text(
            media('#EXT-X-BYTERANGE:100@0', <String>['all.ts', 'all.ts']),
            _playlistType,
          ),
          'https://cdn.example.com/all.ts': _Reply(<int>[9], 'video/mp2t'),
        }),
      );

      expect(result.path, isNull);
      expect(result.error, contains('byte-range'));
    });

    test('a cancel after the last segment discards the file', () async {
      final HlsDownloadService service = HlsDownloadService(
        dio: Dio()
          ..httpClientAdapter = _FakeServer(<String, _Reply>{
            'https://cdn.example.com/p.m3u8': _Reply.text(
              media('', <String>['0.ts']),
              _playlistType,
            ),
            'https://cdn.example.com/0.ts': _Reply(<int>[9], 'video/mp2t'),
          }),
      );
      int finished = 0;
      String? path;
      String? error;
      await service.download(
        playlistUrl: 'https://cdn.example.com/p.m3u8',
        headers: <String, String>{},
        onProgress: (double p) {
          // The second 100% report comes once the file is complete.
          if (p == 1.0 && ++finished == 2) service.cancel();
        },
        onComplete: (String p) => path = p,
        onError: (String e) => error = e,
      );

      expect(path, isNull);
      expect(error, 'Download cancelled');
      expect(temp.listSync(), isEmpty);
      expect(Directory('${files.path}/downloads').listSync(), isEmpty);
    });

    test('sends other hosts only the cookies they share with the site', () async {
      cookies['site.example.com'] = <String, String>{
        'login': 'secret',
        'shared': 'ok',
      };
      cookies['media.example.com'] = <String, String>{
        'shared': 'ok',
        'own': 'private',
      };
      final _FakeServer server = _FakeServer(<String, _Reply>{
        'https://site.example.com/p.m3u8': _Reply.text(
          media('', <String>[
            '0.ts',
            'https://media.example.com/1.ts',
            'https://cdn.example.net/2.ts',
          ]),
          _playlistType,
        ),
        'https://site.example.com/0.ts': _Reply(<int>[1], 'video/mp2t'),
        'https://media.example.com/1.ts': _Reply(<int>[2], 'video/mp2t'),
        'https://cdn.example.net/2.ts': _Reply(<int>[3], 'video/mp2t'),
      });
      String? error;
      await HlsDownloadService(dio: Dio()..httpClientAdapter = server).download(
        playlistUrl: 'https://site.example.com/p.m3u8',
        headers: <String, String>{
          'Cookie': 'login=secret; shared=ok',
          'Referer': 'https://site.example.com/',
        },
        onProgress: (_) {},
        onComplete: (_) {},
        onError: (String e) => error = e,
      );

      Object? cookieSentTo(String url) => server.seenHeaders[url]!['Cookie'];
      expect(error, isNull);
      expect(
        cookieSentTo('https://site.example.com/0.ts'),
        'login=secret; shared=ok',
      );
      expect(cookieSentTo('https://media.example.com/1.ts'), 'shared=ok');
      expect(cookieSentTo('https://cdn.example.net/2.ts'), isNull);
      expect(
        server.seenHeaders['https://cdn.example.net/2.ts']!['Referer'],
        'https://site.example.com/',
      );
    });

    test(
      'reports progress while segments download, not only at the end',
      () async {
        final _FakeServer server = _FakeServer(<String, _Reply>{
          'https://cdn.example.com/p.m3u8': _Reply.text(
            media('', <String>[for (int i = 0; i < 6; i++) '$i.ts']),
            _playlistType,
          ),
          for (int i = 0; i < 6; i++)
            'https://cdn.example.com/$i.ts': _Reply(<int>[i], 'video/mp2t'),
        });
        final List<int> requestsAtProgress = <int>[];
        await HlsDownloadService(dio: Dio()..httpClientAdapter = server)
            .download(
              playlistUrl: 'https://cdn.example.com/p.m3u8',
              headers: <String, String>{},
              onProgress: (double p) {
                if (p > 0) requestsAtProgress.add(server.seenHeaders.length);
              },
              onComplete: (_) {},
              onError: (String e) => fail(e),
            );

        // Playlist + 6 segments = 7 requests once everything has been fetched.
        expect(requestsAtProgress.first, lessThan(7));
      },
    );
  });

  group('WebViewVideoSniffer probe', () {
    test(
      'sends browser headers and classifies the official HLS type',
      () async {
        const String url = 'https://cdn.example.com/stream/42';
        final _FakeServer server = _FakeServer(<String, _Reply>{
          url: _Reply.text('', _playlistType),
        });
        final WebViewVideoSniffer sniffer = WebViewVideoSniffer(
          dio: Dio()..httpClientAdapter = server,
        );
        final Future<DownloadRequest> classified = sniffer.detectedVideos
            .firstWhere((DownloadRequest r) => r.kind == VideoKind.hls)
            .timeout(const Duration(seconds: 2));

        sniffer.handleUrl(
          url,
          headers: <String, String>{'referer': 'https://site.example/'},
        );
        await classified;

        expect(server.seenHeaders[url]!['Referer'], 'https://site.example/');
        expect(server.seenHeaders[url]!['User-Agent'], contains('Chrome/'));
        sniffer.dispose();
      },
    );

    /// Returns the headers of the background probe of [url].
    Future<Map<String, dynamic>> probe(
      String url, {
      String source = 'intercept',
      String? referer,
      bool shown = false,
    }) async {
      final _FakeServer server = _FakeServer(<String, _Reply>{});
      final WebViewVideoSniffer sniffer = WebViewVideoSniffer(
        dio: Dio()..httpClientAdapter = server,
      );
      sniffer.handleUrl(
        url,
        source: source,
        headers: referer == null ? null : <String, String>{'Referer': referer},
      );
      if (shown) {
        sniffer.handleUrl(url, source: 'shown');
      }
      await Future<void>.delayed(const Duration(milliseconds: 20));
      sniffer.dispose();
      return server.seenHeaders[url]!;
    }

    test('never sends cookies to an address that may be an action', () async {
      cookies['bank.example.com'] = <String, String>{'login': 'secret'};
      final Map<String, dynamic> sent = await probe(
        'https://bank.example.com/transfer',
        referer: 'https://bank.example.com/',
      );

      expect(sent['Cookie'], isNull);
      expect(sent['User-Agent'], contains('Chrome/'));
    });

    test('never sends cookies for a video embedded by another site', () async {
      cookies['cdn.example.com'] = <String, String>{'login': 'secret'};
      const String url = 'https://cdn.example.com/a.mp4';

      expect(
        (await probe(
          url,
          referer: 'https://evil.example.net/',
          shown: true,
        ))['Cookie'],
        isNull,
      );
      expect((await probe(url, shown: true))['Cookie'], isNull);
    });

    test("keeps cookies for the site's own and the user's own videos", () async {
      cookies['cdn.example.com'] = <String, String>{'login': 'secret'};
      const String url = 'https://cdn.example.com/a.mp4';

      expect(
        (await probe(
          url,
          referer: 'https://cdn.example.com/watch',
          shown: true,
        ))['Cookie'],
        'login=secret',
      );
      expect((await probe(url, source: 'manual'))['Cookie'], 'login=secret');
      expect(
        (await probe(url, source: 'main-frame'))['Cookie'],
        'login=secret',
      );
    });
  });
}
