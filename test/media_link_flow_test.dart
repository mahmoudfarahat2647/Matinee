import 'dart:async';
import 'dart:convert';

import 'package:downloader/domain/app_update.dart';
import 'package:downloader/domain/detect_video_use_case.dart';
import 'package:downloader/domain/download_job.dart';
import 'package:downloader/domain/download_record.dart';
import 'package:downloader/domain/download_request.dart';
import 'package:downloader/domain/download_snapshot.dart';
import 'package:downloader/domain/download_video_use_case.dart';
import 'package:downloader/domain/i_engine_updater.dart';
import 'package:downloader/domain/i_file_downloader.dart';
import 'package:downloader/domain/i_media_extractor.dart';
import 'package:downloader/domain/i_saved_files.dart';
import 'package:downloader/domain/i_settings_store.dart';
import 'package:downloader/domain/i_storage_gateway.dart';
import 'package:downloader/domain/media_info.dart';
import 'package:downloader/domain/preferred_quality.dart';
import 'package:downloader/infrastructure/webview_video_sniffer.dart';
import 'package:downloader/presentation/browser_page.dart';
import 'package:downloader/presentation/videos/videos_tab.dart';
import 'package:flutter/material.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fake_browser.dart';
import 'support/in_process_download_queue.dart';

const String _link = 'https://www.youtube.com/watch?v=abc';

MediaInfo _info(String title) => MediaInfo(
  title: title,
  pageUrl: '$_link&t=$title',
  infoFilePath: '/cache/$title.json',
  videoKey: 'youtube $title',
  duration: const Duration(minutes: 3, seconds: 32),
  thumbnailUrl: 'https://i.example.com/$title.jpg',
  options: const <MediaOption>[
    MediaOption(
      kind: MediaOptionKind.video,
      label: '1080p',
      container: 'MP4',
      formatSelector: '137+140/b',
      sizeBytes: 88290099,
    ),
    MediaOption(
      kind: MediaOptionKind.audio,
      label: 'Audio only',
      container: 'M4A',
      formatSelector: '140/ba',
    ),
  ],
);

/// Extractor whose answers the test completes, one per call.
class _FakeExtractor implements IMediaExtractor {
  final List<String> urls = <String>[];
  final List<Completer<List<MediaInfo>>> answers =
      <Completer<List<MediaInfo>>>[];
  int cancels = 0;

  @override
  Future<List<MediaInfo>> extract(String url) {
    urls.add(url);
    answers.add(Completer<List<MediaInfo>>());
    return answers.last.future;
  }

  @override
  void cancel() => cancels++;
}

class _FakeUpdater implements IEngineUpdater {
  Object? error;
  EngineUpdate result = EngineUpdate.updated;
  int updates = 0;

  @override
  Future<String> version() async => '2026.12.12';

  @override
  Future<EngineUpdate> update() async {
    updates++;
    final Object? failure = error;
    if (failure != null) throw failure;
    return result;
  }
}

class _UnusedDownloader implements IFileDownloader {
  @override
  Future<void> download(
    DownloadRequest request, {
    required void Function(double progress) onProgress,
    required void Function(String tempPath) onComplete,
    required void Function(String error) onError,
  }) async => onError('unused');

  @override
  void cancel() {}
}

class _MemorySettingsStore implements ISettingsStore {
  PreferredQuality preferred = PreferredQuality.ask;
  AppTheme theme = AppTheme.dark;
  int? lastAppUpdateCheckMs;
  AppUpdateInfo? foundAppUpdate;
  String? hiddenAppVersion;

  /// Holds [getPreferredQuality] open until completed, when set.
  Completer<void>? readGate;

  /// Thrown by [setPreferredQuality] when set.
  Object? saveError;

  @override
  Future<PreferredQuality> getPreferredQuality() async {
    await readGate?.future;
    return preferred;
  }

  @override
  Future<void> setPreferredQuality(PreferredQuality quality) async {
    final Object? error = saveError;
    if (error != null) throw error;
    preferred = quality;
  }

  @override
  Future<AppTheme> getTheme() async => theme;

  @override
  Future<void> setTheme(AppTheme value) async {
    theme = value;
  }

  @override
  Future<int?> getLastAppUpdateCheckMs() async => lastAppUpdateCheckMs;

  @override
  Future<void> setLastAppUpdateCheckMs(int timestampMs) async {
    lastAppUpdateCheckMs = timestampMs;
  }

  @override
  Future<AppUpdateInfo?> getFoundAppUpdate() async => foundAppUpdate;

  @override
  Future<void> setFoundAppUpdate(AppUpdateInfo? release) async =>
      foundAppUpdate = release;

  @override
  Future<String?> getHiddenAppVersion() async => hiddenAppVersion;

  @override
  Future<void> setHiddenAppVersion(String version) async {
    hiddenAppVersion = version;
  }
}

class _FakeSavedFiles implements ISavedFiles {
  Map<String, SavedFileCheck> checks = <String, SavedFileCheck>{};
  OpenFileResult openResult = OpenFileResult.opened;
  final List<String> opened = <String>[];

  /// Holds [checkAll] open until completed, when set.
  Completer<void>? checkGate;

  @override
  Future<OpenFileResult> open(
    String uri, {
    String? fileName,
    String? mimeType,
  }) async {
    opened.add(uri);
    return openResult;
  }

  @override
  Future<ShareFileResult> share(
    String uri, {
    String? fileName,
    String? mimeType,
  }) async => ShareFileResult.shared;

  @override
  Future<DeleteFileResult> delete(String uri) async =>
      DeleteFileResult.deleted;

  @override
  Future<Map<String, SavedFileCheck>> checkAll(List<String> uris) async {
    await checkGate?.future;
    return <String, SavedFileCheck>{
      for (final String uri in uris)
        uri: checks[uri] ??
            const SavedFileCheck(status: SavedFileStatus.exists),
    };
  }
}

/// Store that removes rows only once [gate] completes, when it is set.
class _SlowDeleteStore extends MemoryDownloadStore {
  Completer<void>? gate;

  @override
  Future<bool> deleteIfState({
    required String jobId,
    required DownloadState expectedState,
  }) async {
    await gate?.future;
    return super.deleteIfState(jobId: jobId, expectedState: expectedState);
  }
}

class _UnusedStorage implements IStorageGateway {
  @override
  Future<SavedFile> saveToDownloads(
    String tempFilePath,
    String fileName,
  ) async => SavedFile(uri: fileName, fileName: fileName);
}

void main() {
  late FakeWebViewPlatform platform;
  late FakeShareGateway share;
  late _FakeExtractor extractor;
  late _FakeUpdater updater;
  late InProcessDownloadQueue queue;
  late WebViewVideoSniffer sniffer;

  Future<void> pumpPage(
    WidgetTester tester, {
    MemoryDownloadStore? store,
    ISettingsStore? settingsStore,
    ISavedFiles? savedFiles,
  }) async {
    platform = FakeWebViewPlatform();
    InAppWebViewPlatform.instance = platform;
    share = FakeShareGateway();
    extractor = _FakeExtractor();
    updater = _FakeUpdater();
    sniffer = WebViewVideoSniffer();
    final _UnusedStorage storage = _UnusedStorage();
    queue = InProcessDownloadQueue(
      direct: DownloadVideoUseCase(_UnusedDownloader(), storage),
      storage: storage,
      store: store,
    );
    await tester.pumpWidget(
      MaterialApp(
        home: BrowserPage(
          detector: sniffer,
          detectUseCase: DetectVideoUseCase(sniffer),
          downloadQueue: queue,
          receiveShareGateway: share,
          downloadStore: store,
          savedFiles: savedFiles,
          settingsStore: settingsStore,
          engineUpdater: updater,
          mediaExtractor: extractor,
        ),
      ),
    );
  }

  Future<void> tearDownPage(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 30));
  }

  Future<void> settle(WidgetTester tester) async {
    // The waiting banner spins, so pumpAndSettle would never end.
    for (int i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  void ensureBrowserCreated() {
    if (platform.created) platform.completeCreation();
  }

  Future<void> shareLink(WidgetTester tester, String url) async {
    share.ctrl.add(url);
    await settle(tester);
  }

  Future<void> succeed(WidgetTester tester, String title) async {
    extractor.answers.last.complete(<MediaInfo>[_info(title)]);
    await settle(tester);
  }

  Future<void> fail(WidgetTester tester, MediaFailure failure) async {
    extractor.answers.last.completeError(MediaExtractionException(failure));
    await settle(tester);
    ensureBrowserCreated();
    await settle(tester);
  }

  testWidgets('a shared link shows title, length and qualities', (
    WidgetTester tester,
  ) async {
    await pumpPage(tester);
    await shareLink(tester, _link);
    expect(find.text('Reading the link…'), findsOneWidget);
    expect(find.text(_link), findsOneWidget);
    expect(platform.loadedUrls, isEmpty);

    await succeed(tester, 'My clip');
    expect(find.text('Reading the link…'), findsNothing);
    expect(find.text('My clip'), findsOneWidget);
    expect(find.text('3:32'), findsOneWidget);
    expect(find.text('Great'), findsOneWidget);
    expect(find.text('1080p. Looks sharp on a phone.'), findsOneWidget);
    expect(find.text('84.2 MB'), findsOneWidget);
    expect(find.text('Good'), findsNothing);
    expect(find.text('Small'), findsNothing);
    expect(find.text('Sound'), findsOneWidget);
    expect(find.text('M4A. No picture.'), findsOneWidget);
    await tester.scrollUntilVisible(
      find.text('All qualities'),
      100,
      scrollable: find.byType(Scrollable).last,
    );
    expect(find.text('Always use what I pick'), findsOneWidget);
    expect(find.text('Next time it saves without asking.'), findsOneWidget);
    expect(find.text('All qualities'), findsOneWidget);
    expect(platform.loadedUrls, isEmpty);
    await tearDownPage(tester);
  });

  testWidgets('choosing a quality queues exactly that one', (
    WidgetTester tester,
  ) async {
    await pumpPage(tester);
    await shareLink(tester, _link);
    await succeed(tester, 'clip');
    await tester.tap(find.text('Sound'));
    await settle(tester);

    final MediaDownloadJob job = queue.enqueued.single as MediaDownloadJob;
    expect(job.kind, MediaOptionKind.audio);
    expect(job.title, 'clip');
    expect(job.formatSelector, '140/ba');
    expect(job.infoFilePath, '/cache/clip.json');
    expect(job.pageUrl, '$_link&t=clip');
    expect(job.videoKey, 'youtube clip');
    expect(job.thumbnailUrl, 'https://i.example.com/clip.jpg');
    expect(job.durationMs, const Duration(minutes: 3, seconds: 32).inMilliseconds);
    expect(job.qualityLabel, isNull);
    expect(find.text('Sound'), findsNothing);
    await tearDownPage(tester);
  });

  testWidgets('reading a link can be cancelled from its card', (
    WidgetTester tester,
  ) async {
    await pumpPage(tester);
    await shareLink(tester, _link);
    await tester.tap(find.byTooltip('Cancel'));
    await settle(tester);
    expect(extractor.cancels, greaterThan(0));
    expect(find.text('Reading the link…'), findsNothing);
    expect(platform.loadedUrls, isEmpty);

    await succeed(tester, 'late');
    expect(find.text('late'), findsNothing);
    await tearDownPage(tester);
  });

  const Map<MediaFailure, (String, String?)> cards =
      <MediaFailure, (String, String?)>{
        MediaFailure.loginRequired: (
          'You need to sign in to see this video.',
          'Open',
        ),
        MediaFailure.privateVideo: ('This video is private.', 'Open'),
        MediaFailure.drmProtected: (
          'This video is protected and can’t be saved.',
          null,
        ),
        MediaFailure.engineOutdated: (
          'This site has changed. Update the video engine.',
          'Update',
        ),
        MediaFailure.liveStream: (
          'This is live. Share it again when it ends.',
          null,
        ),
        MediaFailure.noSpace: ('Your phone is out of space.', 'Retry'),
        MediaFailure.network: ('No connection. Check your internet.', 'Retry'),
        MediaFailure.unsupported: ('No video found in this link.', 'Open'),
        MediaFailure.rateLimited: (
          'This site is limiting downloads. Try again later.',
          'Retry',
        ),
        MediaFailure.linkExpired: (
          'This link has expired. Open the page again.',
          'Open page',
        ),
        MediaFailure.saveFailed: ('Couldn’t save the file. Try again.', 'Retry'),
        MediaFailure.unknown: ('Couldn’t read this link.', 'Open'),
      };
  cards.forEach((MediaFailure failure, (String, String?) expected) {
    final (String text, String? button) = expected;
    testWidgets('$failure shows its card and never auto-opens browser', (
      WidgetTester tester,
    ) async {
      await pumpPage(tester);
      await shareLink(tester, _link);
      await fail(tester, failure);

      expect(platform.loadedUrls, isEmpty);
      expect(find.text(text), findsOneWidget);
      if (button != null) {
        expect(find.text(button), findsOneWidget);
      }
      await tester.tap(find.byTooltip('Remove'));
      await settle(tester);
      expect(find.text(text), findsNothing);
      await tearDownPage(tester);
    });
  });

  testWidgets('Open and Open page open the Browser tab', (
    WidgetTester tester,
  ) async {
    await pumpPage(tester);
    await shareLink(tester, _link);
    await fail(tester, MediaFailure.unsupported);
    await tester.tap(find.text('Open'));
    await settle(tester);
    ensureBrowserCreated();
    await settle(tester);
    expect(platform.loadedUrls, <String>[_link]);
    await tearDownPage(tester);

    await pumpPage(tester);
    await shareLink(tester, _link);
    await fail(tester, MediaFailure.linkExpired);
    await tester.tap(find.text('Open page'));
    await settle(tester);
    ensureBrowserCreated();
    await settle(tester);
    expect(platform.loadedUrls, <String>[_link]);
    await tearDownPage(tester);
  });

  testWidgets('a failed card stays after restart until retried or removed', (
    WidgetTester tester,
  ) async {
    final MemoryDownloadStore store = MemoryDownloadStore();
    await pumpPage(tester, store: store);
    await shareLink(tester, _link);
    await fail(tester, MediaFailure.network);
    expect(find.text('No connection. Check your internet.'), findsOneWidget);
    await tearDownPage(tester);

    // Reopen with the same store.
    await pumpPage(tester, store: store);
    await settle(tester);
    expect(find.text('No connection. Check your internet.'), findsOneWidget);
    expect(find.text('Retry'), findsOneWidget);

    await tester.tap(find.byTooltip('Remove'));
    await settle(tester);
    expect(find.text('No connection. Check your internet.'), findsNothing);
    expect(store.rows, isEmpty);
    await tearDownPage(tester);
  });

  testWidgets('a lost connection can be retried', (WidgetTester tester) async {
    await pumpPage(tester);
    await shareLink(tester, _link);
    await fail(tester, MediaFailure.network);
    await tester.tap(find.text('Retry'));
    await settle(tester);
    expect(extractor.urls, <String>[_link, _link]);
    await succeed(tester, 'back');
    expect(find.text('back'), findsOneWidget);
    await tearDownPage(tester);
  });

  testWidgets('updating the engine tries the link again', (
    WidgetTester tester,
  ) async {
    await pumpPage(tester);
    await shareLink(tester, _link);
    await fail(tester, MediaFailure.engineOutdated);
    await tester.tap(find.text('Update'));
    await settle(tester);
    expect(updater.updates, 1);
    expect(extractor.urls, hasLength(2));
    await tearDownPage(tester);
  });

  testWidgets('Update waits for a running download then reads again', (
    WidgetTester tester,
  ) async {
    await pumpPage(tester);
    await shareLink(tester, _link);
    await fail(tester, MediaFailure.engineOutdated);
    queue.publish(
      const DownloadSnapshot(
        jobId: 'other',
        name: 'other.mp4',
        phase: DownloadPhase.downloading,
      ),
    );
    await settle(tester);
    updater.error = const EngineBusyException();
    await tester.tap(find.text('Update'));
    await settle(tester);
    expect(find.text('Waiting for its turn.'), findsOneWidget);
    expect(updater.updates, 1);
    await tearDownPage(tester);
  });

  testWidgets('an update that changes nothing or fails says so', (
    WidgetTester tester,
  ) async {
    await pumpPage(tester);
    await shareLink(tester, _link);
    await fail(tester, MediaFailure.engineOutdated);
    updater.error = StateError('offline');
    await tester.tap(find.text('Update'));
    await settle(tester);
    expect(find.text('Couldn’t update. Check your internet.'), findsOneWidget);
    updater
      ..error = null
      ..result = EngineUpdate.alreadyLatest;
    await tester.tap(find.text('Update'));
    await settle(tester);
    expect(find.text('Up to date'), findsOneWidget);
    expect(extractor.urls, hasLength(1));
    await tearDownPage(tester);
  });

  testWidgets('a share with no link shows a message and adds nothing', (
    WidgetTester tester,
  ) async {
    final MemoryDownloadStore store = MemoryDownloadStore();
    await pumpPage(tester, store: store);
    await shareLink(tester, 'hello world without any link');
    expect(find.text('No link in what you shared'), findsOneWidget);
    expect(extractor.urls, isEmpty);
    expect(store.rows, isEmpty);
    await tearDownPage(tester);
  });

  group('a failed download card', () {
    DirectDownloadJob job(String url, {String? pageUrl}) => DirectDownloadJob(
      id: 'job',
      pageUrl: pageUrl,
      request: DownloadRequest(
        url: url,
        suggestedFileName: 'movie.mp4',
        detectedAt: DateTime(2026),
      ),
    );

    Future<MemoryDownloadStore> failedStore(
      DirectDownloadJob job,
      String reason,
    ) async {
      final MemoryDownloadStore store = MemoryDownloadStore();
      await store.addWaiting(job, pageUrl: job.pageUrl);
      await store.transition(
        jobId: job.id,
        from: DownloadState.waiting,
        to: DownloadState.failed,
        failureReason: reason,
      );
      return store;
    }

    testWidgets('gives way to the running card when retried', (
      WidgetTester tester,
    ) async {
      final MemoryDownloadStore store = await failedStore(
        job('https://cdn.example.com/movie.mp4'),
        'The download stopped. Try again.',
      );
      await pumpPage(tester, store: store);
      // The service stores the job only after the screen has handed it over.
      queue.holdEnqueue = true;
      await settle(tester);
      await tester.tap(find.text('Retry'));
      await settle(tester);

      expect(find.text('The download stopped. Try again.'), findsNothing);
      expect(find.text('Retry'), findsNothing);
      await tearDownPage(tester);
    });

    testWidgets('without a page opens the address of its file', (
      WidgetTester tester,
    ) async {
      const String url = 'https://cdn.example.com/movie.mp4';
      final MemoryDownloadStore store = await failedStore(
        job(url),
        'This link has expired. Open the page again.',
      );
      await pumpPage(tester, store: store);
      await settle(tester);
      await tester.tap(find.text('Open page'));
      await settle(tester);
      ensureBrowserCreated();
      await settle(tester);

      expect(platform.loadedUrls, <String>[url]);
      await tearDownPage(tester);
    });
  });

  testWidgets('a link that turned out to be a page leaves no failed card', (
    WidgetTester tester,
  ) async {
    final MemoryDownloadStore store = MemoryDownloadStore();
    await pumpPage(tester, store: store);
    final DirectDownloadJob job = DirectDownloadJob(
      id: 'page',
      request: DownloadRequest(
        url: 'https://example.com/share/movie.mp4',
        suggestedFileName: 'movie.mp4',
        detectedAt: DateTime(2026),
      ),
    );
    await shareLink(tester, job.request.url);
    await store.addWaiting(job);
    await store.transition(
      jobId: job.id,
      from: DownloadState.waiting,
      to: DownloadState.failed,
      failureReason: kWebPageInsteadOfVideo,
    );
    queue.publish(
      DownloadSnapshot(
        jobId: job.id,
        name: 'movie.mp4',
        phase: DownloadPhase.failed,
        message: kWebPageInsteadOfVideo,
        job: job,
      ),
    );
    await settle(tester);
    ensureBrowserCreated();
    await settle(tester);

    expect(store.rows, isEmpty);
    await tearDownPage(tester);
  });

  testWidgets('a direct video link does not need yt-dlp', (
    WidgetTester tester,
  ) async {
    await pumpPage(tester);
    await shareLink(tester, 'https://cdn.example.com/movie.mp4');
    expect(extractor.urls, isEmpty);
    await tearDownPage(tester);
  });

  testWidgets('a second link replaces the first one', (
    WidgetTester tester,
  ) async {
    await pumpPage(tester);
    await shareLink(tester, '$_link&n=1');
    await shareLink(tester, '$_link&n=2');
    extractor.answers.first.complete(<MediaInfo>[_info('first')]);
    await settle(tester);
    expect(find.text('first'), findsNothing);
    expect(find.text('Reading the link…'), findsOneWidget);

    await succeed(tester, 'second');
    expect(find.text('second'), findsOneWidget);

    await shareLink(tester, '$_link&n=3');
    expect(find.text('second'), findsNothing);
    await tearDownPage(tester);
  });

  testWidgets('typing an address only browses', (WidgetTester tester) async {
    await pumpPage(tester);
    await shareLink(tester, _link);
    await tester.tap(find.text('Browser'));
    await settle(tester);
    ensureBrowserCreated();
    await settle(tester);
    await tester.enterText(
      find.byWidgetPredicate(
        (Widget w) =>
            w is TextField &&
            w.decoration?.hintText == 'Search or type an address',
      ),
      'https://example.com/x',
    );
    await tester.tap(find.text('Go'));
    await settle(tester);
    expect(extractor.urls, hasLength(1));
    expect(find.text('Reading the link…'), findsNothing);
    expect(platform.loadedUrls, <String>['https://example.com/x']);
    await tearDownPage(tester);
  });

  group('quality screen and preferred quality', () {
    MediaInfo multiQualityInfo() => const MediaInfo(
      title: 'Multi clip',
      pageUrl: _link,
      infoFilePath: '/cache/multi.json',
      videoKey: 'youtube multi',
      options: <MediaOption>[
        MediaOption(
          kind: MediaOptionKind.video,
          label: '1080p60',
          container: 'MP4',
          formatSelector: '299+140',
        ),
        MediaOption(
          kind: MediaOptionKind.video,
          label: '1080p',
          container: 'MP4',
          formatSelector: '137+140',
        ),
        MediaOption(
          kind: MediaOptionKind.video,
          label: '720p',
          container: 'MP4',
          formatSelector: '136+140',
        ),
        MediaOption(
          kind: MediaOptionKind.video,
          label: '360p',
          container: 'MP4',
          formatSelector: '18',
        ),
        MediaOption(
          kind: MediaOptionKind.audio,
          label: 'Audio only',
          container: 'M4A',
          formatSelector: '140',
        ),
      ],
    );

    testWidgets(
      'Always use what I pick starts off and saves only for named choices',
      (WidgetTester tester) async {
        final _MemorySettingsStore settings = _MemorySettingsStore()
          ..preferred = PreferredQuality.ask;
        await pumpPage(tester, settingsStore: settings);
        await shareLink(tester, _link);
        extractor.answers.last.complete(<MediaInfo>[multiQualityInfo()]);
        await settle(tester);

        expect(find.text('Great'), findsOneWidget);
        expect(find.text('Good'), findsOneWidget);
        expect(find.text('Small'), findsNothing);
        expect(find.text('Sound'), findsOneWidget);

        final SwitchListTile toggle = tester.widget<SwitchListTile>(
          find.byType(SwitchListTile),
        );
        expect(toggle.value, isFalse);

        await tester.tap(find.text('Always use what I pick'));
        await settle(tester);
        await tester.tap(find.text('Good'));
        await settle(tester);

        expect(settings.preferred, PreferredQuality.good);
        expect(
          find.text('Good from now on. Change it in Settings.'),
          findsOneWidget,
        );
        final MediaDownloadJob job = queue.enqueued.single as MediaDownloadJob;
        expect(job.formatSelector, '136+140');
        await tearDownPage(tester);
      },
    );

    testWidgets(
      'All qualities shows raw list without Always use what I pick',
      (WidgetTester tester) async {
        final _MemorySettingsStore settings = _MemorySettingsStore();
        await pumpPage(tester, settingsStore: settings);
        await shareLink(tester, _link);
        extractor.answers.last.complete(<MediaInfo>[multiQualityInfo()]);
        await settle(tester);

        // Turned on, it still does not cover the full list.
        await tester.tap(find.text('Always use what I pick'));
        await settle(tester);
        await tester.tap(find.text('All qualities'));
        await settle(tester);

        expect(find.text('1080p60 · MP4'), findsOneWidget);
        expect(find.text('360p · MP4'), findsOneWidget);
        expect(find.text('Always use what I pick'), findsNothing);

        await tester.tap(find.text('1080p60 · MP4'));
        await settle(tester);

        expect(settings.preferred, PreferredQuality.ask);
        final MediaDownloadJob job = queue.enqueued.single as MediaDownloadJob;
        expect(job.formatSelector, '299+140');
        await tearDownPage(tester);
      },
    );

    testWidgets(
      'preferred Good downloads 720p without opening the quality screen',
      (WidgetTester tester) async {
        final _MemorySettingsStore settings = _MemorySettingsStore()
          ..preferred = PreferredQuality.good;
        await pumpPage(tester, settingsStore: settings);
        await shareLink(tester, _link);
        extractor.answers.last.complete(<MediaInfo>[multiQualityInfo()]);
        await settle(tester);

        expect(find.text('Choose quality'), findsNothing);
        final MediaDownloadJob job = queue.enqueued.single as MediaDownloadJob;
        expect(job.formatSelector, '136+140');
        expect(job.qualityLabel, '720p');
        await tearDownPage(tester);
      },
    );

    testWidgets(
      'preferred Sound opens the screen when video has no sound, with toggle off',
      (WidgetTester tester) async {
        final _MemorySettingsStore settings = _MemorySettingsStore()
          ..preferred = PreferredQuality.sound;
        await pumpPage(tester, settingsStore: settings);
        await shareLink(tester, _link);
        extractor.answers.last.complete(<MediaInfo>[
          const MediaInfo(
            title: 'Silent clip',
            pageUrl: _link,
            infoFilePath: '/cache/silent.json',
            videoKey: 'youtube silent',
            options: <MediaOption>[
              MediaOption(
                kind: MediaOptionKind.video,
                label: '720p',
                container: 'MP4',
                formatSelector: '136',
              ),
            ],
          ),
        ]);
        await settle(tester);

        expect(find.text('Choose quality'), findsOneWidget);
        expect(find.text('Good'), findsOneWidget);
        expect(find.text('Sound'), findsNothing);
        final SwitchListTile toggle = tester.widget<SwitchListTile>(
          find.byType(SwitchListTile),
        );
        expect(toggle.value, isFalse);
        expect(queue.enqueued, isEmpty);
        await tearDownPage(tester);
      },
    );

    testWidgets('already downloaded shows Play and Download again', (
      WidgetTester tester,
    ) async {
      final MemoryDownloadStore store = MemoryDownloadStore();
      final _FakeSavedFiles savedFiles = _FakeSavedFiles();
      final _MemorySettingsStore settings = _MemorySettingsStore()
        ..preferred = PreferredQuality.good;
      const MediaDownloadJob existingJob = MediaDownloadJob(
        id: 'old',
        title: 'Multi clip',
        pageUrl: _link,
        infoFilePath: '/cache/old.json',
        formatSelector: '136+140',
        kind: MediaOptionKind.video,
        videoKey: 'youtube multi',
        qualityLabel: '720p',
      );
      await store.addWaiting(
        existingJob,
        pageUrl: _link,
        videoKey: existingJob.videoKey,
        qualityLabel: existingJob.qualityLabel,
      );
      await store.transition(
        jobId: 'old',
        from: DownloadState.waiting,
        to: DownloadState.saved,
        fileUri: 'content://media/1',
        fileName: 'Multi clip.mp4',
      );

      await pumpPage(
        tester,
        store: store,
        settingsStore: settings,
        savedFiles: savedFiles,
      );
      await shareLink(tester, _link);
      extractor.answers.last.complete(<MediaInfo>[multiQualityInfo()]);
      await settle(tester);

      final Finder sheetPlay = find.descendant(
        of: find.byType(BottomSheet),
        matching: find.text('Play'),
      );
      expect(find.text('Already downloaded'), findsOneWidget);
      expect(sheetPlay, findsOneWidget);
      expect(find.text('Download again'), findsOneWidget);
      expect(queue.enqueued, isEmpty);

      await tester.tap(sheetPlay);
      await settle(tester);
      expect(savedFiles.opened, <String>['content://media/1']);

      await shareLink(tester, _link);
      extractor.answers.last.complete(<MediaInfo>[multiQualityInfo()]);
      await settle(tester);
      await tester.tap(find.text('Download again'));
      await settle(tester);
      expect(queue.enqueued, hasLength(1));
      await tearDownPage(tester);
    });

    testWidgets('already downloading shows Already downloading', (
      WidgetTester tester,
    ) async {
      final MemoryDownloadStore store = MemoryDownloadStore();
      final _MemorySettingsStore settings = _MemorySettingsStore()
        ..preferred = PreferredQuality.good;
      const MediaDownloadJob runningJob = MediaDownloadJob(
        id: 'run1',
        title: 'Multi clip',
        pageUrl: _link,
        infoFilePath: '/cache/run.json',
        formatSelector: '136+140',
        kind: MediaOptionKind.video,
        videoKey: 'youtube multi',
        qualityLabel: '720p',
      );
      await store.addWaiting(
        runningJob,
        pageUrl: _link,
        videoKey: runningJob.videoKey,
        qualityLabel: runningJob.qualityLabel,
      );
      await store.transition(
        jobId: 'run1',
        from: DownloadState.waiting,
        to: DownloadState.running,
      );

      await pumpPage(tester, store: store, settingsStore: settings);
      await shareLink(tester, _link);
      extractor.answers.last.complete(<MediaInfo>[multiQualityInfo()]);
      await settle(tester);

      expect(find.text('Already downloading'), findsOneWidget);
      expect(queue.enqueued, isEmpty);
      await tearDownPage(tester);
    });

    testWidgets(
      'direct link downloads directly with Good and shows Original with Sound',
      (WidgetTester tester) async {
        final _MemorySettingsStore settings = _MemorySettingsStore()
          ..preferred = PreferredQuality.good;
        await pumpPage(tester, settingsStore: settings);
        await shareLink(tester, 'https://cdn.example.com/direct.mp4');
        expect(find.text('Original'), findsNothing);
        expect(queue.enqueued, hasLength(1));

        settings.preferred = PreferredQuality.sound;
        await shareLink(tester, 'https://cdn.example.com/direct2.mp4');
        expect(find.text('Original'), findsOneWidget);
        expect(find.text('Always use what I pick'), findsNothing);
        expect(queue.enqueued, hasLength(1));

        await tester.tap(find.text('Original'));
        await settle(tester);
        expect(queue.enqueued, hasLength(2));
        await tearDownPage(tester);
      },
    );

    /// Stores the 720p video behind [_link] as saved in `content://media/1`.
    Future<void> addSaved(MemoryDownloadStore store) async {
      const MediaDownloadJob job = MediaDownloadJob(
        id: 'old',
        title: 'Multi clip',
        pageUrl: _link,
        infoFilePath: '/cache/old.json',
        formatSelector: '136+140',
        kind: MediaOptionKind.video,
        videoKey: 'youtube multi',
        qualityLabel: '720p',
      );
      await store.addWaiting(
        job,
        pageUrl: _link,
        videoKey: job.videoKey,
        qualityLabel: job.qualityLabel,
      );
      await store.transition(
        jobId: job.id,
        from: DownloadState.waiting,
        to: DownloadState.saved,
        fileUri: 'content://media/1',
        fileName: 'Multi clip.mp4',
      );
    }

    /// Shares [_link] and answers with [multiQualityInfo].
    Future<void> shareMultiClip(WidgetTester tester) async {
      await shareLink(tester, _link);
      extractor.answers.last.complete(<MediaInfo>[multiQualityInfo()]);
      await settle(tester);
    }

    testWidgets('a choice that could not be remembered does not say it was', (
      WidgetTester tester,
    ) async {
      final _MemorySettingsStore settings = _MemorySettingsStore()
        ..saveError = StateError('database is locked');
      await pumpPage(tester, settingsStore: settings);
      await shareMultiClip(tester);
      await tester.tap(find.text('Always use what I pick'));
      await settle(tester);
      await tester.tap(find.text('Good'));
      await settle(tester);

      expect(find.textContaining('from now on'), findsNothing);
      expect(queue.enqueued, hasLength(1));
      await tearDownPage(tester);
    });

    testWidgets('a newer link closes Already downloaded', (
      WidgetTester tester,
    ) async {
      final MemoryDownloadStore store = MemoryDownloadStore();
      await addSaved(store);
      await pumpPage(
        tester,
        store: store,
        settingsStore: _MemorySettingsStore()..preferred = PreferredQuality.good,
        savedFiles: _FakeSavedFiles(),
      );
      await shareMultiClip(tester);
      expect(find.text('Already downloaded'), findsOneWidget);

      await shareLink(tester, 'https://example.com/newer');
      expect(find.text('Already downloaded'), findsNothing);
      await tearDownPage(tester);
    });

    testWidgets('a late check of an earlier link does not cover a newer one', (
      WidgetTester tester,
    ) async {
      final MemoryDownloadStore store = MemoryDownloadStore();
      final _FakeSavedFiles savedFiles = _FakeSavedFiles();
      await addSaved(store);
      await pumpPage(
        tester,
        store: store,
        settingsStore: _MemorySettingsStore()..preferred = PreferredQuality.good,
        savedFiles: savedFiles,
      );
      final Completer<void> gate = savedFiles.checkGate = Completer<void>();
      await shareMultiClip(tester);
      await shareLink(tester, 'https://example.com/newer');
      gate.complete();
      await settle(tester);

      expect(find.text('Already downloaded'), findsNothing);
      expect(queue.enqueued, isEmpty);
      await tearDownPage(tester);
    });

    testWidgets('a link replaced while its row is removed opens no screen', (
      WidgetTester tester,
    ) async {
      final _SlowDeleteStore store = _SlowDeleteStore();
      await pumpPage(
        tester,
        store: store,
        settingsStore: _MemorySettingsStore(),
      );
      final Completer<void> gate = store.gate = Completer<void>();
      await shareMultiClip(tester);
      await shareLink(tester, 'https://example.com/newer');
      gate.complete();
      await settle(tester);

      expect(find.text('Choose quality'), findsNothing);
      await tearDownPage(tester);
    });

    testWidgets('a link that was read or replaced leaves no card behind', (
      WidgetTester tester,
    ) async {
      await pumpPage(
        tester,
        store: MemoryDownloadStore(),
        settingsStore: _MemorySettingsStore(),
      );
      await shareMultiClip(tester);
      await tester.tap(find.byTooltip('Back'));
      await settle(tester);
      expect(find.text('Choose quality'), findsNothing);
      expect(find.text('Reading the link…'), findsNothing);

      await shareLink(tester, _link);
      expect(find.text('Reading the link…'), findsOneWidget);
      await shareLink(tester, 'https://cdn.example.com/direct.mp4');
      await tester.tap(find.byTooltip('Back'));
      await settle(tester);
      expect(find.text('Reading the link…'), findsNothing);
      await tearDownPage(tester);
    });

    testWidgets('a video link that proves to be a page asks nothing', (
      WidgetTester tester,
    ) async {
      const String url = 'https://files.example.com/s/clip.mp4?dl=0';
      final _MemorySettingsStore settings = _MemorySettingsStore();
      final Completer<void> gate = settings.readGate = Completer<void>();
      await pumpPage(tester, settingsStore: settings);
      await shareLink(tester, url);
      // The background probe answers before the setting is read.
      sniffer.handleUrl(url, contentType: 'text/html');
      await settle(tester);
      ensureBrowserCreated();
      gate.complete();
      await settle(tester);

      expect(platform.loadedUrls, <String>[url]);
      expect(find.text('Original'), findsNothing);
      await tearDownPage(tester);
    });

    testWidgets('a file that went missing before Play is marked as missing', (
      WidgetTester tester,
    ) async {
      final MemoryDownloadStore store = MemoryDownloadStore();
      final _FakeSavedFiles savedFiles = _FakeSavedFiles();
      await addSaved(store);
      await pumpPage(
        tester,
        store: store,
        settingsStore: _MemorySettingsStore()..preferred = PreferredQuality.good,
        savedFiles: savedFiles,
      );
      await shareMultiClip(tester);
      savedFiles
        ..openResult = OpenFileResult.missing
        ..checks['content://media/1'] = SavedFileCheck.missing;
      await tester.tap(
        find.descendant(
          of: find.byType(BottomSheet),
          matching: find.text('Play'),
        ),
      );
      await settle(tester);

      expect(
        find.descendant(
          of: find.byType(VideosTab),
          matching: find.text('File missing'),
        ),
        findsOneWidget,
      );
      await tearDownPage(tester);
    });

    testWidgets('a video whose file was deleted downloads again unasked', (
      WidgetTester tester,
    ) async {
      final MemoryDownloadStore store = MemoryDownloadStore();
      final _FakeSavedFiles savedFiles = _FakeSavedFiles()
        ..checks['content://media/1'] = SavedFileCheck.missing;
      await addSaved(store);
      await pumpPage(
        tester,
        store: store,
        settingsStore: _MemorySettingsStore()..preferred = PreferredQuality.good,
        savedFiles: savedFiles,
      );
      await shareMultiClip(tester);

      expect(find.text('Already downloaded'), findsNothing);
      expect(queue.enqueued, hasLength(1));
      await tearDownPage(tester);
    });

    testWidgets('a direct link knows its earlier download', (
      WidgetTester tester,
    ) async {
      const String url = 'https://cdn.example.com/direct.mp4';
      final MemoryDownloadStore store = MemoryDownloadStore();
      await pumpPage(
        tester,
        store: store,
        settingsStore: _MemorySettingsStore()..preferred = PreferredQuality.good,
        savedFiles: _FakeSavedFiles(),
      );
      await store.addWaiting(
        DirectDownloadJob(
          id: 'old',
          request: DownloadRequest(
            url: url,
            suggestedFileName: 'direct.mp4',
            detectedAt: DateTime(2026),
          ),
        ),
        pageUrl: url,
        videoKey: url,
      );
      await shareLink(tester, url);
      expect(find.text('Already downloading'), findsOneWidget);
      expect(queue.enqueued, isEmpty);

      await store.transition(
        jobId: 'old',
        from: DownloadState.waiting,
        to: DownloadState.saved,
        fileUri: 'content://media/2',
        fileName: 'direct.mp4',
      );
      await shareLink(tester, url);
      expect(find.text('Already downloaded'), findsOneWidget);
      expect(queue.enqueued, isEmpty);

      await tester.tap(find.text('Download again'));
      await settle(tester);
      expect(queue.enqueued, hasLength(1));
      await tearDownPage(tester);
    });

    testWidgets('the video button on Videos checks for an earlier download', (
      WidgetTester tester,
    ) async {
      const String url = 'https://cdn.example.com/direct.mp4';
      final MemoryDownloadStore store = MemoryDownloadStore();
      await pumpPage(
        tester,
        store: store,
        settingsStore: _MemorySettingsStore()..preferred = PreferredQuality.good,
        savedFiles: _FakeSavedFiles(),
      );
      await store.addWaiting(
        DirectDownloadJob(
          id: 'old',
          request: DownloadRequest(
            url: url,
            suggestedFileName: 'direct.mp4',
            detectedAt: DateTime(2026),
          ),
        ),
        pageUrl: url,
        videoKey: url,
      );
      await store.transition(
        jobId: 'old',
        from: DownloadState.waiting,
        to: DownloadState.saved,
        fileUri: 'content://media/2',
        fileName: 'direct.mp4',
      );
      await shareLink(tester, url);
      // Closed without an answer; the button stays.
      await tester.tapAt(const Offset(10, 10));
      await settle(tester);
      expect(find.text('Already downloaded'), findsNothing);

      await tester.tap(find.byIcon(Icons.download));
      await settle(tester);
      await tester.tap(find.text('Save'));
      await settle(tester);
      expect(find.text('Already downloaded'), findsOneWidget);
      expect(queue.enqueued, isEmpty);

      await tester.tap(find.text('Download again'));
      await settle(tester);
      expect(queue.enqueued, hasLength(1));
      await tearDownPage(tester);
    });

    testWidgets('a video in the browser asks whatever is preferred', (
      WidgetTester tester,
    ) async {
      await pumpPage(
        tester,
        settingsStore: _MemorySettingsStore()..preferred = PreferredQuality.good,
      );
      await tester.tap(find.text('Browser'));
      await settle(tester);
      ensureBrowserCreated();
      await settle(tester);
      const String pageUrl = 'https://site.example.com/watch/1';
      const String videoUrl = 'https://cdn.example.com/movie.mp4';
      platform.showPage(pageUrl);
      platform.finishPage(pageUrl);
      await settle(tester);
      await platform.request(videoUrl);
      await settle(tester);
      expect(queue.enqueued, isEmpty);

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
          'videoId': 'mvb_1',
          'videoFileUrl': videoUrl,
          'singlePlayer': false,
        },
      ]);
      await settle(tester);
      expect(queue.enqueued, isEmpty);

      Map<String, dynamic>? choicesMsg;
      for (int i = platform.evaluatedScripts.length - 1; i >= 0; i--) {
        final RegExpMatch? match = updateCall.firstMatch(
          platform.evaluatedScripts[i],
        );
        if (match != null) {
          choicesMsg = jsonDecode(match.group(1)!) as Map<String, dynamic>;
          break;
        }
      }
      expect(choicesMsg, isNotNull);
      expect(choicesMsg!['state'], 'choices');
      final List<dynamic> choices = choicesMsg['choices'] as List<dynamic>;
      final Map<String, dynamic> original =
          choices.first as Map<String, dynamic>;
      expect(original['label'], 'Original');

      await platform.callJsHandler('videoButton', <Object?>[
        <String, Object?>{
          'token': token,
          'action': 'pick',
          'videoId': 'mvb_1',
          'requestId': choicesMsg['requestId'],
          'choiceId': original['id'],
        },
      ]);
      await settle(tester);
      expect(queue.enqueued, hasLength(1));
      await tearDownPage(tester);
    });
  });
}
