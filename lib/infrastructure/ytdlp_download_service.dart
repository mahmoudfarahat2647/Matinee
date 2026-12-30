import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';

import 'package:downloader/domain/download_job.dart';
import 'package:downloader/domain/i_media_downloader.dart';
import 'package:downloader/domain/i_media_extractor.dart';
import 'package:downloader/domain/media_info.dart';
import 'download_files_cleanup.dart';
import 'ytdlp_args.dart';
import 'ytdlp_error_classifier.dart';
import 'ytdlp_process.dart';

/// Downloads, merges and converts with yt-dlp and FFmpeg.
class YtDlpDownloadService implements IMediaDownloader {
  /// Creates a service; [cacheDir] defaults to the app's cache and [filesDir]
  /// defaults to the app's own files directory.
  YtDlpDownloadService(
    this._process, {
    Future<Directory> Function()? cacheDir,
    Future<Directory> Function()? filesDir,
  }) : _cacheDir = cacheDir ?? getTemporaryDirectory,
       _filesDir = filesDir ?? getApplicationSupportDirectory;

  /// The finished file. Streams still to be merged are `media.f137.mp4`.
  static final RegExp _finishedName = RegExp(r'^media\.([A-Za-z0-9]+)$');

  /// The finished file of a sound-only download.
  static const String _soundName = 'media.m4a';

  final YtDlpProcess _process;
  final Future<Directory> Function() _cacheDir;
  final Future<Directory> Function() _filesDir;

  /// Number of [cancel] calls, so a download notices one made meanwhile.
  int _cancelCount = 0;

  @override
  Future<String> download(
    MediaDownloadJob job, {
    required void Function(MediaProgress progress) onProgress,
  }) async {
    final int cancelsBefore = _cancelCount;
    try {
      final Directory folder = await _folderOf(job);
      await folder.create(recursive: true);
      await _removeDamagedFiles(job, folder);
      final List<String> args = YtDlpArgs.download(
        job,
        cacheDir: (await _cacheDir()).path,
        outputDir: folder.path,
        infoExists: await File(job.infoFilePath).exists(),
      );
      if (_cancelCount != cancelsBefore) throw _cancelled;
      final YtDlpResult result = await _process.run(
        args,
        onLine: _ProgressReader(job, onProgress).read,
      );
      if (_cancelCount != cancelsBefore) throw _cancelled;
      if (result.exitCode != 0) {
        throw MediaExtractionException(
          _failureOf(result.stderr),
          ytDlpErrorLine(result.stderr),
        );
      }
      return await _finishedFile(folder);
    } on MediaExtractionException catch (e) {
      // Nothing to continue from, or no room to keep it.
      if (e.failure == MediaFailure.cancelled) await discard(job);
      if (e.failure == MediaFailure.noSpace) await _deleteFolder(job);
      rethrow;
    } on FileSystemException catch (e) {
      final MediaFailure failure = classifyYtDlpError(e.toString());
      if (failure == MediaFailure.noSpace) await _deleteFolder(job);
      throw MediaExtractionException(failure, e.message);
    }
  }

  @override
  void cancel() {
    _cancelCount++;
    unawaited(_process.cancel().catchError((_) {}));
  }

  @override
  Future<void> discard(MediaDownloadJob job) async {
    await _deleteFolder(job);
    try {
      if (job.infoFilePath.isNotEmpty) {
        final File info = File(job.infoFilePath);
        if (DownloadFilesCleanup.isSameDirectory(
          info.parent,
          await _mediaDir(),
        )) {
          await info.delete();
        }
      }
    } catch (_) {
      // Already gone, or removed with the next cleanup of old files.
    }
  }

  /// Deletes what was downloaded, but not the info file: a retry reads it.
  Future<void> _deleteFolder(MediaDownloadJob job) async {
    try {
      await (await _folderOf(job)).delete(recursive: true);
    } catch (_) {
      // Already gone, or removed with the next cleanup of old files.
    }
  }

  /// yt-dlp's own error does not say why FFmpeg failed.
  static MediaFailure _failureOf(String stderr) {
    final MediaFailure failure = classifyYtDlpError(stderr);
    return failure == MediaFailure.unknown &&
            stderr.contains('No space left on device')
        ? MediaFailure.noSpace
        : failure;
  }

  static const MediaExtractionException _cancelled =
      MediaExtractionException(MediaFailure.cancelled);

  Future<Directory> _mediaDir() async => Directory(
    '${(await _filesDir()).path}/${DownloadFilesCleanup.mediaDirName}',
  );

  Future<Directory> _folderOf(MediaDownloadJob job) async =>
      Directory('${(await _mediaDir()).path}/${job.id}');

  /// Deletes what an interrupted run left behind and yt-dlp cannot continue.
  ///
  /// Throws a [FileSystemException] when a file cannot be deleted, because
  /// yt-dlp would then produce a broken video.
  static Future<void> _removeDamagedFiles(
    MediaDownloadJob job,
    Directory folder,
  ) async {
    final List<String> names = <String>[
      await for (final FileSystemEntity entry in folder.list())
        if (entry is File) entry.uri.pathSegments.last,
    ];
    // FFmpeg converts straight into `media.m4a`, and yt-dlp takes a cut one for
    // finished. The source is deleted only after a complete conversion.
    if (job.kind == MediaOptionKind.audio &&
        names.contains(_soundName) &&
        names.any((String n) => n != _soundName && _isFinishedName(n))) {
      await _delete(folder, _soundName);
    }
    for (final String name in names) {
      if (!name.endsWith('.ytdl')) continue;
      if (await _isValidYtdl(File('${folder.path}/$name'))) continue;
      // With a damaged or missing `.ytdl`, yt-dlp (`downloader/fragment.py`)
      // starts over but appends to the `.part`. The `.ytdl` goes last: while it
      // is there, a cleanup that was cut short starts again.
      final String part = '${name.substring(0, name.length - 5)}.part';
      for (final String other in names) {
        if (other == part || other.startsWith('$part-')) {
          await _delete(folder, other);
        }
      }
      await _delete(folder, name);
    }
  }

  static Future<bool> _isValidYtdl(File file) async {
    try {
      final Object? data = jsonDecode(await file.readAsString());
      if (data is! Map<String, dynamic>) return false;
      final Object? downloader = data['downloader'];
      if (downloader is! Map<String, dynamic>) return false;
      final Object? current = downloader['current_fragment'];
      if (current is! Map<String, dynamic>) return false;
      return current['index'] is int;
    } catch (_) {
      return false;
    }
  }

  static Future<void> _delete(Directory folder, String name) async {
    try {
      await File('${folder.path}/$name').delete();
    } on PathNotFoundException {
      // Already gone.
    }
  }

  static bool _isFinishedName(String name) {
    final String? type = _finishedName.firstMatch(name)?.group(1);
    return type != null && type != 'part' && type != 'ytdl';
  }

  static Future<String> _finishedFile(Directory folder) async {
    await for (final FileSystemEntity entry in folder.list()) {
      if (entry is File && _isFinishedName(entry.uri.pathSegments.last)) {
        return entry.path;
      }
    }
    throw const MediaExtractionException(
      MediaFailure.unknown,
      'yt-dlp produced no file',
    );
  }
}

/// Turns yt-dlp's progress lines into one bar that never goes back.
class _ProgressReader {
  _ProgressReader(MediaDownloadJob job, this._onProgress)
    : _firstShare = job.kind == MediaOptionKind.video &&
              job.formatSelector.split('/').first.contains('+')
          ? 0.95
          : 1;

  /// Share of the bar for the first stream; the sound that follows is small.
  final double _firstShare;
  final void Function(MediaProgress progress) _onProgress;
  final List<String> _streams = <String>[];
  double _reported = 0;

  void read(String line) {
    final List<String> fields = line.trim().split('|');
    if (fields.first == YtDlpArgs.downloadMark && fields.length >= 6) {
      _readDownload(fields);
    } else if (fields.first == YtDlpArgs.postprocessMark &&
        fields.length >= 3 &&
        fields[1] == 'started' &&
        (fields[2] == 'Merger' || fields[2] == 'ExtractAudio')) {
      _onProgress(const MediaProgress.merging());
    }
  }

  void _readDownload(List<String> fields) {
    final double? done = double.tryParse(fields[2]);
    final double? total =
        double.tryParse(fields[3]) ?? double.tryParse(fields[4]);
    final String stream = fields.sublist(5).join('|');
    if (!_streams.contains(stream)) _streams.add(stream);
    if (done == null || total == null || total <= 0) return;
    final double part = (done / total).clamp(0, 1).toDouble();
    final double overall = _streams.length == 1
        ? part * _firstShare
        : _firstShare + part * (1 - _firstShare);
    if (overall <= _reported) return;
    _reported = overall;
    _onProgress(MediaProgress.downloading(overall));
  }
}
