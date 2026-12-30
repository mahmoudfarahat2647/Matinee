import 'download_request.dart';
import 'media_info.dart';

/// Something to download, in a form that survives an app restart.
sealed class DownloadJob {
  const DownloadJob({required this.id});

  /// Restores a job written by [toJson].
  factory DownloadJob.fromJson(Map<String, dynamic> json) =>
      switch (json['type']) {
        'direct' => DirectDownloadJob(
          id: json['id'] as String,
          request: DownloadRequest.fromJson(
            json['request'] as Map<String, dynamic>,
          ),
          pageUrl: json['pageUrl'] as String?,
        ),
        'media' => MediaDownloadJob(
          id: json['id'] as String,
          title: json['title'] as String,
          pageUrl: json['pageUrl'] as String,
          infoFilePath: json['infoFilePath'] as String,
          formatSelector: json['formatSelector'] as String,
          kind: MediaOptionKind.values.byName(json['kind'] as String),
          videoKey: json['videoKey'] as String?,
          thumbnailUrl: json['thumbnailUrl'] as String?,
          durationMs: json['durationMs'] as int?,
          qualityLabel: json['qualityLabel'] as String?,
        ),
        final Object? type => throw FormatException('Unknown job type: $type'),
      };

  /// Unique id, safe to use as a folder name.
  final String id;

  /// Name shown while downloading.
  String get displayName;

  /// Title under which the download is remembered.
  String get title;

  /// Returns a JSON form for [DownloadJob.fromJson].
  Map<String, Object?> toJson();
}

/// A video address found by the in-app browser.
class DirectDownloadJob extends DownloadJob {
  /// Creates a job for [request].
  const DirectDownloadJob({
    required super.id,
    required this.request,
    this.pageUrl,
  });

  /// What to fetch.
  final DownloadRequest request;

  /// Address of the page where the video was found, when known.
  final String? pageUrl;

  @override
  String get displayName => request.suggestedFileName;

  @override
  String get title {
    final String title = request.title?.trim() ?? '';
    return title.isEmpty ? request.suggestedFileName : title;
  }

  @override
  Map<String, Object?> toJson() => <String, Object?>{
    'type': 'direct',
    'id': id,
    'request': request.toJson(),
    'pageUrl': ?pageUrl,
  };
}

/// A quality chosen from a [MediaInfo].
class MediaDownloadJob extends DownloadJob {
  /// Creates a job.
  const MediaDownloadJob({
    required super.id,
    required this.title,
    required this.pageUrl,
    required this.infoFilePath,
    required this.formatSelector,
    required this.kind,
    this.videoKey,
    this.thumbnailUrl,
    this.durationMs,
    this.qualityLabel,
  });

  /// Title of the video, which becomes the file name.
  @override
  final String title;

  /// See [MediaInfo.pageUrl].
  final String pageUrl;

  /// See [MediaInfo.infoFilePath]; the file may be gone by now.
  final String infoFilePath;

  /// See [MediaOption.formatSelector].
  final String formatSelector;

  /// Whether to keep only the sound.
  final MediaOptionKind kind;

  /// See [MediaInfo.videoKey].
  final String? videoKey;

  /// See [MediaInfo.thumbnailUrl].
  final String? thumbnailUrl;

  /// Playing time in milliseconds, when known.
  final int? durationMs;

  /// See [MediaOption.quality].
  final String? qualityLabel;

  @override
  String get displayName => title;

  @override
  Map<String, Object?> toJson() => <String, Object?>{
    'type': 'media',
    'id': id,
    'title': title,
    'pageUrl': pageUrl,
    'infoFilePath': infoFilePath,
    'formatSelector': formatSelector,
    'kind': kind.name,
    'videoKey': ?videoKey,
    'thumbnailUrl': ?thumbnailUrl,
    'durationMs': ?durationMs,
    'qualityLabel': ?qualityLabel,
  };
}
