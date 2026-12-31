import 'dart:async';

import 'package:downloader/domain/detect_video_use_case.dart';
import 'package:downloader/domain/download_job.dart';
import 'package:downloader/domain/download_request.dart';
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

  Future<void> pumpPage(WidgetTester tester) async {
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
    );
    await tester.pumpWidget(
      MaterialApp(
        home: BrowserPage(
          detector: sniffer,
          detectUseCase: DetectVideoUseCase(sniffer),
          downloadQueue: queue,
          receiveShareGateway: share,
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
    expect(find.text('Getting video details…'), findsOneWidget);
    expect(platform.loadedUrls, isEmpty);

    await succeed(tester, 'My clip');
    expect(find.text('Getting video details…'), findsNothing);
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

  testWidgets('the browser can be opened instead of waiting', (
    WidgetTester tester,
  ) async {
    await pumpPage(tester);
    await shareLink(tester, _link);
    await tester.tap(find.text('Open in browser'));
    await settle(tester);
    ensureBrowserCreated();
    await settle(tester);
    expect(extractor.cancels, greaterThan(0));
    expect(platform.loadedUrls, <String>[_link]);

    await succeed(tester, 'late');
    expect(find.text('late'), findsNothing);
    await tearDownPage(tester);
  });

  const Map<MediaFailure, String?> banners = <MediaFailure, String?>{
    MediaFailure.loginRequired: 'This video needs you to sign in.',
    MediaFailure.privateVideo:
        'This video is private. Only accounts that were given access can '
            'download it.',
    MediaFailure.drmProtected:
        "This video is DRM-protected and can't be downloaded.",
    MediaFailure.engineOutdated:
        'yt-dlp could not read this page. Updating yt-dlp usually fixes it.',
    MediaFailure.liveStream:
        "Live streams can't be downloaded. Try again after the stream ends.",
    MediaFailure.noSpace: 'Not enough free space on this phone.',
    MediaFailure.network:
        'No connection to the site. Check your internet and try again.',
    MediaFailure.unsupported: null,
    MediaFailure.unknown: null,
  };
  banners.forEach((MediaFailure failure, String? text) {
    final bool opensPage = failure != MediaFailure.drmProtected &&
        failure != MediaFailure.liveStream;
    testWidgets('$failure is explained', (WidgetTester tester) async {
      await pumpPage(tester);
      await shareLink(tester, _link);
      await fail(tester, failure);

      expect(platform.loadedUrls, opensPage ? <String>[_link] : isEmpty);
      if (text == null) {
        expect(find.byTooltip('Dismiss message'), findsNothing);
      } else {
        expect(find.text(text), findsOneWidget);
        await tester.tap(find.byTooltip('Dismiss message'));
        await settle(tester);
        expect(find.text(text), findsNothing);
      }
      await tearDownPage(tester);
    });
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

  testWidgets('updating yt-dlp tries the link again', (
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

  testWidgets('an update that changes nothing or fails says so', (
    WidgetTester tester,
  ) async {
    await pumpPage(tester);
    await shareLink(tester, _link);
    await fail(tester, MediaFailure.engineOutdated);
    updater.error = StateError('offline');
    await tester.tap(find.text('Update'));
    await settle(tester);
    expect(
      find.text('Update failed. Check your internet and try again.'),
      findsOneWidget,
    );
    updater.error = const EngineBusyException();
    await tester.tap(find.text('Update'));
    await settle(tester);
    expect(
      find.text('Wait for the current download to finish, then update.'),
      findsOneWidget,
    );
    updater
      ..error = null
      ..result = EngineUpdate.alreadyLatest;
    await tester.tap(find.text('Update'));
    await settle(tester);
    expect(find.text('yt-dlp is up to date'), findsOneWidget);
    expect(extractor.urls, hasLength(1));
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
    expect(find.text('Getting video details…'), findsOneWidget);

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
    expect(find.text('Getting video details…'), findsNothing);
    expect(platform.loadedUrls, <String>['https://example.com/x']);
    await tearDownPage(tester);
  });
}
