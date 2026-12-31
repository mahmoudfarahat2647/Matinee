import 'package:downloader/domain/media_info.dart';
import 'package:downloader/domain/preferred_quality.dart';
import 'package:downloader/domain/quality_choices.dart';
import 'package:downloader/domain/saved_video_format.dart';
import 'package:downloader/presentation/theme/matinee_theme.dart';
import 'package:downloader/presentation/videos/videos_tab_widgets.dart';
import 'package:flutter/material.dart';

/// Result returned when the user picks a quality for a [MediaInfo].
class QualitySelection {
  /// Creates a selection for [option].
  const QualitySelection({
    required this.option,
    this.savePreferred,
  });

  /// Chosen download option.
  final MediaOption option;

  /// Preferred quality to persist when "Always use what I pick" was turned on,
  /// or null when it was off or the user picked from `All qualities`.
  final PreferredQuality? savePreferred;
}

/// Full-screen quality picker for a shared or pasted video link.
///
/// Shows only the named choices (`Great`, `Good`, `Small`, `Sound`) that the
/// video actually has, along with "Always use what I pick" (always off when the
/// screen opens) and an `All qualities` button that reveals every raw option.
class QualityScreen extends StatefulWidget {
  /// Creates the quality picker for a page video.
  const QualityScreen({
    super.key,
    required this.video,
  }) : _isDirect = false,
       _directTitle = null,
       _directUrl = null,
       _directSizeBytes = null;

  /// Creates the single-choice (`Original`) screen for a direct file link.
  const QualityScreen.direct({
    super.key,
    required String title,
    required String url,
    int? sizeBytes,
  }) : video = null,
       _isDirect = true,
       _directTitle = title,
       _directUrl = url,
       _directSizeBytes = sizeBytes;

  /// Video details when choosing among yt-dlp options.
  final MediaInfo? video;

  final bool _isDirect;
  final String? _directTitle;
  final String? _directUrl;
  final int? _directSizeBytes;

  @override
  State<QualityScreen> createState() => _QualityScreenState();
}

class _QualityScreenState extends State<QualityScreen> {
  /// Always starts off every time the screen opens, even when a preferred
  /// quality is already saved.
  bool _alwaysUse = false;

  /// Whether the full raw list (`All qualities`) is currently displayed.
  bool _showAll = false;

  @override
  Widget build(BuildContext context) {
    if (widget._isDirect) {
      return _buildDirectScreen(context);
    }
    final MediaInfo video = widget.video!;
    final List<QualityChoice> namedChoices = buildQualityChoices(video.options);
    final bool showingAll = _showAll || namedChoices.isEmpty;

    return PopScope(
      canPop: !showingAll || namedChoices.isEmpty,
      onPopInvokedWithResult: (bool didPop, Object? _) {
        if (!didPop && _showAll) {
          setState(() => _showAll = false);
        }
      },
      child: Scaffold(
        appBar: AppBar(
          title: Text(showingAll && namedChoices.isNotEmpty ? 'All qualities' : 'Choose quality'),
          leading: IconButton(
            icon: const Icon(Icons.arrow_back_rounded),
            tooltip: 'Back',
            onPressed: () {
              if (_showAll && namedChoices.isNotEmpty) {
                setState(() => _showAll = false);
              } else {
                Navigator.of(context).pop();
              }
            },
          ),
        ),
        body: SafeArea(
          child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
            children: <Widget>[
              _MediaHeader(video: video),
              const SizedBox(height: 16),
              if (showingAll) ...<Widget>[
                for (final MediaOption option in video.options) ...<Widget>[
                  _RawOptionCard(
                    option: option,
                    onTap: () => Navigator.of(context).pop(
                      QualitySelection(option: option),
                    ),
                  ),
                  const SizedBox(height: 10),
                ],
              ] else ...<Widget>[
                for (final QualityChoice choice in namedChoices) ...<Widget>[
                  _NamedChoiceCard(
                    choice: choice,
                    onTap: () => Navigator.of(context).pop(
                      QualitySelection(
                        option: choice.option,
                        savePreferred: _alwaysUse ? choice.preferred : null,
                      ),
                    ),
                  ),
                  const SizedBox(height: 10),
                ],
                const SizedBox(height: 8),
                _AlwaysUseToggle(
                  value: _alwaysUse,
                  onChanged: (bool value) => setState(() => _alwaysUse = value),
                ),
                const SizedBox(height: 12),
                SizedBox(
                  width: double.infinity,
                  child: TextButton.icon(
                    onPressed: () => setState(() => _showAll = true),
                    icon: const Icon(Icons.tune_rounded),
                    label: const Text('All qualities'),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildDirectScreen(BuildContext context) {
    final ColorScheme colors = Theme.of(context).colorScheme;
    final TextTheme texts = Theme.of(context).textTheme;
    final String title = widget._directTitle ?? 'Video';
    final String? size = SavedVideoFormat.formatFileSize(widget._directSizeBytes);

    return Scaffold(
      appBar: AppBar(
        title: const Text('Choose quality'),
        leading: IconButton(
          icon: const Icon(Icons.arrow_back_rounded),
          tooltip: 'Back',
          onPressed: () => Navigator.of(context).pop(false),
        ),
      ),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
          children: <Widget>[
            Card(
              clipBehavior: Clip.antiAlias,
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    VideoTitleText(
                      title,
                      maxLines: 2,
                      style: texts.titleMedium,
                    ),
                    if (widget._directUrl != null) ...<Widget>[
                      const SizedBox(height: 4),
                      Text(
                        widget._directUrl!,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: texts.bodySmall,
                      ),
                    ],
                  ],
                ),
              ),
            ),
            const SizedBox(height: 16),
            Card(
              clipBehavior: Clip.antiAlias,
              child: InkWell(
                onTap: () => Navigator.of(context).pop(true),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(
                    minHeight: MatineeTheme.minTapTarget,
                  ),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 14,
                    ),
                    child: Row(
                      children: <Widget>[
                        Icon(Icons.movie_outlined, color: colors.primary),
                        const SizedBox(width: 14),
                        Expanded(
                          child: Text(
                            'Original',
                            style: texts.titleMedium,
                          ),
                        ),
                        if (size != null) ...<Widget>[
                          Text(size, style: texts.bodyMedium),
                          const SizedBox(width: 8),
                        ],
                        Icon(
                          Icons.download_rounded,
                          color: colors.primary,
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _MediaHeader extends StatelessWidget {
  const _MediaHeader({required this.video});

  final MediaInfo video;

  @override
  Widget build(BuildContext context) {
    final ColorScheme colors = Theme.of(context).colorScheme;
    final TextTheme texts = Theme.of(context).textTheme;
    final String? thumbnail = video.thumbnailUrl;
    final String? duration = SavedVideoFormat.formatDuration(
      video.duration?.inMilliseconds,
    );

    return Card(
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          if (thumbnail != null)
            ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 200),
              child: AspectRatio(
                aspectRatio: 16 / 9,
                child: Image.network(
                  thumbnail,
                  fit: BoxFit.cover,
                  excludeFromSemantics: true,
                  errorBuilder: (_, _, _) => Container(
                    color: colors.surfaceContainerHighest,
                    child: Icon(
                      Icons.movie_outlined,
                      size: 40,
                      color: colors.onSurfaceVariant,
                    ),
                  ),
                ),
              ),
            ),
          Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                VideoTitleText(
                  video.title,
                  maxLines: 2,
                  style: texts.titleLarge,
                ),
                if (duration != null) ...<Widget>[
                  const SizedBox(height: 4),
                  Text(duration, style: texts.bodySmall),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _NamedChoiceCard extends StatelessWidget {
  const _NamedChoiceCard({
    required this.choice,
    required this.onTap,
  });

  final QualityChoice choice;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final ColorScheme colors = Theme.of(context).colorScheme;
    final TextTheme texts = Theme.of(context).textTheme;
    final String? size = SavedVideoFormat.formatFileSize(choice.option.sizeBytes);
    final IconData icon = choice.preferred == PreferredQuality.sound
        ? Icons.audiotrack_rounded
        : Icons.movie_outlined;

    return Card(
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: ConstrainedBox(
          constraints: const BoxConstraints(
            minHeight: MatineeTheme.minTapTarget,
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
            child: Row(
              children: <Widget>[
                Icon(icon, color: colors.primary),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Text(choice.name, style: texts.titleMedium),
                      const SizedBox(height: 2),
                      Text(choice.description, style: texts.bodySmall),
                    ],
                  ),
                ),
                if (size != null) ...<Widget>[
                  const SizedBox(width: 8),
                  Text(
                    size,
                    style: texts.labelLarge?.copyWith(
                      color: colors.onSurfaceVariant,
                    ),
                  ),
                ],
                const SizedBox(width: 8),
                Icon(Icons.download_rounded, color: colors.primary),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _RawOptionCard extends StatelessWidget {
  const _RawOptionCard({
    required this.option,
    required this.onTap,
  });

  final MediaOption option;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final ColorScheme colors = Theme.of(context).colorScheme;
    final TextTheme texts = Theme.of(context).textTheme;
    final String? size = SavedVideoFormat.formatFileSize(option.sizeBytes);
    final String label = <String>[
      option.label,
      option.container,
      ?size,
    ].join(' · ');

    return Card(
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: ConstrainedBox(
          constraints: const BoxConstraints(
            minHeight: MatineeTheme.minTapTarget,
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
            child: Row(
              children: <Widget>[
                Icon(
                  option.kind == MediaOptionKind.audio
                      ? Icons.audiotrack_rounded
                      : Icons.movie_outlined,
                  color: colors.primary,
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Text(label, style: texts.titleSmall),
                ),
                Icon(Icons.download_rounded, color: colors.primary),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _AlwaysUseToggle extends StatelessWidget {
  const _AlwaysUseToggle({
    required this.value,
    required this.onChanged,
  });

  final bool value;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    final TextTheme texts = Theme.of(context).textTheme;
    return Card(
      clipBehavior: Clip.antiAlias,
      child: SwitchListTile(
        value: value,
        onChanged: onChanged,
        title: Text(
          'Always use what I pick',
          style: texts.titleSmall,
        ),
        subtitle: Text(
          'Next time it saves without asking.',
          style: texts.bodySmall,
        ),
      ),
    );
  }
}
