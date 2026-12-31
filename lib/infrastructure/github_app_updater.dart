import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

import 'package:downloader/domain/app_update.dart';
import 'package:downloader/domain/i_app_updater.dart';

/// Metadata returned by Android about the installed Matinee build.
class InstalledAppInfo {
  /// Creates installed app metadata.
  const InstalledAppInfo({
    required this.versionName,
    required this.supportedAbis,
  });

  /// Installed `versionName`, such as `1.1.0`.
  final String versionName;

  /// Supported ABIs ordered by Android preference.
  final List<String> supportedAbis;
}

/// Platform bridge backing [GitHubAppUpdater].
abstract class AppUpdaterBridge {
  /// Returns the installed version and supported ABIs.
  Future<InstalledAppInfo> getAppInfo();

  /// Verifies that the file at [path] matches [expectedSize] and [expectedSha256].
  Future<bool> verifyApk(
    String path, {
    required int expectedSize,
    required String expectedSha256,
  });

  /// Whether Android allows Matinee to install APKs.
  Future<bool> canInstallPackages();

  /// Verifies and hands the APK at [path] to Android's installer.
  Future<AppInstallResult> installApk(
    String path, {
    required int expectedSize,
    required String expectedSha256,
  });
}

/// Default [AppUpdaterBridge] talking to `AppUpdaterChannel.kt`.
class ChannelAppUpdaterBridge implements AppUpdaterBridge {
  /// Creates the channel bridge.
  const ChannelAppUpdaterBridge();

  static const MethodChannel _channel =
      MethodChannel('com.example.downloader/app_updater');

  @override
  Future<InstalledAppInfo> getAppInfo() async {
    final Map<Object?, Object?>? raw =
        await _channel.invokeMapMethod<Object?, Object?>('getAppInfo');
    final String version = raw?['versionName']?.toString() ?? '';
    final List<Object?> rawAbis =
        (raw?['supportedAbis'] as List<Object?>?) ?? const <Object?>[];
    return InstalledAppInfo(
      versionName: version,
      supportedAbis: rawAbis.map((Object? e) => e.toString()).toList(),
    );
  }

  @override
  Future<bool> verifyApk(
    String path, {
    required int expectedSize,
    required String expectedSha256,
  }) async {
    final bool? ok = await _channel.invokeMethod<bool>(
      'verifyApk',
      <String, Object?>{
        'path': path,
        'expectedSize': expectedSize,
        'expectedSha256': expectedSha256,
      },
    );
    return ok ?? false;
  }

  @override
  Future<bool> canInstallPackages() async {
    final bool? ok = await _channel.invokeMethod<bool>('canInstallPackages');
    return ok ?? false;
  }

  @override
  Future<AppInstallResult> installApk(
    String path, {
    required int expectedSize,
    required String expectedSha256,
  }) async {
    final String? raw = await _channel.invokeMethod<String>(
      'installApk',
      <String, Object?>{
        'path': path,
        'expectedSize': expectedSize,
        'expectedSha256': expectedSha256,
      },
    );
    return AppInstallResult.values.asNameMap()[raw] ?? AppInstallResult.failed;
  }
}

/// Checks and downloads Matinee updates from its official GitHub releases.
///
/// Requests send no user data. Downloaded APKs live only in app-private
/// `filesDir/app_updates/` and are verified against both size and SHA-256
/// before they are offered for installation.
class GitHubAppUpdater implements IAppUpdater {
  /// Creates an updater using [bridge], optional [dio], and [filesDir].
  GitHubAppUpdater({
    AppUpdaterBridge? bridge,
    Dio? dio,
    Future<Directory> Function()? filesDir,
    this.latestReleaseUrl = defaultLatestReleaseUrl,
  }) : _bridge = bridge ?? const ChannelAppUpdaterBridge(),
       _dio =
           dio ??
           Dio(
             BaseOptions(
               connectTimeout: const Duration(seconds: 20),
               receiveTimeout: const Duration(minutes: 2),
             ),
           ),
       _filesDir = filesDir ?? getApplicationSupportDirectory;

  /// Official GitHub releases endpoint for Matinee.
  static const String defaultLatestReleaseUrl =
      'https://api.github.com/repos/mahmoudfarahat2647/downloader/releases/latest';

  /// Subdirectory under app files directory storing verified update APKs.
  static const String updatesDirName = 'app_updates';

  final AppUpdaterBridge _bridge;
  final Dio _dio;
  final Future<Directory> Function() _filesDir;

  /// Release metadata URL queried by [checkLatest].
  final String latestReleaseUrl;

  @override
  Future<String> installedVersion() async =>
      normalizeAppVersion((await _bridge.getAppInfo()).versionName);

  @override
  Future<AppUpdateInfo?> checkLatest() async {
    final InstalledAppInfo installed = await _bridge.getAppInfo();
    if (!isValidAppVersion(installed.versionName)) {
      throw FormatException('Invalid installed version: ${installed.versionName}');
    }

    final Response<Map<String, dynamic>> response = await _dio
        .get<Map<String, dynamic>>(latestReleaseUrl);
    final Map<String, dynamic>? data = response.data;
    final String tag = data?['tag_name']?.toString() ?? '';
    if (!isValidAppVersion(tag)) {
      throw const FormatException('Unexpected app release version');
    }

    if (compareAppVersions(tag, installed.versionName) <= 0) {
      unawaited(cleanUpOldApks());
      return null;
    }

    final List<Object?> rawAssets =
        (data?['assets'] as List<Object?>?) ?? const <Object?>[];
    final List<AppReleaseAsset> assets = <AppReleaseAsset>[];
    for (final Object? entry in rawAssets) {
      if (entry is! Map<Object?, Object?>) continue;
      final Object? rawSize = entry['size'];
      final int size = rawSize is num ? rawSize.toInt() : 0;
      assets.add(
        AppReleaseAsset(
          name: entry['name']?.toString() ?? '',
          downloadUrl: entry['browser_download_url']?.toString() ?? '',
          sizeBytes: size,
          sha256: entry['digest']?.toString(),
        ),
      );
    }

    final AppUpdateInfo? selected = pickAppReleaseAsset(
      version: tag,
      assets: assets,
      supportedAbis: installed.supportedAbis,
    );
    if (selected == null) {
      throw const FormatException('Release has no verified APK for this device');
    }
    return selected;
  }

  @override
  Future<String> download(
    AppUpdateInfo release, {
    void Function(double progress)? onProgress,
  }) async {
    final Directory dir = await _updatesDir();
    await dir.create(recursive: true);
    final File finalFile = _apkFile(dir, release.version);
    final File partFile = File('${finalFile.path}.part');

    // Remove stale partial files and older releases before downloading.
    await cleanUpOldApks();

    try {
      await _dio.download(
        release.downloadUrl,
        partFile.path,
        onReceiveProgress: (int received, int total) {
          final int denominator = total > 0 ? total : release.sizeBytes;
          if (denominator > 0) {
            onProgress?.call((received / denominator).clamp(0.0, 1.0));
          }
        },
      );

      final bool exists = await partFile.exists();
      final int actualSize = exists ? await partFile.length() : -1;
      if (!exists || actualSize != release.sizeBytes) {
        await _deleteQuietly(partFile);
        throw const FormatException('Downloaded APK size did not match');
      }

      final bool verified = await _bridge.verifyApk(
        partFile.path,
        expectedSize: release.sizeBytes,
        expectedSha256: release.sha256,
      );
      if (!verified) {
        await _deleteQuietly(partFile);
        throw const FormatException('Downloaded APK checksum did not match');
      }

      if (await finalFile.exists()) {
        await _deleteQuietly(finalFile);
      }
      await partFile.rename(finalFile.path);
      await cleanUpOldApks(keepVersion: release.version);
      return finalFile.path;
    } catch (_) {
      await _deleteQuietly(partFile);
      rethrow;
    }
  }

  @override
  Future<bool> hasDownloadedApk(AppUpdateInfo release) async {
    final Directory dir = await _updatesDir();
    final File file = _apkFile(dir, release.version);
    if (!await file.exists()) return false;
    final bool verified = await _bridge.verifyApk(
      file.path,
      expectedSize: release.sizeBytes,
      expectedSha256: release.sha256,
    );
    if (!verified) {
      await _deleteQuietly(file);
      return false;
    }
    return true;
  }

  @override
  Future<void> cleanUpOldApks({String? keepVersion}) async {
    try {
      final Directory dir = await _updatesDir();
      if (!await dir.exists()) return;
      final String? keepName = keepVersion == null
          ? null
          : _apkFileName(keepVersion);
      await for (final FileSystemEntity entity in dir.list()) {
        final String name = entity.uri.pathSegments.isEmpty
            ? ''
            : entity.uri.pathSegments.last;
        if (keepName != null && name == keepName) continue;
        try {
          await entity.delete(recursive: true);
        } catch (_) {}
      }
    } catch (_) {}
  }

  @override
  Future<bool> canInstallPackages() => _bridge.canInstallPackages();

  @override
  Future<AppInstallResult> install(AppUpdateInfo release) async {
    final Directory dir = await _updatesDir();
    final File file = _apkFile(dir, release.version);
    if (!await file.exists()) return AppInstallResult.invalidApk;
    final AppInstallResult result = await _bridge.installApk(
      file.path,
      expectedSize: release.sizeBytes,
      expectedSha256: release.sha256,
    );
    if (result == AppInstallResult.invalidApk) {
      await _deleteQuietly(file);
    }
    return result;
  }

  Future<Directory> _updatesDir() async {
    final Directory root = await _filesDir();
    return Directory('${root.path}/$updatesDirName');
  }

  File _apkFile(Directory dir, String version) =>
      File('${dir.path}/${_apkFileName(version)}');

  static String _apkFileName(String version) {
    final String safe = normalizeAppVersion(version);
    if (!isValidAppVersion(safe)) {
      throw FormatException('Invalid app version for file name: $version');
    }
    return 'matinee-$safe.apk';
  }

  static Future<void> _deleteQuietly(File file) async {
    try {
      if (await file.exists()) await file.delete();
    } catch (_) {}
  }
}
