import 'package:downloader/domain/detect_video_use_case.dart';
import 'package:downloader/domain/download_request.dart';
import 'package:downloader/domain/download_snapshot.dart';
import 'package:downloader/domain/download_video_use_case.dart';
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
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fake_browser.dart';
import 'support/in_process_download_queue.dart';

class _FakeSettingsStore implements ISettingsStore {
  _FakeSettingsStore({this.theme = AppTheme.dark});

  AppTheme theme;
  PreferredQuality quality = PreferredQuality.ask;

  @override
  Future<PreferredQuality> getPreferredQuality() async => quality;

  @override
  Future<void> setPreferredQuality(PreferredQuality value) async =>
      quality = value;

  @override
  Future<AppTheme> getTheme() async => theme;

  @override
  Future<void> setTheme(AppTheme value) async => theme = value;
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
  @override
  Future<String> version() async => '2026.12.12';

  @override
  Future<EngineUpdate> update() async => EngineUpdate.alreadyLatest;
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
  });

  group('Videos tab and lazy Browser', () {
    late FakeWebViewPlatform platform;
    late FakeShareGateway share;
    late _FakeExtractor extractor;
    late InProcessDownloadQueue queue;
    String? clipboardText;

    Future<void> pumpHome(WidgetTester tester) async {
      platform = FakeWebViewPlatform();
      InAppWebViewPlatform.instance = platform;
      share = FakeShareGateway();
      extractor = _FakeExtractor();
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
            engineUpdater: _FakeUpdater(),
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
      expect(find.text('720p · MP4 · 12.0 MB'), findsOneWidget);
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
      expect(find.text('Enter URL…'), findsOneWidget);

      await nav.maybePop();
      await tester.pumpAndSettle();
      expect(find.text('Save your first video.'), findsOneWidget);
      await tearDownHome(tester);
    });

    testWidgets('Settings button still opens engine-update sheet', (
      WidgetTester tester,
    ) async {
      await pumpHome(tester);

      await tester.tap(find.byTooltip('Settings'));
      await tester.pumpAndSettle();
      expect(find.text('Downloader settings'), findsOneWidget);
      expect(find.text('yt-dlp 2026.12.12'), findsOneWidget);
      await tearDownHome(tester);
    });
  });
}
