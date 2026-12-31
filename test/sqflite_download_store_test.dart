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

  @override
  Future<List<Map<String, Object?>>> rawQuery(
    String sql, [
    List<Object?>? arguments,
  ]) => _db.rawQuery(sql, arguments);

  @override
  Future<int> insert(
    String table,
    Map<String, Object?> values, {
    String? nullColumnHack,
    ConflictAlgorithm? conflictAlgorithm,
  }) => _db.insert(
    table,
    values,
    nullColumnHack: nullColumnHack,
    conflictAlgorithm: conflictAlgorithm,
  );

  @override
  Future<int> delete(
    String table, {
    String? where,
    List<Object?>? whereArgs,
  }) => _db.delete(table, where: where, whereArgs: whereArgs);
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
    expect(waiting[0].job!.toJson(), mediaJob('m1').toJson());
    expect(waiting[1].job!.toJson(), directJob('d2', name: 'two.mp4').toJson());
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

  test('addReading, fail, retry, and remove work without transactions', () async {
    final SqfliteDownloadStore screen = SqfliteDownloadStore(
      factory: _NoTransactionFactory(),
      path: () async => dbPath,
    );

    expect(
      await screen.addReading(
        id: 'link-1',
        pageUrl: 'https://example.com/watch',
        title: 'https://example.com/watch',
      ),
      isTrue,
    );
    final DownloadRecord reading = (await screen.get('link-1'))!;
    expect(reading.state, DownloadState.reading);
    expect(reading.job, isNull);
    expect(reading.pageUrl, 'https://example.com/watch');
    expect(await screen.hasUnfinished(), isFalse);

    expect(
      await screen.transition(
        jobId: 'link-1',
        from: DownloadState.reading,
        to: DownloadState.failed,
        failureReason: 'No connection. Check your internet.',
        failureUnseen: false,
        finishedAtMs: 1234,
      ),
      isTrue,
    );
    // Screen-owned link failures are never returned as unseen download alerts.
    expect(await screen.takeUnseenFailures(), isEmpty);

    // Retry clears failure fields and moves back to reading.
    expect(
      await screen.transition(
        jobId: 'link-1',
        from: DownloadState.failed,
        to: DownloadState.reading,
      ),
      isTrue,
    );
    final DownloadRecord retried = (await screen.get('link-1'))!;
    expect(retried.state, DownloadState.reading);
    expect(retried.failureReason, isNull);
    expect(retried.finishedAtMs, isNull);

    expect(
      await screen.deleteIfState(
        jobId: 'link-1',
        expectedState: DownloadState.reading,
      ),
      isTrue,
    );
    expect(await screen.get('link-1'), isNull);
  });

  test('v3 to v4 migration keeps rows and is safe if already applied', () async {
    final Directory v3Dir = Directory.systemTemp.createTempSync('dl_v3_test');
    final String v3Path = '${v3Dir.path}/downloads.db';
    try {
      // Build a real v3 database where job_json is NOT NULL.
      final Database oldDb = await databaseFactoryFfi.openDatabase(
        v3Path,
        options: OpenDatabaseOptions(
          version: 3,
          singleInstance: false,
          onCreate: (Database db, int _) async {
            await db.execute('''
              CREATE TABLE downloads (
                id TEXT PRIMARY KEY,
                state TEXT NOT NULL,
                position INTEGER NOT NULL,
                page_url TEXT,
                video_key TEXT,
                title TEXT NOT NULL,
                thumbnail_path TEXT,
                duration_ms INTEGER,
                quality_label TEXT,
                job_json TEXT NOT NULL,
                progress REAL,
                failure_reason TEXT,
                failure_unseen INTEGER NOT NULL DEFAULT 0,
                use_mobile_data_once INTEGER NOT NULL DEFAULT 0,
                remove_at_ms INTEGER,
                file_uri TEXT,
                file_name TEXT,
                size_bytes INTEGER,
                finished_at_ms INTEGER
              )
            ''');
            await db.execute(
              'CREATE TABLE settings (name TEXT PRIMARY KEY, value TEXT NOT NULL)',
            );
            await db.execute('''
              CREATE TABLE sites (
                host TEXT PRIMARY KEY,
                url TEXT NOT NULL,
                title TEXT NOT NULL,
                last_visited_ms INTEGER NOT NULL
              )
            ''');
            await db.insert('downloads', <String, Object?>{
              'id': 'old-1',
              'state': 'saved',
              'position': 1,
              'page_url': 'https://example.com/old',
              'title': 'Old video',
              'job_json':
                  '{"type":"direct","id":"old-1","request":{"url":"https://cdn.example.com/old.mp4","suggestedFileName":"old.mp4","detectedAt":"2026-01-01T00:00:00.000Z","kind":"direct"}}',
              'file_uri': 'content://downloads/old-1',
              'file_name': 'old.mp4',
              'size_bytes': 4096,
              'finished_at_ms': 999,
            });
          },
        ),
      );
      await oldDb.close();

      // Upgrade v3 -> v4.
      final SqfliteDownloadStore upgraded = SqfliteDownloadStore(
        factory: databaseFactoryFfi,
        path: () async => v3Path,
      );
      final DownloadRecord? kept = await upgraded.get('old-1');
      expect(kept, isNotNull);
      expect(kept!.title, 'Old video');
      expect(kept.fileName, 'old.mp4');
      expect(
        await upgraded.addReading(
          id: 'link-after-v4',
          pageUrl: 'https://example.com/new',
          title: 'https://example.com/new',
        ),
        isTrue,
      );
      expect((await upgraded.get('link-after-v4'))!.job, isNull);

      // Simulate an earlier version setting user_version back to 3 while
      // leaving the nullable job_json column and rows in place.
      final Database reopened = await databaseFactoryFfi.openDatabase(
        v3Path,
        options: OpenDatabaseOptions(singleInstance: true),
      );
      await reopened.execute('PRAGMA user_version = 3');
      await reopened.close();

      final SqfliteDownloadStore upgradedAgain = SqfliteDownloadStore(
        factory: databaseFactoryFfi,
        path: () async => v3Path,
      );
      expect((await upgradedAgain.get('old-1'))!.title, 'Old video');
      expect((await upgradedAgain.get('link-after-v4'))!.job, isNull);
    } finally {
      final Database db = await databaseFactoryFfi.openDatabase(
        v3Path,
        options: OpenDatabaseOptions(singleInstance: true),
      );
      await db.close();
      if (v3Dir.existsSync()) v3Dir.deleteSync(recursive: true);
    }
  });
}

Future<void> _spawnWriter(String path, String prefix, int count) =>
    Isolate.run(() => _writeBatch(path, prefix, count));
