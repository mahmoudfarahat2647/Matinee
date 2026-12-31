import 'dart:async';

import 'package:downloader/domain/app_update.dart';
import 'package:downloader/domain/i_browser_data.dart';
import 'package:downloader/domain/i_engine_updater.dart';
import 'package:downloader/domain/i_notification_settings.dart';
import 'package:downloader/domain/i_settings_store.dart';
import 'package:downloader/domain/i_unfinished_files.dart';
import 'package:downloader/domain/preferred_quality.dart';
import 'package:downloader/domain/saved_video_format.dart';
import 'package:downloader/presentation/theme/matinee_theme.dart';
import 'package:downloader/presentation/updates/app_update_controller.dart';
import 'package:flutter/material.dart';

import 'licenses_page.dart';

/// Settings for downloads, look, cleanup, updates and about.
class SettingsScreen extends StatefulWidget {
  /// Creates the screen; a setting without its service cannot be used.
  const SettingsScreen({
    super.key,
    this.settingsStore,
    this.engineUpdater,
    this.appUpdate,
    this.unfinishedFiles,
    this.browserData,
    this.notificationSettings,
    this.onThemeChanged,
    this.onBrowserDataCleared,
    this.onMessage,
    this.isDownloadRunning,
    this.busyRetryDelay = const Duration(seconds: 2),
  });

  /// Keeps the preferred quality and the theme.
  final ISettingsStore? settingsStore;

  /// Checks for a newer video engine and installs it.
  final IEngineUpdater? engineUpdater;

  /// Shared controller for checking, downloading, and installing app updates.
  final AppUpdateController? appUpdate;

  /// Measures and clears what failed downloads left.
  final IUnfinishedFiles? unfinishedFiles;

  /// Clears what the in-app browser keeps.
  final IBrowserData? browserData;

  /// Reads and opens Android's notification settings.
  final INotificationSettings? notificationSettings;

  /// Called after a new theme is saved so the app can apply it at once.
  final ValueChanged<AppTheme>? onThemeChanged;

  /// Called after browser data, or a part of it, was cleared so the Browser tab
  /// can refresh.
  final VoidCallback? onBrowserDataCleared;

  /// Shows a short message without losing a Retry offer that is on screen.
  final ValueChanged<String>? onMessage;

  /// Whether a download is using the video engine right now.
  final bool Function()? isDownloadRunning;

  /// Wait before asking a busy video engine to update again.
  final Duration busyRetryDelay;

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen>
    with WidgetsBindingObserver {
  /// Null until the stored choice is known or another one is made.
  PreferredQuality? _quality;
  AppTheme? _theme;

  String? _version;
  bool _versionFailed = false;
  bool _updating = false;
  String? _updateResult;
  bool _updateFailed = false;
  int _updateGeneration = 0;

  int _unfinishedBytes = 0;
  bool _unfinishedLoaded = false;
  bool _clearingUnfinished = false;

  /// Null until Android has answered.
  bool? _notificationsEnabled;
  bool _clearingBrowserData = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(_loadSettings());
    unawaited(_loadVersion());
    unawaited(widget.appUpdate?.loadInstalledVersion());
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
    if (state == AppLifecycleState.resumed) {
      unawaited(_loadNotifications());
      unawaited(widget.appUpdate?.onResumed());
    }
  }

  Future<void> _loadSettings() async {
    final ISettingsStore? store = widget.settingsStore;
    PreferredQuality quality = PreferredQuality.ask;
    AppTheme theme = AppTheme.dark;
    try {
      quality = await store?.getPreferredQuality() ?? quality;
    } catch (_) {}
    try {
      theme = await store?.getTheme() ?? theme;
    } catch (_) {}
    if (!mounted) return;
    // A choice made meanwhile is newer than what was read.
    setState(() {
      _quality ??= quality;
      _theme ??= theme;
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
    final AppUpdateController? appUpdate = widget.appUpdate;
    if ((updater == null && appUpdate == null) || _updating) return;
    final int generation = ++_updateGeneration;
    setState(() {
      _updating = true;
      _updateResult = null;
      _updateFailed = false;
    });

    bool appOk = true;
    if (appUpdate != null) {
      appOk = await appUpdate.checkNow();
      if (!mounted || generation != _updateGeneration) return;
    }

    bool engineOk = true;
    String? engineResult;
    if (updater != null) {
      final (bool ok, String? message) = await _checkEngineUpdate(
        updater,
        generation,
      );
      if (!mounted || generation != _updateGeneration) return;
      engineOk = ok;
      engineResult = message;
    }

    final bool hasNewApp =
        appUpdate != null &&
        (appUpdate.state == AppUpdateState.available ||
            appUpdate.state == AppUpdateState.downloading ||
            appUpdate.state == AppUpdateState.downloaded);

    if (!appOk || !engineOk) {
      setState(() {
        _updating = false;
        _updateResult = 'Couldn’t update. Check your internet.';
        _updateFailed = true;
      });
      return;
    }

    setState(() {
      _updating = false;
      if (hasNewApp) {
        _updateResult = engineResult == 'Up to date' ? null : engineResult;
      } else {
        _updateResult = engineResult ?? 'Up to date';
      }
      _updateFailed = false;
    });
  }

  Future<(bool, String?)> _checkEngineUpdate(
    IEngineUpdater updater,
    int generation,
  ) async {
    while (mounted && generation == _updateGeneration) {
      try {
        final EngineUpdate outcome = await updater.update();
        if (!mounted || generation != _updateGeneration) {
          return (false, null);
        }
        if (outcome == EngineUpdate.updated) {
          await _loadVersion();
          if (!mounted || generation != _updateGeneration) {
            return (false, null);
          }
          final String? version = _version;
          return (true, version == null ? 'Updated' : 'Updated to $version');
        }
        return (true, 'Up to date');
      } on EngineBusyException {
        // Every try downloads the new engine before it hears that the old one
        // is in use, so a running download is waited for.
        do {
          await Future<void>.delayed(widget.busyRetryDelay);
          if (!mounted || generation != _updateGeneration) {
            return (false, null);
          }
        } while (widget.isDownloadRunning?.call() ?? false);
      } catch (_) {
        return (false, null);
      }
    }
    return (false, null);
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
    setState(() => _clearingUnfinished = true);
    int before = _unfinishedBytes;
    int remaining = before;
    try {
      // A download may have failed since the screen was opened.
      remaining = before = await files.sizeBytes();
      await files.clear();
      remaining = await files.sizeBytes();
    } catch (_) {}
    if (!mounted) return;
    setState(() {
      _clearingUnfinished = false;
      _unfinishedBytes = remaining;
    });
    final int cleared = before - remaining;
    if (cleared <= 0) return;
    widget.onMessage?.call('${_formatSize(cleared)} cleared');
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
    bool cleared = true;
    try {
      await widget.browserData!.clear();
    } catch (_) {
      cleared = false;
    }
    if (!mounted) return;
    setState(() => _clearingBrowserData = false);
    widget.onBrowserDataCleared?.call();
    if (cleared) widget.onMessage?.call('Browser data cleared');
  }

  static String _formatSize(int bytes) {
    final String formatted =
        SavedVideoFormat.formatFileSize(bytes) ?? '$bytes B';
    for (final String unit in const <String>['MB', 'GB']) {
      final String suffix = '.0 $unit';
      if (formatted.endsWith(suffix)) {
        return '${formatted.substring(0, formatted.length - suffix.length)} $unit';
      }
    }
    return formatted;
  }

  String get _qualitySubtitle {
    final PreferredQuality? quality = _quality;
    if (quality == null || quality == PreferredQuality.ask) {
      return 'Matinee shows the choices for every video.';
    }
    final int? height = quality.targetHeight;
    final String label = height == null ? 'Sound' : '${height}p';
    // Sound has nothing below it, so a video without it asks.
    final String otherwise = height == null
        ? 'Matinee shows the choices'
        : 'you get the next one down';
    return '$label. If a video doesn’t have it, $otherwise.';
  }

  String get _unfinishedSubtitle {
    // Empty while measuring; the line keeps its place.
    if (!_unfinishedLoaded) return '';
    if (_unfinishedBytes <= 0) return 'Nothing to clear.';
    return '${_formatSize(_unfinishedBytes)} from downloads that failed';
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
              _notificationsEnabled ?? true
                  ? 'Progress, and questions that need you.'
                  : 'You won’t see progress or questions',
            ),
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Text(switch (_notificationsEnabled) {
                  null => '',
                  true => 'On',
                  false => 'Off',
                }),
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
          _buildUpdatesSection(text, updater),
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

  Widget _buildUpdatesSection(TextTheme text, IEngineUpdater? updater) {
    final AppUpdateController? appUpdate = widget.appUpdate;
    final String versionText = _version != null
        ? 'yt-dlp $_version'
        : (_versionFailed
              ? 'yt-dlp is not available on this device'
              : 'yt-dlp …');
    final Widget content = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        if (appUpdate != null) ...<Widget>[
          Text('Matinee', style: text.bodyLarge),
          if (appUpdate.installedVersion != null) ...<Widget>[
            const SizedBox(height: 2),
            Text(
              appUpdate.installedVersion!,
              style: text.bodyMedium?.copyWith(
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
          ],
          const SizedBox(height: 12),
        ],
        if (updater != null || appUpdate == null) ...<Widget>[
          Text('Video engine', style: text.bodyLarge),
          const SizedBox(height: 4),
          Text(
            versionText,
            style: text.bodyMedium?.copyWith(
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 12),
        ],
        FilledButton.tonal(
          key: const Key('check-for-updates'),
          onPressed: (updater == null && appUpdate == null) || _updating
              ? null
              : () => unawaited(_checkForUpdates()),
          child: Text(_updating ? 'Checking…' : 'Check for updates'),
        ),
        if (appUpdate != null) _buildAppUpdateStatus(text, appUpdate),
        if (_updateResult != null) ...<Widget>[
          const SizedBox(height: 12),
          Row(
            children: <Widget>[
              Expanded(child: Text(_updateResult!, style: text.bodyMedium)),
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
    );

    final Widget body = appUpdate == null
        ? content
        : ListenableBuilder(
            listenable: appUpdate,
            builder: (BuildContext context, Widget? _) => content,
          );
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 8, 20, 12),
      child: body,
    );
  }

  Widget _buildAppUpdateStatus(TextTheme text, AppUpdateController appUpdate) {
    final AppUpdateInfo? release = appUpdate.availableRelease;
    if (release == null) return const SizedBox.shrink();
    final int percent = (appUpdate.downloadProgress * 100)
        .clamp(0, 100)
        .round();
    switch (appUpdate.state) {
      case AppUpdateState.available:
        return Padding(
          padding: const EdgeInsets.only(top: 12),
          child: Row(
            children: <Widget>[
              Expanded(
                child: Text(
                  '${release.version} is ready',
                  style: text.bodyMedium,
                ),
              ),
              TextButton(
                key: const Key('settings-app-update-download'),
                onPressed: () => unawaited(appUpdate.downloadUpdate()),
                child: const Text('Download'),
              ),
            ],
          ),
        );
      case AppUpdateState.downloading:
        return Padding(
          padding: const EdgeInsets.only(top: 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              Text(
                'Downloading ${release.version}, $percent%.',
                style: text.bodyMedium,
              ),
              const SizedBox(height: 6),
              ClipRRect(
                borderRadius: BorderRadius.circular(4),
                child: LinearProgressIndicator(
                  minHeight: 4,
                  value: appUpdate.downloadProgress,
                  backgroundColor: Theme.of(
                    context,
                  ).colorScheme.outlineVariant,
                  color: Theme.of(context).colorScheme.primary,
                ),
              ),
            ],
          ),
        );
      case AppUpdateState.downloaded:
        return Padding(
          padding: const EdgeInsets.only(top: 12),
          child: Row(
            children: <Widget>[
              Expanded(
                child: Text(
                  '${release.version} is downloaded',
                  style: text.bodyMedium,
                ),
              ),
              TextButton(
                key: const Key('settings-app-update-install'),
                onPressed: () => unawaited(appUpdate.installUpdate()),
                child: const Text('Install'),
              ),
            ],
          ),
        );
      case AppUpdateState.idle:
      case AppUpdateState.checking:
      case AppUpdateState.upToDate:
      case AppUpdateState.failed:
        return const SizedBox.shrink();
    }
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
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
          decoration: BoxDecoration(
            color: selected ? colors.primary : Colors.transparent,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: selected ? colors.primary : colors.outline,
            ),
          ),
          // Without the factors it would take the whole line for itself.
          child: Center(
            widthFactor: 1,
            heightFactor: 1,
            child: Text(
              label,
              style: Theme.of(context).textTheme.labelLarge?.copyWith(
                color: selected ? colors.onPrimary : colors.onSurface,
              ),
            ),
          ),
        ),
      ),
    );
  }
}
