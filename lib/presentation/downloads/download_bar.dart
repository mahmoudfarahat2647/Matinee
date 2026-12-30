import 'package:downloader/presentation/widgets/download_progress_bar.dart';
import 'package:flutter/material.dart';

import 'download_controller.dart';

/// Displays the active download tracked by [controller] and forwards cancel.
class DownloadBar extends StatelessWidget {
  /// Creates a download bar fed by [controller].
  const DownloadBar({super.key, required this.controller});

  /// Controller supplying the active snapshot and cancel action.
  final DownloadController controller;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: controller,
      builder: (BuildContext context, Widget? child) => DownloadProgressBar(
        download: controller.current,
        onCancel: controller.cancel,
      ),
    );
  }
}
