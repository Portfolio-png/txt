import 'dart:convert';

import 'package:http/http.dart' as http;

import '../../../core/sync/outbox.dart';
import '../../../core/sync/outbox_session.dart';
import '../../../core/sync/queued_save.dart';
import '../../../core/sync/replica_reader.dart';

import '../domain/sheet_property.dart';

/// The item sheet's property columns, on the server.
abstract class SheetPropertyRepository {
  Future<List<SheetProperty>> list();

  /// Throws [SheetPropertyException] with `code == 'property_exists'` and the
  /// existing column when the name is already on the sheet.
  Future<SheetProperty> create({
    required String name,
    required String kind,
    List<String> options = const [],
  });

  Future<SheetProperty> update(int id, {String? name, List<String>? options});

  /// Adds one option unless it is already listed (ignoring case).
  Future<SheetProperty> addOption(int id, String label);

  /// Takes one option off the list (matched ignoring case). Parts carrying
  /// the value keep it.
  Future<SheetProperty> removeOption(int id, String label);

  Future<void> remove(int id);
}

class ApiSheetPropertyRepository implements SheetPropertyRepository {
  ApiSheetPropertyRepository({
    http.Client? client,
    this.baseUrl = 'http://localhost:8080',
    this.useMockResponses = false,
  }) : _client = client ?? http.Client();

  final http.Client _client;
  final String baseUrl;
  final bool useMockResponses;

  static final List<SheetProperty> _mock = <SheetProperty>[];
  static int _mockNextId = 1;

  static void debugResetMockStore() {
    _mock.clear();
    _mockNextId = 1;
  }

  /// The columns every sheet has, as the server makes them at boot and after
  /// a wipe (owner, 2026-11-27): put back whenever the demo store lacks them.
  static const List<String> defaultColumns = ['Grade', 'Hardness'];

  static void _ensureMockDefaults() {
    for (final name in defaultColumns) {
      final key = name.toLowerCase();
      if (_mock.any((p) => p.key == key)) continue;
      _mock.add(
        SheetProperty(
          id: _mockNextId++,
          key: key,
          propertyName: name,
          name: name,
          kind: 'list',
          position: _mock.length + 1,
          isDefault: true,
        ),
      );
    }
  }

  Uri _uri(String path) => Uri.parse('$baseUrl/api/item-sheet-properties$path');

  SheetProperty _read(http.Response response) {
    final decoded = jsonDecode(response.body);
    if (decoded is! Map<String, dynamic>) {
      throw const SheetPropertyException(
        'The server answered something unexpected.',
      );
    }
    final property = decoded['property'];
    if (response.statusCode < 200 ||
        response.statusCode >= 300 ||
        decoded['success'] != true) {
      throw SheetPropertyException(
        decoded['error'] as String? ?? 'That did not save.',
        code: decoded['code'] as String?,
        existing: property is Map<String, dynamic>
            ? SheetProperty.fromJson(property)
            : null,
      );
    }
    return SheetProperty.fromJson(property as Map<String, dynamic>);
  }

  static List<String> _clean(Iterable<String> options) {
    final seen = <String>{};
    return [
      for (final raw in options)
        if (raw.trim().isNotEmpty && seen.add(raw.trim().toLowerCase()))
          raw.trim(),
    ];
  }

  @override
  Future<List<SheetProperty>> list() async {
    if (useMockResponses) {
      _ensureMockDefaults();
      return List.of(_mock);
    }
    final response = await _client.get(_uri(''));
    final decoded = jsonDecode(response.body);
    if (decoded is! Map<String, dynamic> ||
        response.statusCode != 200 ||
        decoded['success'] != true) {
      throw SheetPropertyException(
        decoded is Map<String, dynamic>
            ? (decoded['error'] as String? ??
                  'Could not load the sheet columns.')
            : 'Could not load the sheet columns.',
      );
    }
    return [
      for (final row in (decoded['properties'] as List? ?? const []))
        SheetProperty.fromJson(row as Map<String, dynamic>),
    ];
  }

  @override
  Future<SheetProperty> create({
    required String name,
    required String kind,
    List<String> options = const [],
  }) async {
    if (useMockResponses) {
      _ensureMockDefaults();
      final key = name.trim().replaceAll(RegExp(r'\s+'), ' ').toLowerCase();
      final existing = _mock.where((p) => p.key == key).firstOrNull;
      if (existing != null) {
        throw SheetPropertyException(
          '"${existing.name}" is already a column on the sheet.',
          code: 'property_exists',
          existing: existing,
        );
      }
      final made = SheetProperty(
        id: _mockNextId++,
        key: key,
        propertyName: name.trim(),
        name: name.trim(),
        kind: kind,
        position: _mock.length + 1,
        options: _clean(options),
      );
      _mock.add(made);
      return made;
    }
    return _read(
      await _client.post(
        _uri(''),
        headers: const {'Content-Type': 'application/json'},
        body: jsonEncode({'name': name, 'kind': kind, 'options': options}),
      ),
    );
  }

  @override
  Future<SheetProperty> update(
    int id, {
    String? name,
    List<String>? options,
  }) async {
    if (useMockResponses) {
      final at = _mock.indexWhere((p) => p.id == id);
      if (at < 0)
        throw const SheetPropertyException('No such property column.');
      _mock[at] = _mock[at].copyWith(
        name: name?.trim(),
        options: options == null ? null : _clean(options),
      );
      return _mock[at];
    }
    return _read(
      await _client.patch(
        _uri('/$id'),
        headers: const {'Content-Type': 'application/json'},
        body: jsonEncode({
          if (name != null) 'displayName': name,
          if (options != null) 'options': options,
        }),
      ),
    );
  }

  @override
  Future<SheetProperty> addOption(int id, String label) async {
    if (useMockResponses) {
      final at = _mock.indexWhere((p) => p.id == id);
      if (at < 0)
        throw const SheetPropertyException('No such property column.');
      _mock[at] = _mock[at].copyWith(
        options: _clean([..._mock[at].options, label]),
      );
      return _mock[at];
    }
    return _read(
      await _client.post(
        _uri('/$id/options'),
        headers: const {'Content-Type': 'application/json'},
        body: jsonEncode({'label': label}),
      ),
    );
  }

  @override
  Future<SheetProperty> removeOption(int id, String label) async {
    if (useMockResponses) {
      final at = _mock.indexWhere((p) => p.id == id);
      if (at < 0)
        throw const SheetPropertyException('No such property column.');
      final drop = label.trim().toLowerCase();
      _mock[at] = _mock[at].copyWith(
        options: [
          for (final option in _mock[at].options)
            if (option.toLowerCase() != drop) option,
        ],
      );
      return _mock[at];
    }
    return _read(
      await _client.delete(
        _uri('/$id/options').replace(queryParameters: {'label': label}),
      ),
    );
  }

  @override
  Future<void> remove(int id) async {
    if (useMockResponses) {
      final gone = _mock.where((p) => p.id == id).firstOrNull;
      if (gone != null && gone.isDefault) {
        throw SheetPropertyException(
          '"${gone.name}" is on every part sheet and cannot be deleted.',
          code: 'default_property',
        );
      }
      _mock.removeWhere((p) => p.id == id);
      return;
    }
    final response = await _client.delete(_uri('/$id'));
    if (response.statusCode < 200 || response.statusCode >= 300) {
      final decoded = jsonDecode(response.body);
      throw SheetPropertyException(
        decoded is Map<String, dynamic>
            ? (decoded['error'] as String? ?? 'The column was not removed.')
            : 'The column was not removed.',
      );
    }
  }
}

/// The sheet's property columns from this computer's copy, and every change
/// to them saved here and sent by the queue
/// (Docs/architecture/18-local-first-writes.md): the sheet opens with its
/// columns, and a column or option added mid-Save is there at once, with the
/// line up or down. The server's refusals that the copy can see — a name
/// already on the sheet, a default column deleted — are made here and now.
class LocalFirstSheetPropertyRepository implements SheetPropertyRepository {
  LocalFirstSheetPropertyRepository({
    required SheetPropertyRepository remote,
    required ReplicaReader reader,
    OutboxSyncEngine? Function()? outbox,
    DateTime Function()? clock,
  }) : _remote = remote,
       _reader = reader,
       _outbox = outbox ?? (() => OutboxSession.instance.engine),
       _clock = clock ?? DateTime.now;

  final SheetPropertyRepository _remote;
  final ReplicaReader _reader;
  final OutboxSyncEngine? Function() _outbox;
  final DateTime Function() _clock;

  static const String table = 'local_item_sheet_properties';

  /// The server's own list order: position, then id.
  Future<List<Map<String, dynamic>>?> _rows() async {
    final rows = await _reader.readAll<Map<String, dynamic>>(
      table,
      orderBy: "json_extract(raw_payload_json, '\$.position') ASC, id ASC",
      fromJson: (json) => json,
      overlaySort: (a, b) {
        final byPosition = ((a['position'] as num?) ?? 0).compareTo(
          (b['position'] as num?) ?? 0,
        );
        return byPosition != 0
            ? byPosition
            : ((a['id'] as num?) ?? 0).compareTo((b['id'] as num?) ?? 0);
      },
    );
    return rows;
  }

  Future<Map<String, dynamic>?> _row(int id) async {
    for (final row in await _rows() ?? const <Map<String, dynamic>>[]) {
      if (row['id'] == id) return row;
    }
    return null;
  }

  @override
  Future<List<SheetProperty>> list() async {
    final rows = await _rows();
    if (rows == null) return _remote.list();
    return [for (final row in rows) SheetProperty.fromJson(row)];
  }

  static String _keyOf(String name) =>
      name.trim().replaceAll(RegExp(r'\s+'), ' ').toLowerCase();

  @override
  Future<SheetProperty> create({
    required String name,
    required String kind,
    List<String> options = const [],
  }) async {
    final engine = _outbox();
    final rows = engine == null ? null : await _rows();
    if (engine == null || rows == null) {
      return _remote.create(name: name, kind: kind, options: options);
    }
    final clean = name.trim().replaceAll(RegExp(r'\s+'), ' ');
    if (clean.isEmpty) {
      throw const SheetPropertyException('A property needs a name.');
    }
    final key = _keyOf(clean);
    for (final row in rows) {
      if ('${row['key']}'.toLowerCase() == key) {
        throw SheetPropertyException(
          '"${row['name']}" is already a column on the sheet.',
          code: 'property_exists',
          existing: SheetProperty.fromJson(row),
        );
      }
    }
    final stamp = _clock().toUtc().toIso8601String();
    final last = rows.fold<int>(
      0,
      (max, r) => ((r['position'] as num?)?.toInt() ?? 0) > max
          ? (r['position'] as num).toInt()
          : max,
    );
    final saved = await QueuedSave(engine).save(
      table: table,
      operationType: 'itemSheetProperties.create',
      method: 'POST',
      endpoint: '/api/item-sheet-properties',
      body: {'name': name, 'kind': kind, 'options': options},
      row: (_) => <String, dynamic>{
        'key': key,
        'propertyName': clean,
        'name': clean,
        'kind': kind,
        'position': last + 1,
        'options': ApiSheetPropertyRepository._clean(options),
        'isDefault': false,
        'createdAt': stamp,
        'updatedAt': stamp,
      },
      label: 'Sheet column $clean',
    );
    return SheetProperty.fromJson(saved.row);
  }

  /// One change to the column [id], saved here over its stored row.
  Future<SheetProperty> _change(
    int id, {
    required String operationType,
    required String method,
    required String path,
    required Map<String, dynamic>? body,
    required Map<String, dynamic> Function(Map<String, dynamic> stored) apply,
    required Future<SheetProperty> Function() remote,
  }) async {
    final engine = _outbox();
    final stored = engine == null ? null : await _row(id);
    if (engine == null || stored == null) return remote();
    final q = QueuedSave(engine);
    final saved = await q.save(
      table: table,
      operationType: operationType,
      method: method,
      endpoint: '/api/item-sheet-properties/${await q.ref(id)}$path',
      body: body ?? const <String, dynamic>{},
      id: id,
      row: (_) => <String, dynamic>{
        ...apply(stored),
        'updatedAt': _clock().toUtc().toIso8601String(),
      },
      label: 'Sheet column ${stored['name']}',
    );
    return SheetProperty.fromJson(saved.row);
  }

  @override
  Future<SheetProperty> update(int id, {String? name, List<String>? options}) =>
      _change(
        id,
        operationType: 'itemSheetProperties.update',
        method: 'PATCH',
        path: '',
        body: {
          if (name != null) 'displayName': name,
          if (options != null) 'options': options,
        },
        apply: (stored) => <String, dynamic>{
          ...stored,
          if (name != null) 'name': name.trim(),
          if (options != null)
            'options': ApiSheetPropertyRepository._clean(options),
        },
        remote: () => _remote.update(id, name: name, options: options),
      );

  @override
  Future<SheetProperty> addOption(int id, String label) => _change(
    id,
    operationType: 'itemSheetProperties.addOption',
    method: 'POST',
    path: '/options',
    body: {'label': label},
    apply: (stored) => <String, dynamic>{
      ...stored,
      'options': ApiSheetPropertyRepository._clean([
        for (final o in (stored['options'] as List? ?? const [])) '$o',
        label,
      ]),
    },
    remote: () => _remote.addOption(id, label),
  );

  @override
  Future<SheetProperty> removeOption(int id, String label) => _change(
    id,
    operationType: 'itemSheetProperties.removeOption',
    method: 'DELETE',
    path: '/options?label=${Uri.encodeQueryComponent(label)}',
    body: null,
    apply: (stored) => <String, dynamic>{
      ...stored,
      'options': [
        for (final o in (stored['options'] as List? ?? const []))
          if ('$o'.toLowerCase() != label.trim().toLowerCase()) '$o',
      ],
    },
    remote: () => _remote.removeOption(id, label),
  );

  @override
  Future<void> remove(int id) async {
    final engine = _outbox();
    final stored = engine == null ? null : await _row(id);
    if (engine == null || stored == null) return _remote.remove(id);
    if (stored['isDefault'] == true) {
      throw SheetPropertyException(
        '"${stored['name']}" is on every part sheet and cannot be deleted.',
        code: 'default_property',
      );
    }
    final q = QueuedSave(engine);
    final key = await q.keyOf(id) ?? id;
    await engine.record(
      operationType: 'itemSheetProperties.remove',
      method: 'DELETE',
      endpoint: '/api/item-sheet-properties/${await q.ref(id)}',
      body: const <String, dynamic>{},
      preview: (_) => OutboxPreview.delete(
        table: table,
        key: key,
        label: 'Sheet column ${stored['name']}',
      ),
    );
  }
}
