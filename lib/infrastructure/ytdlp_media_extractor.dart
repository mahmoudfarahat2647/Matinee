import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';

import 'package:downloader/domain/i_media_extractor.dart';
import 'package:downloader/domain/media_info.dart';
import 'ytdlp_args.dart';
import 'ytdlp_error_classifier.dart';
import 'ytdlp_info_parser.dart';
import 'ytdlp_process.dart';

/// Reads videos behind page links with yt-dlp.
class YtDlpMediaExtractor implements IMediaExtractor {
  /// Creates an extractor; [cacheDir] defaults to the app's cache.
  YtDlpMediaExtractor(this._process, {Future<Directory> Function()? cacheDir})
    : _cacheDir = cacheDir ?? getTemporaryDirectory;

  /// Saved details and abandoned partial downloads are kept this long.
  static const Duration _keepFiles = Duration(days: 2);

  static final RegExp _http = RegExp('^http://', caseSensitive: false);

  final YtDlpProcess _process;
  final Future<Directory> Function() _cacheDir;

  /// Number of [cancel] calls, so a run notices one made meanwhile.
  int _cancelCount = 0;
  int _fileCount = 0;

  @override
  Future<List<MediaInfo>> extract(String url) async {
    final int cancelsBefore = _cancelCount;
    void checkCancelled() {
      if (_cancelCount != cancelsBefore) {
        throw const MediaExtractionException(MediaFailure.cancelled);
      }
    }

    final Directory cache = await _cacheDir();
    final Directory folder = Directory('${cache.path}/media');
    await folder.create(recursive: true);
    await _deleteOldFiles(folder);
    checkCancelled();

    Future<YtDlpResult> run(String address, {required bool javaScript}) async {
      final YtDlpResult result = await _process.run(
        YtDlpArgs.extract(
          address,
          cacheDir: cache.path,
          javaScript: javaScript,
        ),
      );
      checkCancelled();
      return result;
    }

    // YouTube's JavaScript challenge kept the bundled QuickJS version busy for
    // 30 to 50 seconds on a computer; without it, the qualities are the same
    // for nearly every video.
    Future<YtDlpResult> read(String address) async {
      final YtDlpResult quick = await run(address, javaScript: false);
      return quick.exitCode != 0 && mayNeedJavaScript(quick.stderr)
          ? run(address, javaScript: true)
          : quick;
    }

    // yt-dlp is a program of its own, so Android's ban on plain HTTP does not
    // cover it. Only sites without HTTPS are read as they were shared.
    final String secureUrl = url.replaceFirst(_http, 'https://');
    YtDlpResult result = await read(secureUrl);
    if (secureUrl != url &&
        result.exitCode != 0 &&
        isHttpsUnavailable(result.stderr)) {
      result = await read(url);
    }
    if (result.exitCode != 0) {
      throw MediaExtractionException(
        classifyYtDlpError(result.stderr),
        ytDlpErrorLine(result.stderr),
      );
    }

    final List<Map<String, dynamic>> entries = _entriesOf(result.stdout);
    final List<MediaInfo> found = <MediaInfo>[];
    for (final Map<String, dynamic> entry in entries) {
      if (_isLive(entry)) continue;
      final File file = File(
        '${folder.path}/info_${DateTime.now().microsecondsSinceEpoch}'
        '_${_fileCount++}.json',
      );
      final MediaInfo? info =
          YtDlpInfoParser.parseEntry(entry, infoFilePath: file.path);
      if (info == null) continue;
      await file.writeAsString(jsonEncode(entry));
      found.add(info);
    }
    checkCancelled();
    if (found.isEmpty) throw MediaExtractionException(_whyNothing(entries));
    return found;
  }

  @override
  void cancel() {
    _cancelCount++;
    unawaited(_process.cancel().catchError((_) {}));
  }

  static List<Map<String, dynamic>> _entriesOf(String output) {
    Object? json;
    try {
      json = jsonDecode(output);
    } on FormatException {
      json = null;
    }
    if (json is! Map<String, dynamic>) {
      throw const MediaExtractionException(MediaFailure.unknown);
    }
    final Object? entries = json['entries'];
    return entries is List
        ? entries.whereType<Map<String, dynamic>>().toList()
        : <Map<String, dynamic>>[json];
  }

  static bool _isLive(Map<String, dynamic> entry) =>
      entry['live_status'] == 'is_live' ||
      entry['live_status'] == 'is_upcoming' ||
      entry['is_live'] == true;

  static MediaFailure _whyNothing(List<Map<String, dynamic>> entries) {
    if (entries.any(_isLive)) return MediaFailure.liveStream;
    if (entries.any(YtDlpInfoParser.isDrmOnly)) {
      return MediaFailure.drmProtected;
    }
    return MediaFailure.unsupported;
  }

  static Future<void> _deleteOldFiles(Directory folder) async {
    final DateTime limit = DateTime.now().subtract(_keepFiles);
    try {
      await for (final FileSystemEntity entry in folder.list()) {
        if ((await entry.stat()).modified.isBefore(limit)) {
          await entry.delete(recursive: true);
        }
      }
    } catch (_) {
      // Leftovers only cost space; the next extraction tries again.
    }
  }
}
