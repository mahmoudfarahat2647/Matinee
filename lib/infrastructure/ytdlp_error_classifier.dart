import 'package:downloader/domain/i_media_extractor.dart';

/// Phrases of yt-dlp errors; the first match decides.
const List<(MediaFailure, List<String>)> _rules =
    <(MediaFailure, List<String>)>[
  (MediaFailure.drmProtected, <String>['drm protected']),
  (
    MediaFailure.privateVideo,
    <String>[
      'private video',
      'video is private',
      'registered users who follow this account',
    ],
  ),
  (
    MediaFailure.loginRequired,
    <String>[
      'sign in to confirm',
      'members-only',
      'registered users',
      'log in to',
      'requires authentication',
      'without being logged-in',
      'redirected to the login page',
    ],
  ),
  (
    MediaFailure.liveStream,
    <String>['live event will begin', 'premieres in'],
  ),
  (MediaFailure.noSpace, <String>['no space left on device']),
  (
    MediaFailure.unsupported,
    <String>[
      'unsupported url',
      'no video formats found',
      'there is no video in this post',
    ],
  ),
  (
    MediaFailure.network,
    <String>[
      'name resolution',
      'no address associated',
      'timed out',
      'connection reset',
      'connection refused',
      'remote end closed connection',
      'bytes, expected',
      'network is unreachable',
    ],
  ),
  (
    MediaFailure.rateLimited,
    <String>[
      'http error 429',
      'too many requests',
      'has been rate-limited',
    ],
  ),
  (
    MediaFailure.engineOutdated,
    <String>['confirm you are on the latest version', 'http error 403'],
  ),
];

/// Phrases of the errors of a site that does not answer over HTTPS.
const List<String> _noHttpsPhrases = <String>[
  'caused by sslerror',
  'caused by certificateverifyerror',
  'connection refused',
  'connection reset',
  'timed out',
];

/// Whether yt-dlp failed because the site has no working HTTPS.
bool isHttpsUnavailable(String stderr) {
  final String text = ytDlpErrorLine(stderr).toLowerCase();
  return _noHttpsPhrases.any(text.contains);
}

/// Whether YouTube, read without JavaScript, may still work with it.
bool mayNeedJavaScript(String stderr) =>
    ytDlpErrorLine(stderr).startsWith('[youtube') &&
    switch (classifyYtDlpError(stderr)) {
      MediaFailure.privateVideo ||
      MediaFailure.liveStream ||
      MediaFailure.network ||
      MediaFailure.noSpace ||
      MediaFailure.rateLimited => false,
      _ => true,
    };

/// Finds out why yt-dlp failed from what it wrote to [stderr].
MediaFailure classifyYtDlpError(String stderr) {
  final String text =
      ytDlpErrorLine(stderr).toLowerCase().replaceAll('’', "'");
  for (final (MediaFailure failure, List<String> phrases) in _rules) {
    if (phrases.any(text.contains)) return failure;
  }
  return MediaFailure.unknown;
}

/// Returns yt-dlp's last error without its `ERROR:` prefix, or all of
/// [stderr] when it has none.
String ytDlpErrorLine(String stderr) {
  const String prefix = 'ERROR:';
  for (final String line in stderr.split('\n').reversed) {
    if (line.startsWith(prefix)) return line.substring(prefix.length).trim();
  }
  return stderr.trim();
}
