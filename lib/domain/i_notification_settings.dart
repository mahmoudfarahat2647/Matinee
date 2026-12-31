/// Reads and opens the phone's notification settings for Matinee.
abstract class INotificationSettings {
  /// Returns whether Android currently lets Matinee show notifications.
  Future<bool> areEnabled();

  /// Opens the phone's notification settings for Matinee.
  Future<void> openSettings();
}
