import 'package:downloader/domain/i_engine_updater.dart';
import 'package:downloader/presentation/widgets/downloader_settings_sheet.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class _FakeUpdater implements IEngineUpdater {
  String installed = '2026.12.12';
  bool broken = false;
  Future<EngineUpdate> Function() onUpdate = () async =>
      EngineUpdate.alreadyLatest;

  @override
  Future<String> version() async =>
      broken ? throw StateError('no engine') : installed;

  @override
  Future<EngineUpdate> update() => onUpdate();
}

void main() {
  late _FakeUpdater updater;

  Future<void> open(WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: DownloaderSettingsSheet(updater: updater)),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> tapUpdate(WidgetTester tester) async {
    await tester.tap(find.text('Update yt-dlp'));
    await tester.pumpAndSettle();
  }

  setUp(() => updater = _FakeUpdater());

  testWidgets('shows the engine version', (WidgetTester tester) async {
    await open(tester);
    expect(find.text('yt-dlp 2026.12.12'), findsOneWidget);
  });

  testWidgets('says when the engine cannot run', (WidgetTester tester) async {
    updater.broken = true;
    await open(tester);
    expect(
      find.text('yt-dlp is not available on this device'),
      findsOneWidget,
    );
  });

  testWidgets('shows the new version after an update', (
    WidgetTester tester,
  ) async {
    updater.onUpdate = () async {
      updater.installed = '2027.01.02';
      return EngineUpdate.updated;
    };
    await open(tester);
    await tapUpdate(tester);
    expect(find.text('yt-dlp 2027.01.02'), findsOneWidget);
    expect(find.text('yt-dlp updated to 2027.01.02'), findsOneWidget);
  });

  testWidgets('says when there is nothing newer', (WidgetTester tester) async {
    await open(tester);
    await tapUpdate(tester);
    expect(find.text('yt-dlp is up to date'), findsOneWidget);
  });

  testWidgets('says when the update failed', (WidgetTester tester) async {
    updater.onUpdate = () async => throw StateError('offline');
    await open(tester);
    await tapUpdate(tester);
    expect(
      find.text('Update failed. Check your internet and try again.'),
      findsOneWidget,
    );
  });

  testWidgets('says when a download is using the engine', (
    WidgetTester tester,
  ) async {
    updater.onUpdate = () async => throw const EngineBusyException();
    await open(tester);
    await tapUpdate(tester);
    expect(
      find.text('Wait for the current download to finish, then update.'),
      findsOneWidget,
    );
  });
}
