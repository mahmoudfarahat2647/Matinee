import 'dart:async';

import 'package:downloader/domain/detect_video_use_case.dart';
import 'package:downloader/domain/download_job.dart';
import 'package:downloader/domain/download_record.dart';
import 'package:downloader/domain/download_request.dart';
import 'package:downloader/domain/existing_download_check.dart';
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
import 'package:downloader/domain/media_info.dart';
import 'package:downloader/domain/preferred_quality.dart';
import 'package:downloader/domain/quality_choices.dart';
import 'package:downloader/domain/read_link_use_case.dart';
import 'package:downloader/domain/video_url_matcher.dart';
import 'package:downloader/presentation/browser/browser_tab.dart';
import 'package:downloader/presentation/browser/page_videos.dart';
import 'package:downloader/presentation/downloads/download_bar.dart';
import 'package:downloader/presentation/downloads/download_controller.dart';
import 'package:downloader/presentation/settings/settings_screen.dart';
import 'package:downloader/presentation/updates/app_update_controller.dart';
import 'package:downloader/presentation/videos/link_cards_controller.dart';
import 'package:downloader/presentation/videos/videos_tab.dart';
import 'package:downloader/presentation/videos/videos_tab_widgets.dart';
import 'package:downloader/presentation/widgets/animated_download_fab.dart';
import 'package:downloader/presentation/widgets/link_input_bar.dart';
import 'package:downloader/presentation/widgets/link_notice_banner.dart';
import 'package:downloader/presentation/widgets/matinee_top_bar.dart';
import 'package:downloader/presentation/widgets/quality_screen.dart';
import 'package:downloader/presentation/widgets/video_picker_tile.dart';
import 'package:flutter/material.dart';

export 'package:downloader/domain/browser_user_agent.dart';
export 'package:downloader/presentation/browser/browser_tab.dart'
    show facebookMobileFallback;

/// Two-tab app frame opening on `Videos` with a lazy in-app `Browser` tab.
///
/// Follows Clean Architecture: depends only on domain abstractions
/// ([IVideoDetector], [DetectVideoUseCase], [IDownloadQueue],
/// [IReceiveShareGateway]) injected via the constructor.
class BrowserPage extends StatefulWidget {
  const BrowserPage({
    super.key,
    required this.detector,
    required this.detectUseCase,
    required this.downloadQueue,
    required this.receiveShareGateway,
    this.downloadStore,
    this.savedFiles,
    this.settingsStore,
    this.engineUpdater,
    this.appUpdater,
    this.unfinishedFiles,
    this.browserData,
    this.notificationSettings,
    this.onThemeChanged,
    this.mediaExtractor,
    this.recentSites,
    this.readClipboard,
  });

  /// Abstraction for detecting video candidates from web events.
  final IVideoDetector detector;

  /// Domain use case filtering genuine downloadable videos.
  final DetectVideoUseCase detectUseCase;

  /// Runs downloads, which continue when this page is closed.
  final IDownloadQueue downloadQueue;

  /// Gateway that surfaces URLs shared into the app from external apps.
  final IReceiveShareGateway receiveShareGateway;

  /// Persistent store supplying saved and queued downloads on Videos.
  final IDownloadStore? downloadStore;

  /// Opens saved files in another app on Android 7–14.
  final ISavedFiles? savedFiles;

  /// Persists preferred quality and theme settings.
  final ISettingsStore? settingsStore;

  /// Reports and updates yt-dlp.
  final IEngineUpdater? engineUpdater;

  /// Checks, downloads, verifies, and installs Matinee updates.
  final IAppUpdater? appUpdater;

  /// Measures and clears what failed downloads left behind.
  final IUnfinishedFiles? unfinishedFiles;

  /// Clears recent sites, cookies and stored site data.
  final IBrowserData? browserData;

  /// Reads and opens the phone's notification settings.
  final INotificationSettings? notificationSettings;

  /// Applies a newly chosen theme immediately.
  final ValueChanged<AppTheme>? onThemeChanged;

  /// Reads the video behind a shared or pasted page link.
  ///
  /// Null opens such links in the browser straight away, which is also what
  /// happens when it finds nothing.
  final IMediaExtractor? mediaExtractor;

  /// Persistent recent sites store passed through to the Browser tab.
  final IRecentSites? recentSites;

  /// Optional clipboard reader passed through to the Videos link box for tests.
  final Future<String?> Function()? readClipboard;

  @override
  State<BrowserPage> createState() => _BrowserPageState();
}

class _RetryOffer {
  _RetryOffer(this.message, this.job);

  final String message;
  final DownloadJob job;
}

class _BrowserPageState extends State<BrowserPage> with WidgetsBindingObserver {
  final BrowserTabController _browserCtrl = BrowserTabController();
  final PageVideos _pageVideos = PageVideos();

  /// Address of the video on screen whose details were asked for last.
  String? _askedOnScreenUrl;

  late final DownloadController _downloads;
  late final LinkCardsController _linkCards;
  late final AppUpdateController _appUpdate;
  ReadLinkUseCase? _readLink;

  StreamSubscription<DownloadRequest>? _detectSub;
  StreamSubscription<String>? _shareSub;

  /// Active tab: `0` for Videos, `1` for Browser.
  int _tabIndex = 0;

  /// Whether the Browser tab (and its WebView) has been created yet.
  bool _browserCreated = false;

  /// State of the last opened page link, shown as a banner.
  LinkNotice? _linkNotice;

  /// Whether the qualities of a link, or `Already downloaded`, are on screen.
  bool _optionsOpen = false;

  /// Incremented whenever a link is opened or left, so that a late answer about
  /// an earlier one does not cover the screen.
  int _linkGeneration = 0;

  /// Whether Settings is on screen, maybe with a page or a question over it.
  bool _settingsOpen = false;

  Timer? _pasteScanTimeout;

  /// Retry offers that were neither taken nor swiped away.
  final List<_RetryOffer> _retryOffers = <_RetryOffer>[];

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);

    final IMediaExtractor? extractor = widget.mediaExtractor;
    if (extractor != null) {
      _readLink = ReadLinkUseCase(extractor);
    }

    _appUpdate = AppUpdateController(
      updater: widget.appUpdater,
      settingsStore: widget.settingsStore,
      onMessage: _showMessage,
    );
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(_appUpdate.checkDailyIfDue());
    });

    _downloads = DownloadController(
      widget.downloadQueue,
      onMessage: _showMessage,
      onRetryOffer: _showWithRetry,
      onWebPageDetected: _handleWebPageDownloadFailure,
    )..start();

    _linkCards = LinkCardsController(
      store: widget.downloadStore,
      readLink: _readLink,
      updater: widget.engineUpdater,
      isDownloadRunning: () => _downloads.current != null,
      onVideos: (List<MediaInfo> videos) => unawaited(_showOptions(videos)),
      onRetryDownload: (DownloadJob job) => unawaited(_downloads.enqueue(job)),
      onOpenBrowser: (String url) {
        if (mounted) _openPage(url);
      },
    );
    _downloads.addListener(_linkCards.onDownloadsChanged);

    // Subscribe to detected videos (initial emission + enrichment re-emissions).
    _detectSub = widget.detectUseCase.videos.listen(_onVideoDetected);

    // Subscribe to URLs shared from external apps (YouTube, browsers, etc.).
    _shareSub =
        widget.receiveShareGateway.incomingUrls.listen(_onSharedUrlReceived);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      unawaited(_appUpdate.onResumed());
      unawaited(_appUpdate.checkDailyIfDue());
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _detectSub?.cancel();
    _detectSub = null;
    _shareSub?.cancel();
    _shareSub = null;
    _cancelPasteScanTimeout();
    _downloads.removeListener(_linkCards.onDownloadsChanged);
    _linkCards.dispose();
    _downloads.dispose();
    _appUpdate.dispose();
    super.dispose();
  }

  // ---------------------------------------------------------------------------
  // Event handlers
  // ---------------------------------------------------------------------------

  void _onVideoDetected(DownloadRequest req) {
    if (!mounted) return;
    final PageVideoUpdate update = _pageVideos.onDetected(req);
    if (update.candidateOffered) _cancelPasteScanTimeout();
    if (update.changed) {
      setState(() {});
      _askAboutVideoOnScreen();
    }
    final String? webPageUrl = update.openAsWebPageUrl;
    if (webPageUrl != null) _openPage(webPageUrl);
  }

  void _reportUrl(
    String url, {
    required String source,
    bool isMainFrame = false,
    Map<String, String>? headers,
    String? title,
    String? qualityLabel,
    bool isGenericTitle = false,
  }) {
    _pageVideos.recordUrl(url, isMainFrame: isMainFrame);
    widget.detector.handleUrl(
      url,
      source: source,
      headers: headers,
      title: title,
      qualityLabel: qualityLabel,
      isGenericTitle: isGenericTitle,
    );
    _reofferIfKnown(url);
  }

  void _reofferIfKnown(String url) {
    if (!mounted) return;
    final int offered = _pageVideos.count;
    if (!_pageVideos.reofferIfKnown(url)) return;
    _cancelPasteScanTimeout();
    // Pages report the same video again and again.
    if (_pageVideos.count != offered) {
      setState(() {});
      _askAboutVideoOnScreen();
    }
  }

  void _onPlayersChecked(List<PagePlayer> players) {
    if (!_pageVideos.updatePlayers(players)) return;
    setState(() {});
    _askAboutVideoOnScreen();
  }

  /// Asks the server about the video on screen, once it is another one.
  void _askAboutVideoOnScreen() {
    final DownloadRequest? video = _pageVideos.onScreen;
    if (video == null || video.url == _askedOnScreenUrl) return;
    _askedOnScreenUrl = video.url;
    _askAbout(<DownloadRequest>[video]);
  }

  /// Asks the server for the size of [videos], which are shown now.
  ///
  /// The detector leaves out those it asked about before.
  void _askAbout(List<DownloadRequest> videos) {
    for (final DownloadRequest video in videos) {
      widget.detector.handleUrl(video.url, source: 'shown');
    }
  }

  void _onSharedUrlReceived(String url) {
    if (!mounted) return;
    _closeSettings();
    _selectTab(0);
    final String? link = VideoUrlMatcher.extractFirstUrl(url);
    if (link == null || link.isEmpty) {
      _showMessage('No link in what you shared');
      return;
    }
    _openLink(link);
  }

  /// Opens a link handed to the app (shared or pasted).
  ///
  /// Direct media links are offered for download straight away. Page links are
  /// read by [BrowserPage.mediaExtractor] as a card on Home; failed links stay
  /// as cards and never open the browser by themselves.
  void _openLink(String url) {
    _leaveLink();
    // Videos of the previous page are not what the user just asked for.
    setState(_pageVideos.beginLink);
    _browserCtrl.clearFallbacks();
    _cancelPasteScanTimeout();
    if (_pageVideos.openDirectLink(url)) {
      unawaited(_openDirectLink(url));
      return;
    }
    unawaited(_linkCards.openPageLink(url));
  }

  /// Forgets the link opened last, along with anything shown about it.
  void _leaveLink() {
    _linkGeneration++;
    _linkCards.cancelActiveRead();
    _closeOptions();
    if (_linkNotice != null) setState(() => _linkNotice = null);
  }

  void _closeOptions() {
    if (!_optionsOpen) return;
    _optionsOpen = false;
    if (mounted) Navigator.of(context).pop();
  }

  Future<PreferredQuality> _readPreferredQuality() async {
    final ISettingsStore? store = widget.settingsStore;
    if (store == null) return PreferredQuality.ask;
    try {
      return await store.getPreferredQuality();
    } catch (_) {
      return PreferredQuality.ask;
    }
  }

  Future<void> _openDirectLink(String url) async {
    final int generation = _linkGeneration;
    widget.detector.addManualUrl(url);
    _reofferIfKnown(url);
    final PreferredQuality preferred = await _readPreferredQuality();
    if (!mounted || generation != _linkGeneration) return;
    // The background probe may have opened it as a page meanwhile.
    if (_pageVideos.isWebPage(url)) return;
    final DownloadRequest req = _directRequestFor(url);
    if (shouldAskForDirectLink(preferred)) {
      _optionsOpen = true;
      final bool? confirmed = await Navigator.of(context).push<bool>(
        MaterialPageRoute<bool>(
          builder: (_) => QualityScreen.direct(
            title: req.title ?? req.suggestedFileName,
            url: req.url,
            sizeBytes: req.contentLength,
          ),
        ),
      );
      _optionsOpen = false;
      if (!mounted || confirmed != true) return;
    }
    await _downloadUnlessExisting(
      generation: generation,
      videoKey: VideoUrlMatcher.normalizeForDedup(req.url),
      option: null,
      title: req.title ?? req.suggestedFileName,
      download: () => unawaited(
        _downloads.startDownload(
          req,
          pageUrl: _pageVideos.pageUrlFor(req.url),
        ),
      ),
    );
  }

  DownloadRequest _directRequestFor(String url) {
    final String key = PageVideos.keyFor(url);
    for (final DownloadRequest req in _pageVideos.offered) {
      if (PageVideos.keyFor(req.url) == key) return req;
    }
    return DownloadRequest(
      url: url,
      suggestedFileName: VideoUrlMatcher.suggestFileName(url),
      detectedAt: DateTime.now(),
    );
  }

  Future<void> _showOptions(List<MediaInfo> videos) async {
    if (videos.isEmpty || !mounted) return;
    final int generation = _linkGeneration;
    final MediaInfo video = videos.first;
    final PreferredQuality preferred = await _readPreferredQuality();
    if (!mounted || generation != _linkGeneration) return;

    MediaOption? option = pickPreferredOption(video.options, preferred);
    if (option == null) {
      _optionsOpen = true;
      final QualitySelection? selection =
          await Navigator.of(context).push<QualitySelection>(
        MaterialPageRoute<QualitySelection>(
          builder: (_) => QualityScreen(video: video),
        ),
      );
      _optionsOpen = false;
      if (!mounted || selection == null) return;
      option = selection.option;

      final QualityChoice? remembered = selection.remembered;
      if (remembered != null) {
        final bool saved = await _savePreferredQuality(remembered.preferred);
        if (!mounted) return;
        if (saved) _showMessage(remembered.confirmationMessage);
      }
    }
    final MediaOption chosen = option;
    await _downloadUnlessExisting(
      generation: generation,
      videoKey: video.videoKey,
      option: chosen,
      title: video.title,
      download: () => _enqueueMedia(video, chosen),
    );
  }

  /// Returns whether [quality] was stored.
  Future<bool> _savePreferredQuality(PreferredQuality quality) async {
    final ISettingsStore? store = widget.settingsStore;
    if (store == null) return false;
    try {
      await store.setPreferredQuality(quality);
      return true;
    } catch (_) {
      return false;
    }
  }

  /// Runs [download], unless the same video is saved or on its way already.
  ///
  /// [generation] is the [_linkGeneration] of the link the video came from.
  Future<void> _downloadUnlessExisting({
    required int generation,
    required String? videoKey,
    required MediaOption? option,
    required String title,
    required VoidCallback download,
  }) async {
    final ExistingDownloadMatch match = await _checkExisting(
      videoKey: videoKey,
      option: option,
    );
    if (!mounted) return;
    switch (match.kind) {
      case ExistingDownloadKind.none:
        download();
      case ExistingDownloadKind.alreadyDownloading:
        _showMessage('Already downloading');
      case ExistingDownloadKind.alreadyDownloaded:
        if (generation != _linkGeneration) return;
        await _showAlreadyDownloaded(
          match.record!,
          title: title,
          onDownloadAgain: download,
        );
    }
  }

  void _enqueueMedia(MediaInfo video, MediaOption option) {
    unawaited(
      _downloads.enqueue(
        MediaDownloadJob(
          id: DownloadController.newJobId(),
          title: video.title,
          pageUrl: video.pageUrl,
          infoFilePath: video.infoFilePath,
          formatSelector: option.formatSelector,
          kind: option.kind,
          videoKey: video.videoKey,
          thumbnailUrl: video.thumbnailUrl,
          durationMs: video.duration?.inMilliseconds,
          qualityLabel: option.quality,
        ),
      ),
    );
  }

  Future<ExistingDownloadMatch> _checkExisting({
    required String? videoKey,
    required MediaOption? option,
  }) async {
    final IDownloadStore? store = widget.downloadStore;
    if (store == null || videoKey == null || videoKey.trim().isEmpty) {
      return const ExistingDownloadMatch.none();
    }
    List<DownloadRecord> records;
    try {
      records = await store.listByState(const <DownloadState>{
        DownloadState.waiting,
        DownloadState.running,
        DownloadState.saved,
      });
    } catch (_) {
      return const ExistingDownloadMatch.none();
    }
    final List<String> uris = records
        .where(
          (DownloadRecord r) =>
              r.state == DownloadState.saved && r.videoKey == videoKey,
        )
        .map((DownloadRecord r) => r.fileUri)
        .whereType<String>()
        .where((String uri) => uri.isNotEmpty)
        .toSet()
        .toList(growable: false);
    Map<String, SavedFileCheck> checks = const <String, SavedFileCheck>{};
    final ISavedFiles? savedFiles = widget.savedFiles;
    if (savedFiles != null && uris.isNotEmpty) {
      try {
        checks = await savedFiles.checkAll(uris);
      } catch (_) {}
    }
    return checkExistingDownload(
      records: records,
      videoKey: videoKey,
      option: option,
      fileExists: (DownloadRecord record) {
        final String? uri = record.fileUri;
        if (uri == null || uri.isEmpty) return false;
        final SavedFileCheck? check = checks[uri];
        if (check == null) return true;
        return check.status != SavedFileStatus.missing;
      },
    );
  }

  Future<void> _showAlreadyDownloaded(
    DownloadRecord record, {
    required String title,
    required VoidCallback onDownloadAgain,
  }) async {
    if (!mounted) return;
    final TextTheme texts = Theme.of(context).textTheme;
    _optionsOpen = true;
    await showModalBottomSheet<void>(
      context: context,
      builder: (BuildContext sheetContext) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 20, 20, 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              Text('Already downloaded', style: texts.titleLarge),
              const SizedBox(height: 8),
              VideoTitleText(
                title,
                maxLines: 2,
                style: texts.bodyMedium,
              ),
              const SizedBox(height: 20),
              FilledButton(
                onPressed: () {
                  Navigator.of(sheetContext).pop();
                  unawaited(_playRecord(record));
                },
                child: const Text('Play'),
              ),
              const SizedBox(height: 8),
              OutlinedButton(
                onPressed: () {
                  Navigator.of(sheetContext).pop();
                  onDownloadAgain();
                },
                child: const Text('Download again'),
              ),
            ],
          ),
        ),
      ),
    );
    _optionsOpen = false;
  }

  Future<void> _playRecord(DownloadRecord record) async {
    final OpenFileResult? result = await widget.savedFiles?.open(
      record.fileUri ?? '',
      fileName: record.fileName,
    );
    if (!mounted || result == null) return;
    switch (result) {
      case OpenFileResult.opened:
        return;
      case OpenFileResult.noApp:
        _showMessage('No app on this phone can play this file.');
      case OpenFileResult.missing:
        // Marks its card too.
        _linkCards.refresh();
        _showMessage('File missing');
      case OpenFileResult.failed:
        _showMessage('Couldn’t open this file.');
    }
  }

  bool _handleWebPageDownloadFailure(String jobId, String url) {
    // The background probe may already have opened the page.
    if (_pageVideos.isWebPage(url)) {
      unawaited(_linkCards.removeFailed(jobId));
      return true;
    }
    if (!_pageVideos.shouldOpenFailedDirectDownloadAsWebPage(url)) {
      return false;
    }
    _pageVideos.markAsWebPage(url);
    unawaited(_linkCards.removeFailed(jobId));
    setState(() {});
    _openPage(url);
    return true;
  }

  void _selectTab(int index) {
    if (_tabIndex == index && (index != 1 || _browserCreated)) return;
    index == 1 ? _browserCtrl.resume() : _browserCtrl.pauseMedia();
    setState(() {
      _tabIndex = index;
      if (index == 1) _browserCreated = true;
    });
  }

  Future<void> _onBackPressed() async {
    final bool wentBack = await _browserCtrl.goBackIfPossible();
    if (wentBack || !mounted || _tabIndex != 1) return;
    _selectTab(0);
  }

  void _openPage(String url) {
    _closeOptions();
    _pageVideos.setPageUrl(url);
    _pageVideos.awaitPage();
    _selectTab(1);
    _browserCtrl.openPage(url);
    _showMessage('Scanning page for videos...');
    _pasteScanTimeout = Timer(const Duration(seconds: 25), () {
      _pasteScanTimeout = null;
      _pageVideos.onScanTimeout();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: const Text(
            'No videos here yet. Play the video, then look again.',
          ),
          action: SnackBarAction(label: 'Dismiss', onPressed: () {}),
        ),
      );
    });
  }

  void _cancelPasteScanTimeout() {
    _pasteScanTimeout?.cancel();
    _pasteScanTimeout = null;
  }

  /// Shows [message] at once. A snack bar with a button stays until it is
  /// answered, so whatever is on screen is removed instead of waited for; a
  /// Retry offer comes back after the message.
  void _showMessage(String message) {
    ScaffoldMessenger.of(context)
      ..clearSnackBars()
      ..removeCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
    _retryOffers.toList().forEach(_showOffer);
  }

  void _showWithRetry(String message, DownloadJob? job) {
    if (job == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(message)),
      );
      return;
    }
    final _RetryOffer offer = _RetryOffer(message, job);
    _retryOffers.add(offer);
    _showOffer(offer);
  }

  void _showOffer(_RetryOffer offer) {
    // A new object for each showing, so that the end of an earlier one does
    // not forget the offer.
    final _RetryOffer shown = _RetryOffer(offer.message, offer.job);
    _retryOffers[_retryOffers.indexOf(offer)] = shown;
    ScaffoldMessenger.of(context)
        .showSnackBar(
          SnackBar(
            content: Text(shown.message),
            action: SnackBarAction(
              label: 'Retry',
              onPressed: () => unawaited(_downloads.enqueue(shown.job)),
            ),
          ),
        )
        .closed
        .then((SnackBarClosedReason reason) {
          if (reason != SnackBarClosedReason.remove) {
            _retryOffers.remove(shown);
          }
        });
  }

  void _downloadAgain(DownloadRecord record) {
    final String? pageUrl = record.pageUrl;
    if (pageUrl != null && pageUrl.isNotEmpty) {
      _openLink(pageUrl);
      return;
    }
    final DownloadJob? job = record.job;
    switch (job) {
      // A saved row always has its job; a link row is never missing.
      case null:
        break;
      // A new id: the old one belongs to the saved row, which stays listed.
      case DirectDownloadJob():
        unawaited(_downloads.startDownload(job.request));
      case MediaDownloadJob():
        _openLink(job.pageUrl);
    }
  }

  // ---------------------------------------------------------------------------
  // Video picker bottom-sheet
  // ---------------------------------------------------------------------------

  void _showCandidates() {
    if (_pageVideos.isEmpty) return;
    // On Videos the list holds the link that was handed to the app, so it is
    // checked like that link. Browser videos just download.
    final bool fromOpenedLink = _tabIndex == 0;
    final int generation = _linkGeneration;
    unawaited(
      showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
        ),
        builder: (BuildContext sheetContext) {
          return SafeArea(
            child: DraggableScrollableSheet(
              initialChildSize: 0.5,
              minChildSize: 0.3,
              maxChildSize: 0.9,
              expand: false,
              builder: (BuildContext ctx, ScrollController scrollCtrl) {
                // Take a snapshot of candidates at sheet-open time, then
                // partition into immediately downloadable vs still resolving
                // (opaque blob URLs / placeholders awaiting resolution).
                final List<DownloadRequest> candidates = _pageVideos.offered;
                final List<DownloadRequest> downloadable = candidates
                    .where(
                      (DownloadRequest req) =>
                          !req.needsResolve && req.kind != VideoKind.blob,
                    )
                    .toList();
                final List<DownloadRequest> resolving = candidates
                    .where(
                      (DownloadRequest req) =>
                          req.needsResolve || req.kind == VideoKind.blob,
                    )
                    .toList();
                // Actionable items first, resolving placeholders last.
                final List<DownloadRequest> ordered = <DownloadRequest>[
                  ...downloadable,
                  ...resolving,
                ];
                final bool allResolving =
                    candidates.isNotEmpty && downloadable.isEmpty;
                final String headerText = allResolving
                    ? 'Looking for video…'
                    : 'Videos found (${candidates.length})';

                return Column(
                  children: <Widget>[
                    // Handle bar
                    Padding(
                      padding: const EdgeInsets.only(top: 10, bottom: 4),
                      child: Container(
                        width: 36,
                        height: 4,
                        decoration: BoxDecoration(
                          color: Theme.of(sheetContext)
                              .colorScheme
                              .outlineVariant,
                          borderRadius: BorderRadius.circular(2),
                        ),
                      ),
                    ),
                    // Header row
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 4, 8, 4),
                      child: Row(
                        children: <Widget>[
                          Expanded(
                            child: Text(
                              headerText,
                              style: Theme.of(sheetContext)
                                  .textTheme
                                  .titleSmall,
                            ),
                          ),
                          IconButton(
                            icon: const Icon(Icons.close),
                            onPressed: () => Navigator.of(sheetContext).pop(),
                          ),
                        ],
                      ),
                    ),
                    // Candidate list
                    Expanded(
                      child: ListView.builder(
                        controller: scrollCtrl,
                        padding: const EdgeInsets.only(bottom: 16),
                        itemCount: ordered.length,
                        itemBuilder: (BuildContext _, int index) {
                          final DownloadRequest req = ordered[index];
                          final bool isResolving = req.needsResolve ||
                              req.kind == VideoKind.blob;
                          if (isResolving) {
                            return VideoPickerTile(
                              request: req,
                              onDownload: () {},
                              enabled: false,
                              subtitleOverride: 'Resolving stream…',
                            );
                          }
                          return VideoPickerTile(
                            request: req,
                            onDownload: () {
                              Navigator.of(sheetContext).pop();
                              void download() => unawaited(
                                _downloads.startDownload(
                                  req,
                                  pageUrl: _pageVideos.pageUrlFor(req.url),
                                ),
                              );
                              if (!fromOpenedLink) {
                                download();
                                return;
                              }
                              unawaited(
                                _downloadUnlessExisting(
                                  generation: generation,
                                  videoKey: VideoUrlMatcher.normalizeForDedup(
                                    req.url,
                                  ),
                                  option: null,
                                  title: req.title ?? req.suggestedFileName,
                                  download: download,
                                ),
                              );
                            },
                          );
                        },
                      ),
                    ),
                  ],
                );
              },
            ),
          );
        },
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // Build
  // ---------------------------------------------------------------------------

  /// Leaves Settings and whatever is over it, which would hide a shared link.
  void _closeSettings() {
    if (!_settingsOpen) return;
    _closeOptions();
    Navigator.of(context).popUntil((Route<dynamic> route) => route.isFirst);
  }

  Future<void> _openSettings() async {
    _settingsOpen = true;
    await Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (_) => SettingsScreen(
          settingsStore: widget.settingsStore,
          engineUpdater: widget.engineUpdater,
          appUpdate: _appUpdate,
          unfinishedFiles: widget.unfinishedFiles,
          browserData: widget.browserData,
          notificationSettings: widget.notificationSettings,
          onThemeChanged: widget.onThemeChanged,
          onBrowserDataCleared: _browserCtrl.refreshRecentSites,
          onMessage: _showMessage,
          isDownloadRunning: () => _downloads.current != null,
        ),
      ),
    );
    _settingsOpen = false;
  }

  @override
  Widget build(BuildContext context) {
    final LinkNotice? notice = _linkNotice;
    final Widget? noticeBanner = notice == null
        ? null
        : LinkNoticeBanner(
            notice: notice,
            onDismiss: () => setState(() => _linkNotice = null),
          );
    // Videos of a page belong to Browser; an opened video link is offered on
    // Videos too, where it was pasted. There it has a place of its own, so it
    // covers no video.
    final bool offersLinkOnVideos = _tabIndex == 0 && _pageVideos.hasOpenedLink;
    final Widget downloadFab = AnimatedDownloadFab(
      visible: _pageVideos.isNotEmpty && (_tabIndex == 1 || offersLinkOnVideos),
      count: _tabIndex == 1 ? _pageVideos.suggested.length : _pageVideos.count,
      onPressed: _showCandidates,
    );
    final Widget downloadBar = DownloadBar(controller: _downloads);
    return PopScope(
      canPop: _tabIndex == 0,
      onPopInvokedWithResult: (bool didPop, Object? _) {
        if (!didPop) unawaited(_onBackPressed());
      },
      child: Scaffold(
        body: SafeArea(
          bottom: false,
          child: Column(
            children: <Widget>[
              MatineeTopBar(
                selectedIndex: _tabIndex,
                onSelect: _selectTab,
                onSettings: () => unawaited(_openSettings()),
              ),
              Expanded(
                child: IndexedStack(
                  index: _tabIndex,
                  children: <Widget>[
                    VideosTab(
                      noticeBanner: _tabIndex == 0 ? noticeBanner : null,
                      appUpdate: _appUpdate,
                      downloads: _downloads,
                      linkCards: _linkCards,
                      store: widget.downloadStore,
                      savedFiles: widget.savedFiles,
                      onDownloadAgain: _downloadAgain,
                      onMessage: _showMessage,
                    ),
                    if (_browserCreated)
                      BrowserTab(
                        controller: _browserCtrl,
                        detector: widget.detector,
                        onReportUrl: _reportUrl,
                        onBeforeLoad: _pageVideos.startPageNavigation,
                        onAddressSubmitted: (_) => _leaveLink(),
                        onPageStarted: () =>
                            setState(_pageVideos.onPageStarted),
                        onFragmentNavigation: _pageVideos.onFragmentNavigation,
                        onPlayersChecked: _onPlayersChecked,
                        onPageUrlChanged: _pageVideos.setPageUrl,
                        noticeBanner: _tabIndex == 1 ? noticeBanner : null,
                        recentSites: widget.recentSites,
                      )
                    else
                      const SizedBox.shrink(),
                  ],
                ),
              ),
            ],
          ),
        ),
        floatingActionButton: offersLinkOnVideos ? null : downloadFab,
        bottomNavigationBar: SafeArea(
          top: false,
          child: Padding(
            padding: EdgeInsets.only(
              bottom: MediaQuery.viewInsetsOf(context).bottom,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                if (offersLinkOnVideos)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                    child: Align(
                      alignment: AlignmentDirectional.centerEnd,
                      heightFactor: 1,
                      child: downloadFab,
                    ),
                  ),
                if (_tabIndex == 1) downloadBar,
                Visibility(
                  visible: _tabIndex == 0,
                  // Keeps a half-typed link while the Browser tab is open.
                  maintainState: true,
                  child: LinkInputBar(
                    onSubmitted: _openLink,
                    readClipboard: widget.readClipboard,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
