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
import 'package:downloader/infrastructure/webview_video_sniffer.dart';
import 'package:downloader/presentation/browser_page.dart';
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

List<Map<String, dynamic>> _videoButtonUpdates(FakeWebViewPlatform platform) {
  final List<Map<String, dynamic>> out = <Map<String, dynamic>>[];
  for (final String script in platform.evaluatedScripts) {
    final RegExpMatch? match = _updateCall.firstMatch(script);
    if (match == null) continue;
    out.add(jsonDecode(match.group(1)!) as Map<String, dynamic>);
  }
  return out;
}

MediaInfo _sampleVideo({
  String title = 'Sample Clip',
  String pageUrl = 'https://site.example/post/1',
  String videoKey = 'site 1',
  List<MediaOption>? options,
}) => MediaInfo(
  title: title,
  pageUrl: pageUrl,
  infoFilePath: '/cache/1.json',
  videoKey: videoKey,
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

void main() {
  group('VideoButton flow', () {
    late FakeWebViewPlatform platform;
    late FakeShareGateway share;
    late WebViewVideoSniffer sniffer;
    late _FakeExtractor extractor;
    late MemoryDownloadStore store;
    late _MemorySettingsStore settings;
    late _FakeSavedFiles savedFiles;
    late InProcessDownloadQueue queue;

    Future<void> pumpBrowser(
      WidgetTester tester, {
      PreferredQuality preferred = PreferredQuality.ask,
    }) async {
      platform = FakeWebViewPlatform();
      InAppWebViewPlatform.instance = platform;
      share = FakeShareGateway();
      sniffer = WebViewVideoSniffer();
      extractor = _FakeExtractor();
      store = MemoryDownloadStore();
      settings = _MemorySettingsStore()..preferred = preferred;
      savedFiles = _FakeSavedFiles();
      final _FakeStorage storage = _FakeStorage();
      queue = InProcessDownloadQueue(
        direct: DownloadVideoUseCase(_FakeDownloader(), storage),
        storage: storage,
        store: store,
      );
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
      await tester.tap(find.text('Browser'));
      await tester.pumpAndSettle();
      platform.completeCreation();
      platform.showPage('https://site.example/feed');
      platform.finishPage('https://site.example/feed', title: 'Feed');
      await tester.pump();
      platform.evaluatedScripts.clear();
    }

    Future<void> tearDownPage(WidgetTester tester) async {
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 30));
    }

    Future<void> tapButton(
      WidgetTester tester, {
      required String videoId,
      String? postLink,
      String? videoFileUrl,
      bool singlePlayer = false,
    }) async {
      await platform.callJsHandler('videoButton', <Object?>[
        <String, Object?>{
          'action': 'tap',
          'videoId': videoId,
          'postLink': postLink,
          'videoFileUrl': videoFileUrl,
          'singlePlayer': singlePlayer,
        },
      ]);
      await tester.pump();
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

      await platform.callJsHandler('videoButton', <Object?>[
        <String, Object?>{
          'action': 'pick',
          'videoId': 'mvb_1',
          'requestId': requestId,
          'choiceId': good['id'],
        },
      ]);
      await tester.pump();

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

      await platform.callJsHandler('videoButton', <Object?>[
        <String, Object?>{
          'action': 'cancel',
          'videoId': 'mvb_1',
          'requestId': requestId,
        },
      ]);
      await tester.pump();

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

        await platform.callJsHandler('videoButton', <Object?>[
          <String, Object?>{
            'action': 'pick',
            'videoId': 'mvb_1',
            'requestId': choicesMsg['requestId'],
            'choiceId': original['id'],
          },
        ]);
        await tester.pump();

        final DirectDownloadJob job = queue.enqueued.single as DirectDownloadJob;
        expect(job.request.url, fileUrl);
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

        await platform.callJsHandler('videoButton', <Object?>[
          <String, Object?>{
            'action': 'pick',
            'videoId': 'mvb_1',
            'requestId': choicesMsg['requestId'],
            'choiceId': original['id'],
          },
        ]);
        await tester.pump();
        final DirectDownloadJob job = queue.enqueued.single as DirectDownloadJob;
        expect(job.request.url, fileUrl);
        await tearDownPage(tester);
      },
    );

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
        await platform.callJsHandler('videoButton', <Object?>[
          <String, Object?>{
            'action': 'retry',
            'videoId': 'mvb_1',
            'requestId': failed['requestId'],
          },
        ]);
        await tester.pump();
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
        await platform.callJsHandler('videoButton', <Object?>[
          <String, Object?>{
            'action': 'pick',
            'videoId': 'mvb_1',
            'requestId': choicesMsg['requestId'],
            'choiceId': good['id'],
          },
        ]);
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
      await platform.callJsHandler('videoButton', <Object?>[
        <String, Object?>{
          'action': 'pick',
          'videoId': 'mvb_1',
          'requestId': choicesMsg['requestId'],
          'choiceId': good['id'],
        },
      ]);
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
      await platform.callJsHandler('videoButton', <Object?>[
        <String, Object?>{
          'action': 'pick',
          'videoId': 'mvb_1',
          'requestId': choicesMsg['requestId'],
          'choiceId': good['id'],
        },
      ]);
      await tester.pump();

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
        await platform.callJsHandler('videoButton', <Object?>[
          <String, Object?>{
            'action': 'pick',
            'videoId': 'mvb_1',
            'requestId': requestId,
            'choiceId': 'forged',
          },
        ]);
        await tester.pump();
        expect(queue.enqueued, isEmpty);

        // Complete extraction and try forged choiceId, wrong requestId, wrong videoId.
        extractor.answers.single.complete(<MediaInfo>[_sampleVideo()]);
        await tester.pump();
        final Map<String, dynamic> choicesMsg = _videoButtonUpdates(
          platform,
        ).last;
        final Map<String, dynamic> good =
            (choicesMsg['choices'] as List<dynamic>)[1] as Map<String, dynamic>;

        await platform.callJsHandler('videoButton', <Object?>[
          <String, Object?>{
            'action': 'pick',
            'videoId': 'mvb_1',
            'requestId': requestId,
            'choiceId': 'forged_id',
          },
        ]);
        await platform.callJsHandler('videoButton', <Object?>[
          <String, Object?>{
            'action': 'pick',
            'videoId': 'mvb_1',
            'requestId': requestId + 99,
            'choiceId': good['id'],
          },
        ]);
        await platform.callJsHandler('videoButton', <Object?>[
          <String, Object?>{
            'action': 'pick',
            'videoId': 'mvb_other',
            'requestId': requestId,
            'choiceId': good['id'],
          },
        ]);
        await tester.pump();
        expect(queue.enqueued, isEmpty);
        // Malformed payload does not throw.
        await platform.callJsHandler('videoButton', <Object?>['not-a-map']);
        await tester.pump();
        expect(extractor.urls, <String>['https://site.example/post/1']);
        await tearDownPage(tester);
      },
    );

    testWidgets('existing N videos button stays intact on Browser tab', (
      WidgetTester tester,
    ) async {
      await pumpBrowser(tester);
      await platform.request('https://cdn.example/one.mp4');
      await platform.request('https://cdn.example/two.mp4');
      await tester.pumpAndSettle();

      expect(find.text('2 videos'), findsOneWidget);
      await tearDownPage(tester);
    });
  });
}
