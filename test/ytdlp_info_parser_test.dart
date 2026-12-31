import 'dart:convert';
import 'dart:io';

import 'package:downloader/domain/media_info.dart';
import 'package:downloader/infrastructure/ytdlp_info_parser.dart';
import 'package:flutter_test/flutter_test.dart';

Map<String, dynamic> _fixture(String name) =>
    jsonDecode(File('test/fixtures/ytdlp/$name.json').readAsStringSync())
        as Map<String, dynamic>;

MediaInfo? _parse(Map<String, dynamic> entry) =>
    YtDlpInfoParser.parseEntry(entry, infoFilePath: '/tmp/info.json');

List<String> _labels(MediaInfo? info) =>
    info!.options.map((MediaOption o) => o.label).toList();

/// An entry holding only [formats].
MediaInfo? _parseFormats(List<Map<String, dynamic>> formats) =>
    _parse(<String, dynamic>{'title': 't', 'formats': formats});

Map<String, dynamic> _video(String id, {
  int height = 1080,
  int? width = 1920,
  num fps = 30,
  String vcodec = 'avc1',
  String acodec = 'none',
  String ext = 'mp4',
  num tbr = 1000,
  String? note,
  int? language,
  int? preference,
}) => <String, dynamic>{
  'format_id': id,
  'ext': ext,
  'vcodec': vcodec,
  'acodec': acodec,
  'width': width,
  'height': height,
  'fps': fps,
  'tbr': tbr,
  'format_note': note,
  'language_preference': language,
  'preference': preference,
};

Map<String, dynamic> _audio(String id, {
  String ext = 'm4a',
  num abr = 128,
  int? preference,
}) => <String, dynamic>{
  'format_id': id,
  'ext': ext,
  'vcodec': 'none',
  'acodec': 'mp4a',
  'abr': abr,
  'language_preference': preference,
};

void main() {
  group('YtDlpInfoParser.parseEntry', () {
    test('reads title, page, thumbnail and duration', () {
      final MediaInfo info = _parse(_fixture('youtube'))!;
      expect(info.title, 'فيديو تجريبي');
      expect(info.pageUrl, 'https://www.youtube.com/watch?v=abc');
      expect(info.thumbnailUrl, 'https://i.ytimg.com/vi/abc/hq.jpg');
      expect(info.duration, const Duration(seconds: 212));
      expect(info.infoFilePath, '/tmp/info.json');
    });

    test('builds videoKey from extractor_key and id in archive format', () {
      final MediaInfo info = _parse(<String, dynamic>{
        ..._fixture('youtube'),
        'extractor_key': 'Youtube',
        'id': 'abc123',
      })!;
      expect(info.videoKey, 'youtube abc123');
    });

    test('falls back to ie_key for videoKey and accepts numeric id', () {
      final MediaInfo info = _parse(<String, dynamic>{
        ..._fixture('youtube'),
        'ie_key': 'Vimeo',
        'id': 42,
      })!;
      expect(info.videoKey, 'vimeo 42');
    });

    test('generic videos on different sites with the same id differ', () {
      Map<String, dynamic> genericOn(String site) => <String, dynamic>{
        ..._fixture('youtube'),
        'extractor_key': 'Generic',
        'webpage_url': 'https://$site/watch/index.html',
        'id': 'index',
      };
      final String? first = _parse(genericOn('one.test'))!.videoKey;
      final String? second = _parse(genericOn('two.test'))!.videoKey;
      expect(first, isNotNull);
      expect(second, isNotNull);
      expect(first, isNot(second));
    });

    test('generic videos on one page do not share a key', () {
      Map<String, dynamic> genericOnPage(String id, String mediaUrl) =>
          <String, dynamic>{
            ..._fixture('youtube'),
            'extractor_key': 'Generic',
            'webpage_url': 'https://site.test/page.html',
            'id': id,
            'url': mediaUrl,
          };
      final String? first = _parse(
        genericOnPage('index', 'https://cdn.test/a.mp4?id=1'),
      )!.videoKey;
      final String? second = _parse(
        genericOnPage('index', 'https://cdn.test/a.mp4?id=2'),
      )!.videoKey;
      expect(first, isNotNull);
      expect(second, isNotNull);
      expect(first, isNot(second));
    });

    test('generic keys keep the query that identifies the video', () {
      Map<String, dynamic> genericOn(String pageUrl) => <String, dynamic>{
        ..._fixture('youtube'),
        'extractor_key': 'Generic',
        'webpage_url': pageUrl,
        'id': 'index',
      };
      final String? first =
          _parse(genericOn('https://site.test/index.html?id=1'))!.videoKey;
      final String? second =
          _parse(genericOn('https://site.test/index.html?id=2'))!.videoKey;
      expect(first, isNotNull);
      expect(second, isNotNull);
      expect(first, isNot(second));
    });

    test('the same generic link gets the same key every time', () {
      Map<String, dynamic> generic() => <String, dynamic>{
        ..._fixture('youtube'),
        'extractor_key': 'Generic',
        'webpage_url': 'https://site.test/index.html?id=1',
        'id': 'index',
      };
      final String? first = _parse(generic())!.videoKey;
      final String? second = _parse(generic())!.videoKey;
      expect(first, isNotNull);
      expect(first, second);
    });

    test('rotated media signatures do not change a generic key', () {
      Map<String, dynamic> generic(String mediaUrl) => <String, dynamic>{
        ..._fixture('youtube'),
        'extractor_key': 'Generic',
        'webpage_url': 'https://site.test/page.html',
        'id': 'index',
        'url': mediaUrl,
      };
      final String? first = _parse(
        generic(
          'https://cdn.test/a.mp4?id=1&expires=100&sig=old&token=one',
        ),
      )!.videoKey;
      final String? second = _parse(
        generic(
          'https://cdn.test/a.mp4?id=1&x-amz-date=now&expires=200'
          '&signature=new&token=two',
        ),
      )!.videoKey;
      final String? third = _parse(
        generic('https://cdn.test/a.mp4?id=1#t=10'),
      )!.videoKey;
      expect(first, isNotNull);
      expect(first, second);
      expect(first, third);
    });

    test('a generic video without a page address has no key', () {
      final Map<String, dynamic> entry = <String, dynamic>{
        ..._fixture('youtube'),
        'extractor_key': 'Generic',
        'id': 'index',
      }..remove('webpage_url')..remove('original_url');
      expect(_parse(entry)!.videoKey, isNull);
    });

    test('leaves videoKey null when extractor or id is missing', () {
      expect(_parse(_fixture('youtube'))!.videoKey, isNull);
      expect(
        _parse(<String, dynamic>{
          ..._fixture('youtube'),
          'extractor_key': 'Youtube',
        })!.videoKey,
        isNull,
      );
      expect(
        _parse(<String, dynamic>{
          ..._fixture('youtube'),
          'id': 'abc123',
        })!.videoKey,
        isNull,
      );
    });

    test('tells a real quality from a label that only names the format', () {
      String? qualityOf(MediaOptionKind kind, String label) => MediaOption(
        kind: kind,
        label: label,
        container: 'MP4',
        formatSelector: 'b',
      ).quality;
      expect(qualityOf(MediaOptionKind.video, '720p'), '720p');
      expect(qualityOf(MediaOptionKind.video, '1080p60'), '1080p60');
      expect(qualityOf(MediaOptionKind.video, 'HLS-1'), isNull);
      expect(qualityOf(MediaOptionKind.audio, 'Audio only'), isNull);
    });

    test('lists each quality once, best first, then audio', () {
      expect(
        _labels(_parse(_fixture('youtube'))),
        <String>['1080p', '720p', '360p', 'Audio only'],
      );
    });

    test('prefers H.264 and pairs it with sound, with exact fallbacks', () {
      final MediaOption best = _parse(_fixture('youtube'))!.options.first;
      expect(
        best.formatSelector,
        '137+140/bv*[height<=1080]+ba/b[height<=1080]/b',
      );
      expect(best.container, 'MP4');
      expect(best.sizeBytes, 83400000);
    });

    test('a format that already has sound is used alone', () {
      final MediaOption option = _parse(_fixture('youtube'))!.options[2];
      expect(option.formatSelector, '18/b[height<=360]/b');
      expect(option.sizeBytes, 13000000);
    });

    test('a silent format takes any sound yt-dlp finds before going alone', () {
      final MediaOption option = _parseFormats(<Map<String, dynamic>>[
        // Not a type the app offers by itself, so it is not named here.
        _audio('snd', ext: 'aac'),
        _video('720', height: 720, width: 1280),
      ])!.options.first;
      expect(option.label, '720p');
      expect(
        option.formatSelector,
        '720+ba/720/bv*[height<=720]+ba/b[height<=720]/b',
      );
    });

    test('never picks a dubbed track over the original', () {
      for (final MediaOption option in _parse(_fixture('youtube'))!.options) {
        expect(option.formatSelector, isNot(contains('140-1')));
      }
    });

    test('offers sound alone as M4A', () {
      final MediaOption audio = _parse(_fixture('youtube'))!.options.last;
      expect(audio.kind, MediaOptionKind.audio);
      expect(audio.container, 'M4A');
      expect(audio.formatSelector, '140/ba[ext=m4a]/ba/b');
      expect(audio.sizeBytes, 3400000);
    });

    test('names a vertical video by its shorter side', () {
      final MediaInfo info = _parse(_fixture('vertical'))!;
      expect(_labels(info).first, '1080p');
      // yt-dlp compares the real height.
      expect(info.options.first.formatSelector, contains('[height<=1920]'));
      expect(info.options.first.sizeBytes, isNull);
    });

    test('names qualities without dimensions by their id', () {
      final MediaInfo info = _parse(_fixture('facebook'))!;
      expect(_labels(info), <String>['HD', 'SD', 'Audio only']);
      expect(info.options.map((MediaOption o) => o.sizeBytes), everyElement(isNull));
      expect(info.options.first.formatSelector, 'hd/b');
    });

    test('a wide film keeps the quality name the site gives it', () {
      expect(
        _labels(_parseFormats(<Map<String, dynamic>>[
          _video('137', height: 800, note: '1080p'),
        ])),
        <String>['1080p'],
      );
    });

    test('high frame rates are a quality of their own', () {
      expect(
        _labels(_parseFormats(<Map<String, dynamic>>[
          _video('1', acodec: 'mp4a'),
          _video('2', acodec: 'mp4a', fps: 59.94),
        ])),
        <String>['1080p60', '1080p', 'Audio only'],
      );
    });

    test('within a quality the higher bitrate wins', () {
      expect(
        _parseFormats(<Map<String, dynamic>>[
          _video('high', tbr: 3000),
          _video('low', tbr: 1000),
        ])!.options.single.formatSelector,
        startsWith('high'),
      );
    });

    test('WebM video gets WebM sound, so phones can play the result', () {
      final MediaOption option = _parseFormats(<Map<String, dynamic>>[
        _audio('140', preference: 10),
        _audio('251', ext: 'webm', preference: 10),
        _audio('251-dub', ext: 'webm', abr: 200, preference: -1),
        _video('313', height: 2160, ext: 'webm', vcodec: 'vp9'),
      ])!.options.first;
      expect(option.formatSelector, startsWith('313+251/'));
      expect(option.container, 'WEBM');
    });

    test('WebM video with only a dub in WebM keeps the original sound', () {
      final MediaOption option = _parseFormats(<Map<String, dynamic>>[
        _audio('140', preference: 10),
        _audio('251-dub', ext: 'webm', preference: -1),
        _video('313', ext: 'webm', vcodec: 'vp9'),
      ])!.options.first;
      expect(option.formatSelector, startsWith('313+140/'));
      expect(option.container, 'MKV');
    });

    test('a dub inside the video loses to the original sound', () {
      final Map<String, dynamic> silent = _video('137', tbr: 4000);
      final Map<String, dynamic> dubbed =
          _video('96-0', acodec: 'mp4a', tbr: 4700, language: -1);
      final Map<String, dynamic> original =
          _video('96-1', acodec: 'mp4a', tbr: 4690, language: 10);
      expect(
        _parseFormats(<Map<String, dynamic>>[
          _audio('140-1', preference: 10),
          silent,
          original,
          dubbed,
        ])!.options.first.formatSelector,
        startsWith('96-1/'),
      );
      expect(
        _parseFormats(<Map<String, dynamic>>[
          _audio('140-1', preference: 10),
          silent,
          dubbed,
        ])!.options.first.formatSelector,
        startsWith('137+140-1/'),
      );
    });

    test('a damaged stream loses to a whole one', () {
      expect(
        _parseFormats(<Map<String, dynamic>>[
          _video('whole', tbr: 1000),
          _video('damaged', tbr: 3000, preference: -10),
        ])!.options.single.formatSelector,
        startsWith('whole'),
      );
    });

    test('an audio page offers only sound', () {
      expect(
        _labels(_parseFormats(<Map<String, dynamic>>[
          <String, dynamic>{'format_id': '0', 'ext': 'mp3'},
        ])),
        <String>['Audio only'],
      );
    });

    test('protected media and pictures give nothing', () {
      expect(_parse(_fixture('drm')), isNull);
      expect(_parse(_fixture('image')), isNull);
      expect(_parse(<String, dynamic>{'title': 'x'}), isNull);
    });

    test('tells protected media from an empty page', () {
      expect(YtDlpInfoParser.isDrmOnly(_fixture('drm')), isTrue);
      expect(YtDlpInfoParser.isDrmOnly(_fixture('image')), isFalse);
      expect(YtDlpInfoParser.isDrmOnly(<String, dynamic>{}), isFalse);
    });
  });
}
