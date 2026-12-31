import 'download_job.dart';
import 'download_record.dart';
import 'media_info.dart';

final RegExp _arabicChars = RegExp(
  r'[\u0600-\u06FF\u0750-\u077F\u08A0-\u08FF\uFB50-\uFDFF\uFE70-\uFEFF]',
);

final RegExp _latinChars = RegExp('[A-Za-z]');
final RegExp _spaces = RegExp(r'\s+');
final RegExp _qualityLines = RegExp(r'^(\d+)p\d*$');

/// Pure formatting and ordering helpers for saved videos on Home.
class SavedVideoFormat {
  const SavedVideoFormat._();

  /// Returns true when [text] contains any Arabic script character.
  static bool containsArabic(String text) => _arabicChars.hasMatch(text);

  /// Whether [text] reads from the right.
  ///
  /// True when more than 40% of its words are Arabic, so that one Arabic word
  /// does not turn an English title around, nor one English word an Arabic one.
  static bool isRightToLeft(String text) {
    int arabic = 0;
    int latin = 0;
    for (final String word in text.split(_spaces)) {
      if (containsArabic(word)) {
        arabic++;
      } else if (_latinChars.hasMatch(word)) {
        latin++;
      }
    }
    return arabic > 0 && arabic / (arabic + latin) > 0.4;
  }

  /// Name of the quality [record] was saved in, or null when unknown.
  ///
  /// 1080p, 720p, 480p and sound go by the names they are chosen by
  /// (`1080p60` counts as `1080p`); any other quality keeps its own.
  static String? qualityName(DownloadRecord record) {
    if (_isSoundOnly(record)) return 'Sound';
    final String label = record.qualityLabel?.trim() ?? '';
    if (label.isEmpty) return null;
    return switch (_qualityLines.firstMatch(label)?.group(1)) {
      '1080' => 'Great',
      '720' => 'Good',
      '480' => 'Small',
      _ => label,
    };
  }

  static bool _isSoundOnly(DownloadRecord record) => switch (record.job) {
    MediaDownloadJob(:final MediaOptionKind kind) =>
      kind == MediaOptionKind.audio,
    DirectDownloadJob() || null => false,
  };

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
    final String? quality = qualityName(record);
    if (quality != null) parts.add(quality);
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
    if (_isSoundOnly(record)) return true;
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
