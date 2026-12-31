import 'dart:io';

import 'package:path_provider/path_provider.dart';

import 'package:downloader/domain/download_job.dart';
import 'package:downloader/domain/download_record.dart';
import 'package:downloader/domain/i_download_store.dart';
import 'package:downloader/domain/i_unfinished_files.dart';
import 'download_files_cleanup.dart';

/// A file or folder, and the failed download that left it.
typedef _Leftover = ({String rowId, FileSystemEntity entity});

/// Finds and removes the files left by downloads that failed.
///
/// Only looks at folders named after failed jobs and the info files of failed
/// yt-dlp jobs, both inside `filesDir/media/`. Saved videos, active downloads
/// and every other folder stay as they are.
class UnfinishedFilesCleanup implements IUnfinishedFiles {
  /// Creates a cleanup backed by [store] and the app's files directory.
  UnfinishedFilesCleanup({
    required this._store,
    Future<Directory> Function()? filesDir,
  }) : _filesDir = filesDir ?? getApplicationSupportDirectory;

  final IDownloadStore _store;
  final Future<Directory> Function() _filesDir;

  @override
  Future<int> sizeBytes() async {
    final List<_Leftover> leftovers = await _leftovers();
    int total = 0;
    for (final _Leftover leftover in leftovers) {
      total += await _sizeOf(leftover.entity);
    }
    return total;
  }

  @override
  Future<void> clear() async {
    final List<_Leftover> leftovers = await _leftovers();
    for (final _Leftover leftover in leftovers) {
      try {
        // Retry may have started it again meanwhile; it needs its files then.
        final DownloadRecord? row = await _store.get(leftover.rowId);
        if (row?.state != DownloadState.failed) continue;
        await leftover.entity.delete(recursive: true);
      } catch (_) {
        // Best effort; a later Clear tries again.
      }
    }
  }

  Future<List<_Leftover>> _leftovers() async {
    final List<DownloadRecord> failed;
    try {
      failed = await _store.listByState(<DownloadState>{
        DownloadState.failed,
      });
    } catch (_) {
      // Without knowing which rows failed, nothing may be measured or removed.
      return const <_Leftover>[];
    }
    final Directory files = await _filesDir();
    final Directory media = Directory(
      '${files.path}/${DownloadFilesCleanup.mediaDirName}',
    );
    final String mediaPrefix = '${media.path}${Platform.pathSeparator}';
    final Set<String> seenFolders = <String>{};
    final Set<String> seenInfoFiles = <String>{};
    final List<_Leftover> found = <_Leftover>[];
    for (final DownloadRecord row in failed) {
      final DownloadJob? job = row.job;
      if (job == null) continue;
      if (seenFolders.add(row.id)) {
        final Directory folder = Directory('$mediaPrefix${row.id}');
        if (await folder.exists()) found.add((rowId: row.id, entity: folder));
      }
      if (job is MediaDownloadJob && job.infoFilePath.isNotEmpty) {
        final File info = File(job.infoFilePath);
        try {
          if (!await info.exists()) continue;
          if (!DownloadFilesCleanup.isSameDirectory(info.parent, media)) {
            continue;
          }
        } catch (_) {
          continue;
        }
        if (seenInfoFiles.add(info.path)) {
          found.add((rowId: row.id, entity: info));
        }
      }
    }
    return found;
  }

  static Future<int> _sizeOf(FileSystemEntity entity) async {
    try {
      if (entity is File) return await entity.length();
      if (entity is Directory) {
        int total = 0;
        await for (final FileSystemEntity child in entity.list(
          recursive: true,
          followLinks: false,
        )) {
          if (child is File) total += await child.length();
        }
        return total;
      }
    } catch (_) {
      // A file may vanish while it is being measured.
    }
    return 0;
  }
}
