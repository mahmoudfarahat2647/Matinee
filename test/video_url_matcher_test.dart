import 'package:downloader/domain/video_url_matcher.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('VideoUrlMatcher.isHlsUrl', () {
    test('accepts .m3u8 path', () {
      expect(
        VideoUrlMatcher.isHlsUrl('https://example.com/stream/master.m3u8'),
        isTrue,
      );
    });

    test('accepts .m3u8 with query string', () {
      expect(
        VideoUrlMatcher.isHlsUrl(
          'https://example.com/stream/master.m3u8?token=abc',
        ),
        isTrue,
      );
    });

    test('is case-insensitive on path', () {
      expect(
        VideoUrlMatcher.isHlsUrl('https://example.com/stream/MASTER.M3U8'),
        isTrue,
      );
    });

    test('rejects mp4', () {
      expect(
        VideoUrlMatcher.isHlsUrl('https://example.com/video.mp4'),
        isFalse,
      );
    });

    test('rejects blob scheme', () {
      expect(VideoUrlMatcher.isHlsUrl('blob:https://example.com/x'), isFalse);
    });

    test('rejects empty string', () {
      expect(VideoUrlMatcher.isHlsUrl('  '), isFalse);
    });
  });

  group('VideoUrlMatcher.isDashUrl', () {
    test('accepts .mpd path', () {
      expect(
        VideoUrlMatcher.isDashUrl('https://example.com/stream/manifest.mpd'),
        isTrue,
      );
    });

    test('accepts .mpd with query string', () {
      expect(
        VideoUrlMatcher.isDashUrl(
          'https://example.com/stream/manifest.mpd?token=abc',
        ),
        isTrue,
      );
    });

    test('rejects mp4', () {
      expect(
        VideoUrlMatcher.isDashUrl('https://example.com/video.mp4'),
        isFalse,
      );
    });

    test('rejects blob scheme', () {
      expect(VideoUrlMatcher.isDashUrl('blob:https://example.com/x'), isFalse);
    });

    test('rejects empty string', () {
      expect(VideoUrlMatcher.isDashUrl(''), isFalse);
    });
  });

  group('VideoUrlMatcher.isSupportedMediaUrl', () {
    test('accepts mov', () {
      expect(
        VideoUrlMatcher.isSupportedMediaUrl('https://example.com/clip.mov'),
        isTrue,
      );
    });

    test('accepts m4v', () {
      expect(
        VideoUrlMatcher.isSupportedMediaUrl('https://example.com/clip.m4v'),
        isTrue,
      );
    });

    test('accepts mp4 and webm', () {
      expect(
        VideoUrlMatcher.isSupportedMediaUrl('https://example.com/a.mp4'),
        isTrue,
      );
      expect(
        VideoUrlMatcher.isSupportedMediaUrl('https://example.com/a.webm'),
        isTrue,
      );
    });

    test('accepts hls and dash', () {
      expect(
        VideoUrlMatcher.isSupportedMediaUrl(
          'https://example.com/stream/master.m3u8',
        ),
        isTrue,
      );
      expect(
        VideoUrlMatcher.isSupportedMediaUrl(
          'https://example.com/stream/manifest.mpd',
        ),
        isTrue,
      );
    });

    test('rejects plain page URL without content type', () {
      expect(
        VideoUrlMatcher.isSupportedMediaUrl('https://example.com/watch/123'),
        isFalse,
      );
    });

    test('extensionless fbcdn URL with video/mp4 content-type is supported', () {
      const String url = 'https://video.fbcn1.fbcdn.net/v/12345?token=abc';
      expect(VideoUrlMatcher.isVideoUrl(url), isFalse);
      expect(VideoUrlMatcher.isVideoContentType('video/mp4'), isTrue);
      expect(VideoUrlMatcher.isSupportedMediaUrl(url, 'video/mp4'), isTrue);
    });

    test('extensionless URL with hls content-type is supported', () {
      const String url = 'https://example.com/delivery/abc123';
      expect(
        VideoUrlMatcher.isSupportedMediaUrl(url, 'application/x-mpegURL'),
        isTrue,
      );
      expect(
        VideoUrlMatcher.isSupportedMediaUrl(url, 'application/dash+xml'),
        isTrue,
      );
    });

    test('extensionless URL with text/html content-type is not supported', () {
      const String url = 'https://example.com/watch/123';
      expect(VideoUrlMatcher.isSupportedMediaUrl(url, 'text/html'), isFalse);
    });
  });

  group('VideoUrlMatcher.isVideoContentType', () {
    test('accepts application/x-mpegURL', () {
      expect(
        VideoUrlMatcher.isVideoContentType('application/x-mpegURL'),
        isTrue,
      );
    });

    test('accepts application/dash+xml', () {
      expect(
        VideoUrlMatcher.isVideoContentType('application/dash+xml'),
        isTrue,
      );
    });

    test('still accepts video/mp4 and video/webm', () {
      expect(VideoUrlMatcher.isVideoContentType('video/mp4'), isTrue);
      expect(VideoUrlMatcher.isVideoContentType('video/webm'), isTrue);
    });

    test('rejects text/html', () {
      expect(VideoUrlMatcher.isVideoContentType('text/html'), isFalse);
    });

    test('strips parameters and ignores case', () {
      expect(
        VideoUrlMatcher.isVideoContentType(
          'Application/X-MpegURL; charset=utf-8',
        ),
        isTrue,
      );
    });
  });

  group('VideoUrlMatcher stream content types', () {
    test('recognises every registered HLS content type', () {
      for (final String type in <String>[
        'application/vnd.apple.mpegurl',
        'application/x-mpegURL; charset=utf-8',
        'audio/mpegurl',
        'audio/x-mpegurl',
      ]) {
        expect(VideoUrlMatcher.isHlsContentType(type), isTrue, reason: type);
        expect(VideoUrlMatcher.isVideoContentType(type), isTrue, reason: type);
      }
      expect(VideoUrlMatcher.isHlsContentType('video/mp4'), isFalse);
      expect(VideoUrlMatcher.isHlsContentType(null), isFalse);
    });

    test('accepts mov and m4v content types', () {
      expect(VideoUrlMatcher.isVideoContentType('video/quicktime'), isTrue);
      expect(VideoUrlMatcher.isVideoContentType('video/x-m4v'), isTrue);
    });
  });

  group('VideoUrlMatcher app deep links', () {
    test('only non-web schemes are app links', () {
      expect(VideoUrlMatcher.isAppDeepLink('fb://video/1'), isTrue);
      expect(VideoUrlMatcher.isAppDeepLink('intent://x#Intent;end'), isTrue);
      expect(VideoUrlMatcher.isAppDeepLink('https://a.example.com'), isFalse);
      expect(VideoUrlMatcher.isAppDeepLink('about:blank'), isFalse);
      expect(VideoUrlMatcher.isAppDeepLink('blob:https://a/1'), isFalse);
    });

    test('extracts only http(s) intent fallbacks', () {
      expect(
        VideoUrlMatcher.intentFallbackUrl(
          'intent://v#Intent;scheme=x;'
          'S.browser_fallback_url=https%3A%2F%2Fa.example.com%2F1%3Fb%3D2;end',
        ),
        'https://a.example.com/1?b=2',
      );
      expect(
        VideoUrlMatcher.intentFallbackUrl(
          'intent://v#Intent;S.browser_fallback_url=javascript%3Aalert(1);end',
        ),
        isNull,
      );
      expect(VideoUrlMatcher.intentFallbackUrl('fb://video/1'), isNull);
    });
  });

  group('VideoUrlMatcher.linkFromInput', () {
    const Map<String, String> links = <String, String>{
      'https://example.com/a': 'https://example.com/a',
      'http://example.com/a': 'http://example.com/a',
      'Look https://example.com/a.': 'https://example.com/a',
      'https://example.com/a and more': 'https://example.com/a',
      'youtube.com/watch?v=abc': 'https://youtube.com/watch?v=abc',
      'www.example.com': 'https://www.example.com',
      'www.example.com/a': 'https://www.example.com/a',
      'm.site.example.co.uk/a#b': 'https://m.site.example.co.uk/a#b',
      'Example.COM:8443/Path': 'https://Example.COM:8443/Path',
      'example.com': 'https://example.com',
      'example.com?v=1': 'https://example.com?v=1',
      '  youtu.be/abc \n': 'https://youtu.be/abc',
      'youtu.be/abc look at this': 'https://youtu.be/abc',
      'Watch this (tiktok.com/@me/video/1).': 'https://tiktok.com/@me/video/1',
      'cdn.example.com/clip.mp4': 'https://cdn.example.com/clip.mp4',
      'see mail@example.com or https://example.com/a': 'https://example.com/a',
    };
    links.forEach((String input, String link) {
      test('reads "${input.trim()}"', () {
        expect(VideoUrlMatcher.linkFromInput(input), link);
      });
    });

    for (final String input in <String>[
      '',
      'hello',
      'not a link at all',
      'and/or',
      'Nice video.Watch it',
      'video.mp4',
      'My clip.final.MOV',
      'notes.txt',
      'app.zip',
      'mail@example.com',
      'mail@example.com/a',
      'mail me at first.last@example.com',
      'version 1.2/3',
      '-bad-.com/a',
      'intent://example.com/a',
      'ftp://example.com/a',
    ]) {
      test('rejects "$input"', () {
        expect(VideoUrlMatcher.linkFromInput(input), isNull);
      });
    }
  });

  group('VideoUrlMatcher.isPageUrl', () {
    test('facebook share link is a page URL but not a video URL', () {
      const String url = 'https://www.facebook.com/share/xyz';
      expect(VideoUrlMatcher.isPageUrl(url), isTrue);
      expect(VideoUrlMatcher.isVideoUrl(url), isFalse);
    });

    test('accepts http and https', () {
      expect(VideoUrlMatcher.isPageUrl('http://example.com/a'), isTrue);
      expect(VideoUrlMatcher.isPageUrl('https://example.com/a'), isTrue);
    });

    test('rejects non-http schemes and empty', () {
      expect(VideoUrlMatcher.isPageUrl('blob:https://example.com/x'), isFalse);
      expect(VideoUrlMatcher.isPageUrl('data:text/plain,hi'), isFalse);
      expect(VideoUrlMatcher.isPageUrl(''), isFalse);
    });
  });

  group('VideoUrlMatcher.looksDownloadable', () {
    test('ads still rejected', () {
      expect(
        VideoUrlMatcher.looksDownloadable(
          'https://doubleclick.net/video.mp4',
        ),
        isFalse,
      );
      expect(
        VideoUrlMatcher.looksDownloadable(
          'https://example.com/track/pixel/video.m3u8?tracking=1',
        ),
        isFalse,
      );
    });

    test('supported media accepted', () {
      expect(
        VideoUrlMatcher.looksDownloadable('https://example.com/a.mp4'),
        isTrue,
      );
      expect(
        VideoUrlMatcher.looksDownloadable(
          'https://example.com/stream/master.m3u8',
        ),
        isTrue,
      );
      expect(
        VideoUrlMatcher.looksDownloadable('https://example.com/clip.mov'),
        isTrue,
      );
    });

    test('page URL not downloadable', () {
      expect(
        VideoUrlMatcher.looksDownloadable(
          'https://www.facebook.com/share/xyz',
        ),
        isFalse,
      );
    });
  });

  group('VideoUrlMatcher.shouldProbeMetadata', () {
    test('skips ordinary page assets', () {
      expect(
        VideoUrlMatcher.shouldProbeMetadata('https://site.example.com/app.css'),
        isFalse,
      );
      expect(
        VideoUrlMatcher.shouldProbeMetadata(
          'https://site.example.com/bundle.js',
        ),
        isFalse,
      );
      expect(
        VideoUrlMatcher.shouldProbeMetadata(
          'https://site.example.com/thumb.jpg',
        ),
        isFalse,
      );
      expect(
        VideoUrlMatcher.shouldProbeMetadata(
          'https://site.example.com/font.woff2',
        ),
        isFalse,
      );
    });

    test('probes known media URLs', () {
      expect(
        VideoUrlMatcher.shouldProbeMetadata('https://cdn.example.com/a.mp4'),
        isTrue,
      );
      expect(
        VideoUrlMatcher.shouldProbeMetadata(
          'https://cdn.example.com/stream/master.m3u8',
        ),
        isTrue,
      );
      expect(
        VideoUrlMatcher.shouldProbeMetadata(
          'https://cdn.example.com/stream/manifest.mpd',
        ),
        isTrue,
      );
    });

    test('probes extensionless delivery URLs', () {
      expect(
        VideoUrlMatcher.shouldProbeMetadata(
          'https://video.fbcn1.fbcdn.net/v/12345?token=abc',
        ),
        isTrue,
      );
      expect(
        VideoUrlMatcher.shouldProbeMetadata(
          'https://example.com/delivery/abc123',
          'application/x-mpegURL',
        ),
        isTrue,
      );
    });

    test('skips ad/tracker URLs even when extensionless', () {
      expect(
        VideoUrlMatcher.shouldProbeMetadata(
          'https://doubleclick.net/delivery/12345',
        ),
        isFalse,
      );
      expect(
        VideoUrlMatcher.shouldProbeMetadata(
          'https://example.com/beacon/collect',
        ),
        isFalse,
      );
    });

    test('skips non-http schemes and empty input', () {
      expect(
        VideoUrlMatcher.shouldProbeMetadata('blob:https://example.com/x'),
        isFalse,
      );
      expect(
        VideoUrlMatcher.shouldProbeMetadata('data:video/mp4;base64,AAAA'),
        isFalse,
      );
      expect(VideoUrlMatcher.shouldProbeMetadata(''), isFalse);
    });
  });

  group('VideoUrlMatcher.suggestFileName manifests and containers', () {
    test('replaces a .m3u8 manifest extension with .mp4', () {
      expect(
        VideoUrlMatcher.suggestFileName(
          'https://cdn.example.com/hls/stream.m3u8',
        ),
        'stream.mp4',
      );
      expect(
        VideoUrlMatcher.suggestFileName(
          'https://cdn.example.com/hls/master.m3u8?token=1',
        ),
        'master.mp4',
      );
    });

    test('replaces a .mpd manifest extension with .mp4', () {
      expect(
        VideoUrlMatcher.suggestFileName(
          'https://cdn.example.com/dash/manifest.mpd',
        ),
        'manifest.mp4',
      );
    });

    test('preserves real media containers', () {
      expect(
        VideoUrlMatcher.suggestFileName('https://cdn.example.com/clip.mov'),
        'clip.mov',
      );
      expect(
        VideoUrlMatcher.suggestFileName('https://cdn.example.com/clip.m4v'),
        'clip.m4v',
      );
    });
  });

  group('VideoUrlMatcher.alignFileNameWithContainer', () {
    test('rewrites .mp4 to .ts for an MPEG-TS temp file', () {
      expect(
        VideoUrlMatcher.alignFileNameWithContainer(
          'stream.mp4',
          '/tmp/vd_hls_1.ts',
        ),
        'stream.ts',
      );
    });

    test('strips a manifest extension left in the suggestion', () {
      expect(
        VideoUrlMatcher.alignFileNameWithContainer(
          'stream.m3u8.mp4',
          '/tmp/vd_hls_1.ts',
        ),
        'stream.ts',
      );
    });

    test('keeps .mp4 for an fMP4 temp file', () {
      expect(
        VideoUrlMatcher.alignFileNameWithContainer(
          'stream.mp4',
          '/tmp/vd_hls_2.mp4',
        ),
        'stream.mp4',
      );
    });

    test('keeps the suggestion when the temp file has no extension', () {
      expect(
        VideoUrlMatcher.alignFileNameWithContainer('video.mp4', '/tmp/noext'),
        'video.mp4',
      );
    });

    test('falls back to video.<ext> when the suggestion is empty', () {
      expect(
        VideoUrlMatcher.alignFileNameWithContainer('', '/tmp/a.ts'),
        'video.ts',
      );
    });
  });

  group('browserDestinationFromInput and recent site helpers', () {
    test('returns null for blank input', () {
      expect(VideoUrlMatcher.browserDestinationFromInput('   '), isNull);
    });

    test('keeps https URLs and upgrades http URLs', () {
      expect(
        VideoUrlMatcher.browserDestinationFromInput('https://example.com/v'),
        'https://example.com/v',
      );
      expect(
        VideoUrlMatcher.browserDestinationFromInput('http://example.com/v'),
        'https://example.com/v',
      );
    });

    test('adds https to bare addresses', () {
      expect(
        VideoUrlMatcher.browserDestinationFromInput('youtube.com/watch?v=1'),
        'https://youtube.com/watch?v=1',
      );
      expect(
        VideoUrlMatcher.browserDestinationFromInput('example.org'),
        'https://example.org',
      );
    });

    test('searches Google for words that are not addresses', () {
      expect(
        VideoUrlMatcher.browserDestinationFromInput('cats'),
        'https://www.google.com/search?q=cats',
      );
      expect(
        VideoUrlMatcher.browserDestinationFromInput('funny cat videos'),
        'https://www.google.com/search?q=funny+cat+videos',
      );
      expect(
        VideoUrlMatcher.browserDestinationFromInput('clip.mp4'),
        'https://www.google.com/search?q=clip.mp4',
      );
    });

    test('normalizes site hosts and detects Google search URLs', () {
      expect(
        VideoUrlMatcher.siteHostFromUrl('https://WWW.Example.com/watch/1'),
        'example.com',
      );
      expect(VideoUrlMatcher.siteHostFromUrl('about:blank'), isNull);
      expect(
        VideoUrlMatcher.isGoogleSearchUrl(
          'https://www.google.com/search?q=cats',
        ),
        isTrue,
      );
      expect(
        VideoUrlMatcher.isGoogleSearchUrl('https://www.google.com/'),
        isFalse,
      );
    });

    for (final (String input, String expected) in <(String, String)>[
      ('192.168.1.5', 'https://192.168.1.5'),
      ('192.168.1.5:8080/tv', 'https://192.168.1.5:8080/tv'),
      ('localhost:3000', 'https://localhost:3000'),
      ('example.com:8443/v', 'https://example.com:8443/v'),
      ('موقع.مصر', 'https://موقع.مصر'),
      ('مثال.com/فيديو', 'https://مثال.com/فيديو'),
      ('https://مثال.com/v', 'https://مثال.com/v'),
      ('münchen.de', 'https://münchen.de'),
      ('site.mov/watch', 'https://site.mov/watch'),
      ('https://example.com/my clip', 'https://example.com/my clip'),
    ]) {
      test('opens "$input" as an address', () {
        expect(VideoUrlMatcher.browserDestinationFromInput(input), expected);
      });
    }

    for (final String input in <String>[
      'قطط',
      'فيديو قطط مضحكة',
      'جميل.شكرا',
      '1.5',
      '999.1.1.1',
      'localhost tutorial',
      'https://example.com is down',
      'C++ & C#',
      'about:blank',
      'javascript:alert(1)',
    ]) {
      test('searches for "$input"', () {
        final Uri uri = Uri.parse(
          VideoUrlMatcher.browserDestinationFromInput(input)!,
        );
        expect(uri.host, 'www.google.com');
        expect(uri.path, '/search');
        expect(uri.queryParameters['q'], input);
      });
    }

    for (final (String url, bool isSearch) in <(String, bool)>[
      ('https://www.google.com.eg/search?q=cats', true),
      ('https://www.google.co.uk/search?q=cats', true),
      ('https://google.de/search?q=cats', true),
      ('https://www.google.com/sorry/index?continue=x', true),
      ('https://consent.google.com/ml?continue=x', true),
      ('https://www.google.com.eg/', false),
      ('https://google.example.com/search?q=cats', false),
      ('https://notgoogle.com/search?q=cats', false),
    ]) {
      test('$url is ${isSearch ? 'part of' : 'not'} a Google search', () {
        expect(VideoUrlMatcher.isGoogleSearchUrl(url), isSearch);
      });
    }
  });
}
