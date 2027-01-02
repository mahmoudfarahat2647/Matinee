/// A website visited in the in-app browser, shown on the start page.
class RecentSite {
  /// Creates a recent site entry.
  const RecentSite({
    required this.host,
    required this.url,
    required this.title,
    required this.lastVisitedAtMs,
    this.saved = false,
  });

  /// Normalized site host used as the unique key (lowercase, no leading `www.`).
  final String host;

  /// Most recently visited page address on this site.
  final String url;

  /// Page title shown for this site; falls back to [host] when empty.
  final String title;

  /// Visit timestamp in milliseconds since epoch.
  final int lastVisitedAtMs;

  /// Whether the user saved this site so it stays past the recent limit and clear.
  final bool saved;
}

/// Stores the websites most recently visited in the in-app browser.
abstract interface class IRecentSites {
  /// Maximum number of recent sites displayed on the Browser start page.
  ///
  /// Saved sites have their own limit of the same size.
  static const int defaultLimit = 8;

  /// Returns all saved sites and up to [limit] recent sites, newest first.
  Future<List<RecentSite>> list({int limit = defaultLimit});

  /// Records a visit to [site], updating its row when [RecentSite.host] exists.
  ///
  /// Existing saved state is preserved. Only the last [defaultLimit] unsaved
  /// sites are kept.
  Future<void> record(RecentSite site);

  /// Removes the site with [host].
  Future<void> remove(String host);

  /// Marks [host] as [saved] or unsaved.
  ///
  /// Returns `false` when saving fails because [defaultLimit] sites are already
  /// saved (or [host] does not exist).
  Future<bool> setSaved(String host, bool saved);

  /// Removes all unsaved recent sites, keeping saved ones.
  Future<void> clear();
}
