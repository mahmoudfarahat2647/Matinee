import 'package:flutter/material.dart';

import 'package:downloader/domain/detect_video_use_case.dart';
import 'package:downloader/domain/i_download_queue.dart';
import 'package:downloader/domain/i_engine_updater.dart';
import 'package:downloader/domain/i_media_extractor.dart';
import 'package:downloader/domain/i_receive_share_gateway.dart';
import 'package:downloader/domain/i_video_detector.dart';
import 'package:downloader/infrastructure/receive_share_gateway.dart';
import 'package:downloader/infrastructure/service_download_queue.dart';
import 'package:downloader/infrastructure/sqflite_download_store.dart';
import 'package:downloader/infrastructure/webview_video_sniffer.dart';
import 'package:downloader/infrastructure/ytdlp_media_extractor.dart';
import 'package:downloader/infrastructure/ytdlp_process.dart';
import 'package:downloader/infrastructure/ytdlp_updater.dart';
import 'package:downloader/presentation/browser_page.dart';

// Compiled into the app because Android starts it by name.
export 'package:downloader/download_service_main.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();

  // Composition root: wire concrete infrastructure to domain use cases.
  final WebViewVideoSniffer sniffer = WebViewVideoSniffer();
  final DetectVideoUseCase detectUseCase = DetectVideoUseCase(sniffer);
  final ReceiveShareGateway receiveShareGateway = ReceiveShareGateway();
  final SqfliteDownloadStore downloadStore = SqfliteDownloadStore();

  runApp(VideoDownloaderApp(
    detector: sniffer,
    detectUseCase: detectUseCase,
    downloadQueue: ServiceDownloadQueue(downloadStore),
    receiveShareGateway: receiveShareGateway,
    engineUpdater: YtDlpUpdater(ChannelYtDlpProcess()),
    mediaExtractor: YtDlpMediaExtractor(
      ChannelYtDlpProcess(),
      store: downloadStore,
    ),
  ));
}

class VideoDownloaderApp extends StatefulWidget {
  const VideoDownloaderApp({
    super.key,
    required this.detector,
    required this.detectUseCase,
    required this.downloadQueue,
    required this.receiveShareGateway,
    this.engineUpdater,
    this.mediaExtractor,
  });

  final IVideoDetector detector;
  final DetectVideoUseCase detectUseCase;
  final IDownloadQueue downloadQueue;
  final IReceiveShareGateway receiveShareGateway;
  final IEngineUpdater? engineUpdater;
  final IMediaExtractor? mediaExtractor;

  @override
  State<VideoDownloaderApp> createState() => _VideoDownloaderAppState();
}

class _VideoDownloaderAppState extends State<VideoDownloaderApp> {
  @override
  void dispose() {
    widget.receiveShareGateway.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Video Downloader',
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(seedColor: Colors.indigo),
        useMaterial3: true,
      ),
      home: BrowserPage(
        detector: widget.detector,
        detectUseCase: widget.detectUseCase,
        downloadQueue: widget.downloadQueue,
        receiveShareGateway: widget.receiveShareGateway,
        engineUpdater: widget.engineUpdater,
        mediaExtractor: widget.mediaExtractor,
      ),
    );
  }
}
