import 'download_record.dart';

/// Outcome of checking whether a video is already saved or being downloaded.
enum ExistingDownloadKind {
  /// No matching download exists; download as usual.
  none,

  /// The same video is still waiting or running.
  alreadyDownloading,

  /// The same video in the same quality is saved and its file still exists.
  alreadyDownloaded,
}

/// Result of checking a video against existing download rows.
class ExistingDownloadMatch {
  /// No matching download exists.
  const ExistingDownloadMatch.none()
    : kind = ExistingDownloadKind.none,
      record = null;

  /// Creates a match for [record].
  const ExistingDownloadMatch({
    required this.kind,
    required this.record,
  });

  /// What was found.
  final ExistingDownloadKind kind;

  /// Matching row, or null when [kind] is [ExistingDownloadKind.none].
  final DownloadRecord? record;
}

/// Checks whether the video identified by [videoKey] and [qualityLabel] is
/// already downloading or already saved with its file still present.
///
/// Rows without a video identity never match another. A [DownloadState.waiting]
/// or [DownloadState.running] row with the same [videoKey] reports
/// [ExistingDownloadKind.alreadyDownloading] regardless of quality and takes
/// precedence over a saved match.
ExistingDownloadMatch checkExistingDownload({
  required Iterable<DownloadRecord> records,
  required String? videoKey,
  required String? qualityLabel,
  required bool Function(DownloadRecord record) fileExists,
}) {
  if (videoKey == null || videoKey.trim().isEmpty) {
    return const ExistingDownloadMatch.none();
  }

  DownloadRecord? savedMatch;
  for (final DownloadRecord record in records) {
    final String? recordKey = record.videoKey;
    if (recordKey == null ||
        recordKey.trim().isEmpty ||
        recordKey != videoKey) {
      continue;
    }
    if (record.state.isUnfinished) {
      return ExistingDownloadMatch(
        kind: ExistingDownloadKind.alreadyDownloading,
        record: record,
      );
    }
    if (savedMatch == null &&
        record.state == DownloadState.saved &&
        record.qualityLabel == qualityLabel &&
        fileExists(record)) {
      savedMatch = record;
    }
  }

  if (savedMatch != null) {
    return ExistingDownloadMatch(
      kind: ExistingDownloadKind.alreadyDownloaded,
      record: savedMatch,
    );
  }
  return const ExistingDownloadMatch.none();
}
