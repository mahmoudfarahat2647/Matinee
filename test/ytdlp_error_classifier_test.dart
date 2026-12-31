import 'package:downloader/domain/i_media_extractor.dart';
import 'package:downloader/infrastructure/ytdlp_error_classifier.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const Map<String, MediaFailure> cases = <String, MediaFailure>{
    'ERROR: [youtube] a: This video is DRM protected': MediaFailure.drmProtected,
    "ERROR: [youtube] a: Private video. Sign in if you've been granted access to this video":
        MediaFailure.privateVideo,
    'ERROR: [vimeo] 1: This video is private': MediaFailure.privateVideo,
    'ERROR: [Instagram] a: This content is only available for registered users who follow this account':
        MediaFailure.privateVideo,
    'ERROR: [youtube] a: Sign in to confirm you’re not a bot. Use --cookies-from-browser':
        MediaFailure.loginRequired,
    'ERROR: [youtube] a: Sign in to confirm your age. This video may be inappropriate for some users.':
        MediaFailure.loginRequired,
    "ERROR: [youtube] a: Join this channel to get access to members-only content like this video":
        MediaFailure.loginRequired,
    'ERROR: [Instagram] a: This video is only available for registered users.':
        MediaFailure.loginRequired,
    'ERROR: [instagram:story] a: You need to log in to access this content':
        MediaFailure.loginRequired,
    'ERROR: [x] a: This page requires authentication': MediaFailure.loginRequired,
    'ERROR: [Instagram] a: Instagram sent an empty media response. Check if this post is accessible in your browser without being logged-in. If it is not, then use --cookies':
        MediaFailure.loginRequired,
    'ERROR: [facebook] 1: No video found. Check if this post is accessible in your browser without being logged-in.':
        MediaFailure.loginRequired,
    'ERROR: [Instagram] a: The webpage was redirected to the login page':
        MediaFailure.loginRequired,
    'ERROR: [youtube] a: This live event will begin in 3 hours.':
        MediaFailure.liveStream,
    'ERROR: [youtube] a: Premieres in 2 days': MediaFailure.liveStream,
    'ERROR: unable to write data: [Errno 28] No space left on device':
        MediaFailure.noSpace,
    'ERROR: Unsupported URL: https://example.com/': MediaFailure.unsupported,
    'ERROR: [x] a: No video formats found!; please report this issue on  https://github.com/yt-dlp/yt-dlp/issues , Confirm you are on the latest version using  yt-dlp -U':
        MediaFailure.unsupported,
    'ERROR: [Instagram] a: There is no video in this post':
        MediaFailure.unsupported,
    'ERROR: Unable to download webpage: [Errno -3] Temporary failure in name resolution':
        MediaFailure.network,
    'ERROR: Unable to download webpage: [Errno 7] No address associated with hostname':
        MediaFailure.network,
    'ERROR: The read operation timed out': MediaFailure.network,
    'ERROR: [Errno 104] Connection reset by peer': MediaFailure.network,
    'ERROR: [Errno 101] Network is unreachable': MediaFailure.network,
    // A piece of a split video failed; `\r` is part of what yt-dlp writes.
    'ERROR: \r[download] Got error: Remote end closed connection without response. Giving up after 10 retries':
        MediaFailure.network,
    'ERROR: \r[download] Got error: Downloaded 50000 bytes, expected 100000 bytes. Giving up after 10 retries':
        MediaFailure.network,
    "ERROR: [x] a: Unable to download webpage: [Errno 111] Connection refused (caused by TransportError('[Errno 111] Connection refused'))":
        MediaFailure.network,
    'ERROR: [youtube] a: nsig extraction failed; please report this issue. Confirm you are on the latest version using  yt-dlp -U':
        MediaFailure.engineOutdated,
    'ERROR: unable to download video data: HTTP Error 403: Forbidden':
        MediaFailure.engineOutdated,
    // From yt_dlp/YoutubeDL.py:3625 and yt_dlp/networking/exceptions.py:63.
    'ERROR: unable to download video data: HTTP Error 429: Too Many Requests':
        MediaFailure.rateLimited,
    // From yt_dlp/extractor/youtube/_video.py:4240.
    'ERROR: [youtube] a: The current session has been rate-limited by YouTube for up to an hour.':
        MediaFailure.rateLimited,
    'ERROR: something else': MediaFailure.unknown,
    '': MediaFailure.unknown,
    // Not every failure gets as far as an ERROR line.
    'OSError: [Errno 28] No space left on device': MediaFailure.noSpace,
  };

  cases.forEach((String message, MediaFailure failure) {
    test('$failure: $message', () {
      expect(classifyYtDlpError(message), failure);
    });
  });

  test('only the last error counts', () {
    expect(
      classifyYtDlpError(
        'ERROR: The read operation timed out\n'
        'WARNING: This video is private\n'
        'ERROR: Unsupported URL: x\n',
      ),
      MediaFailure.unsupported,
    );
  });

  test('the error line is shown without its prefix', () {
    expect(
      ytDlpErrorLine('WARNING: a\nERROR: [x] broken\nmore\n'),
      '[x] broken',
    );
    expect(ytDlpErrorLine('  plain failure \n'), 'plain failure');
  });
}
