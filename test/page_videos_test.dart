import 'package:downloader/domain/download_request.dart';
import 'package:downloader/infrastructure/webview_video_sniffer.dart';
import 'package:downloader/presentation/browser/page_videos.dart';
import 'package:flutter_test/flutter_test.dart';

DownloadRequest _req(
  String url, {
  String? title,
  String? contentType,
  int? contentLength,
  String? qualityLabel,
}) => DownloadRequest(
  url: url,
  suggestedFileName: 'video.mp4',
  detectedAt: DateTime(2026),
  title: title,
  contentType: contentType,
  contentLength: contentLength,
  qualityLabel: qualityLabel,
);

void main() {
  group('PageVideos — page URL tracking', () {
    test('records the page URL for videos discovered on a page', () {
      final PageVideos videos = PageVideos();
      videos.setPageUrl('https://site.example.com/watch/1');
      videos.recordUrl('https://cdn.example.com/video.mp4');
      expect(
        videos.pageUrlFor('https://cdn.example.com/video.mp4'),
        'https://site.example.com/watch/1',
      );
    });

    test('uses the direct link itself as page URL when opened directly', () {
      const String url = 'https://cdn.example.com/direct.mp4?token=1';
      final PageVideos videos = PageVideos();
      videos.setPageUrl('https://www.google.com');
      videos.beginLink();
      expect(videos.openDirectLink(url), isTrue);
      expect(videos.pageUrlFor(url), url);
    });

    test('updates page URL on main-frame redirect and direct video main frame', () {
      final PageVideos videos = PageVideos();
      videos.beginLink();
      videos.awaitPage();
      videos.recordUrl('https://site.example.com/redirected', isMainFrame: true);
      videos.onPageStarted();
      videos.recordUrl('https://cdn.example.com/clip.mp4');
      expect(
        videos.pageUrlFor('https://cdn.example.com/clip.mp4'),
        'https://site.example.com/redirected',
      );

      videos.recordUrl('https://cdn.example.com/standalone.mp4', isMainFrame: true);
      expect(
        videos.pageUrlFor('https://cdn.example.com/standalone.mp4'),
        'https://cdn.example.com/standalone.mp4',
      );
    });

    test('does not overwrite page URL from a trailing report of the old page', () {
      final PageVideos videos = PageVideos();
      videos.setPageUrl('https://old.example.com/watch');
      videos.recordUrl('https://cdn.example.com/clip.mp4');
      videos.beginLink();
      videos.setPageUrl('https://new.example.com/watch');
      videos.awaitPage();
      videos.recordUrl('https://cdn.example.com/clip.mp4');
      expect(
        videos.pageUrlFor('https://cdn.example.com/clip.mp4'),
        'https://old.example.com/watch',
      );
    });

    test('keeps the page of a video that a later page without a load repeats', () {
      const String video = 'https://cdn.example.com/1.mp4';
      final PageVideos videos = PageVideos();
      videos.setPageUrl('https://site.example.com/watch/1');
      videos.onPageStarted();
      videos.recordUrl(video);
      videos.setPageUrl('https://site.example.com/watch/2');
      videos.recordUrl(video);
      videos.recordUrl('https://cdn.example.com/2.mp4');
      expect(videos.pageUrlFor(video), 'https://site.example.com/watch/1');
      expect(
        videos.pageUrlFor('https://cdn.example.com/2.mp4'),
        'https://site.example.com/watch/2',
      );
    });

    test('takes the new page of a video that a loaded page reports', () {
      const String video = 'https://cdn.example.com/1.mp4';
      final PageVideos videos = PageVideos();
      videos.setPageUrl('https://site.example.com/watch/1');
      videos.recordUrl(video);
      videos.onPageStarted();
      videos.setPageUrl('https://other.example.com/embed');
      videos.recordUrl(video);
      expect(videos.pageUrlFor(video), 'https://other.example.com/embed');
    });

    test('still knows the page on screen after a link that loads no page', () {
      final PageVideos videos = PageVideos();
      videos.setPageUrl('https://site.example.com/watch/1');
      videos.beginLink();
      videos.recordUrl('https://cdn.example.com/new.mp4');
      expect(
        videos.pageUrlFor('https://cdn.example.com/new.mp4'),
        'https://site.example.com/watch/1',
      );
    });
  });

  group('PageVideos — page being left', () {
    test('ignores non-main-frame reports while awaiting a new page', () {
      final PageVideos videos = PageVideos();
      videos.recordUrl('https://cdn.example.com/old.mp4');
      videos.onDetected(_req('https://cdn.example.com/old.mp4'));
      expect(videos.count, 1);

      videos.beginLink();
      videos.awaitPage();
      expect(videos.isEmpty, isTrue);

      videos.recordUrl('https://cdn.example.com/old.mp4');
      expect(videos.reofferIfKnown('https://cdn.example.com/old.mp4'), isFalse);

      videos.recordUrl('https://cdn.example.com/trailing.mp4');
      final PageVideoUpdate update = videos.onDetected(
        _req('https://cdn.example.com/trailing.mp4'),
      );
      expect(update.candidateOffered, isFalse);
      expect(videos.isEmpty, isTrue);
    });

    test(
      'late details about an old video do not offer it after navigation',
      () {
        const String url = 'https://cdn.example.com/v/12345';
        final PageVideos videos = PageVideos();
        videos.recordUrl(url);
        videos.beginLink();
        videos.awaitPage();
        videos.onPageStarted();

        final PageVideoUpdate update = videos.onDetected(
          _req(url, contentType: 'video/mp4'),
        );
        expect(update.candidateOffered, isFalse);
        expect(videos.isEmpty, isTrue);
      },
    );

    test('main-frame redirect to a video is offered once proven', () {
      const String url = 'https://cdn.example.com/movie.mp4';
      final PageVideos videos = PageVideos();
      videos.beginLink();
      videos.awaitPage();

      videos.recordUrl(url, isMainFrame: true);
      expect(videos.onDetected(_req(url)).candidateOffered, isFalse);

      final PageVideoUpdate proven = videos.onDetected(
        _req(url, contentType: 'video/mp4'),
      );
      expect(proven.candidateOffered, isTrue);
      expect(videos.offered.map((DownloadRequest r) => r.url), <String>[url]);
    });

    test('fragment navigation stops waiting for a new page', () {
      const String url = 'https://cdn.example.com/clip.mp4';
      final PageVideos videos = PageVideos();
      videos.beginLink();
      videos.awaitPage();
      videos.onFragmentNavigation();

      videos.recordUrl(url);
      final PageVideoUpdate update = videos.onDetected(_req(url));
      expect(update.candidateOffered, isTrue);
      expect(videos.count, 1);
    });

    test('scan timeout stops waiting for a new page', () {
      const String url = 'https://cdn.example.com/clip.mp4';
      final PageVideos videos = PageVideos();
      videos.beginLink();
      videos.awaitPage();
      videos.onScanTimeout();

      videos.recordUrl(url);
      final PageVideoUpdate update = videos.onDetected(_req(url));
      expect(update.candidateOffered, isTrue);
      expect(videos.count, 1);
    });
  });

  group('PageVideos — web page links', () {
    test('opened direct link probed as text/html opens as a web page', () {
      const String url = 'https://files.example.com/s/clip.mp4?dl=0';
      final PageVideos videos = PageVideos();
      videos.beginLink();
      expect(videos.openDirectLink(url), isTrue);

      videos.onDetected(_req(url));
      expect(videos.count, 1);

      final PageVideoUpdate update = videos.onDetected(
        _req(url, contentType: 'text/html; charset=utf-8'),
      );
      expect(update.openAsWebPageUrl, url);
      expect(videos.isEmpty, isTrue);
      expect(videos.openDirectLink(url), isFalse);
    });

    test('failed direct download only opens the current unprobed link', () {
      const String url = 'https://files.example.com/s/clip.mp4?dl=0';
      final PageVideos videos = PageVideos();
      videos.beginLink();
      expect(videos.openDirectLink(url), isTrue);
      expect(videos.shouldOpenFailedDirectDownloadAsWebPage(url), isTrue);
      expect(videos.isWebPage(url), isFalse);
      expect(
        videos.shouldOpenFailedDirectDownloadAsWebPage(
          'https://other.example.com/a.mp4',
        ),
        isFalse,
      );

      videos.markAsWebPage(url);
      expect(videos.shouldOpenFailedDirectDownloadAsWebPage(url), isFalse);
      expect(videos.isWebPage(url), isTrue);
    });

    test('page named like a video linking to itself is withdrawn on probe', () {
      const String url = 'https://files.example.com/scl/clip.mp4?key=1';
      final PageVideos videos = PageVideos();
      videos.recordUrl(url, isMainFrame: true);
      videos.onDetected(_req(url));
      expect(videos.isEmpty, isTrue);

      videos.onPageStarted();
      videos.recordUrl(url);
      expect(videos.reofferIfKnown(url), isTrue);
      expect(videos.count, 1);

      videos.onDetected(_req(url, contentType: 'text/html'));
      expect(videos.isEmpty, isTrue);
    });

    test('link already known to be a page is not offered on opening', () {
      const String url = 'https://files.example.com/scl/clip.mp4?key=1';
      final PageVideos videos = PageVideos();
      videos.onDetected(_req(url, contentType: 'text/html'));

      videos.beginLink();
      videos.recordUrl(url, isMainFrame: true);
      expect(videos.reofferIfKnown(url), isFalse);
      expect(videos.isEmpty, isTrue);
    });

    test('opened video link becomes offered when the page plays it', () {
      const String url = 'https://cdn.example.com/movie.mp4';
      final PageVideos videos = PageVideos();
      videos.recordUrl(url, isMainFrame: true);
      videos.onDetected(_req(url));
      expect(videos.isEmpty, isTrue);

      videos.onPageStarted();
      videos.recordUrl(url);
      expect(videos.reofferIfKnown(url), isTrue);
      expect(videos.count, 1);
    });
  });

  group('PageVideos — a new page', () {
    const String old = 'https://cdn.example.com/old.mp4';

    test('drops the videos of the page it replaces', () {
      final PageVideos videos = PageVideos();
      videos.recordUrl(old);
      videos.onDetected(_req(old));
      expect(videos.count, 1);
      videos.onPageStarted();
      expect(videos.count, 0);

      videos.recordUrl(old);
      expect(videos.reofferIfKnown(old), isTrue);
      expect(videos.count, 1);
    });

    test('is not given a video of the old page that is recognised late', () {
      const String late = 'https://cdn.example.com/v/12345';
      final PageVideos videos = PageVideos();
      videos.recordUrl(late);
      videos.onPageStarted();
      videos.onDetected(_req(late));
      expect(videos.isEmpty, isTrue);
    });

    test('keeps a shared video link the user has yet to download', () {
      final PageVideos videos = PageVideos();
      videos.beginLink();
      expect(videos.openDirectLink(old), isTrue);
      videos.onDetected(_req(old));
      expect(videos.hasOpenedLink, isTrue);
      videos.onPageStarted();
      expect(videos.count, 1);
      expect(videos.hasOpenedLink, isTrue);
    });

    test('keeps its own address when that proved to be a video', () {
      final PageVideos videos = PageVideos();
      videos.recordUrl(old, isMainFrame: true);
      videos.onDetected(_req(old, contentType: 'video/mp4'));
      expect(videos.count, 1);
      videos.onPageStarted();
      expect(videos.count, 1);
      expect(videos.hasOpenedLink, isFalse);
    });
  });

  group('PageVideos — offered again', () {
    test('re-opening a known direct video link offers it once', () {
      const String url = 'https://cdn.example.com/movie.mp4';
      final PageVideos videos = PageVideos();

      videos.beginLink();
      expect(videos.openDirectLink(url), isTrue);
      videos.onDetected(_req(url));
      expect(videos.count, 1);

      videos.beginLink();
      expect(videos.isEmpty, isTrue);
      expect(videos.openDirectLink(url), isTrue);
      expect(videos.reofferIfKnown(url), isTrue);
      expect(videos.count, 1);
      expect(videos.reofferIfKnown(url), isTrue);
      expect(videos.count, 1);
    });

    test('revisiting a page re-offers a previously known video', () {
      const String url = 'https://cdn.example.com/first.mp4';
      final PageVideos videos = PageVideos();

      videos.beginLink();
      videos.awaitPage();
      videos.onPageStarted();
      videos.recordUrl(url);
      videos.onDetected(_req(url));
      expect(videos.count, 1);

      videos.beginLink();
      videos.awaitPage();
      expect(videos.isEmpty, isTrue);

      videos.onPageStarted();
      videos.recordUrl(url);
      expect(videos.reofferIfKnown(url), isTrue);
      expect(videos.offered.map((DownloadRequest r) => r.url), <String>[url]);
    });
  });

  group('PageVideos — better titles', () {
    test(
      'enrichment updates title and metadata in place without reordering',
      () {
        const String first = 'https://cdn.example.com/first.mp4';
        const String second = 'https://cdn.example.com/second.mp4';
        final PageVideos videos = PageVideos();

        videos.onDetected(_req(first, title: 'Page title'));
        videos.onDetected(_req(second, title: 'Second clip'));
        expect(videos.offered.map((DownloadRequest r) => r.title), <String?>[
          'Page title',
          'Second clip',
        ]);

        videos.onDetected(
          _req(
            'HTTPS://CDN.EXAMPLE.COM/first.mp4',
            title: 'Exact clip title',
            contentLength: 4096,
            qualityLabel: '720p',
            contentType: 'video/mp4',
          ),
        );
        expect(videos.count, 2);
        expect(videos.offered.first.title, 'Exact clip title');
        expect(videos.offered.first.contentLength, 4096);
        expect(videos.offered.first.qualityLabel, '720p');
        expect(videos.offered.last.url, second);
      },
    );

    test(
      'with sniffer, specific title upgrades generic and never downgrades',
      () async {
        const String url = 'https://cdn.example.com/clip.mp4';
        final WebViewVideoSniffer sniffer = WebViewVideoSniffer();
        final PageVideos videos = PageVideos();
        final sub = sniffer.detectedVideos.listen(videos.onDetected);

        videos.recordUrl(url);
        sniffer.handleUrl(
          url,
          source: 'dom-scan',
          title: 'Example Site',
          isGenericTitle: true,
        );
        await Future<void>.delayed(Duration.zero);
        expect(videos.offered.single.title, 'Example Site');

        videos.recordUrl(url);
        sniffer.handleUrl(
          url,
          source: 'dom-scan',
          title: 'My Video',
          isGenericTitle: false,
        );
        await Future<void>.delayed(Duration.zero);
        expect(videos.offered.single.title, 'My Video');

        videos.recordUrl(url);
        sniffer.handleUrl(
          url,
          source: 'dom-scan',
          title: 'Generic Again',
          isGenericTitle: true,
        );
        await Future<void>.delayed(Duration.zero);
        expect(videos.offered.single.title, 'My Video');

        await sub.cancel();
        sniffer.dispose();
      },
    );
  });

  group('PageVideos — video on screen', () {
    const String first = 'https://cdn.example.com/1.mp4';
    const String second = 'https://cdn.example.com/2.mp4';
    const String third = 'https://cdn.example.com/3.mp4';

    PageVideos withThree() {
      final PageVideos videos = PageVideos();
      for (final String url in <String>[first, second, third]) {
        videos.recordUrl(url);
        videos.onDetected(_req(url));
      }
      return videos;
    }

    test('suggests only the one video on screen while keeping all offered', () {
      final PageVideos videos = withThree();

      expect(
        videos.updatePlayers(<PagePlayer>[
          const PagePlayer(
            urls: <String>[second],
            visibleArea: 40000,
            visibleFraction: 0.8,
          ),
        ]),
        isTrue,
      );
      expect(videos.onScreen?.url, second);
      expect(videos.suggested.map((DownloadRequest r) => r.url), <String>[
        second,
      ]);
      expect(videos.offered.length, 3);
      expect(videos.count, 3);
    });

    test('prefers the largest playing video over paused ones', () {
      final PageVideos videos = withThree();

      videos.updatePlayers(<PagePlayer>[
        const PagePlayer(
          urls: <String>[first],
          visibleArea: 100000,
          visibleFraction: 1.0,
        ),
        const PagePlayer(
          urls: <String>[second],
          visibleArea: 1000,
          visibleFraction: 0.2,
          isPlaying: true,
        ),
      ]);
      expect(videos.onScreen?.url, second);

      videos.updatePlayers(<PagePlayer>[
        const PagePlayer(
          urls: <String>[second],
          visibleArea: 1000,
          visibleFraction: 0.2,
          isPlaying: true,
        ),
        const PagePlayer(
          urls: <String>[third],
          visibleArea: 2000,
          visibleFraction: 0.2,
          isPlaying: true,
        ),
      ]);
      expect(videos.onScreen?.url, third);
    });

    test('requires half visibility when no video is playing', () {
      final PageVideos videos = withThree();

      expect(
        videos.updatePlayers(<PagePlayer>[
          const PagePlayer(
            urls: <String>[first],
            visibleArea: 90000,
            visibleFraction: 0.49,
          ),
        ]),
        isFalse,
      );
      expect(videos.onScreen, isNull);

      expect(
        videos.updatePlayers(<PagePlayer>[
          const PagePlayer(
            urls: <String>[second],
            visibleArea: 10000,
            visibleFraction: 0.5,
          ),
        ]),
        isTrue,
      );
      expect(videos.onScreen?.url, second);
    });

    test('keeps the last video between two videos and ignores preloads', () {
      final PageVideos videos = withThree();

      videos.updatePlayers(<PagePlayer>[
        const PagePlayer(
          urls: <String>[first],
          visibleArea: 50000,
          visibleFraction: 1.0,
        ),
      ]);
      expect(videos.updatePlayers(const <PagePlayer>[]), isFalse);
      expect(videos.onScreen?.url, first);

      videos.recordUrl('https://cdn.example.com/4.mp4');
      videos.onDetected(_req('https://cdn.example.com/4.mp4'));
      expect(videos.onScreen?.url, first);

      expect(
        videos.updatePlayers(<PagePlayer>[
          const PagePlayer(
            urls: <String>[second],
            visibleArea: 50000,
            visibleFraction: 1.0,
          ),
        ]),
        isTrue,
      );
      expect(videos.onScreen?.url, second);
    });

    test('falls back to all videos for a larger blob or unknown player', () {
      final PageVideos videos = withThree();

      videos.updatePlayers(<PagePlayer>[
        const PagePlayer(
          urls: <String>[first],
          visibleArea: 10000,
          visibleFraction: 1.0,
        ),
        const PagePlayer(
          urls: <String>['blob:https://example.com/123'],
          visibleArea: 50000,
          visibleFraction: 1.0,
        ),
      ]);
      expect(videos.onScreen, isNull);
      expect(videos.suggested.length, 3);

      videos.updatePlayers(<PagePlayer>[
        const PagePlayer(
          urls: <String>[first],
          visibleArea: 10000,
          visibleFraction: 1.0,
        ),
        const PagePlayer(
          urls: <String>[],
          visibleArea: 50000,
          visibleFraction: 1.0,
        ),
      ]);
      expect(videos.onScreen, isNull);
      expect(videos.suggested.length, 3);
    });

    test('falls back to all videos when a small playing preview sits next to '
        'a large embedded iframe', () {
      final PageVideos videos = withThree();

      videos.updatePlayers(<PagePlayer>[
        const PagePlayer(
          urls: <String>[first],
          visibleArea: 10000,
          visibleFraction: 1.0,
          isPlaying: true,
        ),
        const PagePlayer(
          urls: <String>[],
          visibleArea: 100000,
          visibleFraction: 0.8,
        ),
      ]);
      expect(videos.onScreen, isNull);
      expect(videos.suggested.length, 3);

      // A barely visible iframe does not override a playing video.
      videos.updatePlayers(<PagePlayer>[
        const PagePlayer(
          urls: <String>[first],
          visibleArea: 10000,
          visibleFraction: 1.0,
          isPlaying: true,
        ),
        const PagePlayer(
          urls: <String>[],
          visibleArea: 100000,
          visibleFraction: 0.2,
        ),
      ]);
      expect(videos.onScreen?.url, first);

      // A larger playing video still beats a smaller iframe.
      videos.updatePlayers(<PagePlayer>[
        const PagePlayer(
          urls: <String>[second],
          visibleArea: 100000,
          visibleFraction: 1.0,
          isPlaying: true,
        ),
        const PagePlayer(
          urls: <String>[],
          visibleArea: 10000,
          visibleFraction: 1.0,
        ),
      ]);
      expect(videos.onScreen?.url, second);
    });

    test('offers a player once its URL is detected later', () {
      final PageVideos videos = PageVideos();

      expect(
        videos.updatePlayers(<PagePlayer>[
          const PagePlayer(
            urls: <String>[first],
            visibleArea: 50000,
            visibleFraction: 1.0,
          ),
        ]),
        isFalse,
      );
      expect(videos.onScreen, isNull);

      videos.recordUrl(first);
      videos.onDetected(_req(first));
      expect(videos.onScreen?.url, first);
      expect(videos.suggested.map((DownloadRequest r) => r.url), <String>[
        first,
      ]);
    });

    test('matches a player URL with a time fragment', () {
      final PageVideos videos = withThree();

      expect(
        videos.updatePlayers(<PagePlayer>[
          const PagePlayer(
            urls: <String>['$second#t=5'],
            visibleArea: 50000,
            visibleFraction: 1.0,
          ),
        ]),
        isTrue,
      );
      expect(videos.onScreen?.url, second);
    });

    test('clears on new page or link and ignores updates while awaiting', () {
      final PageVideos videos = withThree();

      videos.updatePlayers(<PagePlayer>[
        const PagePlayer(
          urls: <String>[first],
          visibleArea: 50000,
          visibleFraction: 1.0,
        ),
      ]);
      videos.onPageStarted();
      expect(videos.onScreen, isNull);

      videos.recordUrl(second);
      videos.reofferIfKnown(second);
      videos.updatePlayers(<PagePlayer>[
        const PagePlayer(
          urls: <String>[second],
          visibleArea: 50000,
          visibleFraction: 1.0,
        ),
      ]);
      expect(videos.onScreen?.url, second);

      videos.beginLink();
      expect(videos.onScreen, isNull);

      videos.awaitPage();
      videos.recordUrl(third, isMainFrame: true);
      expect(
        videos.updatePlayers(<PagePlayer>[
          const PagePlayer(
            urls: <String>[third],
            visibleArea: 50000,
            visibleFraction: 1.0,
          ),
        ]),
        isFalse,
      );
      expect(videos.onScreen, isNull);
    });
  });
}
