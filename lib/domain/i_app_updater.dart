import 'app_update.dart';

/// Contract for checking, downloading, verifying, and installing app updates.
abstract class IAppUpdater {
  /// Returns the installed app version name, such as `1.1.0`.
  Future<String> installedVersion();

  /// Checks the latest release for a newer version matching this phone's ABI.
  ///
  /// Returns `null` when the installed version is already up to date.
  /// Throws when the release could not be fetched or its metadata is invalid.
  Future<AppUpdateInfo?> checkLatest();

  /// Downloads [release] into app-private storage and verifies size and SHA-256.
  ///
  /// Deletes partial and old APKs. Never saves in `Download/Matinee`.
  /// Returns the verified APK path on success; throws on failure.
  Future<String> download(
    AppUpdateInfo release, {
    void Function(double progress)? onProgress,
  });

  /// Whether a verified APK for [release] is already stored on this phone.
  Future<bool> hasDownloadedApk(AppUpdateInfo release);

  /// Deletes partial and old update APKs, optionally keeping [keepVersion].
  Future<void> cleanUpOldApks({String? keepVersion});

  /// Whether Android currently allows Matinee to install APKs.
  Future<bool> canInstallPackages();

  /// Opens Android's installer for the verified APK of [release].
  ///
  /// Returns [AppInstallResult.permissionNeeded] after opening Android's
  /// install-unknown-apps settings when permission has not been granted yet.
  Future<AppInstallResult> install(AppUpdateInfo release);
}
