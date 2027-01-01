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

void main() {
  group('BrowserPage', () {
    late FakeWebViewPlatform platform;
    late FakeShareGateway share;
    late _SlowDownloader downloader;
    late WebViewVideoSniffer sniffer;

    Future<void> pumpPage(WidgetTester tester) async {
      platform = FakeWebViewPlatform();
      InAppWebViewPlatform.instance = platform;
      share = FakeShareGateway();
      downloader = _SlowDownloader();
      sniffer = WebViewVideoSniffer();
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
  });
}
