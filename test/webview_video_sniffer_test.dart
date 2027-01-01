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

    /// Reports to a new sniffer, and returns the addresses it probed.
    Future<List<String>> probesOf(
      void Function(WebViewVideoSniffer sniffer) report,
    ) async {
      final _RecordingAdapter adapter = _RecordingAdapter();
      final WebViewVideoSniffer sniffer = WebViewVideoSniffer(
        dio: Dio()..httpClientAdapter = adapter,
      );
      report(sniffer);
      await Future<void>.delayed(const Duration(milliseconds: 30));
      sniffer.dispose();
      return adapter.requests;
    }

    const String movie = 'https://cdn.example.com/movie.mp4';

    test('probes extensionless delivery URLs at once', () async {
      const String url = 'https://video.fbcn1.fbcdn.net/v/12345?token=abc';
      expect(
        await probesOf((WebViewVideoSniffer s) => s.handleUrl(url)),
        <String>[url],
      );
    });

    test('does not probe a URL named like a video until it is shown', () async {
      expect(
        await probesOf((WebViewVideoSniffer s) {
          s.handleUrl(movie);
          s.handleUrl(movie, source: 'dom-scan', title: 'Movie');
          s.handleUrl('https://cdn.example.com/live.m3u8', source: 'js');
        }),
        isEmpty,
      );
    });

    test('probes a URL named like a video once when it is shown', () async {
      expect(
        await probesOf((WebViewVideoSniffer s) {
          s.handleUrl(movie);
          s.handleUrl('https://cdn.example.com/other.mp4');
          s.handleUrl(movie, source: 'shown');
          s.handleUrl(movie, source: 'shown');
        }),
        <String>[movie],
      );
    });

    test('probes an opened link named like a video at once', () async {
      for (final String source in <String>['manual', 'main-frame']) {
        expect(
          await probesOf(
            (WebViewVideoSniffer s) => s.handleUrl(movie, source: source),
          ),
          <String>[movie],
          reason: source,
        );
      }
    });

    test('probes a video of the page when it is opened itself', () async {
      for (final String source in <String>['manual', 'main-frame']) {
        expect(
          await probesOf((WebViewVideoSniffer s) {
            s.handleUrl(movie);
            s.handleUrl(movie, source: source);
          }),
          <String>[movie],
          reason: source,
        );
      }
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
