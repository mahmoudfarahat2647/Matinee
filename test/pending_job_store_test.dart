import 'dart:io';

import 'package:downloader/domain/download_job.dart';
import 'package:downloader/domain/media_info.dart';
import 'package:downloader/infrastructure/pending_job_store.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late Directory dir;
  late PendingJobStore store;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('jobs');
    store = PendingJobStore(directory: () async => dir);
  });
  tearDown(() => dir.deleteSync(recursive: true));

  test('jobs are read back as they were written', () async {
    await store.save(<DownloadJob>[
      const MediaDownloadJob(
        id: '1',
        title: 'عنوان',
        pageUrl: 'p',
        infoFilePath: 'i',
        formatSelector: 'b',
        kind: MediaOptionKind.audio,
      ),
    ]);
    final List<DownloadJob> jobs = await store.load();
    expect(jobs.single.toJson()['title'], 'عنوان');
    await store.save(<DownloadJob>[]);
    expect(await store.load(), isEmpty);
  });

  test('a missing or damaged file means no jobs', () async {
    expect(await store.load(), isEmpty);
    for (final String text in <String>['{', '{}', '[{"type":"new"}]']) {
      File('${dir.path}/pending_downloads.json').writeAsStringSync(text);
      expect(await store.load(), isEmpty);
    }
  });
}
