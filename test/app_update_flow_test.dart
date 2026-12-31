import 'package:downloader/domain/app_update.dart';
import 'package:downloader/domain/i_app_updater.dart';
import 'package:downloader/domain/i_engine_updater.dart';
import 'package:downloader/domain/i_settings_store.dart';
import 'package:downloader/domain/preferred_quality.dart';
import 'package:downloader/presentation/settings/settings_screen.dart';
import 'package:downloader/presentation/updates/app_update_banner.dart';
import 'package:downloader/presentation/updates/app_update_controller.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class _MemorySettingsStore implements ISettingsStore {
  PreferredQuality quality = PreferredQuality.ask;
  AppTheme theme = AppTheme.dark;
  int? lastAppUpdateCheckMs;
  String? hiddenAppVersion;

  @override
  Future<PreferredQuality> getPreferredQuality() async => quality;

  @override
  Future<void> setPreferredQuality(PreferredQuality value) async =>
      quality = value;

  @override
  Future<AppTheme> getTheme() async => theme;

  @override
  Future<void> setTheme(AppTheme value) async => theme = value;

  @override
  Future<int?> getLastAppUpdateCheckMs() async => lastAppUpdateCheckMs;

  @override
  Future<void> setLastAppUpdateCheckMs(int timestampMs) async =>
      lastAppUpdateCheckMs = timestampMs;

  @override
  Future<String?> getHiddenAppVersion() async => hiddenAppVersion;

  @override
  Future<void> setHiddenAppVersion(String version) async =>
      hiddenAppVersion = version;
}

class _FakeAppUpdater implements IAppUpdater {
  _FakeAppUpdater({this.latest, this.installed = '1.1.0'});

  String installed;
  AppUpdateInfo? latest;
  Object? checkError;
  bool downloaded = false;
  bool canInstall = true;
  AppInstallResult installResult = AppInstallResult.launched;
  int installCalls = 0;

  @override
  Future<String> installedVersion() async => installed;

  @override
  Future<AppUpdateInfo?> checkLatest() async {
    if (checkError != null) throw checkError!;
    return latest;
  }

  @override
  Future<String> download(
    AppUpdateInfo release, {
    void Function(double progress)? onProgress,
  }) async {
    onProgress?.call(0.38);
    downloaded = true;
    return '/files/app_updates/matinee-${release.version}.apk';
  }

  @override
  Future<bool> hasDownloadedApk(AppUpdateInfo release) async => downloaded;

  @override
  Future<void> cleanUpOldApks({String? keepVersion}) async {}

  @override
  Future<bool> canInstallPackages() async => canInstall;

  @override
  Future<AppInstallResult> install(AppUpdateInfo release) async {
    installCalls++;
    return installResult;
  }
}

class _FakeEngineUpdater implements IEngineUpdater {
  _FakeEngineUpdater({this.outcome = EngineUpdate.alreadyLatest});

  String current = '2026.12.12';
  EngineUpdate outcome;
  Object? error;

  @override
  Future<String> version() async => current;

  @override
  Future<EngineUpdate> update() async {
    if (error != null) throw error!;
    if (outcome == EngineUpdate.updated) current = '2026.12.28';
    return outcome;
  }
}

void main() {
  const AppUpdateInfo v130 = AppUpdateInfo(
    version: '1.3.0',
    downloadUrl: 'https://example.com/1.3.0.apk',
    sizeBytes: 1000,
    sha256: '78e91617a0e65e27f545c9fd3a9fca67ccb9afeb253d769d4ed48e8874cb57ec',
  );
  const AppUpdateInfo v140 = AppUpdateInfo(
    version: '1.4.0',
    downloadUrl: 'https://example.com/1.4.0.apk',
    sizeBytes: 1000,
    sha256: '78e91617a0e65e27f545c9fd3a9fca67ccb9afeb253d769d4ed48e8874cb57ec',
  );

  group('AppUpdateController', () {
    test('daily check stays silent on failure', () async {
      final List<String> messages = <String>[];
      final _FakeAppUpdater updater = _FakeAppUpdater()
        ..checkError = Exception('offline');
      final AppUpdateController controller = AppUpdateController(
        updater: updater,
        settingsStore: _MemorySettingsStore(),
        onMessage: messages.add,
        nowMs: () => 100000,
      );

      await controller.checkDailyIfDue();
      expect(controller.state, equals(AppUpdateState.idle));
      expect(controller.showHomeBanner, isFalse);
      expect(messages, isEmpty);
    });

    test('dismiss hides current version until a newer one arrives', () async {
      final _MemorySettingsStore store = _MemorySettingsStore();
      final _FakeAppUpdater updater = _FakeAppUpdater(latest: v130);
      final AppUpdateController controller = AppUpdateController(
        updater: updater,
        settingsStore: store,
        nowMs: () => 1000,
      );

      await controller.checkDailyIfDue();
      expect(controller.showHomeBanner, isTrue);

      await controller.dismiss();
      expect(controller.showHomeBanner, isFalse);
      expect(store.hiddenAppVersion, equals('1.3.0'));

      // Same version stays hidden even after another day.
      final AppUpdateController reopened = AppUpdateController(
        updater: updater,
        settingsStore: store,
        nowMs: () => 1000 + const Duration(days: 2).inMilliseconds,
      );
      await reopened.checkDailyIfDue();
      expect(reopened.showHomeBanner, isFalse);

      // A newer version shows again.
      updater.latest = v140;
      await reopened.checkNow();
      expect(reopened.showHomeBanner, isTrue);
    });

    test('refusing install permission does not loop on resume', () async {
      final _FakeAppUpdater updater = _FakeAppUpdater(latest: v130)
        ..downloaded = true
        ..canInstall = false
        ..installResult = AppInstallResult.permissionNeeded;
      final AppUpdateController controller = AppUpdateController(
        updater: updater,
        settingsStore: _MemorySettingsStore(),
      );

      await controller.checkNow();
      await controller.installUpdate();
      expect(updater.installCalls, equals(1));

      // User came back without granting permission.
      await controller.onResumed();
      expect(updater.installCalls, equals(1));
      expect(controller.state, equals(AppUpdateState.downloaded));

      // User taps Install again, then grants permission and returns.
      await controller.installUpdate();
      expect(updater.installCalls, equals(2));
      updater.canInstall = true;
      updater.installResult = AppInstallResult.launched;
      await controller.onResumed();
      expect(updater.installCalls, equals(3));
    });
  });

  group('AppUpdateBanner', () {
    testWidgets('shows approved text, Download, Install, and dismiss', (
      WidgetTester tester,
    ) async {
      final _FakeAppUpdater updater = _FakeAppUpdater(latest: v130);
      final AppUpdateController controller = AppUpdateController(
        updater: updater,
        settingsStore: _MemorySettingsStore(),
      );
      await controller.checkNow();

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: AppUpdateBanner(controller: controller)),
        ),
      );
      expect(find.text('Matinee 1.3.0 is ready'), findsOneWidget);
      expect(find.text('Download'), findsOneWidget);

      await tester.tap(find.byKey(const Key('app-update-download')));
      await tester.pumpAndSettle();
      expect(find.text('Install'), findsOneWidget);

      await tester.tap(find.byKey(const Key('app-update-install')));
      await tester.pump();
      expect(updater.installCalls, equals(1));

      await tester.tap(find.byKey(const Key('app-update-dismiss')));
      await tester.pump();
      expect(find.text('Matinee 1.3.0 is ready'), findsNothing);
    });
  });

  group('SettingsScreen app + engine updates', () {
    testWidgets('checks app and video engine and shows approved texts', (
      WidgetTester tester,
    ) async {
      final _FakeAppUpdater appUpdater = _FakeAppUpdater(latest: v130);
      final _FakeEngineUpdater engineUpdater = _FakeEngineUpdater();
      final AppUpdateController controller = AppUpdateController(
        updater: appUpdater,
        settingsStore: _MemorySettingsStore(),
      );

      await tester.pumpWidget(
        MaterialApp(
          home: SettingsScreen(
            appUpdate: controller,
            engineUpdater: engineUpdater,
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.scrollUntilVisible(
        find.byKey(const Key('check-for-updates')),
        200,
      );
      await tester.tap(find.byKey(const Key('check-for-updates')));
      await tester.pumpAndSettle();

      expect(find.text('1.3.0 is ready'), findsOneWidget);
      expect(find.text('Download'), findsOneWidget);

      await tester.tap(find.byKey(const Key('settings-app-update-download')));
      await tester.pumpAndSettle();
      expect(find.text('1.3.0 is downloaded'), findsOneWidget);
      expect(find.text('Install'), findsOneWidget);
    });

    testWidgets('shows Up to date when both are current', (
      WidgetTester tester,
    ) async {
      final AppUpdateController controller = AppUpdateController(
        updater: _FakeAppUpdater(latest: null),
        settingsStore: _MemorySettingsStore(),
      );
      await tester.pumpWidget(
        MaterialApp(
          home: SettingsScreen(
            appUpdate: controller,
            engineUpdater: _FakeEngineUpdater(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.scrollUntilVisible(
        find.byKey(const Key('check-for-updates')),
        200,
      );
      await tester.tap(find.byKey(const Key('check-for-updates')));
      await tester.pumpAndSettle();

      expect(find.text('Up to date'), findsOneWidget);
    });

    testWidgets('shows Retry when a manual check fails', (
      WidgetTester tester,
    ) async {
      final _FakeAppUpdater appUpdater = _FakeAppUpdater()
        ..checkError = Exception('offline');
      final AppUpdateController controller = AppUpdateController(
        updater: appUpdater,
        settingsStore: _MemorySettingsStore(),
      );
      await tester.pumpWidget(
        MaterialApp(
          home: SettingsScreen(
            appUpdate: controller,
            engineUpdater: _FakeEngineUpdater(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.scrollUntilVisible(
        find.byKey(const Key('check-for-updates')),
        200,
      );
      await tester.tap(find.byKey(const Key('check-for-updates')));
      await tester.pumpAndSettle();

      expect(find.text('Couldn’t update. Check your internet.'), findsOneWidget);
      expect(find.text('Retry'), findsOneWidget);
    });
  });
}
