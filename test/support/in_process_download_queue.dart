import 'dart:async';

import 'package:downloader/domain/download_job.dart';
import 'package:downloader/domain/download_snapshot.dart';
import 'package:downloader/domain/download_video_use_case.dart';
import 'package:downloader/domain/download_worker.dart';
import 'package:downloader/domain/i_download_queue.dart';
import 'package:downloader/domain/i_media_downloader.dart';
import 'package:downloader/domain/i_media_extractor.dart';
import 'package:downloader/domain/i_storage_gateway.dart';

/// Keeps unfinished jobs in memory.
class MemoryJobStore implements IPendingJobStore {
  List<DownloadJob> jobs = <DownloadJob>[];
  final List<List<String>> saves = <List<String>>[];

  @override
  Future<List<DownloadJob>> load() async => jobs;

  @override
  Future<void> save(List<DownloadJob> jobs) async {
    this.jobs = List<DownloadJob>.of(jobs);
    saves.add(jobs.map((DownloadJob j) => j.id).toList());
  }
}

/// yt-dlp double: every download waits until the test answers it.
class FakeMediaDownloader implements IMediaDownloader {
  final List<MediaDownloadJob> started = <MediaDownloadJob>[];
  final List<String> discarded = <String>[];
  late Completer<String> answer;
  late void Function(MediaProgress progress) report;

  @override
  Future<String> download(
    MediaDownloadJob job, {
    required void Function(MediaProgress progress) onProgress,
  }) {
    started.add(job);
    report = onProgress;
    return (answer = Completer<String>()).future;
  }

  @override
  void cancel() => answer.completeError(
    const MediaExtractionException(MediaFailure.cancelled),
  );

  @override
  Future<void> discard(MediaDownloadJob job) async => discarded.add(job.id);
}

/// [IDownloadQueue] whose worker runs in the test itself.
class InProcessDownloadQueue implements IDownloadQueue {
  InProcessDownloadQueue({
    required DownloadVideoUseCase direct,
    required IStorageGateway storage,
    IMediaDownloader? media,
  }) {
    _worker = DownloadWorker(
      direct: direct,
      media: media ?? FakeMediaDownloader(),
      storage: storage,
      pending: MemoryJobStore(),
      onSnapshot: publish,
      onIdle: () {},
    );
  }

  late final DownloadWorker _worker;
  final StreamController<DownloadSnapshot> _snapshots =
      StreamController<DownloadSnapshot>.broadcast();
  DownloadSnapshot? _latest;

  /// Every job handed over, in order.
  final List<DownloadJob> enqueued = <DownloadJob>[];

  /// Answer of [takeInterrupted].
  List<DownloadJob> interrupted = <DownloadJob>[];

  /// Thrown by [enqueue] when set.
  Object? refusal;

  void publish(DownloadSnapshot snapshot) {
    _latest = snapshot.phase.isFinal ? null : snapshot;
    _snapshots.add(snapshot);
  }

  @override
  Stream<DownloadSnapshot> get snapshots =>
      Stream<DownloadSnapshot>.multi((MultiStreamController<DownloadSnapshot> c) {
        final DownloadSnapshot? latest = _latest;
        if (latest != null) c.add(latest);
        final StreamSubscription<DownloadSnapshot> sub =
            _snapshots.stream.listen(c.add);
        c.onCancel = sub.cancel;
      });

  @override
  Future<void> enqueue(DownloadJob job) async {
    final Object? error = refusal;
    if (error != null) throw error;
    enqueued.add(job);
    await _worker.add(job);
  }

  @override
  Future<void> cancel(String jobId) async => _worker.cancel(jobId);

  @override
  Future<List<DownloadJob>> takeInterrupted() async {
    final List<DownloadJob> jobs = interrupted;
    interrupted = <DownloadJob>[];
    return jobs;
  }
}
