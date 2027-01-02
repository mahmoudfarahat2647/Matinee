import 'dart:async';

import 'package:downloader/domain/detect_video_use_case.dart';
import 'package:downloader/domain/download_request.dart';
import 'package:downloader/domain/download_snapshot.dart';
import 'package:downloader/domain/download_video_use_case.dart';
import 'package:downloader/domain/i_file_downloader.dart';
import 'package:downloader/domain/i_media_extractor.dart';
import 'package:downloader/domain/i_recent_sites.dart';
import 'package:downloader/domain/i_storage_gateway.dart';
import 'package:downloader/domain/media_info.dart';
import 'package:downloader/infrastructure/webview_video_sniffer.dart';
import 'package:downloader/presentation/browser/browser_start_page.dart';
import 'package:downloader/presentation/browser/browser_tab.dart';
import 'package:downloader/presentation/browser_page.dart';
import 'package:downloader/presentation/theme/matinee_theme.dart';
import 'package:downloader/presentation/videos/videos_tab.dart';
import 'package:downloader/presentation/widgets/matinee_ticket.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fake_browser.dart';
import 'support/in_process_download_queue.dart';

class _MemoryRecentSites implements IRecentSites {
  final Map<String, RecentSite> _byHost = <String, RecentSite>{};

  /// Holds back [list] until completed, if set.
  Completer<void>? gate;

  @override
  Future<List<RecentSite>> list({int limit = IRecentSites.defaultLimit}) async {
    await gate?.future;
    final List<RecentSite> saved =
        _byHost.values.where((RecentSite s) => s.saved).toList()
          ..sort(
            (RecentSite a, RecentSite b) =>
                b.lastVisitedAtMs.compareTo(a.lastVisitedAtMs),
          );
    final List<RecentSite> recent =
        _byHost.values.where((RecentSite s) => !s.saved).toList()
          ..sort(
            (RecentSite a, RecentSite b) =>
                b.lastVisitedAtMs.compareTo(a.lastVisitedAtMs),
          );
    return <RecentSite>[...saved, ...recent.take(limit)];
  }

  @override
  Future<void> record(RecentSite site) async {
    final bool wasSaved = _byHost[site.host]?.saved ?? false;
    _byHost[site.host] = RecentSite(
      host: site.host,
      url: site.url,
      title: site.title,
      lastVisitedAtMs: site.lastVisitedAtMs,
      saved: wasSaved,
    );
  }

  @override
  Future<void> remove(String host) async {
    _byHost.remove(host);
  }

  @override
  Future<bool> setSaved(String host, bool saved) async {
    final RecentSite? existing = _byHost[host];
    if (existing == null) return false;
    if (saved) {
      if (!existing.saved &&
          _byHost.values.where((RecentSite s) => s.saved).length >=
              IRecentSites.defaultLimit) {
        return false;
      }
      _byHost[host] = RecentSite(
        host: existing.host,
        url: existing.url,
        title: existing.title,
        lastVisitedAtMs: existing.lastVisitedAtMs,
        saved: true,
      );
      return true;
    }
    _byHost[host] = RecentSite(
      host: existing.host,
      url: existing.url,
      title: existing.title,
      lastVisitedAtMs: DateTime.now().millisecondsSinceEpoch,
      saved: false,
    );
    return true;
  }

  @override
  Future<void> clear() async =>
      _byHost.removeWhere((String _, RecentSite s) => !s.saved);
}

/// Reads a link until it is cancelled.
class _PendingExtractor extends Fake implements IMediaExtractor {
  bool cancelled = false;

  @override
  Future<List<MediaInfo>> extract(String url) =>
      Completer<List<MediaInfo>>().future;

  @override
  void cancel() => cancelled = true;
}

class _UnusedDownloader implements IFileDownloader {
  @override
  Future<void> download(
    DownloadRequest request, {
    required void Function(double progress) onProgress,
    required void Function(String tempPath) onComplete,
    required void Function(String error) onError,
  }) async => onError('unused');

  @override
  void cancel() {}
}

class _UnusedStorage implements IStorageGateway {
  @override
  Future<SavedFile> saveToDownloads(
    String tempFilePath,
    String fileName,
  ) async => SavedFile(uri: fileName, fileName: fileName);
}

void main() {
  // The font of tests is far wider than the one the app ships.
  setUpAll(() async {
    for (final (String family, List<String> files) in <(String, List<String>)>[
      ('Barlow', <String>['Barlow-Regular', 'Barlow-Medium', 'Barlow-SemiBold']),
      ('BarlowCondensed', <String>[
        'BarlowCondensed-SemiBold',
        'BarlowCondensed-Bold',
      ]),
    ]) {
      final FontLoader loader = FontLoader(family);
      for (final String file in files) {
        loader.addFont(rootBundle.load('assets/fonts/$file.ttf'));
      }
      await loader.load();
    }
  });

  group('Browser start page and videos button', () {
    late FakeWebViewPlatform platform;
    late FakeShareGateway share;
    late WebViewVideoSniffer sniffer;
    late _MemoryRecentSites recentSites;
    late InProcessDownloadQueue queue;

    Future<void> pumpApp(
      WidgetTester tester, {
      _MemoryRecentSites? sites,
      IMediaExtractor? extractor,
    }) async {
      platform = FakeWebViewPlatform();
      InAppWebViewPlatform.instance = platform;
      share = FakeShareGateway();
      sniffer = WebViewVideoSniffer();
      recentSites = sites ?? _MemoryRecentSites();
      final _UnusedStorage storage = _UnusedStorage();
      queue = InProcessDownloadQueue(
        direct: DownloadVideoUseCase(_UnusedDownloader(), storage),
        storage: storage,
      );
      await tester.pumpWidget(
        MaterialApp(
          theme: MatineeTheme.dark(),
          home: BrowserPage(
            detector: sniffer,
            detectUseCase: DetectVideoUseCase(sniffer),
            downloadQueue: queue,
            receiveShareGateway: share,
            recentSites: recentSites,
            mediaExtractor: extractor,
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    Future<void> tearDownApp(WidgetTester tester) async {
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 30));
    }

    testWidgets(
      'shows drawing until first site visit, then up to 8 recent sites',
      (WidgetTester tester) async {
        await pumpApp(tester);
        expect(platform.created, isFalse);

        await tester.tap(find.text('Browser'));
        await tester.pumpAndSettle();
        expect(platform.created, isTrue);
        expect(platform.loadedUrls, isEmpty);
        expect(find.byType(MatineeTicket), findsOneWidget);
        expect(find.text('Find a video on the web'), findsOneWidget);
        expect(
          find.text(
            'Open a page and play the video. Matinee shows what it can save.',
          ),
          findsOneWidget,
        );
        expect(find.text('Sites you visit will show up here.'), findsOneWidget);
        expect(find.text('Search or type an address'), findsOneWidget);

        // Visit 9 sites; the start page keeps the 8 most recent after restart.
        platform.completeCreation();
        for (int i = 1; i <= 9; i++) {
          final String url = 'https://www.site$i.example/page';
          platform.showPage(url);
          platform.finishPage(url, title: 'Site $i Title');
          await tester.pump();
          await tester.pump();
        }
        await tester.pumpAndSettle();
        expect(find.byType(MatineeTicket), findsNothing);

        // Simulate app restart using the same recent sites store.
        await tearDownApp(tester);
        await pumpApp(tester, sites: recentSites);
        await tester.tap(find.text('Browser'));
        await tester.pumpAndSettle();

        expect(find.byType(MatineeTicket), findsNothing);
        expect(find.text('Site 9 Title'), findsOneWidget);
        expect(find.text('site9.example'), findsOneWidget);
        expect(find.text('Site 2 Title'), findsOneWidget);
        expect(find.text('Site 1 Title'), findsNothing);

        // Tapping a recent site opens its URL in the WebView.
        platform.completeCreation();
        await tester.tap(find.text('Site 9 Title'));
        await tester.pumpAndSettle();
        expect(
          platform.loadedUrls,
          <String>['https://www.site9.example/page'],
        );
        await tearDownApp(tester);
      },
    );

    testWidgets('non-address text searches on Google and is not saved as a site', (
      WidgetTester tester,
    ) async {
      await pumpApp(tester);
      await tester.tap(find.text('Browser'));
      await tester.pumpAndSettle();
      platform.completeCreation();

      await tester.enterText(
        find.byWidgetPredicate(
          (Widget w) =>
              w is TextField &&
              w.decoration?.hintText == 'Search or type an address',
        ),
        'funny cat videos',
      );
      await tester.tap(find.text('Go'));
      await tester.pumpAndSettle();

      const String searchUrl =
          'https://www.google.com/search?q=funny+cat+videos';
      expect(platform.loadedUrls, <String>[searchUrl]);
      platform.finishPage(searchUrl, title: 'funny cat videos - Google');
      await tester.pump();
      expect(await recentSites.list(), isEmpty);
      await tearDownApp(tester);
    });

    testWidgets(
      'going back to Videos keeps the page open and stops playing media',
      (WidgetTester tester) async {
        await pumpApp(tester);
        await tester.tap(find.text('Browser'));
        await tester.pumpAndSettle();
        platform.completeCreation();
        platform.showPage('https://site.example/watch/1');
        await tester.pumpAndSettle();
        expect(find.byType(MatineeTicket), findsNothing);

        // Return via Videos tab.
        await tester.tap(find.text('Videos'));
        await tester.pumpAndSettle();
        expect(platform.evaluatedScripts, contains(kPauseMediaJs));

        // Open Browser again: page stays loaded without reloading.
        platform.evaluatedScripts.clear();
        await tester.tap(find.text('Browser'));
        await tester.pumpAndSettle();
        expect(platform.loadedUrls, isEmpty);
        expect(find.byType(MatineeTicket), findsNothing);

        // Return via phone Back button: also pauses media.
        final NavigatorState nav = tester.state(find.byType(Navigator));
        await nav.maybePop();
        await tester.pumpAndSettle();
        expect(platform.evaluatedScripts, contains(kPauseMediaJs));
        await tearDownApp(tester);
      },
    );

    Future<void> openBrowser(WidgetTester tester) async {
      await tester.tap(find.text('Browser'));
      await tester.pumpAndSettle();
      platform.completeCreation();
      await tester.pumpAndSettle();
    }

    Finder addressField() => find.byWidgetPredicate(
      (Widget w) =>
          w is TextField &&
          w.decoration?.hintText == 'Search or type an address',
    );

    testWidgets('the WebView is paused on Videos and resumed on Browser', (
      WidgetTester tester,
    ) async {
      await pumpApp(tester);
      await openBrowser(tester);
      platform.showPage('https://site.example/watch/1');
      expect(platform.isPaused, isFalse);

      await tester.tap(find.text('Videos'));
      await tester.pumpAndSettle();
      expect(platform.isPaused, isTrue);

      await tester.tap(find.text('Browser'));
      await tester.pumpAndSettle();
      expect(platform.isPaused, isFalse);
      expect(platform.loadedUrls, isEmpty);
      await tearDownApp(tester);
    });

    testWidgets('a shared link that arrives on Browser stops what plays', (
      WidgetTester tester,
    ) async {
      await pumpApp(tester);
      await openBrowser(tester);
      platform.showPage('https://site.example/watch/1');

      share.ctrl.add('https://cdn.example/movie.mp4');
      await tester.pumpAndSettle();
      expect(find.byType(BrowserTab), findsNothing);
      expect(platform.evaluatedScripts, contains(kPauseMediaJs));
      expect(platform.isPaused, isTrue);
      await tearDownApp(tester);
    });

    testWidgets('a link opened from Videos loads in a resumed WebView', (
      WidgetTester tester,
    ) async {
      await pumpApp(tester);
      await openBrowser(tester);
      platform.showPage('https://site.example/watch/1');
      await tester.tap(find.text('Videos'));
      await tester.pumpAndSettle();
      expect(platform.isPaused, isTrue);

      share.ctrl.add('https://other.example/page');
      await tester.pumpAndSettle();
      expect(platform.loadedUrls, <String>['https://other.example/page']);
      expect(platform.isPaused, isFalse);
      await tearDownApp(tester);
    });

    testWidgets('a WebView created after leaving Browser starts paused', (
      WidgetTester tester,
    ) async {
      await pumpApp(tester);
      await tester.tap(find.text('Browser'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Videos'));
      await tester.pumpAndSettle();
      platform.completeCreation();
      await tester.pumpAndSettle();
      expect(platform.isPaused, isTrue);
      await tearDownApp(tester);
    });

    testWidgets('every page is told not to start media while hidden', (
      WidgetTester tester,
    ) async {
      await pumpApp(tester);
      await tester.tap(find.text('Browser'));
      await tester.pumpAndSettle();
      // What the script does in frames of other sites needs a real WebView:
      // see check_leaving_browser_stops_media in share_smoke_test.py.
      final UserScript script = platform.params.initialUserScripts!.single;
      expect(script.source, kNoHiddenPlayJs);
      expect(script.injectionTime, UserScriptInjectionTime.AT_DOCUMENT_START);
      expect(script.forMainFrameOnly, isFalse);
      await tearDownApp(tester);
    });

    testWidgets('media of a page that finishes loading on Videos is stopped', (
      WidgetTester tester,
    ) async {
      await pumpApp(tester);
      await openBrowser(tester);
      platform.showPage('https://site.example/watch/1');
      await tester.tap(find.text('Videos'));
      await tester.pumpAndSettle();
      platform.evaluatedScripts.clear();

      platform.finishPage('https://site.example/watch/1', title: 'Site');
      await tester.pumpAndSettle();
      expect(platform.evaluatedScripts, contains(kPauseMediaJs));
      await tearDownApp(tester);
    });

    testWidgets('a slow recent site never delays video detection', (
      WidgetTester tester,
    ) async {
      await pumpApp(tester);
      await openBrowser(tester);
      platform.titleGate = Completer<void>();
      platform.showPage('https://site.example/watch/1');
      platform.finishPage('https://site.example/watch/1', title: 'Site');
      await tester.pump();

      expect(platform.evaluatedScripts, contains(sniffer.networkHookScript));
      platform.evaluatedScripts.clear();
      await tester.pump(const Duration(seconds: 5));
      expect(platform.evaluatedScripts, contains(sniffer.pageScanScript));
      await tearDownApp(tester);
    });

    testWidgets('a page left before its title is known is not recorded', (
      WidgetTester tester,
    ) async {
      await pumpApp(tester);
      await openBrowser(tester);
      platform.titleGate = Completer<void>();
      platform.showPage('https://first.example/');
      platform.finishPage('https://first.example/', title: 'Second page title');
      await tester.pump();
      platform.showPage('https://second.example/');
      platform.titleGate!.complete();
      await tester.pumpAndSettle();
      expect(await recentSites.list(), isEmpty);
      await tearDownApp(tester);
    });

    testWidgets('a page that changes its own address is still recorded', (
      WidgetTester tester,
    ) async {
      await pumpApp(tester);
      await openBrowser(tester);
      platform.titleGate = Completer<void>();
      platform.showPage('https://site.example/');
      platform.finishPage('https://site.example/', title: 'Site');
      await tester.pump();
      platform.currentUrl = 'https://site.example/home';
      platform.titleGate!.complete();
      await tester.pumpAndSettle();
      expect((await recentSites.list()).single.title, 'Site');
      await tearDownApp(tester);
    });

    for (final (String name, bool errorFirst) in <(String, bool)>[
      ('before', true),
      ('after', false),
    ]) {
      testWidgets('an HTTP error $name the page starts is shown, not recorded', (
        WidgetTester tester,
      ) async {
        await pumpApp(tester);
        await openBrowser(tester);
        const String url = 'https://site.example/missing';
        if (errorFirst) platform.failPageWithStatus(url, 404);
        platform.showPage(url);
        if (!errorFirst) platform.failPageWithStatus(url, 404);
        platform.finishPage(url, title: 'Not found');
        await tester.pumpAndSettle();
        expect(await recentSites.list(), isEmpty);
        expect(find.text('This page didn’t load.'), findsOneWidget);

        // Retry works this time.
        platform.showPage(url);
        platform.finishPage(url, title: 'Found');
        await tester.pumpAndSettle();
        expect((await recentSites.list()).single.title, 'Found');
        expect(find.text('This page didn’t load.'), findsNothing);
        await tearDownApp(tester);
      });
    }

    testWidgets('a page opened from one that failed is recorded', (
      WidgetTester tester,
    ) async {
      await pumpApp(tester);
      await openBrowser(tester);
      platform.showPage('https://site.example/missing');
      platform.failPageWithStatus('https://site.example/missing', 404);
      // The next page is opened before the failed one finishes.
      await platform.navigate('https://site.example/');
      platform.showPage('https://site.example/');
      platform.finishPage('https://site.example/', title: 'Site');
      await tester.pumpAndSettle();
      expect((await recentSites.list()).single.title, 'Site');
      expect(find.text('This page didn’t load.'), findsNothing);
      await tearDownApp(tester);
    });

    testWidgets('a page that failed without network is not recorded', (
      WidgetTester tester,
    ) async {
      await pumpApp(tester);
      await openBrowser(tester);
      platform.showPage('https://site.example/');
      platform.failPageWithoutNetwork('https://site.example/');
      platform.finishPage('https://site.example/', title: 'Webpage not available');
      await tester.pumpAndSettle();
      expect(await recentSites.list(), isEmpty);
      expect(find.text('This page didn’t load.'), findsOneWidget);
      expect(find.text('Retry'), findsOneWidget);
      await tearDownApp(tester);
    });

    testWidgets('a blank page keeps the start page', (
      WidgetTester tester,
    ) async {
      await pumpApp(tester);
      await openBrowser(tester);
      platform.showPage('about:blank');
      await tester.pumpAndSettle();
      expect(find.byType(BrowserStartPage), findsOneWidget);

      platform.showPage('https://site.example/');
      await tester.pumpAndSettle();
      expect(find.byType(BrowserStartPage), findsNothing);
      await tearDownApp(tester);
    });

    testWidgets('the button covers no video on Videos and no running download', (
      WidgetTester tester,
    ) async {
      await pumpApp(tester);
      share.ctrl.add('https://cdn.example/movie.mp4');
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Back'));
      await tester.pumpAndSettle();
      final Finder button = find.text('1 video').hitTestable();
      expect(button, findsOneWidget);
      Rect buttonRect() => tester.getRect(find.byType(FloatingActionButton));
      expect(
        buttonRect().overlaps(tester.getRect(find.byType(VideosTab))),
        isFalse,
      );

      queue.publish(
        const DownloadSnapshot(
          jobId: 'job-1',
          name: 'other.mp4',
          phase: DownloadPhase.downloading,
          progress: 0.5,
        ),
      );
      await openBrowser(tester);
      expect(button, findsNothing);
      expect(find.byTooltip('Cancel download'), findsOneWidget);
      await tearDownApp(tester);
    });

    testWidgets('a recent site opens like a typed address', (
      WidgetTester tester,
    ) async {
      final _MemoryRecentSites sites = _MemoryRecentSites();
      await sites.record(
        const RecentSite(
          host: 'site.example',
          url: 'https://site.example/',
          title: 'Site',
          lastVisitedAtMs: 1,
        ),
      );
      final _PendingExtractor extractor = _PendingExtractor();
      await pumpApp(tester, sites: sites, extractor: extractor);
      share.ctrl.add('https://slow.example/watch');
      await tester.pump();
      await tester.pump();
      expect(find.text('Reading the link…'), findsOneWidget);

      await tester.tap(find.text('Browser'));
      await tester.pump(const Duration(seconds: 1));
      await tester.pump(const Duration(seconds: 1));
      platform.completeCreation();
      await tester.tap(find.text('Site'));
      await tester.pumpAndSettle();
      expect(platform.loadedUrls, <String>['https://site.example/']);
      expect(find.text('Reading the link…'), findsNothing);
      expect(extractor.cancelled, isTrue);
      await tearDownApp(tester);
    });

    testWidgets('the drawing does not flash before the sites are read', (
      WidgetTester tester,
    ) async {
      final _MemoryRecentSites sites = _MemoryRecentSites()
        ..gate = Completer<void>();
      await pumpApp(tester, sites: sites);
      await tester.tap(find.text('Browser'));
      await tester.pumpAndSettle();
      expect(find.byType(MatineeTicket), findsNothing);

      sites.gate!.complete();
      await tester.pumpAndSettle();
      expect(find.byType(MatineeTicket), findsOneWidget);
      await tearDownApp(tester);
    });

    testWidgets('says when a scanned page has no videos yet', (
      WidgetTester tester,
    ) async {
      await pumpApp(tester);
      share.ctrl.add('https://site.example/article');
      await tester.pumpAndSettle();
      await tester.pump(const Duration(seconds: 26));
      await tester.pumpAndSettle();
      expect(
        find.text('No videos here yet. Play the video, then look again.'),
        findsOneWidget,
      );
      await tearDownApp(tester);
    });

    testWidgets('a narrow phone with large text fits everything', (
      WidgetTester tester,
    ) async {
      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      final _MemoryRecentSites sites = _MemoryRecentSites();
      for (int i = 0; i < 8; i++) {
        await sites.record(
          RecentSite(
            host: 'a-very-long-site-name-number-$i.example',
            url: 'https://a-very-long-site-name-number-$i.example/',
            title: 'مسلسل طويل جدا الحلقة $i - Site with a long name',
            lastVisitedAtMs: i,
          ),
        );
      }
      await pumpApp(tester, sites: sites);
      await openBrowser(tester);
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      platform.showPage('https://site.example/watch/1');
      for (int i = 0; i < 12; i++) {
        await platform.request('https://cdn.example/$i.mp4');
      }
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.text('12 videos'), findsNothing);
      await tearDownApp(tester);
    });

    testWidgets('the whole address hint fits on the start page', (
      WidgetTester tester,
    ) async {
      tester.view.physicalSize = const Size(360, 720);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await pumpApp(tester);
      await openBrowser(tester);
      final RenderParagraph hint = tester.renderObject<RenderParagraph>(
        find.descendant(
          of: addressField(),
          matching: find.text('Search or type an address'),
        ),
      );
      expect(hint.didExceedMaxLines, isFalse);
      expect(
        hint.getMaxIntrinsicWidth(double.infinity),
        lessThanOrEqualTo(hint.size.width),
      );
      await tearDownApp(tester);
    });

    testWidgets('an Arabic page title reads from the right', (
      WidgetTester tester,
    ) async {
      final _MemoryRecentSites sites = _MemoryRecentSites();
      for (final (String host, String title) in <(String, String)>[
        ('ar.example', 'مسلسل - Site'),
        ('en.example', 'Site - مسلسل'),
      ]) {
        await sites.record(
          RecentSite(
            host: host,
            url: 'https://$host/',
            title: title,
            lastVisitedAtMs: 1,
          ),
        );
      }
      await pumpApp(tester, sites: sites);
      await openBrowser(tester);
      TextDirection directionOf(String text) =>
          tester.renderObject<RenderParagraph>(find.text(text)).textDirection;
      expect(directionOf('مسلسل - Site'), TextDirection.rtl);
      expect(directionOf('Site - مسلسل'), TextDirection.ltr);
      expect(
        tester.getSize(find.text('مسلسل - Site')).width,
        greaterThan(250),
        reason: 'the title fills the row, so it starts at the right edge',
      );
      await tearDownApp(tester);
    });

    testWidgets(
      'shows Saved and Recent headings only when needed and hides chevron',
      (WidgetTester tester) async {
        final _MemoryRecentSites sites = _MemoryRecentSites();
        await sites.record(
          const RecentSite(
            host: 'one.example',
            url: 'https://one.example/',
            title: 'One',
            lastVisitedAtMs: 1,
          ),
        );
        await pumpApp(tester, sites: sites);
        await openBrowser(tester);

        // Only Recent sites: no headings, no chevron.
        expect(find.text('Saved'), findsNothing);
        expect(find.text('Recent'), findsNothing);
        expect(find.byIcon(Icons.chevron_right_rounded), findsNothing);
        expect(find.byTooltip('Save'), findsOneWidget);
        expect(find.byTooltip('Remove'), findsOneWidget);

        // Save the only site: Saved shows, Recent does not.
        await tester.tap(find.byTooltip('Save'));
        await tester.pumpAndSettle();
        expect(find.text('Saved'), findsOneWidget);
        expect(find.text('Recent'), findsNothing);
        expect(find.byTooltip('Remove from saved'), findsOneWidget);
        expect(find.byTooltip('Remove'), findsNothing);
        expect(platform.loadedUrls, isEmpty);

        // Add a recent site: both Saved and Recent show.
        await sites.record(
          const RecentSite(
            host: 'two.example',
            url: 'https://two.example/',
            title: 'Two',
            lastVisitedAtMs: 2,
          ),
        );
        await tearDownApp(tester);
        await pumpApp(tester, sites: sites);
        await openBrowser(tester);
        expect(find.text('Saved'), findsOneWidget);
        expect(find.text('Recent'), findsOneWidget);
        expect(find.byTooltip('Remove from saved'), findsOneWidget);
        expect(find.byTooltip('Save'), findsOneWidget);
        expect(find.byTooltip('Remove'), findsOneWidget);
        await tearDownApp(tester);
      },
    );

    testWidgets(
      'action buttons have 44px tap areas, do not open sites, and removing last restores ticket',
      (WidgetTester tester) async {
        final _MemoryRecentSites sites = _MemoryRecentSites();
        await sites.record(
          const RecentSite(
            host: 'one.example',
            url: 'https://one.example/',
            title: 'One',
            lastVisitedAtMs: 1,
          ),
        );
        await pumpApp(tester, sites: sites);
        await openBrowser(tester);

        final Size saveSize = tester.getSize(find.byTooltip('Save'));
        final Size removeSize = tester.getSize(find.byTooltip('Remove'));
        expect(saveSize.width, greaterThanOrEqualTo(MatineeTheme.minTapTarget));
        expect(saveSize.height, greaterThanOrEqualTo(MatineeTheme.minTapTarget));
        expect(removeSize.width, greaterThanOrEqualTo(MatineeTheme.minTapTarget));
        expect(
          removeSize.height,
          greaterThanOrEqualTo(MatineeTheme.minTapTarget),
        );

        await tester.tap(find.byTooltip('Save'));
        await tester.pumpAndSettle();
        expect(platform.loadedUrls, isEmpty);

        final Size unsaveSize = tester.getSize(
          find.byTooltip('Remove from saved'),
        );
        expect(unsaveSize.width, greaterThanOrEqualTo(MatineeTheme.minTapTarget));
        expect(
          unsaveSize.height,
          greaterThanOrEqualTo(MatineeTheme.minTapTarget),
        );

        await tester.tap(find.byTooltip('Remove from saved'));
        await tester.pumpAndSettle();
        expect(platform.loadedUrls, isEmpty);

        await tester.tap(find.byTooltip('Remove'));
        await tester.pumpAndSettle();
        expect(platform.loadedUrls, isEmpty);
        expect(find.byType(MatineeTicket), findsOneWidget);
        await tearDownApp(tester);
      },
    );

    testWidgets('shows a message when saving a ninth site', (
      WidgetTester tester,
    ) async {
      final _MemoryRecentSites sites = _MemoryRecentSites();
      for (int i = 1; i <= 8; i++) {
        await sites.record(
          RecentSite(
            host: 'saved$i.example',
            url: 'https://saved$i.example/',
            title: 'Saved $i',
            lastVisitedAtMs: i * 1000,
          ),
        );
        await sites.setSaved('saved$i.example', true);
      }
      await sites.record(
        const RecentSite(
          host: 'ninth.example',
          url: 'https://ninth.example/',
          title: 'Ninth',
          lastVisitedAtMs: 9000,
        ),
      );
      await pumpApp(tester, sites: sites);
      await openBrowser(tester);

      final Finder saveButton = find.byTooltip('Save');
      await tester.ensureVisible(saveButton);
      await tester.pumpAndSettle();
      await tester.tap(saveButton);
      await tester.pumpAndSettle();
      expect(
        find.text('You can save up to 8 sites. Unsave one first.'),
        findsOneWidget,
      );
      expect(find.text('Recent'), findsOneWidget);
      await tearDownApp(tester);
    });
  });
}
