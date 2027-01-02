import 'dart:async';
import 'dart:math';

import 'package:downloader/domain/download_request.dart';
import 'package:downloader/domain/i_media_extractor.dart';
import 'package:downloader/domain/link_failure_display.dart';
import 'package:downloader/domain/media_info.dart';
import 'package:downloader/domain/quality_choices.dart';
import 'package:downloader/domain/read_link_use_case.dart';
import 'package:downloader/domain/saved_video_format.dart';
import 'package:downloader/domain/video_url_matcher.dart';
import 'package:flutter/foundation.dart';

enum _VideoButtonState { idle, reading, choices, failed }

sealed class _OfferedChoice {
  const _OfferedChoice();
}

class _MediaOfferedChoice extends _OfferedChoice {
  const _MediaOfferedChoice({required this.video, required this.option});

  final MediaInfo video;
  final MediaOption option;
}

class _DirectOfferedChoice extends _OfferedChoice {
  const _DirectOfferedChoice({required this.request, required this.pageUrl});

  final DownloadRequest request;
  final String? pageUrl;
}

/// Manages the lifecycle and security checks for in-page video buttons.
///
/// Receives untrusted messages from the injected page script via
/// [handleMessage], reads post links through the shared [ReadLinkUseCase], and
/// only accepts choices that were issued for the active request and token.
class VideoButtonController {
  /// Creates a controller for the Browser tab's in-page video buttons.
  VideoButtonController({
    required this.readLink,
    required this.resolveSinglePlayerVideo,
    required this.findDirectRequest,
    required this.pageUrlFor,
    required this.onSendUpdate,
    required this.onBeforeRead,
    required this.onMediaPicked,
    required this.onDirectPicked,
    this.onReadEnded,
  });

  static const String _couldNotGetVideoMessage = 'Couldn’t get this video.';
  static const String _unsupportedSiteMessage = 'This site isn’t supported.';
  static const double _maxPageDurationDiffSeconds = 3.0;

  /// Shared link reader used with `LinkCardsController`, or null without engine.
  final ReadLinkUseCase? readLink;

  /// Returns the single offered page video when the page has exactly one.
  final DownloadRequest? Function() resolveSinglePlayerVideo;

  /// Returns an existing enriched request for [url], or creates a basic one.
  final DownloadRequest Function(String url) findDirectRequest;

  /// Returns the source page URL remembered for [url], when known.
  final String? Function(String url) pageUrlFor;

  /// Sends a state message to the injected page script.
  final void Function(Map<String, dynamic> message) onSendUpdate;

  /// Called right before a video button starts a new read so any shared/pasted
  /// link read can be cancelled without cancelling this video button.
  final VoidCallback onBeforeRead;

  /// Called when the user picks an extracted media quality.
  final void Function({required MediaInfo video, required MediaOption option})
  onMediaPicked;

  /// Called when the user picks the `Original` direct file fallback.
  final void Function({required DownloadRequest request, String? pageUrl})
  onDirectPicked;

  /// Called when a video button read finishes without starting a newer read.
  final VoidCallback? onReadEnded;

  final Random _random = Random.secure();
  late String _pageToken = _randomHex(16);
  int _requestId = 0;
  String? _videoId;
  _VideoButtonState _state = _VideoButtonState.idle;
  String? _postLink;
  bool _postLinkFromPage = false;
  double? _videoDurationSeconds;
  String? _videoFileUrl;
  bool _singlePlayer = false;
  bool _canRetry = false;
  bool _disposed = false;
  final Map<String, _OfferedChoice> _offeredChoices =
      <String, _OfferedChoice>{};

  /// Per-page cryptographic token required on every incoming JS message.
  String get pageToken => _pageToken;

  /// Whether a video button read is currently in progress.
  bool get isReading => _state == _VideoButtonState.reading;

  /// Generates and returns a fresh per-page security token.
  String rotatePageToken() => _pageToken = _randomHex(16);

  /// Handles a message sent from the page's `'videoButton'` JS handler.
  ///
  /// Defensively ignores malformed payloads, missing or mismatched tokens,
  /// unknown actions, non-http(s) URLs, stale request ids, and forged choice
  /// ids. Never throws.
  void handleMessage(List<dynamic> args) {
    if (_disposed || args.isEmpty) return;
    final Object? raw = args.first;
    if (raw is! Map<dynamic, dynamic>) return;
    final Object? token = raw['token'];
    if (token is! String || token.isEmpty || token != _pageToken) return;
    final Object? action = raw['action'];
    if (action is! String) return;

    switch (action) {
      case 'tap':
        _handleTap(raw);
      case 'cancel':
        _handleCancel(raw);
      case 'retry':
        _handleRetry(raw);
      case 'pick':
        _handlePick(raw);
      case 'close':
        _handleClose(raw);
    }
  }

  /// Cancels any active video button read or open panel.
  void cancel({bool notifyEnded = true}) {
    if (_disposed || _state == _VideoButtonState.idle) return;
    _clearAndEmitIdle(notifyEnded: notifyEnded);
  }

  /// Rotates the page token, clears state, and resets all page buttons to
  /// `idle`, e.g. when a new page starts loading.
  void reset() {
    if (_disposed) return;
    rotatePageToken();
    _clearAndEmitIdle();
  }

  /// Marks this controller disposed so late async results are ignored.
  void dispose() {
    _disposed = true;
    _offeredChoices.clear();
  }

  void _handleTap(Map<dynamic, dynamic> payload) {
    final String? videoId = _nonEmptyString(payload['videoId']);
    if (videoId == null) return;
    final String? postLink = _safeHttpUrl(payload['postLink']);
    final bool postLinkFromPage = payload['postLinkFromPage'] == true;
    final double? videoDurationSeconds = _asPositiveDouble(
      payload['videoDuration'],
    );
    final String? rawFileUrl = _safeHttpUrl(payload['videoFileUrl']);
    final String? videoFileUrl = rawFileUrl == null
        ? null
        : _stripFragment(rawFileUrl);
    final bool singlePlayer = payload['singlePlayer'] == true;

    _startRead(
      videoId: videoId,
      postLink: postLink,
      postLinkFromPage: postLinkFromPage,
      videoDurationSeconds: videoDurationSeconds,
      videoFileUrl: videoFileUrl,
      singlePlayer: singlePlayer,
    );
  }

  void _handleCancel(Map<dynamic, dynamic> payload) {
    final String? videoId = _nonEmptyString(payload['videoId']);
    final int? requestId = _asInt(payload['requestId']);
    if (videoId == null || requestId == null) return;
    if (requestId != _requestId ||
        videoId != _videoId ||
        _state != _VideoButtonState.reading) {
      return;
    }
    _requestId++;
    _resetFields();
    readLink?.cancel();
    _emit(<String, dynamic>{
      'state': 'idle',
      'videoId': videoId,
      'requestId': requestId,
    });
    onReadEnded?.call();
  }

  void _handleClose(Map<dynamic, dynamic> payload) {
    final String? videoId = _nonEmptyString(payload['videoId']);
    final int? requestId = _asInt(payload['requestId']);
    if (videoId == null || requestId == null) return;
    if (requestId != _requestId ||
        videoId != _videoId ||
        _state == _VideoButtonState.idle) {
      return;
    }
    final bool wasReading = _state == _VideoButtonState.reading;
    _requestId++;
    _resetFields();
    if (wasReading) readLink?.cancel();
    _emit(<String, dynamic>{
      'state': 'idle',
      'videoId': videoId,
      'requestId': requestId,
    });
    if (wasReading) onReadEnded?.call();
  }

  void _handleRetry(Map<dynamic, dynamic> payload) {
    final String? videoId = _nonEmptyString(payload['videoId']);
    final int? requestId = _asInt(payload['requestId']);
    if (videoId == null || requestId == null) return;
    if (requestId != _requestId ||
        videoId != _videoId ||
        _state != _VideoButtonState.failed ||
        !_canRetry) {
      return;
    }
    // Never trust URLs from a retry payload; reuse the active session values.
    _startRead(
      videoId: videoId,
      postLink: _postLink,
      postLinkFromPage: _postLinkFromPage,
      videoDurationSeconds: _videoDurationSeconds,
      videoFileUrl: _videoFileUrl,
      singlePlayer: _singlePlayer,
    );
  }

  void _handlePick(Map<dynamic, dynamic> payload) {
    final String? videoId = _nonEmptyString(payload['videoId']);
    final int? requestId = _asInt(payload['requestId']);
    final String? choiceId = _nonEmptyString(payload['choiceId']);
    if (videoId == null || requestId == null || choiceId == null) return;
    if (requestId != _requestId ||
        videoId != _videoId ||
        _state != _VideoButtonState.choices) {
      return;
    }
    final _OfferedChoice? chosen = _offeredChoices[choiceId];
    if (chosen == null) return;

    _requestId++;
    _resetFields();
    _emit(<String, dynamic>{
      'state': 'idle',
      'videoId': videoId,
      'requestId': requestId,
    });

    switch (chosen) {
      case _MediaOfferedChoice(:final MediaInfo video, :final MediaOption option):
        onMediaPicked(video: video, option: option);
      case _DirectOfferedChoice(
        :final DownloadRequest request,
        :final String? pageUrl,
      ):
        onDirectPicked(request: request, pageUrl: pageUrl);
    }
  }

  void _startRead({
    required String videoId,
    required String? postLink,
    required bool postLinkFromPage,
    required double? videoDurationSeconds,
    required String? videoFileUrl,
    required bool singlePlayer,
  }) {
    final bool wasReading = _state == _VideoButtonState.reading;
    final int requestId = ++_requestId;
    _resetFields();
    if (wasReading) readLink?.cancel();

    _videoId = videoId;
    _state = _VideoButtonState.reading;
    _postLink = postLink;
    _postLinkFromPage = postLinkFromPage;
    _videoDurationSeconds = videoDurationSeconds;
    _videoFileUrl = videoFileUrl;
    _singlePlayer = singlePlayer;

    onBeforeRead();
    if (_disposed || requestId != _requestId) return;

    _emit(<String, dynamic>{
      'state': 'reading',
      'videoId': videoId,
      'requestId': requestId,
    });

    final ReadLinkUseCase? useCase = readLink;
    if (postLink != null && useCase != null) {
      unawaited(_readPostLink(useCase, videoId, requestId, postLink));
      return;
    }
    _offerOriginalFallback(videoId, requestId);
  }

  Future<void> _readPostLink(
    ReadLinkUseCase useCase,
    String videoId,
    int requestId,
    String postLink,
  ) async {
    final ReadLinkResult result = await useCase.read(postLink);
    if (_disposed || requestId != _requestId) return;

    switch (result) {
      case ReadLinkSuperseded():
        _requestId++;
        _resetFields();
        _emit(<String, dynamic>{
          'state': 'idle',
          'videoId': videoId,
          'requestId': requestId,
        });
        onReadEnded?.call();
      case ReadLinkVideos(:final List<MediaInfo> videos):
        if (videos.isEmpty) {
          _offerOriginalFallback(videoId, requestId);
          return;
        }
        final MediaInfo candidate = videos.first;
        if (!_durationMatchesPageVideo(candidate)) {
          _offerOriginalFallback(videoId, requestId);
          return;
        }
        _offerMediaChoices(videoId, requestId, candidate);
      case ReadLinkFailed(:final MediaFailure failure):
        if (failure == MediaFailure.cancelled) {
          _requestId++;
          _resetFields();
          _emit(<String, dynamic>{
            'state': 'idle',
            'videoId': videoId,
            'requestId': requestId,
          });
          onReadEnded?.call();
          return;
        }
        final ({String message, bool canRetry}) display = _failureDisplay(
          failure,
        );
        if (failure == MediaFailure.drmProtected ||
            failure == MediaFailure.liveStream) {
          _emitFailed(
            videoId: videoId,
            requestId: requestId,
            message: display.message,
            canRetry: display.canRetry,
          );
          return;
        }
        _offerOriginalFallback(
          videoId,
          requestId,
          failureMessage: display.message,
          canRetry: display.canRetry,
        );
    }
  }

  void _offerMediaChoices(String videoId, int requestId, MediaInfo video) {
    final List<QualityChoice> named = buildQualityChoices(video.options);
    _offeredChoices.clear();

    final List<Map<String, dynamic>> choicePayloads = <Map<String, dynamic>>[];
    for (final QualityChoice choice in named) {
      final String id = _issueChoiceId();
      _offeredChoices[id] = _MediaOfferedChoice(
        video: video,
        option: choice.option,
      );
      choicePayloads.add(<String, dynamic>{
        'id': id,
        'name': choice.name,
        'description': choice.description,
        'size': SavedVideoFormat.formatFileSize(choice.option.sizeBytes),
      });
    }

    final List<Map<String, dynamic>> allOptionPayloads =
        <Map<String, dynamic>>[];
    for (final MediaOption option in video.options) {
      final String id = _issueChoiceId();
      _offeredChoices[id] = _MediaOfferedChoice(video: video, option: option);
      allOptionPayloads.add(<String, dynamic>{
        'id': id,
        'name': option.label,
        'description': option.container,
        'size': SavedVideoFormat.formatFileSize(option.sizeBytes),
      });
    }

    _state = _VideoButtonState.choices;
    _canRetry = false;
    _emit(<String, dynamic>{
      'state': 'choices',
      'videoId': videoId,
      'requestId': requestId,
      'choices': choicePayloads,
      'allOptions': allOptionPayloads,
      'showAllOnly': choicePayloads.isEmpty,
    });
    onReadEnded?.call();
  }

  void _offerOriginalFallback(
    String videoId,
    int requestId, {
    String failureMessage = _couldNotGetVideoMessage,
    bool canRetry = true,
  }) {
    if (_disposed || requestId != _requestId) return;
    DownloadRequest? direct;
    final String? fileUrl = _videoFileUrl;
    if (fileUrl != null) {
      final DownloadRequest candidate = findDirectRequest(fileUrl);
      if (_canOfferDirect(candidate)) {
        direct = candidate;
      }
    } else if (_singlePlayer) {
      final DownloadRequest? candidate = resolveSinglePlayerVideo();
      if (candidate != null && _canOfferDirect(candidate)) {
        direct = candidate;
      }
    }

    if (direct != null) {
      final String choiceId = _issueChoiceId();
      _offeredChoices.clear();
      _offeredChoices[choiceId] = _DirectOfferedChoice(
        request: direct,
        pageUrl: pageUrlFor(direct.url),
      );
      _state = _VideoButtonState.choices;
      _canRetry = false;
      _emit(<String, dynamic>{
        'state': 'choices',
        'videoId': videoId,
        'requestId': requestId,
        'choices': <Map<String, dynamic>>[
          <String, dynamic>{
            'id': choiceId,
            'name': 'Original',
            'description': '',
            'size': SavedVideoFormat.formatFileSize(direct.contentLength),
          },
        ],
        'allOptions': const <Map<String, dynamic>>[],
        'showAllOnly': false,
      });
      onReadEnded?.call();
      return;
    }

    _emitFailed(
      videoId: videoId,
      requestId: requestId,
      message: failureMessage,
      canRetry: canRetry,
    );
  }

  static ({String message, bool canRetry}) _failureDisplay(
    MediaFailure failure,
  ) => switch (failure) {
    MediaFailure.loginRequired => (
      message: FailureCardDisplay.loginRequired.message,
      canRetry: false,
    ),
    MediaFailure.privateVideo => (
      message: FailureCardDisplay.privateVideo.message,
      canRetry: false,
    ),
    MediaFailure.unsupported => (
      message: _unsupportedSiteMessage,
      canRetry: false,
    ),
    MediaFailure.network => (
      message: FailureCardDisplay.network.message,
      canRetry: true,
    ),
    MediaFailure.rateLimited => (
      message: FailureCardDisplay.rateLimited.message,
      canRetry: true,
    ),
    MediaFailure.engineOutdated => (
      message: FailureCardDisplay.engineOutdated.message,
      canRetry: true,
    ),
    MediaFailure.linkExpired => (
      message: FailureCardDisplay.linkExpired.message,
      canRetry: true,
    ),
    MediaFailure.noSpace => (
      message: FailureCardDisplay.noSpace.message,
      canRetry: true,
    ),
    MediaFailure.drmProtected => (
      message: FailureCardDisplay.drmProtected.message,
      canRetry: false,
    ),
    MediaFailure.liveStream => (
      message: FailureCardDisplay.liveStream.message,
      canRetry: false,
    ),
    MediaFailure.unknown ||
    MediaFailure.saveFailed ||
    MediaFailure.cancelled => (
      message: _couldNotGetVideoMessage,
      canRetry: true,
    ),
  };

  void _emitFailed({
    required String videoId,
    required int requestId,
    required String message,
    required bool canRetry,
  }) {
    _offeredChoices.clear();
    _state = _VideoButtonState.failed;
    _canRetry = canRetry;
    _emit(<String, dynamic>{
      'state': 'failed',
      'videoId': videoId,
      'requestId': requestId,
      'message': message,
      'canRetry': canRetry,
    });
    onReadEnded?.call();
  }

  void _clearAndEmitIdle({bool notifyEnded = true}) {
    final bool wasReading = _state == _VideoButtonState.reading;
    final int requestId = ++_requestId;
    _resetFields();
    if (wasReading) readLink?.cancel();
    _emit(<String, dynamic>{
      'state': 'idle',
      'videoId': null,
      'requestId': requestId,
    });
    if (wasReading && notifyEnded) onReadEnded?.call();
  }

  void _resetFields() {
    _videoId = null;
    _state = _VideoButtonState.idle;
    _postLink = null;
    _postLinkFromPage = false;
    _videoDurationSeconds = null;
    _videoFileUrl = null;
    _singlePlayer = false;
    _canRetry = false;
    _offeredChoices.clear();
  }

  bool _durationMatchesPageVideo(MediaInfo video) {
    if (!_postLinkFromPage) return true;
    final double? playerSeconds = _videoDurationSeconds;
    final Duration? extracted = video.duration;
    if (playerSeconds == null || extracted == null) return false;
    final double extractedSeconds = extracted.inMilliseconds / 1000.0;
    return (extractedSeconds - playerSeconds).abs() <=
        _maxPageDurationDiffSeconds;
  }

  String _randomHex(int bytes) {
    final StringBuffer buffer = StringBuffer();
    for (int i = 0; i < bytes; i++) {
      buffer.write(_random.nextInt(256).toRadixString(16).padLeft(2, '0'));
    }
    return buffer.toString();
  }

  String _issueChoiceId() {
    String id;
    do {
      id = 'c_${_randomHex(8)}';
    } while (_offeredChoices.containsKey(id));
    return id;
  }

  void _emit(Map<String, dynamic> message) {
    if (_disposed) return;
    onSendUpdate(message);
  }

  static String? _nonEmptyString(Object? raw) {
    if (raw is! String) return null;
    final String trimmed = raw.trim();
    return trimmed.isEmpty ? null : trimmed;
  }

  static int? _asInt(Object? raw) => raw is int ? raw : null;

  static double? _asPositiveDouble(Object? raw) {
    if (raw is! num) return null;
    final double value = raw.toDouble();
    if (!value.isFinite || value <= 0) return null;
    return value;
  }

  static String _stripFragment(String url) => url.split('#').first;

  static bool _canOfferDirect(DownloadRequest request) {
    if (_safeHttpUrl(request.url) == null) return false;
    if (request.needsResolve) return false;
    if (request.kind == VideoKind.dash) return false;
    if (VideoUrlMatcher.isDashUrl(request.url)) return false;
    return true;
  }

  static String? _safeHttpUrl(Object? raw) {
    if (raw is! String) return null;
    final String trimmed = raw.trim();
    if (trimmed.isEmpty) return null;
    final Uri? uri = Uri.tryParse(trimmed);
    if (uri == null || !uri.hasAuthority) return null;
    final String scheme = uri.scheme.toLowerCase();
    if (scheme != 'http' && scheme != 'https') return null;
    if (uri.host.isEmpty) return null;
    return trimmed;
  }
}
