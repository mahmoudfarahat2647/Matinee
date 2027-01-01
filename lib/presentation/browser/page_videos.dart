import 'package:downloader/domain/download_request.dart';
import 'package:downloader/domain/video_url_matcher.dart';

/// Result of handling a detected video candidate in [PageVideos.onDetected].
class PageVideoUpdate {
  /// Creates an update result.
  const PageVideoUpdate({
    this.changed = false,
    this.candidateOffered = false,
    this.openAsWebPageUrl,
  });

  /// Whether the offered list or stored metadata changed.
  final bool changed;

  /// Whether a candidate was allowed through to be offered (cancelling any
  /// pending "not found" countdown).
  final bool candidateOffered;

  /// Non-null when an opened direct video link proved to be a web page that
  /// should be loaded in the browser instead.
  final String? openAsWebPageUrl;
}

/// A video player the page shows, at least in part.
class PagePlayer {
  /// Creates a player.
  const PagePlayer({
    required this.urls,
    required this.visibleArea,
    required this.visibleFraction,
    this.isPlaying = false,
  });

  /// Addresses of its video, best first.
  ///
  /// Empty when unknown, as for a player in a frame of another site.
  final List<String> urls;

  /// Size of the part on screen, in square CSS pixels.
  final double visibleArea;

  /// Part of the player that is on screen, from 0 to 1.
  final double visibleFraction;

  /// Whether it plays right now.
  final bool isPlaying;
}

/// Tracks which detected videos belong to the page currently on screen.
///
/// Plain Dart with no Flutter or WebView dependencies so every edge case can be
/// tested directly.
class PageVideos {
  /// Every video seen so far, keyed by [keyFor].
  ///
  /// The detector reports each URL once, so entries outlive the page they were
  /// found on; [_candidateOrder] decides which ones are currently offered.
  final Map<String, DownloadRequest> _candidateMap =
      <String, DownloadRequest>{};

  /// Keys of the videos currently offered, in detection order.
  final List<String> _candidateOrder = <String>[];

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

  /// Key of the last address the WebView asked for as a page.
  String? _mainFrameKey;

  /// Keys of every address the WebView opened as a page.
  final Set<String> _openedKeys = <String>{};

  /// Keys of opened addresses named like a video whose content is unknown.
  ///
  /// Not offered until the server or the page itself shows they are videos.
  final Set<String> _unprovenKeys = <String>{};

  /// Keys of links named like a video that turned out to be web pages.
  final Set<String> _webPageKeys = <String>{};

  /// Address of the page currently open in the browser, when known.
  String? _currentPageUrl;

  /// Source page address remembered for each video key.
  final Map<String, String> _pageUrls = <String, String>{};

  /// Addresses of the player seen on screen last; null until there was one.
  List<String>? _playerUrls;

  /// Normalizes [url] to the de-duplication key used across all tracking sets.
  static String keyFor(String url) => VideoUrlMatcher.normalizeForDedup(url);

  /// Records [url] as the active browser page when it is an http(s) address.
  void setPageUrl(String url) {
    final String trimmed = url.trim();
    if (VideoUrlMatcher.isPageUrl(trimmed)) {
      _currentPageUrl = trimmed;
    }
  }

  /// Returns the page address where [url] was found, when known.
  String? pageUrlFor(String url) => _pageUrls[keyFor(url)];

  /// Snapshot of the videos currently offered, in detection order.
  List<DownloadRequest> get offered => _candidateOrder
      .map((String key) => _candidateMap[key])
      .whereType<DownloadRequest>()
      .toList(growable: false);

  /// Number of videos currently offered.
  int get count => _candidateOrder.length;

  /// Whether no videos are currently offered.
  bool get isEmpty => _candidateOrder.isEmpty;

  /// Whether at least one video is currently offered.
  bool get isNotEmpty => _candidateOrder.isNotEmpty;

  /// Whether the direct video link the user opened last is offered.
  bool get hasOpenedLink => _candidateOrder.contains(_openedVideoLink);

  /// The offered video that is on screen, or was last.
  ///
  /// Null while there was none yet, and when the address of the one on screen is
  /// not among the offered videos: then nothing tells which of them it is.
  DownloadRequest? get onScreen => _candidateMap[_onScreenKey];

  String? get _onScreenKey {
    for (final String url in _playerUrls ?? const <String>[]) {
      // A player may ask for a moment of the video (`#t=5`), which requests
      // leave out.
      for (final String address in <String>[url, url.split('#').first]) {
        final String key = keyFor(address);
        if (_candidateOrder.contains(key)) return key;
      }
    }
    return null;
  }

  /// What to offer first: the video on screen, or all when it is not known.
  List<DownloadRequest> get suggested {
    final DownloadRequest? video = onScreen;
    return video == null ? offered : <DownloadRequest>[video];
  }

  /// Everything known by now about the video of [req].
  DownloadRequest latest(DownloadRequest req) =>
      _candidateMap[keyFor(req.url)] ?? req;

  /// Takes over the [players] the page shows now.
  ///
  /// The last video stays while there is none to replace it, as between two
  /// videos of a feed. Returns whether [onScreen] is another video now.
  bool updatePlayers(List<PagePlayer> players) {
    if (_awaitingPage) return false;
    final PagePlayer? front = _frontPlayer(players);
    if (front == null) return false;
    final String? before = _onScreenKey;
    _playerUrls = front.urls;
    return _onScreenKey != before;
  }

  /// The playing player with the largest visible area; when none plays, the
  /// largest of those at least half visible.
  ///
  /// When an unknown player (such as a cross-origin frame, whose play state is
  /// unknown) is at least half visible and larger than the chosen player, it
  /// wins instead so a smaller preview never hides it.
  static PagePlayer? _frontPlayer(List<PagePlayer> players) {
    PagePlayer? front;
    PagePlayer? largestUnknown;
    for (final PagePlayer player in players) {
      if (!player.isPlaying && player.visibleFraction < 0.5) continue;
      if (player.urls.isEmpty &&
          (largestUnknown == null ||
              player.visibleArea > largestUnknown.visibleArea)) {
        largestUnknown = player;
      }
      if (front == null ||
          (player.isPlaying && !front.isPlaying) ||
          (player.isPlaying == front.isPlaying &&
              player.visibleArea > front.visibleArea)) {
        front = player;
      }
    }
    if (front != null &&
        largestUnknown != null &&
        largestUnknown.visibleArea > front.visibleArea) {
      return largestUnknown;
    }
    return front;
  }

  /// Drops offered videos from the previous page when a new link is opened.
  void beginLink() {
    _playerUrls = null;
    _candidateOrder.clear();
    _staleKeys.addAll(_pageKeys);
    _awaitingPage = false;
  }

  /// Marks [url] as a direct video link if it looks downloadable and has not
  /// previously turned out to be a web page.
  ///
  /// Returns true when the caller should submit [url] as a manual direct link.
  bool openDirectLink(String url) {
    final String key = keyFor(url);
    if (!VideoUrlMatcher.looksDownloadable(url) || _webPageKeys.contains(key)) {
      return false;
    }
    _openedVideoLink = key;
    _pageUrls[key] = url.trim();
    _staleKeys.remove(key);
    _unprovenKeys.remove(key);
    return true;
  }

  /// Clears any pending opened direct link when navigating to a page.
  void startPageNavigation() {
    _openedVideoLink = null;
  }

  /// Holds back non-main-frame reports from the old page until the new one
  /// begins loading.
  void awaitPage() {
    _awaitingPage = true;
  }

  /// Resets per-page tracking when a new page replaces the previous one.
  ///
  /// Its videos go too. The new page's own address stays, since that may be a
  /// video, and so does a direct link the user has yet to download.
  void onPageStarted() {
    _playerUrls = null;
    _awaitingPage = false;
    bool isKept(String key) => key == _mainFrameKey || key == _openedVideoLink;
    _staleKeys.addAll(_pageKeys.where((String key) => !isKept(key)));
    _candidateOrder.removeWhere((String key) => !isKept(key));
    _pageKeys.clear();
  }

  /// Ends the wait for a new page when navigation stays on the current page
  /// via a fragment (`#part`).
  void onFragmentNavigation() {
    _awaitingPage = false;
  }

  /// Ends the wait for a new page after the scan timeout fires.
  void onScanTimeout() {
    _awaitingPage = false;
  }

  /// Records that the page reported [url] before forwarding it to the detector.
  ///
  /// Until an opened link's page appears, only its own [isMainFrame] request
  /// counts; everything else still comes from the page being left.
  void recordUrl(String url, {bool isMainFrame = false}) {
    final String key = keyFor(url);
    final bool isFirstReport = _pageKeys.add(key);
    if (_awaitingPage && !isMainFrame) {
      _staleKeys.add(key);
    } else if (isFirstReport || isMainFrame) {
      _staleKeys.remove(key);
    }
    if (isMainFrame) {
      _mainFrameKey = key;
      _openedKeys.add(key);
      final String trimmed = url.trim();
      setPageUrl(trimmed);
      _pageUrls[key] = trimmed;
      final String? type = _candidateMap[key]?.contentType;
      if (type == null || VideoUrlMatcher.isWebPageContentType(type)) {
        _unprovenKeys.add(key);
      }
    } else {
      _unprovenKeys.remove(key);
      final String? pageUrl = _currentPageUrl;
      // A page that changes its address without a load keeps reporting the
      // videos it showed before.
      if (!_awaitingPage &&
          pageUrl != null &&
          (isFirstReport || !_pageUrls.containsKey(key))) {
        _pageUrls[key] = pageUrl;
      }
    }
  }

  /// Applies a detected or enriched [req] and reports what changed.
  PageVideoUpdate onDetected(DownloadRequest req) {
    final String key = keyFor(req.url);
    final bool isWebPage = VideoUrlMatcher.isWebPageContentType(
      req.contentType,
    );
    if (isWebPage) {
      if (key == _openedVideoLink) {
        markAsWebPage(req.url);
        return PageVideoUpdate(changed: true, openAsWebPageUrl: req.url);
      }
      if (_openedKeys.contains(key)) {
        _webPageKeys.add(key);
        final bool removed = _candidateOrder.remove(key);
        final bool isNew = !_candidateMap.containsKey(key);
        _candidateMap[key] = req;
        return PageVideoUpdate(changed: removed || isNew);
      }
    }
    final bool isProven =
        req.contentType != null && !isWebPage && _unprovenKeys.remove(key);
    final bool isNew = !_candidateMap.containsKey(key);
    // If not new, the map value is updated in-place so the bottom-sheet
    // picks up the enriched data on next open/rebuild.
    _candidateMap[key] = req;
    final bool offered = (isNew || isProven) && _offerCandidate(key);
    return PageVideoUpdate(changed: true, candidateOffered: offered);
  }

  /// Re-offers a previously known video when the page reports it again.
  ///
  /// Returns true when the video was allowed through to be offered.
  bool reofferIfKnown(String url) {
    final String key = keyFor(url);
    if (!_candidateMap.containsKey(key)) return false;
    return _offerCandidate(key);
  }

  /// Marks [url] as a web page and withdraws it from [offered].
  void markAsWebPage(String url) {
    final String key = keyFor(url);
    _webPageKeys.add(key);
    _candidateOrder.remove(key);
  }

  /// Whether [url] is already known to be a web page.
  bool isWebPage(String url) => _webPageKeys.contains(keyFor(url));

  /// Whether a failed direct download of [url] saying the server returned a
  /// web page should open [url] in the browser instead of reporting an error.
  bool shouldOpenFailedDirectDownloadAsWebPage(String url) {
    return !isWebPage(url) && keyFor(url) == _openedVideoLink;
  }

  /// Offers the known video [key] if it is not stale, unproven, or a web page.
  ///
  /// Returns true when allowed through, even if already present in
  /// [_candidateOrder], so callers cancel any pending "not found" countdown.
  bool _offerCandidate(String key) {
    if (_staleKeys.contains(key) ||
        _webPageKeys.contains(key) ||
        _unprovenKeys.contains(key)) {
      return false;
    }
    _awaitingPage = false;
    if (!_candidateOrder.contains(key)) {
      _candidateOrder.add(key);
    }
    return true;
  }
}
