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

class _FakeStorage implements IStorageGateway {
  final List<String> saved = <String>[];
  Completer<void>? gate;
  Object? error;

  @override
  Future<String> saveToDownloads(String tempFilePath, String fileName) async {
    await gate?.future;
    final Object? failure = error;
    if (failure != null) throw failure;
    saved.add('$tempFilePath -> $fileName');
    return '/Download/$fileName';
  }
}

/// Store wrapper that can hold a `transition` call open to test races.
class _GatedStore extends MemoryDownloadStore {
  Completer<void>? addGate;
  Completer<void>? transitionGate;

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
    String? fileUri,
    String? fileName,
    int? sizeBytes,
    int? finishedAtMs,
  }) async {
    if (to == DownloadState.running) await transitionGate?.future;
    return super.transition(
      jobId: jobId,
      from: from,
      to: to,
      progress: progress,
      failureReason: failureReason,
      failureUnseen: failureUnseen,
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
    expect(failed.message, 'broken');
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
      MediaFailure.noSpace: 'Not enough free space on this phone.',
      MediaFailure.network:
          'No connection to the site. Check your internet and try again.',
      MediaFailure.engineOutdated:
          'The site refused the download. Updating yt-dlp usually fixes it.',
      MediaFailure.unknown: 'raw words',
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
    expect(seen.last.message, 'Not enough free space on this phone.');
    expect(media.discarded, <String>['a']);
  });

  test('a full disk is explained for direct files too', () async {
    await worker.add(file('a'));
    await pumpEventQueue();
    direct.fail(
      'Download failed — FileSystemException: writeFrom failed, path = '
      "'/c/vd_1.tmp' (OS Error: No space left on device, errno = 28)",
    );
    await pumpEventQueue();
    expect(seen.last.message, 'Not enough free space on this phone.');

    storage.error = Exception('write failed: ENOSPC (No space left on device)');
    await worker.add(file('b'));
    await pumpEventQueue();
    direct.complete('/tmp/b');
    await pumpEventQueue();
    expect(seen.last.message, 'Not enough free space on this phone.');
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
    expect(unseen.single.failureReason, 'x');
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
}
