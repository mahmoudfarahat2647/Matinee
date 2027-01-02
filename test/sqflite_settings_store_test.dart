import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:downloader/domain/app_update.dart';
import 'package:downloader/domain/download_job.dart';
import 'package:downloader/domain/download_record.dart';
import 'package:downloader/domain/i_settings_store.dart';
import 'package:downloader/domain/media_info.dart';
import 'package:downloader/domain/preferred_quality.dart';
import 'package:downloader/infrastructure/downloads_database.dart';
import 'package:downloader/infrastructure/sqflite_download_store.dart';
import 'package:downloader/infrastructure/sqflite_settings_store.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// Opens the real database, recording the options passed by each store.
class _RecordingFactory extends Fake implements DatabaseFactory {
  final List<OpenDatabaseOptions> options = <OpenDatabaseOptions>[];

  @override
  Future<Database> openDatabase(
    String path, {
    OpenDatabaseOptions? options,
  }) async {
    if (options != null) this.options.add(options);
    return databaseFactoryFfi.openDatabase(path, options: options);
  }
}

/// Opens the real database, on which starting a transaction is an error.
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
  Future<int> insert(
    String table,
    Map<String, Object?> values, {
    String? nullColumnHack,
    ConflictAlgorithm? conflictAlgorithm,
  }) => _db.insert(
    table,
    values,
    conflictAlgorithm: conflictAlgorithm,
  );
}

/// Creates a real version 1 `downloads.db` matching the shipped schema.
Future<void> _createV1DatabaseWithRows(String dbPath) async {
  final Database db = await databaseFactoryFfi.openDatabase(
    dbPath,
    options: OpenDatabaseOptions(
      version: 1,
      singleInstance: true,
      rollbackActiveTransactionOnOpen: false,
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
          'CREATE INDEX idx_downloads_state_position '
          'ON downloads (state, position)',
        );
      },
    ),
  );
  const MediaDownloadJob savedJob = MediaDownloadJob(
    id: 'saved-1',
    title: 'Saved Clip',
    pageUrl: 'https://example.com/saved-1',
    infoFilePath: '/files/media/info_1.json',
    formatSelector: '137+140/b',
    kind: MediaOptionKind.video,
    videoKey: 'youtube saved1',
    durationMs: 90000,
    qualityLabel: '720p',
  );
  const MediaDownloadJob waitingJob = MediaDownloadJob(
    id: 'wait-1',
    title: 'Waiting Clip',
    pageUrl: 'https://example.com/wait-1',
    infoFilePath: '/files/media/info_2.json',
    formatSelector: 'b',
    kind: MediaOptionKind.video,
    videoKey: 'youtube wait1',
  );
  await db.insert('downloads', <String, Object?>{
    'id': savedJob.id,
    'state': DownloadState.saved.name,
    'position': 1,
    'page_url': savedJob.pageUrl,
    'video_key': savedJob.videoKey,
    'title': savedJob.title,
    'thumbnail_path': '/files/thumbnails/saved-1.jpg',
    'duration_ms': 90000,
    'quality_label': '720p',
    'job_json': jsonEncode(savedJob.toJson()),
    'progress': 1.0,
    'failure_unseen': 0,
    'use_mobile_data_once': 0,
    'file_uri': 'content://downloads/saved-1',
    'file_name': 'Saved Clip.mp4',
    'size_bytes': 123456,
    'finished_at_ms': 1700000000000,
  });
  await db.insert('downloads', <String, Object?>{
    'id': waitingJob.id,
    'state': DownloadState.waiting.name,
    'position': 2,
    'page_url': waitingJob.pageUrl,
    'video_key': waitingJob.videoKey,
    'title': waitingJob.title,
    'job_json': jsonEncode(waitingJob.toJson()),
    'failure_unseen': 0,
    'use_mobile_data_once': 0,
  });
  await db.close();
}

Future<Map<String, Object?>> _readSchema(String dbPath) async {
  final Database db = await databaseFactoryFfi.openDatabase(
    dbPath,
    options: OpenDatabaseOptions(singleInstance: true),
  );
  final List<Map<String, Object?>> version =
      await db.rawQuery('PRAGMA user_version');
  final List<Map<String, Object?>> objects = await db.rawQuery(
    "SELECT type, name, tbl_name, sql FROM sqlite_master "
    "WHERE name NOT LIKE 'sqlite_%' AND name != 'android_metadata' "
    "ORDER BY type, name",
  );
  final Map<String, List<Map<String, Object?>>> columns =
      <String, List<Map<String, Object?>>>{};
  for (final Map<String, Object?> obj in objects) {
    if (obj['type'] == 'table') {
      final String name = obj['name']! as String;
      columns[name] = await db.rawQuery('PRAGMA table_info($name)');
    }
  }
  // SQLite quotes the identifier after ALTER TABLE ... RENAME TO.
  final List<Map<String, Object?>> normalizedObjects = objects
      .map(
        (Map<String, Object?> obj) => <String, Object?>{
          ...obj,
          'sql': (obj['sql'] as String?)?.replaceFirst(
            'CREATE TABLE "downloads"',
            'CREATE TABLE downloads',
          ),
        },
      )
      .toList();
  await db.close();
  return <String, Object?>{
    'version': version.single.values.single,
    'objects': normalizedObjects,
    'columns': columns,
  };
}

void main() {
  sqfliteFfiInit();

  late Directory dir;
  late String dbPath;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('settings_store_test');
    dbPath = '${dir.path}/downloads.db';
  });

  tearDown(() async {
    final Database db = await databaseFactoryFfi.openDatabase(
      dbPath,
      options: OpenDatabaseOptions(singleInstance: true),
    );
    await db.close();
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });

  test('starts with Ask preferred quality and Dark theme', () async {
    final SqfliteSettingsStore store = SqfliteSettingsStore(
      factory: databaseFactoryFfi,
      path: () async => dbPath,
    );
    expect(await store.getPreferredQuality(), PreferredQuality.ask);
    expect(await store.getTheme(), AppTheme.dark);
  });

  test('saves all preferred quality and theme values and survives reopening', () async {
    final SqfliteSettingsStore first = SqfliteSettingsStore(
      factory: databaseFactoryFfi,
      path: () async => dbPath,
    );
    await first.setPreferredQuality(PreferredQuality.good);
    await first.setTheme(AppTheme.auto);

    final Database db = await databaseFactoryFfi.openDatabase(
      dbPath,
      options: OpenDatabaseOptions(singleInstance: true),
    );
    await db.close();

    final SqfliteSettingsStore reopened = SqfliteSettingsStore(
      factory: databaseFactoryFfi,
      path: () async => dbPath,
    );
    expect(await reopened.getPreferredQuality(), PreferredQuality.good);
    expect(await reopened.getTheme(), AppTheme.auto);

    for (final PreferredQuality quality in PreferredQuality.values) {
      await reopened.setPreferredQuality(quality);
      expect(await reopened.getPreferredQuality(), quality);
    }
    for (final AppTheme theme in AppTheme.values) {
      await reopened.setTheme(theme);
      expect(await reopened.getTheme(), theme);
    }
  });

  test('reads unknown stored values as the starting values', () async {
    final SqfliteSettingsStore store = SqfliteSettingsStore(
      factory: databaseFactoryFfi,
      path: () async => dbPath,
    );
    expect(await store.getPreferredQuality(), PreferredQuality.ask);

    final Database db = await databaseFactoryFfi.openDatabase(
      dbPath,
      options: OpenDatabaseOptions(singleInstance: true),
    );
    await db.insert(
      DownloadsDatabase.settingsTable,
      <String, Object?>{'name': 'preferred_quality', 'value': 'ultra_hd'},
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
    await db.insert(
      DownloadsDatabase.settingsTable,
      <String, Object?>{'name': 'theme', 'value': 'sepia'},
      conflictAlgorithm: ConflictAlgorithm.replace,
    );

    expect(await store.getPreferredQuality(), PreferredQuality.ask);
    expect(await store.getTheme(), AppTheme.dark);
  });

  test('upgrades a real version 1 database and keeps its download rows', () async {
    await _createV1DatabaseWithRows(dbPath);

    final SqfliteSettingsStore settings = SqfliteSettingsStore(
      factory: databaseFactoryFfi,
      path: () async => dbPath,
    );
    expect(await settings.getPreferredQuality(), PreferredQuality.ask);
    expect(await settings.getTheme(), AppTheme.dark);
    await settings.setPreferredQuality(PreferredQuality.great);
    await settings.setTheme(AppTheme.light);

    final SqfliteDownloadStore downloads = SqfliteDownloadStore(
      factory: databaseFactoryFfi,
      path: () async => dbPath,
    );
    final DownloadRecord saved = (await downloads.get('saved-1'))!;
    expect(saved.state, DownloadState.saved);
    expect(saved.title, 'Saved Clip');
    expect(saved.videoKey, 'youtube saved1');
    expect(saved.thumbnailPath, '/files/thumbnails/saved-1.jpg');
    expect(saved.durationMs, 90000);
    expect(saved.qualityLabel, '720p');
    expect(saved.fileUri, 'content://downloads/saved-1');
    expect(saved.fileName, 'Saved Clip.mp4');
    expect(saved.sizeBytes, 123456);
    expect(saved.finishedAtMs, 1700000000000);

    final DownloadRecord waiting = (await downloads.get('wait-1'))!;
    expect(waiting.state, DownloadState.waiting);
    expect(waiting.title, 'Waiting Clip');
    expect(waiting.videoKey, 'youtube wait1');

    expect(await settings.getPreferredQuality(), PreferredQuality.great);
    expect(await settings.getTheme(), AppTheme.light);
  });

  test('fresh install and v1 upgrade produce the exact same schema', () async {
    final String freshPath = '${dir.path}/fresh.db';
    final String upgradedPath = '${dir.path}/upgraded.db';

    final SqfliteSettingsStore fresh = SqfliteSettingsStore(
      factory: databaseFactoryFfi,
      path: () async => freshPath,
    );
    expect(await fresh.getTheme(), AppTheme.dark);
    final Database freshDb = await databaseFactoryFfi.openDatabase(
      freshPath,
      options: OpenDatabaseOptions(singleInstance: true),
    );
    await freshDb.close();

    await _createV1DatabaseWithRows(upgradedPath);
    final SqfliteDownloadStore upgraded = SqfliteDownloadStore(
      factory: databaseFactoryFfi,
      path: () async => upgradedPath,
    );
    expect(await upgraded.hasUnfinished(), isTrue);
    final Database upgradedDb = await databaseFactoryFfi.openDatabase(
      upgradedPath,
      options: OpenDatabaseOptions(singleInstance: true),
    );
    await upgradedDb.close();

    final Map<String, Object?> freshSchema = await _readSchema(freshPath);
    final Map<String, Object?> upgradedSchema = await _readSchema(upgradedPath);
    expect(freshSchema['version'], 5);
    expect(upgradedSchema['version'], 5);
    expect(upgradedSchema, equals(freshSchema));
  });

  test('opens again after an earlier version was installed in between', () async {
    final SqfliteSettingsStore first = SqfliteSettingsStore(
      factory: databaseFactoryFfi,
      path: () async => dbPath,
    );
    await first.setPreferredQuality(PreferredQuality.good);
    final Database db = await databaseFactoryFfi.openDatabase(
      dbPath,
      options: OpenDatabaseOptions(singleInstance: true),
    );
    // Version 1 of the app writes its own number and leaves the new table.
    await db.setVersion(1);
    await db.close();

    final SqfliteSettingsStore again = SqfliteSettingsStore(
      factory: databaseFactoryFfi,
      path: () async => dbPath,
    );
    expect(await again.getPreferredQuality(), PreferredQuality.good);
  });

  test('waits for a busy database while opening it', () async {
    final SqfliteSettingsStore setup = SqfliteSettingsStore(
      factory: databaseFactoryFfi,
      path: () async => dbPath,
    );
    await setup.setTheme(AppTheme.light);
    final Database shared = await databaseFactoryFfi.openDatabase(
      dbPath,
      options: OpenDatabaseOptions(singleInstance: true),
    );
    await shared.close();

    // A connection of its own, as another process or isolate would have.
    final Database other = await databaseFactoryFfi.openDatabase(
      dbPath,
      options: OpenDatabaseOptions(singleInstance: false),
    );
    final Completer<void> locked = Completer<void>();
    final Completer<void> release = Completer<void>();
    final Future<void> writing = other.transaction((Transaction _) async {
      locked.complete();
      await release.future;
    }, exclusive: true);
    await locked.future;
    final Timer timer = Timer(
      const Duration(milliseconds: 500),
      release.complete,
    );
    addTearDown(() async {
      timer.cancel();
      if (!release.isCompleted) release.complete();
      await writing;
      await other.close();
    });

    final SqfliteSettingsStore store = SqfliteSettingsStore(
      factory: databaseFactoryFfi,
      path: () async => dbPath,
    );
    expect(await store.getTheme(), AppTheme.light);
  });

  test('settings and downloads open the database with identical version and options', () async {
    final _RecordingFactory factory = _RecordingFactory();
    final SqfliteDownloadStore downloads = SqfliteDownloadStore(
      factory: factory,
      path: () async => dbPath,
    );
    final SqfliteSettingsStore settings = SqfliteSettingsStore(
      factory: factory,
      path: () async => dbPath,
    );

    await downloads.hasUnfinished();
    await settings.getTheme();

    expect(factory.options, hasLength(2));
    for (final OpenDatabaseOptions opts in factory.options) {
      expect(opts.version, 5);
      expect(opts.singleInstance, isTrue);
      // rollbackActiveTransactionOnOpen lives on SqfliteOpenDatabaseOptions
      // (sqflite_common/src/open_options.dart).
      expect((opts as dynamic).rollbackActiveTransactionOnOpen, isFalse);
      expect(opts.onCreate, isNotNull);
      expect(opts.onUpgrade, isNotNull);
      expect(opts.onConfigure, isNotNull);
    }

    final Database db = await databaseFactoryFfi.openDatabase(
      dbPath,
      options: OpenDatabaseOptions(singleInstance: true),
    );
    final List<Map<String, Object?>> rows =
        await db.rawQuery('PRAGMA busy_timeout');
    expect(rows.single.values.single, 5000);
  });

  test('reading and writing settings never opens a transaction', () async {
    final SqfliteSettingsStore setup = SqfliteSettingsStore(
      factory: databaseFactoryFfi,
      path: () async => dbPath,
    );
    expect(await setup.getTheme(), AppTheme.dark);

    final SqfliteSettingsStore screen = SqfliteSettingsStore(
      factory: _NoTransactionFactory(),
      path: () async => dbPath,
    );
    await screen.setPreferredQuality(PreferredQuality.sound);
    await screen.setTheme(AppTheme.light);
    await screen.setLastAppUpdateCheckMs(1700000000000);
    await screen.setHiddenAppVersion('1.2.0');
    const AppUpdateInfo found = AppUpdateInfo(
      version: '1.3.0',
      downloadUrl: 'https://example.com/1.3.0.apk',
      sizeBytes: 1000,
      sha256:
          '78e91617a0e65e27f545c9fd3a9fca67ccb9afeb253d769d4ed48e8874cb57ec',
    );
    expect(await screen.getFoundAppUpdate(), isNull);
    await screen.setFoundAppUpdate(found);
    expect(await screen.getPreferredQuality(), PreferredQuality.sound);
    expect(await screen.getTheme(), AppTheme.light);
    expect(await screen.getLastAppUpdateCheckMs(), 1700000000000);
    expect(await screen.getHiddenAppVersion(), '1.2.0');
    expect(await screen.getFoundAppUpdate(), found);
    await screen.setFoundAppUpdate(null);
    expect(await screen.getFoundAppUpdate(), isNull);
  });
}
