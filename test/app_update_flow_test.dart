import 'dart:async';

import 'package:downloader/domain/app_update.dart';
import 'package:downloader/domain/detect_video_use_case.dart';
import 'package:downloader/domain/download_request.dart';
import 'package:downloader/domain/download_video_use_case.dart';
import 'package:downloader/domain/i_app_updater.dart';
import 'package:downloader/domain/i_engine_updater.dart';
import 'package:downloader/domain/i_file_downloader.dart';
import 'package:downloader/domain/i_settings_store.dart';
import 'package:downloader/domain/i_storage_gateway.dart';
import 'package:downloader/domain/preferred_quality.dart';
import 'package:downloader/infrastructure/webview_video_sniffer.dart';
import 'package:downloader/presentation/browser_page.dart';
import 'package:downloader/presentation/settings/settings_screen.dart';
import 'package:downloader/presentation/updates/app_update_banner.dart';
import 'package:downloader/presentation/updates/app_update_controller.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fake_browser.dart';
import 'support/in_process_download_queue.dart';

class _MemorySettingsStore implements ISettingsStore {
  PreferredQuality quality = PreferredQuality.ask;
  AppTheme theme = AppTheme.dark;
  int? lastAppUpdateCheckMs;
  AppUpdateInfo? foundAppUpdate;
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
  Future<AppUpdateInfo?> getFoundAppUpdate() async => foundAppUpdate;

  @override
  Future<void> setFoundAppUpdate(AppUpdateInfo? release) async =>
      foundAppUpdate = release;

  @override
  Future<String?> getHiddenAppVersion() async => hiddenAppVersion;

  @override
  Future<void> setHiddenAppVersion(String version) async =>
      hiddenAppVersion = version;
}

class _FakeAppUpdater implements IAppUpdater {
  _FakeAppUpdater({this.latest});

  String installed = '1.1.0';
  AppUpdateInfo? latest;
  Object? checkError;
  bool downloaded = false;
  bool canInstall = true;
  int checks = 0;

  /// What each cleaning of the folder was told to keep.
  final List<String?> kept = <String?>[];

  /// Hold an answer back until completed, when set.
  Completer<void>? checkGate;
  Completer<void>? downloadGate;
  AppInstallResult installResult = AppInstallResult.launched;
  int installCalls = 0;

  @override
  Future<String> installedVersion() async => installed;

  @override
  Future<AppUpdateInfo?> checkLatest() async {
    checks++;
    await checkGate?.future;
    if (checkError != null) throw checkError!;
    return latest;
  }

  @override
  Future<String> download(
    AppUpdateInfo release, {
    void Function(double progress)? onProgress,
  }) async {
    onProgress?.call(0.38);
    await downloadGate?.future;
    downloaded = true;
    return '/files/app_updates/matinee-${release.version}.apk';
  }

  @override
  Future<bool> hasDownloadedApk(AppUpdateInfo release) async => downloaded;

  @override
  Future<void> cleanUpOldApks({String? keepVersion}) async =>
      kept.add(keepVersion);

  @override
  Future<bool> canInstallPackages() async => canInstall;

  @override
  Future<AppInstallResult> install(AppUpdateInfo release) async {
    installCalls++;
    return installResult;
  }
}

class _FakeEngineUpdater implements IEngineUpdater {
  String current = '2026.12.12';
  EngineUpdate outcome = EngineUpdate.alreadyLatest;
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

class _UnusedDownloader implements IFileDownloader {
  @override
  Future<void> download(
    DownloadRequest request, {
    required void Function(double) onProgress,
    required void Function(String tempPath) onComplete,
    required void Function(String) onError,
  }) async {}

  @override
  void cancel() {}
}

class _UnusedStorage implements IStorageGateway {
  @override
  Future<SavedFile> saveToDownloads(
    String tempFilePath,
    String fileName,
  ) async => SavedFile(uri: fileName, fileName: fileName);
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

  group('a version found earlier', () {
    const int hourMs = 60 * 60 * 1000;
    late _MemorySettingsStore store;
    late _FakeAppUpdater updater;
    late int now;

    /// Opens the app again: everything but the phone's storage is new.
    Future<AppUpdateController> open() async {
      final AppUpdateController controller = AppUpdateController(
        updater: updater,
        settingsStore: store,
        nowMs: () => now,
      );
      await controller.checkDailyIfDue();
      return controller;
    }

    setUp(() {
      store = _MemorySettingsStore();
      updater = _FakeAppUpdater(latest: v130);
      now = 1000 * hourMs;
    });

    test('is still offered when the app opens again the same day', () async {
      await open();
      now += hourMs;

      final AppUpdateController reopened = await open();
      expect(reopened.showHomeBanner, isTrue);
      expect(reopened.availableRelease, equals(v130));
      expect(reopened.state, equals(AppUpdateState.available));
      expect(updater.checks, equals(1), reason: 'one check a day');
    });

    test('can still be installed when Android closed the app meanwhile', () async {
      // Android 11 and newer close an app that is allowed to install others.
      final AppUpdateController first = await open();
      await first.downloadUpdate();
      now += hourMs;

      final AppUpdateController reopened = await open();
      expect(reopened.state, equals(AppUpdateState.downloaded));
      expect(reopened.showHomeBanner, isTrue);
      expect(updater.kept.last, equals('1.3.0'), reason: 'its APK is kept');
    });

    test('goes away with its APK once it is installed', () async {
      final AppUpdateController first = await open();
      await first.downloadUpdate();
      updater
        ..installed = '1.3.0'
        ..latest = null;
      now += hourMs;

      final AppUpdateController reopened = await open();
      expect(reopened.showHomeBanner, isFalse);
      expect(updater.checks, equals(1));
      expect(updater.kept, isNotEmpty);
      expect(updater.kept.last, isNull, reason: 'nothing is kept');
    });

    test('gives way to a newer one on the next day', () async {
      final AppUpdateController first = await open();
      await first.downloadUpdate();
      updater
        ..latest = v140
        ..downloaded = false;
      now += 25 * hourMs;

      final AppUpdateController reopened = await open();
      expect(reopened.availableRelease, equals(v140));
      expect(reopened.state, equals(AppUpdateState.available));
    });

    test('stays when a check from Settings fails', () async {
      final AppUpdateController controller = await open();
      await controller.downloadUpdate();
      updater.checkError = Exception('offline');

      expect(await controller.checkNow(), isFalse);
      expect(controller.state, equals(AppUpdateState.downloaded));
      expect(controller.showHomeBanner, isTrue);
    });
  });

  group('checks and downloads at the same time', () {
    test('a failed check does not use up the day', () async {
      final _MemorySettingsStore store = _MemorySettingsStore();
      final _FakeAppUpdater updater = _FakeAppUpdater(latest: v130)
        ..checkError = Exception('offline');
      final AppUpdateController controller = AppUpdateController(
        updater: updater,
        settingsStore: store,
        nowMs: () => 5000,
      );
      await controller.checkDailyIfDue();
      expect(store.lastAppUpdateCheckMs, isNull);

      updater.checkError = null;
      await controller.checkDailyIfDue();
      expect(controller.showHomeBanner, isTrue);
      expect(store.lastAppUpdateCheckMs, equals(5000));
    });

    test('a late check leaves the running download alone', () async {
      final _FakeAppUpdater updater = _FakeAppUpdater(latest: v130);
      final AppUpdateController controller = AppUpdateController(
        updater: updater,
        settingsStore: _MemorySettingsStore(),
        nowMs: () => 5000,
      );
      await controller.checkNow();

      updater
        ..latest = v140
        ..checkGate = Completer<void>()
        ..downloadGate = Completer<void>();
      final Future<bool> check = controller.checkNow();
      await pumpEventQueue();
      final Future<void> download = controller.downloadUpdate();
      await pumpEventQueue();
      updater.checkGate!.complete();
      await check;

      expect(controller.state, equals(AppUpdateState.downloading));
      expect(controller.availableRelease, equals(v130));
      updater.downloadGate!.complete();
      await download;
      expect(controller.state, equals(AppUpdateState.downloaded));
      expect(controller.availableRelease, equals(v130));
    });

    test('a dismissed version stays off Home while Settings gets it', () async {
      final _FakeAppUpdater updater = _FakeAppUpdater(latest: v130)
        ..downloadGate = Completer<void>();
      final AppUpdateController controller = AppUpdateController(
        updater: updater,
        settingsStore: _MemorySettingsStore(),
      );
      await controller.checkNow();
      await controller.dismiss();

      final Future<void> download = controller.downloadUpdate();
      expect(controller.state, equals(AppUpdateState.downloading));
      expect(controller.showHomeBanner, isFalse);
      updater.downloadGate!.complete();
      await download;
      expect(controller.showHomeBanner, isFalse);
    });

    test('two quick taps on Install open one screen', () async {
      final _FakeAppUpdater updater = _FakeAppUpdater(latest: v130)
        ..downloaded = true;
      final AppUpdateController controller = AppUpdateController(
        updater: updater,
        settingsStore: _MemorySettingsStore(),
      );
      await controller.checkNow();
      await Future.wait(<Future<void>>[
        controller.installUpdate(),
        controller.installUpdate(),
      ]);
      expect(updater.installCalls, equals(1));
    });
  });

  group('Home', () {
    Future<void> pumpHome(
      WidgetTester tester, {
      required _FakeAppUpdater updater,
      required _MemorySettingsStore store,
    }) async {
      final WebViewVideoSniffer sniffer = WebViewVideoSniffer();
      final _UnusedStorage storage = _UnusedStorage();
      await tester.pumpWidget(
        MaterialApp(
          home: BrowserPage(
            detector: sniffer,
            detectUseCase: DetectVideoUseCase(sniffer),
            downloadQueue: InProcessDownloadQueue(
              direct: DownloadVideoUseCase(_UnusedDownloader(), storage),
              storage: storage,
            ),
            receiveShareGateway: FakeShareGateway(),
            settingsStore: store,
            appUpdater: updater,
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    testWidgets('an app left open for days checks when it comes back', (
      WidgetTester tester,
    ) async {
      final _MemorySettingsStore store = _MemorySettingsStore();
      final _FakeAppUpdater updater = _FakeAppUpdater();
      await pumpHome(tester, updater: updater, store: store);
      expect(updater.checks, equals(1));

      updater.latest = v130;
      store.lastAppUpdateCheckMs = DateTime.now()
          .subtract(const Duration(days: 2))
          .millisecondsSinceEpoch;
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();

      expect(find.text('Matinee 1.3.0 is ready'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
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
    // Tall enough for the whole list, so that every tap lands.
    setUp(() {
      final TestWidgetsFlutterBinding binding =
          TestWidgetsFlutterBinding.ensureInitialized();
      binding.platformDispatcher.views.first.physicalSize = const Size(
        412,
        2400,
      );
      binding.platformDispatcher.views.first.devicePixelRatio = 1.0;
    });

    tearDown(() {
      final TestWidgetsFlutterBinding binding =
          TestWidgetsFlutterBinding.ensureInitialized();
      binding.platformDispatcher.views.first.resetPhysicalSize();
      binding.platformDispatcher.views.first.resetDevicePixelRatio();
    });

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

      await tester.tap(find.byKey(const Key('check-for-updates')));
      await tester.pumpAndSettle();

      expect(find.text('1.3.0 is ready'), findsOneWidget);
      expect(find.text('Download'), findsOneWidget);

      await tester.tap(find.byKey(const Key('settings-app-update-download')));
      await tester.pumpAndSettle();
      expect(find.text('1.3.0 is downloaded'), findsOneWidget);
      expect(find.text('Install'), findsOneWidget);
    });

    testWidgets('shows how far the download is', (WidgetTester tester) async {
      final _FakeAppUpdater updater = _FakeAppUpdater(latest: v130)
        ..downloadGate = Completer<void>();
      final AppUpdateController controller = AppUpdateController(
        updater: updater,
        settingsStore: _MemorySettingsStore(),
      );
      await controller.checkNow();
      await tester.pumpWidget(
        MaterialApp(home: SettingsScreen(appUpdate: controller)),
      );
      await tester.pumpAndSettle();
      expect(find.text('1.3.0 is ready'), findsOneWidget);
      expect(find.text('1.1.0'), findsOneWidget, reason: 'installed version');

      await tester.tap(find.byKey(const Key('settings-app-update-download')));
      await tester.pumpAndSettle();
      expect(find.text('Downloading 1.3.0, 38%.'), findsOneWidget);

      updater.downloadGate!.complete();
      await tester.pumpAndSettle();
      expect(find.text('1.3.0 is downloaded'), findsOneWidget);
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

      await tester.tap(find.byKey(const Key('check-for-updates')));
      await tester.pumpAndSettle();

      expect(find.text('Couldn’t update. Check your internet.'), findsOneWidget);
      expect(find.text('Retry'), findsOneWidget);
    });
  });
}
