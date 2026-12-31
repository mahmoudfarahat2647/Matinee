/// Outcome of trying to hand a downloaded app update APK to Android.
enum AppInstallResult {
  /// Android's package installer screen was opened.
  launched,

  /// Android needs the user to allow installs from Matinee first.
  permissionNeeded,

  /// The downloaded APK is missing or failed size/SHA-256 verification.
  invalidApk,

  /// Android could not open the installer screen.
  failed,
}

/// An APK file attached to a GitHub release.
class AppReleaseAsset {
  /// Creates a release asset descriptor.
  const AppReleaseAsset({
    required this.name,
    required this.downloadUrl,
    required this.sizeBytes,
    required this.sha256,
  });

  /// Asset filename, such as `app-arm64-v8a-release.apk`.
  final String name;

  /// Direct download URL from the release metadata.
  final String downloadUrl;

  /// Expected size in bytes reported by the release.
  final int sizeBytes;

  /// Lowercase hex SHA-256 digest reported by the release, when present.
  final String? sha256;
}

/// A newer version of Matinee ready to download or install.
class AppUpdateInfo {
  /// Creates update metadata for the single APK matching this phone.
  const AppUpdateInfo({
    required this.version,
    required this.downloadUrl,
    required this.sizeBytes,
    required this.sha256,
  });

  /// Restores what [toJson] wrote, or returns `null` when it is damaged.
  static AppUpdateInfo? fromJson(Object? json) {
    if (json is! Map<String, Object?>) return null;
    final Object? version = json['version'];
    final Object? url = json['downloadUrl'];
    final Object? size = json['sizeBytes'];
    final Object? digest = json['sha256'];
    if (version is! String || !isValidAppVersion(version)) return null;
    if (url is! String || url.isEmpty) return null;
    if (size is! int || size <= 0) return null;
    final String? sha256 = digest is String ? parseReleaseSha256(digest) : null;
    if (sha256 == null) return null;
    return AppUpdateInfo(
      version: normalizeAppVersion(version),
      downloadUrl: url,
      sizeBytes: size,
      sha256: sha256,
    );
  }

  /// Normalized version string without a leading `v`, such as `1.2.0`.
  final String version;

  /// Direct download URL of the matching APK.
  final String downloadUrl;

  /// Expected size in bytes of the APK.
  final int sizeBytes;

  /// Expected lowercase 64-character hex SHA-256 digest of the APK.
  final String sha256;

  /// Returns a JSON form for [fromJson].
  Map<String, Object?> toJson() => <String, Object?>{
    'version': version,
    'downloadUrl': downloadUrl,
    'sizeBytes': sizeBytes,
    'sha256': sha256,
  };

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is AppUpdateInfo &&
          version == other.version &&
          downloadUrl == other.downloadUrl &&
          sizeBytes == other.sizeBytes &&
          sha256 == other.sha256;

  @override
  int get hashCode => Object.hash(version, downloadUrl, sizeBytes, sha256);
}

final RegExp _versionPattern = RegExp(r'^\d+(\.\d+)*$');
final RegExp _sha256Pattern = RegExp(r'^[0-9a-fA-F]{64}$');

/// Normalizes a version or release tag like `v1.2.0+3` to `1.2.0`.
String normalizeAppVersion(String version) {
  String value = version.trim();
  if (value.startsWith('v') || value.startsWith('V')) {
    value = value.substring(1);
  }
  final int plus = value.indexOf('+');
  if (plus >= 0) value = value.substring(0, plus);
  return value.trim();
}

/// Whether [version] is a numeric dotted version such as `1.2.0`.
bool isValidAppVersion(String version) =>
    _versionPattern.hasMatch(normalizeAppVersion(version));

/// Compares two dotted numeric versions component by component.
///
/// For example, `1.10.0` is greater than `1.9.0`, and `1.2` equals `1.2.0`.
/// Throws [FormatException] when either string is not a numeric version.
int compareAppVersions(String a, String b) {
  final String normA = normalizeAppVersion(a);
  final String normB = normalizeAppVersion(b);
  if (!_versionPattern.hasMatch(normA) || !_versionPattern.hasMatch(normB)) {
    throw FormatException('Invalid app version: "$a" vs "$b"');
  }
  final List<int> partsA = normA.split('.').map(int.parse).toList();
  final List<int> partsB = normB.split('.').map(int.parse).toList();
  final int length = partsA.length > partsB.length
      ? partsA.length
      : partsB.length;
  for (int i = 0; i < length; i++) {
    final int partA = i < partsA.length ? partsA[i] : 0;
    final int partB = i < partsB.length ? partsB[i] : 0;
    if (partA != partB) return partA.compareTo(partB);
  }
  return 0;
}

/// Parses a release asset digest such as `sha256:abc...` to lowercase hex.
///
/// Returns `null` when missing or malformed.
String? parseReleaseSha256(String? digest) {
  if (digest == null) return null;
  String value = digest.trim();
  if (value.toLowerCase().startsWith('sha256:')) {
    value = value.substring('sha256:'.length).trim();
  }
  if (!_sha256Pattern.hasMatch(value)) return null;
  return value.toLowerCase();
}

/// Picks the first release APK matching [supportedAbis] in preference order.
///
/// Requires a positive [AppReleaseAsset.sizeBytes] and valid SHA-256 digest.
AppUpdateInfo? pickAppReleaseAsset({
  required String version,
  required List<AppReleaseAsset> assets,
  required List<String> supportedAbis,
}) {
  final String normalizedVersion = normalizeAppVersion(version);
  if (!_versionPattern.hasMatch(normalizedVersion)) return null;
  for (final String rawAbi in supportedAbis) {
    final String abi = rawAbi.trim().toLowerCase();
    if (abi.isEmpty) continue;
    final String expectedName = 'app-$abi-release.apk';
    for (final AppReleaseAsset asset in assets) {
      if (asset.name.trim().toLowerCase() != expectedName) continue;
      final String? sha256 = parseReleaseSha256(asset.sha256);
      if (sha256 == null || asset.sizeBytes <= 0) return null;
      if (asset.downloadUrl.trim().isEmpty) return null;
      return AppUpdateInfo(
        version: normalizedVersion,
        downloadUrl: asset.downloadUrl.trim(),
        sizeBytes: asset.sizeBytes,
        sha256: sha256,
      );
    }
  }
  return null;
}

/// Whether the automatic daily check should run now.
bool isAppUpdateCheckDue(
  int? lastCheckMs, {
  required int nowMs,
  Duration interval = const Duration(hours: 24),
}) {
  if (lastCheckMs == null) return true;
  if (nowMs < lastCheckMs) return true;
  return nowMs - lastCheckMs >= interval.inMilliseconds;
}

/// Whether [latestVersion] was dismissed by the user.
///
/// A dismissed version stays hidden until a strictly newer version is released.
bool isAppVersionHidden(String latestVersion, String? hiddenVersion) {
  if (hiddenVersion == null || hiddenVersion.trim().isEmpty) return false;
  if (!isValidAppVersion(latestVersion) || !isValidAppVersion(hiddenVersion)) {
    return false;
  }
  return compareAppVersions(latestVersion, hiddenVersion) <= 0;
}
