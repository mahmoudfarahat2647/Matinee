import 'dart:async';
import 'dart:io';

import 'package:downloader/domain/download_job.dart';
import 'package:downloader/domain/download_record.dart';
import 'package:downloader/domain/download_request.dart';
import 'package:downloader/domain/download_snapshot.dart';
import 'package:downloader/domain/i_download_queue.dart';
import 'package:downloader/presentation/downloads/download_controller.dart';
import 'package:downloader/presentation/theme/matinee_theme.dart';
import 'package:downloader/presentation/videos/videos_tab.dart';
import 'package:downloader/presentation/videos/videos_tab_widgets.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/in_process_download_queue.dart';

/// Queue whose events the test sends itself.
class _ManualQueue implements IDownloadQueue {
  final StreamController<DownloadSnapshot> events =
      StreamController<DownloadSnapshot>.broadcast(sync: true);
  final List<String> cancelled = <String>[];

  @override
  Stream<DownloadSnapshot> get snapshots => events.stream;

  @override
  Future<void> enqueue(DownloadJob job) async {}

  @override
  Future<void> cancel(String jobId) async => cancelled.add(jobId);

  @override
  Future<void> resumeUnfinished() async {}

  @override
  Future<List<DownloadRecord>> takeUnseenFailures() async =>
      <DownloadRecord>[];
}

/// Store whose reads can be answered late, each with the rows of its start.
class _SlowStore extends MemoryDownloadStore {
  bool holdReads = false;
  final List<Completer<void>> held = <Completer<void>>[];

  @override
  Future<List<DownloadRecord>> listByState(Set<DownloadState> states) async {
    final List<DownloadRecord> found = await super.listByState(states);
    if (holdReads) {
      final Completer<void> gate = Completer<void>();
      held.add(gate);
      await gate.future;
    }
    return found;
  }

  void put(
    String id,
    DownloadState state, {
    String? title,
    int position = 1,
    int? finishedAtMs,
    int? durationMs,
    String? qualityLabel,
    String? thumbnailPath,
    double? progress,
  }) => rows[id] = DownloadRecord(
    id: id,
    state: state,
    position: position,
    title: title ?? 'Title $id',
    job: DirectDownloadJob(
      id: id,
      request: DownloadRequest(
        url: 'https://example.com/$id.mp4',
        suggestedFileName: '$id.mp4',
        detectedAt: DateTime(2026),
      ),
    ),
    fileUri: 'content://media/external/downloads/$position',
    fileName: '$id.mp4',
    finishedAtMs: finishedAtMs,
    durationMs: durationMs,
    qualityLabel: qualityLabel,
    thumbnailPath: thumbnailPath,
    progress: progress,
  );
}

DownloadSnapshot _snapshot(
  String id,
  DownloadPhase phase, {
  double? progress,
  int waiting = 0,
}) => DownloadSnapshot(
  jobId: id,
  name: 'Title $id',
  phase: phase,
  progress: progress,
  waiting: waiting,
);

void main() {
  late _ManualQueue queue;
  late _SlowStore store;
  late DownloadController controller;

  setUp(() {
    queue = _ManualQueue();
    store = _SlowStore();
  });

  Future<void> pumpTab(
    WidgetTester tester, {
    Size size = const Size(412, 915),
    double textScale = 1,
    ThemeData? theme,
    bool settle = true,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    // Made here, so that its futures belong to the test's own clock.
    controller = DownloadController(
      queue,
      onMessage: (_) {},
      onRetryOffer: (_, _) {},
      onWebPageDetected: (_, _) => false,
    )..start();
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      MaterialApp(
        theme: theme ?? MatineeTheme.dark(),
        builder: (BuildContext context, Widget? child) => MediaQuery(
          data: MediaQuery.of(
            context,
          ).copyWith(textScaler: TextScaler.linear(textScale)),
          child: child!,
        ),
        home: Scaffold(
          body: VideosTab(downloads: controller, store: store),
        ),
      ),
    );
    if (settle) await tester.pumpAndSettle();
  }

  group('VideosTab order', () {
    testWidgets('the large picture is above the downloads, the wall below', (
      WidgetTester tester,
    ) async {
      store
        ..put('new', DownloadState.saved, position: 2, finishedAtMs: 2)
        ..put('old', DownloadState.saved, finishedAtMs: 1)
        ..put('run', DownloadState.running, position: 3)
        ..put('wait', DownloadState.waiting, position: 4);
      await pumpTab(tester);

      double top(Type type) => tester.getTopLeft(find.byType(type)).dy;
      expect(top(LatestVideoCard), lessThan(top(ActiveDownloadCard)));
      expect(top(ActiveDownloadCard), lessThan(top(WaitingDownloadsSection)));
      expect(top(WaitingDownloadsSection), lessThan(top(SavedVideoTile)));
    });
  });

  group('VideosTab reads', () {
    testWidgets('the poster does not flash before the videos are read', (
      WidgetTester tester,
    ) async {
      store
        ..put('a', DownloadState.saved, finishedAtMs: 1)
        ..holdReads = true;
      await pumpTab(tester, settle: false);
      await tester.pump();
      expect(find.text('Save your first video.'), findsNothing);

      store.held.removeAt(0).complete();
      store.holdReads = false;
      await tester.pumpAndSettle();
      expect(find.text('Save your first video.'), findsNothing);
      expect(find.byType(LatestVideoCard), findsOneWidget);
    });

    testWidgets('a late answer does not bring a cancelled download back', (
      WidgetTester tester,
    ) async {
      store
        ..put('run', DownloadState.running, progress: 0.1)
        ..put('w1', DownloadState.waiting, position: 2)
        ..put('w2', DownloadState.waiting, position: 3);
      await pumpTab(tester);
      queue.events.add(
        _snapshot('run', DownloadPhase.downloading, progress: 0.1, waiting: 2),
      );
      await tester.pump();

      store.holdReads = true;
      queue.events.add(_snapshot('w1', DownloadPhase.cancelled));
      await tester.pump();
      store.rows.remove('w1');
      queue.events.add(
        _snapshot('run', DownloadPhase.downloading, progress: 0.1, waiting: 1),
      );
      await tester.pump();

      expect(store.held.length, greaterThan(1));
      for (final Completer<void> read in store.held.reversed) {
        read.complete();
        await tester.pump();
      }
      expect(find.text('1 more waiting'), findsOneWidget);
    });

    testWidgets('an ended download leaves no second card and no poster', (
      WidgetTester tester,
    ) async {
      store.put('a', DownloadState.running, progress: 0);
      await pumpTab(tester);
      queue.events.add(_snapshot('a', DownloadPhase.saving));
      await tester.pump();
      expect(find.text('Saving to your phone…'), findsOneWidget);

      store
        ..put('a', DownloadState.saved, finishedAtMs: 1)
        ..holdReads = true;
      queue.events.add(_snapshot('a', DownloadPhase.done));
      await tester.pump();
      // Not back to the stored percentage with a Cancel that does nothing.
      expect(find.byTooltip('Cancel download'), findsNothing);
      expect(find.text('Save your first video.'), findsNothing);

      for (final Completer<void> read in store.held) {
        read.complete();
      }
      await tester.pump();
      await tester.pump();
      expect(find.byType(ActiveDownloadCard), findsNothing);
      expect(find.text('Just saved'), findsOneWidget);
    });

    testWidgets('a waiting download that starts is shown once', (
      WidgetTester tester,
    ) async {
      store
        ..put('a', DownloadState.running)
        ..put('b', DownloadState.waiting, position: 2);
      await pumpTab(tester);
      queue.events.add(
        _snapshot('a', DownloadPhase.downloading, progress: 0.9, waiting: 1),
      );
      await tester.pump();

      store
        ..put('a', DownloadState.saved, finishedAtMs: 1)
        ..put('b', DownloadState.running, position: 2);
      queue.events
        ..add(_snapshot('a', DownloadPhase.done))
        ..add(_snapshot('b', DownloadPhase.downloading, progress: 0));
      await tester.pump();
      await tester.pump();

      expect(find.text('Title b'), findsOneWidget);
      expect(find.text('Title a'), findsOneWidget);
      expect(find.byType(ActiveDownloadCard), findsOneWidget);
      expect(find.byType(WaitingDownloadsSection), findsNothing);
    });

    testWidgets('a picture made late still appears', (
      WidgetTester tester,
    ) async {
      store.put('a', DownloadState.running);
      await pumpTab(tester);
      store.put('a', DownloadState.saved, finishedAtMs: 1);
      queue.events.add(_snapshot('a', DownloadPhase.done));
      await tester.pump();
      // The site's picture may take 10 s before a frame is tried instead.
      for (int second = 0; second < 20; second++) {
        await tester.pump(const Duration(seconds: 1));
      }
      store.put(
        'a',
        DownloadState.saved,
        finishedAtMs: 1,
        thumbnailPath: '/late.jpg',
      );
      for (int second = 0; second < 25; second++) {
        await tester.pump(const Duration(seconds: 1));
      }
      final LatestVideoCard card = tester.widget(find.byType(LatestVideoCard));
      expect(card.record.thumbnailPath, '/late.jpg');
    });

    testWidgets(
      'a picture still being made when the app opens appears by itself',
      (WidgetTester tester) async {
        final int now = DateTime.now().millisecondsSinceEpoch;
        store.put('a', DownloadState.saved, finishedAtMs: now);
        await pumpTab(tester);
        store.put(
          'a',
          DownloadState.saved,
          finishedAtMs: now,
          thumbnailPath: '/late.jpg',
        );
        for (int second = 0; second < 5; second++) {
          await tester.pump(const Duration(seconds: 1));
        }
        final LatestVideoCard card = tester.widget(
          find.byType(LatestVideoCard),
        );
        expect(card.record.thumbnailPath, '/late.jpg');
      },
    );

    testWidgets('progress does not rebuild the saved videos', (
      WidgetTester tester,
    ) async {
      store
        ..put('a', DownloadState.saved, finishedAtMs: 1)
        ..put('b', DownloadState.saved, position: 2, finishedAtMs: 2);
      await pumpTab(tester);
      queue.events.add(
        _snapshot('run', DownloadPhase.downloading, progress: 0.1),
      );
      await tester.pumpAndSettle();
      final Widget tile = tester.widget(find.byType(SavedVideoTile));

      queue.events.add(
        _snapshot('run', DownloadPhase.downloading, progress: 0.2),
      );
      await tester.pump();
      expect(find.text('20%'), findsOneWidget);
      expect(tester.widget(find.byType(SavedVideoTile)), same(tile));
    });
  });

  group('VideosTab layout', () {
    const String longTitle =
        'A very long title that goes on and on until nobody can read all of it';
    const String arabicTitle =
        'عنوان طويل جدا لفيديو بيشرح حاجات كتير ومحتاج أكتر من سطرين عشان يبان';

    for (final (Size size, double scale) in <(Size, double)>[
      (const Size(320, 640), 1),
      (const Size(320, 640), 2),
      (const Size(412, 915), 1.3),
    ]) {
      testWidgets(
        'nothing overlaps at ${size.width.toInt()} dp and font x$scale',
        (WidgetTester tester) async {
          store
            ..put(
              'hero',
              DownloadState.saved,
              title: arabicTitle,
              position: 3,
              finishedAtMs: 3,
              durationMs: 3725000,
              qualityLabel: '1440p60',
            )
            ..put(
              'tile',
              DownloadState.saved,
              title: longTitle,
              position: 2,
              finishedAtMs: 2,
              durationMs: 3725000,
              qualityLabel: 'Original quality from the site',
            );
          await pumpTab(tester, size: size, textScale: scale);
          expect(tester.takeException(), isNull);

          final Rect hero = tester.getRect(find.byType(LatestVideoCard));
          final Rect latest = tester.getRect(find.text('Latest'));
          final Rect meta = tester.getRect(find.textContaining('1:02:05 ·'));
          expect(hero.contains(latest.topLeft), isTrue);
          expect(meta.top, greaterThanOrEqualTo(latest.bottom));

          await tester.scrollUntilVisible(find.byType(SavedVideoTile), 100);
          await tester.pumpAndSettle();
          Finder inTile(Finder finder) => find.descendant(
            of: find.byType(SavedVideoTile),
            matching: finder,
          );
          final Rect quality = tester.getRect(
            inTile(find.textContaining('Original')),
          );
          final Rect duration = tester.getRect(inTile(find.text('1:02:05')));
          final Rect title = tester.getRect(inTile(find.text(longTitle)));
          final Rect tile = tester.getRect(find.byType(SavedVideoTile));
          expect(quality.overlaps(duration), isFalse);
          expect(title.overlaps(quality), isFalse);
          expect(title.overlaps(duration), isFalse);
          expect(quality.left, greaterThanOrEqualTo(tile.left));
          expect(quality.right, lessThanOrEqualTo(tile.right));
          expect(duration.right, lessThanOrEqualTo(tile.right));
        },
      );
    }

    testWidgets('a missing picture file shows the icon in both themes', (
      WidgetTester tester,
    ) async {
      store.put(
        'a',
        DownloadState.saved,
        finishedAtMs: 1,
        thumbnailPath: '${Directory.systemTemp.path}/no_such_picture.jpg',
      );
      for (final ThemeData theme in <ThemeData>[
        MatineeTheme.dark(),
        MatineeTheme.light(),
      ]) {
        await pumpTab(tester, theme: theme, settle: false);
        for (int i = 0; i < 5; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 20)),
          );
          await tester.pump();
        }
        expect(find.byIcon(Icons.movie_outlined), findsOneWidget);
        expect(tester.takeException(), isNull);
      }
    });
  });

  group('VideoTitleText', () {
    Future<TextStyle> resolvedStyle(WidgetTester tester, String text) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: MatineeTheme.dark(),
          home: Material(
            child: Builder(
              builder: (BuildContext context) => VideoTitleText(
                text,
                style: Theme.of(context).textTheme.titleLarge,
              ),
            ),
          ),
        ),
      );
      final RenderParagraph paragraph = tester.renderObject(find.text(text));
      return paragraph.text.style!;
    }

    testWidgets('Arabic is really drawn with the phone font', (
      WidgetTester tester,
    ) async {
      final TextStyle style = await resolvedStyle(tester, 'فيديو عربي');
      expect(style.fontFamily, 'sans-serif');
      // Spaced letters would come apart.
      expect(style.letterSpacing ?? 0, 0);
    });

    testWidgets('an English title with one Arabic word stays left to right', (
      WidgetTester tester,
    ) async {
      const String title = 'How to say مرحبا in Arabic';
      final TextStyle style = await resolvedStyle(tester, title);
      expect(style.fontFamily, MatineeTheme.displayFont);
      expect(
        tester.widget<Text>(find.text(title)).textDirection,
        TextDirection.ltr,
      );
    });
  });
}
