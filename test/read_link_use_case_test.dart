import 'dart:async';

import 'package:downloader/domain/i_engine_updater.dart';
import 'package:downloader/domain/i_media_extractor.dart';
import 'package:downloader/domain/media_info.dart';
import 'package:downloader/domain/read_link_use_case.dart';
import 'package:flutter_test/flutter_test.dart';

const String _link = 'https://www.youtube.com/watch?v=abc';

MediaInfo _info(String title) => MediaInfo(
  title: title,
  pageUrl: '$_link&t=$title',
  infoFilePath: '/cache/$title.json',
  options: const <MediaOption>[
    MediaOption(
      kind: MediaOptionKind.video,
      label: '1080p',
      container: 'MP4',
      formatSelector: '137+140/b',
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
    final Completer<List<MediaInfo>> completer = Completer<List<MediaInfo>>();
    answers.add(completer);
    return completer.future;
  }

  @override
  void cancel() => cancels++;
}

class _FakeUpdater implements IEngineUpdater {
  Completer<EngineUpdate>? pending;
  Object? error;
  EngineUpdate result = EngineUpdate.updated;

  @override
  Future<String> version() async => '2026.12.12';

  @override
  Future<EngineUpdate> update() async {
    final Completer<EngineUpdate>? gate = pending;
    if (gate != null) return gate.future;
    final Object? failure = error;
    if (failure != null) throw failure;
    return result;
  }
}

void main() {
  group('ReadLinkUseCase.read', () {
    test('returns extracted videos when the link succeeds', () async {
      final _FakeExtractor extractor = _FakeExtractor();
      final ReadLinkUseCase useCase = ReadLinkUseCase(extractor);

      final Future<ReadLinkResult> pending = useCase.read(_link);
      extractor.answers.single.complete(<MediaInfo>[_info('My clip')]);

      final ReadLinkResult result = await pending;
      expect(result, isA<ReadLinkVideos>());
      expect((result as ReadLinkVideos).videos.single.title, 'My clip');
    });

    test(
      'a newer link makes a late success about the earlier link harmless',
      () async {
        final _FakeExtractor extractor = _FakeExtractor();
        final ReadLinkUseCase useCase = ReadLinkUseCase(extractor);

        final Future<ReadLinkResult> first = useCase.read('$_link&n=1');
        final Future<ReadLinkResult> second = useCase.read('$_link&n=2');
        expect(extractor.cancels, 1);

        extractor.answers.first.complete(<MediaInfo>[_info('old')]);
        extractor.answers.last.complete(<MediaInfo>[_info('new')]);

        expect(await first, isA<ReadLinkSuperseded>());
        final ReadLinkResult secondResult = await second;
        expect(secondResult, isA<ReadLinkVideos>());
        expect((secondResult as ReadLinkVideos).videos.single.title, 'new');
      },
    );

    test(
      'a newer link makes a late failure about the earlier link harmless',
      () async {
        final _FakeExtractor extractor = _FakeExtractor();
        final ReadLinkUseCase useCase = ReadLinkUseCase(extractor);

        final Future<ReadLinkResult> first = useCase.read('$_link&n=1');
        final Future<ReadLinkResult> second = useCase.read('$_link&n=2');

        extractor.answers.first.completeError(
          const MediaExtractionException(MediaFailure.network),
        );
        extractor.answers.last.complete(<MediaInfo>[_info('new')]);

        expect(await first, isA<ReadLinkSuperseded>());
        expect(await second, isA<ReadLinkVideos>());
      },
    );

    test(
      'cancel cancels the extractor and supersedes the in-flight read',
      () async {
        final _FakeExtractor extractor = _FakeExtractor();
        final ReadLinkUseCase useCase = ReadLinkUseCase(extractor);

        final Future<ReadLinkResult> pending = useCase.read(_link);
        useCase.cancel();
        extractor.answers.single.complete(<MediaInfo>[_info('late')]);

        expect(extractor.cancels, 1);
        expect(await pending, isA<ReadLinkSuperseded>());
      },
    );

    test('unexpected exceptions map to MediaFailure.unknown', () async {
      final _FakeExtractor extractor = _FakeExtractor();
      final ReadLinkUseCase useCase = ReadLinkUseCase(extractor);

      final Future<ReadLinkResult> pending = useCase.read(_link);
      extractor.answers.single.completeError(StateError('boom'));

      final ReadLinkFailed result = await pending as ReadLinkFailed;
      expect(result.failure, MediaFailure.unknown);
      expect(result.openInBrowser, isFalse);
      expect(result.action, LinkFailureAction.open);
    });

    const Map<MediaFailure, ({bool openInBrowser, LinkFailureAction action})>
    expectedNextSteps =
        <MediaFailure, ({bool openInBrowser, LinkFailureAction action})>{
          MediaFailure.loginRequired: (
            openInBrowser: false,
            action: LinkFailureAction.open,
          ),
          MediaFailure.privateVideo: (
            openInBrowser: false,
            action: LinkFailureAction.open,
          ),
          MediaFailure.drmProtected: (
            openInBrowser: false,
            action: LinkFailureAction.none,
          ),
          MediaFailure.engineOutdated: (
            openInBrowser: false,
            action: LinkFailureAction.updateEngine,
          ),
          MediaFailure.liveStream: (
            openInBrowser: false,
            action: LinkFailureAction.none,
          ),
          MediaFailure.noSpace: (
            openInBrowser: false,
            action: LinkFailureAction.retry,
          ),
          MediaFailure.network: (
            openInBrowser: false,
            action: LinkFailureAction.retry,
          ),
          MediaFailure.unsupported: (
            openInBrowser: false,
            action: LinkFailureAction.open,
          ),
          MediaFailure.cancelled: (
            openInBrowser: false,
            action: LinkFailureAction.none,
          ),
          MediaFailure.rateLimited: (
            openInBrowser: false,
            action: LinkFailureAction.retry,
          ),
          MediaFailure.linkExpired: (
            openInBrowser: false,
            action: LinkFailureAction.openPage,
          ),
          MediaFailure.saveFailed: (
            openInBrowser: false,
            action: LinkFailureAction.retry,
          ),
          MediaFailure.unknown: (
            openInBrowser: false,
            action: LinkFailureAction.open,
          ),
        };

    test('covers every MediaFailure value', () {
      expect(expectedNextSteps.keys, containsAll(MediaFailure.values));
    });

    for (final MediaFailure failure in MediaFailure.values) {
      test('$failure leads to the expected next step', () async {
        final _FakeExtractor extractor = _FakeExtractor();
        final ReadLinkUseCase useCase = ReadLinkUseCase(extractor);

        final Future<ReadLinkResult> pending = useCase.read(_link);
        extractor.answers.single.completeError(
          MediaExtractionException(failure),
        );

        final ReadLinkFailed result = await pending as ReadLinkFailed;
        final ({bool openInBrowser, LinkFailureAction action}) expected =
            expectedNextSteps[failure]!;
        expect(result.url, _link);
        expect(result.failure, failure);
        expect(result.openInBrowser, expected.openInBrowser);
        expect(result.action, expected.action);
      });
    }
  });

  group('ReadLinkUseCase.updateEngine', () {
    test('maps every updater result to its outcome', () async {
      final ReadLinkUseCase useCase = ReadLinkUseCase(_FakeExtractor());
      final _FakeUpdater updater = _FakeUpdater();

      updater.result = EngineUpdate.updated;
      expect(await useCase.updateEngine(updater), EngineUpdateOutcome.updated);

      updater.result = EngineUpdate.alreadyLatest;
      expect(
        await useCase.updateEngine(updater),
        EngineUpdateOutcome.alreadyLatest,
      );

      updater.error = const EngineBusyException();
      expect(await useCase.updateEngine(updater), EngineUpdateOutcome.busy);

      updater.error = StateError('offline');
      expect(await useCase.updateEngine(updater), EngineUpdateOutcome.failed);
    });

    test(
      'cancelling or starting a new link supersedes an in-flight update',
      () async {
        final _FakeExtractor extractor = _FakeExtractor();
        final ReadLinkUseCase useCase = ReadLinkUseCase(extractor);
        final _FakeUpdater updater = _FakeUpdater()
          ..pending = Completer<EngineUpdate>();

        final Future<EngineUpdateOutcome> pending = useCase.updateEngine(
          updater,
        );
        useCase.cancel();
        updater.pending!.complete(EngineUpdate.updated);
        expect(await pending, EngineUpdateOutcome.superseded);

        updater.pending = Completer<EngineUpdate>();
        final Future<EngineUpdateOutcome> pendingBeforeNewLink = useCase
            .updateEngine(updater);
        final Future<ReadLinkResult> newRead = useCase.read(_link);
        extractor.answers.single.complete(<MediaInfo>[_info('fresh')]);
        updater.pending!.complete(EngineUpdate.updated);

        expect(await pendingBeforeNewLink, EngineUpdateOutcome.superseded);
        expect(await newRead, isA<ReadLinkVideos>());
      },
    );
  });
}
