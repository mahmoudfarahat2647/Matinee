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
