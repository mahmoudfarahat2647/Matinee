import 'dart:convert';
import 'dart:io';

import 'package:downloader/presentation/browser/browser_tab.dart';
import 'package:flutter_test/flutter_test.dart';

/// Builds elements the way a page 400 wide and 800 high would show them.
const String _fakePage = '''
function el(x, y, w, h, more) {
  var e = {
    paused: true, ended: false, currentSrc: '', src: '', sources: [],
    visibility: 'visible', allow: '',
    getBoundingClientRect: function() {
      return {left: x, top: y, right: x + w, bottom: y + h,
        width: w, height: h};
    },
    querySelectorAll: function() { return e.sources; },
    getAttribute: function(name) { return name === 'allow' ? e.allow : null; }
  };
  for (var k in more) e[k] = more[k];
  return e;
}
var window = {innerWidth: 400, innerHeight: 800};
function getComputedStyle(e) { return {visibility: e.visibility}; }
var page = {video: [], iframe: []};
var document = {querySelectorAll: function(tag) { return page[tag]; }};
''';

/// Runs [kPagePlayersJs] on a page set up by [setUpPage], or returns null when
/// this computer has no Node.js.
Future<List<dynamic>?> _playersOf(String setUpPage) async {
  final ProcessResult result;
  try {
    result = await Process.run('node', <String>[
      '-e',
      '$_fakePage$setUpPage\nconsole.log(${kPagePlayersJs.trim().replaceFirst(RegExp(r';$'), '')});',
    ]);
  } on ProcessException {
    markTestSkipped('needs Node.js');
    return null;
  }
  expect(result.exitCode, 0, reason: result.stderr.toString());
  return jsonDecode(result.stdout.toString()) as List<dynamic>;
}

void main() {
  group('kPagePlayersJs', () {
    test('reports visible videos with how much of them shows', () async {
      final List<dynamic>? players = await _playersOf('''
page.video = [
  el(0, -100, 400, 200, {currentSrc: 'https://a.example/1.mp4'}),
  el(0, 100, 400, 300, {src: 'https://a.example/2.mp4', paused: false}),
  el(0, 900, 400, 300, {currentSrc: 'https://a.example/below.mp4'}),
  el(0, 400, 400, 300, {currentSrc: 'https://a.example/hidden.mp4',
    visibility: 'hidden'}),
  el(0, 400, 0, 0, {currentSrc: 'https://a.example/empty.mp4'})
];
''');
      if (players == null) return;
      expect(players, <Object>[
        <String, Object>{
          'urls': <String>['https://a.example/1.mp4'],
          'playing': false,
          'area': 40000,
          'fraction': 0.5,
        },
        <String, Object>{
          'urls': <String>['https://a.example/2.mp4'],
          'playing': true,
          'area': 120000,
          'fraction': 1,
        },
      ]);
    });

    test('names what plays, or else what could', () async {
      final List<dynamic>? players = await _playersOf('''
var sources = [{src: 'https://a.example/1.webm'}, {src: ''},
  {src: 'https://a.example/1.mp4'}];
page.video = [
  el(0, 0, 100, 100, {currentSrc: 'blob:https://a.example/1',
    src: 'https://a.example/poster.mp4', sources: sources}),
  el(0, 0, 100, 100, {sources: sources}),
  el(0, 0, 100, 100, {ended: true, paused: false})
];
''');
      if (players == null) return;
      expect(players.map((dynamic p) => (p as Map<String, dynamic>)['urls']),
          <Object>[
            <String>['blob:https://a.example/1'],
            <String>['https://a.example/1.webm', 'https://a.example/1.mp4'],
            <String>[],
          ]);
      expect((players.last as Map<String, dynamic>)['playing'], isFalse);
    });

    test('reports frames that hold a player, without an address', () async {
      final List<dynamic>? players = await _playersOf('''
function inside(video) {
  return {querySelector: function() { return video; }};
}
page.iframe = [
  el(0, 0, 400, 200, {contentDocument: null, allow: 'autoplay; fullscreen'}),
  el(0, 0, 400, 100, {contentDocument: null, allowFullscreen: true}),
  el(0, 0, 400, 50, {contentDocument: inside({})}),
  el(0, 0, 400, 300, {contentDocument: inside(null), allowFullscreen: true}),
  el(0, 0, 400, 300, {contentDocument: null, allow: 'attribution-reporting'})
];
''');
      if (players == null) return;
      expect(players.map((dynamic p) => (p as Map<String, dynamic>)['area']),
          <int>[80000, 40000, 20000]);
      for (final dynamic p in players) {
        final Map<String, dynamic> player = p as Map<String, dynamic>;
        expect(player['urls'], isEmpty);
        expect(player['playing'], isFalse);
      }
    });
  });
}
