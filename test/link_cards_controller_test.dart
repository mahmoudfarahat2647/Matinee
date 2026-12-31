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

/// A store whose next [addReading] the test lets through.
class _SlowStore extends MemoryDownloadStore {
  Completer<void>? gate;

  @override
  Future<bool> addReading({
    required String id,
    required String pageUrl,
    required String title,
  }) async {
    final Completer<void>? wait = gate;
    gate = null;
    if (wait != null) await wait.future;
    return super.addReading(id: id, pageUrl: pageUrl, title: title);
  }
}

/// An updater whose answers the test completes, one per call.
class _SlowUpdater implements IEngineUpdater {
  final List<Completer<EngineUpdate>> answers = <Completer<EngineUpdate>>[];

  @override
  Future<String> version() async => '2026.12.12';

  @override
  Future<EngineUpdate> update() {
    answers.add(Completer<EngineUpdate>());
    return answers.last.future;
  }
}

const String _other = 'https://example.com/other';

const List<MediaInfo> _videos = <MediaInfo>[
  MediaInfo(
    title: 'Found',
    pageUrl: _url,
    infoFilePath: '/files/info.json',
    options: <MediaOption>[],
  ),
];

LinkCardsController _controller(
  MemoryDownloadStore store,
  _FakeExtractor extractor, {
  IEngineUpdater? updater,
  bool Function()? isDownloadRunning,
}) {
  final LinkCardsController controller = LinkCardsController(
    store: store,
    readLink: ReadLinkUseCase(extractor),
    updater: updater,
    isDownloadRunning: isDownloadRunning ?? () => false,
    onVideos: (_) {},
    onRetryDownload: (_) {},
    onOpenBrowser: (_) {},
    busyRetryDelay: const Duration(milliseconds: 1),
  );
  addTearDown(controller.dispose);
  return controller;
}

Future<DownloadRecord> _failedCard(
  MemoryDownloadStore store,
  _FakeExtractor extractor,
  LinkCardsController controller,
) async {
  final Future<void> read = controller.openPageLink(_url);
  await pumpEventQueue();
  extractor.answers.last.completeError(
    const MediaExtractionException(MediaFailure.engineOutdated),
  );
  await read;
  return (await store.listByState(<DownloadState>{DownloadState.failed})).single;
}

void main() {
  test('every link left reading is read again, one after another', () async {
    final MemoryDownloadStore store = MemoryDownloadStore();
    await store.addReading(id: 'a', pageUrl: _url, title: _url);
    await store.addReading(id: 'b', pageUrl: _other, title: _other);
    final _FakeExtractor extractor = _FakeExtractor();
    final LinkCardsController controller = _controller(store, extractor);

    unawaited(
      controller.resumeReadingRows(
        await store.listByState(<DownloadState>{DownloadState.reading}),
      ),
    );
    await pumpEventQueue();
    expect(extractor.urls, <String>[_url]);
    extractor.answers.last.complete(_videos);
    await pumpEventQueue();
    expect(extractor.urls, <String>[_url, _other]);
    extractor.answers.last.complete(_videos);
    await pumpEventQueue();
    expect(store.rows, isEmpty);
  });

  test('a link opened while the one before is being stored wins', () async {
    final _SlowStore store = _SlowStore();
    final _FakeExtractor extractor = _FakeExtractor();
    final LinkCardsController controller = _controller(store, extractor);
    final Completer<void> gate = Completer<void>();
    store.gate = gate;

    unawaited(controller.openPageLink(_url));
    unawaited(controller.openPageLink(_other));
    await pumpEventQueue();
    gate.complete();
    await pumpEventQueue();

    expect(extractor.urls, <String>[_other]);
    expect(store.rows.values.map((DownloadRecord r) => r.pageUrl), <String>[
      _other,
    ]);
  });

  test('a link being stored is not read a second time on resume', () async {
    final MemoryDownloadStore store = MemoryDownloadStore();
    final _FakeExtractor extractor = _FakeExtractor();
    final LinkCardsController controller = _controller(store, extractor);

    unawaited(controller.openPageLink(_url));
    // The screen reads the rows before the store call has answered.
    unawaited(
      controller.resumeReadingRows(store.rows.values.toList()),
    );
    await pumpEventQueue();

    expect(extractor.urls, <String>[_url]);
    extractor.answers.last.completeError(
      const MediaExtractionException(MediaFailure.network),
    );
    await pumpEventQueue();
    expect(store.rows.values.single.state, DownloadState.failed);
  });

  test('Update does not wait for ever for a download that ended', () async {
    final MemoryDownloadStore store = MemoryDownloadStore();
    final _FakeExtractor extractor = _FakeExtractor();
    final _SlowUpdater updater = _SlowUpdater();
    bool downloadRunning = true;
    final LinkCardsController controller = _controller(
      store,
      extractor,
      updater: updater,
      isDownloadRunning: () => downloadRunning,
    );
    final DownloadRecord failed = await _failedCard(
      store,
      extractor,
      controller,
    );

    unawaited(controller.updateForCard(failed));
    // The download ends while the engine is asked to update.
    downloadRunning = false;
    controller.onDownloadsChanged();
    updater.answers.single.completeError(const EngineBusyException());
    await Future<void>.delayed(const Duration(milliseconds: 20));

    expect(updater.answers, hasLength(2));
  });

  test('a link opened during Update is read first, then the card', () async {
    final MemoryDownloadStore store = MemoryDownloadStore();
    final _FakeExtractor extractor = _FakeExtractor();
    final _SlowUpdater updater = _SlowUpdater();
    final LinkCardsController controller = _controller(
      store,
      extractor,
      updater: updater,
    );
    final DownloadRecord failed = await _failedCard(
      store,
      extractor,
      controller,
    );

    unawaited(controller.updateForCard(failed));
    unawaited(controller.openPageLink(_other));
    await pumpEventQueue();
    updater.answers.single.complete(EngineUpdate.updated);
    await pumpEventQueue();
    expect(extractor.urls, <String>[_url, _other]);
    expect(store.rows[failed.id]!.state, DownloadState.reading);

    extractor.answers.last.complete(_videos);
    await pumpEventQueue();
    expect(extractor.urls, <String>[_url, _other, _url]);
  });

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
    expect(controller.updateMessage, 'Waiting for its turn.');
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
