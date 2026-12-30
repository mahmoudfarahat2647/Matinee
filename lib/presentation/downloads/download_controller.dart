import 'dart:async';

import 'package:downloader/domain/download_job.dart';
import 'package:downloader/domain/download_record.dart';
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

  /// Offers a retry action for a failed [DownloadJob].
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

  /// Subscribes to queue updates, resumes unfinished downloads, and offers
  /// failures that nobody saw earlier.
  void start() {
    _subscription = _queue.snapshots.listen(_onDownloadChanged);
    unawaited(_restore());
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
  Future<void> startDownload(DownloadRequest req, {String? pageUrl}) async {
    if (req.kind == VideoKind.hls && !_disposed) {
      onMessage('Downloading stream…');
    }
    await enqueue(
      DirectDownloadJob(id: newJobId(), request: req, pageUrl: pageUrl),
    );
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

  Future<void> _restore() async {
    try {
      await _queue.resumeUnfinished();
    } catch (_) {}
    await _offerUnseenFailures();
  }

  /// Offers failures that happened while no screen was watching.
  Future<void> _offerUnseenFailures() async {
    try {
      final List<DownloadRecord> records = await _queue.takeUnseenFailures();
      if (_disposed) return;
      for (final DownloadRecord record in records) {
        final String reason = record.failureReason ?? '';
        final String message = reason.isEmpty
            ? '${record.job.displayName} did not finish'
            : 'Download failed: $reason';
        onRetryOffer(message, record.job);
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
