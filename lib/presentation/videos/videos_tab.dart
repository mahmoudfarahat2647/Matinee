import 'package:downloader/presentation/widgets/matinee_ticket.dart';
import 'package:flutter/material.dart';

/// Videos tab shown when the app opens.
///
/// Until saved videos are shown in a later release, displays the "before the
/// first video" poster and an optional link notice banner. The active download
/// bar and link input box live in the enclosing scaffold's bottom slot so
/// snack bars and the download button stay above them.
class VideosTab extends StatelessWidget {
  /// Creates the Videos tab.
  const VideosTab({super.key, this.noticeBanner});

  /// Optional link-reading or failure banner shown at the top.
  final Widget? noticeBanner;

  @override
  Widget build(BuildContext context) {
    final Widget? notice = noticeBanner;
    final ColorScheme colors = Theme.of(context).colorScheme;
    final TextTheme texts = Theme.of(context).textTheme;
    return Column(
      children: <Widget>[
        ?notice,
        Expanded(
          child: LayoutBuilder(
            builder: (BuildContext context, BoxConstraints constraints) {
              return SingleChildScrollView(
                padding: const EdgeInsets.symmetric(
                  horizontal: 28,
                  vertical: 24,
                ),
                child: ConstrainedBox(
                  constraints: BoxConstraints(
                    minHeight: (constraints.maxHeight - 48).clamp(
                      0,
                      double.infinity,
                    ),
                  ),
                  child: Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: <Widget>[
                        const MatineeTicket(width: 112),
                        const SizedBox(height: 24),
                        Text(
                          'Save your first video.',
                          textAlign: TextAlign.center,
                          style: texts.headlineMedium?.copyWith(
                            color: colors.onSurface,
                          ),
                        ),
                        const SizedBox(height: 10),
                        ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 300),
                          child: Text(
                            'In any app, tap Share and pick Matinee. '
                            'Or paste a link below.',
                            textAlign: TextAlign.center,
                            style: texts.bodyLarge?.copyWith(
                              color: colors.onSurfaceVariant,
                              height: 1.4,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              );
            },
          ),
        ),
      ],
    );
  }
}
