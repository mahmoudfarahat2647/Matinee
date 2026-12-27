import 'package:flutter_inappwebview/flutter_inappwebview.dart';

import 'package:downloader/domain/browser_user_agent.dart';

/// Bridges WebView session state (cookies, referer) into plain HTTP headers
/// so downloads issued outside the WebView keep working.
class WebViewCookieBridge {
  WebViewCookieBridge._();

  /// Builds `User-Agent` + `Cookie` + `Referer` headers for [url].
  ///
  /// Cookies and referer are omitted when unavailable. Pass
  /// `includeCookies: false` for requests the user did not ask for.
  static Future<Map<String, String>> buildHeaders(
    String url, {
    String? referer,
    bool includeCookies = true,
  }) async {
    try {
      final Map<String, String> headers = <String, String>{
        'User-Agent': kChromeMobileUserAgent,
      };
      final String cookies =
          includeCookies ? await getCookieHeader(url) : '';
      if (cookies.isNotEmpty) {
        headers['Cookie'] = cookies;
      }
      final String? ref = (referer != null && referer.isNotEmpty)
          ? referer
          : _defaultReferer(url);
      if (ref != null && ref.isNotEmpty) {
        headers['Referer'] = ref;
      }
      return headers;
    } catch (_) {
      return <String, String>{};
    }
  }

  /// Returns the `Cookie` header value (`name=value; ...`) for [url],
  /// or an empty string when unavailable.
  static Future<String> getCookieHeader(String url) async {
    try {
      final List<Cookie> cookies =
          await CookieManager.instance().getCookies(url: WebUri(url));
      return cookies.map((Cookie c) => '${c.name}=${c.value}').join('; ');
    } catch (_) {
      return '';
    }
  }

  /// Falls back to `scheme://host` when no explicit referer is given.
  static String? _defaultReferer(String url) {
    try {
      final WebUri uri = WebUri(url);
      final String host = uri.host;
      if (host.isEmpty) {
        return null;
      }
      final String scheme = uri.scheme.isEmpty ? 'https' : uri.scheme;
      return '$scheme://$host';
    } catch (_) {
      return null;
    }
  }
}
