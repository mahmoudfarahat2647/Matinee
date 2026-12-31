import 'dart:async';

import 'download_job.dart';
import 'download_record.dart';
import 'download_snapshot.dart';
import 'download_video_use_case.dart';
import 'i_download_store.dart';
import 'i_file_downloader.dart';
import 'i_media_downloader.dart';
import 'i_media_extractor.dart';
import 'i_storage_gateway.dart';
import 'link_failure_display.dart';
import 'media_file_name.dart';
import 'video_url_matcher.dart';

final String _noSpaceText = FailureCardDisplay.noSpace.message;

const Duration _retryDelay = Duration(milliseconds: 500);

/// Runs download jobs one after another, keeping their state in [IDownloadStore].
class DownloadWorker {
  /// Creates a worker reporting to [onSnapshot], and to [onIdle] each time
  /// the last job has ended.
  ///
  /// [isWatched] tells whether anyone sees a failure right now. Failures that
  /// nobody saw stay marked unseen in the store so the app can offer them when
  /// it is opened.
  ///
  /// [makeThumbnail] optionally creates a small local picture copy after a
  /// download is stored as saved. Its failures are swallowed. The next job
  /// waits for it, so it must end by itself.
  DownloadWorker({
    required this._direct,
    required this._media,
    required this._storage,
    required this._store,
    required this._onSnapshot,
    required this._onIdle,
    this._isWatched,
    this._makeThumbnail,
  });

  final DownloadVideoUseCase _direct;
  final IMediaDownloader _media;
  final IStorageGateway _storage;
  final IDownloadStore _store;
  final void Function(DownloadSnapshot snapshot) _onSnapshot;
  final void Function() _onIdle;
  final Future<bool> Function()? _isWatched;
  final Future<String?> Function(DownloadJob job, SavedFile saved)?
  _makeThumbnail;

  /// Unfinished jobs in queue order; the first is running while [_running] is set.
  final List<DownloadJob> _jobs = <DownloadJob>[];

  /// Ids that [add] is still storing, and whether they were cancelled since.
  final Map<String, bool> _adding = <String, bool>{};

  _Run? _running;
  bool _looping = false;

  /// The last store call; the next one waits for it.
  Future<void> _lastOp = Future<void>.value();

  /// Moves leftover `running` rows back to `waiting` and queues all waiting
  /// rows in their stored order.
  ///
  /// Returns the number of jobs added to the queue.
  Future<int> recover() {
    final Completer<int> result = Completer<int>();
    _lastOp = _lastOp.then((_) async {
      try {
        final List<DownloadRecord> interrupted = await _store.listByState(
          <DownloadState>{DownloadState.running},
        );
        for (final DownloadRecord row in interrupted) {
          await _store.transition(
            jobId: row.id,
            from: DownloadState.running,
            to: DownloadState.waiting,
          );
        }
        final List<DownloadRecord> waiting = await _store.listByState(
          <DownloadState>{DownloadState.waiting},
        );
        int added = 0;
        for (final DownloadRecord row in waiting) {
          final DownloadJob? job = row.job;
          if (job == null ||
              _running?.job.id == row.id ||
              _jobs.any((DownloadJob j) => j.id == row.id)) {
            continue;
          }
          _jobs.add(job);
          added++;
        }
        if (added > 0) {
          _report();
          _startLoop();
        }
        result.complete(added);
      } catch (e) {
        result.complete(0);
      }
    });
    return result.future;
  }

  /// Stores [job] as waiting and queues it; completes once it is stored.
  ///
  /// A job that cannot be stored is reported as failed. One that is already
  /// here is not added again.
  Future<void> add(DownloadJob job) {
    if (_adding.containsKey(job.id) ||
        _jobs.any((DownloadJob j) => j.id == job.id)) {
      return _lastOp;
    }
    _adding[job.id] = false;
    return _inOrder(() => _add(job));
  }

  Future<void> _add(DownloadJob job) async {
    String? failure;
    try {
      if (!await _storeWaiting(job)) failure = 'Download failed';
    } catch (e) {
      failure = _explainStore(e);
    }
    final bool isCancelled = _adding[job.id]!;
    if (isCancelled) {
      await _deleteUnfinished(job.id);
      if (job is MediaDownloadJob) await _media.discard(job);
    }
    _adding.remove(job.id);
    if (isCancelled) {
      _reportEnd(job, DownloadPhase.cancelled);
    } else if (failure != null) {
      _reportEnd(job, DownloadPhase.failed, failure);
    } else {
      _jobs.add(job);
      _report();
      _startLoop();
    }
    _reportIdle();
  }

  Future<bool> _storeWaiting(DownloadJob job) async {
    final bool inserted = switch (job) {
      final MediaDownloadJob media => await _store.addWaiting(
        media,
        pageUrl: media.pageUrl,
        videoKey: media.videoKey,
        durationMs: media.durationMs,
        qualityLabel: media.qualityLabel,
      ),
      final DirectDownloadJob direct => await _store.addWaiting(
        direct,
        pageUrl: direct.pageUrl,
        videoKey: VideoUrlMatcher.normalizeForDedup(direct.request.url),
        qualityLabel: direct.request.qualityLabel,
      ),
    };
    return inserted ||
        // A retry whose failure could not be stored.
        await _store.transition(
          jobId: job.id,
          from: DownloadState.running,
          to: DownloadState.waiting,
        ) ||
        (await _store.get(job.id))?.state == DownloadState.waiting;
  }

  /// Stops or removes the job with [jobId]. Ignored while it is being saved.
  void cancel(String jobId) {
    final _Run? run = _running;
    if (run != null && run.job.id == jobId) {
      if (run.phase == DownloadPhase.saving || run.isCancelled) return;
      run.isCancelled = true;
      // First, because the app may end before the work has stopped.
      unawaited(_inOrder(() => _deleteUnfinished(jobId)));
      if (run.started) {
        switch (run.job) {
          case DirectDownloadJob():
            _direct.cancel();
          case MediaDownloadJob():
            _media.cancel();
        }
      }
      return;
    }
    final int index = _jobs.indexWhere((DownloadJob j) => j.id == jobId);
    if (index < 0) {
      // Any other id has ended already, and may be retried later.
      if (_adding.containsKey(jobId)) _adding[jobId] = true;
      return;
    }
    final DownloadJob job = _jobs.removeAt(index);
    _report();
    unawaited(
      _inOrder(() async {
        await _deleteUnfinished(jobId);
        // After its row is gone, because the screen reads the rows again now.
        _reportEnd(job, DownloadPhase.cancelled);
        _report();
      }),
    );
    if (job is MediaDownloadJob) unawaited(_media.discard(job));
  }

  void _startLoop() {
    if (_looping) return;
    _looping = true;
    unawaited(_loop());
  }

  Future<void> _loop() async {
    while (true) {
      await _storeSettled();
      if (_jobs.isEmpty) break;
      final DownloadJob job = _jobs.first;
      final _Run run = _Run(job);
      _running = run;
      final (DownloadPhase phase, String? message, SavedFile? saved) =
          await _start(run) ?? await _work(run);
      _running = null;
      _jobs.remove(job);
      _reportEnd(job, phase, message);
      // Last, because it may need the network: a row that is still running
      // when the app ends would be downloaded and saved again.
      if (saved != null) await _addThumbnail(job, saved);
    }
    _looping = false;
    _reportIdle();
  }

  /// Stores [run] as running; returns how it ended when it may not start.
  Future<(DownloadPhase, String?, SavedFile?)?> _start(_Run run) async {
    final String id = run.job.id;
    bool isStored = false;
    String? failure;
    try {
      isStored = await _inOrder(
        () => _store.transition(
          jobId: id,
          from: DownloadState.waiting,
          to: DownloadState.running,
        ),
      );
    } catch (e) {
      failure = _explainStore(e);
    }
    if (run.isCancelled) {
      await _storeSettled();
      if (run.job case final MediaDownloadJob media) {
        await _media.discard(media);
      }
      return (DownloadPhase.cancelled, null, null);
    }
    if (failure != null) {
      await _storeFailure(id, DownloadState.waiting, failure);
      return (DownloadPhase.failed, failure, null);
    }
    // Its row was deleted, so it was cancelled before this worker had it.
    if (!isStored) return (DownloadPhase.cancelled, null, null);
    run.started = true;
    return null;
  }

  /// Downloads and saves [run], and stores how that ended.
  Future<(DownloadPhase, String?, SavedFile?)> _work(_Run run) async {
    _report();
    final (DownloadPhase phase, String? message, SavedFile? saved) =
        await _run(run);
    final String id = run.job.id;
    switch (phase) {
      case DownloadPhase.done:
        await _inOrder(
          () => _persist(
            () => _store.transition(
              jobId: id,
              from: DownloadState.running,
              to: DownloadState.saved,
              progress: 1,
              fileUri: saved?.uri ?? message,
              fileName: saved?.fileName,
              sizeBytes: saved?.sizeBytes,
              finishedAtMs: DateTime.now().millisecondsSinceEpoch,
            ),
          ),
        );
      case DownloadPhase.failed:
        await _storeFailure(id, DownloadState.running, message);
      default:
        // [cancel] has deleted the row.
        await _storeSettled();
    }
    return (phase, message, saved);
  }

  Future<(DownloadPhase, String?, SavedFile?)> _run(_Run run) async {
    try {
      final SavedFile saved = switch (run.job) {
        final DirectDownloadJob job => await _runDirect(run, job),
        final MediaDownloadJob job => await _runMedia(run, job),
      };
      return (DownloadPhase.done, saved.uri, saved);
    } catch (e) {
      if (run.isCancelled) return (DownloadPhase.cancelled, null, null);
      return (DownloadPhase.failed, _explain(e), null);
    }
  }

  /// Makes the picture of a saved [job] and adds it to its row, if possible.
  Future<void> _addThumbnail(DownloadJob job, SavedFile saved) async {
    String? path;
    try {
      path = await _makeThumbnail?.call(job, saved);
    } catch (_) {}
    if (path == null) return;
    await _inOrder(
      () => _persist(
        () => _store.transition(
          jobId: job.id,
          from: DownloadState.saved,
          to: DownloadState.saved,
          thumbnailPath: path,
        ),
      ),
    );
  }

  Future<SavedFile> _runDirect(_Run run, DirectDownloadJob job) async {
    final Completer<SavedFile> saved = Completer<SavedFile>();
    SavedFile? savedFile;
    void fail(String error) {
      if (saved.isCompleted) return;
      saved.completeError(_DirectFailure(_explainDirect(error)));
    }

    unawaited(
      _direct
          .execute(
            job.request,
            onProgress: (double p) => _onProgress(run, p),
            onSaving: () => _enter(run, DownloadPhase.saving),
            onSaved: (SavedFile file) => savedFile = file,
            onComplete: (String path) {
              if (!saved.isCompleted) {
                saved.complete(savedFile ?? SavedFile(uri: path));
              }
            },
            onError: fail,
          )
          .then((_) {
            // Saving may outlast execute(); anything else has reported by now.
            if (run.phase != DownloadPhase.saving) fail('Download failed');
          }, onError: (Object e) => fail(e.toString())),
    );
    return saved.future;
  }

  Future<SavedFile> _runMedia(_Run run, MediaDownloadJob job) async {
    final String path = await _media.download(
      job,
      onProgress: (MediaProgress progress) {
        final double? fraction = progress.fraction;
        if (fraction == null) {
          _enter(run, DownloadPhase.merging);
        } else {
          _onProgress(run, fraction);
        }
      },
    );
    if (run.isCancelled) {
      await _media.discard(job);
      throw const MediaExtractionException(MediaFailure.cancelled);
    }
    _enter(run, DownloadPhase.saving);
    final SavedFile saved;
    try {
      saved = await _storage.saveToDownloads(
        path,
        mediaFileName(job.title, path.split('.').last),
      );
    } catch (e) {
      if (_isDiskFull(e)) {
        await _media.discard(_withoutInfoFile(job));
        throw _DirectFailure(_noSpaceText);
      }
      throw _DirectFailure(FailureCardDisplay.saveFailed.message);
    }
    await _media.discard(job);
    return saved;
  }

  /// [job] as [IMediaDownloader.discard] needs it to keep the info file, which
  /// a retry reads again.
  static MediaDownloadJob _withoutInfoFile(MediaDownloadJob job) =>
      MediaDownloadJob(
        id: job.id,
        title: job.title,
        pageUrl: job.pageUrl,
        infoFilePath: '',
        formatSelector: job.formatSelector,
        kind: job.kind,
      );

  void _onProgress(_Run run, double fraction) {
    final int percent = (fraction.clamp(0, 1) * 100).floor();
    if (run.phase != DownloadPhase.downloading || percent == run.percent) {
      return;
    }
    run.percent = percent;
    unawaited(
      _store
          .updateProgress(jobId: run.job.id, progress: percent / 100)
          .catchError((_) => false),
    );
    _report();
  }

  void _enter(_Run run, DownloadPhase phase) {
    if (run.phase == phase) return;
    run.phase = phase;
    _report();
  }

  /// Reports the running job.
  void _report() {
    final _Run? run = _running;
    if (run == null || !run.started) return;
    _onSnapshot(
      DownloadSnapshot(
        jobId: run.job.id,
        name: run.job.displayName,
        phase: run.phase,
        progress:
            run.phase == DownloadPhase.downloading ? run.percent / 100 : null,
        waiting: _jobs.length - 1,
      ),
    );
  }

  void _reportEnd(DownloadJob job, DownloadPhase phase, [String? message]) =>
      _onSnapshot(
        DownloadSnapshot(
          jobId: job.id,
          name: job.displayName,
          phase: phase,
          message: message,
          job: phase == DownloadPhase.failed ? job : null,
        ),
      );

  /// Calls [_onIdle] unless a job is queued or on its way into the queue.
  void _reportIdle() {
    if (!_looping && _jobs.isEmpty && _adding.isEmpty) _onIdle();
  }

  /// Runs [action] after every earlier store call.
  Future<T> _inOrder<T>(Future<T> Function() action) {
    final Future<T> result = _lastOp.then((_) => action());
    _lastOp = result.then((_) {}, onError: (_) {});
    return result;
  }

  /// Waits until every store call has ended, also those made meanwhile.
  Future<void> _storeSettled() async {
    Future<void>? seen;
    while (!identical(seen, _lastOp)) {
      seen = _lastOp;
      await seen;
    }
  }

  Future<void> _storeFailure(
    String jobId,
    DownloadState from,
    String? reason,
  ) async {
    final bool isWatched = await _isWatched?.call() ?? true;
    await _inOrder(
      () => _persist(
        () => _store.transition(
          jobId: jobId,
          from: from,
          to: DownloadState.failed,
          failureReason: reason,
          failureUnseen: !isWatched,
          finishedAtMs: DateTime.now().millisecondsSinceEpoch,
        ),
      ),
    );
  }

  Future<void> _deleteUnfinished(String jobId) => _persist(() async {
    for (final DownloadState state in <DownloadState>[
      DownloadState.waiting,
      DownloadState.running,
    ]) {
      if (await _store.deleteIfState(jobId: jobId, expectedState: state)) {
        return;
      }
    }
  });

  /// Tries [write] again when it throws: a row that stays unfinished starts
  /// its download again at the next open.
  static Future<void> _persist(Future<void> Function() write) async {
    for (int triesLeft = 2; ; triesLeft--) {
      try {
        return await write();
      } catch (_) {
        if (triesLeft == 0) return;
        await Future<void>.delayed(_retryDelay);
      }
    }
  }

  /// Without the error's own words, which hold the SQL and the job.
  static String _explainStore(Object error) => _isDiskFull(error)
      ? _noSpaceText
      : 'The download could not be stored on this phone.';

  static bool _isDiskFull(Object error) {
    final String text = error.toString();
    // The words of Linux and those of SQLite.
    return text.contains('No space left') || text.contains('disk is full');
  }

  static String _explainDirect(String error) {
    if (error == kWebPageInsteadOfVideo) return error;
    if (_isDiskFull(error)) return _noSpaceText;
    final String lower = error.toLowerCase();
    if (lower.contains('http 429') ||
        lower.contains('too many requests') ||
        lower.contains('rate-limit')) {
      return FailureCardDisplay.rateLimited.message;
    }
    if (lower.contains('http 403') ||
        lower.contains('http 410') ||
        lower.contains('expired')) {
      return FailureCardDisplay.linkExpired.message;
    }
    if (lower.contains('connection was lost') ||
        lower.contains('timed out') ||
        lower.contains('connection reset') ||
        lower.contains('connection refused') ||
        lower.contains('name resolution') ||
        lower.contains('network is unreachable') ||
        lower.contains('socketexception')) {
      return FailureCardDisplay.network.message;
    }
    if (lower.contains('save failed') || lower.contains('couldn’t save')) {
      return FailureCardDisplay.saveFailed.message;
    }
    if (lower.contains('encrypted') || lower.contains('drm')) {
      return FailureCardDisplay.drmProtected.message;
    }
    if (lower.contains('live stream') || lower.contains('this is live')) {
      return FailureCardDisplay.liveStream.message;
    }
    return FailureCardDisplay.downloadUnknown.message;
  }

  static String _explain(Object error) => switch (error) {
    _DirectFailure(:final String message) => message,
    MediaExtractionException(:final MediaFailure failure) =>
      FailureCardDisplay.forDownloadFailure(failure).message,
    _ => FailureCardDisplay.downloadUnknown.message,
  };
}

/// The job being worked on.
class _Run {
  _Run(this.job);

  final DownloadJob job;
  DownloadPhase phase = DownloadPhase.downloading;
  int percent = 0;
  bool started = false;
  bool isCancelled = false;
}

/// A failure whose [message] can be shown as it is.
class _DirectFailure implements Exception {
  const _DirectFailure(this.message);

  final String message;
}
