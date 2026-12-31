import 'package:downloader/domain/i_recent_sites.dart';
import 'package:downloader/presentation/theme/matinee_theme.dart';
import 'package:downloader/presentation/widgets/matinee_ticket.dart';
import 'package:flutter/material.dart';

/// Matinee start page shown inside the Browser tab before a page is opened.
///
/// Displays the ticket drawing until the user visits a site, then shows the
/// most recently visited sites (up to [IRecentSites.defaultLimit]).
class BrowserStartPage extends StatelessWidget {
  /// Creates the browser start page.
  const BrowserStartPage({
    super.key,
    required this.sites,
    required this.onOpenSite,
  });

  /// Recently visited sites, newest first, or null until they are read.
  final List<RecentSite>? sites;

  /// Called when the user taps a recent site entry.
  final ValueChanged<String> onOpenSite;

  @override
  Widget build(BuildContext context) {
    final List<RecentSite>? sites = this.sites;
    final ColorScheme colors = Theme.of(context).colorScheme;
    final TextTheme texts = Theme.of(context).textTheme;

    return ColoredBox(
      color: colors.surface,
      child: sites == null ? null : Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 28),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 420),
            child: sites.isEmpty
                ? _EmptyState(colors: colors, texts: texts)
                : _RecentSitesSection(
                    sites: sites,
                    colors: colors,
                    texts: texts,
                    onOpenSite: onOpenSite,
                  ),
          ),
        ),
      ),
    );
  }
}

class _EmptyState extends StatelessWidget {
  const _EmptyState({required this.colors, required this.texts});

  final ColorScheme colors;
  final TextTheme texts;

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        MatineeTicket(width: 112, color: colors.primary),
        const SizedBox(height: 24),
        Text(
          'Find a video on the web',
          style: texts.headlineSmall,
          textAlign: TextAlign.center,
        ),
        const SizedBox(height: 10),
        Text(
          'Open a page and play the video. Matinee shows what it can save.',
          style: texts.bodyMedium?.copyWith(color: colors.onSurfaceVariant),
          textAlign: TextAlign.center,
        ),
        const SizedBox(height: 16),
        Text(
          'Sites you visit will show up here.',
          style: texts.bodySmall?.copyWith(color: colors.onSurfaceVariant),
          textAlign: TextAlign.center,
        ),
      ],
    );
  }
}

class _RecentSitesSection extends StatelessWidget {
  const _RecentSitesSection({
    required this.sites,
    required this.colors,
    required this.texts,
    required this.onOpenSite,
  });

  final List<RecentSite> sites;
  final ColorScheme colors;
  final TextTheme texts;
  final ValueChanged<String> onOpenSite;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        Text(
          'Find a video on the web',
          style: texts.headlineSmall,
          textAlign: TextAlign.center,
        ),
        const SizedBox(height: 20),
        for (int i = 0; i < sites.length; i++) ...<Widget>[
          if (i > 0) const SizedBox(height: 8),
          _RecentSiteTile(
            site: sites[i],
            colors: colors,
            texts: texts,
            onTap: () => onOpenSite(sites[i].url),
          ),
        ],
      ],
    );
  }
}

class _RecentSiteTile extends StatelessWidget {
  const _RecentSiteTile({
    required this.site,
    required this.colors,
    required this.texts,
    required this.onTap,
  });

  final RecentSite site;
  final ColorScheme colors;
  final TextTheme texts;
  final VoidCallback onTap;

  static final RegExp _firstLetterRe = RegExp(r'\p{L}', unicode: true);
  static final RegExp _rtlRe = RegExp(r'[\u0590-\u08ff\ufb1d-\ufefc]');

  /// The direction [text] is read in, which its first letter decides.
  static TextDirection _directionOf(String text) =>
      _rtlRe.hasMatch(_firstLetterRe.stringMatch(text) ?? '')
      ? TextDirection.rtl
      : TextDirection.ltr;

  @override
  Widget build(BuildContext context) {
    final String label = site.title.trim().isNotEmpty ? site.title : site.host;
    final String initial = site.host.isNotEmpty
        ? site.host[0].toUpperCase()
        : '?';

    return Material(
      color: colors.surfaceContainer,
      borderRadius: BorderRadius.circular(16),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(16),
        child: ConstrainedBox(
          constraints: const BoxConstraints(
            minHeight: MatineeTheme.minTapTarget,
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            child: Row(
              children: <Widget>[
                Container(
                  width: 36,
                  height: 36,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: colors.primary.withValues(alpha: 0.16),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Text(
                    initial,
                    style: texts.titleMedium?.copyWith(color: colors.primary),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      Text(
                        label,
                        textDirection: _directionOf(label),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: texts.titleSmall,
                      ),
                      const SizedBox(height: 2),
                      Text(
                        site.host,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: texts.bodySmall?.copyWith(
                          color: colors.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
                Icon(
                  Icons.chevron_right_rounded,
                  color: colors.onSurfaceVariant,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
