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
    final DownloadJob job = _roundTrip(
      DirectDownloadJob(
        id: '1',
        request: request,
        pageUrl: 'https://example.com/watch/1',
      ),
    );
    expect(job, isA<DirectDownloadJob>());
    expect(job.id, '1');
    expect(job.displayName, 'a.mp4');
    final DirectDownloadJob direct = job as DirectDownloadJob;
    expect(direct.request, request);
    expect(direct.pageUrl, 'https://example.com/watch/1');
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
        videoKey: 'youtube abc',
        thumbnailUrl: 'https://i.example.com/abc.jpg',
        durationMs: 212000,
        qualityLabel: 'Audio only',
      ),
    );
    final MediaDownloadJob media = job as MediaDownloadJob;
    expect(media.id, '2');
    expect(media.displayName, 'عنوان');
    expect(media.pageUrl, 'https://p.example.com');
    expect(media.infoFilePath, '/c/info.json');
    expect(media.formatSelector, '137+140/b');
    expect(media.kind, MediaOptionKind.audio);
    expect(media.videoKey, 'youtube abc');
    expect(media.thumbnailUrl, 'https://i.example.com/abc.jpg');
    expect(media.durationMs, 212000);
    expect(media.qualityLabel, 'Audio only');
  });

  test('old jobs without history fields still load', () {
    final DirectDownloadJob direct = DownloadJob.fromJson(<String, dynamic>{
      'type': 'direct',
      'id': 'old-d',
      'request': DownloadRequest(
        url: 'https://cdn.example.com/a.mp4',
        suggestedFileName: 'a.mp4',
        detectedAt: DateTime(2026),
      ).toJson(),
    }) as DirectDownloadJob;
    expect(direct.pageUrl, isNull);

    final MediaDownloadJob media = DownloadJob.fromJson(<String, dynamic>{
      'type': 'media',
      'id': 'old-m',
      'title': 't',
      'pageUrl': 'https://p.example.com',
      'infoFilePath': '/c/info.json',
      'formatSelector': 'b',
      'kind': 'video',
    }) as MediaDownloadJob;
    expect(media.videoKey, isNull);
    expect(media.thumbnailUrl, isNull);
    expect(media.durationMs, isNull);
    expect(media.qualityLabel, isNull);
  });
}
