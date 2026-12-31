import 'dart:async';

import 'package:downloader/domain/i_browser_data.dart';
import 'package:downloader/domain/i_engine_updater.dart';
import 'package:downloader/domain/i_notification_settings.dart';
import 'package:downloader/domain/i_settings_store.dart';
import 'package:downloader/domain/i_unfinished_files.dart';
import 'package:downloader/domain/preferred_quality.dart';
import 'package:downloader/domain/saved_video_format.dart';
import 'package:downloader/presentation/settings/licenses_page.dart';
import 'package:downloader/presentation/theme/matinee_theme.dart';
import 'package:flutter/material.dart';

/// Settings for downloads, look, cleanup, updates and about.
class SettingsScreen extends StatefulWidget {
  const SettingsScreen({
    super.key,
    this.settingsStore,
    this.engineUpdater,
    this.unfinishedFiles,
    this.browserData,
    this.notificationSettings,
    this.onThemeChanged,
    this.onBrowserDataCleared,
    this.busyRetryDelay = const Duration(seconds: 2),
  });

  final ISettingsStore? settingsStore;
  final IEngineUpdater? engineUpdater;
  final IUnfinishedFiles? unfinishedFiles;
  final IBrowserData? browserData;
  final INotificationSettings? notificationSettings;

  /// Called after a new theme is saved so the app can apply it at once.
  final ValueChanged<AppTheme>? onThemeChanged;

  /// Called after browser data was cleared so the Browser tab can refresh.
  final VoidCallback? onBrowserDataCleared;

  /// Wait before asking a busy video engine to update again.
  final Duration busyRetryDelay;

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen>
    with WidgetsBindingObserver {
  PreferredQuality _quality = PreferredQuality.ask;
  AppTheme _theme = AppTheme.dark;

  String? _version;
  bool _versionFailed = false;
  bool _updating = false;
  String? _updateResult;
  bool _updateFailed = false;
  int _updateGeneration = 0;

  int _unfinishedBytes = 0;
  bool _unfinishedLoaded = false;
  bool _clearingUnfinished = false;

  bool _notificationsEnabled = false;
  bool _clearingBrowserData = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(_loadSettings());
    unawaited(_loadVersion());
    unawaited(_loadUnfinishedSize());
    unawaited(_loadNotifications());
  }

  @override
  void dispose() {
    _updateGeneration++;
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) unawaited(_loadNotifications());
  }

  Future<void> _loadSettings() async {
    final ISettingsStore? store = widget.settingsStore;
    if (store == null) return;
    PreferredQuality quality = PreferredQuality.ask;
    AppTheme theme = AppTheme.dark;
    try {
      quality = await store.getPreferredQuality();
    } catch (_) {}
    try {
      theme = await store.getTheme();
    } catch (_) {}
    if (!mounted) return;
    setState(() {
      _quality = quality;
      _theme = theme;
    });
  }

  Future<void> _selectQuality(PreferredQuality quality) async {
    if (_quality == quality) return;
    final ISettingsStore? store = widget.settingsStore;
    if (store != null) {
      try {
        await store.setPreferredQuality(quality);
      } catch (_) {
        return;
      }
    }
    if (!mounted) return;
    setState(() => _quality = quality);
  }

  Future<void> _selectTheme(AppTheme theme) async {
    if (_theme == theme) return;
    final ISettingsStore? store = widget.settingsStore;
    if (store != null) {
      try {
        await store.setTheme(theme);
      } catch (_) {
        return;
      }
    }
    if (!mounted) return;
    setState(() => _theme = theme);
    widget.onThemeChanged?.call(theme);
  }

  Future<void> _loadVersion() async {
    final IEngineUpdater? updater = widget.engineUpdater;
    if (updater == null) return;
    String? version;
    try {
      version = await updater.version();
    } catch (_) {}
    if (!mounted) return;
    setState(() {
      _version = version;
      _versionFailed = version == null;
    });
  }

  Future<void> _checkForUpdates() async {
    final IEngineUpdater? updater = widget.engineUpdater;
    if (updater == null || _updating) return;
    final int generation = ++_updateGeneration;
    setState(() {
      _updating = true;
      _updateResult = null;
      _updateFailed = false;
    });
    while (mounted && generation == _updateGeneration) {
      try {
        final EngineUpdate outcome = await updater.update();
        if (!mounted || generation != _updateGeneration) return;
        if (outcome == EngineUpdate.updated) {
          await _loadVersion();
          if (!mounted || generation != _updateGeneration) return;
          final String? version = _version;
          setState(() {
            _updating = false;
            _updateResult = version == null
                ? 'Updated'
                : 'Updated to $version';
          });
        } else {
          setState(() {
            _updating = false;
            _updateResult = 'Up to date';
          });
        }
        return;
      } on EngineBusyException {
        if (!mounted || generation != _updateGeneration) return;
        await Future<void>.delayed(widget.busyRetryDelay);
      } catch (_) {
        if (!mounted || generation != _updateGeneration) return;
        setState(() {
          _updating = false;
          _updateResult = 'Couldn’t update. Check your internet.';
          _updateFailed = true;
        });
        return;
      }
    }
  }

  Future<void> _loadUnfinishedSize() async {
    final IUnfinishedFiles? files = widget.unfinishedFiles;
    if (files == null) {
      if (mounted) setState(() => _unfinishedLoaded = true);
      return;
    }
    int bytes = 0;
    try {
      bytes = await files.sizeBytes();
    } catch (_) {}
    if (!mounted) return;
    setState(() {
      _unfinishedBytes = bytes;
      _unfinishedLoaded = true;
    });
  }

  Future<void> _clearUnfinished() async {
    final IUnfinishedFiles? files = widget.unfinishedFiles;
    if (files == null || _clearingUnfinished || _unfinishedBytes <= 0) return;
    final int cleared = _unfinishedBytes;
    setState(() => _clearingUnfinished = true);
    try {
      await files.clear();
    } catch (_) {
      if (mounted) setState(() => _clearingUnfinished = false);
      return;
    }
    int remaining = 0;
    try {
      remaining = await files.sizeBytes();
    } catch (_) {}
    if (!mounted) return;
    setState(() {
      _clearingUnfinished = false;
      _unfinishedBytes = remaining;
      _unfinishedLoaded = true;
    });
    final String? size = _formatSize(cleared);
    if (size != null) _showSnack('$size cleared');
  }

  Future<void> _loadNotifications() async {
    final INotificationSettings? settings = widget.notificationSettings;
    if (settings == null) return;
    bool enabled = false;
    try {
      enabled = await settings.areEnabled();
    } catch (_) {}
    if (!mounted) return;
    setState(() => _notificationsEnabled = enabled);
  }

  Future<void> _openNotifications() async {
    final INotificationSettings? settings = widget.notificationSettings;
    if (settings == null) return;
    try {
      await settings.openSettings();
    } catch (_) {}
    await _loadNotifications();
  }

  Future<void> _confirmClearBrowserData() async {
    if (widget.browserData == null || _clearingBrowserData) return;
    final bool? confirmed = await showDialog<bool>(
      context: context,
      builder: (BuildContext dialogContext) => AlertDialog(
        title: const Text('Clear browser data?'),
        content: const Text(
          'Recent sites go away, and websites sign you out. Your videos stay.',
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Cancel'),
          ),
          TextButton(
            key: const Key('confirm-clear-browser-data'),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('Clear'),
          ),
        ],
      ),
    );
    if (!mounted || confirmed != true) return;
    setState(() => _clearingBrowserData = true);
    try {
      await widget.browserData!.clear();
    } catch (_) {
      if (mounted) setState(() => _clearingBrowserData = false);
      return;
    }
    if (!mounted) return;
    setState(() => _clearingBrowserData = false);
    widget.onBrowserDataCleared?.call();
    _showSnack('Browser data cleared');
  }

  void _showSnack(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..clearSnackBars()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  static String? _formatSize(int bytes) {
    final String? formatted = SavedVideoFormat.formatFileSize(bytes);
    if (formatted == null) return null;
    for (final String unit in const <String>['MB', 'GB']) {
      final String suffix = '.0 $unit';
      if (formatted.endsWith(suffix)) {
        return '${formatted.substring(0, formatted.length - suffix.length)} $unit';
      }
    }
    return formatted;
  }

  static String _qualityLabel(PreferredQuality quality) => switch (quality) {
    PreferredQuality.ask => '',
    PreferredQuality.great => '1080p',
    PreferredQuality.good => '720p',
    PreferredQuality.small => '480p',
    PreferredQuality.sound => 'Sound',
  };

  String get _qualitySubtitle {
    if (_quality == PreferredQuality.ask) {
      return 'Matinee shows the choices for every video.';
    }
    return '${_qualityLabel(_quality)}. If a video doesn’t have it, you get the next one down.';
  }

  String get _unfinishedSubtitle {
    if (!_unfinishedLoaded) return 'Loading…';
    if (_unfinishedBytes <= 0) return 'Nothing to clear.';
    final String size = _formatSize(_unfinishedBytes) ?? '$_unfinishedBytes B';
    return '$size from downloads that failed';
  }

  @override
  Widget build(BuildContext context) {
    final TextTheme text = Theme.of(context).textTheme;
    final IEngineUpdater? updater = widget.engineUpdater;
    final String versionText = _version != null
        ? 'yt-dlp $_version'
        : (_versionFailed ? 'yt-dlp is not available on this device' : 'yt-dlp …');
    return Scaffold(
      appBar: AppBar(
        title: const Text('Settings'),
        backgroundColor: Theme.of(context).scaffoldBackgroundColor,
        surfaceTintColor: Colors.transparent,
      ),
      body: ListView(
        padding: const EdgeInsets.only(bottom: 32),
        children: <Widget>[
          _section(text, 'Downloads'),
          _choiceSetting(
            title: 'Preferred quality',
            subtitle: _qualitySubtitle,
            children: <Widget>[
              for (final PreferredQuality quality in PreferredQuality.values)
                _SelectChip(
                  label: switch (quality) {
                    PreferredQuality.ask => 'Ask',
                    PreferredQuality.great => 'Great',
                    PreferredQuality.good => 'Good',
                    PreferredQuality.small => 'Small',
                    PreferredQuality.sound => 'Sound',
                  },
                  selected: _quality == quality,
                  onTap: () => unawaited(_selectQuality(quality)),
                ),
            ],
          ),
          ListTile(
            contentPadding: const EdgeInsets.symmetric(horizontal: 20),
            title: const Text('Saved in'),
            trailing: Text(
              'Downloads/Matinee',
              style: text.bodyMedium?.copyWith(
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
          ),
          _section(text, 'Watching and look'),
          _choiceSetting(
            title: 'Theme',
            children: <Widget>[
              _SelectChip(
                label: 'Auto',
                selected: _theme == AppTheme.auto,
                onTap: () => unawaited(_selectTheme(AppTheme.auto)),
              ),
              _SelectChip(
                label: 'Dark',
                selected: _theme == AppTheme.dark,
                onTap: () => unawaited(_selectTheme(AppTheme.dark)),
              ),
              _SelectChip(
                label: 'Light',
                selected: _theme == AppTheme.light,
                onTap: () => unawaited(_selectTheme(AppTheme.light)),
              ),
            ],
          ),
          ListTile(
            contentPadding: const EdgeInsets.symmetric(horizontal: 20),
            title: const Text('Notifications'),
            subtitle: Text(
              _notificationsEnabled
                  ? 'Progress, and questions that need you.'
                  : 'You won’t see progress or questions',
            ),
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Text(_notificationsEnabled ? 'On' : 'Off'),
                const SizedBox(width: 4),
                Icon(
                  Icons.chevron_right,
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ],
            ),
            onTap: widget.notificationSettings == null
                ? null
                : () => unawaited(_openNotifications()),
          ),
          _section(text, 'Clean up'),
          ListTile(
            contentPadding: const EdgeInsets.symmetric(horizontal: 20),
            title: const Text('Unfinished files'),
            subtitle: Text(_unfinishedSubtitle),
            trailing: TextButton(
              key: const Key('clear-unfinished'),
              onPressed:
                  _unfinishedLoaded &&
                      _unfinishedBytes > 0 &&
                      !_clearingUnfinished &&
                      widget.unfinishedFiles != null
                  ? () => unawaited(_clearUnfinished())
                  : null,
              child: const Text('Clear'),
            ),
          ),
          ListTile(
            contentPadding: const EdgeInsets.symmetric(horizontal: 20),
            title: const Text('Browser data'),
            subtitle: const Text('Recent sites and sign-ins.'),
            trailing: TextButton(
              key: const Key('clear-browser-data'),
              onPressed:
                  widget.browserData != null && !_clearingBrowserData
                  ? () => unawaited(_confirmClearBrowserData())
                  : null,
              child: const Text('Clear'),
            ),
          ),
          _section(text, 'Updates'),
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 8, 20, 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text('Matinee and video engine', style: text.bodyLarge),
                const SizedBox(height: 4),
                Text(
                  versionText,
                  style: text.bodyMedium?.copyWith(
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 12),
                FilledButton.tonal(
                  key: const Key('check-for-updates'),
                  onPressed: updater == null || _updating
                      ? null
                      : () => unawaited(_checkForUpdates()),
                  child: Text(_updating ? 'Checking…' : 'Check for updates'),
                ),
                if (_updateResult != null) ...<Widget>[
                  const SizedBox(height: 12),
                  Row(
                    children: <Widget>[
                      Expanded(
                        child: Text(
                          _updateResult!,
                          style: text.bodyMedium,
                        ),
                      ),
                      if (_updateFailed)
                        TextButton(
                          key: const Key('retry-update'),
                          onPressed: _updating
                              ? null
                              : () => unawaited(_checkForUpdates()),
                          child: const Text('Retry'),
                        ),
                    ],
                  ),
                ],
              ],
            ),
          ),
          _section(text, 'About'),
          ListTile(
            contentPadding: const EdgeInsets.symmetric(horizontal: 20),
            title: const Text('Licenses and source code'),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => Navigator.of(context).push<void>(
              MaterialPageRoute<void>(
                builder: (_) => const LicensesPage(),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _section(TextTheme text, String title) => Padding(
    padding: const EdgeInsets.fromLTRB(20, 24, 20, 4),
    child: Text(
      title,
      style: text.labelLarge?.copyWith(
        color: Theme.of(context).colorScheme.primary,
        fontWeight: FontWeight.w700,
      ),
    ),
  );

  Widget _choiceSetting({
    required String title,
    String? subtitle,
    required List<Widget> children,
  }) {
    final TextTheme text = Theme.of(context).textTheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 8, 20, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text(title, style: text.bodyLarge),
          if (subtitle != null) ...<Widget>[
            const SizedBox(height: 4),
            Text(
              subtitle,
              style: text.bodyMedium?.copyWith(
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
          ],
          const SizedBox(height: 10),
          Wrap(spacing: 6, runSpacing: 6, children: children),
        ],
      ),
    );
  }
}

class _SelectChip extends StatelessWidget {
  const _SelectChip({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final ColorScheme colors = Theme.of(context).colorScheme;
    return Semantics(
      button: true,
      selected: selected,
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: onTap,
        child: Container(
          constraints: const BoxConstraints(
            minWidth: MatineeTheme.minTapTarget,
            minHeight: MatineeTheme.minTapTarget,
          ),
          alignment: Alignment.center,
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
          decoration: BoxDecoration(
            color: selected ? colors.primary : Colors.transparent,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: selected ? colors.primary : colors.outline,
            ),
          ),
          child: Text(
            label,
            style: Theme.of(context).textTheme.labelLarge?.copyWith(
              color: selected ? colors.onPrimary : colors.onSurface,
            ),
          ),
        ),
      ),
    );
  }
}
