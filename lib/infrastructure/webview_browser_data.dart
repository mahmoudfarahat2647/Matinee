import 'package:downloader/domain/i_browser_data.dart';
import 'package:downloader/domain/i_recent_sites.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';

/// Clears what the in-app browser keeps: recent sites, cookies and site data.
class WebViewBrowserData implements IBrowserData {
  /// Creates a clearer backed by [recentSites] and the WebView storage.
  WebViewBrowserData({
    required IRecentSites recentSites,
    Future<void> Function()? deleteCookies,
    Future<void> Function()? deleteSiteData,
  }) : _recentSites = recentSites,
       _deleteCookies = deleteCookies ?? _clearCookies,
       _deleteSiteData = deleteSiteData ?? _clearSiteData;

  final IRecentSites _recentSites;
  final Future<void> Function() _deleteCookies;
  final Future<void> Function() _deleteSiteData;

  @override
  Future<void> clear() async {
    try {
      await _recentSites.clear();
    } catch (_) {}
    try {
      await _deleteCookies();
    } catch (_) {}
    try {
      await _deleteSiteData();
    } catch (_) {}
  }

  static Future<void> _clearCookies() async {
    await CookieManager.instance().deleteAllCookies();
  }

  static Future<void> _clearSiteData() async {
    await WebStorageManager.instance().deleteAllData();
  }
}
