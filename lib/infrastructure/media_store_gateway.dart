import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:permission_handler/permission_handler.dart';

import 'package:downloader/domain/i_saved_files.dart';
import 'package:downloader/domain/i_storage_gateway.dart';

/// Persists temp downloads into `Download/Matinee` on Android.
///
/// Both Android 10+ (MediaStore) and Android 7–9 (direct copy + media scan)
/// run in Kotlin through the platform channel so every saved file reports its
/// real name and size and is visible to other apps.
class MediaStoreGateway implements IStorageGateway, ISavedFiles {
  static const MethodChannel _channel =
      MethodChannel('com.example.downloader/mediastore');

  static const String _unknownType = 'application/octet-stream';

  static final RegExp _httpScheme = RegExp('^http://', caseSensitive: false);

  @override
  Future<SavedFile> saveToDownloads(String tempFilePath, String fileName) async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) {
      throw UnsupportedError('MediaStore is only supported on Android');
    }
    final String safeName = _sanitizeFileName(fileName);
    final String mimeType = _mimeTypeFor(safeName);
    final Map<Object?, Object?>? result =
        await _channel.invokeMapMethod<Object?, Object?>(
      'saveToDownloads',
      <String, Object>{
        'tempPath': tempFilePath,
        'fileName': safeName,
        'mimeType': mimeType,
      },
    );
    final String? uri = result?['uri'] as String?;
    if (uri == null || uri.isEmpty) {
      throw PlatformException(
        code: 'SAVE_FAILED',
        message: 'MediaStore returned no URI',
      );
    }
    final Object? rawSize = result?['sizeBytes'];
    final String? rawName = result?['fileName'] as String?;
    return SavedFile(
      uri: uri,
      fileName: rawName != null && rawName.isNotEmpty ? rawName : null,
      sizeBytes: rawSize is num ? rawSize.toInt() : null,
      mimeType: (result?['mimeType'] as String?) ?? mimeType,
    );
  }

  /// Saves a small local JPEG preview copy in the app's own files directory.
  ///
  /// Tries [thumbnailUrl] first, then falls back to a frame from [savedUri].
  /// Returns null when no picture can be created; never throws.
  Future<String?> saveThumbnail({
    required String jobId,
    required String savedUri,
    String? mimeType,
    String? thumbnailUrl,
  }) async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) {
      return null;
    }
    try {
      final String? path = await _channel.invokeMethod<String>(
        'saveThumbnail',
        <String, Object?>{
          'jobId': jobId,
          'savedUri': savedUri,
          'mimeType': mimeType,
          // Android blocks http:// for this app, and some sites still give it.
          'thumbnailUrl': thumbnailUrl?.trim().replaceFirst(
            _httpScheme,
            'https://',
          ),
        },
      );
      return path != null && path.isNotEmpty ? path : null;
    } catch (_) {
      return null;
    }
  }

  @override
  Future<OpenFileResult> open(
    String uri, {
    String? fileName,
    String? mimeType,
  }) async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) {
      return OpenFileResult.noApp;
    }
    try {
      final String? outcome = await _channel.invokeMethod<String>(
        'openFile',
        <String, Object?>{
          'uri': uri,
          'fileName': fileName,
          'mimeType': mimeType ?? _typeOfSavedPath(uri, fileName),
        },
      );
      return switch (outcome) {
        'opened' => OpenFileResult.opened,
        'no_app' => OpenFileResult.noApp,
        'missing' => OpenFileResult.missing,
        _ => OpenFileResult.failed,
      };
    } catch (_) {
      return OpenFileResult.failed;
    }
  }

  @override
  Future<ShareFileResult> share(
    String uri, {
    String? fileName,
    String? mimeType,
  }) async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) {
      return ShareFileResult.failed;
    }
    try {
      final String? outcome = await _channel.invokeMethod<String>(
        'shareFile',
        <String, Object?>{
          'uri': uri,
          'fileName': fileName,
          'mimeType': mimeType ?? _typeOfSavedPath(uri, fileName),
        },
      );
      return switch (outcome) {
        'shared' => ShareFileResult.shared,
        'missing' => ShareFileResult.missing,
        _ => ShareFileResult.failed,
      };
    } catch (_) {
      return ShareFileResult.failed;
    }
  }

  @override
  Future<DeleteFileResult> delete(String uri) async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) {
      return DeleteFileResult.failed;
    }
    try {
      final String? outcome = await _channel.invokeMethod<String>(
        'deleteFile',
        <String, Object?>{'uri': uri},
      );
      return switch (outcome) {
        'deleted' => DeleteFileResult.deleted,
        'not_deleted' => DeleteFileResult.notDeleted,
        _ => DeleteFileResult.failed,
      };
    } catch (_) {
      return DeleteFileResult.failed;
    }
  }

  @override
  Future<Map<String, SavedFileCheck>> checkAll(List<String> uris) async {
    if (uris.isEmpty ||
        kIsWeb ||
        defaultTargetPlatform != TargetPlatform.android) {
      return const <String, SavedFileCheck>{};
    }
    try {
      final Map<Object?, Object?>? raw =
          await _channel.invokeMapMethod<Object?, Object?>(
        'checkFiles',
        <String, Object>{'uris': uris},
      );
      if (raw == null) {
        return <String, SavedFileCheck>{
          for (final String uri in uris) uri: SavedFileCheck.unknown,
        };
      }
      final Map<String, SavedFileCheck> results = <String, SavedFileCheck>{};
      for (final String uri in uris) {
        final Object? entry = raw[uri];
        if (entry is! Map<Object?, Object?>) {
          results[uri] = SavedFileCheck.unknown;
          continue;
        }
        final SavedFileStatus status = switch (entry['status']) {
          'exists' => SavedFileStatus.exists,
          'missing' => SavedFileStatus.missing,
          _ => SavedFileStatus.unknown,
        };
        final String? name = entry['fileName'] as String?;
        final Object? rawSize = entry['sizeBytes'];
        results[uri] = SavedFileCheck(
          status: status,
          fileName: name != null && name.isNotEmpty ? name : null,
          sizeBytes: rawSize is num ? rawSize.toInt() : null,
        );
      }
      return results;
    } catch (_) {
      return <String, SavedFileCheck>{
        for (final String uri in uris) uri: SavedFileCheck.unknown,
      };
    }
  }

  /// Type of a file that Android 7–9 saved by path, or null when unknown.
  ///
  /// The type lists of those versions miss some of the files saved here.
  /// Android 10 and newer know the type of a `content://` address themselves.
  static String? _typeOfSavedPath(String uri, String? fileName) {
    if (uri.startsWith('content://')) return null;
    final String type = _mimeTypeFor(fileName ?? uri);
    return type == _unknownType ? null : type;
  }

  /// Whether files may be saved, asking the user if Android needs it.
  ///
  /// Only Android 9 and older have a permission for it. Needs a screen to ask.
  static Future<bool> ensurePermission() async {
    if (await _getSdkVersion() >= 29) return true;
    return await Permission.storage.isGranted ||
        await Permission.storage.request().isGranted;
  }

  static Future<int> _getSdkVersion() async {
    if (kIsWeb) return 0;
    try {
      final int? version = await _channel.invokeMethod<int>('getSdkVersion');
      return version ?? 29;
    } catch (_) {
      return 29;
    }
  }

  static String _mimeTypeFor(String fileName) {
    final String lower = fileName.toLowerCase();
    if (lower.endsWith('.mp4') || lower.endsWith('.m4v')) {
      return 'video/mp4';
    }
    if (lower.endsWith('.webm')) {
      return 'video/webm';
    }
    if (lower.endsWith('.mov')) {
      return 'video/quicktime';
    }
    // MPEG-TS output from an HLS download (no fMP4 init segment).
    if (lower.endsWith('.ts')) {
      return 'video/mp2t';
    }
    if (lower.endsWith('.mkv')) {
      return 'video/x-matroska';
    }
    if (lower.endsWith('.m4a')) {
      return 'audio/mp4';
    }
    if (lower.endsWith('.mp3')) {
      return 'audio/mpeg';
    }
    if (lower.endsWith('.opus') || lower.endsWith('.ogg')) {
      return 'audio/ogg';
    }
    return _unknownType;
  }

  static String _sanitizeFileName(String fileName) {
    final String trimmed = fileName.trim();
    final String base = trimmed.isEmpty ? 'video.mp4' : trimmed;
    return base.replaceAll(RegExp('[\\/:*?"<>|]'), '_');
  }
}
