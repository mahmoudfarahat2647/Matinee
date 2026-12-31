import 'dart:io';

import 'package:path_provider/path_provider.dart';

import 'package:downloader/domain/download_job.dart';
import 'package:downloader/domain/download_record.dart';
import 'package:downloader/domain/i_download_store.dart';

/// Removes leftover unfinished download files from the app's own files, and
/// those that versions up to 1.0.1 kept in the cache.
///
/// Only touches `media/` and `downloads/` under `filesDir`, never
/// `thumbnails/` or any directory owned by Android or Flutter. In the cache it
/// touches only `media/` and the entries named `vd_*` and `hls_*`.
class DownloadFilesCleanup {
  DownloadFilesCleanup._();

  /// Failed downloads and unchosen link details stay this long.
  static const Duration keepAge = Duration(days: 2);

  /// Subdirectory under `filesDir` holding yt-dlp info files and job folders.
  static const String mediaDirName = 'media';

  /// Subdirectory under `filesDir` holding direct and HLS temp files.
  static const String directDirName = 'downloads';

  /// Direct and HLS temp files of older versions, directly in the cache.
  static final RegExp _oldTempName = RegExp(r'^(vd|hls)_');

  /// Cleans leftover files when the download service starts, before recovery.
  ///
  /// Deletes nothing when [store] cannot be read.
  static Future<void> cleanUpAtStart({
    required IDownloadStore store,
    Future<Directory> Function()? filesDir,
    Future<Directory> Function()? cacheDir,
    DateTime Function()? now,
  }) async {
    final DateTime current = (now ?? DateTime.now)();
    final _Retention? retention = await _readRetention(store, current);
    if (retention == null) return;

    final Directory files = await (filesDir ?? getApplicationSupportDirectory)();
    await _clearDirectory(Directory('${files.path}/$directDirName'));
    await _cleanMediaDirectory(
      Directory('${files.path}/$mediaDirName'),
      retention,
      current.subtract(keepAge),
      deleteFolders: true,
    );
    await _cleanOldCache(
      cacheDir ?? getTemporaryDirectory,
      retention,
      current.subtract(keepAge),
    );
  }

  /// Removes what an older version left in the cache. No download continues
  /// from there, but unfinished and failed rows may still name an info file.
  static Future<void> _cleanOldCache(
    Future<Directory> Function() cacheDir,
    _Retention retention,
    DateTime limit,
  ) async {
    try {
      final Directory cache = await cacheDir();
      await _clearDirectory(
        cache,
        where: (FileSystemEntity entry) =>
            _oldTempName.hasMatch(_baseName(entry.path)),
      );
      final Directory media = Directory('${cache.path}/$mediaDirName');
      await _clearDirectory(
        media,
        where: (FileSystemEntity entry) => entry is Directory,
      );
      await _cleanMediaDirectory(media, retention, limit, deleteFolders: false);
    } catch (_) {
      // Best-effort; next service start retries.
    }
  }

  /// Removes expired unchosen info files from [mediaDir] without touching
  /// download folders or info files still referenced by active rows.
  ///
  /// When [store] is given and cannot be read, deletes nothing.
  static Future<void> deleteOldInfoFiles(
    Directory mediaDir, {
    IDownloadStore? store,
    DateTime Function()? now,
  }) async {
    final DateTime current = (now ?? DateTime.now)();
    final _Retention? retention = store == null
        ? const _Retention.empty()
        : await _readRetention(store, current);
    if (retention == null) return;
    await _cleanMediaDirectory(
      mediaDir,
      retention,
      current.subtract(keepAge),
      deleteFolders: false,
    );
  }

  /// Returns true when [a] and [b] refer to the same directory (including
  /// Android's `/data/data/` and `/data/user/0/` symlinks).
  static bool isSameDirectory(Directory a, Directory b) {
    if (a.path == b.path) return true;
    try {
      return a.resolveSymbolicLinksSync() == b.resolveSymbolicLinksSync();
    } catch (_) {
      return false;
    }
  }

  static Future<_Retention?> _readRetention(
    IDownloadStore store,
    DateTime now,
  ) async {
    final List<DownloadRecord> rows;
    try {
      rows = await store.listByState(<DownloadState>{
        DownloadState.waiting,
        DownloadState.running,
        DownloadState.failed,
        DownloadState.saved,
      });
    } catch (_) {
      // Without knowing which rows exist, nothing may be deleted.
      return null;
    }
    return _Retention.fromRows(rows, now.subtract(keepAge));
  }

  /// Empties [dir], or deletes only the entries that match [where].
  static Future<void> _clearDirectory(
    Directory dir, {
    bool Function(FileSystemEntity entry)? where,
  }) async {
    try {
      if (!await dir.exists()) return;
      await for (final FileSystemEntity entry in dir.list()) {
        if (where != null && !where(entry)) continue;
        try {
          await entry.delete(recursive: true);
        } catch (_) {
          // Best-effort; next service start retries.
        }
      }
    } catch (_) {
      // Best-effort; next service start retries.
    }
  }

  static Future<void> _cleanMediaDirectory(
    Directory mediaDir,
    _Retention retention,
    DateTime limit, {
    required bool deleteFolders,
  }) async {
    try {
      if (!await mediaDir.exists()) return;
      await for (final FileSystemEntity entry in mediaDir.list()) {
        try {
          final String name = _baseName(entry.path);
          if (entry is Directory) {
            if (!deleteFolders) continue;
            if (await _shouldDeleteFolder(entry, name, retention, limit)) {
              await entry.delete(recursive: true);
            }
          } else if (entry is File) {
            if (await _shouldDeleteFile(entry, name, retention, limit)) {
              await entry.delete();
            }
          }
        } catch (_) {
          // Leftovers only cost space; the next cleanup tries again.
        }
      }
    } catch (_) {
      // Leftovers only cost space; the next cleanup tries again.
    }
  }

  static Future<bool> _shouldDeleteFolder(
    Directory entry,
    String name,
    _Retention retention,
    DateTime limit,
  ) async {
    if (retention.alwaysKeepFolders.contains(name)) return false;
    if (retention.failedKeepFolders.contains(name)) return false;
    if (retention.failedUnknownAgeFolders.contains(name)) {
      return (await entry.stat()).modified.isBefore(limit);
    }
    return true;
  }

  static Future<bool> _shouldDeleteFile(
    File entry,
    String name,
    _Retention retention,
    DateTime limit,
  ) async {
    if (retention.alwaysKeepInfoNames.contains(name)) return false;
    if (retention.failedKeepInfoNames.contains(name)) return false;
    if (retention.failedUnknownAgeInfoNames.contains(name)) {
      return (await entry.stat()).modified.isBefore(limit);
    }
    if (retention.failedExpiredInfoNames.contains(name)) return true;
    if (retention.savedInfoNames.contains(name)) return true;
    return (await entry.stat()).modified.isBefore(limit);
  }

  static String _baseName(String path) =>
      path.split(RegExp(r'[/\\]')).where((String s) => s.isNotEmpty).last;
}

class _Retention {
  const _Retention({
    required this.alwaysKeepFolders,
    required this.failedKeepFolders,
    required this.failedUnknownAgeFolders,
    required this.alwaysKeepInfoNames,
    required this.failedKeepInfoNames,
    required this.failedUnknownAgeInfoNames,
    required this.failedExpiredInfoNames,
    required this.savedInfoNames,
  });

  const _Retention.empty()
    : alwaysKeepFolders = const <String>{},
      failedKeepFolders = const <String>{},
      failedUnknownAgeFolders = const <String>{},
      alwaysKeepInfoNames = const <String>{},
      failedKeepInfoNames = const <String>{},
      failedUnknownAgeInfoNames = const <String>{},
      failedExpiredInfoNames = const <String>{},
      savedInfoNames = const <String>{};

  final Set<String> alwaysKeepFolders;
  final Set<String> failedKeepFolders;
  final Set<String> failedUnknownAgeFolders;
  final Set<String> alwaysKeepInfoNames;
  final Set<String> failedKeepInfoNames;
  final Set<String> failedUnknownAgeInfoNames;
  final Set<String> failedExpiredInfoNames;
  final Set<String> savedInfoNames;

  factory _Retention.fromRows(List<DownloadRecord> rows, DateTime limit) {
    final Set<String> alwaysKeepFolders = <String>{};
    final Set<String> failedKeepFolders = <String>{};
    final Set<String> failedUnknownAgeFolders = <String>{};
    final Set<String> alwaysKeepInfoNames = <String>{};
    final Set<String> failedKeepInfoNames = <String>{};
    final Set<String> failedUnknownAgeInfoNames = <String>{};
    final Set<String> failedExpiredInfoNames = <String>{};
    final Set<String> savedInfoNames = <String>{};

    for (final DownloadRecord row in rows) {
      final DownloadJob? job = row.job;
      final String? infoName =
          job is MediaDownloadJob && job.infoFilePath.isNotEmpty
          ? DownloadFilesCleanup._baseName(job.infoFilePath)
          : null;
      switch (row.state) {
        case DownloadState.reading:
          break;
        case DownloadState.waiting:
        case DownloadState.running:
          alwaysKeepFolders.add(row.id);
          if (infoName != null) alwaysKeepInfoNames.add(infoName);
        case DownloadState.failed:
          final int? finishedAt = row.finishedAtMs;
          if (finishedAt == null) {
            failedUnknownAgeFolders.add(row.id);
            if (infoName != null) failedUnknownAgeInfoNames.add(infoName);
          } else if (!DateTime.fromMillisecondsSinceEpoch(
            finishedAt,
          ).isBefore(limit)) {
            failedKeepFolders.add(row.id);
            if (infoName != null) failedKeepInfoNames.add(infoName);
          } else {
            if (infoName != null) failedExpiredInfoNames.add(infoName);
          }
        case DownloadState.saved:
          if (infoName != null) savedInfoNames.add(infoName);
      }
    }

    return _Retention(
      alwaysKeepFolders: alwaysKeepFolders,
      failedKeepFolders: failedKeepFolders,
      failedUnknownAgeFolders: failedUnknownAgeFolders,
      alwaysKeepInfoNames: alwaysKeepInfoNames,
      failedKeepInfoNames: failedKeepInfoNames,
      failedUnknownAgeInfoNames: failedUnknownAgeInfoNames,
      failedExpiredInfoNames: failedExpiredInfoNames,
      savedInfoNames: savedInfoNames,
    );
  }
}
