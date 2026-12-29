import 'dart:async';

import 'package:downloader/infrastructure/ytdlp_process.dart';

/// Scripted yt-dlp: records command lines and answers with [onRun].
class FakeYtDlpProcess implements YtDlpProcess {
  final List<List<String>> commands = <List<String>>[];
  int cancels = 0;

  /// Produces the answer to a run; may emit lines first.
  FutureOr<YtDlpResult> Function(
    List<String> args,
    void Function(String line) emit,
  ) onRun = (_, _) => ok('');

  static YtDlpResult ok(String stdout) =>
      YtDlpResult(exitCode: 0, stdout: stdout, stderr: '');

  static YtDlpResult failed(String stderr) =>
      YtDlpResult(exitCode: 1, stdout: '', stderr: stderr);

  @override
  Future<YtDlpResult> run(
    List<String> args, {
    void Function(String line)? onLine,
  }) async {
    commands.add(args);
    return onRun(args, onLine ?? (_) {});
  }

  @override
  Future<void> cancel() async => cancels++;

  @override
  Future<String> version() async => '2026.12.12';

  @override
  Future<void> install(
    String path, {
    required String sha256,
    required String version,
  }) => throw UnimplementedError();
}
