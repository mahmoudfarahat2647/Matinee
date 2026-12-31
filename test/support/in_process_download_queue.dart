import 'dart:async';

import 'package:downloader/domain/download_job.dart';
import 'package:downloader/domain/download_record.dart';
import 'package:downloader/domain/download_snapshot.dart';
import 'package:downloader/domain/download_video_use_case.dart';
import 'package:downloader/domain/download_worker.dart';
import 'package:downloader/domain/i_download_queue.dart';
import 'package:downloader/domain/i_download_store.dart';
import 'package:downloader/domain/i_media_downloader.dart';
import 'package:downloader/domain/i_media_extractor.dart';
import 'package:downloader/domain/i_storage_gateway.dart';

/// In-memory [IDownloadStore] enforcing the same expected-state rules as SQLite.
class MemoryDownloadStore implements IDownloadStore {
  final Map<String, DownloadRecord> rows = <String, DownloadRecord>{};
  final List<String> events = <String>[];
  int _nextPosition = 1;

  /// Ids currently waiting or running, in queue order.
  List<String> get unfinishedIds =>
      idsIn(<DownloadState>{DownloadState.waiting, DownloadState.running});

  /// Ordered list of all ids in [states].
  List<String> idsIn(Set<DownloadState> states) {
    final List<DownloadRecord> matched = rows.values
        .where((DownloadRecord r) => states.contains(r.state))
        .toList()
      ..sort(
        (DownloadRecord a, DownloadRecord b) => a.position.compareTo(b.position),
      );
    return matched.map((DownloadRecord r) => r.id).toList();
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
    events.add('addWaiting:${job.id}');
    final DownloadRecord? existing = rows[job.id];
    if (existing != null && existing.state != DownloadState.failed) {
      return false;
    }
    rows[job.id] = DownloadRecord(
      id: job.id,
      state: DownloadState.waiting,
      position: _nextPosition++,
      title: job.title,
      job: job,
      pageUrl: pageUrl ?? existing?.pageUrl,
      videoKey: videoKey ?? existing?.videoKey,
      thumbnailPath: thumbnailPath ?? existing?.thumbnailPath,
      durationMs: durationMs ?? existing?.durationMs,
      qualityLabel: qualityLabel ?? existing?.qualityLabel,
    );
    return true;
  }

  @override
  Future<bool> addReading({
    required String id,
    required String pageUrl,
    required String title,
  }) async {
    events.add('addReading:$id');
    if (rows.containsKey(id)) return false;
    rows[id] = DownloadRecord(
      id: id,
      state: DownloadState.reading,
      position: _nextPosition++,
      title: title,
      pageUrl: pageUrl,
    );
    return true;
  }

  @override
  Future<DownloadRecord?> get(String jobId) async => rows[jobId];

  @override
  Future<List<DownloadRecord>> listByState(Set<DownloadState> states) async {
    final List<DownloadRecord> matched = rows.values
        .where((DownloadRecord r) => states.contains(r.state))
        .toList()
      ..sort(
        (DownloadRecord a, DownloadRecord b) => a.position.compareTo(b.position),
      );
    return matched;
  }

  @override
  Future<bool> hasUnfinished() async =>
      rows.values.any((DownloadRecord r) => r.state.isUnfinished);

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
    events.add('transition:$jobId:${from.name}->${to.name}');
    final DownloadRecord? existing = rows[jobId];
    if (existing == null || existing.state != from) return false;
    final bool clearingFailure =
        from == DownloadState.failed &&
        (to == DownloadState.reading || to == DownloadState.waiting);
    rows[jobId] = DownloadRecord(
      id: existing.id,
      state: to,
      position: existing.position,
      title: existing.title,
      job: existing.job,
      pageUrl: existing.pageUrl,
      videoKey: existing.videoKey,
      thumbnailPath: thumbnailPath ?? existing.thumbnailPath,
      durationMs: existing.durationMs,
      qualityLabel: existing.qualityLabel,
      progress: progress ?? existing.progress,
      failureReason:
          failureReason ?? (clearingFailure ? null : existing.failureReason),
      failureUnseen:
          failureUnseen ?? (clearingFailure ? false : existing.failureUnseen),
      useMobileDataOnce: existing.useMobileDataOnce,
      removeAtMs: existing.removeAtMs,
      fileUri: fileUri ?? existing.fileUri,
      fileName: fileName ?? existing.fileName,
      sizeBytes: sizeBytes ?? existing.sizeBytes,
      finishedAtMs:
          finishedAtMs ?? (clearingFailure ? null : existing.finishedAtMs),
    );
    return true;
  }

  @override
  Future<bool> updateProgress({
    required String jobId,
    required double progress,
  }) async {
    final DownloadRecord? existing = rows[jobId];
    if (existing == null || existing.state != DownloadState.running) {
      return false;
    }
    rows[jobId] = DownloadRecord(
      id: existing.id,
      state: existing.state,
      position: existing.position,
      title: existing.title,
      job: existing.job,
      pageUrl: existing.pageUrl,
      videoKey: existing.videoKey,
      thumbnailPath: existing.thumbnailPath,
      durationMs: existing.durationMs,
      qualityLabel: existing.qualityLabel,
      progress: progress,
      failureReason: existing.failureReason,
      failureUnseen: existing.failureUnseen,
      useMobileDataOnce: existing.useMobileDataOnce,
      removeAtMs: existing.removeAtMs,
      fileUri: existing.fileUri,
      fileName: existing.fileName,
      sizeBytes: existing.sizeBytes,
      finishedAtMs: existing.finishedAtMs,
    );
    return true;
  }

  @override
  Future<bool> deleteIfState({
    required String jobId,
    required DownloadState expectedState,
  }) async {
    events.add('delete:$jobId:${expectedState.name}');
    final DownloadRecord? existing = rows[jobId];
    if (existing == null || existing.state != expectedState) return false;
    rows.remove(jobId);
    return true;
  }

  @override
  Future<List<DownloadRecord>> takeUnseenFailures() async {
    final List<DownloadRecord> found = rows.values
        .where(
          (DownloadRecord r) =>
              r.state == DownloadState.failed && r.failureUnseen,
        )
        .toList()
      ..sort(
        (DownloadRecord a, DownloadRecord b) => a.position.compareTo(b.position),
      );
    for (final DownloadRecord row in found) {
      rows[row.id] = DownloadRecord(
        id: row.id,
        state: row.state,
        position: row.position,
        title: row.title,
        job: row.job,
        pageUrl: row.pageUrl,
        videoKey: row.videoKey,
        thumbnailPath: row.thumbnailPath,
        durationMs: row.durationMs,
        qualityLabel: row.qualityLabel,
        progress: row.progress,
        failureReason: row.failureReason,
        failureUnseen: false,
        useMobileDataOnce: row.useMobileDataOnce,
        removeAtMs: row.removeAtMs,
        fileUri: row.fileUri,
        fileName: row.fileName,
        sizeBytes: row.sizeBytes,
        finishedAtMs: row.finishedAtMs,
      );
    }
    return found;
  }
}

/// yt-dlp double: every download waits until the test answers it.
class FakeMediaDownloader implements IMediaDownloader {
  final List<MediaDownloadJob> started = <MediaDownloadJob>[];
  final List<String> discarded = <String>[];

  /// `infoFilePath` of each [discarded] job.
  final List<String> discardedInfoFiles = <String>[];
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
  Future<void> discard(MediaDownloadJob job) async {
    discarded.add(job.id);
    discardedInfoFiles.add(job.infoFilePath);
  }
}

/// [IDownloadQueue] whose worker runs in the test itself.
class InProcessDownloadQueue implements IDownloadQueue {
  InProcessDownloadQueue({
    required DownloadVideoUseCase direct,
    required IStorageGateway storage,
    IMediaDownloader? media,
    MemoryDownloadStore? store,
  }) : store = store ?? MemoryDownloadStore() {
    _worker = DownloadWorker(
      direct: direct,
      media: media ?? FakeMediaDownloader(),
      storage: storage,
      store: this.store,
      onSnapshot: publish,
      onIdle: () {},
    );
  }

  final MemoryDownloadStore store;
  late final DownloadWorker _worker;
  final StreamController<DownloadSnapshot> _snapshots =
      StreamController<DownloadSnapshot>.broadcast();
  DownloadSnapshot? _latest;

  /// Every job handed over, in order.
  final List<DownloadJob> enqueued = <DownloadJob>[];

  /// Every job id passed to [cancel], in order.
  final List<String> cancelled = <String>[];

  /// Answer of [takeUnseenFailures].
  List<DownloadRecord> unseenFailures = <DownloadRecord>[];

  /// Number of [resumeUnfinished] calls.
  int resumeCalls = 0;

  /// Thrown by [enqueue] when set.
  Object? refusal;

  /// Keeps [enqueue] from reaching the worker, as before the service starts.
  bool holdEnqueue = false;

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
    if (holdEnqueue) return;
    await _worker.add(job);
  }

  @override
  Future<void> cancel(String jobId) async {
    cancelled.add(jobId);
    _worker.cancel(jobId);
  }

  @override
  Future<void> resumeUnfinished() async {
    resumeCalls++;
    await _worker.recover();
  }

  @override
  Future<List<DownloadRecord>> takeUnseenFailures() async {
    final List<DownloadRecord> records = unseenFailures;
    unseenFailures = <DownloadRecord>[];
    return records;
  }
}
