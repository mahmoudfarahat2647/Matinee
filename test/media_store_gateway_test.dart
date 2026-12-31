import 'package:downloader/domain/i_saved_files.dart';
import 'package:downloader/domain/saved_file.dart';
import 'package:downloader/infrastructure/media_store_gateway.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const MethodChannel channel =
      MethodChannel('com.example.downloader/mediastore');

  late List<MethodCall> calls;
  late Object? Function(MethodCall call) handler;

  setUp(() {
    calls = <MethodCall>[];
    handler = (MethodCall call) => null;
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (MethodCall call) async {
      calls.add(call);
      return handler(call);
    });
  });

  tearDown(() {
    debugDefaultTargetPlatformOverride = null;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  group('MediaStoreGateway.saveToDownloads', () {
    test('returns the saved uri, renamed file name, size and mime type',
        () async {
      handler = (MethodCall call) {
        if (call.method == 'saveToDownloads') {
          return <String, Object?>{
            'uri': 'content://media/external/downloads/42',
            'fileName': 'clip (1).mp4',
            'sizeBytes': 12345,
            'mimeType': 'video/mp4',
          };
        }
        return 34;
      };

      final SavedFile saved = await MediaStoreGateway().saveToDownloads(
        '/tmp/clip.mp4',
        'clip.mp4',
      );

      expect(saved.uri, 'content://media/external/downloads/42');
      expect(saved.fileName, 'clip (1).mp4');
      expect(saved.sizeBytes, 12345);
      expect(saved.mimeType, 'video/mp4');
      final MethodCall saveCall =
          calls.singleWhere((MethodCall c) => c.method == 'saveToDownloads');
      expect(saveCall.arguments, <String, Object>{
        'tempPath': '/tmp/clip.mp4',
        'fileName': 'clip.mp4',
        'mimeType': 'video/mp4',
      });
    });

    test('keeps the saved uri when Android cannot return name or size',
        () async {
      handler = (MethodCall call) {
        if (call.method == 'saveToDownloads') {
          return <String, Object?>{
            'uri': 'content://media/external/downloads/99',
            'fileName': null,
            'sizeBytes': null,
            'mimeType': 'audio/mp4',
          };
        }
        return 34;
      };

      final SavedFile saved = await MediaStoreGateway().saveToDownloads(
        '/tmp/song.m4a',
        'song.m4a',
      );

      expect(saved.uri, 'content://media/external/downloads/99');
      expect(saved.fileName, isNull);
      expect(saved.sizeBytes, isNull);
      expect(saved.mimeType, 'audio/mp4');
    });

    test('uses the platform channel on Android 7 to 9 so the file is scanned',
        () async {
      handler = (MethodCall call) {
        if (call.method == 'getSdkVersion') return 26;
        if (call.method == 'saveToDownloads') {
          return <String, Object?>{
            'uri': '/storage/emulated/0/Download/Matinee/clip.mp4',
            'fileName': 'clip.mp4',
            'sizeBytes': 4096,
            'mimeType': 'video/mp4',
          };
        }
        return null;
      };

      final SavedFile saved = await MediaStoreGateway().saveToDownloads(
        '/tmp/clip.mp4',
        'clip.mp4',
      );

      expect(saved.uri, '/storage/emulated/0/Download/Matinee/clip.mp4');
      expect(saved.fileName, 'clip.mp4');
      expect(saved.sizeBytes, 4096);
      expect(calls.map((MethodCall c) => c.method), contains('saveToDownloads'));
    });

    test('throws when the channel returns no uri', () async {
      handler = (MethodCall call) => <String, Object?>{'uri': ''};

      expect(
        () => MediaStoreGateway().saveToDownloads('/tmp/clip.mp4', 'clip.mp4'),
        throwsA(isA<PlatformException>()),
      );
    });
  });

  group('MediaStoreGateway.saveThumbnail', () {
    test('returns the local thumbnail path from the channel', () async {
      handler = (MethodCall call) {
        expect(call.method, 'saveThumbnail');
        expect(call.arguments, <String, Object?>{
          'jobId': 'job-1',
          'savedUri': 'content://media/external/downloads/42',
          'mimeType': 'video/mp4',
          'thumbnailUrl': 'https://i.example.com/thumb.jpg',
        });
        return '/data/user/0/com.example.downloader/files/thumbnails/job-1.jpg';
      };

      final String? path = await MediaStoreGateway().saveThumbnail(
        jobId: 'job-1',
        savedUri: 'content://media/external/downloads/42',
        mimeType: 'video/mp4',
        thumbnailUrl: 'https://i.example.com/thumb.jpg',
      );

      expect(
        path,
        '/data/user/0/com.example.downloader/files/thumbnails/job-1.jpg',
      );
    });

    test('returns null instead of throwing when thumbnail creation fails',
        () async {
      handler = (MethodCall call) =>
          throw PlatformException(code: 'THUMB_FAILED', message: 'boom');

      final String? path = await MediaStoreGateway().saveThumbnail(
        jobId: 'job-2',
        savedUri: 'content://media/external/downloads/43',
        mimeType: 'audio/mp4',
      );

      expect(path, isNull);
    });

    test('asks for an http picture over https, which Android allows', () async {
      await MediaStoreGateway().saveThumbnail(
        jobId: 'job-3',
        savedUri: 'content://media/external/downloads/44',
        thumbnailUrl: ' HTTP://cdn.example.com/cover.jpg?u=http://a ',
      );

      expect(
        (calls.single.arguments as Map<Object?, Object?>)['thumbnailUrl'],
        'https://cdn.example.com/cover.jpg?u=http://a',
      );
    });
  });

  group('MediaStoreGateway.open', () {
    test('sends openFile and maps opened, no_app, and failed outcomes',
        () async {
      handler = (MethodCall call) {
        expect(call.method, 'openFile');
        expect(call.arguments, <String, Object?>{
          'uri': 'content://media/external/downloads/42',
          'fileName': 'clip.mp4',
          'mimeType': 'video/mp4',
        });
        return 'opened';
      };

      final OpenFileResult opened = await MediaStoreGateway().open(
        'content://media/external/downloads/42',
        fileName: 'clip.mp4',
        mimeType: 'video/mp4',
      );
      expect(opened, OpenFileResult.opened);

      handler = (MethodCall call) => 'no_app';
      final OpenFileResult noApp = await MediaStoreGateway().open(
        '/storage/emulated/0/Download/Matinee/clip.mp4',
        fileName: 'clip.mp4',
      );
      expect(noApp, OpenFileResult.noApp);

      handler = (MethodCall call) =>
          throw PlatformException(code: 'ERR', message: 'boom');
      final OpenFileResult failed = await MediaStoreGateway().open(
        'content://media/external/downloads/42',
      );
      expect(failed, OpenFileResult.failed);
    });

    test('names the type of a file saved by path, as the save did', () async {
      final Map<String, String?> sent = <String, String?>{};
      handler = (MethodCall call) {
        final Map<Object?, Object?> args =
            call.arguments as Map<Object?, Object?>;
        sent[args['uri']! as String] = args['mimeType'] as String?;
        return 'opened';
      };
      const String folder = '/storage/emulated/0/Download/Matinee';
      for (final String name in <String>['a.ts', 'فيديو 50% #1.webm', 'b.m4a', 'c']) {
        await MediaStoreGateway().open('$folder/$name', fileName: name);
      }
      await MediaStoreGateway().open(
        'content://media/external/downloads/1',
        fileName: 'a.ts',
      );
      expect(sent, <String, String?>{
        '$folder/a.ts': 'video/mp2t',
        '$folder/فيديو 50% #1.webm': 'video/webm',
        '$folder/b.m4a': 'audio/mp4',
        // Left to Android, which knows the type of its own rows.
        '$folder/c': null,
        'content://media/external/downloads/1': null,
      });
    });

    test('maps missing outcome from openFile', () async {
      handler = (MethodCall call) => 'missing';
      final OpenFileResult missing = await MediaStoreGateway().open(
        'content://media/external/downloads/42',
      );
      expect(missing, OpenFileResult.missing);
    });
  });

  group('MediaStoreGateway.share', () {
    test('sends shareFile and maps shared, missing, and failed outcomes',
        () async {
      handler = (MethodCall call) {
        expect(call.method, 'shareFile');
        expect(call.arguments, <String, Object?>{
          'uri': 'content://media/external/downloads/42',
          'fileName': 'clip.mp4',
          'mimeType': 'video/mp4',
        });
        return 'shared';
      };

      expect(
        await MediaStoreGateway().share(
          'content://media/external/downloads/42',
          fileName: 'clip.mp4',
          mimeType: 'video/mp4',
        ),
        ShareFileResult.shared,
      );

      handler = (MethodCall call) => 'missing';
      expect(
        await MediaStoreGateway().share(
          '/storage/emulated/0/Download/Matinee/clip.mp4',
          fileName: 'clip.mp4',
        ),
        ShareFileResult.missing,
      );

      handler = (MethodCall call) =>
          throw PlatformException(code: 'ERR', message: 'boom');
      expect(
        await MediaStoreGateway().share(
          'content://media/external/downloads/42',
        ),
        ShareFileResult.failed,
      );
    });
  });

  group('MediaStoreGateway.delete', () {
    test('sends deleteFile and maps deleted, not_deleted, and failed',
        () async {
      handler = (MethodCall call) {
        expect(call.method, 'deleteFile');
        expect(call.arguments, <String, Object?>{
          'uri': 'content://media/external/downloads/42',
        });
        return 'deleted';
      };
      expect(
        await MediaStoreGateway().delete(
          'content://media/external/downloads/42',
        ),
        DeleteFileResult.deleted,
      );

      handler = (MethodCall call) => 'not_deleted';
      expect(
        await MediaStoreGateway().delete(
          'content://media/external/downloads/42',
        ),
        DeleteFileResult.notDeleted,
      );

      handler = (MethodCall call) =>
          throw PlatformException(code: 'ERR', message: 'boom');
      expect(
        await MediaStoreGateway().delete(
          'content://media/external/downloads/42',
        ),
        DeleteFileResult.failed,
      );
    });
  });

  group('MediaStoreGateway.checkAll', () {
    test('returns empty map without calling channel when list is empty',
        () async {
      final Map<String, SavedFileCheck> result =
          await MediaStoreGateway().checkAll(const <String>[]);
      expect(result, isEmpty);
      expect(calls, isEmpty);
    });

    test('maps exists, missing, unknown, and renamed metadata', () async {
      handler = (MethodCall call) {
        expect(call.method, 'checkFiles');
        expect(call.arguments, <String, Object>{
          'uris': <String>['u1', 'u2', 'u3', 'u4'],
        });
        return <String, Object?>{
          'u1': <String, Object?>{
            'status': 'exists',
            'fileName': 'renamed.mp4',
            'sizeBytes': 54321,
          },
          'u2': <String, Object?>{'status': 'missing'},
          'u3': <String, Object?>{'status': 'unknown'},
          // u4 omitted -> unknown
        };
      };

      final Map<String, SavedFileCheck> result =
          await MediaStoreGateway().checkAll(
        const <String>['u1', 'u2', 'u3', 'u4'],
      );
      expect(result['u1']?.status, SavedFileStatus.exists);
      expect(result['u1']?.fileName, 'renamed.mp4');
      expect(result['u1']?.sizeBytes, 54321);
      expect(result['u2']?.status, SavedFileStatus.missing);
      expect(result['u3']?.status, SavedFileStatus.unknown);
      expect(result['u4']?.status, SavedFileStatus.unknown);
    });

    test('marks every uri unknown, never missing, when checkFiles throws',
        () async {
      handler = (MethodCall call) =>
          throw PlatformException(code: 'ERR', message: 'boom');

      final Map<String, SavedFileCheck> result =
          await MediaStoreGateway().checkAll(const <String>['u1', 'u2']);
      expect(result['u1']?.status, SavedFileStatus.unknown);
      expect(result['u2']?.status, SavedFileStatus.unknown);
    });
  });
}
