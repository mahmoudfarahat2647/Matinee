import 'dart:async';

import 'package:downloader/domain/download_job.dart';
import 'package:downloader/domain/download_record.dart';
import 'package:downloader/domain/i_download_store.dart';
import 'package:downloader/domain/i_engine_updater.dart';
import 'package:downloader/domain/i_media_extractor.dart';
import 'package:downloader/domain/link_failure_display.dart';
import 'package:downloader/domain/media_info.dart';
import 'package:downloader/domain/read_link_use_case.dart';
import 'package:flutter/foundation.dart';

/// Owns the screen-side lifecycle of links being read and failed cards.
///
/// Follows the Matinee state rules: the screen owns `reading` rows and failed
/// link rows (`job == null`), and never opens a database transaction.
class LinkCardsController extends ChangeNotifier {
  /// Creates a controller backed by optional [store], [readLink], and [updater].
  LinkCardsController({
    this.store,
    this.readLink,
    this.updater,
    required this.isDownloadRunning,
    required this.onVideos,
    required this.onRetryDownload,
    required this.onOpenBrowser,
  });

  /// Persistent store shared with the download service, or null in tests.
  final IDownloadStore? store;

  /// Use case reading videos behind page links, or null to browse directly.
  final ReadLinkUseCase? readLink;

  /// Engine updater used when a card shows `Update`.
  final IEngineUpdater? updater;

  /// Reports whether a download is currently running.
  final bool Function() isDownloadRunning;

  /// Called when a link yields one or more downloadable videos.
  final ValueChanged<List<MediaInfo>> onVideos;

  /// Called when the user retries a failed download card.
  final ValueChanged<DownloadJob> onRetryDownload;

  /// Called when the user taps `Open` or `Open page` on a failed card.
  final ValueChanged<String> onOpenBrowser;

  /// In-memory cards shown even before a store reload or when [store] is null.
  final Map<String, DownloadRecord> _localCards = <String, DownloadRecord>{};

  String? _activeReadId;
  int _readCounter = 0;

  String? _updatingCardId;
  String? _updateMessage;
  bool _updateBusy = false;
  bool _waitingForDownload = false;
  Completer<void>? _downloadIdleCompleter;
  bool _disposed = false;

  /// Revision incremented whenever local or stored link cards change.
  int revision = 0;

  /// Whether a link is currently being read by this screen.
  bool get isReading => _activeReadId != null;

  /// Card id currently waiting for or running an engine update, if any.
  String? get updatingCardId => _updatingCardId;

  /// Optional status text shown on the card whose engine update ran.
  String? get updateMessage => _updateMessage;

  /// Whether the engine update for [updatingCardId] is actively running or waiting.
  bool get isUpdateBusy => _updateBusy;

  /// In-memory cards tracked by this controller (used when [store] is null).
  List<DownloadRecord> get localCards => _localCards.values.toList();

  /// Reads [url] as a new card on Home, persisting it when [store] is present.
  Future<void> openPageLink(String url) async {
    final ReadLinkUseCase? useCase = readLink;
    if (useCase == null) {
      onOpenBrowser(url);
      return;
    }
    final String id =
        'link_${DateTime.now().microsecondsSinceEpoch}_${_readCounter++}';
    final IDownloadStore? s = store;
    if (s != null) {
      try {
        await s.addReading(id: id, pageUrl: url, title: url);
      } catch (_) {}
    }
    await _runRead(useCase, id: id, url: url);
  }

  /// Resumes any `reading` rows left behind after the app was restarted.
  Future<void> resumeReadingRows(List<DownloadRecord> rows) async {
    final ReadLinkUseCase? useCase = readLink;
    if (useCase == null || _activeReadId != null) return;
    for (final DownloadRecord row in rows) {
      if (row.state != DownloadState.reading) continue;
      final String? url = row.pageUrl ?? (row.title.isEmpty ? null : row.title);
      if (url == null) continue;
      await _runRead(useCase, id: row.id, url: url);
      break;
    }
  }

  /// Cancels any active link read and removes its `reading` row.
  void cancelActiveRead() {
    final String? activeId = _activeReadId;
    if (activeId == null) return;
    _activeReadId = null;
    readLink?.cancel();
    _localCards.remove(activeId);
    _bump();
    unawaited(_deleteRow(activeId, DownloadState.reading));
  }

  /// Notifies the controller that download running state changed.
  void onDownloadsChanged() {
    if (_waitingForDownload && !isDownloadRunning()) {
      _waitingForDownload = false;
      final Completer<void>? waiter = _downloadIdleCompleter;
      _downloadIdleCompleter = null;
      if (waiter != null && !waiter.isCompleted) waiter.complete();
    }
  }

  /// Handles the primary action button on a failed card.
  void handleCardAction(DownloadRecord record, FailureCardButton button) {
    switch (button) {
      case FailureCardButton.retry:
        unawaited(retryCard(record));
      case FailureCardButton.open:
        onOpenBrowser(record.pageUrl ?? record.title);
      case FailureCardButton.openPage:
        onOpenBrowser(record.pageUrl ?? record.title);
      case FailureCardButton.update:
        unawaited(updateForCard(record));
      case FailureCardButton.none:
        break;
    }
  }

  /// Retries a failed download or re-reads a failed link.
  Future<void> retryCard(DownloadRecord record) async {
    final DownloadJob? job = record.job;
    if (job != null) {
      if (_updatingCardId == record.id) _clearUpdate();
      _localCards.remove(record.id);
      _bump();
      onRetryDownload(job);
      return;
    }
    final ReadLinkUseCase? useCase = readLink;
    final String url = record.pageUrl ?? record.title;
    if (useCase == null) {
      onOpenBrowser(url);
      return;
    }
    if (_updatingCardId == record.id) _clearUpdate();
    final IDownloadStore? s = store;
    if (s != null) {
      try {
        final bool moved = await s.transition(
          jobId: record.id,
          from: DownloadState.failed,
          to: DownloadState.reading,
        );
        if (!moved) {
          await s.addReading(id: record.id, pageUrl: url, title: url);
        }
      } catch (_) {}
    }
    await _runRead(useCase, id: record.id, url: url);
  }

  /// Removes a reading or failed card from the store and cancels any active work.
  Future<void> removeCard(DownloadRecord record) async {
    if (_activeReadId == record.id) {
      _activeReadId = null;
      readLink?.cancel();
    }
    if (_updatingCardId == record.id) {
      _cancelPendingUpdate();
    }
    _localCards.remove(record.id);
    await _deleteRow(record.id, record.state);
    _bump();
  }

  /// Updates the video engine for [record], waiting if a download is running,
  /// then reads the link again automatically when an update is installed.
  Future<void> updateForCard(DownloadRecord record) async {
    final IEngineUpdater? engineUpdater = updater;
    final ReadLinkUseCase? useCase = readLink;
    if (engineUpdater == null || useCase == null) return;

    _cancelPendingUpdate();
    _updatingCardId = record.id;
    _updateBusy = true;
    _updateMessage = 'Updating…';
    _bump();

    while (!_disposed && _updatingCardId == record.id) {
      final EngineUpdateOutcome outcome =
          await useCase.updateEngine(engineUpdater);
      if (_disposed || _updatingCardId != record.id) return;

      switch (outcome) {
        case EngineUpdateOutcome.superseded:
          _clearUpdate();
          _bump();
          return;
        case EngineUpdateOutcome.updated:
          _clearUpdate();
          await retryCard(record);
          return;
        case EngineUpdateOutcome.alreadyLatest:
          _updateBusy = false;
          _updateMessage = 'Up to date';
          _bump();
          return;
        case EngineUpdateOutcome.failed:
          _updateBusy = false;
          _updateMessage = 'Couldn’t update. Check your internet.';
          _bump();
          return;
        case EngineUpdateOutcome.busy:
          _updateBusy = true;
          _updateMessage = 'Waiting for download to finish…';
          _bump();
          await _waitForDownloadToFinish();
          if (_disposed || _updatingCardId != record.id) return;
          _updateMessage = 'Updating…';
          _bump();
      }
    }
  }

  Future<void> _runRead(
    ReadLinkUseCase useCase, {
    required String id,
    required String url,
  }) async {
    final String? previousId = _activeReadId;
    if (previousId != null && previousId != id) {
      _localCards.remove(previousId);
      unawaited(_deleteRow(previousId, DownloadState.reading));
    }
    _activeReadId = id;
    _localCards[id] = DownloadRecord(
      id: id,
      state: DownloadState.reading,
      position: DateTime.now().millisecondsSinceEpoch,
      title: url,
      pageUrl: url,
    );
    _bump();

    final ReadLinkResult result = await useCase.read(url);
    if (_disposed) return;

    switch (result) {
      case ReadLinkSuperseded():
        if (_activeReadId == id) _activeReadId = null;
        _localCards.remove(id);
        _bump();
        await _deleteRow(id, DownloadState.reading);
      case ReadLinkVideos(:final List<MediaInfo> videos):
        if (_activeReadId == id) _activeReadId = null;
        _localCards.remove(id);
        _bump();
        await _deleteRow(id, DownloadState.reading);
        onVideos(videos);
      case ReadLinkFailed(:final MediaFailure failure):
        if (_activeReadId == id) _activeReadId = null;
        if (failure == MediaFailure.cancelled) {
          _localCards.remove(id);
          _bump();
          await _deleteRow(id, DownloadState.reading);
          return;
        }
        final FailureCardDisplay display =
            FailureCardDisplay.forReadFailure(failure);
        final int now = DateTime.now().millisecondsSinceEpoch;
        _localCards[id] = DownloadRecord(
          id: id,
          state: DownloadState.failed,
          position: _localCards[id]?.position ?? now,
          title: url,
          pageUrl: url,
          failureReason: display.message,
          failureUnseen: false,
          finishedAtMs: now,
        );
        final IDownloadStore? s = store;
        if (s != null) {
          try {
            await s.transition(
              jobId: id,
              from: DownloadState.reading,
              to: DownloadState.failed,
              failureReason: display.message,
              failureUnseen: false,
              finishedAtMs: now,
            );
          } catch (_) {}
        }
        _bump();
    }
  }

  Future<void> _waitForDownloadToFinish() {
    final Completer<void> waiter = Completer<void>();
    _waitingForDownload = true;
    _downloadIdleCompleter = waiter;
    return waiter.future;
  }

  void _cancelPendingUpdate() {
    _waitingForDownload = false;
    final Completer<void>? waiter = _downloadIdleCompleter;
    _downloadIdleCompleter = null;
    if (waiter != null && !waiter.isCompleted) waiter.complete();
    _clearUpdate();
  }

  void _clearUpdate() {
    _updatingCardId = null;
    _updateBusy = false;
    _updateMessage = null;
  }

  Future<void> _deleteRow(String id, DownloadState expectedState) async {
    final IDownloadStore? s = store;
    if (s == null) return;
    try {
      await s.deleteIfState(jobId: id, expectedState: expectedState);
    } catch (_) {}
  }

  void _bump() {
    revision++;
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _cancelPendingUpdate();
    readLink?.cancel();
    super.dispose();
  }
}
