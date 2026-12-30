import 'media_info.dart';

/// User's preferred quality for shared and pasted video links.
enum PreferredQuality {
  /// Always show the quality choices.
  ask,

  /// 1080p video.
  great(1080),

  /// 720p video.
  good(720),

  /// 480p video.
  small(480),

  /// Sound only (M4A).
  sound;

  const PreferredQuality([this.targetHeight]);

  /// Desired video height in lines, or null for [ask] and [sound].
  final int? targetHeight;
}

final RegExp _qualityParts = RegExp(r'^(\d+)p(\d*)$');

/// Picks the option matching [preferred] from [options], or null when the app
/// should ask the user.
///
/// For video preferences:
/// - Known qualities ([MediaOption.quality] != null) win over unknown ones.
/// - Missing target heights fall back to the nearest lower quality, or the
///   nearest higher one when there is no lower quality.
/// - Frame-rate variants such as `1080p60` count as their base height (`1080p`);
///   when both normal and high-frame-rate options share a height, the lower
///   frame rate (normal) is picked.
/// - When all video options have unknown qualities, a single choice is picked
///   and more than one asks.
///
/// For [PreferredQuality.sound], prefers M4A audio and asks when there is no
/// sound option.
MediaOption? pickPreferredOption(
  List<MediaOption> options,
  PreferredQuality preferred,
) {
  if (preferred == PreferredQuality.ask || options.isEmpty) return null;

  if (preferred == PreferredQuality.sound) {
    final List<MediaOption> sounds = options
        .where((MediaOption o) => o.kind == MediaOptionKind.audio)
        .toList();
    if (sounds.isEmpty) return null;
    for (final MediaOption sound in sounds) {
      if (sound.container.toUpperCase() == 'M4A') return sound;
    }
    return sounds.first;
  }

  final int target = preferred.targetHeight!;
  final List<_KnownVideo> known = <_KnownVideo>[];
  final List<MediaOption> unknown = <MediaOption>[];

  for (final MediaOption option in options) {
    if (option.kind != MediaOptionKind.video) continue;
    final String? quality = option.quality;
    final RegExpMatch? match =
        quality == null ? null : _qualityParts.firstMatch(quality);
    if (match == null) {
      unknown.add(option);
      continue;
    }
    final int height = int.parse(match.group(1)!);
    final String rawFps = match.group(2)!;
    final int fps = rawFps.isEmpty ? 0 : int.parse(rawFps);
    known.add(_KnownVideo(option: option, height: height, fps: fps));
  }

  if (known.isEmpty) {
    return unknown.length == 1 ? unknown.single : null;
  }

  _KnownVideo? bestLowerOrEqual;
  _KnownVideo? bestHigher;
  for (final _KnownVideo candidate in known) {
    if (candidate.height <= target) {
      if (bestLowerOrEqual == null ||
          candidate.height > bestLowerOrEqual.height ||
          (candidate.height == bestLowerOrEqual.height &&
              candidate.fps < bestLowerOrEqual.fps)) {
        bestLowerOrEqual = candidate;
      }
    } else {
      if (bestHigher == null ||
          candidate.height < bestHigher.height ||
          (candidate.height == bestHigher.height &&
              candidate.fps < bestHigher.fps)) {
        bestHigher = candidate;
      }
    }
  }
  return (bestLowerOrEqual ?? bestHigher)?.option;
}

class _KnownVideo {
  const _KnownVideo({
    required this.option,
    required this.height,
    required this.fps,
  });

  final MediaOption option;
  final int height;
  final int fps;
}
