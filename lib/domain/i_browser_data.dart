/// Clears the in-app browser's recent sites, cookies and stored site data.
///
/// Downloaded videos are never touched.
abstract class IBrowserData {
  /// Removes recent sites, all cookies and every site's stored data.
  ///
  /// Throws when a part could not be removed; the other parts are still gone.
  Future<void> clear();
}
