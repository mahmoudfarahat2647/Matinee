import 'dart:io';
import 'dart:isolate';

import 'package:downloader/domain/download_job.dart';
import 'package:downloader/domain/download_record.dart';
import 'package:downloader/domain/download_request.dart';
import 'package:downloader/domain/media_info.dart';
import 'package:downloader/infrastructure/sqflite_download_store.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

Future<void> _writeBatch(String dbPath, String prefix, int count) async {
  sqfliteFfiInit();
  final SqfliteDownloadStore store = SqfliteDownloadStore(
    factory: databaseFactoryFfi,
    path: () async => dbPath,
  );
  for (int i = 0; i < count; i++) {
    final String id = '$prefix-$i';
    final DirectDownloadJob job = DirectDownloadJob(
      id: id,
      request: DownloadRequest(
        url: 'https://cdn.example.com/$id.mp4',
        suggestedFileName: '$id.mp4',
        detectedAt: DateTime(2026),
      ),
    );
    final bool added = await store.addWaiting(job, pageUrl: 'https://p/$id');
    if (!added) {
      throw StateError('Failed to insert $id');
    }
    final bool started = await store.transition(
      jobId: id,
      from: DownloadState.waiting,
      to: DownloadState.running,
    );
    if (!started) {
      throw StateError('Failed to start $id');
    }
    final bool saved = await store.transition(
      jobId: id,
      from: DownloadState.running,
      to: DownloadState.saved,
      progress: 1,
      fileUri: 'content://downloads/$id',
      fileName: '$id.mp4',
      sizeBytes: 100 + i,
      finishedAtMs: 1000 + i,
    );
    if (!saved) {
      throw StateError('Failed to save $id');
    }
  }
}

/// Opens the real database, on which a transaction is an error.
class _NoTransactionFactory extends Fake implements DatabaseFactory {
  @override
  Future<Database> openDatabase(
    String path, {
    OpenDatabaseOptions? options,
  }) async => _NoTransactionDatabase(
    await databaseFactoryFfi.openDatabase(path, options: options),
  );
}

class _NoTransactionDatabase extends Fake implements Database {
  _NoTransactionDatabase(this._db);

  final Database _db;

  @override
  Future<List<Map<String, Object?>>> query(
    String table, {
    bool? distinct,
    List<String>? columns,
    String? where,
    List<Object?>? whereArgs,
    String? groupBy,
    String? having,
    String? orderBy,
    int? limit,
    int? offset,
  }) => _db.query(
    table,
    columns: columns,
    where: where,
    whereArgs: whereArgs,
    orderBy: orderBy,
    limit: limit,
  );

  @override
  Future<int> update(
    String table,
    Map<String, Object?> values, {
    String? where,
    List<Object?>? whereArgs,
    ConflictAlgorithm? conflictAlgorithm,
  }) => _db.update(table, values, where: where, whereArgs: whereArgs);
}

void main() {
  sqfliteFfiInit();

  late Directory dir;
  late String dbPath;
  late SqfliteDownloadStore store;

  DirectDownloadJob directJob(String id, {String name = 'clip.mp4'}) =>
      DirectDownloadJob(
        id: id,
        request: DownloadRequest(
          url: 'https://cdn.example.com/$id.mp4',
          suggestedFileName: name,
          detectedAt: DateTime(2026, 12, 30, 8, 0),
          headers: const <String, String>{'Referer': 'https://example.com/'},
        ),
      );

  MediaDownloadJob mediaJob(String id, {String title = 'عنوان'}) =>
      MediaDownloadJob(
        id: id,
        title: title,
        pageUrl: 'https://video.example.com/$id',
        infoFilePath: '/files/$id/info.json',
        formatSelector: '137+140/b',
        kind: MediaOptionKind.video,
      );

  setUp(() {
    dir = Directory.systemTemp.createTempSync('dl_store_test');
    dbPath = '${dir.path}/downloads.db';
    store = SqfliteDownloadStore(
      factory: databaseFactoryFfi,
      path: () async => dbPath,
    );
  });

  tearDown(() async {
    final Database db = await databaseFactoryFfi.openDatabase(
      dbPath,
      options: OpenDatabaseOptions(singleInstance: true),
    );
    await db.close();
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });

  test('configures busy_timeout to 5000 ms', () async {
    expect(await store.hasUnfinished(), isFalse);
    final Database db = await databaseFactoryFfi.openDatabase(
      dbPath,
      options: OpenDatabaseOptions(singleInstance: true),
    );
    final List<Map<String, Object?>> rows =
        await db.rawQuery('PRAGMA busy_timeout');
    expect(rows.single.values.single, 5000);
  });

  test('remembers a browser video by its title, or else its file name', () async {
    DirectDownloadJob titled(String id, String? title) => DirectDownloadJob(
      id: id,
      request: DownloadRequest(
        url: 'https://cdn.example.com/index.m3u8',
        suggestedFileName: 'index.mp4',
        detectedAt: DateTime(2026),
        title: title,
      ),
    );
    await store.addWaiting(titled('t1', ' Cooking pasta at home '));
    await store.addWaiting(titled('t2', null));
    await store.addWaiting(titled('t3', '  '));
    expect((await store.get('t1'))!.title, 'Cooking pasta at home');
    expect((await store.get('t2'))!.title, 'index.mp4');
    expect((await store.get('t3'))!.title, 'index.mp4');
  });

  test('adds waiting jobs in order and preserves metadata', () async {
    expect(
      await store.addWaiting(
        mediaJob('m1'),
        pageUrl: 'https://video.example.com/m1',
        videoKey: 'youtube:abc',
        thumbnailPath: '/files/m1.jpg',
        durationMs: 12000,
        qualityLabel: '720p',
      ),
      isTrue,
    );
    expect(await store.addWaiting(directJob('d2', name: 'two.mp4')), isTrue);

    expect(await store.hasUnfinished(), isTrue);
    final List<DownloadRecord> waiting =
        await store.listByState(<DownloadState>{DownloadState.waiting});
    expect(waiting.map((DownloadRecord r) => r.id), <String>['m1', 'd2']);
    expect(waiting[0].position, lessThan(waiting[1].position));
    expect(waiting[0].title, 'عنوان');
    expect(waiting[0].pageUrl, 'https://video.example.com/m1');
    expect(waiting[0].videoKey, 'youtube:abc');
    expect(waiting[0].thumbnailPath, '/files/m1.jpg');
    expect(waiting[0].durationMs, 12000);
    expect(waiting[0].qualityLabel, '720p');
    expect(waiting[0].job.toJson(), mediaJob('m1').toJson());
    expect(waiting[1].job.toJson(), directJob('d2', name: 'two.mp4').toJson());
  });

  test('every change checks expected state and reports single row', () async {
    await store.addWaiting(directJob('a'));

    expect(
      await store.transition(
        jobId: 'a',
        from: DownloadState.running,
        to: DownloadState.saved,
      ),
      isFalse,
    );
    expect((await store.get('a'))!.state, DownloadState.waiting);

    expect(
      await store.updateProgress(jobId: 'a', progress: 0.5),
      isFalse,
    );
    expect((await store.get('a'))!.progress, isNull);

    expect(
      await store.transition(
        jobId: 'a',
        from: DownloadState.waiting,
        to: DownloadState.running,
      ),
      isTrue,
    );
    expect(
      await store.updateProgress(jobId: 'a', progress: 0.42),
      isTrue,
    );
    expect((await store.get('a'))!.progress, 0.42);

    expect(
      await store.deleteIfState(
        jobId: 'a',
        expectedState: DownloadState.waiting,
      ),
      isFalse,
    );
    expect(await store.get('a'), isNotNull);

    expect(
      await store.transition(
        jobId: 'a',
        from: DownloadState.running,
        to: DownloadState.saved,
        progress: 1,
        thumbnailPath: '/files/thumbnails/a.jpg',
        fileUri: 'content://downloads/1',
        fileName: 'clip.mp4',
        sizeBytes: 2048,
        finishedAtMs: 99999,
      ),
      isTrue,
    );
    final DownloadRecord saved = (await store.get('a'))!;
    expect(saved.state, DownloadState.saved);
    expect(saved.progress, 1);
    expect(saved.thumbnailPath, '/files/thumbnails/a.jpg');
    expect(saved.fileUri, 'content://downloads/1');
    expect(saved.fileName, 'clip.mp4');
    expect(saved.sizeBytes, 2048);
    expect(saved.finishedAtMs, 99999);
    expect(await store.hasUnfinished(), isFalse);

    // A saved row cannot transition back or be re-added with addWaiting.
    expect(await store.addWaiting(directJob('a')), isFalse);
    expect(
      await store.updateProgress(jobId: 'a', progress: 0.1),
      isFalse,
    );
  });

  test('failed row can be retried with the same id at the queue end', () async {
    await store.addWaiting(directJob('a'));
    await store.addWaiting(directJob('b'));
    await store.transition(
      jobId: 'a',
      from: DownloadState.waiting,
      to: DownloadState.running,
    );
    await store.transition(
      jobId: 'a',
      from: DownloadState.running,
      to: DownloadState.failed,
      failureReason: 'timeout',
      failureUnseen: true,
      finishedAtMs: 500,
    );

    expect(await store.addWaiting(directJob('a')), isTrue);
    final DownloadRecord retried = (await store.get('a'))!;
    expect(retried.state, DownloadState.waiting);
    expect(retried.failureReason, isNull);
    expect(retried.failureUnseen, isFalse);
    expect(retried.finishedAtMs, isNull);

    final List<DownloadRecord> waiting =
        await store.listByState(<DownloadState>{DownloadState.waiting});
    expect(waiting.map((DownloadRecord r) => r.id), <String>['b', 'a']);
  });

  test('takeUnseenFailures returns unseen failures only once', () async {
    await store.addWaiting(directJob('seen'));
    await store.addWaiting(directJob('unseen1'));
    await store.addWaiting(directJob('unseen2'));

    for (final (String id, bool unseen, String reason) in <(String, bool, String)>[
      ('seen', false, 'err0'),
      ('unseen1', true, 'err1'),
      ('unseen2', true, 'err2'),
    ]) {
      await store.transition(
        jobId: id,
        from: DownloadState.waiting,
        to: DownloadState.running,
      );
      await store.transition(
        jobId: id,
        from: DownloadState.running,
        to: DownloadState.failed,
        failureReason: reason,
        failureUnseen: unseen,
      );
    }

    final List<DownloadRecord> taken = await store.takeUnseenFailures();
    expect(taken.map((DownloadRecord r) => r.id), <String>['unseen1', 'unseen2']);
    expect(
      taken.map((DownloadRecord r) => r.failureReason),
      <String>['err1', 'err2'],
    );
    expect(await store.takeUnseenFailures(), isEmpty);
  });

  test('taking failures never holds a transaction open', () async {
    // The screen can close at any moment. On Android a transaction it leaves
    // open blocks every later call, also those of the download service.
    await store.addWaiting(directJob('a'));
    await store.transition(
      jobId: 'a',
      from: DownloadState.waiting,
      to: DownloadState.failed,
      failureReason: 'x',
      failureUnseen: true,
    );
    final SqfliteDownloadStore screen = SqfliteDownloadStore(
      factory: _NoTransactionFactory(),
      path: () async => dbPath,
    );
    final List<List<DownloadRecord>> taken =
        await Future.wait(<Future<List<DownloadRecord>>>[
      screen.takeUnseenFailures(),
      screen.takeUnseenFailures(),
    ]);
    expect(taken.expand((List<DownloadRecord> r) => r), hasLength(1));
    expect((await store.get('a'))!.failureUnseen, isFalse);
  });

  test('two isolate writers on one real file lose no change', () async {
    // Ensure the table exists before both isolates start hammering it.
    expect(await store.hasUnfinished(), isFalse);
    const int perWriter = 150;

    await Future.wait(<Future<void>>[
      _spawnWriter(dbPath, 'w1', perWriter),
      _spawnWriter(dbPath, 'w2', perWriter),
    ]);

    final List<DownloadRecord> saved =
        await store.listByState(<DownloadState>{DownloadState.saved});
    expect(saved, hasLength(perWriter * 2));
    expect(
      saved.where((DownloadRecord r) => r.id.startsWith('w1-')),
      hasLength(perWriter),
    );
    expect(
      saved.where((DownloadRecord r) => r.id.startsWith('w2-')),
      hasLength(perWriter),
    );
  });
}

Future<void> _spawnWriter(String path, String prefix, int count) =>
    Isolate.run(() => _writeBatch(path, prefix, count));
