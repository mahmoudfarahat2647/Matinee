import 'dart:io';

import 'package:downloader/domain/download_record.dart';
import 'package:downloader/domain/download_snapshot.dart';
import 'package:downloader/domain/link_failure_display.dart';
import 'package:downloader/domain/saved_video_format.dart';
import 'package:downloader/presentation/theme/matinee_theme.dart';
import 'package:flutter/material.dart';

/// Android's name for the font of the phone.
const String _phoneFont = 'sans-serif';

/// Keeps text on a bright picture readable without darkening the picture.
const List<Shadow> _pictureTextShadow = <Shadow>[
  Shadow(color: Color(0xCC1B1719), blurRadius: 6),
];

/// Displays a video title, with the phone font and RTL for an Arabic one.
///
/// The bundled `Barlow` and `BarlowCondensed` fonts contain no Arabic glyphs.
class VideoTitleText extends StatelessWidget {
  /// Creates a title text widget.
  const VideoTitleText(
    this.text, {
    super.key,
    this.style,
    this.maxLines = 2,
    this.overflow = TextOverflow.ellipsis,
  });

  /// Title text to render.
  final String text;

  /// Style of the text; an Arabic title changes its font.
  final TextStyle? style;

  /// Maximum number of lines before ellipsizing.
  final int maxLines;

  /// Overflow behavior when [text] exceeds [maxLines].
  final TextOverflow overflow;

  @override
  Widget build(BuildContext context) {
    final bool isArabic = SavedVideoFormat.isRightToLeft(text);
    return Text(
      text,
      maxLines: maxLines,
      overflow: overflow,
      textDirection: isArabic ? TextDirection.rtl : TextDirection.ltr,
      textAlign: isArabic ? TextAlign.right : TextAlign.left,
      style: isArabic
          // Naming no font would take the bundled one from the theme, and
          // space between the letters would take Arabic words apart.
          ? (style ?? const TextStyle()).copyWith(
              fontFamily: _phoneFont,
              letterSpacing: 0,
            )
          : style,
    );
  }
}

/// Card shown on the Videos tab for the active download.
///
/// Pause arrives in 1.3; only Cancel is offered here, and it is hidden while
/// Android copies the finished file into Downloads.
class ActiveDownloadCard extends StatelessWidget {
  /// Creates an active download card.
  const ActiveDownloadCard({
    super.key,
    required this.name,
    required this.phase,
    required this.onCancel,
    this.progress,
  });

  /// Display title of the running download.
  final String name;

  /// Current download stage.
  final DownloadPhase phase;

  /// Downloaded fraction (0–1) while downloading, if known.
  final double? progress;

  /// Called when the user taps Cancel.
  final VoidCallback onCancel;

  @override
  Widget build(BuildContext context) {
    final ColorScheme colors = Theme.of(context).colorScheme;
    final TextTheme texts = Theme.of(context).textTheme;
    final double fraction = (progress ?? 0).clamp(0.0, 1.0);
    final String status = switch (phase) {
      DownloadPhase.merging => 'Putting it together…',
      DownloadPhase.saving => 'Saving to your phone…',
      _ => '${(fraction * 100).toStringAsFixed(0)}%',
    };
    return Container(
      decoration: BoxDecoration(
        color: colors.surfaceContainer,
        borderRadius: BorderRadius.circular(MatineeTheme.cardRadius),
        border: Border.all(color: colors.outlineVariant),
      ),
      padding: const EdgeInsets.fromLTRB(16, 12, 8, 14),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Row(
            children: <Widget>[
              Icon(
                Icons.downloading_rounded,
                color: colors.primary,
                size: 22,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: <Widget>[
                    VideoTitleText(
                      name,
                      maxLines: 1,
                      style: texts.titleSmall?.copyWith(
                        color: colors.onSurface,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      status,
                      style: texts.bodySmall?.copyWith(
                        color: colors.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
              // Copying to Downloads cannot be interrupted.
              if (phase != DownloadPhase.saving)
                IconButton(
                  icon: const Icon(Icons.close_rounded),
                  tooltip: 'Cancel download',
                  color: colors.onSurfaceVariant,
                  onPressed: onCancel,
                )
              else
                const SizedBox(width: 8),
            ],
          ),
          const SizedBox(height: 10),
          Padding(
            padding: const EdgeInsets.only(right: 8),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(4),
              child: LinearProgressIndicator(
                minHeight: 4,
                value: phase == DownloadPhase.downloading ? fraction : null,
                backgroundColor: colors.outlineVariant,
                color: colors.primary,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Single collapsible line summarizing waiting downloads with Cancel per item.
class WaitingDownloadsSection extends StatelessWidget {
  /// Creates the waiting downloads section.
  const WaitingDownloadsSection({
    super.key,
    required this.records,
    required this.fallbackCount,
    required this.expanded,
    required this.onToggle,
    required this.onCancel,
  });

  /// Waiting rows loaded from the store.
  final List<DownloadRecord> records;

  /// Count reported by the active snapshot if rows are still loading.
  final int fallbackCount;

  /// Whether the list of waiting rows is open.
  final bool expanded;

  /// Called when the header row is tapped.
  final VoidCallback onToggle;

  /// Called when Cancel is tapped on a waiting row.
  final ValueChanged<String> onCancel;

  @override
  Widget build(BuildContext context) {
    final int count = records.isNotEmpty ? records.length : fallbackCount;
    if (count <= 0) return const SizedBox.shrink();
    final ColorScheme colors = Theme.of(context).colorScheme;
    final TextTheme texts = Theme.of(context).textTheme;
    return Container(
      decoration: BoxDecoration(
        color: colors.surfaceContainer,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: colors.outlineVariant),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          InkWell(
            borderRadius: BorderRadius.circular(16),
            onTap: records.isEmpty ? null : onToggle,
            child: ConstrainedBox(
              constraints: const BoxConstraints(
                minHeight: MatineeTheme.minTapTarget,
              ),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 8,
                ),
                child: Row(
                  children: <Widget>[
                    Icon(
                      Icons.schedule_rounded,
                      size: 18,
                      color: colors.onSurfaceVariant,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        '$count more waiting',
                        style: texts.labelLarge?.copyWith(
                          color: colors.onSurfaceVariant,
                        ),
                      ),
                    ),
                    if (records.isNotEmpty)
                      Icon(
                        expanded
                            ? Icons.expand_less_rounded
                            : Icons.expand_more_rounded,
                        color: colors.onSurfaceVariant,
                      ),
                  ],
                ),
              ),
            ),
          ),
          if (expanded && records.isNotEmpty)
            for (final DownloadRecord record in records)
              Padding(
                padding: const EdgeInsets.fromLTRB(14, 0, 4, 4),
                child: Row(
                  children: <Widget>[
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: <Widget>[
                          VideoTitleText(
                            record.title,
                            maxLines: 1,
                            style: texts.bodyMedium?.copyWith(
                              color: colors.onSurface,
                            ),
                          ),
                          Text(
                            'Waiting for its turn.',
                            style: texts.bodySmall?.copyWith(
                              color: colors.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ),
                    ),
                    IconButton(
                      icon: const Icon(Icons.close_rounded, size: 20),
                      tooltip: 'Cancel download',
                      color: colors.onSurfaceVariant,
                      onPressed: () => onCancel(record.id),
                    ),
                  ],
                ),
              ),
        ],
      ),
    );
  }
}

/// Card shown on Home while a shared or pasted link is being read.
class ReadingLinkCard extends StatelessWidget {
  /// Creates a reading-link card for [url].
  const ReadingLinkCard({
    super.key,
    required this.url,
    required this.onCancel,
  });

  /// Address of the link being read.
  final String url;

  /// Called when the user taps Cancel.
  final VoidCallback onCancel;

  @override
  Widget build(BuildContext context) {
    final ColorScheme colors = Theme.of(context).colorScheme;
    final TextTheme texts = Theme.of(context).textTheme;
    return Container(
      decoration: BoxDecoration(
        color: colors.surfaceContainer,
        borderRadius: BorderRadius.circular(MatineeTheme.cardRadius),
        border: Border.all(color: colors.outlineVariant),
      ),
      padding: const EdgeInsets.fromLTRB(16, 12, 8, 14),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Row(
            children: <Widget>[
              Icon(Icons.link_rounded, color: colors.primary, size: 22),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: <Widget>[
                    Text(
                      url,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: texts.titleSmall?.copyWith(
                        color: colors.onSurface,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      'Reading the link…',
                      style: texts.bodySmall?.copyWith(
                        color: colors.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
              IconButton(
                icon: const Icon(Icons.close_rounded),
                tooltip: 'Cancel',
                color: colors.onSurfaceVariant,
                onPressed: onCancel,
              ),
            ],
          ),
          const SizedBox(height: 10),
          Padding(
            padding: const EdgeInsets.only(right: 8),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(4),
              child: LinearProgressIndicator(
                minHeight: 4,
                backgroundColor: colors.outlineVariant,
                color: colors.primary,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Card shown on Home for a failed link or a failed download.
///
/// Displays the link or video title without an image, the approved reason
/// sentence, its matching action button (when any), and a remove `✕` button.
class FailedCard extends StatelessWidget {
  /// Creates a failed card for [record].
  const FailedCard({
    super.key,
    required this.record,
    required this.onAction,
    required this.onRemove,
    this.statusMessage,
    this.isBusy = false,
  });

  /// Failed link (`job == null`) or failed download row.
  final DownloadRecord record;

  /// Called when the user taps the card's primary action button.
  final ValueChanged<FailureCardButton> onAction;

  /// Called when the user taps the `✕` remove button.
  final VoidCallback onRemove;

  /// Optional status text shown while updating the video engine or after it.
  final String? statusMessage;

  /// Whether an engine update is actively running or waiting for a download.
  final bool isBusy;

  @override
  Widget build(BuildContext context) {
    final ColorScheme colors = Theme.of(context).colorScheme;
    final TextTheme texts = Theme.of(context).textTheme;
    final FailureCardDisplay display = FailureCardDisplay.forRecord(record);
    final String? label = display.buttonLabel;
    final bool isLink = record.job == null;
    final String subtitle = statusMessage ?? display.message;

    return Container(
      decoration: BoxDecoration(
        color: colors.surfaceContainer,
        borderRadius: BorderRadius.circular(MatineeTheme.cardRadius),
        border: Border.all(color: colors.outlineVariant),
      ),
      padding: const EdgeInsets.fromLTRB(16, 12, 8, 12),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: isBusy
                    ? SizedBox.square(
                        dimension: 20,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: colors.primary,
                        ),
                      )
                    : Icon(
                        Icons.error_outline_rounded,
                        color: colors.error,
                        size: 22,
                      ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: <Widget>[
                    isLink
                        ? Text(
                            record.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: texts.titleSmall?.copyWith(
                              color: colors.onSurface,
                            ),
                          )
                        : VideoTitleText(
                            record.title,
                            maxLines: 1,
                            style: texts.titleSmall?.copyWith(
                              color: colors.onSurface,
                            ),
                          ),
                    const SizedBox(height: 2),
                    Text(
                      subtitle,
                      style: texts.bodySmall?.copyWith(
                        color: colors.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
              IconButton(
                icon: const Icon(Icons.close_rounded),
                tooltip: 'Remove',
                color: colors.onSurfaceVariant,
                onPressed: onRemove,
              ),
            ],
          ),
          if (label != null && !isBusy) ...<Widget>[
            const SizedBox(height: 8),
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: FilledButton.tonal(
                style: FilledButton.styleFrom(
                  minimumSize: const Size(76, MatineeTheme.minTapTarget),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 8,
                  ),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(14),
                  ),
                ),
                onPressed: () => onAction(display.button),
                child: Text(label),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// Large picture card for the newest saved video, with Play, Share, and More.
class LatestVideoCard extends StatelessWidget {
  /// Creates the hero card for [record].
  const LatestVideoCard({
    super.key,
    required this.record,
    required this.isJustSaved,
    required this.onPlay,
    this.onShare,
    this.onMore,
  });

  /// Newest saved video record.
  final DownloadRecord record;

  /// Whether this video finished during the current app session.
  final bool isJustSaved;

  /// Called when the card or Play button is tapped.
  final VoidCallback onPlay;

  /// Called when Share is tapped.
  final VoidCallback? onShare;

  /// Called when More is tapped.
  final VoidCallback? onMore;

  @override
  Widget build(BuildContext context) {
    final ColorScheme colors = Theme.of(context).colorScheme;
    final String? meta = SavedVideoFormat.formatMetadata(record);
    return Material(
      color: colors.surfaceContainer,
      borderRadius: BorderRadius.circular(MatineeTheme.cardRadius),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onPlay,
        child: LayoutBuilder(
          builder: (BuildContext context, BoxConstraints constraints) => Stack(
            children: <Widget>[
              Positioned.fill(
                child: _ThumbnailBackground(record: record, iconSize: 48),
              ),
              const Positioned.fill(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      stops: <double>[0.0, 0.42, 1.0],
                      colors: <Color>[
                        Color(0x401B1719),
                        Color(0x101B1719),
                        Color(0xE61B1719),
                      ],
                    ),
                  ),
                ),
              ),
              // A large font makes the card taller than the picture's shape.
              ConstrainedBox(
                constraints: BoxConstraints(
                  minWidth: constraints.maxWidth,
                  minHeight: constraints.maxWidth * 10 / 16,
                ),
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(14, 12, 14, 14),
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Padding(
                        padding: const EdgeInsets.only(bottom: 8),
                        child: _OverlayPill(
                          label: isJustSaved ? 'Just saved' : 'Latest',
                        ),
                      ),
                      _buildDetails(context, meta),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildDetails(BuildContext context, String? meta) {
    final TextTheme texts = Theme.of(context).textTheme;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        if (meta != null) ...<Widget>[
          Text(
            meta,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: texts.labelMedium?.copyWith(
              color: const Color(0xFFE8DCDA),
              shadows: _pictureTextShadow,
            ),
          ),
          const SizedBox(height: 4),
        ],
        VideoTitleText(
          record.title,
          maxLines: 2,
          style: texts.titleLarge?.copyWith(
            fontSize: 22,
            height: 1.15,
            color: const Color(0xFFFBF3F1),
            shadows: _pictureTextShadow,
          ),
        ),
        const SizedBox(height: 10),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: <Widget>[
            FilledButton.icon(
              style: FilledButton.styleFrom(
                minimumSize: const Size(88, MatineeTheme.minTapTarget),
                padding: const EdgeInsets.symmetric(
                  horizontal: 18,
                  vertical: 10,
                ),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(14),
                ),
              ),
              onPressed: onPlay,
              icon: const Icon(Icons.play_arrow_rounded, size: 22),
              label: const Text('Play'),
            ),
            if (onShare != null)
              _HeroIconButton(
                icon: Icons.share_rounded,
                tooltip: 'Share',
                onPressed: onShare!,
              ),
            if (onMore != null)
              _HeroIconButton(
                icon: Icons.more_horiz_rounded,
                tooltip: 'More',
                onPressed: onMore!,
              ),
          ],
        ),
      ],
    );
  }
}

class _HeroIconButton extends StatelessWidget {
  const _HeroIconButton({
    required this.icon,
    required this.tooltip,
    required this.onPressed,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: const Color(0xB31B1719),
      borderRadius: BorderRadius.circular(14),
      clipBehavior: Clip.antiAlias,
      child: IconButton(
        icon: Icon(icon, size: 22),
        color: const Color(0xFFFBF3F1),
        tooltip: tooltip,
        constraints: const BoxConstraints(
          minWidth: MatineeTheme.minTapTarget,
          minHeight: MatineeTheme.minTapTarget,
        ),
        onPressed: onPressed,
      ),
    );
  }
}

/// Luminance-weighted greyscale matrix used when a saved file is missing.
const List<double> _greyscaleMatrix = <double>[
  0.2126, 0.7152, 0.0722, 0, 0, //
  0.2126, 0.7152, 0.0722, 0, 0, //
  0.2126, 0.7152, 0.0722, 0, 0, //
  0, 0, 0, 1, 0, //
];

/// Compact wall card for older saved videos in the two-column grid.
class SavedVideoTile extends StatelessWidget {
  /// Creates a wall tile for [record].
  const SavedVideoTile({
    super.key,
    required this.record,
    required this.onPlay,
    this.isMissing = false,
    this.onMore,
    this.onMissingTap,
  });

  /// Saved video record.
  final DownloadRecord record;

  /// Called when the tile is tapped.
  final VoidCallback onPlay;

  /// Whether the file was removed outside the app.
  final bool isMissing;

  /// Called when the dots menu button is tapped.
  final VoidCallback? onMore;

  /// Called when a missing tile is tapped.
  final VoidCallback? onMissingTap;

  @override
  Widget build(BuildContext context) {
    final ColorScheme colors = Theme.of(context).colorScheme;
    final TextTheme texts = Theme.of(context).textTheme;
    final String? duration = SavedVideoFormat.formatDuration(record.durationMs);
    final String? quality = SavedVideoFormat.qualityName(record);
    final Widget background = _ThumbnailBackground(
      record: record,
      iconSize: 34,
    );
    return Material(
      color: colors.surfaceContainer,
      borderRadius: BorderRadius.circular(MatineeTheme.cardRadius),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: isMissing ? (onMissingTap ?? onPlay) : onPlay,
        child: Stack(
          fit: StackFit.expand,
          children: <Widget>[
            if (isMissing)
              ColorFiltered(
                colorFilter: const ColorFilter.matrix(_greyscaleMatrix),
                child: background,
              )
            else
              background,
            DecoratedBox(
              decoration: BoxDecoration(
                color: isMissing ? const Color(0x731B1719) : null,
                gradient: const LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  stops: <double>[0.0, 0.45, 1.0],
                  colors: <Color>[
                    Color(0x001B1719),
                    Color(0x181B1719),
                    Color(0xE61B1719),
                  ],
                ),
              ),
            ),
            if (isMissing)
              const Positioned(
                top: 8,
                left: 8,
                right: 8,
                child: Align(
                  alignment: Alignment.topLeft,
                  child: _OverlayPill(label: 'File missing'),
                ),
              )
            else
              Positioned(
                top: 4,
                left: 8,
                right: 2,
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Expanded(
                      child: Padding(
                        padding: const EdgeInsets.only(top: 4),
                        child: Wrap(
                          spacing: 4,
                          runSpacing: 4,
                          children: <Widget>[
                            if (quality != null) _OverlayPill(label: quality),
                            if (duration != null) _OverlayPill(label: duration),
                          ],
                        ),
                      ),
                    ),
                    if (onMore != null)
                      Material(
                        color: Colors.transparent,
                        child: IconButton(
                          icon: const Icon(Icons.more_vert_rounded, size: 20),
                          color: const Color(0xFFFBF3F1),
                          tooltip: 'More',
                          constraints: const BoxConstraints(
                            minWidth: MatineeTheme.minTapTarget,
                            minHeight: MatineeTheme.minTapTarget,
                          ),
                          padding: EdgeInsets.zero,
                          style: IconButton.styleFrom(
                            backgroundColor: const Color(0x661B1719),
                            minimumSize: const Size(
                              MatineeTheme.minTapTarget,
                              MatineeTheme.minTapTarget,
                            ),
                          ),
                          onPressed: onMore,
                        ),
                      ),
                  ],
                ),
              ),
            Positioned(
              left: 10,
              right: 10,
              bottom: 10,
              child: VideoTitleText(
                record.title,
                maxLines: 2,
                style: texts.titleSmall?.copyWith(
                  fontSize: 14,
                  height: 1.2,
                  color: isMissing
                      ? const Color(0xFFD6CCCC)
                      : const Color(0xFFFBF3F1),
                  shadows: _pictureTextShadow,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _OverlayPill extends StatelessWidget {
  const _OverlayPill({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    final TextTheme texts = Theme.of(context).textTheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
      decoration: BoxDecoration(
        color: const Color(0xB31B1719),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Text(
        label,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: texts.labelSmall?.copyWith(
          color: const Color(0xFFFBF3F1),
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }
}

class _ThumbnailBackground extends StatelessWidget {
  const _ThumbnailBackground({
    required this.record,
    required this.iconSize,
  });

  final DownloadRecord record;
  final double iconSize;

  @override
  Widget build(BuildContext context) {
    final String? path = record.thumbnailPath;
    if (path != null && path.isNotEmpty) {
      return Image.file(
        File(path),
        fit: BoxFit.cover,
        errorBuilder: (BuildContext _, Object _, StackTrace? _) =>
            _PlaceholderFill(record: record, iconSize: iconSize),
      );
    }
    return _PlaceholderFill(record: record, iconSize: iconSize);
  }
}

class _PlaceholderFill extends StatelessWidget {
  const _PlaceholderFill({
    required this.record,
    required this.iconSize,
  });

  final DownloadRecord record;
  final double iconSize;

  @override
  Widget build(BuildContext context) {
    final ColorScheme colors = Theme.of(context).colorScheme;
    final bool audio = SavedVideoFormat.isAudio(record);
    return DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: <Color>[
            colors.primary.withValues(alpha: 0.28),
            const Color(0xFF2B2427),
          ],
        ),
      ),
      child: Center(
        child: Icon(
          audio ? Icons.music_note_rounded : Icons.movie_outlined,
          size: iconSize,
          color: const Color(0xCCFBF3F1),
        ),
      ),
    );
  }
}
