import 'dart:convert';

import 'package:sqflite/sqflite.dart';

import 'package:downloader/domain/app_update.dart';
import 'package:downloader/domain/i_settings_store.dart';
import 'package:downloader/domain/preferred_quality.dart';

import 'downloads_database.dart';

/// SQLite-backed [ISettingsStore] sharing `downloads.db` with downloads.
///
/// Uses single-statement reads and writes without transactions so closing the
/// screen can never leave a transaction open for the download service.
class SqfliteSettingsStore implements ISettingsStore {
  /// Creates a store using [database], or opening [path] through [factory].
  SqfliteSettingsStore({
    DatabaseFactory? factory,
    Future<String> Function()? path,
    DownloadsDatabase? database,
  }) : _database = database ?? DownloadsDatabase(factory: factory, path: path);

  static const String _preferredQualityKey = 'preferred_quality';
  static const String _themeKey = 'theme';
  static const String _lastAppUpdateCheckMsKey = 'app_update_last_check_ms';
  static const String _foundAppUpdateKey = 'app_update_found';
  static const String _hiddenAppVersionKey = 'app_update_hidden_version';

  final DownloadsDatabase _database;

  @override
  Future<PreferredQuality> getPreferredQuality() async {
    final String? raw = await _read(_preferredQualityKey);
    return PreferredQuality.values.asNameMap()[raw] ?? PreferredQuality.ask;
  }

  @override
  Future<void> setPreferredQuality(PreferredQuality quality) =>
      _write(_preferredQualityKey, quality.name);

  @override
  Future<AppTheme> getTheme() async {
    final String? raw = await _read(_themeKey);
    return AppTheme.values.asNameMap()[raw] ?? AppTheme.dark;
  }

  @override
  Future<void> setTheme(AppTheme theme) => _write(_themeKey, theme.name);

  @override
  Future<int?> getLastAppUpdateCheckMs() async {
    final String? raw = await _read(_lastAppUpdateCheckMsKey);
    return raw == null ? null : int.tryParse(raw);
  }

  @override
  Future<void> setLastAppUpdateCheckMs(int timestampMs) =>
      _write(_lastAppUpdateCheckMsKey, timestampMs.toString());

  @override
  Future<AppUpdateInfo?> getFoundAppUpdate() async {
    final String? raw = await _read(_foundAppUpdateKey);
    if (raw == null || raw.isEmpty) return null;
    try {
      return AppUpdateInfo.fromJson(jsonDecode(raw));
    } on FormatException {
      return null;
    }
  }

  @override
  Future<void> setFoundAppUpdate(AppUpdateInfo? release) => _write(
    _foundAppUpdateKey,
    release == null ? '' : jsonEncode(release.toJson()),
  );

  @override
  Future<String?> getHiddenAppVersion() async {
    final String? raw = await _read(_hiddenAppVersionKey);
    if (raw == null || raw.isEmpty) return null;
    return raw;
  }

  @override
  Future<void> setHiddenAppVersion(String version) =>
      _write(_hiddenAppVersionKey, version);

  Future<String?> _read(String name) async {
    final Database db = await _database.open();
    final List<Map<String, Object?>> rows =
        await DownloadsDatabase.withBusyRetry(
          () => db.query(
            DownloadsDatabase.settingsTable,
            columns: <String>['value'],
            where: 'name = ?',
            whereArgs: <Object?>[name],
            limit: 1,
          ),
        );
    return rows.isEmpty ? null : rows.single['value'] as String?;
  }

  Future<void> _write(String name, String value) async {
    final Database db = await _database.open();
    await DownloadsDatabase.withBusyRetry(
      () => db.insert(
        DownloadsDatabase.settingsTable,
        <String, Object?>{'name': name, 'value': value},
        conflictAlgorithm: ConflictAlgorithm.replace,
      ),
    );
  }
}
