import 'media_info.dart';

/// Reasons why a video cannot be read or downloaded.
enum MediaFailure {
  /// The site wants a signed-in visitor.
  loginRequired,

  /// Only accounts that were given access can see it.
  privateVideo,

  /// Protected by DRM.
  drmProtected,

  /// The site probably changed; a newer engine usually fixes it.
  engineOutdated,

  /// Live now, or not started yet.
  liveStream,

  /// The phone is out of storage.
  noSpace,

  /// The site could not be reached.
  network,

  /// The page has no video the engine can read.
  unsupported,

  /// Stopped by the user.
  cancelled,

  /// The site is refusing requests because there were too many.
  rateLimited,

  /// A direct file or stream link has expired.
  linkExpired,

  /// Moving the finished file into Downloads failed.
  saveFailed,

  /// Anything else.
  unknown,
}

/// Thrown when a video cannot be read or downloaded.
class MediaExtractionException implements Exception {
  /// Creates the exception.
  const MediaExtractionException(this.failure, [this.detail = '']);

  /// Why it failed.
  final MediaFailure failure;

  /// The engine's own words, possibly empty.
  final String detail;

  @override
  String toString() => 'MediaExtractionException(${failure.name}: $detail)';
}

/// Contract for reading the videos behind a page link.
abstract class IMediaExtractor {
  /// Returns the videos found at [url], at least one.
  ///
  /// Throws [MediaExtractionException] otherwise.
  Future<List<MediaInfo>> extract(String url);

  /// Ends extractions already started; they throw [MediaFailure.cancelled].
  void cancel();
}
