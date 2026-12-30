import 'package:downloader/domain/download_job.dart';
import 'package:downloader/domain/download_record.dart';
import 'package:downloader/domain/existing_download_check.dart';
import 'package:downloader/domain/media_info.dart';
import 'package:flutter_test/flutter_test.dart';

DownloadRecord _record({
  required String id,
  required DownloadState state,
  String? videoKey = 'youtube abc',
  String? qualityLabel = '720p',
  String? fileUri,
}) => DownloadRecord(
  id: id,
  state: state,
  position: 1,
  title: 'Clip $id',
  videoKey: videoKey,
  qualityLabel: qualityLabel,
  fileUri: fileUri ?? (state == DownloadState.saved ? 'content://d/$id' : null),
  job: MediaDownloadJob(
    id: id,
    title: 'Clip $id',
    pageUrl: 'https://example.com/$id',
    infoFilePath: '/files/$id/info.json',
    formatSelector: 'b',
    kind: MediaOptionKind.video,
    videoKey: videoKey,
    qualityLabel: qualityLabel,
  ),
);

void main() {
  group('checkExistingDownload', () {
    test('reports already downloaded for same video, quality, and existing file', () {
      final DownloadRecord saved = _record(
        id: '1',
        state: DownloadState.saved,
        videoKey: 'youtube abc',
        qualityLabel: '720p',
      );
      final ExistingDownloadMatch match = checkExistingDownload(
        records: <DownloadRecord>[saved],
        videoKey: 'youtube abc',
        qualityLabel: '720p',
        fileExists: (DownloadRecord r) => r.id == '1',
      );
      expect(match.kind, ExistingDownloadKind.alreadyDownloaded);
      expect(match.record?.id, '1');
    });

    test('matches saved audio downloads when both quality labels are null', () {
      final DownloadRecord saved = _record(
        id: 'a1',
        state: DownloadState.saved,
        videoKey: 'youtube abc',
        qualityLabel: null,
      );
      final ExistingDownloadMatch match = checkExistingDownload(
        records: <DownloadRecord>[saved],
        videoKey: 'youtube abc',
        qualityLabel: null,
        fileExists: (_) => true,
      );
      expect(match.kind, ExistingDownloadKind.alreadyDownloaded);
      expect(match.record?.id, 'a1');
    });

    test('downloads as usual when saved in another quality', () {
      final DownloadRecord saved = _record(
        id: '1',
        state: DownloadState.saved,
        videoKey: 'youtube abc',
        qualityLabel: '720p',
      );
      bool called = false;
      final ExistingDownloadMatch match = checkExistingDownload(
        records: <DownloadRecord>[saved],
        videoKey: 'youtube abc',
        qualityLabel: '1080p',
        fileExists: (_) {
          called = true;
          return true;
        },
      );
      expect(match.kind, ExistingDownloadKind.none);
      expect(match.record, isNull);
      expect(called, isFalse);
    });

    test('downloads as usual when the saved file is gone', () {
      final DownloadRecord saved = _record(
        id: '1',
        state: DownloadState.saved,
        videoKey: 'youtube abc',
        qualityLabel: '720p',
      );
      final ExistingDownloadMatch match = checkExistingDownload(
        records: <DownloadRecord>[saved],
        videoKey: 'youtube abc',
        qualityLabel: '720p',
        fileExists: (_) => false,
      );
      expect(match.kind, ExistingDownloadKind.none);
      expect(match.record, isNull);
    });

    test('keeps checking later saved rows when an earlier file is gone', () {
      final DownloadRecord gone = _record(
        id: '1',
        state: DownloadState.saved,
        videoKey: 'youtube abc',
        qualityLabel: '720p',
      );
      final DownloadRecord present = _record(
        id: '2',
        state: DownloadState.saved,
        videoKey: 'youtube abc',
        qualityLabel: '720p',
      );
      final ExistingDownloadMatch match = checkExistingDownload(
        records: <DownloadRecord>[gone, present],
        videoKey: 'youtube abc',
        qualityLabel: '720p',
        fileExists: (DownloadRecord r) => r.id == '2',
      );
      expect(match.kind, ExistingDownloadKind.alreadyDownloaded);
      expect(match.record?.id, '2');
    });

    test('reports already downloading for waiting or running row in any quality', () {
      for (final DownloadState state in <DownloadState>[
        DownloadState.waiting,
        DownloadState.running,
      ]) {
        final DownloadRecord active = _record(
          id: 'w1',
          state: state,
          videoKey: 'youtube abc',
          qualityLabel: '480p',
        );
        final ExistingDownloadMatch match = checkExistingDownload(
          records: <DownloadRecord>[active],
          videoKey: 'youtube abc',
          qualityLabel: '1080p',
          fileExists: (_) => false,
        );
        expect(match.kind, ExistingDownloadKind.alreadyDownloading);
        expect(match.record?.id, 'w1');
      }
    });

    test('already downloading takes precedence over an existing saved copy', () {
      final DownloadRecord saved = _record(
        id: 's1',
        state: DownloadState.saved,
        videoKey: 'youtube abc',
        qualityLabel: '720p',
      );
      final DownloadRecord running = _record(
        id: 'r1',
        state: DownloadState.running,
        videoKey: 'youtube abc',
        qualityLabel: '1080p',
      );
      final ExistingDownloadMatch match = checkExistingDownload(
        records: <DownloadRecord>[saved, running],
        videoKey: 'youtube abc',
        qualityLabel: '720p',
        fileExists: (_) => true,
      );
      expect(match.kind, ExistingDownloadKind.alreadyDownloading);
      expect(match.record?.id, 'r1');
    });

    test('ignores failed rows', () {
      final DownloadRecord failed = _record(
        id: 'f1',
        state: DownloadState.failed,
        videoKey: 'youtube abc',
        qualityLabel: '720p',
      );
      final ExistingDownloadMatch match = checkExistingDownload(
        records: <DownloadRecord>[failed],
        videoKey: 'youtube abc',
        qualityLabel: '720p',
        fileExists: (_) => true,
      );
      expect(match.kind, ExistingDownloadKind.none);
    });

    test('a row without a video identity never matches another', () {
      final List<DownloadRecord> records = <DownloadRecord>[
        _record(id: 'n1', state: DownloadState.saved, videoKey: null),
        _record(id: 'n2', state: DownloadState.saved, videoKey: ''),
        _record(id: 'n3', state: DownloadState.saved, videoKey: '   '),
        _record(id: 'n4', state: DownloadState.running, videoKey: null),
      ];
      for (final String? queryKey in <String?>[null, '', '   ', 'youtube abc']) {
        final ExistingDownloadMatch match = checkExistingDownload(
          records: records,
          videoKey: queryKey,
          qualityLabel: '720p',
          fileExists: (_) => true,
        );
        expect(match.kind, ExistingDownloadKind.none);
        expect(match.record, isNull);
      }
    });
  });
}
