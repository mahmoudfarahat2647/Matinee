import 'dart:async';
import 'dart:io';

import 'package:downloader/domain/app_update.dart';
import 'package:downloader/domain/detect_video_use_case.dart';
import 'package:downloader/domain/download_job.dart';
import 'package:downloader/domain/download_request.dart';
import 'package:downloader/domain/download_snapshot.dart';
import 'package:downloader/domain/download_video_use_case.dart';
import 'package:downloader/domain/i_browser_data.dart';
import 'package:downloader/domain/i_engine_updater.dart';
import 'package:downloader/domain/i_file_downloader.dart';
import 'package:downloader/domain/i_media_extractor.dart';
import 'package:downloader/domain/i_settings_store.dart';
import 'package:downloader/domain/i_storage_gateway.dart';
import 'package:downloader/domain/media_info.dart';
import 'package:downloader/domain/preferred_quality.dart';
import 'package:downloader/infrastructure/webview_video_sniffer.dart';
import 'package:downloader/main.dart';
import 'package:downloader/presentation/browser_page.dart';
import 'package:downloader/presentation/theme/matinee_theme.dart';
import 'package:downloader/presentation/widgets/link_input_bar.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fake_browser.dart';
import 'support/in_process_download_queue.dart';

class _FakeSettingsStore implements ISettingsStore {
  _FakeSettingsStore({this.theme = AppTheme.dark, this.gate});

  AppTheme theme;

  /// Holds the answer of [getTheme] back until completed.
  final Completer<void>? gate;
  PreferredQuality quality = PreferredQuality.ask;
  int? lastAppUpdateCheckMs;
  AppUpdateInfo? foundAppUpdate;
  String? hiddenAppVersion;

  @override
  Future<PreferredQuality> getPreferredQuality() async => quality;

  @override
  Future<void> setPreferredQuality(PreferredQuality value) async =>
      quality = value;

  @override
  Future<AppTheme> getTheme() async {
    await gate?.future;
    return theme;
  }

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

class _FakeExtractor implements IMediaExtractor {
  final List<String> urls = <String>[];

  @override
  Future<List<MediaInfo>> extract(String url) async {
    urls.add(url);
    return <MediaInfo>[
      MediaInfo(
        title: 'Clip title',
        pageUrl: url,
        infoFilePath: '/files/media/info_1.json',
        videoKey: 'test 1',
        duration: const Duration(seconds: 95),
        options: const <MediaOption>[
          MediaOption(
            kind: MediaOptionKind.video,
            label: '720p',
            container: 'MP4',
            formatSelector: 'best',
            sizeBytes: 12 * 1024 * 1024,
          ),
          MediaOption(
            kind: MediaOptionKind.audio,
            label: 'Audio only',
            container: 'M4A',
            formatSelector: 'ba',
          ),
        ],
      ),
    ];
  }

  @override
  void cancel() {}
}

class _FakeUpdater implements IEngineUpdater {
  bool busy = false;
  int updateCalls = 0;

  @override
  Future<String> version() async => '2026.12.12';

  @override
  Future<EngineUpdate> update() async {
    updateCalls++;
    if (busy) throw const EngineBusyException();
    return EngineUpdate.alreadyLatest;
  }
}

class _FakeBrowserData implements IBrowserData {
  @override
  Future<void> clear() async {}
}

class _UnusedDownloader implements IFileDownloader {
  @override
  Future<void> download(
    DownloadRequest request, {
    required void Function(double progress) onProgress,
    required void Function(String tempPath) onComplete,
    required void Function(String error) onError,
  }) async => onError('unused');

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
  group('MatineeTheme', () {
    test('uses spec dark and light palettes and Barlow fonts', () {
      final ThemeData dark = MatineeTheme.dark();
      expect(dark.brightness, Brightness.dark);
      expect(dark.colorScheme.primary, const Color(0xFFFF8A75));
      expect(dark.scaffoldBackgroundColor, const Color(0xFF1B1719));
      expect(dark.colorScheme.surfaceContainer, const Color(0xFF2B2427));
      expect(dark.colorScheme.onSurface, const Color(0xFFFBF3F1));
      expect(dark.colorScheme.onSurfaceVariant, const Color(0xFFB3A5A5));
      expect(dark.colorScheme.onPrimary, const Color(0xFF35100A));
      expect(dark.textTheme.bodyMedium?.fontFamily, 'Barlow');
      expect(dark.textTheme.bodyMedium?.fontWeight, FontWeight.w400);
      expect(dark.textTheme.titleLarge?.fontFamily, 'BarlowCondensed');
      expect(dark.textTheme.titleLarge?.fontWeight, FontWeight.w700);
      expect(dark.textTheme.titleMedium?.fontFamily, 'BarlowCondensed');
      expect(dark.textTheme.titleMedium?.fontWeight, FontWeight.w600);

      final ThemeData light = MatineeTheme.light();
      expect(light.brightness, Brightness.light);
      expect(light.colorScheme.primary, const Color(0xFFC23F2C));
      expect(light.scaffoldBackgroundColor, const Color(0xFFF7F3F3));
      expect(light.colorScheme.surfaceContainer, const Color(0xFFFFFFFF));
      expect(light.colorScheme.onSurface, const Color(0xFF251B1D));
      expect(light.colorScheme.onSurfaceVariant, const Color(0xFF6D5E60));
      expect(light.colorScheme.onPrimary, const Color(0xFFFFFFFF));
    });

    test('maps stored AppTheme values to ThemeMode', () {
      expect(MatineeTheme.themeModeFor(AppTheme.dark), ThemeMode.dark);
      expect(MatineeTheme.themeModeFor(AppTheme.light), ThemeMode.light);
      expect(MatineeTheme.themeModeFor(AppTheme.auto), ThemeMode.system);
    });

    test('Android opens the app on the dark background', () {
      const String res = 'android/app/src/main/res';
      final String color = File(
        '$res/values/launch_background.xml',
      ).readAsStringSync();
      expect(MatineeTheme.darkBackground, const Color(0xFF1B1719));
      expect(color, contains('name="launch_background">#1b1719<'));
      for (final String file in <String>[
        'drawable/launch_background.xml',
        'drawable-v21/launch_background.xml',
        'values/styles.xml',
        'values-night/styles.xml',
      ]) {
        expect(
          File('$res/$file').readAsStringSync(),
          contains('@color/launch_background'),
          reason: file,
        );
      }
    });

    testWidgets('ships the license of the bundled fonts', (
      WidgetTester tester,
    ) async {
      final String license = await rootBundle.loadString(
        'assets/fonts/OFL.txt',
      );
      expect(license, contains('SIL OPEN FONT LICENSE'));
    });
  });

  group('VideoDownloaderApp theme loading', () {
    Future<void> pumpApp(
      WidgetTester tester,
      _FakeSettingsStore settings,
    ) async {
      InAppWebViewPlatform.instance = FakeWebViewPlatform();
      final WebViewVideoSniffer sniffer = WebViewVideoSniffer();
      final _UnusedStorage storage = _UnusedStorage();
      await tester.pumpWidget(
        VideoDownloaderApp(
          detector: sniffer,
          detectUseCase: DetectVideoUseCase(sniffer),
          downloadQueue: InProcessDownloadQueue(
            direct: DownloadVideoUseCase(_UnusedDownloader(), storage),
            storage: storage,
          ),
          receiveShareGateway: FakeShareGateway(),
          settingsStore: settings,
        ),
      );
    }

    testWidgets('starts dark and switches to stored light theme', (
      WidgetTester tester,
    ) async {
      await pumpApp(tester, _FakeSettingsStore(theme: AppTheme.light));
      await tester.pumpAndSettle();

      final MaterialApp app = tester.widget<MaterialApp>(
        find.byType(MaterialApp),
      );
      expect(app.themeMode, ThemeMode.light);
      expect(app.theme?.scaffoldBackgroundColor, const Color(0xFFF7F3F3));
      expect(app.darkTheme?.scaffoldBackgroundColor, const Color(0xFF1B1719));
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('shows nothing until the stored theme is known', (
      WidgetTester tester,
    ) async {
      tester.binding.resetFirstFrameSent();
      final Completer<void> gate = Completer<void>();
      await pumpApp(
        tester,
        _FakeSettingsStore(theme: AppTheme.light, gate: gate),
      );
      expect(tester.binding.sendFramesToEngine, isFalse);

      gate.complete();
      // One frame: the first one shown must not be on its way from dark.
      await tester.pump();
      expect(tester.binding.sendFramesToEngine, isTrue);
      expect(
        Theme.of(tester.element(find.byType(BrowserPage))).brightness,
        Brightness.light,
      );
      expect(
        Theme.of(
          tester.element(find.byType(BrowserPage)),
        ).scaffoldBackgroundColor,
        MatineeTheme.lightBackground,
      );
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('opens dark when the stored theme takes too long', (
      WidgetTester tester,
    ) async {
      tester.binding.resetFirstFrameSent();
      await pumpApp(tester, _FakeSettingsStore(gate: Completer<void>()));
      expect(tester.binding.sendFramesToEngine, isFalse);

      await tester.pump(const Duration(seconds: 1));
      expect(tester.binding.sendFramesToEngine, isTrue);
      expect(
        Theme.of(tester.element(find.byType(BrowserPage))).brightness,
        Brightness.dark,
      );
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('follows stored auto theme mode', (WidgetTester tester) async {
      await pumpApp(tester, _FakeSettingsStore(theme: AppTheme.auto));
      await tester.pumpAndSettle();

      final MaterialApp app = tester.widget<MaterialApp>(
        find.byType(MaterialApp),
      );
      expect(app.themeMode, ThemeMode.system);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('defaults to dark when stored theme is dark', (
      WidgetTester tester,
    ) async {
      await pumpApp(tester, _FakeSettingsStore(theme: AppTheme.dark));
      await tester.pumpAndSettle();

      final MaterialApp app = tester.widget<MaterialApp>(
        find.byType(MaterialApp),
      );
      expect(app.themeMode, ThemeMode.dark);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('choosing a theme in Settings applies it at once', (
      WidgetTester tester,
    ) async {
      final _FakeSettingsStore settings = _FakeSettingsStore();
      await pumpApp(tester, settings);
      await tester.pumpAndSettle();

      await tester.tap(find.byTooltip('Settings'));
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(
        find.text('Light'),
        200,
        scrollable: find.byType(Scrollable).last,
      );
      await tester.ensureVisible(find.text('Light'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Light'));
      await tester.pumpAndSettle();

      expect(settings.theme, AppTheme.light);
      final MaterialApp app = tester.widget<MaterialApp>(
        find.byType(MaterialApp),
      );
      expect(app.themeMode, ThemeMode.light);
      await tester.pumpWidget(const SizedBox());
    });
  });

  group('Videos tab and lazy Browser', () {
    late FakeWebViewPlatform platform;
    late FakeShareGateway share;
    late _FakeExtractor extractor;
    late InProcessDownloadQueue queue;
    late _FakeUpdater updater;
    String? clipboardText;

    Future<void> pumpHome(WidgetTester tester) async {
      platform = FakeWebViewPlatform();
      InAppWebViewPlatform.instance = platform;
      share = FakeShareGateway();
      extractor = _FakeExtractor();
      updater = _FakeUpdater();
      clipboardText = null;
      final WebViewVideoSniffer sniffer = WebViewVideoSniffer();
      final _UnusedStorage storage = _UnusedStorage();
      queue = InProcessDownloadQueue(
        direct: DownloadVideoUseCase(_UnusedDownloader(), storage),
        storage: storage,
      );
      await tester.pumpWidget(
        MaterialApp(
          theme: MatineeTheme.light(),
          darkTheme: MatineeTheme.dark(),
          themeMode: ThemeMode.dark,
          home: BrowserPage(
            detector: sniffer,
            detectUseCase: DetectVideoUseCase(sniffer),
            downloadQueue: queue,
            receiveShareGateway: share,
            engineUpdater: updater,
            browserData: _FakeBrowserData(),
            mediaExtractor: extractor,
            readClipboard: () async => clipboardText,
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    Future<void> tearDownHome(WidgetTester tester) async {
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 30));
    }

    testWidgets('opens on Videos poster without creating the Browser', (
      WidgetTester tester,
    ) async {
      await pumpHome(tester);

      expect(find.text('Videos'), findsOneWidget);
      expect(find.text('Browser'), findsOneWidget);
      expect(find.text('Save your first video.'), findsOneWidget);
      expect(
        find.text(
          'In any app, tap Share and pick Matinee. Or paste a link below.',
        ),
        findsOneWidget,
      );
      expect(find.text('Paste a link'), findsOneWidget);
      expect(find.text('Paste'), findsOneWidget);
      expect(platform.created, isFalse);
      await tearDownHome(tester);
    });

    testWidgets('creates Browser only when its tab is first opened', (
      WidgetTester tester,
    ) async {
      await pumpHome(tester);
      expect(platform.created, isFalse);

      await tester.tap(find.text('Browser'));
      await tester.pumpAndSettle();
      expect(platform.created, isTrue);
      await tearDownHome(tester);
    });

    testWidgets('typing a link reads it and offers qualities on Videos tab', (
      WidgetTester tester,
    ) async {
      await pumpHome(tester);

      await tester.enterText(
        find.byType(TextField),
        'https://example.com/watch/1',
      );
      await tester.testTextInput.receiveAction(TextInputAction.go);
      await tester.pumpAndSettle();

      expect(extractor.urls, <String>['https://example.com/watch/1']);
      expect(find.text('Clip title'), findsOneWidget);
      expect(find.text('Good'), findsOneWidget);
      expect(find.text('720p. Fine for most videos.'), findsOneWidget);
      expect(find.text('12.0 MB'), findsOneWidget);
      expect(platform.created, isFalse);
      await tearDownHome(tester);
    });

    testWidgets('pasting a link extracts URL and rejects non-links', (
      WidgetTester tester,
    ) async {
      await pumpHome(tester);

      clipboardText = 'not a link at all';
      await tester.tap(find.text('Paste'));
      await tester.pumpAndSettle();
      expect(find.text(LinkInputBar.invalidLinkMessage), findsOneWidget);
      expect(extractor.urls, isEmpty);

      clipboardText = 'Watch this https://example.com/watch/2.';
      await tester.tap(find.text('Paste'));
      await tester.pumpAndSettle();
      expect(find.text(LinkInputBar.invalidLinkMessage), findsNothing);
      expect(extractor.urls, <String>['https://example.com/watch/2']);
      expect(find.text('Clip title'), findsOneWidget);
      expect(platform.created, isFalse);
      await tearDownHome(tester);
    });

    testWidgets('an address without https is read, typed or pasted', (
      WidgetTester tester,
    ) async {
      await pumpHome(tester);
      await tester.enterText(find.byType(TextField), 'example.com/watch/5');
      await tester.testTextInput.receiveAction(TextInputAction.go);
      await tester.pumpAndSettle();
      expect(extractor.urls, <String>['https://example.com/watch/5']);

      await tester.tapAt(const Offset(10, 10));
      await tester.pumpAndSettle();
      clipboardText = 'www.example.com/watch/6';
      await tester.tap(find.text('Paste'));
      await tester.pumpAndSettle();
      expect(extractor.urls.last, 'https://www.example.com/watch/6');
      await tearDownHome(tester);
    });

    testWidgets('pasting text that starts with a link keeps only the link', (
      WidgetTester tester,
    ) async {
      await pumpHome(tester);

      clipboardText = 'https://example.com/watch/3 Look at this';
      await tester.tap(find.text('Paste'));
      await tester.pumpAndSettle();
      expect(extractor.urls, <String>['https://example.com/watch/3']);
      await tearDownHome(tester);
    });

    testWidgets('a link shared while the Browser is open shows on Videos', (
      WidgetTester tester,
    ) async {
      await pumpHome(tester);
      await tester.tap(find.text('Browser'));
      await tester.pumpAndSettle();
      expect(find.text('Save your first video.'), findsNothing);

      share.ctrl.add('https://example.com/watch/4');
      await tester.pumpAndSettle();
      expect(extractor.urls, <String>['https://example.com/watch/4']);
      expect(find.text('Clip title'), findsOneWidget);
      await tester.tap(find.byTooltip('Back'));
      await tester.pumpAndSettle();
      expect(find.text('Save your first video.'), findsOneWidget);
      await tearDownHome(tester);
    });

    testWidgets('a half-typed link survives a look at the Browser', (
      WidgetTester tester,
    ) async {
      await pumpHome(tester);
      await tester.enterText(find.byType(TextField), 'https://example.com/wa');
      await tester.tap(find.text('Browser'));
      await tester.pumpAndSettle();
      expect(find.text('Paste'), findsNothing);

      await tester.tap(find.text('Videos'));
      await tester.pumpAndSettle();
      expect(find.text('https://example.com/wa'), findsOneWidget);
      await tearDownHome(tester);
    });

    testWidgets('everything tappable is at least 44 pixels', (
      WidgetTester tester,
    ) async {
      void expectLargeTargets() {
        final Finder targets = find.byWidgetPredicate(
          (Widget w) =>
              w is IconButton || w is ButtonStyleButton || w is TextField,
        );
        for (final Element target in targets.evaluate()) {
          final Size size = target.size!;
          expect(
            size.shortestSide,
            greaterThanOrEqualTo(MatineeTheme.minTapTarget),
            reason: '${target.widget}',
          );
        }
      }

      await pumpHome(tester);
      await tester.enterText(find.byType(TextField), 'https://example.com/a');
      await tester.pumpAndSettle();
      expect(find.byTooltip('Open link'), findsOneWidget);
      expectLargeTargets();
      for (final String tab in <String>['Videos', 'Browser']) {
        final Finder button = find.ancestor(
          of: find.text(tab),
          matching: find.byType(InkWell),
        );
        expect(
          tester.getSize(button).shortestSide,
          greaterThanOrEqualTo(MatineeTheme.minTapTarget),
        );
      }

      await tester.tap(find.text('Browser'));
      await tester.pumpAndSettle();
      expect(find.text('Go'), findsOneWidget);
      expectLargeTargets();

      platform.completeCreation();
      platform.showPage('https://site.example/');
      await tester.pumpAndSettle();
      expect(find.byTooltip('Reload'), findsOneWidget);
      expectLargeTargets();
      await tearDownHome(tester);
    });

    testWidgets('shows running download with Cancel on Videos tab', (
      WidgetTester tester,
    ) async {
      await pumpHome(tester);
      queue.publish(
        const DownloadSnapshot(
          jobId: 'job-1',
          name: 'video.mp4',
          phase: DownloadPhase.downloading,
          progress: 0.55,
        ),
      );
      await tester.pump();
      await tester.pump();

      expect(find.text('video.mp4'), findsOneWidget);
      expect(find.text('55%'), findsOneWidget);
      await tester.tap(find.byTooltip('Cancel download'));
      await tester.pump();
      expect(queue.cancelled, <String>['job-1']);
      await tearDownHome(tester);
    });

    testWidgets('back goes to previous browser page, then to Videos', (
      WidgetTester tester,
    ) async {
      await pumpHome(tester);

      await tester.tap(find.text('Browser'));
      await tester.pumpAndSettle();
      platform.completeCreation();
      platform.historyDepth = 1;

      final NavigatorState nav = tester.state(find.byType(Navigator));
      await nav.maybePop();
      await tester.pumpAndSettle();
      expect(platform.goBackCalls, 1);
      expect(find.text('Search or type an address'), findsOneWidget);

      await nav.maybePop();
      await tester.pumpAndSettle();
      expect(find.text('Save your first video.'), findsOneWidget);
      await tearDownHome(tester);
    });

    testWidgets('Settings button opens the Settings screen', (
      WidgetTester tester,
    ) async {
      await pumpHome(tester);

      await tester.tap(find.byTooltip('Settings'));
      await tester.pumpAndSettle();
      expect(find.text('Settings'), findsOneWidget);
      expect(find.text('Preferred quality'), findsOneWidget);
      await tester.scrollUntilVisible(
        find.text('Unfinished files'),
        200,
        scrollable: find.byType(Scrollable).last,
      );
      expect(find.text('Unfinished files'), findsOneWidget);
      await tester.scrollUntilVisible(
        find.text('Browser data'),
        200,
        scrollable: find.byType(Scrollable).last,
      );
      expect(find.text('Browser data'), findsOneWidget);
      await tester.scrollUntilVisible(
        find.text('yt-dlp 2026.12.12'),
        200,
        scrollable: find.byType(Scrollable).last,
      );
      expect(find.text('yt-dlp 2026.12.12'), findsOneWidget);
      expect(find.text('Check for updates'), findsOneWidget);
      await tearDownHome(tester);
    });

    /// Shows all of Settings at once, so that nothing has to be scrolled.
    Future<void> openTallSettings(WidgetTester tester) async {
      tester.view.physicalSize = const Size(800, 2200);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Settings'));
      await tester.pumpAndSettle();
      expect(find.text('Preferred quality'), findsOneWidget);
    }

    testWidgets('a shared link closes Settings', (WidgetTester tester) async {
      await pumpHome(tester);
      await openTallSettings(tester);
      await tester.tap(find.text('Licenses and source code'));
      await tester.pumpAndSettle();

      share.ctrl.add('https://example.com/watch/1');
      await tester.pumpAndSettle();
      expect(extractor.urls, <String>['https://example.com/watch/1']);
      expect(find.text('Clip title'), findsOneWidget);

      // Settings must not wait behind the qualities of the link either.
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.text('Preferred quality'), findsNothing);
      expect(find.text('Videos'), findsOneWidget);
      await tearDownHome(tester);
    });

    testWidgets('a message in Settings does not lose a Retry offer', (
      WidgetTester tester,
    ) async {
      await pumpHome(tester);
      queue.publish(
        DownloadSnapshot(
          jobId: 'old',
          name: 'old.mp4',
          phase: DownloadPhase.failed,
          message: 'broken',
          job: DirectDownloadJob(
            id: 'old',
            request: DownloadRequest(
              url: 'https://cdn.example.com/old.mp4',
              suggestedFileName: 'old.mp4',
              detectedAt: DateTime(2026),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Download failed: broken'), findsOneWidget);

      await openTallSettings(tester);
      await tester.tap(find.byKey(const Key('clear-browser-data')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('confirm-clear-browser-data')));
      await tester.pumpAndSettle();
      expect(find.text('Browser data cleared'), findsOneWidget);

      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();
      expect(find.text('Browser data cleared'), findsNothing);
      expect(find.text('Download failed: broken'), findsOneWidget);
      await tearDownHome(tester);
    });

    testWidgets('an update waits for the running download without asking on', (
      WidgetTester tester,
    ) async {
      await pumpHome(tester);
      await openTallSettings(tester);
      queue.publish(
        const DownloadSnapshot(
          jobId: 'running',
          name: 'running.mp4',
          phase: DownloadPhase.downloading,
        ),
      );
      updater.busy = true;
      await tester.pump();
      await tester.tap(find.byKey(const Key('check-for-updates')));
      for (int second = 0; second < 10; second++) {
        await tester.pump(const Duration(seconds: 1));
      }
      // Every question downloads the new engine before it hears it is in use.
      expect(updater.updateCalls, 1);
      expect(find.text('Checking…'), findsOneWidget);

      updater.busy = false;
      queue.publish(
        const DownloadSnapshot(
          jobId: 'running',
          name: 'running.mp4',
          phase: DownloadPhase.cancelled,
        ),
      );
      for (int second = 0; second < 4; second++) {
        await tester.pump(const Duration(seconds: 1));
      }
      expect(updater.updateCalls, 2);
      expect(find.text('Up to date'), findsOneWidget);
      await tearDownHome(tester);
    });
  });
}
