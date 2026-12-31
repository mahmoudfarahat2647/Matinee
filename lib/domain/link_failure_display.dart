import 'download_record.dart';
import 'i_file_downloader.dart';
import 'i_media_extractor.dart';

/// Action button shown on a failed link or failed download card.
enum FailureCardButton {
  /// No button; only the remove `✕` icon is shown.
  none,

  /// Read the link or retry the download again.
  retry,

  /// Open the failed link in the Browser tab.
  open,

  /// Open the source page of an expired file or stream in the Browser tab.
  openPage,

  /// Update the video engine, wait for a running download, then retry.
  update,
}

/// Text and button shown on a failed link or failed download card.
class FailureCardDisplay {
  /// Creates a failure card display.
  const FailureCardDisplay(this.message, this.button);

  /// Approved English sentence from the Matinee spec errors table.
  final String message;

  /// Button offered alongside [message].
  final FailureCardButton button;

  /// Button label shown to the user, or null when [button] is [FailureCardButton.none].
  String? get buttonLabel => switch (button) {
    FailureCardButton.none => null,
    FailureCardButton.retry => 'Retry',
    FailureCardButton.open => 'Open',
    FailureCardButton.openPage => 'Open page',
    FailureCardButton.update => 'Update',
  };

  /// Approved message for a connection failure while reading or downloading.
  static const FailureCardDisplay network = FailureCardDisplay(
    'No connection. Check your internet.',
    FailureCardButton.retry,
  );

  /// Approved message when a page has no video the engine can save.
  static const FailureCardDisplay unsupported = FailureCardDisplay(
    'No video found in this link.',
    FailureCardButton.open,
  );

  /// Approved message for an unknown failure while reading a link.
  static const FailureCardDisplay readUnknown = FailureCardDisplay(
    'Couldn’t read this link.',
    FailureCardButton.open,
  );

  /// Approved message when the site requires signing in.
  static const FailureCardDisplay loginRequired = FailureCardDisplay(
    'You need to sign in to see this video.',
    FailureCardButton.open,
  );

  /// Approved message when the video is private.
  static const FailureCardDisplay privateVideo = FailureCardDisplay(
    'This video is private.',
    FailureCardButton.open,
  );

  /// Approved message when the site changed and the engine needs updating.
  static const FailureCardDisplay engineOutdated = FailureCardDisplay(
    'This site has changed. Update the video engine.',
    FailureCardButton.update,
  );

  /// Approved message for DRM-protected media.
  static const FailureCardDisplay drmProtected = FailureCardDisplay(
    'This video is protected and can’t be saved.',
    FailureCardButton.none,
  );

  /// Approved message for live or upcoming streams.
  static const FailureCardDisplay liveStream = FailureCardDisplay(
    'This is live. Share it again when it ends.',
    FailureCardButton.none,
  );

  /// Approved message when the phone is out of storage space.
  static const FailureCardDisplay noSpace = FailureCardDisplay(
    'Your phone is out of space.',
    FailureCardButton.retry,
  );

  /// Approved message when a direct file or HLS link has expired.
  static const FailureCardDisplay linkExpired = FailureCardDisplay(
    'This link has expired. Open the page again.',
    FailureCardButton.openPage,
  );

  /// Approved message when the site is rate-limiting downloads.
  static const FailureCardDisplay rateLimited = FailureCardDisplay(
    'This site is limiting downloads. Try again later.',
    FailureCardButton.retry,
  );

  /// Approved message for an unknown failure while downloading.
  static const FailureCardDisplay downloadUnknown = FailureCardDisplay(
    'The download stopped. Try again.',
    FailureCardButton.retry,
  );

  /// Approved message when moving the finished file into Downloads failed.
  static const FailureCardDisplay saveFailed = FailureCardDisplay(
    'Couldn’t save the file. Try again.',
    FailureCardButton.retry,
  );

  /// Every row of the approved errors table, indexed by exact message.
  static const List<FailureCardDisplay> all = <FailureCardDisplay>[
    network,
    unsupported,
    readUnknown,
    loginRequired,
    privateVideo,
    engineOutdated,
    drmProtected,
    liveStream,
    noSpace,
    linkExpired,
    rateLimited,
    downloadUnknown,
    saveFailed,
  ];

  static final Map<String, FailureCardDisplay> _byMessage =
      <String, FailureCardDisplay>{
        for (final FailureCardDisplay entry in all) entry.message: entry,
      };

  /// Maps a [MediaFailure] that occurred while reading a link.
  static FailureCardDisplay forReadFailure(MediaFailure failure) =>
      switch (failure) {
        MediaFailure.network => network,
        MediaFailure.unsupported => unsupported,
        MediaFailure.unknown || MediaFailure.cancelled => readUnknown,
        MediaFailure.loginRequired => loginRequired,
        MediaFailure.privateVideo => privateVideo,
        MediaFailure.engineOutdated => engineOutdated,
        MediaFailure.drmProtected => drmProtected,
        MediaFailure.liveStream => liveStream,
        MediaFailure.noSpace => noSpace,
        MediaFailure.linkExpired => linkExpired,
        MediaFailure.rateLimited => rateLimited,
        MediaFailure.saveFailed => saveFailed,
      };

  /// Maps a [MediaFailure] that occurred while downloading a video.
  static FailureCardDisplay forDownloadFailure(MediaFailure failure) =>
      switch (failure) {
        MediaFailure.unknown || MediaFailure.cancelled => downloadUnknown,
        _ => forReadFailure(failure),
      };

  /// Recovers the card message and button for a stored [DownloadRecord].
  static FailureCardDisplay forRecord(DownloadRecord record) =>
      fromReason(record.failureReason, isLink: record.job == null);

  /// Recovers the card message and button from a stored [reason] string.
  static FailureCardDisplay fromReason(
    String? reason, {
    required bool isLink,
  }) {
    final String trimmed = (reason ?? '').trim();
    final FailureCardDisplay? exact = _byMessage[trimmed];
    if (exact != null) return exact;

    if (trimmed == kWebPageInsteadOfVideo) return unsupported;

    final String lower = trimmed.toLowerCase();
    // Earlier versions stored these sentences.
    if (lower.contains('updating yt-dlp')) return engineOutdated;
    if (lower.contains('no space') ||
        lower.contains('free space') ||
        lower.contains('out of space') ||
        lower.contains('disk is full')) {
      return noSpace;
    }
    if (lower.contains('http 429') ||
        lower.contains('http error 429') ||
        lower.contains('too many requests') ||
        lower.contains('rate-limit')) {
      return rateLimited;
    }
    if (lower.contains('expired') ||
        lower.contains('http 410') ||
        lower.contains('http 403')) {
      return isLink ? engineOutdated : linkExpired;
    }
    if (lower.contains('save failed') || lower.contains('couldn’t save')) {
      return saveFailed;
    }
    if (lower.contains('no connection') ||
        lower.contains('connection was lost') ||
        lower.contains('timed out') ||
        lower.contains('name resolution')) {
      return network;
    }
    if (lower.contains('drm') || lower.contains('encrypted')) {
      return drmProtected;
    }
    if (lower.contains('live stream') || lower.contains('this is live')) {
      return liveStream;
    }
    return isLink ? readUnknown : downloadUnknown;
  }
}
