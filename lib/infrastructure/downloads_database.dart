import 'package:sqflite/sqflite.dart';

/// Opens and migrates the shared `downloads.db` database.
///
/// Both the screen and download service engines share one connection through
/// sqflite's static table, so every store opens it through this class with the
/// same version and options and never closes it.
class DownloadsDatabase {
  /// Creates a handle opening [path] through [factory].
  ///
  /// Defaults to `downloads.db` in sqflite's database directory.
  DownloadsDatabase({
    DatabaseFactory? factory,
    Future<String> Function()? path,
  }) : _factory = factory ?? databaseFactory,
       _path = path ?? _defaultPath;

  /// Current schema version for `downloads.db`.
  static const int schemaVersion = 5;

  /// Name of the downloads table.
  static const String downloadsTable = 'downloads';

  /// Name of the settings table.
  static const String settingsTable = 'settings';

  /// Name of the recent sites table.
  static const String sitesTable = 'sites';

  /// Busy timeout in milliseconds shared across both engines.
  static const int busyTimeoutMs = 5000;

  static const int _sqliteBusy = 5;

  final DatabaseFactory _factory;
  final Future<String> Function() _path;
  Future<Database>? _db;

  static Future<String> _defaultPath() async =>
      '${await getDatabasesPath()}/downloads.db';

  /// Returns the open database, opening and migrating it on first use.
  Future<Database> open() {
    final Future<Database>? existing = _db;
    if (existing != null) return existing;
    final Future<Database> opening = _open().catchError((Object e) {
      _db = null;
      throw e;
    });
    return _db = opening;
  }

  Future<Database> _open() async {
    final String path = await _path();
    // Opening reads the version, and may upgrade, while the other engine writes.
    return withBusyRetry(() => _factory.openDatabase(path, options: _options()));
  }

  static OpenDatabaseOptions _options() => OpenDatabaseOptions(
    version: schemaVersion,
    singleInstance: true,
    // Debug builds default to true, which could undo the other engine's work.
    rollbackActiveTransactionOnOpen: false,
    onConfigure: (Database db) async {
      // rawQuery avoids execSQL errors on Android SQLite when PRAGMA returns a row.
      await withBusyRetry(
        () => db.rawQuery('PRAGMA busy_timeout = $busyTimeoutMs'),
      );
    },
    onCreate: (Database db, int _) async {
      await _createDownloadsTable(db);
      await _createSettingsTable(db);
      await _createSitesTable(db);
    },
    onUpgrade: (Database db, int oldVersion, int _) async {
      if (oldVersion < 2) {
        await _createSettingsTable(db);
      }
      if (oldVersion < 3) {
        await _createSitesTable(db);
      }
      if (oldVersion < 4) {
        await _makeJobJsonNullable(db);
      }
      if (oldVersion < 5) {
        await _addSitesSavedColumn(db);
      }
    },
  );

  static const String _downloadsColumns =
      'id, state, position, page_url, video_key, title, thumbnail_path, '
      'duration_ms, quality_label, job_json, progress, failure_reason, '
      'failure_unseen, use_mobile_data_once, remove_at_ms, file_uri, '
      'file_name, size_bytes, finished_at_ms';

  static Future<void> _createDownloadsTable(
    Database db, {
    String table = downloadsTable,
  }) async {
    await db.execute('''
          CREATE TABLE $table (
            id TEXT PRIMARY KEY,
            state TEXT NOT NULL,
            position INTEGER NOT NULL,
            page_url TEXT,
            video_key TEXT,
            title TEXT NOT NULL,
            thumbnail_path TEXT,
            duration_ms INTEGER,
            quality_label TEXT,
            job_json TEXT,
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
    if (table == downloadsTable) {
      await db.execute(
        'CREATE INDEX IF NOT EXISTS idx_downloads_state_position '
        'ON $downloadsTable (state, position)',
      );
    }
  }

  static Future<void> _makeJobJsonNullable(Database db) async {
    // An earlier version of the app sets the version back but leaves the
    // updated table, so skip rebuilding when job_json is already nullable.
    final List<Map<String, Object?>> columns = await db.rawQuery(
      'PRAGMA table_info($downloadsTable)',
    );
    final bool alreadyNullable = columns.any(
      (Map<String, Object?> col) =>
          col['name'] == 'job_json' && (col['notnull'] as int? ?? 1) == 0,
    );
    if (alreadyNullable) return;

    const String tempTable = '${downloadsTable}_v4';
    await db.execute('DROP TABLE IF EXISTS $tempTable');
    await _createDownloadsTable(db, table: tempTable);
    await db.execute(
      'INSERT INTO $tempTable ($_downloadsColumns) '
      'SELECT $_downloadsColumns FROM $downloadsTable',
    );
    await db.execute('DROP TABLE $downloadsTable');
    await db.execute('ALTER TABLE $tempTable RENAME TO $downloadsTable');
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_downloads_state_position '
      'ON $downloadsTable (state, position)',
    );
  }

  static Future<void> _createSettingsTable(Database db) async {
    // An earlier version of the app sets the version back to 1 but leaves this
    // table, so it can be there already when upgrading again.
    await db.execute('''
      CREATE TABLE IF NOT EXISTS $settingsTable (
        name TEXT PRIMARY KEY,
        value TEXT NOT NULL
      )
    ''');
  }

  static Future<void> _createSitesTable(Database db) async {
    // An earlier version of the app sets the version back to 2 (or 1) but
    // leaves this table, so it can be there already when upgrading again.
    await db.execute('''
      CREATE TABLE IF NOT EXISTS $sitesTable (
        host TEXT PRIMARY KEY,
        url TEXT NOT NULL,
        title TEXT NOT NULL,
        last_visited_ms INTEGER NOT NULL,
        saved INTEGER NOT NULL DEFAULT 0
      )
    ''');
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_sites_last_visited '
      'ON $sitesTable (last_visited_ms DESC)',
    );
  }

  static Future<void> _addSitesSavedColumn(Database db) async {
    // An earlier version of the app sets the version back but leaves the
    // updated table, so skip adding the column when it is already present.
    final List<Map<String, Object?>> columns = await db.rawQuery(
      'PRAGMA table_info($sitesTable)',
    );
    final bool hasSaved = columns.any(
      (Map<String, Object?> col) => col['name'] == 'saved',
    );
    if (hasSaved) return;
    await db.execute(
      'ALTER TABLE $sitesTable ADD COLUMN saved INTEGER NOT NULL DEFAULT 0',
    );
  }

  /// Retries `SQLITE_BUSY` for up to [busyTimeoutMs] ms.
  ///
  /// Android's SQLite honors `PRAGMA busy_timeout = 5000`, whereas the Linux
  /// binary shipped with `package:sqlite3` 3.5.2 is built without `HAVE_USLEEP`
  /// and gives up after ~70 ms.
  static Future<T> withBusyRetry<T>(Future<T> Function() action) async {
    final Stopwatch timer = Stopwatch()..start();
    int delayMs = 2;
    while (true) {
      try {
        return await action();
      } on DatabaseException catch (e) {
        final int? code = e.getResultCode();
        final bool isBusy = (code != null && (code & 0xFF) == _sqliteBusy) ||
            e.toString().contains('database is locked');
        if (!isBusy || timer.elapsedMilliseconds >= busyTimeoutMs) rethrow;
        await Future<void>.delayed(Duration(milliseconds: delayMs));
        if (delayMs < 50) delayMs *= 2;
      }
    }
  }
}
