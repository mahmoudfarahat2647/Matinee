import 'download_job.dart';
import 'download_record.dart';

/// Contract for persisting download rows across engines and app restarts.
///
/// Implementations share a single database across the screen and service
/// engines and must never close it. Every state mutation names the expected
/// state and reports whether exactly one row changed.
abstract class IDownloadStore {
  /// Inserts [job] as [DownloadState.waiting] at the end of the queue.
  ///
  /// If a row with [job.id] already exists in [DownloadState.failed] (a retry),
  /// it transitions back to [DownloadState.waiting] at the end of the queue and
  /// returns true. Returns false if the id is already active, waiting, or saved.
  Future<bool> addWaiting(
    DownloadJob job, {
    String? pageUrl,
    String? videoKey,
    String? thumbnailPath,
    int? durationMs,
    String? qualityLabel,
  });

  /// Inserts a link row in [DownloadState.reading] with no download job.
  ///
  /// Returns true when the row was inserted.
  Future<bool> addReading({
    required String id,
    required String pageUrl,
    required String title,
  });

  /// Returns the row with [jobId], or null when absent.
  Future<DownloadRecord?> get(String jobId);

  /// Returns rows whose state is in [states], ordered by queue position.
  Future<List<DownloadRecord>> listByState(Set<DownloadState> states);

  /// Returns true when at least one row is waiting or running.
  Future<bool> hasUnfinished();

  /// Changes [jobId] from [from] to [to] only if its current state is [from].
  ///
  /// Returns true when exactly one row changed.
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
  });

  /// Updates [progress] for [jobId] only while it is [DownloadState.running].
  ///
  /// Returns true when exactly one row changed.
  Future<bool> updateProgress({
    required String jobId,
    required double progress,
  });

  /// Deletes [jobId] only if its current state is [expectedState].
  ///
  /// Returns true when exactly one row deleted.
  Future<bool> deleteIfState({
    required String jobId,
    required DownloadState expectedState,
  });

  /// Returns failed rows nobody saw yet and marks them seen.
  ///
  /// Each failure is returned to one caller only.
  Future<List<DownloadRecord>> takeUnseenFailures();
}
