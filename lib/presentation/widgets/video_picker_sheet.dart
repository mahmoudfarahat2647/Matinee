import 'package:flutter/material.dart';

import 'package:downloader/domain/download_request.dart';

import 'video_picker_tile.dart';

/// Bottom sheet that lists offered direct video links for download.
class VideoPickerSheet extends StatefulWidget {
  /// Creates the sheet.
  const VideoPickerSheet({
    super.key,
    required this.allVideos,
    required this.latest,
    required this.changes,
    required this.onShown,
    required this.onDownload,
  });

  /// Returns every video to list.
  final List<DownloadRequest> Function() allVideos;

  /// Returns what is known by now about a listed video.
  final DownloadRequest Function(DownloadRequest video) latest;

  /// Notifies when [latest] or [allVideos] may answer differently.
  final Listenable changes;

  /// Called with the videos that come into the list.
  final ValueChanged<List<DownloadRequest>> onShown;

  /// Called when the user chooses a video.
  final ValueChanged<DownloadRequest> onDownload;

  @override
  State<VideoPickerSheet> createState() => _VideoPickerSheetState();
}

class _VideoPickerSheetState extends State<VideoPickerSheet> {
  late final List<DownloadRequest> _videos;

  @override
  void initState() {
    super.initState();
    _videos = widget.allVideos();
    widget.onShown(_videos);
  }

  /// Whether [req] is a placeholder that has no address to download yet.
  static bool _isResolving(DownloadRequest req) =>
      req.needsResolve || req.kind == VideoKind.blob;

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: DraggableScrollableSheet(
        initialChildSize: 0.5,
        minChildSize: 0.3,
        maxChildSize: 0.9,
        expand: false,
        builder: (BuildContext _, ScrollController scrollCtrl) =>
            ListenableBuilder(
              listenable: widget.changes,
              builder: (BuildContext context, Widget? _) =>
                  _buildContent(context, scrollCtrl),
            ),
      ),
    );
  }

  Widget _buildContent(BuildContext context, ScrollController scrollCtrl) {
    final ThemeData theme = Theme.of(context);
    final List<DownloadRequest> videos = _videos.map(widget.latest).toList();
    // Actionable items first, resolving placeholders last.
    final List<DownloadRequest> ordered = <DownloadRequest>[
      ...videos.where((DownloadRequest req) => !_isResolving(req)),
      ...videos.where(_isResolving),
    ];
    final String headerText;
    if (videos.isNotEmpty && videos.every(_isResolving)) {
      headerText = 'Looking for video…';
    } else {
      headerText = 'Videos found (${videos.length})';
    }

    return Column(
      children: <Widget>[
        // Handle bar
        Padding(
          padding: const EdgeInsets.only(top: 10, bottom: 4),
          child: Container(
            width: 36,
            height: 4,
            decoration: BoxDecoration(
              color: theme.colorScheme.outlineVariant,
              borderRadius: BorderRadius.circular(2),
            ),
          ),
        ),
        // Header row
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 8, 4),
          child: Row(
            children: <Widget>[
              Expanded(
                child: Text(headerText, style: theme.textTheme.titleSmall),
              ),
              IconButton(
                icon: const Icon(Icons.close),
                onPressed: () => Navigator.of(context).pop(),
              ),
            ],
          ),
        ),
        // Candidate list
        Expanded(
          child: ListView.builder(
            controller: scrollCtrl,
            padding: const EdgeInsets.only(bottom: 16),
            itemCount: ordered.length,
            itemBuilder: (BuildContext _, int index) {
              final DownloadRequest req = ordered[index];
              if (_isResolving(req)) {
                return VideoPickerTile(
                  request: req,
                  onDownload: () {},
                  enabled: false,
                  subtitleOverride: 'Resolving stream…',
                );
              }
              return VideoPickerTile(
                request: req,
                onDownload: () => widget.onDownload(req),
              );
            },
          ),
        ),
      ],
    );
  }
}
