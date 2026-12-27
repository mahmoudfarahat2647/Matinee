import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:downloader/domain/i_media_extractor.dart';
import 'package:downloader/domain/media_info.dart';
import 'package:downloader/infrastructure/ytdlp_media_extractor.dart';
import 'package:downloader/infrastructure/ytdlp_process.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fake_ytdlp_process.dart';

Matcher _fails(MediaFailure failure) => throwsA(
  isA<MediaExtractionException>().having(
    (MediaExtractionException e) => e.failure,
    'failure',
    failure,
  ),
);

Map<String, dynamic> _entry(String title, {bool drm = false}) =>
    <String, dynamic>{
      'title': title,
      'webpage_url': 'https://v.example.com/$title',
      'formats': <Map<String, dynamic>>[
        <String, dynamic>{
          'format_id': '1',
          'ext': 'mp4',
          'height': 720,
          'has_drm': drm,
        },
      ],
    };

void main() {
  late Directory cache;
  late FakeYtDlpProcess process;
  late YtDlpMediaExtractor extractor;

  void answer(Object? json) => process.onRun =
      (_, _) => FakeYtDlpProcess.ok(jsonEncode(json));

  setUp(() {
    cache = Directory.systemTemp.createTempSync('extract');
    process = FakeYtDlpProcess();
    extractor = YtDlpMediaExtractor(process, cacheDir: () async => cache);
  });
  tearDown(() => cache.deleteSync(recursive: true));

  test('the command matches', () async {
    answer(_entry('a'));
    await extractor.extract('https://v.example.com/a');
    expect(process.commands.single, <String>[
      '--ignore-config',
      '--no-playlist',
      '--playlist-items', '1',
      '--dump-single-json',
      '--socket-timeout', '20',
      '--cache-dir', '${cache.path}/yt-dlp',
      '--extractor-args', 'youtube:formats=dashy',
      '--no-js-runtimes',
      '--',
      'https://v.example.com/a',
    ]);
  });

  test('every entry of a playlist is saved to its own file', () async {
    answer(<String, dynamic>{
      '_type': 'playlist',
      'entries': <Object?>[_entry('a'), null, _entry('b')],
    });
    final List<MediaInfo> found = await extractor.extract('https://x.test/');
    expect(found.map((MediaInfo m) => m.title), <String>['a', 'b']);
    for (final MediaInfo info in found) {
      final Map<String, dynamic> saved =
          jsonDecode(File(info.infoFilePath).readAsStringSync())
              as Map<String, dynamic>;
      expect(saved['title'], info.title);
    }
  });

  test('live and upcoming videos are reported as live', () async {
    for (final String status in <String>['is_live', 'is_upcoming']) {
      answer(<String, dynamic>{..._entry('a'), 'live_status': status});
      await expectLater(
        extractor.extract('https://x.test/'),
        _fails(MediaFailure.liveStream),
      );
    }
  });

  test('a page with nothing to download is unsupported', () async {
    answer(<String, dynamic>{'title': 'x', 'formats': <Object?>[]});
    await expectLater(
      extractor.extract('https://x.test/'),
      _fails(MediaFailure.unsupported),
    );
  });

  test('a page with only protected media says so', () async {
    answer(_entry('a', drm: true));
    await expectLater(
      extractor.extract('https://x.test/'),
      _fails(MediaFailure.drmProtected),
    );
  });

  test('a yt-dlp error is classified', () async {
    process.onRun =
        (_, _) => FakeYtDlpProcess.failed('ERROR: Unsupported URL: x');
    await expectLater(
      extractor.extract('https://x.test/'),
      _fails(MediaFailure.unsupported),
    );
  });

  group('YouTube without JavaScript', () {
    bool isQuick(List<String> args) => args.contains('--no-js-runtimes');

    /// Lets only the slow way, with JavaScript, find the video.
    void failQuickly(String error) => process.onRun = (List<String> args, _) =>
        isQuick(args)
            ? FakeYtDlpProcess.failed(error)
            : FakeYtDlpProcess.ok(jsonEncode(_entry('a')));

    test('is followed by a run with it when that may help', () async {
      failQuickly('ERROR: [youtube] a: This video is not available');
      final List<MediaInfo> found =
          await extractor.extract('https://youtu.be/a');
      expect(found.single.title, 'a');
      expect(process.commands.map(isQuick), <bool>[true, false]);
    });

    test('is enough to know that nothing else will help', () async {
      const Map<String, MediaFailure> errors = <String, MediaFailure>{
        'ERROR: [youtube] a: Private video. Sign in if you were given access':
            MediaFailure.privateVideo,
        'ERROR: [youtube] a: Premieres in 2 days': MediaFailure.liveStream,
        'ERROR: [youtube] a: Unable to download API page: timed out':
            MediaFailure.network,
      };
      for (final MapEntry<String, MediaFailure> error in errors.entries) {
        process.commands.clear();
        failQuickly(error.key);
        await expectLater(
          extractor.extract('https://youtu.be/a'),
          _fails(error.value),
        );
        expect(process.commands, hasLength(1), reason: error.key);
      }
    });

    test('is the only run for other sites', () async {
      failQuickly('ERROR: [generic] a: Unable to download webpage: HTTP Error 404');
      await expectLater(
        extractor.extract('https://x.test/'),
        _fails(MediaFailure.unknown),
      );
      expect(process.commands, hasLength(1));
    });

    test('is not followed by anything once cancelled', () async {
      final Completer<void> started = Completer<void>();
      final Completer<YtDlpResult> gate = Completer<YtDlpResult>();
      process.onRun = (_, _) {
        if (!started.isCompleted) started.complete();
        return gate.future;
      };
      final Future<void> done = expectLater(
        extractor.extract('https://youtu.be/a'),
        _fails(MediaFailure.cancelled),
      );
      await started.future;
      extractor.cancel();
      gate.complete(
        FakeYtDlpProcess.failed('ERROR: [youtube] a: This video is not available'),
      );
      await done;
      expect(process.commands, hasLength(1));
    });
  });

  group('an http link', () {
    List<String> addresses() =>
        process.commands.map((List<String> args) => args.last).toList();

    /// Answers over http only; https ends with [error].
    void failHttps(String error) => process.onRun = (List<String> args, _) =>
        args.last.startsWith('https:')
            ? FakeYtDlpProcess.failed(error)
            : FakeYtDlpProcess.ok(jsonEncode(_entry('a')));

    test('is read over https', () async {
      answer(_entry('a'));
      await extractor.extract('HTTP://v.example.com/a?u=http://b');
      expect(addresses(), <String>['https://v.example.com/a?u=http://b']);
    });

    test('is read as it is when the site has no working https', () async {
      const List<String> errors = <String>[
        "ERROR: [generic] a: Unable to download webpage: [SSL: WRONG_VERSION_NUMBER] wrong version number (_ssl.c:1082) (caused by SSLError('[SSL: WRONG_VERSION_NUMBER] wrong version number (_ssl.c:1082)')); please report this issue on  https://github.com/yt-dlp/yt-dlp/issues?q= , filling out the appropriate issue template. Confirm you are on the latest version using  yt-dlp -U",
        "ERROR: [generic] a: Unable to download webpage: [SSL: CERTIFICATE_VERIFY_FAILED] certificate verify failed: certificate has expired (_ssl.c:1082) (caused by CertificateVerifyError('[SSL: CERTIFICATE_VERIFY_FAILED] certificate verify failed: certificate has expired (_ssl.c:1082)'))",
        "ERROR: [generic] a: Unable to download webpage: [Errno 111] Connection refused (caused by TransportError('[Errno 111] Connection refused'))",
        "ERROR: [generic] a: Unable to download webpage: timed out (caused by TransportError('timed out'))",
      ];
      for (final String error in errors) {
        process.commands.clear();
        failHttps(error);
        final List<MediaInfo> found =
            await extractor.extract('http://v.example.com/a');
        expect(found.single.title, 'a');
        expect(
          addresses(),
          <String>['https://v.example.com/a', 'http://v.example.com/a'],
          reason: error,
        );
      }
    });

    test('is not read again when https worked or the site is gone', () async {
      const Map<String, MediaFailure> errors = <String, MediaFailure>{
        'ERROR: Unsupported URL: https://v.example.com/a':
            MediaFailure.unsupported,
        'ERROR: [generic] a: Unable to download webpage: [Errno 7] No address associated with hostname':
            MediaFailure.network,
      };
      for (final MapEntry<String, MediaFailure> error in errors.entries) {
        process.commands.clear();
        failHttps(error.key);
        await expectLater(
          extractor.extract('http://v.example.com/a'),
          _fails(error.value),
        );
        expect(addresses(), <String>['https://v.example.com/a']);
      }
    });
  });

  test('an https link is never read over http', () async {
    process.onRun = (_, _) => FakeYtDlpProcess.failed(
      "ERROR: [generic] a: Unable to download webpage: timed out (caused by TransportError('timed out'))",
    );
    await expectLater(
      extractor.extract('https://v.example.com/a'),
      _fails(MediaFailure.network),
    );
    expect(process.commands, hasLength(1));
  });

  test('no answer or garbage is an unknown failure', () async {
    for (final String output in <String>['null', 'not json', '']) {
      process.onRun = (_, _) => FakeYtDlpProcess.ok(output);
      await expectLater(
        extractor.extract('https://x.test/'),
        _fails(MediaFailure.unknown),
      );
    }
  });

  test('cancel ends the running extraction only', () async {
    final Completer<YtDlpResult> gate = Completer<YtDlpResult>();
    process.onRun = (_, _) => gate.future;
    final Future<void> first = expectLater(
      extractor.extract('https://x.test/1'),
      _fails(MediaFailure.cancelled),
    );
    await pumpEventQueue();
    extractor.cancel();
    answer(_entry('b'));
    final List<MediaInfo> second = await extractor.extract('https://x.test/2');
    gate.complete(FakeYtDlpProcess.ok(jsonEncode(_entry('a'))));
    await first;
    expect(process.cancels, 1);
    expect(second.single.title, 'b');
  });

  test('cancelling before yt-dlp starts does not run it', () async {
    final Future<void> done = expectLater(
      extractor.extract('https://x.test/1'),
      _fails(MediaFailure.cancelled),
    );
    extractor.cancel();
    await done;
    expect(process.commands, isEmpty);
  });

  test('details older than two days are deleted', () async {
    answer(_entry('a'));
    final DateTime old = DateTime.now().subtract(const Duration(days: 3));
    final File stale = File('${cache.path}/media/info_1.json')
      ..createSync(recursive: true)
      ..setLastModifiedSync(old);
    final File recent = File('${cache.path}/media/info_2.json')..createSync();
    await extractor.extract('https://x.test/');
    expect(stale.existsSync(), isFalse);
    expect(recent.existsSync(), isTrue);
  });
}
