import 'dart:async';
import 'dart:collection';
import 'dart:convert';

import 'package:downloader/domain/browser_user_agent.dart';
import 'package:downloader/domain/i_recent_sites.dart';
import 'package:downloader/domain/i_video_detector.dart';
import 'package:downloader/domain/video_url_matcher.dart';
import 'package:downloader/presentation/browser/browser_start_page.dart';
import 'package:downloader/presentation/browser/page_videos.dart';
import 'package:downloader/presentation/browser/video_buttons_js.dart';
import 'package:downloader/presentation/widgets/address_bar.dart';
import 'package:flutter/material.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';

/// JavaScript that pauses playing media elements without closing the page.
const String kPauseMediaJs = '''
(function() {
  function pauseIn(doc) {
    try {
      doc.querySelectorAll('video, audio').forEach(function(el) {
        el.pause();
      });
      doc.querySelectorAll('iframe').forEach(function(frame) {
        try {
          if (frame.contentDocument) pauseIn(frame.contentDocument);
        } catch (_) {}
      });
    } catch (_) {}
  }
  pauseIn(document);
})();
''';

/// JavaScript that keeps media from starting while the page is hidden.
///
/// Runs in every frame before its page does. Pausing the WebView hides the page
/// and stops what already plays, but not what a page starts after that, such as
/// one still loading when the user leaves.
const String kNoHiddenPlayJs = '''
(function() {
  var play = HTMLMediaElement.prototype.play;
  HTMLMediaElement.prototype.play = function() {
    if (document.hidden) {
      return Promise.reject(
        new DOMException('The page is hidden.', 'NotAllowedError')
      );
    }
    return play.apply(this, arguments);
  };
  // Media with the autoplay attribute starts without calling play().
  document.addEventListener('play', function(event) {
    if (document.hidden) event.target.pause();
  }, true);
})();
''';

/// JavaScript that lists the players on screen, for [PagePlayer].
///
/// Runs about once a second, so it only looks at players. Returns a JSON array
/// of `{urls, playing, area, fraction}`. A frame with a player is listed without
/// addresses, because nothing tells which video it shows.
const String kPagePlayersJs = r'''
(function(){try{
var w=window.innerWidth,h=window.innerHeight,out=[];
function add(el,urlsOf,playing){
  var r=el.getBoundingClientRect();
  var vw=Math.min(r.right,w)-Math.max(r.left,0);
  var vh=Math.min(r.bottom,h)-Math.max(r.top,0);
  if(!(vw>0&&vh>0))return;
  if(getComputedStyle(el).visibility==='hidden')return;
  out.push({urls:urlsOf(el),playing:playing,area:vw*vh,fraction:vw*vh/(r.width*r.height)});
}
function videoUrls(v){
  if(v.currentSrc||v.src)return [v.currentSrc||v.src];
  var ss=v.querySelectorAll('source'),urls=[];
  for(var i=0;i<ss.length;i++){if(ss[i].src)urls.push(ss[i].src);}
  return urls;
}
function noUrls(){return [];}
function hasPlayer(f){
  try{var d=f.contentDocument;if(d)return !!d.querySelector('video');}catch(e){}
  return !!f.allowFullscreen||/fullscreen|autoplay/.test(f.getAttribute('allow')||'');
}
var vs=document.querySelectorAll('video');
for(var i=0;i<vs.length;i++)add(vs[i],videoUrls,!vs[i].paused&&!vs[i].ended);
var fs=document.querySelectorAll('iframe');
for(var j=0;j<fs.length;j++){if(hasPlayer(fs[j]))add(fs[j],noUrls,false);}
return JSON.stringify(out);
}catch(e){return '[]';}})();
''';

/// Callback used by [BrowserTab] to report URLs seen in the active page.
typedef ReportUrlCallback = void Function(
  String url, {
  required String source,
  bool isMainFrame,
  Map<String, String>? headers,
  String? title,
  String? qualityLabel,
  bool isGenericTitle,
});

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

/// Handle allowing a parent widget to drive [BrowserTab] navigation.
class BrowserTabController {
  _BrowserTabState? _state;
  String? _pendingPageUrl;

  /// Whether the user is on another tab.
  bool _isPaused = false;

  void _attach(_BrowserTabState state) {
    _state = state;
    final String? pending = _pendingPageUrl;
    if (pending != null) {
      _pendingPageUrl = null;
      state._openPage(pending);
    }
  }

  void _detach(_BrowserTabState state) {
    if (_state == state) _state = null;
  }

  /// Opens [url] in the WebView, updates the address bar, and restarts periodic
  /// DOM scans.
  void openPage(String url) {
    final _BrowserTabState? state = _state;
    if (state == null) {
      _pendingPageUrl = url;
      return;
    }
    state._openPage(url);
  }

  /// Clears remembered intent fallbacks so redirects can be tried again.
  void clearFallbacks() {
    _state?._followedFallbacks.clear();
  }

  /// Reloads recent sites after browser data was cleared elsewhere.
  void refreshRecentSites() {
    unawaited(_state?._loadRecentSites());
  }

  /// Stops whatever plays in the WebView without closing the page, until
  /// [resume] is called.
  void pauseMedia() {
    _isPaused = true;
    unawaited(_state?._pauseWebView());
  }

  /// Lets the page play again after [pauseMedia].
  void resume() {
    if (!_isPaused) return;
    _isPaused = false;
    unawaited(_state?._resumeWebView());
  }

  /// Looks again at which players are on screen.
  ///
  /// Gives up waiting for a busy page after a moment.
  Future<void> checkPlayers() async {
    await _state?._checkPlayers().timeout(
      const Duration(milliseconds: 400),
      onTimeout: () {},
    );
  }

  /// Sends a state update to the in-page video buttons script.
  void updateVideoButton(Map<String, dynamic> message) {
    final InAppWebViewController? ctrl = _state?._webCtrl;
    if (ctrl == null) return;
    try {
      final String payload = jsonEncode(message);
      unawaited(
        ctrl
            .evaluateJavascript(
              source:
                  'window.__matineeVideoButtons && '
                  'window.__matineeVideoButtons.update($payload);',
            )
            .catchError((_) => null),
      );
    } catch (_) {}
  }

  /// Navigates back in the WebView history when possible.
  ///
  /// Returns true when the browser moved to a previous page, false otherwise.
  Future<bool> goBackIfPossible() async {
    final InAppWebViewController? ctrl = _state?._webCtrl;
    if (ctrl == null) return false;
    try {
      if (await ctrl.canGoBack()) {
        await ctrl.goBack();
        return true;
      }
    } catch (_) {}
    return false;
  }
}

/// Address bar, progress bar, error banner, start page, and WebView.
class BrowserTab extends StatefulWidget {
  /// Creates the browser tab.
  const BrowserTab({
    super.key,
    required this.controller,
    required this.detector,
    required this.onReportUrl,
    required this.onBeforeLoad,
    required this.onAddressSubmitted,
    required this.onPageStarted,
    required this.onFragmentNavigation,
    required this.onPlayersChecked,
    this.onVideoButtonMessage,
    this.videoButtonToken,
    this.onPageUrlChanged,
    this.noticeBanner,
    this.recentSites,
  });

  /// Controller used by the parent to open pages and reset fallback state.
  final BrowserTabController controller;

  /// Video detector supplying injected network hook and DOM scan scripts.
  final IVideoDetector detector;

  /// Called for every URL observed by interception, resources, JS, or DOM scan.
  final ReportUrlCallback onReportUrl;

  /// Called right before navigating the WebView to a URL.
  final VoidCallback onBeforeLoad;

  /// Called when the user submits an address in the address bar.
  final ValueChanged<String> onAddressSubmitted;

  /// Called when a new page starts loading in the WebView.
  final VoidCallback onPageStarted;

  /// Called when visited history updates with a fragment (`#part`) URL.
  final VoidCallback onFragmentNavigation;

  /// Called about once a second with the players the page shows.
  final ValueChanged<List<PagePlayer>> onPlayersChecked;

  /// Called when the in-page video button script posts a message.
  final ValueChanged<List<dynamic>>? onVideoButtonMessage;

  /// Returns the current page's security token for injected video buttons.
  final String? Function()? videoButtonToken;

  /// Called when the WebView moves to a new page URL.
  final ValueChanged<String>? onPageUrlChanged;

  /// Optional banner rendered under the address bar and load progress bar.
  final Widget? noticeBanner;

  /// Persistent recent sites store shown on the start page.
  final IRecentSites? recentSites;

  @override
  State<BrowserTab> createState() => _BrowserTabState();
}

class _BrowserTabState extends State<BrowserTab> {
  InAppWebViewController? _webCtrl;
  final TextEditingController _urlCtrl = TextEditingController();

  /// URL requested before the WebView existed, opened once it is created.
  ///
  /// A share that launches the app arrives before the native view is ready.
  String? _pendingUrl;

  /// Intent fallbacks opened since a page last loaded.
  final Set<String> _followedFallbacks = <String>{};

  double _pageProgress = 1;

  /// Whether the Matinee start page is shown over the WebView.
  bool _showingStartPage = true;

  /// Recent sites loaded from [BrowserTab.recentSites], newest first, or null
  /// until they are read.
  List<RecentSite>? _recentSites;

  /// Whether the page being opened failed; decided anew for every page.
  ///
  /// [_pageError] cannot tell: the server's answer may arrive just before the
  /// page starts, which clears it.
  bool _loadFailed = false;

  /// Last main-frame load failure, shown as a retry banner.
  ///
  /// Covers blocked responses (e.g. Facebook rejecting the default WebView
  /// UA) and HTTP errors. Cleared when a new navigation starts.
  String? _pageError;

  Timer? _scanTimer;

  /// Runs [_checkPlayers] while the page can be seen.
  Timer? _playersTimer;

  /// Counts pages, so that an answer of an earlier one is not used.
  int _pageGeneration = 0;

  /// Page generation for which video buttons and theme were already configured.
  int _videoButtonsPageGeneration = -1;

  bool _canGoBack = false;
  bool _canGoForward = false;

  @override
  void initState() {
    super.initState();
    widget.controller._attach(this);
    unawaited(_loadRecentSites());
  }

  @override
  void didUpdateWidget(BrowserTab oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller._detach(this);
      widget.controller._attach(this);
    }
    if (oldWidget.recentSites != widget.recentSites) {
      unawaited(_loadRecentSites());
    }
  }

  @override
  void dispose() {
    widget.controller._detach(this);
    _scanTimer?.cancel();
    _scanTimer = null;
    _playersTimer?.cancel();
    _playersTimer = null;
    _urlCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadRecentSites() async {
    final IRecentSites? store = widget.recentSites;
    List<RecentSite> loaded = _recentSites ?? const <RecentSite>[];
    try {
      if (store != null) loaded = await store.list();
    } catch (_) {}
    if (mounted) setState(() => _recentSites = loaded);
  }

  /// Pauses the page's media, and the WebView itself.
  ///
  /// The script cannot reach players of other sites inside the page, nor sound
  /// that is not part of the page. Pausing the WebView covers those, and
  /// [kNoHiddenPlayJs] what would start later.
  Future<void> _pauseWebView() async {
    final InAppWebViewController? ctrl = _webCtrl;
    if (ctrl == null) return;
    try {
      unawaited(
        ctrl.evaluateJavascript(source: kPauseMediaJs).catchError((_) => null),
      );
      await ctrl.pause();
    } catch (_) {}
  }

  Future<void> _resumeWebView() async {
    try {
      await _webCtrl?.resume();
    } catch (_) {}
  }

  Future<void> _recordSite(
    InAppWebViewController controller,
    String url,
  ) async {
    final IRecentSites? store = widget.recentSites;
    if (store == null || VideoUrlMatcher.isGoogleSearchUrl(url)) return;
    final String? host = VideoUrlMatcher.siteHostFromUrl(url);
    if (host == null || host.isEmpty) return;
    String title = host;
    try {
      final String? pageTitle = (await controller.getTitle())?.trim();
      if (pageTitle != null && pageTitle.isNotEmpty) {
        title = pageTitle;
      }
      // The title may already be that of the next site. Within a site, pages
      // often change their own address right after loading.
      final String? shownUrl = (await controller.getUrl())?.toString();
      if (shownUrl == null ||
          VideoUrlMatcher.siteHostFromUrl(shownUrl) != host) {
        return;
      }
    } catch (_) {}
    try {
      await store.record(
        RecentSite(
          host: host,
          url: url.trim(),
          title: title,
          lastVisitedAtMs: DateTime.now().millisecondsSinceEpoch,
        ),
      );
      await _loadRecentSites();
    } catch (_) {}
  }

  void _hideStartPage() {
    if (!_showingStartPage || !mounted) return;
    setState(() => _showingStartPage = false);
  }

  // ---------------------------------------------------------------------------
  // Navigation helpers
  // ---------------------------------------------------------------------------

  void _openPage(String url) {
    _urlCtrl.text = url;
    _hideStartPage();
    _loadUrl(url);
    // Holds the next scan back until the old page is gone, and still scans
    // pages that never report a finished load.
    _restartScanTimer();
  }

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
    _loadFailed = false;
    widget.onBeforeLoad();
    if (_webCtrl == null) {
      _pendingUrl = normalized;
      return;
    }
    try {
      unawaited(
        _webCtrl?.loadUrl(urlRequest: URLRequest(url: WebUri(normalized))) ??
            Future<void>.value(),
      );
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('Invalid URL')));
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
      if (action.isForMainFrame) _loadFailed = false;
      return NavigationActionPolicy.ALLOW;
    }
    if (action.isForMainFrame && (action.isRedirect ?? false)) {
      final String? fallback = VideoUrlMatcher.intentFallbackUrl(url);
      if (fallback != null) {
        if (_followedFallbacks.add(fallback)) {
          _loadUrl(fallback);
        } else {
          setState(() => _pageError = 'This link only opens in its own app.');
        }
      }
    }
    return NavigationActionPolicy.CANCEL;
  }

  void _onAddressSubmitted(String value) {
    final String? destination = VideoUrlMatcher.browserDestinationFromInput(
      value,
    );
    if (destination == null) return;
    _openFromBrowser(destination);
  }

  /// Opens an address the user chose here: typed, or a recent site.
  void _openFromBrowser(String url) {
    widget.onAddressSubmitted(url);
    _followedFallbacks.clear();
    _urlCtrl.text = url;
    _hideStartPage();
    _loadUrl(url);
    _restartScanTimer();
  }

  /// Handles a new page at [url] replacing the previous one.
  void _onPageStarted(String? url) {
    if (!mounted) return;
    _pageGeneration++;
    widget.onPageStarted();
    _followedFallbacks.clear();
    if (url != null && VideoUrlMatcher.isPageUrl(url)) {
      _hideStartPage();
      _restartScanTimer();
    }
    // The answer to this page's own request can arrive before it starts.
    if (_pageError != null && !_loadFailed) setState(() => _pageError = null);
  }

  /// Offers to load the page again.
  void _onPageFailed() {
    if (!mounted) return;
    _loadFailed = true;
    setState(() => _pageError = 'This page didn’t load.');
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

  void _startPlayersTimer() {
    _playersTimer?.cancel();
    _playersTimer = Timer.periodic(const Duration(milliseconds: 800), (_) {
      final AppLifecycleState? app = WidgetsBinding.instance.lifecycleState;
      final bool isAppVisible =
          app == null ||
          app == AppLifecycleState.resumed ||
          app == AppLifecycleState.inactive;
      if (isAppVisible && !widget.controller._isPaused) {
        unawaited(_checkPlayers());
      }
    });
  }

  /// Reports the players on screen, unless the page is replaced meanwhile.
  Future<void> _checkPlayers() async {
    final InAppWebViewController? ctrl = _webCtrl;
    if (ctrl == null || _showingStartPage) return;
    final int generation = _pageGeneration;
    try {
      final List<dynamic>? items = _parseJsonList(
        await ctrl.evaluateJavascript(source: kPagePlayersJs),
      );
      if (items == null || !mounted || generation != _pageGeneration) return;
      widget.onPlayersChecked(<PagePlayer>[
        for (final dynamic item in items)
          if (item is Map<dynamic, dynamic>)
            PagePlayer(
              urls: (item['urls'] as List<dynamic>).cast<String>(),
              visibleArea: (item['area'] as num).toDouble(),
              visibleFraction: (item['fraction'] as num).toDouble(),
              isPlaying: item['playing'] == true,
            ),
      ]);
    } catch (_) {}
  }

  // ---------------------------------------------------------------------------
  // DOM scan — parses rich objects from videoScanJs
  // ---------------------------------------------------------------------------

  Future<void> _ensureVideoButtonsInjected(
    InAppWebViewController controller, {
    required int generation,
    required Map<String, String>? theme,
  }) async {
    if (!mounted || generation != _pageGeneration) return;
    final bool isFirstInjection = _videoButtonsPageGeneration != generation;
    final String? token = widget.videoButtonToken?.call();
    if (isFirstInjection &&
        widget.videoButtonToken != null &&
        (token == null || token.isEmpty)) {
      return;
    }
    final String wrapped =
        '(function(__mvbToken){\n$kVideoButtonsJs\n})'
        '(${jsonEncode(token ?? '')});';
    await controller.evaluateJavascript(source: wrapped);
    if (!mounted || generation != _pageGeneration) return;
    if (isFirstInjection) {
      _videoButtonsPageGeneration = generation;
      if (theme != null) {
        await controller.evaluateJavascript(
          source:
              'window.__matineeVideoButtons && '
              'window.__matineeVideoButtons.configure('
              '${jsonEncode(theme)});',
        );
      }
    }
  }

  Future<void> _runDomScan() async {
    final InAppWebViewController? ctrl = _webCtrl;
    final String? script = widget.detector.pageScanScript;
    if (ctrl == null) return;
    final int generation = _pageGeneration;
    final Map<String, String>? theme = mounted ? _videoButtonTheme() : null;
    if (!_showingStartPage) {
      try {
        await _ensureVideoButtonsInjected(
          ctrl,
          generation: generation,
          theme: theme,
        );
      } catch (_) {}
    }
    if (script == null) return;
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
          final bool isGeneric = tSrc != 'video-attr' && tSrc != 'anchor';
          widget.onReportUrl(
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
          widget.onReportUrl(u, source: 'dom-scan');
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
              _pageError ?? 'This page didn’t load.',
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

  static String _hexColor(Color color) =>
      '#${(color.toARGB32() & 0x00FFFFFF).toRadixString(16).padLeft(6, '0')}';

  static String _cssColor(Color color) {
    final int argb = color.toARGB32();
    final int alpha = (argb >> 24) & 0xFF;
    if (alpha >= 255) return _hexColor(color);
    final int r = (argb >> 16) & 0xFF;
    final int g = (argb >> 8) & 0xFF;
    final int b = argb & 0xFF;
    final String a = (alpha / 255).toStringAsFixed(2);
    return 'rgba($r,$g,$b,$a)';
  }

  Map<String, String> _videoButtonTheme() {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    return <String, String>{
      'accent': _hexColor(scheme.primary),
      'onAccent': _hexColor(scheme.onPrimary),
      'surface': _hexColor(scheme.surfaceContainer),
      'text': _hexColor(scheme.onSurface),
      'secondaryText': _hexColor(scheme.onSurfaceVariant),
      'border': _cssColor(scheme.outlineVariant),
    };
  }

  @override
  Widget build(BuildContext context) {
    final Widget? noticeBanner = widget.noticeBanner;
    return Column(
      children: <Widget>[
        AddressBar(
          controller: _urlCtrl,
          onBack: () => unawaited(_webCtrl?.goBack() ?? Future<void>.value()),
          onForward: () =>
              unawaited(_webCtrl?.goForward() ?? Future<void>.value()),
          onReload: () => unawaited(_webCtrl?.reload() ?? Future<void>.value()),
          onSubmitted: _onAddressSubmitted,
          canGoBack: _canGoBack,
          canGoForward: _canGoForward,
          showNavigation: !_showingStartPage,
        ),
        if (_pageProgress < 1) LinearProgressIndicator(value: _pageProgress),
        ?noticeBanner,
        if (_pageError != null) _buildPageErrorBanner(),
        Expanded(
          child: Stack(
            fit: StackFit.expand,
            children: <Widget>[
              InAppWebView(
                initialUserScripts: UnmodifiableListView<UserScript>(
                  <UserScript>[
                    UserScript(
                      source: kNoHiddenPlayJs,
                      injectionTime: UserScriptInjectionTime.AT_DOCUMENT_START,
                      forMainFrameOnly: false,
                    ),
                  ],
                ),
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
                  _startPlayersTimer();
                  try {
                    controller.addJavaScriptHandler(
                      handlerName: 'videoHit',
                      callback: (args) {
                        try {
                          if (args.isNotEmpty) {
                            final String url = args[0].toString();
                            if (url.isNotEmpty && url != 'null') {
                              widget.onReportUrl(url, source: 'js');
                            }
                          }
                        } catch (_) {}
                        return null;
                      },
                    );
                    controller.addJavaScriptHandler(
                      handlerName: 'videoButton',
                      callback: (args) {
                        widget.onVideoButtonMessage?.call(args);
                        return null;
                      },
                    );
                  } catch (_) {}
                  final String? pending = _pendingUrl;
                  if (pending != null) {
                    _pendingUrl = null;
                    _loadUrl(pending);
                  }
                  if (widget.controller._isPaused) unawaited(_pauseWebView());
                },
                onLoadStart: (controller, url) {
                  _onPageStarted(url?.toString());
                  if (url != null) {
                    widget.onPageUrlChanged?.call(url.toString());
                  }
                },
                onUpdateVisitedHistory: (controller, url, isReload) {
                  if (url != null) {
                    final String pageUrl = url.toString();
                    _urlCtrl.text = pageUrl;
                    widget.onPageUrlChanged?.call(pageUrl);
                  }
                  // A link into the page already shown (`#part`) loads nothing.
                  if (url != null && url.hasFragment) {
                    widget.onFragmentNavigation();
                  }
                  unawaited(_refreshNavState(controller));
                },
                shouldOverrideUrlLoading: (controller, navigationAction) async {
                  return _navigationPolicy(navigationAction);
                },
                shouldInterceptRequest: (controller, request) async {
                  try {
                    final String url = request.url.toString();
                    if (url.isNotEmpty && url != 'null') {
                      final bool isMainFrame = request.isForMainFrame ?? false;
                      widget.onReportUrl(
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
                    widget.onReportUrl(url, source: 'resource');
                  } catch (_) {}
                },
                onProgressChanged: (controller, progress) {
                  if (!mounted) return;
                  setState(() => _pageProgress = progress / 100);
                },
                onReceivedError: (controller, request, error) {
                  try {
                    if (request.isForMainFrame ?? false) _onPageFailed();
                  } catch (_) {}
                },
                onReceivedHttpError: (controller, request, errorResponse) {
                  try {
                    final int? status = errorResponse.statusCode;
                    if ((request.isForMainFrame ?? false) &&
                        status != null &&
                        status >= 400) {
                      _onPageFailed();
                    }
                  } catch (_) {}
                },
                onLoadStop: (controller, url) async {
                  final bool failed = _loadFailed;
                  _loadFailed = false;
                  if (widget.controller._isPaused) unawaited(_pauseWebView());
                  final int generation = _pageGeneration;
                  final Map<String, String>? theme = mounted
                      ? _videoButtonTheme()
                      : null;
                  try {
                    final String? loadedUrl = url?.toString();
                    final String? currentUrl = (await controller.getUrl())
                        ?.toString();
                    if (!mounted || generation != _pageGeneration) return;
                    if (loadedUrl != null && currentUrl == loadedUrl) {
                      final String? hookScript =
                          widget.detector.networkHookScript;
                      if (hookScript != null) {
                        await controller.evaluateJavascript(source: hookScript);
                      }
                      _restartScanTimer();
                      if (!failed) unawaited(_recordSite(controller, loadedUrl));
                    }
                    if (!failed && !_showingStartPage) {
                      await _ensureVideoButtonsInjected(
                        controller,
                        generation: generation,
                        theme: theme,
                      );
                    }
                  } catch (_) {}
                },
              ),
              if (_showingStartPage)
                BrowserStartPage(
                  sites: _recentSites,
                  onOpenSite: _openFromBrowser,
                ),
            ],
          ),
        ),
      ],
    );
  }
}
