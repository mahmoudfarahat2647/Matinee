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
          () => db.rawQuery(
            'SELECT host, url, title, last_visited_ms, saved '
            'FROM ${DownloadsDatabase.sitesTable} WHERE saved = 1 '
            'UNION ALL '
            'SELECT host, url, title, last_visited_ms, saved FROM ('
            'SELECT host, url, title, last_visited_ms, saved '
            'FROM ${DownloadsDatabase.sitesTable} WHERE saved = 0 '
            'ORDER BY last_visited_ms DESC LIMIT ?'
            ') '
            'ORDER BY saved DESC, last_visited_ms DESC',
            <Object?>[limit],
          ),
        );
    return rows
        .map(
          (Map<String, Object?> row) => RecentSite(
            host: row['host']! as String,
            url: row['url']! as String,
            title: row['title']! as String,
            lastVisitedAtMs: row['last_visited_ms']! as int,
            saved: (row['saved']! as int) != 0,
          ),
        )
        .toList(growable: false);
  }

  @override
  Future<void> record(RecentSite site) async {
    final Database db = await _database.open();
    // Single statement preserves `saved` on revisit without UPSERT, which
    // older Android SQLite builds lack.
    await DownloadsDatabase.withBusyRetry(
      () => db.rawInsert(
        'INSERT OR REPLACE INTO ${DownloadsDatabase.sitesTable} '
        '(host, url, title, last_visited_ms, saved) '
        'VALUES (?, ?, ?, ?, COALESCE(('
        'SELECT saved FROM ${DownloadsDatabase.sitesTable} WHERE host = ?'
        '), 0))',
        <Object?>[
          site.host,
          site.url,
          site.title,
          site.lastVisitedAtMs,
          site.host,
        ],
      ),
    );
    await _trimRecent(db);
  }

  @override
  Future<void> remove(String host) async {
    final Database db = await _database.open();
    await DownloadsDatabase.withBusyRetry(
      () => db.delete(
        DownloadsDatabase.sitesTable,
        where: 'host = ?',
        whereArgs: <Object?>[host],
      ),
    );
  }

  @override
  Future<bool> setSaved(String host, bool saved) async {
    final Database db = await _database.open();
    if (saved) {
      final int updated = await DownloadsDatabase.withBusyRetry(
        () => db.rawUpdate(
          'UPDATE ${DownloadsDatabase.sitesTable} '
          'SET saved = 1 '
          'WHERE host = ? AND ('
          'saved = 1 OR '
          '(SELECT COUNT(*) FROM ${DownloadsDatabase.sitesTable} '
          'WHERE saved = 1) < ?)',
          <Object?>[host, IRecentSites.defaultLimit],
        ),
      );
      return updated > 0;
    }
    final int now = DateTime.now().millisecondsSinceEpoch;
    final int updated = await DownloadsDatabase.withBusyRetry(
      () => db.rawUpdate(
        'UPDATE ${DownloadsDatabase.sitesTable} '
        'SET saved = 0, last_visited_ms = ? '
        'WHERE host = ?',
        <Object?>[now, host],
      ),
    );
    await _trimRecent(db);
    return updated > 0;
  }

  @override
  Future<void> clear() async {
    final Database db = await _database.open();
    await DownloadsDatabase.withBusyRetry(
      () => db.delete(
        DownloadsDatabase.sitesTable,
        where: 'saved = 0',
      ),
    );
  }

  Future<void> _trimRecent(Database db) async {
    // Unsaved sites that are never shown again are not kept either.
    await DownloadsDatabase.withBusyRetry(
      () => db.delete(
        DownloadsDatabase.sitesTable,
        where:
            'saved = 0 AND host NOT IN ('
            'SELECT host FROM ${DownloadsDatabase.sitesTable} '
            'WHERE saved = 0 ORDER BY last_visited_ms DESC LIMIT ?)',
        whereArgs: const <Object?>[IRecentSites.defaultLimit],
      ),
    );
  }
}
