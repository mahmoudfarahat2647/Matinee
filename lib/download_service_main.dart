import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import 'package:downloader/domain/download_job.dart';
import 'package:downloader/domain/download_snapshot.dart';
import 'package:downloader/domain/download_video_use_case.dart';
import 'package:downloader/domain/download_worker.dart';
import 'package:downloader/domain/i_storage_gateway.dart';
import 'package:downloader/infrastructure/dio_download_service.dart';
import 'package:downloader/infrastructure/download_files_cleanup.dart';
import 'package:downloader/infrastructure/hls_download_service.dart';
import 'package:downloader/infrastructure/media_store_gateway.dart';
import 'package:downloader/infrastructure/sqflite_download_store.dart';
import 'package:downloader/infrastructure/webview_cookie_bridge.dart';
import 'package:downloader/infrastructure/ytdlp_download_service.dart';
import 'package:downloader/infrastructure/ytdlp_process.dart';

/// Entry point of the engine inside the Android download service.
///
/// It has no screen: `DownloadService.kt` starts it, feeds it jobs, and turns
/// its snapshots into the notification.
@pragma('vm:entry-point')
Future<void> downloadServiceMain() async {
  WidgetsFlutterBinding.ensureInitialized();
  DartPluginRegistrant.ensureInitialized();
  const MethodChannel channel =
      MethodChannel('com.example.downloader/download_worker');

  final MediaStoreGateway storage = MediaStoreGateway();
  final SqfliteDownloadStore store = SqfliteDownloadStore();
  int added = 0;
  final DownloadWorker worker = DownloadWorker(
    direct: DownloadVideoUseCase(
      DioDownloadService(),
      storage,
      hlsDownloader: HlsDownloadService(),
      headerBuilder: WebViewCookieBridge.buildHeaders,
      deleteTemp: (String path) async {
        try {
          await File(path).delete();
        } catch (_) {}
      },
    ),
    media: YtDlpDownloadService(ChannelYtDlpProcess()),
    storage: storage,
    store: store,
    onSnapshot: (DownloadSnapshot snapshot) => unawaited(
      channel.invokeMethod<void>('snapshot', jsonEncode(snapshot.toJson())),
    ),
    isWatched: () async {
      try {
        return await channel.invokeMethod<bool>('isWatched') ?? false;
      } catch (_) {
        return false;
      }
    },
    // The count tells the service whether a newer job is still on its way.
    onIdle: () => unawaited(channel.invokeMethod<void>('idle', added)),
    makeThumbnail: (DownloadJob job, SavedFile saved) => storage.saveThumbnail(
      jobId: job.id,
      savedUri: saved.uri,
      mimeType: saved.mimeType,
      thumbnailUrl: job is MediaDownloadJob ? job.thumbnailUrl : null,
    ),
  );

  channel.setMethodCallHandler((MethodCall call) async {
    switch (call.method) {
      case 'add':
        added++;
        await worker.add(
          DownloadJob.fromJson(
            jsonDecode(call.arguments as String) as Map<String, dynamic>,
          ),
        );
      case 'cancel':
        worker.cancel(call.arguments as String);
    }
  });
  await DownloadFilesCleanup.cleanUpAtStart(store: store);
  final int recovered = await worker.recover();
  added += recovered;
  await channel.invokeMethod<void>('ready', recovered);
}
