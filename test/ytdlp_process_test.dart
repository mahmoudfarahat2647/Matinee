import 'dart:async';

import 'package:downloader/infrastructure/ytdlp_process.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const MethodChannel channel = MethodChannel('com.example.downloader/ytdlp');
  final TestDefaultBinaryMessenger messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late List<MethodCall> calls;

  void answer(Future<Object?>? Function(MethodCall call) handler) {
    messenger.setMockMethodCallHandler(channel, (MethodCall call) {
      calls.add(call);
      return handler(call);
    });
  }

  /// Delivers a line the way the native side does.
  Future<void> sendLine(Object? id, String line) =>
      messenger.handlePlatformMessage(
        channel.name,
        const StandardMethodCodec().encodeMethodCall(
          MethodCall('onLine', <String, Object?>{'id': id, 'line': line}),
        ),
        (_) {},
      );

  Object? idOf(MethodCall call) => (call.arguments as Map<Object?, Object?>)['id'];

  setUp(() => calls = <MethodCall>[]);
  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  test('run returns exit code, output and errors', () async {
    answer((_) async => <String, Object?>{
      'exitCode': 3,
      'stdout': 'out',
      'stderr': 'err',
    });

    final YtDlpResult result = await ChannelYtDlpProcess().run(<String>['-J']);

    expect(result.exitCode, 3);
    expect(result.stdout, 'out');
    expect(result.stderr, 'err');
    final Map<Object?, Object?> sent =
        calls.single.arguments as Map<Object?, Object?>;
    expect(sent['args'], <String>['-J']);
    expect(sent['streamLines'], isFalse);
  });

  test('lines reach only the run that produced them', () async {
    final Completer<Object?> gate = Completer<Object?>();
    answer((_) => gate.future);
    final List<String> first = <String>[];
    final List<String> second = <String>[];
    final Future<YtDlpResult> a =
        ChannelYtDlpProcess().run(<String>['a'], onLine: first.add);
    final Future<YtDlpResult> b =
        ChannelYtDlpProcess().run(<String>['b'], onLine: second.add);
    await pumpEventQueue();

    await sendLine(idOf(calls[1]), 'for b');
    gate.complete(
      <String, Object?>{'exitCode': 0, 'stdout': '', 'stderr': ''},
    );
    await Future.wait(<Future<void>>[a, b]);

    expect(first, isEmpty);
    expect(second, <String>['for b']);
  });

  test('cancel sends the id of its own run', () async {
    final Completer<Object?> gate = Completer<Object?>();
    answer((MethodCall call) => call.method == 'run' ? gate.future : null);
    final ChannelYtDlpProcess mine = ChannelYtDlpProcess();
    final Future<YtDlpResult> other =
        ChannelYtDlpProcess().run(<String>['other']);
    final Future<YtDlpResult> own = mine.run(<String>['own']);
    await pumpEventQueue();

    await mine.cancel();

    final MethodCall cancel = calls.last;
    expect(cancel.method, 'cancel');
    expect(idOf(cancel), idOf(calls[1]));
    expect(calls.where((MethodCall c) => c.method == 'cancel'), hasLength(1));
    gate.complete(
      <String, Object?>{'exitCode': 0, 'stdout': '', 'stderr': ''},
    );
    await Future.wait(<Future<void>>[other, own]);
  });

  test('a channel failure becomes exit code 1 with its message in stderr',
      () async {
    answer((_) async => throw PlatformException(code: 'X', message: 'broken'));

    final YtDlpResult result = await ChannelYtDlpProcess().run(<String>[]);

    expect(result.exitCode, 1);
    expect(result.stderr, 'broken');
  });

  test('version is the trimmed output, and a failed run throws', () async {
    answer((_) async => <String, Object?>{
      'exitCode': 0,
      'stdout': '2026.12.12\n',
      'stderr': '',
    });
    expect(await ChannelYtDlpProcess().version(), '2026.12.12');

    answer((_) async => <String, Object?>{
      'exitCode': 1,
      'stdout': '',
      'stderr': 'no python',
    });
    expect(ChannelYtDlpProcess().version(), throwsStateError);
  });
}
