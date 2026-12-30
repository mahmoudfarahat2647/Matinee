import 'dart:async';
import 'dart:convert';

import 'package:sqflite/sqflite.dart';

import 'package:downloader/domain/download_job.dart';
import 'package:downloader/domain/download_record.dart';
import 'package:downloader/domain/i_download_store.dart';

/// SQLite-backed [IDownloadStore] shared across the screen and service engines.
///
/// The shared connection is never closed: both Flutter engines on Android share
/// it through sqflite's static table.
class SqfliteDownloadStore implements IDownloadStore {
  /// Creates a store opening [path] through [factory].
  ///
  /// Defaults to `downloads.db` in sqflite's database directory.
  SqfliteDownloadStore({
    DatabaseFactory? factory,
    Future<String> Function()? path,
  }) : _factory = factory ?? databaseFactory,
       _path = path ?? _defaultPath;

  static const int _schemaVersion = 1;
  static const String _table = 'downloads';
  static const int _busyTimeoutMs = 5000;
  static const int _sqliteBusy = 5;

  final DatabaseFactory _factory;
  final Future<String> Function() _path;
  Future<Database>? _db;

  static Future<String> _defaultPath() async =>
      '${await getDatabasesPath()}/downloads.db';

  Future<Database> _database() {
    final Future<Database>? existing = _db;
    if (existing != null) return existing;
    final Future<Database> opening = _open().catchError((Object e) {
      _db = null;
      throw e;
    });
    return _db = opening;
  }

  Future<Database> _open() async => _factory.openDatabase(
    await _path(),
    options: OpenDatabaseOptions(
      version: _schemaVersion,
      singleInstance: true,
      // Debug builds default to true, which could undo the other engine's work.
      rollbackActiveTransactionOnOpen: false,
      onConfigure: (Database db) async {
        // rawQuery avoids execSQL errors on Android SQLite when PRAGMA returns a row.
        await _withBusyRetry(
          () => db.rawQuery('PRAGMA busy_timeout = $_busyTimeoutMs'),
        );
      },
      onCreate: (Database db, int _) async {
        await db.execute('''
          CREATE TABLE $_table (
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
          'CREATE INDEX idx_downloads_state_position '
          'ON $_table (state, position)',
        );
      },
    ),
  );

  /// Retries `SQLITE_BUSY` for up to [_busyTimeoutMs] ms.
  ///
  /// Android's SQLite honors `PRAGMA busy_timeout = 5000`, whereas the Linux
  /// binary shipped with `package:sqlite3` 3.5.2 is built without `HAVE_USLEEP`
  /// and gives up after ~70 ms.
  static Future<T> _withBusyRetry<T>(Future<T> Function() action) async {
    final Stopwatch timer = Stopwatch()..start();
    int delayMs = 2;
    while (true) {
      try {
        return await action();
      } on DatabaseException catch (e) {
        final int? code = e.getResultCode();
        final bool isBusy = (code != null && (code & 0xFF) == _sqliteBusy) ||
            e.toString().contains('database is locked');
        if (!isBusy || timer.elapsedMilliseconds >= _busyTimeoutMs) rethrow;
        await Future<void>.delayed(Duration(milliseconds: delayMs));
        if (delayMs < 50) delayMs *= 2;
      }
    }
  }

  @override
  Future<bool> addWaiting(
    DownloadJob job, {
    String? pageUrl,
    String? videoKey,
    String? thumbnailPath,
    int? durationMs,
    String? qualityLabel,
  }) async {
    final Database db = await _database();
    final String jobJson = jsonEncode(job.toJson());
    return _withBusyRetry(
      () => db.transaction((Transaction txn) async {
        final List<Map<String, Object?>> existing = await txn.query(
          _table,
          columns: <String>['state'],
          where: 'id = ?',
          whereArgs: <Object?>[job.id],
        );
        final List<Map<String, Object?>> maxRows = await txn.rawQuery(
          'SELECT COALESCE(MAX(position), 0) AS max_pos FROM $_table',
        );
        final int nextPos = (maxRows.single['max_pos'] as int? ?? 0) + 1;

        if (existing.isEmpty) {
          await txn.insert(_table, <String, Object?>{
            'id': job.id,
            'state': DownloadState.waiting.name,
            'position': nextPos,
            'page_url': pageUrl,
            'video_key': videoKey,
            'title': job.displayName,
            'thumbnail_path': thumbnailPath,
            'duration_ms': durationMs,
            'quality_label': qualityLabel,
            'job_json': jobJson,
            'failure_unseen': 0,
            'use_mobile_data_once': 0,
          });
          return true;
        }

        if (existing.single['state'] != DownloadState.failed.name) {
          return false;
        }

        final int updated = await txn.update(
          _table,
          <String, Object?>{
            'state': DownloadState.waiting.name,
            'position': nextPos,
            'job_json': jobJson,
            'progress': null,
            'failure_reason': null,
            'failure_unseen': 0,
            'finished_at_ms': null,
            'page_url': ?pageUrl,
            'video_key': ?videoKey,
            'thumbnail_path': ?thumbnailPath,
            'duration_ms': ?durationMs,
            'quality_label': ?qualityLabel,
          },
          where: 'id = ? AND state = ?',
          whereArgs: <Object?>[job.id, DownloadState.failed.name],
        );
        return updated == 1;
      }),
    );
  }

  @override
  Future<DownloadRecord?> get(String jobId) async {
    final Database db = await _database();
    final List<Map<String, Object?>> rows = await _withBusyRetry(
      () => db.query(
        _table,
        where: 'id = ?',
        whereArgs: <Object?>[jobId],
      ),
    );
    return rows.isEmpty ? null : _fromRow(rows.single);
  }

  @override
  Future<List<DownloadRecord>> listByState(Set<DownloadState> states) async {
    if (states.isEmpty) return <DownloadRecord>[];
    final Database db = await _database();
    final String placeholders = List<String>.filled(states.length, '?').join(',');
    final List<Map<String, Object?>> rows = await _withBusyRetry(
      () => db.query(
        _table,
        where: 'state IN ($placeholders)',
        whereArgs: states.map((DownloadState s) => s.name).toList(),
        orderBy: 'position ASC',
      ),
    );
    return rows.map(_fromRow).toList();
  }

  @override
  Future<bool> hasUnfinished() async {
    final Database db = await _database();
    final List<Map<String, Object?>> rows = await _withBusyRetry(
      () => db.query(
        _table,
        columns: <String>['id'],
        where: 'state IN (?, ?)',
        whereArgs: <Object?>[
          DownloadState.waiting.name,
          DownloadState.running.name,
        ],
        limit: 1,
      ),
    );
    return rows.isNotEmpty;
  }

  @override
  Future<bool> transition({
    required String jobId,
    required DownloadState from,
    required DownloadState to,
    double? progress,
    String? failureReason,
    bool? failureUnseen,
    String? thumbnailPath,
    String? fileUri,
    String? fileName,
    int? sizeBytes,
    int? finishedAtMs,
  }) async {
    final Database db = await _database();
    final Map<String, Object?> values = <String, Object?>{
      'state': to.name,
      'progress': ?progress,
      'failure_reason': ?failureReason,
      if (failureUnseen != null) 'failure_unseen': failureUnseen ? 1 : 0,
      'thumbnail_path': ?thumbnailPath,
      'file_uri': ?fileUri,
      'file_name': ?fileName,
      'size_bytes': ?sizeBytes,
      'finished_at_ms': ?finishedAtMs,
    };
    final int updated = await _withBusyRetry(
      () => db.update(
        _table,
        values,
        where: 'id = ? AND state = ?',
        whereArgs: <Object?>[jobId, from.name],
      ),
    );
    return updated == 1;
  }

  @override
  Future<bool> updateProgress({
    required String jobId,
    required double progress,
  }) async {
    final Database db = await _database();
    final int updated = await _withBusyRetry(
      () => db.update(
        _table,
        <String, Object?>{'progress': progress},
        where: 'id = ? AND state = ?',
        whereArgs: <Object?>[jobId, DownloadState.running.name],
      ),
    );
    return updated == 1;
  }

  @override
  Future<bool> deleteIfState({
    required String jobId,
    required DownloadState expectedState,
  }) async {
    final Database db = await _database();
    final int deleted = await _withBusyRetry(
      () => db.delete(
        _table,
        where: 'id = ? AND state = ?',
        whereArgs: <Object?>[jobId, expectedState.name],
      ),
    );
    return deleted == 1;
  }

  @override
  Future<List<DownloadRecord>> takeUnseenFailures() async {
    final Database db = await _database();
    // No transaction: the screen can close at any moment, and one it leaves
    // open would block every later call, also those of the service.
    final List<Map<String, Object?>> rows = await _withBusyRetry(
      () => db.query(
        _table,
        where: 'state = ? AND failure_unseen = 1',
        whereArgs: <Object?>[DownloadState.failed.name],
        orderBy: 'position ASC',
      ),
    );
    final List<DownloadRecord> taken = <DownloadRecord>[];
    for (final Map<String, Object?> row in rows) {
      final int updated = await _withBusyRetry(
        () => db.update(
          _table,
          <String, Object?>{'failure_unseen': 0},
          where: 'id = ? AND state = ? AND failure_unseen = 1',
          whereArgs: <Object?>[row['id'], DownloadState.failed.name],
        ),
      );
      if (updated == 1) taken.add(_fromRow(row));
    }
    return taken;
  }

  static DownloadRecord _fromRow(Map<String, Object?> row) => DownloadRecord(
    id: row['id']! as String,
    state: DownloadState.values.byName(row['state']! as String),
    position: row['position']! as int,
    pageUrl: row['page_url'] as String?,
    videoKey: row['video_key'] as String?,
    title: row['title']! as String,
    thumbnailPath: row['thumbnail_path'] as String?,
    durationMs: row['duration_ms'] as int?,
    qualityLabel: row['quality_label'] as String?,
    job: DownloadJob.fromJson(
      jsonDecode(row['job_json']! as String) as Map<String, dynamic>,
    ),
    progress: (row['progress'] as num?)?.toDouble(),
    failureReason: row['failure_reason'] as String?,
    failureUnseen: (row['failure_unseen'] as int? ?? 0) != 0,
    useMobileDataOnce: (row['use_mobile_data_once'] as int? ?? 0) != 0,
    removeAtMs: row['remove_at_ms'] as int?,
    fileUri: row['file_uri'] as String?,
    fileName: row['file_name'] as String?,
    sizeBytes: row['size_bytes'] as int?,
    finishedAtMs: row['finished_at_ms'] as int?,
  );
}
