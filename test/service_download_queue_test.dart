import 'dart:convert';

import 'package:downloader/domain/download_job.dart';
import 'package:downloader/domain/download_record.dart';
import 'package:downloader/domain/download_snapshot.dart';
import 'package:downloader/domain/media_info.dart';
import 'package:downloader/infrastructure/service_download_queue.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/in_process_download_queue.dart';

const MediaDownloadJob _job = MediaDownloadJob(
  id: '1',
  title: 't',
  pageUrl: 'p',
  infoFilePath: 'i',
  formatSelector: 'b',
  kind: MediaOptionKind.video,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const MethodChannel channel =
      MethodChannel('com.example.downloader/downloads');
  const EventChannel events =
      EventChannel('com.example.downloader/download_events');
  final TestDefaultBinaryMessenger messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late List<MethodCall> calls;
  late bool running;
  late bool storageGranted;
  late int notificationRequests;
  late MemoryDownloadStore store;
  late ServiceDownloadQueue queue;

  setUp(() {
    calls = <MethodCall>[];
    running = false;
    storageGranted = true;
    notificationRequests = 0;
    store = MemoryDownloadStore();
    messenger.setMockMethodCallHandler(channel, (MethodCall call) async {
      calls.add(call);
      return call.method == 'isRunning' ? running : null;
    });
    queue = ServiceDownloadQueue(
      store,
      ensureStorage: () async => storageGranted,
      askNotifications: () async {
        notificationRequests++;
        throw PlatformException(code: 'refused');
      },
    );
  });
  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  test('enqueue sends the job without writing the store itself', () async {
    await queue.enqueue(_job);
    await pumpEventQueue();
    expect(calls.single.method, 'enqueue');
    final Map<Object?, Object?> sent =
        calls.single.arguments as Map<Object?, Object?>;
    expect(jsonDecode(sent['job']! as String), _job.toJson());
    expect(notificationRequests, 1);
    expect(store.events, isEmpty);
  });

  test('without storage access nothing is queued', () async {
    storageGranted = false;
    await expectLater(
      queue.enqueue(_job),
      throwsA(
        isA<StateError>().having(
          (StateError e) => e.message,
          'message',
          'Storage permission denied',
        ),
      ),
    );
    expect(calls, isEmpty);
  });

  test('cancel while running sends a command and never touches the store', () async {
    await store.addWaiting(_job);
    store.events.clear();
    running = true;

    await queue.cancel(_job.id);
    expect(calls.map((MethodCall c) => c.method), <String>[
      'isRunning',
      'cancel',
    ]);
    expect(calls.last.arguments, <String, Object?>{'id': _job.id});
    expect(store.events, isEmpty);
    expect(await store.get(_job.id), isNotNull);
  });

  test('cancel while stopped deletes the row expecting its state', () async {
    await store.addWaiting(_job);
    store.events.clear();
    running = false;

    await queue.cancel(_job.id);
    expect(calls.map((MethodCall c) => c.method), <String>['isRunning']);
    expect(store.events, <String>['delete:1:waiting']);
    expect(await store.get(_job.id), isNull);
  });

  test('cancel while stopped also removes an interrupted running row', () async {
    await store.addWaiting(_job);
    await store.transition(
      jobId: _job.id,
      from: DownloadState.waiting,
      to: DownloadState.running,
    );
    store.events.clear();
    running = false;

    await queue.cancel(_job.id);
    expect(store.events, <String>['delete:1:waiting', 'delete:1:running']);
    expect(await store.get(_job.id), isNull);
  });

  test('events become snapshots', () async {
    messenger.setMockStreamHandler(
      events,
      MockStreamHandler.inline(
        onListen: (Object? _, MockStreamHandlerEventSink sink) => sink.success(
          '{"jobId":"1","name":"n","phase":"downloading","progress":0.5,'
          '"waiting":1}',
        ),
      ),
    );
    final DownloadSnapshot snapshot = await queue.snapshots.first;
    expect(snapshot.phase, DownloadPhase.downloading);
    expect(snapshot.progress, 0.5);
    expect(snapshot.waiting, 1);
    messenger.setMockStreamHandler(events, null);
  });

  test('resumeUnfinished starts the service only when stopped with unfinished rows', () async {
    // Nothing unfinished: do not start the service.
    await queue.resumeUnfinished();
    expect(calls.map((MethodCall c) => c.method), <String>['isRunning']);

    // Unfinished row while running: do not call resume.
    calls.clear();
    await store.addWaiting(_job);
    running = true;
    await queue.resumeUnfinished();
    expect(calls.map((MethodCall c) => c.method), <String>['isRunning']);

    // Unfinished row while stopped: start the service.
    calls.clear();
    running = false;
    await queue.resumeUnfinished();
    expect(calls.map((MethodCall c) => c.method), <String>[
      'isRunning',
      'resume',
    ]);
  });

  test('takeUnseenFailures hands unseen failed rows out once', () async {
    await store.addWaiting(_job);
    await store.transition(
      jobId: _job.id,
      from: DownloadState.waiting,
      to: DownloadState.running,
    );
    await store.transition(
      jobId: _job.id,
      from: DownloadState.running,
      to: DownloadState.failed,
      failureReason: 'timeout',
      failureUnseen: true,
    );

    final List<DownloadRecord> taken = await queue.takeUnseenFailures();
    expect(taken.single.id, '1');
    expect(taken.single.failureReason, 'timeout');
    expect(await queue.takeUnseenFailures(), isEmpty);
  });
}
