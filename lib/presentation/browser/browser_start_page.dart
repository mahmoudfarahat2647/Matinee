import 'package:downloader/domain/i_recent_sites.dart';
import 'package:downloader/presentation/theme/matinee_theme.dart';
import 'package:downloader/presentation/widgets/matinee_ticket.dart';
import 'package:flutter/material.dart';

/// Matinee start page shown inside the Browser tab before a page is opened.
///
/// Displays the ticket drawing until the user visits a site, then shows saved
/// sites and the most recently visited sites (up to [IRecentSites.defaultLimit]
/// each).
class BrowserStartPage extends StatelessWidget {
  /// Creates the browser start page.
  const BrowserStartPage({
    super.key,
    required this.sites,
    required this.onOpenSite,
    this.onRemoveSite,
    this.onToggleSaved,
  });

  /// Saved and recently visited sites, newest first, or null until read.
  final List<RecentSite>? sites;

  /// Called when the user taps a site entry to open it.
  final ValueChanged<String> onOpenSite;

  /// Called when the user taps remove on a recent site row (passes host).
  final ValueChanged<String>? onRemoveSite;

  /// Called when the user taps save or unsave on a site row.
  final ValueChanged<RecentSite>? onToggleSaved;

  @override
  Widget build(BuildContext context) {
    final List<RecentSite>? sites = this.sites;
    final ColorScheme colors = Theme.of(context).colorScheme;
    final TextTheme texts = Theme.of(context).textTheme;

    return ColoredBox(
      color: colors.surface,
      child: sites == null
          ? null
          : Center(
              child: SingleChildScrollView(
                padding: const EdgeInsets.symmetric(
                  horizontal: 24,
                  vertical: 28,
                ),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 420),
                  child: sites.isEmpty
                      ? _EmptyState(colors: colors, texts: texts)
                      : _SitesSection(
                          sites: sites,
                          colors: colors,
                          texts: texts,
                          onOpenSite: onOpenSite,
                          onRemoveSite: onRemoveSite,
                          onToggleSaved: onToggleSaved,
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

class _SitesSection extends StatelessWidget {
  const _SitesSection({
    required this.sites,
    required this.colors,
    required this.texts,
    required this.onOpenSite,
    required this.onRemoveSite,
    required this.onToggleSaved,
  });

  final List<RecentSite> sites;
  final ColorScheme colors;
  final TextTheme texts;
  final ValueChanged<String> onOpenSite;
  final ValueChanged<String>? onRemoveSite;
  final ValueChanged<RecentSite>? onToggleSaved;

  @override
  Widget build(BuildContext context) {
    final List<RecentSite> savedSites = sites
        .where((RecentSite s) => s.saved)
        .toList(growable: false);
    final List<RecentSite> recentSites = sites
        .where((RecentSite s) => !s.saved)
        .toList(growable: false);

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
        if (savedSites.isNotEmpty) ...<Widget>[
          _SectionHeading(label: 'Saved', colors: colors, texts: texts),
          const SizedBox(height: 8),
          for (int i = 0; i < savedSites.length; i++) ...<Widget>[
            if (i > 0) const SizedBox(height: 8),
            _SiteTile(
              site: savedSites[i],
              colors: colors,
              texts: texts,
              onTap: () => onOpenSite(savedSites[i].url),
              onToggleSaved: onToggleSaved == null
                  ? null
                  : () => onToggleSaved!(savedSites[i]),
              onRemove: null,
            ),
          ],
        ],
        if (recentSites.isNotEmpty) ...<Widget>[
          if (savedSites.isNotEmpty) ...<Widget>[
            const SizedBox(height: 20),
            _SectionHeading(label: 'Recent', colors: colors, texts: texts),
            const SizedBox(height: 8),
          ],
          for (int i = 0; i < recentSites.length; i++) ...<Widget>[
            if (i > 0) const SizedBox(height: 8),
            _SiteTile(
              site: recentSites[i],
              colors: colors,
              texts: texts,
              onTap: () => onOpenSite(recentSites[i].url),
              onToggleSaved: onToggleSaved == null
                  ? null
                  : () => onToggleSaved!(recentSites[i]),
              onRemove: onRemoveSite == null
                  ? null
                  : () => onRemoveSite!(recentSites[i].host),
            ),
          ],
        ],
      ],
    );
  }
}

class _SectionHeading extends StatelessWidget {
  const _SectionHeading({
    required this.label,
    required this.colors,
    required this.texts,
  });

  final String label;
  final ColorScheme colors;
  final TextTheme texts;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsetsDirectional.only(start: 4),
      child: Text(
        label,
        style: texts.labelLarge?.copyWith(color: colors.onSurfaceVariant),
      ),
    );
  }
}

class _SiteTile extends StatelessWidget {
  const _SiteTile({
    required this.site,
    required this.colors,
    required this.texts,
    required this.onTap,
    required this.onToggleSaved,
    required this.onRemove,
  });

  final RecentSite site;
  final ColorScheme colors;
  final TextTheme texts;
  final VoidCallback onTap;
  final VoidCallback? onToggleSaved;
  final VoidCallback? onRemove;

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
            padding: const EdgeInsetsDirectional.fromSTEB(14, 10, 4, 10),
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
                IconButton(
                  onPressed: onToggleSaved,
                  tooltip: site.saved ? 'Remove from saved' : 'Save',
                  constraints: const BoxConstraints(
                    minWidth: MatineeTheme.minTapTarget,
                    minHeight: MatineeTheme.minTapTarget,
                  ),
                  padding: EdgeInsets.zero,
                  icon: Icon(
                    site.saved
                        ? Icons.star_rounded
                        : Icons.star_outline_rounded,
                    color: site.saved
                        ? colors.primary
                        : colors.onSurfaceVariant,
                  ),
                ),
                if (!site.saved)
                  IconButton(
                    onPressed: onRemove,
                    tooltip: 'Remove',
                    constraints: const BoxConstraints(
                      minWidth: MatineeTheme.minTapTarget,
                      minHeight: MatineeTheme.minTapTarget,
                    ),
                    padding: EdgeInsets.zero,
                    icon: Icon(
                      Icons.close_rounded,
                      color: colors.onSurfaceVariant,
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
