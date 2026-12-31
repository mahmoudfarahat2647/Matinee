/// Outcome of asking Android to open a saved file in another app.
enum OpenFileResult {
  /// Another app opened the file.
  opened,

  /// No app on this phone can handle this file.
  noApp,

  /// The file is no longer present or is in the trash.
  missing,

  /// The file could not be opened for another reason.
  failed,
}

/// Outcome of asking Android to share a saved file with another app.
enum ShareFileResult {
  /// Android opened the share sheet for the file.
  shared,

  /// The file is no longer present or is in the trash.
  missing,

  /// The file could not be shared for another reason.
  failed,
}

/// Outcome of deleting a saved file from the phone.
enum DeleteFileResult {
  /// Android removed the file from storage.
  deleted,

  /// Nothing was removed (missing, not owned by this app, or 0 rows deleted).
  notDeleted,

  /// Deletion failed because of a platform or I/O error.
  failed,
}

/// Result of checking whether a saved file still exists on the phone.
enum SavedFileStatus {
  /// The file exists and is not in the trash.
  exists,

  /// The file is gone or in the trash.
  missing,

  /// The file could not be checked; do not treat as missing.
  unknown,
}

/// Current state of a saved file read from Android.
class SavedFileCheck {
  /// Creates a check result.
  const SavedFileCheck({
    required this.status,
    this.fileName,
    this.sizeBytes,
  });

  /// Convenience constant when the file could not be checked.
  static const SavedFileCheck unknown = SavedFileCheck(
    status: SavedFileStatus.unknown,
  );

  /// Convenience constant when the file is missing or trashed.
  static const SavedFileCheck missing = SavedFileCheck(
    status: SavedFileStatus.missing,
  );

  /// Existence status.
  final SavedFileStatus status;

  /// Current file name reported by Android (may differ after a rename).
  final String? fileName;

  /// Current file size reported by Android, when known.
  final int? sizeBytes;
}

/// Contract for actions on files saved to Downloads.
abstract class ISavedFiles {
  /// Opens the saved file at [uri] in another app.
  Future<OpenFileResult> open(
    String uri, {
    String? fileName,
    String? mimeType,
  });

  /// Shares the saved file at [uri] with another app.
  Future<ShareFileResult> share(
    String uri, {
    String? fileName,
    String? mimeType,
  });

  /// Deletes the saved file at [uri] from the phone.
  Future<DeleteFileResult> delete(String uri);

  /// Checks whether each saved file in [uris] still exists and reads its
  /// current name and size from Android.
  ///
  /// Any URI that cannot be checked maps to [SavedFileStatus.unknown], never
  /// [SavedFileStatus.missing].
  Future<Map<String, SavedFileCheck>> checkAll(List<String> uris);
}
