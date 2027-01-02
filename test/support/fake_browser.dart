import 'dart:async';

import 'package:downloader/domain/i_receive_share_gateway.dart';
import 'package:flutter/material.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';

/// WebView platform double: never touches a real WebView, records loads, and
/// lets the test decide when the native view finishes being created.
class FakeWebViewPlatform extends InAppWebViewPlatform {
  late PlatformInAppWebViewWidgetCreationParams params;
  final List<String> loadedUrls = <String>[];
  late final _FakeController _platformController = _FakeController(this);
  late final InAppWebViewController controller =
      InAppWebViewController.fromPlatform(platform: _platformController);

  /// Whether [createPlatformInAppWebViewWidget] has been called.
  bool created = false;

  /// Number of history entries available for [canGoBack] / [goBack].
  int historyDepth = 0;

  /// How many times the app navigated back inside the WebView.
  int goBackCalls = 0;

  /// Scripts passed to [InAppWebViewController.evaluateJavascript].
  final List<String> evaluatedScripts = <String>[];

  /// Canned answers returned from [InAppWebViewController.evaluateJavascript],
  /// keyed by the script source.
  final Map<String, Object?> scriptResults = <String, Object?>{};

  /// Holds back [InAppWebViewController.evaluateJavascript] until completed, if
  /// set.
  Completer<void>? scriptGate;

  /// Whether the native WebView is paused, as `WebView.onPause()` leaves it.
  bool isPaused = false;

  /// Holds back [InAppWebViewController.getTitle] until completed, if set.
  Completer<void>? titleGate;

  /// Current page URL reported by [InAppWebViewController.getUrl].
  String? currentUrl;

  /// Current page title reported by [InAppWebViewController.getTitle].
  String? currentTitle;

  /// Simulates the native platform view becoming ready.
  void completeCreation() => params.onWebViewCreated?.call(controller);

  /// Invokes a JavaScript handler registered by the page via
  /// `addJavaScriptHandler`, returning its callback result.
  Future<dynamic> callJsHandler(
    String name, [
    List<dynamic> args = const <dynamic>[],
  ]) async => _platformController.jsHandlers[name]?.call(args);

  /// Simulates the page requesting [url].
  Future<void> request(
    String url, {
    Map<String, String>? headers,
    bool isForMainFrame = false,
  }) async {
    await params.shouldInterceptRequest?.call(
      controller,
      WebResourceRequest(
        url: WebUri(url),
        headers: headers,
        isForMainFrame: isForMainFrame,
      ),
    );
  }

  /// Simulates the page at [url] replacing the previous one.
  void showPage(String url) {
    currentUrl = url;
    params.onLoadStart?.call(controller, WebUri(url));
  }

  /// Simulates the page at [url] finishing load with an optional [title].
  void finishPage(String url, {String? title}) {
    currentUrl = url;
    currentTitle = title;
    params.onLoadStop?.call(controller, WebUri(url));
  }

  /// Simulates the server answering the page at [url] with [status].
  void failPageWithStatus(String url, int status) {
    params.onReceivedHttpError?.call(
      controller,
      WebResourceRequest(url: WebUri(url), isForMainFrame: true),
      WebResourceResponse(statusCode: status),
    );
  }

  /// Simulates the page at [url] failing without an answer.
  void failPageWithoutNetwork(String url) {
    params.onReceivedError?.call(
      controller,
      WebResourceRequest(url: WebUri(url), isForMainFrame: true),
      WebResourceError(
        type: WebResourceErrorType.NOT_CONNECTED_TO_INTERNET,
        description: 'offline',
      ),
    );
  }

  /// Simulates a main-frame navigation attempt and returns the app's verdict.
  Future<NavigationActionPolicy?> navigate(
    String url, {
    bool isRedirect = false,
    bool hasGesture = true,
  }) async => params.shouldOverrideUrlLoading?.call(
    controller,
    NavigationAction(
      request: URLRequest(url: WebUri(url)),
      isForMainFrame: true,
      isRedirect: isRedirect,
      hasGesture: hasGesture,
    ),
  );

  @override
  PlatformInAppWebViewWidget createPlatformInAppWebViewWidget(
    PlatformInAppWebViewWidgetCreationParams params,
  ) {
    created = true;
    this.params = params;
    return _FakeWebViewWidget(params);
  }
}

class _FakeWebViewWidget extends PlatformInAppWebViewWidget {
  _FakeWebViewWidget(super.params) : super.implementation();

  @override
  Widget build(BuildContext context) => const SizedBox.expand();

  @override
  T controllerFromPlatform<T>(PlatformInAppWebViewController controller) =>
      throw UnimplementedError();

  @override
  void dispose() {}
}

class _FakeController extends PlatformInAppWebViewController {
  _FakeController(this._platform)
    : super.implementation(
        const PlatformInAppWebViewControllerCreationParams(id: 1),
      );

  final FakeWebViewPlatform _platform;
  final Map<String, JavaScriptHandlerCallback> jsHandlers =
      <String, JavaScriptHandlerCallback>{};

  @override
  void addJavaScriptHandler({
    required String handlerName,
    required JavaScriptHandlerCallback callback,
  }) {
    jsHandlers[handlerName] = callback;
  }

  @override
  Future<void> loadUrl({
    required URLRequest urlRequest,
    Uri? iosAllowingReadAccessTo,
    WebUri? allowingReadAccessTo,
  }) async {
    final String url = urlRequest.url.toString();
    _platform.currentUrl = url;
    _platform.loadedUrls.add(url);
  }

  @override
  Future<dynamic> evaluateJavascript({
    required String source,
    ContentWorld? contentWorld,
  }) async {
    _platform.evaluatedScripts.add(source);
    final Completer<void>? gate = _platform.scriptGate;
    if (gate != null) await gate.future;
    return _platform.scriptResults[source];
  }

  @override
  Future<WebUri?> getUrl() async {
    final String? url = _platform.currentUrl;
    return url == null ? null : WebUri(url);
  }

  @override
  Future<String?> getTitle() async {
    final String? title = _platform.currentTitle;
    await _platform.titleGate?.future;
    return title;
  }

  @override
  Future<void> pause() async => _platform.isPaused = true;

  @override
  Future<void> resume() async => _platform.isPaused = false;

  @override
  Future<bool> canGoBack() async => _platform.historyDepth > 0;

  @override
  Future<void> goBack() async {
    _platform.goBackCalls++;
    if (_platform.historyDepth > 0) _platform.historyDepth--;
  }
}

class FakeShareGateway implements IReceiveShareGateway {
  final StreamController<String> ctrl = StreamController<String>.broadcast();

  @override
  Stream<String> get incomingUrls => ctrl.stream;

  @override
  void dispose() => ctrl.close();
}
