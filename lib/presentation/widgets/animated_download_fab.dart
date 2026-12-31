import 'package:flutter/material.dart';

/// Floating action button that scales in/out when [visible] changes.
///
/// Its label says how many videos there are, such as `3 videos`.
class AnimatedDownloadFab extends StatefulWidget {
  /// Creates an animated download FAB.
  const AnimatedDownloadFab({
    super.key,
    required this.visible,
    required this.count,
    required this.onPressed,
  });

  /// Whether the FAB should be visible (scaled in).
  final bool visible;

  /// Number of downloadable videos, shown in the label.
  final int count;

  /// Called when the FAB is pressed.
  final VoidCallback onPressed;

  @override
  State<AnimatedDownloadFab> createState() => _AnimatedDownloadFabState();
}

class _AnimatedDownloadFabState extends State<AnimatedDownloadFab>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;
  late final Animation<double> _scale;

  /// The last count above zero, so the button never says `0 videos` on its way
  /// out.
  late int _shownCount = widget.count;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 300),
      value: widget.visible ? 1.0 : 0.0,
    );
    _scale = CurvedAnimation(
      parent: _controller,
      curve: Curves.elasticOut,
    );
  }

  @override
  void didUpdateWidget(AnimatedDownloadFab oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.count > 0) _shownCount = widget.count;
    if (widget.visible != oldWidget.visible) {
      if (widget.visible) {
        _controller.forward();
      } else {
        _controller.reverse();
      }
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final String label = _shownCount == 1 ? '1 video' : '$_shownCount videos';
    return ExcludeSemantics(
      excluding: !widget.visible,
      child: ScaleTransition(
        scale: _scale,
        child: FloatingActionButton.extended(
          heroTag: null,
          onPressed: widget.onPressed,
          tooltip: 'Download video',
          icon: const Icon(Icons.download),
          label: Text(label),
        ),
      ),
    );
  }
}
