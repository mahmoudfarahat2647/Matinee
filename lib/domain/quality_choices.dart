import 'media_info.dart';
import 'preferred_quality.dart';

/// A named choice on the quality screen mapped to a concrete [MediaOption].
class QualityChoice {
  /// Creates a named quality choice.
  const QualityChoice({
    required this.preferred,
    required this.name,
    required this.description,
    required this.option,
  });

  /// Setting value saved when "Always use what I pick" is enabled.
  final PreferredQuality preferred;

  /// Approved user-facing name (`Great`, `Good`, `Small`, or `Sound`).
  final String name;

  /// Approved user-facing description from the spec.
  final String description;

  /// Concrete option downloaded when this choice is tapped.
  final MediaOption option;

  /// Approved confirmation text when this choice becomes the preferred quality.
  String get confirmationMessage => '$name from now on. Change it in Settings.';
}

final RegExp _qualityParts = RegExp(r'^(\d+)p(\d*)$');

/// Approved display name for [quality].
String preferredQualityName(PreferredQuality quality) => switch (quality) {
  PreferredQuality.ask => 'Ask',
  PreferredQuality.great => 'Great',
  PreferredQuality.good => 'Good',
  PreferredQuality.small => 'Small',
  PreferredQuality.sound => 'Sound',
};

/// Whether a direct file link should open the quality screen with `Original`
/// instead of downloading as it is.
///
/// Direct links have no qualities, so only [PreferredQuality.ask] and
/// [PreferredQuality.sound] ask.
bool shouldAskForDirectLink(PreferredQuality preferred) =>
    preferred == PreferredQuality.ask || preferred == PreferredQuality.sound;

/// Builds the named choices (`Great`, `Good`, `Small`, `Sound`) that actually
/// exist in [options], in that order.
///
/// Unlike [pickPreferredOption], missing heights are omitted rather than
/// falling back to a nearby quality. Frame-rate variants such as `1080p60`
/// count as their base height (`1080p`); when both normal and high-frame-rate
/// variants exist, the normal (lower frame rate) option wins.
List<QualityChoice> buildQualityChoices(List<MediaOption> options) {
  final List<QualityChoice> choices = <QualityChoice>[];

  final MediaOption? great = _findHeightOption(options, 1080);
  if (great != null) {
    choices.add(
      QualityChoice(
        preferred: PreferredQuality.great,
        name: 'Great',
        description: '1080p. Looks sharp on a phone.',
        option: great,
      ),
    );
  }

  final MediaOption? good = _findHeightOption(options, 720);
  if (good != null) {
    choices.add(
      QualityChoice(
        preferred: PreferredQuality.good,
        name: 'Good',
        description: '720p. Fine for most videos.',
        option: good,
      ),
    );
  }

  final MediaOption? small = _findHeightOption(options, 480);
  if (small != null) {
    choices.add(
      QualityChoice(
        preferred: PreferredQuality.small,
        name: 'Small',
        description: '480p. Saves space and data.',
        option: small,
      ),
    );
  }

  final MediaOption? sound = _findAudioOption(options);
  if (sound != null) {
    choices.add(
      QualityChoice(
        preferred: PreferredQuality.sound,
        name: 'Sound',
        description: 'M4A. No picture.',
        option: sound,
      ),
    );
  }

  return choices;
}

MediaOption? _findHeightOption(List<MediaOption> options, int targetHeight) {
  MediaOption? best;
  int bestFps = 0;

  for (final MediaOption option in options) {
    if (option.kind != MediaOptionKind.video) continue;
    final String? quality = option.quality;
    final RegExpMatch? match =
        quality == null ? null : _qualityParts.firstMatch(quality);
    if (match == null) continue;
    final int height = int.parse(match.group(1)!);
    if (height != targetHeight) continue;
    final String rawFps = match.group(2)!;
    final int fps = rawFps.isEmpty ? 0 : int.parse(rawFps);
    if (best == null || fps < bestFps) {
      best = option;
      bestFps = fps;
    }
  }
  return best;
}

MediaOption? _findAudioOption(List<MediaOption> options) {
  MediaOption? firstAudio;
  for (final MediaOption option in options) {
    if (option.kind != MediaOptionKind.audio) continue;
    if (option.container.toUpperCase() == 'M4A') return option;
    firstAudio ??= option;
  }
  return firstAudio;
}
