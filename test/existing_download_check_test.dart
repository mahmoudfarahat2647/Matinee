import 'package:downloader/domain/download_job.dart';
import 'package:downloader/domain/download_record.dart';
import 'package:downloader/domain/download_request.dart';
import 'package:downloader/domain/existing_download_check.dart';
import 'package:downloader/domain/media_info.dart';
import 'package:flutter_test/flutter_test.dart';

DownloadRecord _record({
  required String id,
  required DownloadState state,
  String? videoKey = 'youtube abc',
  String? qualityLabel = '720p',
  String? fileUri,
  MediaOptionKind kind = MediaOptionKind.video,
  String formatSelector = 'b',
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
    formatSelector: formatSelector,
    kind: kind,
    videoKey: videoKey,
    qualityLabel: qualityLabel,
  ),
);

MediaOption _video(String label, {String formatSelector = 'b'}) => MediaOption(
  kind: MediaOptionKind.video,
  label: label,
  container: 'MP4',
  formatSelector: formatSelector,
);

MediaOption _sound({String formatSelector = 'ba'}) => MediaOption(
  kind: MediaOptionKind.audio,
  label: 'Audio only',
  container: 'M4A',
  formatSelector: formatSelector,
);

ExistingDownloadMatch _check({
  required DownloadRecord saved,
  required MediaOption wanted,
}) => checkExistingDownload(
  records: <DownloadRecord>[saved],
  videoKey: 'youtube abc',
  option: wanted,
  fileExists: (_) => true,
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
        option: _video('720p'),
        fileExists: (DownloadRecord r) => r.id == '1',
      );
      expect(match.kind, ExistingDownloadKind.alreadyDownloaded);
      expect(match.record?.id, '1');
    });

    test('saved sound matches sound', () {
      final ExistingDownloadMatch match = _check(
        saved: _record(
          id: 'a1',
          state: DownloadState.saved,
          qualityLabel: null,
          kind: MediaOptionKind.audio,
          formatSelector: '140/ba',
        ),
        // The site may list another sound format by now.
        wanted: _sound(formatSelector: '139/ba'),
      );
      expect(match.kind, ExistingDownloadKind.alreadyDownloaded);
      expect(match.record?.id, 'a1');
    });

    test('saved sound does not match a video of unknown quality', () {
      final ExistingDownloadMatch match = _check(
        saved: _record(
          id: 'a1',
          state: DownloadState.saved,
          qualityLabel: null,
          kind: MediaOptionKind.audio,
        ),
        wanted: _video('HD'),
      );
      expect(match.kind, ExistingDownloadKind.none);
    });

    test('a saved video of unknown quality does not match sound', () {
      final ExistingDownloadMatch match = _check(
        saved: _record(
          id: 'v1',
          state: DownloadState.saved,
          qualityLabel: null,
        ),
        wanted: _sound(),
      );
      expect(match.kind, ExistingDownloadKind.none);
    });

    test('unknown qualities match only for the same format', () {
      final DownloadRecord saved = _record(
        id: 'v1',
        state: DownloadState.saved,
        qualityLabel: null,
        formatSelector: 'sd/b',
      );
      expect(
        _check(saved: saved, wanted: _video('SD', formatSelector: 'sd/b')).kind,
        ExistingDownloadKind.alreadyDownloaded,
      );
      expect(
        _check(saved: saved, wanted: _video('HD', formatSelector: 'hd/b')).kind,
        ExistingDownloadKind.none,
      );
    });

    test('a known quality matches whatever its format', () {
      final ExistingDownloadMatch match = _check(
        saved: _record(
          id: 'v1',
          state: DownloadState.saved,
          formatSelector: '136+140',
        ),
        wanted: _video('720p', formatSelector: '247+251'),
      );
      expect(match.kind, ExistingDownloadKind.alreadyDownloaded);
    });

    test('a file address matches without an option', () {
      const String address = 'https://example.com/clip.mp4';
      final DownloadRecord saved = DownloadRecord(
        id: 'd1',
        state: DownloadState.saved,
        position: 1,
        title: 'clip',
        videoKey: address,
        qualityLabel: '720p',
        fileUri: 'content://d/d1',
        job: DirectDownloadJob(
          id: 'd1',
          request: DownloadRequest(
            url: address,
            suggestedFileName: 'clip.mp4',
            detectedAt: DateTime(2026),
            qualityLabel: '720p',
          ),
        ),
      );
      final ExistingDownloadMatch match = checkExistingDownload(
        records: <DownloadRecord>[saved],
        videoKey: address,
        option: null,
        fileExists: (_) => true,
      );
      expect(match.kind, ExistingDownloadKind.alreadyDownloaded);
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
        option: _video('1080p'),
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
        option: _video('720p'),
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
        option: _video('720p'),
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
          option: _video('1080p'),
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
        option: _video('720p'),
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
        option: _video('720p'),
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
          option: _video('720p'),
          fileExists: (_) => true,
        );
        expect(match.kind, ExistingDownloadKind.none);
        expect(match.record, isNull);
      }
    });
  });
}
