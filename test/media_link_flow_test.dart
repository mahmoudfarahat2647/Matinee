import 'dart:async';

import 'package:downloader/domain/detect_video_use_case.dart';
import 'package:downloader/domain/download_job.dart';
import 'package:downloader/domain/download_record.dart';
import 'package:downloader/domain/download_request.dart';
import 'package:downloader/domain/download_snapshot.dart';
import 'package:downloader/domain/download_video_use_case.dart';
import 'package:downloader/domain/i_engine_updater.dart';
import 'package:downloader/domain/i_file_downloader.dart';
import 'package:downloader/domain/i_media_extractor.dart';
import 'package:downloader/domain/i_storage_gateway.dart';
import 'package:downloader/domain/media_info.dart';
import 'package:downloader/infrastructure/webview_video_sniffer.dart';
import 'package:downloader/presentation/browser_page.dart';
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

  Future<void> pumpPage(
    WidgetTester tester, {
    MemoryDownloadStore? store,
  }) async {
    platform = FakeWebViewPlatform();
    InAppWebViewPlatform.instance = platform;
    share = FakeShareGateway();
    extractor = _FakeExtractor();
    updater = _FakeUpdater();
    final WebViewVideoSniffer sniffer = WebViewVideoSniffer();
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
    expect(find.text('1080p · MP4 · 84.2 MB'), findsOneWidget);
    expect(find.text('Audio only · M4A'), findsOneWidget);
    expect(platform.loadedUrls, isEmpty);
    await tearDownPage(tester);
  });

  testWidgets('choosing a quality queues exactly that one', (
    WidgetTester tester,
  ) async {
    await pumpPage(tester);
    await shareLink(tester, _link);
    await succeed(tester, 'clip');
    await tester.tap(find.text('Audio only · M4A'));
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
    expect(find.text('Audio only · M4A'), findsNothing);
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
}
