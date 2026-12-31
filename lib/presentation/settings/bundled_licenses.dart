import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Describes a bundled non-pub component whose license is registered on demand.
class BundledLicense {
  /// Creates a bundled license descriptor.
  const BundledLicense({
    required this.packages,
    required this.assetPath,
  });

  /// Names shown on Flutter's third-party licenses page.
  final List<String> packages;

  /// Asset path containing the verbatim license text.
  final String assetPath;
}

/// Licenses of the fonts, the bundled yt-dlp with the code it carries, and
/// youtubedl-android with its Python, FFmpeg and QuickJS.
///
/// The libraries inside its Python and FFmpeg packages are not listed. Names
/// carry the version the app ships, so raise them together with the part.
const List<BundledLicense> bundledLicenses = <BundledLicense>[
  BundledLicense(
    packages: <String>['Barlow and Barlow Condensed'],
    assetPath: 'assets/fonts/OFL.txt',
  ),
  BundledLicense(
    packages: <String>['yt-dlp 2026.12.12'],
    assetPath: 'assets/licenses/yt-dlp-UNLICENSE.txt',
  ),
  BundledLicense(
    packages: <String>['yt-dlp-ejs 0.9.0'],
    assetPath: 'assets/licenses/yt-dlp-ejs-UNLICENSE.txt',
  ),
  BundledLicense(
    packages: <String>['Meriyah (via yt-dlp-ejs)'],
    assetPath: 'assets/licenses/meriyah-ISC.txt',
  ),
  BundledLicense(
    packages: <String>['Astring (via yt-dlp-ejs)'],
    assetPath: 'assets/licenses/astring-MIT.txt',
  ),
  BundledLicense(
    packages: <String>['youtubedl-android 0.18.1'],
    assetPath: 'assets/licenses/GPL-3.0.txt',
  ),
  BundledLicense(
    packages: <String>['Python 3.12.11'],
    assetPath: 'assets/licenses/python-PSF-2.0.txt',
  ),
  BundledLicense(
    packages: <String>['FFmpeg 7.1.1'],
    assetPath: 'assets/licenses/ffmpeg-GPL-3.0.txt',
  ),
  BundledLicense(
    packages: <String>['QuickJS 2025-04-26'],
    assetPath: 'assets/licenses/quickjs-MIT.txt',
  ),
];

bool _registered = false;

/// Reads the text of every entry in [bundledLicenses] from [bundle].
Stream<LicenseEntry> loadBundledLicenses(AssetBundle bundle) async* {
  for (final BundledLicense spec in bundledLicenses) {
    final String text = await bundle.loadString(spec.assetPath);
    yield LicenseEntryWithLineBreaks(spec.packages, text);
  }
}

/// Registers [bundledLicenses] with [LicenseRegistry] once.
///
/// The asset files are read only when the third-party licenses page consumes
/// [LicenseRegistry.licenses], so app launch does no extra work.
void registerBundledLicenses() {
  if (_registered) return;
  _registered = true;
  LicenseRegistry.addLicense(() => loadBundledLicenses(rootBundle));
}
