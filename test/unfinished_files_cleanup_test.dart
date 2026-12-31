import 'dart:io';

import 'package:downloader/domain/download_job.dart';
import 'package:downloader/domain/download_record.dart';
import 'package:downloader/domain/download_request.dart';
import 'package:downloader/domain/media_info.dart';
import 'package:downloader/infrastructure/unfinished_files_cleanup.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/in_process_download_queue.dart';

class _FailingStore extends MemoryDownloadStore {
  @override
  Future<List<DownloadRecord>> listByState(Set<DownloadState> states) async {
    throw StateError('database unreadable');
  }
}

/// Retries [retriedId] as soon as the failed rows were listed.
class _RetryingStore extends MemoryDownloadStore {
  _RetryingStore(this.retriedId);

  final String retriedId;

  @override
  Future<List<DownloadRecord>> listByState(Set<DownloadState> states) async {
    final List<DownloadRecord> listed = await super.listByState(states);
    final DownloadJob? job = rows[retriedId]?.job;
    if (job != null) await addWaiting(job);
    return listed;
  }
}

void main() {
  late Directory files;
  late Directory mediaDir;
  late Directory downloadsDir;
  late Directory thumbnailsDir;
  late MemoryDownloadStore store;
  int position = 0;

  final DateTime now = DateTime(2026, 12, 30, 12);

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

  void addRow({
    required String id,
    required DownloadState state,
    DownloadJob? job,
  }) {
    store.rows[id] = DownloadRecord(
      id: id,
      state: state,
      position: ++position,
      title: 'Clip $id',
      job: job,
    );
  }

  Directory createFolder(String name, int bytes) {
    final Directory folder = Directory('${mediaDir.path}/$name')
      ..createSync(recursive: true);
    final List<int> data = List<int>.filled(bytes, 1);
    File('${folder.path}/media.mp4.part').writeAsBytesSync(data);
    return folder;
  }

  File createInfo(String name, int bytes) {
    return File('${mediaDir.path}/$name')
      ..createSync(recursive: true)
      ..writeAsBytesSync(List<int>.filled(bytes, 1));
  }

  setUp(() {
    files = Directory.systemTemp.createTempSync('unfinished_files');
    mediaDir = Directory('${files.path}/media')..createSync(recursive: true);
    downloadsDir = Directory('${files.path}/downloads')
      ..createSync(recursive: true);
    thumbnailsDir = Directory('${files.path}/thumbnails')
      ..createSync(recursive: true);
    store = MemoryDownloadStore();
    position = 0;
  });

  tearDown(() {
    files.deleteSync(recursive: true);
  });

  UnfinishedFilesCleanup cleanup([MemoryDownloadStore? target]) =>
      UnfinishedFilesCleanup(
        store: target ?? store,
        filesDir: () async => files,
      );

  test('measures only what failed downloads left', () async {
    final Directory failedFolder = createFolder('failed', 1000);
    final File failedInfo = createInfo('info_failed.json', 200);
    addRow(
      id: 'failed',
      state: DownloadState.failed,
      job: mediaJob('failed'),
    );

    final Directory savedFolder = createFolder('saved', 300);
    createInfo('saved.json', 30);
    addRow(
      id: 'saved',
      state: DownloadState.saved,
      job: mediaJob('saved'),
    );

    final Directory waitingFolder = createFolder('waiting', 400);
    createInfo('waiting.json', 40);
    addRow(
      id: 'waiting',
      state: DownloadState.waiting,
      job: mediaJob('waiting'),
    );

    final Directory runningFolder = createFolder('running', 500);
    createInfo('running.json', 50);
    addRow(
      id: 'running',
      state: DownloadState.running,
      job: mediaJob('running'),
    );

    final File directTemp = File('${downloadsDir.path}/vd_1.tmp')
      ..writeAsBytesSync(List<int>.filled(600, 1));
    final File thumb = File('${thumbnailsDir.path}/failed.jpg')
      ..writeAsBytesSync(List<int>.filled(700, 1));

    expect(savedFolder.existsSync(), isTrue);
    expect(waitingFolder.existsSync(), isTrue);
    expect(runningFolder.existsSync(), isTrue);

    expect(await cleanup().sizeBytes(), 1200);
    expect(failedFolder.existsSync(), isTrue);
    expect(failedInfo.existsSync(), isTrue);
    expect(directTemp.existsSync(), isTrue);
    expect(thumb.existsSync(), isTrue);
  });

  test('does not count or delete files outside the media folder', () async {
    final Directory outside = Directory.systemTemp.createTempSync(
      'unfinished_outside',
    );
    addTearDown(() => outside.deleteSync(recursive: true));
    final File outsideInfo = File('${outside.path}/info_failed.json')
      ..writeAsBytesSync(List<int>.filled(250, 1));
    addRow(
      id: 'failed',
      state: DownloadState.failed,
      job: mediaJob('failed', infoPath: outsideInfo.path),
    );

    expect(await cleanup().sizeBytes(), 0);
    await cleanup().clear();
    expect(outsideInfo.existsSync(), isTrue);
  });

  test('clearing removes failed leftovers and keeps rows and videos', () async {
    final Directory failedFolder = createFolder('failed', 1000);
    final File failedInfo = createInfo('info_failed.json', 200);
    addRow(
      id: 'failed',
      state: DownloadState.failed,
      job: mediaJob('failed'),
    );

    final Directory failedDirectFolder = createFolder('failed_direct', 300);
    addRow(
      id: 'failed_direct',
      state: DownloadState.failed,
      job: directJob('failed_direct'),
    );

    final Directory savedFolder = createFolder('saved', 300);
    final File savedInfo = createInfo('saved.json', 30);
    addRow(
      id: 'saved',
      state: DownloadState.saved,
      job: mediaJob('saved'),
    );

    final Directory waitingFolder = createFolder('waiting', 400);
    final File waitingInfo = createInfo('waiting.json', 40);
    addRow(
      id: 'waiting',
      state: DownloadState.waiting,
      job: mediaJob('waiting'),
    );

    final File orphanInfo = createInfo('info_orphan.json', 50);
    final File thumb = File('${thumbnailsDir.path}/failed.jpg')
      ..writeAsBytesSync(List<int>.filled(700, 1));
    final File directTemp = File('${downloadsDir.path}/vd_1.tmp')
      ..writeAsBytesSync(List<int>.filled(600, 1));
    final File readingLink = createInfo('info_reading.json', 60);
    addRow(id: 'reading', state: DownloadState.reading);

    await cleanup().clear();

    expect(failedFolder.existsSync(), isFalse);
    expect(failedInfo.existsSync(), isFalse);
    expect(failedDirectFolder.existsSync(), isFalse);
    expect(savedFolder.existsSync(), isTrue);
    expect(savedInfo.existsSync(), isTrue);
    expect(waitingFolder.existsSync(), isTrue);
    expect(waitingInfo.existsSync(), isTrue);
    expect(orphanInfo.existsSync(), isTrue);
    expect(readingLink.existsSync(), isTrue);
    expect(thumb.existsSync(), isTrue);
    expect(directTemp.existsSync(), isTrue);

    expect(store.rows['failed']?.state, DownloadState.failed);
    expect(store.rows['failed_direct']?.state, DownloadState.failed);
    expect(store.rows['saved']?.state, DownloadState.saved);
    expect(store.rows['waiting']?.state, DownloadState.waiting);
    expect(await cleanup().sizeBytes(), 0);
  });

  test('does not count a shared info file twice', () async {
    final File sharedInfo = createInfo('info_shared.json', 120);
    addRow(
      id: 'one',
      state: DownloadState.failed,
      job: mediaJob('one', infoPath: sharedInfo.path),
    );
    addRow(
      id: 'two',
      state: DownloadState.failed,
      job: mediaJob('two', infoPath: sharedInfo.path),
    );

    expect(await cleanup().sizeBytes(), 120);
    await cleanup().clear();
    expect(sharedInfo.existsSync(), isFalse);
  });

  test('a download retried meanwhile keeps its files', () async {
    store = _RetryingStore('retried');
    final Directory failedFolder = createFolder('failed', 100);
    addRow(
      id: 'failed',
      state: DownloadState.failed,
      job: mediaJob('failed'),
    );
    final Directory retriedFolder = createFolder('retried', 100);
    final File retriedInfo = createInfo('info_retried.json', 10);
    addRow(
      id: 'retried',
      state: DownloadState.failed,
      job: mediaJob('retried'),
    );

    await cleanup().clear();

    expect(failedFolder.existsSync(), isFalse);
    expect(retriedFolder.existsSync(), isTrue);
    expect(retriedInfo.existsSync(), isTrue);
  });

  test('unreadable database measures zero and deletes nothing', () async {
    final Directory failedFolder = createFolder('failed', 1000);
    final File failedInfo = createInfo('info_failed.json', 200);
    addRow(
      id: 'failed',
      state: DownloadState.failed,
      job: mediaJob('failed'),
    );

    expect(await cleanup(_FailingStore()).sizeBytes(), 0);
    await cleanup(_FailingStore()).clear();
    expect(failedFolder.existsSync(), isTrue);
    expect(failedInfo.existsSync(), isTrue);
  });
}
