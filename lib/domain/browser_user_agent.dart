/// Chrome-on-Android user agent presented by the app.
///
/// The default WebView UA contains a `wv` token that bot checks on sites
/// like Facebook reject with `400` / `X-Frame-Options: deny`
/// (`ERR_BLOCKED_BY_RESPONSE`). Sending a stock Chrome-mobile UA makes the
/// server respond with the normal mobile site instead. Downloads and metadata
/// probes send the same value, since CDNs reject the default `Dart/x.y` UA
/// and may tie a signed media URL to the UA that requested the page.
const String kChromeMobileUserAgent =
    'Mozilla/5.0 (Linux; Android 14; Pixel 8) AppleWebKit/537.36 '
    '(KHTML, like Gecko) Chrome/131.0.0.0 Mobile Safari/537.36';
