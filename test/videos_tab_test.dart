import 'dart:async';

import 'package:downloader/domain/detect_video_use_case.dart';
import 'package:downloader/domain/download_job.dart';
import 'package:downloader/domain/download_record.dart';
import 'package:downloader/domain/download_request.dart';
import 'package:downloader/domain/download_snapshot.dart';
import 'package:downloader/domain/download_video_use_case.dart';
import 'package:downloader/domain/i_download_store.dart';
import 'package:downloader/domain/i_file_downloader.dart';
import 'package:downloader/domain/i_saved_files.dart';
import 'package:downloader/domain/i_storage_gateway.dart';
import 'package:downloader/infrastructure/webview_video_sniffer.dart';
import 'package:downloader/presentation/browser_page.dart';
import 'package:downloader/presentation/theme/matinee_theme.dart';
import 'package:downloader/presentation/videos/link_cards_controller.dart';
import 'package:downloader/presentation/videos/videos_tab.dart';
import 'package:downloader/presentation/videos/videos_tab_widgets.dart';
import 'package:flutter/material.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fake_browser.dart';
import 'support/in_process_download_queue.dart';

typedef _Transition = ({
  String jobId,
  DownloadState from,
  DownloadState to,
  String? fileName,
  int? sizeBytes,
});

class _FakeDownloadStore implements IDownloadStore {
  final List<DownloadRecord> rows = <DownloadRecord>[];
  bool failDeletes = false;

  @override
  Future<bool> addWaiting(
    DownloadJob job, {
    String? pageUrl,
    String? videoKey,
    String? thumbnailPath,
    int? durationMs,
    String? qualityLabel,
  }) async => true;

  @override
  Future<bool> addReading({
    required String id,
    required String pageUrl,
    required String title,
  }) async => true;

  @override
  Future<bool> deleteIfState({
    required String jobId,
    required DownloadState expectedState,
  }) async {
    if (failDeletes) throw StateError('database is busy');
    final int before = rows.length;
    rows.removeWhere(
      (DownloadRecord r) => r.id == jobId && r.state == expectedState,
    );
    return rows.length == before - 1;
  }

  @override
  Future<DownloadRecord?> get(String jobId) async =>
      rows.where((DownloadRecord r) => r.id == jobId).firstOrNull;

  @override
  Future<bool> hasUnfinished() async =>
      rows.any((DownloadRecord r) => r.state.isUnfinished);

  @override
  Future<List<DownloadRecord>> listByState(Set<DownloadState> states) async {
    final List<DownloadRecord> filtered =
        rows.where((DownloadRecord r) => states.contains(r.state)).toList();
    filtered.sort(
      (DownloadRecord a, DownloadRecord b) => a.position.compareTo(b.position),
    );
    return filtered;
  }

  @override
  Future<List<DownloadRecord>> takeUnseenFailures() async =>
      const <DownloadRecord>[];

  @override
  Future<bool> transition({
    required String jobId,
    required DownloadState from,
    required DownloadState to,
    double? progress,
    String? failureReason,
    bool? failureUnseen,
    String? thumbnailPath,
    String? fileUri,
    String? fileName,
    int? sizeBytes,
    int? finishedAtMs,
  }) async {
    transitions.add((
      jobId: jobId,
      from: from,
      to: to,
      fileName: fileName,
      sizeBytes: sizeBytes,
    ));
    return true;
  }

  final List<_Transition> transitions = <_Transition>[];

  @override
  Future<bool> updateProgress({
    required String jobId,
    required double progress,
  }) async => true;
}

class _FakeSavedFiles implements ISavedFiles {
  OpenFileResult result = OpenFileResult.opened;
  ShareFileResult shareResult = ShareFileResult.shared;
  DeleteFileResult deleteResult = DeleteFileResult.deleted;
  Map<String, SavedFileCheck> checks = <String, SavedFileCheck>{};
  Completer<Map<String, SavedFileCheck>>? pendingCheck;
  final List<String> openedUris = <String>[];
  final List<String> sharedUris = <String>[];
  final List<String> deletedUris = <String>[];
  final List<List<String>> checkedBatches = <List<String>>[];

  @override
  Future<OpenFileResult> open(
    String uri, {
    String? fileName,
    String? mimeType,
  }) async {
    openedUris.add(uri);
    return result;
  }

  @override
  Future<ShareFileResult> share(
    String uri, {
    String? fileName,
    String? mimeType,
  }) async {
    sharedUris.add(uri);
    return shareResult;
  }

  @override
  Future<DeleteFileResult> delete(String uri) async {
    deletedUris.add(uri);
    return deleteResult;
  }

  @override
  Future<Map<String, SavedFileCheck>> checkAll(List<String> uris) async {
    checkedBatches.add(List<String>.of(uris));
    final Completer<Map<String, SavedFileCheck>>? completer = pendingCheck;
    if (completer != null) return completer.future;
    return <String, SavedFileCheck>{
      for (final String uri in uris)
        uri: checks[uri] ?? const SavedFileCheck(status: SavedFileStatus.exists),
    };
  }
}

class _UnusedDownloader implements IFileDownloader {
  @override
  Future<void> download(
    DownloadRequest request, {
    required void Function(double progress) onProgress,
    required void Function(String tempPath) onComplete,
    required void Function(String error) onError,
  }) async {}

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

DownloadRecord _savedRow(
  String id, {
  required String title,
  required int position,
  required int finishedAtMs,
  String? fileUri,
  String? fileName,
  int? durationMs,
  String? qualityLabel,
  int? sizeBytes,
  String? thumbnailPath,
  String? pageUrl,
}) => DownloadRecord(
  id: id,
  state: DownloadState.saved,
  position: position,
  title: title,
  job: DirectDownloadJob(
    id: id,
    request: DownloadRequest(
      url: 'https://example.com/$id.mp4',
      suggestedFileName: '$id.mp4',
      detectedAt: DateTime(2026),
    ),
  ),
  pageUrl: pageUrl,
  fileUri: fileUri ?? 'content://media/external/downloads/$id',
  fileName: fileName ?? '$id.mp4',
  durationMs: durationMs,
  qualityLabel: qualityLabel,
  sizeBytes: sizeBytes,
  thumbnailPath: thumbnailPath,
  finishedAtMs: finishedAtMs,
);

DownloadRecord _waitingRow(
  String id, {
  required String title,
  required int position,
}) => DownloadRecord(
  id: id,
  state: DownloadState.waiting,
  position: position,
  title: title,
  job: DirectDownloadJob(
    id: id,
    request: DownloadRequest(
      url: 'https://example.com/$id.mp4',
      suggestedFileName: '$id.mp4',
      detectedAt: DateTime(2026),
    ),
  ),
);

void main() {
  late _FakeDownloadStore store;
  late _FakeSavedFiles savedFiles;
  late InProcessDownloadQueue queue;

  setUp(() {
    final TestWidgetsFlutterBinding binding =
        TestWidgetsFlutterBinding.ensureInitialized();
    binding.platformDispatcher.views.first.physicalSize = const Size(412, 915);
    binding.platformDispatcher.views.first.devicePixelRatio = 1.0;
  });

  tearDown(() {
    final TestWidgetsFlutterBinding binding =
        TestWidgetsFlutterBinding.ensureInitialized();
    binding.platformDispatcher.views.first.resetPhysicalSize();
    binding.platformDispatcher.views.first.resetDevicePixelRatio();
  });

  Future<void> pumpVideos(WidgetTester tester) async {
    InAppWebViewPlatform.instance = FakeWebViewPlatform();
    store = _FakeDownloadStore();
    savedFiles = _FakeSavedFiles();
    final WebViewVideoSniffer sniffer = WebViewVideoSniffer();
    final _UnusedStorage storage = _UnusedStorage();
    queue = InProcessDownloadQueue(
      direct: DownloadVideoUseCase(_UnusedDownloader(), storage),
      storage: storage,
    );
    await tester.pumpWidget(
      MaterialApp(
        theme: MatineeTheme.light(),
        darkTheme: MatineeTheme.dark(),
        themeMode: ThemeMode.dark,
        home: BrowserPage(
          detector: sniffer,
          detectUseCase: DetectVideoUseCase(sniffer),
          downloadQueue: queue,
          receiveShareGateway: FakeShareGateway(),
          downloadStore: store,
          savedFiles: savedFiles,
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> tearDownVideos(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 20));
  }

  /// Pumps the whole page over one store shared with the download queue, as on
  /// the phone, holding the single saved [row].
  Future<({InProcessDownloadQueue queue, _FakeSavedFiles files})> pumpSaved(
    WidgetTester tester,
    DownloadRecord row, {
    List<DownloadRecord> unseenFailures = const <DownloadRecord>[],
    Map<String, SavedFileCheck> checks = const <String, SavedFileCheck>{},
  }) async {
    final MemoryDownloadStore store = MemoryDownloadStore()..rows[row.id] = row;
    final _FakeSavedFiles files = _FakeSavedFiles()..checks = checks;
    final WebViewVideoSniffer sniffer = WebViewVideoSniffer();
    final _UnusedStorage storage = _UnusedStorage();
    final InProcessDownloadQueue queue = InProcessDownloadQueue(
      direct: DownloadVideoUseCase(_UnusedDownloader(), storage),
      storage: storage,
      store: store,
    )..unseenFailures = List<DownloadRecord>.of(unseenFailures);
    await tester.pumpWidget(
      MaterialApp(
        theme: MatineeTheme.dark(),
        home: BrowserPage(
          detector: sniffer,
          detectUseCase: DetectVideoUseCase(sniffer),
          downloadQueue: queue,
          receiveShareGateway: FakeShareGateway(),
          downloadStore: store,
          savedFiles: files,
        ),
      ),
    );
    await tester.pumpAndSettle();
    return (queue: queue, files: files);
  }

  DownloadRecord missingRow({String? pageUrl}) => _savedRow(
    'gone',
    title: 'Gone clip',
    position: 1,
    finishedAtMs: 1000,
    pageUrl: pageUrl,
  );

  const Map<String, SavedFileCheck> goneIsMissing = <String, SavedFileCheck>{
    'content://media/external/downloads/gone': SavedFileCheck.missing,
  };

  testWidgets(
    'without a new version of the app nothing moves on Videos',
    (WidgetTester tester) async {
      await pumpVideos(tester);
      store.rows.addAll(<DownloadRecord>[
        _savedRow('new', title: 'New clip', position: 2, finishedAtMs: 2000),
        _savedRow('old', title: 'Old clip', position: 1, finishedAtMs: 1000),
      ]);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();

      expect(
        tester.getTopLeft(find.byType(SavedVideoTile)).dy -
            tester.getBottomLeft(find.byType(LatestVideoCard)).dy,
        equals(16),
      );
      await tearDownVideos(tester);
    },
  );

  testWidgets(
    'an action result shows at once and a Retry offer comes back after it',
    (WidgetTester tester) async {
      // A snack bar with a button stays until it is answered, so without this
      // every later message would wait behind it.
      final ({InProcessDownloadQueue queue, _FakeSavedFiles files}) page =
          await pumpSaved(
            tester,
            _savedRow(
              's1',
              title: 'Saved clip',
              position: 1,
              finishedAtMs: 1000,
            ),
            unseenFailures: <DownloadRecord>[
              _savedRow(
                'failed',
                title: 'Failed clip',
                position: 2,
                finishedAtMs: 2000,
              ),
            ],
          );
      expect(find.text('failed.mp4 did not finish'), findsOneWidget);

      page.files.result = OpenFileResult.noApp;
      for (int i = 0; i < 2; i++) {
        await tester.tap(find.text('Play'));
        await tester.pumpAndSettle();
        expect(
          find.text('No app on this phone can play this file.'),
          findsOneWidget,
        );

        await tester.pump(const Duration(seconds: 5));
        await tester.pumpAndSettle();
        expect(find.text('failed.mp4 did not finish'), findsOneWidget);
      }

      await tester.tap(find.text('Retry'));
      await tester.pumpAndSettle();
      expect(page.queue.enqueued.single.id, 'failed');
      // An offer that was taken does not come back.
      page.files.result = OpenFileResult.noApp;
      await tester.tap(find.text('Play'));
      await tester.pumpAndSettle();
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();
      expect(find.text('failed.mp4 did not finish'), findsNothing);

      await tearDownVideos(tester);
    },
  );

  testWidgets(
    'Download again without a page address downloads the file address anew',
    (WidgetTester tester) async {
      final ({InProcessDownloadQueue queue, _FakeSavedFiles files}) page =
          await pumpSaved(tester, missingRow(), checks: goneIsMissing);

      await tester.tap(find.text('File missing'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Download again'));
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));

      // Under the old id the queue refuses it: that row is already saved.
      final DirectDownloadJob job =
          page.queue.enqueued.single as DirectDownloadJob;
      expect(job.id, isNot('gone'));
      expect(job.request.url, 'https://example.com/gone.mp4');
      // The queue took it, next to the missing row that stays listed.
      expect((await page.queue.store.get(job.id))?.job, same(job));
      expect((await page.queue.store.get('gone'))?.state, DownloadState.saved);
      expect(find.text('File missing'), findsOneWidget);

      await tearDownVideos(tester);
    },
  );

  testWidgets(
    'Download again with a page address opens that page again',
    (WidgetTester tester) async {
      final FakeWebViewPlatform platform = FakeWebViewPlatform();
      InAppWebViewPlatform.instance = platform;
      final ({InProcessDownloadQueue queue, _FakeSavedFiles files}) page =
          await pumpSaved(
            tester,
            missingRow(pageUrl: 'https://videos.example.com/watch/1'),
            checks: goneIsMissing,
          );

      await tester.tap(find.text('File missing'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Download again'));
      await tester.pump();
      platform.completeCreation();
      await tester.pump(const Duration(seconds: 1));

      expect(platform.loadedUrls, <String>[
        'https://videos.example.com/watch/1',
      ]);
      expect(page.queue.enqueued, isEmpty);

      await tearDownVideos(tester);
    },
  );

  testWidgets(
    'a deleted video whose row cannot be removed stays listed as missing',
    (WidgetTester tester) async {
      final _FakeDownloadStore store = _FakeDownloadStore()..failDeletes = true;
      final _FakeSavedFiles savedFiles = _FakeSavedFiles();
      final List<String> messages = <String>[];
      store.rows.add(
        _savedRow('k1', title: 'Stuck clip', position: 1, finishedAtMs: 1000),
      );
      await tester.pumpWidget(
        MaterialApp(
          theme: MatineeTheme.dark(),
          home: Scaffold(
            body: VideosTab(
              store: store,
              savedFiles: savedFiles,
              onMessage: messages.add,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byTooltip('More'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Delete'));
      await tester.pumpAndSettle();
      // The check that follows has not answered yet.
      savedFiles.pendingCheck = Completer<Map<String, SavedFileCheck>>();
      await tester.tap(find.widgetWithText(FilledButton, 'Delete'));
      await tester.pumpAndSettle();

      expect(find.text('File missing'), findsOneWidget);
      expect(messages, isEmpty);
      expect(store.rows, hasLength(1));

      await tearDownVideos(tester);
    },
  );

  testWidgets(
    'a failed link card and the saved video menus work on the same screen',
    (WidgetTester tester) async {
      final _FakeDownloadStore store = _FakeDownloadStore();
      final _FakeSavedFiles savedFiles = _FakeSavedFiles();
      store.rows.addAll(<DownloadRecord>[
        _savedRow('v1', title: 'Saved clip', position: 1, finishedAtMs: 1000),
        const DownloadRecord(
          id: 'link_1',
          state: DownloadState.failed,
          position: 2,
          title: 'https://example.com/broken',
          pageUrl: 'https://example.com/broken',
          failureReason: 'Couldn’t read this link.',
        ),
      ]);
      final LinkCardsController linkCards = LinkCardsController(
        store: store,
        isDownloadRunning: () => false,
        onVideos: (_) {},
        onRetryDownload: (_) {},
        onOpenBrowser: (_) {},
      );
      addTearDown(linkCards.dispose);
      await tester.pumpWidget(
        MaterialApp(
          theme: MatineeTheme.dark(),
          home: Scaffold(
            body: VideosTab(
              store: store,
              savedFiles: savedFiles,
              linkCards: linkCards,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(FailedCard), findsOneWidget);

      await tester.tap(find.byTooltip('More'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Delete'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, 'Delete'));
      await tester.pumpAndSettle();
      expect(find.byType(LatestVideoCard), findsNothing);
      expect(find.byType(FailedCard), findsOneWidget);

      await tester.tap(find.byTooltip('Remove'));
      await tester.pumpAndSettle();
      expect(store.rows, isEmpty);

      await tearDownVideos(tester);
    },
  );

  testWidgets(
    'shows running card with spec statuses, no Pause, and hides Cancel while saving',
    (WidgetTester tester) async {
      await pumpVideos(tester);

      queue.publish(
        const DownloadSnapshot(
          jobId: 'job-1',
          name: 'Running clip',
          phase: DownloadPhase.downloading,
          progress: 0.42,
        ),
      );
      await tester.pump();
      await tester.pump();

      expect(find.byType(ActiveDownloadCard), findsOneWidget);
      expect(find.text('Running clip'), findsOneWidget);
      expect(find.text('42%'), findsOneWidget);
      expect(find.byTooltip('Cancel download'), findsOneWidget);
      expect(find.text('Pause'), findsNothing);
      expect(find.byTooltip('Pause'), findsNothing);
      expect(find.text('Save your first video.'), findsNothing);

      queue.publish(
        const DownloadSnapshot(
          jobId: 'job-1',
          name: 'Running clip',
          phase: DownloadPhase.merging,
        ),
      );
      await tester.pump();
      expect(find.text('Putting it together…'), findsOneWidget);
      expect(find.byTooltip('Cancel download'), findsOneWidget);

      queue.publish(
        const DownloadSnapshot(
          jobId: 'job-1',
          name: 'Running clip',
          phase: DownloadPhase.saving,
        ),
      );
      await tester.pump();
      expect(find.text('Saving to your phone…'), findsOneWidget);
      expect(find.byTooltip('Cancel download'), findsNothing);

      await tearDownVideos(tester);
    },
  );

  testWidgets(
    'shows waiting downloads as one expandable line with per-item Cancel',
    (WidgetTester tester) async {
      await pumpVideos(tester);
      store.rows.addAll(<DownloadRecord>[
        _waitingRow('w1', title: 'First queued', position: 2),
        _waitingRow('w2', title: 'Second queued', position: 3),
      ]);
      queue.publish(
        const DownloadSnapshot(
          jobId: 'run-1',
          name: 'Active clip',
          phase: DownloadPhase.downloading,
          progress: 0.25,
          waiting: 2,
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('2 more waiting'), findsOneWidget);
      expect(find.text('First queued'), findsNothing);

      await tester.tap(find.text('2 more waiting'));
      await tester.pumpAndSettle();

      expect(find.text('First queued'), findsOneWidget);
      expect(find.text('Second queued'), findsOneWidget);
      expect(find.text('Waiting for its turn.'), findsNWidgets(2));

      final Finder cancelButtons = find.descendant(
        of: find.byType(WaitingDownloadsSection),
        matching: find.byTooltip('Cancel download'),
      );
      expect(cancelButtons, findsNWidgets(2));
      await tester.tap(cancelButtons.first);
      await tester.pump();
      expect(queue.cancelled, <String>['w1']);

      await tearDownVideos(tester);
    },
  );

  testWidgets(
    'promotes finished download to Latest hero and moves older videos to wall newest first',
    (WidgetTester tester) async {
      InAppWebViewPlatform.instance = FakeWebViewPlatform();
      store = _FakeDownloadStore()
        ..rows.addAll(<DownloadRecord>[
          _savedRow(
            'v1',
            title: 'Oldest clip',
            position: 1,
            finishedAtMs: 1000,
            durationMs: 65000,
            qualityLabel: '480p',
          ),
          _savedRow(
            'v2',
            title: 'Second clip',
            position: 2,
            finishedAtMs: 2000,
            durationMs: 760000,
            qualityLabel: '720p',
            sizeBytes: 402 * 1024 * 1024,
          ),
        ]);
      savedFiles = _FakeSavedFiles();
      final WebViewVideoSniffer sniffer = WebViewVideoSniffer();
      final _UnusedStorage storage = _UnusedStorage();
      queue = InProcessDownloadQueue(
        direct: DownloadVideoUseCase(_UnusedDownloader(), storage),
        storage: storage,
      );
      await tester.pumpWidget(
        MaterialApp(
          theme: MatineeTheme.dark(),
          home: BrowserPage(
            detector: sniffer,
            detectUseCase: DetectVideoUseCase(sniffer),
            downloadQueue: queue,
            receiveShareGateway: FakeShareGateway(),
            downloadStore: store,
            savedFiles: savedFiles,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byType(LatestVideoCard), findsOneWidget);
      expect(find.text('Latest'), findsOneWidget);
      expect(find.text('Second clip'), findsOneWidget);
      expect(find.text('12:40 · Good · 402 MB'), findsOneWidget);
      expect(find.byType(SavedVideoTile), findsOneWidget);
      expect(find.text('Oldest clip'), findsOneWidget);
      expect(find.text('Small'), findsOneWidget);
      expect(find.text('1:05'), findsOneWidget);

      // Out of scope for #49.
      expect(find.text('Share'), findsNothing);
      expect(find.text('Delete'), findsNothing);
      expect(find.text('File missing'), findsNothing);

      // A new download finishes and takes the hero spot.
      store.rows.add(
        _savedRow(
          'v3',
          title: 'Newest clip',
          position: 3,
          finishedAtMs: 3000,
        ),
      );
      queue.publish(
        const DownloadSnapshot(
          jobId: 'v3',
          name: 'Newest clip',
          phase: DownloadPhase.done,
          message: 'content://media/external/downloads/v3',
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      expect(find.text('Just saved'), findsOneWidget);
      expect(
        find.descendant(
          of: find.byType(LatestVideoCard),
          matching: find.text('Newest clip'),
        ),
        findsOneWidget,
      );
      final List<SavedVideoTile> tiles = tester
          .widgetList<SavedVideoTile>(find.byType(SavedVideoTile))
          .toList();
      expect(tiles.map((SavedVideoTile t) => t.record.id).toList(), <String>[
        'v2',
        'v1',
      ]);

      await tearDownVideos(tester);
    },
  );

  testWidgets(
    'renders Arabic titles right-to-left with the phone font and handles missing metadata',
    (WidgetTester tester) async {
      InAppWebViewPlatform.instance = FakeWebViewPlatform();
      store = _FakeDownloadStore()
        ..rows.addAll(<DownloadRecord>[
          _savedRow(
            'ar-hero',
            title: 'فيديو عربي جديد',
            position: 2,
            finishedAtMs: 2000,
            durationMs: null,
            qualityLabel: null,
            sizeBytes: null,
            thumbnailPath: null,
          ),
          _savedRow(
            'no-meta',
            title: 'Audio track',
            position: 1,
            finishedAtMs: 1000,
            fileName: 'track.m4a',
            durationMs: null,
            qualityLabel: null,
            thumbnailPath: null,
          ),
        ]);
      savedFiles = _FakeSavedFiles();
      final WebViewVideoSniffer sniffer = WebViewVideoSniffer();
      final _UnusedStorage storage = _UnusedStorage();
      queue = InProcessDownloadQueue(
        direct: DownloadVideoUseCase(_UnusedDownloader(), storage),
        storage: storage,
      );
      await tester.pumpWidget(
        MaterialApp(
          theme: MatineeTheme.dark(),
          home: BrowserPage(
            detector: sniffer,
            detectUseCase: DetectVideoUseCase(sniffer),
            downloadQueue: queue,
            receiveShareGateway: FakeShareGateway(),
            downloadStore: store,
            savedFiles: savedFiles,
          ),
        ),
      );
      await tester.pumpAndSettle();

      final Text arabicText = tester.widget<Text>(find.text('فيديو عربي جديد'));
      expect(arabicText.textDirection, TextDirection.rtl);
      expect(arabicText.textAlign, TextAlign.right);
      expect(arabicText.style?.fontFamily, 'sans-serif');

      expect(find.byIcon(Icons.movie_outlined), findsOneWidget);
      expect(find.byIcon(Icons.music_note_rounded), findsOneWidget);

      await tearDownVideos(tester);
    },
  );

  testWidgets(
    'Play opens the saved file and shows the spec message when no app can play it',
    (WidgetTester tester) async {
      InAppWebViewPlatform.instance = FakeWebViewPlatform();
      store = _FakeDownloadStore()
        ..rows.add(
          _savedRow(
            'p1',
            title: 'Playable clip',
            position: 1,
            finishedAtMs: 1000,
            fileUri: 'content://media/external/downloads/77',
          ),
        );
      savedFiles = _FakeSavedFiles()..result = OpenFileResult.opened;
      final WebViewVideoSniffer sniffer = WebViewVideoSniffer();
      final _UnusedStorage storage = _UnusedStorage();
      queue = InProcessDownloadQueue(
        direct: DownloadVideoUseCase(_UnusedDownloader(), storage),
        storage: storage,
      );
      await tester.pumpWidget(
        MaterialApp(
          theme: MatineeTheme.dark(),
          home: BrowserPage(
            detector: sniffer,
            detectUseCase: DetectVideoUseCase(sniffer),
            downloadQueue: queue,
            receiveShareGateway: FakeShareGateway(),
            downloadStore: store,
            savedFiles: savedFiles,
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('Play'));
      await tester.pumpAndSettle();
      expect(savedFiles.openedUris, <String>[
        'content://media/external/downloads/77',
      ]);

      savedFiles.result = OpenFileResult.noApp;
      await tester.tap(find.text('Play'));
      await tester.pumpAndSettle();
      expect(
        find.text('No app on this phone can play this file.'),
        findsOneWidget,
      );

      // Other failures show the approved message instead of staying silent.
      ScaffoldMessenger.of(
        tester.element(find.byType(VideosTab)),
      ).removeCurrentSnackBar();
      savedFiles.result = OpenFileResult.failed;
      await tester.tap(find.text('Play'));
      await tester.pumpAndSettle();
      expect(savedFiles.openedUris, hasLength(3));
      expect(
        find.text('No app on this phone can play this file.'),
        findsNothing,
      );
      expect(find.text('Couldn’t open this file.'), findsOneWidget);

      await tearDownVideos(tester);
    },
  );

  testWidgets(
    'Play returning missing turns the newest video missing and promotes the next one',
    (WidgetTester tester) async {
      final _FakeDownloadStore store = _FakeDownloadStore();
      final _FakeSavedFiles savedFiles = _FakeSavedFiles()
        ..result = OpenFileResult.missing;
      store.rows.addAll(<DownloadRecord>[
        _savedRow(
          'new',
          title: 'Newest gone',
          position: 2,
          finishedAtMs: 2000,
          fileUri: 'content://media/external/downloads/2',
        ),
        _savedRow(
          'old',
          title: 'Older still here',
          position: 1,
          finishedAtMs: 1000,
          fileUri: 'content://media/external/downloads/1',
        ),
      ]);
      await tester.pumpWidget(
        MaterialApp(
          theme: MatineeTheme.dark(),
          home: Scaffold(
            body: VideosTab(
              store: store,
              savedFiles: savedFiles,
              onMessage: (_) {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('Play'));
      await tester.pumpAndSettle();

      expect(find.text('File missing'), findsOneWidget);
      final LatestVideoCard hero = tester.widget<LatestVideoCard>(
        find.byType(LatestVideoCard),
      );
      expect(hero.record.id, 'old');
      expect(store.rows, hasLength(2));
    },
  );

  testWidgets(
    'Share button and More menu share the saved file',
    (WidgetTester tester) async {
      final _FakeDownloadStore store = _FakeDownloadStore();
      final _FakeSavedFiles savedFiles = _FakeSavedFiles();
      store.rows.add(
        _savedRow(
          's1',
          title: 'Shareable clip',
          position: 1,
          finishedAtMs: 1000,
          fileUri: 'content://media/external/downloads/10',
        ),
      );
      await tester.pumpWidget(
        MaterialApp(
          theme: MatineeTheme.dark(),
          home: Scaffold(
            body: VideosTab(store: store, savedFiles: savedFiles),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byTooltip('Share'));
      await tester.pumpAndSettle();
      expect(savedFiles.sharedUris, <String>[
        'content://media/external/downloads/10',
      ]);

      await tester.tap(find.byTooltip('More'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Share'));
      await tester.pumpAndSettle();
      expect(savedFiles.sharedUris, hasLength(2));
    },
  );

  testWidgets(
    'Delete asks first, cancels safely, then removes file and row with no Undo',
    (WidgetTester tester) async {
      final _FakeDownloadStore store = _FakeDownloadStore();
      final _FakeSavedFiles savedFiles = _FakeSavedFiles();
      final List<String> messages = <String>[];
      store.rows.add(
        _savedRow(
          'd1',
          title: 'Clip to delete',
          position: 1,
          finishedAtMs: 1000,
          fileUri: 'content://media/external/downloads/20',
        ),
      );
      await tester.pumpWidget(
        MaterialApp(
          theme: MatineeTheme.dark(),
          home: Scaffold(
            body: VideosTab(
              store: store,
              savedFiles: savedFiles,
              onMessage: messages.add,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byTooltip('More'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Delete'));
      await tester.pumpAndSettle();

      expect(find.text('Delete this video?'), findsOneWidget);
      expect(
        find.text('“Clip to delete” will be deleted from your phone. '
            'This can’t be undone.'),
        findsOneWidget,
      );

      await tester.tap(find.text('Keep it'));
      await tester.pumpAndSettle();
      expect(savedFiles.deletedUris, isEmpty);
      expect(store.rows, hasLength(1));

      await tester.tap(find.byTooltip('More'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Delete'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, 'Delete'));
      await tester.pumpAndSettle();

      expect(savedFiles.deletedUris, <String>[
        'content://media/external/downloads/20',
      ]);
      expect(store.rows, isEmpty);
      expect(messages, <String>['Video deleted']);
      expect(find.text('Undo'), findsNothing);
    },
  );

  testWidgets(
    'Delete returning notDeleted is not reported as success and keeps row',
    (WidgetTester tester) async {
      final _FakeDownloadStore store = _FakeDownloadStore();
      final _FakeSavedFiles savedFiles = _FakeSavedFiles()
        ..deleteResult = DeleteFileResult.notDeleted;
      final List<String> messages = <String>[];
      store.rows.add(
        _savedRow(
          'd2',
          title: 'Protected clip',
          position: 1,
          finishedAtMs: 1000,
          fileUri: 'content://media/external/downloads/21',
        ),
      );
      await tester.pumpWidget(
        MaterialApp(
          theme: MatineeTheme.dark(),
          home: Scaffold(
            body: VideosTab(
              store: store,
              savedFiles: savedFiles,
              onMessage: messages.add,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byTooltip('More'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Delete'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, 'Delete'));
      await tester.pumpAndSettle();

      expect(store.rows, hasLength(1));
      expect(messages, isNot(contains('Video deleted')));
      expect(messages, contains('Couldn’t delete this file.'));
    },
  );

  testWidgets(
    'missing file shows File missing, offers Download again or Remove from list, and unknown is not missing',
    (WidgetTester tester) async {
      final _FakeDownloadStore store = _FakeDownloadStore();
      final _FakeSavedFiles savedFiles = _FakeSavedFiles()
        ..checks = <String, SavedFileCheck>{
          'content://media/external/downloads/100': SavedFileCheck.missing,
          'content://media/external/downloads/101': SavedFileCheck.unknown,
        };
      DownloadRecord? redownloaded;
      store.rows.addAll(<DownloadRecord>[
        _savedRow(
          'm1',
          title: 'Missing newest',
          position: 2,
          finishedAtMs: 2000,
          fileUri: 'content://media/external/downloads/100',
        ),
        _savedRow(
          'u1',
          title: 'Uncheckable older',
          position: 1,
          finishedAtMs: 1000,
          fileUri: 'content://media/external/downloads/101',
        ),
      ]);
      await tester.pumpWidget(
        MaterialApp(
          theme: MatineeTheme.dark(),
          home: Scaffold(
            body: VideosTab(
              store: store,
              savedFiles: savedFiles,
              onDownloadAgain: (DownloadRecord r) => redownloaded = r,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Unknown is NOT treated as missing, so it is promoted to hero.
      final LatestVideoCard hero = tester.widget<LatestVideoCard>(
        find.byType(LatestVideoCard),
      );
      expect(hero.record.id, 'u1');
      expect(find.text('File missing'), findsOneWidget);
      expect(store.rows, hasLength(2));

      await tester.tap(find.text('File missing'));
      await tester.pumpAndSettle();
      expect(find.text('Download again'), findsOneWidget);
      expect(find.text('Remove from list'), findsOneWidget);

      await tester.tap(find.text('Download again'));
      await tester.pumpAndSettle();
      expect(redownloaded?.id, 'm1');
      expect(store.rows, hasLength(2));

      await tester.tap(find.text('File missing'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Remove from list'));
      await tester.pumpAndSettle();
      expect(store.rows.map((DownloadRecord r) => r.id), <String>['u1']);
      expect(savedFiles.deletedUris, isEmpty);
    },
  );

  testWidgets(
    'checkAll does not block Home and persists renamed file metadata',
    (WidgetTester tester) async {
      final _FakeDownloadStore store = _FakeDownloadStore();
      final Completer<Map<String, SavedFileCheck>> completer =
          Completer<Map<String, SavedFileCheck>>();
      final _FakeSavedFiles savedFiles = _FakeSavedFiles()
        ..pendingCheck = completer;
      store.rows.add(
        _savedRow(
          'r1',
          title: 'Renamed clip',
          position: 1,
          finishedAtMs: 1000,
          fileUri: 'content://media/external/downloads/50',
        ),
      );
      await tester.pumpWidget(
        MaterialApp(
          theme: MatineeTheme.dark(),
          home: Scaffold(
            body: VideosTab(store: store, savedFiles: savedFiles),
          ),
        ),
      );
      await tester.pump();
      await tester.pump();

      // Home renders immediately before checkAll completes.
      expect(find.text('Renamed clip'), findsOneWidget);
      expect(find.text('File missing'), findsNothing);

      completer.complete(<String, SavedFileCheck>{
        'content://media/external/downloads/50': const SavedFileCheck(
          status: SavedFileStatus.exists,
          fileName: 'new_name.mp4',
          sizeBytes: 9876,
        ),
      });
      await tester.pumpAndSettle();

      expect(store.transitions, hasLength(1));
      expect(store.transitions.single.jobId, 'r1');
      // The row stays saved; only what Android reports is written.
      expect(store.transitions.single.from, DownloadState.saved);
      expect(store.transitions.single.to, DownloadState.saved);
      expect(store.transitions.single.fileName, 'new_name.mp4');
      expect(store.transitions.single.sizeBytes, 9876);
    },
  );

  testWidgets(
    'refreshes saved list when app resumes after a background download finished',
    (WidgetTester tester) async {
      await pumpVideos(tester);
      expect(find.text('Save your first video.'), findsOneWidget);

      store.rows.add(
        _savedRow(
          'bg-1',
          title: 'Finished while closed',
          position: 1,
          finishedAtMs: 5000,
          durationMs: 120000,
          qualityLabel: '720p',
        ),
      );
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();

      expect(find.text('Save your first video.'), findsNothing);
      expect(find.text('Finished while closed'), findsOneWidget);
      expect(find.text('Latest'), findsOneWidget);
      expect(find.text('2:00 · Good'), findsOneWidget);

      await tearDownVideos(tester);
    },
  );
}
