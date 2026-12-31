import 'package:downloader/domain/media_info.dart';
import 'package:downloader/domain/preferred_quality.dart';
import 'package:downloader/domain/quality_choices.dart';
import 'package:flutter_test/flutter_test.dart';

MediaOption _video(
  String label, {
  String container = 'MP4',
  String? selector,
  int? sizeBytes,
}) => MediaOption(
  kind: MediaOptionKind.video,
  label: label,
  container: container,
  formatSelector: selector ?? label,
  sizeBytes: sizeBytes,
);

MediaOption _audio({String container = 'M4A', String selector = 'ba'}) =>
    MediaOption(
      kind: MediaOptionKind.audio,
      label: 'Audio only',
      container: container,
      formatSelector: selector,
    );

void main() {
  group('buildQualityChoices', () {
    test('maps only existing named qualities in approved order and copy', () {
      final List<QualityChoice> choices = buildQualityChoices(<MediaOption>[
        _video('1080p', sizeBytes: 100),
        _video('720p', sizeBytes: 50),
        _video('480p', sizeBytes: 25),
        _video('360p', sizeBytes: 10),
        _audio(),
      ]);

      expect(
        choices.map((QualityChoice c) => c.name).toList(),
        <String>['Great', 'Good', 'Small', 'Sound'],
      );
      expect(
        choices.map((QualityChoice c) => c.description).toList(),
        <String>[
          '1080p. Looks sharp on a phone.',
          '720p. Fine for most videos.',
          '480p. Saves space and data.',
          'M4A. No picture.',
        ],
      );
      expect(
        choices.map((QualityChoice c) => c.confirmationMessage).toList(),
        <String>[
          'Great from now on. Change it in Settings.',
          'Good from now on. Change it in Settings.',
          'Small from now on. Change it in Settings.',
          'Sound from now on. Change it in Settings.',
        ],
      );
    });

    test('omits missing heights without falling back to nearby ones', () {
      final List<QualityChoice> choices = buildQualityChoices(<MediaOption>[
        _video('720p'),
        _video('360p'),
      ]);

      expect(
        choices.map((QualityChoice c) => c.preferred).toList(),
        <PreferredQuality>[PreferredQuality.good],
      );
    });

    test('counts 1080p60 as Great and prefers normal 1080p when both exist', () {
      final List<QualityChoice> only60 = buildQualityChoices(<MediaOption>[
        _video('1080p60', selector: 'f60'),
      ]);
      expect(only60.single.option.formatSelector, 'f60');

      final List<QualityChoice> both = buildQualityChoices(<MediaOption>[
        _video('1080p60', selector: 'f60'),
        _video('1080p', selector: 'f30'),
      ]);
      expect(both.single.option.formatSelector, 'f30');
    });

    test('prefers M4A audio over other containers for Sound', () {
      final List<QualityChoice> choices = buildQualityChoices(<MediaOption>[
        _audio(container: 'WEBM', selector: 'webm'),
        _audio(container: 'M4A', selector: 'm4a'),
      ]);
      expect(choices.single.preferred, PreferredQuality.sound);
      expect(choices.single.option.formatSelector, 'm4a');
    });

    test('returns empty list when no named quality exists', () {
      final List<QualityChoice> choices = buildQualityChoices(<MediaOption>[
        _video('360p'),
        _video('HD'),
      ]);
      expect(choices, isEmpty);
    });
  });

  group('shouldAskForDirectLink', () {
    test('asks only for Ask and Sound', () {
      expect(shouldAskForDirectLink(PreferredQuality.ask), isTrue);
      expect(shouldAskForDirectLink(PreferredQuality.sound), isTrue);
      expect(shouldAskForDirectLink(PreferredQuality.great), isFalse);
      expect(shouldAskForDirectLink(PreferredQuality.good), isFalse);
      expect(shouldAskForDirectLink(PreferredQuality.small), isFalse);
    });
  });
}
