import 'saved_file.dart';

export 'saved_file.dart';

/// Contract for persisting a downloaded temp file.
///
/// Implementations move/copy [tempFilePath] into a user-visible downloads
/// location under [fileName] and return the saved file details read back from
/// the platform.
abstract class IStorageGateway {
  /// Saves the temp file at [tempFilePath] as [fileName] in downloads.
  ///
  /// Returns the saved file address and any real name/size read back after the
  /// save.
  Future<SavedFile> saveToDownloads(String tempFilePath, String fileName);
}
