import 'package:downloader/domain/i_notification_settings.dart';
import 'package:flutter/services.dart';
import 'package:permission_handler/permission_handler.dart';

/// Reads and opens Matinee's notification settings through Android.
class ChannelNotificationSettings implements INotificationSettings {
  /// Creates the channel-backed settings helper.
  const ChannelNotificationSettings();

  static const MethodChannel _channel = MethodChannel(
    'com.example.downloader/settings',
  );

  @override
  Future<bool> areEnabled() async {
    try {
      return await Permission.notification.isGranted;
    } catch (_) {
      return false;
    }
  }

  @override
  Future<void> openSettings() async {
    try {
      await _channel.invokeMethod<void>('openNotificationSettings');
    } catch (_) {}
  }
}
