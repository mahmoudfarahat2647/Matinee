import 'download_record.dart';

final RegExp _arabicChars = RegExp(
  r'[\u0600-\u06FF\u0750-\u077F\u08A0-\u08FF\uFB50-\uFDFF\uFE70-\uFEFF]',
);

/// Pure formatting and ordering helpers for saved videos on Home.
class SavedVideoFormat {
  const SavedVideoFormat._();

  /// Returns true when [text] contains any Arabic script character.
  static bool containsArabic(String text) => _arabicChars.hasMatch(text);

  /// Formats [durationMs] as `m:ss` or `h:mm:ss`, or null when unavailable.
  static String? formatDuration(int? durationMs) {
    if (durationMs == null || durationMs <= 0) return null;
    final int totalSeconds = durationMs ~/ 1000;
    if (totalSeconds <= 0) return null;
    final int hours = totalSeconds ~/ 3600;
    final int minutes = (totalSeconds % 3600) ~/ 60;
    final int seconds = totalSeconds % 60;
    final String ss = seconds.toString().padLeft(2, '0');
    if (hours > 0) {
      final String mm = minutes.toString().padLeft(2, '0');
      return '$hours:$mm:$ss';
    }
    return '$minutes:$ss';
  }

  /// Formats [sizeBytes] into a short human-readable string, or null when missing.
  static String? formatFileSize(int? sizeBytes) {
    if (sizeBytes == null || sizeBytes <= 0) return null;
    const int kb = 1024;
    const int mb = 1024 * kb;
    const int gb = 1024 * mb;
    if (sizeBytes >= gb) {
      return '${(sizeBytes / gb).toStringAsFixed(1)} GB';
    }
    if (sizeBytes >= mb) {
      final double value = sizeBytes / mb;
      return value >= 100
          ? '${value.round()} MB'
          : '${value.toStringAsFixed(1)} MB';
    }
    if (sizeBytes >= kb) {
      return '${(sizeBytes / kb).round()} KB';
    }
    return '$sizeBytes B';
  }

  /// Joins the available metadata parts (`duration · quality · size`) with ` · `.
  ///
  /// Returns null when none of the values are present.
  static String? formatMetadata(DownloadRecord record, {bool includeSize = true}) {
    final List<String> parts = <String>[];
    final String? duration = formatDuration(record.durationMs);
    if (duration != null) parts.add(duration);
    final String? quality = record.qualityLabel?.trim();
    if (quality != null && quality.isNotEmpty) parts.add(quality);
    if (includeSize) {
      final String? size = formatFileSize(record.sizeBytes);
      if (size != null) parts.add(size);
    }
    return parts.isEmpty ? null : parts.join(' · ');
  }

  /// Returns saved [records] ordered newest first.
  static List<DownloadRecord> sortNewestFirst(List<DownloadRecord> records) {
    final List<DownloadRecord> sorted = List<DownloadRecord>.of(records);
    sorted.sort((DownloadRecord a, DownloadRecord b) {
      final int byFinish = (b.finishedAtMs ?? 0).compareTo(a.finishedAtMs ?? 0);
      if (byFinish != 0) return byFinish;
      return b.position.compareTo(a.position);
    });
    return sorted;
  }

  /// Best-effort check whether [record] looks like an audio-only file.
  static bool isAudio(DownloadRecord record) {
    final String? name = record.fileName ?? record.fileUri;
    if (name == null) return false;
    final String lower = name.toLowerCase();
    return lower.endsWith('.m4a') ||
        lower.endsWith('.mp3') ||
        lower.endsWith('.opus') ||
        lower.endsWith('.ogg') ||
        lower.endsWith('.wav') ||
        lower.endsWith('.flac');
  }
}
