import 'package:downloader/domain/download_job.dart';
import 'package:downloader/domain/download_record.dart';
import 'package:downloader/domain/download_request.dart';
import 'package:downloader/domain/media_info.dart';
import 'package:downloader/domain/saved_video_format.dart';
import 'package:flutter_test/flutter_test.dart';

DownloadRecord _record(
  String id, {
  int position = 1,
  int? finishedAtMs,
  int? durationMs,
  String? qualityLabel,
  int? sizeBytes,
  String? fileName,
  String? fileUri,
}) => DownloadRecord(
  id: id,
  state: DownloadState.saved,
  position: position,
  title: 'Video $id',
  job: DirectDownloadJob(
    id: id,
    request: DownloadRequest(
      url: 'https://example.com/$id.mp4',
      suggestedFileName: '$id.mp4',
      detectedAt: DateTime(2026),
    ),
  ),
  finishedAtMs: finishedAtMs,
  durationMs: durationMs,
  qualityLabel: qualityLabel,
  sizeBytes: sizeBytes,
  fileName: fileName,
  fileUri: fileUri,
);

void main() {
  group('SavedVideoFormat.containsArabic', () {
    test('detects Arabic text and ignores Latin text', () {
      expect(SavedVideoFormat.containsArabic('فيديو تجربة'), isTrue);
      expect(SavedVideoFormat.containsArabic('Flutter شرح'), isTrue);
      expect(SavedVideoFormat.containsArabic('Smoke clip 1080p'), isFalse);
      expect(SavedVideoFormat.containsArabic(''), isFalse);
    });
  });

  group('SavedVideoFormat.formatDuration', () {
    test('formats minutes/seconds and hours/minutes/seconds', () {
      expect(SavedVideoFormat.formatDuration(null), isNull);
      expect(SavedVideoFormat.formatDuration(0), isNull);
      expect(SavedVideoFormat.formatDuration(500), isNull);
      expect(SavedVideoFormat.formatDuration(65000), '1:05');
      expect(SavedVideoFormat.formatDuration(760000), '12:40');
      expect(SavedVideoFormat.formatDuration(3725000), '1:02:05');
    });
  });

  group('SavedVideoFormat.formatFileSize', () {
    test('formats bytes, KB, MB, and GB cleanly', () {
      expect(SavedVideoFormat.formatFileSize(null), isNull);
      expect(SavedVideoFormat.formatFileSize(0), isNull);
      expect(SavedVideoFormat.formatFileSize(512), '512 B');
      expect(SavedVideoFormat.formatFileSize(15 * 1024), '15 KB');
      expect(SavedVideoFormat.formatFileSize(12 * 1024 * 1024), '12.0 MB');
      expect(SavedVideoFormat.formatFileSize(402 * 1024 * 1024), '402 MB');
      expect(SavedVideoFormat.formatFileSize(2 * 1024 * 1024 * 1024), '2.0 GB');
    });
  });

  group('SavedVideoFormat.formatMetadata', () {
    test('joins only available parts without dangling separators', () {
      expect(
        SavedVideoFormat.formatMetadata(
          _record(
            '1',
            durationMs: 760000,
            qualityLabel: '720p',
            sizeBytes: 402 * 1024 * 1024,
          ),
        ),
        '12:40 · Good · 402 MB',
      );
      expect(
        SavedVideoFormat.formatMetadata(_record('2', qualityLabel: '1080p')),
        'Great',
      );
      expect(
        SavedVideoFormat.formatMetadata(_record('3', durationMs: 252000)),
        '4:12',
      );
      expect(SavedVideoFormat.formatMetadata(_record('4')), isNull);
    });
  });

  group('SavedVideoFormat.qualityName', () {
    test('uses the names of the choices, and the quality for the others', () {
      String? name(String? label) =>
          SavedVideoFormat.qualityName(_record('1', qualityLabel: label));
      expect(name('1080p'), 'Great');
      expect(name('1080p60'), 'Great');
      expect(name('720p'), 'Good');
      expect(name('480p'), 'Small');
      expect(name('2160p'), '2160p');
      expect(name('1440p60'), '1440p60');
      expect(name('360p'), '360p');
      expect(name(' HD '), 'HD');
      expect(name('  '), isNull);
      expect(name(null), isNull);
    });

    test('a download of the sound only is Sound', () {
      const DownloadRecord sound = DownloadRecord(
        id: 's',
        state: DownloadState.saved,
        position: 1,
        title: 'Song',
        job: MediaDownloadJob(
          id: 's',
          title: 'Song',
          pageUrl: 'https://example.com/s',
          infoFilePath: '',
          formatSelector: 'ba',
          kind: MediaOptionKind.audio,
        ),
        fileName: 'song.webm',
      );
      expect(SavedVideoFormat.qualityName(sound), 'Sound');
      expect(SavedVideoFormat.isAudio(sound), isTrue);
    });
  });

  group('SavedVideoFormat.isRightToLeft', () {
    test('follows the language of most words', () {
      expect(SavedVideoFormat.isRightToLeft('فيديو تجربة 2026'), isTrue);
      expect(SavedVideoFormat.isRightToLeft('Flutter شرح'), isTrue);
      expect(SavedVideoFormat.isRightToLeft('How to say مرحبا in Arabic'), isFalse);
      expect(SavedVideoFormat.isRightToLeft('Smoke clip 1080p'), isFalse);
      expect(SavedVideoFormat.isRightToLeft('123 !'), isFalse);
      expect(SavedVideoFormat.isRightToLeft(''), isFalse);
    });
  });

  group('SavedVideoFormat.sortNewestFirst', () {
    test('orders by finishedAtMs descending with position tie-breaker', () {
      final List<DownloadRecord> sorted = SavedVideoFormat.sortNewestFirst(
        <DownloadRecord>[
          _record('old', position: 1, finishedAtMs: 100),
          _record('newest', position: 2, finishedAtMs: 300),
          _record('tie-a', position: 3, finishedAtMs: 200),
          _record('tie-b', position: 4, finishedAtMs: 200),
        ],
      );
      expect(
        sorted.map((DownloadRecord r) => r.id).toList(),
        <String>['newest', 'tie-b', 'tie-a', 'old'],
      );
    });
  });

  group('SavedVideoFormat.isAudio', () {
    test('recognizes common audio extensions', () {
      expect(SavedVideoFormat.isAudio(_record('1', fileName: 'song.m4a')), isTrue);
      expect(SavedVideoFormat.isAudio(_record('2', fileUri: 'file:///a.mp3')), isTrue);
      expect(SavedVideoFormat.isAudio(_record('3', fileName: 'clip.mp4')), isFalse);
      expect(SavedVideoFormat.isAudio(_record('4')), isFalse);
    });
  });
}
