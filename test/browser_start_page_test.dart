import 'package:downloader/domain/detect_video_use_case.dart';
import 'package:downloader/domain/download_request.dart';
import 'package:downloader/domain/download_video_use_case.dart';
import 'package:downloader/domain/i_file_downloader.dart';
import 'package:downloader/domain/i_recent_sites.dart';
import 'package:downloader/domain/i_storage_gateway.dart';
import 'package:downloader/infrastructure/webview_video_sniffer.dart';
import 'package:downloader/presentation/browser/browser_tab.dart';
import 'package:downloader/presentation/browser_page.dart';
import 'package:downloader/presentation/theme/matinee_theme.dart';
import 'package:downloader/presentation/widgets/matinee_ticket.dart';
import 'package:flutter/material.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fake_browser.dart';
import 'support/in_process_download_queue.dart';

class _MemoryRecentSites implements IRecentSites {
  final Map<String, RecentSite> _byHost = <String, RecentSite>{};

  @override
  Future<List<RecentSite>> list({int limit = IRecentSites.defaultLimit}) async {
    final List<RecentSite> all = _byHost.values.toList()
      ..sort(
        (RecentSite a, RecentSite b) =>
            b.lastVisitedAtMs.compareTo(a.lastVisitedAtMs),
      );
    return all.take(limit).toList(growable: false);
  }

  @override
  Future<void> record(RecentSite site) async {
    _byHost[site.host] = site;
  }

  @override
  Future<void> clear() async => _byHost.clear();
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
  group('Browser start page and videos button', () {
    late FakeWebViewPlatform platform;
    late FakeShareGateway share;
    late WebViewVideoSniffer sniffer;
    late _MemoryRecentSites recentSites;

    Future<void> pumpApp(
      WidgetTester tester, {
      _MemoryRecentSites? sites,
    }) async {
      platform = FakeWebViewPlatform();
      InAppWebViewPlatform.instance = platform;
      share = FakeShareGateway();
      sniffer = WebViewVideoSniffer();
      recentSites = sites ?? _MemoryRecentSites();
      final _UnusedStorage storage = _UnusedStorage();
      await tester.pumpWidget(
        MaterialApp(
          theme: MatineeTheme.dark(),
          home: BrowserPage(
            detector: sniffer,
            detectUseCase: DetectVideoUseCase(sniffer),
            downloadQueue: InProcessDownloadQueue(
              direct: DownloadVideoUseCase(_UnusedDownloader(), storage),
              storage: storage,
            ),
            receiveShareGateway: share,
            recentSites: recentSites,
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
      'bottom button shows video count and hides unknown quality in picker',
      (WidgetTester tester) async {
        await pumpApp(tester);
        await tester.tap(find.text('Browser'));
        await tester.pumpAndSettle();
        platform.completeCreation();
        platform.showPage('https://site.example/watch/1');

        await platform.request('https://cdn.example/one.mp4');
        await tester.pumpAndSettle();
        expect(find.text('1 video'), findsOneWidget);

        await platform.request('https://cdn.example/two_720p.mp4');
        await platform.request('https://cdn.example/three.mp4');
        await tester.pumpAndSettle();
        expect(find.text('3 videos'), findsOneWidget);

        await tester.tap(find.text('3 videos'));
        await tester.pumpAndSettle();
        expect(find.text('Videos found (3)'), findsOneWidget);
        expect(find.text('720p'), findsOneWidget);
        expect(find.byIcon(Icons.hd_rounded), findsOneWidget);
        await tearDownApp(tester);
      },
    );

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
  });
}
