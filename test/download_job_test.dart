import 'dart:convert';

import 'package:downloader/domain/download_job.dart';
import 'package:downloader/domain/download_request.dart';
import 'package:downloader/domain/media_info.dart';
import 'package:flutter_test/flutter_test.dart';

DownloadJob _roundTrip(DownloadJob job) => DownloadJob.fromJson(
  jsonDecode(jsonEncode(job.toJson())) as Map<String, dynamic>,
);

void main() {
  test('a direct job survives storage', () {
    final DownloadRequest request = DownloadRequest(
      url: 'https://cdn.example.com/a.mp4?x=1',
      suggestedFileName: 'a.mp4',
      detectedAt: DateTime(2026, 12, 27, 10, 30),
      headers: const <String, String>{'Referer': 'https://example.com/'},
      title: 'A',
      contentLength: 5,
      qualityLabel: '720p',
      kind: VideoKind.hls,
      contentType: 'video/mp4',
    );
    final DownloadJob job =
        _roundTrip(DirectDownloadJob(id: '1', request: request));
    expect(job, isA<DirectDownloadJob>());
    expect(job.id, '1');
    expect(job.displayName, 'a.mp4');
    expect((job as DirectDownloadJob).request, request);
  });

  test('a yt-dlp job survives storage', () {
    final DownloadJob job = _roundTrip(
      const MediaDownloadJob(
        id: '2',
        title: 'عنوان',
        pageUrl: 'https://p.example.com',
        infoFilePath: '/c/info.json',
        formatSelector: '137+140/b',
        kind: MediaOptionKind.audio,
      ),
    );
    final MediaDownloadJob media = job as MediaDownloadJob;
    expect(media.id, '2');
    expect(media.displayName, 'عنوان');
    expect(media.pageUrl, 'https://p.example.com');
    expect(media.infoFilePath, '/c/info.json');
    expect(media.formatSelector, '137+140/b');
    expect(media.kind, MediaOptionKind.audio);
  });
}
