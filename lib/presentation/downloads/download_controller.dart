import 'dart:async';

import 'package:downloader/domain/download_job.dart';
import 'package:downloader/domain/download_request.dart';
import 'package:downloader/domain/download_snapshot.dart';
import 'package:downloader/domain/i_download_queue.dart';
import 'package:downloader/domain/i_file_downloader.dart';
import 'package:flutter/foundation.dart';

/// Drives the download progress bar and surfaces queue outcomes to the UI.
class DownloadController extends ChangeNotifier {
  /// Creates a controller connected to [_queue].
  DownloadController(
    this._queue, {
    required this.onMessage,
    required this.onRetryOffer,
    required this.onWebPageDetected,
  });

  final IDownloadQueue _queue;

  /// Shows a plain status message (e.g. saved path or stream starting).
  final ValueChanged<String> onMessage;

  /// Offers a retry action for a failed or interrupted [DownloadJob].
  final void Function(String message, DownloadJob? job) onRetryOffer;

  /// Handles a direct download URL that turned out to be a web page.
  ///
  /// Returns true when the caller handled the URL so no failure banner is shown.
  final bool Function(String url) onWebPageDetected;

  DownloadSnapshot? _current;
  StreamSubscription<DownloadSnapshot>? _subscription;
  bool _disposed = false;

  /// The download shown in the progress bar, if one is running.
  DownloadSnapshot? get current => _current;

  /// Subscribes to queue updates and offers downloads interrupted previously.
  void start() {
    _subscription = _queue.snapshots.listen(_onDownloadChanged);
    unawaited(_offerInterrupted());
  }

  @override
  void dispose() {
    _disposed = true;
    unawaited(_subscription?.cancel());
    _subscription = null;
    super.dispose();
  }

  /// Generates a unique job identifier.
  static String newJobId() => DateTime.now().microsecondsSinceEpoch.toString();

  /// Queues a direct or HLS download from a detected [req].
  Future<void> startDownload(DownloadRequest req) async {
    if (req.kind == VideoKind.hls && !_disposed) {
      onMessage('Downloading stream…');
    }
    await enqueue(DirectDownloadJob(id: newJobId(), request: req));
  }

  /// Queues [job], showing an optimistic progress state until the service emits.
  Future<void> enqueue(DownloadJob job) async {
    // Shown at once; the service takes a moment to start.
    if (_current == null) {
      _setCurrent(
        DownloadSnapshot(
          jobId: job.id,
          name: job.displayName,
          phase: DownloadPhase.downloading,
        ),
      );
    }
    try {
      await _queue.enqueue(job);
    } catch (e) {
      if (_disposed) return;
      if (_current?.jobId == job.id) _setCurrent(null);
      _showFailure(e is StateError ? e.message : e, job);
    }
  }

  /// Cancels the download currently shown, if any.
  void cancel() {
    final DownloadSnapshot? download = _current;
    if (download == null) return;
    unawaited(_queue.cancel(download.jobId));
  }

  /// Offers downloads that ended with the app or the phone itself.
  Future<void> _offerInterrupted() async {
    try {
      final List<DownloadJob> jobs = await _queue.takeInterrupted();
      if (_disposed) return;
      for (final DownloadJob job in jobs) {
        onRetryOffer('${job.displayName} did not finish', job);
      }
    } catch (_) {}
  }

  void _onDownloadChanged(DownloadSnapshot snapshot) {
    if (_disposed) return;
    if (!snapshot.phase.isFinal) {
      _setCurrent(snapshot);
      return;
    }
    if (_current?.jobId == snapshot.jobId) {
      _setCurrent(null);
    }
    final DownloadJob? job = snapshot.job;
    switch (snapshot.phase) {
      case DownloadPhase.done:
        onMessage('Saved: ${snapshot.message}');
      case DownloadPhase.failed:
        if (job is DirectDownloadJob &&
            snapshot.message == kWebPageInsteadOfVideo &&
            onWebPageDetected(job.request.url)) {
          return;
        }
        _showFailure(snapshot.message, job);
      default:
        break;
    }
  }

  void _showFailure(Object? reason, DownloadJob? job) =>
      onRetryOffer('Download failed: $reason', job);

  void _setCurrent(DownloadSnapshot? value) {
    _current = value;
    if (!_disposed) notifyListeners();
  }
}
