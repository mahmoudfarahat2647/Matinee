/// Pure-Dart helpers for recognising downloadable video URLs.
///
/// All members are static. This class has no dependencies (no Flutter,
/// no infrastructure) so it can be unit-tested in isolation.
class VideoUrlMatcher {
  /// Private constructor to prevent instantiation.
  const VideoUrlMatcher._();

  /// Returns true only for `.mp4` / `.webm` URLs.
  ///
  /// Rules: trims input; rejects empty strings; parses with [Uri.parse];
  /// rejects `blob:`, `data:`, `javascript:`, `about:` and `file` schemes;
  /// inspects [Uri.path] only (before query/fragment), lowercasing only
  /// the path for the extension check. Strict: query strings such as
  /// `?file=video.mp4` do NOT count. Returns false on parse errors.
  static bool isVideoUrl(String url) {
    try {
      final String trimmed = url.trim();
      if (trimmed.isEmpty) return false;
      final Uri uri = Uri.parse(trimmed);
      final String scheme = uri.scheme.toLowerCase();
      if (scheme == 'blob' ||
          scheme == 'data' ||
          scheme == 'javascript' ||
          scheme == 'about' ||
          scheme == 'file') {
        return false;
      }
      final String path = uri.path.toLowerCase();
      return path.endsWith('.mp4') || path.endsWith('.webm');
    } catch (_) {
      return false;
    }
  }

  /// Returns true for `video/mp4`, `video/webm`, `video/quicktime`,
  /// `video/x-m4v`, `application/dash+xml` and every HLS content type
  /// accepted by [isHlsContentType].
  ///
  /// Strips parameters after `;`, trims whitespace and lowercases before
  /// comparing. Null input returns false. `text/html` and any other type
  /// return false.
  static bool isVideoContentType(String? contentType) {
    if (contentType == null) return false;
    final String mime = contentType.split(';').first.trim().toLowerCase();
    return mime == 'video/mp4' ||
        mime == 'video/webm' ||
        mime == 'video/quicktime' ||
        mime == 'video/x-m4v' ||
        mime == 'application/dash+xml' ||
        isHlsContentType(contentType);
  }

  /// Returns true for the HLS playlist content types: the registered
  /// `application/vnd.apple.mpegurl` plus the legacy `application/x-mpegURL`,
  /// `audio/mpegurl` and `audio/x-mpegurl`.
  ///
  /// Parameters after `;` are ignored and the comparison is
  /// case-insensitive. Null input returns false.
  static bool isHlsContentType(String? contentType) {
    if (contentType == null) return false;
    final String mime = contentType.split(';').first.trim().toLowerCase();
    return mime == 'application/vnd.apple.mpegurl' ||
        mime == 'application/x-mpegurl' ||
        mime == 'audio/mpegurl' ||
        mime == 'audio/x-mpegurl';
  }

  /// Returns true when [contentType] is a web page (`text/html`), i.e. a URL
  /// that is not the video its name promises.
  static bool isWebPageContentType(String? contentType) =>
      contentType != null &&
      contentType.split(';').first.trim().toLowerCase() == 'text/html';

  /// Normalizes [url] for de-duplication.
  ///
  /// Lowercases scheme and host only; preserves path, query and fragment
  /// exactly (including case). Preserves the port when present. If parsing
  /// fails, returns `url.trim()`.
  static String normalizeForDedup(String url) {
    final String trimmed = url.trim();
    try {
      final Uri uri = Uri.parse(trimmed);
      if (uri.host.isEmpty) return trimmed;
      final String scheme = uri.scheme.toLowerCase();
      final String host = uri.host.toLowerCase();
      final StringBuffer buffer = StringBuffer('$scheme://');
      if (uri.userInfo.isNotEmpty) {
        buffer.write('${uri.userInfo}@');
      }
      buffer.write(host);
      if (uri.hasPort) {
        buffer.write(':${uri.port}');
      }
      buffer.write(uri.path);
      if (uri.query.isNotEmpty) {
        buffer.write('?${uri.query}');
      }
      if (uri.fragment.isNotEmpty) {
        buffer.write('#${uri.fragment}');
      }
      return buffer.toString();
    } catch (_) {
      return trimmed;
    }
  }

  /// Suggests a filesystem-friendly file name for [url].
  ///
  /// Extracts the last path segment, URL-decodes it and strips any query.
  /// When the segment is empty or has no extension, generates
  /// `video_<epoch>.mp4`. Illegal characters (`\ / : * ? " < > |`) are
  /// replaced with `_`. Ensures the result ends with `.mp4` or `.webm`,
  /// appending `.mp4` otherwise.
  static String suggestFileName(String url) {
    String segment = '';
    try {
      final Uri uri = Uri.parse(url.trim());
      if (uri.pathSegments.isNotEmpty) {
        segment = Uri.decodeComponent(uri.pathSegments.last);
      }
    } catch (_) {
      segment = '';
    }
    segment = segment.split('?').first.split('#').first.trim();
    if (segment.isEmpty || !segment.contains('.')) {
      return 'video_${DateTime.now().millisecondsSinceEpoch}.mp4';
    }
    final String sanitized = segment.replaceAll(RegExp(r'[\\/:*?"<>|]'), '_');
    final String lower = sanitized.toLowerCase();
    // Preserve the real media container when the URL already carries one.
    if (lower.endsWith('.mp4') ||
        lower.endsWith('.webm') ||
        lower.endsWith('.mov') ||
        lower.endsWith('.m4v')) {
      return sanitized;
    }
    // A manifest is not the media itself: `stream.m3u8` → `stream.mp4`. The
    // HLS downloader later rewrites the extension to the real container
    // (`.ts` for MPEG-TS, `.mp4` for fMP4) via [alignFileNameWithContainer].
    for (final String manifest in <String>['.m3u8', '.mpd']) {
      if (lower.endsWith(manifest)) {
        final String base =
            sanitized.substring(0, sanitized.length - manifest.length);
        return base.isEmpty ? sanitized : '$base.mp4';
      }
    }
    return '$sanitized.mp4';
  }

  /// Rewrites [suggestedFileName]'s extension to match the container actually
  /// written to [tempPath].
  ///
  /// Used by the download flow: an HLS request may suggest `stream.mp4` while
  /// the fetched file is MPEG-TS (`…/vd_hls_123.ts`), so the persisted name
  /// must follow the temp file (`stream.ts`) instead of mislabelling the bytes.
  /// A manifest extension left in the name is stripped first
  /// (`stream.m3u8.mp4` → `stream.ts`). Returns [suggestedFileName] unchanged
  /// when [tempPath] has no extension.
  static String alignFileNameWithContainer(
    String suggestedFileName,
    String tempPath,
  ) {
    final String containerExt = _extensionOf(tempPath);
    if (containerExt.isEmpty) return suggestedFileName;
    final String trimmed = suggestedFileName.trim();
    String base = trimmed.isEmpty ? 'video' : _stripExtension(trimmed);
    final String lowerBase = base.toLowerCase();
    if (lowerBase.endsWith('.m3u8')) {
      base = base.substring(0, base.length - '.m3u8'.length);
    } else if (lowerBase.endsWith('.mpd')) {
      base = base.substring(0, base.length - '.mpd'.length);
    }
    if (base.isEmpty) base = 'video';
    return '$base.$containerExt';
  }

  /// Heuristic ad/tracker blocklist.
  ///
  /// Returns true when the lowercased full URL contains any of
  /// `doubleclick.net`, `googlesyndication.com`, `google-analytics.com`,
  /// `/pixel`, `tracking`, `beacon`, `.gif` or `1x1`. Used to reject ads.
  static bool isLikelyFalsePositive(String url) {
    final String lower = url.toLowerCase();
    const List<String> blocklist = <String>[
      'doubleclick.net',
      'googlesyndication.com',
      'google-analytics.com',
      '/pixel',
      'tracking',
      'beacon',
      '.gif',
      '1x1',
    ];
    for (final String token in blocklist) {
      if (lower.contains(token)) return true;
    }
    return false;
  }

  /// Returns true when [url] looks like a real downloadable video:
  /// [isSupportedMediaUrl] passes and [isLikelyFalsePositive] rejects it.
  ///
  /// When [contentType] is supplied, an extensionless URL (e.g. an fbcdn
  /// delivery link) still counts as supported if [isVideoContentType]
  /// accepts the content type.
  static bool looksDownloadable(String url, [String? contentType]) {
    return isSupportedMediaUrl(url, contentType) &&
        !isLikelyFalsePositive(url);
  }

  /// Returns true when it is worth issuing a background metadata probe
  /// (HTTP HEAD) for [url].
  ///
  /// True for anything [looksDownloadable] accepts, and — crucially — for
  /// extensionless `http`/`https` delivery URLs (`https://fbcdn.../v/12345`,
  /// `googlevideo` style endpoints) whose real content type is only
  /// discoverable from a HEAD response. False for ordinary page assets
  /// (`app.css`, `bundle.js`, `thumb.jpg`) and ad/tracker URLs, so a page load
  /// does not fan out into hundreds of HEAD requests.
  static bool shouldProbeMetadata(String url, [String? contentType]) {
    if (looksDownloadable(url, contentType)) return true;
    try {
      final String trimmed = url.trim();
      if (trimmed.isEmpty) return false;
      final Uri uri = Uri.parse(trimmed);
      final String scheme = uri.scheme.toLowerCase();
      if (scheme != 'http' && scheme != 'https') return false;
      if (isLikelyFalsePositive(url)) return false;
      // Only extensionless paths are worth probing: a known extension that is
      // not media (css/js/jpg/…) is definitively not a downloadable video.
      return _extensionOf(uri.path).isEmpty;
    } catch (_) {
      return false;
    }
  }

  /// Returns true only for `.m3u8` (HLS) URLs.
  ///
  /// Rules mirror [isVideoUrl]: trims input; rejects empty strings; parses
  /// with [Uri.parse]; rejects `blob:`, `data:`, `javascript:`, `about:`
  /// and `file` schemes; inspects [Uri.path] only (before query/fragment),
  /// lowercasing only the path for the extension check. Returns false on
  /// parse errors.
  static bool isHlsUrl(String url) {
    try {
      final String trimmed = url.trim();
      if (trimmed.isEmpty) return false;
      final Uri uri = Uri.parse(trimmed);
      final String scheme = uri.scheme.toLowerCase();
      if (scheme == 'blob' ||
          scheme == 'data' ||
          scheme == 'javascript' ||
          scheme == 'about' ||
          scheme == 'file') {
        return false;
      }
      final String path = uri.path.toLowerCase();
      return path.endsWith('.m3u8');
    } catch (_) {
      return false;
    }
  }

  /// Returns true only for `.mpd` (DASH) URLs.
  ///
  /// Rules mirror [isVideoUrl]: trims input; rejects empty strings; parses
  /// with [Uri.parse]; rejects `blob:`, `data:`, `javascript:`, `about:`
  /// and `file` schemes; inspects [Uri.path] only (before query/fragment),
  /// lowercasing only the path for the extension check. Returns false on
  /// parse errors.
  static bool isDashUrl(String url) {
    try {
      final String trimmed = url.trim();
      if (trimmed.isEmpty) return false;
      final Uri uri = Uri.parse(trimmed);
      final String scheme = uri.scheme.toLowerCase();
      if (scheme == 'blob' ||
          scheme == 'data' ||
          scheme == 'javascript' ||
          scheme == 'about' ||
          scheme == 'file') {
        return false;
      }
      final String path = uri.path.toLowerCase();
      return path.endsWith('.mpd');
    } catch (_) {
      return false;
    }
  }

  /// Returns true for any supported media URL.
  ///
  /// Accepts `.mp4`, `.webm`, `.mov`, `.m4v`, `.m3u8` and `.mpd` by path
  /// (same scheme/path rules as [isVideoUrl]), or — for extensionless
  /// delivery URLs — when the optional [contentType] is accepted by
  /// [isVideoContentType].
  static bool isSupportedMediaUrl(String url, [String? contentType]) {
    if (isVideoUrl(url) || isHlsUrl(url) || isDashUrl(url)) return true;
    try {
      final String trimmed = url.trim();
      if (trimmed.isEmpty) {
        return contentType != null && isVideoContentType(contentType);
      }
      final Uri uri = Uri.parse(trimmed);
      final String scheme = uri.scheme.toLowerCase();
      if (scheme == 'blob' ||
          scheme == 'data' ||
          scheme == 'javascript' ||
          scheme == 'about' ||
          scheme == 'file') {
        return false;
      }
      final String path = uri.path.toLowerCase();
      if (path.endsWith('.mp4') ||
          path.endsWith('.webm') ||
          path.endsWith('.mov') ||
          path.endsWith('.m4v') ||
          path.endsWith('.m3u8') ||
          path.endsWith('.mpd')) {
        return true;
      }
    } catch (_) {
      return false;
    }
    if (contentType == null) return false;
    return isVideoContentType(contentType);
  }

  /// Returns true for any `http`/`https` URL.
  ///
  /// Trims input; requires a parseable [Uri] with scheme `http` or `https`
  /// (case-insensitive) and a non-empty host. Used to decide whether a
  /// pasted/shared link is a browsable page (including share links such as
  /// `https://www.facebook.com/share/xyz`), as opposed to a direct media
  /// file URL. Returns false on parse errors.
  static bool isPageUrl(String url) {
    try {
      final String trimmed = url.trim();
      if (trimmed.isEmpty) return false;
      final Uri uri = Uri.parse(trimmed);
      final String scheme = uri.scheme.toLowerCase();
      if (scheme != 'http' && scheme != 'https') return false;
      return uri.host.isNotEmpty;
    } catch (_) {
      return false;
    }
  }

  static final RegExp _firstUrlRe = RegExp(r'https?://\S+');

  /// Extracts the first HTTP(S) URL from [text], or returns null when none
  /// is present. Surrounding share text and trailing prose punctuation
  /// (`.,;:!?)]}>'"`) are stripped so `"Title https://x/y."` yields a
  /// loadable URL.
  static String? extractFirstUrl(String text) {
    final RegExpMatch? match = _firstUrlRe.firstMatch(text);
    if (match == null) return null;
    return _stripTrailingPunct(match.group(0)!);
  }

  /// A host, then an optional port and the rest of an address.
  static final RegExp _bareAddressRe = RegExp(
    r'^((?:[a-z0-9](?:[a-z0-9-]*[a-z0-9])?\.)+(?:[a-z]{2,}|xn--[a-z0-9-]+))'
    r'(?::\d+)?([/?#]\S*)?$',
    caseSensitive: false,
  );

  /// Endings of file names, some of which are also real domain endings.
  static const Set<String> _fileEndings = <String>{
    'mp4', 'm4v', 'mov', 'webm', 'mkv', 'avi', 'flv', 'wmv', 'ts', 'm3u8', //
    'mpd', 'mp3', 'm4a', 'wav', 'ogg', 'opus', 'aac', 'flac', 'jpg', 'jpeg',
    'png', 'gif', 'webp', 'txt', 'pdf', 'doc', 'docx', 'zip', 'rar', 'apk',
    'html', 'htm', 'json', 'srt', 'vtt',
  };

  /// A host that may use any alphabet, then an optional port and the rest.
  static final RegExp _browserAddressRe = RegExp(
    r'^((?:[\p{L}\p{N}](?:[\p{L}\p{M}\p{N}-]*[\p{L}\p{M}\p{N}])?\.)+'
    r'(?:[a-z]{2,}|xn--[a-z0-9-]+|[\p{L}\p{M}]+))'
    r'(?::\d+)?([/?#]\S*)?$',
    caseSensitive: false,
    unicode: true,
  );

  /// `localhost` or an IPv4 address, then an optional port and the rest.
  static final RegExp _localAddressRe = RegExp(
    r'^(?:localhost|(?:(?:25[0-5]|2[0-4]\d|1?\d?\d)(?:\.(?!$|[:/?#])|(?=$|[:/?#]))){4})'
    r'(?::\d+)?(?:[/?#]\S*)?$',
    caseSensitive: false,
  );

  /// Domain endings in Arabic letters. Others are read as words, because a
  /// missing space after a full stop looks like a host too.
  static const Set<String> _arabicEndings = <String>{
    'مصر', 'السعودية', 'امارات', 'الاردن', 'المغرب', 'الجزائر', 'تونس', //
    'قطر', 'عمان', 'عراق', 'سورية', 'فلسطين', 'سودان', 'اليمن', 'البحرين',
    'موريتانيا', 'ابوظبي', 'موقع', 'شبكة', 'كوم', 'بازار', 'عرب',
  };

  static final RegExp _asciiRe = RegExp(r'^[\x00-\x7f]*$');

  /// Returns the link in text typed or pasted by the user, or null when there
  /// is none.
  ///
  /// An address without a scheme (`youtube.com/watch`) is read as `https://`.
  /// Within other words it needs a path or `www.`, because a missing space
  /// after a full stop looks like a host too.
  static String? linkFromInput(String text) {
    final List<String> words = text.trim().split(RegExp(r'\s+'));
    // Uri.parse encodes spaces, so only a single word can be a whole link.
    if (words.length == 1 && isPageUrl(words.single)) return words.single;
    final String? link = extractFirstUrl(text);
    if (link != null && isPageUrl(link)) return link;
    for (final String word in words) {
      final String address = _stripTrailingPunct(
        word.replaceFirst(RegExp(r'''^[(\[{<"']+'''), ''),
      );
      final RegExpMatch? match = _bareAddressRe.firstMatch(address);
      if (match == null) continue;
      final String host = match.group(1)!.toLowerCase();
      if (_fileEndings.contains(host.split('.').last)) continue;
      if (words.length == 1 ||
          match.group(2) != null ||
          host.startsWith('www.')) {
        return 'https://$address';
      }
    }
    return null;
  }

  /// Resolves text typed in the Browser address box into a loadable HTTPS URL.
  ///
  /// Returns null for blank input. An `http://` address is upgraded to
  /// `https://`, a bare domain (`youtube.com/watch`) gets `https://`, and
  /// anything else (such as search words) is searched on Google.
  static String? browserDestinationFromInput(String text) {
    final String trimmed = text.trim();
    if (trimmed.isEmpty) return null;
    // A pasted address may have a space in its path, never in its host.
    if (isPageUrl(trimmed) && !Uri.parse(trimmed).host.contains('%20')) {
      return trimmed.toLowerCase().startsWith('http://')
          ? 'https://${trimmed.substring('http://'.length)}'
          : trimmed;
    }
    if (_isBareAddress(trimmed)) return 'https://$trimmed';
    return 'https://www.google.com/search?q=${Uri.encodeQueryComponent(trimmed)}';
  }

  static bool _isBareAddress(String text) {
    if (_localAddressRe.hasMatch(text)) return true;
    final RegExpMatch? match = _browserAddressRe.firstMatch(text);
    if (match == null) return false;
    final String ending = match.group(1)!.toLowerCase().split('.').last;
    if (_fileEndings.contains(ending)) return match.group(2) != null;
    return _asciiRe.hasMatch(ending) || _arabicEndings.contains(ending);
  }

  static final RegExp _googleHostRe = RegExp(
    r'^(?:www\.)?google\.(?:com|[a-z]{2}|com?\.[a-z]{2})$',
  );

  /// Returns true when [url] is a Google search results page, on any country's
  /// Google, or a page Google shows on the way there (consent, robot check).
  static bool isGoogleSearchUrl(String url) {
    try {
      final Uri uri = Uri.parse(url.trim());
      final String host = uri.host.toLowerCase();
      if (host.startsWith('consent.google.')) return true;
      return _googleHostRe.hasMatch(host) &&
          (uri.path == '/search' || uri.path.startsWith('/sorry/'));
    } catch (_) {
      return false;
    }
  }

  /// Returns the normalized site host for [url] (lowercase, without leading
  /// `www.`), or null when [url] is not an `http`/`https` page URL.
  static String? siteHostFromUrl(String url) {
    if (!isPageUrl(url)) return null;
    try {
      final String host = Uri.parse(url.trim()).host.toLowerCase();
      return host.startsWith('www.') ? host.substring(4) : host;
    } catch (_) {
      return null;
    }
  }

  static String _stripTrailingPunct(String url) {
    var end = url.length;
    while (end > 0 && '.,;:!?)]}>\'"'.contains(url[end - 1])) {
      end--;
    }
    return url.substring(0, end);
  }

  /// Returns true when [url] uses an app-only scheme (`intent://`, `fb://`,
  /// `market://`, ...) that a WebView cannot load.
  ///
  /// Web and in-page schemes (`http`, `https`, `about`, `data`, `blob`,
  /// `javascript`, `file`) and scheme-less input return false.
  static bool isAppDeepLink(String url) {
    final RegExpMatch? match =
        RegExp(r'^([a-zA-Z][a-zA-Z0-9+.\-]*):').firstMatch(url.trim());
    if (match == null) return false;
    const Set<String> webSchemes = <String>{
      'http',
      'https',
      'about',
      'data',
      'blob',
      'javascript',
      'file',
    };
    return !webSchemes.contains(match.group(1)!.toLowerCase());
  }

  /// Returns the web page an Android `intent://` link names as its
  /// `S.browser_fallback_url`, or null when there is none.
  ///
  /// Only `http`/`https` fallbacks are returned, so a page cannot use an
  /// intent link to smuggle in another scheme.
  static String? intentFallbackUrl(String url) {
    try {
      if (!url.trim().toLowerCase().startsWith('intent:')) return null;
      final RegExpMatch? match =
          RegExp(r'[;#]S\.browser_fallback_url=([^;]+)').firstMatch(url);
      if (match == null) return null;
      final String fallback = Uri.decodeComponent(match.group(1)!);
      return isPageUrl(fallback) ? fallback : null;
    } catch (_) {
      return null;
    }
  }

  /// Returns the lowercase extension (without the dot) of the last path
  /// segment in [pathOrUrl], or an empty string when there is none.
  ///
  /// `https://x/v/12345` → `''`; `https://x/clip.MP4` → `mp4`;
  /// `/tmp/vd_hls_1.ts` → `ts`.
  static String _extensionOf(String pathOrUrl) {
    final int slash = pathOrUrl.lastIndexOf(RegExp(r'[/\\]'));
    final String last =
        slash >= 0 ? pathOrUrl.substring(slash + 1) : pathOrUrl;
    final int dot = last.lastIndexOf('.');
    if (dot <= 0 || dot == last.length - 1) return '';
    return last.substring(dot + 1).toLowerCase();
  }

  /// Strips the trailing extension from [name] (`clip.mov` → `clip`).
  static String _stripExtension(String name) {
    final int dot = name.lastIndexOf('.');
    if (dot <= 0) return name;
    return name.substring(0, dot);
  }
}
