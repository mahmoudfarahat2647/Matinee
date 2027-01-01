import 'dart:async';

import 'package:downloader/domain/app_update.dart';
import 'package:downloader/presentation/theme/matinee_theme.dart';
import 'package:flutter/material.dart';

import 'app_update_controller.dart';

/// Notice line on Home offering a newer version of Matinee.
///
/// Uses the approved English texts from the spec:
/// - `Matinee 1.3.0 is ready` / `Download`
/// - `Downloading 1.3.0, 38%.`
/// - `Install`
class AppUpdateBanner extends StatelessWidget {
  /// Creates the update banner listening to [controller].
  const AppUpdateBanner({
    super.key,
    required this.controller,
    this.padding = EdgeInsets.zero,
  });

  /// Controller driving the update state and actions.
  final AppUpdateController controller;

  /// Space around the line, which is there only while the line is.
  final EdgeInsets padding;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: controller,
      builder: (BuildContext context, Widget? _) {
        if (!controller.showHomeBanner) return const SizedBox.shrink();
        final AppUpdateInfo release = controller.availableRelease!;
        final ColorScheme colors = Theme.of(context).colorScheme;
        final TextTheme texts = Theme.of(context).textTheme;
        final AppUpdateState state = controller.state;
        final int percent = (controller.downloadProgress * 100)
            .clamp(0, 100)
            .round();

        final String message = switch (state) {
          AppUpdateState.downloading =>
            'Downloading ${release.version}, $percent%.',
          _ => 'Matinee ${release.version} is ready',
        };

        return Padding(
          padding: padding,
          child: Container(
            key: const Key('app-update-banner'),
            decoration: BoxDecoration(
              color: colors.surfaceContainer,
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: colors.outlineVariant),
            ),
            padding: const EdgeInsets.fromLTRB(14, 6, 6, 6),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                Row(
                  children: <Widget>[
                    Icon(
                      Icons.system_update_rounded,
                      size: 20,
                      color: colors.primary,
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        message,
                        style: texts.bodyMedium?.copyWith(
                          color: colors.onSurface,
                        ),
                      ),
                    ),
                    if (state == AppUpdateState.available)
                      TextButton(
                        key: const Key('app-update-download'),
                        onPressed: () =>
                            unawaited(controller.downloadUpdate()),
                        child: const Text('Download'),
                      )
                    else if (state == AppUpdateState.downloaded)
                      TextButton(
                        key: const Key('app-update-install'),
                        onPressed: () =>
                            unawaited(controller.installUpdate()),
                        child: const Text('Install'),
                      ),
                    if (state != AppUpdateState.downloading)
                      IconButton(
                        key: const Key('app-update-dismiss'),
                        icon: const Icon(Icons.close_rounded, size: 20),
                        tooltip: 'Dismiss',
                        color: colors.onSurfaceVariant,
                        constraints: const BoxConstraints(
                          minWidth: MatineeTheme.minTapTarget,
                          minHeight: MatineeTheme.minTapTarget,
                        ),
                        onPressed: () => unawaited(controller.dismiss()),
                      ),
                  ],
                ),
                if (state == AppUpdateState.downloading) ...<Widget>[
                  const SizedBox(height: 6),
                  Padding(
                    padding: const EdgeInsets.only(right: 8, bottom: 4),
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(4),
                      child: LinearProgressIndicator(
                        minHeight: 4,
                        value: controller.downloadProgress,
                        backgroundColor: colors.outlineVariant,
                        color: colors.primary,
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        );
      },
    );
  }
}
