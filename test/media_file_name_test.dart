import 'dart:convert';

import 'package:downloader/domain/media_file_name.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('replaces characters that file names cannot have', () {
    expect(mediaFileName('a/b:c?', 'mp4'), 'a_b_c_.mp4');
  });
  test('line breaks become spaces', () {
    expect(mediaFileName('one\n two\tthree', 'mp4'), 'one two three.mp4');
  });
  test('an empty title gets a name', () {
    expect(mediaFileName('  ', 'mp4'), 'video.mp4');
    expect(mediaFileName('...', 'm4a'), 'video.m4a');
  });
  test('leading dots would hide the file', () {
    expect(mediaFileName('..hidden', 'mp4'), 'hidden.mp4');
  });
  test('a long title is shortened without breaking a character', () {
    for (final String letter in <String>['😀', 'ع', 'a']) {
      final String name = mediaFileName(letter * 300, 'mp4');
      expect(utf8.encode(name).length, inInclusiveRange(190, 200));
      expect(name, endsWith('$letter.mp4'));
      expect(utf8.decode(utf8.encode(name)), name);
    }
  });
}
