import 'dart:async';
import 'dart:convert';

import 'package:downloader/domain/app_update.dart';
import 'package:downloader/domain/detect_video_use_case.dart';
import 'package:downloader/domain/download_job.dart';
import 'package:downloader/domain/download_record.dart';
import 'package:downloader/domain/download_request.dart';
import 'package:downloader/domain/download_video_use_case.dart';
import 'package:downloader/domain/i_file_downloader.dart';
import 'package:downloader/domain/i_media_extractor.dart';
import 'package:downloader/domain/i_saved_files.dart';
import 'package:downloader/domain/i_settings_store.dart';
import 'package:downloader/domain/i_storage_gateway.dart';
import 'package:downloader/domain/media_info.dart';
import 'package:downloader/domain/preferred_quality.dart';
import 'package:downloader/domain/read_link_use_case.dart';
import 'package:downloader/infrastructure/webview_video_sniffer.dart';
import 'package:downloader/presentation/browser/video_button_controller.dart';
import 'package:downloader/presentation/browser_page.dart';
import 'package:downloader/presentation/widgets/address_bar.dart';
import 'package:downloader/presentation/widgets/video_picker_sheet.dart';
import 'package:flutter/material.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fake_browser.dart';
import 'support/in_process_download_queue.dart';

final RegExp _updateCall = RegExp(
  r'window\.__matineeVideoButtons\.update\((.*)\);\s*$',
  dotAll: true,
);

final RegExp _injectedWrapper = RegExp(
  r'^\(function\(__mvbToken\)\{.*\}\)\(("[^"]*")\);$',
  dotAll: true,
);

final RegExp _configureCall = RegExp(
  r'window\.__matineeVideoButtons\.configure\(.*\);\s*$',
  dotAll: true,
);

List<Map<String, dynamic>> _videoButtonUpdates(FakeWebViewPlatform platform) {
  final List<Map<String, dynamic>> out = <Map<String, dynamic>>[];
  for (final String script in platform.evaluatedScripts) {
    final RegExpMatch? match = _updateCall.firstMatch(script);
    if (match == null) continue;
    out.add(jsonDecode(match.group(1)!) as Map<String, dynamic>);
  }
  return out;
}

String? _latestInjectedToken(FakeWebViewPlatform platform) {
  for (int i = platform.evaluatedScripts.length - 1; i >= 0; i--) {
    final RegExpMatch? match = _injectedWrapper.firstMatch(
      platform.evaluatedScripts[i],
    );
    if (match != null) {
      return jsonDecode(match.group(1)!) as String;
    }
  }
  return null;
}

bool _hasConfigureCall(FakeWebViewPlatform platform) =>
    platform.evaluatedScripts.any(_configureCall.hasMatch);

MediaInfo _sampleVideo({
  String title = 'Sample Clip',
  String pageUrl = 'https://site.example/post/1',
  String videoKey = 'site 1',
  Duration? duration,
  List<MediaOption>? options,
}) => MediaInfo(
  title: title,
  pageUrl: pageUrl,
  infoFilePath: '/cache/1.json',
  videoKey: videoKey,
  duration: duration,
  options:
      options ??
      const <MediaOption>[
        MediaOption(
          kind: MediaOptionKind.video,
          label: '1080p',
          container: 'MP4',
          formatSelector: '137+140/b',
          sizeBytes: 50 * 1024 * 1024,
        ),
        MediaOption(
          kind: MediaOptionKind.video,
          label: '720p',
          container: 'MP4',
          formatSelector: '22/b',
          sizeBytes: 20 * 1024 * 1024,
        ),
        MediaOption(
          kind: MediaOptionKind.audio,
          label: 'Audio only',
          container: 'M4A',
          formatSelector: '140/ba',
          sizeBytes: 3 * 1024 * 1024,
        ),
      ],
);

class _FakeExtractor implements IMediaExtractor {
  final List<String> urls = <String>[];
  final List<Completer<List<MediaInfo>>> answers =
      <Completer<List<MediaInfo>>>[];
  int cancels = 0;

  @override
  Future<List<MediaInfo>> extract(String url) {
    urls.add(url);
    final Completer<List<MediaInfo>> answer = Completer<List<MediaInfo>>();
    answers.add(answer);
    return answer.future;
  }

  @override
  void cancel() => cancels++;
}

class _FakeDownloader implements IFileDownloader {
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

class _FakeStorage implements IStorageGateway {
  @override
  Future<SavedFile> saveToDownloads(
    String tempFilePath,
    String fileName,
  ) async => SavedFile(uri: '/Download/$fileName', fileName: fileName);
}

class _MemorySettingsStore implements ISettingsStore {
  PreferredQuality preferred = PreferredQuality.ask;
  AppTheme theme = AppTheme.dark;
  int? lastAppUpdateCheckMs;
  AppUpdateInfo? foundAppUpdate;
  String? hiddenAppVersion;
  int setPreferredCalls = 0;

  @override
  Future<PreferredQuality> getPreferredQuality() async => preferred;

  @override
  Future<void> setPreferredQuality(PreferredQuality quality) async {
    setPreferredCalls++;
    preferred = quality;
  }

  @override
  Future<AppTheme> getTheme() async => theme;

  @override
  Future<void> setTheme(AppTheme value) async => theme = value;

  @override
  Future<int?> getLastAppUpdateCheckMs() async => lastAppUpdateCheckMs;

  @override
  Future<void> setLastAppUpdateCheckMs(int timestampMs) async =>
      lastAppUpdateCheckMs = timestampMs;

  @override
  Future<AppUpdateInfo?> getFoundAppUpdate() async => foundAppUpdate;

  @override
  Future<void> setFoundAppUpdate(AppUpdateInfo? release) async =>
      foundAppUpdate = release;

  @override
  Future<String?> getHiddenAppVersion() async => hiddenAppVersion;

  @override
  Future<void> setHiddenAppVersion(String version) async =>
      hiddenAppVersion = version;
}

class _FakeSavedFiles implements ISavedFiles {
  final Map<String, SavedFileCheck> checks = <String, SavedFileCheck>{};
  final List<String> opened = <String>[];

  @override
  Future<OpenFileResult> open(
    String uri, {
    String? fileName,
    String? mimeType,
  }) async {
    opened.add(uri);
    return OpenFileResult.opened;
  }

  @override
  Future<ShareFileResult> share(
    String uri, {
    String? fileName,
    String? mimeType,
  }) async => ShareFileResult.shared;

  @override
  Future<DeleteFileResult> delete(String uri) async =>
      DeleteFileResult.deleted;

  @override
  Future<Map<String, SavedFileCheck>> checkAll(List<String> uris) async =>
      <String, SavedFileCheck>{
        for (final String uri in uris)
          uri: checks[uri] ??
              const SavedFileCheck(status: SavedFileStatus.exists),
      };
}

class _VideoButtonWebViewPlatform extends FakeWebViewPlatform {
  Object? Function(String source)? onEvaluateJavascript;

  late final _VideoButtonController _vbController = _VideoButtonController(
    this,
  );

  late final InAppWebViewController _controller =
      InAppWebViewController.fromPlatform(platform: _vbController);

  @override
  InAppWebViewController get controller => _controller;

  @override
  Future<dynamic> callJsHandler(
    String name, [
    List<dynamic> args = const <dynamic>[],
  ]) async => _vbController.jsHandlers[name]?.call(args);
}

class _VideoButtonController extends PlatformInAppWebViewController {
  _VideoButtonController(this._platform)
    : super.implementation(
        const PlatformInAppWebViewControllerCreationParams(id: 1),
      );

  final _VideoButtonWebViewPlatform _platform;
  final Map<String, JavaScriptHandlerCallback> jsHandlers =
      <String, JavaScriptHandlerCallback>{};

  @override
  void addJavaScriptHandler({
    required String handlerName,
    required JavaScriptHandlerCallback callback,
  }) {
    jsHandlers[handlerName] = callback;
  }

  @override
  Future<void> loadUrl({
    required URLRequest urlRequest,
    Uri? iosAllowingReadAccessTo,
    WebUri? allowingReadAccessTo,
  }) async {
    final String url = urlRequest.url.toString();
    _platform.currentUrl = url;
    _platform.loadedUrls.add(url);
  }

  @override
  Future<dynamic> evaluateJavascript({
    required String source,
    ContentWorld? contentWorld,
  }) async {
    _platform.evaluatedScripts.add(source);
    final Completer<void>? gate = _platform.scriptGate;
    if (gate != null) await gate.future;
    final Object? Function(String source)? handler =
        _platform.onEvaluateJavascript;
    if (handler != null) return handler(source);
    return _platform.scriptResults[source];
  }

  @override
  Future<WebUri?> getUrl() async {
    final String? url = _platform.currentUrl;
    return url == null ? null : WebUri(url);
  }

  @override
  Future<String?> getTitle() async {
    final String? title = _platform.currentTitle;
    await _platform.titleGate?.future;
    return title;
  }

  @override
  Future<void> pause() async => _platform.isPaused = true;

  @override
  Future<void> resume() async => _platform.isPaused = false;

  @override
  Future<bool> canGoBack() async => _platform.historyDepth > 0;

  @override
  Future<void> goBack() async {
    _platform.goBackCalls++;
    if (_platform.historyDepth > 0) _platform.historyDepth--;
  }
}

void main() {
  group('VideoButton flow', () {
    late _VideoButtonWebViewPlatform platform;
    late FakeShareGateway share;
    late WebViewVideoSniffer sniffer;
    late _FakeExtractor extractor;
    late MemoryDownloadStore store;
    late _MemorySettingsStore settings;
    late _FakeSavedFiles savedFiles;
    late InProcessDownloadQueue queue;
    late String pageToken;

    Future<void> pumpBrowser(
      WidgetTester tester, {
      PreferredQuality preferred = PreferredQuality.ask,
      void Function(MemoryDownloadStore store)? seedStore,
      bool finishInitialPage = true,
      bool openBrowserTab = true,
      Object? Function(String source)? onEvaluateJavascript,
    }) async {
      platform = _VideoButtonWebViewPlatform()
        ..onEvaluateJavascript =
            onEvaluateJavascript ??
            ((String source) => _injectedWrapper.hasMatch(source) ? true : null);
      InAppWebViewPlatform.instance = platform;
      share = FakeShareGateway();
      sniffer = WebViewVideoSniffer();
      extractor = _FakeExtractor();
      store = MemoryDownloadStore();
      seedStore?.call(store);
      settings = _MemorySettingsStore()..preferred = preferred;
      savedFiles = _FakeSavedFiles();
      final _FakeStorage storage = _FakeStorage();
      queue = InProcessDownloadQueue(
        direct: DownloadVideoUseCase(_FakeDownloader(), storage),
        storage: storage,
        store: store,
      );
      pageToken = '';
      await tester.pumpWidget(
        MaterialApp(
          home: BrowserPage(
            detector: sniffer,
            detectUseCase: DetectVideoUseCase(sniffer),
            downloadQueue: queue,
            receiveShareGateway: share,
            downloadStore: store,
            savedFiles: savedFiles,
            settingsStore: settings,
            mediaExtractor: extractor,
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 20));
      if (!openBrowserTab) return;
      await tester.tap(find.text('Browser'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 20));
      platform.completeCreation();
      platform.showPage('https://site.example/feed');
      if (finishInitialPage) {
        platform.finishPage('https://site.example/feed', title: 'Feed');
        await tester.pump();
        pageToken = _latestInjectedToken(platform) ?? '';
        expect(pageToken, isNotEmpty);
        platform.evaluatedScripts.clear();
      }
    }

    Future<void> tearDownPage(WidgetTester tester) async {
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 30));
    }

    Future<void> sendVideoButtonAction(
      WidgetTester tester,
      Map<String, Object?> payload, {
      String? token,
      bool omitToken = false,
    }) async {
      final Map<String, Object?> message = Map<String, Object?>.of(payload);
      if (!omitToken) {
        message['token'] = token ?? pageToken;
      }
      await platform.callJsHandler('videoButton', <Object?>[message]);
      await tester.pump();
    }

    Future<void> tapButton(
      WidgetTester tester, {
      required String videoId,
      String? postLink,
      bool postLinkFromPage = false,
      double? videoDuration,
      String? videoFileUrl,
      bool singlePlayer = false,
      String? token,
      bool omitToken = false,
    }) async {
      await sendVideoButtonAction(
        tester,
        <String, Object?>{
          'action': 'tap',
          'videoId': videoId,
          'postLink': postLink,
          'postLinkFromPage': postLinkFromPage,
          'videoDuration': videoDuration,
          'videoFileUrl': videoFileUrl,
          'singlePlayer': singlePlayer,
        },
        token: token,
        omitToken: omitToken,
      );
    }

    testWidgets(
      'tap with post link sends reading then named choices and allOptions',
      (WidgetTester tester) async {
        await pumpBrowser(tester);
        const String postLink = 'https://site.example/post/1';
        await tapButton(tester, videoId: 'mvb_1', postLink: postLink);

        expect(extractor.urls, <String>[postLink]);
        final Map<String, dynamic> reading = _videoButtonUpdates(
          platform,
        ).single;
        expect(reading['state'], 'reading');
        expect(reading['videoId'], 'mvb_1');
        final int requestId = reading['requestId'] as int;

        extractor.answers.single.complete(<MediaInfo>[_sampleVideo()]);
        await tester.pump();

        final Map<String, dynamic> choicesMsg = _videoButtonUpdates(
          platform,
        ).last;
        expect(choicesMsg['state'], 'choices');
        expect(choicesMsg['videoId'], 'mvb_1');
        expect(choicesMsg['requestId'], requestId);
        expect(choicesMsg['showAllOnly'], isFalse);

        final List<dynamic> choices = choicesMsg['choices'] as List<dynamic>;
        expect(
          choices.map((dynamic c) => (c as Map<String, dynamic>)['name']),
          <String>['Great', 'Good', 'Sound'],
        );
        expect((choices[0] as Map<String, dynamic>)['size'], '50.0 MB');
        expect((choices[1] as Map<String, dynamic>)['size'], '20.0 MB');
        expect((choices[2] as Map<String, dynamic>)['size'], '3.0 MB');

        final List<dynamic> allOptions =
            choicesMsg['allOptions'] as List<dynamic>;
        expect(allOptions, hasLength(3));
        expect(settings.setPreferredCalls, 0);
        expect(queue.enqueued, isEmpty);
        await tearDownPage(tester);
      },
    );

    testWidgets('picking a choice sends idle and enqueues that exact option', (
      WidgetTester tester,
    ) async {
      await pumpBrowser(tester);
      await tapButton(
        tester,
        videoId: 'mvb_1',
        postLink: 'https://site.example/post/1',
      );
      extractor.answers.single.complete(<MediaInfo>[_sampleVideo()]);
      await tester.pump();

      final Map<String, dynamic> choicesMsg = _videoButtonUpdates(
        platform,
      ).last;
      final int requestId = choicesMsg['requestId'] as int;
      final Map<String, dynamic> good =
          (choicesMsg['choices'] as List<dynamic>)[1] as Map<String, dynamic>;

      await sendVideoButtonAction(tester, <String, Object?>{
        'action': 'pick',
        'videoId': 'mvb_1',
        'requestId': requestId,
        'choiceId': good['id'],
      });

      final Map<String, dynamic> idle = _videoButtonUpdates(platform).last;
      expect(idle['state'], 'idle');
      expect(idle['videoId'], 'mvb_1');
      expect(idle['requestId'], requestId);

      final MediaDownloadJob job = queue.enqueued.single as MediaDownloadJob;
      expect(job.formatSelector, '22/b');
      expect(job.qualityLabel, '720p');
      expect(job.videoKey, 'site 1');
      await tearDownPage(tester);
    });

    testWidgets(
      'preferred quality set to good still asks and never changes preference',
      (WidgetTester tester) async {
        await pumpBrowser(tester, preferred: PreferredQuality.good);
        await tapButton(
          tester,
          videoId: 'mvb_1',
          postLink: 'https://site.example/post/1',
        );
        extractor.answers.single.complete(<MediaInfo>[_sampleVideo()]);
        await tester.pump();

        expect(_videoButtonUpdates(platform).last['state'], 'choices');
        expect(queue.enqueued, isEmpty);
        expect(settings.preferred, PreferredQuality.good);
        expect(settings.setPreferredCalls, 0);
        await tearDownPage(tester);
      },
    );

    testWidgets('cancel while reading cancels extractor and ignores late data', (
      WidgetTester tester,
    ) async {
      await pumpBrowser(tester);
      await tapButton(
        tester,
        videoId: 'mvb_1',
        postLink: 'https://site.example/post/1',
      );
      final int requestId =
          _videoButtonUpdates(platform).single['requestId'] as int;

      await sendVideoButtonAction(tester, <String, Object?>{
        'action': 'cancel',
        'videoId': 'mvb_1',
        'requestId': requestId,
      });

      expect(extractor.cancels, 1);
      expect(_videoButtonUpdates(platform).last['state'], 'idle');

      extractor.answers.single.complete(<MediaInfo>[_sampleVideo()]);
      await tester.pump();

      expect(_videoButtonUpdates(platform).last['state'], 'idle');
      expect(queue.enqueued, isEmpty);
      await tearDownPage(tester);
    });

    testWidgets('second video tap cancels first read and late answer loses', (
      WidgetTester tester,
    ) async {
      await pumpBrowser(tester);
      await tapButton(
        tester,
        videoId: 'mvb_1',
        postLink: 'https://site.example/post/1',
      );
      await tapButton(
        tester,
        videoId: 'mvb_2',
        postLink: 'https://site.example/post/2',
      );
      expect(extractor.cancels, greaterThanOrEqualTo(1));

      final Map<String, dynamic> secondReading = _videoButtonUpdates(
        platform,
      ).last;
      expect(secondReading['videoId'], 'mvb_2');
      expect(secondReading['state'], 'reading');

      // Late result from the first video is ignored.
      extractor.answers[0].complete(<MediaInfo>[
        _sampleVideo(title: 'First', videoKey: 'site 1'),
      ]);
      await tester.pump();
      expect(_videoButtonUpdates(platform).last['videoId'], 'mvb_2');
      expect(_videoButtonUpdates(platform).last['state'], 'reading');

      extractor.answers[1].complete(<MediaInfo>[
        _sampleVideo(title: 'Second', videoKey: 'site 2'),
      ]);
      await tester.pump();
      final Map<String, dynamic> choicesMsg = _videoButtonUpdates(
        platform,
      ).last;
      expect(choicesMsg['videoId'], 'mvb_2');
      expect(choicesMsg['state'], 'choices');
      await tearDownPage(tester);
    });

    testWidgets('navigating to a new page cancels reading and resets to idle', (
      WidgetTester tester,
    ) async {
      await pumpBrowser(tester);
      await tapButton(
        tester,
        videoId: 'mvb_1',
        postLink: 'https://site.example/post/1',
      );

      platform.showPage('https://site.example/other');
      await tester.pump();

      expect(extractor.cancels, 1);
      final Map<String, dynamic> idle = _videoButtonUpdates(platform).last;
      expect(idle['state'], 'idle');
      expect(idle['videoId'], isNull);

      extractor.answers.single.complete(<MediaInfo>[_sampleVideo()]);
      await tester.pump();
      expect(_videoButtonUpdates(platform).last['state'], 'idle');
      await tearDownPage(tester);
    });

    testWidgets('sharing a link cancels active video button reading', (
      WidgetTester tester,
    ) async {
      await pumpBrowser(tester);
      await tapButton(
        tester,
        videoId: 'mvb_1',
        postLink: 'https://site.example/post/1',
      );

      share.ctrl.add('https://other.example/shared');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 20));

      expect(extractor.cancels, greaterThanOrEqualTo(1));
      final Map<String, dynamic> idle = _videoButtonUpdates(platform).last;
      expect(idle['state'], 'idle');
      expect(idle['videoId'], isNull);

      extractor.answers.first.complete(<MediaInfo>[_sampleVideo()]);
      await tester.pump();
      expect(_videoButtonUpdates(platform).last['state'], 'idle');
      await tearDownPage(tester);
    });

    testWidgets('tapping a video button cancels an active shared link read', (
      WidgetTester tester,
    ) async {
      await pumpBrowser(tester);
      share.ctrl.add('https://other.example/shared');
      await tester.pump();
      await tester.pump();
      expect(find.text('Reading the link…'), findsOneWidget);

      await tester.tap(find.text('Browser'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 20));
      platform.evaluatedScripts.clear();

      await tapButton(
        tester,
        videoId: 'mvb_1',
        postLink: 'https://site.example/post/1',
      );
      expect(extractor.cancels, greaterThanOrEqualTo(1));

      // Late answer for the shared link does not open QualityScreen.
      extractor.answers[0].complete(<MediaInfo>[
        _sampleVideo(title: 'Shared', videoKey: 'other shared'),
      ]);
      await tester.pump();
      expect(find.text('Always use what I pick'), findsNothing);

      // Video button answer succeeds.
      extractor.answers[1].complete(<MediaInfo>[
        _sampleVideo(title: 'Button Video', videoKey: 'site 1'),
      ]);
      await tester.pump();
      expect(_videoButtonUpdates(platform).last['state'], 'choices');
      expect(_videoButtonUpdates(platform).last['videoId'], 'mvb_1');

      await tester.tap(find.text('Videos'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 20));
      expect(find.text('Reading the link…'), findsNothing);
      await tearDownPage(tester);
    });

    testWidgets(
      'Retry on a failed card while a button reads leaves button idle and card running',
      (WidgetTester tester) async {
        await pumpBrowser(
          tester,
          seedStore: (MemoryDownloadStore s) {
            s.rows['fail_1'] = const DownloadRecord(
              id: 'fail_1',
              state: DownloadState.failed,
              position: 1,
              title: 'Failed Link',
              pageUrl: 'https://other.example/retry',
              failureReason: 'No connection. Check your internet.',
            );
          },
        );

        await tapButton(
          tester,
          videoId: 'mvb_1',
          postLink: 'https://site.example/post/1',
        );
        expect(_videoButtonUpdates(platform).last['state'], 'reading');

        await tester.tap(find.text('Videos'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 20));
        expect(find.text('Retry'), findsOneWidget);

        await tester.tap(find.text('Retry'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 20));

        expect(extractor.cancels, greaterThanOrEqualTo(1));
        expect(_videoButtonUpdates(platform).last['state'], 'idle');
        expect(extractor.urls, <String>[
          'https://site.example/post/1',
          'https://other.example/retry',
        ]);

        // Late button answer stays idle; card retry keeps running.
        extractor.answers[0].complete(<MediaInfo>[_sampleVideo()]);
        await tester.pump();
        expect(_videoButtonUpdates(platform).last['state'], 'idle');

        extractor.answers[1].complete(<MediaInfo>[
          _sampleVideo(title: 'Retried Card', videoKey: 'other retry'),
        ]);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 20));
        expect(find.text('Always use what I pick'), findsOneWidget);
        await tearDownPage(tester);
      },
    );

    testWidgets(
      'video button tapped while leftover reading rows exist gets choices and resumes waiting row afterwards',
      (WidgetTester tester) async {
        await pumpBrowser(
          tester,
          seedStore: (MemoryDownloadStore s) {
            s.rows['old_1'] = const DownloadRecord(
              id: 'old_1',
              state: DownloadState.reading,
              position: 1,
              title: 'https://old.example/1',
              pageUrl: 'https://old.example/1',
            );
            s.rows['old_2'] = const DownloadRecord(
              id: 'old_2',
              state: DownloadState.reading,
              position: 2,
              title: 'https://old.example/2',
              pageUrl: 'https://old.example/2',
            );
          },
        );
        expect(extractor.urls, <String>['https://old.example/1']);

        await tapButton(
          tester,
          videoId: 'mvb_1',
          postLink: 'https://site.example/post/1',
        );
        expect(extractor.cancels, greaterThanOrEqualTo(1));
        expect(extractor.urls, <String>[
          'https://old.example/1',
          'https://site.example/post/1',
        ]);

        // Even after old_1 settles as superseded, old_2 must wait for the button.
        extractor.answers[0].complete(<MediaInfo>[
          _sampleVideo(title: 'Old 1', videoKey: 'old 1'),
        ]);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 20));
        expect(extractor.urls, isNot(contains('https://old.example/2')));
        expect(_videoButtonUpdates(platform).last['state'], 'reading');

        // Once the video button read finishes, old_2 resumes automatically.
        extractor.answers[1].complete(<MediaInfo>[
          _sampleVideo(title: 'Button Video', videoKey: 'site 1'),
        ]);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 20));
        expect(_videoButtonUpdates(platform).last['state'], 'choices');
        expect(_videoButtonUpdates(platform).last['videoId'], 'mvb_1');
        expect(extractor.urls, contains('https://old.example/2'));
        await tearDownPage(tester);
      },
    );

    testWidgets(
      'submitting an address while a button reads keeps waiting reading row and reads it',
      (WidgetTester tester) async {
        await pumpBrowser(
          tester,
          seedStore: (MemoryDownloadStore s) {
            s.rows['old_1'] = const DownloadRecord(
              id: 'old_1',
              state: DownloadState.reading,
              position: 1,
              title: 'https://old.example/1',
              pageUrl: 'https://old.example/1',
            );
            s.rows['old_2'] = const DownloadRecord(
              id: 'old_2',
              state: DownloadState.reading,
              position: 2,
              title: 'https://old.example/2',
              pageUrl: 'https://old.example/2',
            );
          },
        );
        expect(extractor.urls, <String>['https://old.example/1']);

        await tapButton(
          tester,
          videoId: 'mvb_1',
          postLink: 'https://site.example/post/1',
        );
        expect(extractor.urls, <String>[
          'https://old.example/1',
          'https://site.example/post/1',
        ]);

        // Submit an address in the Browser address bar -> calls _leaveLink().
        await tester.enterText(
          find.descendant(
            of: find.byType(AddressBar),
            matching: find.byType(TextField),
          ),
          'https://other.example/typed',
        );
        await tester.tap(find.text('Go'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 20));

        expect(store.rows.containsKey('old_2'), isTrue);
        expect(extractor.urls, contains('https://old.example/2'));
        expect(_videoButtonUpdates(platform).last['state'], 'idle');
        await tearDownPage(tester);
      },
    );

    testWidgets(
      'injects video buttons on onLoadStop even when getUrl differs',
      (WidgetTester tester) async {
        await pumpBrowser(tester, finishInitialPage: false);
        platform.evaluatedScripts.clear();

        platform.currentUrl = 'https://site.example/feed?replaced=1';
        platform.params.onLoadStop?.call(
          platform.controller,
          WebUri('https://site.example/feed'),
        );
        await tester.pump();

        expect(_latestInjectedToken(platform), isNotEmpty);
        expect(_hasConfigureCall(platform), isTrue);
        await tearDownPage(tester);
      },
    );

    testWidgets(
      'injects video buttons from scan timer when onLoadStop never fires',
      (WidgetTester tester) async {
        await pumpBrowser(tester, finishInitialPage: false);
        platform.evaluatedScripts.clear();

        await tester.pump(const Duration(seconds: 5));
        await tester.pump();

        expect(_latestInjectedToken(platform), isNotEmpty);
        expect(_hasConfigureCall(platform), isTrue);
        await tearDownPage(tester);
      },
    );

    testWidgets(
      'configures theme when new document installs script after earlier injection before load stop',
      (WidgetTester tester) async {
        int injectionCalls = 0;
        await pumpBrowser(
          tester,
          finishInitialPage: false,
          onEvaluateJavascript: (String source) {
            if (!_injectedWrapper.hasMatch(source)) return null;
            injectionCalls++;
            // Call 1 (scan timer on old doc / about:blank): already installed -> false.
            // Call 2 (onLoadStop on new doc): newly installed -> true.
            // Call 3 (subsequent scan on new doc): already installed -> false.
            return injectionCalls == 2;
          },
        );
        platform.evaluatedScripts.clear();

        // First injection runs before the new document exists.
        await tester.pump(const Duration(seconds: 5));
        await tester.pump();
        expect(injectionCalls, 1);
        expect(_hasConfigureCall(platform), isFalse);

        // New document finishes loading and reports newly installed (true).
        platform.finishPage('https://site.example/feed', title: 'Feed');
        await tester.pump();
        expect(injectionCalls, 2);
        expect(
          platform.evaluatedScripts.where(_configureCall.hasMatch),
          hasLength(1),
        );

        // Later scan on the same document reports false and does not reconfigure.
        await tester.pump(const Duration(seconds: 5));
        await tester.pump();
        expect(injectionCalls, 3);
        expect(
          platform.evaluatedScripts.where(_configureCall.hasMatch),
          hasLength(1),
        );
        await tearDownPage(tester);
      },
    );

    testWidgets(
      'ignores missing or wrong token for every action and rejects old page token',
      (WidgetTester tester) async {
        await pumpBrowser(tester);
        final String token1 = pageToken;

        // Missing and wrong token on tap are ignored.
        await tapButton(
          tester,
          videoId: 'mvb_1',
          postLink: 'https://site.example/post/1',
          omitToken: true,
        );
        await tapButton(
          tester,
          videoId: 'mvb_1',
          postLink: 'https://site.example/post/1',
          token: 'wrong_token',
        );
        expect(extractor.urls, isEmpty);
        expect(_videoButtonUpdates(platform), isEmpty);

        // Valid tap starts reading; missing/wrong cancel are ignored.
        await tapButton(
          tester,
          videoId: 'mvb_1',
          postLink: 'https://site.example/post/1',
        );
        final int readId =
            _videoButtonUpdates(platform).last['requestId'] as int;
        await sendVideoButtonAction(tester, <String, Object?>{
          'action': 'cancel',
          'videoId': 'mvb_1',
          'requestId': readId,
        }, omitToken: true);
        await sendVideoButtonAction(tester, <String, Object?>{
          'action': 'cancel',
          'videoId': 'mvb_1',
          'requestId': readId,
        }, token: 'wrong_token');
        expect(extractor.cancels, 0);
        expect(_videoButtonUpdates(platform).last['state'], 'reading');

        // Choices carry random opaque ids (not predictable c_0 / c_1).
        extractor.answers.single.complete(<MediaInfo>[_sampleVideo()]);
        await tester.pump();
        final Map<String, dynamic> choicesMsg = _videoButtonUpdates(
          platform,
        ).last;
        final Map<String, dynamic> firstChoice =
            (choicesMsg['choices'] as List<dynamic>).first
                as Map<String, dynamic>;
        expect(
          firstChoice['id'],
          matches(RegExp(r'^c_[0-9a-f]{16}$')),
        );

        // Missing/wrong token on pick and close are ignored.
        for (final String action in <String>['pick', 'close']) {
          final Map<String, Object?> base = <String, Object?>{
            'action': action,
            'videoId': 'mvb_1',
            'requestId': choicesMsg['requestId'],
            if (action == 'pick') 'choiceId': firstChoice['id'],
          };
          await sendVideoButtonAction(tester, base, omitToken: true);
          await sendVideoButtonAction(tester, base, token: 'wrong_token');
        }
        expect(queue.enqueued, isEmpty);
        expect(_videoButtonUpdates(platform).last['state'], 'choices');

        // Trigger failed state and verify missing/wrong token on retry are ignored.
        await sendVideoButtonAction(tester, <String, Object?>{
          'action': 'close',
          'videoId': 'mvb_1',
          'requestId': choicesMsg['requestId'],
        });
        await tapButton(tester, videoId: 'mvb_fail');
        final Map<String, dynamic> failed = _videoButtonUpdates(platform).last;
        expect(failed['state'], 'failed');
        await sendVideoButtonAction(tester, <String, Object?>{
          'action': 'retry',
          'videoId': 'mvb_fail',
          'requestId': failed['requestId'],
        }, omitToken: true);
        await sendVideoButtonAction(tester, <String, Object?>{
          'action': 'retry',
          'videoId': 'mvb_fail',
          'requestId': failed['requestId'],
        }, token: 'wrong_token');
        expect(_videoButtonUpdates(platform).last['state'], 'failed');

        // Navigate to a new page: token rotates and old token stops working.
        platform.evaluatedScripts.clear();
        platform.showPage('https://site.example/page2');
        platform.finishPage('https://site.example/page2', title: 'Page 2');
        await tester.pump();
        final String token2 = _latestInjectedToken(platform) ?? '';
        expect(token2, isNotEmpty);
        expect(token2, isNot(token1));

        platform.evaluatedScripts.clear();
        await tapButton(
          tester,
          videoId: 'mvb_2',
          postLink: 'https://site.example/post/2',
          token: token1,
        );
        expect(extractor.urls, <String>['https://site.example/post/1']);
        expect(_videoButtonUpdates(platform), isEmpty);

        await tapButton(
          tester,
          videoId: 'mvb_2',
          postLink: 'https://site.example/post/2',
          token: token2,
        );
        expect(extractor.urls, <String>[
          'https://site.example/post/1',
          'https://site.example/post/2',
        ]);
        await tearDownPage(tester);
      },
    );

    testWidgets(
      'missing post link with http(s) video file offers Original with size',
      (WidgetTester tester) async {
        await pumpBrowser(tester);
        const String fileUrl = 'https://cdn.example/clip.mp4';
        await platform.request(fileUrl);
        sniffer.handleUrl(fileUrl, contentLength: 4 * 1024 * 1024);
        await tester.pump();

        await tapButton(tester, videoId: 'mvb_1', videoFileUrl: fileUrl);
        final Map<String, dynamic> choicesMsg = _videoButtonUpdates(
          platform,
        ).last;
        expect(choicesMsg['state'], 'choices');
        expect(choicesMsg['showAllOnly'], isFalse);
        expect(choicesMsg['allOptions'], isEmpty);

        final Map<String, dynamic> original =
            (choicesMsg['choices'] as List<dynamic>).single
                as Map<String, dynamic>;
        expect(original['name'], 'Original');
        expect(original['size'], '4.0 MB');

        await sendVideoButtonAction(tester, <String, Object?>{
          'action': 'pick',
          'videoId': 'mvb_1',
          'requestId': choicesMsg['requestId'],
          'choiceId': original['id'],
        });

        final DirectDownloadJob job = queue.enqueued.single as DirectDownloadJob;
        expect(job.request.url, fileUrl);
        await tearDownPage(tester);
      },
    );

    testWidgets(
      'strips fragment from player videoFileUrl so enriched headers and size are kept',
      (WidgetTester tester) async {
        await pumpBrowser(tester);
        const String fileUrl = 'https://cdn.example/a.mp4';
        await platform.request(
          fileUrl,
          headers: const <String, String>{
            'Referer': 'https://site.example/watch/1',
          },
        );
        sniffer.handleUrl(
          fileUrl,
          headers: const <String, String>{
            'Referer': 'https://site.example/watch/1',
          },
          contentLength: 6 * 1024 * 1024,
        );
        await tester.pump();

        await tapButton(
          tester,
          videoId: 'mvb_1',
          videoFileUrl: '$fileUrl#t=0.1',
        );
        final Map<String, dynamic> choicesMsg = _videoButtonUpdates(
          platform,
        ).last;
        expect(choicesMsg['state'], 'choices');
        final Map<String, dynamic> original =
            (choicesMsg['choices'] as List<dynamic>).single
                as Map<String, dynamic>;
        expect(original['name'], 'Original');
        expect(original['size'], '6.0 MB');

        await sendVideoButtonAction(tester, <String, Object?>{
          'action': 'pick',
          'videoId': 'mvb_1',
          'requestId': choicesMsg['requestId'],
          'choiceId': original['id'],
        });

        final DirectDownloadJob job = queue.enqueued.single as DirectDownloadJob;
        expect(job.request.url, fileUrl);
        expect(
          job.request.headers?['Referer'],
          'https://site.example/watch/1',
        );
        await tearDownPage(tester);
      },
    );

    testWidgets(
      'single player with one offered page video offers it as Original',
      (WidgetTester tester) async {
        await pumpBrowser(tester);
        const String fileUrl = 'https://cdn.example/only.mp4';
        await platform.request(fileUrl);
        await tester.pump();

        await tapButton(tester, videoId: 'mvb_1', singlePlayer: true);
        final Map<String, dynamic> choicesMsg = _videoButtonUpdates(
          platform,
        ).last;
        expect(choicesMsg['state'], 'choices');
        final Map<String, dynamic> original =
            (choicesMsg['choices'] as List<dynamic>).single
                as Map<String, dynamic>;
        expect(original['name'], 'Original');

        await sendVideoButtonAction(tester, <String, Object?>{
          'action': 'pick',
          'videoId': 'mvb_1',
          'requestId': choicesMsg['requestId'],
          'choiceId': original['id'],
        });
        final DirectDownloadJob job = queue.enqueued.single as DirectDownloadJob;
        expect(job.request.url, fileUrl);
        await tearDownPage(tester);
      },
    );

    testWidgets(
      'never offers Original for DASH (.mpd) detected or direct URLs',
      (WidgetTester tester) async {
        await pumpBrowser(tester);
        const String dashUrl = 'https://cdn.example/manifest.mpd';
        await platform.request(dashUrl);
        await tester.pump();

        await tapButton(tester, videoId: 'mvb_1', singlePlayer: true);
        Map<String, dynamic> failed = _videoButtonUpdates(platform).last;
        expect(failed['state'], 'failed');
        expect(failed['message'], 'Couldn’t get this video.');
        expect(failed['canRetry'], isTrue);

        await tapButton(tester, videoId: 'mvb_2', videoFileUrl: dashUrl);
        failed = _videoButtonUpdates(platform).last;
        expect(failed['state'], 'failed');
        expect(failed['message'], 'Couldn’t get this video.');
        expect(failed['canRetry'], isTrue);
        await tearDownPage(tester);
      },
    );

    test('controller never offers Original for needsResolve requests', () {
      final List<Map<String, dynamic>> sent = <Map<String, dynamic>>[];
      final DownloadRequest pending = DownloadRequest(
        url: 'https://cdn.example/stream',
        suggestedFileName: 'stream.mp4',
        detectedAt: DateTime.now(),
        needsResolve: true,
      );
      final VideoButtonController controller = VideoButtonController(
        readLink: ReadLinkUseCase(_FakeExtractor()),
        resolveSinglePlayerVideo: () => pending,
        findDirectRequest: (_) => pending,
        pageUrlFor: (_) => null,
        onSendUpdate: sent.add,
        onBeforeRead: () {},
        onMediaPicked: ({required MediaInfo video, required MediaOption option}) {},
        onDirectPicked: ({required DownloadRequest request, String? pageUrl}) {},
      );

      controller.handleMessage(<Object?>[
        <String, Object?>{
          'token': controller.pageToken,
          'action': 'tap',
          'videoId': 'mvb_1',
          'singlePlayer': true,
        },
      ]);

      expect(sent.last['state'], 'failed');
      expect(sent.last['message'], 'Couldn’t get this video.');
      expect(sent.last['canRetry'], isTrue);
      controller.dispose();
    });

    testWidgets('non-DRM post link failure falls back to known video file', (
      WidgetTester tester,
    ) async {
      await pumpBrowser(tester);
      const String fileUrl = 'https://cdn.example/fallback.mp4';
      await tapButton(
        tester,
        videoId: 'mvb_1',
        postLink: 'https://site.example/post/1',
        videoFileUrl: fileUrl,
      );
      extractor.answers.single.completeError(
        const MediaExtractionException(MediaFailure.unsupported),
      );
      await tester.pump();

      final Map<String, dynamic> choicesMsg = _videoButtonUpdates(
        platform,
      ).last;
      expect(choicesMsg['state'], 'choices');
      final Map<String, dynamic> original =
          (choicesMsg['choices'] as List<dynamic>).single
              as Map<String, dynamic>;
      expect(original['name'], 'Original');
      await tearDownPage(tester);
    });

    testWidgets(
      'missing post link and ambiguous videos fails with retry and no sheet',
      (WidgetTester tester) async {
        await pumpBrowser(tester);
        await platform.request('https://cdn.example/a.mp4');
        await platform.request('https://cdn.example/b.mp4');
        await tester.pump();

        // singlePlayer false with no URL fails without guessing.
        await tapButton(tester, videoId: 'mvb_1', singlePlayer: false);
        Map<String, dynamic> failed = _videoButtonUpdates(platform).last;
        expect(failed['state'], 'failed');
        expect(failed['message'], 'Couldn’t get this video.');
        expect(failed['canRetry'], isTrue);
        expect(find.byType(VideoPickerSheet), findsNothing);

        // Retry re-runs without opening the picker sheet.
        await sendVideoButtonAction(tester, <String, Object?>{
          'action': 'retry',
          'videoId': 'mvb_1',
          'requestId': failed['requestId'],
        });
        final List<Map<String, dynamic>> updates = _videoButtonUpdates(
          platform,
        );
        expect(updates[updates.length - 2]['state'], 'reading');
        expect(updates.last['state'], 'failed');
        expect(find.byType(VideoPickerSheet), findsNothing);

        // singlePlayer true with >1 offered videos also fails instead of guessing.
        platform.evaluatedScripts.clear();
        await tapButton(tester, videoId: 'mvb_2', singlePlayer: true);
        failed = _videoButtonUpdates(platform).last;
        expect(failed['state'], 'failed');
        expect(failed['message'], 'Couldn’t get this video.');
        expect(failed['canRetry'], isTrue);
        await tearDownPage(tester);
      },
    );

    testWidgets('DRM failure has no retry and no fallback to video file', (
      WidgetTester tester,
    ) async {
      await pumpBrowser(tester);
      await tapButton(
        tester,
        videoId: 'mvb_1',
        postLink: 'https://site.example/post/drm',
        videoFileUrl: 'https://cdn.example/drm.mp4',
      );
      extractor.answers.single.completeError(
        const MediaExtractionException(MediaFailure.drmProtected),
      );
      await tester.pump();

      final Map<String, dynamic> failed = _videoButtonUpdates(platform).last;
      expect(failed['state'], 'failed');
      expect(failed['message'], 'This video is protected and can’t be saved.');
      expect(failed['canRetry'], isFalse);
      await tearDownPage(tester);
    });

    testWidgets('live stream failure has no retry and no fallback', (
      WidgetTester tester,
    ) async {
      await pumpBrowser(tester);
      await tapButton(
        tester,
        videoId: 'mvb_1',
        postLink: 'https://site.example/post/live',
        videoFileUrl: 'https://cdn.example/live.m3u8',
      );
      extractor.answers.single.completeError(
        const MediaExtractionException(MediaFailure.liveStream),
      );
      await tester.pump();

      final Map<String, dynamic> failed = _videoButtonUpdates(platform).last;
      expect(failed['state'], 'failed');
      expect(failed['message'], 'This is live. Share it again when it ends.');
      expect(failed['canRetry'], isFalse);
      await tearDownPage(tester);
    });

    testWidgets(
      'post link failures without a file show their approved sentence and retry flag',
      (WidgetTester tester) async {
        await pumpBrowser(tester);
        const List<({MediaFailure failure, String message, bool canRetry})>
        cases = <({MediaFailure failure, String message, bool canRetry})>[
          (
            failure: MediaFailure.loginRequired,
            message: 'You need to sign in to see this video.',
            canRetry: false,
          ),
          (
            failure: MediaFailure.privateVideo,
            message: 'This video is private.',
            canRetry: false,
          ),
          (
            failure: MediaFailure.unsupported,
            message: 'No video found in this link.',
            canRetry: false,
          ),
          (
            failure: MediaFailure.network,
            message: 'No connection. Check your internet.',
            canRetry: true,
          ),
          (
            failure: MediaFailure.rateLimited,
            message: 'This site is limiting downloads. Try again later.',
            canRetry: true,
          ),
          (
            failure: MediaFailure.engineOutdated,
            message: 'This site has changed. Update the video engine.',
            canRetry: true,
          ),
          (
            failure: MediaFailure.linkExpired,
            message: 'This link has expired. Open the page again.',
            canRetry: true,
          ),
          (
            failure: MediaFailure.noSpace,
            message: 'Your phone is out of space.',
            canRetry: true,
          ),
          (
            failure: MediaFailure.unknown,
            message: 'Couldn’t get this video.',
            canRetry: true,
          ),
          (
            failure: MediaFailure.saveFailed,
            message: 'Couldn’t get this video.',
            canRetry: true,
          ),
          (
            failure: MediaFailure.drmProtected,
            message: 'This video is protected and can’t be saved.',
            canRetry: false,
          ),
          (
            failure: MediaFailure.liveStream,
            message: 'This is live. Share it again when it ends.',
            canRetry: false,
          ),
        ];

        for (final entry in cases) {
          platform.evaluatedScripts.clear();
          final int callsBefore = extractor.urls.length;
          await tapButton(
            tester,
            videoId: 'mvb_${entry.failure.name}',
            postLink: 'https://site.example/post/${entry.failure.name}',
          );
          extractor.answers.last.completeError(
            MediaExtractionException(entry.failure),
          );
          await tester.pump();

          final Map<String, dynamic> failed = _videoButtonUpdates(
            platform,
          ).last;
          expect(failed['state'], 'failed', reason: entry.failure.name);
          expect(failed['message'], entry.message, reason: entry.failure.name);
          expect(failed['canRetry'], entry.canRetry, reason: entry.failure.name);

          // Sending retry only re-reads when canRetry is true.
          await sendVideoButtonAction(tester, <String, Object?>{
            'action': 'retry',
            'videoId': 'mvb_${entry.failure.name}',
            'requestId': failed['requestId'],
          });
          if (entry.canRetry) {
            expect(
              extractor.urls.length,
              callsBefore + 2,
              reason: entry.failure.name,
            );
            extractor.answers.last.completeError(
              MediaExtractionException(entry.failure),
            );
            await tester.pump();
          } else {
            expect(
              extractor.urls.length,
              callsBefore + 1,
              reason: entry.failure.name,
            );
          }
        }
        await tearDownPage(tester);
      },
    );

    testWidgets(
      'every non-DRM non-live failure still falls back to Original when a file is known',
      (WidgetTester tester) async {
        await pumpBrowser(tester);
        const List<MediaFailure> fallbackFailures = <MediaFailure>[
          MediaFailure.loginRequired,
          MediaFailure.privateVideo,
          MediaFailure.unsupported,
          MediaFailure.network,
          MediaFailure.rateLimited,
          MediaFailure.engineOutdated,
          MediaFailure.linkExpired,
          MediaFailure.noSpace,
          MediaFailure.unknown,
          MediaFailure.saveFailed,
        ];

        for (final MediaFailure failure in fallbackFailures) {
          platform.evaluatedScripts.clear();
          await tapButton(
            tester,
            videoId: 'mvb_${failure.name}',
            postLink: 'https://site.example/post/${failure.name}',
            videoFileUrl: 'https://cdn.example/${failure.name}.mp4',
          );
          extractor.answers.last.completeError(
            MediaExtractionException(failure),
          );
          await tester.pump();

          final Map<String, dynamic> choicesMsg = _videoButtonUpdates(
            platform,
          ).last;
          expect(choicesMsg['state'], 'choices', reason: failure.name);
          expect(choicesMsg.containsKey('message'), isFalse);
          final Map<String, dynamic> original =
              (choicesMsg['choices'] as List<dynamic>).single
                  as Map<String, dynamic>;
          expect(original['name'], 'Original', reason: failure.name);
        }
        await tearDownPage(tester);
      },
    );

    testWidgets('empty extraction answer without a file fails with Retry', (
      WidgetTester tester,
    ) async {
      await pumpBrowser(tester);
      await tapButton(
        tester,
        videoId: 'mvb_empty',
        postLink: 'https://site.example/post/empty',
      );
      extractor.answers.single.complete(const <MediaInfo>[]);
      await tester.pump();

      final Map<String, dynamic> failed = _videoButtonUpdates(platform).last;
      expect(failed['state'], 'failed');
      expect(failed['message'], 'Couldn’t get this video.');
      expect(failed['canRetry'], isTrue);
      await tearDownPage(tester);
    });

    testWidgets(
      'already saved same video and quality shows Already downloaded sheet',
      (WidgetTester tester) async {
        await pumpBrowser(tester);
        store.rows['saved_1'] = const DownloadRecord(
          id: 'saved_1',
          state: DownloadState.saved,
          position: 1,
          title: 'Sample Clip',
          videoKey: 'site 1',
          qualityLabel: '720p',
          fileUri: 'content://saved/1.mp4',
          fileName: 'Sample Clip.mp4',
          job: MediaDownloadJob(
            id: 'saved_1',
            title: 'Sample Clip',
            pageUrl: 'https://site.example/post/1',
            infoFilePath: '/cache/1.json',
            formatSelector: '22/b',
            kind: MediaOptionKind.video,
            videoKey: 'site 1',
            qualityLabel: '720p',
          ),
        );

        await tapButton(
          tester,
          videoId: 'mvb_1',
          postLink: 'https://site.example/post/1',
        );
        extractor.answers.single.complete(<MediaInfo>[_sampleVideo()]);
        await tester.pump();

        final Map<String, dynamic> choicesMsg = _videoButtonUpdates(
          platform,
        ).last;
        final Map<String, dynamic> good =
            (choicesMsg['choices'] as List<dynamic>)[1] as Map<String, dynamic>;
        await sendVideoButtonAction(tester, <String, Object?>{
          'action': 'pick',
          'videoId': 'mvb_1',
          'requestId': choicesMsg['requestId'],
          'choiceId': good['id'],
        });
        await tester.pumpAndSettle();

        expect(find.text('Already downloaded'), findsOneWidget);
        expect(find.text('Play'), findsOneWidget);
        expect(find.text('Download again'), findsOneWidget);
        expect(queue.enqueued, isEmpty);

        await tester.tap(find.text('Download again'));
        await tester.pump();
        expect(queue.enqueued, hasLength(1));
        await tearDownPage(tester);
      },
    );

    testWidgets('already downloading same video shows message without duplicate', (
      WidgetTester tester,
    ) async {
      await pumpBrowser(tester);
      store.rows['run_1'] = const DownloadRecord(
        id: 'run_1',
        state: DownloadState.running,
        position: 1,
        title: 'Sample Clip',
        videoKey: 'site 1',
        qualityLabel: '720p',
        job: MediaDownloadJob(
          id: 'run_1',
          title: 'Sample Clip',
          pageUrl: 'https://site.example/post/1',
          infoFilePath: '/cache/1.json',
          formatSelector: '22/b',
          kind: MediaOptionKind.video,
          videoKey: 'site 1',
          qualityLabel: '720p',
        ),
      );

      await tapButton(
        tester,
        videoId: 'mvb_1',
        postLink: 'https://site.example/post/1',
      );
      extractor.answers.single.complete(<MediaInfo>[_sampleVideo()]);
      await tester.pump();

      final Map<String, dynamic> choicesMsg = _videoButtonUpdates(
        platform,
      ).last;
      final Map<String, dynamic> good =
          (choicesMsg['choices'] as List<dynamic>)[1] as Map<String, dynamic>;
      await sendVideoButtonAction(tester, <String, Object?>{
        'action': 'pick',
        'videoId': 'mvb_1',
        'requestId': choicesMsg['requestId'],
        'choiceId': good['id'],
      });
      await tester.pumpAndSettle();

      expect(find.text('Already downloading'), findsOneWidget);
      expect(queue.enqueued, isEmpty);
      await tearDownPage(tester);
    });

    testWidgets('same video with different quality downloads normally', (
      WidgetTester tester,
    ) async {
      await pumpBrowser(tester);
      store.rows['saved_1'] = const DownloadRecord(
        id: 'saved_1',
        state: DownloadState.saved,
        position: 1,
        title: 'Sample Clip',
        videoKey: 'site 1',
        qualityLabel: '1080p',
        fileUri: 'content://saved/1.mp4',
        fileName: 'Sample Clip.mp4',
        job: MediaDownloadJob(
          id: 'saved_1',
          title: 'Sample Clip',
          pageUrl: 'https://site.example/post/1',
          infoFilePath: '/cache/1.json',
          formatSelector: '137+140/b',
          kind: MediaOptionKind.video,
          videoKey: 'site 1',
          qualityLabel: '1080p',
        ),
      );

      await tapButton(
        tester,
        videoId: 'mvb_1',
        postLink: 'https://site.example/post/1',
      );
      extractor.answers.single.complete(<MediaInfo>[_sampleVideo()]);
      await tester.pump();

      final Map<String, dynamic> choicesMsg = _videoButtonUpdates(
        platform,
      ).last;
      final Map<String, dynamic> good =
          (choicesMsg['choices'] as List<dynamic>)[1] as Map<String, dynamic>;
      await sendVideoButtonAction(tester, <String, Object?>{
        'action': 'pick',
        'videoId': 'mvb_1',
        'requestId': choicesMsg['requestId'],
        'choiceId': good['id'],
      });

      expect(find.text('Already downloaded'), findsNothing);
      final MediaDownloadJob job = queue.enqueued.single as MediaDownloadJob;
      expect(job.qualityLabel, '720p');
      await tearDownPage(tester);
    });

    testWidgets(
      'rejects forged choices, wrong ids, non-http(s) URLs, and wrong state',
      (WidgetTester tester) async {
        await pumpBrowser(tester);

        // Non-http(s) postLink does not call extractor; non-http(s) file rejected.
        for (final String bad in <String>[
          'blob:https://site.example/123',
          'data:video/mp4;base64,AAAA',
          'javascript:alert(1)',
        ]) {
          platform.evaluatedScripts.clear();
          await tapButton(
            tester,
            videoId: 'mvb_bad',
            postLink: bad,
            videoFileUrl: bad,
          );
          expect(extractor.urls, isEmpty);
          expect(_videoButtonUpdates(platform).last['state'], 'failed');
        }

        // Start a valid read and verify pick while reading is ignored.
        platform.evaluatedScripts.clear();
        await tapButton(
          tester,
          videoId: 'mvb_1',
          postLink: 'https://site.example/post/1',
        );
        final int requestId =
            _videoButtonUpdates(platform).single['requestId'] as int;
        await sendVideoButtonAction(tester, <String, Object?>{
          'action': 'pick',
          'videoId': 'mvb_1',
          'requestId': requestId,
          'choiceId': 'forged',
        });
        expect(queue.enqueued, isEmpty);

        // Complete extraction and try forged choiceId, wrong requestId, wrong videoId.
        extractor.answers.single.complete(<MediaInfo>[_sampleVideo()]);
        await tester.pump();
        final Map<String, dynamic> choicesMsg = _videoButtonUpdates(
          platform,
        ).last;
        final Map<String, dynamic> good =
            (choicesMsg['choices'] as List<dynamic>)[1] as Map<String, dynamic>;

        await sendVideoButtonAction(tester, <String, Object?>{
          'action': 'pick',
          'videoId': 'mvb_1',
          'requestId': requestId,
          'choiceId': 'forged_id',
        });
        await sendVideoButtonAction(tester, <String, Object?>{
          'action': 'pick',
          'videoId': 'mvb_1',
          'requestId': requestId + 99,
          'choiceId': good['id'],
        });
        await sendVideoButtonAction(tester, <String, Object?>{
          'action': 'pick',
          'videoId': 'mvb_other',
          'requestId': requestId,
          'choiceId': good['id'],
        });
        expect(queue.enqueued, isEmpty);
        // Malformed payload does not throw.
        await platform.callJsHandler('videoButton', <Object?>['not-a-map']);
        await tester.pump();
        expect(extractor.urls, <String>['https://site.example/post/1']);
        await tearDownPage(tester);
      },
    );

    testWidgets('Browser tab never shows the N videos button', (
      WidgetTester tester,
    ) async {
      await pumpBrowser(tester);
      await platform.request('https://cdn.example/one.mp4');
      await platform.request('https://cdn.example/two.mp4');
      await tester.pumpAndSettle();

      expect(find.text('2 videos'), findsNothing);
      expect(find.byIcon(Icons.download), findsNothing);
      await tearDownPage(tester);
    });

    testWidgets(
      'page address duration within 3 seconds offers extracted choices',
      (WidgetTester tester) async {
        await pumpBrowser(tester);
        await tapButton(
          tester,
          videoId: 'mvb_1',
          postLink: 'https://site.example/watch?v=1',
          postLinkFromPage: true,
          videoDuration: 60.0,
        );
        extractor.answers.single.complete(<MediaInfo>[
          _sampleVideo(duration: const Duration(seconds: 63)),
        ]);
        await tester.pump();

        final Map<String, dynamic> choicesMsg = _videoButtonUpdates(
          platform,
        ).last;
        expect(choicesMsg['state'], 'choices');
        expect(
          (choicesMsg['choices'] as List<dynamic>).map(
            (dynamic c) => (c as Map<String, dynamic>)['name'],
          ),
          <String>['Great', 'Good', 'Sound'],
        );
        await tearDownPage(tester);
      },
    );

    testWidgets(
      'page address duration differing by more than 3 seconds refuses extracted video',
      (WidgetTester tester) async {
        await pumpBrowser(tester);
        await tapButton(
          tester,
          videoId: 'mvb_1',
          postLink: 'https://site.example/watch?v=1',
          postLinkFromPage: true,
          videoDuration: 60.0,
        );
        extractor.answers.single.complete(<MediaInfo>[
          _sampleVideo(duration: const Duration(milliseconds: 63100)),
        ]);
        await tester.pump();

        final Map<String, dynamic> failedMsg = _videoButtonUpdates(
          platform,
        ).last;
        expect(failedMsg['state'], 'failed');
        expect(failedMsg['message'], 'Couldn’t get this video.');
        expect(failedMsg['canRetry'], isTrue);
        await tearDownPage(tester);
      },
    );

    testWidgets(
      'page address duration mismatch falls back to direct file when known',
      (WidgetTester tester) async {
        await pumpBrowser(tester);
        await tapButton(
          tester,
          videoId: 'mvb_1',
          postLink: 'https://site.example/watch?v=1',
          postLinkFromPage: true,
          videoDuration: 60.0,
          videoFileUrl: 'https://cdn.example/direct.mp4',
        );
        extractor.answers.single.complete(<MediaInfo>[
          _sampleVideo(duration: const Duration(seconds: 120)),
        ]);
        await tester.pump();

        final Map<String, dynamic> choicesMsg = _videoButtonUpdates(
          platform,
        ).last;
        expect(choicesMsg['state'], 'choices');
        expect(
          (choicesMsg['choices'] as List<dynamic>).map(
            (dynamic c) => (c as Map<String, dynamic>)['name'],
          ),
          <String>['Original'],
        );
        await tearDownPage(tester);
      },
    );

    testWidgets(
      'container post link still offers extracted video even when durations differ',
      (WidgetTester tester) async {
        await pumpBrowser(tester);
        await tapButton(
          tester,
          videoId: 'mvb_1',
          postLink: 'https://site.example/post/1',
          postLinkFromPage: false,
          videoDuration: 15.0,
        );
        extractor.answers.single.complete(<MediaInfo>[
          _sampleVideo(duration: const Duration(seconds: 120)),
        ]);
        await tester.pump();

        final Map<String, dynamic> choicesMsg = _videoButtonUpdates(
          platform,
        ).last;
        expect(choicesMsg['state'], 'choices');
        expect(
          (choicesMsg['choices'] as List<dynamic>).map(
            (dynamic c) => (c as Map<String, dynamic>)['name'],
          ),
          <String>['Great', 'Good', 'Sound'],
        );
        await tearDownPage(tester);
      },
    );

    testWidgets(
      'page address with unknown player duration refuses qualities and offers Original or fails',
      (WidgetTester tester) async {
        await pumpBrowser(tester);
        await tapButton(
          tester,
          videoId: 'mvb_1',
          postLink: 'https://site.example/watch?v=1',
          postLinkFromPage: true,
          videoDuration: null,
          videoFileUrl: 'https://cdn.example/direct.mp4',
        );
        extractor.answers.single.complete(<MediaInfo>[
          _sampleVideo(duration: const Duration(seconds: 60)),
        ]);
        await tester.pump();

        final Map<String, dynamic> choicesMsg = _videoButtonUpdates(
          platform,
        ).last;
        expect(choicesMsg['state'], 'choices');
        expect(
          (choicesMsg['choices'] as List<dynamic>).map(
            (dynamic c) => (c as Map<String, dynamic>)['name'],
          ),
          <String>['Original'],
        );

        await tapButton(
          tester,
          videoId: 'mvb_2',
          postLink: 'https://site.example/watch?v=2',
          postLinkFromPage: true,
          videoDuration: null,
        );
        extractor.answers.last.complete(<MediaInfo>[
          _sampleVideo(duration: const Duration(seconds: 60)),
        ]);
        await tester.pump();

        final Map<String, dynamic> failedMsg = _videoButtonUpdates(
          platform,
        ).last;
        expect(failedMsg['state'], 'failed');
        expect(failedMsg['message'], 'Couldn’t get this video.');
        await tearDownPage(tester);
      },
    );

    testWidgets(
      'page address with unknown extracted duration refuses qualities and offers Original or fails',
      (WidgetTester tester) async {
        await pumpBrowser(tester);
        await tapButton(
          tester,
          videoId: 'mvb_1',
          postLink: 'https://site.example/watch?v=1',
          postLinkFromPage: true,
          videoDuration: 60.0,
          videoFileUrl: 'https://cdn.example/direct.mp4',
        );
        extractor.answers.single.complete(<MediaInfo>[
          _sampleVideo(duration: null),
        ]);
        await tester.pump();

        final Map<String, dynamic> choicesMsg = _videoButtonUpdates(
          platform,
        ).last;
        expect(choicesMsg['state'], 'choices');
        expect(
          (choicesMsg['choices'] as List<dynamic>).map(
            (dynamic c) => (c as Map<String, dynamic>)['name'],
          ),
          <String>['Original'],
        );

        await tapButton(
          tester,
          videoId: 'mvb_2',
          postLink: 'https://site.example/watch?v=2',
          postLinkFromPage: true,
          videoDuration: 60.0,
        );
        extractor.answers.last.complete(<MediaInfo>[
          _sampleVideo(duration: null),
        ]);
        await tester.pump();

        final Map<String, dynamic> failedMsg = _videoButtonUpdates(
          platform,
        ).last;
        expect(failedMsg['state'], 'failed');
        expect(failedMsg['message'], 'Couldn’t get this video.');
        await tearDownPage(tester);
      },
    );
  });
}
