import 'dart:async';

import 'package:downloader/domain/detect_video_use_case.dart';
import 'package:downloader/domain/download_job.dart';
import 'package:downloader/domain/download_record.dart';
import 'package:downloader/domain/download_request.dart';
import 'package:downloader/domain/i_download_queue.dart';
import 'package:downloader/domain/i_download_store.dart';
import 'package:downloader/domain/i_engine_updater.dart';
import 'package:downloader/domain/i_media_extractor.dart';
import 'package:downloader/domain/i_receive_share_gateway.dart';
import 'package:downloader/domain/i_recent_sites.dart';
import 'package:downloader/domain/i_saved_files.dart';
import 'package:downloader/domain/i_video_detector.dart';
import 'package:downloader/domain/media_info.dart';
import 'package:downloader/domain/read_link_use_case.dart';
import 'package:downloader/domain/video_url_matcher.dart';
import 'package:downloader/presentation/browser/browser_tab.dart';
import 'package:downloader/presentation/browser/page_videos.dart';
import 'package:downloader/presentation/downloads/download_bar.dart';
import 'package:downloader/presentation/downloads/download_controller.dart';
import 'package:downloader/presentation/videos/link_cards_controller.dart';
import 'package:downloader/presentation/videos/videos_tab.dart';
import 'package:downloader/presentation/widgets/animated_download_fab.dart';
import 'package:downloader/presentation/widgets/downloader_settings_sheet.dart';
import 'package:downloader/presentation/widgets/link_input_bar.dart';
import 'package:downloader/presentation/widgets/link_notice_banner.dart';
import 'package:downloader/presentation/widgets/matinee_top_bar.dart';
import 'package:downloader/presentation/widgets/media_options_sheet.dart';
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
    this.engineUpdater,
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

  /// Reports and updates yt-dlp; null hides the downloader settings.
  final IEngineUpdater? engineUpdater;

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

class _BrowserPageState extends State<BrowserPage> {
  final BrowserTabController _browserCtrl = BrowserTabController();
  final PageVideos _pageVideos = PageVideos();

  late final DownloadController _downloads;
  late final LinkCardsController _linkCards;
  ReadLinkUseCase? _readLink;

  StreamSubscription<DownloadRequest>? _detectSub;
  StreamSubscription<String>? _shareSub;

  /// Active tab: `0` for Videos, `1` for Browser.
  int _tabIndex = 0;

  /// Whether the Browser tab (and its WebView) has been created yet.
  bool _browserCreated = false;

  /// State of the last opened page link, shown as a banner.
  LinkNotice? _linkNotice;

  /// Whether the qualities of a link are on screen.
  bool _optionsOpen = false;

  Timer? _pasteScanTimeout;

  /// Retry offers that were neither taken nor swiped away.
  final List<_RetryOffer> _retryOffers = <_RetryOffer>[];

  @override
  void initState() {
    super.initState();

    final IMediaExtractor? extractor = widget.mediaExtractor;
    if (extractor != null) {
      _readLink = ReadLinkUseCase(extractor);
    }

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
  void dispose() {
    _detectSub?.cancel();
    _detectSub = null;
    _shareSub?.cancel();
    _shareSub = null;
    _cancelPasteScanTimeout();
    _downloads.removeListener(_linkCards.onDownloadsChanged);
    _linkCards.dispose();
    _downloads.dispose();
    super.dispose();
  }

  // ---------------------------------------------------------------------------
  // Event handlers
  // ---------------------------------------------------------------------------

  void _onVideoDetected(DownloadRequest req) {
    if (!mounted) return;
    final PageVideoUpdate update = _pageVideos.onDetected(req);
    if (update.candidateOffered) _cancelPasteScanTimeout();
    if (update.changed) setState(() {});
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
    if (_pageVideos.count != offered) setState(() {});
  }

  void _onSharedUrlReceived(String url) {
    if (!mounted) return;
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
      widget.detector.addManualUrl(url);
      _reofferIfKnown(url);
      _showMessage('Video link ready — tap the download button');
      return;
    }
    unawaited(_linkCards.openPageLink(url));
  }

  /// Forgets the link opened last, along with anything shown about it.
  void _leaveLink() {
    _linkCards.cancelActiveRead();
    if (_optionsOpen) Navigator.of(context).pop();
    if (_linkNotice != null) setState(() => _linkNotice = null);
  }

  Future<void> _showOptions(List<MediaInfo> videos) async {
    _optionsOpen = true;
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (BuildContext sheetContext) => MediaOptionsSheet(
        videos: videos,
        onSelected: (MediaInfo video, MediaOption option) {
          Navigator.of(sheetContext).pop();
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
        },
      ),
    );
    _optionsOpen = false;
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
                              unawaited(
                                _downloads.startDownload(
                                  req,
                                  pageUrl: _pageVideos.pageUrlFor(req.url),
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

  @override
  Widget build(BuildContext context) {
    final IEngineUpdater? updater = widget.engineUpdater;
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
      count: _pageVideos.count,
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
                onSettings: updater == null
                    ? null
                    : () => unawaited(
                        DownloaderSettingsSheet.show(
                          context,
                          updater: updater,
                        ),
                      ),
              ),
              Expanded(
                child: IndexedStack(
                  index: _tabIndex,
                  children: <Widget>[
                    VideosTab(
                      noticeBanner: _tabIndex == 0 ? noticeBanner : null,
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
