import 'dart:async';
import 'dart:convert';

import 'package:downloader/domain/app_update.dart';
import 'package:downloader/domain/detect_video_use_case.dart';
import 'package:downloader/domain/download_request.dart';
import 'package:downloader/domain/download_video_use_case.dart';
import 'package:downloader/domain/i_file_downloader.dart';
import 'package:downloader/domain/i_settings_store.dart';
import 'package:downloader/domain/i_storage_gateway.dart';
import 'package:downloader/domain/i_video_detector.dart';
import 'package:downloader/domain/preferred_quality.dart';
import 'package:downloader/infrastructure/webview_video_sniffer.dart';
import 'package:downloader/presentation/browser_page.dart';
import 'package:downloader/presentation/widgets/video_picker_sheet.dart';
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

class _MemorySettingsStore implements ISettingsStore {
  PreferredQuality preferred = PreferredQuality.ask;
  AppTheme theme = AppTheme.dark;
  int? lastAppUpdateCheckMs;
  AppUpdateInfo? foundAppUpdate;
  String? hiddenAppVersion;

  @override
  Future<PreferredQuality> getPreferredQuality() async => preferred;

  @override
  Future<void> setPreferredQuality(PreferredQuality quality) async =>
      preferred = quality;

  @override
  Future<AppTheme> getTheme() async => theme;

  @override
  Future<void> setTheme(AppTheme value) async => theme = value;

  @override
  Future<int?> getLastAppUpdateCheckMs() async => lastAppUpdateCheckMs;

  @override
  Future<void> setLastAppUpdateCheckMs(int timestampMs) async =>
      lastAppUpdateCheckMs = timestampMs;

  @override
  Future<AppUpdateInfo?> getFoundAppUpdate() async => foundAppUpdate;

  @override
  Future<void> setFoundAppUpdate(AppUpdateInfo? release) async =>
      foundAppUpdate = release;

  @override
  Future<String?> getHiddenAppVersion() async => hiddenAppVersion;

  @override
  Future<void> setHiddenAppVersion(String version) async =>
      hiddenAppVersion = version;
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
    late InProcessDownloadQueue queue;

    Future<void> pumpPage(
      WidgetTester tester, {
      ISettingsStore? settingsStore,
    }) async {
      platform = FakeWebViewPlatform();
      InAppWebViewPlatform.instance = platform;
      share = FakeShareGateway();
      downloader = _SlowDownloader();
      sniffer = WebViewVideoSniffer();
      detector = _RecordingDetector(sniffer);
      final _FakeStorage storage = _FakeStorage();
      queue = InProcessDownloadQueue(
        direct: DownloadVideoUseCase(downloader, storage),
        storage: storage,
      );
      await tester.pumpWidget(
        MaterialApp(
          home: BrowserPage(
            detector: detector,
            detectUseCase: DetectVideoUseCase(detector),
            downloadQueue: queue,
            receiveShareGateway: share,
            settingsStore: settingsStore,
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

    testWidgets(
      'with preferred quality Good, a navigation without a user gesture '
      'enqueues nothing',
      (WidgetTester tester) async {
        const String adUrl = 'https://x.example/ad.mp4';
        await pumpPage(
          tester,
          settingsStore: _MemorySettingsStore()
            ..preferred = PreferredQuality.good,
        );
        await tester.tap(find.text('Browser'));
        await tester.pumpAndSettle();
        platform.completeCreation();
        platform.showPage('https://site.example.com/page');

        final NavigationActionPolicy? verdict = await platform.navigate(
          adUrl,
          hasGesture: false,
        );
        await tester.pumpAndSettle();

        expect(verdict, NavigationActionPolicy.ALLOW);
        expect(queue.enqueued, isEmpty);
        expect(find.text('Original'), findsNothing);
        await tearDownPage(tester);
      },
    );

    testWidgets(
      'a direct link tapped in Browser does not become the page single player '
      'video',
      (WidgetTester tester) async {
        const String pageUrl = 'https://site.example.com/feed';
        const String trailerUrl = 'https://cdn.example.com/trailer.mp4';
        await pumpPage(tester);
        await tester.tap(find.text('Browser'));
        await tester.pumpAndSettle();
        platform.completeCreation();
        platform.showPage(pageUrl);
        platform.finishPage(pageUrl);
        await tester.pumpAndSettle();

        final NavigationActionPolicy? verdict = await platform.navigate(
          trailerUrl,
          hasGesture: true,
        );
        await tester.pumpAndSettle();
        expect(verdict, NavigationActionPolicy.CANCEL);
        expect(find.text('Original'), findsOneWidget);

        await tester.tap(find.byTooltip('Back'));
        await tester.pumpAndSettle();

        final RegExp wrapper = RegExp(
          r'^\(function\(__mvbToken\)\{.*\}\)\(("[^"]*")\);$',
          dotAll: true,
        );
        final RegExp updateCall = RegExp(
          r'window\.__matineeVideoButtons\.update\((.*)\);\s*$',
          dotAll: true,
        );
        String? token;
        for (int i = platform.evaluatedScripts.length - 1; i >= 0; i--) {
          final RegExpMatch? match = wrapper.firstMatch(
            platform.evaluatedScripts[i],
          );
          if (match != null) {
            token = jsonDecode(match.group(1)!) as String;
            break;
          }
        }
        expect(token, isNotNull);

        await platform.callJsHandler('videoButton', <Object?>[
          <String, Object?>{
            'token': token,
            'action': 'tap',
            'videoId': 'mvb_blob',
            'singlePlayer': true,
          },
        ]);
        await tester.pumpAndSettle();

        Map<String, dynamic>? lastUpdate;
        for (int i = platform.evaluatedScripts.length - 1; i >= 0; i--) {
          final RegExpMatch? match = updateCall.firstMatch(
            platform.evaluatedScripts[i],
          );
          if (match != null) {
            lastUpdate = jsonDecode(match.group(1)!) as Map<String, dynamic>;
            break;
          }
        }
        expect(lastUpdate, isNotNull);
        expect(lastUpdate!['state'], 'failed');
        expect(queue.enqueued, isEmpty);
        await tearDownPage(tester);
      },
    );

    testWidgets(
      'submitting an .m3u8 or .mp4 address in Browser offers the download',
      (WidgetTester tester) async {
        for (final String url in <String>[
          'https://cdn.example.com/master.m3u8',
          'https://cdn.example.com/clip.mp4',
        ]) {
          await pumpPage(tester);
          await tester.tap(find.text('Browser'));
          await tester.pumpAndSettle();
          platform.completeCreation();

          await tester.enterText(
            find.byWidgetPredicate(
              (Widget w) =>
                  w is TextField &&
                  w.decoration?.hintText == 'Search or type an address',
            ),
            url,
          );
          await tester.tap(find.text('Go'));
          await tester.pumpAndSettle();

          expect(find.text('Original'), findsOneWidget);
          expect(platform.loadedUrls, isEmpty);
          await tearDownPage(tester);
        }
      },
    );

    testWidgets('a video reported again does not redraw the page', (
      WidgetTester tester,
    ) async {
      const String url = 'https://cdn.example.com/repeat.mp4';
      await pumpPage(tester);
      await tester.tap(find.text('Browser'));
      await tester.pumpAndSettle();
      platform.completeCreation();
      platform.showPage('https://site.example.com/watch/1');
      await platform.request(url);
      await tester.pumpAndSettle();

      await platform.request(url);
      expect(tester.binding.hasScheduledFrame, isFalse);
      await tearDownPage(tester);
    });

    testWidgets('the open sheet updates a video size without reordering', (
      WidgetTester tester,
    ) async {
      final ValueNotifier<int> changes = ValueNotifier<int>(0);
      addTearDown(changes.dispose);
      final DownloadRequest one = DownloadRequest(
        url: 'https://cdn.example.com/one.mp4',
        suggestedFileName: 'one.mp4',
        detectedAt: DateTime(2026),
      );
      DownloadRequest two = DownloadRequest(
        url: 'https://cdn.example.com/two.mp4',
        suggestedFileName: 'two.mp4',
        detectedAt: DateTime(2026),
      );
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: VideoPickerSheet(
              allVideos: () => <DownloadRequest>[one, two],
              latest: (DownloadRequest r) => r.url == two.url ? two : one,
              changes: changes,
              onShown: (_) {},
              onDownload: (_) {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final double firstTopBefore = tester.getTopLeft(find.text('one.mp4')).dy;
      final double secondTopBefore = tester.getTopLeft(find.text('two.mp4')).dy;
      expect(firstTopBefore, lessThan(secondTopBefore));

      two = two.copyWith(contentLength: 2 * 1024 * 1024);
      changes.value++;
      await tester.pumpAndSettle();

      expect(find.textContaining('2.0 MB'), findsOneWidget);
      expect(tester.getTopLeft(find.text('one.mp4')).dy, firstTopBefore);
      expect(tester.getTopLeft(find.text('two.mp4')).dy, secondTopBefore);
    });

    testWidgets('the sheet on Videos hides unknown quality and shows known one', (
      WidgetTester tester,
    ) async {
      await pumpPage(tester);
      share.ctrl.add('https://cdn.example.com/one.mp4');
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Back'));
      await tester.pumpAndSettle();
      await tester.tap(find.byIcon(Icons.download));
      await tester.pumpAndSettle();

      expect(find.text('Videos found (1)'), findsOneWidget);
      expect(find.byIcon(Icons.hd_rounded), findsNothing);
      await tearDownPage(tester);

      await pumpPage(tester);
      share.ctrl.add('https://cdn.example.com/two_720p.mp4');
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Back'));
      await tester.pumpAndSettle();
      await tester.tap(find.byIcon(Icons.download));
      await tester.pumpAndSettle();

      expect(find.text('Videos found (1)'), findsOneWidget);
      expect(find.text('720p'), findsOneWidget);
      expect(find.byIcon(Icons.hd_rounded), findsOneWidget);
      await tearDownPage(tester);
    });
  });
}
