import 'dart:math';

import 'package:downloader/domain/media_info.dart';
import 'package:downloader/domain/video_url_matcher.dart';

/// Turns the JSON that yt-dlp prints for one video into [MediaInfo].
class YtDlpInfoParser {
  YtDlpInfoParser._();

  /// Returns the video described by [entry], or null when it has nothing that
  /// can be downloaded.
  static MediaInfo? parseEntry(
    Map<String, dynamic> entry, {
    required String infoFilePath,
  }) {
    final List<_Format> formats =
        _formatsOf(entry).map(_Format.new).where((_Format f) => f.isUsable).toList();
    final List<_Format> sounds =
        formats.where((_Format f) => !f.hasVideo).toList()..sort(_bySound);
    final List<MediaOption> options = <MediaOption>[
      ..._videoOptions(formats, sounds),
      if (formats.any((_Format f) => f.hasAudio)) _audioOption(sounds),
    ];
    if (options.isEmpty) return null;

    final String title = _text(entry['title']) ?? 'video';
    final Object? seconds = entry['duration'];
    final String? extractor =
        _text(entry['extractor_key']) ?? _text(entry['ie_key']);
    final Object? rawId = entry['id'];
    final String? videoId = switch (rawId) {
      final String s => _text(s),
      final int n => n.toString(),
      _ => null,
    };
    final String? pageUrl =
        _text(entry['webpage_url']) ?? _text(entry['original_url']);
    return MediaInfo(
      title: title,
      pageUrl: pageUrl ?? '',
      infoFilePath: infoFilePath,
      options: options,
      videoKey: _videoKey(
        entry: entry,
        extractor: extractor,
        videoId: videoId,
        pageUrl: pageUrl,
      ),
      thumbnailUrl: _text(entry['thumbnail']),
      duration: seconds is num
          ? Duration(milliseconds: (seconds * 1000).round())
          : null,
    );
  }

  /// Whether [entry] has media, all of it protected.
  static bool isDrmOnly(Map<String, dynamic> entry) {
    final List<_Format> formats = _formatsOf(entry).map(_Format.new).toList();
    return formats.isNotEmpty && formats.every((_Format f) => f.hasDrm);
  }

  /// Keys sites with their own extractor by extractor and id, as their archive
  /// ids do. The generic extractor builds its id from the last path segment,
  /// so it uses the page address with its query, the id, and the video's own
  /// address when different so several videos on one page stay apart.
  static String? _videoKey({
    required Map<String, dynamic> entry,
    required String? extractor,
    required String? videoId,
    required String? pageUrl,
  }) {
    if (extractor == null) return null;
    final String key = extractor.toLowerCase();
    if (key != 'generic') {
      return videoId == null ? null : '$key $videoId';
    }
    if (pageUrl == null) return null;
    final String address = VideoUrlMatcher.normalizeForDedup(pageUrl);
    final List<String> parts = <String>[
      key,
      address,
      ?videoId,
    ];
    final String? mediaUrl = _text(entry['url']);
    if (mediaUrl != null) {
      final String media = _stableMediaAddress(mediaUrl);
      if (media != address) parts.add(media);
    }
    return parts.join(' ');
  }

  /// A media address without its fragment or expiring signature parameters.
  ///
  /// The same page hands out a new signature or expiry on every read, so those
  /// must not change the key. Parameters that can name one video among several
  /// on a page stay.
  static String _stableMediaAddress(String url) {
    final String normalized = VideoUrlMatcher.normalizeForDedup(url);
    final int fragment = normalized.indexOf('#');
    final String address = fragment < 0
        ? normalized
        : normalized.substring(0, fragment);
    final int query = address.indexOf('?');
    if (query < 0) return address;
    final List<String> kept = <String>[];
    for (final String part in address.substring(query + 1).split('&')) {
      if (part.isEmpty) continue;
      final String rawKey = part.split('=').first;
      String key = rawKey.toLowerCase();
      try {
        key = Uri.decodeQueryComponent(rawKey).toLowerCase();
      } catch (_) {}
      final bool volatile =
          key.startsWith('x-amz-') ||
          key.startsWith('x-goog-') ||
          key.startsWith('x-oss-') ||
          _volatileMediaParameters.contains(key);
      if (!volatile) kept.add(part);
    }
    final String base = address.substring(0, query);
    return kept.isEmpty ? base : '$base?${kept.join('&')}';
  }

  static const Set<String> _volatileMediaParameters = <String>{
    'auth',
    'auth_key',
    'authkey',
    'exp',
    'expire',
    'expires',
    'expiry',
    'googleaccessid',
    'hdnea',
    'hdnts',
    'key-pair-id',
    'policy',
    'sig',
    'signature',
    'token',
    'ttl',
  };

  static List<Map<String, dynamic>> _formatsOf(Map<String, dynamic> entry) {
    final Object? formats = entry['formats'];
    return formats is List
        ? formats.whereType<Map<String, dynamic>>().toList()
        : const <Map<String, dynamic>>[];
  }

  static List<MediaOption> _videoOptions(
    List<_Format> formats,
    List<_Format> sounds,
  ) {
    // yt-dlp lists the worst format first, so the later one wins a tie.
    final int originalLanguage = formats
        .where((_Format f) => f.hasAudio)
        .map((_Format f) => f.languagePreference)
        .fold(-1, max);
    final Map<String, _Format> bestByLabel = <String, _Format>{};
    for (final _Format format in formats.reversed) {
      if (!format.hasVideo) continue;
      final _Format? current = bestByLabel[format.label];
      if (current == null ||
          format.isBetterVideoThan(current, originalLanguage)) {
        bestByLabel[format.label] = format;
      }
    }
    final List<_Format> known = <_Format>[];
    final List<_Format> unknown = <_Format>[];
    for (final _Format format in bestByLabel.values) {
      (format.quality == null ? unknown : known).add(format);
    }
    known.sort((_Format a, _Format b) {
      final int byQuality = b.quality!.compareTo(a.quality!);
      return byQuality != 0 ? byQuality : b.frameRate.compareTo(a.frameRate);
    });
    return <MediaOption>[
      for (final _Format video in known.followedBy(unknown))
        _videoOption(video, video.hasAudio ? null : _soundFor(video, sounds)),
    ];
  }

  static MediaOption _videoOption(_Format video, _Format? sound) {
    final String limit =
        video.height == null ? '' : '[height<=${video.height}]';
    return MediaOption(
      kind: MediaOptionKind.video,
      label: video.label,
      container: sound == null || sound.isWebm == video.isWebm
          ? video.ext.toUpperCase()
          : 'MKV',
      formatSelector: <String>[
        if (sound != null)
          '${video.id}+${sound.id}'
        else ...<String>[
          // The page may still have sound of a type not offered by itself.
          if (!video.hasAudio) '${video.id}+ba',
          video.id,
        ],
        if (!video.hasAudio) 'bv*$limit+ba',
        if (limit.isNotEmpty) 'b$limit',
        'b',
      ].join('/'),
      sizeBytes: _sum(video.size, sound == null ? 0 : sound.size),
    );
  }

  static MediaOption _audioOption(List<_Format> sounds) {
    final _Format? best = sounds.firstOrNull;
    return MediaOption(
      kind: MediaOptionKind.audio,
      label: 'Audio only',
      container: 'M4A',
      formatSelector: '${best == null ? '' : '${best.id}/'}ba[ext=m4a]/ba/b',
      sizeBytes: best?.size,
    );
  }

  /// Picks the sound for [video] out of [sounds], best first.
  ///
  /// WebM video takes WebM sound in the same language when there is one:
  /// Android plays that, and not every player opens the MKV needed otherwise.
  static _Format? _soundFor(_Format video, List<_Format> sounds) {
    final _Format? best = sounds.firstOrNull;
    if (best == null || !video.isWebm) return best;
    return sounds
            .where((_Format f) =>
                f.isWebm && f.languagePreference == best.languagePreference)
            .firstOrNull ??
        best;
  }

  /// Original language first, then M4A, then the higher bitrate.
  static int _bySound(_Format a, _Format b) {
    final int byLanguage =
        b.languagePreference.compareTo(a.languagePreference);
    if (byLanguage != 0) return byLanguage;
    if (a.isM4a != b.isM4a) return a.isM4a ? -1 : 1;
    return b.audioBitrate.compareTo(a.audioBitrate);
  }

  static int? _sum(int? a, int? b) => a == null || b == null ? null : a + b;

  static String? _text(Object? value) =>
      value is String && value.trim().isNotEmpty ? value.trim() : null;
}

/// Reads the fields of one yt-dlp format that matter for choosing.
class _Format {
  _Format(this._json);

  static const Set<String> _soundTypes = <String>{'m4a', 'mp3', 'opus', 'ogg'};
  static const Set<String> _videoTypes = <String>{
    'mp4', 'm4v', 'mov', 'webm', 'mkv', //
  };
  static final RegExp _noteQuality = RegExp(r'^(\d{3,4})p');

  final Map<String, dynamic> _json;

  late final String id = _json['format_id']?.toString() ?? '';
  late final String ext = _json['ext']?.toString() ?? '';
  late final bool hasDrm = _json['has_drm'] == true;

  /// Codecs that yt-dlp does not know are missing; absent ones are `none`.
  late final bool hasVideo = _json['vcodec'] == null
      ? !_soundTypes.contains(ext)
      : _json['vcodec'] != 'none';
  late final bool hasAudio = _json['acodec'] != 'none';

  late final bool isUsable = id.isNotEmpty &&
      !hasDrm &&
      (hasVideo || hasAudio) &&
      (_videoTypes.contains(ext) || _soundTypes.contains(ext));

  late final int? height = _number('height')?.round();
  late final int frameRate = (_number('fps') ?? 0).round();
  late final int languagePreference =
      (_number('language_preference') ?? -1).round();
  late final num audioBitrate = _number('abr') ?? _number('tbr') ?? 0;
  late final int? size =
      (_number('filesize') ?? _number('filesize_approx'))?.round();
  late final bool isWebm = ext == 'webm';
  late final bool isM4a = ext == 'm4a';

  /// Lines on the shorter side, as sites name it; null when unknown.
  late final int? quality = _findQuality();

  late final String label = quality == null
      ? (_note.isEmpty ? id : _note).toUpperCase()
      : '${quality}p${frameRate > 30 ? frameRate : ''}';

  String get _note => _json['format_note']?.toString().trim() ?? '';

  int? _findQuality() {
    // A wide film has fewer lines than the quality it is known by.
    final String? named = _noteQuality.firstMatch(_note)?.group(1);
    if (named != null) return int.parse(named);
    final int? width = _number('width')?.round();
    final int? lines = height;
    if (lines == null) return null;
    return width == null ? lines : min(width, lines);
  }

  /// Avoids dubs and damaged streams, then prefers H.264, which every phone
  /// plays, then the higher bitrate.
  bool isBetterVideoThan(_Format other, int originalLanguage) {
    bool isDub(_Format f) =>
        f.hasAudio && f.languagePreference < originalLanguage;
    if (isDub(this) != isDub(other)) return isDub(other);
    if (_preference != other._preference) {
      return _preference > other._preference;
    }
    if (_isH264 != other._isH264) return _isH264;
    return (_number('tbr') ?? 0) > (other._number('tbr') ?? 0);
  }

  /// yt-dlp's own opinion, low for damaged streams.
  late final num _preference = _number('preference') ?? -1;

  late final bool _isH264 =
      _json['vcodec']?.toString().startsWith('avc1') ?? false;

  num? _number(String key) {
    final Object? value = _json[key];
    return value is num ? value : null;
  }
}
