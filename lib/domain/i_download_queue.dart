import 'download_job.dart';
import 'download_snapshot.dart';

/// Contract for remembering unfinished jobs across app restarts.
abstract class IPendingJobStore {
  /// Returns the stored jobs; empty when there are none or they are damaged.
  Future<List<DownloadJob>> load();

  /// Replaces the stored jobs.
  Future<void> save(List<DownloadJob> jobs);
}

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

  /// Returns jobs that were cut short, for example by a restart, and forgets
  /// them.
  Future<List<DownloadJob>> takeInterrupted();
}
