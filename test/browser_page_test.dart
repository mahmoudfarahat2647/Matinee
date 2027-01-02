import 'dart:async';

import 'package:downloader/domain/detect_video_use_case.dart';
import 'package:downloader/domain/download_request.dart';
import 'package:downloader/domain/download_video_use_case.dart';
import 'package:downloader/domain/i_file_downloader.dart';
import 'package:downloader/domain/i_storage_gateway.dart';
import 'package:downloader/domain/i_video_detector.dart';
import 'package:downloader/infrastructure/webview_video_sniffer.dart';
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

    testWidgets('never shows the N videos button or its list on Browser', (
      WidgetTester tester,
    ) async {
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

      expect(find.text('3 videos'), findsNothing);
      expect(find.text('1 video'), findsNothing);
      expect(find.byIcon(Icons.download), findsNothing);
      expect(find.byType(FloatingActionButton), findsNothing);

      // Reporting an already-known video does not schedule a redraw.
      await platform.request(urls.first);
      expect(tester.binding.hasScheduledFrame, isFalse);
      await tearDownPage(tester);
    });

    testWidgets(
      'opening a direct video file link in Browser is handled like a pasted '
      'link',
      (WidgetTester tester) async {
        const String url = 'https://cdn.example.com/clip.mp4';
        await pumpPage(tester);
        await tester.tap(find.text('Browser'));
        await tester.pumpAndSettle();
        platform.completeCreation();
        platform.showPage('https://site.example.com/page');

        final NavigationActionPolicy? verdict = await platform.navigate(url);
        await tester.pumpAndSettle();

        expect(verdict, NavigationActionPolicy.CANCEL);
        expect(find.text('Original'), findsOneWidget);
        expect(platform.loadedUrls, isEmpty);
        await tearDownPage(tester);
      },
    );

    testWidgets(
      'a video-named link already known to be a web page is allowed to open '
      'in Browser',
      (WidgetTester tester) async {
        const String url = 'https://files.example.com/s/clip.mp4?dl=0';
        await pumpPage(tester);
        share.ctrl.add(url);
        await tester.pump();
        await tester.pump();
        sniffer.handleUrl(url, contentType: 'text/html; charset=utf-8');
        await tester.pump();
        expect(platform.created, isTrue);
        platform.completeCreation();
        await tester.pumpAndSettle();

        final NavigationActionPolicy? verdict = await platform.navigate(url);
        expect(verdict, NavigationActionPolicy.ALLOW);
        await tearDownPage(tester);
      },
    );
  });
}
