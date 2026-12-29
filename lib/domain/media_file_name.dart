import 'dart:convert';

/// Longest file name in bytes; file systems allow 255, and copies get a
/// suffix such as ` (1)`.
const int _maxBytes = 200;

final RegExp _spaces = RegExp(r'\s+');
final RegExp _forbidden = RegExp(r'[\\/:*?"<>|\x00-\x1f\x7f]');
final RegExp _leadingDots = RegExp(r'^[.\s]+');

/// Returns a file name for a video called [title], ending in `.[extension]`.
String mediaFileName(String title, String extension) {
  final String clean = title
      .replaceAll(_spaces, ' ')
      .replaceAll(_forbidden, '_')
      .replaceFirst(_leadingDots, '')
      .trim();
  final String suffix = '.$extension';
  int room = _maxBytes - utf8.encode(suffix).length;
  final StringBuffer name = StringBuffer();
  for (final int rune in clean.runes) {
    final String character = String.fromCharCode(rune);
    room -= utf8.encode(character).length;
    if (room < 0) break;
    name.write(character);
  }
  final String base = name.toString().trimRight();
  return '${base.isEmpty ? 'video' : base}$suffix';
}
