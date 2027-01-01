import 'dart:convert';
import 'dart:io';

import 'package:downloader/presentation/browser/browser_tab.dart';
import 'package:flutter_test/flutter_test.dart';

Future<bool> _hasNode() async {
  try {
    final ProcessResult result = await Process.run('node', <String>[
      '--version',
    ]);
    return result.exitCode == 0;
  } on ProcessException {
    return false;
  }
}

Future<List<Map<String, dynamic>>> _runPlayersJs(String setupJs) async {
  final String script = '''
var window = { innerWidth: 400, innerHeight: 800 };
function getComputedStyle(el) {
  return { visibility: el.visibility || 'visible' };
}
var videos = [];
var iframes = [];
var document = {
  querySelectorAll: function(sel) {
    if (sel === 'video') return videos;
    if (sel === 'iframe') return iframes;
    return [];
  }
};
$setupJs
var out = ${kPagePlayersJs.trim()}
process.stdout.write(String(out));
''';
  final ProcessResult result = await Process.run('node', <String>['-e', script]);
  expect(result.exitCode, 0, reason: result.stderr.toString());
  final List<dynamic> decoded =
      jsonDecode(result.stdout.toString()) as List<dynamic>;
  return decoded
      .map((dynamic e) => Map<String, dynamic>.from(e as Map<dynamic, dynamic>))
      .toList();
}

void main() {
  group('kPagePlayersJs', () {
    test(
      'reports half-visible videos and omits off-screen, hidden, or empty ones',
      () async {
        if (!await _hasNode()) {
          markTestSkipped('Node.js is not installed');
          return;
        }

        final List<Map<String, dynamic>> result = await _runPlayersJs('''
videos = [
  {
    currentSrc: 'https://cdn.example/half.mp4',
    src: '',
    paused: true,
    ended: false,
    getBoundingClientRect: function() { return { left: 0, right: 200, top: 700, bottom: 900, width: 200, height: 200 }; },
    querySelectorAll: function() { return []; }
  },
  {
    currentSrc: 'https://cdn.example/below.mp4',
    src: '',
    paused: false,
    ended: false,
    getBoundingClientRect: function() { return { left: 0, right: 200, top: 900, bottom: 1100, width: 200, height: 200 }; },
    querySelectorAll: function() { return []; }
  },
  {
    currentSrc: 'https://cdn.example/hidden.mp4',
    src: '',
    visibility: 'hidden',
    paused: false,
    ended: false,
    getBoundingClientRect: function() { return { left: 0, right: 200, top: 100, bottom: 300, width: 200, height: 200 }; },
    querySelectorAll: function() { return []; }
  },
  {
    currentSrc: 'https://cdn.example/empty.mp4',
    src: '',
    paused: false,
    ended: false,
    getBoundingClientRect: function() { return { left: 0, right: 0, top: 100, bottom: 100, width: 0, height: 0 }; },
    querySelectorAll: function() { return []; }
  }
];
''');
        expect(result.length, 1);
        expect(result.single['urls'], <String>['https://cdn.example/half.mp4']);
        expect(result.single['fraction'], 0.5);
        expect(result.single['area'], 20000);
        expect(result.single['playing'], isFalse);
      },
    );

    test(
      'picks currentSrc, else src, else child sources, and treats ended as not playing',
      () async {
        if (!await _hasNode()) {
          markTestSkipped('Node.js is not installed');
          return;
        }

        final List<Map<String, dynamic>> result = await _runPlayersJs('''
function box() { return { left: 0, right: 100, top: 0, bottom: 100, width: 100, height: 100 }; }
videos = [
  {
    currentSrc: 'https://cdn.example/cur.mp4',
    src: 'https://cdn.example/src.mp4',
    paused: false,
    ended: false,
    getBoundingClientRect: box,
    querySelectorAll: function() { return [{ src: 'https://cdn.example/child.mp4' }]; }
  },
  {
    currentSrc: '',
    src: 'https://cdn.example/src-only.mp4',
    paused: false,
    ended: true,
    getBoundingClientRect: box,
    querySelectorAll: function() { return [{ src: 'https://cdn.example/child.mp4' }]; }
  },
  {
    currentSrc: '',
    src: '',
    paused: true,
    ended: false,
    getBoundingClientRect: box,
    querySelectorAll: function() { return [{ src: 'https://cdn.example/s1.mp4' }, { src: '' }, { src: 'https://cdn.example/s2.mp4' }]; }
  }
];
''');
        expect(result.length, 3);
        expect(result[0]['urls'], <String>['https://cdn.example/cur.mp4']);
        expect(result[0]['playing'], isTrue);
        expect(result[1]['urls'], <String>['https://cdn.example/src-only.mp4']);
        expect(result[1]['playing'], isFalse);
        expect(result[2]['urls'], <String>[
          'https://cdn.example/s1.mp4',
          'https://cdn.example/s2.mp4',
        ]);
      },
    );

    test(
      'lists frames with a video or fullscreen/autoplay and skips other frames',
      () async {
        if (!await _hasNode()) {
          markTestSkipped('Node.js is not installed');
          return;
        }

        final List<Map<String, dynamic>> result = await _runPlayersJs('''
function box() { return { left: 0, right: 300, top: 0, bottom: 200, width: 300, height: 200 }; }
iframes = [
  {
    contentDocument: { querySelector: function(s) { return s === 'video' ? {} : null; } },
    allowFullscreen: false,
    getAttribute: function() { return ''; },
    getBoundingClientRect: box
  },
  {
    contentDocument: null,
    allowFullscreen: true,
    getAttribute: function() { return ''; },
    getBoundingClientRect: box
  },
  {
    contentDocument: null,
    allowFullscreen: false,
    getAttribute: function(name) { return name === 'allow' ? 'autoplay' : ''; },
    getBoundingClientRect: box
  },
  {
    contentDocument: null,
    allowFullscreen: false,
    getAttribute: function(name) { return name === 'allow' ? 'encrypted-media; picture-in-picture' : ''; },
    getBoundingClientRect: box
  },
  {
    contentDocument: null,
    allowFullscreen: false,
    getAttribute: function() { return ''; },
    getBoundingClientRect: box
  }
];
''');
        expect(result.length, 3);
        for (final Map<String, dynamic> frame in result) {
          expect(frame['urls'], isEmpty);
          expect(frame['playing'], isFalse);
        }
      },
    );
  });
}
