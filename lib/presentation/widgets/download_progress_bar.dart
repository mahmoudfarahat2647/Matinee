import 'package:downloader/domain/download_snapshot.dart';
import 'package:flutter/material.dart';

/// Thin bottom progress bar for the running download.
///
/// Returns a [SizedBox.shrink] when [download] is null.
class DownloadProgressBar extends StatelessWidget {
  /// Creates a download progress bar.
  const DownloadProgressBar({
    super.key,
    required this.download,
    required this.onCancel,
  });

  /// The running download, if any.
  final DownloadSnapshot? download;

  /// Called when the cancel button is pressed.
  final VoidCallback onCancel;

  @override
  Widget build(BuildContext context) {
    final DownloadSnapshot? download = this.download;
    if (download == null) {
      return const SizedBox.shrink();
    }
    final double progress = download.progress ?? 0;
    final String status = switch (download.phase) {
      DownloadPhase.merging => 'Merging…',
      DownloadPhase.saving => 'Saving…',
      _ => '${(progress * 100).toStringAsFixed(0)}%',
    };
    final ColorScheme colors = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 8, 8, 10),
      decoration: BoxDecoration(
        color: colors.surfaceContainer,
        border: Border(top: BorderSide(color: colors.outlineVariant)),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  download.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              Text(
                download.waiting == 0
                    ? status
                    : '$status · ${download.waiting} waiting',
              ),
              // Copying to Downloads cannot be interrupted.
              if (download.phase != DownloadPhase.saving)
                IconButton(
                  icon: const Icon(Icons.cancel),
                  tooltip: 'Cancel download',
                  onPressed: onCancel,
                ),
            ],
          ),
          LinearProgressIndicator(
            value: download.phase == DownloadPhase.downloading
                ? progress
                : null,
          ),
        ],
      ),
    );
  }
}
