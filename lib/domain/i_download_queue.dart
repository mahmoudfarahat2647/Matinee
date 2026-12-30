import 'download_job.dart';
import 'download_record.dart';
import 'download_snapshot.dart';

/// Contract for handing downloads to whatever runs them.
///
/// Downloads belong to the queue, not to the page that started them.
abstract class IDownloadQueue {
  /// State changes of all downloads.
  ///
  /// A new listener first receives the running download, if there is one.
  Stream<DownloadSnapshot> get snapshots;

  /// Adds [job]; it starts when the ones before it ended.
  Future<void> enqueue(DownloadJob job);

  /// Stops the job with [jobId], or removes it if it is still waiting.
  Future<void> cancel(String jobId);

  /// Starts the download service if unfinished rows remain and it is stopped.
  Future<void> resumeUnfinished();

  /// Returns failures that happened while no screen was watching, once each.
  Future<List<DownloadRecord>> takeUnseenFailures();
}
