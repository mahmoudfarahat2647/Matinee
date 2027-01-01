import 'dart:async';
import 'dart:convert';

import 'package:downloader/domain/detect_video_use_case.dart';
import 'package:downloader/domain/download_request.dart';
import 'package:downloader/domain/download_video_use_case.dart';
import 'package:downloader/domain/i_file_downloader.dart';
import 'package:downloader/domain/i_storage_gateway.dart';
import 'package:downloader/domain/i_video_detector.dart';
import 'package:downloader/infrastructure/webview_video_sniffer.dart';
import 'package:downloader/presentation/browser/browser_tab.dart';
import 'package:downloader/presentation/browser_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fake_browser.dart';
import 'support/in_process_download_queue.dart';

/// Keeps a download running until [failure] is completed.
class _SlowDownloader implements IFileDownloader {
  final Completer<String> failure = Completer<String>();

  @override
  Future<void> download(
    DownloadRequest request, {
    required void Function(double progress) onProgress,
    required void Function(String tempPath) onComplete,
    required void Function(String error) onError,
  }) async => onError(await failure.future);

  @override
  void cancel() {}
}

class _FakeStorage implements IStorageGateway {
  @override
  Future<SavedFile> saveToDownloads(
    String tempFilePath,
    String fileName,
  ) async => SavedFile(uri: '/Download/$fileName', fileName: fileName);
}

class _RecordingDetector implements IVideoDetector {
  _RecordingDetector(this._inner);

  final WebViewVideoSniffer _inner;
  final List<String> shownUrls = <String>[];

  @override
  Stream<DownloadRequest> get detectedVideos => _inner.detectedVideos;

  @override
  String? get networkHookScript => _inner.networkHookScript;

  @override
  String? get pageScanScript => _inner.pageScanScript;

  @override
  void addManualUrl(String url) => _inner.addManualUrl(url);

  @override
  void dispose() => _inner.dispose();

  @override
  bool handleUrl(
    String url, {
    Map<String, String>? headers,
    String? contentType,
    String source = 'intercept',
    String? title,
    int? contentLength,
    String? qualityLabel,
    bool isGenericTitle = false,
  }) {
    if (source == 'shown') shownUrls.add(url);
    return _inner.handleUrl(
      url,
      headers: headers,
      contentType: contentType,
      source: source,
      title: title,
      contentLength: contentLength,
      qualityLabel: qualityLabel,
      isGenericTitle: isGenericTitle,
    );
  }
}

void main() {
  group('BrowserPage', () {
    late FakeWebViewPlatform platform;
    late FakeShareGateway share;
    late _SlowDownloader downloader;
    late WebViewVideoSniffer sniffer;
    late _RecordingDetector detector;

    Future<void> pumpPage(WidgetTester tester) async {
      platform = FakeWebViewPlatform();
      InAppWebViewPlatform.instance = platform;
      share = FakeShareGateway();
      downloader = _SlowDownloader();
      sniffer = WebViewVideoSniffer();
      detector = _RecordingDetector(sniffer);
      final _FakeStorage storage = _FakeStorage();
      await tester.pumpWidget(
        MaterialApp(
          home: BrowserPage(
            detector: detector,
            detectUseCase: DetectVideoUseCase(detector),
            downloadQueue: InProcessDownloadQueue(
              direct: DownloadVideoUseCase(downloader, storage),
              storage: storage,
            ),
            receiveShareGateway: share,
          ),
        ),
      );
    }

    /// Unmounts the page (cancelling its timers) and drains pending probes.
    Future<void> tearDownPage(WidgetTester tester) async {
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 30));
    }

    testWidgets('a download that fails after the probe opened its page is not '
        'reported', (WidgetTester tester) async {
      const String url = 'https://files.example.com/s/clip.mp4?dl=0';
      await pumpPage(tester);
      share.ctrl.add(url);
      await tester.pumpAndSettle();
      expect(platform.created, isFalse);
      await tester.tap(find.text('Original'));
      await tester.pump(const Duration(seconds: 1));

      // The background probe answers while the download is still running.
      sniffer.handleUrl(url, contentType: 'text/html');
      await tester.pump();
      expect(platform.created, isTrue);
      platform.completeCreation();
      await tester.pump(const Duration(seconds: 1));
      expect(platform.loadedUrls, <String>[url]);
      downloader.failure.complete(kWebPageInsteadOfVideo);

      // Earlier messages leave one by one before a failure could show.
      bool failureShown = false;
      for (int i = 0; i < 40; i++) {
        await tester.pump(const Duration(milliseconds: 500));
        failureShown |= find
            .textContaining('Download failed')
            .evaluate()
            .isNotEmpty;
      }
      expect(failureShown, isFalse);
      expect(platform.loadedUrls, <String>[url]);
      await tearDownPage(tester);
    });

    testWidgets('a video already offered does not redraw the page when it is '
        'reported again', (WidgetTester tester) async {
      const String url = 'https://cdn.example.com/clip.mp4';
      await pumpPage(tester);
      await tester.tap(find.text('Browser'));
      await tester.pumpAndSettle();
      platform.completeCreation();
      platform.showPage('https://site.example.com/watch/1');
      await platform.request(url);
      await tester.pumpAndSettle();
      expect(find.byIcon(Icons.download), findsOneWidget);

      await platform.request(url);
      expect(tester.binding.hasScheduledFrame, isFalse);
      await tearDownPage(tester);
    });

    testWidgets('updates the button from 3 videos to 1 video within a second',
        (WidgetTester tester) async {
      const List<String> urls = <String>[
        'https://cdn.example.com/1.mp4',
        'https://cdn.example.com/2.mp4',
        'https://cdn.example.com/3.mp4',
      ];
      await pumpPage(tester);
      await tester.tap(find.text('Browser'));
      await tester.pumpAndSettle();
      platform.completeCreation();
      platform.showPage('https://site.example.com/feed');
      for (final String url in urls) {
        await platform.request(url);
      }
      await tester.pumpAndSettle();
      expect(find.text('3 videos'), findsOneWidget);

      platform.scriptResults[kPagePlayersJs] = jsonEncode(<Map<String, Object>>[
        <String, Object>{
          'urls': <String>[urls[1]],
          'playing': true,
          'area': 50000,
          'fraction': 1.0,
        },
      ]);
      await tester.pump(const Duration(seconds: 1));
      expect(find.text('1 video'), findsOneWidget);
      await tearDownPage(tester);
    });

    testWidgets('keeps 3 videos when the player on screen uses a blob URL',
        (WidgetTester tester) async {
      const List<String> urls = <String>[
        'https://cdn.example.com/1.mp4',
        'https://cdn.example.com/2.mp4',
        'https://cdn.example.com/3.mp4',
      ];
      await pumpPage(tester);
      await tester.tap(find.text('Browser'));
      await tester.pumpAndSettle();
      platform.completeCreation();
      platform.showPage('https://site.example.com/feed');
      for (final String url in urls) {
        await platform.request(url);
      }
      platform.scriptResults[kPagePlayersJs] = jsonEncode(<Map<String, Object>>[
        <String, Object>{
          'urls': <String>['blob:https://site.example.com/uuid'],
          'playing': true,
          'area': 50000,
          'fraction': 1.0,
        },
      ]);
      await tester.pump(const Duration(seconds: 1));
      expect(find.text('3 videos'), findsOneWidget);
      await tearDownPage(tester);
    });

    testWidgets('ignores player answers from a previous page',
        (WidgetTester tester) async {
      const String oldVideo = 'https://cdn.example.com/old.mp4';
      const String otherOld = 'https://cdn.example.com/other.mp4';
      await pumpPage(tester);
      await tester.tap(find.text('Browser'));
      await tester.pumpAndSettle();
      platform.completeCreation();
      platform.showPage('https://site.example.com/page1');

      final Completer<void> gate = Completer<void>();
      platform.scriptGate = gate;
      platform.scriptResults[kPagePlayersJs] = jsonEncode(<Map<String, Object>>[
        <String, Object>{
          'urls': <String>[oldVideo],
          'playing': true,
          'area': 50000,
          'fraction': 1.0,
        },
      ]);
      await tester.pump(const Duration(seconds: 1));

      platform.showPage('https://site.example.com/page2');
      await platform.request(oldVideo);
      await platform.request(otherOld);
      await tester.pump();
      expect(find.text('2 videos'), findsOneWidget);

      gate.complete();
      await tester.pump();
      expect(find.text('2 videos'), findsOneWidget);
      await tearDownPage(tester);
    });

    testWidgets('does not check players while on Videos',
        (WidgetTester tester) async {
      await pumpPage(tester);
      await tester.tap(find.text('Browser'));
      await tester.pumpAndSettle();
      platform.completeCreation();
      platform.showPage('https://site.example.com/feed');
      await tester.tap(find.text('Videos'));
      await tester.pumpAndSettle();
      platform.evaluatedScripts.clear();

      await tester.pump(const Duration(seconds: 2));
      expect(platform.evaluatedScripts, isNot(contains(kPagePlayersJs)));
      await tearDownPage(tester);
    });

    testWidgets('sheet offers video on screen first, then all on request, '
        'reporting only shown videos', (WidgetTester tester) async {
      const List<String> urls = <String>[
        'https://cdn.example.com/one.mp4',
        'https://cdn.example.com/two.mp4',
        'https://cdn.example.com/three.mp4',
      ];
      await pumpPage(tester);
      await tester.tap(find.text('Browser'));
      await tester.pumpAndSettle();
      platform.completeCreation();
      platform.showPage('https://site.example.com/feed');
      for (final String url in urls) {
        await platform.request(url);
      }
      platform.scriptResults[kPagePlayersJs] = jsonEncode(<Map<String, Object>>[
        <String, Object>{
          'urls': <String>[urls[1]],
          'playing': true,
          'area': 50000,
          'fraction': 1.0,
        },
      ]);
      await tester.pump(const Duration(seconds: 1));
      await tester.pumpAndSettle();
      await tester.tap(find.text('1 video'));
      await tester.pumpAndSettle();

      expect(find.text('Video on screen'), findsOneWidget);
      expect(find.text('two.mp4'), findsOneWidget);
      expect(find.text('one.mp4'), findsNothing);
      expect(find.text('three.mp4'), findsNothing);
      expect(find.text('All videos on this page'), findsOneWidget);
      expect(detector.shownUrls.toSet(), <String>{urls[1]});

      await tester.tap(find.text('All videos on this page'));
      await tester.pumpAndSettle();
      expect(find.text('Videos found (3)'), findsOneWidget);
      expect(find.text('one.mp4'), findsOneWidget);
      expect(find.text('two.mp4'), findsOneWidget);
      expect(find.text('three.mp4'), findsOneWidget);
      expect(find.text('All videos on this page'), findsNothing);
      expect(detector.shownUrls.toSet(), urls.toSet());
      await tearDownPage(tester);
    });

    testWidgets('tapping the button re-checks players after scrolling',
        (WidgetTester tester) async {
      const List<String> urls = <String>[
        'https://cdn.example.com/one.mp4',
        'https://cdn.example.com/two.mp4',
      ];
      await pumpPage(tester);
      await tester.tap(find.text('Browser'));
      await tester.pumpAndSettle();
      platform.completeCreation();
      platform.showPage('https://site.example.com/feed');
      for (final String url in urls) {
        await platform.request(url);
      }
      platform.scriptResults[kPagePlayersJs] = jsonEncode(<Map<String, Object>>[
        <String, Object>{
          'urls': <String>[urls[0]],
          'playing': true,
          'area': 50000,
          'fraction': 1.0,
        },
      ]);
      await tester.pump(const Duration(seconds: 1));
      await tester.pumpAndSettle();
      platform.scriptResults[kPagePlayersJs] = jsonEncode(<Map<String, Object>>[
        <String, Object>{
          'urls': <String>[urls[1]],
          'playing': true,
          'area': 50000,
          'fraction': 1.0,
        },
      ]);
      await tester.tap(find.text('1 video'));
      await tester.pumpAndSettle();

      expect(find.text('Video on screen'), findsOneWidget);
      expect(find.text('two.mp4'), findsOneWidget);
      await tearDownPage(tester);
    });

    testWidgets('blob player opens all videos without the extra option',
        (WidgetTester tester) async {
      const List<String> urls = <String>[
        'https://cdn.example.com/one.mp4',
        'https://cdn.example.com/two.mp4',
        'https://cdn.example.com/three.mp4',
      ];
      await pumpPage(tester);
      await tester.tap(find.text('Browser'));
      await tester.pumpAndSettle();
      platform.completeCreation();
      platform.showPage('https://site.example.com/feed');
      for (final String url in urls) {
        await platform.request(url);
      }
      platform.scriptResults[kPagePlayersJs] = jsonEncode(<Map<String, Object>>[
        <String, Object>{
          'urls': <String>['blob:https://site.example.com/uuid'],
          'playing': true,
          'area': 50000,
          'fraction': 1.0,
        },
      ]);
      await tester.pump(const Duration(seconds: 1));
      await tester.pumpAndSettle();
      await tester.tap(find.text('3 videos'));
      await tester.pumpAndSettle();

      expect(find.text('Videos found (3)'), findsOneWidget);
      expect(find.text('All videos on this page'), findsNothing);
      await tearDownPage(tester);
    });

    testWidgets('opens the sheet after 400 ms if the page is busy',
        (WidgetTester tester) async {
      const String url = 'https://cdn.example.com/one.mp4';
      await pumpPage(tester);
      await tester.tap(find.text('Browser'));
      await tester.pumpAndSettle();
      platform.completeCreation();
      platform.showPage('https://site.example.com/feed');
      await platform.request(url);
      await tester.pumpAndSettle();

      final Completer<void> gate = Completer<void>();
      platform.scriptGate = gate;
      await tester.tap(find.text('1 video'));
      await tester.pump(const Duration(milliseconds: 450));
      await tester.pumpAndSettle();

      expect(find.text('Videos found (1)'), findsOneWidget);
      gate.complete();
      await tearDownPage(tester);
    });

    testWidgets('updates video size in the open sheet without reordering',
        (WidgetTester tester) async {
      const List<String> urls = <String>[
        'https://cdn.example.com/one.mp4',
        'https://cdn.example.com/two.mp4',
      ];
      await pumpPage(tester);
      await tester.tap(find.text('Browser'));
      await tester.pumpAndSettle();
      platform.completeCreation();
      platform.showPage('https://site.example.com/feed');
      for (final String url in urls) {
        await platform.request(url);
      }
      await tester.pumpAndSettle();
      await tester.tap(find.text('2 videos'));
      await tester.pumpAndSettle();

      final double firstTopBefore = tester.getTopLeft(find.text('one.mp4')).dy;
      final double secondTopBefore = tester.getTopLeft(find.text('two.mp4')).dy;
      expect(firstTopBefore, lessThan(secondTopBefore));

      sniffer.handleUrl(urls[1], contentLength: 2 * 1024 * 1024);
      await tester.pumpAndSettle();

      expect(find.textContaining('2.0 MB'), findsOneWidget);
      expect(tester.getTopLeft(find.text('one.mp4')).dy, firstTopBefore);
      expect(tester.getTopLeft(find.text('two.mp4')).dy, secondTopBefore);
      await tearDownPage(tester);
    });
  });
}
