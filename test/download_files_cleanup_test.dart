import 'dart:io';

import 'package:downloader/domain/download_job.dart';
import 'package:downloader/domain/download_record.dart';
import 'package:downloader/domain/download_request.dart';
import 'package:downloader/domain/media_info.dart';
import 'package:downloader/infrastructure/download_files_cleanup.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/in_process_download_queue.dart';

class _FailingStore extends MemoryDownloadStore {
  @override
  Future<List<DownloadRecord>> listByState(Set<DownloadState> states) async {
    throw StateError('database unreadable');
  }
}

void main() {
  late Directory files;
  late Directory mediaDir;
  late Directory downloadsDir;
  late Directory thumbnailsDir;
  late MemoryDownloadStore store;
  final DateTime now = DateTime(2026, 12, 30, 12);
  final DateTime threeDaysAgo = now.subtract(const Duration(days: 3));
  final DateTime oneDayAgo = now.subtract(const Duration(days: 1));

  MediaDownloadJob mediaJob(String id, {String? infoPath}) => MediaDownloadJob(
    id: id,
    title: 'Clip $id',
    pageUrl: 'https://example.com/$id',
    infoFilePath: infoPath ?? '${mediaDir.path}/info_$id.json',
    formatSelector: 'best',
    kind: MediaOptionKind.video,
  );

  DirectDownloadJob directJob(String id) => DirectDownloadJob(
    id: id,
    request: DownloadRequest(
      url: 'https://example.com/$id.mp4',
      suggestedFileName: '$id.mp4',
      detectedAt: now,
    ),
  );

  Directory createJobFolder(String id, {DateTime? modified}) {
    final Directory dir = Directory('${mediaDir.path}/$id')
      ..createSync(recursive: true);
    final File part = File('${dir.path}/media.mp4.part')
      ..writeAsStringSync('part');
    if (modified != null) {
      part.setLastModifiedSync(modified);
      Process.runSync('touch', <String>[
        '-m',
        '-d',
        modified.toUtc().toIso8601String(),
        dir.path,
      ]);
    }
    return dir;
  }

  File createInfoFile(String name, {DateTime? modified}) {
    final File file = File('${mediaDir.path}/$name')
      ..createSync(recursive: true)
      ..writeAsStringSync('{}');
    if (modified != null) file.setLastModifiedSync(modified);
    return file;
  }

  setUp(() {
    files = Directory.systemTemp.createTempSync('cleanup_files');
    mediaDir = Directory('${files.path}/media')..createSync(recursive: true);
    downloadsDir = Directory('${files.path}/downloads')
      ..createSync(recursive: true);
    thumbnailsDir = Directory('${files.path}/thumbnails')
      ..createSync(recursive: true);
    store = MemoryDownloadStore();
  });

  tearDown(() => files.deleteSync(recursive: true));

  Future<void> clean([MemoryDownloadStore? target]) =>
      DownloadFilesCleanup.cleanUpAtStart(
        store: target ?? store,
        filesDir: () async => files,
        now: () => now,
      );

  test('deletes nothing when the database cannot be read', () async {
    final Directory orphan = createJobFolder('orphan');
    final File oldInfo = createInfoFile('info_old.json', modified: threeDaysAgo);
    final File leftoverDirect = File('${downloadsDir.path}/vd_1.tmp')
      ..writeAsStringSync('x');
    final File thumb = File('${thumbnailsDir.path}/j1.jpg')
      ..writeAsStringSync('jpg');

    await clean(_FailingStore());

    expect(orphan.existsSync(), isTrue);
    expect(oldInfo.existsSync(), isTrue);
    expect(leftoverDirect.existsSync(), isTrue);
    expect(thumb.existsSync(), isTrue);
  });

  test('keeps waiting and running download folders however old', () async {
    final File waitingInfo = createInfoFile(
      'info_waiting.json',
      modified: threeDaysAgo,
    );
    final File runningInfo = createInfoFile(
      'info_running.json',
      modified: threeDaysAgo,
    );
    final Directory waitingFolder = createJobFolder(
      'waiting_job',
      modified: threeDaysAgo,
    );
    final Directory runningFolder = createJobFolder(
      'running_job',
      modified: threeDaysAgo,
    );
    await store.addWaiting(mediaJob('waiting_job', infoPath: waitingInfo.path));
    await store.addWaiting(mediaJob('running_job', infoPath: runningInfo.path));
    await store.transition(
      jobId: 'running_job',
      from: DownloadState.waiting,
      to: DownloadState.running,
    );

    await clean();

    expect(waitingFolder.existsSync(), isTrue);
    expect(runningFolder.existsSync(), isTrue);
    expect(waitingInfo.existsSync(), isTrue);
    expect(runningInfo.existsSync(), isTrue);
  });

  test('keeps failed folders for 2 days and deletes older ones', () async {
    final File recentInfo = createInfoFile(
      'info_recent.json',
      modified: threeDaysAgo,
    );
    final File oldInfo = createInfoFile('info_old.json', modified: oneDayAgo);
    final Directory recentFolder = createJobFolder(
      'failed_recent',
      modified: threeDaysAgo,
    );
    final Directory oldFolder = createJobFolder(
      'failed_old',
      modified: oneDayAgo,
    );
    final Directory unknownOldFolder = createJobFolder(
      'failed_unknown_old',
      modified: threeDaysAgo,
    );
    final Directory unknownRecentFolder = createJobFolder(
      'failed_unknown_recent',
      modified: oneDayAgo,
    );

    await store.addWaiting(mediaJob('failed_recent', infoPath: recentInfo.path));
    await store.transition(
      jobId: 'failed_recent',
      from: DownloadState.waiting,
      to: DownloadState.running,
    );
    await store.transition(
      jobId: 'failed_recent',
      from: DownloadState.running,
      to: DownloadState.failed,
      finishedAtMs: oneDayAgo.millisecondsSinceEpoch,
    );

    await store.addWaiting(mediaJob('failed_old', infoPath: oldInfo.path));
    await store.transition(
      jobId: 'failed_old',
      from: DownloadState.waiting,
      to: DownloadState.running,
    );
    await store.transition(
      jobId: 'failed_old',
      from: DownloadState.running,
      to: DownloadState.failed,
      finishedAtMs: threeDaysAgo.millisecondsSinceEpoch,
    );

    await store.addWaiting(mediaJob('failed_unknown_old'));
    await store.transition(
      jobId: 'failed_unknown_old',
      from: DownloadState.waiting,
      to: DownloadState.running,
    );
    await store.transition(
      jobId: 'failed_unknown_old',
      from: DownloadState.running,
      to: DownloadState.failed,
    );

    await store.addWaiting(mediaJob('failed_unknown_recent'));
    await store.transition(
      jobId: 'failed_unknown_recent',
      from: DownloadState.waiting,
      to: DownloadState.running,
    );
    await store.transition(
      jobId: 'failed_unknown_recent',
      from: DownloadState.running,
      to: DownloadState.failed,
    );

    await clean();

    expect(recentFolder.existsSync(), isTrue);
    expect(recentInfo.existsSync(), isTrue);
    expect(oldFolder.existsSync(), isFalse);
    expect(oldInfo.existsSync(), isFalse);
    expect(unknownOldFolder.existsSync(), isFalse);
    expect(unknownRecentFolder.existsSync(), isTrue);
  });

  test('deletes orphan and saved download folders immediately', () async {
    final Directory orphan = createJobFolder('orphan', modified: now);
    final Directory savedFolder = createJobFolder('saved_job', modified: now);
    final File savedInfo = createInfoFile('info_saved.json', modified: now);
    await store.addWaiting(mediaJob('saved_job', infoPath: savedInfo.path));
    await store.transition(
      jobId: 'saved_job',
      from: DownloadState.waiting,
      to: DownloadState.running,
    );
    await store.transition(
      jobId: 'saved_job',
      from: DownloadState.running,
      to: DownloadState.saved,
      finishedAtMs: now.millisecondsSinceEpoch,
    );

    await clean();

    expect(orphan.existsSync(), isFalse);
    expect(savedFolder.existsSync(), isFalse);
    expect(savedInfo.existsSync(), isFalse);
  });

  test('deletes unchosen info files only after 2 days', () async {
    final File oldUnchosen = createInfoFile(
      'info_old.json',
      modified: threeDaysAgo,
    );
    final File freshUnchosen = createInfoFile(
      'info_fresh.json',
      modified: oneDayAgo,
    );

    await clean();

    expect(oldUnchosen.existsSync(), isFalse);
    expect(freshUnchosen.existsSync(), isTrue);
  });

  test('deletes all leftover direct and HLS temp files', () async {
    await store.addWaiting(directJob('d1'));
    final File directTmp = File('${downloadsDir.path}/vd_123.tmp')
      ..writeAsStringSync('tmp');
    final File hlsOut = File('${downloadsDir.path}/vd_hls_123.ts')
      ..writeAsStringSync('ts');
    final Directory hlsWork = Directory('${downloadsDir.path}/hls_123')
      ..createSync(recursive: true);
    File('${hlsWork.path}/seg_0.part').writeAsStringSync('seg');

    await clean();

    expect(directTmp.existsSync(), isFalse);
    expect(hlsOut.existsSync(), isFalse);
    expect(hlsWork.existsSync(), isFalse);
  });

  test('never deletes filesDir/thumbnails', () async {
    final File thumb = File('${thumbnailsDir.path}/old_job.jpg')
      ..writeAsStringSync('jpeg')
      ..setLastModifiedSync(threeDaysAgo);

    await clean();

    expect(thumb.existsSync(), isTrue);
  });
}
