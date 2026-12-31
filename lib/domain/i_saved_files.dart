/// Outcome of asking Android to open a saved file in another app.
enum OpenFileResult {
  /// Another app opened the file.
  opened,

  /// No app on this phone can handle this file.
  noApp,

  /// The file could not be opened (missing, invalid, or platform error).
  failed,
}

/// Contract for actions on files saved to Downloads.
///
/// Share, delete, and existence checks arrive in a later issue.
abstract class ISavedFiles {
  /// Opens the saved file at [uri] in another app.
  Future<OpenFileResult> open(
    String uri, {
    String? fileName,
    String? mimeType,
  });
}
