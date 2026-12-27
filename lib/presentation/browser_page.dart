import 'dart:async';
import 'dart:convert';

import 'package:downloader/domain/browser_user_agent.dart';
import 'package:downloader/domain/detect_video_use_case.dart';
import 'package:downloader/domain/download_job.dart';
import 'package:downloader/domain/download_request.dart';
import 'package:downloader/domain/download_snapshot.dart';
import 'package:downloader/domain/i_download_queue.dart';
import 'package:downloader/domain/i_engine_updater.dart';
import 'package:downloader/domain/i_file_downloader.dart';
import 'package:downloader/domain/i_media_extractor.dart';
import 'package:downloader/domain/i_receive_share_gateway.dart';
import 'package:downloader/domain/i_video_detector.dart';
import 'package:downloader/domain/media_info.dart';
import 'package:downloader/domain/video_url_matcher.dart';
import 'package:downloader/presentation/widgets/address_bar.dart';
import 'package:downloader/presentation/widgets/animated_download_fab.dart';
import 'package:downloader/presentation/widgets/download_progress_bar.dart';
import 'package:downloader/presentation/widgets/downloader_settings_sheet.dart';
import 'package:downloader/presentation/widgets/link_notice_banner.dart';
import 'package:downloader/presentation/widgets/manual_url_dialog.dart';
import 'package:downloader/presentation/widgets/media_options_sheet.dart';
import 'package:downloader/presentation/widgets/video_picker_tile.dart';
import 'package:flutter/material.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';

export 'package:downloader/domain/browser_user_agent.dart';

/// Returns the `m.facebook.com` equivalent of a `www.facebook.com` URL.
///
/// The mobile host is served with fewer bot checks and renders better in a
/// WebView. Returns null for non-Facebook URLs or unparsable input.
String? facebookMobileFallback(String url) {
  try {
    final Uri uri = Uri.parse(url.trim());
    if (uri.host.toLowerCase() == 'www.facebook.com') {
      return uri.replace(host: 'm.facebook.com').toString();
    }
    return null;
  } catch (_) {
    return null;
  }
}

/// Single-screen in-app browser with best-effort video detection + download.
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
    this.engineUpdater,
    this.mediaExtractor,
  });

  /// Abstraction for detecting video candidates from web events.
  final IVideoDetector detector;

  /// Domain use case filtering genuine downloadable videos.
  final DetectVideoUseCase detectUseCase;

  /// Runs downloads, which continue when this page is closed.
  final IDownloadQueue downloadQueue;

  /// Gateway that surfaces URLs shared into the app from external apps.
  final IReceiveShareGateway receiveShareGateway;

  /// Reports and updates yt-dlp; null hides the downloader settings.
  final IEngineUpdater? engineUpdater;

  /// Reads the video behind a shared or pasted page link.
  ///
  /// Null opens such links in the browser straight away, which is also what
  /// happens when it finds nothing.
  final IMediaExtractor? mediaExtractor;

  @override
  State<BrowserPage> createState() => _BrowserPageState();
}

class _BrowserPageState extends State<BrowserPage> {
  InAppWebViewController? _webCtrl;
  final TextEditingController _urlCtrl =
      TextEditingController(text: 'https://www.google.com');

  /// URL requested before the WebView existed, opened once it is created.
  ///
  /// A share that launches the app arrives before the native view is ready.
  String? _pendingUrl;

  /// Every video seen so far, keyed by [_candidateKey].
  ///
  /// The detector reports each URL once, so entries outlive the page they were
  /// found on; [_candidateOrder] decides which ones are currently offered.
  final Map<String, DownloadRequest> _candidateMap = {};

  /// Keys of the videos currently offered, in detection order.
  final List<String> _candidateOrder = [];

  /// Keys of every URL the page on screen has reported.
  final Set<String> _pageKeys = <String>{};

  /// Keys left over from before the last opened link, which are not offered
  /// unless the new page reports them itself.
  final Set<String> _staleKeys = <String>{};

  /// Whether an opened page link has yet to replace the page on screen.
  bool _awaitingPage = false;

  /// Direct video link the user opened last, until it proves to be a video or
  /// something else is loaded.
  String? _openedVideoLink;

  /// Keys of every address the WebView opened as a page.
  final Set<String> _openedKeys = <String>{};

  /// Keys of opened addresses named like a video whose content is unknown.
  ///
  /// Not offered until the server or the page itself shows they are videos.
  final Set<String> _unprovenKeys = <String>{};

  /// Keys of links named like a video that turned out to be web pages.
  final Set<String> _webPageKeys = <String>{};

  /// Intent fallbacks opened since a page last loaded.
  final Set<String> _followedFallbacks = <String>{};

  StreamSubscription<DownloadRequest>? _detectSub;
  StreamSubscription<String>? _shareSub;
  double _pageProgress = 0;

  /// Last main-frame load failure, shown as a retry banner.
  ///
  /// Covers blocked responses (e.g. Facebook rejecting the default WebView
  /// UA) and HTTP errors. Cleared when a new navigation starts.
  String? _pageError;

  /// State of the last opened page link, shown as a banner.
  LinkNotice? _linkNotice;

  /// Counts opened links, so answers about an earlier one are ignored.
  int _linkCount = 0;

  /// Whether the qualities of a link are on screen.
  bool _optionsOpen = false;

  /// The download shown in the progress bar, if one is running.
  DownloadSnapshot? _download;

  /// Jobs started from this page, so a failed one can be retried.
  final Map<String, DownloadJob> _jobs = <String, DownloadJob>{};
  StreamSubscription<DownloadSnapshot>? _downloadSub;
  Timer? _scanTimer;
  Timer? _pasteScanTimeout;
  bool _canGoBack = false;
  bool _canGoForward = false;

  @override
  void initState() {
    super.initState();

    // Subscribe to detected videos (initial emission + enrichment re-emissions).
    _detectSub = widget.detectUseCase.videos.listen(_onVideoDetected);

    // Subscribe to URLs shared from external apps (YouTube, browsers, etc.).
    _shareSub =
        widget.receiveShareGateway.incomingUrls.listen(_onSharedUrlReceived);

    _downloadSub =
        widget.downloadQueue.snapshots.listen(_onDownloadChanged);
    unawaited(_offerInterrupted());
  }

  @override
  void dispose() {
    _detectSub?.cancel();
    _detectSub = null;
    _shareSub?.cancel();
    _shareSub = null;
    _downloadSub?.cancel();
    _downloadSub = null;
    _scanTimer?.cancel();
    _scanTimer = null;
    _pasteScanTimeout?.cancel();
    _pasteScanTimeout = null;
    _urlCtrl.dispose();
    super.dispose();
  }

  // ---------------------------------------------------------------------------
  // Event handlers
  // ---------------------------------------------------------------------------

  void _onVideoDetected(DownloadRequest req) {
    if (!mounted) return;
    final String key = _candidateKey(req.url);
    if (VideoUrlMatcher.isWebPageContentType(req.contentType)) {
      if (key == _openedVideoLink) {
        _openAsWebPage(req.url);
        return;
      }
      if (_openedKeys.contains(key)) {
        _webPageKeys.add(key);
        setState(() => _candidateOrder.remove(key));
      }
    }
    final bool isProven = req.contentType != null &&
        !VideoUrlMatcher.isWebPageContentType(req.contentType) &&
        _unprovenKeys.remove(key);
    final bool isNew = !_candidateMap.containsKey(key);
    // If not new, the map value is updated in-place so the bottom-sheet
    // picks up the enriched data on next open/rebuild.
    setState(() => _candidateMap[key] = req);
    if (isNew || isProven) _offerCandidate(key);
  }

  static String _candidateKey(String url) =>
      VideoUrlMatcher.normalizeForDedup(url);

  /// Offers the known video [key], ending any pending "not found" countdown.
  void _offerCandidate(String key) {
    if (_staleKeys.contains(key) ||
        _webPageKeys.contains(key) ||
        _unprovenKeys.contains(key)) {
      return;
    }
    _awaitingPage = false;
    _pasteScanTimeout?.cancel();
    _pasteScanTimeout = null;
    if (_candidateOrder.contains(key)) return;
    setState(() => _candidateOrder.add(key));
  }

  /// Forwards a URL observed in the page to the detector.
  ///
  /// The detector stays silent about URLs it already reported, so a known
  /// video seen again (revisited page, re-shared link) is re-offered here.
  /// Until an opened link's page appears, only its own [isMainFrame] request
  /// counts; everything else still comes from the page being left.
  void _reportUrl(
    String url, {
    required String source,
    bool isMainFrame = false,
    Map<String, String>? headers,
    String? title,
    String? qualityLabel,
    bool isGenericTitle = false,
  }) {
    final String key = _candidateKey(url);
    final bool isFirstReport = _pageKeys.add(key);
    if (_awaitingPage && !isMainFrame) {
      _staleKeys.add(key);
    } else if (isFirstReport || isMainFrame) {
      _staleKeys.remove(key);
    }
    if (isMainFrame) {
      _openedKeys.add(key);
      final String? type = _candidateMap[key]?.contentType;
      if (type == null || VideoUrlMatcher.isWebPageContentType(type)) {
        _unprovenKeys.add(key);
      }
    } else {
      _unprovenKeys.remove(key);
    }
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
    final String key = _candidateKey(url);
    if (_candidateMap.containsKey(key)) _offerCandidate(key);
  }

  void _onSharedUrlReceived(String url) {
    if (!mounted) return;
    _openLink(url);
  }

  /// Opens a link handed to the app (shared or pasted).
  ///
  /// Direct media links are offered for download straight away. Page links are
  /// read by [BrowserPage.mediaExtractor]; without a result they are opened in
  /// the WebView and scanned for videos with a 25s timeout. A link
  /// only named like a video (file-sharing pages do this) is opened as a page
  /// once the server answers with one.
  void _openLink(String url) {
    _leaveLink();
    // Videos of the previous page are not what the user just asked for.
    setState(_candidateOrder.clear);
    _staleKeys.addAll(_pageKeys);
    _awaitingPage = false;
    _followedFallbacks.clear();
    _pasteScanTimeout?.cancel();
    _pasteScanTimeout = null;
    final String key = _candidateKey(url);
    if (_looksDownloadable(url) && !_webPageKeys.contains(key)) {
      _openedVideoLink = key;
      _staleKeys.remove(key);
      _unprovenKeys.remove(key);
      widget.detector.addManualUrl(url);
      _reofferIfKnown(url);
      _showMessage('Video link ready — tap the download button');
      return;
    }
    final IMediaExtractor? extractor = widget.mediaExtractor;
    if (extractor == null) {
      _openPage(url);
    } else {
      unawaited(_extract(extractor, url));
    }
  }

  /// Forgets the link opened last, along with anything shown about it.
  void _leaveLink() {
    _linkCount++;
    widget.mediaExtractor?.cancel();
    if (_optionsOpen) Navigator.of(context).pop();
    if (_linkNotice != null) setState(() => _linkNotice = null);
  }

  /// Reads the videos behind [url] and offers their qualities.
  Future<void> _extract(IMediaExtractor extractor, String url) async {
    final int link = _linkCount;
    setState(
      () => _linkNotice = LinkNotice(
        'Getting video details…',
        isBusy: true,
        actionLabel: 'Open in browser',
        onAction: () {
          _leaveLink();
          _openPage(url);
        },
      ),
    );
    try {
      final List<MediaInfo> videos = await extractor.extract(url);
      if (!mounted || link != _linkCount) return;
      setState(() => _linkNotice = null);
      unawaited(_showOptions(videos));
    } catch (e) {
      if (!mounted || link != _linkCount) return;
      _onExtractionFailed(
        url,
        e is MediaExtractionException ? e.failure : MediaFailure.unknown,
      );
    }
  }

  /// Explains [failure] and leaves [url] to the browser where that may help.
  void _onExtractionFailed(String url, MediaFailure failure) {
    final bool isHopeless = failure == MediaFailure.drmProtected ||
        failure == MediaFailure.liveStream ||
        failure == MediaFailure.cancelled;
    setState(
      () => _linkNotice = switch (failure) {
        MediaFailure.loginRequired =>
          const LinkNotice('This video needs you to sign in.'),
        MediaFailure.privateVideo => const LinkNotice(
          'This video is private. Only accounts that were given access can '
          'download it.',
        ),
        MediaFailure.drmProtected => const LinkNotice(
          "This video is DRM-protected and can't be downloaded.",
        ),
        MediaFailure.engineOutdated => _updateNotice(
          url,
          'yt-dlp could not read this page. Updating yt-dlp usually fixes it.',
        ),
        MediaFailure.liveStream => const LinkNotice(
          "Live streams can't be downloaded. Try again after the stream ends.",
        ),
        MediaFailure.noSpace =>
          const LinkNotice('Not enough free space on this phone.'),
        MediaFailure.network => LinkNotice(
          'No connection to the site. Check your internet and try again.',
          actionLabel: 'Retry',
          onAction: () => _openLink(url),
        ),
        MediaFailure.unsupported ||
        MediaFailure.unknown ||
        MediaFailure.cancelled => null,
      },
    );
    if (!isHopeless) _openPage(url);
  }

  LinkNotice _updateNotice(String url, String message) {
    final IEngineUpdater? updater = widget.engineUpdater;
    if (updater == null) return LinkNotice(message);
    return LinkNotice(
      message,
      actionLabel: 'Update',
      onAction: () => unawaited(_updateEngine(updater, url)),
    );
  }

  /// Updates the engine, then reads [url] again if that installed something.
  Future<void> _updateEngine(IEngineUpdater updater, String url) async {
    final int link = _linkCount;
    setState(
      () => _linkNotice = const LinkNotice('Updating yt-dlp…', isBusy: true),
    );
    LinkNotice? notice;
    try {
      if (await updater.update() == EngineUpdate.alreadyLatest) {
        notice = const LinkNotice('yt-dlp is up to date');
      }
    } on EngineBusyException {
      notice = _updateNotice(
        url,
        'Wait for the current download to finish, then update.',
      );
    } catch (_) {
      notice = _updateNotice(
        url,
        'Update failed. Check your internet and try again.',
      );
    }
    if (!mounted || link != _linkCount) return;
    if (notice == null) {
      _openLink(url);
    } else {
      setState(() => _linkNotice = notice);
    }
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
            _enqueue(
              MediaDownloadJob(
                id: _newJobId(),
                title: video.title,
                pageUrl: video.pageUrl,
                infoFilePath: video.infoFilePath,
                formatSelector: option.formatSelector,
                kind: option.kind,
              ),
            ),
          );
        },
      ),
    );
    _optionsOpen = false;
  }

  /// Opens [url], which was offered as a video, as the web page it really is.
  void _openAsWebPage(String url) {
    final String key = _candidateKey(url);
    _webPageKeys.add(key);
    setState(() => _candidateOrder.remove(key));
    _openPage(url);
  }

  void _openPage(String url) {
    _urlCtrl.text = url;
    _awaitingPage = true;
    _loadUrl(url);
    // Holds the next scan back until the old page is gone, and still scans
    // pages that never report a finished load.
    _restartScanTimer();
    _showMessage('Scanning page for videos...');
    _pasteScanTimeout = Timer(const Duration(seconds: 25), () {
      _pasteScanTimeout = null;
      _awaitingPage = false;
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: const Text('No downloadable video found'),
          action: SnackBarAction(label: 'Dismiss', onPressed: () {}),
        ),
      );
    });
  }

  void _showMessage(String message) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message)),
    );
  }

  // ---------------------------------------------------------------------------
  // Navigation helpers
  // ---------------------------------------------------------------------------

  String _normalizeInput(String raw) {
    final String input = raw.trim();
    if (input.isEmpty) return input;
    final String lower = input.toLowerCase();
    if (lower.startsWith('https://')) return input;
    // Android blocks cleartext pages for this app, so an http:// link can
    // only ever load over HTTPS.
    if (lower.startsWith('http://')) {
      return 'https://${input.substring('http://'.length)}';
    }
    return 'https://$input';
  }

  void _loadUrl(String value) {
    final String normalized = _normalizeInput(value);
    if (normalized.isEmpty) return;
    _openedVideoLink = null;
    if (_webCtrl == null) {
      _pendingUrl = normalized;
      return;
    }
    try {
      unawaited(
        _webCtrl?.loadUrl(urlRequest: URLRequest(url: WebUri(normalized)))
            ?? Future<void>.value(),
      );
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Invalid URL')),
      );
    }
  }

  /// Decides whether the WebView may follow [action].
  ///
  /// Sites redirect to app links (`intent://`, `fb://`, ...) to open their own
  /// app. The WebView cannot load those and would replace the page — and its
  /// video — with an error, so they are cancelled. After a server redirect
  /// there is no page to stay on, so the link's web fallback is opened — once,
  /// because a fallback may redirect straight back to the app link.
  NavigationActionPolicy _navigationPolicy(NavigationAction action) {
    final String url = action.request.url?.toString() ?? '';
    if (!VideoUrlMatcher.isAppDeepLink(url)) {
      return NavigationActionPolicy.ALLOW;
    }
    if (action.isForMainFrame && (action.isRedirect ?? false)) {
      final String? fallback = VideoUrlMatcher.intentFallbackUrl(url);
      if (fallback != null) {
        if (_followedFallbacks.add(fallback)) {
          _loadUrl(fallback);
        } else {
          setState(() => _pageError = 'This link only opens in its own app');
        }
      }
    }
    return NavigationActionPolicy.CANCEL;
  }

  void _onAddressSubmitted(String value) {
    _leaveLink();
    _followedFallbacks.clear();
    _loadUrl(value);
  }

  /// Handles a new page replacing the previous one.
  void _onPageStarted() {
    _awaitingPage = false;
    _pageKeys.clear();
    _followedFallbacks.clear();
    if (mounted && _pageError != null) setState(() => _pageError = null);
  }

  Future<void> _refreshNavState(InAppWebViewController controller) async {
    try {
      final bool back = await controller.canGoBack();
      final bool forward = await controller.canGoForward();
      if (!mounted) return;
      setState(() {
        _canGoBack = back;
        _canGoForward = forward;
      });
    } catch (_) {}
  }

  void _restartScanTimer() {
    _scanTimer?.cancel();
    _scanTimer = Timer.periodic(const Duration(seconds: 5), (_) {
      unawaited(_runDomScan());
    });
  }

  // ---------------------------------------------------------------------------
  // DOM scan — parses rich objects from videoScanJs
  // ---------------------------------------------------------------------------

  Future<void> _runDomScan() async {
    final InAppWebViewController? ctrl = _webCtrl;
    final String? script = widget.detector.pageScanScript;
    if (ctrl == null || script == null) return;
    try {
      final dynamic result = await ctrl.evaluateJavascript(source: script);
      final List<dynamic>? items = _parseJsonList(result);
      if (items == null) return;

      for (final dynamic item in items) {
        // The new JS returns objects; the old plain-string format is still
        // supported as a safe fallback.
        if (item is Map<dynamic, dynamic> || item is Map<String, dynamic>) {
          final Map<dynamic, dynamic> obj = item as Map<dynamic, dynamic>;
          final String url = (obj['url'] ?? '').toString();
          if (url.isEmpty || url == 'null') continue;
          final String rawTitle = (obj['title'] ?? '').toString().trim();
          final String rawQl = (obj['ql'] ?? '').toString().trim();
          final String tSrc = (obj['tSrc'] ?? 'doc').toString();
          final bool isGeneric =
              tSrc != 'video-attr' && tSrc != 'anchor';
          _reportUrl(
            url,
            source: 'dom-scan',
            title: rawTitle.isEmpty ? null : rawTitle,
            qualityLabel: rawQl.isEmpty ? null : rawQl,
            isGenericTitle: isGeneric,
          );
        } else {
          // Legacy fallback: plain URL string.
          final String u = item.toString();
          if (u.isEmpty || u == 'null') continue;
          _reportUrl(u, source: 'dom-scan');
        }
      }
    } catch (_) {}
  }

  List<dynamic>? _parseJsonList(dynamic result) {
    try {
      if (result == null) return null;
      if (result is List) return result;
      if (result is String && result.isNotEmpty) {
        final dynamic decoded = jsonDecode(result);
        if (decoded is List) return decoded;
      }
      return null;
    } catch (_) {
      return null;
    }
  }

  // ---------------------------------------------------------------------------
  // Manual paste
  // ---------------------------------------------------------------------------

  Future<void> _onManualPaste() async {
    final String? pasted = await ManualUrlDialog.show(
      context,
      validator: VideoUrlMatcher.isPageUrl,
      errorMessage: 'Enter a valid http(s) link',
    );
    if (pasted == null) return;
    final String url = pasted.trim();
    if (url.isEmpty) return;
    if (!mounted) return;
    _openLink(url);
  }

  /// Best-effort downloadable check with a local [Uri] fallback so this
  /// file compiles regardless of A2 landing order.
  ///
  /// TODO: simplify once A2 lands (keep direct
  /// `VideoUrlMatcher.looksDownloadable(url)` call only).
  static bool _looksDownloadable(String url) {
    try {
      return VideoUrlMatcher.looksDownloadable(url);
    } catch (_) {
      final Uri? uri = Uri.tryParse(url.trim());
      if (uri == null) return false;
      final String path = uri.path.toLowerCase();
      return path.endsWith('.mp4') || path.endsWith('.webm');
    }
  }

  // ---------------------------------------------------------------------------
  // Video picker bottom-sheet
  // ---------------------------------------------------------------------------

  void _showCandidates() {
    if (_candidateOrder.isEmpty) return;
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
              builder:
                  (BuildContext ctx, ScrollController scrollCtrl) {
                // Take a snapshot of candidates at sheet-open time, then
                // partition into immediately downloadable vs still resolving
                // (opaque blob URLs / placeholders awaiting resolution).
                final List<DownloadRequest> candidates = _candidateOrder
                    .map((url) => _candidateMap[url])
                    .whereType<DownloadRequest>()
                    .toList();
                final List<DownloadRequest> downloadable = candidates
                    .where((DownloadRequest req) =>
                        !req.needsResolve && req.kind != VideoKind.blob)
                    .toList();
                final List<DownloadRequest> resolving = candidates
                    .where((DownloadRequest req) =>
                        req.needsResolve || req.kind == VideoKind.blob)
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
                            onPressed: () =>
                                Navigator.of(sheetContext).pop(),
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
                          final bool isResolving =
                              req.needsResolve ||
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
                              unawaited(_startDownload(req));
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
  // Download
  // ---------------------------------------------------------------------------

  Future<void> _startDownload(DownloadRequest req) async {
    if (req.kind == VideoKind.hls && mounted) {
      _showMessage('Downloading stream…');
    }
    await _enqueue(DirectDownloadJob(id: _newJobId(), request: req));
  }

  static String _newJobId() =>
      DateTime.now().microsecondsSinceEpoch.toString();

  Future<void> _enqueue(DownloadJob job) async {
    _jobs[job.id] = job;
    // Shown at once; the service takes a moment to start.
    if (_download == null) {
      setState(
        () => _download = DownloadSnapshot(
          jobId: job.id,
          name: job.displayName,
          phase: DownloadPhase.downloading,
        ),
      );
    }
    try {
      await widget.downloadQueue.enqueue(job);
    } catch (e) {
      if (!mounted) return;
      if (_download?.jobId == job.id) setState(() => _download = null);
      _showDownloadFailure(e is StateError ? e.message : e, job);
    }
  }

  /// Offers downloads that ended with the app or the phone itself.
  Future<void> _offerInterrupted() async {
    try {
      final List<DownloadJob> jobs =
          await widget.downloadQueue.takeInterrupted();
      if (!mounted) return;
      for (final DownloadJob job in jobs) {
        _showWithRetry('${job.displayName} did not finish', job);
      }
    } catch (_) {}
  }

  void _onDownloadChanged(DownloadSnapshot snapshot) {
    if (!mounted) return;
    if (!snapshot.phase.isFinal) {
      setState(() => _download = snapshot);
      return;
    }
    if (_download?.jobId == snapshot.jobId) {
      setState(() => _download = null);
    }
    final DownloadJob? job = _jobs.remove(snapshot.jobId);
    switch (snapshot.phase) {
      case DownloadPhase.done:
        _showMessage('Saved: ${snapshot.message}');
      case DownloadPhase.failed:
        if (job is DirectDownloadJob &&
            snapshot.message == kWebPageInsteadOfVideo) {
          final String key = _candidateKey(job.request.url);
          // The background probe may already have opened the page.
          if (_webPageKeys.contains(key)) return;
          if (key == _openedVideoLink) {
            _openAsWebPage(job.request.url);
            return;
          }
        }
        _showDownloadFailure(snapshot.message, job);
      default:
        break;
    }
  }

  void _showDownloadFailure(Object? reason, DownloadJob? job) =>
      _showWithRetry('Download failed: $reason', job);

  void _showWithRetry(String message, DownloadJob? job) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(message),
        action: job == null
            ? null
            : SnackBarAction(
                label: 'Retry',
                onPressed: () => unawaited(_enqueue(job)),
              ),
      ),
    );
  }

  void _cancelDownload() {
    final DownloadSnapshot? download = _download;
    if (download == null) return;
    unawaited(widget.downloadQueue.cancel(download.jobId));
  }

  /// Banner shown when the main frame fails to load (blocked response,
  /// HTTP error, no connectivity).
  ///
  /// Offers Retry plus, for Facebook links, a switch to the mobile host
  /// which is served with fewer bot checks.
  Widget _buildPageErrorBanner() {
    final String? fallback = facebookMobileFallback(_urlCtrl.text);
    return Container(
      width: double.infinity,
      color: Theme.of(context).colorScheme.errorContainer,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
      child: Row(
        children: <Widget>[
          Expanded(
            child: Text(
              _pageError ?? 'Page failed to load',
              style: Theme.of(context).textTheme.bodySmall,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          TextButton(
            onPressed: () =>
                unawaited(_webCtrl?.reload() ?? Future<void>.value()),
            child: const Text('Retry'),
          ),
          if (fallback != null)
            TextButton(
              onPressed: () => _loadUrl(fallback),
              child: const Text('Mobile site'),
            ),
        ],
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
    return Scaffold(
      body: SafeArea(
        child: Column(
          children: <Widget>[
            AddressBar(
              controller: _urlCtrl,
              onBack: () => unawaited(_webCtrl?.goBack() ?? Future<void>.value()),
              onForward: () => unawaited(_webCtrl?.goForward() ?? Future<void>.value()),
              onReload: () => unawaited(_webCtrl?.reload() ?? Future<void>.value()),
              onSubmitted: _onAddressSubmitted,
              canGoBack: _canGoBack,
              canGoForward: _canGoForward,
              onSettings: updater == null
                  ? null
                  : () => unawaited(
                      DownloaderSettingsSheet.show(context, updater: updater),
                    ),
            ),
            if (_pageProgress < 1)
              LinearProgressIndicator(value: _pageProgress),
            if (notice != null)
              LinkNoticeBanner(
                notice: notice,
                onDismiss: () => setState(() => _linkNotice = null),
              ),
            if (_pageError != null) _buildPageErrorBanner(),
            Expanded(
              child: InAppWebView(
                initialUrlRequest:
                    URLRequest(url: WebUri('https://www.google.com')),
                initialSettings: InAppWebViewSettings(
                  useShouldInterceptRequest: true,
                  useOnLoadResource: true,
                  useShouldInterceptAjaxRequest: true,
                  useShouldInterceptFetchRequest: true,
                  allowsInlineMediaPlayback: true,
                  mediaPlaybackRequiresUserGesture: false,
                  javaScriptEnabled: true,
                  domStorageEnabled: true,
                  // Sites with bot checks (e.g. Facebook) block the default
                  // WebView UA; send stock Chrome-mobile instead. Third-party
                  // cookies keep logged-in sessions working. No cleartext is
                  // allowed — HTTPS-only is unchanged.
                  userAgent: kChromeMobileUserAgent,
                  thirdPartyCookiesEnabled: true,
                  useWideViewPort: true,
                  loadWithOverviewMode: true,
                  databaseEnabled: true,
                  cacheEnabled: true,
                ),
                onWebViewCreated: (controller) {
                  _webCtrl = controller;
                  try {
                    controller.addJavaScriptHandler(
                      handlerName: 'videoHit',
                      callback: (args) {
                        try {
                          if (args.isNotEmpty) {
                            final String url = args[0].toString();
                            if (url.isNotEmpty && url != 'null') {
                              _reportUrl(url, source: 'js');
                            }
                          }
                        } catch (_) {}
                        return null;
                      },
                    );
                  } catch (_) {}
                  final String? pending = _pendingUrl;
                  if (pending != null) {
                    _pendingUrl = null;
                    _loadUrl(pending);
                  }
                },
                onLoadStart: (controller, url) => _onPageStarted(),
                onUpdateVisitedHistory: (controller, url, isReload) {
                  if (url != null) {
                    _urlCtrl.text = url.toString();
                  }
                  // A link into the page already shown (`#part`) loads nothing.
                  if (url != null && url.hasFragment) _awaitingPage = false;
                  unawaited(_refreshNavState(controller));
                },
                shouldOverrideUrlLoading:
                    (controller, navigationAction) async {
                  return _navigationPolicy(navigationAction);
                },
                shouldInterceptRequest: (controller, request) async {
                  try {
                    final String url = request.url.toString();
                    if (url.isNotEmpty && url != 'null') {
                      final bool isMainFrame = request.isForMainFrame ?? false;
                      _reportUrl(
                        url,
                        source: isMainFrame ? 'main-frame' : 'intercept',
                        headers: request.headers,
                        isMainFrame: isMainFrame,
                      );
                    }
                  } catch (_) {}
                  return null;
                },
                onLoadResource: (controller, resource) {
                  try {
                    final String? url = resource.url?.toString();
                    if (url == null || url.isEmpty || url == 'null') return;
                    _reportUrl(url, source: 'resource');
                  } catch (_) {}
                },
                onProgressChanged: (controller, progress) {
                  if (!mounted) return;
                  setState(() => _pageProgress = progress / 100);
                },
                onReceivedError: (controller, request, error) {
                  try {
                    if ((request.isForMainFrame ?? false) && mounted) {
                      setState(() {
                        _pageError =
                            'Page failed to load (${error.description})';
                      });
                    }
                  } catch (_) {}
                },
                onReceivedHttpError: (controller, request, errorResponse) {
                  try {
                    if ((request.isForMainFrame ?? false) && mounted) {
                      final int? status = errorResponse.statusCode;
                      if (status != null && status >= 400) {
                        setState(() {
                          _pageError = 'Page failed to load (HTTP $status)';
                        });
                      }
                    }
                  } catch (_) {}
                },
                onLoadStop: (controller, url) async {
                  try {
                    final String? currentUrl =
                        (await controller.getUrl())?.toString();
                    if (url != null && currentUrl == url.toString()) {
                      final String? hookScript =
                          widget.detector.networkHookScript;
                      if (hookScript != null) {
                        await controller.evaluateJavascript(
                            source: hookScript);
                      }
                      _restartScanTimer();
                    }
                  } catch (_) {}
                },
              ),
            ),
            DownloadProgressBar(
              download: _download,
              onCancel: _cancelDownload,
            ),
          ],
        ),
      ),
      floatingActionButton: Column(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          FloatingActionButton.small(
            heroTag: 'manualUrl',
            onPressed: () => unawaited(_onManualPaste()),
            tooltip: 'Paste video URL',
            child: const Icon(Icons.attach_file),
          ),
          const SizedBox(height: 12),
          AnimatedDownloadFab(
            visible: _candidateOrder.isNotEmpty,
            count: _candidateOrder.length,
            onPressed: _showCandidates,
          ),
        ],
      ),
    );
  }
}
