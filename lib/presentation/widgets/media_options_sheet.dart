import 'package:downloader/domain/media_info.dart';
import 'package:flutter/material.dart';

/// Bottom sheet listing the qualities of the videos behind a link.
class MediaOptionsSheet extends StatelessWidget {
  /// Creates the sheet.
  const MediaOptionsSheet({
    super.key,
    required this.videos,
    required this.onSelected,
  });

  /// Videos to choose from.
  final List<MediaInfo> videos;

  /// Called with the chosen quality of a video.
  final void Function(MediaInfo video, MediaOption option) onSelected;

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * 0.8,
        ),
        child: ListView(
          shrinkWrap: true,
          padding: const EdgeInsets.symmetric(vertical: 12),
          children: <Widget>[
            for (final MediaInfo video in videos) ...<Widget>[
              _VideoHeader(video: video),
              for (final MediaOption option in video.options)
                ListTile(
                  leading: Icon(
                    option.kind == MediaOptionKind.audio
                        ? Icons.audiotrack
                        : Icons.movie_outlined,
                  ),
                  title: Text(_describe(option)),
                  trailing: const Icon(Icons.download),
                  onTap: () => onSelected(video, option),
                ),
            ],
          ],
        ),
      ),
    );
  }

  static String _describe(MediaOption option) => <String>[
    option.label,
    option.container,
    if (option.sizeBytes case final int bytes?) _formatSize(bytes),
  ].join(' · ');

  static String _formatSize(int bytes) {
    const int megabyte = 1024 * 1024;
    const int gigabyte = 1024 * megabyte;
    if (bytes >= gigabyte) {
      return '${(bytes / gigabyte).toStringAsFixed(2)} GB';
    }
    return '${(bytes / megabyte).toStringAsFixed(1)} MB';
  }
}

/// Thumbnail, title and playing time of one video.
class _VideoHeader extends StatelessWidget {
  const _VideoHeader({required this.video});

  final MediaInfo video;

  @override
  Widget build(BuildContext context) {
    final TextTheme texts = Theme.of(context).textTheme;
    final String? thumbnail = video.thumbnailUrl;
    final Duration? duration = video.duration;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
      child: Row(
        children: <Widget>[
          if (thumbnail != null)
            Image.network(
              thumbnail,
              width: 112,
              height: 63,
              fit: BoxFit.cover,
              excludeFromSemantics: true,
              // A missing picture must not hide the qualities.
              errorBuilder: (_, _, _) => const SizedBox.shrink(),
              frameBuilder: (_, Widget child, _, _) => Padding(
                padding: const EdgeInsetsDirectional.only(end: 12),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(8),
                  child: child,
                ),
              ),
            ),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  video.title,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: texts.titleSmall,
                ),
                if (duration != null)
                  Text(_formatDuration(duration), style: texts.bodySmall),
              ],
            ),
          ),
        ],
      ),
    );
  }

  static String _formatDuration(Duration duration) {
    String two(int value) => value.toString().padLeft(2, '0');
    final String seconds = two(duration.inSeconds % 60);
    final int minutes = duration.inMinutes % 60;
    return duration.inHours > 0
        ? '${duration.inHours}:${two(minutes)}:$seconds'
        : '$minutes:$seconds';
  }
}
