import 'dart:async';

import 'download_job.dart';
import 'download_snapshot.dart';
import 'download_video_use_case.dart';
import 'i_download_queue.dart';
import 'i_media_downloader.dart';
import 'i_media_extractor.dart';
import 'i_storage_gateway.dart';
import 'media_file_name.dart';

const String _noSpaceText = 'Not enough free space on this phone.';

/// Runs download jobs one after another.
class DownloadWorker {
  /// Creates a worker reporting to [onSnapshot], and to [onIdle] each time
  /// the last job has ended.
  ///
  /// [isWatched] tells whether anyone sees a failure right now. Failures that
  /// nobody saw stay stored, so the app can offer them when it is opened.
  DownloadWorker({
    required this._direct,
    required this._media,
    required this._storage,
    required this._pending,
    required this._onSnapshot,
    required this._onIdle,
    this._isWatched,
  });

  final DownloadVideoUseCase _direct;
  final IMediaDownloader _media;
  final IStorageGateway _storage;
  final IPendingJobStore _pending;
  final void Function(DownloadSnapshot snapshot) _onSnapshot;
  final void Function() _onIdle;
  final Future<bool> Function()? _isWatched;

  /// Unfinished jobs; the first is running while [_running] is set.
  final List<DownloadJob> _jobs = <DownloadJob>[];
  final List<DownloadJob> _unseenFailures = <DownloadJob>[];
  _Run? _running;
  bool _looping = false;
  Future<void> _lastSave = Future<void>.value();

  /// Queues [job]; completes once it is stored.
  Future<void> add(DownloadJob job) async {
    _jobs.add(job);
    final Future<void> stored = _store();
    _report();
    if (!_looping) {
      _looping = true;
      unawaited(_loop());
    }
    await stored;
  }

  /// Stops or removes the job with [jobId]. Ignored while it is being saved.
  void cancel(String jobId) {
    final _Run? run = _running;
    if (run != null && run.job.id == jobId) {
      if (run.phase == DownloadPhase.saving || run.isCancelled) return;
      run.isCancelled = true;
      switch (run.job) {
        case DirectDownloadJob():
          _direct.cancel();
        case MediaDownloadJob():
          _media.cancel();
      }
      return;
    }
    final int index = _jobs.indexWhere((DownloadJob j) => j.id == jobId);
    if (index < 0) return;
    final DownloadJob job = _jobs.removeAt(index);
    unawaited(_store());
    _onSnapshot(
      DownloadSnapshot(
        jobId: job.id,
        name: job.displayName,
        phase: DownloadPhase.cancelled,
      ),
    );
    _report();
  }

  Future<void> _loop() async {
    while (true) {
      // A job is on disk before it starts, and off it before going idle.
      await _lastSave;
      if (_jobs.isEmpty) break;
      final _Run run = _Run(_jobs.first);
      _running = run;
      _report();
      final (DownloadPhase phase, String? message) = await _run(run);
      final bool isFailed = phase == DownloadPhase.failed;
      if (isFailed && !(await _isWatched?.call() ?? true)) {
        _unseenFailures.add(run.job);
      }
      _running = null;
      _jobs.remove(run.job);
      unawaited(_store());
      _onSnapshot(
        DownloadSnapshot(
          jobId: run.job.id,
          name: run.job.displayName,
          phase: phase,
          message: message,
          job: isFailed ? run.job : null,
        ),
      );
    }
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
    if (run == null) return;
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

  Future<void> _store() {
    final List<DownloadJob> jobs = <DownloadJob>[..._unseenFailures, ..._jobs];
    return _lastSave = _lastSave
        .then((_) => _pending.save(jobs))
        // Not being able to offer a retry later must not stop a download.
        .catchError((_) {});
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
  bool isCancelled = false;
}

/// A failure whose [message] can be shown as it is.
class _DirectFailure implements Exception {
  const _DirectFailure(this.message);

  final String message;
}
