import 'download_request.dart';
import 'i_file_downloader.dart';
import 'i_hls_downloader.dart';
import 'i_storage_gateway.dart';
import 'video_url_matcher.dart';

/// Use case orchestrating download-then-save.
///
/// Routes each [DownloadRequest] to the right fetcher, then moves the
/// resulting temp file to its final location via [storage]. Callers observe
/// progress and receive either the final saved path or an error message.
///
/// Routing rules (see [execute]):
///   * Unresolved (`needsResolve` or [VideoKind.blob]) fails fast — there is
///     no byte-range to fetch yet.
///   * DASH ([VideoKind.dash] or a `.mpd` URL) fails fast — the URL is only a
///     manifest, and muxing its tracks is not supported.
///   * HLS ([VideoKind.hls], a `.m3u8` URL, or an HLS content type)
///     delegates to the injected
///     [IHlsDownloader], which concatenates segments without transcoding.
///   * Everything else uses the direct progressive [downloader].
///
/// Container note: the HLS path writes MPEG-TS playlists (no `EXT-X-MAP`
/// init segment) as `.ts` and fMP4 playlists (init segment present) as
/// `.mp4`. No transcode is performed — the extension reflects the source
/// container, so `.ts` output will not play in players without TS support.
class DownloadVideoUseCase {
  /// Low-level downloader producing temp files for direct progressive URLs.
  final IFileDownloader downloader;

  /// Gateway persisting temp files into downloads.
  final IStorageGateway storage;

  /// HLS fetcher for playlist URLs. Null means HLS is unavailable.
  ///
  /// Nullable (instead of a default instance) so the existing
  /// `DownloadVideoUseCase(downloader, storage)` call site keeps working and
  /// tests can inject a fake. The composition root provides the real
  /// implementation; the domain never constructs infrastructure itself.
  final IHlsDownloader? hlsDownloader;

  /// Builds live session headers (cookies/referer) for a playlist URL.
  ///
  /// Nullable so tests can omit it; the composition root provides the
  /// WebView-backed implementation.
  final Future<Map<String, String>> Function(String url)? headerBuilder;

  /// Deletes a temp file that could not be saved, which nothing else would.
  final Future<void> Function(String path)? deleteTemp;

  /// Tracks the active HLS download so [cancel] can abort it.
  IHlsDownloader? _activeHls;

  /// Number of [cancel] calls, so a flow notices one made between its steps.
  int _cancelCount = 0;

  /// Creates a use case with the given [downloader] and [storage].
  ///
  /// Pass [hlsDownloader] to enable HLS downloads (tests may pass a fake);
  /// omit it and HLS requests fail fast with 'Stream download unavailable'.
  /// Pass [headerBuilder] to merge live session headers into HLS requests.
  DownloadVideoUseCase(
    this.downloader,
    this.storage, {
    this.hlsDownloader,
    this.headerBuilder,
    this.deleteTemp,
  });

  /// Executes the download-then-save flow for [request].
  ///
  /// [onProgress] receives 0.0–1.0 updates. [onComplete] receives the final
  /// saved path. [onError] receives a human-readable error message whether
  /// the download or the save step fails. [onSaving] is called when the save
  /// step starts; [cancel] has no effect from then on.
  Future<void> execute(
    DownloadRequest request, {
    required void Function(double) onProgress,
    required void Function(String savedPath) onComplete,
    required void Function(String error) onError,
    void Function()? onSaving,
    void Function(SavedFile savedFile)? onSaved,
  }) async {
    if (request.needsResolve || request.kind == VideoKind.blob) {
      onError('Stream is still resolving...');
      return;
    }
    if (request.kind == VideoKind.dash ||
        VideoUrlMatcher.isDashUrl(request.url)) {
      onError('DASH streams are not supported — try another quality or source');
      return;
    }
    if (_isHls(request)) {
      await _downloadHls(
        request,
        onProgress: onProgress,
        onComplete: onComplete,
        onError: onError,
        onSaving: onSaving,
        onSaved: onSaved,
      );
      return;
    }
    try {
      await downloader.download(
        request,
        onProgress: onProgress,
        onComplete: (String tempPath) async {
          onSaving?.call();
          try {
            final SavedFile saved = await storage.saveToDownloads(
              tempPath,
              request.suggestedFileName,
            );
            onSaved?.call(saved);
            onComplete(saved.uri);
          } catch (e) {
            await deleteTemp?.call(tempPath);
            onError('Save failed: $e');
          }
        },
        onError: onError,
      );
    } catch (e) {
      onError(e.toString());
    }
  }

  /// Fetches an HLS playlist via [hlsDownloader], then saves as usual.
  ///
  /// Merges [DownloadRequest.headers] with the live session headers from
  /// [headerBuilder] (when provided) so protected playlists keep working.
  /// Headers observed on the request itself (e.g. the page's referer) win.
  /// The service's temp file (`.ts` for MPEG-TS, `.mp4` for fMP4) is
  /// persisted via [storage] exactly like the direct path, with the saved
  /// file name's extension aligned to that container so a TS stream is never
  /// mislabelled `.mp4`.
  Future<void> _downloadHls(
    DownloadRequest request, {
    required void Function(double) onProgress,
    required void Function(String savedPath) onComplete,
    required void Function(String error) onError,
    void Function()? onSaving,
    void Function(SavedFile savedFile)? onSaved,
  }) async {
    final IHlsDownloader? hls = hlsDownloader;
    if (hls == null) {
      onError('Stream download unavailable');
      return;
    }
    _activeHls = hls;
    final int cancelsBefore = _cancelCount;
    try {
      final Map<String, String> sessionHeaders =
          await headerBuilder?.call(request.url) ?? <String, String>{};
      if (_cancelCount != cancelsBefore) {
        onError('Download cancelled');
        return;
      }
      final Map<String, String> headers = <String, String>{
        ...sessionHeaders,
        ...?request.headers,
      };
      await hls.download(
        playlistUrl: request.url,
        headers: headers,
        onProgress: onProgress,
        onComplete: (String tempPath) async {
          onSaving?.call();
          try {
            final SavedFile saved = await storage.saveToDownloads(
              tempPath,
              VideoUrlMatcher.alignFileNameWithContainer(
                request.suggestedFileName,
                tempPath,
              ),
            );
            onSaved?.call(saved);
            onComplete(saved.uri);
          } catch (e) {
            await deleteTemp?.call(tempPath);
            onError('Save failed: $e');
          }
        },
        onError: onError,
      );
    } catch (e) {
      onError(e.toString());
    } finally {
      if (identical(_activeHls, hls)) {
        _activeHls = null;
      }
    }
  }

  /// Returns true for HLS requests: [VideoKind.hls], a `.m3u8` URL path
  /// (query/fragment ignored, case-insensitive), or an HLS content type (see
  /// [VideoUrlMatcher.isHlsContentType]).
  bool _isHls(DownloadRequest request) {
    if (request.kind == VideoKind.hls) {
      return true;
    }
    if (VideoUrlMatcher.isHlsUrl(request.url)) {
      return true;
    }
    return VideoUrlMatcher.isHlsContentType(request.contentType);
  }

  /// Cancels the in-flight download, whether direct or HLS.
  void cancel() {
    _cancelCount++;
    downloader.cancel();
    hlsDownloader?.cancel();
    _activeHls?.cancel();
  }
}
