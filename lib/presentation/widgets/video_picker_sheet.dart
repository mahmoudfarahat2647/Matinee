import 'package:downloader/domain/download_request.dart';
import 'package:downloader/presentation/widgets/video_picker_tile.dart';
import 'package:flutter/material.dart';

/// Bottom sheet offering the video on screen, or every video of the page.
///
/// Which videos it lists is settled when it opens, so that none moves under the
/// finger; what is known about them keeps up with [changes].
class VideoPickerSheet extends StatefulWidget {
  /// Creates the sheet.
  const VideoPickerSheet({
    super.key,
    required this.onScreen,
    required this.allVideos,
    required this.latest,
    required this.changes,
    required this.onShown,
    required this.onDownload,
  });

  /// The one video to start with, or null to list all at once.
  final DownloadRequest? onScreen;

  /// Returns every video of the page.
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
  late bool _showsAll;
  late List<DownloadRequest> _videos;

  @override
  void initState() {
    super.initState();
    final DownloadRequest? onScreen = widget.onScreen;
    _showsAll = onScreen == null;
    _videos = onScreen == null
        ? widget.allVideos()
        : <DownloadRequest>[onScreen];
    widget.onShown(_videos);
  }

  void _showAll() {
    setState(() {
      _showsAll = true;
      _videos = widget.allVideos();
    });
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
    } else if (_showsAll) {
      headerText = 'Videos found (${videos.length})';
    } else {
      headerText = 'Video on screen';
    }
    final bool offersAll = !_showsAll && widget.allVideos().length > 1;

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
            itemCount: ordered.length + (offersAll ? 1 : 0),
            itemBuilder: (BuildContext _, int index) {
              if (index == ordered.length) {
                return Center(
                  child: TextButton(
                    onPressed: _showAll,
                    child: const Text('All videos on this page'),
                  ),
                );
              }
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
