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
    const String one = 'https://cdn.example.com/one.mp4';
    const String two = 'https://cdn.example.com/two.mp4';
    const String three = 'https://cdn.example.com/three.mp4';

    PagePlayer player(
      String url, {
      double area = 1000,
      double fraction = 1,
      bool isPlaying = false,
    }) => PagePlayer(
      urls: <String>[url],
      visibleArea: area,
      visibleFraction: fraction,
      isPlaying: isPlaying,
    );

    /// A page that reported [urls].
    PageVideos pageWith(List<String> urls) {
      final PageVideos videos = PageVideos()..onPageStarted();
      for (final String url in urls) {
        videos.recordUrl(url);
        videos.onDetected(_req(url));
      }
      return videos;
    }

    List<String> suggested(PageVideos videos) =>
        videos.suggested.map((DownloadRequest r) => r.url).toList();

    test('offers everything until a video is seen on screen', () {
      final PageVideos videos = pageWith(<String>[one, two]);
      expect(videos.onScreen, isNull);
      expect(suggested(videos), <String>[one, two]);
      expect(videos.updatePlayers(const <PagePlayer>[]), isFalse);
      expect(suggested(videos), <String>[one, two]);
    });

    test('offers the one video on screen among many', () {
      final PageVideos videos = pageWith(<String>[one, two, three]);
      expect(videos.updatePlayers(<PagePlayer>[player(two)]), isTrue);
      expect(suggested(videos), <String>[two]);
      expect(videos.offered, hasLength(3));
      expect(videos.updatePlayers(<PagePlayer>[player(two)]), isFalse);
    });

    test('prefers a playing video over a larger one that is not', () {
      final PageVideos videos = pageWith(<String>[one, two, three]);
      videos.updatePlayers(<PagePlayer>[
        player(one, area: 5000),
        player(two, area: 300, fraction: 0.3, isPlaying: true),
        player(three, area: 200, fraction: 0.2, isPlaying: true),
      ]);
      expect(suggested(videos), <String>[two]);
    });

    test('takes the largest when none plays, if half of it is visible', () {
      final PageVideos videos = pageWith(<String>[one, two, three]);
      videos.updatePlayers(<PagePlayer>[
        player(one, area: 900, fraction: 0.49),
        player(two, area: 500, fraction: 0.5),
        player(three, area: 400),
      ]);
      expect(suggested(videos), <String>[two]);
    });

    test('follows scrolling and keeps the last video in between', () {
      final PageVideos videos = pageWith(<String>[one, two]);
      videos.updatePlayers(<PagePlayer>[player(one)]);
      expect(
        videos.updatePlayers(<PagePlayer>[
          player(one, fraction: 0.3),
          player(two, fraction: 0.4),
        ]),
        isFalse,
      );
      expect(videos.updatePlayers(const <PagePlayer>[]), isFalse);
      expect(suggested(videos), <String>[one]);

      expect(videos.updatePlayers(<PagePlayer>[player(two)]), isTrue);
      expect(suggested(videos), <String>[two]);
    });

    test('stays the same while the page preloads more videos', () {
      final PageVideos videos = pageWith(<String>[one]);
      videos.updatePlayers(<PagePlayer>[player(one)]);
      videos.recordUrl(two);
      videos.onDetected(_req(two));
      expect(suggested(videos), <String>[one]);
    });

    test('a video without an address of its own brings the full list', () {
      for (final List<String> urls in const <List<String>>[
        <String>['blob:https://site.example.com/1'],
        <String>[],
      ]) {
        final PageVideos videos = pageWith(<String>[one, two]);
        videos.updatePlayers(<PagePlayer>[player(one)]);
        expect(
          videos.updatePlayers(<PagePlayer>[
            player(one, area: 100),
            PagePlayer(urls: urls, visibleArea: 900, visibleFraction: 1),
          ]),
          isTrue,
        );
        expect(videos.onScreen, isNull);
        expect(suggested(videos), <String>[one, two]);
      }
    });

    test('is offered as soon as its address is detected', () {
      final PageVideos videos = pageWith(<String>[one, two]);
      videos.updatePlayers(<PagePlayer>[player(three)]);
      expect(suggested(videos), <String>[one, two]);
      videos.recordUrl(three);
      videos.onDetected(_req(three));
      expect(suggested(videos), <String>[three]);
    });

    test('is found when only the player names a part of it', () {
      final PageVideos videos = pageWith(<String>[one, two]);
      videos.updatePlayers(<PagePlayer>[player('$two#t=0.1')]);
      expect(suggested(videos), <String>[two]);
    });

    test('is forgotten when a new page starts or a link is opened', () {
      for (final void Function(PageVideos) leave
          in <void Function(PageVideos)>[
            (PageVideos v) => v.onPageStarted(),
            (PageVideos v) => v.beginLink(),
          ]) {
        final PageVideos videos = pageWith(<String>[one, two]);
        videos.updatePlayers(<PagePlayer>[player(one)]);
        leave(videos);
        expect(videos.onScreen, isNull);
        expect(videos.suggested, isEmpty);
        videos.recordUrl(three, isMainFrame: true);
        videos.onDetected(_req(three, contentType: 'video/mp4'));
        expect(suggested(videos), <String>[three]);
      }
    });

    test('ignores the page being left', () {
      final PageVideos videos = pageWith(<String>[one, two]);
      videos.beginLink();
      videos.awaitPage();
      expect(videos.updatePlayers(<PagePlayer>[player(one)]), isFalse);
      expect(videos.onScreen, isNull);
      videos.onPageStarted();
      videos.recordUrl(one);
      videos.reofferIfKnown(one);
      videos.recordUrl(three);
      videos.onDetected(_req(three));
      expect(suggested(videos), <String>[one, three]);
    });

    test('finds the latest details of a video', () {
      final PageVideos videos = pageWith(<String>[one]);
      videos.onDetected(_req(one, contentLength: 5));
      expect(videos.latest(_req(one)).contentLength, 5);
      final DownloadRequest unknown = _req(two);
      expect(videos.latest(unknown), same(unknown));
    });
  });
}
