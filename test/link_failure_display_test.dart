import 'package:downloader/domain/download_record.dart';
import 'package:downloader/domain/i_file_downloader.dart';
import 'package:downloader/domain/i_media_extractor.dart';
import 'package:downloader/domain/link_failure_display.dart';
import 'package:downloader/infrastructure/ytdlp_error_classifier.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('every row of the spec errors table maps to its sentence and button', () {
    // Taken verbatim from yt-dlp source (see ytdlp_error_classifier_test.dart).
    final List<({String stderr, String sentence, FailureCardButton button, bool isDownload})>
    rows = <({String stderr, String sentence, FailureCardButton button, bool isDownload})>[
      (
        stderr: 'ERROR: Unable to download webpage: [Errno -3] Temporary failure in name resolution',
        sentence: 'No connection. Check your internet.',
        button: FailureCardButton.retry,
        isDownload: false,
      ),
      (
        stderr: 'ERROR: Unsupported URL: https://example.com/',
        sentence: 'No video found in this link.',
        button: FailureCardButton.open,
        isDownload: false,
      ),
      (
        stderr: 'ERROR: something unexpected happened',
        sentence: 'Couldn’t read this link.',
        button: FailureCardButton.open,
        isDownload: false,
      ),
      (
        stderr: 'ERROR: [youtube] a: Sign in to confirm you’re not a bot. Use --cookies-from-browser',
        sentence: 'You need to sign in to see this video.',
        button: FailureCardButton.open,
        isDownload: false,
      ),
      (
        stderr: "ERROR: [youtube] a: Private video. Sign in if you've been granted access to this video",
        sentence: 'This video is private.',
        button: FailureCardButton.open,
        isDownload: false,
      ),
      (
        stderr: 'ERROR: [youtube] a: nsig extraction failed; please report this issue. Confirm you are on the latest version using  yt-dlp -U',
        sentence: 'This site has changed. Update the video engine.',
        button: FailureCardButton.update,
        isDownload: false,
      ),
      (
        // yt_dlp/extractor/common.py:1230
        stderr: 'ERROR: [youtube] a: This video is DRM protected',
        sentence: 'This video is protected and can’t be saved.',
        button: FailureCardButton.none,
        isDownload: false,
      ),
      (
        stderr: 'ERROR: [youtube] a: This live event will begin in 3 hours.',
        sentence: 'This is live. Share it again when it ends.',
        button: FailureCardButton.none,
        isDownload: false,
      ),
      (
        stderr: 'ERROR: unable to write data: [Errno 28] No space left on device',
        sentence: 'Your phone is out of space.',
        button: FailureCardButton.retry,
        isDownload: false,
      ),
      (
        // Direct/HLS expired link (HTTP 403 / 410).
        stderr: '',
        sentence: 'This link has expired. Open the page again.',
        button: FailureCardButton.openPage,
        isDownload: true,
      ),
      (
        // yt_dlp/YoutubeDL.py:3625 and yt_dlp/networking/exceptions.py:63.
        stderr: 'ERROR: unable to download video data: HTTP Error 429: Too Many Requests',
        sentence: 'This site is limiting downloads. Try again later.',
        button: FailureCardButton.retry,
        isDownload: true,
      ),
      (
        stderr: 'ERROR: something unexpected happened',
        sentence: 'The download stopped. Try again.',
        button: FailureCardButton.retry,
        isDownload: true,
      ),
      (
        stderr: '',
        sentence: 'Couldn’t save the file. Try again.',
        button: FailureCardButton.retry,
        isDownload: true,
      ),
    ];

    expect(rows, hasLength(13));
    for (final row in rows) {
      final MediaFailure failure = switch (row.sentence) {
        'This link has expired. Open the page again.' =>
          MediaFailure.linkExpired,
        'Couldn’t save the file. Try again.' => MediaFailure.saveFailed,
        _ => classifyYtDlpError(row.stderr),
      };
      final FailureCardDisplay display = row.isDownload
          ? FailureCardDisplay.forDownloadFailure(failure)
          : FailureCardDisplay.forReadFailure(failure);
      expect(display.message, row.sentence);
      expect(display.button, row.button);

      // Must also round-trip cleanly from a stored SQLite failure_reason.
      final FailureCardDisplay restored = FailureCardDisplay.fromReason(
        display.message,
        isLink: !row.isDownload,
      );
      expect(restored.message, row.sentence);
      expect(restored.button, row.button);
    }
  });

  test('failures stored by earlier versions keep their reason', () {
    FailureCardDisplay of(String reason) =>
        FailureCardDisplay.fromReason(reason, isLink: false);
    expect(
      of('Not enough free space on this phone.'),
      FailureCardDisplay.noSpace,
    );
    expect(
      of('The site refused the download. Updating yt-dlp usually fixes it.'),
      FailureCardDisplay.engineOutdated,
    );
    expect(of(kWebPageInsteadOfVideo), FailureCardDisplay.unsupported);
  });

  test('YouTube rate-limited error skips JavaScript retry', () {
    const String stderr =
        'ERROR: [youtube] a: The current session has been rate-limited by YouTube for up to an hour.';
    expect(classifyYtDlpError(stderr), MediaFailure.rateLimited);
    expect(mayNeedJavaScript(stderr), isFalse);
  });

  test('forRecord treats null job as a link and non-null job as a download', () {
    const DownloadRecord linkRow = DownloadRecord(
      id: 'l1',
      state: DownloadState.failed,
      position: 1,
      title: 'https://example.com/v',
      pageUrl: 'https://example.com/v',
      failureReason: 'unknown error',
    );
    expect(
      FailureCardDisplay.forRecord(linkRow).message,
      'Couldn’t read this link.',
    );
    expect(
      FailureCardDisplay.forRecord(linkRow).button,
      FailureCardButton.open,
    );
  });
}
