import 'dart:convert';

import 'package:downloader/domain/download_job.dart';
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
  late MemoryJobStore store;
  late ServiceDownloadQueue queue;

  setUp(() {
    calls = <MethodCall>[];
    running = false;
    storageGranted = true;
    notificationRequests = 0;
    store = MemoryJobStore();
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

  test('enqueue sends the job, even when notifications are refused', () async {
    await queue.enqueue(_job);
    await pumpEventQueue();
    expect(calls.single.method, 'enqueue');
    final Map<Object?, Object?> sent =
        calls.single.arguments as Map<Object?, Object?>;
    expect(jsonDecode(sent['job']! as String), _job.toJson());
    expect(notificationRequests, 1);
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

  test('cancel names the job', () async {
    await queue.cancel('7');
    expect(calls.single.method, 'cancel');
    expect(calls.single.arguments, <String, Object?>{'id': '7'});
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

  test('unfinished jobs are handed out once, when nothing runs', () async {
    store.jobs = <DownloadJob>[_job];
    running = true;
    expect(await queue.takeInterrupted(), isEmpty);
    expect(store.jobs, hasLength(1));
    running = false;
    expect((await queue.takeInterrupted()).single.id, '1');
    expect(await queue.takeInterrupted(), isEmpty);
  });
}
