import 'dart:math';

import 'package:flutter/services.dart';

/// Outcome of one yt-dlp run.
class YtDlpResult {
  /// Creates a result.
  const YtDlpResult({
    required this.exitCode,
    required this.stdout,
    required this.stderr,
  });

  /// Process exit code; 0 means success.
  final int exitCode;

  /// Everything printed to standard output.
  final String stdout;

  /// Everything printed to standard error.
  final String stderr;
}

/// Runs and maintains the yt-dlp copy on this device.
abstract class YtDlpProcess {
  /// Runs yt-dlp with [args], reporting output lines to [onLine] as they come.
  ///
  /// Failures are reported through the result, never thrown.
  Future<YtDlpResult> run(
    List<String> args, {
    void Function(String line)? onLine,
  });

  /// Stops the runs this object started.
  Future<void> cancel();

  /// Returns the output of `yt-dlp --version`; throws when it cannot run.
  Future<String> version();

  /// Replaces yt-dlp with the file at [path] after checking its [sha256].
  Future<void> install(
    String path, {
    required String sha256,
    required String version,
  });
}

/// [YtDlpProcess] over the Android side of the app.
class ChannelYtDlpProcess implements YtDlpProcess {
  /// Creates a process runner; several can be used side by side.
  ChannelYtDlpProcess() {
    _channel.setMethodCallHandler(_onNativeCall);
  }

  static const MethodChannel _channel =
      MethodChannel('com.example.downloader/ytdlp');

  /// Keeps ids apart from those of the app's other Flutter engine.
  static final String _idPrefix =
      '${DateTime.now().microsecondsSinceEpoch}-${Random().nextInt(1 << 32)}';
  static int _nextId = 0;

  /// Line callbacks of every active run, by run id.
  static final Map<String, void Function(String)> _lineCallbacks =
      <String, void Function(String)>{};

  final Set<String> _activeIds = <String>{};

  static Future<void> _onNativeCall(MethodCall call) async {
    if (call.method != 'onLine') return;
    final Map<Object?, Object?> args = call.arguments as Map<Object?, Object?>;
    _lineCallbacks[args['id']]?.call(args['line'] as String? ?? '');
  }

  @override
  Future<YtDlpResult> run(
    List<String> args, {
    void Function(String line)? onLine,
  }) async {
    final String id = '$_idPrefix-${_nextId++}';
    _activeIds.add(id);
    if (onLine != null) _lineCallbacks[id] = onLine;
    try {
      final Map<String, Object?>? reply =
          await _channel.invokeMapMethod<String, Object?>(
        'run',
        <String, Object?>{
          'id': id,
          'args': args,
          'streamLines': onLine != null,
        },
      );
      return YtDlpResult(
        exitCode: reply?['exitCode'] as int? ?? 1,
        stdout: reply?['stdout'] as String? ?? '',
        stderr: reply?['stderr'] as String? ?? '',
      );
    } on PlatformException catch (e) {
      return YtDlpResult(exitCode: 1, stdout: '', stderr: e.message ?? e.code);
    } on MissingPluginException catch (e) {
      return YtDlpResult(exitCode: 1, stdout: '', stderr: e.message ?? '');
    } finally {
      _activeIds.remove(id);
      _lineCallbacks.remove(id);
    }
  }

  @override
  Future<void> cancel() async {
    for (final String id in _activeIds.toList()) {
      await _channel.invokeMethod<void>('cancel', <String, Object?>{'id': id});
    }
  }

  @override
  Future<String> version() async {
    final YtDlpResult result =
        await run(<String>['--ignore-config', '--version']);
    final String version = result.stdout.trim();
    if (result.exitCode != 0 || version.isEmpty) {
      throw StateError('yt-dlp did not start: ${result.stderr}');
    }
    return version;
  }

  @override
  Future<void> install(
    String path, {
    required String sha256,
    required String version,
  }) => _channel.invokeMethod<void>('install', <String, Object?>{
    'path': path,
    'sha256': sha256,
    'version': version,
  });
}
