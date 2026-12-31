import 'i_engine_updater.dart';
import 'i_media_extractor.dart';
import 'media_info.dart';

/// Follow-up action offered when reading a link fails.
enum LinkFailureAction {
  /// No action button is shown.
  none,

  /// Offer to read the same link again.
  retry,

  /// Offer to open the link in the Browser tab.
  open,

  /// Offer to open the source page in the Browser tab.
  openPage,

  /// Offer to update the extraction engine and then read the link again.
  updateEngine,
}

/// Outcome of [ReadLinkUseCase.read].
sealed class ReadLinkResult {
  /// Creates a link-read result.
  const ReadLinkResult();
}

/// The link yielded one or more downloadable videos.
class ReadLinkVideos extends ReadLinkResult {
  /// Creates a successful result.
  const ReadLinkVideos(this.videos);

  /// Videos extracted from the link.
  final List<MediaInfo> videos;
}

/// Reading the link failed, with the next step the caller should take.
class ReadLinkFailed extends ReadLinkResult {
  /// Creates a failure result.
  const ReadLinkFailed(
    this.url,
    this.failure, {
    required this.openInBrowser,
    required this.action,
  });

  /// The link that was being read.
  final String url;

  /// Why reading failed.
  final MediaFailure failure;

  /// Whether the caller should fall back to opening [url] in the browser.
  final bool openInBrowser;

  /// Optional follow-up action to offer alongside the failure message.
  final LinkFailureAction action;
}

/// A newer link or [ReadLinkUseCase.cancel] made this answer obsolete.
class ReadLinkSuperseded extends ReadLinkResult {
  /// Creates a superseded result.
  const ReadLinkSuperseded();
}

/// Outcome of [ReadLinkUseCase.updateEngine].
enum EngineUpdateOutcome {
  /// A newer engine was installed; the caller should read the link again.
  updated,

  /// The installed engine is already the newest version.
  alreadyLatest,

  /// A download is running so the engine could not be updated yet.
  busy,

  /// Fetching or verifying the update failed.
  failed,

  /// A newer link or [ReadLinkUseCase.cancel] made this result obsolete.
  superseded,
}

/// Reads videos behind page links while ignoring answers about earlier links.
///
/// Pure Dart with no Flutter or infrastructure dependencies so both screens
/// and background services can run it.
class ReadLinkUseCase {
  /// Creates a use case backed by [_extractor].
  ReadLinkUseCase(this._extractor);

  final IMediaExtractor _extractor;

  /// Counts opened links and cancellations so late answers are dropped.
  int _linkCount = 0;

  /// Whether an extraction started by [read] has not yet settled.
  bool _reading = false;

  /// A use case on the same extractor whose engine updates no link supersedes.
  ReadLinkUseCase forEngineUpdates() => ReadLinkUseCase(_extractor);

  /// Drops any in-flight link read or engine update result.
  void cancel() {
    _linkCount++;
    _reading = false;
    _extractor.cancel();
  }

  /// Extracts the videos behind [url].
  ///
  /// Starting a new call supersedes any earlier in-flight call so its late
  /// result returns [ReadLinkSuperseded].
  Future<ReadLinkResult> read(String url) async {
    final int link = ++_linkCount;
    if (_reading) {
      _extractor.cancel();
    }
    _reading = true;
    try {
      final List<MediaInfo> videos = await _extractor.extract(url);
      if (link != _linkCount) return const ReadLinkSuperseded();
      _reading = false;
      return ReadLinkVideos(videos);
    } catch (e) {
      if (link != _linkCount) return const ReadLinkSuperseded();
      _reading = false;
      final MediaFailure failure = e is MediaExtractionException
          ? e.failure
          : MediaFailure.unknown;
      return resultForFailure(url, failure);
    }
  }

  /// Maps [failure] for [url] to its next step without inspecting UI state.
  ///
  /// Failed links never open the browser automatically; the user chooses Open
  /// or Open page on the card.
  static ReadLinkFailed resultForFailure(String url, MediaFailure failure) {
    final LinkFailureAction action = switch (failure) {
      MediaFailure.engineOutdated => LinkFailureAction.updateEngine,
      MediaFailure.network ||
      MediaFailure.noSpace ||
      MediaFailure.rateLimited ||
      MediaFailure.saveFailed => LinkFailureAction.retry,
      MediaFailure.unsupported ||
      MediaFailure.unknown ||
      MediaFailure.loginRequired ||
      MediaFailure.privateVideo => LinkFailureAction.open,
      MediaFailure.linkExpired => LinkFailureAction.openPage,
      MediaFailure.drmProtected ||
      MediaFailure.liveStream ||
      MediaFailure.cancelled => LinkFailureAction.none,
    };
    return ReadLinkFailed(
      url,
      failure,
      openInBrowser: false,
      action: action,
    );
  }

  /// Updates the extraction engine for the current link attempt.
  ///
  /// Returns [EngineUpdateOutcome.superseded] if [cancel] or [read] was called
  /// before [updater] finished.
  Future<EngineUpdateOutcome> updateEngine(IEngineUpdater updater) async {
    final int link = _linkCount;
    EngineUpdateOutcome outcome;
    try {
      outcome = await updater.update() == EngineUpdate.alreadyLatest
          ? EngineUpdateOutcome.alreadyLatest
          : EngineUpdateOutcome.updated;
    } on EngineBusyException {
      outcome = EngineUpdateOutcome.busy;
    } catch (_) {
      outcome = EngineUpdateOutcome.failed;
    }
    if (link != _linkCount) return EngineUpdateOutcome.superseded;
    return outcome;
  }
}
