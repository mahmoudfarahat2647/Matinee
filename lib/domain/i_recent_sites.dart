/// A website visited in the in-app browser, shown on the start page.
class RecentSite {
  /// Creates a recent site entry.
  const RecentSite({
    required this.host,
    required this.url,
    required this.title,
    required this.lastVisitedAtMs,
  });

  /// Normalized site host used as the unique key (lowercase, no leading `www.`).
  final String host;

  /// Most recently visited page address on this site.
  final String url;

  /// Page title shown for this site; falls back to [host] when empty.
  final String title;

  /// Visit timestamp in milliseconds since epoch.
  final int lastVisitedAtMs;
}

/// Stores the websites most recently visited in the in-app browser.
abstract interface class IRecentSites {
  /// Maximum number of recent sites displayed on the Browser start page.
  static const int defaultLimit = 8;

  /// Returns the most recently visited sites, newest first, up to [limit].
  Future<List<RecentSite>> list({int limit = defaultLimit});

  /// Records a visit to [site], updating its row when [RecentSite.host] exists.
  ///
  /// Only the last [defaultLimit] sites are kept.
  Future<void> record(RecentSite site);

  /// Removes all recorded recent sites.
  Future<void> clear();
}
