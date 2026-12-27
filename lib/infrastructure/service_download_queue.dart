import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:permission_handler/permission_handler.dart';

import 'package:downloader/domain/download_job.dart';
import 'package:downloader/domain/download_snapshot.dart';
import 'package:downloader/domain/i_download_queue.dart';
import 'media_store_gateway.dart';

/// Hands downloads to the Android service, which outlives the app's screen.
class ServiceDownloadQueue implements IDownloadQueue {
  /// Creates a queue reading interrupted jobs from [_pending].
  ServiceDownloadQueue(
    this._pending, {
    Future<bool> Function()? ensureStorage,
    Future<void> Function()? askNotifications,
  }) : _ensureStorage = ensureStorage ?? MediaStoreGateway.ensurePermission,
       _askNotifications = askNotifications ?? _requestNotifications;

  static const MethodChannel _channel =
      MethodChannel('com.example.downloader/downloads');
  static const EventChannel _events =
      EventChannel('com.example.downloader/download_events');

  final IPendingJobStore _pending;
  final Future<bool> Function() _ensureStorage;
  final Future<void> Function() _askNotifications;

  @override
  late final Stream<DownloadSnapshot> snapshots = _events
      .receiveBroadcastStream()
      .map(
        (Object? event) => DownloadSnapshot.fromJson(
          jsonDecode(event! as String) as Map<String, dynamic>,
        ),
      );

  @override
  Future<void> enqueue(DownloadJob job) async {
    // Asked here because the service has no screen to ask on.
    if (!await _ensureStorage()) {
      throw StateError('Storage permission denied');
    }
    await _channel.invokeMethod<void>('enqueue', <String, Object?>{
      'job': jsonEncode(job.toJson()),
    });
    // Downloads run with or without a visible notification.
    unawaited(_askNotifications().catchError((_) {}));
  }

  @override
  Future<void> cancel(String jobId) =>
      _channel.invokeMethod<void>('cancel', <String, Object?>{'id': jobId});

  @override
  Future<List<DownloadJob>> takeInterrupted() async {
    // While the service lives, the stored jobs are the ones it is running.
    if (await _channel.invokeMethod<bool>('isRunning') ?? false) {
      return <DownloadJob>[];
    }
    final List<DownloadJob> jobs = await _pending.load();
    if (jobs.isNotEmpty) await _pending.save(<DownloadJob>[]);
    return jobs;
  }

  static Future<void> _requestNotifications() async {
    if (await Permission.notification.isDenied) {
      await Permission.notification.request();
    }
  }
}
