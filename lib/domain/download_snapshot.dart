/// Stage of a download.
enum DownloadPhase {
  /// Fetching the file.
  downloading,

  /// Putting picture and sound together, or converting.
  merging,

  /// Copying the finished file to Downloads; cannot be cancelled.
  saving,

  /// Saved.
  done,

  /// Ended with an error.
  failed,

  /// Stopped by the user.
  cancelled;

  /// Whether nothing more will happen.
  bool get isFinal => switch (this) {
    downloading || merging || saving => false,
    done || failed || cancelled => true,
  };
}

/// State of a download at one moment.
class DownloadSnapshot {
  /// Creates a snapshot.
  const DownloadSnapshot({
    required this.jobId,
    required this.name,
    required this.phase,
    this.progress,
    this.waiting = 0,
    this.message,
  });

  /// Restores a snapshot written by [toJson].
  factory DownloadSnapshot.fromJson(Map<String, dynamic> json) =>
      DownloadSnapshot(
        jobId: json['jobId'] as String,
        name: json['name'] as String,
        phase: DownloadPhase.values.byName(json['phase'] as String),
        progress: (json['progress'] as num?)?.toDouble(),
        waiting: json['waiting'] as int? ?? 0,
        message: json['message'] as String?,
      );

  /// Id of the job.
  final String jobId;

  /// Name shown to the user.
  final String name;

  /// Current stage.
  final DownloadPhase phase;

  /// Downloaded share (0–1), while downloading.
  final double? progress;

  /// Number of jobs waiting behind this one.
  final int waiting;

  /// Saved path when done, error text when failed.
  final String? message;

  /// Returns a JSON form for [DownloadSnapshot.fromJson].
  Map<String, Object?> toJson() => <String, Object?>{
    'jobId': jobId,
    'name': name,
    'phase': phase.name,
    'progress': progress,
    'waiting': waiting,
    'message': message,
  };
}
