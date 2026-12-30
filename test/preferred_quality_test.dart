import 'package:downloader/domain/media_info.dart';
import 'package:downloader/domain/preferred_quality.dart';
import 'package:flutter_test/flutter_test.dart';

MediaOption _video(String label, {String container = 'MP4', String? selector}) =>
    MediaOption(
      kind: MediaOptionKind.video,
      label: label,
      container: container,
      formatSelector: selector ?? 'fmt_$label',
    );

MediaOption _audio({String container = 'M4A', String label = 'Audio only'}) =>
    MediaOption(
      kind: MediaOptionKind.audio,
      label: label,
      container: container,
      formatSelector: 'audio_$container',
    );

void main() {
  group('pickPreferredOption', () {
    final List<MediaOption> standard = <MediaOption>[
      _video('2160p'),
      _video('1440p'),
      _video('1080p'),
      _video('720p'),
      _video('480p'),
      _video('360p'),
      _audio(),
    ];

    test('Ask always asks even when matching options exist', () {
      expect(pickPreferredOption(standard, PreferredQuality.ask), isNull);
    });

    test('Great picks 1080p', () {
      expect(
        pickPreferredOption(standard, PreferredQuality.great)?.label,
        '1080p',
      );
    });

    test('Good picks 720p', () {
      expect(
        pickPreferredOption(standard, PreferredQuality.good)?.label,
        '720p',
      );
    });

    test('Small picks 480p', () {
      expect(
        pickPreferredOption(standard, PreferredQuality.small)?.label,
        '480p',
      );
    });

    test('Sound picks the M4A sound over other audio formats', () {
      final List<MediaOption> options = <MediaOption>[
        _video('1080p'),
        _audio(container: 'OPUS'),
        _audio(container: 'M4A'),
      ];
      final MediaOption? picked = pickPreferredOption(
        options,
        PreferredQuality.sound,
      );
      expect(picked?.kind, MediaOptionKind.audio);
      expect(picked?.container, 'M4A');
    });

    test('Sound matches M4A case-insensitively', () {
      final List<MediaOption> options = <MediaOption>[
        _video('720p'),
        _audio(container: 'm4a'),
      ];
      expect(
        pickPreferredOption(options, PreferredQuality.sound)?.container,
        'm4a',
      );
    });

    test('Sound falls back to available audio when M4A is absent', () {
      final List<MediaOption> options = <MediaOption>[
        _video('720p'),
        _audio(container: 'OPUS'),
      ];
      expect(
        pickPreferredOption(options, PreferredQuality.sound)?.container,
        'OPUS',
      );
    });

    test('Sound asks when the video has no sound', () {
      final List<MediaOption> videoOnly = <MediaOption>[
        _video('1080p'),
        _video('720p'),
      ];
      expect(pickPreferredOption(videoOnly, PreferredQuality.sound), isNull);
    });

    test('picks the nearest lower quality when the target is missing', () {
      final List<MediaOption> options = <MediaOption>[
        _video('1080p'),
        _video('360p'),
        _video('240p'),
        _audio(),
      ];
      expect(
        pickPreferredOption(options, PreferredQuality.good)?.label,
        '360p',
      );
      expect(
        pickPreferredOption(options, PreferredQuality.small)?.label,
        '360p',
      );
    });

    test('picks the nearest higher quality when there is no lower one', () {
      final List<MediaOption> options = <MediaOption>[
        _video('2160p'),
        _video('1440p'),
        _audio(),
      ];
      expect(
        pickPreferredOption(options, PreferredQuality.great)?.label,
        '1440p',
      );
      expect(
        pickPreferredOption(options, PreferredQuality.small)?.label,
        '1440p',
      );
    });

    test('counts 1080p60 as 1080p', () {
      final List<MediaOption> options = <MediaOption>[
        _video('1080p60'),
        _video('720p'),
      ];
      expect(
        pickPreferredOption(options, PreferredQuality.great)?.label,
        '1080p60',
      );
    });

    test('picks normal frame rate when both normal and 60fps exist', () {
      final List<MediaOption> options = <MediaOption>[
        _video('1080p60'),
        _video('1080p'),
        _video('720p'),
      ];
      expect(
        pickPreferredOption(options, PreferredQuality.great)?.label,
        '1080p',
      );
    });

    test('prefers normal frame rate on nearest-lower fallback too', () {
      final List<MediaOption> options = <MediaOption>[
        _video('480p60'),
        _video('480p'),
      ];
      expect(
        pickPreferredOption(options, PreferredQuality.good)?.label,
        '480p',
      );
    });

    test('known qualities win over unknown ones', () {
      final List<MediaOption> options = <MediaOption>[
        _video('1080p HD'),
        _video('Source'),
        _video('360p'),
      ];
      expect(options[0].quality, isNull);
      expect(options[1].quality, isNull);
      expect(
        pickPreferredOption(options, PreferredQuality.great)?.label,
        '360p',
      );
    });

    test('picks the single unknown video choice when all are unknown', () {
      final List<MediaOption> options = <MediaOption>[
        _video('HD'),
        _audio(),
      ];
      expect(options[0].quality, isNull);
      expect(
        pickPreferredOption(options, PreferredQuality.good)?.label,
        'HD',
      );
    });

    test('asks when multiple unknown video choices exist and none are known', () {
      final List<MediaOption> options = <MediaOption>[
        _video('HD'),
        _video('SD'),
        _audio(),
      ];
      expect(pickPreferredOption(options, PreferredQuality.great), isNull);
    });

    test('asks for a video preference when only audio exists', () {
      expect(
        pickPreferredOption(<MediaOption>[_audio()], PreferredQuality.good),
        isNull,
      );
    });

    test('asks when there are no options', () {
      expect(
        pickPreferredOption(const <MediaOption>[], PreferredQuality.great),
        isNull,
      );
    });

    test('keeps the first option on an exact height and frame-rate tie', () {
      final List<MediaOption> options = <MediaOption>[
        _video('1080p', selector: 'first'),
        _video('1080p', selector: 'second'),
      ];
      expect(
        pickPreferredOption(options, PreferredQuality.great)?.formatSelector,
        'first',
      );
    });
  });
}
