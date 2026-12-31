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
import 'package:downloader/presentation/videos/videos_tab.dart';
import 'package:downloader/presentation/videos/videos_tab_widgets.dart';
import 'package:flutter/material.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fake_browser.dart';
import 'support/in_process_download_queue.dart';

class _FakeDownloadStore implements IDownloadStore {
  final List<DownloadRecord> rows = <DownloadRecord>[];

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
  }) async => true;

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
  }) async => true;

  @override
  Future<bool> updateProgress({
    required String jobId,
    required double progress,
  }) async => true;
}

class _FakeSavedFiles implements ISavedFiles {
  OpenFileResult result = OpenFileResult.opened;
  final List<String> openedUris = <String>[];

  @override
  Future<OpenFileResult> open(
    String uri, {
    String? fileName,
    String? mimeType,
  }) async {
    openedUris.add(uri);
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

      // A missing file, for example, is not for lack of an app.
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

      await tearDownVideos(tester);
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
