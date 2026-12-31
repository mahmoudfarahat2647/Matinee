import 'dart:async';

import 'package:downloader/domain/download_job.dart';
import 'package:downloader/domain/download_record.dart';
import 'package:downloader/domain/download_request.dart';
import 'package:downloader/domain/download_snapshot.dart';
import 'package:downloader/domain/download_video_use_case.dart';
import 'package:downloader/domain/download_worker.dart';
import 'package:downloader/domain/i_file_downloader.dart';
import 'package:downloader/domain/i_media_downloader.dart';
import 'package:downloader/domain/i_media_extractor.dart';
import 'package:downloader/domain/i_storage_gateway.dart';
import 'package:downloader/domain/media_info.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/in_process_download_queue.dart';

/// Direct downloader that waits for the test.
class _FakeDirect implements IFileDownloader {
  final List<String> started = <String>[];
  late void Function(double) report;
  late void Function(String) complete;
  late void Function(String) fail;

  @override
  Future<void> download(
    DownloadRequest request, {
    required void Function(double progress) onProgress,
    required void Function(String tempPath) onComplete,
    required void Function(String error) onError,
  }) {
    started.add(request.url);
    final Completer<void> done = Completer<void>();
    report = onProgress;
    complete = (String path) {
      onComplete(path);
      done.complete();
    };
    fail = (String error) {
      onError(error);
      done.complete();
    };
    return done.future;
  }

  @override
  void cancel() => fail('Download cancelled');
}

/// yt-dlp double that ends only when the test says so, even after a cancel.
class _SlowToStop implements IMediaDownloader {
  final Completer<String> stopped = Completer<String>();
  final List<String> discarded = <String>[];

  @override
  Future<String> download(
    MediaDownloadJob job, {
    required void Function(MediaProgress progress) onProgress,
  }) => stopped.future;

  @override
  void cancel() {}

  @override
  Future<void> discard(MediaDownloadJob job) async => discarded.add(job.id);
}

class _FakeStorage implements IStorageGateway {
  final List<String> saved = <String>[];
  Completer<void>? gate;
  Object? error;
  SavedFile Function(String tempFilePath, String fileName)? result;

  @override
  Future<SavedFile> saveToDownloads(
    String tempFilePath,
    String fileName,
  ) async {
    await gate?.future;
    final Object? failure = error;
    if (failure != null) throw failure;
    saved.add('$tempFilePath -> $fileName');
    return result?.call(tempFilePath, fileName) ??
        SavedFile(
          uri: '/Download/$fileName',
          fileName: fileName,
          sizeBytes: 1024,
        );
  }
}

/// What SQLite answers through sqflite when the phone is full.
final Exception _diskFull = Exception(
  'DatabaseException(database or disk is full (code 13 SQLITE_FULL)) '
  "sql 'INSERT INTO downloads'",
);

/// Store that can hold a call open to test races, or refuse to write.
class _GatedStore extends MemoryDownloadStore {
  Completer<void>? addGate;
  Completer<void>? transitionGate;

  /// Thrown by [addWaiting] while set.
  Object? addError;

  /// How many of the next changes to each state throw [_diskFull].
  final Map<DownloadState, int> failing = <DownloadState, int>{};

  void _maybeFail(DownloadState to) {
    final int left = failing[to] ?? 0;
    if (left == 0) return;
    failing[to] = left - 1;
    throw _diskFull;
  }

  @override
  Future<bool> addWaiting(
    DownloadJob job, {
    String? pageUrl,
    String? videoKey,
    String? thumbnailPath,
    int? durationMs,
    String? qualityLabel,
  }) async {
    await addGate?.future;
    final Object? error = addError;
    if (error != null) throw error;
    return super.addWaiting(
      job,
      pageUrl: pageUrl,
      videoKey: videoKey,
      thumbnailPath: thumbnailPath,
      durationMs: durationMs,
      qualityLabel: qualityLabel,
    );
  }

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
    if (to == DownloadState.running) await transitionGate?.future;
    _maybeFail(to);
    return super.transition(
      jobId: jobId,
      from: from,
      to: to,
      progress: progress,
      failureReason: failureReason,
      failureUnseen: failureUnseen,
      thumbnailPath: thumbnailPath,
      fileUri: fileUri,
      fileName: fileName,
      sizeBytes: sizeBytes,
      finishedAtMs: finishedAtMs,
    );
  }
}

void main() {
  late _FakeDirect direct;
  late FakeMediaDownloader media;
  late _FakeStorage storage;
  late MemoryDownloadStore store;
  late List<DownloadSnapshot> seen;
  late int idles;
  late DownloadWorker worker;

  DownloadJob file(String id) => DirectDownloadJob(
    id: id,
    request: DownloadRequest(
      url: 'https://cdn.example.com/$id.mp4',
      suggestedFileName: '$id.mp4',
      detectedAt: DateTime(2026),
    ),
  );

  DownloadJob video(String id) => MediaDownloadJob(
    id: id,
    title: 'clip/$id',
    pageUrl: 'https://p.example.com/$id',
    infoFilePath: '/c/$id.json',
    formatSelector: 'b',
    kind: MediaOptionKind.video,
  );

  DownloadWorker workerOn(MemoryDownloadStore other) => DownloadWorker(
    direct: DownloadVideoUseCase(direct, storage),
    media: media,
    storage: storage,
    store: other,
    onSnapshot: seen.add,
    onIdle: () => idles++,
  );

  List<String> phases() => seen
      .map((DownloadSnapshot s) => '${s.jobId}:${s.phase.name}')
      .toList();

  setUp(() {
    direct = _FakeDirect();
    media = FakeMediaDownloader();
    storage = _FakeStorage();
    store = MemoryDownloadStore();
    seen = <DownloadSnapshot>[];
    idles = 0;
    worker = DownloadWorker(
      direct: DownloadVideoUseCase(direct, storage),
      media: media,
      storage: storage,
      store: store,
      onSnapshot: seen.add,
      onIdle: () => idles++,
    );
  });

  test('jobs run one at a time in order', () async {
    await worker.add(file('a'));
    await worker.add(video('b'));
    await pumpEventQueue();
    expect(direct.started, hasLength(1));
    expect(media.started, isEmpty);

    direct.complete('/tmp/a');
    await pumpEventQueue();
    expect(media.started.single.id, 'b');
    media.answer.complete('/tmp/b/media.webm');
    await pumpEventQueue();

    expect(storage.saved, <String>[
      '/tmp/a -> a.mp4',
      '/tmp/b/media.webm -> clip_b.webm',
    ]);
    expect(media.discarded, <String>['b']);
    expect(phases(), <String>[
      'a:downloading', 'a:downloading', 'a:saving', 'a:done', //
      'b:downloading', 'b:saving', 'b:done',
    ]);
    expect(seen.last.message, '/Download/clip_b.webm');
  });

  test('a waiting job is counted on the running one', () async {
    await worker.add(file('a'));
    await pumpEventQueue();
    expect(seen.last.waiting, 0);
    await worker.add(file('b'));
    expect(seen.last.jobId, 'a');
    expect(seen.last.waiting, 1);
  });

  test('cancelling a waiting job never starts it or brings it back', () async {
    await worker.add(file('a'));
    await worker.add(file('b'));
    await pumpEventQueue();
    worker.cancel('b');
    expect(seen.last.jobId, 'a');
    expect(seen.last.waiting, 0);
    direct.complete('/tmp/a');
    await pumpEventQueue();
    expect(direct.started, hasLength(1));
    expect(idles, 1);
    expect(await store.get('b'), isNull);

    final DownloadWorker restarted = DownloadWorker(
      direct: DownloadVideoUseCase(direct, storage),
      media: media,
      storage: storage,
      store: store,
      onSnapshot: seen.add,
      onIdle: () => idles++,
    );
    expect(await restarted.recover(), 0);
    await pumpEventQueue();
    expect(direct.started, hasLength(1));
  });

  test('cancelling the running job deletes it and starts the next', () async {
    await worker.add(video('a'));
    await worker.add(file('b'));
    await pumpEventQueue();
    worker.cancel('a');
    await pumpEventQueue();
    expect(phases(), containsAllInOrder(<String>['a:cancelled', 'b:downloading']));
    expect(await store.get('a'), isNull);

    worker.cancel('b');
    await pumpEventQueue();
    expect(phases().last, 'b:cancelled');
    expect(await store.get('b'), isNull);
    expect(idles, 1);
  });

  test('cancel while addWaiting is pending never starts the job', () async {
    final _GatedStore gated = _GatedStore()..addGate = Completer<void>();
    worker = DownloadWorker(
      direct: DownloadVideoUseCase(direct, storage),
      media: media,
      storage: storage,
      store: gated,
      onSnapshot: seen.add,
      onIdle: () => idles++,
    );
    final Future<void> adding = worker.add(file('a'));
    worker.cancel('a');
    gated.addGate!.complete();
    await adding;
    await pumpEventQueue();
    expect(direct.started, isEmpty);
    expect(await gated.get('a'), isNull);
    expect(phases(), <String>['a:cancelled']);
    expect(idles, 1);
  });

  test('a cancelled waiting job is reported once its row is gone', () async {
    final List<bool> rowGone = <bool>[];
    worker = DownloadWorker(
      direct: DownloadVideoUseCase(direct, storage),
      media: media,
      storage: storage,
      store: store,
      onSnapshot: (DownloadSnapshot snapshot) {
        seen.add(snapshot);
        if (snapshot.phase != DownloadPhase.cancelled) return;
        rowGone.add(!store.rows.containsKey(snapshot.jobId));
      },
      onIdle: () => idles++,
    );
    await worker.add(file('a'));
    await worker.add(file('b'));
    await pumpEventQueue();
    worker.cancel('b');
    await pumpEventQueue();
    expect(rowGone, <bool>[true]);
    // The notification shows the last report.
    expect(seen.last.jobId, 'a');
    expect(seen.last.phase, DownloadPhase.downloading);
  });

  test('cancelling a waiting media job discards its files', () async {
    await worker.add(file('first'));
    await worker.add(video('second'));
    await pumpEventQueue();
    worker.cancel('second');
    await pumpEventQueue();
    expect(media.discarded, <String>['second']);
    expect(await store.get('second'), isNull);
  });

  test('idle waits for a job that is still being stored', () async {
    final _GatedStore gated = _GatedStore()..addGate = Completer<void>();
    worker = workerOn(gated);
    final Future<void> first = worker.add(file('a'));
    worker.cancel('a');
    unawaited(worker.add(file('b')));
    gated.addGate!.complete();
    await first;
    expect(idles, 0);
    await pumpEventQueue();
    expect(direct.started, <String>['https://cdn.example.com/b.mp4']);
    direct.complete('/tmp/b');
    await pumpEventQueue();
    expect(idles, 1);
  });

  test('a cancelled running job is forgotten before it has stopped', () async {
    final _SlowToStop slow = _SlowToStop();
    worker = DownloadWorker(
      direct: DownloadVideoUseCase(direct, storage),
      media: slow,
      storage: storage,
      store: store,
      onSnapshot: seen.add,
      onIdle: () => idles++,
    );
    await worker.add(video('a'));
    await pumpEventQueue();
    worker.cancel('a');
    await pumpEventQueue();
    // The app could end here, before yt-dlp does.
    expect(phases(), isNot(contains('a:cancelled')));
    expect(await store.get('a'), isNull);

    slow.stopped.completeError(
      const MediaExtractionException(MediaFailure.cancelled),
    );
    await pumpEventQueue();
    expect(phases().last, 'a:cancelled');
    expect(idles, 1);
  });

  test('a job cancelled as yt-dlp finishes is not saved', () async {
    final _SlowToStop slow = _SlowToStop();
    worker = DownloadWorker(
      direct: DownloadVideoUseCase(direct, storage),
      media: slow,
      storage: storage,
      store: store,
      onSnapshot: seen.add,
      onIdle: () => idles++,
    );
    await worker.add(video('a'));
    await pumpEventQueue();
    slow.stopped.complete('/tmp/a/media.mp4');
    worker.cancel('a');
    await pumpEventQueue();
    expect(storage.saved, isEmpty);
    expect(slow.discarded, <String>['a']);
    expect(phases().last, 'a:cancelled');
    expect(await store.get('a'), isNull);
  });

  test('a cancel that comes after the end does not stop the retry', () async {
    await worker.add(file('a'));
    await worker.add(video('b'));
    await pumpEventQueue();
    direct.fail('broken');
    await pumpEventQueue();
    worker.cancel('a');

    await worker.add(file('a'));
    media.answer.complete('/tmp/b/media.mp4');
    await pumpEventQueue();
    expect(direct.started, hasLength(2));
    expect(phases(), isNot(contains('a:cancelled')));
  });

  group('when the store cannot write', () {
    late _GatedStore gated;

    setUp(() {
      gated = _GatedStore();
      worker = workerOn(gated);
    });

    test('a job that cannot be stored fails and can be retried', () async {
      gated.addError = _diskFull;
      await worker.add(file('a'));
      await pumpEventQueue();
      expect(direct.started, isEmpty);
      expect(seen.single.phase, DownloadPhase.failed);
      expect(seen.single.message, 'Your phone is out of space.');
      expect(seen.single.job!.id, 'a');
      expect(idles, 1);

      gated.addError = null;
      await worker.add(seen.single.job!);
      await pumpEventQueue();
      expect(direct.started, hasLength(1));
    });

    test('other store errors hide the SQL, which holds the link', () async {
      gated.addError = Exception(
        "DatabaseException(disk I/O error) sql 'INSERT' args [https://x]",
      );
      await worker.add(file('a'));
      expect(
        seen.single.message,
        'The download could not be stored on this phone.',
      );
    });

    test('a cancelled job that cannot be stored is only cancelled', () async {
      gated
        ..addGate = Completer<void>()
        ..addError = _diskFull;
      final Future<void> adding = worker.add(file('a'));
      worker.cancel('a');
      gated.addGate!.complete();
      await adding;
      expect(phases(), <String>['a:cancelled']);
      expect(idles, 1);
    });

    test('a job whose start cannot be stored fails, the next runs', () async {
      gated.failing[DownloadState.running] = 1;
      await worker.add(file('a'));
      await worker.add(file('b'));
      await pumpEventQueue();
      expect(phases().first, 'a:failed');
      expect(seen.first.job!.id, 'a');
      expect((await gated.get('a'))!.state, DownloadState.failed);
      expect(direct.started, <String>['https://cdn.example.com/b.mp4']);
      direct.complete('/tmp/b');
      await pumpEventQueue();
      expect(idles, 1);
    });

    test('a saved file is stored as saved at a later try', () async {
      gated.failing[DownloadState.saved] = 1;
      await worker.add(file('a'));
      await pumpEventQueue();
      direct.complete('/tmp/a');
      await Future<void>.delayed(const Duration(seconds: 1));
      expect((await gated.get('a'))!.state, DownloadState.saved);
      expect(phases().last, 'a:done');
      expect(idles, 1);
    });

    test('retry works when the failure itself was not stored', () async {
      gated.failing[DownloadState.failed] = 100;
      await worker.add(file('a'));
      await pumpEventQueue();
      direct.fail('broken');
      await Future<void>.delayed(const Duration(seconds: 2));
      expect(phases().last, 'a:failed');
      expect((await gated.get('a'))!.state, DownloadState.running);

      await worker.add(file('a'));
      await pumpEventQueue();
      expect(direct.started, hasLength(2));
      direct.complete('/tmp/a');
      await pumpEventQueue();
      expect((await gated.get('a'))!.state, DownloadState.saved);
    });
  });

  test('a job added twice at once can still be cancelled', () async {
    final _GatedStore gated = _GatedStore()..addGate = Completer<void>();
    worker = workerOn(gated);
    final Future<void> first = worker.add(file('a'));
    final Future<void> second = worker.add(file('a'));
    worker.cancel('a');
    gated.addGate!.complete();
    await Future.wait(<Future<void>>[first, second]);
    await pumpEventQueue();
    expect(direct.started, isEmpty);
    expect(await gated.get('a'), isNull);
    expect(idles, greaterThan(0));
  });

  test('adding a queued job again changes nothing', () async {
    await worker.add(file('a'));
    await pumpEventQueue();
    await worker.add(file('a'));
    await pumpEventQueue();
    expect((await store.get('a'))!.state, DownloadState.running);
    direct.complete('/tmp/a');
    await pumpEventQueue();
    expect(direct.started, hasLength(1));
    expect(phases(), isNot(contains('a:failed')));
    expect(idles, 1);
  });

  test('cancel while moving waiting -> running never starts the job', () async {
    final _GatedStore gated = _GatedStore()..transitionGate = Completer<void>();
    worker = DownloadWorker(
      direct: DownloadVideoUseCase(direct, storage),
      media: media,
      storage: storage,
      store: gated,
      onSnapshot: seen.add,
      onIdle: () => idles++,
    );
    await worker.add(file('a'));
    await pumpEventQueue();
    worker.cancel('a');
    gated.transitionGate!.complete();
    await pumpEventQueue();
    expect(direct.started, isEmpty);
    expect(await gated.get('a'), isNull);
    expect(phases(), <String>['a:cancelled']);
  });

  test('cancel is ignored while saving', () async {
    storage.gate = Completer<void>();
    await worker.add(video('a'));
    await pumpEventQueue();
    media.answer.complete('/tmp/a/media.mp4');
    await pumpEventQueue();
    worker.cancel('a');
    storage.gate!.complete();
    await pumpEventQueue();
    expect(phases().last, 'a:done');
    expect((await store.get('a'))!.state, DownloadState.saved);
  });

  test('a failed job does not stop the next', () async {
    await worker.add(file('a'));
    await worker.add(file('b'));
    await pumpEventQueue();
    direct.fail('broken');
    await pumpEventQueue();
    final DownloadSnapshot failed = seen.firstWhere(
      (DownloadSnapshot s) => s.phase == DownloadPhase.failed,
    );
    expect(failed.jobId, 'a');
    expect(failed.message, 'The download stopped. Try again.');
    expect(direct.started, hasLength(2));
  });

  test('progress is reported once per whole percent and saved while running', () async {
    await worker.add(video('a'));
    await pumpEventQueue();
    seen.clear();
    for (final double p in <double>[0.101, 0.102, 0.109, 0.11, 0.5]) {
      media.report(MediaProgress.downloading(p));
    }
    media.report(const MediaProgress.merging());
    media.report(const MediaProgress.merging());
    await pumpEventQueue();
    expect(
      seen.map((DownloadSnapshot s) => s.progress),
      <double?>[0.10, 0.11, 0.5, null],
    );
    expect(seen.last.phase, DownloadPhase.merging);
    expect((await store.get('a'))!.progress, 0.5);
  });

  test('new state is stored before work starts and saved before idle', () async {
    final _GatedStore gated = _GatedStore()..transitionGate = Completer<void>();
    worker = DownloadWorker(
      direct: DownloadVideoUseCase(direct, storage),
      media: media,
      storage: storage,
      store: gated,
      onSnapshot: seen.add,
      onIdle: () => idles++,
    );
    unawaited(worker.add(file('a')));
    await pumpEventQueue();
    expect(direct.started, isEmpty);
    expect((await gated.get('a'))!.state, DownloadState.waiting);

    gated.transitionGate!.complete();
    await pumpEventQueue();
    expect((await gated.get('a'))!.state, DownloadState.running);
    expect(direct.started, hasLength(1));
    expect(gated.events, <String>[
      'addWaiting:a',
      'transition:a:waiting->running',
    ]);

    direct.complete('/tmp/a');
    await pumpEventQueue();
    expect((await gated.get('a'))!.state, DownloadState.saved);
    expect(idles, 1);
  });

  test('recover continues interrupted job first and keeps waiting order', () async {
    await store.addWaiting(file('first'));
    await store.addWaiting(file('second'));
    await store.addWaiting(file('third'));
    await store.transition(
      jobId: 'first',
      from: DownloadState.waiting,
      to: DownloadState.running,
    );
    store.events.clear();

    final int recovered = await worker.recover();
    expect(recovered, 3);
    await pumpEventQueue();
    expect(direct.started, <String>['https://cdn.example.com/first.mp4']);
    expect(store.events, <String>[
      'transition:first:running->waiting',
      'transition:first:waiting->running',
    ]);

    direct.complete('/tmp/first');
    await pumpEventQueue();
    direct.complete('/tmp/second');
    await pumpEventQueue();
    direct.complete('/tmp/third');
    await pumpEventQueue();

    expect(direct.started, <String>[
      'https://cdn.example.com/first.mp4',
      'https://cdn.example.com/second.mp4',
      'https://cdn.example.com/third.mp4',
    ]);
    expect(idles, 1);
  });

  test('idle comes once, after the last job is saved in the store', () async {
    DownloadState? stateAtIdle;
    worker = DownloadWorker(
      direct: DownloadVideoUseCase(direct, storage),
      media: media,
      storage: storage,
      store: store,
      onSnapshot: seen.add,
      onIdle: () {
        idles++;
        stateAtIdle = store.rows['b']?.state;
      },
    );
    await worker.add(file('a'));
    await worker.add(file('b'));
    await pumpEventQueue();
    direct.complete('/tmp/a');
    await pumpEventQueue();
    expect(idles, 0);
    direct.complete('/tmp/b');
    await pumpEventQueue();
    expect(idles, 1);
    expect(stateAtIdle, DownloadState.saved);
  });

  test('a web page instead of a video is reported unchanged', () async {
    await worker.add(file('a'));
    await pumpEventQueue();
    direct.fail(kWebPageInsteadOfVideo);
    await pumpEventQueue();
    expect(seen.last.message, kWebPageInsteadOfVideo);
  });

  test('yt-dlp failures are explained', () async {
    const Map<MediaFailure, String> texts = <MediaFailure, String>{
      MediaFailure.noSpace: 'Your phone is out of space.',
      MediaFailure.network: 'No connection. Check your internet.',
      MediaFailure.engineOutdated:
          'This site has changed. Update the video engine.',
      MediaFailure.rateLimited:
          'This site is limiting downloads. Try again later.',
      MediaFailure.linkExpired: 'This link has expired. Open the page again.',
      MediaFailure.saveFailed: 'Couldn’t save the file. Try again.',
      MediaFailure.unknown: 'The download stopped. Try again.',
    };
    for (final (int index, MapEntry<MediaFailure, String> entry)
        in texts.entries.indexed) {
      await worker.add(video('v$index'));
      await pumpEventQueue();
      media.answer.completeError(
        MediaExtractionException(entry.key, 'raw words'),
      );
      await pumpEventQueue();
      expect(seen.last.phase, DownloadPhase.failed);
      expect(seen.last.message, entry.value);
    }
    expect(media.discarded, isEmpty);
  });

  test('a disk that fills up while saving is explained and cleaned', () async {
    storage.error = Exception('write failed: ENOSPC (No space left on device)');
    await worker.add(video('a'));
    await pumpEventQueue();
    media.answer.complete('/tmp/a/media.mp4');
    await pumpEventQueue();
    expect(seen.last.message, 'Your phone is out of space.');
    expect(media.discarded, <String>['a']);
    // Retry reads it again.
    expect(media.discardedInfoFiles, <String>['']);
  });

  test('a full disk is explained for direct files too', () async {
    await worker.add(file('a'));
    await pumpEventQueue();
    direct.fail(
      'Download failed — FileSystemException: writeFrom failed, path = '
      "'/c/vd_1.tmp' (OS Error: No space left on device, errno = 28)",
    );
    await pumpEventQueue();
    expect(seen.last.message, 'Your phone is out of space.');

    storage.error = Exception('write failed: ENOSPC (No space left on device)');
    await worker.add(file('b'));
    await pumpEventQueue();
    direct.complete('/tmp/b');
    await pumpEventQueue();
    expect(seen.last.message, 'Your phone is out of space.');
  });

  test('direct and stream errors give their approved sentence', () async {
    // As the download services and the use case word them.
    const Map<String, String> texts = <String, String>{
      'Download failed (HTTP 403) — bad response':
          'This link has expired. Open the page again.',
      'Download failed (HTTP 410) — bad response':
          'This link has expired. Open the page again.',
      'Download failed (HTTP 429) — bad response':
          'This site is limiting downloads. Try again later.',
      'Download failed — the connection was lost':
          'No connection. Check your internet.',
      'Protected stream — encrypted streams cannot be downloaded':
          'This video is protected and can’t be saved.',
      'Live stream — only completed videos can be downloaded':
          'This is live. Share it again when it ends.',
    };
    for (final (int index, MapEntry<String, String> entry)
        in texts.entries.indexed) {
      await worker.add(file('d$index'));
      await pumpEventQueue();
      direct.fail(entry.key);
      await pumpEventQueue();
      expect(seen.last.message, entry.value, reason: entry.key);
    }

    storage.error = Exception('denied');
    await worker.add(file('s'));
    await pumpEventQueue();
    direct.complete('/tmp/s');
    await pumpEventQueue();
    expect(seen.last.message, 'Couldn’t save the file. Try again.');
  });

  test('a failure nobody saw is kept unseen for the next open', () async {
    bool watched = false;
    worker = DownloadWorker(
      direct: DownloadVideoUseCase(direct, storage),
      media: media,
      storage: storage,
      store: store,
      onSnapshot: seen.add,
      onIdle: () => idles++,
      isWatched: () async => watched,
    );
    await worker.add(file('unseen'));
    await pumpEventQueue();
    direct.fail('x');
    await pumpEventQueue();
    expect(idles, 1);

    watched = true;
    await worker.add(file('seen'));
    await pumpEventQueue();
    direct.fail('y');
    await pumpEventQueue();

    final List<DownloadRecord> unseen = await store.takeUnseenFailures();
    expect(unseen.map((DownloadRecord r) => r.id), <String>['unseen']);
    expect(unseen.single.failureReason, 'The download stopped. Try again.');
    expect((await store.get('seen'))!.state, DownloadState.failed);
    expect((await store.get('seen'))!.failureUnseen, isFalse);
  });

  test('a failed snapshot carries its job, so any screen can retry', () async {
    await worker.add(video('a'));
    await pumpEventQueue();
    expect(seen.last.job, isNull);
    media.answer.completeError(StateError('x'));
    await pumpEventQueue();
    final DownloadSnapshot copy = DownloadSnapshot.fromJson(
      seen.last.toJson().cast<String, dynamic>(),
    );
    expect(copy.job!.toJson(), video('a').toJson());
  });

  test('a snapshot survives being sent as JSON', () {
    const DownloadSnapshot snapshot = DownloadSnapshot(
      jobId: 'a',
      name: 'n',
      phase: DownloadPhase.downloading,
      progress: 0.4,
      waiting: 2,
      message: 'm',
    );
    final DownloadSnapshot copy =
        DownloadSnapshot.fromJson(snapshot.toJson().cast<String, dynamic>());
    expect(copy.toJson(), snapshot.toJson());
  });

  group('history row persistence', () {
    test('stores yt-dlp metadata, thumbnail, and renamed file from Android',
        () async {
      storage.result = (_, _) => const SavedFile(
        uri: 'content://media/external/downloads/77',
        fileName: 'My Clip (1).mp4',
        sizeBytes: 987654,
        mimeType: 'video/mp4',
      );
      worker = DownloadWorker(
        direct: DownloadVideoUseCase(direct, storage),
        media: media,
        storage: storage,
        store: store,
        onSnapshot: seen.add,
        onIdle: () => idles++,
        makeThumbnail: (DownloadJob job, SavedFile saved) async {
          expect(saved.uri, 'content://media/external/downloads/77');
          return '/files/thumbnails/${job.id}.jpg';
        },
      );

      const MediaDownloadJob job = MediaDownloadJob(
        id: 'm77',
        title: 'My Clip',
        pageUrl: 'https://www.youtube.com/watch?v=abc',
        infoFilePath: '/c/m77.json',
        formatSelector: '136+140/b',
        kind: MediaOptionKind.video,
        videoKey: 'youtube abc',
        thumbnailUrl: 'https://i.ytimg.com/vi/abc/hq.jpg',
        durationMs: 20500,
        qualityLabel: '720p',
      );
      await worker.add(job);
      await pumpEventQueue();
      media.answer.complete('/tmp/m77/media.mp4');
      await pumpEventQueue();

      final DownloadRecord row = (await store.get('m77'))!;
      expect(row.state, DownloadState.saved);
      expect(row.title, 'My Clip');
      expect(row.pageUrl, 'https://www.youtube.com/watch?v=abc');
      expect(row.videoKey, 'youtube abc');
      expect(row.thumbnailPath, '/files/thumbnails/m77.jpg');
      expect(row.durationMs, 20500);
      expect(row.qualityLabel, '720p');
      expect(row.fileUri, 'content://media/external/downloads/77');
      expect(row.fileName, 'My Clip (1).mp4');
      expect(row.sizeBytes, 987654);
      expect(row.finishedAtMs, isNotNull);
      expect(row.progress, 1);
      expect(seen.last.phase, DownloadPhase.done);
      expect(seen.last.message, 'content://media/external/downloads/77');
      expect(idles, 1);
    });

    test('stores browser video with page URL and cleaned URL as videoKey',
        () async {
      storage.result = (_, String name) => SavedFile(
        uri: 'content://media/external/downloads/88',
        fileName: name,
        sizeBytes: 4096,
        mimeType: 'video/mp4',
      );
      final DirectDownloadJob job = DirectDownloadJob(
        id: 'd88',
        pageUrl: 'https://site.example.com/watch/88',
        request: DownloadRequest(
          url: 'HTTPS://CDN.Example.COM/Videos/clip.mp4?sig=xyz',
          suggestedFileName: 'clip.mp4',
          detectedAt: DateTime(2026),
          qualityLabel: '480p',
        ),
      );
      await worker.add(job);
      await pumpEventQueue();
      direct.complete('/tmp/d88.mp4');
      await pumpEventQueue();

      final DownloadRecord row = (await store.get('d88'))!;
      expect(row.state, DownloadState.saved);
      expect(row.pageUrl, 'https://site.example.com/watch/88');
      expect(row.videoKey, 'https://cdn.example.com/Videos/clip.mp4?sig=xyz');
      expect(row.durationMs, isNull);
      expect(row.qualityLabel, '480p');
      expect(row.fileUri, 'content://media/external/downloads/88');
      expect(row.fileName, 'clip.mp4');
      expect(row.sizeBytes, 4096);
      expect(row.finishedAtMs, isNotNull);
    });

    test('still saves when picture, duration, quality, name and size fail',
        () async {
      storage.result = (_, _) => const SavedFile(
        uri: 'content://media/external/downloads/99',
      );
      worker = DownloadWorker(
        direct: DownloadVideoUseCase(direct, storage),
        media: media,
        storage: storage,
        store: store,
        onSnapshot: seen.add,
        onIdle: () => idles++,
        makeThumbnail: (_, _) async => throw StateError('no cover'),
      );

      const MediaDownloadJob job = MediaDownloadJob(
        id: 'a99',
        title: 'Voice Note',
        pageUrl: 'https://audio.example.com/99',
        infoFilePath: '/c/a99.json',
        formatSelector: 'ba',
        kind: MediaOptionKind.audio,
      );
      await worker.add(job);
      await pumpEventQueue();
      media.answer.complete('/tmp/a99/media.m4a');
      await pumpEventQueue();

      final DownloadRecord row = (await store.get('a99'))!;
      expect(row.state, DownloadState.saved);
      expect(row.fileUri, 'content://media/external/downloads/99');
      expect(row.thumbnailPath, isNull);
      expect(row.durationMs, isNull);
      expect(row.qualityLabel, isNull);
      expect(row.fileName, isNull);
      expect(row.sizeBytes, isNull);
      expect(row.finishedAtMs, isNotNull);
      expect(seen.last.phase, DownloadPhase.done);
      expect(idles, 1);
    });

    test('is stored as saved before the picture is made', () async {
      final Completer<String?> picture = Completer<String?>();
      DownloadState? stateDuringPicture;
      worker = DownloadWorker(
        direct: DownloadVideoUseCase(direct, storage),
        media: media,
        storage: storage,
        store: store,
        onSnapshot: seen.add,
        onIdle: () => idles++,
        makeThumbnail: (DownloadJob job, _) async {
          stateDuringPicture = (await store.get(job.id))!.state;
          return picture.future;
        },
      );
      await worker.add(
        DirectDownloadJob(
          id: 'p1',
          request: DownloadRequest(
            url: 'https://cdn.example.com/p1.mp4',
            suggestedFileName: 'p1.mp4',
            detectedAt: DateTime(2026),
          ),
        ),
      );
      await pumpEventQueue();
      direct.complete('/tmp/p1.mp4');
      await pumpEventQueue();

      expect(stateDuringPicture, DownloadState.saved);
      DownloadRecord row = (await store.get('p1'))!;
      expect(row.fileName, 'p1.mp4');
      expect(row.finishedAtMs, isNotNull);
      expect(seen.last.phase, DownloadPhase.done);
      expect(idles, 0, reason: 'the service would stop and lose the picture');

      picture.complete('/files/thumbnails/p1.jpg');
      await pumpEventQueue();
      row = (await store.get('p1'))!;
      expect(row.state, DownloadState.saved);
      expect(row.thumbnailPath, '/files/thumbnails/p1.jpg');
      expect(row.fileName, 'p1.mp4');
      expect(idles, 1);
    });
  });
}
