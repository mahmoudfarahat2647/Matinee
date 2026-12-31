import 'dart:async';

import 'package:downloader/domain/download_record.dart';
import 'package:downloader/domain/download_snapshot.dart';
import 'package:downloader/domain/i_download_store.dart';
import 'package:downloader/domain/saved_video_format.dart';
import 'package:downloader/presentation/downloads/download_controller.dart';
import 'package:downloader/presentation/videos/videos_tab_widgets.dart';
import 'package:downloader/presentation/widgets/matinee_ticket.dart';
import 'package:flutter/material.dart';

/// Videos tab shown when the app opens.
///
/// Displays active and waiting downloads, the newest saved video as a large
/// picture, and older saved videos in a two-column wall. Before the first
/// video or download, shows the Matinee ticket poster.
class VideosTab extends StatefulWidget {
  /// Creates the Videos tab.
  const VideosTab({
    super.key,
    this.noticeBanner,
    this.downloads,
    this.store,
    this.onPlay,
  });

  /// Optional link-reading or failure banner shown at the top.
  final Widget? noticeBanner;

  /// Active download controller, if provided.
  final DownloadController? downloads;

  /// Persistent store backing saved and queued downloads.
  final IDownloadStore? store;

  /// Called when the user taps Play or a saved video card.
  final ValueChanged<DownloadRecord>? onPlay;

  @override
  State<VideosTab> createState() => _VideosTabState();
}

class _VideosTabState extends State<VideosTab> with WidgetsBindingObserver {
  /// Delays for re-reading a just-saved row whose picture is still being made.
  ///
  /// The download service writes `saved` before generating the thumbnail (which
  /// has a 10s network cap), so a few bounded retries catch it automatically.
  static const List<Duration> _thumbnailRetryDelays = <Duration>[
    Duration(seconds: 1),
    Duration(seconds: 2),
    Duration(seconds: 3),
    Duration(seconds: 4),
    Duration(seconds: 3),
  ];

  List<DownloadRecord> _saved = const <DownloadRecord>[];
  List<DownloadRecord> _waiting = const <DownloadRecord>[];
  DownloadRecord? _runningRecord;
  String? _justSavedId;
  bool _waitingExpanded = false;
  int _lastSavedRevision = 0;
  int _lastQueueRevision = 0;
  int _loadToken = 0;
  Timer? _thumbTimer;
  int _thumbAttempt = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _attachDownloads(widget.downloads);
    unawaited(_reloadAll());
  }

  @override
  void didUpdateWidget(VideosTab oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.downloads != widget.downloads) {
      oldWidget.downloads?.removeListener(_onDownloadsChanged);
      _attachDownloads(widget.downloads);
    }
    if (oldWidget.store != widget.store) {
      unawaited(_reloadAll());
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    widget.downloads?.removeListener(_onDownloadsChanged);
    _cancelThumbnailRetry();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      unawaited(_reloadAll());
    }
  }

  void _attachDownloads(DownloadController? controller) {
    if (controller == null) return;
    _lastSavedRevision = controller.savedRevision;
    _lastQueueRevision = controller.queueRevision;
    controller.addListener(_onDownloadsChanged);
  }

  void _onDownloadsChanged() {
    if (!mounted) return;
    final DownloadController? controller = widget.downloads;
    if (controller == null) return;
    final bool savedChanged = controller.savedRevision != _lastSavedRevision;
    final bool queueChanged = controller.queueRevision != _lastQueueRevision;
    if (savedChanged) {
      _lastSavedRevision = controller.savedRevision;
      _justSavedId = controller.lastSavedJobId;
      _cancelThumbnailRetry();
      _lastQueueRevision = controller.queueRevision;
      setState(() {});
      unawaited(_reloadAll(checkThumbnail: true));
      return;
    }
    if (queueChanged) {
      _lastQueueRevision = controller.queueRevision;
      setState(() {});
      unawaited(_reloadUnfinished());
      return;
    }
    setState(() {});
  }

  Future<void> _reloadAll({bool checkThumbnail = false}) async {
    final IDownloadStore? store = widget.store;
    if (store == null) return;
    final int token = ++_loadToken;
    try {
      final List<DownloadRecord> savedRows = await store.listByState(
        const <DownloadState>{DownloadState.saved},
      );
      final List<DownloadRecord> activeRows = await store.listByState(
        const <DownloadState>{DownloadState.running, DownloadState.waiting},
      );
      if (!mounted || token != _loadToken) return;
      final List<DownloadRecord> sorted = SavedVideoFormat.sortNewestFirst(
        savedRows,
      );
      setState(() {
        _saved = sorted;
        _applyActiveRows(activeRows);
      });
      if (checkThumbnail) _maybeScheduleThumbnailRetry();
    } catch (_) {}
  }

  Future<void> _reloadUnfinished() async {
    final IDownloadStore? store = widget.store;
    if (store == null) return;
    try {
      final List<DownloadRecord> activeRows = await store.listByState(
        const <DownloadState>{DownloadState.running, DownloadState.waiting},
      );
      if (!mounted) return;
      setState(() => _applyActiveRows(activeRows));
    } catch (_) {}
  }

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
    final String? id = _justSavedId;
    if (id == null) return;
    final DownloadRecord? record = _saved
        .where((DownloadRecord r) => r.id == id)
        .firstOrNull;
    if (record == null ||
        (record.thumbnailPath != null && record.thumbnailPath!.isNotEmpty)) {
      _cancelThumbnailRetry();
      return;
    }
    if (_thumbAttempt >= _thumbnailRetryDelays.length) return;
    final Duration delay = _thumbnailRetryDelays[_thumbAttempt++];
    _thumbTimer?.cancel();
    _thumbTimer = Timer(delay, () {
      if (!mounted) return;
      unawaited(_reloadAll(checkThumbnail: true));
    });
  }

  void _cancelThumbnailRetry() {
    _thumbTimer?.cancel();
    _thumbTimer = null;
    _thumbAttempt = 0;
  }

  @override
  Widget build(BuildContext context) {
    final Widget? notice = widget.noticeBanner;
    final DownloadSnapshot? snapshot = widget.downloads?.current;
    final String? activeJobId = snapshot?.jobId ?? _runningRecord?.id;
    final List<DownloadRecord> visibleWaiting = activeJobId == null
        ? _waiting
        : _waiting
            .where((DownloadRecord r) => r.id != activeJobId)
            .toList(growable: false);
    final int fallbackWaiting = snapshot?.waiting ?? 0;
    final bool hasRunning = snapshot != null || _runningRecord != null;
    final bool hasWaiting = visibleWaiting.isNotEmpty || fallbackWaiting > 0;
    final bool hasDownloads = hasRunning || hasWaiting;
    final bool hasSaved = _saved.isNotEmpty;

    return Column(
      children: <Widget>[
        ?notice,
        Expanded(
          child: !hasDownloads && !hasSaved
              ? _buildEmptyPoster(context)
              : _buildContent(
                  context,
                  snapshot: snapshot,
                  visibleWaiting: visibleWaiting,
                  fallbackWaiting: fallbackWaiting,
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
  }) {
    final DownloadRecord? latest = _saved.isNotEmpty ? _saved.first : null;
    final List<DownloadRecord> older = _saved.length > 1
        ? _saved.sublist(1)
        : const <DownloadRecord>[];
    final DownloadRecord? runningRecord = _runningRecord;

    return CustomScrollView(
      slivers: <Widget>[
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
          sliver: SliverList.list(
            children: <Widget>[
              if (snapshot != null)
                ActiveDownloadCard(
                  name: snapshot.name,
                  phase: snapshot.phase,
                  progress: snapshot.progress,
                  onCancel: () => widget.downloads?.cancel(),
                )
              else if (runningRecord != null)
                ActiveDownloadCard(
                  name: runningRecord.title,
                  phase: DownloadPhase.downloading,
                  progress: runningRecord.progress,
                  onCancel: () => widget.downloads?.cancelJob(runningRecord.id),
                ),
              if ((snapshot != null || runningRecord != null) &&
                  (visibleWaiting.isNotEmpty || fallbackWaiting > 0))
                const SizedBox(height: 10),
              if (visibleWaiting.isNotEmpty || fallbackWaiting > 0)
                WaitingDownloadsSection(
                  records: visibleWaiting,
                  fallbackCount: fallbackWaiting,
                  expanded: _waitingExpanded,
                  onToggle: () =>
                      setState(() => _waitingExpanded = !_waitingExpanded),
                  onCancel: (String id) => widget.downloads?.cancelJob(id),
                ),
              if ((snapshot != null ||
                      runningRecord != null ||
                      visibleWaiting.isNotEmpty ||
                      fallbackWaiting > 0) &&
                  latest != null)
                const SizedBox(height: 16),
              if (latest != null)
                LatestVideoCard(
                  record: latest,
                  isJustSaved: latest.id == _justSavedId,
                  onPlay: () => widget.onPlay?.call(latest),
                ),
            ],
          ),
        ),
        if (older.isNotEmpty)
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 20),
            sliver: SliverGrid.builder(
              gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: 2,
                crossAxisSpacing: 12,
                mainAxisSpacing: 12,
                childAspectRatio: 0.85,
              ),
              itemCount: older.length,
              itemBuilder: (BuildContext context, int index) {
                final DownloadRecord record = older[index];
                return SavedVideoTile(
                  record: record,
                  onPlay: () => widget.onPlay?.call(record),
                );
              },
            ),
          ),
      ],
    );
  }
}
