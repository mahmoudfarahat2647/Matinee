import 'dart:async';

import 'download_job.dart';
import 'download_record.dart';
import 'download_snapshot.dart';
import 'download_video_use_case.dart';
import 'i_download_store.dart';
import 'i_media_downloader.dart';
import 'i_media_extractor.dart';
import 'i_storage_gateway.dart';
import 'media_file_name.dart';

const String _noSpaceText = 'Not enough free space on this phone.';

/// Runs download jobs one after another, keeping their state in [IDownloadStore].
class DownloadWorker {
  /// Creates a worker reporting to [onSnapshot], and to [onIdle] each time
  /// the last job has ended.
  ///
  /// [isWatched] tells whether anyone sees a failure right now. Failures that
  /// nobody saw stay marked unseen in the store so the app can offer them when
  /// it is opened.
  DownloadWorker({
    required this._direct,
    required this._media,
    required this._storage,
    required this._store,
    required this._onSnapshot,
    required this._onIdle,
    this._isWatched,
  });

  final DownloadVideoUseCase _direct;
  final IMediaDownloader _media;
  final IStorageGateway _storage;
  final IDownloadStore _store;
  final void Function(DownloadSnapshot snapshot) _onSnapshot;
  final void Function() _onIdle;
  final Future<bool> Function()? _isWatched;

  /// Unfinished jobs in queue order; the first is running while [_running] is set.
  final List<DownloadJob> _jobs = <DownloadJob>[];

  /// Ids cancelled while [add] is still storing them as waiting.
  final Set<String> _cancelledPending = <String>{};

  _Run? _running;
  bool _looping = false;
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
          if (_running?.job.id == row.id ||
              _jobs.any((DownloadJob j) => j.id == row.id)) {
            continue;
          }
          _jobs.add(row.job);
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
  Future<void> add(DownloadJob job) {
    final Completer<void> done = Completer<void>();
    _lastOp = _lastOp.then((_) async {
      try {
        final bool stored = await _store.addWaiting(
          job,
          pageUrl: job is MediaDownloadJob ? job.pageUrl : null,
        );
        if (!stored) return;
        if (_cancelledPending.remove(job.id)) {
          await _store.deleteIfState(
            jobId: job.id,
            expectedState: DownloadState.waiting,
          );
          _onSnapshot(
            DownloadSnapshot(
              jobId: job.id,
              name: job.displayName,
              phase: DownloadPhase.cancelled,
            ),
          );
          return;
        }
        _jobs.add(job);
        _report();
        _startLoop();
      } catch (_) {
        // Leave the queue consistent if the store unexpectedly throws.
      } finally {
        done.complete();
      }
    });
    return done.future;
  }

  /// Stops or removes the job with [jobId]. Ignored while it is being saved.
  void cancel(String jobId) {
    final _Run? run = _running;
    if (run != null && run.job.id == jobId) {
      if (run.phase == DownloadPhase.saving || run.isCancelled) return;
      run.isCancelled = true;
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
      _cancelledPending.add(jobId);
      return;
    }
    final DownloadJob job = _jobs.removeAt(index);
    _queueDelete(job.id, DownloadState.waiting);
    _onSnapshot(
      DownloadSnapshot(
        jobId: job.id,
        name: job.displayName,
        phase: DownloadPhase.cancelled,
      ),
    );
    _report();
  }

  void _startLoop() {
    if (_looping) return;
    _looping = true;
    unawaited(_loop());
  }

  Future<void> _loop() async {
    while (true) {
      // Wait for pending queue/delete writes before inspecting the next job.
      await _lastOp;
      if (_jobs.isEmpty) break;
      final DownloadJob job = _jobs.first;
      final _Run run = _Run(job);
      _running = run;

      final bool movedToRunning = await _transition(
        jobId: job.id,
        from: DownloadState.waiting,
        to: DownloadState.running,
      );
      if (!movedToRunning || run.isCancelled) {
        if (movedToRunning) {
          await _deleteNow(job.id, DownloadState.running);
          _onSnapshot(
            DownloadSnapshot(
              jobId: job.id,
              name: job.displayName,
              phase: DownloadPhase.cancelled,
            ),
          );
        }
        _running = null;
        _jobs.remove(job);
        continue;
      }

      run.started = true;
      _report();
      final (DownloadPhase phase, String? message) = await _run(run);
      final int nowMs = DateTime.now().millisecondsSinceEpoch;
      final bool isFailed = phase == DownloadPhase.failed;
      switch (phase) {
        case DownloadPhase.done:
          await _transition(
            jobId: job.id,
            from: DownloadState.running,
            to: DownloadState.saved,
            progress: 1,
            fileUri: message,
            finishedAtMs: nowMs,
          );
        case DownloadPhase.cancelled:
          await _deleteNow(job.id, DownloadState.running);
        case DownloadPhase.failed:
          final bool watched = await _isWatched?.call() ?? true;
          await _transition(
            jobId: job.id,
            from: DownloadState.running,
            to: DownloadState.failed,
            failureReason: message,
            failureUnseen: !watched,
            finishedAtMs: nowMs,
          );
        default:
          break;
      }

      _running = null;
      _jobs.remove(job);
      _onSnapshot(
        DownloadSnapshot(
          jobId: job.id,
          name: job.displayName,
          phase: phase,
          message: message,
          job: isFailed ? job : null,
        ),
      );
    }
    await _lastOp;
    _looping = false;
    _onIdle();
  }

  Future<(DownloadPhase, String?)> _run(_Run run) async {
    try {
      final String saved = switch (run.job) {
        final DirectDownloadJob job => await _runDirect(run, job),
        final MediaDownloadJob job => await _runMedia(run, job),
      };
      return (DownloadPhase.done, saved);
    } catch (e) {
      if (run.isCancelled) return (DownloadPhase.cancelled, null);
      return (DownloadPhase.failed, _explain(e));
    }
  }

  Future<String> _runDirect(_Run run, DirectDownloadJob job) async {
    final Completer<String> saved = Completer<String>();
    void fail(String error) {
      if (saved.isCompleted) return;
      saved.completeError(
        _DirectFailure(_isDiskFull(error) ? _noSpaceText : error),
      );
    }

    unawaited(
      _direct
          .execute(
            job.request,
            onProgress: (double p) => _onProgress(run, p),
            onSaving: () => _enter(run, DownloadPhase.saving),
            onComplete: (String path) {
              if (!saved.isCompleted) saved.complete(path);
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

  Future<String> _runMedia(_Run run, MediaDownloadJob job) async {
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
    _enter(run, DownloadPhase.saving);
    final String saved;
    try {
      saved = await _storage.saveToDownloads(
        path,
        mediaFileName(job.title, path.split('.').last),
      );
    } catch (e) {
      if (_isDiskFull(e)) {
        await _media.discard(job);
        throw const _DirectFailure(_noSpaceText);
      }
      throw _DirectFailure('Save failed: $e');
    }
    await _media.discard(job);
    return saved;
  }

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

  Future<bool> _transition({
    required String jobId,
    required DownloadState from,
    required DownloadState to,
    double? progress,
    String? fileUri,
    String? failureReason,
    bool? failureUnseen,
    int? finishedAtMs,
  }) {
    final Completer<bool> result = Completer<bool>();
    _lastOp = _lastOp.then((_) async {
      try {
        result.complete(
          await _store.transition(
            jobId: jobId,
            from: from,
            to: to,
            progress: progress,
            fileUri: fileUri,
            failureReason: failureReason,
            failureUnseen: failureUnseen,
            finishedAtMs: finishedAtMs,
          ),
        );
      } catch (_) {
        result.complete(false);
      }
    });
    return result.future;
  }

  Future<void> _deleteNow(String jobId, DownloadState expectedState) {
    final Completer<void> done = Completer<void>();
    _lastOp = _lastOp.then((_) async {
      try {
        await _store.deleteIfState(jobId: jobId, expectedState: expectedState);
      } catch (_) {}
      done.complete();
    });
    return done.future;
  }

  void _queueDelete(String jobId, DownloadState expectedState) {
    _lastOp = _lastOp.then((_) async {
      try {
        await _store.deleteIfState(jobId: jobId, expectedState: expectedState);
      } catch (_) {}
    });
  }

  static bool _isDiskFull(Object error) =>
      error.toString().contains('No space left');

  static String _explain(Object error) => switch (error) {
    _DirectFailure(:final String message) => message,
    MediaExtractionException(:final MediaFailure failure, :final String detail) =>
      switch (failure) {
        MediaFailure.noSpace => _noSpaceText,
        MediaFailure.network =>
          'No connection to the site. Check your internet and try again.',
        MediaFailure.engineOutdated =>
          'The site refused the download. Updating yt-dlp usually fixes it.',
        _ => detail.isEmpty ? 'Download failed' : detail,
      },
    _ => error.toString(),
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
