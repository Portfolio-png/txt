import 'dart:convert';

import 'package:http/http.dart' as http;

import '../../../core/services/party_import_service.dart';
import '../domain/action_center_models.dart';

class ActionCenterApiException implements Exception {
  ActionCenterApiException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// Talks to the Action Center + Trash backend endpoints
/// (`/api/action-center/issues`, `/api/trash`, `/api/trash/restore`).
class ActionCenterRepository {
  ActionCenterRepository({
    http.Client? client,
    this.baseUrl = 'http://localhost:8080',
    this.useMockResponses = true,
  }) : _client = client ?? http.Client();

  final http.Client _client;
  final String baseUrl;
  final bool useMockResponses;

  /// The mock's import problems, so tests and the demo see them come and go.
  final List<ImportProblem> _mockProblems = <ImportProblem>[];
  int _mockProblemId = 1;

  Map<String, dynamic> _decode(String body) {
    if (body.isEmpty) return <String, dynamic>{};
    final decoded = jsonDecode(body);
    if (decoded is Map<String, dynamic>) return decoded;
    return <String, dynamic>{};
  }

  /// Broken foreign-key references caused by hard deletes.
  Future<List<ActionCenterIssue>> getIssues() async {
    if (useMockResponses) return const <ActionCenterIssue>[];

    final response = await _client.get(
      Uri.parse('$baseUrl/api/action-center/issues'),
    );
    final payload = _decode(response.body);
    if (response.statusCode < 200 ||
        response.statusCode >= 300 ||
        payload['success'] != true) {
      throw ActionCenterApiException(
        (payload['error'] as String?) ?? 'Failed to load action-center issues.',
      );
    }
    final raw = (payload['issues'] as List<dynamic>? ?? const <dynamic>[]);
    return raw
        .whereType<Map<String, dynamic>>()
        .map(ActionCenterIssue.fromJson)
        .toList(growable: false);
  }

  /// Everything currently in the trash, most-recent first.
  Future<List<TrashedRecord>> listTrash() async {
    if (useMockResponses) return const <TrashedRecord>[];

    final response = await _client.get(Uri.parse('$baseUrl/api/trash'));
    final payload = _decode(response.body);
    if (response.statusCode < 200 ||
        response.statusCode >= 300 ||
        payload['success'] != true) {
      throw ActionCenterApiException(
        (payload['error'] as String?) ?? 'Failed to load the trash bin.',
      );
    }
    final raw = (payload['records'] as List<dynamic>? ?? const <dynamic>[]);
    return raw
        .whereType<Map<String, dynamic>>()
        .map(TrashedRecord.fromJson)
        .toList(growable: false);
  }

  /// Restore a trashed row back into its table (original id preserved).
  Future<void> restore(String tableName, int recordId) async {
    if (useMockResponses) return;

    final response = await _client.post(
      Uri.parse('$baseUrl/api/trash/restore'),
      headers: const {'Content-Type': 'application/json'},
      body: jsonEncode({'tableName': tableName, 'recordId': recordId}),
    );
    final payload = _decode(response.body);
    if (response.statusCode < 200 ||
        response.statusCode >= 300 ||
        payload['success'] != true) {
      throw ActionCenterApiException(
        (payload['error'] as String?) ?? 'Failed to restore the record.',
      );
    }
  }

  void _check(
    http.Response response,
    Map<String, dynamic> payload,
    String fallback,
  ) {
    if (response.statusCode < 200 ||
        response.statusCode >= 300 ||
        payload['success'] != true) {
      throw ActionCenterApiException((payload['error'] as String?) ?? fallback);
    }
  }

  /// Files the rows of an imported file that did not become records.
  /// [kind] is `clients` or `vendors`.
  Future<void> recordImportProblems({
    required String kind,
    required String fileName,
    required List<PartyImportProblem> problems,
  }) async {
    if (problems.isEmpty) return;
    if (useMockResponses) {
      final now = DateTime.now();
      for (final p in problems) {
        _mockProblems.add(
          ImportProblem(
            id: _mockProblemId++,
            kind: kind,
            fileName: fileName,
            rowNumber: p.rowNumber,
            partyName: p.partyName,
            error: p.error,
            createdAt: now,
          ),
        );
      }
      return;
    }
    final response = await _client.post(
      Uri.parse('$baseUrl/api/$kind/import-problems'),
      headers: const {'Content-Type': 'application/json'},
      body: jsonEncode({
        'fileName': fileName,
        'problems': [for (final p in problems) p.toJson()],
      }),
    );
    _check(
      response,
      _decode(response.body),
      'Could not file the import problems.',
    );
  }

  /// Import problems, newest file first.
  Future<List<ImportProblem>> listImportProblems() async {
    if (useMockResponses) {
      return List<ImportProblem>.of(_mockProblems.reversed);
    }
    final response = await _client.get(
      Uri.parse('$baseUrl/api/action-center/import-problems'),
    );
    final payload = _decode(response.body);
    _check(response, payload, 'Failed to load import problems.');
    final raw = (payload['problems'] as List<dynamic>? ?? const <dynamic>[]);
    return raw
        .whereType<Map<String, dynamic>>()
        .map(ImportProblem.fromJson)
        .toList(growable: false);
  }

  /// Puts one away; with no [id], all of them.
  Future<void> dismissImportProblems({int? id}) async {
    if (useMockResponses) {
      if (id == null) {
        _mockProblems.clear();
      } else {
        _mockProblems.removeWhere((p) => p.id == id);
      }
      return;
    }
    final response = await _client.delete(
      Uri.parse(
        '$baseUrl/api/action-center/import-problems${id == null ? '' : '/$id'}',
      ),
    );
    _check(response, _decode(response.body), 'Could not dismiss.');
  }
}
