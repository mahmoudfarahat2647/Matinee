import 'package:downloader/presentation/theme/matinee_theme.dart';
import 'package:flutter/material.dart';

/// Top bar with the `Videos` and `Browser` tabs and an optional settings icon.
class MatineeTopBar extends StatelessWidget {
  /// Creates the top tab bar.
  const MatineeTopBar({
    super.key,
    required this.selectedIndex,
    required this.onSelect,
    this.onSettings,
  });

  /// Currently active tab: `0` for Videos, `1` for Browser.
  final int selectedIndex;

  /// Called with `0` (Videos) or `1` (Browser) when a tab is tapped.
  final ValueChanged<int> onSelect;

  /// Opens settings when non-null.
  final VoidCallback? onSettings;

  @override
  Widget build(BuildContext context) {
    final ColorScheme colors = Theme.of(context).colorScheme;
    final VoidCallback? openSettings = onSettings;
    return Material(
      color: colors.surface,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(8, 4, 4, 0),
        child: Row(
          children: <Widget>[
            Expanded(
              child: Row(
                children: <Widget>[
                  Flexible(
                    child: _TabButton(
                      label: 'Videos',
                      selected: selectedIndex == 0,
                      onTap: () => onSelect(0),
                    ),
                  ),
                  const SizedBox(width: 4),
                  Flexible(
                    child: _TabButton(
                      label: 'Browser',
                      selected: selectedIndex == 1,
                      onTap: () => onSelect(1),
                    ),
                  ),
                ],
              ),
            ),
            if (openSettings != null)
              IconButton(
                icon: const Icon(Icons.settings_outlined),
                tooltip: 'Settings',
                color: colors.onSurfaceVariant,
                onPressed: openSettings,
              ),
          ],
        ),
      ),
    );
  }
}

class _TabButton extends StatelessWidget {
  const _TabButton({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final ColorScheme colors = Theme.of(context).colorScheme;
    final TextTheme texts = Theme.of(context).textTheme;
    return Semantics(
      button: true,
      selected: selected,
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: onTap,
        child: ConstrainedBox(
          constraints: const BoxConstraints(
            minWidth: MatineeTheme.minTapTarget,
            minHeight: MatineeTheme.minTapTarget,
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(
                    label,
                    style: texts.titleLarge?.copyWith(
                      fontSize: 22,
                      fontWeight: selected ? FontWeight.w700 : FontWeight.w600,
                      color:
                          selected ? colors.onSurface : colors.onSurfaceVariant,
                    ),
                  ),
                ),
                const SizedBox(height: 4),
                AnimatedContainer(
                  duration: const Duration(milliseconds: 160),
                  width: selected ? 28 : 0,
                  height: 3,
                  decoration: BoxDecoration(
                    color: colors.primary,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
