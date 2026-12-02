import 'dart:convert';

import 'package:core_erp/core/network/authenticated_http_client.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;

// A save cut off by a server restart lands once (owner, 2026-12-02: "what
// happens if a client is using the app and the server is restarted").
// Every write carries an idempotency key and is sent again — with the SAME
// key — while the server is away; the server applies a key once.

class _Server extends http.BaseClient {
  _Server(this.answers);

  /// What each send answers: a status, or null for "connection refused".
  final List<(int, Map<String, String>)?> answers;
  final List<http.Request> seen = [];

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    seen.add(request as http.Request);
    final answer = answers.removeAt(0);
    if (answer == null) throw http.ClientException('Connection refused');
    return http.StreamedResponse(
      Stream.value(utf8.encode('{}')),
      answer.$1,
      headers: answer.$2,
    );
  }
}

AuthenticatedHttpClient _client(_Server server, List<Duration> slept) =>
    AuthenticatedHttpClient(
      tokenResolver: () => 'token',
      inner: server,
      sleep: (d) async => slept.add(d),
    );

void main() {
  test('a write survives a restart: refused, then "restarting", then saved — one key', () async {
    final server = _Server([
      null,
      (503, {'retry-after': '2'}),
      (200, {}),
    ]);
    final slept = <Duration>[];
    final response = await _client(server, slept).post(
      Uri.parse('http://x/api/machines'),
      body: jsonEncode({'name': 'PP-10'}),
    );
    expect(response.statusCode, 200);
    expect(server.seen, hasLength(3));
    final keys = server.seen.map((r) => r.headers[kIdempotencyHeader]).toSet();
    expect(keys, hasLength(1), reason: 'the same key every time');
    expect(keys.single, matches(RegExp(r'^[0-9a-f-]{36}$')));
    expect(server.seen.every((r) => r.body == '{"name":"PP-10"}'), isTrue);
    expect(slept, [const Duration(seconds: 1), const Duration(seconds: 2)],
        reason: 'the first wait, then the server\'s own Retry-After');
  });

  test('a refusal is an answer: returned at once, not retried', () async {
    for (final status in [400, 401, 409, 500]) {
      final server = _Server([(status, {})]);
      final response = await _client(server, []).post(Uri.parse('http://x/api/items'), body: '{}');
      expect(response.statusCode, status);
      expect(server.seen, hasLength(1), reason: '$status');
    }
    // A 503 that does not say to come back (no file store) too.
    final server = _Server([(503, {})]);
    expect((await _client(server, []).post(Uri.parse('http://x/api/assets'))).statusCode, 503);
    expect(server.seen, hasLength(1));
  });

  test('gives up after the last wait, with the server\'s answer', () async {
    final server = _Server(List.filled(7, (503, {'retry-after': '1'}), growable: true));
    final slept = <Duration>[];
    final response = await _client(server, slept).put(Uri.parse('http://x/api/dies/1'), body: '{}');
    expect(response.statusCode, 503);
    expect(server.seen, hasLength(7));
    expect(slept, hasLength(6));
  });

  test('reads are not keyed or retried; a write the outbox keyed keeps its key', () async {
    final reads = _Server([(503, {'retry-after': '1'})]);
    await _client(reads, []).get(Uri.parse('http://x/api/machines'));
    expect(reads.seen.single.headers.containsKey(kIdempotencyHeader), isFalse);

    final outbox = _Server([(503, {'retry-after': '1'})]);
    await _client(outbox, []).post(
      Uri.parse('http://x/api/challans'),
      headers: {'X-Idempotency-Key': 'outbox-entry-1234'},
      body: '{}',
    );
    expect(outbox.seen, hasLength(1), reason: 'the outbox retries its own');
    expect(outbox.seen.single.headers['X-Idempotency-Key'], 'outbox-entry-1234');
  });
}
