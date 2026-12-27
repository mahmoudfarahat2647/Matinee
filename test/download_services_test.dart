import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:downloader/domain/download_request.dart';
import 'package:downloader/infrastructure/dio_download_service.dart';
import 'package:downloader/infrastructure/hls_download_service.dart';
import 'package:downloader/infrastructure/webview_video_sniffer.dart';
import 'package:flutter/services.dart';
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

class _Reply {
  _Reply(this.body, this.type) : redirectedTo = null;
  _Reply.text(String text, this.type, {this.redirectedTo})
    : body = utf8.encode(text);

  final List<int> body;
  final String type;
  final String? redirectedTo;
}

const String _playlistType = 'application/vnd.apple.mpegurl';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory temp;

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('downloader_test');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          (MethodCall call) async => temp.path,
        );
  });

  tearDown(() => temp.delete(recursive: true));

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
    });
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
  });
}
