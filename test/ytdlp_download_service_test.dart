import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:downloader/domain/download_job.dart';
import 'package:downloader/domain/i_media_downloader.dart';
import 'package:downloader/domain/i_media_extractor.dart';
import 'package:downloader/domain/media_info.dart';
import 'package:downloader/infrastructure/ytdlp_download_service.dart';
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

/// Notes the names of files deleted through [File], and can refuse one.
base class _RecordedDeletes extends IOOverrides {
  _RecordedDeletes(this.deleted, {this.refuse});

  final List<String> deleted;
  final String? refuse;

  @override
  File createFile(String path) => _RecordedFile(super.createFile(path), this);
}

class _RecordedFile extends Fake implements File {
  _RecordedFile(this._file, this._log);

  final File _file;
  final _RecordedDeletes _log;

  @override
  String get path => _file.path;

  @override
  Future<bool> exists() => _file.exists();

  @override
  Future<String> readAsString({Encoding encoding = utf8}) =>
      _file.readAsString(encoding: encoding);

  @override
  void writeAsStringSync(
    String contents, {
    FileMode mode = FileMode.write,
    Encoding encoding = utf8,
    bool flush = false,
  }) => _file.writeAsStringSync(
    contents,
    mode: mode,
    encoding: encoding,
    flush: flush,
  );

  @override
  Future<FileSystemEntity> delete({bool recursive = false}) {
    final String name = path.split('/').last;
    if (name == _log.refuse) {
      throw FileSystemException('Deletion failed', path);
    }
    _log.deleted.add(name);
    return _file.delete(recursive: recursive);
  }
}

void main() {
  late Directory cache;
  late Directory files;
  late File info;
  late FakeYtDlpProcess process;
  late YtDlpDownloadService service;
  late List<MediaProgress> seen;

  MediaDownloadJob job({
    MediaOptionKind kind = MediaOptionKind.video,
    String selector = '137+140/b',
    String? infoPath,
  }) => MediaDownloadJob(
    id: 'j1',
    title: 't',
    pageUrl: 'https://v.example.com/a',
    infoFilePath: infoPath ?? info.path,
    formatSelector: selector,
    kind: kind,
  );

  Directory folder() => Directory('${files.path}/media/j1');

  void produce(String name) =>
      File('${folder().path}/$name').writeAsStringSync('x');

  Future<String> download(MediaDownloadJob job) =>
      service.download(job, onProgress: seen.add);

  List<double?> fractions() =>
      seen.map((MediaProgress p) => p.fraction).toList();

  setUp(() {
    cache = Directory.systemTemp.createTempSync('ytdl_cache');
    files = Directory.systemTemp.createTempSync('ytdl_files');
    info = File('${files.path}/info.json')..writeAsStringSync('{}');
    process = FakeYtDlpProcess()
      ..onRun = (_, _) {
        produce('media.mp4');
        return FakeYtDlpProcess.ok('');
      };
    service = YtDlpDownloadService(
      process,
      cacheDir: () async => cache,
      filesDir: () async => files,
    );
    seen = <MediaProgress>[];
  });
  tearDown(() {
    cache.deleteSync(recursive: true);
    files.deleteSync(recursive: true);
  });

  group('command', () {
    List<String> common() => <String>[
      '--ignore-config',
      '--no-playlist',
      '-f', '137+140/b',
      '-N', '4',
      '--no-mtime',
      '--newline',
      '--abort-on-error',
      '--abort-on-unavailable-fragments',
      '--verbose',
      '--socket-timeout', '20',
      '--cache-dir', '${cache.path}/yt-dlp',
      '--extractor-args', 'youtube:formats=dashy',
      '--progress-template',
      'download:VDL|%(progress.status)s|%(progress.downloaded_bytes)s|%(progress.total_bytes)s|%(progress.total_bytes_estimate)s|%(info.format_id)s',
      '--progress-template',
      'postprocess:VPP|%(progress.status)s|%(progress.postprocessor)s',
      '-o', '${folder().path}/media.%(ext)s',
    ];

    test('video', () async {
      await download(job());
      expect(process.commands.single, <String>[
        ...common(),
        '--merge-output-format', 'mp4/webm/mkv',
        '--load-info-json', info.path,
      ]);
    });

    test('audio only', () async {
      await download(job(kind: MediaOptionKind.audio));
      expect(process.commands.single, <String>[
        ...common(),
        '-x', '--audio-format', 'm4a',
        '--load-info-json', info.path,
      ]);
    });

    test('without saved details the page is read again', () async {
      info.deleteSync();
      await download(job());
      expect(process.commands.single, <String>[
        ...common(),
        '--merge-output-format', 'mp4/webm/mkv',
        '--playlist-items', '1',
        '--',
        'https://v.example.com/a',
      ]);
    });
  });

  group('progress', () {
    Future<void> emit(List<String> lines, {String selector = '137+140/b'}) {
      process.onRun = (_, void Function(String) emit) {
        lines.forEach(emit);
        produce('media.mp4');
        return FakeYtDlpProcess.ok('');
      };
      return download(job(selector: selector));
    }

    test('one stream fills the bar', () async {
      await emit(<String>[
        'VDL|downloading|50|100|NA|18',
        '[download] noise',
        'VDL|finished|100|100|NA|18',
      ], selector: '18/b');
      expect(fractions(), <double>[0.5, 1]);
    });

    test('unknown totals fall back to the estimate, then to silence', () async {
      await emit(<String>[
        'VDL|downloading|50|NA|200.5|18',
        'VDL|downloading|60|NA|NA|18',
        'VDL|downloading|x|y|z|18',
      ], selector: '18/b');
      expect(fractions().single, closeTo(0.25, 0.001));
    });

    test('video then sound', () async {
      await emit(<String>[
        'VDL|downloading|50|100|NA|137',
        'VDL|finished|100|100|NA|137',
        'VDL|downloading|50|100|NA|140',
        'VDL|finished|100|100|NA|140',
        'VPP|started|Merger',
      ]);
      expect(fractions(), <Object?>[
        closeTo(0.475, 0.001),
        closeTo(0.95, 0.001),
        closeTo(0.975, 0.001),
        closeTo(1, 0.001),
        null,
      ]);
    });

    test('never goes back', () async {
      await emit(<String>[
        'VDL|downloading|50|NA|100|18',
        'VDL|downloading|55|NA|200|18',
      ], selector: '18/b');
      expect(fractions(), <double>[0.5]);
    });

    test('extracting sound counts as merging', () async {
      await emit(<String>['VPP|started|ExtractAudio', 'VPP|started|MoveFiles']);
      expect(fractions(), <Object?>[null]);
    });
  });

  test('returns the finished file, not the partial ones', () async {
    process.onRun = (_, _) {
      produce('media.f137.mp4');
      produce('media.webm.part');
      produce('media.webm.ytdl');
      produce('media.mkv');
      return FakeYtDlpProcess.ok('');
    };
    expect(await download(job()), '${folder().path}/media.mkv');
  });

  test('no file is an unknown failure', () async {
    process.onRun = (_, _) => FakeYtDlpProcess.ok('');
    await expectLater(download(job()), _fails(MediaFailure.unknown));
  });

  test('partial files are kept for a retry after a network failure', () async {
    process.onRun = (_, _) {
      produce('media.mp4.part');
      return FakeYtDlpProcess.failed('ERROR: The read operation timed out');
    };
    await expectLater(download(job()), _fails(MediaFailure.network));
    expect(folder().existsSync(), isTrue);
    await service.discard(job());
    expect(folder().existsSync(), isFalse);
  });

  test('discard deletes the info file inside media dir only', () async {
    final File mediaInfo = File('${files.path}/media/info_1.json')
      ..createSync(recursive: true)
      ..writeAsStringSync('{}');
    folder().createSync(recursive: true);
    produce('media.mp4.part');
    await service.discard(job(infoPath: mediaInfo.path));
    expect(folder().existsSync(), isFalse);
    expect(mediaInfo.existsSync(), isFalse);

    folder().createSync(recursive: true);
    await service.discard(job(infoPath: info.path));
    expect(folder().existsSync(), isFalse);
    expect(info.existsSync(), isTrue);
  });

  test('a full disk is reported and the partial files are removed', () async {
    process.onRun = (_, _) {
      produce('media.mp4.part');
      return FakeYtDlpProcess.failed(
        'ERROR: unable to write data: [Errno 28] No space left on device',
      );
    };
    await expectLater(download(job()), _fails(MediaFailure.noSpace));
    expect(folder().existsSync(), isFalse);
  });

  test('a full disk keeps the info file for a retry', () async {
    final File mediaInfo = File('${files.path}/media/info_1.json')
      ..createSync(recursive: true)
      ..writeAsStringSync('{}');
    process.onRun = (_, _) => FakeYtDlpProcess.failed(
      'ERROR: unable to write data: [Errno 28] No space left on device',
    );
    await expectLater(
      download(job(infoPath: mediaInfo.path)),
      _fails(MediaFailure.noSpace),
    );
    expect(folder().existsSync(), isFalse);
    expect(mediaInfo.existsSync(), isTrue);

    process.onRun = (_, _) => throw const FileSystemException(
      'write',
      '',
      OSError('No space left on device', 28),
    );
    await expectLater(
      download(job(infoPath: mediaInfo.path)),
      _fails(MediaFailure.noSpace),
    );
    expect(folder().existsSync(), isFalse);
    expect(mediaInfo.existsSync(), isTrue);
  });

  test('discard without an info file deletes only the folder', () async {
    final File mediaInfo = File('${files.path}/media/info_1.json')
      ..createSync(recursive: true)
      ..writeAsStringSync('{}');
    folder().createSync(recursive: true);
    await service.discard(job(infoPath: ''));
    expect(folder().existsSync(), isFalse);
    expect(mediaInfo.existsSync(), isTrue);
  });

  test('a disk that fills up while merging is recognised', () async {
    process.onRun = (_, _) {
      produce('media.f137.mp4');
      return FakeYtDlpProcess.failed(
        '[debug] ffmpeg version 7.1\n'
        'av_interleaved_write_frame(): No space left on device\n'
        'Conversion failed!\n'
        'ERROR: Postprocessing: Conversion failed!\n',
      );
    };
    await expectLater(download(job()), _fails(MediaFailure.noSpace));
    expect(folder().existsSync(), isFalse);
  });

  test('cancel stops yt-dlp and removes the folder', () async {
    final Completer<YtDlpResult> gate = Completer<YtDlpResult>();
    process.onRun = (_, _) => gate.future;
    final Future<void> done =
        expectLater(download(job()), _fails(MediaFailure.cancelled));
    await pumpEventQueue();
    service.cancel();
    gate.complete(FakeYtDlpProcess.failed(''));
    await done;
    expect(process.cancels, 1);
    expect(folder().existsSync(), isFalse);
  });

  group('sound left by a cut conversion', () {
    late bool m4aAtStart;
    late bool sourceAtStart;

    Future<void> resume(MediaOptionKind kind, List<String> files) async {
      folder().createSync(recursive: true);
      files.forEach(produce);
      process.onRun = (_, _) {
        m4aAtStart = File('${folder().path}/media.m4a').existsSync();
        sourceAtStart = files
            .where((String name) => name != 'media.m4a')
            .every((String name) => File('${folder().path}/$name').existsSync());
        produce('media.m4a');
        return FakeYtDlpProcess.ok('');
      };
      await download(job(kind: kind));
    }

    test('is deleted while the downloaded sound is still there', () async {
      for (final String source in <String>['media.webm', 'media.mp4']) {
        await resume(MediaOptionKind.audio, <String>[source, 'media.m4a']);
        expect(m4aAtStart, isFalse, reason: source);
        expect(sourceAtStart, isTrue, reason: source);
        folder().deleteSync(recursive: true);
      }
    });

    test('is kept when it is the only file, so it is complete', () async {
      await resume(MediaOptionKind.audio, <String>['media.m4a']);
      expect(m4aAtStart, isTrue);
    });

    test('is not looked for in a video download', () async {
      await resume(MediaOptionKind.video, <String>['media.webm', 'media.m4a']);
      expect(m4aAtStart, isTrue);
    });
  });

  group('damaged .ytdl cleanup', () {
    test('deletes the .ytdl last, so a cut cleanup starts over', () async {
      folder().createSync(recursive: true);
      produce('media.f137.mp4.part');
      produce('media.f137.mp4.part-Frag3');
      produce('media.f137.mp4.ytdl');
      final List<String> deleted = <String>[];
      await IOOverrides.runWithIOOverrides(
        () => download(job()),
        _RecordedDeletes(deleted),
      );
      expect(deleted, hasLength(3));
      expect(deleted.last, 'media.f137.mp4.ytdl');
    });

    test('does not run yt-dlp when a part file cannot be deleted', () async {
      folder().createSync(recursive: true);
      produce('media.f137.mp4.part');
      produce('media.f137.mp4.ytdl');
      await IOOverrides.runWithIOOverrides(
        () => expectLater(download(job()), _fails(MediaFailure.unknown)),
        _RecordedDeletes(<String>[], refuse: 'media.f137.mp4.part'),
      );
      expect(process.commands, isEmpty);
      expect(
        File('${folder().path}/media.f137.mp4.ytdl').existsSync(),
        isTrue,
      );
    });

    for (final (String label, String content) in <(String, String)>[
      ('truncated json', '{"downloader":{"current_fragment":'),
      ('empty file', ''),
      ('non-object json', '[]'),
      ('missing downloader key', '{}'),
      ('missing fragment index', '{"downloader":{"current_fragment":{}}}'),
      ('non-numeric index', '{"downloader":{"current_fragment":{"index":"x"}}}'),
    ]) {
      test('deletes $label and matching part files before running', () async {
        folder().createSync(recursive: true);
        final File badYtdl = File('${folder().path}/media.f137.mp4.ytdl')
          ..writeAsStringSync(content);
        final File badPart = File('${folder().path}/media.f137.mp4.part')
          ..writeAsStringSync('half');
        final File badFrag = File('${folder().path}/media.f137.mp4.part-Frag3')
          ..writeAsStringSync('frag');
        final File goodYtdl = File('${folder().path}/media.f140.m4a.ytdl')
          ..writeAsStringSync(
            '{"downloader":{"current_fragment":{"index":2},"fragment_count":5}}',
          );
        final File goodPart = File('${folder().path}/media.f140.m4a.part')
          ..writeAsStringSync('ok');

        bool badDeletedBeforeRun = false;
        bool goodKeptBeforeRun = false;
        process.onRun = (_, _) {
          badDeletedBeforeRun = !badYtdl.existsSync() &&
              !badPart.existsSync() &&
              !badFrag.existsSync();
          goodKeptBeforeRun = goodYtdl.existsSync() && goodPart.existsSync();
          produce('media.mp4');
          return FakeYtDlpProcess.ok('');
        };

        expect(await download(job()), '${folder().path}/media.mp4');
        expect(badDeletedBeforeRun, isTrue);
        expect(goodKeptBeforeRun, isTrue);
      });
    }
  });
}
