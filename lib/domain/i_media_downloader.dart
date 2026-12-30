import 'download_job.dart';
import 'i_media_extractor.dart';

/// Progress of a [MediaDownloadJob].
class MediaProgress {
  /// [fraction] (0–1) of the download is done.
  const MediaProgress.downloading(double this.fraction);

  /// Everything is downloaded and is being put together.
  const MediaProgress.merging() : fraction = null;

  /// Downloaded share, or null while merging.
  final double? fraction;
}

/// Contract for downloading a [MediaDownloadJob] to a temporary file.
abstract class IMediaDownloader {
  /// Downloads [job] and returns the path of the finished temporary file.
  ///
  /// Throws [MediaExtractionException]. After most failures the partial files
  /// stay, so the same job continues where it stopped.
  Future<String> download(
    MediaDownloadJob job, {
    required void Function(MediaProgress progress) onProgress,
  });

  /// Ends the running download, which throws [MediaFailure.cancelled].
  void cancel();

  /// Removes the files [job] left behind, with its info file unless
  /// [MediaDownloadJob.infoFilePath] is empty.
  Future<void> discard(MediaDownloadJob job);
}
