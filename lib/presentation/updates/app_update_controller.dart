import 'dart:async';

import 'package:downloader/domain/app_update.dart';
import 'package:downloader/domain/i_app_updater.dart';
import 'package:downloader/domain/i_settings_store.dart';
import 'package:flutter/widgets.dart';

/// Current stage of the app self-update flow.
enum AppUpdateState {
  /// No check has finished in this session yet.
  idle,

  /// Installed version matches or exceeds the latest release.
  upToDate,

  /// A newer release is ready to download.
  available,

  /// Downloading and verifying the newer APK.
  downloading,

  /// A verified APK is stored locally and ready to install.
  downloaded,
}

/// Coordinates daily silent checks, manual checks, APK downloads, dismissal,
/// and returning from Android's install-unknown-apps settings screen.
class AppUpdateController extends ChangeNotifier {
  /// Creates a controller backed by [updater] and [settingsStore].
  AppUpdateController({
    this.updater,
    this.settingsStore,
    this.onMessage,
    int Function()? nowMs,
  }) : _nowMs = nowMs ?? (() => DateTime.now().millisecondsSinceEpoch);

  /// Platform-backed updater; when null, app updates are disabled.
  final IAppUpdater? updater;

  /// Persists last check time and dismissed version in the `settings` table.
  final ISettingsStore? settingsStore;

  /// Shows brief user-facing messages when an install action cannot proceed.
  final ValueChanged<String>? onMessage;

  final int Function() _nowMs;

  AppUpdateState _state = AppUpdateState.idle;
  AppUpdateInfo? _availableRelease;
  double _downloadProgress = 0;
  String? _hiddenVersion;
  String? _installedVersion;
  bool _waitingForInstallPermission = false;
  bool _installing = false;
  bool _disposed = false;

  /// What earlier runs of the app stored; read once.
  Future<void>? _restored;

  /// The check that is running, which a second one joins.
  Future<bool>? _running;

  /// Current state of the app update flow.
  AppUpdateState get state => _state;

  /// The newer release found by the latest check, if any.
  AppUpdateInfo? get availableRelease => _availableRelease;

  /// Download progress in `[0, 1]`.
  double get downloadProgress => _downloadProgress;

  /// Version dismissed with `✕` on Home.
  String? get hiddenVersion => _hiddenVersion;

  /// Installed version name once read from Android.
  String? get installedVersion => _installedVersion;

  /// Whether the update banner should be shown on the Home (`Videos`) tab.
  bool get showHomeBanner {
    final AppUpdateInfo? release = _availableRelease;
    if (release == null) return false;
    return !isAppVersionHidden(release.version, _hiddenVersion);
  }

  /// Shows the version found earlier, and looks for a newer one once a day.
  ///
  /// Never throws and never surfaces errors to the user. A check that failed
  /// does not count, so the next opening tries again.
  Future<void> checkDailyIfDue() async {
    final IAppUpdater? currentUpdater = updater;
    if (currentUpdater == null || _disposed) return;
    await (_restored ??= _restore(currentUpdater));
    if (_disposed || _state == AppUpdateState.downloading) return;

    int? lastCheckMs;
    try {
      lastCheckMs = await settingsStore?.getLastAppUpdateCheckMs();
    } catch (_) {}
    if (_disposed || !isAppUpdateCheckDue(lastCheckMs, nowMs: _nowMs())) return;
    await _check(currentUpdater);
  }

  /// Runs a user-requested check (from Settings).
  ///
  /// Returns `true` when the check succeeded (up to date, available, or
  /// downloaded), and `false` when it failed. A failure keeps what was already
  /// found or downloaded.
  Future<bool> checkNow() async {
    final IAppUpdater? currentUpdater = updater;
    if (currentUpdater == null || _disposed) return true;
    if (_state == AppUpdateState.downloading) return true;
    await (_restored ??= _restore(currentUpdater));
    if (_disposed) return false;
    return _check(currentUpdater);
  }

  /// Offers what the last check found, unless it has been installed since.
  ///
  /// Also deletes what is no longer needed: the APK that was installed, older
  /// ones, and what a download left when the app was closed.
  Future<void> _restore(IAppUpdater currentUpdater) async {
    try {
      _hiddenVersion ??= await settingsStore?.getHiddenAppVersion();
    } catch (_) {}
    try {
      final AppUpdateInfo? found = await settingsStore?.getFoundAppUpdate();
      final bool isNewer =
          found != null &&
          compareAppVersions(
                found.version,
                await currentUpdater.installedVersion(),
              ) >
              0;
      await currentUpdater.cleanUpOldApks(
        keepVersion: isNewer ? found.version : null,
      );
      if (isNewer) await _offer(currentUpdater, found);
    } catch (_) {}
  }

  Future<bool> _check(IAppUpdater currentUpdater) => _running ??=
      _askForLatest(currentUpdater).whenComplete(() => _running = null);

  Future<bool> _askForLatest(IAppUpdater currentUpdater) async {
    final AppUpdateInfo? latest;
    try {
      latest = await currentUpdater.checkLatest();
      if (_disposed) return false;
      // A download that started meanwhile goes on with its own version.
      if (_state != AppUpdateState.downloading) {
        if (latest == null) {
          _availableRelease = null;
          _state = AppUpdateState.upToDate;
          _notify();
          await currentUpdater.cleanUpOldApks();
        } else {
          await _offer(currentUpdater, latest);
        }
      }
    } catch (_) {
      return false;
    }
    try {
      await settingsStore?.setFoundAppUpdate(latest);
      await settingsStore?.setLastAppUpdateCheckMs(_nowMs());
    } catch (_) {}
    return true;
  }

  Future<void> _offer(IAppUpdater currentUpdater, AppUpdateInfo release) async {
    final bool alreadyDownloaded = await currentUpdater.hasDownloadedApk(
      release,
    );
    if (_disposed || _state == AppUpdateState.downloading) return;
    _availableRelease = release;
    _state = alreadyDownloaded
        ? AppUpdateState.downloaded
        : AppUpdateState.available;
    _notify();
  }

  /// Downloads and verifies [availableRelease].
  Future<void> downloadUpdate() async {
    final IAppUpdater? currentUpdater = updater;
    final AppUpdateInfo? release = _availableRelease;
    if (currentUpdater == null || release == null || _disposed) return;
    if (_state == AppUpdateState.downloading) return;

    _state = AppUpdateState.downloading;
    _downloadProgress = 0;
    _notify();

    try {
      await currentUpdater.download(
        release,
        onProgress: (double progress) {
          if (_disposed) return;
          final double clamped = progress.clamp(0.0, 1.0);
          if ((clamped - _downloadProgress).abs() >= 0.01 || clamped >= 1.0) {
            _downloadProgress = clamped;
            _notify();
          }
        },
      );
      if (_disposed) return;
      _downloadProgress = 1;
      _state = AppUpdateState.downloaded;
      _notify();
    } catch (_) {
      if (_disposed) return;
      _downloadProgress = 0;
      _state = AppUpdateState.available;
      onMessage?.call('Couldn’t update. Check your internet.');
      _notify();
    }
  }

  /// Installs the verified APK, requesting Android's permission if needed.
  Future<void> installUpdate() async {
    final IAppUpdater? currentUpdater = updater;
    final AppUpdateInfo? release = _availableRelease;
    if (currentUpdater == null || release == null || _disposed) return;
    // Android checks the whole file first, long enough for a second tap.
    if (_installing) return;
    _installing = true;

    final AppInstallResult result;
    try {
      result = await currentUpdater.install(release);
    } catch (_) {
      if (!_disposed) onMessage?.call('Couldn’t open this file.');
      return;
    } finally {
      _installing = false;
    }
    if (_disposed) return;

    switch (result) {
      case AppInstallResult.launched:
        _waitingForInstallPermission = false;
      case AppInstallResult.permissionNeeded:
        // Wait for the user to return from Android's install settings once.
        _waitingForInstallPermission = true;
      case AppInstallResult.invalidApk:
        _waitingForInstallPermission = false;
        _downloadProgress = 0;
        _state = AppUpdateState.available;
        onMessage?.call('Couldn’t update. Check your internet.');
        _notify();
      case AppInstallResult.failed:
        _waitingForInstallPermission = false;
        onMessage?.call('Couldn’t open this file.');
    }
  }

  /// Called when the app returns to the foreground.
  ///
  /// If the user just came back from granting Android's install permission,
  /// opens the installer once. If they refused, leaves `Install` ready without
  /// re-opening Settings in a loop.
  Future<void> onResumed() async {
    if (!_waitingForInstallPermission || _disposed) return;
    _waitingForInstallPermission = false;
    final IAppUpdater? currentUpdater = updater;
    final AppUpdateInfo? release = _availableRelease;
    if (currentUpdater == null ||
        release == null ||
        _state != AppUpdateState.downloaded) {
      return;
    }
    bool allowed = false;
    try {
      allowed = await currentUpdater.canInstallPackages();
    } catch (_) {}
    if (_disposed || !allowed) return;
    await installUpdate();
  }

  /// Hides the current release on Home until a strictly newer version appears.
  Future<void> dismiss() async {
    final AppUpdateInfo? release = _availableRelease;
    if (release == null) return;
    _hiddenVersion = release.version;
    _notify();
    try {
      await settingsStore?.setHiddenAppVersion(release.version);
    } catch (_) {}
  }

  /// Loads the installed version name for display in Settings.
  Future<void> loadInstalledVersion() async {
    final IAppUpdater? currentUpdater = updater;
    if (currentUpdater == null || _disposed) return;
    try {
      final String version = await currentUpdater.installedVersion();
      if (_disposed) return;
      _installedVersion = version;
      _notify();
    } catch (_) {}
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}
