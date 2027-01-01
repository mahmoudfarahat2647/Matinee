import 'dart:async';

import 'package:flutter/material.dart';

import 'package:downloader/domain/detect_video_use_case.dart';
import 'package:downloader/domain/i_app_updater.dart';
import 'package:downloader/domain/i_browser_data.dart';
import 'package:downloader/domain/i_download_queue.dart';
import 'package:downloader/domain/i_download_store.dart';
import 'package:downloader/domain/i_engine_updater.dart';
import 'package:downloader/domain/i_media_extractor.dart';
import 'package:downloader/domain/i_notification_settings.dart';
import 'package:downloader/domain/i_receive_share_gateway.dart';
import 'package:downloader/domain/i_recent_sites.dart';
import 'package:downloader/domain/i_saved_files.dart';
import 'package:downloader/domain/i_settings_store.dart';
import 'package:downloader/domain/i_unfinished_files.dart';
import 'package:downloader/domain/i_video_detector.dart';
import 'package:downloader/infrastructure/downloads_database.dart';
import 'package:downloader/infrastructure/github_app_updater.dart';
import 'package:downloader/infrastructure/media_store_gateway.dart';
import 'package:downloader/infrastructure/notification_settings.dart';
import 'package:downloader/infrastructure/receive_share_gateway.dart';
import 'package:downloader/infrastructure/service_download_queue.dart';
import 'package:downloader/infrastructure/sqflite_download_store.dart';
import 'package:downloader/infrastructure/sqflite_recent_sites.dart';
import 'package:downloader/infrastructure/sqflite_settings_store.dart';
import 'package:downloader/infrastructure/unfinished_files_cleanup.dart';
import 'package:downloader/infrastructure/webview_browser_data.dart';
import 'package:downloader/infrastructure/webview_video_sniffer.dart';
import 'package:downloader/infrastructure/ytdlp_media_extractor.dart';
import 'package:downloader/infrastructure/ytdlp_process.dart';
import 'package:downloader/infrastructure/ytdlp_updater.dart';
import 'package:downloader/presentation/browser_page.dart';
import 'package:downloader/presentation/theme/matinee_theme.dart';

// Compiled into the app because Android starts it by name.
export 'package:downloader/download_service_main.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();

  // Composition root: wire concrete infrastructure to domain use cases.
  final WebViewVideoSniffer sniffer = WebViewVideoSniffer();
  final DetectVideoUseCase detectUseCase = DetectVideoUseCase(sniffer);
  final ReceiveShareGateway receiveShareGateway = ReceiveShareGateway();
  final DownloadsDatabase database = DownloadsDatabase();
  final SqfliteDownloadStore downloadStore = SqfliteDownloadStore(
    database: database,
  );
  final SqfliteSettingsStore settingsStore = SqfliteSettingsStore(
    database: database,
  );
  final SqfliteRecentSites recentSites = SqfliteRecentSites(
    database: database,
  );
  final MediaStoreGateway mediaStore = MediaStoreGateway();

  runApp(VideoDownloaderApp(
    detector: sniffer,
    detectUseCase: detectUseCase,
    downloadQueue: ServiceDownloadQueue(downloadStore),
    receiveShareGateway: receiveShareGateway,
    downloadStore: downloadStore,
    savedFiles: mediaStore,
    settingsStore: settingsStore,
    recentSites: recentSites,
    unfinishedFiles: UnfinishedFilesCleanup(store: downloadStore),
    browserData: WebViewBrowserData(recentSites: recentSites),
    notificationSettings: const ChannelNotificationSettings(),
    engineUpdater: YtDlpUpdater(ChannelYtDlpProcess()),
    appUpdater: GitHubAppUpdater(),
    mediaExtractor: YtDlpMediaExtractor(
      ChannelYtDlpProcess(),
      store: downloadStore,
    ),
  ));
}

class VideoDownloaderApp extends StatefulWidget {
  const VideoDownloaderApp({
    super.key,
    required this.detector,
    required this.detectUseCase,
    required this.downloadQueue,
    required this.receiveShareGateway,
    this.downloadStore,
    this.savedFiles,
    this.settingsStore,
    this.recentSites,
    this.unfinishedFiles,
    this.browserData,
    this.notificationSettings,
    this.engineUpdater,
    this.appUpdater,
    this.mediaExtractor,
  });

  final IVideoDetector detector;
  final DetectVideoUseCase detectUseCase;
  final IDownloadQueue downloadQueue;
  final IReceiveShareGateway receiveShareGateway;
  final IDownloadStore? downloadStore;
  final ISavedFiles? savedFiles;
  final ISettingsStore? settingsStore;
  final IRecentSites? recentSites;
  final IUnfinishedFiles? unfinishedFiles;
  final IBrowserData? browserData;
  final INotificationSettings? notificationSettings;
  final IEngineUpdater? engineUpdater;
  final IAppUpdater? appUpdater;
  final IMediaExtractor? mediaExtractor;

  @override
  State<VideoDownloaderApp> createState() => _VideoDownloaderAppState();
}

class _VideoDownloaderAppState extends State<VideoDownloaderApp> {
  /// How long the first frame waits for the stored theme.
  static const Duration _themeWait = Duration(milliseconds: 500);

  ThemeMode _themeMode = ThemeMode.dark;

  /// Shows the first frame without the stored theme; null once it is shown.
  Timer? _firstFrameTimer;

  @override
  void initState() {
    super.initState();
    final ISettingsStore? store = widget.settingsStore;
    if (store == null) return;
    // The app is built meanwhile, but not shown in a theme that may be wrong.
    WidgetsBinding.instance.deferFirstFrame();
    _firstFrameTimer = Timer(_themeWait, _showFirstFrame);
    unawaited(_loadTheme(store).whenComplete(_showFirstFrame));
  }

  void _showFirstFrame() {
    final Timer? timer = _firstFrameTimer;
    if (timer == null) return;
    timer.cancel();
    _firstFrameTimer = null;
    WidgetsBinding.instance.allowFirstFrame();
  }

  Future<void> _loadTheme(ISettingsStore store) async {
    try {
      _applyTheme(await store.getTheme());
    } catch (_) {}
  }

  void _applyTheme(AppTheme theme) {
    final ThemeMode mode = MatineeTheme.themeModeFor(theme);
    if (mounted && mode != _themeMode) {
      setState(() => _themeMode = mode);
    }
  }

  @override
  void dispose() {
    _showFirstFrame();
    widget.receiveShareGateway.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Matinee',
      theme: MatineeTheme.light(),
      darkTheme: MatineeTheme.dark(),
      themeMode: _themeMode,
      // Fading from dark would show the wrong theme at launch.
      themeAnimationStyle: AnimationStyle.noAnimation,
      home: BrowserPage(
        detector: widget.detector,
        detectUseCase: widget.detectUseCase,
        downloadQueue: widget.downloadQueue,
        receiveShareGateway: widget.receiveShareGateway,
        recentSites: widget.recentSites,
        downloadStore: widget.downloadStore,
        savedFiles: widget.savedFiles,
        settingsStore: widget.settingsStore,
        unfinishedFiles: widget.unfinishedFiles,
        browserData: widget.browserData,
        notificationSettings: widget.notificationSettings,
        onThemeChanged: _applyTheme,
        engineUpdater: widget.engineUpdater,
        appUpdater: widget.appUpdater,
        mediaExtractor: widget.mediaExtractor,
      ),
    );
  }
}
