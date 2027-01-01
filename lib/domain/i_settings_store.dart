import 'app_update.dart';
import 'preferred_quality.dart';

/// Theme preference for the app.
enum AppTheme {
  /// Follow the system theme.
  auto,

  /// Always use the dark theme.
  dark,

  /// Always use the light theme.
  light,
}

/// Contract for persisting user settings across engines and app restarts.
///
/// Implementations share `downloads.db` with the download store and must never
/// close it.
abstract class ISettingsStore {
  /// Returns the preferred quality, or [PreferredQuality.ask] when unset or
  /// unrecognized.
  Future<PreferredQuality> getPreferredQuality();

  /// Saves [quality] as the preferred quality.
  Future<void> setPreferredQuality(PreferredQuality quality);

  /// Returns the theme, or [AppTheme.dark] when unset or unrecognized.
  Future<AppTheme> getTheme();

  /// Saves [theme] as the app theme.
  Future<void> setTheme(AppTheme theme);

  /// Returns when an app update check last got an answer (epoch ms), if ever.
  Future<int?> getLastAppUpdateCheckMs();

  /// Saves when an app update check last got an answer (epoch ms).
  Future<void> setLastAppUpdateCheckMs(int timestampMs);

  /// Returns the newer version that the last check found, if any.
  Future<AppUpdateInfo?> getFoundAppUpdate();

  /// Saves what the last check found; `null` when nothing was newer.
  Future<void> setFoundAppUpdate(AppUpdateInfo? release);

  /// Returns the app version dismissed from the Home update banner, if any.
  Future<String?> getHiddenAppVersion();

  /// Saves the app version dismissed from the Home update banner.
  Future<void> setHiddenAppVersion(String version);
}
