/// What a [MediaOption] downloads.
enum MediaOptionKind {
  /// A video with its sound.
  video,

  /// Sound only.
  audio,
}

/// One quality of a video that can be downloaded.
class MediaOption {
  static final RegExp _quality = RegExp(r'^\d+p\d*$');

  /// Creates an option.
  const MediaOption({
    required this.kind,
    required this.label,
    required this.container,
    required this.formatSelector,
    this.sizeBytes,
  });

  /// Whether this is the video or only its sound.
  final MediaOptionKind kind;

  /// Quality as shown to the user, such as `1080p60` or `Audio only`.
  final String label;

  /// [label] when it is a quality such as `1080p60`.
  ///
  /// Null for sound, and for a video that the site only names in its own way.
  String? get quality =>
      kind == MediaOptionKind.video && _quality.hasMatch(label) ? label : null;

  /// Expected file type in capitals, such as `MP4`.
  final String container;

  /// Selector that makes the engine download exactly this option.
  final String formatSelector;

  /// Download size, or null when the site does not tell.
  final int? sizeBytes;
}

/// Details of a video found behind a link.
class MediaInfo {
  /// Creates the details.
  const MediaInfo({
    required this.title,
    required this.pageUrl,
    required this.infoFilePath,
    required this.options,
    this.videoKey,
    this.thumbnailUrl,
    this.duration,
  });

  /// Title given by the site.
  final String title;

  /// Address of the page showing the video.
  final String pageUrl;

  /// File holding the engine's own details, so downloading can skip
  /// reading the page again.
  final String infoFilePath;

  /// Available qualities, best first; never empty.
  final List<MediaOption> options;

  /// Video identity from the engine (lowercased extractor key + video id, or
  /// the page address for generic sites).
  final String? videoKey;

  /// Address of a preview picture.
  final String? thumbnailUrl;

  /// Playing time.
  final Duration? duration;
}
