import 'package:downloader/infrastructure/notification_settings.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const MethodChannel settings = MethodChannel(
    'com.example.downloader/settings',
  );
  const MethodChannel permissions = MethodChannel(
    'flutter.baseflow.com/permissions/methods',
  );

  final TestDefaultBinaryMessenger messenger =
      TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
  late List<String> settingsCalls;
  late int permissionStatus;

  setUp(() {
    settingsCalls = <String>[];
    permissionStatus = 1;
    messenger
      ..setMockMethodCallHandler(settings, (MethodCall call) async {
        settingsCalls.add(call.method);
        return null;
      })
      ..setMockMethodCallHandler(
        permissions,
        (MethodCall call) async => permissionStatus,
      );
  });

  tearDown(() {
    messenger
      ..setMockMethodCallHandler(settings, null)
      ..setMockMethodCallHandler(permissions, null);
  });

  test('knows whether notifications are allowed', () async {
    const ChannelNotificationSettings notifications =
        ChannelNotificationSettings();
    expect(await notifications.areEnabled(), isTrue);

    permissionStatus = 0;
    expect(await notifications.areEnabled(), isFalse);
    // The approved Kotlin code only opens Android's settings.
    expect(settingsCalls, isEmpty);
  });

  test('opens the notification settings of Android', () async {
    await const ChannelNotificationSettings().openSettings();
    expect(settingsCalls, <String>['openNotificationSettings']);
  });

  test('a phone without that screen is not an error', () async {
    messenger.setMockMethodCallHandler(
      settings,
      (MethodCall call) async => throw PlatformException(code: 'OPEN_FAILED'),
    );
    await const ChannelNotificationSettings().openSettings();
  });
}
