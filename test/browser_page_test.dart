import 'dart:async';
import 'dart:convert';

import 'package:downloader/domain/detect_video_use_case.dart';
import 'package:downloader/domain/download_request.dart';
import 'package:downloader/domain/download_video_use_case.dart';
import 'package:downloader/domain/i_file_downloader.dart';
import 'package:downloader/domain/i_storage_gateway.dart';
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

/// Records the videos the app asked the details of because it shows them.
class _RecordingSniffer extends WebViewVideoSniffer {
  final List<String> shown = <String>[];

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
    if (source == 'shown') shown.add(url);
    return super.handleUrl(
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
    late _RecordingSniffer sniffer;

    Future<void> pumpPage(WidgetTester tester) async {
      platform = FakeWebViewPlatform();
      InAppWebViewPlatform.instance = platform;
      share = FakeShareGateway();
      downloader = _SlowDownloader();
      sniffer = _RecordingSniffer();
      final _FakeStorage storage = _FakeStorage();
      await tester.pumpWidget(
        MaterialApp(
          home: BrowserPage(
            detector: sniffer,
            detectUseCase: DetectVideoUseCase(sniffer),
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

    group('on a feed', () {
      const String one = 'https://cdn.example.com/one.mp4';
      const String two = 'https://cdn.example.com/two.mp4';
      const String three = 'https://cdn.example.com/three.mp4';
      const String allVideos = 'All videos on this page';

      /// Puts a player of [url] alone on screen.
      void showPlayer(String url) {
        platform.scriptAnswers[kPagePlayersJs] = jsonEncode(<Object>[
          <String, Object>{
            'urls': <String>[url],
            'playing': true,
            'area': 1000,
            'fraction': 1,
          },
        ]);
      }

      /// Opens a page that loads three videos at once.
      Future<void> openFeed(WidgetTester tester) async {
        await pumpPage(tester);
        await tester.tap(find.text('Browser'));
        await tester.pumpAndSettle();
        platform.completeCreation();
        platform.showPage('https://site.example.com/feed');
        for (final String url in <String>[one, two, three]) {
          await platform.request(url);
        }
        await tester.pumpAndSettle();
      }

      testWidgets('the button follows the video on screen within a second', (
        WidgetTester tester,
      ) async {
        await openFeed(tester);
        expect(find.text('3 videos'), findsOneWidget);
        expect(sniffer.shown, isEmpty);

        showPlayer(one);
        await tester.pump(const Duration(seconds: 1));
        await tester.pumpAndSettle();
        expect(find.text('1 video'), findsOneWidget);
        expect(sniffer.shown, <String>[one]);

        showPlayer(two);
        await tester.pump(const Duration(seconds: 1));
        await tester.pump(const Duration(seconds: 1));
        expect(sniffer.shown, <String>[one, two]);

        // The page between two videos.
        platform.scriptAnswers[kPagePlayersJs] = '[]';
        await tester.pump(const Duration(seconds: 1));
        await tester.pumpAndSettle();
        expect(find.text('1 video'), findsOneWidget);
        await tearDownPage(tester);
      });

      testWidgets('a tap looks at the screen again before the list opens', (
        WidgetTester tester,
      ) async {
        await openFeed(tester);
        showPlayer(one);
        await tester.pump(const Duration(seconds: 1));
        await tester.pumpAndSettle();

        showPlayer(two);
        await tester.tap(find.byIcon(Icons.download));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));
        expect(find.text('two.mp4'), findsOneWidget);
        expect(find.text('one.mp4'), findsNothing);
        await tearDownPage(tester);
      });

      testWidgets('a page that does not answer still opens the list', (
        WidgetTester tester,
      ) async {
        await openFeed(tester);
        platform.scriptGate = Completer<void>();
        await tester.tap(find.byIcon(Icons.download));
        await tester.pump(const Duration(seconds: 1));
        await tester.pumpAndSettle();
        expect(find.text('Videos found (3)'), findsOneWidget);
        platform.scriptGate!.complete();
        await tearDownPage(tester);
      });

      testWidgets('the list shows one video, and all on request', (
        WidgetTester tester,
      ) async {
        await openFeed(tester);
        showPlayer(two);
        await tester.tap(find.byIcon(Icons.download));
        await tester.pumpAndSettle();
        expect(find.text('Video on screen'), findsOneWidget);
        expect(find.text('two.mp4'), findsOneWidget);
        expect(find.text('one.mp4'), findsNothing);
        expect(sniffer.shown.toSet(), <String>{two});

        // Details that arrive later show without opening the list again.
        sniffer.handleUrl(two, contentLength: 5 * 1024 * 1024);
        await tester.pumpAndSettle();
        expect(find.textContaining('5.0 MB'), findsOneWidget);

        await tester.tap(find.text(allVideos));
        await tester.pumpAndSettle();
        expect(find.text('Videos found (3)'), findsOneWidget);
        expect(find.text('one.mp4'), findsOneWidget);
        expect(find.text('two.mp4'), findsOneWidget);
        expect(find.text(allVideos), findsNothing);
        expect(sniffer.shown.toSet(), <String>{one, two, three});
        await tearDownPage(tester);
      });

      testWidgets('a video of unknown address brings the full list', (
        WidgetTester tester,
      ) async {
        await openFeed(tester);
        showPlayer('blob:https://site.example.com/1');
        await tester.pump(const Duration(seconds: 1));
        await tester.pumpAndSettle();
        expect(find.text('3 videos'), findsOneWidget);
        expect(sniffer.shown, isEmpty);

        await tester.tap(find.byIcon(Icons.download));
        await tester.pumpAndSettle();
        expect(find.text('Videos found (3)'), findsOneWidget);
        expect(find.text(allVideos), findsNothing);
        await tearDownPage(tester);
      });

      testWidgets('an answer of the page before is not used', (
        WidgetTester tester,
      ) async {
        await openFeed(tester);
        showPlayer(one);
        platform.scriptGate = Completer<void>();
        await tester.pump(const Duration(seconds: 1));
        platform.showPage('https://site.example.com/next');
        platform.scriptAnswers.clear();
        await platform.request(one);
        await platform.request(two);
        platform.scriptGate!.complete();
        platform.scriptGate = null;
        await tester.pumpAndSettle();
        expect(find.text('2 videos'), findsOneWidget);
        await tearDownPage(tester);
      });

      testWidgets('the page is left alone while Videos is open', (
        WidgetTester tester,
      ) async {
        await openFeed(tester);
        await tester.tap(find.text('Videos'));
        await tester.pumpAndSettle();
        platform.evaluatedScripts.clear();
        await tester.pump(const Duration(seconds: 3));
        expect(platform.evaluatedScripts, isNot(contains(kPagePlayersJs)));
        await tearDownPage(tester);
      });
    });
  });
}
