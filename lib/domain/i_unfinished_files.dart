/// Reports and clears what failed downloads left on the device.
///
/// Videos already saved and downloads still waiting or running are never
/// touched.
abstract class IUnfinishedFiles {
  /// Returns the total size in bytes of what failed downloads left behind.
  Future<int> sizeBytes();

  /// Deletes what failed downloads left behind, letting a Retry start over.
  Future<void> clear();
}
