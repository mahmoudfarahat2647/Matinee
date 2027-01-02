import 'dart:async';

import 'package:downloader/domain/app_update.dart';
import 'package:downloader/domain/i_browser_data.dart';
import 'package:downloader/domain/i_engine_updater.dart';
import 'package:downloader/domain/i_notification_settings.dart';
import 'package:downloader/domain/i_settings_store.dart';
import 'package:downloader/domain/i_unfinished_files.dart';
import 'package:downloader/domain/preferred_quality.dart';
import 'package:downloader/presentation/settings/licenses_page.dart';
import 'package:downloader/presentation/settings/settings_screen.dart';
import 'package:downloader/presentation/theme/matinee_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class _MemorySettingsStore implements ISettingsStore {
  _MemorySettingsStore({this.themeGate});

  /// Holds the answer of [getTheme] back until completed.
  final Completer<void>? themeGate;
  PreferredQuality quality = PreferredQuality.ask;
  AppTheme theme = AppTheme.dark;
  int? lastAppUpdateCheckMs;
  AppUpdateInfo? foundAppUpdate;
  String? hiddenAppVersion;

  @override
  Future<PreferredQuality> getPreferredQuality() async => quality;

  @override
  Future<void> setPreferredQuality(PreferredQuality value) async {
    quality = value;
  }

  @override
  Future<AppTheme> getTheme() async {
    final AppTheme stored = theme;
    await themeGate?.future;
    return stored;
  }

  @override
  Future<void> setTheme(AppTheme value) async {
    theme = value;
  }

  @override
  Future<int?> getLastAppUpdateCheckMs() async => lastAppUpdateCheckMs;

  @override
  Future<void> setLastAppUpdateCheckMs(int timestampMs) async {
    lastAppUpdateCheckMs = timestampMs;
  }

  @override
  Future<AppUpdateInfo?> getFoundAppUpdate() async => foundAppUpdate;

  @override
  Future<void> setFoundAppUpdate(AppUpdateInfo? release) async =>
      foundAppUpdate = release;

  @override
  Future<String?> getHiddenAppVersion() async => hiddenAppVersion;

  @override
  Future<void> setHiddenAppVersion(String version) async {
    hiddenAppVersion = version;
  }
}

class _FakeUpdater implements IEngineUpdater {
  _FakeUpdater({this.onUpdate});

  String versionText = '2026.12.28';
  bool broken = false;
  Future<EngineUpdate> Function()? onUpdate;
  int updateCalls = 0;

  @override
  Future<String> version() async =>
      broken ? throw StateError('cannot run') : versionText;

  @override
  Future<EngineUpdate> update() async {
    updateCalls++;
    final Future<EngineUpdate> Function()? handler = onUpdate;
    if (handler != null) return handler();
    return EngineUpdate.alreadyLatest;
  }
}

class _FakeUnfinishedFiles implements IUnfinishedFiles {
  _FakeUnfinishedFiles(this.bytes, {this.undeletable = 0});

  int bytes;

  /// Bytes that [clear] cannot delete.
  final int undeletable;
  int clearCalls = 0;

  @override
  Future<int> sizeBytes() async => bytes;

  @override
  Future<void> clear() async {
    clearCalls++;
    bytes = undeletable;
  }
}

class _FakeBrowserData implements IBrowserData {
  int clearCalls = 0;
  bool fail = false;

  @override
  Future<void> clear() async {
    if (fail) throw StateError('failed');
    clearCalls++;
  }
}

class _FakeNotificationSettings implements INotificationSettings {
  _FakeNotificationSettings({this.enabled = false, this.gate});

  bool enabled;

  /// Holds the answer of [areEnabled] back until completed.
  final Completer<void>? gate;
  int openCalls = 0;

  @override
  Future<bool> areEnabled() async {
    await gate?.future;
    return enabled;
  }

  @override
  Future<void> openSettings() async {
    openCalls++;
  }
}

void main() {
  void useTallScreen(WidgetTester tester) {
    tester.view.physicalSize = const Size(390, 2200);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
  }

  Future<void> pumpSettings(
    WidgetTester tester, {
    _MemorySettingsStore? store,
    _FakeUpdater? updater,
    _FakeUnfinishedFiles? unfinished,
    _FakeBrowserData? browserData,
    _FakeNotificationSettings? notifications,
    ValueChanged<AppTheme>? onThemeChanged,
    VoidCallback? onBrowserDataCleared,
    Duration busyRetryDelay = Duration.zero,
  }) async {
    useTallScreen(tester);
    await tester.pumpWidget(
      MaterialApp(
        theme: MatineeTheme.dark(),
        home: Builder(
          builder: (BuildContext context) => SettingsScreen(
            settingsStore: store,
            engineUpdater: updater ?? _FakeUpdater(),
            unfinishedFiles: unfinished ?? _FakeUnfinishedFiles(0),
            browserData: browserData ?? _FakeBrowserData(),
            notificationSettings: notifications ?? _FakeNotificationSettings(),
            onThemeChanged: onThemeChanged,
            onBrowserDataCleared: onBrowserDataCleared,
            onMessage: (String message) => ScaffoldMessenger.of(context)
                .showSnackBar(SnackBar(content: Text(message))),
            busyRetryDelay: busyRetryDelay,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('shows the settings of this version only', (
    WidgetTester tester,
  ) async {
    await pumpSettings(tester);

    expect(find.text('Settings'), findsOneWidget);
    expect(find.text('Downloads'), findsOneWidget);
    expect(find.text('Preferred quality'), findsOneWidget);
    expect(find.text('Saved in'), findsOneWidget);
    expect(find.text('Downloads/Matinee'), findsOneWidget);
    expect(find.text('Watching and look'), findsOneWidget);
    expect(find.text('Theme'), findsOneWidget);
    expect(find.text('Notifications'), findsOneWidget);
    expect(find.text('Clean up'), findsOneWidget);
    expect(find.text('Unfinished files'), findsOneWidget);
    expect(find.text('Browser data'), findsOneWidget);
    expect(find.text('Updates'), findsOneWidget);
    // Only the engine is checked; an app update is not part of this screen yet.
    expect(find.text('Video engine'), findsOneWidget);
    expect(find.text('About'), findsOneWidget);
    expect(find.text('Licenses and source code'), findsOneWidget);

    expect(find.text('Downloads at once'), findsNothing);
    expect(find.text('Wi-Fi only'), findsNothing);
    expect(find.text('Playback speed'), findsNothing);
    expect(find.text('Download'), findsNothing);
    expect(find.text('Install'), findsNothing);
  });

  testWidgets('the choices of a setting share a line', (
    WidgetTester tester,
  ) async {
    await pumpSettings(tester);

    double top(String label) => tester.getTopLeft(find.text(label)).dy;
    // Letters are wider in tests, so not all five qualities fit here.
    expect(top('Great'), top('Ask'));
    expect(top('Dark'), top('Auto'));
    expect(top('Light'), top('Auto'));
  });

  testWidgets('a choice made while the stored ones load is kept', (
    WidgetTester tester,
  ) async {
    final Completer<void> gate = Completer<void>();
    final _MemorySettingsStore store = _MemorySettingsStore(themeGate: gate);
    await pumpSettings(tester, store: store);

    await tester.tap(find.text('Good'));
    await tester.tap(find.text('Light'));
    await tester.pumpAndSettle();
    gate.complete();
    await tester.pumpAndSettle();

    expect(
      find.text(
        '720p. If a video doesn’t have it, you get the next one down.',
      ),
      findsOneWidget,
    );
    // Choosing Dark again must not be taken for the theme in use.
    await tester.tap(find.text('Dark'));
    await tester.pumpAndSettle();
    expect(store.theme, AppTheme.dark);
  });

  testWidgets('preferred quality is saved, shown and remembered', (
    WidgetTester tester,
  ) async {
    final _MemorySettingsStore store = _MemorySettingsStore();
    await pumpSettings(tester, store: store);

    expect(
      find.text('Matinee shows the choices for every video.'),
      findsOneWidget,
    );

    await tester.tap(find.text('Good'));
    await tester.pumpAndSettle();
    expect(store.quality, PreferredQuality.good);
    expect(
      find.text(
        '720p. If a video doesn’t have it, you get the next one down.',
      ),
      findsOneWidget,
    );

    await tester.pumpWidget(const SizedBox());
    await pumpSettings(tester, store: store);
    expect(
      find.text(
        '720p. If a video doesn’t have it, you get the next one down.',
      ),
      findsOneWidget,
    );
  });

  testWidgets('a preferred sound says the choices show without it', (
    WidgetTester tester,
  ) async {
    await pumpSettings(tester, store: _MemorySettingsStore());

    await tester.tap(find.text('Sound'));
    await tester.pumpAndSettle();
    expect(
      find.text(
        'Sound. If a video doesn’t have it, Matinee shows the choices.',
      ),
      findsOneWidget,
    );
  });

  testWidgets('theme is saved and applied immediately', (
    WidgetTester tester,
  ) async {
    final _MemorySettingsStore store = _MemorySettingsStore();
    final List<AppTheme> applied = <AppTheme>[];
    await pumpSettings(
      tester,
      store: store,
      onThemeChanged: applied.add,
    );

    await tester.tap(find.text('Light'));
    await tester.pumpAndSettle();
    expect(store.theme, AppTheme.light);
    expect(applied, <AppTheme>[AppTheme.light]);

    await tester.tap(find.text('Auto'));
    await tester.pumpAndSettle();
    expect(store.theme, AppTheme.auto);
    expect(applied, <AppTheme>[AppTheme.light, AppTheme.auto]);
  });

  testWidgets('notifications show the state and open phone settings', (
    WidgetTester tester,
  ) async {
    final _FakeNotificationSettings notifications =
        _FakeNotificationSettings(enabled: false);
    await pumpSettings(tester, notifications: notifications);

    expect(find.text('Off'), findsOneWidget);
    expect(
      find.text('You won’t see progress or questions'),
      findsOneWidget,
    );

    notifications.enabled = true;
    await tester.tap(find.text('Notifications'));
    await tester.pumpAndSettle();
    expect(notifications.openCalls, 1);
    expect(find.text('On'), findsOneWidget);
    expect(
      find.text('Progress, and questions that need you.'),
      findsOneWidget,
    );
  });

  testWidgets('notifications are not called off before Android answers', (
    WidgetTester tester,
  ) async {
    final Completer<void> gate = Completer<void>();
    await pumpSettings(
      tester,
      notifications: _FakeNotificationSettings(enabled: true, gate: gate),
    );
    expect(find.text('Off'), findsNothing);
    expect(find.text('You won’t see progress or questions'), findsNothing);

    gate.complete();
    await tester.pumpAndSettle();
    expect(find.text('On'), findsOneWidget);
  });

  testWidgets('notifications are asked about again after coming back', (
    WidgetTester tester,
  ) async {
    final _FakeNotificationSettings notifications =
        _FakeNotificationSettings(enabled: true);
    await pumpSettings(tester, notifications: notifications);
    expect(find.text('On'), findsOneWidget);

    notifications.enabled = false;
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(find.text('Off'), findsOneWidget);
  });

  testWidgets('only what was really deleted is called cleared', (
    WidgetTester tester,
  ) async {
    const int megabyte = 1024 * 1024;
    await pumpSettings(
      tester,
      unfinished: _FakeUnfinishedFiles(
        84 * megabyte,
        undeletable: 80 * megabyte,
      ),
    );

    await tester.tap(find.byKey(const Key('clear-unfinished')));
    await tester.pumpAndSettle();
    expect(find.text('4 MB cleared'), findsOneWidget);
    expect(find.text('80 MB from downloads that failed'), findsOneWidget);

    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('clear-unfinished')));
    await tester.pumpAndSettle();
    expect(find.textContaining('cleared'), findsNothing);
  });

  testWidgets('unfinished files show their size and clear them', (
    WidgetTester tester,
  ) async {
    final _FakeUnfinishedFiles unfinished = _FakeUnfinishedFiles(
      84 * 1024 * 1024,
    );
    await pumpSettings(tester, unfinished: unfinished);

    expect(
      find.text('84 MB from downloads that failed'),
      findsOneWidget,
    );

    await tester.tap(find.byKey(const Key('clear-unfinished')));
    await tester.pumpAndSettle();
    expect(unfinished.clearCalls, 1);
    expect(find.text('Nothing to clear.'), findsOneWidget);
    expect(find.text('84 MB cleared'), findsOneWidget);
    final TextButton button = tester.widget<TextButton>(
      find.byKey(const Key('clear-unfinished')),
    );
    expect(button.onPressed, isNull);
  });

  testWidgets('nothing to clear leaves the button off', (
    WidgetTester tester,
  ) async {
    await pumpSettings(tester);

    expect(find.text('Nothing to clear.'), findsOneWidget);
    final TextButton button = tester.widget<TextButton>(
      find.byKey(const Key('clear-unfinished')),
    );
    expect(button.onPressed, isNull);
  });

  testWidgets('browser data asks before clearing and cancelling keeps it', (
    WidgetTester tester,
  ) async {
    final _FakeBrowserData browserData = _FakeBrowserData();
    int cleared = 0;
    await pumpSettings(
      tester,
      browserData: browserData,
      onBrowserDataCleared: () => cleared++,
    );

    await tester.tap(find.byKey(const Key('clear-browser-data')));
    await tester.pumpAndSettle();
    expect(find.text('Clear browser data?'), findsOneWidget);
    expect(
      find.text(
        'Recent sites go away, and websites sign you out. Saved sites and videos stay.',
      ),
      findsOneWidget,
    );
    expect(find.text('Cancel'), findsOneWidget);

    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(browserData.clearCalls, 0);
    expect(cleared, 0);
    expect(find.text('Browser data cleared'), findsNothing);

    await tester.tap(find.byKey(const Key('clear-browser-data')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('confirm-clear-browser-data')));
    await tester.pumpAndSettle();
    expect(browserData.clearCalls, 1);
    expect(cleared, 1);
    expect(find.text('Browser data cleared'), findsOneWidget);
  });

  testWidgets('browser data that was not cleared is not called cleared', (
    WidgetTester tester,
  ) async {
    int refreshed = 0;
    await pumpSettings(
      tester,
      browserData: _FakeBrowserData()..fail = true,
      onBrowserDataCleared: () => refreshed++,
    );

    await tester.tap(find.byKey(const Key('clear-browser-data')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('confirm-clear-browser-data')));
    await tester.pumpAndSettle();
    expect(find.text('Browser data cleared'), findsNothing);
    // Part of it may be gone, such as the recent sites.
    expect(refreshed, 1);
  });

  testWidgets('says when the engine cannot run', (WidgetTester tester) async {
    await pumpSettings(tester, updater: _FakeUpdater()..broken = true);
    expect(
      find.text('yt-dlp is not available on this device'),
      findsOneWidget,
    );
  });

  testWidgets('check for updates says when the engine is up to date', (
    WidgetTester tester,
  ) async {
    final _FakeUpdater updater = _FakeUpdater();
    await pumpSettings(tester, updater: updater);

    expect(find.text('yt-dlp 2026.12.28'), findsOneWidget);
    await tester.tap(find.byKey(const Key('check-for-updates')));
    await tester.pumpAndSettle();
    expect(updater.updateCalls, 1);
    expect(find.text('Up to date'), findsOneWidget);
    expect(find.text('Check for updates'), findsOneWidget);
  });

  testWidgets('a successful update shows the new version', (
    WidgetTester tester,
  ) async {
    final _FakeUpdater updater = _FakeUpdater();
    updater.onUpdate = () async {
      updater.versionText = '2026.12.29';
      return EngineUpdate.updated;
    };
    await pumpSettings(tester, updater: updater);

    await tester.tap(find.byKey(const Key('check-for-updates')));
    await tester.pumpAndSettle();
    expect(find.text('Updated to 2026.12.29'), findsOneWidget);
    expect(find.text('yt-dlp 2026.12.29'), findsOneWidget);
  });

  testWidgets('shows Checking… while the update runs', (
    WidgetTester tester,
  ) async {
    final Completer<EngineUpdate> gate = Completer<EngineUpdate>();
    final _FakeUpdater updater = _FakeUpdater(
      onUpdate: () => gate.future,
    );
    await pumpSettings(tester, updater: updater);

    await tester.tap(find.byKey(const Key('check-for-updates')));
    await tester.pump();
    expect(find.text('Checking…'), findsOneWidget);

    gate.complete(EngineUpdate.alreadyLatest);
    await tester.pumpAndSettle();
    expect(find.text('Up to date'), findsOneWidget);
  });

  testWidgets('a failed update offers Retry and can succeed', (
    WidgetTester tester,
  ) async {
    int calls = 0;
    final _FakeUpdater updater = _FakeUpdater(
      onUpdate: () async {
        calls++;
        if (calls == 1) throw StateError('offline');
        return EngineUpdate.alreadyLatest;
      },
    );
    await pumpSettings(tester, updater: updater);

    await tester.tap(find.byKey(const Key('check-for-updates')));
    await tester.pumpAndSettle();
    expect(
      find.text('Couldn’t update. Check your internet.'),
      findsOneWidget,
    );
    await tester.tap(find.byKey(const Key('retry-update')));
    await tester.pumpAndSettle();
    expect(updater.updateCalls, 2);
    expect(find.text('Up to date'), findsOneWidget);
  });

  testWidgets('a busy engine is asked again until it is free', (
    WidgetTester tester,
  ) async {
    int calls = 0;
    final _FakeUpdater updater = _FakeUpdater(
      onUpdate: () async {
        calls++;
        if (calls == 1) throw const EngineBusyException();
        return EngineUpdate.alreadyLatest;
      },
    );
    await pumpSettings(tester, updater: updater);

    await tester.tap(find.byKey(const Key('check-for-updates')));
    await tester.pumpAndSettle();
    expect(updater.updateCalls, 2);
    expect(find.text('Up to date'), findsOneWidget);
  });

  testWidgets('licenses and source code page links to the repository', (
    WidgetTester tester,
  ) async {
    useTallScreen(tester);
    final List<String> opened = <String>[];
    await tester.pumpWidget(
      MaterialApp(
        theme: MatineeTheme.dark(),
        home: LicensesPage(
          openUrl: (String url) async => opened.add(url),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text(LicensesPage.sourceUrl), findsOneWidget);
    expect(find.text('Third-party licenses'), findsOneWidget);
    await tester.tap(find.text('Source code'));
    await tester.pumpAndSettle();
    expect(opened, <String>[LicensesPage.sourceUrl]);
  });

  testWidgets('About opens the licenses and source code page', (
    WidgetTester tester,
  ) async {
    await pumpSettings(tester);

    await tester.tap(find.text('Licenses and source code'));
    await tester.pumpAndSettle();
    expect(find.byType(LicensesPage), findsOneWidget);
    expect(find.text(LicensesPage.sourceUrl), findsOneWidget);
  });
}
