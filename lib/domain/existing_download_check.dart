import 'download_job.dart';
import 'download_record.dart';
import 'media_info.dart';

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

/// Checks whether [option] of the video identified by [videoKey] is already
/// downloading or already saved with its file still present.
///
/// [option] is null for a file address, which has no qualities to choose from.
///
/// Rows without a video identity never match another. A [DownloadState.waiting]
/// or [DownloadState.running] row with the same [videoKey] reports
/// [ExistingDownloadKind.alreadyDownloading] regardless of quality and takes
/// precedence over a saved match.
ExistingDownloadMatch checkExistingDownload({
  required Iterable<DownloadRecord> records,
  required String? videoKey,
  required MediaOption? option,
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
        _isSameChoice(record, option) &&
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

/// Whether [record] holds what choosing [option] would download.
bool _isSameChoice(DownloadRecord record, MediaOption? option) {
  final DownloadJob? job = record.job;
  if (job == null) return false;
  if (job is! MediaDownloadJob || option == null) {
    // The address of a file already says which file it is.
    return job is! MediaDownloadJob && option == null;
  }
  if (job.kind != option.kind) return false;
  if (option.kind == MediaOptionKind.audio) return true;
  // Unknown qualities all look the same, so only the same format counts.
  return option.quality == null && record.qualityLabel == null
      ? job.formatSelector == option.formatSelector
      : record.qualityLabel == option.quality;
}
