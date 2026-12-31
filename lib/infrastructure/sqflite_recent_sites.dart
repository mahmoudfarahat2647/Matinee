import 'package:sqflite/sqflite.dart';

import 'package:downloader/domain/i_recent_sites.dart';

import 'downloads_database.dart';

/// SQLite-backed [IRecentSites] sharing `downloads.db` with downloads.
///
/// Uses single-statement reads and writes without transactions so closing the
/// screen can never leave a transaction open for the download service.
class SqfliteRecentSites implements IRecentSites {
  /// Creates a store using [database], or opening [path] through [factory].
  SqfliteRecentSites({
    DatabaseFactory? factory,
    Future<String> Function()? path,
    DownloadsDatabase? database,
  }) : _database = database ?? DownloadsDatabase(factory: factory, path: path);

  final DownloadsDatabase _database;

  @override
  Future<List<RecentSite>> list({
    int limit = IRecentSites.defaultLimit,
  }) async {
    final Database db = await _database.open();
    final List<Map<String, Object?>> rows =
        await DownloadsDatabase.withBusyRetry(
          () => db.query(
            DownloadsDatabase.sitesTable,
            columns: const <String>[
              'host',
              'url',
              'title',
              'last_visited_ms',
            ],
            orderBy: 'last_visited_ms DESC',
            limit: limit,
          ),
        );
    return rows
        .map(
          (Map<String, Object?> row) => RecentSite(
            host: row['host']! as String,
            url: row['url']! as String,
            title: row['title']! as String,
            lastVisitedAtMs: row['last_visited_ms']! as int,
          ),
        )
        .toList(growable: false);
  }

  @override
  Future<void> record(RecentSite site) async {
    final Database db = await _database.open();
    await DownloadsDatabase.withBusyRetry(
      () => db.insert(
        DownloadsDatabase.sitesTable,
        <String, Object?>{
          'host': site.host,
          'url': site.url,
          'title': site.title,
          'last_visited_ms': site.lastVisitedAtMs,
        },
        conflictAlgorithm: ConflictAlgorithm.replace,
      ),
    );
    // Sites that are never shown again are not kept either.
    await DownloadsDatabase.withBusyRetry(
      () => db.delete(
        DownloadsDatabase.sitesTable,
        where:
            'host NOT IN (SELECT host FROM ${DownloadsDatabase.sitesTable} '
            'ORDER BY last_visited_ms DESC LIMIT ?)',
        whereArgs: const <Object?>[IRecentSites.defaultLimit],
      ),
    );
  }

  @override
  Future<void> clear() async {
    final Database db = await _database.open();
    await DownloadsDatabase.withBusyRetry(
      () => db.delete(DownloadsDatabase.sitesTable),
    );
  }
}
