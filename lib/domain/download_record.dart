import 'download_job.dart';

/// Stored state of a row in the downloads database.
///
/// Reading-the-link rows are owned by the screen before a download job exists;
/// paused and waiting-for-Wi-Fi arrive in 1.3 and 1.4.
enum DownloadState {
  /// Reading a link before a download job exists.
  reading,

  /// Waiting for its turn to run.
  waiting,

  /// Currently downloading, merging, or saving.
  running,

  /// Ended with an error; stays with its reason.
  failed,

  /// Saved to Downloads.
  saved;

  /// Whether the service still owns this row as active or queued work.
  bool get isUnfinished => this == waiting || this == running;
}

/// One row of the `downloads` table.
class DownloadRecord {
  /// Creates a record.
  const DownloadRecord({
    required this.id,
    required this.state,
    required this.position,
    required this.title,
    this.job,
    this.pageUrl,
    this.videoKey,
    this.thumbnailPath,
    this.durationMs,
    this.qualityLabel,
    this.progress,
    this.failureReason,
    this.failureUnseen = false,
    this.useMobileDataOnce = false,
    this.removeAtMs,
    this.fileUri,
    this.fileName,
    this.sizeBytes,
    this.finishedAtMs,
  });

  /// Unique download id, matching [DownloadJob.id] when [job] is present.
  final String id;

  /// Current stored state.
  final DownloadState state;

  /// Queue ordering value; lower runs earlier.
  final int position;

  /// Display title at the time the row was created.
  final String title;

  /// Serialized download job needed to run or retry it, or null for a link.
  final DownloadJob? job;

  /// Source page address, when known.
  final String? pageUrl;

  /// Video identity (site + id for yt-dlp, cleaned URL for browser videos).
  final String? videoKey;

  /// Local path to a cached thumbnail copy, if any.
  final String? thumbnailPath;

  /// Video duration in milliseconds, if known.
  final int? durationMs;

  /// Chosen quality label, if any.
  final String? qualityLabel;

  /// Downloaded share (0–1), while running or finished.
  final double? progress;

  /// Human-readable error when [state] is [DownloadState.failed].
  final String? failureReason;

  /// True when a failure occurred while no screen was watching.
  final bool failureUnseen;

  /// Whether this row bypasses Wi-Fi-only for one run.
  final bool useMobileDataOnce;

  /// Epoch milliseconds when a cancelled row should be purged (for undo).
  final int? removeAtMs;

  /// Saved file URI or path when [state] is [DownloadState.saved].
  final String? fileUri;

  /// Saved display file name when known.
  final String? fileName;

  /// Saved file size in bytes when known.
  final int? sizeBytes;

  /// Epoch milliseconds when the download finished or failed.
  final int? finishedAtMs;
}
