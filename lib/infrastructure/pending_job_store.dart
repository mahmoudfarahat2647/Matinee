import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';

import 'package:downloader/domain/download_job.dart';
import 'package:downloader/domain/i_download_queue.dart';

/// Keeps unfinished jobs in a file private to the app.
class PendingJobStore implements IPendingJobStore {
  /// Creates a store; [directory] defaults to the app's own storage.
  PendingJobStore({Future<Directory> Function()? directory})
    : _directory = directory ?? getApplicationSupportDirectory;

  final Future<Directory> Function() _directory;

  Future<File> get _file async =>
      File('${(await _directory()).path}/pending_downloads.json');

  @override
  Future<List<DownloadJob>> load() async {
    try {
      final List<dynamic> json =
          jsonDecode(await (await _file).readAsString()) as List<dynamic>;
      return json
          .map((dynamic job) =>
              DownloadJob.fromJson(job as Map<String, dynamic>))
          .toList();
    } catch (_) {
      return <DownloadJob>[];
    }
  }

  @override
  Future<void> save(List<DownloadJob> jobs) async {
    final File file = await _file;
    // Renaming keeps the old list if the app dies while writing.
    final File staged = File('${file.path}.new');
    await staged.writeAsString(
      jsonEncode(jobs.map((DownloadJob j) => j.toJson()).toList()),
      flush: true,
    );
    await staged.rename(file.path);
  }
}
