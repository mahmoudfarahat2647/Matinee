import 'dart:async';

import 'package:downloader/domain/download_record.dart';
import 'package:downloader/domain/i_engine_updater.dart';
import 'package:downloader/domain/i_media_extractor.dart';
import 'package:downloader/domain/media_info.dart';
import 'package:downloader/domain/read_link_use_case.dart';
import 'package:downloader/presentation/videos/link_cards_controller.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/in_process_download_queue.dart';

const String _url = 'https://www.youtube.com/watch?v=update_wait';

class _FakeExtractor implements IMediaExtractor {
  final List<String> urls = <String>[];
  final List<Completer<List<MediaInfo>>> answers =
      <Completer<List<MediaInfo>>>[];

  @override
  Future<List<MediaInfo>> extract(String url) {
    urls.add(url);
    final Completer<List<MediaInfo>> completer = Completer<List<MediaInfo>>();
    answers.add(completer);
    return completer.future;
  }

  @override
  void cancel() {}
}

class _FakeUpdater implements IEngineUpdater {
  int calls = 0;
  Object? firstError;
  EngineUpdate result = EngineUpdate.updated;

  @override
  Future<String> version() async => '2026.12.12';

  @override
  Future<EngineUpdate> update() async {
    calls++;
    if (calls == 1 && firstError != null) {
      final Object error = firstError!;
      firstError = null;
      throw error;
    }
    return result;
  }
}

void main() {
  test('Update waits for running download, then updates and reads link again', () async {
    final MemoryDownloadStore store = MemoryDownloadStore();
    final _FakeExtractor extractor = _FakeExtractor();
    final _FakeUpdater updater = _FakeUpdater()
      ..firstError = const EngineBusyException();
    bool downloadRunning = true;
    final List<MediaInfo> gotVideos = <MediaInfo>[];

    final LinkCardsController controller = LinkCardsController(
      store: store,
      readLink: ReadLinkUseCase(extractor),
      updater: updater,
      isDownloadRunning: () => downloadRunning,
      onVideos: gotVideos.addAll,
      onRetryDownload: (_) {},
      onOpenBrowser: (_) {},
    );

    final Future<void> firstRead = controller.openPageLink(_url);
    await pumpEventQueue();
    extractor.answers.last.completeError(
      const MediaExtractionException(MediaFailure.engineOutdated),
    );
    await firstRead;

    final DownloadRecord failed =
        (await store.listByState(<DownloadState>{DownloadState.failed})).single;
    expect(failed.failureReason, 'This site has changed. Update the video engine.');

    final Future<void> updating = controller.updateForCard(failed);
    await pumpEventQueue();
    expect(updater.calls, 1);
    expect(controller.updateMessage, 'Waiting for download to finish…');
    expect(controller.isUpdateBusy, isTrue);

    // Download finishes -> controller wakes up, updates again, and re-reads.
    downloadRunning = false;
    controller.onDownloadsChanged();
    await pumpEventQueue();
    expect(updater.calls, 2);
    expect(extractor.urls, <String>[_url, _url]);

    extractor.answers.last.complete(const <MediaInfo>[
      MediaInfo(
        title: 'Back online',
        pageUrl: _url,
        infoFilePath: '/files/info.json',
        options: <MediaOption>[
          MediaOption(
            kind: MediaOptionKind.video,
            label: '720p',
            container: 'MP4',
            formatSelector: '22',
          ),
        ],
      ),
    ]);
    await updating;
    await pumpEventQueue();

    expect(gotVideos.single.title, 'Back online');
    expect(store.rows, isEmpty);
    controller.dispose();
  });
}
