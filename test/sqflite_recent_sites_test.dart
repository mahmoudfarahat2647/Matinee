import 'dart:convert';
import 'dart:io';

import 'package:downloader/domain/download_job.dart';
import 'package:downloader/domain/download_record.dart';
import 'package:downloader/domain/i_recent_sites.dart';
import 'package:downloader/domain/i_settings_store.dart';
import 'package:downloader/domain/media_info.dart';
import 'package:downloader/domain/preferred_quality.dart';
import 'package:downloader/infrastructure/sqflite_download_store.dart';
import 'package:downloader/infrastructure/sqflite_recent_sites.dart';
import 'package:downloader/infrastructure/sqflite_settings_store.dart';
import 'package:downloader/presentation/videos/videos_tab.dart';
import 'package:flutter/material.dart';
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
  }) => _db.insert(table, values, conflictAlgorithm: conflictAlgorithm);

  @override
  Future<List<Map<String, Object?>>> rawQuery(
    String sql, [
    List<Object?>? arguments,
  ]) => _db.rawQuery(sql, arguments);

  @override
  Future<int> rawInsert(String sql, [List<Object?>? arguments]) =>
      _db.rawInsert(sql, arguments);

  @override
  Future<int> rawUpdate(String sql, [List<Object?>? arguments]) =>
      _db.rawUpdate(sql, arguments);

  @override
  Future<int> delete(
    String table, {
    String? where,
    List<Object?>? whereArgs,
  }) => _db.delete(table, where: where, whereArgs: whereArgs);
}

Future<void> _createV4DatabaseWithSites(String dbPath) async {
  await _createV2DatabaseWithRows(dbPath);
  final Database db = await databaseFactoryFfi.openDatabase(
    dbPath,
    options: OpenDatabaseOptions(
      version: 4,
      singleInstance: true,
      rollbackActiveTransactionOnOpen: false,
      onUpgrade: (Database db, int oldVersion, int _) async {
        await db.execute('''
          CREATE TABLE IF NOT EXISTS sites (
            host TEXT PRIMARY KEY,
            url TEXT NOT NULL,
            title TEXT NOT NULL,
            last_visited_ms INTEGER NOT NULL
          )
        ''');
        await db.execute(
          'CREATE INDEX IF NOT EXISTS idx_sites_last_visited '
          'ON sites (last_visited_ms DESC)',
        );
      },
    ),
  );
  await db.insert('sites', <String, Object?>{
    'host': 'before-v5.example',
    'url': 'https://before-v5.example/v',
    'title': 'Before V5',
    'last_visited_ms': 9000,
  });
  await db.close();
}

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
  await db.close();
}

Future<void> _createV2DatabaseWithRows(String dbPath) async {
  await _createV1DatabaseWithRows(dbPath);
  final Database db = await databaseFactoryFfi.openDatabase(
    dbPath,
    options: OpenDatabaseOptions(
      version: 2,
      singleInstance: true,
      rollbackActiveTransactionOnOpen: false,
      onUpgrade: (Database db, int oldVersion, int _) async {
        await db.execute('''
      CREATE TABLE IF NOT EXISTS settings (
        name TEXT PRIMARY KEY,
        value TEXT NOT NULL
      )
    ''');
      },
    ),
  );
  await db.insert('settings', <String, Object?>{
    'name': 'preferred_quality',
    'value': 'good',
  });
  await db.insert('settings', <String, Object?>{
    'name': 'theme',
    'value': 'light',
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
    dir = Directory.systemTemp.createTempSync('recent_sites_test');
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

  test('starts empty, keeps the last 8 sites newest first, and persists', () async {
    final SqfliteRecentSites store = SqfliteRecentSites(
      factory: databaseFactoryFfi,
      path: () async => dbPath,
    );
    expect(await store.list(), isEmpty);

    for (int i = 1; i <= 10; i++) {
      await store.record(
        RecentSite(
          host: 'site$i.example',
          url: 'https://site$i.example/watch/$i',
          title: 'Site $i',
          lastVisitedAtMs: i * 1000,
        ),
      );
    }

    final Database db = await databaseFactoryFfi.openDatabase(
      dbPath,
      options: OpenDatabaseOptions(singleInstance: true),
    );
    await db.close();

    final SqfliteRecentSites reopened = SqfliteRecentSites(
      factory: databaseFactoryFfi,
      path: () async => dbPath,
    );
    final List<RecentSite> sites = await reopened.list();
    expect(sites, hasLength(IRecentSites.defaultLimit));
    expect(sites.first.host, 'site10.example');
    expect(sites.last.host, 'site3.example');
  });

  test('forgets sites that are no longer among the last 8', () async {
    final SqfliteRecentSites store = SqfliteRecentSites(
      factory: databaseFactoryFfi,
      path: () async => dbPath,
    );
    for (int i = 1; i <= 10; i++) {
      await store.record(
        RecentSite(
          host: 'site$i.example',
          url: 'https://site$i.example/',
          title: 'Site $i',
          lastVisitedAtMs: i * 1000,
        ),
      );
    }
    final List<RecentSite> kept = await store.list(limit: 100);
    expect(kept.map((RecentSite s) => s.host), <String>[
      for (int i = 10; i >= 3; i--) 'site$i.example',
    ]);
  });

  test('revisiting a host updates its row and moves it to the top', () async {
    final SqfliteRecentSites store = SqfliteRecentSites(
      factory: databaseFactoryFfi,
      path: () async => dbPath,
    );
    await store.record(
      const RecentSite(
        host: 'alpha.example',
        url: 'https://alpha.example/1',
        title: 'Alpha 1',
        lastVisitedAtMs: 1000,
      ),
    );
    await store.record(
      const RecentSite(
        host: 'beta.example',
        url: 'https://beta.example/1',
        title: 'Beta',
        lastVisitedAtMs: 2000,
      ),
    );
    await store.record(
      const RecentSite(
        host: 'alpha.example',
        url: 'https://alpha.example/2',
        title: 'Alpha 2',
        lastVisitedAtMs: 3000,
      ),
    );

    final List<RecentSite> sites = await store.list();
    expect(sites.map((RecentSite s) => s.host).toList(), <String>[
      'alpha.example',
      'beta.example',
    ]);
    expect(sites.first.url, 'https://alpha.example/2');
    expect(sites.first.title, 'Alpha 2');
  });

  test('clear removes all recorded sites', () async {
    final SqfliteRecentSites store = SqfliteRecentSites(
      factory: databaseFactoryFfi,
      path: () async => dbPath,
    );
    await store.record(
      const RecentSite(
        host: 'alpha.example',
        url: 'https://alpha.example',
        title: 'Alpha',
        lastVisitedAtMs: 1000,
      ),
    );
    await store.clear();
    expect(await store.list(), isEmpty);
  });

  test('upgrades a v1 (1.1) database to v3 and keeps its download rows', () async {
    await _createV1DatabaseWithRows(dbPath);
    final SqfliteRecentSites sites = SqfliteRecentSites(
      factory: databaseFactoryFfi,
      path: () async => dbPath,
    );
    expect(await sites.list(), isEmpty);
    await sites.record(
      const RecentSite(
        host: 'example.com',
        url: 'https://example.com/v',
        title: 'Example',
        lastVisitedAtMs: 5000,
      ),
    );

    final SqfliteDownloadStore downloads = SqfliteDownloadStore(
      factory: databaseFactoryFfi,
      path: () async => dbPath,
    );
    final DownloadRecord saved = (await downloads.get('saved-1'))!;
    expect(saved.title, 'Saved Clip');
    expect(saved.state, DownloadState.saved);
    expect((await sites.list()).single.host, 'example.com');
  });

  testWidgets('Videos shows what a v1 (1.1) database had saved', (
    WidgetTester tester,
  ) async {
    final SqfliteDownloadStore store = SqfliteDownloadStore(
      factory: databaseFactoryFfi,
      path: () async => dbPath,
    );
    await tester.runAsync(() async {
      await _createV1DatabaseWithRows(dbPath);
      await tester.pumpWidget(
        MaterialApp(home: Scaffold(body: VideosTab(store: store))),
      );
      final Stopwatch waited = Stopwatch()..start();
      while (find.text('Saved Clip').evaluate().isEmpty &&
          waited.elapsed < const Duration(seconds: 10)) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
        await tester.pump();
      }
    });
    expect(find.text('Saved Clip'), findsOneWidget);
    expect(find.text('Play'), findsOneWidget);
    expect((await tester.runAsync(() => _readSchema(dbPath)))!['version'], 5);
    await tester.pumpWidget(const SizedBox());
  });

  test('upgrades a v2 database to v3 and keeps downloads and settings', () async {
    await _createV2DatabaseWithRows(dbPath);
    final SqfliteRecentSites sites = SqfliteRecentSites(
      factory: databaseFactoryFfi,
      path: () async => dbPath,
    );
    expect(await sites.list(), isEmpty);

    final SqfliteDownloadStore downloads = SqfliteDownloadStore(
      factory: databaseFactoryFfi,
      path: () async => dbPath,
    );
    final SqfliteSettingsStore settings = SqfliteSettingsStore(
      factory: databaseFactoryFfi,
      path: () async => dbPath,
    );
    expect((await downloads.get('saved-1'))!.title, 'Saved Clip');
    expect(await settings.getPreferredQuality(), PreferredQuality.good);
    expect(await settings.getTheme(), AppTheme.light);
  });

  test('fresh install, v1 upgrade, and v2 upgrade produce identical v3 schema', () async {
    final String freshPath = '${dir.path}/fresh.db';
    final String fromV1Path = '${dir.path}/from_v1.db';
    final String fromV2Path = '${dir.path}/from_v2.db';

    await SqfliteRecentSites(
      factory: databaseFactoryFfi,
      path: () async => freshPath,
    ).list();
    await _createV1DatabaseWithRows(fromV1Path);
    await SqfliteRecentSites(
      factory: databaseFactoryFfi,
      path: () async => fromV1Path,
    ).list();
    await _createV2DatabaseWithRows(fromV2Path);
    await SqfliteRecentSites(
      factory: databaseFactoryFfi,
      path: () async => fromV2Path,
    ).list();

    for (final String p in <String>[freshPath, fromV1Path, fromV2Path]) {
      final Database db = await databaseFactoryFfi.openDatabase(
        p,
        options: OpenDatabaseOptions(singleInstance: true),
      );
      await db.close();
    }

    final Map<String, Object?> freshSchema = await _readSchema(freshPath);
    final Map<String, Object?> v1Schema = await _readSchema(fromV1Path);
    final Map<String, Object?> v2Schema = await _readSchema(fromV2Path);
    expect(freshSchema['version'], 5);
    expect(v1Schema, equals(freshSchema));
    expect(v2Schema, equals(freshSchema));
  });

  test('opens again after an earlier version sets user_version back to 2', () async {
    final SqfliteRecentSites first = SqfliteRecentSites(
      factory: databaseFactoryFfi,
      path: () async => dbPath,
    );
    await first.record(
      const RecentSite(
        host: 'kept.example',
        url: 'https://kept.example/1',
        title: 'Kept',
        lastVisitedAtMs: 4200,
      ),
    );
    final Database db = await databaseFactoryFfi.openDatabase(
      dbPath,
      options: OpenDatabaseOptions(singleInstance: true),
    );
    await db.setVersion(2);
    await db.close();

    final SqfliteRecentSites again = SqfliteRecentSites(
      factory: databaseFactoryFfi,
      path: () async => dbPath,
    );
    final List<RecentSite> sites = await again.list();
    expect(sites, hasLength(1));
    expect(sites.single.host, 'kept.example');
    expect(sites.single.title, 'Kept');
  });

  test('all stores open the database with identical version 3 and options', () async {
    final _RecordingFactory factory = _RecordingFactory();
    await SqfliteDownloadStore(
      factory: factory,
      path: () async => dbPath,
    ).hasUnfinished();
    await SqfliteSettingsStore(
      factory: factory,
      path: () async => dbPath,
    ).getTheme();
    await SqfliteRecentSites(
      factory: factory,
      path: () async => dbPath,
    ).list();

    expect(factory.options, hasLength(3));
    for (final OpenDatabaseOptions opts in factory.options) {
      expect(opts.version, 5);
      expect(opts.singleInstance, isTrue);
      expect((opts as dynamic).rollbackActiveTransactionOnOpen, isFalse);
      expect(opts.onCreate, isNotNull);
      expect(opts.onUpgrade, isNotNull);
      expect(opts.onConfigure, isNotNull);
    }
  });

  test('reading, recording, and clearing sites never opens a transaction', () async {
    await SqfliteRecentSites(
      factory: databaseFactoryFfi,
      path: () async => dbPath,
    ).list();

    final SqfliteRecentSites screen = SqfliteRecentSites(
      factory: _NoTransactionFactory(),
      path: () async => dbPath,
    );
    await screen.record(
      const RecentSite(
        host: 'txfree.example',
        url: 'https://txfree.example/1',
        title: 'Tx Free',
        lastVisitedAtMs: 1000,
      ),
    );
    expect((await screen.list()).single.host, 'txfree.example');
    await screen.remove('txfree.example');
    expect(await screen.list(), isEmpty);
    await screen.record(
      const RecentSite(
        host: 'txfree.example',
        url: 'https://txfree.example/1',
        title: 'Tx Free',
        lastVisitedAtMs: 1000,
      ),
    );
    expect(await screen.setSaved('txfree.example', true), isTrue);
    expect(await screen.setSaved('txfree.example', false), isTrue);
    await screen.clear();
    expect(await screen.list(), isEmpty);
  });

  test('removes one site without affecting others and persists', () async {
    final SqfliteRecentSites store = SqfliteRecentSites(
      factory: databaseFactoryFfi,
      path: () async => dbPath,
    );
    await store.record(
      const RecentSite(
        host: 'alpha.example',
        url: 'https://alpha.example/',
        title: 'Alpha',
        lastVisitedAtMs: 1000,
      ),
    );
    await store.record(
      const RecentSite(
        host: 'beta.example',
        url: 'https://beta.example/',
        title: 'Beta',
        lastVisitedAtMs: 2000,
      ),
    );
    await store.remove('alpha.example');

    final SqfliteRecentSites reopened = SqfliteRecentSites(
      factory: databaseFactoryFfi,
      path: () async => dbPath,
    );
    final List<RecentSite> sites = await reopened.list();
    expect(sites.map((RecentSite s) => s.host).toList(), <String>[
      'beta.example',
    ]);
  });

  test('visiting a saved site updates it and keeps it saved', () async {
    final SqfliteRecentSites store = SqfliteRecentSites(
      factory: databaseFactoryFfi,
      path: () async => dbPath,
    );
    await store.record(
      const RecentSite(
        host: 'fav.example',
        url: 'https://fav.example/1',
        title: 'Old Title',
        lastVisitedAtMs: 1000,
      ),
    );
    expect(await store.setSaved('fav.example', true), isTrue);

    await store.record(
      const RecentSite(
        host: 'fav.example',
        url: 'https://fav.example/2',
        title: 'New Title',
        lastVisitedAtMs: 5000,
      ),
    );

    final RecentSite site = (await store.list()).single;
    expect(site.saved, isTrue);
    expect(site.url, 'https://fav.example/2');
    expect(site.title, 'New Title');
    expect(site.lastVisitedAtMs, 5000);
  });

  test('saved sites survive 8 newer visits and clear()', () async {
    final SqfliteRecentSites store = SqfliteRecentSites(
      factory: databaseFactoryFfi,
      path: () async => dbPath,
    );
    await store.record(
      const RecentSite(
        host: 'fav.example',
        url: 'https://fav.example/',
        title: 'Fav',
        lastVisitedAtMs: 100,
      ),
    );
    expect(await store.setSaved('fav.example', true), isTrue);

    for (int i = 1; i <= 9; i++) {
      await store.record(
        RecentSite(
          host: 'recent$i.example',
          url: 'https://recent$i.example/',
          title: 'Recent $i',
          lastVisitedAtMs: i * 1000,
        ),
      );
    }

    final List<RecentSite> afterVisits = await store.list();
    expect(
      afterVisits.where((RecentSite s) => s.saved).map((RecentSite s) => s.host),
      <String>['fav.example'],
    );
    expect(afterVisits.where((RecentSite s) => !s.saved), hasLength(8));

    await store.clear();
    final List<RecentSite> afterClear = await store.list();
    expect(afterClear.map((RecentSite s) => s.host).toList(), <String>[
      'fav.example',
    ]);
    expect(afterClear.single.saved, isTrue);
  });

  test('allows up to 8 saved sites and refuses the ninth', () async {
    final SqfliteRecentSites store = SqfliteRecentSites(
      factory: databaseFactoryFfi,
      path: () async => dbPath,
    );
    for (int i = 1; i <= 9; i++) {
      await store.record(
        RecentSite(
          host: 's$i.example',
          url: 'https://s$i.example/',
          title: 'S $i',
          lastVisitedAtMs: i * 1000,
        ),
      );
    }
    // Wait: recording 9 unsaved sites trimmed s1.example, so save one at a time.
    for (int i = 2; i <= 9; i++) {
      expect(await store.setSaved('s$i.example', true), isTrue);
    }
    await store.record(
      const RecentSite(
        host: 'extra.example',
        url: 'https://extra.example/',
        title: 'Extra',
        lastVisitedAtMs: 20000,
      ),
    );
    expect(await store.setSaved('extra.example', true), isFalse);
    final List<RecentSite> sites = await store.list();
    expect(sites.where((RecentSite s) => s.saved), hasLength(8));
    expect(
      sites.firstWhere((RecentSite s) => s.host == 'extra.example').saved,
      isFalse,
    );
  });

  test('unsaving a site moves it to the top of Recent', () async {
    final SqfliteRecentSites store = SqfliteRecentSites(
      factory: databaseFactoryFfi,
      path: () async => dbPath,
    );
    await store.record(
      const RecentSite(
        host: 'old-fav.example',
        url: 'https://old-fav.example/',
        title: 'Old Fav',
        lastVisitedAtMs: 100,
      ),
    );
    expect(await store.setSaved('old-fav.example', true), isTrue);
    for (int i = 1; i <= 8; i++) {
      await store.record(
        RecentSite(
          host: 'r$i.example',
          url: 'https://r$i.example/',
          title: 'R $i',
          lastVisitedAtMs: i * 1000,
        ),
      );
    }

    expect(await store.setSaved('old-fav.example', false), isTrue);
    final List<RecentSite> sites = await store.list();
    expect(sites.where((RecentSite s) => s.saved), isEmpty);
    expect(sites, hasLength(IRecentSites.defaultLimit));
    expect(sites.first.host, 'old-fav.example');
    expect(sites.first.saved, isFalse);
  });

  test('upgrades a v4 database to v5 and keeps existing sites', () async {
    await _createV4DatabaseWithSites(dbPath);
    final SqfliteRecentSites sites = SqfliteRecentSites(
      factory: databaseFactoryFfi,
      path: () async => dbPath,
    );
    final List<RecentSite> rows = await sites.list();
    expect(rows, hasLength(1));
    expect(rows.single.host, 'before-v5.example');
    expect(rows.single.title, 'Before V5');
    expect(rows.single.saved, isFalse);
    expect((await _readSchema(dbPath))['version'], 5);
  });

  test('upgrades cleanly when user_version is set back to 4 with saved column present', () async {
    final SqfliteRecentSites first = SqfliteRecentSites(
      factory: databaseFactoryFfi,
      path: () async => dbPath,
    );
    await first.record(
      const RecentSite(
        host: 'kept.example',
        url: 'https://kept.example/',
        title: 'Kept',
        lastVisitedAtMs: 4200,
      ),
    );
    expect(await first.setSaved('kept.example', true), isTrue);
    final Database db = await databaseFactoryFfi.openDatabase(
      dbPath,
      options: OpenDatabaseOptions(singleInstance: true),
    );
    await db.setVersion(4);
    await db.close();

    final SqfliteRecentSites again = SqfliteRecentSites(
      factory: databaseFactoryFfi,
      path: () async => dbPath,
    );
    final List<RecentSite> rows = await again.list();
    expect(rows, hasLength(1));
    expect(rows.single.host, 'kept.example');
    expect(rows.single.saved, isTrue);
  });
}
