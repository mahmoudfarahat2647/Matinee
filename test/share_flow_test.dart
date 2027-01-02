import 'dart:async';
import 'dart:convert';

import 'package:downloader/domain/detect_video_use_case.dart';
import 'package:downloader/domain/download_job.dart';
import 'package:downloader/domain/download_record.dart';
import 'package:downloader/domain/download_request.dart';
import 'package:downloader/domain/download_snapshot.dart';
import 'package:downloader/domain/download_video_use_case.dart';
import 'package:downloader/domain/i_file_downloader.dart';
import 'package:downloader/domain/i_receive_share_gateway.dart';
import 'package:downloader/domain/i_storage_gateway.dart';
import 'package:downloader/infrastructure/receive_share_gateway.dart';
import 'package:downloader/infrastructure/webview_video_sniffer.dart';
import 'package:downloader/presentation/browser_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:receive_sharing_intent/receive_sharing_intent.dart';

import 'support/fake_browser.dart';
import 'support/in_process_download_queue.dart';

class _FakeDownloader implements IFileDownloader {
  final List<DownloadRequest> requests = <DownloadRequest>[];

  /// Reported instead of a finished download when set.
  String? error;

  @override
  Future<void> download(
    DownloadRequest request, {
    required void Function(double progress) onProgress,
    required void Function(String tempPath) onComplete,
    required void Function(String error) onError,
  }) async {
    requests.add(request);
    final String? failure = error;
    if (failure != null) return onError(failure);
    onComplete('/tmp/vd.tmp');
  }

  @override
  void cancel() {}
}

class _FakeStorage implements IStorageGateway {
  /// Holds the copy into Downloads open until completed, when set.
  Completer<void>? gate;

  @override
  Future<SavedFile> saveToDownloads(
    String tempFilePath,
    String fileName,
  ) async {
    await gate?.future;
    return SavedFile(uri: '/Download/$fileName', fileName: fileName);
  }
}

SharedMediaFile _sharedText(String text) =>
    SharedMediaFile(path: text, type: SharedMediaType.text);

void main() {
  group('ReceiveShareGateway delivery', () {
    test('cold-start link is kept until the UI subscribes', () async {
      ReceiveSharingIntent.setMockValues(
        initialMedia: <SharedMediaFile>[
          _sharedText('My clip https://site.example.com/watch/1'),
        ],
        mediaStream: const Stream<List<SharedMediaFile>>.empty(),
      );
      final ReceiveShareGateway gateway = ReceiveShareGateway();
      // The platform answers before the first frame subscribes.
      await Future<void>.delayed(const Duration(milliseconds: 5));

      final List<String> received = <String>[];
      gateway.incomingUrls.listen(received.add);
      await Future<void>.delayed(const Duration(milliseconds: 5));

      expect(received, <String>['https://site.example.com/watch/1']);
      gateway.dispose();
    });

    test('links shared while running are delivered exactly once', () async {
      final StreamController<List<SharedMediaFile>> live =
          StreamController<List<SharedMediaFile>>.broadcast();
      ReceiveSharingIntent.setMockValues(
        initialMedia: <SharedMediaFile>[],
        mediaStream: live.stream,
      );
      final ReceiveShareGateway gateway = ReceiveShareGateway();
      final List<String> received = <String>[];
      gateway.incomingUrls.listen(received.add);

      live.add(<SharedMediaFile>[_sharedText('https://a.example.com/1')]);
      await Future<void>.delayed(const Duration(milliseconds: 5));

      expect(received, <String>['https://a.example.com/1']);
      gateway.dispose();
      await live.close();
    });
  });

  group('BrowserPage shared links', () {
    late FakeWebViewPlatform platform;
    late FakeShareGateway share;
    late _FakeDownloader downloader;
    late _FakeStorage storage;
    late WebViewVideoSniffer sniffer;
    late InProcessDownloadQueue queue;

    Future<void> pumpPage(
      WidgetTester tester, {
      IReceiveShareGateway? gateway,
      void Function(InProcessDownloadQueue queue)? setUpQueue,
    }) async {
      platform = FakeWebViewPlatform();
      InAppWebViewPlatform.instance = platform;
      share = FakeShareGateway();
      downloader = _FakeDownloader();
      storage = _FakeStorage();
      sniffer = WebViewVideoSniffer();
      queue = InProcessDownloadQueue(
        direct: DownloadVideoUseCase(downloader, storage),
        storage: storage,
      );
      setUpQueue?.call(queue);
      await tester.pumpWidget(
        MaterialApp(
          home: BrowserPage(
            detector: sniffer,
            detectUseCase: DetectVideoUseCase(sniffer),
            downloadQueue: queue,
            receiveShareGateway: gateway ?? share,
          ),
        ),
      );
    }

    /// Unmounts the page (cancelling its timers) and drains pending probes.
    Future<void> tearDownPage(WidgetTester tester) async {
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 30));
    }

    Future<void> shareLink(WidgetTester tester, String url) async {
      share.ctrl.add(url);
      await tester.pump();
      await tester.pump();
    }

    Future<void> openBrowser(WidgetTester tester) async {
      await tester.tap(find.text('Browser'));
      await tester.pump();
      await tester.pump();
      platform.completeCreation();
      await tester.pump();
    }

    Future<String> injectVideoButtonToken(WidgetTester tester) async {
      final RegExp wrapper = RegExp(
        r'^\(function\(__mvbToken\)\{.*\}\)\(("[^"]*")\);$',
        dotAll: true,
      );
      String? findToken() {
        for (int i = platform.evaluatedScripts.length - 1; i >= 0; i--) {
          final RegExpMatch? match = wrapper.firstMatch(
            platform.evaluatedScripts[i],
          );
          if (match != null) {
            return jsonDecode(match.group(1)!) as String;
          }
        }
        return null;
      }

      platform.finishPage(platform.currentUrl ?? 'https://site.example.com/');
      await tester.pump();
      await tester.pump();
      final String? token = findToken();
      expect(token, isNotNull);
      return token!;
    }

    Future<Map<String, dynamic>> lastVideoButtonUpdate() async {
      final RegExp updateCall = RegExp(
        r'window\.__matineeVideoButtons\.update\((.*)\);\s*$',
        dotAll: true,
      );
      for (int i = platform.evaluatedScripts.length - 1; i >= 0; i--) {
        final RegExpMatch? match = updateCall.firstMatch(
          platform.evaluatedScripts[i],
        );
        if (match != null) {
          return jsonDecode(match.group(1)!) as Map<String, dynamic>;
        }
      }
      throw StateError('No video button update emitted');
    }

    Future<bool> hasOfferedSingleVideo(WidgetTester tester) async {
      final String token = await injectVideoButtonToken(tester);
      await platform.callJsHandler('videoButton', <Object?>[
        <String, Object?>{
          'token': token,
          'action': 'tap',
          'videoId': 'mvb_probe',
          'singlePlayer': true,
        },
      ]);
      await tester.pump();
      final Map<String, dynamic> msg = await lastVideoButtonUpdate();
      await platform.callJsHandler('videoButton', <Object?>[
        <String, Object?>{
          'token': token,
          'action': 'close',
          'videoId': 'mvb_probe',
          'requestId': msg['requestId'],
        },
      ]);
      await tester.pump();
      return msg['state'] == 'choices';
    }

    Future<void> downloadSingleVideo(
      WidgetTester tester, {
      bool settle = true,
    }) async {
      final String token = await injectVideoButtonToken(tester);
      await platform.callJsHandler('videoButton', <Object?>[
        <String, Object?>{
          'token': token,
          'action': 'tap',
          'videoId': 'mvb_1',
          'singlePlayer': true,
        },
      ]);
      await tester.pump();
      final Map<String, dynamic> msg = await lastVideoButtonUpdate();
      expect(msg['state'], 'choices');
      final Map<String, dynamic> original =
          (msg['choices'] as List<dynamic>).first as Map<String, dynamic>;
      await platform.callJsHandler('videoButton', <Object?>[
        <String, Object?>{
          'token': token,
          'action': 'pick',
          'videoId': 'mvb_1',
          'requestId': msg['requestId'],
          'choiceId': original['id'],
        },
      ]);
      if (settle) {
        await tester.pumpAndSettle();
      } else {
        await tester.pump();
      }
    }

    testWidgets('a share that launches the app opens the shared page', (
      WidgetTester tester,
    ) async {
      ReceiveSharingIntent.setMockValues(
        initialMedia: <SharedMediaFile>[
          _sharedText('Watch this! https://site.example.com/watch/9'),
        ],
        mediaStream: const Stream<List<SharedMediaFile>>.empty(),
      );
      final ReceiveShareGateway gateway = ReceiveShareGateway();
      await tester.pump(const Duration(milliseconds: 5));
      await pumpPage(tester, gateway: gateway);
      await tester.pump();
      platform.completeCreation();
      await tester.pump();

      expect(platform.loadedUrls, <String>['https://site.example.com/watch/9']);
      await tearDownPage(tester);
      gateway.dispose();
    });

    testWidgets('a known video is not reported as missing when re-shared', (
      WidgetTester tester,
    ) async {
      await pumpPage(tester);
      await openBrowser(tester);
      for (int i = 0; i < 2; i++) {
        await shareLink(tester, 'https://site.example.com/watch/1');
        platform.showPage('https://site.example.com/watch/1');
        await platform.request('https://cdn.example.com/first.mp4');
        await tester.pump(const Duration(seconds: 26));
        await tester.pumpAndSettle();
        expect(find.text('No videos here yet. Play the video, then look again.'), findsNothing);
        expect(await hasOfferedSingleVideo(tester), isTrue);
      }
      await tearDownPage(tester);
    });

    testWidgets('link arriving before the WebView exists is opened later', (
      WidgetTester tester,
    ) async {
      await pumpPage(tester);
      await shareLink(tester, 'https://site.example.com/watch/1');
      expect(platform.loadedUrls, isEmpty);

      platform.completeCreation();
      await tester.pump();

      expect(platform.loadedUrls, <String>['https://site.example.com/watch/1']);
      await tearDownPage(tester);
    });

    testWidgets('link arriving while running is opened immediately', (
      WidgetTester tester,
    ) async {
      await pumpPage(tester);
      await openBrowser(tester);
      await shareLink(tester, 'https://site.example.com/watch/2');

      expect(platform.loadedUrls, <String>['https://site.example.com/watch/2']);
      await tearDownPage(tester);
    });

    testWidgets('cleartext link is upgraded to https', (
      WidgetTester tester,
    ) async {
      await pumpPage(tester);
      await openBrowser(tester);
      await shareLink(tester, 'http://site.example.com/v/3?a=1');

      expect(platform.loadedUrls, <String>['https://site.example.com/v/3?a=1']);
      await tearDownPage(tester);
    });

    testWidgets('direct video link is offered for download', (
      WidgetTester tester,
    ) async {
      await pumpPage(tester);
      await shareLink(tester, 'https://cdn.example.com/movie.mp4');
      await tester.pumpAndSettle();
      expect(platform.created, isFalse);
      expect(find.text('Original'), findsOneWidget);
      await tester.tap(find.text('Original'));
      await tester.pumpAndSettle();

      expect(
        downloader.requests.single.url,
        'https://cdn.example.com/movie.mp4',
      );
      final DirectDownloadJob job = queue.enqueued.single as DirectDownloadJob;
      expect(job.pageUrl, 'https://cdn.example.com/movie.mp4');
      await tearDownPage(tester);
    });

    testWidgets('browser page video stores its page URL and cleaned identity', (
      WidgetTester tester,
    ) async {
      await pumpPage(tester);
      await openBrowser(tester);
      await shareLink(tester, 'https://site.example.com/watch/42');
      platform.showPage('https://site.example.com/watch/42');
      await platform.request(
        'HTTPS://CDN.Example.COM/Videos/clip.mp4?token=abc',
      );
      await tester.pumpAndSettle();
      await downloadSingleVideo(tester);

      final DirectDownloadJob job = queue.enqueued.single as DirectDownloadJob;
      expect(job.pageUrl, 'https://site.example.com/watch/42');
      final DownloadRecord row = (await queue.store.get(job.id))!;
      expect(row.pageUrl, 'https://site.example.com/watch/42');
      expect(row.videoKey, 'https://cdn.example.com/Videos/clip.mp4?token=abc');
      await tearDownPage(tester);
    });

    testWidgets('reports when the shared page has no video', (
      WidgetTester tester,
    ) async {
      await pumpPage(tester);
      await openBrowser(tester);
      await shareLink(tester, 'https://site.example.com/article');
      await tester.pumpAndSettle();
      await tester.pump(const Duration(seconds: 26));
      await tester.pumpAndSettle();

      expect(find.text('No videos here yet. Play the video, then look again.'), findsOneWidget);
      await tearDownPage(tester);
    });

    testWidgets('same video can be shared again after it was downloaded', (
      WidgetTester tester,
    ) async {
      await pumpPage(tester);
      await shareLink(tester, 'https://cdn.example.com/movie.mp4');
      await tester.pumpAndSettle();
      await tester.tap(find.text('Original'));
      await tester.pumpAndSettle();

      await shareLink(tester, 'https://cdn.example.com/movie.mp4');
      await tester.pumpAndSettle();
      expect(find.text('Original'), findsOneWidget);
      await tester.tap(find.text('Original'));
      await tester.pumpAndSettle();

      expect(downloader.requests, hasLength(2));
      await tearDownPage(tester);
    });

    testWidgets('sharing a new page drops videos of the previous page', (
      WidgetTester tester,
    ) async {
      await pumpPage(tester);
      await openBrowser(tester);
      await shareLink(tester, 'https://site.example.com/watch/1');
      platform.showPage('https://site.example.com/watch/1');
      await platform.request('https://cdn.example.com/first.mp4');
      await tester.pumpAndSettle();

      await shareLink(tester, 'https://site.example.com/watch/2');
      await tester.pumpAndSettle();
      expect(await hasOfferedSingleVideo(tester), isFalse);

      platform.showPage('https://site.example.com/watch/2');
      await platform.request('https://cdn.example.com/second.mp4');
      await tester.pumpAndSettle();
      await downloadSingleVideo(tester);
      expect(
        downloader.requests.single.url,
        'https://cdn.example.com/second.mp4',
      );
      await tearDownPage(tester);
    });

    testWidgets('page request headers reach the download', (
      WidgetTester tester,
    ) async {
      await pumpPage(tester);
      await openBrowser(tester);
      platform.showPage('https://site.example.com/watch/1');
      await platform.request(
        'https://cdn.example.com/hot.mp4',
        headers: <String, String>{
          'referer': 'https://site.example.com/',
          'User-Agent': 'UA',
          'Range': 'bytes=0-',
        },
      );
      await tester.pumpAndSettle();
      await downloadSingleVideo(tester);

      expect(downloader.requests.single.headers, <String, String>{
        'Referer': 'https://site.example.com/',
        'User-Agent': 'UA',
      });
      await tearDownPage(tester);
    });

    testWidgets('app deep links do not replace the page with an error', (
      WidgetTester tester,
    ) async {
      await pumpPage(tester);
      await openBrowser(tester);

      expect(
        await platform.navigate('snssdk1233://aweme/detail/1'),
        NavigationActionPolicy.CANCEL,
      );
      expect(
        await platform.navigate('https://site.example.com/next'),
        NavigationActionPolicy.ALLOW,
      );
      expect(platform.loadedUrls, isEmpty);
      await tearDownPage(tester);
    });

    testWidgets('server redirect to an intent link opens its web fallback', (
      WidgetTester tester,
    ) async {
      await pumpPage(tester);
      await openBrowser(tester);

      expect(
        await platform.navigate(
          'intent://v/1#Intent;scheme=app;package=com.x;'
          'S.browser_fallback_url=https%3A%2F%2Fsite.example.com%2Fv%2F1;end',
          isRedirect: true,
        ),
        NavigationActionPolicy.CANCEL,
      );
      expect(platform.loadedUrls, <String>['https://site.example.com/v/1']);
      await tearDownPage(tester);
    });

    testWidgets('a shared web page named like a video is opened and scanned', (
      WidgetTester tester,
    ) async {
      const String url = 'https://files.example.com/s/clip.mp4?dl=0';
      await pumpPage(tester);
      await shareLink(tester, url);
      expect(platform.created, isFalse);
      // The background probe learns what the server really sends.
      sniffer.handleUrl(url, contentType: 'text/html; charset=utf-8');
      await tester.pump();
      expect(platform.created, isTrue);
      platform.completeCreation();
      await tester.pumpAndSettle();

      expect(platform.loadedUrls, <String>[url]);
      platform.showPage(url);
      await platform.request(url, isForMainFrame: true);
      await tester.pumpAndSettle();
      expect(await hasOfferedSingleVideo(tester), isFalse);

      await platform.request('https://cdn.example.com/real.mp4');
      await tester.pumpAndSettle();
      expect(await hasOfferedSingleVideo(tester), isTrue);
      await tearDownPage(tester);
    });

    testWidgets('a shared link that downloads as a web page is opened', (
      WidgetTester tester,
    ) async {
      const String url = 'https://files.example.com/s/clip.mp4?dl=0';
      await pumpPage(tester);
      await shareLink(tester, url);
      await tester.pumpAndSettle();
      downloader.error = 'The server returned a web page instead of the video';
      await tester.tap(find.text('Original'));
      await tester.pumpAndSettle();
      expect(platform.created, isTrue);
      platform.completeCreation();
      await tester.pump();

      expect(platform.loadedUrls, <String>[url]);
      expect(find.textContaining('Download failed'), findsNothing);
      // Sharing it again goes straight to the page.
      await shareLink(tester, url);
      expect(platform.loadedUrls, <String>[url, url]);
      await tearDownPage(tester);
    });

    testWidgets('the old page cannot offer videos while the new one loads', (
      WidgetTester tester,
    ) async {
      await pumpPage(tester);
      await openBrowser(tester);
      platform.showPage('https://site.example.com/watch/1');
      await platform.request('https://cdn.example.com/first.mp4');
      await tester.pumpAndSettle();

      await shareLink(tester, 'https://site.example.com/article');
      await platform.request('https://cdn.example.com/first.mp4');
      await platform.request('https://cdn.example.com/next.mp4');
      await tester.pumpAndSettle();
      expect(await hasOfferedSingleVideo(tester), isFalse);

      platform.showPage('https://site.example.com/article');
      await tester.pump(const Duration(seconds: 26));
      await tester.pumpAndSettle();
      expect(find.text('No videos here yet. Play the video, then look again.'), findsOneWidget);
      await tearDownPage(tester);
    });

    testWidgets('late details about an old video do not offer it again', (
      WidgetTester tester,
    ) async {
      const String url = 'https://cdn.example.com/v/12345';
      await pumpPage(tester);
      await openBrowser(tester);
      platform.showPage('https://site.example.com/watch/1');
      await platform.request(url);
      await shareLink(tester, 'https://site.example.com/article');
      platform.showPage('https://site.example.com/article');
      sniffer.handleUrl(url, contentType: 'video/mp4');
      await tester.pumpAndSettle();

      expect(await hasOfferedSingleVideo(tester), isFalse);
      await tearDownPage(tester);
    });

    testWidgets('a shared video is offered without those of the open page', (
      WidgetTester tester,
    ) async {
      await pumpPage(tester);
      await openBrowser(tester);
      platform.showPage('https://site.example.com/watch/1');
      await platform.request('https://cdn.example.com/first.mp4');
      await tester.pumpAndSettle();

      await shareLink(tester, 'https://cdn.example.com/movie.mp4');
      await platform.request('https://cdn.example.com/first.mp4');
      await tester.pumpAndSettle();

      expect(find.text('Original'), findsOneWidget);
      expect(find.text('https://cdn.example.com/movie.mp4'), findsOneWidget);
      await tester.tap(find.byTooltip('Back'));
      await tester.pumpAndSettle();
      await tester.tap(find.byIcon(Icons.download));
      await tester.pumpAndSettle();
      expect(find.text('Videos found (1)'), findsOneWidget);
      await tearDownPage(tester);
    });

    testWidgets('a shared link that redirects to a video offers it', (
      WidgetTester tester,
    ) async {
      await pumpPage(tester);
      await openBrowser(tester);
      await shareLink(tester, 'https://site.example.com/get/1');
      await platform.request(
        'https://cdn.example.com/movie.mp4',
        isForMainFrame: true,
      );
      sniffer.handleUrl(
        'https://cdn.example.com/movie.mp4',
        contentType: 'video/mp4',
      );
      await tester.pumpAndSettle();

      expect(await hasOfferedSingleVideo(tester), isTrue);
      await tearDownPage(tester);
    });

    testWidgets('a page that is only named like a video is never offered', (
      WidgetTester tester,
    ) async {
      const String url = 'https://files.example.com/scl/clip.mp4?key=1';
      await pumpPage(tester);
      await openBrowser(tester);
      await shareLink(tester, 'https://files.example.com/s/1');
      await platform.request(url, isForMainFrame: true);
      platform.showPage(url);
      await tester.pumpAndSettle();
      expect(await hasOfferedSingleVideo(tester), isFalse);

      sniffer.handleUrl(url, contentType: 'text/html');
      await tester.pumpAndSettle();
      await platform.request(url);
      await tester.pump(const Duration(seconds: 26));
      await tester.pumpAndSettle();
      expect(await hasOfferedSingleVideo(tester), isFalse);
      expect(find.text('No videos here yet. Play the video, then look again.'), findsOneWidget);
      await tearDownPage(tester);
    });

    testWidgets('a page linking to itself is withdrawn once probed', (
      WidgetTester tester,
    ) async {
      const String url = 'https://files.example.com/scl/clip.mp4?key=1';
      await pumpPage(tester);
      await openBrowser(tester);
      await platform.request(url, isForMainFrame: true);
      platform.showPage(url);
      await platform.request(url);
      sniffer.handleUrl(url, contentType: 'text/html');
      await tester.pumpAndSettle();

      expect(await hasOfferedSingleVideo(tester), isFalse);
      await tearDownPage(tester);
    });

    testWidgets('a link already known to be a page is not offered on opening', (
      WidgetTester tester,
    ) async {
      const String url = 'https://files.example.com/scl/clip.mp4?key=1';
      await pumpPage(tester);
      await openBrowser(tester);
      sniffer.handleUrl(url, contentType: 'text/html');
      await tester.pumpAndSettle();
      await shareLink(tester, 'https://files.example.com/s/1');
      await platform.request(url, isForMainFrame: true);
      platform.showPage(url);
      await tester.pumpAndSettle();

      expect(await hasOfferedSingleVideo(tester), isFalse);
      await tearDownPage(tester);
    });

    testWidgets('a video opened as a page is offered when the page plays it', (
      WidgetTester tester,
    ) async {
      const String url = 'https://cdn.example.com/movie.mp4';
      await pumpPage(tester);
      await openBrowser(tester);
      await platform.request(url, isForMainFrame: true);
      platform.showPage(url);
      await tester.pumpAndSettle();
      expect(await hasOfferedSingleVideo(tester), isFalse);

      await platform.request(url);
      await tester.pumpAndSettle();
      expect(await hasOfferedSingleVideo(tester), isTrue);
      await tearDownPage(tester);
    });

    testWidgets('an intent fallback that loops is opened only once', (
      WidgetTester tester,
    ) async {
      const String intent =
          'intent://v/1#Intent;scheme=app;package=com.x;'
          'S.browser_fallback_url=https%3A%2F%2Fsite.example.com%2Fv%2F1;end';
      const String page = 'https://site.example.com/v/1';
      await pumpPage(tester);
      await openBrowser(tester);

      await platform.navigate(intent, isRedirect: true);
      await platform.navigate(intent, isRedirect: true);
      await tester.pump();
      expect(platform.loadedUrls, <String>[page]);
      expect(find.textContaining('only opens in its own app'), findsOneWidget);

      // Once a page did open, the same link may be followed again.
      platform.showPage('https://site.example.com/other');
      await platform.navigate(intent, isRedirect: true);
      expect(platform.loadedUrls, <String>[page, page]);
      await tearDownPage(tester);
    });

    testWidgets('cancel is not offered once the file is being saved', (
      WidgetTester tester,
    ) async {
      await pumpPage(tester);
      storage.gate = Completer<void>();
      await shareLink(tester, 'https://cdn.example.com/movie.mp4');
      await tester.pumpAndSettle();
      await tester.tap(find.text('Original'));
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));

      expect(find.text('Saving to your phone…'), findsOneWidget);
      expect(find.byTooltip('Cancel download'), findsNothing);

      storage.gate!.complete();
      await tester.pumpAndSettle();
      expect(find.text('Saving to your phone…'), findsNothing);
      await tearDownPage(tester);
    });

    testWidgets('a download already running is shown when the page opens', (
      WidgetTester tester,
    ) async {
      await pumpPage(
        tester,
        setUpQueue: (InProcessDownloadQueue queue) => queue.publish(
          const DownloadSnapshot(
            jobId: 'old',
            name: 'running.mp4',
            phase: DownloadPhase.downloading,
            progress: 0.42,
          ),
        ),
      );
      await tester.pump();

      expect(find.text('running.mp4'), findsOneWidget);
      expect(find.text('42%'), findsOneWidget);
      queue.publish(
        const DownloadSnapshot(
          jobId: 'old',
          name: 'running.mp4',
          phase: DownloadPhase.merging,
          waiting: 1,
        ),
      );
      await tester.pump();
      await tester.pump();
      expect(find.text('Putting it together…'), findsOneWidget);
      expect(find.text('1 more waiting'), findsOneWidget);

      await openBrowser(tester);
      expect(find.text('Merging… · 1 waiting'), findsOneWidget);
      await tearDownPage(tester);
    });

    testWidgets('a second download can be started while one runs', (
      WidgetTester tester,
    ) async {
      await pumpPage(tester);
      storage.gate = Completer<void>();
      await openBrowser(tester);
      platform.showPage('https://site.example.com/watch/1');
      await platform.request('https://cdn.example.com/one.mp4');
      await tester.pumpAndSettle();
      await downloadSingleVideo(tester, settle: false);
      await tester.pump(const Duration(seconds: 1));

      expect(find.text('Saving…'), findsOneWidget);
      expect(await hasOfferedSingleVideo(tester), isTrue);
      storage.gate!.complete();
      await tester.pumpAndSettle();
      await tearDownPage(tester);
    });

    testWidgets('an unseen failure from earlier can be retried', (
      WidgetTester tester,
    ) async {
      final DirectDownloadJob job = DirectDownloadJob(
        id: 'cut',
        request: DownloadRequest(
          url: 'https://cdn.example.com/cut.mp4',
          suggestedFileName: 'cut.mp4',
          detectedAt: DateTime(2026),
        ),
      );
      await pumpPage(
        tester,
        setUpQueue: (InProcessDownloadQueue queue) =>
            queue.unseenFailures = <DownloadRecord>[
              DownloadRecord(
                id: job.id,
                state: DownloadState.failed,
                position: 1,
                title: job.displayName,
                job: job,
                failureReason: 'timeout',
                failureUnseen: true,
              ),
            ],
      );
      await tester.pumpAndSettle();
      expect(queue.resumeCalls, 1);
      expect(find.text('Download failed: timeout'), findsOneWidget);
      await tester.tap(find.text('Retry'));
      await tester.pumpAndSettle();

      expect(downloader.requests.single.url, job.request.url);
      await tearDownPage(tester);
    });

    testWidgets('a failure from before the app was reopened can be retried', (
      WidgetTester tester,
    ) async {
      await pumpPage(tester);
      queue.publish(
        DownloadSnapshot(
          jobId: 'old',
          name: 'old.mp4',
          phase: DownloadPhase.failed,
          message: 'broken',
          job: DirectDownloadJob(
            id: 'old',
            request: DownloadRequest(
              url: 'https://cdn.example.com/old.mp4',
              suggestedFileName: 'old.mp4',
              detectedAt: DateTime(2026),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Download failed: broken'), findsOneWidget);
      await tester.tap(find.text('Retry'));
      await tester.pumpAndSettle();
      expect(
        downloader.requests.single.url,
        'https://cdn.example.com/old.mp4',
      );
      await tearDownPage(tester);
    });

    testWidgets('a download that cannot be queued says why', (
      WidgetTester tester,
    ) async {
      await pumpPage(
        tester,
        setUpQueue: (InProcessDownloadQueue queue) =>
            queue.refusal = StateError('Storage permission denied'),
      );
      await shareLink(tester, 'https://cdn.example.com/movie.mp4');
      await tester.pumpAndSettle();
      await tester.tap(find.text('Original'));
      await tester.pumpAndSettle();
      expect(
        find.text('Download failed: Storage permission denied'),
        findsOneWidget,
      );
      await tearDownPage(tester);
    });
  });
}
