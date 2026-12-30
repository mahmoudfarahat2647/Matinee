import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:permission_handler/permission_handler.dart';

import 'package:downloader/domain/download_job.dart';
import 'package:downloader/domain/download_record.dart';
import 'package:downloader/domain/download_snapshot.dart';
import 'package:downloader/domain/i_download_queue.dart';
import 'package:downloader/domain/i_download_store.dart';
import 'media_store_gateway.dart';

/// Hands downloads to the Android service, which outlives the app's screen.
class ServiceDownloadQueue implements IDownloadQueue {
  /// Creates a queue backed by [_store].
  ServiceDownloadQueue(
    this._store, {
    Future<bool> Function()? ensureStorage,
    Future<void> Function()? askNotifications,
  }) : _ensureStorage = ensureStorage ?? MediaStoreGateway.ensurePermission,
       _askNotifications = askNotifications ?? _requestNotifications;

  static const MethodChannel _channel =
      MethodChannel('com.example.downloader/downloads');
  static const EventChannel _events =
      EventChannel('com.example.downloader/download_events');

  final IDownloadStore _store;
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
  Future<void> cancel(String jobId) async {
    // While the service runs, only it changes unfinished rows.
    if (await _channel.invokeMethod<bool>('isRunning') ?? false) {
      await _channel.invokeMethod<void>('cancel', <String, Object?>{
        'id': jobId,
      });
      return;
    }
    final bool removedWaiting = await _store.deleteIfState(
      jobId: jobId,
      expectedState: DownloadState.waiting,
    );
    if (!removedWaiting) {
      await _store.deleteIfState(
        jobId: jobId,
        expectedState: DownloadState.running,
      );
    }
  }

  @override
  Future<void> resumeUnfinished() async {
    if (await _channel.invokeMethod<bool>('isRunning') ?? false) return;
    if (!await _store.hasUnfinished()) return;
    await _channel.invokeMethod<void>('resume');
  }

  @override
  Future<List<DownloadRecord>> takeUnseenFailures() =>
      _store.takeUnseenFailures();

  static Future<void> _requestNotifications() async {
    if (await Permission.notification.isDenied) {
      await Permission.notification.request();
    }
  }
}
