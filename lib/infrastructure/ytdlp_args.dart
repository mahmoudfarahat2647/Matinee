import 'package:downloader/domain/download_job.dart';
import 'package:downloader/domain/media_info.dart';

/// Every yt-dlp command line the app uses.
class YtDlpArgs {
  YtDlpArgs._();

  /// Starts the download progress lines.
  static const String downloadMark = 'VDL';

  /// Starts the lines about merging and converting.
  static const String postprocessMark = 'VPP';

  static List<String> _network(String cacheDir) => <String>[
    '--socket-timeout', '20',
    '--cache-dir', '$cacheDir/yt-dlp',
    // Splits YouTube files into pieces, which `-N` then fetches together.
    '--extractor-args', 'youtube:formats=dashy',
  ];

  /// Prints the details of the video at [url] as JSON.
  ///
  /// Without [javaScript], yt-dlp reads YouTube as an app that needs none.
  static List<String> extract(
    String url, {
    required String cacheDir,
    required bool javaScript,
  }) => <String>[
    '--ignore-config',
    '--no-playlist',
    '--playlist-items', '1',
    '--dump-single-json',
    ..._network(cacheDir),
    // Undoes the `--js-runtimes` that youtubedl-android puts before these.
    if (!javaScript) '--no-js-runtimes',
    '--',
    url,
  ];

  /// Downloads [job] into [outputDir] as `media.<extension>`.
  ///
  /// Uses the details saved by the extraction when [infoExists], and reads the
  /// page again otherwise.
  static List<String> download(
    MediaDownloadJob job, {
    required String cacheDir,
    required String outputDir,
    required bool infoExists,
  }) => <String>[
    '--ignore-config',
    '--no-playlist',
    '-f', job.formatSelector,
    '-N', '4',
    '--no-mtime',
    '--newline',
    // Without it, yt-dlp does not read the page again when the links saved in
    // the info file have expired.
    '--abort-on-error',
    // yt-dlp otherwise skips the pieces it cannot fetch and still reports
    // success, which would save a video with parts missing.
    '--abort-on-unavailable-fragments',
    // Shows FFmpeg's own words, such as those about a full disk.
    '--verbose',
    ..._network(cacheDir),
    '--progress-template',
    'download:$downloadMark|%(progress.status)s|%(progress.downloaded_bytes)s'
        '|%(progress.total_bytes)s|%(progress.total_bytes_estimate)s'
        '|%(info.format_id)s',
    '--progress-template',
    'postprocess:$postprocessMark|%(progress.status)s'
        '|%(progress.postprocessor)s',
    '-o', '$outputDir/media.%(ext)s',
    ...switch (job.kind) {
      MediaOptionKind.video => <String>['--merge-output-format', 'mp4/webm/mkv'],
      MediaOptionKind.audio => <String>['-x', '--audio-format', 'm4a'],
    },
    if (infoExists) ...<String>[
      '--load-info-json',
      job.infoFilePath,
    ] else ...<String>[
      '--playlist-items', '1',
      '--',
      job.pageUrl,
    ],
  ];
}
