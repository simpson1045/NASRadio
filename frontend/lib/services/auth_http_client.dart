import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:http/http.dart' as http;
import 'app_logger.dart';

const Symbol _scopeKey = #nasradioRequestScope;
const Symbol _deadlineKey = #nasradioRequestDeadline;

/// Reads with no deadline of their own are aborted after this.
const Duration kReadDeadline = Duration(seconds: 90);

/// Requests made inside [body] are aborted (connection closed) if the
/// server hasn't started answering within [limit]. A plain `.timeout()`
/// only stops *waiting*: the socket stays open until the server answers,
/// so on Dec 3, 2026, while the NAS was frozen for 15 minutes, every
/// health check and playback save piled up as a hung connection (some
/// 900 s). Use this for anything that repeats or fires on every click.
Future<R> withDeadline<R>(Duration limit, Future<R> Function() body) =>
    runZoned(body, zoneValues: {_deadlineKey: limit});

/// A screen's reads, cancellable as a group. GETs made inside [run] (and
/// everything they await) go over this scope's own connection; [cancel]
/// closes it, dropping whatever is still in flight, so leaving a screen
/// mid-load stops asking the NAS for things nobody will see. Writes
/// (POST/PUT/DELETE) never use it: a save must not die with its screen.
/// Nov 27, 2026 (simpson1045: "on a shitty dual core NAS that can save performance").
class RequestScope {
  final http.Client _client = http.Client();
  bool _cancelled = false;
  bool get isCancelled => _cancelled;

  Future<R> run<R>(Future<R> Function() body) =>
      runZoned(body, zoneValues: {_scopeKey: this});

  void cancel() {
    if (_cancelled) return;
    _cancelled = true;
    _client.close();
  }

  static RequestScope? get current => Zone.current[_scopeKey] as RequestScope?;
}

/// Screens: `with RequestScopeMixin`, then start loads with `scoped(_load)`.
/// Leaving the screen cancels them.
mixin RequestScopeMixin<T extends StatefulWidget> on State<T> {
  final RequestScope requests = RequestScope();

  Future<R> scoped<R>(Future<R> Function() body) => requests.run(body);

  @override
  void dispose() {
    requests.cancel();
    super.dispose();
  }
}

/// An http.Client that attaches the auth bearer token to every outgoing
/// request and reports session expiry. Routing all of ApiService's calls
/// through this single client means the token is injected in one place
/// instead of on 135 call sites.
class AuthHttpClient extends http.BaseClient {
  final http.Client _inner = http.Client();

  String? _token;

  /// Called when a request that *carried* a token comes back 401 — i.e. the
  /// token is expired/revoked and the user must re-login. NOT fired for 401s
  /// on requests without a token (e.g. a failed login attempt), so a bad
  /// password doesn't masquerade as a session timeout.
  void Function()? onUnauthorized;

  void setToken(String? token) => _token = token;

  String? get token => _token;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final hadToken = _token != null && _token!.isNotEmpty;
    if (hadToken) {
      request.headers['Authorization'] = 'Bearer $_token';
    }
    // Slow-request trail: an app that "sat there dead" (Oct 27) left no clue
    // which call was stuck. Time to response headers (a streamed body isn't
    // counted); the log-ship call itself is skipped to avoid a feedback loop.
    final sw = Stopwatch()..start();
    final path = request.url.path;
    // Reads started inside a screen's RequestScope use its connection.
    final scope = (request.method == 'GET' || request.method == 'HEAD')
        ? RequestScope.current
        : null;
    if (scope != null && scope.isCancelled) {
      throw http.ClientException('cancelled: left the screen', request.url);
    }
    // Hard deadline to the response headers: an explicit withDeadline(), or
    // kReadDeadline for reads. Writes without one (imports, YouTube
    // downloads, uploads: legitimately minutes) keep waiting as before.
    final deadline = Zone.current[_deadlineKey] as Duration? ??
        (scope != null || request.method == 'GET' || request.method == 'HEAD'
            ? kReadDeadline
            : null);
    http.BaseRequest toSend = request;
    Timer? deadlineTimer;
    if (deadline != null && request is http.Request && request is! http.Abortable) {
      final abort = Completer<void>();
      toSend = http.AbortableRequest(request.method, request.url,
          abortTrigger: abort.future)
        ..headers.addAll(request.headers)
        ..followRedirects = request.followRedirects
        ..maxRedirects = request.maxRedirects
        ..persistentConnection = request.persistentConnection
        ..bodyBytes = request.bodyBytes;
      deadlineTimer = Timer(deadline, () {
        if (!abort.isCompleted) abort.complete();
      });
    }
    final http.StreamedResponse response;
    try {
      response = await (scope?._client ?? _inner).send(toSend);
    } on http.RequestAbortedException {
      if (!path.endsWith('/logs/ingest')) {
        AppLogger.instance.warning(
            '⏱️ [http] ${request.method} $path aborted: no answer in ${deadline!.inSeconds}s');
      }
      throw TimeoutException('No answer from the server in ${deadline!.inSeconds}s ($path)');
    } catch (e) {
      if (scope != null && scope.isCancelled) rethrow; // left the screen
      if (sw.elapsedMilliseconds > 3000 && !path.endsWith('/logs/ingest')) {
        AppLogger.instance.warning(
            '🐢 [http] ${request.method} $path FAILED after ${_secs(sw)}: $e');
      }
      rethrow;
    } finally {
      deadlineTimer?.cancel();
    }
    if (sw.elapsedMilliseconds > 3000 && !path.endsWith('/logs/ingest')) {
      AppLogger.instance.warning(
          '🐢 [http] ${request.method} $path -> ${response.statusCode} in ${_secs(sw)} '
          '(${request.url.host})');
    }
    if (response.statusCode == 401 && hadToken) {
      onUnauthorized?.call();
    }
    return response;
  }

  static String _secs(Stopwatch sw) =>
      '${(sw.elapsedMilliseconds / 1000).toStringAsFixed(1)}s';

  @override
  void close() {
    _inner.close();
    super.close();
  }
}

/// App-wide singleton so both static and instance code in ApiService can route
/// through the same token-injecting client.
final AuthHttpClient appHttpClient = AuthHttpClient();
