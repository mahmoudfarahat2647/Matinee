/// Details of a file after Android saved it into Downloads.
class SavedFile {
  /// Creates a saved file description.
  const SavedFile({
    required this.uri,
    this.fileName,
    this.sizeBytes,
    this.mimeType,
  });

  /// Content URI on Android 10+, or file path on Android 7–9.
  final String uri;

  /// Actual display name read back from Android after the save, if available.
  final String? fileName;

  /// Actual file size in bytes read back from Android after the save, if known.
  final int? sizeBytes;

  /// MIME type written for the saved file, if known.
  final String? mimeType;

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is SavedFile &&
        other.uri == uri &&
        other.fileName == fileName &&
        other.sizeBytes == sizeBytes &&
        other.mimeType == mimeType;
  }

  @override
  int get hashCode => Object.hash(uri, fileName, sizeBytes, mimeType);

  @override
  String toString() =>
      'SavedFile(uri: $uri, fileName: $fileName, sizeBytes: $sizeBytes, '
      'mimeType: $mimeType)';
}
