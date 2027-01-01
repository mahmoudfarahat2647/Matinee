import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:downloader/infrastructure/webview_video_sniffer.dart';
import 'package:flutter_test/flutter_test.dart';

/// Dio adapter that records every request and answers with a tiny success,
/// so tests can observe exactly which URLs trigger a background HEAD probe.
class _RecordingAdapter implements HttpClientAdapter {
  final List<String> requests = <String>[];

  @override
  void close({bool force = false}) {}

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requests.add(options.uri.toString());
    return ResponseBody.fromString(
      '',
      200,
      headers: <String, List<String>>{
        Headers.contentTypeHeader: <String>['video/mp4'],
      },
    );
  }
}

void main() {
  group('WebViewVideoSniffer metadata probe gating', () {
    test('does not probe ordinary page assets', () async {
      final _RecordingAdapter adapter = _RecordingAdapter();
      final Dio dio = Dio()..httpClientAdapter = adapter;
      final WebViewVideoSniffer sniffer = WebViewVideoSniffer(dio: dio);

      sniffer.handleUrl('https://site.example.com/app.css');
      sniffer.handleUrl('https://site.example.com/bundle.js');
      sniffer.handleUrl('https://site.example.com/thumb.jpg');
      await Future<void>.delayed(const Duration(milliseconds: 30));

      expect(adapter.requests, isEmpty);
      sniffer.dispose();
    });

    test('probes extensionless delivery URLs at once', () async {
      final _RecordingAdapter adapter = _RecordingAdapter();
      final Dio dio = Dio()..httpClientAdapter = adapter;
      final WebViewVideoSniffer sniffer = WebViewVideoSniffer(dio: dio);

      sniffer.handleUrl('https://video.fbcn1.fbcdn.net/v/12345?token=abc');
      await Future<void>.delayed(const Duration(milliseconds: 30));

      expect(adapter.requests, <String>[
        'https://video.fbcn1.fbcdn.net/v/12345?token=abc',
      ]);
      sniffer.dispose();
    });

    test('does not probe media URLs reported by page discovery', () async {
      final _RecordingAdapter adapter = _RecordingAdapter();
      final Dio dio = Dio()..httpClientAdapter = adapter;
      final WebViewVideoSniffer sniffer = WebViewVideoSniffer(dio: dio);

      sniffer.handleUrl('https://cdn.example.com/movie.mp4', source: 'intercept');
      sniffer.handleUrl('https://cdn.example.com/movie.mp4', source: 'dom-scan');
      sniffer.handleUrl('https://cdn.example.com/live.m3u8', source: 'js');
      await Future<void>.delayed(const Duration(milliseconds: 30));

      expect(adapter.requests, isEmpty);
      sniffer.dispose();
    });

    test('probes a media URL once when shown', () async {
      final _RecordingAdapter adapter = _RecordingAdapter();
      final Dio dio = Dio()..httpClientAdapter = adapter;
      final WebViewVideoSniffer sniffer = WebViewVideoSniffer(dio: dio);

      sniffer.handleUrl('https://cdn.example.com/movie.mp4');
      sniffer.handleUrl('https://cdn.example.com/other.mp4');
      sniffer.handleUrl('https://cdn.example.com/movie.mp4', source: 'shown');
      sniffer.handleUrl('https://cdn.example.com/movie.mp4', source: 'shown');
      await Future<void>.delayed(const Duration(milliseconds: 30));

      expect(adapter.requests, <String>['https://cdn.example.com/movie.mp4']);
      sniffer.dispose();
    });

    test('probes manual and main-frame media URLs at once', () async {
      final _RecordingAdapter adapter = _RecordingAdapter();
      final Dio dio = Dio()..httpClientAdapter = adapter;
      final WebViewVideoSniffer sniffer = WebViewVideoSniffer(dio: dio);

      sniffer.handleUrl('https://cdn.example.com/a.mp4', source: 'manual');
      sniffer.handleUrl('https://cdn.example.com/b.mp4', source: 'main-frame');
      await Future<void>.delayed(const Duration(milliseconds: 30));

      expect(adapter.requests, <String>[
        'https://cdn.example.com/a.mp4',
        'https://cdn.example.com/b.mp4',
      ]);
      sniffer.dispose();
    });

    test('probes an intercepted media URL once when opened later', () async {
      final _RecordingAdapter adapter = _RecordingAdapter();
      final Dio dio = Dio()..httpClientAdapter = adapter;
      final WebViewVideoSniffer sniffer = WebViewVideoSniffer(dio: dio);

      sniffer.handleUrl('https://cdn.example.com/a.mp4', source: 'intercept');
      sniffer.handleUrl('https://cdn.example.com/a.mp4', source: 'manual');
      sniffer.handleUrl('https://cdn.example.com/b.mp4', source: 'intercept');
      sniffer.handleUrl('https://cdn.example.com/b.mp4', source: 'main-frame');
      await Future<void>.delayed(const Duration(milliseconds: 30));

      expect(adapter.requests, <String>[
        'https://cdn.example.com/a.mp4',
        'https://cdn.example.com/b.mp4',
      ]);
      sniffer.dispose();
    });

    test('blob: placeholders are never probed over HTTP', () async {
      final _RecordingAdapter adapter = _RecordingAdapter();
      final Dio dio = Dio()..httpClientAdapter = adapter;
      final WebViewVideoSniffer sniffer = WebViewVideoSniffer(dio: dio);

      sniffer.handleUrl('blob:https://example.com/uuid');
      await Future<void>.delayed(const Duration(milliseconds: 30));

      expect(adapter.requests, isEmpty);
      sniffer.dispose();
    });
  });

  group('quality label from a link', () {
    const Map<String, String?> links = <String, String?>{
      'https://a.example/clip_720.mp4': '720p',
      'https://a.example/clip-1080p.mp4': '1080p',
      'https://a.example/720p60/clip.mp4': '720p',
      'https://a.example/1280x720/clip.mp4': '720p',
      'https://a.example/480/clip.mp4': '480p',
      'https://a.example/clip.mp4?q=360P': '360p',
      '/media/clip_240.mp4': '240p',
      // Digits inside a longer number are not a quality.
      'https://a.example/v/1748012.mp4': null,
      'https://a.example/clip.mp4?t=1720360001': null,
      // Neither are the site's name and port.
      'http://10.0.2.2:34801/clip.mp4': null,
      'http://10.0.2.2:1080/clip.mp4': null,
      'https://cdn720.example/clip.mp4': null,
      'https://a.example/clip.mp4': null,
    };

    links.forEach((String url, String? quality) {
      test('$url is ${quality ?? 'unknown'}', () {
        expect(WebViewVideoSniffer.qualityLabelFromUrl(url), quality);
      });
    });

    test('the page script reads links the same way', () {
      final RegExpMatch? script = RegExp(
        r"function qlFromUrl\(u\)\{\s*"
        r"var m=u\.replace\(/(.+)/i,''\)\.match\(/(.+)/i\);\s*"
        r"return m\?m\[(\d)\]\+'p':'';",
      ).firstMatch(WebViewVideoSniffer.videoScanJs);
      expect(script, isNotNull);
      final RegExp site = RegExp(script!.group(1)!, caseSensitive: false);
      final RegExp quality = RegExp(script.group(2)!, caseSensitive: false);
      final int group = int.parse(script.group(3)!);
      links.forEach((String url, String? expected) {
        final RegExpMatch? m = quality.firstMatch(url.replaceFirst(site, ''));
        expect(m == null ? null : '${m.group(group)}p', expected, reason: url);
      });
    });
  });
}
