import 'dart:async';
import 'dart:math';

import 'package:downloader/domain/download_record.dart';
import 'package:downloader/domain/download_snapshot.dart';
import 'package:downloader/domain/i_download_store.dart';
import 'package:downloader/domain/link_failure_display.dart';
import 'package:downloader/domain/saved_video_format.dart';
import 'package:downloader/presentation/downloads/download_controller.dart';
import 'package:downloader/presentation/videos/link_cards_controller.dart';
import 'package:downloader/presentation/videos/videos_tab_widgets.dart';
import 'package:downloader/presentation/widgets/matinee_ticket.dart';
import 'package:flutter/material.dart';

/// Videos tab shown when the app opens.
///
/// Displays the newest saved video as a large picture, then active, reading,
/// failed, and waiting downloads, then older saved videos in a two-column wall.
/// Before the first video or download, shows the Matinee ticket poster.
class VideosTab extends StatefulWidget {
  /// Creates the Videos tab.
  const VideosTab({
    super.key,
    this.noticeBanner,
    this.downloads,
    this.linkCards,
    this.store,
    this.onPlay,
  });

  /// Optional link-reading or failure banner shown at the top.
  final Widget? noticeBanner;

  /// Active download controller, if provided.
  final DownloadController? downloads;

  /// Controller owning reading-link and failed cards, if provided.
  final LinkCardsController? linkCards;

  /// Persistent store backing saved, queued, reading, and failed rows.
  final IDownloadStore? store;

  /// Called when the user taps Play or a saved video card.
  final ValueChanged<DownloadRecord>? onPlay;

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
    if (oldWidget.store != widget.store) {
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
    setState(() {
      _loaded = true;
      _active = widget.downloads?.current;
      if (rows == null) return;
      _saved = SavedVideoFormat.sortNewestFirst(
        rows
            .where((DownloadRecord r) => r.state == DownloadState.saved)
            .toList(),
      );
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
    final DownloadRecord? latest = _saved.isNotEmpty ? _saved.first : null;
    final List<DownloadRecord> older = _saved.length > 1
        ? _saved.sublist(1)
        : const <DownloadRecord>[];
    final DownloadRecord? runningRecord = _runningRecord;
    final bool hasRunning = snapshot != null || runningRecord != null;
    final bool hasWaiting = visibleWaiting.isNotEmpty || fallbackWaiting > 0;
    final bool hasCards =
        hasRunning || hasWaiting || reading.isNotEmpty || failed.isNotEmpty;
    final LinkCardsController? linkCards = widget.linkCards;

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
                  onPlay: () => widget.onPlay?.call(latest),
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
                  onPlay: () => widget.onPlay?.call(record),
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
