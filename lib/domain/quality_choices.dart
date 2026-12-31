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
/// Each is what [pickPreferredOption] downloads for that name. Where it falls
/// back to a nearby quality, the video has no such choice and it is left out.
List<QualityChoice> buildQualityChoices(List<MediaOption> options) {
  QualityChoice? choice(
    PreferredQuality preferred,
    String name,
    String description,
  ) {
    final MediaOption? option = pickPreferredOption(options, preferred);
    if (option == null) return null;
    final int? height = preferred.targetHeight;
    final String? quality = option.quality;
    if (height != null &&
        (quality == null || !quality.startsWith('${height}p'))) {
      return null;
    }
    return QualityChoice(
      preferred: preferred,
      name: name,
      description: description,
      option: option,
    );
  }

  return <QualityChoice>[
    ?choice(PreferredQuality.great, 'Great', '1080p. Looks sharp on a phone.'),
    ?choice(PreferredQuality.good, 'Good', '720p. Fine for most videos.'),
    ?choice(PreferredQuality.small, 'Small', '480p. Saves space and data.'),
    ?choice(PreferredQuality.sound, 'Sound', 'M4A. No picture.'),
  ];
}
