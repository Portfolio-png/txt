import 'dart:async';
import 'dart:math';

import 'package:http/http.dart' as http;

import '../sync/api_version.dart';

typedef AuthTokenResolver = String? Function();
typedef UnauthorizedCallback = void Function();

/// Which sitting the write happening now belongs to, or null. See
/// `SittingScope`.
typedef SittingResolver = String? Function();

/// The header the server reads a sitting from.
const String kSittingHeader = 'X-Paper-Sitting';

/// The header a write carries so the server applies it at most once.
const String kIdempotencyHeader = 'X-Idempotency-Key';

class AuthenticatedHttpClient extends http.BaseClient {
  AuthenticatedHttpClient({
    required AuthTokenResolver tokenResolver,
    UnauthorizedCallback? onUnauthorized,
    SittingResolver? sittingResolver,
    http.Client? inner,
    Future<void> Function(Duration)? sleep,
    List<Duration>? retryDelays,
  }) : _tokenResolver = tokenResolver,
       _onUnauthorized = onUnauthorized,
       _sittingResolver = sittingResolver,
       _inner = inner ?? http.Client(),
       _sleep = sleep ?? Future<void>.delayed,
       _retryDelays = retryDelays ?? kWriteRetryDelays;

  /// How long a write waits between tries while the server is away — a
  /// restart takes a few seconds; these cover about half a minute.
  static const List<Duration> kWriteRetryDelays = [
    Duration(seconds: 1),
    Duration(seconds: 2),
    Duration(seconds: 3),
    Duration(seconds: 5),
    Duration(seconds: 8),
    Duration(seconds: 13),
  ];

  final Future<void> Function(Duration) _sleep;
  final List<Duration> _retryDelays;

  static final Random _random = Random.secure();

  /// A version 4 UUID: one save's key, kept across its retries.
  static String newIdempotencyKey() {
    final b = List<int>.generate(16, (_) => _random.nextInt(256));
    b[6] = (b[6] & 0x0f) | 0x40;
    b[8] = (b[8] & 0x3f) | 0x80;
    String hex(int from, int to) =>
        b.sublist(from, to).map((x) => x.toRadixString(16).padLeft(2, '0')).join();
    return '${hex(0, 4)}-${hex(4, 6)}-${hex(6, 8)}-${hex(8, 10)}-${hex(10, 16)}';
  }

  static bool _isWrite(String method) =>
      method == 'POST' || method == 'PUT' || method == 'PATCH' || method == 'DELETE';

  /// The server is away or not ready — not a refusal of this write: a proxy
  /// with nothing behind it (502, 504), or a 503 / 409 that says to come back
  /// (Retry-After: starting, restarting, the same key still running). A 503
  /// without it (no file store set up) is an answer, returned at once.
  static bool _transient(http.StreamedResponse r) =>
      r.statusCode == 502 ||
      r.statusCode == 504 ||
      ((r.statusCode == 503 || r.statusCode == 409) &&
          r.headers.containsKey('retry-after'));

  static http.Request _copy(http.Request original) {
    final copy = http.Request(original.method, original.url)
      ..headers.addAll(original.headers)
      ..followRedirects = original.followRedirects
      ..maxRedirects = original.maxRedirects
      ..persistentConnection = original.persistentConnection
      ..bodyBytes = original.bodyBytes;
    return copy;
  }

  final AuthTokenResolver _tokenResolver;
  final UnauthorizedCallback? _onUnauthorized;
  final SittingResolver? _sittingResolver;
  final http.Client _inner;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final token = _tokenResolver();
    if (token != null && token.isNotEmpty) {
      request.headers['Authorization'] = 'Bearer $token';
    }
    // Which request shape this is, so the server converts an older one
    // (backend/kernel/api-versions.js). Kept when already set: an outbox entry
    // names the version it was recorded at, which may be older than this build.
    if (!request.headers.keys.any((k) => k.toLowerCase() == 'x-paper-api-version')) {
      request.headers[kApiVersionHeader] = '$kPaperApiVersion';
    }
    // Writes only. A GET changes nothing, so tagging it would put reads in a
    // record of what was done — and it would also vary the request while a
    // sitting is open, which is the one thing a conditional cache must not see.
    if (request.method != 'GET') {
      final sitting = _sittingResolver?.call();
      if (sitting != null && sitting.isNotEmpty) {
        request.headers[kSittingHeader] = sitting;
      }
    }
    final response = await _sendWrite(request);
    if ((response.statusCode == 401 || response.statusCode == 403) &&
        token != null &&
        token.isNotEmpty) {
      _onUnauthorized?.call();
    }
    return response;
  }

  /// Every write carries an idempotency key and is sent again — with the same
  /// key — while the server is restarting (owner, 2026-12-02: "what happens
  /// if a client is using the app and the server is restarted"). The server
  /// applies a key once and replays its answer to a repeat
  /// (kernel/idempotency.js), so a save cut off by a restart lands once, and
  /// the person never sees an error for it.
  ///
  /// Not retried here: reads; a body that cannot be sent twice (an upload's
  /// stream); a write that already has a key (the outbox retries its own).
  Future<http.StreamedResponse> _sendWrite(http.BaseRequest request) async {
    if (!_isWrite(request.method) ||
        request is! http.Request ||
        request.headers.keys.any((k) => k.toLowerCase() == 'x-idempotency-key')) {
      return _inner.send(request);
    }
    request.headers[kIdempotencyHeader] = newIdempotencyKey();
    var attempt = request;
    for (var tries = 0; ; tries += 1) {
      final last = tries >= _retryDelays.length;
      try {
        final response = await _inner.send(attempt);
        if (last || !_transient(response)) return response;
        // Read and dropped, so the connection is free for the next try.
        await response.stream.drain<void>();
        final asked = int.tryParse(response.headers['retry-after'] ?? '');
        await _sleep(asked != null && asked > 0 && asked <= 30
            ? Duration(seconds: asked)
            : _retryDelays[tries]);
      } on http.ClientException {
        if (last) rethrow;
        await _sleep(_retryDelays[tries]);
      } on TimeoutException {
        if (last) rethrow;
        await _sleep(_retryDelays[tries]);
      }
      attempt = _copy(request);
    }
  }

  @override
  void close() {
    _inner.close();
    super.close();
  }
}
