import 'dart:async';
import 'dart:math';

import 'package:downloader/domain/download_record.dart';
import 'package:downloader/domain/download_snapshot.dart';
import 'package:downloader/domain/i_download_store.dart';
import 'package:downloader/domain/i_saved_files.dart';
import 'package:downloader/domain/link_failure_display.dart';
import 'package:downloader/domain/saved_video_format.dart';
import 'package:downloader/presentation/downloads/download_controller.dart';
import 'package:downloader/presentation/updates/app_update_banner.dart';
import 'package:downloader/presentation/updates/app_update_controller.dart';
import 'package:downloader/presentation/videos/link_cards_controller.dart';
import 'package:downloader/presentation/videos/videos_tab_widgets.dart';
import 'package:downloader/presentation/widgets/matinee_ticket.dart';
import 'package:flutter/material.dart';

/// Videos tab shown when the app opens.
///
/// Displays the newest existing saved video as a large picture, then active,
/// reading, failed, and waiting downloads, then older (and any missing) saved
/// videos in a two-column wall. Before the first video or download, shows the
/// Matinee ticket poster.
class VideosTab extends StatefulWidget {
  /// Creates the Videos tab.
  const VideosTab({
    super.key,
    this.noticeBanner,
    this.appUpdate,
    this.downloads,
    this.linkCards,
    this.store,
    this.savedFiles,
    this.onPlay,
    this.onDownloadAgain,
    this.onMessage,
  });

  /// Optional link-reading or failure banner shown at the top.
  final Widget? noticeBanner;

  /// Tells about a new version of the app, in a line under the latest video or
  /// above the empty poster.
  final AppUpdateController? appUpdate;

  /// Active download controller, if provided.
  final DownloadController? downloads;

  /// Controller owning reading-link and failed cards, if provided.
  final LinkCardsController? linkCards;

  /// Persistent store backing saved, queued, reading, and failed rows.
  final IDownloadStore? store;

  /// Opens, shares, deletes, and checks saved files on the phone.
  final ISavedFiles? savedFiles;

  /// Optional override when the user taps Play or a saved video card.
  final ValueChanged<DownloadRecord>? onPlay;

  /// Called when the user taps Download again on a missing file.
  final ValueChanged<DownloadRecord>? onDownloadAgain;

  /// Shows a brief status message (for example after deleting or failing to play).
  final ValueChanged<String>? onMessage;

  @override
  State<VideosTab> createState() => _VideosTabState();
}

class _VideosTabState extends State<VideosTab> with WidgetsBindingObserver {
  /// Delays for re-reading a just-saved row whose picture is still being made.
  ///
  /// The download service writes `saved` before generating the thumbnail (10 s
  /// for the site's picture, then a frame of the video) and does not report it.
  static const List<Duration> _thumbnailRetryDelays = <Duration>[
    Duration(seconds: 1),
    Duration(seconds: 2),
    Duration(seconds: 3),
    Duration(seconds: 4),
    Duration(seconds: 5),
    Duration(seconds: 10),
    Duration(seconds: 15),
  ];

  /// How long after its end a download may still get its picture.
  static const Duration _thumbnailTime = Duration(minutes: 1);

  List<DownloadRecord> _saved = const <DownloadRecord>[];
  List<DownloadRecord> _waiting = const <DownloadRecord>[];
  Map<String, SavedFileCheck> _fileChecks = const <String, SavedFileCheck>{};
  List<DownloadRecord> _reading = const <DownloadRecord>[];
  List<DownloadRecord> _failed = const <DownloadRecord>[];
  DownloadRecord? _runningRecord;

  /// The running download; one that ended stays until the rows are read again,
  /// so that nothing else shows in between.
  DownloadSnapshot? _active;

  /// Whether the rows were read, so that the poster is not shown too early.
  bool _loaded = false;
  bool _resumedReading = false;
  String? _justSavedId;
  bool _waitingExpanded = false;
  int _lastSavedRevision = 0;
  int _lastQueueRevision = 0;
  int _lastLinkRevision = 0;
  int _loadToken = 0;
  Timer? _thumbTimer;
  int _thumbAttempt = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _attachDownloads(widget.downloads);
    _attachLinkCards(widget.linkCards);
    unawaited(_reload());
  }

  @override
  void didUpdateWidget(VideosTab oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.downloads != widget.downloads) {
      oldWidget.downloads?.removeListener(_onDownloadsChanged);
      _attachDownloads(widget.downloads);
    }
    if (oldWidget.linkCards != widget.linkCards) {
      oldWidget.linkCards?.removeListener(_onLinkCardsChanged);
      _attachLinkCards(widget.linkCards);
    }
    if (oldWidget.store != widget.store ||
        oldWidget.savedFiles != widget.savedFiles) {
      unawaited(_reload());
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    widget.downloads?.removeListener(_onDownloadsChanged);
    widget.linkCards?.removeListener(_onLinkCardsChanged);
    _cancelThumbnailRetry();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _cancelThumbnailRetry();
      unawaited(_reload());
    }
  }

  void _attachDownloads(DownloadController? controller) {
    _active = controller?.current;
    if (controller == null) return;
    _lastSavedRevision = controller.savedRevision;
    _lastQueueRevision = controller.queueRevision;
    controller.addListener(_onDownloadsChanged);
  }

  void _attachLinkCards(LinkCardsController? controller) {
    if (controller == null) return;
    _lastLinkRevision = controller.revision;
    controller.addListener(_onLinkCardsChanged);
  }

  void _onLinkCardsChanged() {
    final LinkCardsController? controller = widget.linkCards;
    if (!mounted || controller == null) return;
    if (controller.revision != _lastLinkRevision) {
      _lastLinkRevision = controller.revision;
      if (widget.store == null) {
        setState(() {});
      } else {
        unawaited(_reload());
      }
    }
  }

  void _onDownloadsChanged() {
    final DownloadController? controller = widget.downloads;
    if (!mounted || controller == null) return;
    final DownloadSnapshot? current = controller.current;
    if (current != null) {
      // Progress alone is drawn by the card itself.
      if (current.jobId != _active?.jobId ||
          current.waiting != _active?.waiting) {
        setState(() {});
      }
      _active = current;
    }
    if (controller.savedRevision != _lastSavedRevision) {
      _lastSavedRevision = controller.savedRevision;
      _justSavedId = controller.lastSavedJobId;
      _cancelThumbnailRetry();
    }
    if (controller.queueRevision != _lastQueueRevision) {
      _lastQueueRevision = controller.queueRevision;
      unawaited(_reload());
    }
  }

  /// Reads all rows at once; only the answer to the last call counts.
  Future<void> _reload() async {
    final int token = ++_loadToken;
    List<DownloadRecord>? rows;
    try {
      rows = await widget.store?.listByState(const <DownloadState>{
        DownloadState.saved,
        DownloadState.running,
        DownloadState.waiting,
        DownloadState.reading,
        DownloadState.failed,
      });
    } catch (_) {}
    if (!mounted || token != _loadToken) return;
    List<DownloadRecord>? saved;
    setState(() {
      _loaded = true;
      _active = widget.downloads?.current;
      if (rows == null) return;
      saved = SavedVideoFormat.sortNewestFirst(
        rows
            .where((DownloadRecord r) => r.state == DownloadState.saved)
            .toList(),
      );
      _saved = saved!;
      _reading = rows
          .where((DownloadRecord r) => r.state == DownloadState.reading)
          .toList();
      _failed = rows
          .where((DownloadRecord r) => r.state == DownloadState.failed)
          .toList()
          .reversed
          .toList();
      _applyActiveRows(
        rows.where((DownloadRecord r) => r.state.isUnfinished).toList(),
      );
    });
    // Only the first answer can hold rows that an earlier run left.
    if (!_resumedReading && rows != null) {
      _resumedReading = true;
      unawaited(widget.linkCards?.resumeReadingRows(_reading));
    }
    _maybeScheduleThumbnailRetry();
    if (saved != null) {
      unawaited(_checkSavedFiles(token, saved!));
    }
  }

  /// Checks saved files off the initial frame so many files never delay Home.
  Future<void> _checkSavedFiles(int token, List<DownloadRecord> saved) async {
    final ISavedFiles? savedFiles = widget.savedFiles;
    if (savedFiles == null || saved.isEmpty) return;
    final List<String> uris = saved
        .map((DownloadRecord r) => r.fileUri)
        .whereType<String>()
        .where((String uri) => uri.isNotEmpty)
        .toSet()
        .toList(growable: false);
    if (uris.isEmpty) return;
    Map<String, SavedFileCheck> checks;
    try {
      checks = await savedFiles.checkAll(uris);
    } catch (_) {
      return;
    }
    if (!mounted || token != _loadToken) return;
    final List<DownloadRecord> updatedRecords = <DownloadRecord>[];
    final List<DownloadRecord> renamedRecords = <DownloadRecord>[];
    bool changed = false;
    for (final DownloadRecord record in saved) {
      final String? uri = record.fileUri;
      if (uri == null) {
        updatedRecords.add(record);
        continue;
      }
      final SavedFileCheck? check = checks[uri];
      if (check == null) {
        updatedRecords.add(record);
        continue;
      }
      final SavedFileCheck? previous = _fileChecks[uri];
      if (previous?.status != check.status ||
          previous?.fileName != check.fileName ||
          previous?.sizeBytes != check.sizeBytes) {
        changed = true;
      }
      if (check.status == SavedFileStatus.exists) {
        final String? newName = check.fileName;
        final int? newSize = check.sizeBytes;
        final bool nameChanged = newName != null && newName != record.fileName;
        final bool sizeChanged = newSize != null && newSize != record.sizeBytes;
        if (nameChanged || sizeChanged) {
          final DownloadRecord updated = _withUpdatedMeta(
            record,
            fileName: newName ?? record.fileName,
            sizeBytes: newSize ?? record.sizeBytes,
          );
          updatedRecords.add(updated);
          renamedRecords.add(updated);
          changed = true;
          continue;
        }
      }
      updatedRecords.add(record);
    }
    if (changed) {
      setState(() {
        _fileChecks = Map<String, SavedFileCheck>.of(_fileChecks)
          ..addAll(checks);
        _saved = updatedRecords;
      });
    }
    final IDownloadStore? store = widget.store;
    if (store != null) {
      for (final DownloadRecord record in renamedRecords) {
        try {
          await store.transition(
            jobId: record.id,
            from: DownloadState.saved,
            to: DownloadState.saved,
            fileName: record.fileName,
            sizeBytes: record.sizeBytes,
          );
        } catch (_) {}
      }
    }
  }

  bool _isMissing(DownloadRecord record) {
    final String? uri = record.fileUri;
    if (uri == null || uri.isEmpty) return true;
    return _fileChecks[uri]?.status == SavedFileStatus.missing;
  }

  void _markMissing(DownloadRecord record) {
    final String? uri = record.fileUri;
    if (uri == null || uri.isEmpty || !mounted) return;
    if (_fileChecks[uri]?.status == SavedFileStatus.missing) return;
    setState(() {
      _fileChecks = Map<String, SavedFileCheck>.of(_fileChecks)
        ..[uri] = SavedFileCheck.missing;
    });
  }

  void _showMessage(String message) {
    widget.onMessage?.call(message);
  }

  Future<void> _playRecord(DownloadRecord record) async {
    final ValueChanged<DownloadRecord>? override = widget.onPlay;
    if (override != null) {
      override(record);
      return;
    }
    final OpenFileResult? result = await widget.savedFiles?.open(
      record.fileUri ?? '',
      fileName: record.fileName,
    );
    if (!mounted || result == null) return;
    switch (result) {
      case OpenFileResult.opened:
        return;
      case OpenFileResult.noApp:
        _showMessage('No app on this phone can play this file.');
      case OpenFileResult.missing:
        _markMissing(record);
        _showMessage('File missing');
      case OpenFileResult.failed:
        _showMessage('Couldn’t open this file.');
    }
  }

  Future<void> _shareRecord(DownloadRecord record) async {
    final ShareFileResult? result = await widget.savedFiles?.share(
      record.fileUri ?? '',
      fileName: record.fileName,
    );
    if (!mounted || result == null) return;
    switch (result) {
      case ShareFileResult.shared:
        return;
      case ShareFileResult.missing:
        _markMissing(record);
        _showMessage('File missing');
      case ShareFileResult.failed:
        _showMessage('Couldn’t share this file.');
    }
  }

  Future<void> _showVideoMenu(DownloadRecord record) async {
    final String? action = await showModalBottomSheet<String>(
      context: context,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (BuildContext sheetContext) {
        return SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              ListTile(
                leading: const Icon(Icons.play_arrow_rounded),
                title: const Text('Play'),
                onTap: () => Navigator.of(sheetContext).pop('play'),
              ),
              ListTile(
                leading: const Icon(Icons.share_rounded),
                title: const Text('Share'),
                onTap: () => Navigator.of(sheetContext).pop('share'),
              ),
              ListTile(
                leading: Icon(
                  Icons.delete_outline_rounded,
                  color: Theme.of(sheetContext).colorScheme.error,
                ),
                title: Text(
                  'Delete',
                  style: TextStyle(
                    color: Theme.of(sheetContext).colorScheme.error,
                  ),
                ),
                onTap: () => Navigator.of(sheetContext).pop('delete'),
              ),
            ],
          ),
        );
      },
    );
    if (!mounted || action == null) return;
    switch (action) {
      case 'play':
        await _playRecord(record);
      case 'share':
        await _shareRecord(record);
      case 'delete':
        await _confirmDelete(record);
    }
  }

  Future<void> _confirmDelete(DownloadRecord record) async {
    final bool? confirmed = await showDialog<bool>(
      context: context,
      builder: (BuildContext dialogContext) {
        return AlertDialog(
          title: const Text('Delete this video?'),
          content: Text(
            '“${record.title}” will be deleted from your phone. '
            'This can’t be undone.',
          ),
          actions: <Widget>[
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(false),
              child: const Text('Keep it'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(dialogContext).pop(true),
              child: const Text('Delete'),
            ),
          ],
        );
      },
    );
    if (!mounted || confirmed != true) return;
    final ISavedFiles? savedFiles = widget.savedFiles;
    if (savedFiles == null) return;
    final String uri = record.fileUri ?? '';
    final DeleteFileResult result = await savedFiles.delete(uri);
    if (!mounted) return;
    switch (result) {
      case DeleteFileResult.deleted:
        // A row that could not be removed must not look like a playable video.
        _markMissing(record);
        if (await _removeRow(record) && mounted) {
          _showMessage('Video deleted');
        }
      case DeleteFileResult.notDeleted:
        if (uri.isNotEmpty) {
          final Map<String, SavedFileCheck> checks =
              await savedFiles.checkAll(<String>[uri]);
          if (!mounted) return;
          if (checks[uri]?.status == SavedFileStatus.missing) {
            _markMissing(record);
            _showMessage('File missing');
            return;
          }
        }
        _showMessage('Couldn’t delete this file.');
      case DeleteFileResult.failed:
        _showMessage('Couldn’t delete this file.');
    }
  }

  Future<void> _showMissingMenu(DownloadRecord record) async {
    final String? action = await showModalBottomSheet<String>(
      context: context,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (BuildContext sheetContext) {
        return SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
                child: Text(
                  'File missing',
                  style: Theme.of(sheetContext).textTheme.titleMedium,
                ),
              ),
              ListTile(
                leading: const Icon(Icons.download_rounded),
                title: const Text('Download again'),
                onTap: () => Navigator.of(sheetContext).pop('download'),
              ),
              ListTile(
                leading: const Icon(Icons.delete_outline_rounded),
                title: const Text('Remove from list'),
                onTap: () => Navigator.of(sheetContext).pop('remove'),
              ),
            ],
          ),
        );
      },
    );
    if (!mounted || action == null) return;
    switch (action) {
      case 'download':
        widget.onDownloadAgain?.call(record);
      case 'remove':
        await _removeRow(record);
    }
  }

  /// Removes the row of [record] and says whether that worked. A row that
  /// stays is still listed.
  Future<bool> _removeRow(DownloadRecord record) async {
    bool removed = false;
    try {
      removed =
          await widget.store?.deleteIfState(
            jobId: record.id,
            expectedState: DownloadState.saved,
          ) ??
          false;
    } catch (_) {}
    if (!mounted) return removed;
    if (removed) {
      setState(() {
        _saved = _saved
            .where((DownloadRecord r) => r.id != record.id)
            .toList(growable: false);
      });
    }
    unawaited(_reload());
    return removed;
  }

  static DownloadRecord _withUpdatedMeta(
    DownloadRecord record, {
    String? fileName,
    int? sizeBytes,
  }) => DownloadRecord(
    id: record.id,
    state: record.state,
    position: record.position,
    title: record.title,
    job: record.job,
    pageUrl: record.pageUrl,
    videoKey: record.videoKey,
    thumbnailPath: record.thumbnailPath,
    durationMs: record.durationMs,
    qualityLabel: record.qualityLabel,
    progress: record.progress,
    failureReason: record.failureReason,
    failureUnseen: record.failureUnseen,
    useMobileDataOnce: record.useMobileDataOnce,
    removeAtMs: record.removeAtMs,
    fileUri: record.fileUri,
    fileName: fileName,
    sizeBytes: sizeBytes,
    finishedAtMs: record.finishedAtMs,
  );

  void _applyActiveRows(List<DownloadRecord> activeRows) {
    DownloadRecord? running;
    final List<DownloadRecord> waiting = <DownloadRecord>[];
    for (final DownloadRecord row in activeRows) {
      if (row.state == DownloadState.running && running == null) {
        running = row;
      } else {
        waiting.add(row);
      }
    }
    _runningRecord = running;
    _waiting = waiting;
    if (waiting.isEmpty) _waitingExpanded = false;
  }

  void _maybeScheduleThumbnailRetry() {
    if (!_saved.any(_mayGetThumbnail)) {
      _cancelThumbnailRetry();
      return;
    }
    if (_thumbAttempt >= _thumbnailRetryDelays.length ||
        (_thumbTimer?.isActive ?? false)) {
      return;
    }
    _thumbTimer = Timer(
      _thumbnailRetryDelays[_thumbAttempt++],
      () => unawaited(_reload()),
    );
  }

  /// Whether the picture of [record] may still be on its way.
  bool _mayGetThumbnail(DownloadRecord record) {
    if (record.thumbnailPath?.isNotEmpty ?? false) return false;
    if (record.id == _justSavedId) return true;
    final int age =
        DateTime.now().millisecondsSinceEpoch - (record.finishedAtMs ?? 0);
    return age < _thumbnailTime.inMilliseconds;
  }

  void _cancelThumbnailRetry() {
    _thumbTimer?.cancel();
    _thumbTimer = null;
    _thumbAttempt = 0;
  }

  List<DownloadRecord> _visibleReading() {
    if (widget.store != null) return _reading;
    return widget.linkCards?.localCards
            .where((DownloadRecord r) => r.state == DownloadState.reading)
            .toList() ??
        const <DownloadRecord>[];
  }

  List<DownloadRecord> _visibleFailed() {
    if (widget.store != null) return _failed;
    return widget.linkCards?.localCards
            .where((DownloadRecord r) => r.state == DownloadState.failed)
            .toList()
            .reversed
            .toList() ??
        const <DownloadRecord>[];
  }

  @override
  Widget build(BuildContext context) {
    final Widget? notice = widget.noticeBanner;
    final AppUpdateController? appUpdate = widget.appUpdate;
    final DownloadSnapshot? snapshot = _active;
    final String? activeJobId = snapshot?.jobId ?? _runningRecord?.id;
    final List<DownloadRecord> visibleWaiting = activeJobId == null
        ? _waiting
        : _waiting
            .where((DownloadRecord r) => r.id != activeJobId)
            .toList(growable: false);
    final List<DownloadRecord> reading = _visibleReading();
    // A retried download keeps its failed row until the service stores it.
    final List<DownloadRecord> failed = _visibleFailed()
        .where((DownloadRecord r) => r.id != activeJobId)
        .toList(growable: false);
    final int fallbackWaiting = snapshot?.waiting ?? 0;
    final bool hasRunning = snapshot != null || _runningRecord != null;
    final bool hasWaiting = visibleWaiting.isNotEmpty || fallbackWaiting > 0;
    final bool hasDownloads =
        hasRunning || hasWaiting || reading.isNotEmpty || failed.isNotEmpty;
    final bool hasSaved = _saved.isNotEmpty;

    return Column(
      children: <Widget>[
        ?notice,
        if (appUpdate != null && !hasDownloads && !hasSaved)
          AppUpdateBanner(
            controller: appUpdate,
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
          ),
        Expanded(
          child: !hasDownloads && !hasSaved
              ? (_loaded ? _buildEmptyPoster(context) : const SizedBox.expand())
              : _buildContent(
                  context,
                  snapshot: snapshot,
                  visibleWaiting: visibleWaiting,
                  fallbackWaiting: fallbackWaiting,
                  reading: reading,
                  failed: failed,
                ),
        ),
      ],
    );
  }

  Widget _buildEmptyPoster(BuildContext context) {
    final ColorScheme colors = Theme.of(context).colorScheme;
    final TextTheme texts = Theme.of(context).textTheme;
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        return SingleChildScrollView(
          padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 24),
          child: ConstrainedBox(
            constraints: BoxConstraints(
              minHeight: (constraints.maxHeight - 48).clamp(0, double.infinity),
            ),
            child: Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  const MatineeTicket(width: 112),
                  const SizedBox(height: 24),
                  Text(
                    'Save your first video.',
                    textAlign: TextAlign.center,
                    style: texts.headlineMedium?.copyWith(
                      color: colors.onSurface,
                    ),
                  ),
                  const SizedBox(height: 10),
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 300),
                    child: Text(
                      'In any app, tap Share and pick Matinee. '
                      'Or paste a link below.',
                      textAlign: TextAlign.center,
                      style: texts.bodyLarge?.copyWith(
                        color: colors.onSurfaceVariant,
                        height: 1.4,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _buildContent(
    BuildContext context, {
    required DownloadSnapshot? snapshot,
    required List<DownloadRecord> visibleWaiting,
    required int fallbackWaiting,
    required List<DownloadRecord> reading,
    required List<DownloadRecord> failed,
  }) {
    final int heroIndex = _saved.indexWhere(
      (DownloadRecord r) => !_isMissing(r),
    );
    final DownloadRecord? latest = heroIndex >= 0 ? _saved[heroIndex] : null;
    final List<DownloadRecord> older = heroIndex >= 0
        ? <DownloadRecord>[
            ..._saved.sublist(0, heroIndex),
            ..._saved.sublist(heroIndex + 1),
          ]
        : _saved;
    final DownloadRecord? runningRecord = _runningRecord;
    final bool hasRunning = snapshot != null || runningRecord != null;
    final bool hasWaiting = visibleWaiting.isNotEmpty || fallbackWaiting > 0;
    final bool hasCards =
        hasRunning || hasWaiting || reading.isNotEmpty || failed.isNotEmpty;
    final LinkCardsController? linkCards = widget.linkCards;
    final AppUpdateController? appUpdate = widget.appUpdate;

    return CustomScrollView(
      slivers: <Widget>[
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
          sliver: SliverList.list(
            children: <Widget>[
              if (latest != null)
                LatestVideoCard(
                  record: latest,
                  isJustSaved: latest.id == _justSavedId,
                  onPlay: () => unawaited(_playRecord(latest)),
                  onShare: () => unawaited(_shareRecord(latest)),
                  onMore: () => unawaited(_showVideoMenu(latest)),
                ),
              if (appUpdate != null)
                AppUpdateBanner(
                  controller: appUpdate,
                  padding: EdgeInsets.only(
                    top: latest == null ? 0 : 12,
                    bottom: latest == null && hasCards ? 16 : 0,
                  ),
                ),
              if (latest != null && hasCards) const SizedBox(height: 16),
              for (int i = 0; i < reading.length; i++) ...<Widget>[
                if (i > 0) const SizedBox(height: 10),
                ReadingLinkCard(
                  url: reading[i].pageUrl ?? reading[i].title,
                  onCancel: () => unawaited(linkCards?.removeCard(reading[i])),
                ),
              ],
              if (reading.isNotEmpty && (hasRunning || failed.isNotEmpty || hasWaiting))
                const SizedBox(height: 10),
              if (snapshot != null)
                _buildActiveCard()
              else if (runningRecord != null)
                ActiveDownloadCard(
                  name: runningRecord.title,
                  phase: DownloadPhase.downloading,
                  progress: runningRecord.progress,
                  onCancel: () => widget.downloads?.cancelJob(runningRecord.id),
                ),
              if (hasRunning && (failed.isNotEmpty || hasWaiting))
                const SizedBox(height: 10),
              for (int i = 0; i < failed.length; i++) ...<Widget>[
                if (i > 0) const SizedBox(height: 10),
                FailedCard(
                  record: failed[i],
                  isBusy: linkCards?.updatingCardId == failed[i].id &&
                      (linkCards?.isUpdateBusy ?? false),
                  statusMessage: linkCards?.updatingCardId == failed[i].id
                      ? linkCards?.updateMessage
                      : null,
                  onAction: (FailureCardButton button) =>
                      linkCards?.handleCardAction(failed[i], button),
                  onRemove: () => unawaited(linkCards?.removeCard(failed[i])),
                ),
              ],
              if (failed.isNotEmpty && hasWaiting) const SizedBox(height: 10),
              if (hasWaiting)
                WaitingDownloadsSection(
                  records: visibleWaiting,
                  fallbackCount: fallbackWaiting,
                  expanded: _waitingExpanded,
                  onToggle: () =>
                      setState(() => _waitingExpanded = !_waitingExpanded),
                  onCancel: (String id) => widget.downloads?.cancelJob(id),
                ),
            ],
          ),
        ),
        if (older.isNotEmpty)
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 20),
            sliver: SliverGrid.builder(
              gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: 2,
                crossAxisSpacing: 12,
                mainAxisSpacing: 12,
                mainAxisExtent: _tileHeight(context),
              ),
              itemCount: older.length,
              itemBuilder: (BuildContext context, int index) {
                final DownloadRecord record = older[index];
                return SavedVideoTile(
                  record: record,
                  isMissing: _isMissing(record),
                  onPlay: () => unawaited(_playRecord(record)),
                  onMore: () => unawaited(_showVideoMenu(record)),
                  onMissingTap: () => unawaited(_showMissingMenu(record)),
                );
              },
            ),
          ),
      ],
    );
  }

  /// Follows the progress by itself, so that the pictures are not rebuilt.
  Widget _buildActiveCard() {
    final DownloadController downloads = widget.downloads!;
    return ListenableBuilder(
      listenable: downloads,
      builder: (BuildContext context, Widget? _) {
        final DownloadSnapshot? snapshot = downloads.current ?? _active;
        if (snapshot == null) return const SizedBox.shrink();
        return ActiveDownloadCard(
          name: snapshot.name,
          phase: snapshot.phase,
          progress: snapshot.progress,
          onCancel: () => downloads.cancelJob(snapshot.jobId),
        );
      },
    );
  }

  /// Height of a wall picture: its shape, or more when a large font needs it.
  static double _tileHeight(BuildContext context) {
    final double width = (MediaQuery.sizeOf(context).width - 2 * 16 - 12) / 2;
    final double text = MediaQuery.textScalerOf(context).scale(80) + 30;
    return max(width / 0.85, text);
  }
}
