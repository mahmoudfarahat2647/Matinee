import 'dart:async';

import 'package:downloader/domain/download_job.dart';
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

void main() {
  late _FakeDirect direct;
  late FakeMediaDownloader media;
  late _FakeStorage storage;
  late MemoryJobStore pending;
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
    pending = MemoryJobStore();
    seen = <DownloadSnapshot>[];
    idles = 0;
    worker = DownloadWorker(
      direct: DownloadVideoUseCase(direct, storage),
      media: media,
      storage: storage,
      pending: pending,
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

  test('cancelling a waiting job never starts it', () async {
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
  });

  test('cancelling the running job starts the next', () async {
    await worker.add(video('a'));
    await worker.add(file('b'));
    await pumpEventQueue();
    worker.cancel('a');
    await pumpEventQueue();
    expect(phases(), containsAllInOrder(<String>['a:cancelled', 'b:downloading']));

    worker.cancel('b');
    await pumpEventQueue();
    expect(phases().last, 'b:cancelled');
    expect(idles, 1);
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

  test('progress is reported once per whole percent', () async {
    await worker.add(video('a'));
    await pumpEventQueue();
    seen.clear();
    for (final double p in <double>[0.101, 0.102, 0.109, 0.11, 0.5]) {
      media.report(MediaProgress.downloading(p));
    }
    media.report(const MediaProgress.merging());
    media.report(const MediaProgress.merging());
    expect(
      seen.map((DownloadSnapshot s) => s.progress),
      <double?>[0.10, 0.11, 0.5, null],
    );
    expect(seen.last.phase, DownloadPhase.merging);
  });

  test('a job is stored before it starts and removed when it ends', () async {
    unawaited(worker.add(file('a')));
    expect(direct.started, isEmpty);
    await pumpEventQueue();
    expect(pending.jobs.map((DownloadJob j) => j.id), <String>['a']);

    unawaited(worker.add(file('b')));
    await pumpEventQueue();
    direct.fail('x');
    await pumpEventQueue();
    expect(pending.jobs.map((DownloadJob j) => j.id), <String>['b']);
    worker.cancel('b');
    await pumpEventQueue();
    expect(pending.jobs, isEmpty);
  });

  test('idle comes once, after the last job left the store', () async {
    int storedAtIdle = -1;
    worker = DownloadWorker(
      direct: DownloadVideoUseCase(direct, storage),
      media: media,
      storage: storage,
      pending: pending,
      onSnapshot: seen.add,
      onIdle: () {
        idles++;
        storedAtIdle = pending.jobs.length;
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
    expect(storedAtIdle, 0);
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
    for (final MapEntry<MediaFailure, String> entry in texts.entries) {
      await worker.add(video('a'));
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

  test('a failure nobody saw is kept for the next time', () async {
    bool watched = false;
    worker = DownloadWorker(
      direct: DownloadVideoUseCase(direct, storage),
      media: media,
      storage: storage,
      pending: pending,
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
    direct.fail('x');
    await pumpEventQueue();
    expect(pending.jobs.map((DownloadJob j) => j.id), <String>['unseen']);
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
