import 'dart:async';

import 'package:downloader/domain/i_engine_updater.dart';
import 'package:flutter/material.dart';

/// Bottom sheet showing the yt-dlp version and updating it.
class DownloaderSettingsSheet extends StatefulWidget {
  /// Creates the settings sheet.
  const DownloaderSettingsSheet({super.key, required this.updater});

  /// Reports and updates the extraction engine.
  final IEngineUpdater updater;

  /// Opens the sheet over [context].
  static Future<void> show(
    BuildContext context, {
    required IEngineUpdater updater,
  }) => showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    builder: (_) => DownloaderSettingsSheet(updater: updater),
  );

  @override
  State<DownloaderSettingsSheet> createState() =>
      _DownloaderSettingsSheetState();
}

class _DownloaderSettingsSheetState extends State<DownloaderSettingsSheet> {
  String _version = 'yt-dlp …';
  String? _result;
  bool _updating = false;

  @override
  void initState() {
    super.initState();
    unawaited(_loadVersion());
  }

  Future<String?> _loadVersion() async {
    String? version;
    try {
      version = await widget.updater.version();
    } catch (_) {}
    if (mounted) {
      setState(
        () => _version = version == null
            ? 'yt-dlp is not available on this device'
            : 'yt-dlp $version',
      );
    }
    return version;
  }

  Future<void> _update() async {
    setState(() {
      _updating = true;
      _result = null;
    });
    String result;
    try {
      result = switch (await widget.updater.update()) {
        EngineUpdate.updated => 'yt-dlp updated to ${await _loadVersion()}',
        EngineUpdate.alreadyLatest => 'yt-dlp is up to date',
      };
    } on EngineBusyException {
      result = 'Wait for the current download to finish, then update.';
    } catch (_) {
      result = 'Update failed. Check your internet and try again.';
    }
    if (!mounted) return;
    setState(() {
      _updating = false;
      _result = result;
    });
  }

  @override
  Widget build(BuildContext context) {
    final String? result = _result;
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Text(
              'Downloader settings',
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const SizedBox(height: 12),
            Text(_version),
            const SizedBox(height: 12),
            FilledButton.tonal(
              onPressed: _updating ? null : () => unawaited(_update()),
              child: Text(_updating ? 'Updating…' : 'Update yt-dlp'),
            ),
            if (result != null) ...<Widget>[
              const SizedBox(height: 12),
              Text(result),
            ],
          ],
        ),
      ),
    );
  }
}
