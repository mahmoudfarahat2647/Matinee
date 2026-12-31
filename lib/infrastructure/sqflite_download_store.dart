import 'dart:async';
import 'dart:convert';

import 'package:sqflite/sqflite.dart';

import 'package:downloader/domain/download_job.dart';
import 'package:downloader/domain/download_record.dart';
import 'package:downloader/domain/i_download_store.dart';

import 'downloads_database.dart';

/// SQLite-backed [IDownloadStore] shared across the screen and service engines.
///
/// The shared connection is never closed: both Flutter engines on Android share
/// it through sqflite's static table.
class SqfliteDownloadStore implements IDownloadStore {
  /// Creates a store using [database], or opening [path] through [factory].
  ///
  /// Defaults to `downloads.db` in sqflite's database directory.
  SqfliteDownloadStore({
    DatabaseFactory? factory,
    Future<String> Function()? path,
    DownloadsDatabase? database,
  }) : _database = database ?? DownloadsDatabase(factory: factory, path: path);

  static const String _table = DownloadsDatabase.downloadsTable;

  final DownloadsDatabase _database;

  @override
  Future<bool> addWaiting(
    DownloadJob job, {
    String? pageUrl,
    String? videoKey,
    String? thumbnailPath,
    int? durationMs,
    String? qualityLabel,
  }) async {
    final Database db = await _database.open();
    final String jobJson = jsonEncode(job.toJson());
    return DownloadsDatabase.withBusyRetry(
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
            'title': job.title,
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
  Future<bool> addReading({
    required String id,
    required String pageUrl,
    required String title,
  }) async {
    final Database db = await _database.open();
    // No transaction: the screen owns reading rows and can close at any moment.
    final List<Map<String, Object?>> maxRows =
        await DownloadsDatabase.withBusyRetry(
          () => db.rawQuery(
            'SELECT COALESCE(MAX(position), 0) AS max_pos FROM $_table',
          ),
        );
    final int nextPos = (maxRows.single['max_pos'] as int? ?? 0) + 1;
    final int inserted = await DownloadsDatabase.withBusyRetry(
      () => db.insert(
        _table,
        <String, Object?>{
          'id': id,
          'state': DownloadState.reading.name,
          'position': nextPos,
          'page_url': pageUrl,
          'title': title,
          'failure_unseen': 0,
          'use_mobile_data_once': 0,
        },
        conflictAlgorithm: ConflictAlgorithm.ignore,
      ),
    );
    return inserted > 0;
  }

  @override
  Future<DownloadRecord?> get(String jobId) async {
    final Database db = await _database.open();
    final List<Map<String, Object?>> rows = await DownloadsDatabase.withBusyRetry(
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
    final Database db = await _database.open();
    final String placeholders = List<String>.filled(states.length, '?').join(',');
    final List<Map<String, Object?>> rows = await DownloadsDatabase.withBusyRetry(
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
    final Database db = await _database.open();
    final List<Map<String, Object?>> rows = await DownloadsDatabase.withBusyRetry(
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
    final Database db = await _database.open();
    final bool clearingFailure =
        from == DownloadState.failed &&
        (to == DownloadState.reading || to == DownloadState.waiting);
    final Map<String, Object?> values = <String, Object?>{
      'state': to.name,
      'progress': ?progress,
      if (clearingFailure) ...<String, Object?>{
        'failure_reason': null,
        'failure_unseen': 0,
        'finished_at_ms': null,
      },
      'failure_reason': ?failureReason,
      if (failureUnseen != null) 'failure_unseen': failureUnseen ? 1 : 0,
      'thumbnail_path': ?thumbnailPath,
      'file_uri': ?fileUri,
      'file_name': ?fileName,
      'size_bytes': ?sizeBytes,
      'finished_at_ms': ?finishedAtMs,
    };
    final int updated = await DownloadsDatabase.withBusyRetry(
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
    final Database db = await _database.open();
    final int updated = await DownloadsDatabase.withBusyRetry(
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
    final Database db = await _database.open();
    final int deleted = await DownloadsDatabase.withBusyRetry(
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
    final Database db = await _database.open();
    // No transaction: the screen can close at any moment, and one it leaves
    // open would block every later call, also those of the service.
    final List<Map<String, Object?>> rows = await DownloadsDatabase.withBusyRetry(
      () => db.query(
        _table,
        where: 'state = ? AND failure_unseen = 1',
        whereArgs: <Object?>[DownloadState.failed.name],
        orderBy: 'position ASC',
      ),
    );
    final List<DownloadRecord> taken = <DownloadRecord>[];
    for (final Map<String, Object?> row in rows) {
      final int updated = await DownloadsDatabase.withBusyRetry(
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
    job: row['job_json'] == null
        ? null
        : DownloadJob.fromJson(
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
