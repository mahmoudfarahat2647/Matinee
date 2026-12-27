import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

import 'package:downloader/domain/i_engine_updater.dart';
import 'ytdlp_process.dart';

/// Updates yt-dlp from its official GitHub releases.
///
/// The file is only installed when it matches the checksum published with the
/// same release.
class YtDlpUpdater implements IEngineUpdater {
  /// Creates an updater for the copy that [_process] runs.
  YtDlpUpdater(this._process, {Dio? dio})
    : _dio = dio ??
          Dio(
            BaseOptions(
              connectTimeout: const Duration(seconds: 20),
              receiveTimeout: const Duration(seconds: 30),
            ),
          );

  static const String _latestUrl =
      'https://api.github.com/repos/yt-dlp/yt-dlp/releases/latest';
  static const String _downloads =
      'https://github.com/yt-dlp/yt-dlp/releases/download';
  static final RegExp _versionPattern =
      RegExp(r'^\d{4}\.\d{2}\.\d{2}(\.\d+)?$');
  static final RegExp _checksumLine =
      RegExp(r'^([0-9a-fA-F]{64}) [ *]yt-dlp\r?$', multiLine: true);

  final YtDlpProcess _process;
  final Dio _dio;

  @override
  Future<String> version() => _process.version();

  @override
  Future<EngineUpdate> update() async {
    final Response<Map<String, dynamic>> release =
        await _dio.get<Map<String, dynamic>>(_latestUrl);
    final String latest = release.data?['tag_name']?.toString() ?? '';
    if (!_versionPattern.hasMatch(latest)) {
      throw const FormatException('Unexpected yt-dlp release name');
    }
    // Versions are dates, so they sort as text.
    if ((await _installedVersion()).compareTo(latest) >= 0) {
      return EngineUpdate.alreadyLatest;
    }

    final Response<String> sums = await _dio.get<String>(
      '$_downloads/$latest/SHA2-256SUMS',
      options: Options(responseType: ResponseType.plain),
    );
    final String? sha256 =
        _checksumLine.firstMatch(sums.data ?? '')?.group(1)?.toLowerCase();
    if (sha256 == null) {
      throw const FormatException('The release has no yt-dlp checksum');
    }

    final Directory dir = await getTemporaryDirectory();
    final File file = File(
      '${dir.path}/yt-dlp_${DateTime.now().microsecondsSinceEpoch}.tmp',
    );
    try {
      await _dio.download('$_downloads/$latest/yt-dlp', file.path);
      await _process.install(file.path, sha256: sha256, version: latest);
    } on PlatformException catch (e) {
      if (e.code == 'BUSY') throw const EngineBusyException();
      rethrow;
    } finally {
      try {
        if (await file.exists()) await file.delete();
      } catch (_) {}
    }
    return EngineUpdate.updated;
  }

  /// Returns the installed version, or '' when yt-dlp does not start, so a
  /// broken copy can be replaced.
  Future<String> _installedVersion() async {
    try {
      return await _process.version();
    } catch (_) {
      return '';
    }
  }
}
